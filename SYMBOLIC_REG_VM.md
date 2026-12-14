# Symbolic Register VM: Pure Partial Evaluation All the Way Down

### *"No optimization passes are needed—only the symbolic sibling of the register VM over already-recorded micro-ops, plus backward demand for physical registers."*

---

## 1. The Core Insight: Exact Futamura Symmetry Across Both Levels

Transition 1 ([`PE.md`](PE.md), [`vm/sym/`](vm/sym/unit.qz), [`vm/gen/semantics.qz`](vm/gen/semantics.qz)) proved a simple principle: you do not need a pass pipeline (constant folding, dead-branch elimination, inlining heuristics, GVN, scalar replacement) to compile a language cleanly. You take the interpreter itself, build its **symbolic sibling** from the exact same semantics source of truth, and run it in its head over abstract `(known | virtual | unknown)` values. What can run runs; what cannot run is emitted as the residue.

Looking closely at our runtime compiler ([`vm/jit/`](vm/jit/unit.qz)), all remaining complexity came from **breaking that symmetry at Level 2**:

```text
Level 1 (Static PE — already pure & generated):
  wordcode ──▶ Stack VM (sv_*)             ──▶ runs bytecode directly
           ──▶ Symbolic Stack VM (ss_*)    ──▶ partially evaluates wordcode ──▶ residual wordcode

Level 2 (Runtime PE — exact mirror):
  wordcode ──▶ Level 2a: Online LBBV       ──▶ records micro-op region (`RecOp` slices)
               (vm/jit/ops.qz + state.qz)      (first run = peel; runtime facts guarded once)
           ──▶ Level 2b: Symbolic Reg VM   ──▶ partially evaluates micro-ops ──▶ virtual residual
               (vm/jit/sreg.qz, from SEM.T)
           ──▶ Tiny Backward Lowering      ──▶ exact demand + physical regs  ──▶ steady-state V0'
               (vm/jit/sreg_lower.qz)          (`ih_*` Tier 1 or `st_*` Tier 0)
```

Because **everything in Level 2 is already lowered to micro-ops**—tag/shape/meta guards, branches, `LOAD_FP*`/`STORE_FP*`, `BOX_*`/`UNBOX_*`, `G2F`/`F2G`/`I2F`/`F2I`, `GET_FIELD`/`SET_FIELD`, `GROW_*`, `ALLOC_*`, `SAVE_EPOCH_FP`/`CHECK_EPOCH_FP`, `PROLOGUE_*`, `CALL_*`, and `RET*`—evaluating those recorded micro-ops symbolically with the **Symbolic Register VM** collapses **every** manual pass in [`vm/jit/loop.qz`](vm/jit/loop.qz) and [`vm/jit/inline.qz`](vm/jit/inline.qz) into pure partial evaluation:

| Classic Compiler Problem / Prior Ad-Hoc Fix | How the Symbolic Register VM Solves It by Pure PE |
|---|---|
| **Loop peeling & preheader hoisting** (`S0 -> S1 -> S2`, `loop_hoist`, `loop_hoist_pure`) | **Deleted.** Plain online LBBV execution *is* the peel. The first pass establishes runtime facts/guards cleanly; the count-1 revisit compiles `V0'` from that post-peel state. |
| **Forward blindness & guard repetition** (`GUARD_INT`, `GUARD_SHAPE`, `GUARD_EQ_K`, `CHECK_EPOCH_FP`) | Proven facts stay attached to virtual `SVal`s and virtual `epoch_ver`. Already-satisfied guards **run in the symbolic head and leave zero ops**. |
| **`STORE_FP` → `LOAD_FP` & `reg0..reg4` spill churn** (`s0..s4`, `reg2 -> s2 -> nil -> reg2`) | Virtual `fp[slot]` holds the exact `SValId`. Storing to `fp` and reloading yields the exact same `SValId` (0 ops), even across calls and returns. |
| **Box / unbox / repr ping-pong** (`BOX_INT`/`ZX_U32_64`, `F2G`/`G2F`, `BOX_PTR`/`UNBOX_PTR`) | `MOV_*` and conversions update pure virtual coercion links on `SVal` (0 ops). Arithmetic reads the underlying raw `SVal`; boxing is materialized only if a consumer/exit demands `DEM_BOX`. |
| **Header aliasing** (`loop_discover_aliases`: `fp[32] == fp[56]`, `x = y`) | Aliased slots already point to the **same `SValId`** in `SState`. Guards on `x` automatically refine `y`. No alias pass exists. |
| **`MOV_RR` shuffles between blocks / inline boundaries** | Symbolic evaluation never pins hardware registers (`r0..r7`, `f0..f7`); physical homes are chosen once at the end over the minimal virtual residual. |
| **Non-escaping tables/grows** (`ALLOC_TABLE`, `ALLOC_GROW` across blocks/calls) | `SV_VOBJ` tracks fields virtually field-by-field (`mat_rec` twin). If never escaped, allocation & field stores vanish completely. |
| **Non-recursive inlining** (`exec_loop(add3, 0)` in `inline.luac` blocked by `proto_body_words <= 256`) | **No predictive bytecode-size gate, no `FuncSummary`, no `EMIT_DISCARD` dry-run, no `LSplice`, no `VE_STALE`.** `CALL_STATIC` is just a micro-op: if not already on the active symbolic call stack, step straight into `target_ve`'s micro-ops and fold `PROLOGUE` + callee guards + `RET` away. |
| **Recursive specialization** (`exec_loop(fib, 0)` in `fib.luac`, `RF_SPEC` equivalent) | Active cycle on symbolic call stack → emit residual `CALL_STATIC` to the specialized entry `F0'`. If callee has `VE_FUNC_EPOCH_PURE`, caller's `CHECK_EPOCH_FP` folds away too. |
| **Dead stores & unused computations** (`func_compact_frame`, `loop_demand`, DSE) | Backward demand pass walks from loop back-edge and exit roots over the minimal residual `SResOp[]`: only demanded ops, live dirty `fp` slots, and compact frame slots are emitted. |

---

## 2. Zero Counters: Count-1 One-Shot `SK_REVISIT` on Cycle-Closing Edges

Today, [`vm/jit/emit.qz`](vm/jit/emit.qz#L1273-L1356) injects `UOP_LOOP_TICK` (`LOOP_THRESH_GREEN = 8`, regular `64` / exponential backoff `LOOP_THRESH_GREEN << (2 * loop_ver)` in [`vm/jit/loop.qz:3023`](vm/jit/loop.qz#L3023)) backed by runtime counter memory (`csi.aux_val`), which both burns hot-loop instructions on countdown iterations and complicates invalidation.

With the **peel-first + count-1 revisit** architecture, runtime counters disappear completely:

- **Delete `UOP_LOOP_TICK`**, delete `LOOP_THRESH_GREEN`, and replace `SK_CYCLE` counter-decrement logic with a single **one-shot `SK_REVISIT`** trigger (**count = 1**, zero memory counter in the fast path).

### Unified Trigger Rule (Loops and Functions)

Whenever plain online LBBV (`CM_LAZY`) emits a control transfer closing a cycle back to an already-visited `VEntry` `V0`:

1. **Loop Closing Edge (`Vk -> V0` where `V0` reaches `Vk`, [`emit_edge_to_ve`](vm/jit/emit.qz#L1323)):**
   - First time `Vk -> V0` runs (end of Iteration 0 = end of the peel): control hits the unpatched edge (`SK_REVISIT` stub in `stub_cur` — just `LAZY_STUB` with `csi`, zero counter decrement!).
   - **`SK_REVISIT` runs once** (`sreg_compile_cycle`), builds the steady-state `V0'` (starting from `Vk`'s post-peel symbolic state `S_peel`), emits the entry bridge if any registers must be initialized on `Vk -> V0'`, patches `Vk`'s jump site to jump **directly** to `bridge -> V0'`, and deletes itself forever:
     - **0-iteration loop:** never enters `V0`, 0 overhead.
     - **1-iteration loop:** `Vk -> V0` branch is not taken (exits loop directly), `SK_REVISIT` never fires, **0 compile cost**!
     - **2+-iteration loop:** Iteration 0 is the lazy LBBV peel (`V0 -> ... -> Vk`), hits `SK_REVISIT` **once**, builds `V0'`, and iterations `1..N-1` run pure zero-counter `V0'`.

2. **Multi-Arm Warmup (Cold `if/else` or `GuardTree` Arm Waking Up Later):**
   - Inside `V0'`, untaken internal branches and `GuardTree` misses remain cold exit stubs (`SK_EDGE` / `SK_GTREE_MISS`).
   - If a cold arm wakes up on iteration `k`, plain LBBV compiles the new arm lazily until it rejoins `V0` with a new `Vk_new -> V0` edge.
   - That newly emitted `Vk_new -> V0` edge carries its own one-shot `SK_REVISIT` (since `V0.loop_ver < LOOP_MAX_VER`), which triggers **one** re-specialization `V0''` absorbing the newly woken arm, patches all `Vk -> bridge -> V0''` and `in_sites`, and increments `V0.loop_ver`.
   - Once `V0.loop_ver == LOOP_MAX_VER` (`4`), any further rare edge patches straight to `V0`'s latest `bridge -> V0'` (zero re-compilation, bounded work).

3. **Recursive Function Call Edge (`Fk --(CALL_STATIC)--> F0` where `F0` is `VE_IS_ENTRY`):**
   - Look at `fib(32)`:
     - Call `fib(32) -> fib(31) -> ... -> fib(1) -> base RET` compiles lazily in plain LBBV: `F0` (`fib` entry) now has its base-case `RET` block recorded on `F0.ops` / `GuardTree`.
     - As soon as a **recursive call** back to `F0` (`(F0.flags & VE_IS_ENTRY) != 0`) executes **after `F0`'s `RecOp` DAG contains at least one `RET` leaf** (`region_has_ret(F0)`), count-1 `SK_REVISIT` fires once! (Waiting for at least one `RET` in `F0`'s DAG guarantees the base case—e.g., `n < 2`—is present before compiling `F0'`, avoiding the early-leaf failure where an unrecorded recursive branch looked dead.)
     - **`SK_REVISIT` compiles `F0'`** directly from `F0`'s entry ABI state using the exact same `sreg_eval_region`, patches all `CALL_STATIC` sites targeting `F0` (`in_sites`) to `F0'`, and vanishes forever!
     - If `F0` has green specialization (`exec_loop(fib, 0, n)`), **`F0` keeps `(VF_GREEN)` constants in its `entry_key`**, giving a clean specialized `F0'` per green `(proto, pc)` — the exact Level-2 twin of Transition 1's `RF_SPEC`!

4. **Non-Recursive Callee Functions (`exec_loop(add3, 0, ...)` inside `inline.luac`):**
   - No special entry counter needed at all!
   - During Iteration 0 of the outer loop (`V0 -> ... -> Vk`), LBBV compiles `add3` once via ordinary `CALL_STATIC`.
   - When the outer loop hits count-1 `SK_REVISIT` on `Vk -> V0`, the Symbolic Register VM sees the `CALL_STATIC` targeting `add3`'s compiled `VEntry`, checks that `add3` is **not active** on the symbolic call stack, and **steps straight into `add3`'s micro-ops**, partially evaluating the call directly inside `V0'`!

---

## 3. Single Source of Truth: Generating the Symbolic Register VM from `SEM.T`

In [`vm/gen/semantics.qz`](vm/gen/semantics.qz#L1470-L1509), `ss_pieces` wraps each Stack VM micro-op composition automatically so Stack VM and Symbolic Stack VM can never diverge. For the Register VM, [`vm/spec/jit_spec.qz`](vm/spec/jit_spec.qz#L830-L1082) **already imports `SEM.T` as the single source of truth** and fails at build/staging time (`@.error`) if any scalar template in `SEM.T` is missing from `SCALAR_UOP_RULES`!

Right now `SCALAR_UOPS` decodes structure (`cls`, `dst`, `s0`, `s1`, `s2`, `dst_rep`, `s*_dem`, `UF_HAS_BAIL`, `UF_HAS_GC`, `UF_HOIST`). We extend `SCALAR_UOP_RULES` in [`vm/spec/jit_spec.qz`](vm/spec/jit_spec.qz#L869-L951) with **exact symbolic semantics** per template:

1. **`sym_kind` (how the Symbolic Register VM steps the op):**
   - `SYM_MOV`, `SYM_MOV_IMM`, `SYM_FMOV_IMM`
   - `SYM_CONV(from_rep, to_rep)` (`BOX_INT`, `ZX_U32_64`, `BOX_PTR`, `UNBOX_PTR`, `G2F`, `F2G`, `I2F`, `F2I`, `BOX_BOOL`, `BOX_CPTR`, ...)
   - `SYM_PRIM1(prim)` / `SYM_PRIM2(prim)` / `SYM_PRIM2_I(prim)` / `SYM_PRIM2_K(prim)` — `prim` resolved directly against `SEM.PRIMS` (`PRIM_ADD`, ..., `PRIM_LT`, ..., `PRIM_BAND`, ...) so constant folding calls the **exact generated `prim_fold1` / `prim_fold2`** from `sem_gen.c`!
   - `SYM_WRAPPED_INT(prim)` (`WADD_*`, `WSUB_*`, `WMUL_*`, `WNEG_R` — folding uses modular `int32` semantics without overflow bail)
   - `SYM_FP_LD(rep)`, `SYM_FP_ST(rep)`, `SYM_FP_ST_IMM`
   - `SYM_GUARD_TAG(tg)`, `SYM_GUARD_SHAPE(is_p)`, `SYM_GUARD_GKIND(is_p)`, `SYM_GUARD_META(is_p)`, `SYM_GUARD_EQ_K`, `SYM_TEST_VAL_BIT`, `SYM_TEST_SHAPE_BIT(is_p)`, `SYM_CHECK_EPOCH_FP`, `SYM_SAVE_EPOCH_FP`, `SYM_BUMP_EPOCH`
   - `SYM_BR_CMP(prim, is_imm, is_neg, is_f64)`, `SYM_BR_TRUTHY(is_truthy)`, `SYM_BR_TAG`, `SYM_BR_GKIND(is_p)`, `SYM_BR_META(is_p)`, `SYM_JMP`
   - `SYM_ALLOC_OBJ(kind, scope)`, `SYM_ALLOC_GROW(kind, scope)`
   - `SYM_FLD_LD(rep)`, `SYM_FLD_ST(rep)`, `SYM_FLD_ST_K`
   - `SYM_GROW_LEN`, `SYM_GROW_LD(gkind)`, `SYM_GROW_ST(gkind, is_k)`
   - `SYM_CALL_STATIC`, `SYM_TAILCALL_STATIC`, `SYM_CALL_DYN`, `SYM_TAILCALL_DYN`, `SYM_CALL_CFUNC`, `SYM_CALL_SYSV`, `SYM_CALL_META`
   - `SYM_PROLOGUE(nargs)`, `SYM_RET(nrets)`, `SYM_LOAD_UPV`, `SYM_LOAD_FP_UPV`, `SYM_LOAD_GLOBAL(is_mut)`, `SYM_STORE_GLOBAL(is_k)`
   - `SYM_OPAQUE` (escaped fallback / side-effecting barriers like `PRINT`, `ERROR_*`, `SCOPE_*`)

2. **Generated Step Dispatcher (`JIT_SPEC.emit_sreg_step`):**
   - Just like `emit_uop_decode` ([`vm/spec/jit_spec.qz:993`](vm/spec/jit_spec.qz#L993)) and `emit_uop_encode` ([`vm/spec/jit_spec.qz:1046`](vm/spec/jit_spec.qz#L1046)), `vm/spec/jit_spec.qz` generates the C `switch (tpl_idx)` inside `vm/jit/sreg.qz` with every `sym_kind` and `PRIM_*` bound automatically from `SEM.T` and `SEM.PRIMS`.
   - Any new scalar template added to `vm/gen/semantics.qz` forces `jit_spec.qz` to give it a `sym_kind` at compile time — **impossible to miss or drift**.

3. **Unfusing During Recording (`RecOp`):**
   - Fused micro-ops only exist in final machine output (`ubuf`). Because `RecOp` records **before** `ubuf` fusion ([`BACKWARD_RESIDUAL_LBBV.md §2`](BACKWARD_RESIDUAL_LBBV.md#L71-L125)), every `RecOp.id` is strictly one of `SCALAR_UOPS` — there is no duplicated fused-op evaluator to maintain.

---

## 4. The Symbolic Register VM (`vm/jit/sreg.qz`)

The Symbolic Register VM executes recorded `RecOp` DAGs in memory, operating on **virtual SSA values** (`SValId`) rather than pinned hardware registers.

### 4.1 Core Data Structures

```quartz
enum SValKind = [
  SV_UNDEF = 0,
  SV_CONST = 1,   -- known 64-bit Val (`kval`) + integer/dbl/ptr view
  SV_PARAM = 2,   -- loop-entry or cold unknown input (`param_kind`: GPR/FPR/FP/HEAP, idx)
  SV_OP    = 3,   -- result of an emitted virtual `SResOp` (`res_op`)
  SV_VOBJ  = 4,   -- non-escaping `ALLOC_TABLE` / `ALLOC_GROW` (`vobj_id`)
  SV_EPOCH = 5,   -- symbolic `g_vm.shape_epoch` token (`epoch_ver`)
  SV_PHI   = 6    -- block/loop-header phi (`phi_slot` / `phi_id`)
]

struct SVal = [
  id          = u16,
  kind        = u8,
  rep         = u8,     -- native representation of this value (`REP_INT`, `REP_F`, `REP_PTR`, `REP_BOX`)
  flags       = u8,     -- `SVF_GREEN`, `SVF_IMMUT` (@.freeze), `SVF_IS_PTR_PARAM`
  _pad        = arr u8 3,
  fact        = Fact,   -- known `Fact` (`FK_ANY`, `FK_TYPED`, `FK_SHAPE`, `FK_CLOSURE`, `FK_META`, `FK_GKIND`, `FK_RANGE`)
  kval        = Val,    -- when `SV_CONST`: boxed 64-bit `Val`
  kraw        = u64,    -- when `SV_CONST`: unboxed int32/ptr/dbl bits matching `rep`
  def_op      = i32,    -- `SResOp` index when `SV_OP`, or `vobj_id` when `SV_VOBJ`, or `epoch_ver` when `SV_EPOCH`
  link_box    = u16,    -- algebraic identity: boxed `SValId` of this raw `INT`/`F64`/`PTR` (or self)
  link_unbox  = u16,    -- algebraic identity: raw `INT`/`F64`/`PTR` `SValId` of this boxed `SVal`
  hash        = u32     -- hash-cons key `(tpl_idx, in0, in1, a, k64, mem_ver)` for `UC_PURE` / invariant loads
]
```

**Why `link_box` / `link_unbox` are so clean (zero conversion optimization passes):**
- Starting from an unboxed int `i`: `BOX_INT` creates (or looks up) a boxed view `b` with `b.link_unbox = i` and `i.link_box = b`, **without emitting any op**.
- Next instruction does `ZX_U32_64` / `GUARD_INT` + use as `DEM_INT` on `b`: `UNBOX` follows `b.link_unbox -> i`! Both the `BOX_INT` and the unbox/guard vanish before lowering ever runs.
- Symmetrically, `F2G` followed by `G2F`, `BOX_PTR` followed by `UNBOX_PTR`, or `I2F` followed by `F2I` follow the direct link when exact, emitting nothing unless a consumer actually demands a different representation (`DEM_BOX` on return or dynamic call).

```quartz
struct SVObjField = [ key = u32, is_idx = u8, _pad = arr u8 3, val = u16 ]

struct SVObj = [
  used      = u8,
  kind      = u8,     -- `VK_OBJ` or `VK_LIST`
  escaped   = u8,
  alloc_rep = u8,
  gkind     = u8,
  scope     = i8,     -- -1 heap, 0 S0, 1 S1
  _pad      = u16,
  alloc_op  = RecOp,  -- original `ALLOC_*` template + holes if later materialized
  mat_val   = u16,    -- materialized `SValId` once `escaped != 0`
  nfld      = u16,
  flds      = arr SVObjField SREG_VOBJ_MAX_FLDS
]

struct SHeapEntry = [
  base_v = u16,       -- object `SValId`
  off_k  = u32,       -- byte offset (field) or constant index (grow)
  val    = u16,       -- current `SValId`
  mem_gen = u32,      -- generation when written (for invalidation)
  is_ptr = u8, _pad = arr u8 3
]

struct SCallFrame = [
  ve        = ptr VEntry,
  fp_base   = u16,    -- offset into `SState.fp[]` for this callee
  ret_pc    = i32,    -- caller's resume cursor in `RecOp` stream
  blk_idx   = i32,    -- caller's current `RecBlock` index
  op_idx    = i32,    -- caller's next `RecOp` index
  ret_dst   = i16     -- SResBlock / continuation index
]

struct SState = [
  gpr       = arr u16 NREGS,       -- `SValId` currently in architectural GPRs `r0..r7, t0..t2`
  fpr       = arr u16 NFREGS,      -- `SValId` currently in architectural XMMs `f0..f7`
  fp        = arr u16 MAX_SYM_FP,  -- `SValId` in virtual frame slots `0..MAX_SYM_FP-1`
  fp_dirty  = arr u64 4,           -- bitset of virtual `fp` slots modified relative to entry
  fp_max    = u16,
  fp_base   = u16,                 -- current call's base frame offset (`0` at outer region)
  epoch_ver = u32,                 -- symbolic epoch counter (incremented on `BUMP_EPOCH` / impure call)
  heap_gen  = u32,                 -- symbolic heap generation (incremented on unknown write / impure call)
  nvobjs    = u16,
  vobjs     = arr SVObj SREG_MAX_VOBJS,
  nheap     = u16,
  heap      = arr SHeapEntry SREG_MAX_HEAP,
  depth     = u8,                  -- active `SCallFrame` depth
  frames    = arr SCallFrame SREG_MAX_CALLS
]
```

And the **virtual residual IR** (`SResOp`, `SResBlock`, `SExit`) emitted only for what could **not** run in the head:

```quartz
struct SResOp = [
  id        = u32,        -- dense node id `0..nsops-1`
  tpl_idx   = u16,        -- scalar `SCALAR_UOPS` index
  cls       = u8,
  flags     = u8,
  out_val   = u16,        -- `SValId` produced (0 if side-effect / guard / branch / jmp)
  in0       = u16,        -- input `SValId` 0 (0 if none)
  in1       = u16,        -- input `SValId` 1 (0 if none)
  in2       = u16,        -- input `SValId` 2 (0 if none)
  a         = u64,        -- template operands (`off`, imm, etc.)
  b         = u64,
  k64       = u64,
  k64b      = u64,
  pc        = u32,        -- source pc for stack traces & debug info
  qhint     = u8,
  dead      = u8,         -- set by backward demand pass
  _pad      = u16,
  exit_id   = i32,        -- for `UC_GUARD` / cold branch arm: index into `exits[]`
  t_blk     = i32,        -- for `UC_BRANCH` / `UC_JMP`: target `SResBlock` (-1 = header loop back / cold exit)
  t_kind    = u8,         -- for uninlined `CALL_STATIC` etc.
  t_ptr     = ptr void
]
```

---

### 4.2 Exact Micro-Op Symbolic Evaluation Rules (`sreg_step`)

Every recorded `RecOp` in a block is stepped sequentially against the current `SState`:

1. **`MOV_RR`, `FMOV`, `MOV_IMM`, `FMOV_IMM`:**
   - Pure state transfer (`S.gpr[dst] = S.gpr[src]`, `S.gpr[dst] = sconst(k64)`). **0 ops emitted.**

2. **`UC_CONV` (`BOX_INT`, `ZX_U32_64`, `BOX_PTR`, `UNBOX_PTR`, `G2F`, `F2G`, `I2F`, `F2I`, `BOX_BOOL`, ...):**
   - If input `v` is `SV_CONST`: apply exact C conversion at compile time → produce new `SV_CONST`. **0 ops emitted.**
   - If algebraic inverse exists (`v.link_unbox` / `v.link_box` matches the requested representation): return that linked `SValId` directly. **0 ops emitted.**
   - Otherwise create a lazy conversion `SVal` (`SV_OP` or paired `SResOp` flagged lazily) and cache `(link_box, link_unbox)`.

3. **`UC_FP_LD` (`LOAD_FP`, `LOAD_FP_F`, `LOAD_FP_P`) & `UC_FP_ST` (`STORE_FP*`, `STORE_FP_IMM`):**
   - Slot index `sl = S.fp_base + int(op.a >> 3)`.
   - `STORE_FP`: `S.fp[sl] = convert_to_box_link(S.gpr/fpr[src])`, mark `fp_dirty[sl]`. **0 ops emitted.** (Any `STORE_FP` needed at a cold exit or after an uninlined call is emitted **only** by the backward exit/safepoint demander!)
   - `LOAD_FP*`: read `S.fp[sl]`. If `sl` was never read/written since entry, allocate `SV_PARAM(PARAM_FP, sl)` on first read and store it into `S.fp[sl]`, so subsequent reads return the exact same `SValId`! Unbox virtually to `REP_INT`/`REP_PTR`/`REP_F` as requested. **0 ops emitted.**

4. **`UC_PURE` (Arithmetic, Bitwise, Comparison):**
   - Inspect `in0` (`and in1`).
   - If all inputs are `SV_CONST`: call generated `prim_fold1` / `prim_fold2` (or wrapped `int32` op for `W*`).
     - If `prim_fold*` succeeds (no overflow / div-zero): replace result with `SV_CONST`! **0 ops emitted.**
   - Otherwise look up `(tpl_idx, in0, in1, a, k64)` in the current path/dominating hash-cons map (pure GVN/CSE):
     - Hit → reuse existing `SValId` (**0 ops emitted**, e.g. duplicate guard-checked math).
     - Miss → append `SResOp`, create new `SV_OP` `SValId` tagged with `d_rep` and deduced `Fact` (e.g., `ADD_RR` → `FK_TYPED(TG_INT)`), put in destination `gpr`/`fpr`.

5. **`UC_GUARD` (`GUARD_INT`, `GUARD_DBL`, `GUARD_TABLE`, `GUARD_GROW`, `GUARD_CLOSURE`, `GUARD_SHAPE[_P]`, `GUARD_GKIND[_P]`, `GUARD_META[_P]`, `GUARD_EQ_K`, `TEST_VAL_BIT`, `CHECK_EPOCH_FP`):**
   - Evaluate predicate symbolically against `v = S.gpr[src]` (`v.kind`, `v.fact`, `v.kval`, `v.flags`):
     - **Proven true** (e.g., `GUARD_INT` on `SV_PARAM` with `FK_TYPED(TG_INT)` from peel; `GUARD_SHAPE` on unmutated shape; `GUARD_EQ_K` on `SV_CONST(k)` or `(VF_GREEN)`; `CHECK_EPOCH_FP` when `S.fp[sl]` holds `SV_EPOCH(v)` with `v == S.epoch_ver`): **guard folds away completely — 0 ops emitted!**
     - **Proven false:** execution along this path ALWAYS bails → terminate this symbolic path cleanly directly into the bail target (cold exit / `StubInfo`), eliminating unreachable fall-through code!
     - **Unknown at compile time:** emit virtual `SResOp` guard attached to a cold `SExit` holding `(S, op.b_kind, op.b_ptr)` and **refine `v.fact`** on the surviving fall-through path (and for `CHECK_EPOCH_FP`, reset `S.fp[sl] = SV_EPOCH(S.epoch_ver)`), so any later guard on `v` (or an alias pointing to `v`!) folds away automatically.

6. **`UC_BRANCH` (`BLT_*`, `BGE_*`, `BEQ_*`, `BNE_*`, `BR_FALSY`, `BR_TRUTHY`, `BR_TAG`, `BR_META*`, `BR_GKIND*`):**
   - Evaluate condition against `in0` (, `in1`):
     - **Known (`SV_CONST`):** jump directly in the symbolic evaluator to the taken `t_ptr` or fall-through block — **0 ops emitted, dead arm never visited!**
     - **Unknown, and BOTH arms belong to the recorded `VEntry` DAG (`op.t_kind == RL_VE` or `RL_GTREE`):** emit virtual branch `SResOp`, push pending join work item for `t_ptr` with a fork of `S`, and continue on fall-through (diamond arms merge via `sreg_merge_at`!).
     - **Unknown, and one arm is unresolved (`RL_STUB` / outside region):** emit virtual branch with that arm as a cold `SExit` (`ex.exit_state = snapshot(S)`), and continue only along the hot in-region arm!

7. **`ALLOC_*`, `GET_FIELD*`, `SET_FIELD*`, `GROW_LEN`, `GROW_GET_*`, `GROW_SET_*` (Exact `vm/sym/` `VObj` + `heap` Model):**
   - `ALLOC_TABLE*` / `ALLOC_GROW*`: allocate a fresh virtual `SVObj` in `S.vobjs[]` and put `SV_VOBJ(vid)` in `gpr[dst]` (**0 ops emitted**).
   - `GET_FIELD` / `SET_FIELD` on un-escaped `SV_VOBJ`: read/write `vobjs[vid].flds` in symbolic state (**0 ops emitted**).
   - Escape of `SV_VOBJ` (passed to uninlined `CALL_*`, stored into global or escaped heap, returned from function region, dynamic `SETI` if needed): materialize `alloc_op` + `SET_FIELD` ops once, set `vobjs[vid].escaped = 1`, set `vobjs[vid].mat_val = res_sval`, so cycles terminate cleanly (exact twin of [`mat_rec` in `vm/sym/emit.qz:256`](vm/sym/emit.qz#L256-L310)).
   - On non-virtual `SVal` (parameter / escaped table / grow):
     - `GET_FIELD` / `GROW_GET_*` / `GROW_LEN` checks `S.heap[(base_v, off)]`: if already known in the current `heap_gen` (or if `base_v` is immutable/`@.freeze` such as Lua's `Proto` constants or frozen upvalues!), reuse that `SValId` (**0 ops emitted!**). Otherwise emit virtual load `SResOp` and record the loaded `SValId` in `S.heap` so subsequent loads of the same invariant field (e.g., `proto.code` or frozen `callee.upvs`) fold away too!
     - `SET_FIELD` / `GROW_SET_*`: invalidate potentially aliasing non-frozen entries in `S.heap`, bump `heap_gen` for dynamic writes, store known constant offset write into `S.heap`, and emit the virtual store `SResOp` (unless the object never escapes!).

8. **Epoch Micro-ops (`SAVE_EPOCH_FP`, `BUMP_EPOCH`, `CHECK_EPOCH_FP`):**
   - `SAVE_EPOCH_FP(slot)`: sets `S.fp[fp_base + slot] = SV_EPOCH(S.epoch_ver)` (**0 ops emitted**).
   - `BUMP_EPOCH`: increments `S.epoch_ver`.
   - `CHECK_EPOCH_FP(slot)`: if `S.fp[fp_base + slot]` is `SV_EPOCH(v)` with `v == S.epoch_ver`, **emits NOTHING**! That means inside any loop or recursive callee that never bumps `shape_epoch`, both `SAVE_EPOCH_FP` and `CHECK_EPOCH_FP` collapse to zero instructions!

9. **`CALL_STATIC` / `TAILCALL_STATIC` / `CALL_CLO` / `PROLOGUE_*` / `RET*` (Exact Twin of Transition 1's [`enter()`](vm/sym/ops.qz#L728)):**
   - First check if `target` resolves to a compiled `VEntry *tve` (via `op.t_ptr` when `RL_VE`, or `vlookup` when `callee` register is `SV_CONST(clo)`).
   - **Rule A — Active Cycle (Recursive Call):**
     Is `tve` equal to `root_v0` or already present on `S.frames[0..S.depth-1]` (matching `(tve, green_const_args)`)?
     - **YES:** Recursive cycle! **Do not inline.** Instead:
       - Escape any `SV_VOBJ` arguments or globals reachable from them.
       - Emit residual `SResOp(CALL_STATIC, target = tve)` taking virtual `gpr[0..nargs-1]` (or packed args).
       - Note side effects from `(tve.flags & VE_FUNC_PURE) / (tve.flags & VE_FUNC_EPOCH_PURE)`: if epoch-pure, **do NOT increment `S.epoch_ver`** (so post-call `CHECK_EPOCH_FP` still folds away completely!). If not heap-pure, bump `S.heap_gen` (wiping mutable heap entries, while keeping `@.freeze` constants intact).
       - Return fresh `SV_OP(CALL_STATIC)` in `S.gpr[0]`.
   - **Rule B — Non-Active Compiled Callee (`tve != null && tve.ops != null`):**
     Does `S.depth < SREG_MAX_CALLS` and `S.fp_base + callee_ext <= MAX_SYM_FP`?
     - **YES:** **Just enter it and keep running symbolically!** (No unspecialized `proto_body_words` check! No dry-run probe! No `FuncSummary` size guess!)
       - Save a lightweight **rollback checkpoint** `(nsops_0, nvals_0, nvobjs_0, S_caller)`.
       - Push `(tve, S.fp_base, resume_cursor)` onto `S.frames`, advance `S.fp_base += caller_frame_ext`.
       - Enter `tve`'s `RecOp` stream directly with current `S.gpr[0..7]` / `S.fpr[0..7]`!
       - `PROLOGUE_*` zeros/inits callee virtual `fp[S.fp_base ..]` (**0 ops emitted**); callee guards/loads/stores fold against the caller's known/guarded `SVal`s; `RET` pops `S.frames`, restores `S.fp_base` (preserving caller's virtual `fp` slots untouched across the call!), keeps `S.gpr[0]` as the returned `SValId`, and resumes caller at `resume_cursor`!
       - **Bailout Safety Cap:** if stepping `tve` emits more than `SREG_INLINE_OP_BUDGET` residual ops, hits an uncompiled `RL_STUB` / opaque `CALL_DYN` that does not cleanly become a cold exit, or overflows `MAX_SYM_FP`: **rewind to the rollback checkpoint** and fall back to emitting residual `CALL_STATIC tve`!
   - **Rule C — Builtins / FFI / Uncompiled Targets (`CALL_CFUNC`, `CALL_SYSV_*`, `CALL_META`):**
     - Fold `@.arity`, `@meta.of`, immutable `string @eq/@ne`, `@.freeze` identity, etc. if all inputs are `SV_CONST`; otherwise materialize any escaping `SV_VOBJ` arguments and emit the residual call `SResOp`, updating `S.heap_gen`/`S.epoch_ver` if impure.

---

## 5. Unified Fixed Point for Loops AND Functions

### 5.1 One Engine: `sreg_eval_region(hdr_ve, init_S, is_loop)`

Notice how **loops** and **functions** share **95% of the exact same code**:

- **Entry State Construction:**
  - **Function (`is_loop == 0`, triggered on count-1 `SK_REVISIT` of recursive `F0`):**
    Initialize `S_entry` directly from `F0.snap` (`JitState`): registers holding `LOC_CONST` + `(VF_GREEN)` become `SV_CONST`, others become `SV_PARAM` carrying `F0`'s `Fact`s and native `rep`s; `fp_base = 0`; `epoch_ver = 1`. Call `sreg_eval_region(F0, S_entry, 0)`.
  - **Loop (`is_loop == 1`, triggered on count-1 `SK_REVISIT` of `Vk -> V0`):**
    1. Build `S_entry` from `V0.snap` (`epoch_ver = 1`).
    2. **Fact-Gathering Peel Replay (emit = OFF):** Step `sreg_step` along the executed peel blocks `V0 -> ... -> Vk` (from `V0` to `si.rec_ve`) so every guard, `LOAD_FP`, alias, `SV_VOBJ`, and invariant load that ran during Iteration 0 updates `S_peel`!
    3. Re-normalize `S_peel`: surviving `SV_VOBJ`s allocated during the peel stay virtual or materialize cleanly; every `SV_PARAM` / `SV_OP` already proven during the peel retains its refined `Fact` and `SV_CONST` / `SV_VOBJ` identity in `S_peel`!
    4. Call `sreg_eval_region(V0, S_peel, 1)`.

- **Loop Header Widening / Fixed Point (Inside `sreg_eval_region` when `is_loop == 1`):**
  Exactly mirroring [`back_edge` in `vm/sym/merge.qz:855-915`](vm/sym/merge.qz#L855-L915):
  1. Snapshot header checkpoint `(H = S_init, res_ckpt)`. Allocate header `SV_PHI` placeholders for every register / virtual `fp` slot / non-constant value live at `V0`.
  2. Evaluate `V0`'s region (traversing internal diamonds in RPO order, stepping into non-recursive calls as described in §4.2 Rule B, and emitting cold `SExit`s for untaken stubs).
  3. Whenever execution reaches a back-edge jumping back to `V0` with state `S_back`:
     - **Check `fits(H, S_back)`:**
       - For any `SV_PARAM` / `SV_CONST` / `SV_VOBJ` field in `H`: if `S_back` holds the **identical `SValId`** (loop-invariant! e.g. `proto`, `upvs`, `reg2` saved across `s2 -> nil -> reg2`, invariant table shapes, frozen constants) OR the **same `Fact` & compatible `rep` in an `SV_PHI`** slot → **fits!** Emit `SResOp(JMP -> H_blk)` recording `(phi_slot -> S_back_val)` edges.
     - **If `fits(H, S_back)` fails** (for example: `i` was `SV_CONST(0)` in `S_peel`, now `i + 1` is `SV_OP` `TG_INT`; or a virtual `fp` slot was overwritten; or a `VObj` field changed from constant to unknown):
       - Generalize **only the differing slots** into `SV_PHI(slot, common_fact(H, S_back))` (keeping invariant constants, frozen slots, shapes, and non-varying `SValId`s intact!).
       - Rewind emitted `SResOp`s/`SExit`s back to `res_ckpt` and re-run from generalized `H'`.
       - Because each slot's lattice height is finite (`SV_CONST -> SV_PHI(Fact) -> SV_PHI(FK_ANY)` and escaping `SV_VOBJ` at most once), convergence is guaranteed in 1–3 rounds (**zero** manual `S0->S1->S2` peeling machinery needed!).

---

### 5.2 Concrete Traces: Seeing the Benchmarks Fold

#### Trace A: `inline.luac` (`for i = 1, 300000000 do s = add3(s, i) end`, currently `1.280 s`)
1. **Iteration 0 (LBBV peel):** `V0 -> ... -> Vk` runs once. Along the way, `CALL_STATIC` lazily compiles `exec_loop(add3, 0, ...)` as `VEntry F_add3`. When Iteration 0 finishes and jumps back to `V0`, it hits the count-1 `SK_REVISIT` stub.
2. **`SK_REVISIT` builds `S_peel`:** In `S_peel`, `proto` = `SV_CONST(main)`, `add3` = `SV_CONST(clo_add3)`, `s` and `i` = `SV_PARAM(INT)`, `fp[upvs]` = immutable `SV_CONST` (from `@.freeze`), `reg2..reg4` preserved.
3. **Symbolic Register VM runs `V0 -> ... -> CALL_STATIC F_add3 -> ... -> V0`:**
   - All header guards on `main` (`GUARD_SHAPE`, `GUARD_INT`) are already in `S_peel.fact` → **0 ops**.
   - At `CALL_STATIC F_add3`: `F_add3` is **not** on `S.frames` (`main` is outer loop, not `add3`). Rule B pushes a virtual frame (`fp_base += ext`) and steps into `F_add3`'s `RecOp`s:
     - `PROLOGUE` initializes callee virtual `fp` → **0 ops**.
     - `SAVE_EPOCH_FP` stores `SV_EPOCH(1)` in caller virtual `fp` → **0 ops**.
     - Inside `F_add3`, `GUARD_EQ_K(proto == p_add3)`, `GUARD_EQ_K(pc == 0)`, `LOAD_FP`, `GUARD_INT(a, b, c)`: `p_add3` and `0` are `SV_CONST`, `a` and `b` have `TG_INT` facts → **all vanish (0 ops)**!
     - `ADD_RR` on `s` + `i` and `+ 1` emit **pure virtual `ADD_RR` `SResOp`s**.
     - `RET` pops virtual frame, leaves result `SValId` in `gpr[0]`.
     - Back in caller: `CHECK_EPOCH_FP` sees `S.epoch_ver == 1` → **vanishes (0 ops)**!
     - Save/restore `reg2..reg4 -> fp[s2] -> nil -> LOAD_FP`: `STORE_FP`/`LOAD_FP` forward the original invariant `SV_PARAM` IDs → **all vanish (0 ops)**!
   - At back-edge `Vk -> V0`: loop counter `i` and sum `s` differ (`SV_PHI`); `proto`, `upvs`, `add3`, and invariant registers fit identically → 1 round generalizes `{i, s}`, converges immediately!
4. **Backward lowering (`sreg_lower`):**
   - Pins `{i, s, bound}` in `r0..r2` (`INT`), invariant constants in registers/immediates.
   - Entire `V0'` loop body shrinks to **~4 instructions (`ADD_RI` / `ADD_RR` / `FORLOOP` `BLT`)** — matching `loop.luac` (`0.065 s` vs `1.280 s`, **~20× faster**)!

#### Trace B: `fib.luac` (currently `0.036 s`, `PROLOGUE_7` + 45 ops in `F0`)
1. Base case `fib(1)` compiles `F_fib`'s `RET` arm in LBBV; immediately afterward, `fib(0)` hits count-1 `SK_REVISIT` on `F_fib`.
2. Symbolic Register VM steps `F_fib` from `S_entry` (`PROLOGUE_7`):
   - Both recursive `CALL_STATIC F_fib`s see `F_fib` on `S.frames` → Rule A emits residual `CALL_STATIC F_fib`.
   - When `sreg_lower` finishes lowering `F_fib`, no `BUMP_EPOCH` occurred → `VE_FUNC_EPOCH_PURE` is set, so recursive calls **do not bump `S.epoch_ver`**, and both `SAVE_EPOCH_FP`/`CHECK_EPOCH_FP` disappear!
   - `STORE_FP` / `LOAD_FP` forward `n` cleanly without extra `CHECK_EPOCH_FP`-pinned dead stores; virtual register assignment removes `MOV_RR` chains (`t0 -> r6 -> r5 -> r0`).
   - Backward `fp` compaction compacts only actually live slots across calls (removing dead `PROLOGUE_7` clears).

#### Trace C: `alloc.luac`
- `ALLOC_TABLE` inside the loop body produces `SV_VOBJ`; field writes/reads update `S.vobjs[vid].flds`; at the back-edge the table is dead/overwritten on next iteration → never escapes → **0 allocation ops in `V0'`**.

---

## 6. Tiny Backward Lowering (`vm/jit/sreg_lower.qz`)

Once `sreg_eval_region` finishes, we have a **minimal** DAG/CFG of `SResOp[]` (` typically 4–30 ops`) using unlimited SSA `SValId`s (`1..N`) and abstract `SExit[]`. Lowering converts that clean SSA graph into target micro-ops in **one linear backward + forward pass**:

1. **Backward Demand & Liveness (`sreg_demand`):**
   - Walk blocks in reverse RPO, ops in reverse order:
     - Roots: loop back-edge `SV_PHI` inputs (`JMP`), `RET*` inputs, side-effecting `SResOp`s (`UC_FLD_ST`, `UC_GROW_ST`, `UC_CALL_*`, `UC_GUARD`, `UC_BRANCH`, `UC_BARRIER`).
     - Propagate **value liveness** (`need[val]`) + **exact consumer representation mask** (`dem_mask[val]`: `DEM_INT | DEM_F64 | DEM_PTR | DEM_BOX`) backward along `in0/in1/in2` and `link_box`/`link_unbox`!
       - Any `SResOp` whose `out_val` has `need == 0` and has no side effects is marked `dead = 1`.
       - If every consumer of an `SV_OP` wants `DEM_INT`/`DEM_PTR`/`DEM_F64`, any redundant `BOX_*`/`F2G` stays dead; if a consumer wants `DEM_BOX`, boxing happens lazily where demanded.
     - Propagate **dirty virtual `fp` liveness** backward to compute the **exact minimal dirty `fp` slots** live at each cold `SExit` (`exit.flush_slots[]`) and before each opaque `CALL_*`.
       - For function regions (`is_loop == 0`), remap surviving `fp` slots to dense `0..compact_n - 1` and shrink `PROLOGUE_K` automatically!

2. **Physical Register Allocation & Bridge (`sreg_alloc` + `sreg_emit`):**
   - Linear-scan / live-range coloring over the small virtual `SResOp[]`:
     - **XMM bank (`f0..f7`)** for `REP_F` values (`DEM_F64` / float `SV_PHI`s).
     - **GPR bank (`r0..r7, t0..t2`)** for `INT` / `PTR` / `BOX` values (`r0..r7` survive C-helper fast paths cleanly where preserved; spills use compact `fp` slots above `max_fp`).
     - **`SV_PHI`s at `V0'`'s header** keep fixed home registers across the back-edge; parallel copies resolve swap cycles in one scratch register (`t2`) cleanly before `JMP V0'`.
   - **Peel-to-`V0'` Entry Bridge (`V0'.bridge`):**
     - Allocated in `stub_cur` / code buffer when entering `V0'` from `Vk`: unboxes/loads `SV_PARAM`s (from `V0.snap`'s entry GPRs/`fp` into `V0'`'s header home registers once) and jumps into `V0'` (`hdr_code`). The loop back-edge jumps directly to `V0'` with **zero bridge**.
   - **Cold Exit Stubs (`stub_cur`):**
     - Every `UC_GUARD` bail / cold `UC_BRANCH` / `RL_STUB` emits a tiny cold stub that flushes **only** `exit.flush_slots[]` (reboxing `REP_INT`/`REP_PTR`/`REP_F` to `BOX` only if the cold exit expects boxed `Val`), materializes any live unescaped `SV_VOBJ`, restores `V0.snap`-expected entry registers if needed (expanding `compact_n` back to `orig_nlocals` for function exits when `compact_n != orig_nlocals`), and jumps to the original `StubInfo` or target `VEntry`!
   - **GC Safepoints (`UF_HAS_GC`):**
     - Exact `extent`, `livemask` (live architectural GPRs holding boxed/ptr values at that exact op), and `rawmask` (live unboxed `INT`/`PTR` GPRs) are computed directly from the allocator's live map at each `UF_HAS_GC` op! Live dirty `fp` slots holding GC roots are flushed right before the safepoint.
   - **Vectorization (`vec.qz`):**
     - Preserved with **zero regression**: a clean straight-line single-cycle `SResOp[]` loop runs through `vec_try_emit_loop` before emitting scalar `V0'` (initially via a small `LoopCtx` adapter over `SResOp[]`, then natively over `SResOp[]` in Phase 4).

---

## 7. Implementation & Cleanup Roadmap

Strict ordering rule: **architecture doc approved first → build cleanly in cohesive phases → delete dead code → verify every gate.**

1. **Phase 1 — Single-Source Symbolic Table (`vm/spec/jit_spec.qz`):**
   - Add `sym_kind` + `prim` classification to `SCALAR_UOP_RULES` (with `@.error` completeness guard over `SEM.T`).
   - Emit `JIT_SPEC.emit_sreg_step` dispatcher generator directly from `SCALAR_UOPS` + `SEM.PRIMS`.
   - Verify with `make bootstrap && make -j$(nproc)`.

2. **Phase 2 — Symbolic Register VM + Lowering + Count-1 `SK_REVISIT` (`vm/jit/sreg.qz`, `vm/jit/sreg_lower.qz`, `vm/jit/emit.qz`, `vm/jit/rt.qz`):**
   - Implement `vm/jit/sreg.qz` (`SVal`, `SState`, `SVObj`, `SResOp`, `sreg_eval_region`, peel replay, header widening/fits, `CALL_STATIC` active-stack rule) and `vm/jit/sreg_lower.qz` (backward demand, register assignment, bridge, cold stubs, GC safepoints).
   - Replace `UOP_LOOP_TICK` / `SK_CYCLE` counters with count-1 one-shot `SK_REVISIT` on loop back-edges and recursive function edges (`region_has_ret(F0)` check).
   - Wire `vec.qz` cleanly over straight-line `SResOp[]` loops.

3. **Phase 3 — Delete All Obsolete Machinery (`vm/jit/loop.qz`, `vm/jit/inline.qz`, `vm/jit/ctx.qz`):**
   - Remove [`vm/jit/loop.qz`](vm/jit/loop.qz) (the 3,076-line forward-blind pass pile: `loop_discover_aliases`, `loop_avail`, `loop_hoist`, `loop_hoist_pure`, `func_compact_frame`, `func_save_summary`, `region_extract_dag`).
   - Remove `UOP_LOOP_TICK` (`vm/gen/semantics.qz` + `vm/spec/jit_spec.qz`), `LOOP_THRESH_GREEN`, `VE_FUNC_LEAF` / `VE_FUNC_PURE` / `VE_FUNC_SELF_REC` hacks (keeping only `VE_FUNC_EPOCH_PURE` if still used, or generalizing cleanly), and predictive `proto_body_words` bloat checks on compiled call targets.

4. **Phase 4 — Native `SResOp` Vectorization (`vm/jit/vec.qz`):**
   - Point `vec.qz` directly at `SResOp[]` instead of the `LoopCtx` adapter, finishing the full simplification of `vm/jit/`.

---

## 8. Verification Plan

Every phase is gated on **0 warnings** (`-Wall -Wextra -Werror`) and passing all tests & benchmarks:

1. `make bootstrap && make -j$(nproc)` (0 warnings)
2. `./quartz --no-pe examples/lua55_meta.qz --self-test` and `GC_STRESS=1 ./quartz --no-pe examples/lua55_meta.qz --self-test` (`6/6`)
3. `./quartz --no-pe tests/t155_lua55_meta.qz` and `GC_STRESS=1 ./quartz --no-pe tests/t155_lua55_meta.qz`
4. `--tier=interp` parity checks on `examples/lua55_meta.qz --self-test` and loop/recursion/vector suites
5. `make -j$(nproc) test` (all core + GC + vector + JIT tests)
6. `./tests/pe/run.sh`, `make test-embed`, and `make verify-fixpoint`
7. **Full 6-benchmark Lua 5.5 matrix (NO `--uops` debug printing!)** vs LuaJIT 2.1 (`loop`, `dbl`, `field`, `alloc`, `inline`, `fib`), checking that `inline` drops from `1.280 s` into LuaJIT territory (`~0.06–0.25 s`) while all other 5 benchmarks keep or beat their current times (`fib` `<= 0.038 s`, `loop` `<= 0.065 s`, `dbl` `<= 0.097 s`, `field` `<= 0.053 s`, `alloc` `<= 0.012 s`), plus AWFY vector/object benchmarks.
