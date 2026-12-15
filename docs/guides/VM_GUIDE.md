# Automatic Metatracing in Quartz: Direct-Threaded Tailcall Closures

QuartzVM does **not** require a staging DSL, a user-space stencil compiler, or `@.interpret` annotations to turn an interpreter into compiled machine code. You write an ordinary **direct-threaded tailcall interpreter** in plain Quartz — one small closure per guest instruction stored in a `@.freeze` dispatch table — and QuartzVM's QIR partial evaluator fuses hot closure cycles into tight native loops automatically.

QuartzVM's **Unified QIR Partial Evaluator + Closure-Cycle Composer** ([vm/qir/pe.qz](../../vm/qir/pe.qz) + [vm/qir/wc_pe.qz](../../vm/qir/wc_pe.qz), designed in [QIR_PE.md](../architecture/QIR_PE.md)) detects hot tailcall cycles through `@.freeze` closure tables via one-shot `SK_REVISIT` stubs, specializes the cycle by folding upvalues and `jump[k]` loads to constants, closes the back-edge into a single `Q_LOOP`, promotes loop-carried `grow` slots (`ri: grow.i32`, `rf: grow.f64`) into hardware registers, and re-registerizes into fresh Wordcode and micro-ops.

> **Companion files**
> - **[tests/t173_tailcall_metatrace.qz](../../tests/t173_tailcall_metatrace.qz)** — Minimal 79-line self-contained direct-threaded tailcall VM regression test
> - **[examples/metatrace.qz](../../examples/metatrace.qz)** — Runnable 5-chapter tour (Direct-Threaded Bytecode VM, DFA Lexer, Query Pipeline, Frame FSM, Decision Tree): `./quartz examples/metatrace.qz`
> - **[examples/wasm.qz](../../examples/wasm.qz)** & **[lib/wasm.qz](../../lib/wasm.qz)** — Complete WebAssembly VM (`i32`/`f64`, linear memory, `br_table`, globals, recursive `call`) compiled to direct-threaded tailcall closures (`collatz_sum(50000)` **51.3×** over the flat bytecode interpreter)
> - **[examples/csv2json.qz](../../examples/csv2json.qz)** — RFC 4180 CSV → JSON converter built on a frozen 4-opcode schema program
> - **[lib/qpeg.qz](../../lib/qpeg.qz)** & **[examples/qpeg.qz](../../examples/qpeg.qz)** — LPeg-style parser VM built on `@.freeze`
> - **[VTRACE_GUIDE.md](VTRACE_GUIDE.md)** & **[lib/vtrace.qz](../../lib/vtrace.qz)** — Companion pure-Quartz **Version-Cycle Tracer** (`lib.vtrace` -> `@.loadstring`) for virtual-stack VMs, recursive parsers on the native call stack, and custom `fact`-driven specialization
> - **[QIR_PE.md](../architecture/QIR_PE.md)** — Full architectural reference for unified QIR PE and guarded cycle composition (historical notes on the retired `@.interpret` prototype live in [METATRACE.md](../history/METATRACE.md)).

---

## 1. The Two Built-ins (`@.freeze` and `@.stable`)

| Built-in | Purpose | What it guarantees to QIR PE & LBBV |
| --- | --- | --- |
| `@.freeze x` | Seal a `grow` (`u8`/`u16`/`u32`/`i32`/`i64`/`f64`/`val`), `string`, or `table` against mutation | Every constant-index read `x[k]`, `x.len`, or `x.field` folds to a constant — including closures stored in a frozen `jump` table — and enforces immutability at runtime: any write traps. `grow.raw` / C-arrays are rejected. |
| `@.stable x` | Speculate on a runtime value anywhere | Guards `x == val` once via a bit-splitting `GuardTree(GT_VAL)` (chaining in chunks of `GTREE_MAX = 32`), pinning `val` for GC and turning `x` into a compile-time constant in the specialized continuation. |

---

## 2. The Direct-Threaded Tailcall Closure Pattern

Instead of a giant `for true do let op = code[pc]; if op == ... end` loop with a mutable `pc`, thread each guest instruction into a small closure in a frozen `jump` table:

```quartz
fun compile_threaded(code: grow.i32) =
  let n = int (code.len / 4)
  let jump = grow n
  var i = 0
  for i < n do
    let pc = i * 4
    let op = code[pc]; let a = code[pc + 1]; let b = code[pc + 2]; let c = code[pc + 3]
    let nxt = i + 1
    let tgt = int (c / 4)
    if op == OP_LOADI then
      jump[i] = fun (r: grow.i32) do r[a] = b; jump[nxt](r) end
    else if op == OP_ADD then
      jump[i] = fun (r: grow.i32) do r[a] = r[b] + r[c]; jump[nxt](r) end
    else if op == OP_ADDI then
      jump[i] = fun (r: grow.i32) do r[a] = r[b] + c; jump[nxt](r) end
    else if op == OP_LE_JMP then
      jump[i] = fun (r: grow.i32) do if r[a] <= r[b] then jump[tgt](r) else jump[nxt](r) end end
    else if op == OP_HALT then
      jump[i] = fun (r: grow.i32) do r[a] end
    else
      jump[i] = fun (r: grow.i32) do -1 end
    end
    i = i + 1
  end
  @.freeze jump
  jump[0]
end
```

### What Happens Automatically Under the Hood

1. **Zero annotations, zero interpreter hooks:** Each instruction closure captures only its static operands (`a`, `b`, `c`, `nxt`, `tgt`) and the frozen `jump` table as upvalues.
2. **One-shot `SK_REVISIT` trigger:** When a closure with upvalues (`nupv > 0`) becomes hot, LBBV triggers `qir_fuse_clo_cycle` ([vm/qir/wc_pe.qz](../../vm/qir/wc_pe.qz)) once, guarded by `GUARD_CUR_CLO` (`clo == target`).
3. **Closure-cycle QIR PE (`vm/qir/pe.qz`):**
   - Upvalues (`a`, `b`, `c`, `nxt`, `tgt`, `jump`) fold to compile-time constants.
   - Because `jump` is `@.freeze`, every `jump[nxt]` / `jump[tgt]` resolves to the exact successor closure and inlines its body straight into the caller.
   - When a pure tailcall chain reaches the starting closure again (`clo == clo_loop_clo`), QIR PE closes the back-edge into a single native `Q_LOOP` (`Q_CONT`). Non-tail recursive calls (like `OP_CALL` in `lib/wasm.qz`) temporarily pause `clo_loop_active` so they compile as real native calls.
4. **Memory-as-variables (`g_pe.mem` + `qir_promote_loop_grows`):**
   - Constant-indexed `r[k]` writes forward directly into subsequent `r[k]` reads across the inlined chain.
   - `qir_promote_loop_grows` lifts loop-carried `grow` slots (`r[0..k]` on typed `grow.i32`/`grow.f64`/`grow.val`) into QIR scalar slots with a single preheader load and exit flush on every `Q_RET`/`Q_BREAK`.
   - The inner loop compiles to pure hardware register arithmetic with **zero memory loads/stores and zero calls** inside the hot cycle.
5. **Fresh registerization:** `vm/qir/lower.qz` registerizes the fused QIR loop into Wordcode and LBBV emits tight copy-and-patch micro-ops (inspectable with `--uops-qz`).

---

## 3. Observed Performance

### WebAssembly VM ([lib/wasm.qz](../../lib/wasm.qz) & [examples/wasm.qz](../../examples/wasm.qz))

Decodes `.wasm` modules, lowers structured stack code into flat stride-4 register bytecode over `ri: grow.i32` / `rf: grow.f64`, and threads every instruction into a frozen `jump` table of tailcall closures (`./quartz examples/wasm.qz`):

| Benchmark | `inst.interpret` (flat loop) | `inst.export` cold | `inst.export` warm | Speedup vs Interp |
| --- | ---: | ---: | ---: | ---: |
| `collatz_sum(50000)` (`5025114`) | `508.0 ms` | `9.9 ms` | **`9.8 ms`** | **51.3×** |
| `mandelbrot(150)` (`8942`) | `123.9 ms` | `89.4 ms` | **`85.6 ms`** | **1.4×** |
| `sieve(100000)` (`9592`) | `17.3 ms` | `13.6 ms` | **`13.1 ms`** | **1.3×** |
| `fib(28)` (`317811`) | `150.7 ms` | `68.9 ms` | **`68.8 ms`** | **2.1×** |
| `state_vm(100000)` (`461228720`) | `69.9 ms` | `50.0 ms` | **`48.4 ms`** | **1.4×** |

### Register Bytecode VM ([examples/metatrace.qz](../../examples/metatrace.qz), Chapter 1)

Nested `500 × 500` loop (`checksum = 62625000`):
- Flat bytecode loop (`vm_base`): **`4.4 ms`**
- Direct-threaded tailcall closures (`vm_meta`, including compile + fusion): **`0.6 ms`** (**7.3× faster**)

---

## 4. Practical Guidelines for Direct-Threaded VMs

1. **Always `@.freeze` the `jump` table and any constant operand/branch tables.**
   Without `@.freeze`, `jump[nxt]` is a dynamic array load and cannot fold to a constant closure during QIR PE.
2. **Type-annotate register-bank parameters (`ri: grow.i32`, `rf: grow.f64`).**
   The `Q_CHECK` generated by `ri: grow.i32` / `rf: grow.f64` lets `g_pe.mem` and `qir_promote_loop_grows` prove the exact `GrowKind` and scalar-replace constant-indexed register slots into hardware GPRs/XMMs.
3. **Keep hot handlers small and tail-calling.**
   Put `jump[nxt](...)` in tail position so QIR PE traces straight through the cycle without growing the native call stack. Move cold error/trap/overflow paths into top-level helper functions (`wasm_trap`, `wrap32`, `mul32`).
4. **Pre-resolve static metadata at thread-build time.**
   Compute `tgt = int (c / 4)`, `fk_val = fn.fk[b]`, and frozen `br_tbl` target slices inside `compile_threaded`, so hot closures capture ready-to-use constants instead of re-indexing metadata tables.
5. **Avoid `==` / `!=` on `grow`s for identity checks.**
   In Quartz, `==`/`!=` on `grow` performs **deep structural equality (`GENERIC2`)**, not pointer identity. Compare integer/tag fields instead.
6. **Inspect the fused loop with `--uops-qz` and `--stats`.**
   ```bash
   ./quartz --uops-qz --stats tests/t173_tailcall_metatrace.qz
   ./quartz --stats examples/wasm.qz
   ```
   Look for fused `fun_N__pM` prototypes whose inner loop contains only register arithmetic and branches, with zero `r0[...]` memory traffic inside the loop body.

---

## 5. Choosing Between Direct-Threaded Closures, `lib.vtrace`, and `lib.staged`

| Approach | What it eliminates | Cold compile cost | Use it when… |
| --- | --- | ---: | --- |
| **Plain Quartz (LBBV + QIR PE)** | Type checks, shape checks, boxing, sealed-type method dispatch, local non-escape allocs | ~0 ms | Regular application code and polymorphic object graphs (AWFY `1.69×` JIT / `1.74×` AOT vs LuaJIT at scale 10). |
| **Direct-Threaded Tailcall Closures** (`@.freeze jump`) | **Interpreter dispatch**, closure chains, constant-indexed `grow` register traffic via QIR PE closure-cycle fusion + grow promotion | ~1–5 ms | Bytecode VMs, state machines, and interpreters written in plain Quartz with zero staging DSLs or runtime codegen (`lib/wasm.qz`, `examples/metatrace.qz`). |
| **Version-Cycle Tracing** ([lib/vtrace.qz](../../lib/vtrace.qz) → `@.loadstring`) | Dispatch, **virtual stacks (`sp`/`rp`, `bt`/`cs`)**, type tags (`v.guard`), nested loops & DAGs | 20–250 ms | Pure-Quartz JITs, stack languages, recursive parsers (`entry_cell_with` + `fuse_entry`), or custom abstract semantics ([VTRACE_GUIDE.md](VTRACE_GUIDE.md)). |
| **Staging** (`loadstring` / [lib/staged.qz](../../lib/staged.qz)) | **AoS→SoA layout reshaping** & multi-stage compile-time code specialization | 10–50 ms | Hot queries needing AoS→SoA memory reorganization or bespoke multi-kernel fusion across long-lived datasets. |
