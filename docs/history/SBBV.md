# Static Basic Block Versioning (SBBV) & `.qbin` AOT Compilation

Status: architectural design (`vm/jit/sbbv.qz`, `vm/jit/qbin.qz`; companion to [SPEC.md](../architecture/SPEC.md), [PE.md](PE.md), and [GC.md](../architecture/GC.md)).

QuartzVM already compiles wordcode to native x86-64 in one pass via Lazy Basic-Block Versioning ([`vm/jit/`](../../vm/jit/unit.qz)). **Static Basic Block Versioning (SBBV)**—adapted from Melançon, Feeley & Serrano (*Static Basic Block Versioning*, ECOOP 2024)—turns that same `vm/jit/` UOP + `stencils.bin` pipeline into an **Ahead-of-Time (AOT) native compiler** (`quartz aot`) backed by compact, directly loadable `.qbin` native images (`@loadbin`).

---

## 1. Why SBBV Over QuartzVM UOPs

### Elimination of Cold-Start Compilation Cost
- QuartzVM's steady-state Tier-0 JIT code is already competitive with or faster than LuaJIT (`1.29×` geomean on AWFY at standard sizes, `2.23×` in steady state; with `quartz aot` the standard-size geomean rises to `1.44×`, see [README](README.md#benchmarks-are-we-fast-yet--all-14-benchmarks-vs-luajit-and-node)), yet startup-heavy workloads pay LBBV compilation time on every run (`deltablue`: `26 ms` compile overhead on `17,620` bytecode words; runtime PEG grammar compilation in [DESIGN.md §11.2](../language/DESIGN.md#112-the-plain-way-is-the-fast-way): `235 ms` cold).
- Running SBBV ahead of time pre-compiles hot libraries, user-defined `lbbv.peg` parsers, standalone `.qasm` prototypes, and Quartz's own resident [`vm/prelude/prelude.qz`](../../vm/prelude/prelude.qz) directly into native x86-64 machine code serialized as `.qbin`.

### Zero ABI / Runtime Impedance Mismatch
Because SBBV emits the **exact same `UOP_*` stream and ELF64 copy-and-patch stencils (`stencils.bin`)** used by Tier-0 LBBV rather than inventing a separate C-ABI calling convention:
1. **Shared machine register convention (`VM_CC`):** `preserve_none` pinned `r0..r7` / `r8..r10` GPRs, `f0..f7` SSE/XMM doubles, `fp`, `sp`, `globals`, and `nrets` ([SPEC.md §3](../architecture/SPEC.md#3-machine-model-and-calling-convention)).
2. **Shared runtime model:** Same NaN-boxed `Val`, per-actor Immix + `S0`/`S1` scope stacks, `g_vm.shape_epoch`, and the 36 `RT_SYM_LIST` runtime helpers ([`vm/jit/ctx.qz`](../../vm/jit/ctx.qz)).
3. **Seamless bidirectional calls:** An AOT `.qbin` module can call live JIT-compiled Quartz closures and vice versa without marshaling wrappers, FFI glue, or separate stacks.
4. **Reuses ~90% of `vm/jit/`:** `JitState`, `Fact` (`FK_RANGE` included), `VVal`, `PhysReg`, `VObj`, `emit_abi_moves`, [`vm/jit/ops.qz`](../../vm/jit/ops.qz), [`vm/jit/inline.qz`](../../vm/jit/inline.qz), the `PendingOp` superinstruction window (`59` rules), [`vm/jit/vec.qz`](../../vm/jit/vec.qz), and `emit_jit` stencils already exist.

### Architecture Overview

```mermaid
flowchart LR
    Src["Source (.qz / .qasm)"] --> FE["Frontend + sa_pass<br/>(vm/lang/)"]
    FE --> PE["Optional Transition-1 PE<br/>(vm/sym/, --pe)"]
    PE --> P1["SBBV Phase 1<br/>Abstract CFG Fixed-Point (SbbvGraph)"]
    P1 --> P2["SBBV Phase 2<br/>vm/jit/ UOP + PendingOp + emit_jit"]
    P2 --> QBIN[".qbin Image<br/>Code + QReloc + QStub + QConst + QProto"]
    QBIN --> Load["qbin_load<br/>mmap copy + linear reloc + Proto.entry bind"]
    Load <--> JIT["Live LBBV JIT<br/>(vm/jit/)"]
```

---

## 2. Hybrid AOT+JIT Philosophy: What Is Static vs. Lazy

LBBV waits for runtime observations (`SK_PEEK`, `SK_ENTRY`, `SK_GTREE`) to learn types and hidden-class IDs. At AOT time, some facts are completely process-independent while others only exist once a specific VM process runs:

| Category | Status at AOT Time | How SBBV Handles It |
|---|---|---|
| **Tags (`TG_*`)** (`TG_INT`, `TG_DBL`, `TG_STR`, `TG_BOOL`, `TG_NIL`, `TG_GROW`, `TG_TABLE`, `TG_CLOSURE`, `TG_CPTR`, `TG_ACTOR`) | **100% Static** | Speculative branch/guard splitting (`GUARD_INT`, `GUARD_DBL`, `GUARD_GROW`, etc.) + `: T` entry contracts (`BC_CHECK`). |
| **Grow Element Kinds (`GK_U8`, `GK_I32`, `GK_F64`, `GK_VAL`, `GK_CARRAY`)** | **100% Static** | Propagated from `grow.*`, string literals/`TG_STR`, and `UOP_GUARD_SHAPE` (`shape_id` of grow classes is fixed at startup for `g_string_class`, or guarded speculatively via `GK_*`). |
| **Integer Intervals & Symbolic Grow Lengths (`FK_RANGE`)** | **100% Static** | Full `RHI_MAX`, `RHI_CONST`, `RHI_SYM`, `RHI_SYM_EQ`, `VF_GID_*`, `RangeNarrow`, unchecked `GROW_*_NB`, and overflow-free `WADD`/`WSUB`/`WMUL`. |
| **Unit-Local Closures & Inlining (`FK_CLOSURE`, `can_inline_args`)** | **100% Static** | Inlined during Phase 1 or called via `CALL_STATIC` / known unit-local `Proto*`. |
| **Virtual Containers (`VObj`: `VK_CLO`, `VK_LIST`, `VK_OBJ`) & `LOC_VVIEW`** | **100% Static** | Tracked inside Phase 1 blocks and across edges via `join_ctx`; materialized cleanly at merges if differing. |
| **Scope Stack Operations (`S0`/`S1`: `ALLOC_*_S{0,1}`, `SCOPE_ENTER`/`EXIT`)** | **100% Static** | Emitted directly from `sa_pass` opcodes. |
| **Machine Representations (`RepKind`: `REP_BOX`, `REP_INT`, `REP_PTR`, `REP_F`)** | **100% Static** | Carried per version; `emit_state_transition` reconciles mismatches on edges entering merged blocks. |
| **Dynamic Shapes (`FK_SHAPE`) on External Caller Tables, `BC_PATCH`, Cold Paths** | **Runtime-Only** | **Hybrid Mode (default):** drops a serializable `QStub` (`SK_PEEK`, `SK_GTREE`, `SK_OVERFLOW`, `SK_ERR_*`) that patches into `g_jit.stub_cur` on first execution.<br/>**Pure-AOT Mode (`--aot-strict`):** emits closed generic calls (`vm_getf_m`/`vm_setf`) with zero writable runtime stubs. |

### Why `: T` Type Annotations Pull Double Duty
In normal Quartz execution, `fun match(s: str, pos: int)` emits a `BC_CHECK` prologue verifying `s is str` and `pos is int`. Under SBBV, those checks immediately narrow `ctx` at PC `0` to `s: TG_STR (GK_U8, gid=1)` and `pos: FK_RANGE(TG_INT)` on the hot fallthrough block (and relegate the failure path to a single cold `SK_ERR_TYPE` exit). The entire function body compiles unboxed with zero redundant tag checks inside loops.

---

## 3. Phase 1 — Abstract SBBV Fixed-Point (`SbbvGraph`)

In LBBV ([`vm/jit/emit.qz`](../../vm/jit/emit.qz)), native bytes are written eagerly as each block is visited because an existing `VEntry` is never retracted. In SBBV, `BlockMergeSome` can merge two *already-visited* specialized blocks into a single more conservative version and redirect incoming edges—making code emission during traversal invalid.

SBBV therefore separates **Phase 1 (Abstract CFG Fixed-Point, zero bytes emitted)** from **Phase 2 (Single-Pass UOP + Stencil Emission)**.

### 3.1 Core Data Structures (`vm/jit/sbbv.qz`)

Reuses [`vm/jit/ctx.qz`](../../vm/jit/ctx.qz) value/fact types (`Fact`, `VVal`, `PhysReg`, `VObj`, `IFrame`, `JitState`) verbatim:

```quartz
enum SbbvBlockFlags = [
  SB_REACHABLE   = 1,
  SB_SPECIALIZED = 2,
  SB_MERGED      = 4,
  SB_HEADER      = 8    -- proto.leader[pc] == 2 or loop target
]

enum SbbvEdgeKind = [
  SE_FALL     = 0,      -- fallthrough / goto
  SE_BRANCH   = 1,      -- taken conditional branch
  SE_BAIL     = 2,      -- guard failure / speculative fallback
  SE_CALL_RET = 3,      -- continuation after non-inlined call
  SE_TAIL     = 4       -- tail exit edge (no target block inside fn)
]

struct SbbvCtx = [
  js    = JitState,             -- canonicalized state (ser_logical key & hash)
  equiv = arr u16 11,           -- paper §3.1 alias equivalence bitmask across js.v[0..10]
  hash  = u64                   -- fnv(ser_logical(js)) ^ alias_hash
]

struct SbbvEdge = [
  kind      = u8,               -- SbbvEdgeKind
  cond_site = u8,               -- H_TARGET / H_BAIL / H_NEXT selector for Phase 2
  _pad      = u16,
  target_bs = u32               -- index in g_sbbv.blocks (UINT32_MAX if stub/exit)
]

struct SbbvBlock = [
  id        = u32,
  proto_id  = u32,
  pc        = u32,
  idepth    = u8,
  flags     = u8,               -- SbbvBlockFlags
  _pad      = u16,
  merge_to  = i32,              -- -1 if live, else merged SbbvBlock index (BlockLive)
  code_off  = u32,              -- populated during Phase 2
  exit_off  = u32,              -- block end offset for backedge / fallthrough check
  ctx       = SbbvCtx,
  exit_js   = JitState,         -- post-block abstract state for edge-adapter check
  edges     = grow_vec SbbvEdge,
  preds     = grow_vec u32
]

struct SbbvPC = [
  proto_id  = u32,
  pc        = u32,
  limit     = u8,               -- VERSION_LIMIT(bb): 4 for headers, 2 (default) otherwise
  versions  = grow_vec u32      -- indices into g_sbbv.blocks
]
```

### 3.2 Algorithms 1–5 Adapted for QuartzVM

```
procedure SBBV_RUN(prog, default_limit):
  wq <- empty FIFO queue of block IDs
  for each proto q in prog.protos requiring AOT entry:
    ctx0 <- canonical entry SbbvCtx(q, args = FK_ANY)
    bs0  <- BlockNewVersion(q, pc=0, ctx0, wq)
    roots:push(bs0)
  for each discovered static typed entry (q, arg_facts) (<= ENTRY_LIMIT):
    bs_k <- BlockNewVersion(q, pc=0, ctx_k, wq)
    roots:push(bs_k)

  while not wq.empty():
    bs <- blocks[wq.pop()]
    if (bs.flags & SB_MERGED) != 0 or (bs.flags & SB_REACHABLE) == 0:
      continue
    if (bs.flags & SB_SPECIALIZED) != 0:
      continue
    bb_key <- (bs.proto_id, bs.pc, bs.idepth)
    live_count <- count b in pc_table[bb_key].versions where (b.flags & SB_MERGED) == 0
    if live_count > VERSION_LIMIT(bb_key, default_limit):
      BlockMergeSome(bb_key, roots, wq)
      sbbv_prune_reachability(roots)
      continue                              -- if bs was merged, it stays marked SB_MERGED;
                                            -- otherwise re-enqueue or fall through if still live!
    if (bs.flags & SB_MERGED) == 0 and (bs.flags & SB_REACHABLE) != 0:
      BlockSpecialize(bs, wq)
      bs.flags |= SB_SPECIALIZED
```

Key adaptations from Melançon et al. §2.2:
1. **Delayed merging (`live_count > VERSION_LIMIT` checked on pop):** Lets the BFS queue accumulate sibling candidate contexts before `Θ₂` chooses the best pair to merge. Note: when `BlockMergeSome` merges *other* blocks (leaving `bs` unmerged and reachable), `bs` proceeds immediately to `BlockSpecialize` (re-checking `live_count` only if a new merge is needed, or looping `while live_count > limit`).
2. **BFS Reachability Sweep (`sbbv_prune_reachability`) instead of Even-Shiloach:** Whenever `BlockMergeSome` redirects edges and potentially strands specialized downstream blocks, an O(V + E) BFS from `roots` resets `SB_REACHABLE`. Unreachable blocks are ignored by `live_count`, `Θ₂`, and Phase 2 emission—keeping bloat near zero without maintaining dynamic dominator trees.
3. **`BlockLive(bs)` with path compression:** Follows `merge_to` until reaching an unmerged block (`merge_to < 0`), compressing intermediate pointers.

### 3.3 Abstract `InsSpecialize` & AOT Speculative Guard Splitting
During Phase 1, `BlockSpecialize` executes abstractly over `bs.ctx`:
- **Known facts / `LOC_CONST` / `FK_RANGE`:** Evaluates `prim_fold*`, `range_cmp_known`, `is_grow_in_bounds`, `range_add_k`, `range_arith2`, `meta.of`, `@.arity`, and `is_type` identically to LBBV, pruning unreachable branches and rewriting ops in memory to unchecked `_NB` / `WADD`/`WSUB`/`WMUL` variants.
- **Unknown operands (`FK_ANY`) — Speculative Tag Splitting (the core SBBV advantage):**
  Where LBBV halts at `SK_PEEK` waiting to observe a runtime sample, SBBV emits an abstract multi-branch split:
  - `ADD_S` / arithmetic on `FK_ANY`: splits into `ctx_int` (`TG_INT`, `REP_INT` if both operands may be int) → `ctx_dbl` (`TG_DBL`, `REP_F`) → `ctx_bail` (`vm_prim2_m` generic fallback). Notice with `VERSION_LIMIT >= 2`, hot numeric types stay unboxed while the `ctx_bail` arm stays out-of-line at cold offset!
  - `GETI` / `SETI` on `TG_GROW` with unknown `GK_*`: if `--aot-strict` is unset (Hybrid Mode), attaches a `QStub` (`SK_PEEK`) so the exact element kind (`GK_U8`/`GK_I32`/`GK_F64`) is lazily learned once at runtime on first hit—avoiding 4-way static grow-kind duplication on every untyped array access!
  - `CHECK`: narrows fallthrough `ctx` cleanly (`s: str` → `TG_STR`, `GK_U8`) and routes the bail edge to a cold `SK_ERR_TYPE` stub.
  - `JF` / `JT` / `compare_branch`: applies `RangeNarrow` ([`vm/jit/state.qz`](../../vm/jit/state.qz)) on both arms and scrubs liveness (`live_mask`, `loc_live`, `ret_live`) + `range_coarsen_edge` before calling `BlockNewVersion`.
- **Aliasing Propagation (§3.1):** Moves (`PUSH_R`, `POP_R`, `LDL_R`, `STL_R`, `DUP`) update `equiv[slot]` so narrowing `t0` in `if x < a.len` propagates the narrowed `Fact` (and `gid`) back to the canonical local/register slot—matching [`apply_range_narrow`](../../vm/jit/state.qz#L450-L470) across `LOC_REG` + `js.phys[r].sloc` while also handling `equiv` register aliases across stack ops.

---

## 4. The Lattice, Join/Widening (`⊔△`), and Merge Heuristic (`Θ₂`)

### 4.1 Complete Finite-Height Join & Widening Operator (`join_ctx`)

Merging two `SbbvCtx`s (`c1 ⊔△ c2`) MUST produce a sound over-approximation `m` covering every runtime state described by `c1` or `c2`, and MUST have finite ascending chain height so the fixed-point loop terminates cleanly.

#### 1. `Fact ⊔△ Fact`
1. **Identical (`f1 == f2`):** return `f1`.
2. **Both `FK_CLOSURE`:** same `aux` (`proto_id`) → keep `f1`; else → `fk_typed TG_CLOSURE`.
3. **Both `FK_SHAPE`:**
   - Same `tag` and `aux` → keep `f1`.
   - Same `TG_GROW`, different class → `fk_typed TG_GROW` (downgrade any associated `gid` if element kind could widen, or preserve `gid` only if both point to the *same* canonical `gid`).
   - Same `TG_TABLE`, different `shape` → `fk_typed TG_TABLE`.
4. **Integers (`FK_RANGE` / `FK_TYPED TG_INT`):**
   - If either is plain `fk_typed TG_INT` → `fk_typed TG_INT` (except note: if one is `LOC_CONST k`, treat it as `fk_range_const(k, k)` first!).
   - Otherwise join both intervals:
     - `lo = min(range_lo f1, range_lo f2)`
     - `hi`:
       - Equal exact `aux` & `hi_kind` → preserve `hi_kind`/`aux`;
       - Both `RHI_SYM`/`RHI_SYM_EQ` with same canonical `gid` → `fk_range_sym(lo, gid, min(off1, off2), 0)`;
       - Both `RHI_CONST` → `fk_range_const(lo, max(hi1, hi2))`;
       - Otherwise → `RHI_MAX`.
   - **Canonical widening (`range_coarsen_edge` from [`vm/jit/state.qz`](../../vm/jit/state.qz#L450)):**
     - `lo` collapses immediately to `{ INT32_MIN, -1 (only when paired with RHI_SYM*), 0 }`.
     - `hi` collapses to `{ RHI_CONST(255) [when lo >= 0 && hi <= 255], RHI_SYM_EQ(g, off <= 8), RHI_SYM(g, 0|1|4), RHI_MAX }`.
     - If widened to `[INT32_MIN..RHI_MAX]`, returns `fk_typed TG_INT`.
5. **Same `tag` (`tag1 == tag2 && tag1 != 0`):** return `fk_typed tag1`.
6. **Different tags / `FK_ANY`:** return `fk_any ()`.

#### 2. `VVal ⊔△ VVal` (for each live slot in `js.v`, `js.loc`, `js.ret`)
| `v1.loc` | `v2.loc` | Joined Result |
|---|---|---|
| `LOC_DEAD` | anything | If other is live → widen to `LOC_REG`/`LOC_FP` `fk_any()` (only occurs on uninitialized error edges); usually identical via `verify.qz` `live_mask`. |
| `LOC_CONST k1` | `LOC_CONST k2` | If `k1 == k2` → `LOC_CONST k1`. If both `is_int` → `LOC_REG` (or `LOC_FP` for `loc[]`) with `REP_INT` and `range_coarsen_edge(fk_range_const(min, max))`. Same non-int tag → `REP_BOX`/`REP_F` with `fk_typed tag`. Different tags → `REP_BOX`, `fk_any()`. |
| `LOC_VOBJ v1` | `LOC_VOBJ v2` | If `kind` and `aux` and `n` match → keep `LOC_VOBJ`, recursively join `el[0..n-1]`, `stk = min(stk1, stk2)`. Otherwise → widen to `LOC_REG` (`REP_PTR` or `REP_BOX`) with `vobj_mat_fact(v1) ⊔△ vobj_mat_fact(v2)`. |
| `LOC_VVIEW` | `LOC_VVIEW` | If `aux` and `fp_slot` match → keep `LOC_VVIEW`. Otherwise → materialize to `LOC_REG` (`REP_PTR`, `fk_shape(TG_GROW, ...)` / `fk_typed TG_GROW`). |
| `LOC_REG r` | `LOC_FP` / `LOC_REG` | Canonical slot preference: keep `LOC_REG` on bank `0..7` (if either was `LOC_FP` for `loc[]`, keep `LOC_FP` for `loc[]`!). `rep = (rep1 == rep2) ? rep1 : REP_BOX`. `fact = f1 ⊔△ f2`. |

#### 3. Supporting Metadata
- **`VF_GID_MASK`:** Keep canonical `gid` iff both `v1` and `v2` carry the **exact same canonical `gid`**; otherwise clear `VF_GID_MASK` and strip any `RHI_SYM*` referencing dropped `gid`s (`sweep_dead_gids`).
- **`KShape`:** Set intersection on `(obj_slot, shape)` pairs (for AOT, only unit-local `grow` class IDs appear).
- **`IFrame` (`istack`):** Version buckets are keyed by `(proto_id, pc, idepth, call_site_chain)`, so two blocks with different inline stacks never merge into the same `SbbvPC`.

### 4.2 Similarity Heuristic `Θ₂(versions)`
When `live_count > VERSION_LIMIT`, `BlockMergeSome` scores every pair `(bs_i, bs_j)` of live reachable unmerged blocks at `(proto_id, pc, idepth)` and merges the **highest-scoring** pair:

```
score(bs1, bs2):
  s = 0
  if is_error_or_bail_ctx(bs1) != is_error_or_bail_ctx(bs2):
    s -= 16                       -- never pollute a hot unboxed path with a generic/bail path!
  for each live slot v in (v[0..depth+REG_T0], loc[0..nloc]):
    if v1.loc == LOC_CONST and v2.loc == LOC_CONST and v1.kval == v2.kval:
      s += 5
    if v1.loc == v2.loc and v1.fact.kind == v2.fact.kind:
      s += 2
    if v1.fact.tag == v2.fact.tag and v1.fact.tag != 0:
      s += 3
    if v1.loc == LOC_REG and v2.loc == LOC_REG and rep1 == rep2:
      s += 4                      -- matching unboxed machine reps avoid edge adapters!
    if v1.fact.kind == FK_RANGE and v2.fact.kind == FK_RANGE:
      if range_hi_kind(v1.fact) == range_hi_kind(v2.fact): s += 2
      if range_sym_gid(v1.fact) == range_sym_gid(v2.fact) and gid > 0: s += 2
  return s
```

With `VERSION_LIMIT = 2` (paper default) or `4` (at loop headers), this pairs e.g. two unboxed `REP_INT` branches with slightly different constant/interval bounds while isolating any `FK_ANY` / `REP_BOX` bailout version in its own second slot.

### 4.3 Convergence & Termination Proof
1. **Finite block templates:** A program has finitely many `(proto_id, pc, idepth)` tuples (bounded by `MAX_INLINE_DEPTH = 8` and `MAX_SELF_INLINE = 4`).
2. **Bounded versions per block:** Each `(proto_id, pc, idepth)` holds at most `VERSION_LIMIT` unmerged live versions once stabilized.
3. **Finite lattice height (`h <= 6`):**
   - `Fact`: `LOC_CONST ≺ FK_RANGE(coarsened, height <= 3) ≺ FK_TYPED ≺ FK_ANY`, `FK_CLOSURE/FK_SHAPE ≺ FK_TYPED ≺ FK_ANY`.
   - `PhysReg.rep`: `{REP_INT, REP_PTR, REP_F} ≺ REP_BOX`.
   - `VVal.loc`: `{LOC_CONST, LOC_VOBJ, LOC_VVIEW} ≺ LOC_REG/LOC_FP`.
4. **Monotonicity:** Every `BlockMergeSome` strictly ascends in this finite product lattice (or deduplicates to an existing `BlockNewVersion`), and `BlockNewVersion` never re-queues an already seen canonical `ser_logical` state. Therefore the worklist is strictly bounded and guaranteed to reach a fixed point.

---

## 5. Interprocedural SBBV, Inlining & Static Vectorization

1. **Entry Context Discovery (`ENTRY_LIMIT = 4`):**
   - Every reachable `Proto` gets one universal polymorphic entry `(q, pc=0, all args FK_ANY)` bound to `q.entry` so dynamic callers (`CALL_S`, external JIT code) can always enter safely.
   - Whenever a static call site (`CALL_STATIC`/`TAILCALL_STATIC`) is not inlined and passes known arg facts (e.g., `pos: TG_INT`, `s: TG_STR`), SBBV registers a typed internal entry `(q, pc=0, arg_facts)` (up to `ENTRY_LIMIT = 4` per `Proto`) so `CALL_STATIC` jumps straight past entry checks.
2. **Zero-Copy Inlining:** Reuses `can_inline_args_spec` (`size × occurrences × Fib(d) ≤ INLINE_BUDGET = 256`, with `occurrences` the version's ordinal at its pc; `MAX_INLINE_DEPTH = 6`, `MAX_SELF_INLINE = 2`) inside Phase 1. Helper wrappers (`Result` methods, `@check` hooks, `lbbv.peg` combinator helpers) inline and simplify *before* version limits apply.
3. **Static AVX2+FMA Loop Vectorization ([`vm/jit/vec.qz`](../../vm/jit/vec.qz)):**
   - For natural loop headers (`proto.leader[pc] == 2`) whose SBBV Phase-1 subgraph forms a clean counted loop over `GK_F64`/`GK_I32`/`GK_U8` grows, Phase 2 records `VHead` + `TraceOp` steps during block lowering and calls `vec_try_emit` statically.
   - Emits `[preheader -> AVX2+FMA vector loop -> scalar epilogue]` directly into `.qbin` (setting `QBIN_FEAT_AVX2_FMA` in the image header so non-AVX2 hosts transparently reject or fall back to JIT!).

---

## 6. Phase 2 — Single-Pass UOP Emission via Existing `vm/jit/`

Once `SBBV_RUN` finishes, Phase 2 emits native machine code in **one linear pass** over all reachable, unmerged `SbbvBlock`s ordered in **Reverse Post-Order (RPO)**:

1. **Block Emission Loop:**
   - Align loop headers (`SB_HEADER`) to 16/64 bytes (`align_code`), record `bs.code_off = cur - aot_base`.
   - Set `g_jit` cursor to `aot_code_buf` (`jit_aot_mode = 1`), initialize `js` from `bs.ctx.js`, and feed `bs`'s bytecode instructions through [`vm/jit/ops.qz`](../../vm/jit/ops.qz) + `PendingOp` (`UBUF_SLOTS = 64`, 59 fusion rules) + [`emit_jit`](../../vm/jit/emit.qz#L534-L558).
   - Because RPO places hot fallthrough successors immediately after their predecessor, `emit_jit`'s stripped trailing `E9 <NEXT>` tail jumps fall through directly with zero jump overhead!
2. **Edge Adapters for Merged Targets:**
   - Along any outgoing edge `(bs_src → bs_dst)`:
     - Look up `src_exit_js` and `dst.ctx.js`.
     - If `needs_state_transition(src_exit_js, dst.ctx.js) != 0` (e.g., an unboxed `REP_INT` branch joining a merged `REP_BOX` block), emit an edge adapter into the block's tail via `emit_state_transition` (which invokes `emit_abi_moves`) followed by `UOP_JMP`.
     - If `dst` is already the immediately following RPO block and needs no state transition, emit **zero bytes**!
3. **Internal PC32 Backpatching & External Relocation Recording:**
   - Instead of invoking `write_reloc` with live runtime pointers for external symbols, AOT emission inspects each [`StencilHole`](../../vm/jit/ctx.qz#L25) emitted by `emit_jit`:
     - **`H_NEXT`:** resolved immediately inside `aot_code_buf`.
     - **Internal `H_TARGET` / `H_BAIL` (`SbbvBlock` target):** recorded in an internal fixup list `(patch_off, kind, add, target_bs_id)` and backpatched with `RK_PC32` once all `bs.code_off`s are assigned.
     - **External / runtime target:** emitted into the `.qbin` `QReloc[]` section (§7).
4. **Source-Accurate `CodeSpan` Generation:**
   - Emit `[lo_off, hi_off, FrameLoc[0..n-1]]` using unit-local `proto_id`s so `vm_error` / `jit_resolve_frame` print exact stack traces (including inlined functions!) for AOT code.
5. **Optional Future `--native-c` Backend (Additive):**
   - Because Phase 2 consumes the exact `PendingOp` stream, an alternate Phase-2 emitter can expand each `UOP_*` body from `vm/gen/semantics.qz` as `static inline` C + `goto L_bs;` labels and invoke `clang -O2`—getting Clang scheduling/inlining for free without changing a line of Phase 1.

---

## 7. The `.qbin` Binary Format & Runtime Loader (`qbin_load`)

### 7.1 `.qbin` Binary Layout

```
+------------------------------------------------------------------+
| QBinHeader (64 bytes)                                            |
+------------------------------------------------------------------+
| Section 1: QSym[]     UTF-8 symbol strings                       |
| Section 2: QConst[]   Scalars, strings, immutable data/set graph |
| Section 3: QProto[]   Proto metadata + ProtoDbg + optional BC    |
| Section 4: code[]     Native x86-64 code bytes (64 B aligned)    |
| Section 5: QReloc[]   Relocation entries into code[]             |
| Section 6: QStub[]    Cold/hybrid StubInfo + JitState snapshots  |
| Section 7: QSpan[]    CodeSpan entries (relocatable offsets)     |
+------------------------------------------------------------------+
```

#### Header (`QBinHeader`, 64 bytes)
| Field | Type | Meaning |
|---|---|---|
| `magic` | `u32` | `0x4E494251` (`"QBIN"`) |
| `version` | `u16` | Format version (`1`) |
| `flags` | `u16` | `QBIN_HYBRID = 1`, `QBIN_STRICT = 2`, `QBIN_FEAT_AVX2_FMA = 4` |
| `stencil_hash` | `u64` | FNV-1a over `stencils.bin` + `ST_COUNT` + `RT_SYM_LIST` count/order |
| `entry_proto` | `u32` | Entry `Proto` index in `QProto[]` |
| `nglobals` | `u32` | Number of module global slots required |
| `sym_off`, `nsyms` | `u32`, `u32` | Offset & count of `QSym[]` |
| `const_off`, `nconsts` | `u32`, `u32` | Offset & count of `QConst[]` |
| `proto_off`, `nprotos` | `u32`, `u32` | Offset & count of `QProto[]` |
| `code_off`, `code_len` | `u32`, `u32` | Native machine code slice |
| `reloc_off`, `nrelocs` | `u32`, `u32` | Offset & count of `QReloc[]` |
| `stub_off`, `nstubs` | `u32`, `u32` | Offset & count of `QStub[]` |
| `span_off`, `nspans` | `u32`, `u32` | Offset & count of `QSpan[]` |

#### Relocation Entries (`QReloc`, 16 bytes)
```quartz
enum QRelocTarget = [
  QR_RT_SYM     = 0,  -- idx in 0..35 -> rt_addr[idx] (includes RK_TPOFF32 TLS vars!)
  QR_SYM        = 1,  -- idx -> loaded_syms[idx] (sym_intern result)
  QR_GLOBAL     = 2,  -- idx -> uintptr(&g_globals[g_base + idx])
  QR_PROTO      = 3,  -- idx -> uintptr(loaded_protos[idx])
  QR_CLOSURE    = 4,  -- idx -> Val(loaded_protos[idx].closure)
  QR_CONST      = 5,  -- idx -> Val(loaded_consts[idx])
  QR_STUB       = 6,  -- idx -> stub_code[idx] in g_jit.stub_cur
  QR_GROW_CLASS = 7   -- idx 0 -> g_string_class; idx >= 1 -> registered class ID
]

struct QReloc = [
  code_off    = u32,  -- byte offset inside code[]
  rkind       = u8,   -- RelocKind (RK_ABS64, RK_PC32, RK_ABS32, RK_ABS32S, RK_WORD, RK_TPOFF32)
  target_kind = u8,   -- QRelocTarget
  _pad        = u16,
  add         = i32,  -- addend from StencilHole.add (e.g. -4 for RK_PC32)
  idx         = u32   -- index into target table
]
```

> **Note on TLS relocations (`RK_TPOFF32`):** Because [`write_reloc`](../../vm/jit/emit.qz#L506-L510) computes `rt_addr[idx] - g_jit.main_tls_base + add`, all 6 TLS VM variables (`g_vm`, `g_alloc`, `g_sstk`, `g_sdepth`, `g_is_actor`, `g_vsave`) relocate cleanly via `QR_RT_SYM` + `RK_TPOFF32` with zero special cases!

#### Cold Stubs (`QStub`) & Snapshots
- Only emitted for bailouts (`SK_ERR_*`), hybrid `SK_PEEK`/`SK_GTREE`/`SK_PATCH` points, and cold `SK_RETURN`/`SK_EDGE` paths.
- Inside a `QStub`'s packed `JitState` snapshot, runtime pointers (`Proto*`, `Val` constants, `KShape`) are encoded as unit-local `(QPROTO idx / QCONST idx)` references and swizzled to live pointers on load before allocating the `StubInfo` in `g_jit.stub_cur`.
- In **Hybrid Mode (`QBIN_HYBRID`)**, `QProto[]` includes the raw `u16` wordcode + constants so any hit on an `SK_PEEK` / `SK_GTREE` stub triggers normal LBBV lazy compilation into `g_jit.code_cur` and patches the `.qbin` call site atomically (`with_lock g_jit_mu` + `atomic.store_rel`).
- In **Strict Mode (`QBIN_STRICT`)**, zero `QStub`s modify `code[]` and bytecode words can be stripped (`code_len`-only `.qbin`).

### 7.2 Fast Runtime Loader (`qbin_load(buf, len)`)

Loading a `.qbin` file executes in one linear pass (~50–200 µs):

1. **Validate header (`O(1)`):** Check `magic == "QBIN"`, `version == 1`, `stencil_hash == g_stencils_hash`, and `(flags & QBIN_FEAT_AVX2_FMA) == 0 || g_jit.has_avx2 != 0`. (On mismatch, return `null` so `@loadbin` can report an explicit error or fall back cleanly if a companion `.qz` exists.)
2. **Intern symbols & allocate `Proto`s:** Map `QSym[0..nsyms-1]` via `sym_intern`; allocate `loaded_protos[0..nprotos-1]` (immortal or chunk-owned); reserve `nglobals` globals.
3. **Construct `QConst[]` heap objects:** Materialize constants, strings (`grow_from_str`), and immutable `data`/`set.*` graphs into `loaded_consts[]` (`OF_IMMORTAL` or `GcRoots`-protected).
4. **Copy machine code into `g_jit.code_cur`:** Under `g_jit_mu`, call `align_code`, `memcpy(base, code_bytes, code_len)`, advance `g_jit.code_cur += code_len`.
5. **Materialize `QStub[]`:** For each `QStub`, swizzle its snapshot references to live pointers and call `new_stub` (generating tiny trampolines in `g_jit.stub_cur`).
6. **Single-pass relocation (`for r in QReloc[]`):** Resolve target `S` from `QRelocTarget` and call `write_reloc(base + r.code_off, r.rkind, S, r.add)`.
7. **Bind entry points directly:** Set `loaded_protos[i].entry = base + QProto[i].entry_off` (completely bypassing `SK_ENTRY` stub compilation!).
8. **Append `CodeSpan`s & return entry closure:** Relocate `[lo_off, hi_off)` by `+ uintptr(base)`, push to `g_jit.code_spans`, and return `loaded_protos[entry_proto].closure`.

---

## 8. CLI, Language Integration & Precompiled Prelude

- **CLI (`vm/spec/cli_spec.qz`, `vm/main/quartz.qz`):**
  - `quartz aot [--pe] [--sbbv-limit=N] [--aot-strict] [-o FILE] <file.qz|.qasm>` — runs `vm/lang/` (+ optional `--pe`) → SBBV Phase 1 & Phase 2 → writes `.qbin`. Default `FILE` replaces `.qz`/`.qasm` with `.qbin`.
  - `quartz run --sbbv [--sbbv-limit=N] <file.qz>` — runs SBBV in-memory immediately instead of lazy LBBV (useful for benchmarking and ahead-of-time predictability).
  - `qvm <file.qbin>` — executes a `.qbin` image directly via `qbin_load`.
- **Language / DSL Integration:**
  - `@loadbin(path[, env])`: loads a `.qbin` module at runtime and returns its 0-arg entry closure (matching `@loadfile` semantics!).
  - `lbbv/peg.qz` & [`lib/qasm.qz`](../../lib/qasm.qz): `grammar:save_qbin path` lowers a compiled PEG grammar / `.qasm` arena once to `.qbin` so scripts load complex parsers in microseconds rather than re-compiling on every run.
- **Precompiled Resident Prelude (`build/prelude_qbin.h`):**
  - During `make bootstrap`, `$(QZGEN) aot vm/prelude/prelude.qz -o build/prelude.qbin` pre-compiles `Result`, `File`, `@io`, `@fs`, `@sys`, and `string` into a seeded `.qbin` blob linked via `.incbin` (just like `stencils.bin`). Every `quartz` startup runs `qbin_load` in `< 100 µs` with `0` JIT warmup on prelude wrappers.
- **Multithreading & Actors ([`vm/rt/actor.qz`](../../vm/rt/actor.qz)):**
  - Once `qbin_load` finishes, all emitted code bytes are strictly read-only (`g_jit_mu` + `atomic.store_rel` protect any hybrid lazy stub patching), and every `RK_TPOFF32` TLS relocation automatically resolves against each actor thread's `%fs:0` block.

---

## 9. Phased Implementation Roadmap & Verification

### Slice 1 — Core In-Memory SBBV (`--sbbv`, no `.qbin` serialization yet)
- **Deliverable:** `vm/jit/sbbv.qz` wired into `vm/jit/unit.qz` implementing Phase 1 (`SbbvGraph`, `join_ctx`, `Θ₂`, `sbbv_prune_reachability`, speculative guard splitting) and Phase 2 (RPO emission directly into `g_jit.code_cur` via `ops.qz`/`PendingOp`/`emit_jit`), plus CLI flags `--sbbv` and `--sbbv-limit=N`.
- **Verification:**
  1. `./tests/run.sh tests/t*.qz` passes identically under SBBV mode (`0` failures across all `113` tests including `t136_range_bounds`–`t139_err_range_pop_invalidate`).
  2. Compare dynamic type/bounds/overflow check counts, compiled code bytes, version count, and total startup+run latency vs. LBBV across `bench/*.qz`, `bench/awfy/*`, and `examples/onebrc.qz` (verifying paper's `limit = 2` efficiency!).

### Slice 2 — `.qbin` Serializer, Relocations & `@loadbin`
- **Deliverable:** `vm/jit/qbin.qz` implementing `QBinHeader`, `QReloc` recording during Phase 2, `QStub` snapshot swizzling, `CodeSpan` serialization, `qbin_load`, `quartz aot`, `qvm <.qbin>`, and `@loadbin`.
- **Verification:**
  1. Roundtrip parity (`quartz aot` → `qvm` / `@loadbin`) on `tests/t136_range_bounds.qz`, `bench/awfy/deltablue.qz`, `bench/awfy/json.qz`, and an `lbbv.peg` JSON parser.
  2. Cold-start benchmark: verify `deltablue` and `lbbv.peg` startup latency drop by `> 10×` when loaded from `.qbin`, verify `vm_error` stack traces inside inlined AOT frames match JIT traces, and test `stencil_hash` mismatch rejection.
  3. Actor thread safety test: invoke `@loadbin`-loaded closures inside `actor.spawn`.

### Slice 3 — Precompiled Prelude, Static Vectorization & Bootstrap Seed
- **Deliverable:** Wire static `vec_try_emit` in Phase 2 (`QBIN_FEAT_AVX2_FMA`), generate `build/prelude.qbin` during `make bootstrap`, seed it in `src/gen/seed/`, and add optional `--native-c` UOP-to-C emitter.
- **Verification:** `GC_STRESS=1`, `--gc-audit`, `make test-embed`, and `make seed && make verify-fixpoint` (`verify-fixpoint OK`).
