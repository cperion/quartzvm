# Automatic Metatracing in Quartz: Direct-Threaded Tailcall Closures

QuartzVM does **not** require a staging DSL, a user-space stencil compiler, or `@.interpret` annotations to turn an interpreter into compiled machine code. You write an ordinary **direct-threaded tailcall interpreter** in plain Quartz — one small closure per guest instruction stored in a `@.freeze` dispatch table — and QuartzVM's QIR partial evaluator fuses hot closure cycles into tight native loops automatically.

QuartzVM's **Unified QIR Partial Evaluator + Closure-Cycle Composer** ([vm/qir/pe.qz](../../vm/qir/pe.qz) + [vm/qir/wc_pe.qz](../../vm/qir/wc_pe.qz), designed in [QIR_PE.md](../architecture/QIR_PE.md)) detects hot tailcall cycles through `@.freeze` closure tables via one-shot `SK_REVISIT` stubs, specializes the cycle by folding upvalues and `jump[k]` loads to constants, closes the back-edge into a single `Q_LOOP`, promotes loop-carried `grow` slots (`ri: grow.i32`, `rf: grow.f64`) into hardware registers, and re-registerizes into fresh Wordcode and micro-ops.

> **Companion files**
> - **[tests/t173_tailcall_metatrace.qz](../../tests/t173_tailcall_metatrace.qz)** — Minimal 79-line self-contained direct-threaded tailcall VM regression test
> - **[examples/metatrace.qz](../../examples/metatrace.qz)** — Runnable 5-chapter tour (Direct-Threaded Bytecode VM, DFA Lexer, Query Pipeline, Frame FSM, Decision Tree): `./quartz examples/metatrace.qz`
> - **[examples/wasm.qz](../../examples/wasm.qz)** & **[lib/wasm.qz](../../lib/wasm.qz)** — Complete WebAssembly VM (`i32`/`f64`, linear memory, `br_table`, globals, recursive `call`) compiled to direct-threaded tailcall closures (`collatz_sum(50000)` **51.3×** over the flat bytecode interpreter)
> - **[examples/monad_vm.qz](../../examples/monad_vm.qz)** — 32-register guest VM comparing native Quartz, loop-switch, array metatrace, and a curried tail-call monad VM (**9.31 ms** vs **9.21 ms** native — 1.01×)
> - **[examples/lua55_monad.qz](../../examples/lua55_monad.qz)** — Guest Lua 5.5 VM written in curried tail-call monad style (`int loop` 5M iters **5.88 ms**, `for loop` 5M iters **7.18 ms**, `tbl.x` 2M iters **1.96 ms**, recursive `fib(28)` **10.98 ms**)
> - **[examples/csv2json.qz](../../examples/csv2json.qz)** — RFC 4180 CSV → JSON converter built on a frozen 4-opcode schema loop (**143.6 ms / 114.7 MB/s** on 300k rows — 7.2× faster than LuaJIT)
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

## 5. Frozen Bytecode Loops vs. Curried Tail-Call Monad VMs

Both patterns compile down to tight native loops in QuartzVM, but they optimize **different shapes of workloads**. The rule of thumb is to pick the **most direct representation** of your hot state and opcode bodies:

### When a Frozen Bytecode Loop wins (`examples/csv2json.qz`)

A plain `for true do let op = p.ops[pc]; ... end` loop over `@.freeze` arrays is the fastest choice when:
- **Hot loop state is tiny** — e.g., `run_csv_vm` in [examples/csv2json.qz](../../examples/csv2json.qz) has only two loop variables (`pc` and byte cursor `i`), with `s`, `n`, and `out` invariant in locals.
- **Opcodes call a heavy shared helper** — every column invokes `emit_field` (a multi-branch scanner/emitter). Keeping it as one shared helper preserves L1 icache instead of duplicating it $N$ times across every column.
- **Programs are short-lived / recompiled per input** — `bench/csv2json.qz` compiles the CSV header fresh on every call. A frozen bytecode loop compiles once in **~43 ms total** and does not pay per-call closure-cycle fusion.

Measured on 300k RFC 4180 rows (16.5 MB, best of 5 in `bench/csv2json.qz`):

| Implementation | Time | Throughput | Why |
| --- | ---: | ---: | --- |
| **Frozen 4-opcode loop** ([examples/csv2json.qz](../../examples/csv2json.qz)) | **143.6 ms** | **114.7 MB/s** | LBBV unrolls `pc` directly over `@.freeze` data (~43 ms compile total); `emit_field` stays compact and shared. |
| Curried monad VM (fresh schema per call) | 310.8 ms | 53.0 MB/s | Fresh closure pointers on every call trigger a ~154 ms `qir_fuse_clo_cycle` rebake per iteration. |
| Curried monad VM (schema compiled once, steady state) | 160.6 ms | 102.6 MB/s | Zero compile after iter 0, but fusing 8 columns duplicates `emit_field` 8× into a large loop body. |
| LuaJIT (`bench/csv2json.lua`) | 1029.7 ms | 16.0 MB/s | — |

### When a Curried Tail-Call Monad VM wins (`examples/monad_vm.qz`, `examples/lua55_monad.qz`)

Direct-threaded curried handlers (`fun (a0, a1, a2, a3, a4, a5, bank) do ... jump[nxt](...) end`) are the fastest choice when:
- **Guest state is wide** — 6–32+ guest registers where passing the hot register window directly as handler parameters maps straight onto hardware registers with zero array indexing or `pc` dispatch, while cold registers spill into a typed `bank: grow.i32`.
- **Opcode bodies are small and arithmetic-heavy** — inlining each handler into the fused cycle produces a tiny straight-line native loop with zero calls and zero memory traffic.
- **Compiled guest programs run for many iterations** — the one-time closure-cycle fusion cost amortizes immediately.

Measured on the wide-register VMs:
- **[examples/monad_vm.qz](../../examples/monad_vm.qz)** (32-register guest VM, 2M inner iters): **Curried Monad VM `9.31 ms`** vs **Native Quartz `9.21 ms`** (**1.01× native**, **7.8× faster** than the 72.83 ms loop-switch VM).
- **[examples/lua55_monad.qz](../../examples/lua55_monad.qz)** (guest Lua 5.5 VM): `int loop` (5M) **`5.88 ms`**, `for loop` (5M) **`7.18 ms`**, `tbl.x` (2M) **`1.96 ms`**, recursive `fib(28)` **`10.98 ms`**.

> **Note on currying large runtime buffers:** Never curry a large per-call input buffer (such as a 16 MB CSV string) as an upvalue into a fused closure cycle — `qir_fuse_clo_cycle` treats captured upvalues as compile-time constants (`QCTX_GREEN_CONST`), which belongs to the *schema/program*, not the *data stream*. Pass runtime data (`s`, `n`, `out`) as parameters and capture only static schema/program constants (`k`, `nxt`, `jump`).

---

## 6. Choosing Between Frozen Loops, Direct-Threaded Closures, `lib.vtrace`, and `lib.staged`

| Approach | What it eliminates | Cold compile cost | Use it when… |
| --- | --- | ---: | --- |
| **Plain Quartz (LBBV + QIR PE)** | Type checks, shape checks, boxing, sealed-type method dispatch, local non-escape allocs | ~0 ms | Regular application code and polymorphic object graphs (AWFY `1.69×` JIT / `1.74×` AOT vs LuaJIT at scale 10). |
| **Frozen Bytecode Loop** (`@.freeze` tables + `pc`) | Constant `pc` dispatch and schema metadata loads while keeping heavy helpers shared | ~1–40 ms | Streaming schema VMs / parsers with small hot state (`pc`, `i`) and shared helpers ([examples/csv2json.qz](../../examples/csv2json.qz), [lib/qpeg.qz](../../lib/qpeg.qz)). |
| **Direct-Threaded / Curried Monad Closures** (`@.freeze jump`) | **Interpreter dispatch**, closure chains, and guest register-bank traffic via QIR PE closure-cycle fusion + grow promotion | ~1–25 ms | Wide-register bytecode VMs, state machines, and guest language runtimes with small opcodes ([examples/monad_vm.qz](../../examples/monad_vm.qz), [examples/lua55_monad.qz](../../examples/lua55_monad.qz), [lib/wasm.qz](../../lib/wasm.qz)). |
| **Version-Cycle Tracing** ([lib/vtrace.qz](../../lib/vtrace.qz) → `@.loadstring`) | Dispatch, **virtual stacks (`sp`/`rp`, `bt`/`cs`)**, type tags (`v.guard`), nested loops & DAGs | 20–250 ms | Pure-Quartz JITs, stack languages, recursive parsers (`entry_cell_with` + `fuse_entry`), or custom abstract semantics ([VTRACE_GUIDE.md](VTRACE_GUIDE.md)). |
| **Staging** (`loadstring` / [lib/staged.qz](../../lib/staged.qz)) | **AoS→SoA layout reshaping** & multi-stage compile-time code specialization | 10–50 ms | Hot queries needing AoS→SoA memory reorganization or bespoke multi-kernel fusion across long-lived datasets. |
