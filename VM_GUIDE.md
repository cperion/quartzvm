# Everything Is a VM with a `pc`: Metatracing in Quartz

QuartzVM does **not** require a staging DSL, a user-space stencil compiler, or a separate tracing JIT to turn an interpreter into compiled machine code. You write an ordinary flat loop in plain Quartz and mark the parts that are static per trace (`code`, `pc`, or config) with three built-ins: **`@.freeze`**, **`@.interpret`**, and **`@.stable`**.

QuartzVM's **Backward-Residual Loop Compiler** ([vm/jit/loop.qz](vm/jit/loop.qz), designed in [BACKWARD_RESIDUAL_LBBV.md](BACKWARD_RESIDUAL_LBBV.md)) keeps forward LBBV lean (`LOC_FP` locals + `KField` shape-fact cache + loop-gated `RecOp` capture) and compiles hot closed interpreter loops by analyzing the already-emitted `RecOp` DAG: promoting hot frame slots (`lc.home`) and single-base-per-kind constant-indexed `grow` elements (`LHeap`) into host GPRs/XMMs, hoisting invariant guards (`VGUARD_BOUNDS_K` + type/shape guards) and invariant pure ops into a zero-deopt preheader (`bail -> v0.code`), eliminating dead stores and copies via backward demand, and running the exact same micro-op stream on **both** Tier 0 (`--jit`) and Tier 1 (`--tier=interp` / `--interp`).

> **Companion files**
> - **[examples/metatrace.qz](examples/metatrace.qz)** — Runnable 5-chapter tour (Bytecode VM, DFA Lexer, Query Pipeline, Frame FSM, Decision Tree): `./quartz examples/metatrace.qz` / `./quartz --tier=interp examples/metatrace.qz`
> - **[examples/wasm.qz](examples/wasm.qz)** & **[lib/wasm.qz](lib/wasm.qz)** — Complete WebAssembly VM (`i32`/`f64`, linear memory, `br_table`, globals, in-loop guest call stack; up to `23.7×` over baseline interpreter)
> - **[examples/lua55_meta.qz](examples/lua55_meta.qz)** — Complete Lua 5.5.1 `.luac` bytecode VM (`@.freeze` + `@.interpret` + `@.stable`, green trace-inlining, in-loop guest call stack)
> - **[examples/csv2json.qz](examples/csv2json.qz)** — RFC 4180 CSV → JSON converter designed from the JIT hooks outward as a 4-opcode schema bytecode VM (`134.6 MB/s`)
> - **[lib/qpeg.qz](lib/qpeg.qz)** & **[examples/qpeg.qz](examples/qpeg.qz)** — Real-world LPeg-style parser VM built purely on `@.freeze` + `@.interpret`
> - **[VTRACE_GUIDE.md](VTRACE_GUIDE.md)** & **[lib/vtrace.qz](lib/vtrace.qz)** — Companion pure-Quartz **Version-Cycle Tracer** (`lib.vtrace` -> `@.loadstring`) for virtual-stack VMs, recursive parsers on the native call stack, and custom `fact`-driven specialization
> - **[METATRACE.md](METATRACE.md)** & **[BACKWARD_RESIDUAL_LBBV.md](BACKWARD_RESIDUAL_LBBV.md)** — Architecture notes on Backward-Residual Loop Compilation (`vm/jit/loop.qz`), loop-gated `RecOp` capture, exhaustive `SCALAR_UOP_RULES` (`vm/spec/jit_spec.qz`), frame-slot & `LHeap` homing, `LOC_VOBJ`, `GuardTree(GT_VAL)`, and green propagation

---

## 1. The Three Built-ins

| Built-in | Purpose | What it guarantees to LBBV |
| --- | --- | --- |
| `@.freeze x` | Seal a `grow` (`u8`/`u16`/`u32`/`i32`/`i64`/`f64`/`val`), `string`, or `table` against mutation | Every constant-index read `x[k]`, `x.len`, or `x.field` folds to a constant — including GC-pinned closures stored in frozen tables (`getf` pins via `gc_pin_val` when `jit_may_pin_val` holds) — and enforces immutability at runtime: any write traps. `grow.raw` / C-arrays are rejected. |
| `@.interpret pc` / `@.interpret(code, pc)` | Place at loop entry, on the loop header (`for true do ... end`), and on jump targets | Promotes `code` and `pc` into version keys (`VF_GREEN` on every pinnable argument) so every reachable `(code, pc)` gets its own specialized compiled block without loop backedge generalization. Zero cap as long as arena space remains. |
| `@.stable x` | Speculate on a runtime value anywhere (outside or inside a dispatch loop) | Guards `x == val` once via a bit-splitting `GuardTree(GT_VAL)` (chaining in chunks of `GTREE_MAX = 32`), pinning `val` for GC and turning `x` into a compile-time constant in the specialized continuation. |

*(Note: when you only assign a 1-arg or 2-arg constant/value at loop entry, `var pc = @.interpret 0` or `var pc = @.interpret pc_in` returns the argument tagged `VF_GREEN`, so `pc` already carries `VF_GREEN` into iteration 0.)*

---

## 2. How It Works Under the Hood

When you structure an interpreter loop like:

```quartz
fun run(code, pc_in: int) =
  var proto = @.interpret code
  var pc    = @.interpret pc_in
  for true do
    pc = @.interpret(proto, pc)
    let op = proto.code[pc]
    ...
  end
end
```

1. **Green propagation (`VF_GREEN`):** Both `proto` and `pc` retain `LOC_CONST | VF_GREEN` across host loop backedges (whereas ordinary loop variables generalize to registers/stack slots at loop headers).
2. **Pure Partial Evaluation (PE) folding:** Because `proto` is `@.freeze` and `pc` is `LOC_CONST`, `proto.code[pc]`, operands, constant-pool loads `proto.ks[...]`, and the entire `if op == ... else if ...` dispatch ladder fold away to **0 micro-ops**. Only the body of that single guest opcode remains.
3. **Backward-Residual Loop Compilation (`LOOP_THRESH_GREEN = 8`):** Forward LBBV stays lean (`LOC_FP` locals) while recording pre-fusion `RecOp`s on `VEntry`s for code carrying a green value. Only loops marked by `@.interpret` are compiled this way; plain Quartz loops stay in ordinary LBBV. Once a loop header's shared counter reaches threshold, [`vm/jit/loop.qz`](vm/jit/loop.qz) walks $\mathcal{G}(v_0) = \text{Reach}_{\text{fwd}}(v_0) \cap \text{Reach}_{\text{bwd}}(v_0)$, runs `LVal` value numbering, backward demand dead-store elimination, and register home packing, and emits `[Preheader -> Loop Body -> Cold Exit Trampolines]` attached directly to `v0.cycle_code` (without overwriting `v0.code` for cold callers):
   - **Direct hardware branches** across consecutive guest instructions and internal diamonds (zero dispatch tax, zero deoptimizer, zero-deopt off-cycle LBBV exits).
   - **Frame-slot homes (`lc.home`) & single-base-per-kind constant-indexed `grow` homes (`LHeap`):** Hot frame slots and constant-indexed `grow` elements are homed directly in GPRs/XMMs across the loop (collapsing temporary save/restore copies, hoisting bounds/kind checks to the preheader, forwarding `LOAD_FP`/`GROW_GET` via `LA_FWD`, and flushing dirty homes only on cold exit/bail trampolines).
   - **Loop-scoped non-escape (`LOC_VOBJ`):** Non-escaping per-iteration table allocations stay virtualized in forward LBBV traces and materialize lazily only on cold side exits (`lua55_meta.qz` runs `alloc` with `0` GC collections).
   - **Unified AVX2+FMA vectorization:** Straight-line counted loops in plain JIT code (`loop_try_vec_plain`), metatraced `@.interpret` loops (`loop_compile`), and `--sbbv` / QBIN (`loop_try_vec_sbbv`) all share the single [`vm/jit/vec.qz`](vm/jit/vec.qz) (`vec_try_emit_loop`) backend consuming `RecOp` + `LoopCtx`.
4. **Chained `GuardTree(GT_VAL)` for dynamic targets:** When `pc` comes from memory (`RETURN`, backtrack pop, indirect branch) or multiple frozen programs share one loop, LBBV builds an adaptive bit-splitting `GuardTree` (`TEST_VAL_BIT`) routing dynamic values straight back into specialized green versions.
5. **Default `--pe` compatibility:** Stage-1 PE ([vm/sym/ops.qz](vm/sym/ops.qz) `enter` + [vm/sym/unit.qz](vm/sym/unit.qz) `eval_rf`) skips rewriting `RF_GENERIC` functions that contain `@.interpret` or dynamic loops under normal runtime PE (`check_mode == 0 and chunk_min_pid == 0`), keeping `regalloc.qz`'s register allocation intact for dense VM loops while running full Transition-1 PE on `RF_MAIN`, `RF_SPEC`, `@check`, and straight-line code.

---

## 3. Core Mindset: Design *From* the JIT Hooks Outward

Do not write an imperative loop with extra bookkeeping flags and try to plug `@.freeze` / `@.interpret` in afterwards. Ask: **"What minimal frozen program describes this problem, and what 1–2 variables make a small cyclic `pc`?"**

### Case Study: CSV → JSON as a 4-Opcode Bytecode VM ([examples/csv2json.qz](examples/csv2json.qz))

An imperative CSV reader carries mutable `col`, `ncols`, `rows`, `line`, `if col == 0`, `if rows == 0`, and trailing-comma-at-EOF checks on every field.

Designed **from the JIT hooks outward**, row 1 of the CSV compiles once into a **frozen 4-opcode bytecode program** (`OP_PUTK`, `OP_COMMA`, `OP_EOL`, `OP_PUTK_JMP`) with pre-baked frozen JSON key prefixes (`"},\n  {\"<key>\": "`, `", \"<key>\": "`):

```quartz
fun run_csv_vm(prog_in, s: str, start: int, n: int, out) =
  let p = @.interpret prog_in
  var pc = @.interpret 0
  var i = start
  for true do
    pc = @.interpret(p, pc)
    let op = p.ops[pc]
    if op == OP_PUTK then
      out:put (p.ks[pc]); pc = pc + 1
    else if op == OP_PUTK_JMP then
      out:put (p.ks[pc]); pc = @.interpret 1
    else if op == OP_COMMA then
      i = emit_field(out, s, i, n)
      if i < n and s[i] == 44 then i = i + 1; pc = pc + 1
      else fail_expect_comma(s, i, n, p.arg[pc], p.ncols) end
    else -- OP_EOL
      i = emit_field(out, s, i, n)
      if i >= n then return nil end
      ...
      pc = @.interpret (p.arg[pc])
    end
  end
end
```

- **Every row condition vanishes at compile time:** `col`, `ncols`, `rows`, and `line` disappear from the hot loop completely (`count_line` only runs on cold parse errors).
- **2× smaller compiled code, zero peels, 8.4× faster than LuaJIT:** `440` versions / `5,445` words / `3.22 ms` compile time vs `1,100` versions / `8,056` words / `6.65 ms` for the hand-tuned imperative loop — closing `17` Version Cycles (`0` left early, `0` peels) and reaching **`122.3 ms` (`134.6 MB/s`)** `--no-pe` (`124.5 ms` / `132.2 MB/s` default) on 300k rows (16.4 MB), **~8.4× faster than LuaJIT** (`1026.4 ms`).

---

## 4. Observed Performance

### WebAssembly Bytecode VM ([lib/wasm.qz](lib/wasm.qz) & [examples/wasm.qz](examples/wasm.qz))

Decodes `.wasm` modules, lowers structured stack code into flat stride-4 register bytecode over `ri: grow.i32` / `rf: grow.f64`, freezes the module (`@.freeze`), and runs a single `exec_wasm` loop with `@.interpret(fn, pc)` and an in-loop guest call stack (`7` PE loops, `41 bounds + 221 ovf elided`, `0` GC collections on the showcase suite):

| Benchmark | `inst.interpret` (no hints) | `--no-cycle` (`inst.export`) | Default JIT (`inst.export`) | Speedup vs Interp |
| --- | ---: | ---: | ---: | ---: |
| `collatz_sum(50000)` (`5025114`) | `468.7 ms` | `57.2 ms` | **`19.7 ms`** | **23.7×** |
| `mandelbrot(150)` (`8942`) | `99.9 ms` | `15.2 ms` | **`7.3 ms`** | **13.6×** |
| `sieve(100000)` (`9592`) | `15.9 ms` | `2.6 ms` | **`0.8 ms`** | **17.8×** |
| `fib(28)` (`317811`) | `134.5 ms` | `45.5 ms` | **`46.3 ms`** | **2.9×** |
| `state_vm(100000)` (`461228720`) | `91.9 ms` | `17.5 ms` | **`14.9 ms`** | **6.1×** |

### Full Language VM: Lua 5.5.1 `.luac` Interpreter ([examples/lua55_meta.qz](examples/lua55_meta.qz))

Pure Quartz bytecode VM decoding official Lua 5.5.1 `.luac` chunks with `@.freeze` + `@.interpret` + `@.stable`, running 5 pinned registers (`reg0..reg4`), 1-level green trace-inlining, and an explicit in-loop guest call stack (`--no-pe --time`, best of 5 VM time) — beating official C Lua 5.5.1 across **all 6** benchmarks and showing where Version Cycles pay off (`--no-cycle` vs default on the same build):

| Benchmark | Official C Lua 5.5.1 | `lua55_meta` `--no-cycle` | `lua55_meta` JIT (`--time`) | Cycle Gain | Notes |
| --- | ---: | ---: | ---: | ---: | --- |
| `loop` (100M int) | `904.0 ms` | `378 ms` | **`65 ms`** (**13.9×** vs C) | **5.8×** | `1` cycle, `0` FP loads/stores |
| `dbl` (50M float) | `669.5 ms` | `375 ms` | **`104 ms`** (**6.4×** vs C) | **3.6×** | Float regs unboxed in `LOC_REG` |
| `field` (50M field) | `797.9 ms` | `236 ms` | **`35 ms`** (**22.8×** vs C) | **6.7×** | Table field IC inside cycle |
| `alloc` (10M alloc) | `928.1 ms` | `47 ms` | **`7 ms`** (**132×** vs C) | **6.7×** | `0` GC collections (`LOC_VOBJ`) |
| `inline` (100M calls) | `2199.4 ms` | `1339 ms` | **`77 ms`** (**28.6×** vs C) | **17.4×** | Leaf Lua call folded into cycle |
| `fib(32)` | `122.7 ms` | `126 ms` | **`94 ms`** (**1.3×** vs C) | **1.34×** | `5` cycles, in-loop call stack |

**Where Version Cycles pay off:** interpreter loops whose hot path runs inside the closed green version cycle (`wasm`, `lua55_meta`: **3.6×–17.4×** over `--no-cycle`) capture cross-block register/heap homing, copy forwarding, dead-store elimination, and hoisted-guard elimination across iterations. Workloads where `@.freeze` + `@.interpret` already eliminated dispatch and almost all time sits inside a separate non-inlined helper (such as `emit_field` in `csv2json`: `122.3 ms` vs `123.5 ms` `--no-cycle`) gain their speedup directly from the `@` hooks, while plain Quartz loops stay in ordinary LBBV without cycle overhead.

### 18M-op Register Bytecode VM (`10,000 × 600` nested loop, `--no-pe`, best of 5)

| Engine | Best time | Throughput | Speedup vs baseline |
| --- | ---: | ---: | ---: |
| **Quartz JIT (`@.freeze` + `@.interpret`)** | **33.0 ms** | **545 M ops/s** | **5.48×** (9.1× LuaJIT, 2.6× V8) |
| Quartz JIT (baseline, no hints) | 181.0 ms | 99 M ops/s | 1.0× |
| **Quartz `--tier=interp` (`@.freeze` + `@.interpret`)** | **108.0 ms** | **167 M ops/s** | **5.04×** (2.8× LuaJIT JIT, 6.1× LuaJIT `-joff`) |
| Quartz `--tier=interp` (baseline, no hints) | 544.0 ms | 33 M ops/s | 1.0× |

### LPeg-style PEG Parser VM ([lib/qpeg.qz](lib/qpeg.qz) on [examples/qpeg.qz](examples/qpeg.qz), 124 PEG ops on 11 KB JSON)

- **Tier 0 (`--jit`):** `23.6 ms` cold, **`1.0 ms` warm JSON parse** (`114.5×` `qpeg.interpret`), **`0.2 ms` JSON validator (~46.4 MB/s)**.
- **Tier 1 (`--tier=interp`):** **`2.5 ms` warm JSON parse** (`50.0×` `qpeg.interpret`), **`0.9 ms` JSON validator (~12.0 MB/s)**.

---

## 5. Five Structural Patterns ("Everything Is a VM with a `pc`")

All five patterns live as runnable, self-verifying code in **[examples/metatrace.qz](examples/metatrace.qz)**:

1. **Bytecode Interpreter (`pc` = flat `grow.i32` offset):** Freeze `code`, loop on `pc = @.interpret(code, pc)` with pre-scaled targets (`pc + 4`).
2. **DFA Lexer / Backtracking Parser (`pc` = state / grammar PC):** Freeze transition tables or PEG ops and merge on `(dfa, pc)`; even `RET` / backtrack stack pops re-enter green states via `GuardTree`.
3. **Data-Driven Query Pipeline (`pc` = plan step) / Schema Compiler ([examples/csv2json.qz](examples/csv2json.qz)):** Compile the header/query plan into frozen opcodes and reset `pc` at end-of-row.
4. **Protocol / Binary Frame State Machine (`pc` = state enum):** Even 1-arg `@.interpret st` turns a frame decoder (`P_TAG`, `P_SUM`, `P_XOR`) into specialized state handlers jumping directly to each other until EOF.
5. **Decision Trees & Config Routing (`pc` = node index + `@.stable`):** Freeze `[feat, thresh, left, right]` and add `let scale = @.stable scale_arg` outside the loop.

---

## 6. Ten Rules for Peak Metatracing Performance

1. **Keep the green IP cyclic and small — never promote a monotonic data cursor.**
   Promoting a schema/program/pattern `pc` (`0..2N` or `0..code.len`) closes into hot Version Cycles. Because green-tagged versions bypass `--cap`, promoting a monotonic input byte offset `i` (`0..16,000,000`) creates unbounded throwaway versions that never close a cycle and fill the JIT code arena.
2. **Tag green state *before* `for true do` and on jump targets.**
   Write `var proto = @.interpret proto_in` and `var pc = @.interpret pc_in` before entering `for true do`, and re-tag indirect jump targets loaded from memory (`pc = @.interpret (p.arg[pc])`). Pre-loop and indirect-target tagging preserves `VF_GREEN`, preventing `GUARD_EQ_K` inside the cycle and allowing `loop_edge_can_tick_from` to close cycles through green `leader != 2` VM merges as well as bytecode loop headers.
3. **Green return continuations fold calls straight into the caller's cycle.**
   To trace-inline helper calls (like [`examples/lua55_meta.qz`](examples/lua55_meta.qz)), keep `var ret_proto = @.interpret nil`, `var ret_pc = @.interpret (-1)`, `var ret_a = @.interpret (-1)` plus save locals `s0..s4`. On a leaf call, save caller locals, set `ret_*`, and jump to `(sub_p, @.interpret 0)`; on return, restore `s0..s4`, reset `ret_*` via `@.interpret`, and clear `s0..s4 = nil`. Materialize the virtual frame lazily **only** on cold exits (`ret_pc >= 0` folds away at PE time).
4. **Keep hot register arrays clean (constant indices auto-promote via `LHeap`).**
   Inside hot loops, constant-indexed `grow.i32`/`grow.f64`/`grow.u8`/`grow.val` elements on one invariant base per element kind auto-promote into hardware GPRs/XMMs (`LHeap` with preheader `VGUARD_BOUNDS_K`), dropping cleanly on dynamic indices or multiple bases and flushing only in cold exit/bail trampolines.
5. **Run metatraced VMs with default `--pe` (clean Stage-1 `RF_GENERIC` boundary).**
   [vm/sym/ops.qz](vm/sym/ops.qz) and [vm/sym/unit.qz](vm/sym/unit.qz) bypass both `RF_SPEC` specialization on `@.interpret` functions and `RF_GENERIC` bytecode rewriting on functions containing `@.interpret` or dynamic loops under normal runtime PE — keeping `regalloc.qz`'s register allocation intact for dense VM loops and helpers while still running full Transition-1 PE on `RF_MAIN`, `RF_SPEC`, `@check`, and straight-line code.
6. **Keep `pc`, `pos`, and accumulators as plain uncaptured locals.**
   Never capture `pc` or loop counters in inner nested closures (`fun do_fail () = ... pc = ...`); captured variables heap-box into upvalues and block `VF_GREEN` folding and `LOC_REG` promotion. Keep cold error paths as top-level helpers taking arguments.
7. **Pack instructions into flat frozen `grow.i32` / `grow.val` + pre-baked frozen strings/tables.**
   Pre-scale branch targets (`pc + STRIDE`), pre-bake prefixes (like `"},\n  {\"k0\": "`), and use frozen 256-byte `grow.u8` lookup tables (`SAFE_PLAIN`, `FIRST_CLS`) to turn multi-branch byte classification into 1 load.
8. **Avoid `==` / `!=` on `grow`s for identity checks.**
   In Quartz, `==`/`!=` on `grow` performs **deep structural equality (`GENERIC2`)**, not pointer identity. Never write `st.R != old_R` or `callee.upvs == st.upvs` in a hot handler—assign directly or compare integer/tag fields.
9. **Keep hot loop logic inside the cycle or small inlineable helpers (`LOC_VOBJ`), and `@.freeze` callback plans.**
   Non-escaping small table allocations inside LBBV stay virtualized (`LOC_VOBJ`) and cost zero GC. Storing pipeline callbacks in a `@.freeze` table (`plan = @.freeze [ pred = ..., map = ... ]`) lets LBBV fold and inline known closures (with GC pinning) directly inside the cycle; use `loadstring` staging when you need arbitrary schema-specialized codegen or AoS-to-SoA structural layout transforms.
10. **Verify compilation with `--uops --stats` and benchmark against `--no-cycle` / `--profile-uops`.**
    ```bash
    ./quartz --uops --stats examples/metatrace.qz
    ./quartz --no-cycle examples/metatrace.qz
    ./quartz --tier=interp --stats examples/metatrace.qz
    ```
    Confirm `pe loops >= 1`, verify `cycle` speedups against `--no-cycle`, and ensure zero unexpected `GUARD_EQ_K` / `LOAD_FP_STORE_FP` / `GENERIC2` instructions appear inside hot traces in `--profile-uops`.

---

## 7. Metatracing vs. Version-Cycle Tracing ([lib/vtrace.qz](lib/vtrace.qz)) vs. Staging ([lib/staged.qz](lib/staged.qz))

Metatracing, version-cycle tracing, and `loadstring` staging complement each other (see **[VTRACE_GUIDE.md §6](VTRACE_GUIDE.md#6-choosing-between-libvtrace-interpret-metatracing-and-libstaged)** for full side-by-side blueprints):

| Approach | What it eliminates | Cold compile cost | Measured payoff | Use it when… |
| --- | --- | ---: | --- | --- |
| **Plain Quartz (LBBV)** | Type checks, shape checks, boxing, small calls, local non-escape allocs | ~0 ms | Baseline (AWFY 1.91× JIT / 2.00× AOT vs LuaJIT at scale 10) | Regular application code and polymorphic object graphs. |
| **Metatracing** (`@.freeze` + `@.interpret` + `@.stable`) | **Interpreter dispatch**, `@.freeze` table closures & plan lookups, loop frame-slot / `LHeap` homing, dead stores/copies | ~1–11 ms | **5–93×** (`wasm` up to 23.7×, `lua55_meta`, `metatrace`, `csv2json` 134.6 MB/s, `codec` 498 MB/s) | Production VM/FSM/parser needing sub-10 ms warmup, `--tier=interp`, or `.qbin` AOT / standalone `qvm`. |
| **Version-Cycle Tracing** ([lib/vtrace.qz](lib/vtrace.qz) -> `@.loadstring`) | Dispatch, **virtual stacks (`sp`/`rp`, `bt`/`cs`)**, `pack_flat`/`F_*` opcodes, type tags (`v.guard`), nested loops & DAGs | 20–250 ms | **1.0× native Quartz** (`forth_vtrace` `54.8 ms` sieve vs `79.9 ms` `forth_direct`; `qpeg_vtrace` `229 MB/s` JSON validator) | Pure-Quartz JITs, stack languages, recursive parsers (`entry_cell_with` + `fuse_entry`), or custom abstract semantics with zero C/VM hooks ([VTRACE_GUIDE.md](VTRACE_GUIDE.md)). |
| **Staging** (`loadstring` / [lib/staged.qz](lib/staged.qz)) | **AoS→SoA layout reshaping** & multi-stage compile-time code specialization | 10–50 ms (parse + lower + PE) | **30–75×** (`Q1` 1.7 ms vs 9.0 ms meta; `Q2–Q4` 1.8–4.5 ms vs 108–133 ms meta) | Hot queries need AoS→SoA memory reorganization or bespoke multi-kernel fusion across long-running datasets. |

**Rule of thumb:**
- Use **metatracing** (`@.freeze` + `@.interpret`) when *"my program is an interpreter, parser, state machine, or pipeline that should also run fast in `--tier=interp` or `.qbin` AOT with tiny warmup."*
- Use **`lib.vtrace`** ([VTRACE_GUIDE.md](VTRACE_GUIDE.md)) when *"I want to model virtual stacks, custom compile-time `v.fact`s, `v.guard` type paths, or native-stack recursion directly in pure Quartz."*
- Use **`lib.staged`** when *"I need structural AoS→SoA layout transformation or compile-time multi-stage code generation over long-lived schemas."*
