# Unified Version-Region Compilation: Residual Functions & Splicing in LBBV
### *"One closed-world residualizer over `RecOp[]` compiles both green loop cycles (`V_0 -> ... -> V_0`) and green function entries (`V_entry -> ... -> RET`)."*

---

## 1. Motivation: Closing the Asymmetry Between Loops and Functions

Head-to-head Lua 5.5 benchmarks (`examples/lua55_meta.qz` vs. LuaJIT `2.1.1785763465`, median of 3 runs) expose a sharp structural divide:

| Benchmark | Quartz (`lua55_meta.qz`) | LuaJIT 2.1 | Ratio | Has Loop Region? |
|---|---:|---:|---:|---|
| `loop` | 217.4 ms | 233.0 ms | **0.93×** | Yes |
| `dbl` | 298.8 ms | 223.5 ms | 1.34× | Yes |
| `field` | 100.4 ms | 69.0 ms | 1.45× | Yes |
| `alloc` | 48.7 ms | 472.9 ms | **0.10×** | Yes |
| `inline` | 120.1 ms | 100.5 ms | 1.20× | Yes |
| **`fib`** | **165.8 ms** | **19.6 ms** | **8.47×** | **No (0 loops)** |

Native Quartz [`bench/fib.qz`](../../bench/fib.qz) already runs `fib(32)` in **33.0 ms** (`1.68×` of LuaJIT), proving that `CALL_STATIC`/`RET` itself is fast when frames are tiny and recursion is unrolled. Inspecting `./quartz --no-pe --uops examples/lua55_meta.qz /tmp/lua55_bench/fib.luac` reveals why `exec_loop(fib_proto, ...)` spends ~23.5 ns/call (~85 micro-ops per recursive call instead of ~10):

1. **Uncompacted AOT Interpreter Frame (`PROLOGUE A=28`):** allocates and nil-fills **28 FP slots (224 bytes)** per call (`proto`, `pc`, `reg0..4`, `upvs`, `ret_proto`, `ret_pc`, `ret_a`, `inl`, `ireg0..4`, `bail`, etc.), even though `fib` only touches 3 live values across calls.
2. **Inter-block FP roundtrips (~28 `LOAD_FP`/`STORE_FP`):** forward LBBV leaves locals in canonical `LOC_FP` across blocks; unlike loop benchmarks, `fib` never enters [`vm/jit/loop.qz`](../../vm/jit/loop.qz) so cross-block FP stores/loads and dead writes (`reg3=nil`, `reg4=nil`) are never eliminated or homed.
3. **2× `SAVE_EPOCH_FP` + `CHECK_EPOCH_FP`:** raw `exec_loop` has `NEWTABLE`/`SETFIELD` in other opcode arms, forcing conservative epoch barriers around both recursive `CALL_STATIC`s even though `fib` executes zero shape writes.
4. **2× `GETUPVAL` + `CALL` dispatch chains (~15 ops each):** `upvs[0] -> u.open -> u.v -> callee.proto -> GUARD_SHAPE -> GUARD_EQ_K` repeats on both `fib(n-1)` and `fib(n-2)`.
5. **Zero recursive inlining / manual `Path A` split:** `try_inline_call` in [`vm/jit/inline.qz`](../../vm/jit/inline.qz#L55-L91) gates on unspecialized bytecode size `proto_body_words(q) <= 256` (`exec_loop` is ~8000 words) and raw `js.proto == q`, so it is blind to the fact that `exec_loop(fib_proto)` specializes down to ~15 ops and `exec_loop(add3_proto)` to ~3 ops. Meanwhile, [`examples/lua55_meta.qz`](../../examples/lua55_meta.qz) still carries manual 1-level `Path A` (`inl`, `ireg0..ireg4`, `ret_proto`, `ret_pc`, `ret_a`) across 40 opcodes just to inline leaf guest calls.

### The Pure-PE Unification

Forward LBBV already specializes a guest call entry `exec_loop(proto=fib_proto, pc=0, fast=true)` via green entry specialization (`VF_GREEN`). Right now, **only cycles (`V_0 -> ... -> V_0`)** get promoted to a closed-world residual region in [`vm/jit/loop.qz`](../../vm/jit/loop.qz), while **specialized function entries (`V_entry -> ... -> RET`)** remain permanently fragmented across raw `VEntry` blocks.

Elevating a specialized function entry to a **Function Region (`RK_FUNC`)** inside the *exact same* `RecOp[]` backward-residual engine unifies four optimizations under one mechanism:
- **Demand-driven frame compaction** (`PROLOGUE A=28` -> `PROLOGUE_K`) and cross-block store/load elimination & homing,
- **Call-barrier DSE / copy-forwarding** (only spilling what actually survives a `CALL_STATIC`),
- **Compact Residual Summaries (`res_ops` / `res_slots`)** independent of source interpreter size,
- **Universal Residual Splicing** (Stage 2: inline tiny leaf residuals anywhere + unroll small self-recursive residuals — superseding manual `Path A` in guest interpreters).

---

## 2. Architecture Overview

```text
Transition 1 (Static PE — vm/sym/)
  └─ Ahead-of-time specialization (`--no-pe` skips `eval_rf` on `@.interpret` dispatch loops)
                 │
                 ▼
Transition 2a (Lean Forward LBBV — vm/jit/, CompileMode = CM_LAZY)
  ├─ Canonical `LOC_FP` locals + `KField` shape cache + `LOC_VOBJ` escape virtualization
  ├─ Records `RecOp` slices for BOTH:
  │    • green loop-header DAGs (`has_any_green(js)`), AND
  │    • green function-entry DAGs (`js.entry != 0 and has_any_green(js)`)
  ├─ Shared entry/header `UOP_LOOP_TICK` -> `SK_CYCLE` (`VEntry.cyc_si`, threshold `LOOP_THRESH_GREEN = 8`)
  └─ `bind_edge` tracks `CALL_STATIC`/`TAILCALL_STATIC` target sites in `ve.in_sites` (`VE_IS_ENTRY`)
                 │
                 ▼  (hot tick fires on `SK_CYCLE` -> `resolve_cycle`)
Transition 2b (Unified Version-Region Compiler — vm/jit/loop.qz)
  ├─ RK_LOOP (`region_extract_loop`):  Reach_fwd(v0) ∩ Reach_bwd(v0)              (closed cycle)
  ├─ RK_FUNC (`region_extract_func`):  Reach_fwd_intra(v0) ∩ Reach_bwd(RET/TC)    (closed function)
  │
  ├─ [Stage 2] `region_splice_call`: inline small `VE_FUNC_LEAF` & unroll `VE_FUNC_SELF_REC`
  ├─ Shared `loop_build` + `loop_pick_homes` + `loop_demand` (call-aware `CALL_STATIC` barrier)
  ├─ [RK_FUNC] `func_compact_frame`: renumber live FP slots `0..K-1`, `PROLOGUE A=28 -> PROLOGUE_K`
  ├─ Shared `loop_emit` + `loop_emit_trampolines` (cold trampolines expand `K -> orig_nlocals`)
  └─ Caches compact `res_ops[0..res_nops-1]` + `res_slots = K` + summary flags on `VEntry`
```

### Duality Table: Loop Region vs. Function Region

| Dimension | Loop Region (`RK_LOOP`) | Function Region (`RK_FUNC`) |
|---|---|---|
| **Root `v0`** | Loop header (`entry == 0`, `proto.leader[pc] == 2`) | Specialized entry (`entry == 1`, `VE_IS_ENTRY`) |
| **Hotness Trigger** | `UOP_LOOP_TICK` on cycle-closing edges (`ve.cyc_si`) | `UOP_LOOP_TICK` at top of `v0.code` before `PROLOGUE*` (`ve.cyc_si`) |
| **Incoming Patch Sites** | External `v0.in_sites` (`ve_add_in_site`) | `CALL_STATIC` / `TAILCALL_STATIC` `in_sites` + `v0` post-tick bail fallback |
| **DAG Extraction** | $\text{Reach}_{\text{fwd}}(v_0) \cap \text{Reach}_{\text{bwd}}(v_0)$ | $\text{Reach}_{\text{fwd,intra}}(v_0) \cap \text{Reach}_{\text{bwd}}(\text{RET} \cup \text{TAILCALL\_STATIC})$ |
| **Entry State (`b == 0`)** | Header `v0_js` live regs + `v0_fp_live[]` slots | Only entry arg regs `r0..r7` (`v0_js`); **`v0_fp_live[] == 0`**, `slot_in_vn[] = V_NIL` |
| **Calls Inside Region** | Disallowed in `loop_extract_dag` | `CALL_STATIC` supported as a caller-private call barrier; Stage 2 can splice callees |
| **Frame (`PROLOGUE*`)** | None | Demand-driven compaction (`func_compact_frame`): `PROLOGUE*` $\to$ `PROLOGUE_K` |
| **Hot Outputs / Exits** | Backedges to `v0` + off-cycle `LExit` trampolines | `RET` / `RET_PASS` (`r0` live) / `TAILCALL_STATIC` + cold `LExit` trampolines (expand frame `K -> orig`) |
| **Cached Output** | `v0.cycle_code` (preheader + loop body) | `v0.cycle_code` (compacted prologue + body) + `v0.res_ops` / `res_nops` / `res_slots` |

---

## 3. Stage 1: Function Regions & Demand-Driven Frame Compaction

### 3.1 Recording, Entry Tick & Incoming Site Tracking (`ctx.qz`, `emit.qz`, `ops.qz`, `rt.qz`)

#### New `VEntry` Fields & Flags (`vm/jit/ctx.qz`)
Free flag bits in `VEntry.flags` (alongside existing `VE_IS_VEC = 8`, `VE_VEC_TRIED = 16`):

```quartz
define VE_IS_ENTRY      = 1    -- entry VEntry (`js.entry == 1` when created)
define VE_IS_FUNC       = 2    -- compiled as a Function Region (`RK_FUNC`)
define VE_FUNC_LEAF     = 4    -- residual contains 0 calls/tailcalls (safe leaf splice candidate)
define VE_FUNC_SELF_REC = 32   -- residual contains `CALL_STATIC -> v0`
define VE_FUNC_PURE     = 64   -- residual contains 0 heap/global/epoch mutations
```

Additions to `VEntry` (for Stage 1 summary metadata & Stage 2 splicing):
```quartz
-- inside struct VEntry:
  res_ops    = ptr RecOp,  -- post-compaction hot-path RecOp slice (excluding cold traps)
  res_nops   = u16,        -- count of RecOps in res_ops
  res_slots  = u8,         -- K: compacted FP slot count (0..255)
  orig_slots = u8,         -- uncompacted caller extent / proto.nlocals
```

#### Recording Green Entries (`vm/jit/emit.qz`)
In `rec_should_record(js)`:
- Today (`vm/jit/emit.qz:471`), `js.entry != u8 0` returns `0`.
- **Change:** Allow recording when `js.entry != u8 0 and jit_nocycle == 0 and has_any_green(js) != 0` (`rec_vec_only = 0`).
- **Policy:** Restricting Stage 1 to `has_any_green(js) != 0` keeps **0 compile-time / recording overhead on ordinary non-interpreter Quartz programs**, while capturing every specialized guest VM dispatch entry such as `exec_loop(sub_p, 0, ..., true, st)`. *(Once proven, lifting the green gate to hot recursive native functions like `bench/fib.qz` is a single condition change.)*

In `compile()` (`vm/jit/ops.qz:3337`):
1. When `js.entry != u8 0`, mark the entry `VEntry` with `VE_IS_ENTRY` when inserted in `resolve_shared` / `vinsert_entry`.
2. **Entry tick placement (BEFORE `PROLOGUE*`):**
   - If `g_jit.rec_ve != null and has_any_green(js) != 0`, emit one `UOP_LOOP_TICK` (`H_A = 65535`, `H_K64 = &csi.aux_val`, threshold `LOOP_THRESH_GREEN = 8`) using a shared `SK_CYCLE` stub (`v0.cyc_si`) right **before** emitting `PROLOGUE_0..8` / `PROLOGUE`.
   - `csi.vhead = v0`; `csi.fallback = after_tick_pc` (the address of `PROLOGUE*`); bind `UOP_LOOP_TICK`'s `BAIL` site to `csi`.
   - **Invariant preserved:** When `UOP_LOOP_TICK` fires `resolve_cycle`, **no `PROLOGUE` or body micro-op has run yet**, so physical registers `r0..r7` / `f0..f7` and `fp` are in the exact `v0.snap` ABI state expected by both `v0.code + prologue` and `v0.cycle_code`!
   - Also record `RecOp`s starting from `PROLOGUE*` (`UOP_LOOP_TICK` itself is skipped or excluded from `v0.ops` / `region_extract_func`, identically to `loop_extract_dag`).

#### Incoming Call-Site Tracking (`vm/jit/emit.qz`)
- Extend `ve_add_in_site(ve, s)` (`vm/jit/emit.qz:1209`): allow either `ve.proto.leader[ve.pc] == u8 2` **or** `(ve.flags & u8 VE_IS_ENTRY) != u8 0`.
- In `bind_edge(key, k)` (`vm/jit/emit.qz:1487`) when `key.entry != u8 0`:
  - `CALL_STATIC` / `TAILCALL_STATIC` call `bind_edge(ref ek, TARGET)` immediately after `tile(...)` ([`vm/jit/inline.qz:1037,1043`](../../vm/jit/inline.qz#L1037-L1043)).
  - Right now, `rec_push_op` records `H_TARGET` via `bind_code` as `RL_CODE`, which erases the `VEntry*` link!
  - Fix: when `ve != null` in `bind_edge`:
    1. If `g_jit.rec_ve != null and g_jit.rec_n > 0`, patch the last `rec_buf` op's `t_kind = u8 RL_VE`, `t_ptr = (ptr void) ve` (preserving the exact `callee_ve` for `region_extract_func` and Stage 2!).
    2. If `(ve.flags & u8 VE_IS_ENTRY) != u8 0 and ve.cycle_code == null`, capture the `H_TARGET` `Site` emitted by `ubuf` / `emit_pending` via `ve_add_in_site(ve, site)` (or record `ve` so `resolve_cycle` patches all `CALL_STATIC` call sites directly to `v0.cycle_code`).
    3. Notice that `bind_edge` uses `ve.cycle_code != null ? ve.cycle_code : ve.code` (via `emit_edge_adapter_rec` at `vm/jit/emit.qz:1461`), so all subsequent callers automatically emit calls directly to `v0.cycle_code` once compiled!

#### Dispatch in `resolve_cycle` (`vm/jit/loop.qz` / `vm/jit/rt.qz`)
- When `resolve_cycle(si, ...)` runs for `(v0.flags & u8 VE_IS_ENTRY) != u8 0`:
  - Extract via `region_extract_func(lc, v0)` (`lc.region_kind = RK_FUNC`) instead of `loop_extract_dag`.
  - On success:
    - Set `v0.flags |= VE_IS_FUNC`, `v0.cycle_code = entry`, cache `v0.res_ops`/`v0.res_nops`/`v0.res_slots`, increment `v0.loop_ver`.
    - Patch `csi` (`si` + all `v0.in_sites`) directly to `v0.cycle_code` and return `v0.cycle_code`.
    - *(Note: `UOP_LOOP_TICK`'s `BAIL` stub enters `resolve_cycle` after incrementing/checking `*c >= 65535`. Since `si` is patched to `v0.cycle_code`, even callers that haven't had their `CALL_STATIC` site patched jump straight into `v0.cycle_code` after `UOP_LOOP_TICK` without touching `si.fallback`.)*
  - On rejection (`loop_reject`):
    - Patch `si` -> `si.fallback` (`after_tick_pc`), set `v0.loop_ver = LOOP_MAX_VER`, return `si.fallback`. Zero runtime penalty thereafter!

---

### 3.2 Function Region Extraction (`region_extract_func` in `vm/jit/loop.qz`)

A `LoopCtx` gains `region_kind = u8` (`RK_LOOP = 0`, `RK_FUNC = 1`). Both `loop_extract_dag` and `region_extract_func` share the same block materializer, RPO builder, and 64-bit dominator solver:

1. **Forward BFS from `v0`:**
   - Walk intra-function control edges only: `op.t_kind == RL_VE` **when `op` is `UC_JMP` or `UC_BRANCH`** (do **not** traverse `CALL_STATIC` or `TAILCALL_STATIC`'s `t_ptr` — that links to the *callee*'s `VEntry`, kept intact on `op.rec.t_ptr` for call arg analysis and Stage 2!), plus hot `RL_GTREE` arms whose `proto == v0.proto` and `entry == 0`.
2. **Backward BFS from hot exits (`can_ret[]`):**
   - Seed with every block in `fwd[]` terminating in `UOP_RET`, `UOP_RET_0`, `UOP_RET_PASS`, `UOP_TAILCALL_STATIC` (or `RET_2..8`).
   - Compute backward reachability to identify all blocks that can complete a normal return path (`can_ret[0]` must be `1`).
   - Any branch/guard arm that only leads to cold bails (`bail = true`, `call_cold`, error stubs) is automatically excluded from `can_ret[]` and becomes a clean **`LExit`**!
3. **Supported / Rejected Micro-Ops in Stage 1:**
   - **Allowed (new vs `RK_LOOP`):** `PROLOGUE_0..8`, `PROLOGUE`, `CALL_STATIC`, `TAILCALL_STATIC`, `RET`, `RET_0`, `RET_PASS`, `SAVE_EPOCH_FP`, `CHECK_EPOCH_FP`.
   - **Allowed (existing):** all `UC_PURE`, `UC_MOV`, `UC_CONV`, `UC_GUARD`, `UC_FP_LD`, `UC_FP_ST`, `UC_FLD_LD`, `UC_FLD_ST`, `UC_GROW_LD`, `UC_GROW_ST`, `UC_BRANCH`, `UC_JMP`, `UC_ALLOC_*`.
   - **Rejected cleanly in Stage 1:** `CALL_CLO`, `CALL_DYN`, `CALL_META`, `CALL_C`, `CALL_CFUNC`, `TAILCALL_CLO`, `TAILCALL_DYN`, `UOP_LOAD_FP_UPV`, `UOP_COPY_FP_FIELD`, `UOP_GROW_PUSH_VAL_FP`, `UOP_RET_2..8` (easy to add once Stage 1 is solid), or `orig_extent >= 240` (need scratch headroom for cold trampoline frame expansion; see §3.5).
4. **Termination check in `loop_build`:**
   - Replace `if lc.nback == 0 then return 0 end` with `if lc.region_kind == u8 RK_LOOP and lc.nback == 0 then return 0 end` (`RK_FUNC` terminates on `RET`/`TAILCALL_STATIC`, not necessarily a backedge — though a loop inside a function can also exist if needed, `dom_back = 0` suffices when hoisting across a non-loop `RK_FUNC`).

---

### 3.3 Pure-PE Call Semantics in `loop_build_op`

`vm/spec/jit_spec.qz` classifies `CALL_STATIC`, `TAILCALL_STATIC`, `RET*`, `PROLOGUE*`, and `SAVE_EPOCH_FP` as `UC_BARRIER` (and `CHECK_EPOCH_FP` as `UC_GUARD`). Making `loop_build_op` understand those semantics turns `loop.qz`'s existing pending-store & backward-demand machinery into an inter-procedural caller-frame optimizer with **zero special-case DSE pass**:

1. **Function entry state (`b == 0` when `RK_FUNC`):**
   - `v0_fp_live[s] = 0` for all `s` (a callee's frame starts empty, not caller-live!).
   - `slot_in_vn[s] = lv_const(lc, V_NIL, REP_BOX)` (matches `PROLOGUE` nil-initialization; pending `STORE_FP_IMM nil` or stores overwritten before any call/exit vanish automatically!).
   - `in_vn[L]` uses `v0_js` entry facts; any register not live in `v0_js` (`v0_js.phys[L].refs == 0`) is dead on entry (`reg` unused).
2. **`PROLOGUE_0..8` / `PROLOGUE`:**
   - Recorded as `orig_nlocals = n`.
   - Marked `eff = 1` (needed for stack-limit check & `fp_hwm`), **does NOT call `st_need_all`** and **does NOT clobber input arg registers `r0..r7`**.
3. **`CALL_STATIC` (the key invariant):**
   - A callee's frame begins at `CALLEE_FP = fp + A` (above caller's extent), so **`CALL_STATIC` NEVER reads or mutates the caller's `fp[0..A-1]`!**
   - Therefore `CALL_STATIC` **does NOT call `st_need_all`!** Instead:
     1. Compute callee live register mask from `callee_ve = (ptr VEntry) op.rec.t_ptr` (`callee_ve.snap`, conservatively `0..7` if `t_ptr == null`): `lroot` those live input arg defs `st.g[r]`, and record `op.eff = 1`.
     2. Call `st_clobber(lc, st, L, oi)` for **all** registers `L in 0..LOOP_NLR-1` (SysV host call clobbers all hardware registers!). Because `st_clobber` sets `st.sc[s] = oi` for any pending FP store whose source lived in a register, a store like `STORE_FP reg1 A=48` will **only** be materialized into memory before `CALL_STATIC` if a later `LOAD_FP` or post-call cold exit actually demands slot `6` (`A=48`)! Unused `STORE_FP_IMM K=nil` (`c0 = nil`, `reg3 = nil`, `reg4 = nil`, `ireg* = nil`) vanish completely!
     3. **`st.sv[s]` is preserved across `CALL_STATIC`** (caller frame slots are not aliased by the callee!). If a slot holds a loop/call-invariant constant or unmodified value across `CALL_STATIC`, post-call reads still forward!
     4. Bump `st.epoch` (`callee` may allocate/mutate heap shapes), mark heap locations invalid if any, and define `st.g[0] = ld_new(..., 0, oi, lv_fresh(REP_BOX))`, and `ld_new(..., L, oi, lv_fresh(REP_BOX))` for `L != 0` so stale pre-call defs aren't reused.
     5. Check `CALL_STATIC`'s `BAIL` site (`SK_ERR_STACK`): its cold exit snapshot (`loop_exit_new`) happens **before** register clobber/output so stack overflow cold traps see exact pre-call caller state.
   - *(Note on `st.R` / `SAVE_EPOCH_FP` / `CHECK_EPOCH_FP`: `SAVE_EPOCH_FP` writes `fp[A]`; treating it as an `eff` FP write or epoch slot preserves `st.sv`, participating cleanly in frame compaction.)*
4. **`TAILCALL_STATIC`:**
   - Tail-callee `CALLEE_FP` overwrites current `fp`: treat as `eff = 1`, root callee's live arg regs from `t_ptr`, do NOT call `st_need_all` (frame is dead!).
5. **`RET` / `RET_PASS` / `RET_0`:**
   - Marked `eff = 1`; `RET` / `RET_PASS` root `st.g[0]` (`r0` boxed return value — preserving the exact `VmFunc` ABI in Stage 1); `RET_0` roots nothing. **Do NOT call `st_need_all`** (all caller FP slots die at `RET`!).
6. **Register Homing Policy for `RK_FUNC`:**
   - **Leaf `RK_FUNC` (0 `CALL_STATIC` ops):** identical to `RK_LOOP` — `loop_pick_homes` packs all hot FP slots into free GPRs/XMMs (`REP_INT`, `REP_F`, `REP_PTR`, `REP_BOX`)!
   - **Non-leaf `RK_FUNC` (`CALL_STATIC` present):** in Stage 1, disable `homes_ok` (`lc.homes_ok = 0`), because pending-store elimination + call-clobber materialization (`st_clobber` + `mat_add`) + copy forwarding + frame compaction **already** keeps every intra-block/pre-call temporary in its original register, spills ONLY truly cross-call live values into compacted FP slots `0..K-1`, and eliminates 100% of dead stores! *(If an inner loop without calls also exists or cross-call callee-saved homing is ever desired later, it is an orthogonal additive refinement.)*

---

### 3.4 Demand-Driven Frame Compaction (`func_compact_frame`)

After `loop_demand(lc)` finishes marking `defs[].need`, `mats[]`, and `exits[]`, we know the exact set of FP slots that survived onto the **hot path**:

1. **Mark hot-live original FP slots `hot_slot[s]` (`0 <= s < orig_ext`):**
   - Scan surviving ops (`b in 0..lc.nb-1`, `action == LA_ORIG` and `(op.eff != 0 or defs[op.out_def].need != 0)`), plus materialized pending stores attached via `op.mat_head`:
     - Any `UC_FP_LD` (`LOAD_FP*`): mark `s = op.rec.a >> 3`.
     - Any `UC_FP_ST` (`STORE_FP*`): mark `s = op.rec.a >> 3`. (Dead `STORE_FP` / `STORE_FP_IMM` that only survive in `LExit.exst[]` trampolines do **NOT** mark `hot_slot[s]`!)
     - `UOP_SAVE_EPOCH_FP` / `UOP_CHECK_EPOCH_FP`: mark `s = op.rec.a >> 3`.
   - Safety fallback: if any surviving hot op uses an opaque `FP`-offset encoding we cannot rewrite (e.g., `is_special_fp` or unhandled `UF_HAS_GC` op whose `A` hole is neither an extent nor rewritable), abort via `loop_reject` cleanly.
2. **Dense Remapping `0 .. K-1`:**
   - Assign `slot_map[s] = K; compact_orig[K] = s; K = K + 1` for each `s` with `hot_slot[s] != 0`.
   - For `fib`: out of `PROLOGUE A=28` + `CALL_STATIC A=232` (`orig_ext = 29` slots!), only ~`2..4` slots survive (`reg0`=`n`, `reg1`=`fib`, `reg2`=`t`, epoch if not folded) -> `K <= 4`!
3. **In-Place `RecOp` Rewriting before `loop_emit`:**
   - `PROLOGUE*`: rewrite to `UOP_PROLOGUE_0 + stride * K` if `K <= 8`, else `UOP_PROLOGUE` with `a = K`. (At `K == 0`, `PROLOGUE_0` still checks `fp + 0 > stack_limit` or is valid with 0 stores!)
   - Hot `UC_FP_LD`, `UC_FP_ST`, `SAVE_EPOCH_FP`, `CHECK_EPOCH_FP`: rewrite `op.rec.a = u64 (slot_map[s]) * 8`.
   - `CALL_STATIC` (`H_A = CALLEE_FP` offset): rewrite `op.rec.a = u64 K * 8`.
   - Any surviving `UF_HAS_GC` op encoding caller extent in `H_A` (`ALLOC_TABLE`, `ALLOC_GROW`): rewrite `op.rec.a = u64 K * 8` (checked explicitly by opcode template so non-extent `H_A` ops are never corrupted).
   - Store `lc.compact_n = K`, `lc.orig_nlocals`, `lc.orig_ext` on `LoopCtx`.

*(All `LExit.exst[]` entries keep the **original** uncompacted slot indices `s`! Only hot code uses `0..K-1`.)*

---

### 3.5 Soundness & GC Safety of Compacted Cold Exits (`loop_emit_trampolines`)

Cold exits in `RK_FUNC` jump back to uncompacted forward-LBBV code (`exec_loop` slow paths, error stubs, guard misses), which expects the **full uncompacted frame `fp[0 .. orig_ext - 1]`**.

#### Why Cold Frame Expansion is 100% GC-Safe and Memory-Safe
- In [`vm/jit/rt.qz`](../../vm/jit/rt.qz#L785), `g_vm.stack_limit = dstack + int DATA_STACK_SLOTS - 1024`: **there are always at least 1024 spare `Val` slots above `fp`** whenever `PROLOGUE` / `CALL_STATIC` passes its `stack_limit` check, whereas `MAX_FP_SLOTS = 256` (`orig_ext <= 240`, `K <= orig_ext`).
- Therefore, scratch slots `fp[orig_ext .. orig_ext + K]` are always strictly in bounds inside `t_data_stack`!
- Because `loop_emit_trampolines` executes pure FP/register loads and stores with **zero allocations and zero GC safepoints**, writing into `fp[orig_ext .. orig_ext + K]` is 100% GC-safe.

#### Exact Cycle-Free Trampoline Expansion Algorithm (when `lc.region_kind == RK_FUNC` and an exit needs uncompacted `fp`)
Note that slot permutations `compact_idx -> orig_slot` can overlap (`orig_slot < K`). To expand `fp[0..K-1]` to `fp[0..orig_nlocals-1]` without clobbering any compacted slot or any live register:

1. **Choose 1 scratch GPR `tmp`** (use `r10`/`t2` — if `t2` is live at this exit, spill `t2` to `fp[(orig_ext + K) * 8]` before step 2 and reload `t2` at step 6; `K = compact_n`, `scratch = orig_ext`).
2. **Stage compacted frame to scratch (cycle-free):**
   ```text
   for c in 0..K-1:
     LOAD_FP   tmp, A = c * 8
     STORE_FP  tmp, A = (scratch + c) * 8
   ```
3. **Nil-fill original uncompacted locals (`0..orig_nlocals - 1`):**
   ```text
   for s in 0..orig_nlocals-1:
     STORE_FP_IMM A = s * 8, K = V_NIL    (paired via STORE_FP_IMM2 when adjacent!)
   ```
4. **Scatter staged compact slots back to their original uncompacted offsets:**
   ```text
   for c in 0..K-1:
     LOAD_FP   tmp, A = (scratch + c) * 8
     STORE_FP  tmp, A = compact_orig[c] * 8
   ```
5. **Run normal `loop_emit_trampolines` `exst[]` work (using original uncompacted `s`):**
   - Emit pending stores (`op >= 0`), home flushes (`-1`/`-3`), constant folds (`-5`), equivalent slots (`-6`/`-7`), and register rebuilds (`-2`), e.g. materializing `reg3 = nil`, `reg4 = nil`, `bail = false`, `inl = false` cleanly on the cold path only.
6. **Restore `tmp` (if spilled in step 1)** from `fp[(scratch + K) * 8]`.
7. **Jump to the exit's original `RL_VE` / `RL_STUB` / `RL_CODE` target.**

*Verification check:* `orig_ext <= 240`, `K <= orig_ext` means `scratch + K + 1` fits well within `[0..1023]` above `fp`. When `ex.tptr`'s `StubInfo` is `SK_ERR_STACK` (before any locals are used, e.g. `PROLOGUE` bail) or when `K == orig_nlocals` and every `compact_orig[c] == c` (identity layout), steps 1–4 are elided completely!

---

### 3.6 Residual Summary Stored on `VEntry` (for Stage 2)

After `loop_compile` finishes on `RK_FUNC`, save a clean normalized copy of the compacted hot-path `RecOp` stream directly on `v0`:
- `v0.res_ops` / `v0.res_nops`: the surviving emitted hot-path operations (`PROLOGUE*` stripped or annotated, compacted `0..K-1` slot offsets, `CALL_STATIC` / `RET` / guards with their `exits[e].tramp` cold targets already resolved or kept as cold `StubInfo`/`code*` bails!).
- `v0.res_slots = u8 K`, `v0.orig_slots = u8 orig_ext`.
- Summary flags on `v0.flags`:
  - `VE_FUNC_LEAF`: `0` `CALL_STATIC`/`TAILCALL_STATIC` ops in `res_ops`.
  - `VE_FUNC_SELF_REC`: at least one `CALL_STATIC` whose `t_ptr == v0`.
  - `VE_FUNC_PURE`: `0` heap mutations (`UC_FLD_ST`, `UC_GROW_ST`, `UC_CALL_SYSV`, `ALLOC_*`, `SAVE_EPOCH_FP`).

*(Note on `Tier 0` / `Tier 1` parity: everything in Stage 1 emits strictly through `tile_h()` / `ubuf` / `emit_pending()`, so `--tier=jit` and `--tier=interp` remain 100% identical.)*

---

## 4. Stage 2 (Redesigned): Monotonic First-Pass Green-Callee Probe & Slot-Alias Hoisting

> **Implementation status:** Design documented below for review; **no Stage 2 code has been implemented yet** (workspace is currently on clean Stage 1 + Stage 3: `fib.luac` at `0.036–0.038 s`, `lua55_meta` self-tests `6/6` passing).

### 4.1 Why Post-LBBV Splicing and `VE_STALE` Retracing Were Abandoned

Two earlier Stage 2 mechanisms were prototyped and removed because both broke core invariants:
1. **Post-LBBV `RecOp` call-splicing** spliced callee `RecOp`s into `loop.qz` *after* LBBV had already fixed registers and guards. That forced conservative pre-/post-call register clobbering, starved `loop_pick_homes` down to 1 register (`inline.luac` stayed at `1.104 s`), and materialized dead frame stores at merges (`fib.luac` regressed from `0.106 s` to `0.118 s`).
2. **`FuncSummary` + `VE_STALE` + `retrace_from_ve`** tried to retroactively invalidate `vmap` / `hdrmap` entries once a `Function Region` finished compiling. Because `vmap`, `hdrmap`, `RecOp`, and `SK_CYCLE` are built around append-only monotonic versioning, invalidating mid-flight caused ping-ponging across partial versions (`3.228 s`), wiped `hdrmap` loop headers so green constants like `bail = false` widened into per-iteration `BR_TRUTHY` branches (`1.353 s`), and let half-closed recursive regions overwrite summaries with truncated base-case fragments (`fib.luac` regressed to `0.167 s` and 149 peeks).

### 4.2 The Monotonicity Invariant

> **`vmap`, `hdrmap`, `RecOp` edges, and `SK_CYCLE` stubs are strictly append-only and never invalidated or retraced.**

All specialization decisions for a call site must happen **on the first compile pass** in `vm/jit/inline.qz`, using only local/immutable facts so forward LBBV emits already-inlined blocks into `RecOp` from Iteration 0 and `vm/jit/loop.qz` optimizes them cleanly in one closed-world pass.

---

### 4.3 Part A — First-Pass Pure Green-Callee Probe (`EMIT_DISCARD` + `force_generic=1`)

**Why `try_inline_call` skips `exec_loop(add3_proto, ...)` today:**
`can_inline_args_spec` in [`vm/jit/inline.qz`](../../vm/jit/inline.qz#L55-L91) gates on unspecialized `proto_body_words(q) <= 256` (`exec_loop` is ~8,000 words), so `exec_loop(sub_p, 0, ...)` is never inlined without manual `Path A` — even when `@.interpret sub_p` specializes it down to ~3 micro-ops (`add3`).

**Mechanism:** When `try_inline_call` sees a direct non-variadic, non-tail call to `q` (`q.cfunc == null`) carrying at least one `VF_GREEN` constant argument (`gmask != 0`) where `can_inline_args_spec` rejected *only* due to bytecode size:

1. **Read-Only Probe Memo Cache (`ProbeCache` on `G_JIT` or helper):**
   - Key: `(q, gmask, gvals[0..7])` (exact green inputs — immutable once inserted, never stores `VEntry*`, never invalidated).
   - Value: `{ verdict = PROBE_NONE | PROBE_LEAF | PROBE_SELF_REC, shape_pure = 0 | 1 }`.
2. **Bounded `EMIT_DISCARD` + `force_generic = 1` Dry-Run (on cache miss):**
   - Construct an isolated entry `JitState` carrying ONLY the green `gvals` in `LOC_CONST` (all non-green arguments marked `FK_ANY`, `REP_BOX`, and `force_generic = 1` so **zero** speculation, **zero** peeks, and **zero** `vmap`/`hdrmap`/`code_cur`/`stub_cur`/`rec_buf`/`st.*` mutations occur!).
   - Run LBBV step-by-step over a tiny stack-local BFS worklist (`MAX_PROBE_BLOCKS = 8`, `MAX_PROBE_STEPS = 128`, `MAX_PROBE_CALLS = 2`) with `g_jit.emit_target = EMIT_DISCARD`.
   - Bail cleanly (`PROBE_NONE`) immediately if:
     - a backedge / repeated `(proto, pc, entry_gstate)` cycle (an in-callee interpreter loop inside user code) is reached,
     - any non-self call (`CALL_CLO`, `CALL_DYN`, `CALL_META`, `CALL_STATIC` to `target_proto != q`) is encountered,
     - `extent js` or step/block/call budgets exceed bounds, or
     - a branch hits > `MAX_PROBE_BLOCKS` arms.
   - If every reachable normal exit is `RET`/`RET_0`/`RET_PASS` (or base + `CALL_STATIC -> q` self-calls only):
     - Classify as `PROBE_LEAF` (0 calls) or `PROBE_SELF_REC` (only self-calls `target_proto == q`), recording `shape_pure = 1` iff no `SETF`/`SETI`/`SETG`/mutation op ran on any reachable arm.
3. **First-Pass Inlining Decision (Strict Monotonic):**
   - `PROBE_LEAF`: inline up to `js.idepth < 2` directly via `enter_inlined_frame` on Iteration 0 (eliminates `CALL_STATIC`, `callee` guards, `BOX_INT`/`GUARD_INT`, and FP spills immediately — and turns `main` in `inline.luac` into a pure Loop Region on its very first compilation!).
   - `PROBE_SELF_REC`: inline at most 1 level when `js.proto == q and js.idepth == 0`; at `js.idepth >= 1`, emit `CALL_STATIC` passing `pure_call = probe.shape_pure` to `emit_postcall_continuation` so `SAVE_EPOCH_FP`/`CHECK_EPOCH_FP` are elided cleanly from the first compile (Note: Stage 1 + `LA_DROP` already runs `fib.luac` in `0.036–0.038 s` without self-unrolling!).
4. **Defensive Fix in `region_extract_dag` (`is_func != 0`):**
   - If a specialized function entry ever has `SK_CYCLE` fire before its recursive arm closes, ensure `region_extract_dag(..., is_func=1)` rejects partial extraction (`return 0`, letting exponential backoff re-arm `SK_CYCLE`) whenever any `fwd[]` block has an unresolved non-cold `SK_EDGE`/`SK_RETURN` inside a recursive arm, rather than freezing a truncated base-case-only fragment.

---

### 4.4 Part B — Slot-to-Slot Alias Hoisting (`slot_alias[]`) in `vm/jit/loop.qz`

Even with `add3` inlined into `main` on Iteration 0, Lua's bytecode convention moves the callee closure into a scratch register (`R2 = R0`, i.e., `fp[32] = fp[56]`) right before `OP_CALL`, then reuses `fp[32]` (`R2`) inside the loop while restoring `fp[32] = fp[56]` before the backedge:
- At the loop header (`pc 147`), `reg2` (`fp[32]`) holds a copy of invariant `fp[56]` (`f`) on every iteration, yet [`loop_discover_aliases`](../../vm/jit/loop.qz#L1797-L1823) currently only aliases **header registers (`r0..r8`)** to invariant slots (`alias_slot[L] = s`).
- Consequently, the 4 invariant callee checks (`BR_NTAG f`, `GUARD_SHAPE f`, `UNBOX_PTR_GET_FIELD f.proto`, `GUARD_SHAPE proto`, `GUARD_EQ_K proto`) remain inside the 1-block loop body instead of hoisting to the preheader.

**Extension (`slot_alias[s]` in `LoopCtx`):**
- Track `slot_alias[s]` (`0 <= s < max_fp`) symmetrically alongside `alias_slot[L]`: if `slot[s]` is written inside the loop (`inv_slot[s] == 0`), not an invariant input itself, and on every backedge (`0..nback-1`) `back_sv[k][s]` equals `slot_in_vn[s2]` of an invariant slot `s2` (`inv_slot[s2] != 0`):
  - Set `slot_alias[s] = i16 s2`.
  - In `loop_build` pass 2 (`b == 0`): initialize `slot_in_vn[s] = slot_in_vn[s2]` (and mark `v0_fp_live[s2] = 1`).
  - In `loop_emit` Phase 0 (preheader): emit a single `NE_BITS_RR` guard checking `fp[s] == fp[s2]` (bailing to `v0.code` if the initial pre-loop entry didn't satisfy the equality).
- **Result:** All `add3` callee/proto/upvalue checks hoist cleanly into the loop preheader, reducing `inline.luac`'s loop body to pure unboxed integer arithmetic (`~5` micro-ops, matching LuaJIT's `0.23 s`).

*(Awaiting explicit approval of this Stage 2 design before modifying any runtime/JIT files.)*

---

## 5. Stage 3: Immutable Closed Upvalues in `examples/lua55_meta.qz`

Even after Stage 1 & Stage 2, `fib.lua`'s recursive calls execute `OP_GETUPVAL` (`upvs[0]` -> `u.open -> u.v -> callee.proto -> GUARD_EQ_K`) because Lua upvalue cells are currently mutable tables (`[ open = false, v = clo, f_R = nil, reg = 0 ]`).

1. **Static `OP_SETUPVAL` Scan in `pack_proto` ([`examples/lua55_meta.qz:139`](../../examples/lua55_meta.qz#L139)):**
   - During `pack_proto`, scan `raw_code` for `OP_SETUPVAL` (`op == 10`) and record which upvalues of child/sibling protos are ever written (`upv_mut[idx]`).
2. **Freeze Immutable Cells & Closures ([`examples/lua55_meta.qz:471`](../../examples/lua55_meta.qz#L471)):**
   - When `OP_CLOSURE` instantiates a closure whose upvalues are already closed (`!open` or self-rec) and never written by `OP_SETUPVAL`:
     - Freeze the upvalue cell `@.freeze [ open = false, v = val, ... ]`, the `cupvs` vector, and the closure table (`@.freeze`) when all its upvalues are frozen!
   - In `exec_loop`, pass `@.interpret upvs_in` only when `st.upvs` is frozen (`OF_SEALED`? Or rely on existing `VF_GREEN` + `OF_SEALED` propagation in [`vm/jit/ops.qz:920`](../../vm/jit/ops.qz#L920), which automatically propagates `VF_GREEN` across `getf` / `geti` on `@.freeze` containers!).
3. **Zero-Cost Result:**
   - `upvs[0].open`, `upvs[0].v`, `callee.proto`, and `GUARD_EQ_K callee == fib_clo` all constant-fold to **0 instructions** in forward LBBV!
   - Because `upvs` ceases to carry a non-green dynamic table shape across `CALL_STATIC`, `has_surviving_shapes` drops to `0`, eliminating `SAVE_EPOCH_FP` / `CHECK_EPOCH_FP` automatically as well.

---

## 6. Verification & Benchmark Plan

Every stage must pass full verification with **0 warnings (`-Wall -Wextra -Werror`)** before moving to the next:

1. **Build & Bootstrap:** `make bootstrap && make -j$(nproc)`
2. **Lua 5.5 Self-Tests & Regression (normal + `GC_STRESS=1`):**
   - `./quartz --no-pe examples/lua55_meta.qz --self-test`
   - `./quartz --no-pe tests/t155_lua55_meta.qz`
   - `GC_STRESS=1 ./quartz --no-pe examples/lua55_meta.qz --self-test`
   - `GC_STRESS=1 ./quartz --no-pe tests/t155_lua55_meta.qz`
3. **Full Test & Fixpoint Suites:**
   - `make -j$(nproc) test`
   - `./tests/pe/run.sh`
   - `make test-embed`
   - `make verify-fixpoint`
   - Tier-1 (`--tier=interp`) spot parity check on `fib.luac` and `t155_lua55_meta.qz`.
4. **Benchmarks & Micro-Op Inspection:**
   - `./quartz --no-pe --uops examples/lua55_meta.qz /tmp/lua55_bench/fib.luac` (verify `PROLOGUE A=28` -> `PROLOGUE_K`, dead FP ops gone, Stage 2 unroll ops, Stage 3 upvalue fold).
   - Wall-clock comparison (median of 3 runs) on all 6 Lua 5.5 benchmarks (`loop`, `dbl`, `field`, `alloc`, `inline`, `fib`) vs. LuaJIT 2.1, plus native `bench/fib.qz` and AWFY regression check (`cd`, `deltablue`, `json`, `nbody`, `queens`, `sieve`, `permute`).
