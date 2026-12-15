# Version Cycles & Metatracing in QuartzVM

> **Historical design note:** Describes the pre-QIR-PE metatracing design (when `vm/sym/` and JIT `LOC_VOBJ` existed). For unified QIR PE + `L(W)` guarded cycle composition, see [QIR_PE.md](../architecture/QIR_PE.md) and [QIR_PE_REMEDIATION.md](QIR_PE_REMEDIATION.md).

QuartzVM previously compiled programs through two transitions:

1. **Transition 1 — Static Partial Evaluation (`vm/sym/`):** specializes a guest interpreter against a *known* guest program ahead of time (First Futamura Projection).
2. **Transition 2 — Runtime Code Generation (`vm/jit/`):** compiles residual wordcode into a unified micro-op stream (`UOP_*`) executed either as direct-threaded words (**Tier 1**, `--tier=interp`) or copy-and-patched native x86-64 stencils (**Tier 0**, `--tier=jit` — literally Tier 1 minus `jmpq *(%r13)` dispatch between micro-ops).

QuartzVM implements **Backward-Residual Loop Compilation** (`vm/jit/loop.qz`, full design in [`BACKWARD_RESIDUAL_LBBV.md`](BACKWARD_RESIDUAL_LBBV.md)) and **Metatracing** natively inside LBBV — **keeping forward LBBV (`CM_LAZY`) 100% lean (`LOC_FP` locals, lean `KField` shape-fact caching, zero forward `HSlot`s, zero `PeekObs`, zero 2.02 MB `RegCtx`, zero deoptimizer, and 100% Tier-0 / Tier-1 parity)**:

```text
Transition 1 (Static PE — vm/sym/)
  └─ Known guest program ahead of time (Futamura 1; skips RF_GENERIC on `@.interpret` & dynamic loops)
                 │
                 ▼
Transition 2a (Lean Forward LBBV — vm/jit/, CompileMode = CM_LAZY)
  ├─ Locals stay in canonical LOC_FP; lean KField shape-fact cache; LOC_VOBJ escape virtualization
  ├─ Records compact pre-fusion RecOp slices on VEntry only while a green value (@.interpret) is in the state
  ├─ Post-reconcile edge tick: emit_edge_to_ve reconciles to v0.snap, then ticks UOP_LOOP_TICK (one shared counter per header, threshold 8)
  └─ Guest VM hooks: @.freeze (with GC-pinned closure fields) + @.interpret + @.stable -> GuardTree(GT_VAL) + VF_GREEN
                 │
                 ▼  (resolves into resolve_cycle on hot cycle-closing edge; regs already == v0.snap)
Transition 2b (Backward-Residual Loop Compiler — vm/jit/loop.qz)
  ├─ loop_extract_dag: Reach_fwd(v0) ∩ Reach_bwd(v0) over recorded RecOp DAG + RPO + 64-bit dom/dom_back + inner-loop depth
  ├─ loop_pick_homes + loop_build + loop_discover_heap: depth-weighted GPR/XMM homes for hot frame slots & single-base-per-kind
  │    LHeap constant-index grow elements, hash-consed LVal value numbering, coercion cancellation, copy/plan forwarding (LA_FWD)
  ├─ loop_hoist + loop_hoist_pure + loop_demand: hoist invariant guards & pure ops, backward demand worklist from effects,
  │    exit snapshots, and header backedges (DK_IN / DK_LPHI / DK_PHI / DK_OP)
  ├─ loop_emit + loop_emit_trampolines:
  │    • Preheader (v0.cycle_code): hoisted guards (bails -> v0.code), home loads, VGUARD_BOUNDS_K + heap loads, hoisted pure ops
  │    • Loop body (hdr_code): RPO emission via ubuf with live GC masks
  │    • Cold exit/bail trampolines (stub_cur): demand-filtered pending stores, home/heap flushes, value rebuilds, jump to target
  └─ Emits strictly via tile_h() / ubuf / emit_pending() -> 100% Tier 0 (--tier=jit) & Tier 1 (--tier=interp) parity
```

---

## 1. Backward-Residual Loop Compilation (Interpreter Loops)

Instead of peeling forward through bytecode or maintaining a separate trace IR, **a compiled loop traverses the already-emitted pre-fusion `RecOp` DAG backward from the closing backedge to `v0`** in [`vm/jit/loop.qz`](../../vm/jit/loop.qz), using `UopMeta` generated from `SEM.T` in [`vm/spec/jit_spec.qz`](../../vm/spec/jit_spec.qz) (a micro-op without an explicit rule is classified `UC_BARRIER`, so a missing rule costs speed, never soundness).

Because forward LBBV has already done the language-level specialization online (runtime peeking, `@.freeze` + `@.interpret` folding, inlining, `LOC_VOBJ`, natural $O(k)$ diamond merging), walking the residual `RecOp` DAG discovers exact post-PE frame offsets, consumer representations, dead stores and copies, invariant guards, and alias-free frame homes and single-base-per-kind `LHeap` `grow` elements cleanly, with no bytecode re-compilation.

### 1.1 Policy: Version Loops Are for Interpreter Loops

Version loops compile **only loops that carry a green value** (`@.interpret`): recording (`rec_should_record`) and ticking (`loop_edge_can_tick_from`) both require `has_any_green(js)`. Plain Quartz loops stay in ordinary LBBV, which already compiles them well.

Measured before this rule, compiling plain AWFY loops as version loops was a net loss (interleaved, whole process, vs `--no-cycle`: geomean 0.94×; `list` 0.79×, `queens` 0.86×): a region costs ~120 µs to compile and small hot loops do not repay it. With the rule, plain programs compile no loops and run the same as `--no-cycle` (geomean 0.98× within noise; identical versions, stubs, and code bytes), while guest interpreters keep the full gain (§4).

### 1.2 Recording & Hot-Loop Detection (`vm/jit/emit.qz`, `vm/jit/rt.qz`)

- **Recording:** while a green value is in the state, every `tile_h` micro-op is appended to `g_jit.rec_buf` and committed per `VEntry` (`VEntry.ops`, `nops`). Edges are linked as `RL_VE` / `RL_STUB` / `RL_GTREE` / `RL_CODE`, and stub links are re-pointed live when `jit_resolve` resolves them. Guard arms and peek or in-place continuations get an anonymous `VEntry` node (no snapshot: only the header's snapshot is ever read).
- **One counter per loop header:** `emit_edge_to_ve` reconciles the edge to `v0.snap`, then emits `UOP_LOOP_TICK` against the header's shared `SK_CYCLE` stub (`VEntry.cyc_si`). All closing edges of one header count together and share one stub; a fresh stub starts only when the old one has resolved (a waking arm re-ticks) or ran out of sites. Threshold `LOOP_THRESH_GREEN = 8`.
- **Cycle check:** back edges tick without a compile-time reachability search; a green forward edge checks `rec_ve_reaches`. The version cycle itself is verified once, by `loop_extract_dag`, when the counter fires.
- **Single-entry cache:** `resolve_cycle` stores the compiled region in `v0.cycle_code` and patches `v0`'s incoming sites; `v0.code` is never overwritten, so cold callers and bails keep working. Up to `LOOP_MAX_VER = 4` recompiles absorb arms that wake up later.

### 1.3 Extraction and Passes (`vm/jit/loop.qz`)

1. **`loop_extract_dag`:** $\mathcal{G}(v_0) = \text{Reach}_{\text{fwd}}(v_0) \cap \text{Reach}_{\text{bwd}}(v_0)$ over the recorded DAG, RPO, 64-bit dominators and back-edge dominance, plus inner-loop depth (`DK_LPHI`).
2. **`loop_pick_homes` + `loop_build` + `loop_discover_heap`:** depth-weighted GPR/XMM packing for hot frame slots and single-base-per-kind constant-indexed `LHeap` `grow` elements, hash-consed `LVal` value numbering, coercion cancellation, pending `fp` stores, and copy/plan forwarding (`LA_FWD`).
3. **`loop_hoist` + `loop_hoist_pure` + `loop_demand`:** invariant guard/pure-op hoisting and backward worklist demand from effects, exit snapshots, and header backedges.
4. **`loop_emit` + `loop_emit_trampolines`:** preheader (hoisted guards bail to `v0.code`, home loads, `VGUARD_BOUNDS_K` + heap loads, hoisted pure ops), loop body through `ubuf`, and cold exit trampolines that emit only demand-live pending stores, flushes, and value rebuilds.

---

## 2. Guest-VM Metatracing (`@.freeze`, `@.interpret`, `@.stable`)

No syntax, parser, lowering, or `.qasm` changes are needed; the builtins register via [`vm/rt/control.qz`](../../vm/rt/control.qz), [`vm/spec/abi.qz`](../../vm/spec/abi.qz), and [`vm/jit/ops.qz`](../../vm/jit/ops.qz):

| Builtin | Role in Transition-1 PE / SBBV / Generic Code | Role in Version-Cycle LBBV |
|---|---|---|
| *(none)* | Runs normally | Plain Quartz loops stay in ordinary LBBV (no version loop is compiled, §1.1) |
| **`@.freeze x`** | Sets `OF_SEALED` (+ `GROW_AUX_SEALED = 0x80000000u` on `ObjGrow`); constant-folds `x[k]`, `x.len`, `x.field` in Transition-1 PE too | Constant-folds frozen bytecode/table reads (including GC-pinned closures stored in frozen tables) & lengths in `compile()` with **0 guards** |
| **`@.interpret(key)`** *(1 arg `pc`, or 2 args `(code, pc)`)* | Identity; zero extra versions | Promotes pinnable arguments immediately via `GuardTree(GT_VAL)` to `LOC_CONST \| VF_GREEN`, surviving loop backedges (`generalize_backedge_consts`) uncapped while arena space remains |
| **`@.stable x`** | Identity | Guards `x == val` once via bit-splitting `GuardTree(GT_VAL)` (up to `GTREE_MAX = 32` keys per node, chained) and pins `val` for GC (`gc_pin_val`) |

### How Guest Loops Compile in Practice

```quartz
fun run_vm(raw_code, regs) =
  let code = @.freeze raw_code
  var pc = @.interpret 0
  for true do
    pc = @.interpret(code, pc)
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

1. **Green propagation (`VF_GREEN`):** `var pc = @.interpret 0` and `@.interpret(code, pc)` promote `(code, pc)` to `LOC_CONST | VF_GREEN`. Constant integer arithmetic (`pc + 4`, `code[pc + 2]`) preserves `VF_GREEN`, and backedge generalization (`generalize_backedge_consts`) preserves `VF_GREEN` values instead of dropping them to dynamic registers.
2. **PE folding per instruction:** inside `compile()`, `code` is frozen and `pc` is `LOC_CONST`, so `code[pc]`, operands, and the dispatch tree vanish completely. Dynamic jump targets (e.g., `RETURN` addresses or popped backtrack entries) route through `GuardTree(GT_VAL)` back into specialized green `VEntry` blocks.
3. **Version-Cycle closing:** once a closing edge through the guest loop reaches `LOOP_THRESH_GREEN = 8`, `resolve_cycle` extracts $\mathcal{G}(v_0)$ over the recorded `RecOp` DAG, homes hot frame slots and single-base `LHeap` `grow` elements in GPRs/XMMs, forwards copies/plans, hoists invariant checks, eliminates dead stores via backward demand (`vm/jit/loop.qz`), and emits one contiguous `[Preheader -> Loop Body -> Cold Exit Trampolines]` region cached in `v0.cycle_code` with zero deoptimization scaffolding.

*(Green-specialized versions are excluded from `vcount`/`jit_cap` and helper occurrence exhaustion in `inl_cnt`, so large guest programs do not degrade into generic loops mid-trace unless the code arena itself fills.)*

---

## 3. Soundness, GC Safety & Tier-0 / Tier-1 Parity

### 3.1 Centralized `@.freeze` Enforcement (`OF_SEALED` + `GROW_AUX_SEALED`)

- Freezing sets `OF_SEALED` in `ObjHeader.flags` (on `ObjGrow`, `string`, or `ObjTable`) and `GROW_AUX_SEALED = 0x80000000u` in `ObjGrow.h.aux`:
  - Existing `GROW_SET_*` / `GROW_PUSH_*` shape guards check exact `h.aux`, so unsealed code automatically misses on frozen arrays at zero cost on mutable arrays.
  - [`vm/rt/ffi.qz`](../../vm/rt/ffi.qz) masks `(aux & 0x7fffffffu) >> 8` when decoding class/cstruct IDs; [`vm/jit/qbin.qz`](../../vm/jit/qbin.qz) preserves the sealed bit across `.qbin` interning.
  - Freezing `grow.raw` / C-arrays or arrays with active raw `cptr` borrows is rejected.
- Every grow mutation path checks [`grow_check_mut`](../../vm/rt/grow.qz) (across `vm/rt/grow.qz` and `vm/rt/io.qz`), trapping immediately on writes/resizes/clears of sealed arrays.
- In [`vm/jit/ops.qz`](../../vm/jit/ops.qz), element stores, `gpush_slots`, and `setf` require `(aux & GROW_AUX_SEALED) == 0` and unsealed tables before emitting mutable fast paths.

### 3.2 GC Safety

- **No scope pointers as trace constants:** [`jit_may_pin_val`](../../vm/jit/ctx.qz) rejects `OF_S0 | OF_S1` pointers so transient scope-allocated objects are never embedded as green/constant `K64` trace literals.
- **Pinned heap constants (`gc_pin_val`):** every heap `Val` embedded as `K64` in specialized constants (including closures fetched from `@.freeze` tables in `getf`) or `GuardTree(GT_VAL)` splits is pinned in `g_jit.pins` and scanned during collection via `g_gc_extra_roots` in [`vm/rt/gc.qz`](../../vm/rt/gc.qz).
- **Stage-1 `@.interpret` & dynamic-loop boundary (`vm/sym/ops.qz`, `vm/sym/unit.qz`):** `proto_has_interpret` routes `@.interpret` dispatch loops directly as `RF_GENERIC` across `enter`, `emit_widened_call`, `do_call`, and `eval_rf`. Under default runtime PE (`g_sym.check_mode == 0` and `g_sym.chunk_min_pid == 0`), `eval_rf` also skips `RF_GENERIC` rewriting for functions containing loops (`proto_has_loop q != 0`) or `@.interpret` (`proto_has_interpret q != 0`), preserving `regalloc.qz`'s register allocation intact for dynamic loops while running full Stage-1 PE on `RF_MAIN`, `RF_SPEC`, `@check`, and straight-line code.

### 3.3 Tier-0 / Tier-1 Parity ([`vm/gen/semantics.qz`](../../vm/gen/semantics.qz), [`vm/jit/state.qz`](../../vm/jit/state.qz), [`vm/jit/rt.qz`](../../vm/jit/rt.qz))

- **Two shared micro-op templates** compiled identically into both `st_jit_*.o` (Tier 0) and `st_int_*.o` (Tier 1):
  - `UOP_LOOP_TICK`: increments `*(uint16_t*)K64()` (`StubInfo.aux_val`) and calls `BAIL()` at threshold `AU` (`LOOP_THRESH_GREEN = 8`).
  - `UOP_TEST_VAL_BIT`: `if (($D & K64()) != 0ull) BAIL(); NEXT();` — bit-splitting `GuardTree(GT_VAL)` node paired with `GUARD_EQ_K`.
- **Parity support:** `GuardTree` (`emit_shape_guard` / `emit_gtree_node`) runs on both `--tier=jit` and `--tier=interp`, with [`emit_gtree_node`](../../vm/jit/rt.qz) scanning `g_jit.sites[0..nsites-1]` for `sym == H_BAIL`.

---

## 4. Verification & Observed Numbers

### Current Build & Prior Unified Baseline Verification

- Current tree: `lib/codec.qz` (`tests/t160_codec.qz`, **498 MB/s** decode JIT vs Node 318 MB/s & LuaJIT 282 MB/s; [`CODEC.md`](../guides/CODEC.md)), `examples/wasm.qz` (`7 pe loops`), `examples/lua55_meta.qz` (`6/6` ok, `5 pe loops`), and AWFY scale 10 (`1.89×–1.95×` vs LuaJIT; [`bench/awfy/results_2026-12-13b.txt`](../../bench/awfy/results_2026-12-13b.txt)).
- Standalone 50M-iter constant-indexed `grow.i32` VM loop (constant-index `LHeap` homing — 0 `GROW_GET`/`GROW_SET` inside the warm loop): **`38 ms`** (earlier baseline reference; **14.4×** over `548 ms` `--no-cycle`).
- `examples/lua55_meta.qz` (`--no-pe --time`, all 6 benchmarks `0 left early`, `0` spills in hot loops): **`loop` `66 ms`** (`5.6×` over `369 ms` `--no-cycle`), **`dbl` `106 ms`** (`3.5×` over `375 ms`), **`field` `36 ms`** (`6.3×` over `228 ms`), **`alloc` `8 ms`** (`4.4×` over `35 ms`, `0` GC), **`inline` `67 ms`** (**54-byte warm loop**, `20.4×` over `1369 ms` `--no-cycle`, **32.8×** faster than C Lua 5.5.1), **`fib(32)` `98 ms`**.
- [`examples/wasm.qz`](../../examples/wasm.qz) ([`lib/wasm.qz`](../../lib/wasm.qz), 791-byte `.wasm` guest module — all 5 benchmarks `ok=true` across Tier 0 `--jit` and Tier 1 `--tier=interp`, `0` GC collections):

| Wasm Benchmark | `inst.interpret` (no hints) | `inst.export` (default JIT) | Speedup vs Interp |
|---|---:|---:|---:|
| `collatz_sum(50000)` (`5025114`) | `475.8 ms` | **`11.5 ms`** | **41.3×** |
| `mandelbrot(150)` (`8942`) | `94.6 ms` | **`5.1 ms`** | **18.4×** |
| `sieve(100000)` (`9592`) | `15.4 ms` | **`0.7 ms`** | **19.8×** |
| `fib(28)` (`317811`) | `137.8 ms` | **`43.7 ms`** | **3.1×** |
| `state_vm(100000)` (`461228720`) | `88.9 ms` | **`14.6 ms`** | **6.0×** |

### Prior Reference Baselines (Pre-`HSlot` Refactor: `lua55_meta`, AWFY, `csv2json`)

### Measured Wall-Time Parity (`--pe` vs `--no-pe`, `examples/lua55_meta.qz`)

With `vm/sym/{ops,unit}.qz` routing `@.interpret` dispatch loops directly as `RF_GENERIC` and rolling back `RF_GENERIC` phi bloat, default `--pe` and `--pe-budget=1` match `--no-pe` wall time across all 6 benchmarks (`./quartz --time`): `loop` (`0.154 s` vs `0.154 s`), `dbl` (`0.245 s` vs `0.245 s`), `field` (`0.082 s` vs `0.084 s`, `0` hot `LOAD_FP_STORE_FP` vs `1.9B` before), `alloc` (`0.017 s` vs `0.018 s`), `inline` (`0.181 s` vs `0.183 s`), `fib(32)` (`0.222 s` vs `0.224 s`).

### Measured Version-Cycle Payoff (`examples/lua55_meta.qz --no-pe --time`, best of 5 VM time)

| Benchmark | `--no-cycle` | Version Cycles (default) | Cycle Speedup | Official C Lua 5.5.1 |
|---|---:|---:|---:|---:|
| `loop` (100M int iters) | `378 ms` | **`65 ms`** (`1` cycle, `0` spills) | **5.8×** | `904.0 ms` |
| `dbl` (50M float iters) | `375 ms` | **`104 ms`** (`1` cycle) | **3.6×** | `669.5 ms` |
| `field` (50M field ops) | `236 ms` | **`35 ms`** (`1` cycle) | **6.7×** | `797.9 ms` |
| `alloc` (10M table allocs) | `47 ms` | **`7 ms`** (`1` cycle, `0` GC) | **6.7×** | `928.1 ms` |
| `inline` (100M Lua calls) | `1339 ms` | **`77 ms`** (`1` cycle) | **17.4×** | `2199.4 ms` |
| `fib(32)` (recursive calls) | `126 ms` | **`94 ms`** (`5` cycles) | **1.34×** | `122.7 ms` |

- Plain Quartz loops are not compiled as version loops (§1.1): AWFY runs the same as `--no-cycle`.
- On [`examples/csv2json.qz`](../../examples/csv2json.qz) (300k rows / 16.4 MB), metatracing already eliminates parser/schema dispatch overhead (`17` cycles, `0` peels): **`122.3 ms` (`134.6 MB/s`)** vs `123.5 ms` `--no-cycle`, **~8.4× faster than LuaJIT**.
