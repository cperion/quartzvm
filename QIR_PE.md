# QIR_PE: Hard-Yank Unification onto QIR → QIR PE & LBBV Cycle Trigger

Status: **Original design, partially implemented.** [QIR_PE_REMEDIATION.md](QIR_PE_REMEDIATION.md) supersedes conflicting details below, including entry-only discovery, fused-proto exclusion, code rewind, context construction, installation ownership and acceptance gates.

> **Execution is peeling. Version closure is tracing. Partial evaluation is residualization. The residual is executable again.**

The first LBBV traversal already executes the guest and collects the facts. Immediately before the closing jump, project its outgoing state onto the next header's QIR inputs. Specialize the whole traversed region from that seed, then enter the lowered residual with the post-peel values. LBBV versions it again. No extra recording lap. See the [normative closing-edge contract](QIR_PE_REMEDIATION.md#822-the-pre-jump-handoff-is-the-binding-point-c1-k1).

---

## 1. Current State → Target State

### 1.1 Current State (Three Overlapping Specialization Layers)

Right now, even after unifying AST → QIR → Wordcode ([QIR.md](QIR.md)), optimization and specialization are still split across three separate engines and separate budget knobs:

```text
  Compile-time: AST ─▶ qir_gen ─▶ qir_lower (pre-PE regalloc!) ─▶ Wordcode ─▶ vm/sym (ss_*, ~5.5k LOC)
  Runtime JIT:  Wordcode ─▶ LBBV ─┬─ intra-proto loop ─▶ vm/jit/loop.qz + vm/jit/vec.qz
                                  └─ SK_REVISIT cycle ─▶ vm/jit/sreg.qz (RecOp PE, ~3.5k LOC)
  Pure-Quartz:  lib/vtrace.qz ─▶ string buf ─▶ @.loadstring ─▶ re-parse/re-compile
```

Concrete pain points of this split:
1. **`vm/sym/` runs after `qir_lower` on flat bytecode** (`svm_thread_sym`, `ss_*` symbolic handlers): dead staging hooks and constants consume registers/`fp[]` locals before PE removes them, and flat bytecode forces `Pend.loop` / jump recovery.
2. **`vm/jit/sreg.qz` duplicates PE on low-level `RecOp[]` micro-ops:** once LBBV has already exploded closures/AST walks into traces of micro-ops, `sreg` runs a second symbolic evaluator + register allocator + bail/deopt backend (`SK_REVISIT`), even though LBBV + `loop.qz` + `vec.qz` already compile Wordcode `Q_LOOP`s natively.
3. **Fragmented optimization knobs:** `sym_pe_budget` ([vm/sym/ctx.qz](vm/sym/ctx.qz)), `jit_inline_budget` ([vm/jit/inline.qz](vm/jit/inline.qz)), `LOOP_MAX_VER`, and user-level `lib/vtrace.qz` string codegen each tune a piece of specialization separately.

### 1.2 Target State (One QIR Engine, One Budget, One Execution ISA)

```text
  AST
   │  vm/lang/qir_gen.qz (pure desugaring -> 37-op structured QIR)
   ▼
  ProtoQir  ◀──────────────────────────────────────────────────┐
   │                                                           │
   │  ONE ENGINE: vm/qir/pe.qz (QIR -> QIR, ONE QPeBudget)     │  LBBV 64-entry (proto, ctx)
   │   • Compile-time PE + staging hooks + `check` + future LSP│  ring buffer detects entry
   │   • Runtime version-cycle fusion (Q_LOOP + Q_CONT)        │  cycle at `pc == 0`
   │   • Inlining, unrolling, virtual Obj/Grow, green folding  │
   ▼                                                           │
  Residual QIR ────────────────────────────────────────────────┘
   │  qir_mark_counted (&qb) -> QLF_COUNTED
   │  vm/lang/qir_lower.qz (post-PE regalloc + LMARK_BACK | LMARK_COUNTED)
   ▼
  Wordcode (ONE execution ISA) ──▶ Stack VM (sv_*) / LBBV + loop.qz + vec.qz (x86-64 / AVX2)
```

**Invariants:**
- **Wordcode (`Proto.code`) stays the sole execution ISA.** `ProtoQir` is strictly a compile/fusion IR, never executed directly.
- **No incremental coexistence:** delete `vm/sym/*` and `vm/jit/sreg.qz` directly in one hard yank; rewire compile-time PE, `check`, and `SK_REVISIT` cycle fusion directly onto `vm/qir/pe.qz` + `qir_lower_to_wordcode`.

---

## 2. Hard-Yank Change Inventory (Exact Files & Symbols)

| Action | File / Component | What Changes |
|---|---|---|
| **DELETE** | `vm/sym/{ctx,state,emit,merge,ops,pmap,unit}.qz`, `vm/sym/test_sym.c`, `src/gen/sym.c` | Retire entire flat-bytecode symbolic PE module (`~5.5k` LOC). Remove `sym` from `Makefile` `VM_MODS` / `VM_SRCS` and `vm/main/` unit links. |
| **DELETE** | `vm/jit/sreg.qz` | Retire `RecOp`-level `sreg_step` / `sreg_eval_region` / `sreg_lower` (`~3.6k` LOC). Remove `vm/jit/sreg` import & `emit_sreg_*` calls from [vm/jit/unit.qz](vm/jit/unit.qz). |
| **TRIM** | [vm/exec/svm.qz](vm/exec/svm.qz), [vm/gen/semantics.qz](vm/gen/semantics.qz), [vm/spec/abi.qz](vm/spec/abi.qz), [vm/spec/gen_headers.qz](vm/spec/gen_headers.qz) | Delete `svm_thread_sym` and `Proto.sym` (keep `Proto.svm`, `sv_*` Stack VM handlers, and shared C prim helpers). |
| **ADD** | `ProtoQir` + `Proto.qir` in [vm/spec/abi.qz](vm/spec/abi.qz), [vm/jit/qbin.qz](vm/jit/qbin.qz) | Compact retained QIR on `.qz` protos (`null` for `.qasm`/`@micro`/C builtins); bump `QBIN_VERSION = 5`. |
| **ADD** | `qir_mark_counted` in [vm/qir/qir.qz](vm/qir/qir.qz) | Counted induction-variable detection setting `QLF_COUNTED` before `qir_lower_to_wordcode`. |
| **ADD** | `vm/qir/pe.qz` (compiled into `qir` module / `src/gen/qir.c`) | Single `QIR -> QIR` partial evaluator + cycle fuser (`QPeBudget`, `QPeCtx`, `QSymVal`, `qir_pe_program`, `qir_pe_chunk`, `qir_pe_check`, `qir_pe_check_obs`, `qir_fuse_cycle`). |
| **REWIRE** | [vm/lang/load.qz](vm/lang/load.qz), [vm/lang/cg_fn.qz](vm/lang/cg_fn.qz), [vm/lang/qir_gen.qz](vm/lang/qir_gen.qz) | Defer `qir_lower_to_wordcode` until after `qir_pe_*` (when PE is enabled), detach compact `ProtoQir` onto `Proto.qir`, replace `sym_run` / `sym_run_chunk`. |
| **REWIRE** | [vm/spec/cli_spec.qz](vm/spec/cli_spec.qz), [vm/main/quartz.qz](vm/main/quartz.qz), [vm/rt/obs.qz](vm/rt/obs.qz) | Replace `sym_pe_budget` with unified `pe_budget` (`QPeBudget`); replace `sym_check` / `sym_check_obs` with `qir_pe_check` / `qir_pe_check_obs`. |
| **REWIRE** | [vm/jit/rt.qz](vm/jit/rt.qz), [vm/jit/ctx.qz](vm/jit/ctx.qz), [vm/jit/emit.qz](vm/jit/emit.qz) | Add `QHistEntry[64]` version-history ring buffer at `pc == 0` entry dispatch; shrink `resolve_revisit` in `vm/jit/rt.qz` to two clean cases: `loop_try_vec_plain` (intra-proto loops) and `qir_fuse_cycle` (entry cycles). |
| **KEEP** | [vm/bc/{build,verify,qasm,micro}.qz](vm/bc/build.qz), [vm/jit/{loop,vec,region,sbbv,ops,state}.qz](vm/jit/loop.qz), [vm/lang/qir_lower.qz](vm/lang/qir_lower.qz) | Wordcode assembler/verifier, LBBV, `loop.qz` + `vec.qz` (including `vec_loops`), SBBV, `.qasm`/`@micro`, and register/stack/LMARK lowering remain intact. |

---

## 3. Target Design

### 3.1 Compact Retained QIR (`ProtoQir`)

Instead of rebuilding from AST at runtime or freeing all QIR permanently after compilation, `Proto` carries a compact immutable `ProtoQir* qir` (from [abi.qz](vm/spec/abi.qz) `QirNode`, 16 bytes each):

```c
typedef struct ProtoQir {
  QirNode*  nodes;      // [nnodes]     37-op structured QIR with .next
  uint16_t* args;       // [nargs_pool] call/ret/newclo arg slot lists
  uint64_t* spans;      // [nnodes]     source spans (optional; NULL when stripped)
  uint32_t  nnodes;
  uint32_t  nargs_pool;
  uint16_t  nslots;
  uint8_t   nparams;
  uint8_t   flags;      // PQIR_HAS_LOOP=1, PQIR_HAS_GREEN=2, PQIR_FUSED=4
} ProtoQir;
```

- `qir_gen.qz` writes into `QBuilder` scratch stacks, runs `qir_thread_next`, detaches `{nodes, args, spans}` into `Proto.qir` (`realloc` trimmed to exact size), and frees only the scratch stacks (`ctrl_id[]`, `brk_id[]`, `scope_mark[]`).
- `PQIR_FUSED`: runtime-fused protos set `flags |= PQIR_FUSED` so they do not re-trigger `qir_fuse_cycle` on themselves.

### 3.2 One Unified Optimization Knob (`QPeBudget`)

All high-level optimization controls collapse into **one** `QPeBudget` struct, driven by `--pe-budget=N` (with `--no-pe` setting `budget = 0`):

```c
typedef struct QPeBudget {
  int32_t max_nodes;      // hard node budget per PE / cycle-fusion unit (0 => disabled)
  int32_t inline_depth;   // max nested call depth expanded inside QIR-PE
  int32_t unroll_limit;   // max static iterations for green Q_LOOP unrolling
  int32_t ver_cap;        // max fused (proto, ctx) specializations per source Proto
  int32_t call_steps;     // max cross-function specialization steps (replaces sym_pe_budget)
  int32_t stack_cap;      // shift-reduce version stack capacity (default: 64)
} QPeBudget;
```

Derived monotonically from `pe_budget`:
- `pe_budget == 0` (`--no-pe`): PE, structural inlining, green loop unrolling, and QIR cycle fusion are all off; `qir_gen -> qir_mark_counted -> qir_lower` compiles directly with zero specialization.
- `pe_budget > 0` (default): scales `call_steps`, `inline_depth`, `unroll_limit`, and `max_nodes` (`vm/jit/inline.qz` only handles trivial leaf calls on non-QIR protos / fallback when `QPeBudget` leaves a call residual).

### 3.3 LBBV Shift-Reduce Version Stack (`QVerFrame* vstack`) & Unpeel Discard

At function/closure entry (`pc == 0`), LBBV machine state matches QIR slots `0 .. q->nargs - 1` + `clo->upv[]` with operand stack depth `0` — zero mid-function reverse-mapping needed.

#### Strict Green vs. Red `QPeCtx` Discipline
Two entry states share the same `QPeCtx` iff `(proto, ctx_hash, normalized slots/upvs)` match:
- **In `ctx` (Green / Structural):**
  - `VF_GREEN` constants promoted by `@.interpret` / `@.stable` ([vm/jit/ops.qz](vm/jit/ops.qz#L2476-L2522)) -> `(QCTX_GREEN_CONST, Val kval)` (AST node IDs, guest PCs, VM opcode tags).
  - Known closure target `Proto*` (plus recursive summary of immutable green/clo upvs) -> `(QCTX_CLO, Proto*)`.
  - Fixed table `ObjShape*` / grow element kind -> `(QCTX_SHAPE, shape/gk)`.
  - Known value tags (`TG_INT`, `TG_DBL`, `TG_STR`, `TG_BOOL`, `TG_NIL`) -> `(QCTX_TAG, tag)`.
- **NEVER in `ctx` (Red / Dynamic):**
  - Ordinary numeric/string constant values without `VF_GREEN` (`i = 0`, `i = 1` collapse to `(QCTX_TAG, TG_INT)`), mutable container addresses, runtime global addresses.

#### Shift-Reduce Version Stack (`QVerFrame* vstack`) & Safe Unpeel Discard

Cold LBBV execution is a **1st peeled iteration (discovery pass)** building the exact runtime `(proto, ctx)` trace bottom-up on a bump-allocated version stack:

```c
typedef struct QVerFrame {
  Proto*   proto;
  void*    ve;         // entry VEntry*
  QPeCtx*  ctx;
  uint64_t ctx_hash;
  uint8_t* code_mark;  // code_cur when this unpeel frame was emitted
  uint32_t call_mark;  // non_tail_calls count at push
  uint8_t  ext_refs;   // set if any older/external edge branches directly past code_mark
  uint8_t  fused;      // 1 once reduced into a compiled PQIR_FUSED frame
  uint16_t _pad;
} QVerFrame;
// Stored in JitCtx with uint32_t vsp, vstack_cap (default 64), non_tail_calls.
```

When LBBV compiles/revisits an entry version `(proto, pc == 0)` with `proto->qir != NULL`, `(proto->qir->flags & PQIR_FUSED) == 0`, `pe_budget != 0`, and `ctx` carrying at least one green/closure fact:
1. Compute `ctx` + FNV-1a `ctx_hash` from entry `JitState`.
2. Lookup `(proto, ctx_hash)` in `proto`'s specialization cache (`<= QPeBudget.ver_cap`, default `32`):
   - **Cache hit:** wire call/entry straight to the cached fused `Proto*`.
3. **Shift / Scan top-down** for `idx = vsp - 1 .. 0` (`f->fused == 0`):
   - **Miss (Shift):** push `QVerFrame` onto `vstack[vsp++]` (if `vsp == vstack_cap`, compact bottom half) and compile `ve` normally as LBBV unpeel.
   - **Hit at `h_idx` (Reduce `vstack[h_idx .. vsp - 1]` -> `fused`):**
     - First match detects the innermost nested loop automatically (bottom-up shift-reduce), retiring `rec_ve_reaches`.
     - Invoke `qir_fuse_cycle(proto, ctx, vstack, h_idx, vsp, budget)` -> produces one fused `Proto*` (`PQIR_FUSED`).
     - **Safe unpeel code discard:** if `h_mark == v0->code`, `g_jit.non_tail_calls == frame.call_mark` (zero hardware return PCs inside `[h_mark .. code_cur)`), and `frame.ext_refs == 0` (no external side-entry into `(h_mark .. code_cur)`): invalidate intermediate unpeel `VEntry`s in `vmap` (`ve->code = NULL; ve->cycle_code = NULL`), rewind `g_jit.code_cur = h_mark` + `code_span_rewind(h_mark)`, emit the entry adapter/5-byte `jmp fused->entry` at `h_mark`, and redirect `v0` so subsequent `fused` code immediately reuses the reclaimed unpeel bytes. If unsafe (non-tail call or external side-entry), retain bytes and patch `v0` in place.
     - **Collapse stack:** write the single fused frame at `vstack[h_idx]` (`fused = 1`) and set `vsp = h_idx + 1`, so chained inner loops shrink to 1 frame before reducing an enclosing outer loop.
     - Side-exits inside `fused_proto` simply execute standard `Q_TAIL_S` / `Q_TAIL` back to normal LBBV versions (zero custom OSR or deopt maps).

### 3.4 Single `vm/qir/pe.qz` Engine (`QIR -> QIR`)

`vm/qir/pe.qz` operates solely over the 37 ops in [vm/spec/qir_spec.qz](vm/spec/qir_spec.qz) and a symbolic environment `env[0 .. nslots - 1]` of `QSymVal`:

- **Lattice (`QSymVal`):** `QSV_TOP`, `QSV_TAG(t)`, `QSV_CONST(v, green)`, `QSV_CLO(proto, upv_sv[])`, `QSV_OBJ(shape, sym[], sv[])`, `QSV_GROW(gk, len, el_sv[])`.
- **Compute-or-emit rules:**
  1. **Values (`Q_LIT`, `Q_INT`, `Q_CONST`, `Q_MOV`):** bind `env[dst]` without emitting; materialize constants lazily into residual QIR only when demanded by a residual op.
  2. **Primitives (`Q_BIN`, `Q_BINI`, `Q_UN`, `Q_IS`, `Q_CHECK`):** fold constant inputs by calling the **shared C runtime prim helpers** (guarantees bit-exact parity with `svm`/`jit`); apply algebraic/tag simplifications (`Q_IS` on known `QSV_TAG`); otherwise emit residual node into fresh dst slot and propagate result tag.
  3. **Control (`Q_IF`, `Q_BLOCK`, `Q_SCOPE`, `Q_BREAK`, `Q_CONT`):** fold known-truthy/falsy `Q_IF`s away completely; on dynamic `Q_IF`, fork `env`, walk both arms, and join live modified slots via explicit `Q_MOV` merges; remap nested `Q_BREAK`/`Q_CONT` depths cleanly across inlined callees.
  4. **Intra-proto `Q_LOOP`:** peel/unroll up to `QPeBudget.unroll_limit` if exit resolves statically; otherwise widen modified loop-carried slots to `QSV_TAG`/`QSV_TOP` (keeping invariant green constants intact) and emit a clean structured residual `Q_LOOP`.
  5. **Virtual Heap (`Q_NEWOBJ`, `Q_GETF`, `Q_SETF`, `Q_NEWGROW`, `Q_GETI`, `Q_SETI`, `Q_PUSH`, `Q_NEWCLO`, `Q_GETU`):** resolve field/upvalue reads symbolically when unescaped; copy-on-branch on dynamic `Q_IF`; lazily materialize (`Q_NEWOBJ`/`Q_SETF`, `Q_NEWGROW`/`Q_PUSH`, `Q_NEWCLO`) only before escaping to residual calls, returns, or container stores.
  6. **Calls, Green Intrinsics, & Cycle Closing (`Q_CALL*`, `Q_TAIL*`, `Q_RET*`):**
     - `vm_interpret_builtin` / `vm_stable_builtin`: emit a green guard (`Q_BIN(EQ) -> Q_IF not -> side_exit`) unless already proven equal to `ctx`, then bind `QSV_CONST(G, green=1)`.
     - **Header cycle hit** (`(callee_proto, callee_ctx) == (H_proto, H_ctx)`): emit `Q_MOV` of live red args into the enclosing `Q_LOOP`'s loop-carried slots and emit **`Q_CONT`**!
     - **On-cycle call or pure callee within `QPeBudget`:** inline-specialize `callee_proto->qir` in the same residual `QBuilder` (wrapping returns in `Q_BLOCK` for non-tail calls).
     - **Off-cycle exit:** emit clean `Q_TAIL_S` / `Q_TAIL` / `Q_RET` side-exit.

### 3.5 Post-PE Lowering & Counted Loops (`qir_mark_counted`)

Before `qir_lower_to_wordcode` runs on the residual `QBuilder`:
1. **`qir_mark_counted(&qb)`** in [vm/qir/qir.qz](vm/qir/qir.qz) scans every residual `Q_LOOP` `[L+1 .. L.c)`:
   - Checks single loop exit (`Q_IF` -> `Q_BREAK 0`, no extra breaks/returns exiting `L`).
   - Checks monotonic induction slot `iv` (`Q_BINI(PRIM_ADD/SUB, iv, k != 0)` or `Q_BIN(PRIM_ADD/SUB, iv, loop_inv_slot)` with no other def of `iv`).
   - Checks exit compares `iv` against a loop-invariant bound slot (`PRIM_LT/LE/GT/GE/EQ/NE`).
   - Sets `qb->nodes[L].flags |= QLF_COUNTED`.
2. [qir_lower.qz](vm/lang/qir_lower.qz#L1159) already maps `QLF_COUNTED -> LMARK_BACK | LMARK_COUNTED`, [build.qz](vm/bc/build.qz#L714) propagates `LMARK_COUNTED` to `pv->lmark[hdr_pc]`, and [vec.qz](vm/jit/vec.qz) / [loop.qz](vm/jit/loop.qz) can use `LMARK_COUNTED` directly while keeping `.qasm`/`@micro` `lmark == null` fallbacks.

---

## 4. Direct Hard-Yank Execution Sequence & Acceptance Gate

1. **Snapshot baseline:** save current `./quartz` binary outside the build dir before deleting any code.
2. **Hard-yank old PE layers (`vm/sym/*` & `vm/jit/sreg.qz`):**
   - Delete `vm/sym/*`, `vm/jit/sreg.qz`, `svm_thread_sym`, `Proto.sym`, and update `Makefile`, `vm/jit/unit.qz`, `vm/spec/{abi,gen_headers}.qz`.
3. **Land `ProtoQir` + `QPeBudget` + `qir_mark_counted` + `vm/qir/pe.qz`:**
   - Wire `ProtoQir` retention in `qir_gen.qz` & `qbin.qz` (`QBIN_VERSION = 5`).
   - Land unified `QPeBudget` (`--pe-budget=N`), `qir_mark_counted`, and `vm/qir/pe.qz` compile-time + `check` entrypoints (`qir_pe_program`, `qir_pe_chunk`, `qir_pe_check`, `qir_pe_check_obs`).
   - Rewire `vm/lang/cg_fn.qz` / `load.qz` so PE runs on `QBuilder` **before** `qir_lower_to_wordcode`.
4. **Land LBBV shift-reduce `vstack[64]` cycle trigger & unpeel discard:**
   - Wire `QVerFrame[64]` (`vstack`/`vsp`/`non_tail_calls`) + `resolve_revisit` in `vm/jit/{ctx,rt,emit,inline}.qz` calling `loop_try_vec_plain` for intra-proto loops and `qir_fuse_cycle` + unpeel code rewind for entry-boundary cycles.
5. **Verification Gate (must all pass cleanly after final edit):**
   - Zero-warning build (`make bootstrap && make -j$(nproc)` under `-Wall -Wextra -Werror -Wno-unused-function`) + regenerated `build/prelude.qbin` + `make verify-fixpoint` (`verify-fixpoint OK`).
   - `./quartz qir-test` passes (including `qir_mark_counted` + `qir_pe_cycle` tests).
   - Full `make -j$(nproc) test` (`1794+` non-LSP tests passing; LSP subsequently redesigned onto `ProtoQir` + `QSymVal` to bring `1795/1795` green).
   - Interleaved 5-round A/B parity/speedup gate vs saved pre-yank baseline (`<= 1.05x` on `examples/minilang_ast_jit.qz` & `examples/text_vtrace.qz`), plus **native VM fusion verification**: pure `@.interpret` MiniLang AST walker fuses into counted native/SIMD `Q_LOOP`s directly via LBBV + `vm/qir/pe.qz` (`0` `@.loadstring` calls), matching native/vtrace speed.
