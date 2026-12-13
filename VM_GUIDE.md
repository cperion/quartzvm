# Everything Is a VM with a `pc`: Metatracing in Quartz

QuartzVM does **not** require a staging DSL, a user-space stencil compiler, or a separate tracing JIT to turn an interpreter into compiled machine code. You write an ordinary flat loop in plain Quartz and mark the parts that are static per trace (`code`, `pc`, or config) with three built-ins: **`@.freeze`**, **`@.jit_merge`**, and **`@.promote`**.

QuartzVM’s unified engine ([vm/jit/region.qz](vm/jit/region.qz)) specializes every reachable `(code, pc)` state, closes hot **Version Cycles** across guest instructions without indirect dispatch or deoptimization, promotes hot loop-carried locals (`LOC_REG`) and constant-indexed mutable `grow[k]` slots (`RegGSlot`) directly into host GPRs/XMMs, keeps non-escaping loop objects virtualized (`LOC_VOBJ`), feeds straight-line cycles directly into AVX2+FMA vectorization (`vec_try_emit`), and runs the exact same specialized result on **both** Tier 0 (`--jit`) and Tier 1 (`--tier=interp` / `--interp`).

> **Companion files**
> - **[examples/metatrace.qz](examples/metatrace.qz)** — Runnable 5-chapter tour (Bytecode VM, DFA Lexer, Query Pipeline, Frame FSM, Decision Tree): `./quartz examples/metatrace.qz` / `./quartz --tier=interp examples/metatrace.qz`
> - **[examples/lua55_meta.qz](examples/lua55_meta.qz)** — Complete Lua 5.5.1 `.luac` bytecode VM (`@.freeze` + `@.jit_merge` + `@.promote`, green trace-inlining, in-loop guest call stack)
> - **[examples/csv2json.qz](examples/csv2json.qz)** — RFC 4180 CSV → JSON converter designed from the JIT hooks outward as a 4-opcode schema bytecode VM (`134.6 MB/s`)
> - **[lib/qpeg.qz](lib/qpeg.qz)** & **[examples/qpeg.qz](examples/qpeg.qz)** — Real-world LPeg-style parser VM built purely on `@.freeze` + `@.jit_merge`
> - **[METATRACE.md](METATRACE.md)** — Architecture notes on the unified `Region` engine, Trie-Leaf Multi-Path SCC Version Cycles, Wave-2 `LOC_REG` & `RegGSlot` promotion, adaptive fixed-point stepping, straight-line cycle vectorization, `LOC_VOBJ`, `GuardTree(GT_VAL)`, and green propagation

---

## 1. The Three Built-ins

| Built-in | Purpose | What it guarantees to LBBV |
| --- | --- | --- |
| `@.freeze x` | Seal a `grow` (`u8`/`u16`/`u32`/`i32`/`i64`/`f64`/`val`), `string`, or `table` against mutation | Every constant-index read `x[k]`, `x.len`, or `x.field` folds to a constant — including GC-pinned closures stored in frozen tables (`getf` pins via `gc_pin_val` when `jit_may_pin_val` holds) — and enforces immutability at runtime: any write traps. `grow.raw` / C-arrays are rejected. |
| `@.jit_merge pc` / `@.jit_merge(code, pc)` | Place at loop entry, on the loop header (`for true do ... end`), and on jump targets | Promotes `code` and `pc` into version keys (`VF_GREEN` on every pinnable argument) so every reachable `(code, pc)` gets its own specialized compiled block without loop backedge generalization. Zero cap as long as arena space remains. |
| `@.promote x` | Speculate on a runtime value anywhere (outside or inside a dispatch loop) | Guards `x == val` once via a bit-splitting `GuardTree(GT_VAL)` (chaining in chunks of `GTREE_MAX = 32`), pinning `val` for GC and turning `x` into a compile-time constant in the specialized continuation. |

*(Note: when you only assign a 1-arg or 2-arg constant/value at loop entry, `var pc = @.jit_merge 0` or `var pc = @.jit_merge pc_in` returns the argument tagged `VF_GREEN`, so `pc` already carries `VF_GREEN` into iteration 0.)*

---

## 2. How It Works Under the Hood

When you structure an interpreter loop like:

```quartz
fun run(code, pc_in: int) =
  var proto = @.jit_merge code
  var pc    = @.jit_merge pc_in
  for true do
    pc = @.jit_merge(proto, pc)
    let op = proto.code[pc]
    ...
  end
end
```

1. **Green propagation (`VF_GREEN`):** Both `proto` and `pc` retain `LOC_CONST | VF_GREEN` across host loop backedges (whereas ordinary loop variables generalize to registers/stack slots at loop headers).
2. **Pure Partial Evaluation (PE) folding:** Because `proto` is `@.freeze` and `pc` is `LOC_CONST`, `proto.code[pc]`, operands, constant-pool loads `proto.ks[...]`, and the entire `if op == ... else if ...` dispatch ladder fold away to **0 micro-ops**. Only the body of that single guest opcode remains.
3. **Trie-Leaf Multi-Path SCC Version Cycles (`CYCLE_HOT_THRESH = 8`):** Once a hot edge back through the loop reaches threshold, LBBV extracts the full closed multi-path SCC across hot guest blocks and branches, recompiling it as one contiguous trace leaf attached to the loop head (`V_0.leaves`, up to `REG_MAX_LEAVES = 4`, without overwriting `V_0` for cold callers):
   - **Direct hardware branches** across consecutive guest instructions and internal diamonds (zero dispatch tax, zero deoptimizer, zero-deopt off-cycle LBBV exits).
   - **Wave-2 `LOC_REG` & `RegGSlot` promotion:** Closed-world Wave-1 analysis promotes hot loop-carried locals at `V_0` into hardware GPRs/XMMs (`LOC_REG`), Wave-2 re-propagation removes stale `LOAD_FP`/`STORE_FP` spills across the entire cycle, and `RegGSlot` promotes constant-indexed mutable `grow.i32`/`grow.f64`/`grow.val` elements (`MAX_GSLOTS = 8`) directly into GPRs/XMMs across closed cycles (flushing cleanly at off-region exits, calls, FFI, and guard bails).
   - **Loop-scoped non-escape (`LOC_VOBJ`):** Non-escaping per-iteration table allocations stay virtualized across the cycle and materialize lazily only on cold side exits (`lua55_meta.qz` runs `alloc` in `7 ms` `--time` with `0` GC collections).
   - **Linear-cycle AVX2+FMA vectorization:** Straight-line cyclic `RK_SCC` loops (`rpo[0] -> ... -> rpo[n-1] -> rpo[0]`) feed `g_jit.vrec[]` into `vec_try_emit` ([vm/jit/vec.qz](vm/jit/vec.qz)), unlocking SIMD reductions and array kernels directly in metatraced loops without `loadstring`.
   - **Adaptive Pure-PE fixed-point stepping (`S_0 -> S_1 -> ... -> S*`):** Steps through up to 2 peels only when iteration 1 discovers strictly sharper shapes/`KField`/`LOC_VOBJ` facts for green loops, and collapses leading peels back to **`0` peels** whenever `S_0` already fits the warm fixed point `S*`.
4. **Chained `GuardTree(GT_VAL)` for dynamic targets:** When `pc` comes from memory (`RETURN`, backtrack pop, indirect branch) or multiple frozen programs share one loop, LBBV builds an adaptive bit-splitting `GuardTree` (`TEST_VAL_BIT`) routing dynamic values straight back into specialized green versions.
5. **Default `--pe` compatibility:** Stage-1 PE ([vm/sym/ops.qz](vm/sym/ops.qz) `enter` + [vm/sym/unit.qz](vm/sym/unit.qz) `eval_rf`) routes `@.jit_merge` functions directly as `RF_GENERIC` without `RF_SPEC` or `RF_GENERIC` rewriting, so metatraced VM loops run at full speed under default `./quartz` without `--no-pe`.

---

## 3. Core Mindset: Design *From* the JIT Hooks Outward

Do not write an imperative loop with extra bookkeeping flags and try to plug `@.freeze` / `@.jit_merge` in afterwards. Ask: **"What minimal frozen program describes this problem, and what 1–2 variables make a small cyclic `pc`?"**

### Case Study: CSV → JSON as a 4-Opcode Bytecode VM ([examples/csv2json.qz](examples/csv2json.qz))

An imperative CSV reader carries mutable `col`, `ncols`, `rows`, `line`, `if col == 0`, `if rows == 0`, and trailing-comma-at-EOF checks on every field.

Designed **from the JIT hooks outward**, row 1 of the CSV compiles once into a **frozen 4-opcode bytecode program** (`OP_PUTK`, `OP_COMMA`, `OP_EOL`, `OP_PUTK_JMP`) with pre-baked frozen JSON key prefixes (`"},\n  {\"<key>\": "`, `", \"<key>\": "`):

```quartz
fun run_csv_vm(prog_in, s: str, start: int, n: int, out) =
  let p = @.jit_merge prog_in
  var pc = @.jit_merge 0
  var i = start
  for true do
    pc = @.jit_merge(p, pc)
    let op = p.ops[pc]
    if op == OP_PUTK then
      out:put (p.ks[pc]); pc = pc + 1
    else if op == OP_PUTK_JMP then
      out:put (p.ks[pc]); pc = @.jit_merge 1
    else if op == OP_COMMA then
      i = emit_field(out, s, i, n)
      if i < n and s[i] == 44 then i = i + 1; pc = pc + 1
      else fail_expect_comma(s, i, n, p.arg[pc], p.ncols) end
    else -- OP_EOL
      i = emit_field(out, s, i, n)
      if i >= n then return nil end
      ...
      pc = @.jit_merge (p.arg[pc])
    end
  end
end
```

- **Every row condition vanishes at compile time:** `col`, `ncols`, `rows`, and `line` disappear from the hot loop completely (`count_line` only runs on cold parse errors).
- **2× smaller compiled code, zero peels, 8.4× faster than LuaJIT:** `440` versions / `5,445` words / `3.22 ms` compile time vs `1,100` versions / `8,056` words / `6.65 ms` for the hand-tuned imperative loop — closing `17` Version Cycles (`0` left early, `0` peels) and reaching **`122.3 ms` (`134.6 MB/s`)** `--no-pe` (`124.5 ms` / `132.2 MB/s` default) on 300k rows (16.4 MB), **~8.4× faster than LuaJIT** (`1026.4 ms`).

---

## 4. Observed Performance

### Full Language VM: Lua 5.5.1 `.luac` Interpreter ([examples/lua55_meta.qz](examples/lua55_meta.qz))

Pure Quartz bytecode VM decoding official Lua 5.5.1 `.luac` chunks with `@.freeze` + `@.jit_merge` + `@.promote`, running 5 pinned registers (`reg0..reg4`), 1-level green trace-inlining, and an explicit in-loop guest call stack (`--no-pe --time`, best of 5 VM time) — beating official C Lua 5.5.1 across **all 6** benchmarks and showing where Version Cycles pay off (`--no-cycle` vs default on the same build):

| Benchmark | Official C Lua 5.5.1 | `lua55_meta` `--no-cycle` | `lua55_meta` JIT (`--time`) | Cycle Gain | Notes |
| --- | ---: | ---: | ---: | ---: | --- |
| `loop` (100M int) | `904.0 ms` | `378 ms` | **`65 ms`** (**13.9×** vs C) | **5.8×** | `1` cycle, `0` FP loads/stores |
| `dbl` (50M float) | `669.5 ms` | `375 ms` | **`104 ms`** (**6.4×** vs C) | **3.6×** | Float regs unboxed in `LOC_REG` |
| `field` (50M field) | `797.9 ms` | `236 ms` | **`35 ms`** (**22.8×** vs C) | **6.7×** | Table field IC inside cycle |
| `alloc` (10M alloc) | `928.1 ms` | `47 ms` | **`7 ms`** (**132×** vs C) | **6.7×** | `0` GC collections (`LOC_VOBJ`) |
| `inline` (100M calls) | `2199.4 ms` | `1339 ms` | **`77 ms`** (**28.6×** vs C) | **17.4×** | Leaf Lua call folded into cycle |
| `fib(32)` | `122.7 ms` | `126 ms` | **`94 ms`** (**1.3×** vs C) | **1.34×** | `5` cycles, in-loop call stack |

**Where Version Cycles pay off:** loops whose body executes inside the closed SCC (`lua55_meta`: **3.6×–17.4×** over `--no-cycle`; AWFY `nbody`: **1.24×**, `0.393 s` -> `0.316 s`) capture cross-block register promotion, virtual objects, and duplicate-guard elimination across iterations. Workloads where `@.freeze` + `@.jit_merge` already eliminated dispatch and almost all time sits inside a separate non-inlined helper (such as `emit_field` in `csv2json`: `122.3 ms` vs `123.5 ms` `--no-cycle`) gain their speedup directly from the `@` hooks.

### 18M-op Register Bytecode VM (`10,000 × 600` nested loop, `--no-pe`, best of 5)

| Engine | Best time | Throughput | Speedup vs baseline |
| --- | ---: | ---: | ---: |
| **Quartz JIT (`@.freeze` + `@.jit_merge`)** | **33.0 ms** | **545 M ops/s** | **5.48×** (9.1× LuaJIT, 2.6× V8) |
| Quartz JIT (baseline, no hints) | 181.0 ms | 99 M ops/s | 1.0× |
| **Quartz `--tier=interp` (`@.freeze` + `@.jit_merge`)** | **108.0 ms** | **167 M ops/s** | **5.04×** (2.8× LuaJIT JIT, 6.1× LuaJIT `-joff`) |
| Quartz `--tier=interp` (baseline, no hints) | 544.0 ms | 33 M ops/s | 1.0× |

### LPeg-style PEG Parser VM ([lib/qpeg.qz](lib/qpeg.qz) on [examples/qpeg.qz](examples/qpeg.qz), 124 PEG ops on 11 KB JSON)

- **Tier 0 (`--jit`):** `23.6 ms` cold, **`1.0 ms` warm JSON parse** (`114.5×` `qpeg.interpret`), **`0.2 ms` JSON validator (~46.4 MB/s)**.
- **Tier 1 (`--tier=interp`):** **`2.5 ms` warm JSON parse** (`50.0×` `qpeg.interpret`), **`0.9 ms` JSON validator (~12.0 MB/s)**.

---

## 5. Five Structural Patterns ("Everything Is a VM with a `pc`")

All five patterns live as runnable, self-verifying code in **[examples/metatrace.qz](examples/metatrace.qz)**:

1. **Bytecode Interpreter (`pc` = flat `grow.i32` offset):** Freeze `code`, loop on `pc = @.jit_merge(code, pc)` with pre-scaled targets (`pc + 4`).
2. **DFA Lexer / Backtracking Parser (`pc` = state / grammar PC):** Freeze transition tables or PEG ops and merge on `(dfa, pc)`; even `RET` / backtrack stack pops re-enter green states via `GuardTree`.
3. **Data-Driven Query Pipeline (`pc` = plan step) / Schema Compiler ([examples/csv2json.qz](examples/csv2json.qz)):** Compile the header/query plan into frozen opcodes and reset `pc` at end-of-row.
4. **Protocol / Binary Frame State Machine (`pc` = state enum):** Even 1-arg `@.jit_merge st` turns a frame decoder (`P_TAG`, `P_SUM`, `P_XOR`) into specialized state handlers jumping directly to each other until EOF.
5. **Decision Trees & Config Routing (`pc` = node index + `@.promote`):** Freeze `[feat, thresh, left, right]` and add `let scale = @.promote scale_arg` outside the loop.

---

## 6. Ten Rules for Peak Metatracing Performance

1. **Keep the green IP cyclic and small — never promote a monotonic data cursor.**
   Promoting a schema/program/pattern `pc` (`0..2N` or `0..code.len`) closes into hot Version Cycles. Because green-tagged versions bypass `--cap`, promoting a monotonic input byte offset `i` (`0..16,000,000`) creates unbounded throwaway versions that never close a cycle and fill the JIT code arena.
2. **Tag green state *before* `for true do` and on jump targets.**
   Write `var proto = @.jit_merge proto_in` and `var pc = @.jit_merge pc_in` before entering `for true do`, and re-tag indirect jump targets loaded from memory (`pc = @.jit_merge (p.arg[pc])`). Pre-loop and indirect-target tagging preserves `VF_GREEN`, preventing `GUARD_EQ_K` inside the cycle and allowing `reg_edge_can_tick` to close cycles through green `leader != 2` VM merges as well as bytecode loop headers.
3. **Green return continuations fold calls straight into the caller's cycle.**
   To trace-inline helper calls (like [`examples/lua55_meta.qz`](examples/lua55_meta.qz)), keep `var ret_proto = @.jit_merge nil`, `var ret_pc = @.jit_merge (-1)`, `var ret_a = @.jit_merge (-1)` plus save locals `s0..s4`. On a leaf call, save caller locals, set `ret_*`, and jump to `(sub_p, @.jit_merge 0)`; on return, restore `s0..s4`, reset `ret_*` via `@.jit_merge`, and clear `s0..s4 = nil`. Materialize the virtual frame lazily **only** on cold exits (`ret_pc >= 0` folds away at PE time).
4. **Keep hot register arrays clean (constant indices auto-promote via `RegGSlot`).**
   Inside closed `RK_SCC` regions, non-aliasing constant-indexed mutable `grow.i32`/`grow.f64`/`grow.val` elements (`MAX_GSLOTS = 8`) auto-promote into hardware GPRs/XMMs (`RegGSlot`), flushing automatically on dynamic indices, calls, and exits; for extreme register windows exceeding 6–8 hot slots, flat scalar locals (`reg0..reg4`) remain available.
5. **Run metatraced VMs with default `--pe` (Stage-1 skips `@.jit_merge` dispatch loops and rolls back `RF_GENERIC` phi bloat).**
   [vm/sym/ops.qz](vm/sym/ops.qz) and [vm/sym/unit.qz](vm/sym/unit.qz) bypass both `RF_SPEC` specialization and `RF_GENERIC` bytecode rewriting on functions containing `@.jit_merge` (including tail calls), and revert `RF_GENERIC` rewriting whenever PE inflates stack-slot locals (`r.max_loc > q.nlocals`) without shrinking instruction count — keeping `regalloc.qz`'s register allocation intact for dense VM loops and helpers while still running full Transition-1 PE on `RF_MAIN`, `RF_SPEC`, and functions where PE folds code.
6. **Keep `pc`, `pos`, and accumulators as plain uncaptured locals.**
   Never capture `pc` or loop counters in inner nested closures (`fun do_fail () = ... pc = ...`); captured variables heap-box into upvalues and block `VF_GREEN` folding and `LOC_REG` promotion. Keep cold error paths as top-level helpers taking arguments.
7. **Pack instructions into flat frozen `grow.i32` / `grow.val` + pre-baked frozen strings/tables.**
   Pre-scale branch targets (`pc + STRIDE`), pre-bake prefixes (like `"},\n  {\"k0\": "`), and use frozen 256-byte `grow.u8` lookup tables (`SAFE_PLAIN`, `FIRST_CLS`) to turn multi-branch byte classification into 1 load.
8. **Avoid `==` / `!=` on `grow`s for identity checks.**
   In Quartz, `==`/`!=` on `grow` performs **deep structural equality (`GENERIC2`)**, not pointer identity. Never write `st.R != old_R` or `callee.upvs == st.upvs` in a hot handler—assign directly or compare integer/tag fields.
9. **Keep hot loop logic inside the cycle or small inlineable helpers (`LOC_VOBJ`), and `@.freeze` callback plans.**
   Non-escaping small table allocations inside a Version Cycle stay virtualized (`LOC_VOBJ`) and cost zero GC. Storing pipeline callbacks in a `@.freeze` table (`plan = @.freeze [ pred = ..., map = ... ]`) lets LBBV fold and inline known closures (with GC pinning) directly inside the cycle, and straight-line `grow.f64` cycles vectorize cleanly via `vec_try_emit`; use `loadstring` staging when you need arbitrary schema-specialized codegen or AoS-to-SoA structural layout transforms.
10. **Verify compilation with `--uops --stats` and benchmark against `--no-cycle` / `--profile-uops`.**
    ```bash
    ./quartz --uops --stats examples/metatrace.qz
    ./quartz --no-cycle examples/metatrace.qz
    ./quartz --tier=interp --stats examples/metatrace.qz
    ```
    Confirm `version cycles >= 1` (and `vec loops >= 1` for linear numeric cycles), verify `cycle` speedups against `--no-cycle`, and ensure zero unexpected `GUARD_EQ_K` / `LOAD_FP_STORE_FP` / `GENERIC2` instructions appear inside hot traces in `--profile-uops`.

---

## 7. Metatracing vs. `loadstring` Staging ([lib/staged.qz](lib/staged.qz))

Metatracing and `loadstring` staging complement each other:

| Approach | What it eliminates | Cold compile cost | Measured payoff | Use it when… |
| --- | --- | ---: | --- | --- |
| **Plain Quartz (LBBV)** | Type checks, shape checks, boxing, small calls, local non-escape allocs | ~0 ms | Baseline (AWFY 1.91× JIT / 2.00× AOT vs LuaJIT at scale 10) | Regular application code and polymorphic object graphs. |
| **Metatracing** (`@.freeze` + `@.jit_merge` + `@.promote`) | **Interpreter dispatch**, `@.freeze` table closures & plan lookups, cycle `LOC_REG`/`RegGSlot`/`LOC_VOBJ`, plus **AVX2+FMA** on straight-line `RK_SCC` loops | ~1–4 ms | **5–93×** (`lua55_meta`, `metatrace` 9.4→3.5 ms, `csv2json` 134.6 MB/s, `t156` vectorized cycles) | A data-driven VM/FSM/parser/pipeline whose hot loop runs over a green `pc` or frozen callback plan (even when schemas/programs change per input). |
| **Staging** (`loadstring` / [lib/staged.qz](lib/staged.qz)) | **AoS→SoA layout reshaping** & multi-stage compile-time code specialization | 10–50 ms (parse + lower + PE) | **30–75×** (`Q1` 1.7 ms vs 9.0 ms meta; `Q2–Q4` 1.8–4.5 ms vs 108–133 ms meta) | Hot queries need AoS→SoA memory reorganization or bespoke multi-kernel fusion across long-running datasets. |

**Rule of thumb:**
- Use **metatracing** when *"my program is an interpreter, parser, state machine, or pipeline over frozen structure or frozen closure tables—run a tiny loop over a green `pc` and let Version Cycles handle `LOC_REG`, `RegGSlot`, `LOC_VOBJ`, and linear-loop AVX2."*
- Use **`loadstring` / staging** when *"I need structural AoS→SoA layout transformation or compile-time multi-stage code generation over long-lived schemas."*
