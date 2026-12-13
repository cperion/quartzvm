# Version Cycles & Metatracing in QuartzVM

QuartzVM compiles programs through two transitions:

1. **Transition 1 — Static Partial Evaluation (`vm/sym/`):** specializes a guest interpreter against a *known* guest program ahead of time (First Futamura Projection).
2. **Transition 2 — Runtime Code Generation (`vm/jit/`):** compiles residual wordcode into a unified micro-op stream (`UOP_*`) executed either as direct-threaded words (**Tier 1**, `--tier=interp`) or copy-and-patched native x86-64 stencils (**Tier 0**, `--tier=jit` — literally Tier 1 minus `jmpq *(%r13)` dispatch between micro-ops).

QuartzVM implements **Trie-Leaf Multi-Path SCC Version Cycles** and **Metatracing** natively inside LBBV — **zero second IR, zero trace recording buffer, zero second partial evaluator, zero deoptimizer, and 100% Tier-0 / Tier-1 parity**:

```text
Transition 1 (Static PE — vm/sym/)
  └─ Known guest program ahead of time (Futamura 1; skips RF_GENERIC on `@.jit_merge` loops)
                 │
                 ▼
Transition 2a (Single-Block LBBV CFG — vm/jit/, CompileMode = CM_LAZY / RK_NONE)
  ├─ Lazy VEntry graph connected by next_fall / next_taken pointers
  ├─ Hot edge tick: UOP_LOOP_TICK on StubInfo.aux_val (CYCLE_HOT_THRESH = 8)
  └─ Guest VM hooks: @.freeze (with GC-pinned closure fields) + @.jit_merge + @.promote -> GuardTree(GT_VAL) + VF_GREEN
                 │
                 ▼  (resolves into resolve_cycle on hot cycle-closing edge)
Transition 2b (Unified Region Engine — vm/jit/region.qz, CompileMode = CM_ANALYZE / CM_EMIT)
  ├─ Shares one CompileMode/RegionKind state machine (RK_UNIT for SBBV, RK_SCC for Version Cycles) & one `js_join`
  ├─ find_version_region_ex: forward + reverse BFS extracts the closed SCC (multi-path diamonds & loops)
  ├─ reg_analyze_and_emit:
  │    • Adaptive fixed-point stepping S_0 -> S_1 -> ... -> S* (up to 2 peels for green loops; collapses to 0 peels when S_0 fits S*)
  │    • Wave-1 / Wave-2 closed-world PE (reg_analyze_closed): promotes loop-carried scalars into LOC_REG & constant-indexed mutable grow[k] slots into RegGSlot registers
  │    • Straight-line RK_SCC cycles feed `g_jit.vrec[]` -> `vec_try_emit` (AVX2 + FMA vectorization)
  ├─ Attaches compiled RegLeaf to V_0.leaves (up to REG_MAX_LEAVES = 4); never mutates V_0's entry
  └─ Emits strictly via compile() + emit_at() -> Tier 0 (--tier=jit) & Tier 1 (--tier=interp) parity
```

---

## 1. Version-Cycle Region Compilation (0 Hints for Quartz Loops)

Instead of flattening one linear path or rebuilding a separate optimizer, **a compiled cycle is a closed multi-path SCC in LBBV's existing `VEntry` graph, re-analyzed and emitted as a single contiguous region by [`compile()`](vm/jit/ops.qz) itself.**

Because LBBV has already discovered types, shapes, inlined calls, virtual objects, and superinstruction fusion (`ubuf`) along the graph, widening compilation to the closed SCC lets `compile()`'s own symbolic execution and residual emitter automatically perform cross-block constant folding, duplicate guard elimination, register promotion (`LOC_REG`), virtual object preservation (`LOC_VOBJ` / `LOC_VVIEW`), and cross-block `ubuf` fusion.

### 1.1 Cycle-Closing Detection & Per-Edge Ticks (`vm/jit/ctx.qz`, `vm/jit/emit.qz`, `vm/jit/inline.qz`, `vm/jit/region.qz`)

- **Live version graph links:** every `VEntry` stores `next_fall`, `next_taken: ptr void`, plus `leaves: ptr RegLeaf` and `nleaves: u8`. When `resolve_shared` resolves an edge onto an existing or newly created `VEntry`, it links `si.src_ve`'s outgoing edge *before* calling `compile()` so newly compiled closing blocks immediately see the cycle they just completed.
- **Exact cycle-closing predicate (`reg_edge_can_tick`):**
  - `reg_can_tick_ve` checks `VE_IS_VEC == 0`, `EMIT_REAL`, `qbin_is_recording() == 0`, `jit_nocycle == 0`, `jit_nofacts == 0`, `jit_profile == 0`, `g_multithreaded == 0`, and `is_lazy() != 0` (`compile_mode == CM_LAZY`, unified across both SBBV `RK_UNIT` and SCC `RK_SCC` regions).
  - `ve_closes_cycle(ve, cur_ve)` runs a bounded `REG_MAX_NODES` (`64`) BFS over `next_fall`/`next_taken` from `ve` back to `cur_ve` to verify that `(cur_ve -> ve)` closes a cycle through at least one bytecode loop header (`proto.leader[pc] == 2`).
  - `reg_edge_can_tick` permits edges targeting non-header (`leader != 2`) blocks only when `has_any_green(js) != 0`, catching green-`pc` VM merges without ticking ordinary non-green branch merges.
  - Wired across [`emit.qz`](vm/jit/emit.qz) (`jump_to_prepared`, `jump_to_dir`, `advance_branch_state`, `branch_ex`, `reg_emit_offregion_jump`), [`inline.qz`](vm/jit/inline.qz) (`return_edge`), and [`rt.qz`](vm/jit/rt.qz) (`resolve_shared`, `jit_resolve`).
- **Per-edge saturating counter (`emit_tick_stub`):** when a cycle-closing edge hits an existing `VEntry`, it emits `UOP_LOOP_TICK` pointing `K64()` directly at that edge's own `StubInfo.aux_val` (`uint16_t` saturating counter, threshold `CYCLE_HOT_THRESH = 8`), with `csi.vhead = target_ve` and `csi.fallback = target_ve.code`. On threshold, `H_BAIL` enters `resolve_cycle`.

### 1.2 Multi-Path SCC Extraction & Trie-Leaf Caching (`find_version_region_ex`, `resolve_cycle`)

- **Closed SCC extraction (`find_version_region_ex` in [`vm/jit/region.qz`](vm/jit/region.qz)):**
  1. Forward BFS from `v0` over `next_fall`/`next_taken` collects reachable `VEntry` nodes up to `max_nodes`.
  2. Reverse BFS keeps only nodes that can reach `v0` again — yielding the true **multi-path SCC** rather than a 1D trace, so internal branches and diamonds remain inside the region.
  3. If `v0` itself has `leader != 2` (for example a green VM merge reached at loop backedge), extraction adopts the enclosing `leader == 2` header in the same `(proto, idepth)` as `nodes[0]`, then orders reachable nodes in reverse postorder (`reg_build_rpo`).
- **Leaf reuse & trie attachment (`resolve_cycle` in [`vm/jit/region.qz`](vm/jit/region.qz)):**
  - First walks `v0.leaves` checking `js_fits(seed_js, lf.snap)`; on a hit, emits at most a tiny adapter (`emit_edge_reconcile`) and jumps straight into `lf.code` without recompiling.
  - Otherwise tries nested extraction `(allow_nested = 1, REG_NEST_MAX_NODES = 24)` first, falling back to non-nested extraction `(allow_nested = 0, REG_MAX_NODES = 64)` if needed.
  - Prepends a new `RegLeaf` (`code`, `snap`) onto `v0.leaves` (up to `REG_MAX_LEAVES = 4`) and patches **only the closing edge's `H_BAIL` sites** to the compiled leaf — `v0.code` is never overwritten, preserving cold callers and allowing context-specialized leaves per entry path.
  - If region compilation fails or aborts, `v0.nleaves` advances toward the `REG_MAX_LEAVES` cap (immediately capping non-green heads with 0 leaves) and falls back cleanly to `si.fallback`.

### 1.3 Pure-PE Analysis, Wave-2 `LOC_REG` / `RegGSlot` Promotion & Adaptive Fixed-Point Stepping

In [`vm/jit/region.qz`](vm/jit/region.qz) and [`vm/jit/emit.qz`](vm/jit/emit.qz):

1. **Adaptive Pure-PE fixed-point stepping (`reg_analyze_and_emit` + `reg_step_once`):**
   - For green regions (`has_any_green(seed_js) != 0`), steps the abstract state through the full SCC in `EMIT_DISCARD` / `CM_ANALYZE` (`RK_SCC`, `peel_mode = 1`): `S_0 -> S_1 -> ...`, up to 2 peels, tracking the converged backedge snapshot in `g_reg.back_js`.
   - Stops early once `S_p` and `back_js` mutually fit (`js_fits` in both directions) and no local needs register promotion (`cycle_has_promoted_local == 0`).
2. **Closed-world Wave-1 / Wave-2 analysis (`reg_analyze_closed`) + `RegGSlot` scalar replacement:**
   - Propagates states in worklist order across internal SCC edges (`reg_run_worklist`), widening at internal merges via the single shared `js_join` (`is_scc = 1`) up to `REG_MAX_ROUNDS = 6` (`REG_MAX_NODES = 64`). `vm/jit/sbbv.qz` shares the exact same `js_join` (`is_scc = 0`) for `RK_UNIT` regions.
   - **Wave-1 -> Wave-2 promotion:** when `nodes[0]` sees loop-carried scalar `LOC_FP` locals eligible for free GPR/XMM slots (`cycle_has_promoted_local`), Wave 1 promotes `nodes[0]` to `LOC_REG` and Wave 2 resets `nodes[1..n-1]` and re-propagates cleanly so internal blocks carry zero stale `LOAD_FP`/`STORE_FP` spills.
   - **`RegGSlot` automatic `grow[const_k]` promotion:** constant-indexed mutable `grow.i32` / `grow.f64` / `grow.val` elements (`MAX_GSLOTS = 8`) discovered in closed `RK_SCC` regions (without aliasing or dynamic-index reads on mutated instances) are tagged on `seed_js` before `orig_seed` cloning and promoted into hardware GPR/XMM homes inside `JitState.gs[]`. Warm cycle headers mark all `written` gslots dirty (`gs_dirty`) so off-region exits, direct calls/returns, FFI boundaries, and guard-bail flush trampolines (`reg_emit_bail_flush_tramp`) always flush modified registers back to the `grow`.
3. **Zero-peel collapse, straight-line cycle vectorization & emission (`reg_emit_current_pass`):**
   - Any leading peels that already satisfy the warm fixed-point head (`js_fits(steps[p], warm_head)`) are collapsed back to `npeels = 0`, so ordinary loops (`loop`, `dbl`, `csv2json`, AWFY) emit **0 peel bytes** — just an optional entry adapter (`needs_edge_reconcile`) into the tight SCC body.
   - Straight-line cyclic `RK_SCC` regions (`reg_is_linear_vec_cycle`: single loop header with `rpo[0] -> ... -> rpo[n-1] -> rpo[0]`) feed `g_jit.vrec[]` straight into `vec_try_emit` ([`vm/jit/vec.qz`](vm/jit/vec.qz)), unlocking AVX2 + FMA directly on metatraced interpreter loops.
   - Emits RPO blocks in `CM_EMIT` / `RK_SCC` mode through `compile()`, patching internal branches via `g_reg.fixups` (`REG_MAX_FIXUPS = 512`) and leaving every off-cycle arm and runtime guard as a standard zero-deopt LBBV edge (`reg_emit_offregion_jump`).

---

## 2. Guest-VM Metatracing (`@.freeze`, `@.jit_merge`, `@.promote`)

No syntax, parser, lowering, or `.qasm` changes are needed; the builtins register via [`vm/rt/control.qz`](vm/rt/control.qz), [`vm/spec/abi.qz`](vm/spec/abi.qz), and [`vm/jit/ops.qz`](vm/jit/ops.qz):

| Builtin | Role in Transition-1 PE / SBBV / Generic Code | Role in Version-Cycle LBBV |
|---|---|---|
| *(none)* | Runs normally | Ordinary multi-block Quartz loops auto-form Version Cycles & promote `LOC_REG` with **0 hints** |
| **`@.freeze x`** | Sets `OF_SEALED` (+ `GROW_AUX_SEALED = 0x80000000u` on `ObjGrow`); constant-folds `x[k]`, `x.len`, `x.field` in Transition-1 PE too | Constant-folds frozen bytecode/table reads (including GC-pinned closures stored in frozen tables) & lengths in `compile()` with **0 guards** |
| **`@.jit_merge(key)`** *(1 arg `pc`, or 2 args `(code, pc)`)* | Identity; zero extra versions | Promotes pinnable arguments immediately via `GuardTree(GT_VAL)` to `LOC_CONST \| VF_GREEN`, surviving loop backedges (`generalize_backedge_consts`) uncapped while arena space remains |
| **`@.promote x`** | Identity | Guards `x == val` once via bit-splitting `GuardTree(GT_VAL)` (up to `GTREE_MAX = 32` keys per node, chained) and pins `val` for GC (`gc_pin_val`) |

### How Guest Loops Compile in Practice

```quartz
fun run_vm(raw_code, regs) =
  let code = @.freeze raw_code
  var pc = @.jit_merge 0
  for true do
    pc = @.jit_merge(code, pc)
    let op = code[pc]
    if op == OP_ADD then
      regs[code[pc + 1]] = regs[code[pc + 2]] + regs[code[pc + 3]]
      pc = pc + 4
    else if op == OP_JNZ then
      if regs[code[pc + 1]] != 0 then pc = code[pc + 2] else pc = pc + 3 end
    else if op == OP_HALT then
      return regs[0]
    end
  end
end
```

1. **Green propagation (`VF_GREEN`):** `var pc = @.jit_merge 0` and `@.jit_merge(code, pc)` promote `(code, pc)` to `LOC_CONST | VF_GREEN`. Constant integer arithmetic (`pc + 4`, `code[pc + 2]`) preserves `VF_GREEN`, and backedge generalization (`generalize_backedge_consts`) preserves `VF_GREEN` values instead of dropping them to dynamic registers.
2. **PE folding per instruction:** inside `compile()`, `code` is frozen and `pc` is `LOC_CONST`, so `code[pc]`, operands, and the dispatch tree vanish completely. Dynamic jump targets (e.g., `RETURN` addresses or popped backtrack entries) route through `GuardTree(GT_VAL)` back into specialized green `VEntry` blocks.
3. **Version-Cycle closing:** once an edge returns through the guest loop reaching `CYCLE_HOT_THRESH = 8`, `resolve_cycle` extracts the closed multi-path SCC across all hot guest basic blocks, performs Wave-2 `LOC_REG` scalar promotion and adaptive fixed-point stepping (0–2 peels), keeps non-escaping loop allocations virtual (`LOC_VOBJ`), and emits one residual loop region with zero deoptimization scaffolding.

*(Green-specialized versions are excluded from `vcount`/`jit_cap` and helper occurrence exhaustion in `inl_cnt`, so large guest programs do not degrade into generic loops mid-trace unless the code arena itself fills.)*

---

## 3. Soundness, GC Safety & Tier-0 / Tier-1 Parity

### 3.1 Centralized `@.freeze` Enforcement (`OF_SEALED` + `GROW_AUX_SEALED`)

- Freezing sets `OF_SEALED` in `ObjHeader.flags` (on `ObjGrow`, `string`, or `ObjTable`) and `GROW_AUX_SEALED = 0x80000000u` in `ObjGrow.h.aux`:
  - Existing `GROW_SET_*` / `GROW_PUSH_*` shape guards check exact `h.aux`, so unsealed code automatically misses on frozen arrays at zero cost on mutable arrays.
  - [`vm/rt/ffi.qz`](vm/rt/ffi.qz) masks `(aux & 0x7fffffffu) >> 8` when decoding class/cstruct IDs; [`vm/jit/qbin.qz`](vm/jit/qbin.qz) preserves the sealed bit across `.qbin` interning.
  - Freezing `grow.raw` / C-arrays or arrays with active raw `cptr` borrows is rejected.
- Every grow mutation path checks [`grow_check_mut`](vm/rt/grow.qz) (across `vm/rt/grow.qz` and `vm/rt/io.qz`), trapping immediately on writes/resizes/clears of sealed arrays.
- In [`vm/jit/ops.qz`](vm/jit/ops.qz), element stores, `gpush_slots`, and `setf` require `(aux & GROW_AUX_SEALED) == 0` and unsealed tables before emitting mutable fast paths.

### 3.2 GC Safety

- **No scope pointers as trace constants:** [`jit_may_pin_val`](vm/jit/ctx.qz) rejects `OF_S0 | OF_S1` pointers so transient scope-allocated objects are never embedded as green/constant `K64` trace literals.
- **Pinned heap constants (`gc_pin_val`):** every heap `Val` embedded as `K64` in specialized constants (including closures fetched from `@.freeze` tables in `getf`) or `GuardTree(GT_VAL)` splits is pinned in `g_jit.pins` and scanned during collection via `g_gc_extra_roots` in [`vm/rt/gc.qz`](vm/rt/gc.qz).
- **Stage-1 `@.jit_merge` pass-through & `RF_GENERIC` phi-bloat guard (`vm/sym/ops.qz`, `vm/sym/unit.qz`):** `proto_has_jit_merge` routes `@.jit_merge` dispatch loops directly as `RF_GENERIC` across `enter`, `emit_widened_call`, `do_call`, and `eval_rf`. Additionally, `eval_rf` rolls back `RF_GENERIC` rewriting (`r.skip = 1`) whenever Stage-1 PE both increases stack-slot locals (`r.max_loc > q.nlocals`) and emits `>= proto_count_ops q` instructions — eliminating `LOAD_FP_STORE_FP` phi bloat while keeping real PE folds, `RF_MAIN`, `RF_SPEC`, and `@check` intact.

### 3.3 Tier-0 / Tier-1 Parity ([`vm/gen/semantics.qz`](vm/gen/semantics.qz), [`vm/jit/state.qz`](vm/jit/state.qz), [`vm/jit/rt.qz`](vm/jit/rt.qz))

- **Two shared micro-op templates** compiled identically into both `st_jit_*.o` (Tier 0) and `st_int_*.o` (Tier 1):
  - `UOP_LOOP_TICK`: increments `*(uint16_t*)K64()` (`StubInfo.aux_val`) and calls `BAIL()` at threshold `AU` (`CYCLE_HOT_THRESH = 8`).
  - `UOP_TEST_VAL_BIT`: `if (($D & K64()) != 0ull) BAIL(); NEXT();` — bit-splitting `GuardTree(GT_VAL)` node paired with `GUARD_EQ_K`.
- **Parity support:** `GuardTree` (`emit_shape_guard` / `emit_gtree_node`) runs on both `--tier=jit` and `--tier=interp`, with [`emit_gtree_node`](vm/jit/rt.qz) scanning `g_jit.sites[0..nsites-1]` for `sym == H_BAIL`.

---

## 4. Verification & Measured Impact

### Correctness Gates

- `make -j$(nproc) test` (`1736` passed, `0` failed — includes `tests/t156_unified_region.qz`)
- `./tests/pe/run.sh` (`14` passed, `0` failed checks)
- `make test-embed` (all checks passed)
- `make verify-fixpoint` (`verify-fixpoint OK`)
- `GC_STRESS=1 ./tests/run.sh tests/t113_*.qz tests/t120_*.qz tests/t136_*.qz tests/t152_*.qz tests/t154_*.qz tests/t155_lua55_meta.qz tests/t156_unified_region.qz` (`132` passed, `0` failed)
- `./quartz examples/lua55_meta.qz --self-test` (`6/6` in both default `--pe` and `--no-pe`)
- `./quartz --stats tests/t156_unified_region.qz` (`6 vec loops`, `9 version cycles`, `0 left early`, `4 guard trees`, `8 promotes`)
- Standalone 50M-iter constant-indexed `grow.i32` VM loop (`RegGSlot`): **`88 ms`** (`0 left early`) vs `548 ms` `--no-cycle` (**6.2× speedup**)

### Measured Wall-Time Parity (`--pe` vs `--no-pe`, `examples/lua55_meta.qz`)

With `vm/sym/{ops,unit}.qz` routing `@.jit_merge` dispatch loops directly as `RF_GENERIC` and rolling back `RF_GENERIC` phi bloat, default `--pe` and `--pe-budget=1` match `--no-pe` wall time across all 6 benchmarks (`./quartz --time`): `loop` (`0.154 s` vs `0.154 s`), `dbl` (`0.245 s` vs `0.245 s`), `field` (`0.082 s` vs `0.084 s`, `0` hot `LOAD_FP_STORE_FP` vs `1.9B` before), `alloc` (`0.017 s` vs `0.018 s`), `inline` (`0.181 s` vs `0.183 s`), `fib(32)` (`0.222 s` vs `0.224 s`).

### Measured Version-Cycle Payoff (`examples/lua55_meta.qz --no-pe --time`, best of 5 VM time)

| Benchmark | `--no-cycle` | Version Cycles (default) | Cycle Speedup | Official C Lua 5.5.1 |
|---|---:|---:|---:|---:|
| `loop` (100M int iters) | `378 ms` | **`65 ms`** (`1` cycle, `0` spills) | **5.8×** | `904.0 ms` |
| `dbl` (50M float iters) | `375 ms` | **`104 ms`** (`1` cycle) | **3.6×** | `669.5 ms` |
| `field` (50M field ops) | `236 ms` | **`35 ms`** (`1` cycle) | **6.7×** | `797.9 ms` |
| `alloc` (10M table allocs) | `47 ms` | **`7 ms`** (`1` cycle, `0` GC) | **6.7×** | `928.1 ms` |
| `inline` (100M Lua calls) | `1339 ms` | **`77 ms`** (`1` cycle) | **17.4×** | `2199.4 ms` |
| `fib(32)` (recursive calls) | `126 ms` | **`94 ms`** (`5` cycles) | **1.34×** | `122.7 ms` |

- On regular Quartz loops in AWFY (scale 10), Version Cycles speed up `nbody` from `0.393 s` (`--no-cycle`) to **`0.316 s`** (**1.24×**), with overall suite ratios of **1.91× JIT / 2.00× AOT vs LuaJIT**.
- On [`examples/csv2json.qz`](examples/csv2json.qz) (300k rows / 16.4 MB), metatracing already eliminates parser/schema dispatch overhead (`17` cycles, `0` peels): **`122.3 ms` (`134.6 MB/s`)** vs `123.5 ms` `--no-cycle`, **~8.4× faster than LuaJIT**.
