# Backward-Residual Loop Compilation in LBBV
### *"Forward LBBV discovers what is known; walking the already-emitted code backward discovers what is needed."*

---

## 1. The Architectural Insight & Why Previous Designs Fought Phantom Problems

Every previous loop design we built (`Design A`, 2-phase `analyze_pe_scc`, and forward `JitState.pe` elevation) tried to optimize loops **going forward through bytecode**:
- Going forward at a loop header, the compiler is **blind to the body**: it does not yet know which locals, table fields, or `grow[c]` elements will be read, which will be overwritten, which will survive calls, or in what hardware representation (`REP_INT`, `REP_F`, `REP_PTR`, `REP_BOX`) consumers actually want them.
- To compensate for forward blindness, we kept piling complex machinery into `state.qz`, `ops.qz`, `emit.qz`, and `region.qz`:
  1. **Multi-step peeling (`S_0 -> S_1 -> S_2` & peel flattening)** just to "discover" loop-carried `LOC_REG` locals and `HS_*_VAL` slots by running bytecode `compile()` 3–4 times.
  2. **2.02 MB `RegCtx` worklists & `js_join` widening rounds** (`42–352 MB` of `memset`) to merge speculative forward register assignments.
  3. **Offline peek replay (`PeekObs`, `ve_record_peek`, `cycle_find_peek`)** and `"left early"` aborts whenever an offline pass lacked a runtime value.
  4. **Dirty `HS_GROW_VAL` / `HS_FIELD_VAL` state threaded through every opcode in `state.qz`, `ops.qz`, `inline.qz`, `ffi.qz`, and `emit.qz`** (`gid_has_surviving_owner`, `flush_dirty_if_sole_gid_owner`, `canon_gids`, `si.tramp` on every `new_stub`, `strip_all_ranges` `gid` Interactions).
  5. **Greedy encounter-order register promotion**, which starved `nbody`'s inner float accumulators (5 bank XMMs) and rotated registers when `> 8` locals were live (`exec_wasm`).
  6. **Over-specialized version keys**, keying on every provable fact instead of `known ∩ demanded`, forcing extra versions on unused ranges/allocations (`immdb` `cnt`) and risking $2^k$ splits across diamonds.

### The Real Solution: Traverse the Already-Emitted Code Backward

When execution in plain LBBV (`CM_LAZY`) reaches a hot loop-closing edge back to `v0`, **we do not need to re-run `compile()` over bytecode at all**:

1. **Forward Lazy LBBV (`CM_LAZY`) has ALREADY done 100% of language-level partial evaluation online:**
   - Runtime types & shapes have been peeked from live registers and guarded.
   - `@.freeze` reads, constant pools, and guest bytecode dispatch ladders (`@.interpret` + `@.stable` `GuardTree`s) have folded away to **0 ops**.
   - Helper functions have been inlined.
   - Non-escaping objects (`LOC_VOBJ`) have already been virtualized across blocks and backedges.
   - Because `CM_LAZY` keeps locals in canonical `LOC_FP` slots, internal `if/else` diamonds have **already merged naturally in $O(k)$ `VEntry` blocks** with zero $2^k$ blowup and zero cold-code overhead (`deltablue`, `cd`, `json`).
2. **And the residual micro-op stream (`PendingOp`s) that LBBV emitted from `v0` down to that backedge is ALREADY SITTING THERE.**
3. **Closing the loop = walking that already-emitted residual micro-op graph BACKWARD from the backedge up to `v0`:**
   - Walking backward over the concrete emitted `UOP_*` graph sees **exact post-PE memory offsets** (`fp[8*slot]`, `ObjTable.slot[idx]`, `ObjGrow.data[c]`), **exact consumer representations** (`DEM_INT`, `DEM_F64`, `DEM_PTR`, `DEM_BOX`), **exact clobbers** (e.g. `CALL_SYSV_F` `libm.sqrt` clobbering XMMs while preserving `r0..r2`), and **exact loop-carried demand counts**.
   - Dead stores, save/restore copies (`s0..s4` and `reg2 -> s2 -> nil -> reg2` in `lua55 inline`), redundant box/unbox pairs, redundant guards, invariant loads, and deferred in-loop heap writes all fall out in **one closed-world pass** over the emitted residual — with **zero peels, zero bytecode re-compilation, zero `PeekObs`, zero `"left early"` aborts, and zero dirty-`HSlot` state in forward LBBV**.

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ 1. FORWARD LAZY LBBV (CM_LAZY — Lean, Canonical, Online)                   │
│    • Locals in canonical LOC_FP; VObj escape virtualization active         │
│    • Online peeking, inlining, @.freeze + @.interpret + @.stable folding  │
│    • Diamonds merge naturally in O(k) VEntries (zero 2^k blowup)           │
│    • Records each VEntry's compact pre-fusion `RecOp` slice (`UOP_*`)      │
│    • Ticks UOP_LOOP_TICK on edges closing a cycle to `v0`                  │
└─────────────────────────────────────┬──────────────────────────────────────┘
                                      │ hot tick fires (8 green / 64 regular)
                                      ▼
┌────────────────────────────────────────────────────────────────────────────┐
│ 2. BACKWARD RESIDUAL DEMAND (vm/jit/loop.qz — Over Already-Emitted RecOps) │
│    • Walk backward from backedge(s) to `v0` to extract closed DAG G(v0)    │
│      (absorbs multi-path diamonds, hot GuardTree arms, AND inner loops!)   │
│    • Pass A (Symbolic Value Numbering on G(v0)):                           │
│      exact `end_val == α` invariance (`reg2 -> s2 -> nil -> reg2`),        │
│      `STORE_FP -> LOAD_FP` forwarding, & alias-free field/grow[c] slots    │
│    • Pass B (Backward Demand Fixpoint from backedge & exit leaves -> v0):  │
│      exact liveness (DSE), consumer representation (`INT`/`F64`/`PTR`),    │
│      depth-weighted register packing (10 GPRs + all 8 XMMs `f0..f7`),      │
│      and minimal header key (`known ∩ demanded`)                           │
└─────────────────────────────────────┬──────────────────────────────────────┘
                                      │
                                      ▼
┌────────────────────────────────────────────────────────────────────────────┐
│ 3. SINGLE RESIDUAL EMISSION ([Preheader] -> [Loop Body] -> [Exit Tramps])  │
│    • Preheader (`v0.cycle_code`): hoisted guards (bail -> `v0.code`!),     │
│      `VGUARD_BOUNDS_K`, hoisted invariant loads, & entry unbox moves       │
│    • Loop body (`hdr_code`): only demanded non-hoisted ops via `ubuf`      │
│      (or AVX2+FMA `vec_try_emit_loop` on linear loops), jumping to `hdr_code`   │
│    • Cold exit/bail trampolines (`stub_cur`): write ONLY dirty heap slots  │
│      + dirty `fp[slot]`s live at that exit's target, jump to `StubInfo`    │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 2. Recording the Emitted Residual Without a Second IR (`RecOp`)

`compile()` already lowers every bytecode operation into unfused `PendingOp`s before `ubuf` superinstruction fusion emits Tier-0 x86-64 stencils (`emit_jit`) or Tier-1 threaded words (`emit_int`).

Recording the pre-fusion `PendingOp`s per `VEntry` requires **zero second IR** and preserves **100% Tier-0 / Tier-1 parity**:

```quartz
enum RecLinkKind = [ RL_NONE = 0, RL_VE = 1, RL_STUB = 2, RL_GTREE = 3, RL_CODE = 4 ]

struct RecOp = [
  id     = i32,       -- exact unfused `UOP_*` id (encodes opcode + D/A/B regs)
  pc     = u32,       -- bytecode PC (for CodeSpan stack traces & profiler)
  qhint  = u8,        -- relocation hint (`QH_DEFAULT`, `QH_GROW_AUX`, `QH_PTR`, `QH_NONE`)
  t_kind = u8,        -- `RecLinkKind` for H_TARGET
  b_kind = u8,        -- `RecLinkKind` for H_BAIL
  flags  = u8,
  a      = u64,       -- `hv[H_A]` (byte offset, immediate A32/AU, or GC extent)
  b      = u64,       -- `hv[H_B]` (immediate B32 or GC livemask)
  k64    = u64,       -- `hv[H_K64]` (64-bit Val/double/ptr literal or GC rawmask)
  k64b   = u64,       -- `hv[H_K64B]` (secondary literal/c_hole when used)
  t_ptr  = ptr void,  -- `VEntry*`, `StubInfo*`, or `code*` for H_TARGET
  b_ptr  = ptr void   -- `StubInfo*`, `GuardTree*`, `VEntry*`, or `code*` for H_BAIL
]
```
*(56 bytes per op; **gated strictly on `js_in_loop(js, js.pc) != 0 or has_any_green(js) != 0`** in `CM_LAZY`, so cold/startup straight-line code in `deltablue`, `cd`, `json`, and the compiler frontend allocates **0 `RecOp` bytes** and runs **0 recording instructions**. Furthermore, `RecOp` is not a separate trace IR that can diverge from execution: it is literally the unfused micro-op stream shared by Tier-0 JIT and Tier-1 interpreter — in contrast to LuaJIT's 1D trace IR + deoptimizer, `RecOp` forms an $O(k)$ multi-path versioned DAG with diamonds and nested loops.)*

On `VEntry`:
```quartz
struct VEntry = [
  code       = ptr u8,
  cycle_code = ptr u8,
  proto      = ptr Proto,
  pc         = u32,
  idepth     = u8,
  flags      = u8,
  in_nsites  = u8,
  _pad       = u8,
  ops        = ptr RecOp,   -- slice of unfused `RecOp`s emitted for this `VEntry`
  nops       = u16,
  loop_ver   = u16,         -- generation counter (allows re-absorbing waking arms!)
  in_sites   = arr Site VE_MAX_IN_SITES,
  snap       = arr u8 1
]
```

**How outgoing edges are captured cleanly in `RecOp`:**
- When `CM_LAZY` emits an edge from `cur_ve` to `dst_ve`:
  - If `emit_edge_reconcile(js, dst_ve.snap)` emits move/box/store `PendingOp`s (inline or in an edge adapter), those adapter `RecOp`s are recorded right before the terminating `RecOp(UOP_JMP, t_kind = RL_VE, t_ptr = dst_ve)`!
  - Wait — look what that buys: **inter-block register shuffles and `LOC_VOBJ` / `LOC_FP` edge reconciliations are explicit `MOV_RR`/`LOAD_FP`/`STORE_FP` `RecOp`s in the graph**, so `loop.qz` doesn't even need `JitState` edge inference between internal blocks — the `RecOp` stream across an edge is **self-contained machine semantics**!
- When an `SK_EDGE` / `SK_RETURN` stub resolves onto `dst_ve` in `jit_resolve`:
  - The originating `RecOp` (stored via `si.rec_op: ptr RecOp` + `si.rec_is_bail: u8`) updates its link from `(RL_STUB, si)` to `(RL_VE, dst_ve)` (with any reconcile ops attached on an adapter `VEntry` stublet if `needs_edge_reconcile != 0`), so the `RecOp` graph updates live as LBBV resolves edges!
- When an `SK_GTREE` stub resolves into a `GuardTree* gt`:
  - Each `gt.targets[i]` points directly to its branch `VEntry*` (`gt.target_ves[i]`), so `RL_GTREE` exposes all `0..gt.n-1` hot specialized targets plus `gt.miss_stub` as a cold exit leaf!
- When an `SK_PEEK` / `SK_OVERFLOW` continuation resolves in-place or out-of-line:
  - In-place tail continuations append onto `cur_ve` (or link as a child `VEntry`), while cold `BAIL` guards (`GUARD_*`, `ADD_RI` overflow) keep `(RL_STUB, b_stub)` unless that bail itself closed back into the loop!

---

## 3. Declarative `UOP` Semantics Table (Derived From `SEM.T`)

Every unfused `RecOp.id` comes from the ~115 scalar templates in `vm/gen/semantics.qz` (`SEM.T`). To guarantee **zero drift without rebuilding 111,036 C stencils**, `vm/spec/jit_spec.qz` classifies every non-vector, non-fused template in `SEM.T` at staging time (combining `SEM.T`'s typed `args` descriptors with explicit effect classes) and **fails at staging time (`@.error`) if any scalar template in `SEM.T` is unclassified**:

```quartz
struct UopMeta = [
  base_op  = u16,   -- canonical template index (`0 .. NTPL-1`)
  d_reg    = i8,    -- destination GPR (`0..10`) or XMM (`0..7`), or -1
  a_reg    = i8,    -- source A GPR (`0..10`) or XMM (`0..7`), or -1
  b_reg    = i8,    -- source B GPR (`0..10`) or XMM (`0..7`), or -1
  d_rep    = u8,    -- produced representation: `REP_NONE`, `REP_BOX`, `REP_INT`, `REP_PTR`, `REP_F`
  a_dem    = u8,    -- demanded representation on A: `DEM_NONE`, `DEM_ANY_BOX`, `DEM_INT`, `DEM_PTR`, `DEM_F64`
  b_dem    = u8,    -- demanded representation on B
  cls      = u8     -- `UC_PURE`, `UC_MOV`, `UC_CONV`, `UC_GUARD`, `UC_FP_LD`, `UC_FP_ST`,
                    -- `UC_FLD_LD`, `UC_FLD_ST`, `UC_GROW_LD`, `UC_GROW_ST`,
                    -- `UC_BRANCH`, `UC_JMP`, `UC_CALL_SYSV`, `UC_BARRIER`
]
```

And a reverse encoder `uop_encode(base_op, d, a, b)` reconstructs the exact `UOP_*` ID after register allocation (`U1`, `U2`, `U3`, `UFG`, `UGF`, `UFF`, `UFFF`, `UFGG`, `UGGF`)!

Look at how tiny the 14 `UopCls` categories are:
1. **`UC_MOV`:** `MOV_RR`, `FMOV`, `MOV_IMM`, `FMOV_IMM`, `SWAP_RR`.
2. **`UC_CONV` (representation coercions — cancel algebraically!):**
   - `BOX_INT` (`INT -> BOX`), `ZX_U32_64` (`BOX/INT -> INT`)
   - `BOX_PTR` (`PTR -> BOX`), `UNBOX_PTR` (`BOX -> PTR`)
   - `F2G` (`F64 -> BOX`), `G2F` (`BOX -> F64`)
   - `I2F` (`INT -> F64`), `F2I` (`F64 -> INT`), `BOX_BOOL`, `BOX_CPTR`.
3. **`UC_GUARD` (pure predicate + `BAIL` leaf; produces fact, 0 state mutation):**
   - `GUARD_INT`, `GUARD_DBL`, `GUARD_NIL`, `GUARD_BOOL`, `GUARD_TABLE`, `GUARD_GROW`, `GUARD_CLOSURE`, `GUARD_ACTOR`, `GUARD_CPTR`, `GUARD_SHAPE[_P]`, `GUARD_SHAPE_K`, `GUARD_GKIND[_P]`, `GUARD_META[_P]`, `GUARD_PROTO[_P]`, `GUARD_EQ_K`, `TEST_VAL_BIT`, `TEST_SHAPE_BIT[_P]`, `CHECK_EPOCH_FP`.
4. **`UC_FP_LD` / `UC_FP_ST` (exact non-aliasing frame slot `slot = a >> 3`):**
   - Loads: `LOAD_FP` (`BOX`), `LOAD_FP_F` (`F64`), `LOAD_FP_P` (`PTR`).
   - Stores: `STORE_FP` (`BOX`), `STORE_FP_I` (`INT`), `STORE_FP_P` (`PTR`), `STORE_FP_F` (`F64`), `STORE_FP_IMM` (`K64`).
5. **`UC_FLD_LD` / `UC_FLD_ST` (inline `ObjTable` slot at `off = a`):**
   - Loads: `GET_FIELD` (`BOX`), `GET_FIELD_G2F` (`F64`).
   - Stores: `SET_FIELD` (`BOX`), `SET_FIELD_I` (`INT`), `SET_FIELD_P` (`PTR`), `SET_FIELD_F` (`F64`), `SET_FIELD_K` (`K64`).
6. **`UC_GROW_LD` / `UC_GROW_ST` (`ObjGrow` element access + `GROW_LEN`):**
   - Loads: `GROW_GET_{U8,I32,F64,VAL}[_NB]`, `GROW_LEN`.
   - Stores: `GROW_SET_{U8,I32,F64,VAL}[_K][_NB]`.
7. **`UC_PURE` (pure ALU, bitops, comparisons — hoistable when operands are invariant & block dominates backedge):**
   - `ADD/SUB/MUL/DIV/MOD/NEG` (`_RR`, `_RI` with `BAIL` overflow; `W*` wrapping; `F*`/`D*`; `X*_FFF`/`X*_FFK`), `BAND/BOR/BXOR/SHL/SHR/BNOT`, `LT/LE/GT/GE/EQ/NE`, `STR_EQ/STR_NE`.
8. **`UC_BRANCH` / `UC_JMP`:** `B*_RR`, `B*_RI`, `FB*_RR`, `XB*_FF`, `BR_*`, `JMP`.
9. **`UC_CALL_SYSV`:** `CALL_SYSV_{I,F,F32,V}` — clobbers `r3..t2` and `f0..f7`, **preserves `r0..r2` and all `fp[]` / Quartz `ObjTable` / `ObjGrow` slots**!
10. **`UC_BARRIER`:** `ALLOC_*`, `GROW_PUSH_*`, `GROW_APPEND_U8`, `GROW_CLEAR_U8`, `SET_FIELD_ADD`, `SET_FIELD_EXT`, `GET_FIELD_EXT`, `SCOPE_ENTER/EXIT`, `CALL_*`, `GENERIC_*`, `PRINT` — preserved in-place with exact memory/GC barrier semantics.

---

## 4. The 3-Pass Backward-Residual Loop Compiler (`vm/jit/loop.qz`)

### 4.1 Closed Subgraph Extraction (Walking Backward From the Closing Edge to `v0`)

When `UOP_LOOP_TICK` fires on an edge `v_back -> v0`:
1. **Forward reachability from `v0`** (bounded to `LOOP_MAX_BLOCKS = 96`) over `RL_VE` and `RL_GTREE` edges collects candidate `VEntry` blocks reachable from `v0` within `v0`'s loop scope (`proto.clo_live[pc] & PCF_IN_LOOP` or `idepth > v0.idepth` or green `@.interpret`).
2. **Backward walk from `v0`'s incoming backedges** keeps **only** blocks that can reach `v0` again:
   $$\mathcal{G}(v_0) = \text{Reach}_{\text{fwd}}(v_0) \cap \text{Reach}_{\text{bwd}}(v_0)$$
   - Any edge leaving $\mathcal{G}(v_0)$ (whether an unresolved `RL_STUB` or a resolved `RL_VE` outside $\mathcal{G}(v_0)$) is recorded as a **side-exit boundary leaf**.
   - Any `UOP_LOOP_TICK` inside $\mathcal{G}(v_0)$ is stripped (0 ticks inside compiled loops!).
   - Blocks in $\mathcal{G}(v_0)$ are ordered in Reverse Postorder (`rpo[0] = v0`), and standard dominance `dom[b]` + **backedge-dominance `dom_back[b]`** (true iff `b` dominates *all* backedges into `v0`) are computed as a single `u64`/`u128` bitmask pass.
   - **Why `dom_back[b]` matters:** an instruction in block `b` executes on *every* continuing iteration iff `dom_back[b] == 1` — the exact condition for unconditional preheader hoisting!

---

### 4.2 Pass A — Symbolic Value Numbering Over $\mathcal{G}(v_0)$ (Invariance, Forwarding & Aliasing)

Before walking backward for demand, one fast RPO sweep assigns compact value IDs `ValId` (`u16`) across $\mathcal{G}(v_0)$:

1. **Header symbolic inputs ($\alpha$):**
   At `v0` entry:
   - Each live incoming register `r0..r7` (from `v0.snap`) gets $\alpha_{\text{reg}[r]}$ with its `v0.snap` `Fact` and `PhysReg.rep`.
   - Each frame slot `fp[s]` (`0 <= s < max_extent`) gets $\alpha_{\text{fp}[s]}$ with its `v0.snap` `Fact` (or `LOC_CONST(k)` if `v0.snap` proves `fp[s]` is constant!).
2. **Algebraic Identities & Memory Forwarding Within Each Block / Dominator Chain:**
   - **Coercion cancellation:**
     - `ValNode` records `raw_int(v)`, `raw_f64(v)`, `raw_ptr(v)`, `boxed(v)`.
     - `BOX_INT(x)` followed by `AS_INT(...)` resolves directly to `x`!
     - `F2G(f)` followed by `G2F(...)` resolves directly to `f`!
     - `BOX_PTR(p)` followed by `UNBOX_PTR(...)` resolves directly to `p`!
     - `MOV_IMM(k)` / `FMOV_IMM(k)` / `STORE_FP_IMM(off, k)` create constant `ValId`s (`VK_CONST(k)`).
   - **Exact `fp[s]` tracking (zero pointer aliasing in QuartzVM!):**
     - `LOAD_FP d, 8*s` sets `val[d] = fp_state[s]` (or `unbox_f(fp_state[s])` for `LOAD_FP_F`, `unbox_ptr(fp_state[s])` for `LOAD_FP_P`).
     - `STORE_FP* r, 8*s` sets `fp_state[s] = box_rep(val[r])`.
     - At block joins (`in_deg >= 2`), if all predecessors have the same `ValId` for `fp[s]`, keep it; otherwise create $\phi_{\text{fp}[s]}$.
   - **Symbolic Loop-Invariance Theorem (solves `lua55 inline`'s `reg2 -> s2 -> nil -> reg2`!):**
     After sweeping $\mathcal{G}(v_0)$, inspect the backedge value `back_fp[s]` reaching `v0` (joining all backedges to `v0`):
     - **Case 1 (`back_fp[s] == α_fp[s]` or `s` is dead in `v0.snap`):**
       `fp[s]` is **symbolically loop-invariant** across the backedge!
       - Even if `fp[s]` was temporarily clobbered and restored mid-iteration (`s2 = reg2; reg2 = nil; reg2 = s2`!), its value at the top of every iteration is **identically $\alpha_{\text{fp}[s]}$**!
       - Every `LOAD_FP` of `fp[s]` before any local overwrite reads $\alpha_{\text{fp}[s]}$, and at the backedge `fp[s]` needs **zero backedge move and zero loop-carried register** if dead (`s0..s4`), or holds the invariant $\alpha_{\text{fp}[s]}$ (`reg2`, `st`)!
     - **Case 2 (`back_fp[s] != α_fp[s]` and `s` is live at `v0`):**
       `fp[s]` is a **true loop-carried $\phi$ variable** (e.g. `sum`, `i`).
3. **Virtualizable Heap Slots (`VSlot`) — Table Fields & Constant-Index Grow Elements:**
   Scan $\mathcal{G}(v_0)$ for `UC_BARRIER` ops (`CALL_*` other than `CALL_SYSV_*`, `GENERIC_*`, `SET_FIELD_ADD`, `SET_FIELD_EXT`, `GROW_PUSH_*`, `GROW_CLEAR_U8`, `SCOPE_EXIT`):
   - **Table fields `(base_α, shape, slot_off)`:**
     When `r_base` traces to a loop-invariant object $\alpha_{\text{obj}}$ whose shape `sh` is guarded (in `v0.snap` or by a `dom_back` `GUARD_SHAPE[_P]` in $\mathcal{G}(v_0)$) and no shape-mutating barrier runs in $\mathcal{G}(v_0)$:
     - **Read-only `(shape, slot_off)`** (0 `SET_FIELD*` to `slot_off` on any pointer of shape `sh` in $\mathcal{G}(v_0)$ — e.g. `callee.proto`, `st.cur_open`, `i_body.x/y/z/mass` in `nbody`!):
       **100% loop-invariant, alias-impossible** → candidate for preheader hoisting!
     - **Read-write `(base_α, shape, slot_off)`:**
       - If no other `base_β != base_α` of shape `sh` touches `slot_off` in $\mathcal{G}(v_0)$ (`field.luac` `t.x`), it is immediately alias-free.
       - If another invariant `base_β` of shape `sh` also touches `slot_off`, emit **one `UOP_VGUARD_NOALIAS(r_α, r_β)` in the preheader** (bailing to `v0.code` if `r_α == r_β`!).
       - Virtualizes into a loop-carried register (initial `GET_FIELD` in preheader, in-loop `SET_FIELD*` deferred to exit/bail trampolines!).
   - **Constant-index `ObjGrow` elements `(base_α, gk, const_idx)`:**
     When `r_g` traces to a loop-invariant `ObjGrow*` $\alpha_g$ of element kind `gk ∈ {GK_U8, GK_I32, GK_F64, GK_VAL}`, index `r_idx` is `VK_CONST(c)` (`0 <= c < 65536`), and no `GROW_PUSH_*` / `GROW_CLEAR_U8` / `CALL_*` / `GENERIC_*` or dynamic-index `GROW_SET_*` of kind `gk` runs in $\mathcal{G}(v_0)$:
     - **Grow aliasing rule (mirrors table fields):** if another invariant `ObjGrow*` $\beta_g \neq \alpha_g$ of the same element kind `gk` accesses index `c` and at least one writes `c`, emit **`UOP_VGUARD_NOALIAS(r_α, r_β)` in the preheader** (bailing to `v0.code` on runtime alias like `axpy_f64(b, b, ...)`!); if any non-invariant base of kind `gk` accesses `c` with a write, do not virtualize `(gk, c)`.
     - Record `max_const_idx[base_α] = max(c)` → **one single `VGUARD_BOUNDS_K(r_g, max_c + 1)` in the preheader** (bailing to `v0.code`) proves every `base_α[c]` access in $\mathcal{G}(v_0)$ in-bounds!
     - **Read-only `base_α[c]`** (`regs[2]`, `regs[3]` in `vm_i32`) → hoist `GROW_GET_*_NB` to preheader!
     - **Read-write `base_α[c]`** (`regs[0]`, `regs[1]` in `vm_i32`, `locals[k]` in `wasm`, `st.R[k]` in `lua55`) → alias-free mutable `VSlot` (initial `GROW_GET_*_NB` in preheader if read-before-write, in-loop `GROW_SET_*` deferred to exit/bail trampolines!).

---

### 4.3 Pass B — Backward Demand Traversal (Backedge & Exit Leaves $\to v_0$)

Now comes the heart of the architecture: **traverse $\mathcal{G}(v_0)$ backward** (in postorder, bottom-up within each block, iterating 2–3 sweeps around the backedge until the finite demand bitmasks stabilize).

At every program point, Pass B tracks four exact demand sets:
1. **`live_val[v]` & `dem_rep[v]`:** whether `ValId` `v` is needed downstream in the loop, and the bitmask of representations demanded by its in-loop consumers (`DEM_INT = 1`, `DEM_F64 = 2`, `DEM_PTR = 4`, `DEM_BOX = 8`).
2. **`live_slot[k]` & `slot_dem[k]`:** for each promotable `VSlot` `k` (`fp[s]`, `(base_α, FIELD off)`, `(base_α, GROW gk, c)`), whether its current value is read downstream **inside the loop** (including across the backedge into the next iteration!) vs **only on cold side exits**.
3. **`dem_guard[op]`:** whether a `UC_GUARD` op's proven fact is actually consumed by a surviving op or needed for type/shape soundness of a surviving memory access.
4. **`use_weight[k]`:** loop-depth-weighted dynamic access count (`+1` per outer-loop read/write, `+8` per inner-loop read/write when $\mathcal{G}(v_0)$ contains a nested loop!).

#### What Pass B Decides Directly From Backward Demand

1. **Dead-Store & Dead-Work Elimination:**
   - Walking backward, a write to `fp[s]` (`STORE_FP*`) is **dead in-loop** if `fp[s]` is overwritten before any read (or `back_fp[s] == α_fp[s]` at the backedge!).
   - If no side exit between that store and the next overwrite reads `fp[s]` (checked via `si.snap` / `proto.loc_live[si.pc]`), the store is **completely dead**!
   - Even if a mid-way side exit *does* have `fp[s]` live in `loc_live[si.pc]`, the store is **not emitted in the hot loop** — Pass A already recorded `fp_state[s] = v` at that exit point, so the **cold exit trampoline** materializes `fp[s] = v` only if that exit is ever taken!
   - Once dead `STORE_FP*` ops vanish, any `BOX_INT`, `F2G`, `BOX_PTR`, `MOV_IMM nil`, or dead calculation that fed *only* those stores now has `live_val == 0` walking backward and **vanishes too**!

2. **Representation Selection by Backward Demand (Zero Box/Unbox Ping-Pong):**
   For each loop-carried `VSlot` `k`:
   - Look at `slot_dem[k]` across all **in-loop** consumers (ignoring cold exits, which box in their trampolines!):
     - `slot_dem[k] == DEM_INT` (and backedge definitions produce `INT`, e.g. `ADD_RI`, `GROW_GET_I32`) $\implies$ **`chosen_rep[k] = REP_INT`** (32-bit zero-extended int in a GPR; 0 `BOX_INT` in loop!).
     - `slot_dem[k] == DEM_F64` (e.g. `XADD_FFF`, `GET_FIELD_G2F`, `GROW_GET_F64`) $\implies$ **`chosen_rep[k] = REP_F`** (unboxed `double` in an XMM `f0..f7`; 0 `F2G`/`G2F` in loop!).
     - `slot_dem[k] == DEM_PTR` (e.g. base of `GET_FIELD`/`SET_FIELD`/`GROW_GET`/`GROW_SET`) $\implies$ **`chosen_rep[k] = REP_PTR`** (unboxed pointer in a GPR; 0 `UNBOX_PTR` in loop!).
     - Mixed or `DEM_BOX` consumers $\implies$ `chosen_rep[k] = REP_BOX`.

3. **Promotion & Clobber-Aware Register Packing by Demand:**
   - **Write-only filter:** a `fp[s]` slot that is *written* in the loop but **never read around the backedge** (`slot_in_loop_reads[k] == 0`) is **not promoted to a loop-carried register** — saving hardware registers for values actually read in the loop!
   - **Available hardware registers inside the compiled loop:**
     - **XMMs:** **all 8 XMM registers `f0..f7`** (not just the 5 `FHOME` bank XMMs! Keeping 1–2 scratch XMMs for intra-block expressions as needed, so up to **6–7 loop-carried/hoisted `double`s** stay in XMMs simultaneously!).
     - **GPRs:** **`r0..r7` + `t0` (`9` GPRs)**, keeping `t1..t2` free as expression/address scratch!
     - **`CALL_SYSV_*` awareness (`nbody` `libm.sqrt`!):** if $\mathcal{G}(v_0)$ contains `CALL_SYSV_*`, Pass B marks `r3..t2` and `f0..f7` clobbered across the call site while **`r0..r2` (`r13..r15`) remain call-preserved** — so loop-invariant / loop-carried pointers (`i_body`, `j_body`, `bodies`) automatically pack into `r0..r2` with **zero spills across `libm.sqrt`**, and floats live *across* `libm.sqrt` stay cleanly in `fp[]` instead of thrashing XMM spill+reload moves!
   - Candidates (`hoisted invariants` + `loop-carried VSlots`) are sorted by `use_weight[k]` descending and assigned hardware registers until the GPR/XMM budget fills; any lower-priority overflow candidates simply remain in `fp[]` / memory with **zero spill rotation**.

4. **Preheader Hoisting (LICM) of Invariant Loads, Guards & Pure Ops:**
   Any instruction `op` in a `dom_back` block whose operands are all loop-invariant:
   - `LOAD_FP*` of an invariant `fp[s]`
   - `GUARD_*` on an invariant value (including `GUARD_TABLE`, `GUARD_SHAPE`, `UNBOX_PTR`, and `GUARD_EQ_K P_add3` on a hoisted read-only `GET_FIELD callee.proto`!)
   - Read-only `GET_FIELD` / `GET_FIELD_G2F` on an invariant object pointer
   - Read-only `GROW_GET_*_NB` covered by the preheader's `VGUARD_BOUNDS_K(r_g, max_c + 1)`
   - Pure ALU / `GROW_LEN` / `UNBOX_PTR` on invariant inputs
   is marked `HOIST_PREHEADER` — emitted **once** in the preheader (bailing straight to `v0.code` if any hoisted guard misses!) and **deleted from the loop body**!

5. **Minimal Demand-Trimmed Entry Contract (`known ∩ demanded`):**
   - Because `v0.cycle_code` starts with its preheader, any external caller reconciling to `v0.snap` already enters `v0.cycle_code` with 0 extra versions.
   - Better yet: Pass B records `v0`'s **demanded entry mask** (only the `v0.snap` `r0..r7` and `fp[s]` facts actually read by the preheader or loop body). Any continuation returning to `(v0.proto, v0.pc, v0.idepth)` (e.g. after a rare side-exit arm!) only needs to match `v0`'s **demanded** facts (`js_fits_demanded`) to jump straight back into `v0.cycle_code` (or directly into `hdr_code` when its registers already match the warm loop header)!

---

### 4.4 Pass C — Single Linear Emission (`[Preheader] -> [Loop Body] -> [Cold Exit Trampolines]`)

Pass C emits strictly through `tile_h` / `ubuf` / `emit_pending` — **100% identical micro-op pipeline for Tier 0 (`--tier=jit`) and Tier 1 (`--tier=interp`)**:

1. **Preheader (`v0.cycle_code`):**
   - Emits all `HOIST_PREHEADER` guards first (**every preheader guard `BAIL` binds directly to `v0.code`!** Why is bailing to `v0.code` 100% sound? Because the preheader has not mutated a single register, `fp` slot, or heap word that `v0.snap` relies on — if we restore any clobbered `v0.snap` bank GPR on miss or test in scratch `t0..t2` first, bailing to `v0.code` runs the exact original LBBV block!).
   - Emits `VGUARD_BOUNDS_K(r_g, max_c + 1)` for each constant-indexed `ObjGrow` (bail $\to$ `v0.code`).
   - Emits hoisted read-only `GET_FIELD*` / `GROW_GET_*_NB` / initial loads of loop-carried `VSlot`s and unboxes entry `LOC_FP` / `REP_BOX` values into their chosen loop registers (`r0..t0`, `f0..f7`).
   - Falls straight into `hdr_code` (64-byte aligned).

2. **Loop Body (`hdr_code`, RPO over $\mathcal{G}(v_0)$):**
   - **AVX2 + FMA fast path (`vec_try_emit_loop`):** if $\mathcal{G}(v_0)$ is a straight-line counted loop (`loop_is_vec_shape` + `loop_build` with `homes_ok = 0`), lower its `LoopCtx` / `LVal` DAG directly through `vec_try_emit_loop` (shared across metatraced green loops, plain JIT loops, and AOT `--sbbv`)!
   - Otherwise, emit each block in RPO:
     - Hoisted ops, dead ops, virtualized `LOAD_FP`/`STORE_FP`/`GET_FIELD`/`SET_FIELD`/`GROW_GET`/`GROW_SET`, and cancelled `BOX`/`UNBOX`/`G2F`/`F2G` ops emit **0 instructions** — they are pure compile-time register map updates!
     - Surviving ALU, non-hoisted memory ops, and branches are re-encoded with the allocated registers via `uop_encode` and pushed into `ubuf` (so superinstruction fusion like `ADD_RI_JMP`, `BGE_RI_JMP`, `UNBOX_PTR_GET_FIELD_F` still fires at full strength!).
     - Internal edges reconcile any $\phi$ register moves and fall through when `dst == rpo[k + 1]` (or `jmp hdr_code` on the closing backedge!).

3. **Cold Exit & Guard-Bail Trampolines (in `stub_cur`, 0 bytes in `code_cur`):**
   At every side-exit branch (`BGE_RI -> exit_stub`) or mid-loop `BAIL` (`ADD_RI` overflow `jo`, mid-loop `GUARD_*`):
   - **Demand-filtered flushes:**
     1. Emit `SET_FIELD*` / `GROW_SET_*_NB` for every `VSlot` heap location currently **dirty** at this program point.
     2. Emit `STORE_FP*` (`STORE_FP_I`, `STORE_FP_F`, `STORE_FP_P`, `STORE_FP`, `STORE_FP_IMM`) **ONLY** for promoted/deferred `fp[s]` slots that are **dirty at this point AND live in the exit target's snapshot** (`proto.loc_live[target_pc]` or referenced by `si.snap`!). Dead temporaries (`s0..s4`) are **never** flushed, even on exits!
     3. Reconcile the live hardware registers `r0..r7` / `t0..t2` / `f0..f4` expected by `si.snap` (or off-loop `ve.snap`) using `emit_abi_moves`, and `jmp si.code` (or `ve.code`)!

4. **GC Safepoint, Write-Barrier & `S0`/`S1` Scope Soundness Inside the Loop:**
   - **Safepoint rooting:** Any surviving `tGC` op (`ALLOC_*`, `GROW_PUSH_*`, `GENERIC_*`) inside the loop body recomputes its `(extent, livemask, rawmask)` directly from the loop register allocator's live GPR map at that instruction (`REP_BOX` $\to$ `livemask`, `REP_PTR` $\to$ `rawmask`), while any live `fp[s]` not in a GPR is already in `fp[0..extent-1]`, and `LOC_CONST` pointers are pinned via `gc_pin_val`.
   - **No GC write barrier & static scope escape:** QuartzVM uses a stop-the-world non-moving Immix collector (`SET_FIELD` / `GROW_SET_VAL_NB` are raw 64-bit stores with zero write barrier), and `S0`/`S1` stack-scope eligibility is decided statically at compile time (`sa_pass`), with `SCOPE_EXIT_*` classified as `UC_BARRIER` so deferred stores never cross a scope teardown.

---

## 5. Compositional Absorption: Inner Loops $\subset$ Outer Loops $\subset$ Whole Program

Because `VEntry.ops[0..nops-1]` records the canonical pre-fusion `RecOp`s emitted by `CM_LAZY` — and attaching `v_in.cycle_code` **does NOT destroy `v_in.ops`** — loops compose outward with zero special cases:

1. **Inner loop `L_in` heats up first (`64` iterations):**
   - `v_in`'s backedge ticks hot.
   - `loop_compile(v_in)` walks $\mathcal{G}(v_{\text{in}})$ backward, hoists `L_in`-invariants to `v_in.cycle_code`'s preheader, virtualizes `L_in`'s inner accumulators, and redirects `v_in`'s incoming & closing edges to `v_in.cycle_code`.
   - When `L_in` finishes its iterations, its exit trampoline restores `L_out`'s live `fp` / registers and jumps into `L_out`'s continuation `VEntry` in `CM_LAZY`.
2. **Outer loop `L_out` heats up (`64` outer iterations):**
   - `v_out`'s backedge ticks hot!
   - `loop_compile(v_out)` extracts $\mathcal{G}(v_{\text{out}}) = \text{Reach}_{\text{fwd}}(v_{\text{out}}) \cap \text{Reach}_{\text{bwd}}(v_{\text{out}})$ over the `RecOp` graph.
   - Because `L_in` enters from `L_out` and exits back into `L_out`, **every block of $\mathcal{G}(v_{\text{in}})$ can reach `v_out` and is automatically included inside $\mathcal{G}(v_{\text{out}})$**!
   - Now watch what Passes A, B, and C do on $\mathcal{G}(v_{\text{out}}) = L_{\text{out}} \cup L_{\text{in}}$:
     - **Cross-loop LICM:** values inside `L_in` that depend only on `L_out` invariants (array bases, table shapes, constant lengths, outer closure fields) hoist **all the way out of `L_in` into `L_out`'s preheader**!
     - **Cross-loop register residency:** `L_out` variables (`i`, `i_body`, outer accumulators) and `L_in` variables are ranked together by `use_weight` (`+8` inside `L_in`, `+1` inside `L_out`), keeping both `L_in`'s hottest variables and `L_out`'s carried registers in hardware GPRs/XMMs **across the `L_out` $\leftrightarrow$ `L_in` boundary with zero exit flush or preheader reload between outer iterations**!
     - **Single absorbed region:** `v_out.cycle_code` emits **one single self-contained native region** containing both `L_out` and `L_in`!
3. **Inductive whole-program convergence + waking arms:**
   - Inductively (`L_innermost -> L_mid -> L_outermost` / VM dispatch loop), every hot nested loop is absorbed into its enclosing loop until the program's steady-state execution runs inside **one single compiled region**.
   - And if a previously cold arm inside a compiled loop later wakes up, resolves in LBBV, and ticks hot (`UOP_LOOP_TICK` on its new closing edge to `v0`, allowed whenever `v0.loop_ver < 4`), `loop_compile(v0)` simply re-runs over the enlarged $\mathcal{G}(v_0)` and updates `v0.cycle_code` — **absorbing the waking arm with zero `"left early"` aborts!**

---

## 6. Three Concrete End-to-End Traces

### Trace 1: `lua55_meta` `inline.luac` (100M Lua Function Calls)
- **What `CM_LAZY` already emitted in $\mathcal{G}(v_0)$ (33 tiny `VEntry` blocks):**
  - Green Lua PCs for `MOVE`, `CALL`, `ADDI`, `RETURN1`, `ADD`, `ADDI`, `LTI`, `JMP` are already folded away.
  - Emitted `RecOp`s contain: `LOAD_FP fp[reg2]`, `GUARD_TABLE`, `GUARD_SHAPE sh_clo`, `UNBOX_PTR`, `GET_FIELD slot[proto]`, `GUARD_EQ_K P_add3`, `LOAD_FP fp[st]`, `GET_FIELD slot[cur_open]`, `GUARD_NIL`, 10 `LOAD_FP`/`STORE_FP` copies saving `reg0..4 -> s0..4` and restoring `s0..4 -> reg0..4`, `STORE_FP_IMM V_NIL` on `reg1..4`, `ADD_RI +3 (jo)`, `ADD_RR sum`, `ADD_RI i + 1`, `BGE_RI i, 100000000 -> exit_stub`.
- **Pass A (Symbolic Value Numbering):**
  - `back_fp[reg2] == α_fp[reg2]` (because `s2 = reg2; reg2 = nil; reg2 = s2` restores $\alpha_{\text{fp}[\text{reg2}]}$!), `back_fp[st] == α_fp[st]`, and `slot[proto]` / `slot[cur_open]` have 0 `SET_FIELD`s in $\mathcal{G}(v_0)$ $\implies$ **all 9 call-guard & field-load ops are functions of $\alpha$ only!**
  - `fp[reg0]` (`sum`) has `back == ADD(α_sum, ADD(α_i, 3))`; `fp[reg1]` (`i`) has `back == ADD(α_i, 1)`.
- **Pass B (Backward Demand):**
  - `s0..s4` and intermediate stores to `reg0..4` have **0 in-loop demand** $\implies$ all 14 `STORE_FP*` / `LOAD_FP` ops + `BOX_INT`s die!
  - `sum` and `i` have `slot_dem == DEM_INT` $\implies$ allocated to `REP_INT` GPRs (`r_sum`, `r_i`).
  - All 9 invariant call/open-upval guards & loads hoist to the preheader (`bail -> v0.code`).
- **Pass C (Emitted Warm Loop Body — ~50 bytes, 1 shot, 0 peels!):**
  ```asm
  hdr_code:
    lea    3(%rdi), %r10d        ; callee: r = i + 3 (or mov $3 + add + jo tramp_ovf0)
    add    %r10d, %edx           ; caller: sum = sum + r
    jo     tramp_ovf1
    inc    %edi                  ; i = i + 1
    cmp    $100000000, %edi
    jge    tramp_exit
    jmp    hdr_code
  ```

### Trace 2: `vm_i32` / `wasm` (`grow.i32` Virtual Register File `regs[0..3]`)
- **What `CM_LAZY` emitted in $\mathcal{G}(v_0)$:**
  `GROW_GET_I32` on `regs[1], regs[2], regs[0], regs[3]` and `GROW_SET_I32` on `regs[1], regs[0]` with bounds checks on every access.
- **Pass A + B:**
  - `r_regs` is invariant $\alpha_{\text{regs}}$ (`GK_I32`), 0 `GROW_PUSH`, constant indices `{0, 1, 2, 3}` (`max_c = 3`).
  - Preheader emits **one** `VGUARD_BOUNDS_K(r_regs, 4)` (bail $\to$ `v0.code`) and hoists read-only `GROW_GET_I32_NB` of `regs[2]` (`r_step`) and `regs[3]` (`r_lim`), plus initial loads of `regs[0]` (`r_i`) and `regs[1]` (`r_acc`).
  - In-loop `GROW_SET_I32` to `regs[0]` and `regs[1]` are deferred (`REP_INT` in `r_i`, `r_acc`), flushing via `GROW_SET_I32_NB` only in `tramp_ovf` and `tramp_exit`.
- **Pass C:** 0 `GROW_GET`, 0 `GROW_SET`, and 0 bounds checks inside the loop!

### Trace 3: `nbody` (`advance` Inner + Outer Loop with `libm.sqrt`)
- **Pass A + B over absorbed `advance` loop:**
  - `CALL_SYSV_F` (`libm.sqrt`) clobbers `r3..t2` and `f0..f7`, preserving `r0..r2`.
  - `bodies` (`r0`), `i_body` (`r1`), and `j_body` (`r2`) pack into `r0..r2` as unboxed `REP_PTR` — **surviving `libm.sqrt` with 0 spills and 0 shape guards**!
  - `i_body.{x,y,z,mass}` have 0 `SET_FIELD`s to `{x,y,z,mass}` in `advance` (only `{vx,vy,vz}` are written).
  - Pre-`sqrt` expressions (`dx, dy, dz, dSquared`) use all 8 XMMs `f0..f7` freely before `CALL_SYSV_F`; values needed after `CALL_SYSV_F` avoid useless XMM spill+reload churn.

---

## 7. The Hard-Yank Refactor Plan (What Gets Deleted vs What Gets Built)

This is a **clean hard-yank replacement**, not an adapter layer over old forward-PE scaffolding.

### 7.1 Yanked Out Completely (~1,400 Lines Deleted + 2.02 MB BSS Gone)
1. **Delete ALL forward virtual-store & `LOC_REG`-local state from forward LBBV (`ctx.qz`, `jit_spec.qz`, `state.qz`, `ops.qz`, `inline.qz`, `ffi.qz`, `emit.qz`):**
   - Delete `HS_GROW_VAL`, `HS_FIELD_VAL`, `HSlot` `VVal` payload, `hslot_put_grow`, `hslot_put_field_val`, `hslot_find_grow`, `hslot_find_field_val`, `hslot_drop_*`, `hslot_clear_grow`, `hslot_reg_is_cache_only`, `canon_gids`. Restore lean 16-byte `KField` (`nkf` / `kf[8]`) for single-block/edge shape-fact caching only!
   - Delete `flush_one_hslot`, `flush_dirty_hslots`, `flush_dirty_for_reg`, `flush_dirty_grow*`, `flush_dirty_field*`, `gid_has_surviving_owner`, `flush_dirty_if_sole_gid_owner`, `edge_surviving_gids`, `has_dead_dirty_hslots`, `flush_dead_dirty_hslots`, `dst_keeps_dirty`, `edge_has_unmatched_dirty`, and `si.tramp` in `new_stub`!
   - Delete `LOC_REG` local promotion in `load_local` / `store_local` / `generalize_backedge_consts` (`state.qz`, `emit.qz`): in forward LBBV + SBBV, locals are **always** `LOC_CONST | LOC_VOBJ | LOC_VVIEW | LOC_FP(bias + l)`!
   - Delete `JitState.pe`, `PeLevel`, `PeHdr`, `PeHdrMap`, `pe_resolve_backedge`, `pe_try_coerce_dirty`, `pe_check_forward_absorb`.
2. **Delete ALL offline bytecode region/SCC machinery (`ctx.qz`, `emit.qz`, `region.qz`, `state.qz`, `ops.qz`):**
   - Delete `RegCtx` (**2.02 MB BSS**), `g_reg`, `RegNode`, `RegFixup`, `RK_SCC`, `is_scc_region()`.
   - Delete `extract_scc_ex`, `analyze_pe_scc`, `reg_run_worklist`, `emit_scc`, `reg_analyze_edge`, `reg_emit_*`, `branch_offcycle_target`.
   - Delete `PeekObs`, `PeekKind`, `ve_record_peek`, `cycle_find_peek`, `VEntry.peeks`, `VE_CYCLE_FAIL`, `cycle_aborts`.
3. **Shrink `region.qz` into `sbbv.qz`:**
   - `js_join` (now simplified: no `JSM_CYCLE_LOCAL`, no `HS_*_VAL` join, no `LOC_VOBJ` backedge join!) is used **exclusively** by AOT `--sbbv` (`vm/jit/sbbv.qz`).

### 7.2 Built Cleanly From Scratch
1. **`vm/spec/jit_spec.qz`:**
   - Generate `UopMeta` (`uop_meta[UOP__COUNT]` or template-range classifier + `uop_encode`) declaratively from `SEM.T` so every scalar `UOP_*` has exact `(d_reg, a_reg, b_reg, d_rep, a_dem, b_dem, cls)` metadata with zero manual drift.
2. **`vm/jit/ctx.qz` & `vm/jit/emit.qz` & `vm/jit/rt.qz`:**
   - Lean `VEntry` with `ops: ptr RecOp`, `nops: u16`, `loop_ver: u16`, `cycle_code: ptr u8`.
   - `RecOp` capture buffer during `CM_LAZY` `compile()` + `emit_edge_reconcile`, linking `RL_VE` / `RL_STUB` / `RL_GTREE` and updating `si.rec_op` on `jit_resolve` (`GuardTree` stores `target_ves[GTREE_MAX]`).
   - Post-reconcile `UOP_LOOP_TICK` on cycle-closing edges (`PE_THRESH_GREEN = 8`, `PE_THRESH_REG = 64`, re-armable up to `loop_ver < 4` when a new arm wakes up).
3. **`vm/jit/loop.qz` (the new self-contained Backward-Residual Loop Compiler, ~700–850 lines):**
   - `loop_extract_dag(v0)` (backward reachability from closing edge to `v0`, RPO + `dom` + `dom_back`, absorbs inner loops & hot `GuardTree` arms).
   - `loop_pass_a_svn()` (symbolic value numbering, coercion cancellation `unbox(box(x)) = x`, `end_val == α` symbolic invariance, alias-free table field & constant-index `ObjGrow` `VSlot` discovery + `max_const_idx`).
   - `loop_pass_b_demand()` (backward demand fixpoint: DSE, consumer representation selection `REP_INT`/`REP_F`/`REP_PTR`/`REP_BOX`, write-only filter, `HOIST_PREHEADER` marking, depth-weighted clobber-aware 9-GPR + 8-XMM register allocation).
   - `loop_pass_c_emit()` (`[Preheader (bails -> v0.code)] -> [Loop Body via ubuf / vec_try_emit_loop] -> [Demand-filtered Cold Exit Trampolines in stub_cur]`).

---

## 8. Verification & Benchmark Gates

1. **Clean Bootstrap & Full Test Matrix:**
   - `make bootstrap && make -j$(nproc)` (`-Wall -Wextra -Werror`, zero `--no-pe` workarounds)
   - `make -j$(nproc) test` (`1748/1748` across all 8 modes including `--gc-audit`, `--interp`, `--sbbv`, `qbin`)
   - `./tests/pe/run.sh` (`14/14`), `make test-embed`, **`make verify-fixpoint`**
   - `GC_STRESS=1` on `t110`, `t111`, `t112`, `t113`, `t120`, `t136`, `t152`, `t154`, `t155`, `t156`, `t159`
   - Tier-1 `--tier=interp` parity on all metatrace/loop suites + `examples/lua55_meta.qz` + `examples/wasm.qz`.
2. **Performance & Code-Quality Gates (both `--time` / pure exec `wall - jit_ms` and whole-process `bench/awfy/run.lua`):**
   - `lua55_meta`: `loop ≤ 66 ms`, `dbl ≤ 105 ms`, `field ≤ 35 ms`, `alloc ≤ 8 ms`, **`inline ≤ 67 ms` (~50-byte warm loop in 1 shot, 0 peels)**, `fib ≤ 98 ms`.
   - `vm_i32` (50M): `≤ 38 ms` (0 `GROW_GET`, 0 `GROW_SET`, 0 bounds checks in loop).
   - `examples/wasm.qz`: 352 MB `RegCtx` `memset` + 1,212 `js_join`s + all `"left early"` aborts eliminated; warm times match or beat `11.5 ms` (`collatz_sum`), `5.1 ms` (`mandelbrot`), `0.6 ms` (`sieve`).
   - `t110_vector_stencils.qz` (`10 vec loops`), `t111_for_vectorization.qz` (`10 vec loops`), `t156_unified_region.qz` (`3 vec loops`).
   - AWFY scale 1 & 10: `sieve` & `queens` compile overhead gone (`< 1 ms`) with pure exec `≤ --no-cycle`; `nbody` & `mandelbrot` improved via 8-XMM + `r0..r2` `CALL_SYSV_F` preservation + outer-loop absorption; zero startup regression on `deltablue`, `cd`, `json`.
