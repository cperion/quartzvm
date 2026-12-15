# QIR PE — hard-yank remediation plan

**Status: target, not a completion report.** [QIR_PE.md](../architecture/QIR_PE.md) states the architecture. This document defines its implementation and acceptance gates. Replace each competing path when its replacement lands. No second compiler behind a migration flag. The historical `vm/sym` and `sreg` engines stay deleted.

## 1. Target and scope

> **One PE, two applications per generation.** The body of a version is the register-addressed QIR produced by the second application. Thread or copy-and-patch it for execution. At closure compose those same bodies as input to the first application. Every fusion includes fresh placement and interpreter specialization.

```text
H(P, F, P_alt) = PE(guard(F, P, P_alt))           two-branch guarded computation → QIR
W              = lower(H(P, F, P_alt))            existing placement + Wordcode emission
L(W)           = PE(Wordcode interpreter, W)      register-addressed residual QIR
V(P, F, P_alt) = L(lower(H(P, F, P_alt)))         version body
Vnext          = V(compose(V₁, …, Vₙ), Fnext, Vprev)
```

These are equations, not an API hierarchy. `guard` and `compose` use ordinary QIR builders. Static knowledge established by the input needs no test. Encode speculative assumptions as predicates with alternatives. In `L`, verified words and operand bindings specialize an interpreter written in QIR. Neither request gets a privileged fact map, observed branch outcomes or a live `JitState`.

```text
    source QIR     guarded block      composed versions + tests ◄───┐
          └───────────────┼──────────────────────┘                 │
                          ▼                                        │
                one generated QIR PE                               │
                          ▼                                        │
                  high-level residual H                            │
                          │                                        │
                   qir_lower_qb                                    │
             ql_analyze → ql_regalloc                              │
                          ▼                                        │
    .qasm → assemble → Wordcode W                                  │
                          │                                        │
        QIR interpreter + known code                               │
                          ▼                                        │
                      same PE                                      │
                          ▼                                        │
             register-addressed QIR V ──→ version-owned body ──┐    │
                          │                                   ▼    │
                 thread or patch → execution ─────────────→ LBBV ──┘
                             the next guarded QIR unit ↺
```

### 1.1 What crosses the boundaries

- **Computation** is explicit in QIR: values, tests, branches, operations, calls, loops, exits and cleanup. An assumption is visible as a test with an alternative. An ordinary source branch and a version-produced branch refine values identically (§4.2).
- **Execution state** stays with QVM: actual arguments, live homes, continuation, outstanding scopes and roots. Adapters move values, not semantic assumptions. Check the post-peel transfer contract in §8.
- **Compiler knowledge** lives in the current evaluation: logical slots, symbolic identities, heap descriptions and path-local facts. Virtualization is partial evaluation of memory (§6), not a parallel pass or a second JIT heap.
- **Lifetime** is independent of knowledge. The frontend proves lexical destinations where available; the scheduler preserves owners across transfers. PE must preserve those guarantees or decline. GC sees only concrete references.

Observable equivalence includes result count, identity and sharing, mutation order, hooks, exceptions, cleanup, termination and fallback. Compare both outcomes of every retained test. Invalid generated IR is a compiler bug, not an ordinary decline.

### 1.2 Invariant ledger

| ID / accountable layer | Guarantee | Check at the boundary |
|---|---|---|
| S1 · `vm/spec/`, `vm/gen/semantics.qz` | Operand order, representations, primitive outcomes, hooks and errors have one definition. | Compare with independent Wordcode execution; regenerate, never edit generated C. |
| H1 · `QIR_OPS` and generator | One definition per operation, concrete test and partial production bindings only. | Check descriptor coverage (§4.1), differential behavior (§5.4) and identical PE entry for every granularity. |
| H2 · handler ABI | Tail transfers, bounded continuations, valid roots across helpers and unwind. | Inspect assembly and stress deep transfers. |
| L1 · `vm/lang/` | Desugaring preserves evaluation order, captures, hooks, result conventions and spans. | Verify source QIR before PE. |
| L2 · scope analysis, PE and scheduler | Every scoped allocation has a valid owner, destination and containment proof. | Preserve across transformation or decline (§6.6). |
| V1 · `vm/jit/` scheduler | Retain `V = L(W)` with its entry and exit contracts. `H` is input to lowering, not feedback. | Drop `H` and request scratch; replay `V`, compare both exits, then compose it (§8.1). |
| Q1 · QIR builder/verifier | Immutable verified bodies use explicit operands, scopes and successors. Machine registers are named variables, not host pointers. | Check definitions, edge bindings, clobbers and live-outs; reject leaked scratch or patch addresses (§8.3). |
| P1 · symbolic memory | Aliases share identity; realization preserves freshness and sharing. | Demand and graph tests (§6). |
| P2 · control/effects | Facts hold at each use, effects occur exactly once, rollback restores state. | Test joins, writes, exceptional exits and decline. |
| P3 · calls | One continuation convention for real and described closures. | Preserve arity, result count and non-tail work. |
| K1 · predicates | A test establishes only its proven implication on the corresponding edge. | Check dominance, operand generations, invalidation and joins. |
| C1 · LBBV closure | The connected version path determines the region and its closing edge supplies post-peel inputs. | No replay, no additional recording lap, no unproved path selection. |
| C2 · re-entry | Compose traversed `V` bodies, run guarded PE, assign homes anew, emit Wordcode and specialize handlers again. | Trace two complete generations, including changed placement; bound equivalent recurrence (§8.4). |
| B1 · `vm/qir/lower.qz`, `vm/bc/` | Homes, parallel transfers, scope exits and marks implement QIR. | Verify Wordcode independently and compare tiers. |
| M1 · `vm/gen/semantics.qz` and QIR PE | One QIR definition per micro-op; Wordcode handlers compose them. Bind static operands, not sampled guest data. | Inventory every template, compare concrete and specialized execution, verify residual operands and exits (§4.4). |
| J1 · backend | Physical layouts, adapters and residual tiles implement Wordcode without another evaluator, allocator or symbolic heap. | Check register reconciliation, scalar fallback, root maps and compiled-only transfers (§9.4). |
| J2 · installer | Only verified, rooted candidates become visible. | One lock owner, bounded cache and failure injection (§7). |
| R1 · runtime | No compiler handle reaches a `Val`, external call, actor message or safepoint root. | GC stress, scope audit, unwind and FFI tests. |
| D1 · load and persistence | Standalone verified Wordcode enters at `L(W)` without frontend QIR or a decompiler. | Cold build, standalone `.qasm` cycle, opaque fallback and binary round trip (§9.3). |
| O1 · checker/LSP | Observations preserve spans and dependencies without committing effects. | Recovery and incremental checks against fresh analysis. |

### 1.3 One walk, different requests

Source programs and chunks may stage only explicitly permitted work. Repeatable helpers preserve freshness. Check/LSP collect diagnostics without publishing. Runtime block and region requests never execute pending guest effects. The scheduler bounds a request by constructing its input, not by switching evaluator modes. On opt-out or decline use ordinary lowering or the existing executable continuation.

## 2. Phase 0 — preserve the baseline and reproduce

- [ ] Snapshot tracked **and untracked** sources, generated C, seeds and local changes in an isolated workspace. Record revision, patch, hashes, compiler flags, CPU features and environment. Do not clean the original dirty tree.
- [ ] Save `quartz`, `quartzvm`, `build/quartz.gen`, prelude artifacts and a verified pre-yank binary outside `build/`. Label the broken audit binary separately. Prove the recovery generator works by emitting headers and a VM unit. If necessary recover a matched generator and seeds in a separate checkout. Never use a broken executable as the speed baseline.
- [ ] Capture ordinary startup, prelude emission, `qir-test`, `t154_metatrace`, `t156_unified_region`, `t161_loop_preheader` and `t162_green_call_spec` with PE on/off. Record return codes, stdout, stderr and timeouts. `QUARTZ_NO_PRELUDE=1` is for diagnosis and prelude generation only.
- [ ] Add failing fixtures before each correction. Require semantic output and evidence of the intended optimization separately. Preserve the fixtures after the fix.

| Starting evidence | Required resolution |
|---|---|
| Normal startup rejected the prelude; budgets 8, 64, 8192 and -1 each emitted 3,204 lines | Isolate the first unexpected residual or rollback, not a presumed budget problem (§3) |
| `t154` left one scope open; changing `box_freeze` tail flags from 0 to 1 in GDB restored expected output | Derive all transfer exits structurally (§3) |
| `t162` with JIT inlining off reached `exec_vm` fusion, returned null and grew `nprotos` from 6 to 7 | Private candidates and fresh identities (§7.2) |
| Resolver thread held `g_jit_mu` at fusion entry; successful installation would acquire it again | One lock owner. This is a verified lock path, not an observed successful-fusion hang (§7.3) |
| JIT and PE disagreed about green tags; shape, grow, closure and capture facts were lost | Remove the paired context encoders. Test the actual predicate and the implication PE derives (§4.2, §8.1). |
| `--no-pe` entered fusion with budget -1; `--pe-budget=0` did not | Normalize options once (§8.7) |
| `qir-test` passed despite these failures | Direct architectural tests and execution evidence (§§10–11) |

## 3. Phase 1 — restore the self-hosting compiler

### 3.1 Make terminal emission structural

Files: `vm/qir/{qir,pe,lower}.qz`, `vm/lang/qir_gen.qz`, `vm/bc/verify.qz`.

- [ ] Fix `pe_call_cfunc`'s generic C tail path writing zero flags. Replace hand-built residual transfer nodes with builder operations that own argument encoding, target depth and scope exits. Callers give operands and a target, never a guessed exit count.
- [ ] Route intrinsic, static, dynamic, self, virtual and inlined transfers through these rules. A tail inside an inlined non-tail call returns to its result block, not the enclosing function. Preserve multi-result, `defer`, cleanup and non-local return conventions.
- [ ] Derive `Q_BREAK` and `Q_CONT` depth from the actual residual target. Verify scope balance, target kinds, slot definitions, argument ranges and terminal reachability before lowering. Preserve spans. Keep the Wordcode verifier strict.

**Gate:** `t154` matches its fixture with PE on/off. Add nested S0/S1, builtin, dynamic and inlined return cases across applicable tiers. Do not special-case `box_freeze` or `freeze`.

### 3.2 Diagnose prelude staging before prescribing a fix

Files: `vm/prelude/{prelude.qz,BOUNDARY.md}`, `vm/spec/core_spec.qz`, `vm/qir/pe.qz`, `vm/bc/{build,qasm}.qz`, `Makefile`.

- [ ] Compare prelude-free emission from the preserved generator and candidate. Distinguish stale embedded artifacts from faulty staging. Inspect `main`, not total line count. Trace the first residual operation with span, callee, inputs, effect decision, budget and rollback reason.
- [ ] Reduce the first divergence to a small regression. Follow the IIFE, `@core` lookup, immutable captures, table mutation, static loops and export publication as necessary. Fix the general rule implicated by the reduction. Repeat until the loader contract holds. No filename exception, forced unlimited budget or weakened loader check.
- [ ] Execute only permitted staging effects with proven inputs and multiplicity. Never leak speculative writes into fallback or replay irreversible effects on retry.
- [ ] Regenerate changed units with the saved generator. Force regeneration of `build/prelude.qasm`, `build/prelude_gen.h` and `build/prelude.qbin`, then relink both CLIs. Ensure the build cannot silently substitute a seed after candidate emission fails. Follow `vm/prelude/BOUNDARY.md` when core tables change.

**Gate:** `QUARTZ_NO_PRELUDE=1 ./quartz emit vm/prelude/prelude.qz` produces a loader-accepted entry (`ncode <= 3` today), no forbidden globals, and working public prelude operations. Fresh ordinary startup, a second generation and targeted tests work without environment overrides. Stop if the compiler cannot regenerate itself.

## 4. Phase 2 — establish the single semantic source (S1, H1)

### 4.1 Semantic source and required coverage

**Starting points in the working tree:** `vm/spec/qir_spec.qz` associates the 37 `QIR_OPS` descriptors with bodies and exposes `emit_qir_handlers`. `vm/qir/{concrete_unit,pe}.qz` instantiate `qc_dispatch` and `qpe_dispatch`. `pe_walk_range` still drives recursive ranges around generated dispatch. Sharing bodies does not yet establish threaded control, predicate refinement or scheduler cutover. Verify the following gates rather than rebuilding the generator.

**Target:** two bindings of QIR semantics: concrete oracle and partial evaluation. The partial binding consumes both guest programs and machine-handler programs. Generate the actual threaded handlers and native stencils from the latter definitions (§4.4); this is code generation, not a third optimizing interpreter.

```text
          vm/spec/qir_spec.qz : QIR_OPS
         operands + effects + executable definition
                  │ uses shared primitive rules
           ┌──────┴──────────────┐
           ▼                     ▼
     concrete QirNode      partial QirNode
           Val                QPeSymVal
           │                     │
           ▼                     ▼
      test oracle         residual QIR
                                 │
                    H → existing lowering → W
                    L(W) → execute and recompose
```

- [ ] In `vm/spec/qir_spec.qz`, associate each `QIR_OPS` descriptor directly with its Quartz semantic definition, inline or by a static reference to a shared family body. Keep encoding, operand roles, effects and definition together. Generate decoder metadata, dispatch and coverage from this inventory. Reject duplicate IDs, missing definitions and invalid bindings. No parallel registry, second opcode count or handwritten semantic switch.
- [ ] Keep production PE in the `vm/qir/unit.qz` build and `vm/qir/concrete_unit.qz` test-only. Reuse `vm/spec/prim_spec.qz` and the existing `vm/gen/semantics.qz` folds, dynamic helpers, typed tiles and stack handlers. Runtime helpers still own actual layouts and primitive kernels.
- [ ] Audit `vm/spec/{qir_spec,bc_spec,op_spec}.qz`, `vm/gen/semantics.qz` and `vm/jit/{ops,state,emit}.qz`. Classify existing decisions: shared semantic rule, PE inference, scheduler observation or physical realization. Map each duplicated decision to its deletion at cutover (§8.1).
- [ ] The body owns operand order, meaning, possible outcomes, result binding and semantic successor. Bindings supply representation, proof, demand, effects and scheduling. A binding cannot implement a second `switch(qir_op)` under another name. Extend a shared rule first when behavior changes. For an operation without a safe partial rule, preserve it as ordinary residual QIR with conservative facts and correct effects. Never default an unknown opcode to a no-op.
- [ ] No independent machine-specializing interpreter, Wordcode version dispatcher or semantic recorder at tile emission. The shared PE sees handler definitions **before** physical emission, never a reconstruction of `RecOp[]`.

#### Required semantic coverage

Each row describes one family of obligations, not a new dispatch layer. Generate both bindings for every member, including errors and non-value operations.

| Operations | Meaning shared by both bindings | Partial behavior when execution is not justified |
|---|---|---|
| `Q_LIT`, `Q_INT`, `Q_CONST`, `Q_MOV` | Decode, read before overwrite, preserve identity and exact value bits | Bind knowledge; demand an operand only at concrete use. |
| `Q_BIN`, `Q_BINI`, `Q_UN` | Same primitive rules, immediate decoding, overflow, conversions, hooks and errors | Fold proved legal cases; preserve generic dispatch otherwise. |
| `Q_GETG`, `Q_SETG`, `Q_GETU`, `Q_NEWCLO` | Global visibility, captured cells, self references, fresh closure | Respect mutation and staging permission; use the shared heap. |
| `Q_NEWOBJ`, `Q_GETF`, `Q_SETF` | Identity, lookup order, metadata, read/write semantics | Describe or demand; preserve hooks and alias effects. |
| `Q_NEWGROW`, `Q_GETI`, `Q_SETI`, `Q_PUSH` | Creation, indexing, bounds, element conversion and length | Update proved private contents or emit checks and effects. |
| `Q_IF`, `Q_LOOP`, `Q_BLOCK`, `Q_SCOPE`, `Q_SCOPE_END` | Structured successors, truthiness, entry and cleanup | Fork/join, bounded peel or widen, preserve region ownership. |
| `Q_BREAK`, `Q_CONT`, `Q_RET`, `Q_RET_PASS` | Target, result convention and exited scopes | Remap to the active residual target; finish the correct path. |
| `Q_CALL_S`, `Q_CALL`, `Q_TAIL_S`, `Q_TAIL` | Target, arguments, arity, effective continuation and result count | Enter, close a proven cycle, or emit one residual transfer. |
| `Q_CHECK`, `Q_IS`, `Q_ITER`, `Q_NRETS` | Contracts, type hooks, iterator protocol and multiple results | Retain checks and effects unless proven; do not assume purity from a descriptor alone. |
| `Q_HOLE`, `Q_PRINT` | Recovery/error boundary and ordered external output | Diagnostic recovery is not a value; forbid reachable holes in executable output. Emit printing, never print speculatively. |

### 4.2 Handler source and guard contract

Illustrative Quartz **bodies referenced by `QIR_OPS`**. `bin`, `getf` and `branch` below mean `Q_BIN`, `Q_GETF` and `Q_IF`, not another opcode list. `h` and `n` stand for generation-time bindings and operand roles. `h.prim2` instantiates existing primitive rules. No runtime vtable.

```quartz
fun bin(h, n) do
  let a = h.read n.a
  let b = h.read n.b
  let r = h.prim2(n.flags, a, b)
  h.write(n.dst, r)
  h.next n
end

fun getf(h, n) do
  let obj = h.read n.a
  let r = h.field(obj, n.c)
  h.write(n.dst, r)
  h.next n
end

fun branch(h, n) do
  let c = h.read n.a
  h.branch(h.truth c, h.then_pc n, h.else_pc n, h.join_pc n)
end
```

Binding an operation means supplying its leaves, **not rewriting its algorithm twice**. For `Q_BIN ADD`, the existing ordered arithmetic rules select checked integer arithmetic, numeric fallback and dynamic behavior. Concrete code tests the values and runs the matching rule. Partial code proves the same predicates, invokes that same kernel for safe known operands, or emits the unresolved operation. `Q_BINI` changes operand supply, not addition semantics. A failed fold is not automatically a language error.

| Predicate | Concrete binding | Partial binding |
|---|---|---|
| Proved true / false | Follow selected continuation | Follow the same continuation without materializing the predicate. |
| Not decidable from facts | Test the actual value | Preserve the decision in the residual program; never treat unknown as false. |
| Effect or error is possible | Perform the specified behavior at the required point | Preserve timing and multiplicity. Diagnose only according to checker policy. |

#### A guard is a use of `Q_IF`, not an instruction

Selecting a known arm or visiting both unknown arms is insufficient. Carry what the condition proves into each arm. **Folding uses a fact. Refinement learns a fact.** Implement this once for source, block and region input.

```text
c = (pc == 3)                   # exact integer comparison in this example
if c then                       # unknown: keep this branch
    d = (pc == 3)               # true here
    if d then use(pc + 1)       # becomes use(4)
    else other()
else fallback(pc)               # still required, with the original pc
```

- [ ] Preserve the relation of a pure predicate result to the tested value definitions, not just its boolean tag. A small optional descriptor on the symbolic result suffices. Preserve through safe moves. Rebinding the same slot must not refine its new contents. Never rerun the comparison to discover its provenance.
- [ ] Known condition: select the corresponding successor, preserving any already-required effects. Unknown: emit the test once and `Q_IF`; enter each arm with its own sound implications. On the true edge of exact integer equality to 3, substitute 3; on the false edge exclude it only if representable. If the false arm terminates, the true facts survive fallthrough. Otherwise intersect at the join and widen changed loop-carried facts.
- [ ] Never treat overloaded `@eq`, numeric coercion, arbitrary truthiness, `@check` or mutable contents as exact identity. A predicate may be usable for control without implying any operand substitution. Invalidate heap-dependent relations on potentially aliasing writes. Never remove the first dynamic test merely because the peel succeeded.
- [ ] Use existing predicates where their semantics match. `Q_CHECK` can raise and `Q_IS` can dispatch; neither automatically means a raw VM tag, shape or target test. For a required missing pure predicate, add the minimum hook-free test through the shared semantic inventory, both bindings, verifier and normal lowering. If it cannot be lowered exactly, decline that region. No `Q_GUARD`, privileged assumption opcode, second predicate interpreter or side table of truths.
- [ ] A runtime guard known only along one interior edge belongs there, not in an unconditional prefix. Keep a generic unresolved primitive intact instead of exploding every internal dispatch decision into branches. Never emit both a fallback operation and the effect it would perform.

### 4.3 Hook and metamethod contract (S1, H1, P1, P2)

- [ ] Prevent hidden `g_hook_call` reentry from PE helpers (`vm_vals_eq`, `vm_is_type`, `vm_getf`, `vm_iter_init`, `schema_field_matches`, `vm_prim1`/`vm_prim2`). Use a request-local no-callback contract with explicit unsupported outcomes. Restore callback state on every unwind; never disable another thread's dispatch. Remove error-string matching for `internal: no hook caller`.
- [ ] **Concrete QIR oracle hook dispatch (§5.4):** bind `g_hook_call` to a concrete-QIR callback (`qir_concrete_hook_call`) or dispatch Quartz hooks directly in the concrete binding so all 28 `META_SYMS` execute identically to the stack VM without ever entering `jit_hook_call`.
- [ ] **One shared metamethod lookup across concrete and described objects:** unify resolution for all 28 `META_SYMS` over `(Constant | Ref)` — including virtual metatables (`QVO_TABLE`), `@get` prototype-table chain (16 hops) vs closure hook `h(self, key)`, left-then-right `find_hook2` on `Q_BIN`, `PRIM_NE` → `!@eq` fallback, `EQ`/`NE` against `nil`/`bool` (`vm/spec/op_spec.qz`), `Q_UN(PRIM_NOT)` → `@not`, `Q_PRINT` → `@str`, `Q_ITER` → `@iter`, `Q_CALL` → `@call`, and `Q_CHECK`/`Q_IS` → `@check`. When a hook is present, route through PE's single call path (§7.1) only if permitted by request policy; otherwise emit residual QIR.
- [ ] **Hook-safe result-tag inference:** never tag residual `Q_BIN(LT/LE/GT/GE/EQ/NE/CONCAT)`, `Q_UN(PRIM_NOT)`, or `Q_GETF(..., FSYM_LEN)` as `TG_BOOL`/`TG_GROW`/`TG_INT` unless operands are proven hook-free (primitive operands without metatable, or described/sealed objects proven to lack that hook — e.g. `lib/c.qz`'s `EM` overrides `<`, `==`, `not`, `..` to return `EM` tables).
- [ ] **Frontend syntax/staging hooks (`@if`, `@while`, `@for`, `@not`, `@let`, `@assign`, `@discard`, `@and`, `@or`, `@sig`, `@named`):**
  - Preserve `qhk_push` wrapper `Q_BLOCK` + `phase = 0/1/2/3` non-local `return` unwinding across Phase 1 terminal rules (§3.1) and Phase 3 continuation scheduling (§5.2).
  - Fold away `qhook_has` (`SYM_META` check) completely on proven plain values, and preserve `QH_HOOK` fast-path recognition in `vm/qir/lower.qz` for residual dynamic hook guards so `lib/c.qz` / `lib/staged.qz` self-hosting does not regress.

### 4.4 Wordcode handlers are QIR programs (M1)

**Current seam.** `vm/gen/semantics.qz` registers C text in `T` through `add_tpl`, `tpl`, `tpl2` and vector helpers. `sv_emit_handler` binds template operands; `t.interp` can override `t.body`. The generator also emits threaded micro-op handlers and native stencil variants. Reuse its inventory, operand binding, variant expansion and extraction. Do not parse the C strings or add a parallel table describing their effects to PE.

```text
generation time:   named µop → one verified QIR body
                                      ├─→ threaded implementation
                                      ├─→ native stencil family
                                      └─→ compose Wordcode handler QIR
specialization:    handler QIR + verified words + entry layout
                                      │
                                   same PE
                                      ▼
                         register-addressed QIR V
                                      ├─→ next guarded composition
execution:                            └─→ thread or copy-and-patch
```

1. **Start at the template declaration.** Replace executable C-string bodies with Quartz builders of ordinary QIR. Keep names, operand roles and patch sites. Use the same definition for register/immediate variants. Derive stack handlers, threaded operations and stencil code from the body. Permit different dispatch, relocation and ABI plumbing, never a separate `interp` algorithm. No hand changes to generated C.
2. **Bottom out once.** Use existing exact primitives wherever possible. For missing irreducible operations define width, signedness, bits, effects, traps, targets and clobbers once at the primitive boundary with the kernel used for concrete execution and safe folding. For example `WADD_RR` needs the specified raw extraction, arithmetic and 32-bit result, not a hookable guest `Q_BIN ADD`. Test boundary values against an independent bit-level expectation. Never inherit undefined host overflow. Build stencils from these leaves without invoking the runtime JIT to compile itself.
3. **Compose, do not translate back.** Bind the handler's named operations to decoded operands using the existing operand roles. Known words, stack depth, homes and immediates are ordinary QIR constants; register contents, memory and unknown outcomes are dynamic. Keep targets and success/failure continuations explicit. A layout contract is not a guest type assertion. Never inject `JitState` into PE.
4. **Apply §5 once to this handler computation.** Reuse §6 for register and stack bindings, overlapping operands and effect barriers. Evaluate dispatch and operand selection when known. Preserve live state at every exit and invalidate aliases after clobbers. No execution of guest effects during specialization. Do not create a second heap, fact lattice, peephole interpreter or version graph for the backend.
5. **Keep the residual usable in both directions.** One named operation has one QIR definition, not necessarily one node. Preserve its exact operands, effects, control and implementation binding. If expansion cannot be emitted, keep the exact named operation or decline. Keep `V` before physical packing. Emit it directly for this execution (§9.4). Only a new guarded request on connected bodies goes back through `qir_lower_qb` (§8.3).
6. **Prove closure through Wordcode.** For every operation allowed in a composed body, show how its residual after `H` survives ordinary lowering and `L` with the same widths, representations, alternatives and effects. A named raw operation may not turn into a hookable guest primitive. Use the existing exact Wordcode encoding where available; account for any missing primitive in the shared inventory, verifier, lowering and handler generation. Until representable, keep a correct external continuation or decline fusion. Direct stencil availability alone does not establish round-trip coverage.

**Phase 2 gate:** generate inventories from `QIR_OPS`, `BC_OPS` and template families. Trace `MOV`, immediate arithmetic, field lookup, branching and a tail transfer through both QIR bindings and lowering. Inventory raw, scalar, vector, call, GC and control templates including overrides; reject missing or duplicate meanings. Demonstrate one end-to-end template and its Wordcode composition before scaling the conversion. Full backend cutover is §9.4.

## 5. Phase 3 — generated threaded machine (H2)

### 5.1 Threaded handler ABI

Use the project's `VM_CC` (`preserve_none`) and `VM_MUSTTAIL` conventions with a **dedicated** handler signature, not `VM_IARGS` padded with unused runtime registers. Every target in one tail chain has the same calling convention, return type, parameter types and count. Concrete and PE families may differ; never cast between them. The ordinary C entry wrapper owns request lifetime and enters once.

```c
/* Target emitted shape, schematic; declarations precede generated bodies. */
#define PE_ARGS const QirNode *ip, QPeSymVal *env, QBuilder *out, \
                QPeFrame *fr, QPeRequest *req, int64_t fuel
#define PE_PASS ip, env, out, fr, req, fuel
typedef int (VM_CC *PeHandler)(PE_ARGS);

static int VM_CC pe_mov(PE_ARGS) {
    env[ip->dst] = env[ip->a];
    PE_NEXT(ip->next);
}

static int VM_CC pe_bin(PE_ARGS) {
    /* Read both sources before dst; handle aliasing. */
    if (safe_known_pair(ip, env) && try_shared_primitive(ip, env)) {
        PE_NEXT(ip->next);
    }
    VM_MUSTTAIL return pe_bin_unresolved(PE_PASS);
}
```

- [ ] `PE_NEXT` transfers through the verified successor, **not** unconditional `++ip`. Inline the common transfer: obtain the next index, handle active continuation boundaries and `Q_END` before dereference, check/charge the next instruction, select its generated target and `VM_MUSTTAIL return target(PE_PASS)`. Apply the same entry check to the first node. Slow paths finishing the current instruction do not charge it twice. No helper returning to a central opcode loop.
- [ ] Start with `ip`, environment base, output builder, frame, request and fuel as six hot arguments. Verify actual register allocation and spills across SysV helpers rather than assuming an ABI register count. Keep common simple handlers leaf/inline, outline measured slow paths, keep heap and continuations in request storage and reload invalidated bases after growth.
- [ ] Handler-local storage expires on a tail call. Never pass a pointer to a local temporary or leave an active cleanup record in that frame. Store suspended state in request-owned storage. Before a safepoint, publish live concrete roots, frame/node position, needed cursors and unwind state; reload after calls. A `setjmp` target cannot belong to a frame already tail-called away. Keep catch/unwind ownership in the live driver or a bounded helper.
- [ ] Dispatch by opcode-indexed handler table over immutable verified nodes first. This is indirect tail dispatch, not a direct-threaded pointer stream. A measured optional prepared table must be request-local, disposable and never serialized. Do not add a threaded executable ISA or rewrite `ProtoQir` with C addresses.
- [ ] Specialize common primitive variants or fuse handlers only after measuring. Avoid a Cartesian product of tags, slots and modes. Keep slow helpers out of hot handlers when profiles support it; residual emission may itself be hot. Defer formatting and expensive span work, but retain exact attribution for every emitted operation and diagnostic.

### 5.2 Control is a continuation, not recursive range walking

`qir_thread_next` in `vm/qir/qir.qz` supplies structural edges, not a complete PE scheduler. Derive arm boundaries using `qir_if_else` and the verified node ranges. `Q_IF.next` is the post-arm continuation, **not** the true arm. Empty arms go directly to their completion. `Q_LOOP.next` enters the body; fallthrough can return to the header. `Q_BREAK` and `Q_CONT` target distinct structural destinations. `Q_SCOPE_END` closes its owner. Returns and tails have `Q_END`, which is a sentinel, never a dispatch index.

- [ ] Represent pending work explicitly using bounded request-owned frames (`K_IF_ELSE`, `K_IF_JOIN`, `K_LOOP_BODY`, `K_SCOPE`, `K_CALL_RET`): caller result/return, alternate arm, join, loop completion, scope cleanup and finish. Keep the resume node, expected boundary, target identity, result convention and necessary snapshot handles. No second VM stack for residual execution. A plain straight-line instruction pushes nothing.
- [ ] A known branch selects one arm. An unknown branch emits `Q_IF`, checkpoints once, schedules then and else with the same input state, retains both outputs, joins reaching edges and resumes exactly once. Intercept transfers leaving an active range **before** dispatching the destination, including jumps over it, empty arms and terminal paths. Early termination (`Q_RET`/`Q_BREAK`/`Q_CONT`, including from an inlined callee) unwinds through the **same** continuation frames (`K_IF_ELSE`, `K_IF_JOIN`, `K_LOOP_BODY`, `K_SCOPE`, `K_CALL_RET`) as normal boundary reach, guaranteeing that an arm return still runs `else`, `qir_b_end_if`, `qir_b_end_scope`, and `qir_b_end_loop` properly.
- [ ] A static loop may follow bounded concrete iterations. For an unknown loop, widen carried facts, visit the residual body, record incoming edges and finish the loop instead of chasing its `.next` forever. Preserve `break`, `continue` and cleanup targets. Charge work on every iteration and bounded auxiliary walk.
- [ ] Known calls with available bodies enter via an explicit caller continuation. Return binds results; a true tail transfer reuses the continuation after cleanup. Otherwise emit the call. Version cycles already appear as structured control; PE does not recognize them inside call dispatch.
- [ ] A terminal, decline or error goes to the appropriate active continuation or live outer driver. Distinguish normal path completion, unreachable continuation, request decline and invalid program. Never return an uninitialized slot or execute a `Q_END` node.

### 5.3 Cutover and generated artifacts

- [ ] Replace `pe_walk_range` and all recursive call sites in the handler cutover. Convert existing fold, memory, frame and rollback helpers into binding leaves, then simplify their internals in §§6–8. The initial machine must already handle control, calls and memory correctly or decline unsupported optimizations. Do not defer correctness to a later cleanup phase.
- [ ] Generate production PE with `vm/qir/unit.qz` into the existing generated unit where practical. Build concrete handlers only in a test target from the same Quartz definitions. No `--tier=qir`, second loader, second binary format, hand-edited C, runtime policy vtable or retained switch fallback. Keep a pre-cutover executable outside the tree for measurement.
- [ ] Track handler sources, shared primitive rules and specs in `Makefile` dependencies. Include generated outputs in bootstrap, cold builds and fixpoint comparisons. Enforce compiler support for the chosen ABI; do not silently compile a recursive chain without `musttail`. Verify the concrete oracle is absent from release objects.

### 5.4 Differential correctness oracle

The concrete binding executes ordinary QIR semantics in a test harness, not a public runtime. It must not call PE, reuse PE's proof results or run a lowered copy in place of interpreting the nodes. Sharing handler source can hide a common error, so compare to unoptimized Wordcode and independent expected results too.

```text
A = concrete(original QIR, input)
B = stack(lower(original QIR), input)
R = specialize(original QIR)       # includes tests and alternatives for a version region
C = concrete(R, corresponding input)
D = stack(lower(R), corresponding input)
E = JIT(lower(R), corresponding input)
require A ≡ B ≡ C ≡ D ≡ E on success and fallback paths
```

- [ ] Use independent fresh equivalent initial worlds, deterministic inputs and captured effect logs. Include staged exports/effects exactly once in the specialized observation. Compare results and arity, error kind/order/span, observable mutations, reachable alias graphs up to identity renaming, hooks and cleanup. Do not compare raw addresses or counts of unobservable allocations.
- [ ] For version-produced input, additionally compare A with execution of the **original Wordcode region** from the same boundary, including the continuation. This detects a translation error shared by all five consumers. On decline verify the original remains runnable and untouched. For analysis-only holes check recovery and executable rejection.
- [ ] Generate bounded well-formed programs and vary fact precision from unknown to fully known. Include each opcode, both guard outcomes, unknowns, immediate operands, overlapping destinations, empty arms, nested terminals, multi-results, numeric edge cases, allocation cycles and failed speculation. Save failing seeds and minimized fixtures. Use execution bounds to detect hangs, not to assert equivalence of two timeouts.

### 5.5 PE speed and structural gate

- [ ] Preserve the corrected pre-threading binary for an isolated dispatch comparison, separate from the pre-yank application baseline. Measure the same verified QIR, semantic work, fuel and outputs. Cover known arithmetic, mostly residual code, branches, memory/closures, calls, checking, prelude generation and runtime requests. Include preparation time, total PE time, nodes visited/emitted, allocations, code size and peak scratch. Report cycles/node and branch/cache counters where available.
- [ ] Inspect optimized assembly for `MOV`, `BIN`, field read, `IF`, call and return. Confirm handler-to-handler jumps, actual register passing, absence of per-op host frames and no recurring spill/reload of the entire hot state. Stress long straight-line chains, nested calls, budget exhaustion and GC under bounded host stack. Ordinary helpers may call and return; dispatch may not recurse.
- [ ] Use the paired measurement protocol in §11 for PE time as well as end-to-end time. Require no representative PE workload above 1.05× the corrected baseline and show measured improvement on the dispatch-heavy fixture before claiming faster PE. If the ABI loses, inspect spill pressure, indirect branches, helper frequency and code layout. Record evidence and revise this contract explicitly before changing dispatch strategy; do not ship two evaluators.

**Phase 3 gate:** all generated families covered, differential ladder green, host-stack and assembly checks passed, measurements recorded, and no production `pe_walk_range`. Re-run after the heap and call changes. Later fusion-specific tests become mandatory when §8 lands.

## 6. Phase 4 — make symbolic memory part of PE

Start with `QPeSymVal`, `QPeVObj`, `pe_demand_sv`, `pe_vobj_to_real`, `pe_snap_*`, `pe_join_if`, `pe_join_escaped_tables_one_sided`, `pe_undo_*` and `pe_gc_visit` in `vm/qir/pe.qz`. These are existing mechanisms to simplify, not a request for a second heap implementation. There is no shared `VirtualObjectManager` between a register allocator and an evaluator.

### 6.1 Values, storage and identity (P1, K1)

```text
  a = [x = input]; b = a; b.x = 42

     environment             symbolic heap
     a ─────────┐
                ├──────────→ #1 { x: 42 }
     b ─────────┘                   │
                         ┌──────────┴──────────┐
                         ▼                     ▼
                    return a.x            return a, b
                         │                     │
                    return 42           p = allocate {x: 42}
                    no allocation       return p, p
```

The two returns are alternative consumers of the same state. The write through `b` changes what `a` observes. Only the second consumer needs a runtime identity.

```text
Value       = Constant(Val) | Dynamic(residual slot, facts) | Ref(local identity)
Environment = logical slot → Value
Heap        = local identity → { description, lifetime proof, realization }
Description = Table(meta, fields) | Grow(meta, kind, length, elements)
            | Closure(proto, captures)
```

This is a semantic model, not an ABI mandate. Keep compact indices and tagged records. Unknown analysis inputs may have no residual slot until seeded. Poison belongs to diagnostic recovery only. Neither unknown nor poison is a runtime `nil`. A value used by emitted code must have a valid operand.

| Independent question | Meaning | Example |
|---|---|---|
| What is known? | Constant, tag, target, shape, grow kind, known fields or unknown | A table shape proves layout, not field contents. |
| What distinguishes versions? | Explicitly promoted or guarded facts projected into a canonical key | Knowing `i=0` locally does not make `0` a green key. |
| What representation is needed? | Description, existing concrete reference or emitted runtime allocation | A virtual point can contain dynamic `x`; a real point can have a known shape. |
| Where may it live? | Scope owner/destination or heap, independent of virtuality | A delayed allocation cannot reuse an expired scope. |

- [ ] Give each newly evaluated allocation a fresh request-local identity, not an allocation-site number. A move, capture, argument, field store or return of a described reference copies its identity, never its contents. Unknown external references may alias unless proven disjoint.
- [ ] Keep realization on the identity, not on independent slot copies. Distinguish a known concrete reference from known immutable contents. A cached residual operand must dominate its use in this builder and path. Invalidate it on rollback, builder changes and incompatible joins.
- [ ] Represent absence, present `nil` where distinguishable, and unknown contents separately. Preserve field order where observable, metadata and source origins. Do not infer immutability from `Constant(pointer)`, a shape or a green identity.
- [ ] Use stable handles across growing arrays and recursive demand. Validate counts and bounds before indexing or narrowing. Capacity exhaustion causes a conservative demand or decline, never silent truncation. No address or local identity from scratch may enter persisted QIR or a specialization key.

### 6.2 Compute, describe or emit (S1, P1, P2)

| Operation | Evaluate without allocation when proved | Otherwise |
|---|---|---|
| Object, grow or closure construction | Evaluate operands in language order; record fresh identity and description. | Emit the original construction if its effects or errors cannot be separated from allocation. |
| Move, bind, capture | Share the same symbolic identity or value; preserve mutable capture cells. | Emit a move only when a residual home is required. |
| Table read/write | Resolve a known key against the current description when lookup and hooks are proven. Update the shared identity for a plain write. | Preserve own-field, method, metatable and hook semantics. Demand receiver/operands as needed and invalidate affected facts. |
| Grow read/write/push/length | Track known indices, length, element kind, conversions and bounds with the runtime's rules. Dynamic elements are permitted. | Emit checks, growth, errors and kind transitions in order. Never turn unknown index into absence or skip a failing access. |
| Closure creation, capture read, call | Retain target and symbolic captures. Feed them directly to the single call path, including self references. | If only target is known, read actual captures as needed; materialize callable/arguments for an opaque call. |
| Equality, type, `is`, metadata | Fold identity only for proven same/distinct identities with plain identity semantics. Fold known predicates only if dispatch permits. | Preserve hooks, nominal semantics, equality rules and exceptions. |
| Store in another description | Store a reference edge, including sharing, when containment is valid. | A store into externally observable memory demands concrete operands and invalidates affected aliases. |
| Global, opaque call, FFI, actor, debug observation, return or side exit | Stay symbolic only if the consumer is evaluated inside the request and all observations are accounted for. | Demand the reachable values before exposure, obey existing boundary rules, and forget facts subject to unknown writes. |

A dynamic value stored in a known field is not itself an escape. A call to an inlined known function is not itself an escape. A read of one known field does not demand its siblings. A dead description emits no allocation, but all required initializer effects and errors survive.

#### Forwarding without virtualizing the receiver

- [ ] For an existing plain object, track a known location's latest value in the same symbolic memory. Distinguish identity, layout and contents. A store that must execute can still supply a later read. Unknown aliases, calls, shape changes, hooks and overlapping physical accesses invalidate affected entries. At joins keep only what all reaching paths justify.
- [ ] Separately prove a store dead or delayable: no observer before overwrite or death, including early exit, error, cleanup and concurrent exposure. For scalar loop carry, prove initialization, backedge transfer and reconstruction at every observable exit. Otherwise keep the store at its original point. Never hoist a possibly failing access onto a zero-trip path.
- [ ] Apply this same rule to private handler stack cells and to the previous generation's frame accesses (`STORE_FP`/`LOAD_FP`) during renewed high-level PE. Modeling private memory loads and stores as symbolic variables lets store-to-load forwarding and dead-store elimination turn previous-generation spills and hot-loop object fields into plain scalars in `H`, allowing fresh `ql_regalloc` in `lower` to promote them directly into registers in `W′ → V′` with no separate `mem2reg` pass. Keep frame identity and lifetime separate from slot index. A resume edge, safepoint root, alias or helper observing a slot still requires retaining that write even when hot-path reloads fold. Compare [the two memory examples](../architecture/QIR_PE.md#a-real-object-can-have-symbolic-contents).
- [ ] Treat registers and private memory homes as bindings (§8.3). Forward through internal parameter shuffles and private spills, removing dead stores only when no live exit, clobber or alias requires them. Preserve raw bits and root kinds. Verify fresh placement after the old memory/register transfer disappears; do not make a register name or spill slot an immutable fact about the next generation.

### 6.3 One demand operation, two different lifetimes (P1, L2, R1)

- [ ] Use `demand(value, use point)` as the only conversion to a residual operand. A constant supplies a legal constant operand; a dynamic value supplies its live slot. For a reference, reuse its dominating realization or emit the required allocation and initialization once per runtime path. Repeated demands through any alias return the same identity.
- [ ] Preserve evaluation time: capture the value an initializer had when evaluated, not a later mutable slot's contents. Keep side effects, errors and hook invocations at their original observable positions. Reconstruct raw contents only if initialization cannot invoke hooks a second time. Otherwise residualize the original construction.
- [ ] For sharing or cycles, reserve the identity before descending. Where supported allocate shells, memoize slots, then fill references with valid roots throughout. Use supported closure self-capture encoding. For an unrepresentable cyclic graph, roll back to before construction and emit the original sequence or decline. Never duplicate a node, expose a half-initialized object or recurse forever.
- [ ] `pe_vobj_to_real` is not a shortcut for residual allocation. A real compile-time object is legal only for a proven staged value with the required once-only lifetime, legal serialization and committed ownership. No promotion of arbitrary mutable graphs to immortal constants. A fresh object returned by a repeatable function must be fresh on every call even if every field is constant.
- [ ] After exposure, all aliases refer to the same realized object. Preserve only justified facts. No stale symbolic read after an unknown call, metadata change, freeze, external write or alias mutation. Subsequent writes to a realized object must reach residual memory when observable.

**Worked acceptance cases** (assuming ordinary table operations and no hooks):

```text
p = [a=10, b=x]; p.a + p.b      → 10 + x; no table allocation
a = [x=1]; b = a; b.x = 42; a.x → 42; no allocation, one shared identity
a = [x=x]; b = [inner=a]; b.inner.x → x; neither table escapes
p = [x=x]; return (p,p)         → one fresh allocation, two aliases per call
f = closure(add, [x]); f(10)    → x + 10 when legal; no closure allocation
p = [x=x]; opaque(p); p.x       → demand before call, reload after possible mutation
```

### 6.4 Branches, loops and rollback (P2, C1)

- [ ] One checkpoint contract covers environment, heap identities and contents, realizations, aliases, pending effects, staged writes, control/inline frames, builder pools, constants, speculative requests and root ownership. Use existing snapshots/undo where practical. Do not create distinct rollback systems for branches, unrolls and inlining. Rollback never refunds work or retracts already-observed external effects.
- [ ] Separate **fork/join** from **abort**. Both dynamic arms start from the same semantic snapshot; retain the emitted code of each arm. Abort discards the failed attempt's output too. A terminated arm has no fallthrough facts; its effects and terminal still exist. Replace table-only one-sided repair with a general live-identity rule.
- [ ] At a join retain only facts true on every reaching edge. For the same identity and compatible layouts, merge differing live fields through predecessor moves if legal. For incompatible shapes, different identities or one-sided realization, demand on the necessary predecessor edges and merge concrete references, preserving alias relationships. Never use a slot defined only in the other arm. Decline if this cannot be expressed safely.
- [ ] A loop header cannot accumulate fresh compile-time identities per runtime iteration. Widen modified knowledge, preserve proven invariants, and carry scalar fields only when identity is unobservable and alias relationships stable. Otherwise realize live objects before the relevant backedge or leave original allocation inside the loop. Never hoist a fresh escaping identity out of its iteration.
- [ ] A failed static peel restores pre-loop memory, pending effects and residual state. On guard failure, residualize the live graph needed at the exit; do not restart before completed effects. If that requires an unavailable continuation or deopt map, decline the transformation.

### 6.5 Effects and reachability (P2, O1, R1)

- [ ] Pure, proven operations may fold. Private described writes update the heap. Permitted once-only staging writes are isolated until commit. Unknown or externally visible work stays residual in order. Do not execute user hooks, I/O, FFI, actor operations or runtime mutations speculatively. Never use undo as a substitute for isolating irreversible work.
- [ ] Invalidate knowledge reachable through possible aliases, captured variables, metatables and globals across unknown writes. If the affected set cannot be bounded safely, forget uncertain memory facts or decline. Distinguish loss of contents from loss of identity.
- [ ] Traverse concrete `Val` roots in the environment, heap, metadata, captures, staged and old undo values, branch snapshots, pending constants, contexts and active candidates. Visit cycles once. Preserve prior GC root chains on nested requests and unwind. Reclaim scratch on success, decline, error and cancellation. The runtime GC traces real references, not imaginary runtime objects.

### 6.6 Scope ownership is a proof, not an allocation hint (L2, B1, R1)

Consult [GC.md](../architecture/GC.md), `vm/lang/scope_alloc.qz`, `vm/qir/{pe,lower}.qz`, `vm/bc/verify.qz` and `vm/rt/gc.qz`. The frontend's destination and temporary stacks are distinct: a callee may construct a result in its caller's destination. Its own temporary scope must not free that result.

- [ ] Preserve the source proof through inlining, delayed demand, branch movement, loop peeling, cycle fusion and return. Track the intended owner/region and destination across remapping. An open S0/S1 bit or nonzero depth alone does **not** prove the original owner is still live. Nested iterations may reuse the same stack.
- [ ] Never let a longer-lived object retain a shorter-lived reference, including through captures, elements or metadata. If a delayed allocation cannot use its proven region, choose a legal longer lifetime for the whole affected containment graph, or decline and retain original placement. Moving just the parent to the GC heap is not a repair for a dangling child.
- [ ] No runtime promotion, new escape checks or changes to the collector to rescue an invalid transformation. Preserve scope exits and destination-specialized call contracts on every transfer. Test stack reuse, early breaks, returned nested objects and GC during partial realization.

**Phase 4 gate:** verify the worked examples structurally on residual QIR and semantically against unoptimized execution. Test every kind under aliasing, branch joins, loops, nested rollback, scope exit and GC stress. A request can end with zero materializations and still preserve required effects.

## 7. Phase 5 — one call path, private construction and JIT-owned installation

### 7.1 Calls and continuations (P3)

- [ ] In `pe_call_sv` and `pe_call_proto`, resolve concrete, static, virtual and self calls into one known-target description: proto, symbolic receiver/captures, arguments, result convention and effective continuation. Unknown targets residualize. Builtins use primitive semantics, not another inliner.
- [ ] Delete duplicate virtual-closure frame setup, recursion gates, result block, walk and rollback. One call path chooses fold, inline or residual. LBBV composition owns cycle closure; PE sees only ordinary loops and transfers. Test concrete and virtual closures including escape, shared captures and multiple results.

### 7.2 Commit only validated output (J2)

**Complete this before making more cycles match.** Fixing equality alone would expose nested locking and unsafe transfers. Remove the existing publication path rather than hiding it behind a flag.

Files: `vm/qir/pe.qz` (`qir_fuse_cycle`, program/spec/helper drivers), `vm/bc/build.qz`, `vm/spec/abi.qz`, `vm/jit/{rt,ctx}.qz`.

- [ ] Build residual nodes, arguments, spans, constants and unresolved references in private scratch. Keep each request's input immutable. Reuse builders and arenas; do not introduce another IR. Release scratch when the last consumer finishes.
- [ ] Remove speculative `asm_fn_open` by formatted name. Reserve recursive references privately. Allocate fresh identities independent of truncated display names, `g_pe` resets or `fuse_seq`. Never reopen an unrelated function on a name collision.
- [ ] One publication boundary for a compiled version: verify `H` → mark and lower privately → verify `W` → specialize handlers → verify `V` and its edge contracts → prepare executable entry → publish `V`, entry and cache together → redirect eligible sites. A standalone input starts at verified `W`. Root `V` independently of `H` and scratch. Refactor early-publishing assembler helpers; freeing only `QBuilder` is not rollback.
- [ ] On decline, budget exhaustion, unsupported effects, diagnostic unwind, validation error or installation failure, release scratch and restore roots and entry state. No new registered proto, constant, global mutation, stale pointer, cache entry, unreachable stub or consumed version slot. Diagnostic counters and fallback patching are allowed.
- [ ] Use the §6.4 checkpoint for each attempt, including pending specs and cycle flags. Charge attempted work even after rollback. Remove dead state such as `fuse_abort` if no producer remains.
- [ ] Root temporary objects, residual constants, cached facts and published protos across allocations. Audit unwind and teardown. Nested compilation must not clear an active request: use invocation state or decline unsupported reentry before mutation.

### 7.3 One lock owner; no code rewind (J2)

- [ ] `resolve_revisit` already holds `g_jit_mu`. Return a candidate to the JIT. Remove `jit_attach_proto` from PE. Use one installation body with a caller-held-lock contract and a locking wrapper for external callers. No recursive mutex. Document lock order with assembler, proto and GC operations; avoid user callbacks and inverted locks during resolution.
- [ ] Keep lazy/single-thread restrictions until concurrency is proven. Prepare representation adapters before publication. Patch only sites whose facts imply the key. Failed guards must reach a valid ordinary version with the correct live state. Never redirect unrelated callers of the same proto.
- [ ] Delete fusion-only `code_mark`, `call_mark`, `ext_refs`, `non_tail_calls`, their maintenance in `emit`, `inline`, `rt`, and the rewind/invalidation section of `resolve_revisit`. Remove unused ABI fields and generators. Retain unrelated arena/debug facilities. Old code and return addresses remain valid for the arena lifetime.
- [ ] Look up existing variants before checking capacity. At capacity, decline new variants before allocating or emitting. Measure retained discovery code and adapters. A full cache must not compile uncached variants forever.

**Gate:** inject failures before each commit stage and repeat them. Program counts, cache contents, active code and roots remain valid. Test lock ownership and successful installation with a synthetic candidate now; repeat with real fusion in §8. Two contexts get distinct identities and subsequent requests reuse them. Existing non-tail returns and external edges survive installation.

## 8. Phase 6 — schedule guarded QIR at block and region scope

**Two request sizes, one scheduler.** Follow `lib/vtrace.qz`: `get_cell` defers a successor, `vt_emit_standalone` and `fuse_loop` both call `@.loadstring`, and `bind_cell` redirects an entry. Use existing QVM entries and stubs, not a second cell implementation. Here a complete request runs `H → lower → L` without source generation. Store **the output of `L`** for composition, not the input to lowering and not the emitted machine bytes.

### 8.1 From a QIR boundary to an executable version (V1, K1, B1)

```text
             QIR block A          A′ → B′ → C′ → A′
                  │                        │
            entry tests           compose + next-entry tests
                  └───────────┬────────────┘
                              ▼
                        verified QIR
                              │
                       same PE (§5)
                              ▼
                      high-level residual H
                              │
                         qir_lower_qb
                              │
                ql_analyze → ql_regalloc
                              │
               parallel moves + Wordcode emission
                              ▼
                 verify W → handler PE (§4.4)
                              ▼
               register QIR V ───→ retain for composition
                              │
                   patch → install → execute
```

#### Cut over one complete path, then remove the competing decisions

1. **Identify the unit before placement.** Use verified QIR entry, branch arms, joins, loop targets and continuations (`vm/qir/qir.qz`, §5.2). A version names a logical entry and its applicable assumptions, not a Wordcode PC plus register snapshot. Use the existing builder to bind live slots and close outgoing paths with ordinary transfers to their continuations. No new block opcode or fragment IR. A range ending inside an open scope is not by itself a complete program. Preserve ownership and cleanup or decline.
2. **Schedule, do not interpret.** In `vm/jit/{ctx,rt,emit}.qz` reuse lazy lookup, stubs, linking and capacity checks. On a miss select useful entry observations, including promotions. Replace `want_tag` / `want_shape` as inference engines: a peek supplies a candidate test, never a proof. Missing observations leave the operation generic. A value first available later may be tested there or at a successor request. A key selects a candidate; it never waives its tests.
3. **Build the request.** Wrap the selected QIR with exact predicates and `Q_IF` (§4.2). Every failure resumes the unmodified remaining work, never the failing entry again. An edge already proving a requirement can enter its successful continuation only with that implication checked. Preserve any dependency of removed work through both applications. Seal and verify before PE.
4. **Compute H.** Call the §5 driver with runtime effects forbidden. A request ends at the transfers present in its input; PE never asks the version cache to compile an unknown successor. The scheduler resolves that edge when taken. PE alone refines, folds, inlines, virtualizes and drops dead work. Remove a dead result only if its evaluation has no required effects, traps, hooks or divergence.
5. **Assign homes for this generation.** Lower verified `H` through `vm/qir/lower.qz:qir_lower_qb`. Reuse `ql_analyze`, `ql_regalloc`, `emit_par_moves` and `emit_range` for every size. Verify `W`. No incremental registerizer or separate region backend. Standalone Wordcode joins here, without constructing a fictitious `H`.
6. **Compute and own V.** Specialize the interpreter on `W` (§4.4). Verify the register-addressed residual. Give the version ownership of that body, operand pools, constants, spans, tests, continuations and live entry/exit bindings. Preserve it before tile packing or patching. Release request scratch; the next composition must work without `H`.
7. **Execute and link.** Derive threaded or copy-patched execution from `V`. Prepare adapters before publication (§7). Match live homes, representations, returns and roots at each transfer. Keep compatible native fallthrough. A missing continuation may call the compiler then enter native code directly. Preserve ordinary execution on decline.

```text
on_version(entry, live):
    if disabled: take_original_edge(live)
    tests = select_tests(entry, live)             # observations only
    if reusable(entry, tests): enter_checked_version(live)
    if full: take_original_edge(live)
    P = guard(tests, bind_QIR_unit(entry))        # includes miss continuations
    validate(P)
    H = PE(P)
    if declined: take_original_edge(live)
    W = verify_wordcode(lower(verify_QIR(H)))
    V = PE(bind_interpreter_QIR(W))
    if declined: take_original_edge(live)
    version = verify_prepare_install(V, W)        # owns V and executable entry
    if not installed: take_original_edge(live)
    enter_checked_version(live)
```

This is control flow, not new public APIs. Check opt-out before any specialization work. Hits and transfers are terminal. An unspecialized block can still be useful; region recurrence additionally needs the progress check in §8.2.

#### Trace one addition all the way through

```text
logical input          PE result                        existing lowering
raw_int(x)?            raw_int(x)?                      test → miss continuation
  raw_int(x)?            y = x + 1                      checked add + overflow path
    y = x + 1            next(y)                        transfer live y
    next(y)            else fallback(x)
  else other(x)
else fallback(x)
```

- [ ] With exact `x == 3` after a raw integer test, expect a constant 4 on success. With only a tag, remove the redundant test, not overflow behavior. With no proof preserve dynamic dispatch. Use §4.2 for all three. Test miss, overflow and hook cases. Repeat the same request as ordinary input to PE without the scheduler.
- [ ] Preserve guest choices through lowering. A generic `ADD_S` alone cannot promise integer operands. Encode any required preconditions and alternatives in the verified computation. Handler PE may simplify the implementation using its actual inputs, not by guessing discarded guest facts. Keep generic behavior where no proof exists. Inspect both residuals, Wordcode and native output together.
- [ ] Split the responsibilities of `vm/jit/ops.qz:compile_step`, not its semantic implementation. Move version scheduling to QIR, guest inference and structural inlining to §§4–7, and handler specialization to §4.4. Delete the competing `VVal` walk and duplicate `prim2` inference at cutover. Retain needed decoding, representations and physical emission. No PE over `RecOp[]`; audit backend-only consumers before deleting records.
- [ ] Gate the cutover on one complete block hit/miss, two connected blocks and then a closed loop. Check the same PE handlers and lowering entry on each. Measure cold request time, retained QIR bytes, spills, moves, stack-cache residency, code size and fallthrough against the preserved baseline. Fix measured losses in the responsible layer, not by shipping a second compiler.

### 8.2 First closure and the pre-jump transfer (C1)

```text
        executed once                   not yet taken
  ┌──────────────────────────┐         ┌──────────────┐
  H(σ₀) ──→ B ──→ C ──→ [ σ₁ ] ─ ─ ─ ─→ H(σ₁)
                           │
                 pause at the closing edge
                           │
             ┌─────────────┴──────────────┐
             ▼                            ▼
   compile the next traversal      preserve live σ₁
   H + B + C + tests + exits       while compiling
             │                            │
             ▼                            │
   PE → lower → PE → install              │
             └─────────────┬──────────────┘
                           ▼
                    take ONE transfer
                    ╱               ╲
             installed              declined
                 ▼                      ▼
          H′(σ₁) → LBBV               H(σ₁)
```

`σ₀` entered the peel; `σ₁` is what the peel produced. The **tests** go into the program. The **live values** go to the selected entry. Neither path reruns the peel.

```text
observed execution:  P → H₀ → B₃ → C₁ → [about to jump to H₀]
selected residuals:      H₀ → B₃ → C₁ → H₀
guest state:             σ₀              σ₁
```

- [ ] Track connected traversed version edges, not compilation order or proto membership. On first compatible return the nearest closed suffix seeds a region. Preserve order and repeated occurrences. Exclude P and untraversed alternatives from the hot path, not from program semantics. Recover linked edges only when unambiguous. Decline stale ancestry. Subsequent traversals may enlarge this region (§8.4).
- [ ] Support local nonzero-PC loops, cross-proto dispatch, nested reductions and cycles in newly versioned output. Require verified residual bodies, not `pc == 0`, original frontend `Proto.qir`, a local intrinsic or a `PQIR_FUSED` bit. Different outstanding continuations need not form a loop. Keep the live outer prefix when an inner cycle reduces.
- [ ] Before the closing jump distinguish three things: the next header's logical operands, the facts worth testing about them, and the actual live state that will enter either successor. The first two build the QIR program. Only the third supplies runtime values. Never bake red scalar samples into constants.
- [ ] `emit_edge_to_ve` can reconcile into a weaker layout. Preserve outgoing semantic evidence before losing it; describe the actual runtime homes at the stub after any already-executed moves. `emit_revisit_stub` can share `ve.cyc_si`; never overwrite a predecessor's distinct edge contract. `resolve_revisit` must not use `v0.snap` as the sole evidence or assume it describes pre-move registers.

#### Closing-edge algorithm

```text
on_close(edge, suspended_state):
    seed = connected_closed_suffix(edge)
    path = eligible_cyclic_region(seed, traversed_edges)  # may include rejoining paths
    if disabled or incomplete(path): take_original_edge()
    inputs, exits = logical_boundary(path, edge)
    if not representable(inputs, exits): take_original_edge()
    body = compose_QIR(path.register_QIR_bodies, inputs, exits)
    program = guard(next_entry_tests(edge), body, orig_or_fallback)  # single `else` fallback (`ORIG` within budget, exit/call past cap)
    validate(program)
    if compatible_cache_hit(program, edge): enter_checked_candidate(suspended_state)
    if exhausted or unchanged: take_original_edge()
    H = PE(program)                       # ordinary guarded request
    if declined: take_original_edge()
    W = verify_wordcode(lower(verify_QIR(H)))
    V = PE(bind_interpreter_QIR(W))       # same evaluator, known program
    if declined or no_progress: take_original_edge()
    candidate = verify_prepare_install(V, W)
    if not installed: take_original_edge()
    enter_checked_candidate(suspended_state)
```

Each transfer is terminal. Do not mutate suspended guest state to build the candidate. Charge composition as well as PE against the budget; a cheap lookup may precede composition if it proves the same program and boundary contract. Every reused entry still enforces the required tests. Never execute a second lap to collect evidence.

### 8.3 Composition owns control; PE owns inference

- [ ] Compose the verified `V` bodies fed to threaded execution or copy-and-patch. Use their existing QIR operation definitions, never decode stencil text, `RecOp[]` or earlier source. Replace only selected internal continuations; preserve every other arm. Bind live-ins, constants, captures, results, aliases and scopes.
- [ ] Treat each incoming register and private frame slot as a variable/parameter and each write as a new definition. Read sources before overwrite. Rename body-local definitions per occurrence. Use the actual edge contract to bind predecessor outputs simultaneously to successor inputs, including stack/frame state and representation changes, so renewed guarded PE forwards private frame/field loads, drops dead stores, and exposes plain scalars for fresh registerization into registers (`H → lower → W′ → V′`). Account for an adapter exactly once. Equal register or frame-slot numbers alone prove nothing.

```text
V_A: r2 = add(r0, 1); r0 = r2     edge: B.r1 ← A.r0     V_B: r0 = mul(r1, 2)
                              ↓ connect reaching definitions
guarded input: t = add(x, 1); a = t; b = a; y = mul(b, 2)
next H:        t = add(x, 1); y = mul(t, 2)
next W:        ql_regalloc assigns homes from the new live ranges
next V:        PE(interpreter, next W) → execute and retain
```

- [ ] This example assumes dead intermediate copies. Reapply ABI constraints where still observed: external calls, live exits, error paths, roots and clobbers. On a miss needing `A.r0`, supply the value of `t` in the required home. Never erase an observable conversion. Include swaps, register reuse and nested frames in tests. No second register allocator or untyped reinterpretation of raw operands.
- [ ] Express facts required by the version as ordinary test/branch pairs. Reuse an existing dominating test instead of duplicating a guard prefix. If an incoming fact justified removed work and is not otherwise established, include its exact test before dependent operations. Keep interior decisions at their valid points. An entry test cannot justify a mutable dependency after a write.
- [ ] Form `Q_LOOP` and an explicit `Q_CONT` with simultaneous updates for the closing edge. Place tests inside the loop when they must be rechecked. An external prefix suffices only for invariant facts; otherwise leave a test at recurrence or exit. Reuse parallel moves or temporary slots for swaps, rotations and shared references. A call may disappear into the loop only if its outstanding continuation and cleanup are preserved.
- [ ] Both arms must have executable semantics. Within node, frame-slot (`< 200`), and generation budgets, emit the two-branch guarded form (`if guards then NEW_LOOP else ORIGINAL_LOOP`) with **one** copy of `ORIGINAL_LOOP` (`O(|guards| + |NEW| + |ORIG|)`, folding multiple guards into a single boolean or short-circuit `Q_BLOCK` + `Q_BREAK`), so PE refines `ORIGINAL_LOOP` under negative knowledge (`¬G`) and simplifies nested generation dispatch (`if G₂ then L₂ else (if G₁ then L₁ else L₀)`) as ordinary QIR; keep loop-modified slots conservatively widened across both arms (`pe_scan_mod_slots`), track excluded-tag/negative facts in `pe_refine_branch`, and fall back to an ordinary exit/call beyond the size or generation cap so cumulative refusion stays bounded (`O(n)`, not `O(n²)`). Prefer ordinary structured alternatives, `Q_BREAK`, `Q_RET` or tail calls to representable continuations. At an entry failure, take the original unpatched continuation without re-entering the same failed candidate. An interior failure resumes at the corresponding remaining work with reconstructed aliases, not the start of an effectful prefix. No arbitrary jump to a native address in QIR.
- [ ] Prove the existing call/return ABI can carry live values, captures, results, open scope owners, stack extent and cleanup. A nonzero-PC region may include its remaining continuation if expressible. If no exact exit is available, decline; do not invent an OSR engine or silently assume a whole function can restart. Verify the composed input **before** PE.
- [ ] PE runs only ordinary handlers. `Q_IF` performs §4.2 refinement, memory follows §6, calls follow §7.1, and loop joins preserve only justified invariants. No `fuse_mode`, version ancestry, proto-on-cycle queries or implicit feedback channel inside PE. Region-specific decisions end at the producer boundary.

#### Worked example: the first check stays, the second disappears

Suppose an interpreter's first traversal changes `(pc=3, acc=10, ticks=0)` to `(3,13,1)`. `pc` is an exact integer dispatch key; `acc` and `ticks` are red. For clarity `next_pc` and the loop exit are shown symbolically. The failure continuation implements ordinary execution at this boundary.

```text
Composed block residuals + entry test    after the same PE
loop                                     loop
    if pc == 3 then                          if pc == 3 then
        if pc == 3 then                          acc = acc + 3
            acc = acc + pc                       tick()
        else other_dispatch()                    pc = next_pc()
        tick()                                   continue
        pc = next_pc()                       else return fallback(pc, acc)
        continue
    else return fallback(pc, acc)
```

The outer test is the new header requirement, repeated because `next_pc()` can change the key. The second test survived earlier block PE under a weaker contract. Composition preserves it; region PE proves it redundant. Another successful lap reaches accumulator 16 and counter 2. Compilation never calls `tick`. Change the key to exercise the alternative. Reuse the code with a different accumulator. Test the actual IR and effect log.

### 8.4 Publish, re-version and stop (C2)

#### A side path is an ordinary continuation

```text
first closure      A → B → C → A          H → lower → L → V₁
later traversal    A → B → D → E → C → A
refusion           loop { A; B; if p { D; E }; C } → H → lower → L → V₂
```

- [ ] Let an exit resolve to an ordinary compiled version. When the observed edges close an enlarged compatible cycle, compose the connected residual bodies with their **actual branch conditions**, joins and exits. Use the retained graph or the equivalent residual, not both copies of a shared prefix. Never concatenate mutually exclusive histories. The compiler does not need side-trace handlers.
- [ ] Preserve the original alternative when the new path does not rejoin, cannot be structured, exceeds budget or has incompatible live state. A new path does not prove `p` at entry. Reuse ordinary §6.4 heap joins. Include changed connectivity and exit contracts in reuse checks. Publish privately, retain the previous working entry on failure and bound growth across refusions.

```text
V₀ bodies    H₀ → B₃ → C₁ → H₀        actual execution closes a cycle
                    │
                    └─ compose → guarded PE → H₁ → lower → W₁ → L → V₁
                                                                      │
V₁ execution       D₂ → E₀ → D₂  ◄─────────────────────────────────────┘
                         │
                         └─ compose → guarded PE → H₂ → lower → W₂ → L → V₂
                                                                          │
                              execute; reuse or decline unchanged work ◄───┘
```

Each generation starts from the register-addressed computation of the versions that actually ran. A region can participate in another closed path alongside ordinary blocks or other regions. Recurring transitions may internalize more calls and transfers. Convergence is not required: the working entry must remain usable when the graph grows, budgets expire or a candidate fails.

1. Validate `H`, recompute marks, allocate homes, lower, verify `W`, specialize the interpreter, verify `V` and publish under §7. Actual inputs enter at `σ₁` on either result. Never replay `σ₀` or apply both adapters.
2. Cache on a stable logical entry or region identity, normalized tests, dependencies and continuation contract. Compare full identities on hash hits. No raw red payload or scratch handle. Bound retained QIR bytes, attempts and installed variants across the lineage.
3. Pin `V` while referenced by a runnable specialization request or composition. Trace its concrete constants. Release when no longer needed; never invalidate executable returns. Without a body, execute normally rather than reconstructing it from tiles. Compare equivalent work modulo local renaming and incidental placement while respecting observable ABI differences. Bound attempts and growth even when equivalence cannot be proved.
4. Remove runtime dependence on frontend `ProtoQir`, `QPeCtx` injection, `pe_callee_on_cycle`, `pe_callee_matches_header`, `qir_fuse_cycle` as a special evaluator, fusion-only state and exclusion bits. Replace the resolver's request with composition plus the ordinary evaluator. Keep backend `loop_try_vec_plain` separate; SIMD is not evidence of region PE.

**Gate:** start with standalone `.qasm` (§9.3). Show the first `V` bodies, a nonzero header, a derived fold, a failed test after an effect, an unsupported-edge decline and two complete feedback generations. Discard frontend input, intermediate `H` and scratch before each subsequent composition. Demonstrate bounded repetition of an unchanged cycle.

#### Why recompile a fallthrough path?

Block PE and native linking may already eliminate every dispatch between versions. The target is fewer operations **within** that path. The outgoing state can justify tests at the next header, and the complete region lets PE defer realization across version boundaries. Re-lowering assigns homes to the surviving computation. No later observation retroactively licenses deleting an earlier effect.

```text
                 same native fallthrough in both cases
baseline    A: allocate/store ── B: load/add/store ── C: load/use
region PE   A: describe #1    ── B: update #1.x   ── C: use #1.x
native                         add ──────────────────── use
```

The middle row is compiler activity, not guest execution. The bottom row is a target for a non-escaping, hook-free temporary. The block residuals must still express allocation and ordinary accesses. When composing, internal transfers cease to expose `t`; PE can now prove no runtime identity is demanded. A real object carried into the region is not a fresh allocation.

- [ ] **Isolate timing of knowledge.** Build a path where C establishes a useful fact absent from the original A contract. Show its test in composed QIR, a derived fold in A on the next traversal and a correct failure path when the fact changes. Do not count ordinary A → B forward propagation as a regional win.
- [ ] **Isolate scope of evaluation.** Hold header facts fixed. Use the [A/B/C temporary](../architecture/QIR_PE.md#why-this-can-beat-perfect-lbbv-fallthrough). Verify one logical identity spans the residuals, no allocation on the non-escaping path and exact identity on an exposing exit. Add opaque mutation that forbids folding the next read. If block PE already removes it, report parity and choose another measured source of work.
- [ ] **Compare like with like.** Match source PE, block PE, initial Wordcode, inputs, tests, inlining, layout and loop/SIMD options. Suppress only the region request in a test build, never `--no-pe` or `--no-facts`. Prove baseline fallthrough by disassembly or executed edges.
- [ ] **Prove the cause.** Compare input `V` bodies, composed QIR, new `H`, `W`, new `V` and executed paths. Attribute allocations, loads/stores, guards, calls, spills and branches to guarded PE, lowering, interpreter PE or final emission. Do not infer native savings from node counts.
- [ ] **Include the cost.** Use §11's paired runs. Report cold time, retained bodies even on paths that never close, first closure, composition/PE/lowering, re-versioning, code bytes, steady-state and end-to-end time. Divide incremental setup cost by positive per-lap savings for break-even; otherwise report none. Require correct effects and a measured steady-state improvement before claiming a win.

### 8.5 One walk across all requests
- [ ] Keep one operation walk. Use shared semantic helpers for primitive folding; test overflow, doubles, NaN, signed zero, truthiness, hooks, errors and unsupported operands against the stack VM. Never fold a metamethod dispatch as an unconditional primitive.
- [ ] Dynamic branches share one snapshot/join rule. Merge live differences, discard terminated arms, preserve aliases and materialize an escaping virtual object once. Unknown loops widen changed facts, retain proven invariants and never commit a failed peel. Check stores, calls, exceptions and `defer` ordering against unoptimized execution.
- [ ] Share frame initialization, dispatch and completion. Drivers supply verified QIR, formal operands, limits, diagnostic sink and effect permissions. No hidden runtime facts, PE-only trace caller or mode-specific operator switch.

### 8.6 Program, chunks, check and observation

- [ ] `qir_pe_program`: distinguish source and residual ownership. Eliminate redundant lowering and attachment. Prune only after all reachable residual constants, closures and debug references are settled. Keep `preinit_top_types` in `vm/lang/cg_fn.qz` (AST pre-evaluator for top-level `type` declarations via `@type.@named`/`@type.@call`) consistent with `@named`/`@type` hook semantics, or retire it cleanly once QIR PE subsumes it.
- [ ] `qir_pe_chunk`: honor `entry`, `min_pid`, environment and `run_pe` from `vm/lang/load.qz`. Specialize only the new reachable chunk. Never rewrite prior protos or execute runtime effects at load time. Remove the lower-only stub and premature/double attachment in `vm/lang/cg_fn.qz`. On opt-out or decline lower and attach once.
- [ ] `check` and `qir_pe_check_obs`: use the same semantics with diagnostic/observation output and no runtime commit. Preserve parse recovery, holes, arity/type errors, spans, dependency invalidation and LSP target filtering. Unvisited functions still receive required checks. Do not mutate global `pe_budget` or publish helper protos when checking.
- [ ] Test `loadstring`/`loadfile` with PE on/off, captures, staged constants, prior globals, a residual effect that must run exactly once, failed chunks and repeated loads. Verify folding structurally, not just by identical output. Test CLI diagnostics and the complete LSP suite.

### 8.7 One optimization policy

- [ ] Normalize CLI options once in `vm/main/quartz.qz` and `vm/spec/cli_spec.qz` across source, `.qbin`, AOT, check, chunks and embedding. `--no-pe` and `--pe-budget=0` disable guest source, block and region PE, not verification or execution. Distinguish mandatory handler realization for a selected backend from optional guest requests in counters and help. No fallback Wordcode LBBV. Define precedence and `-1`, zero and positive budgets. Reject malformed or out-of-range values. No unchecked multiplication.
- [ ] One allowance per specialization request. Charge nodes visited/emitted, calls and unroll attempts consistently, including failed speculation. Derived caps must be monotone and saturating. Separate representation/safety bounds from profitability; unlimited effort never disables safety checks. Replace scattered `450`, `16`, `4`, `180`, `64`, `250`, `32` gates with justified named safety constraints or the shared policy. Do not simply move magic numbers to a struct.
- [ ] Retire the independent structural Fibonacci inline policy for QIR specialization. Keep only demonstrably backend-local leaf/calling-convention work or non-QIR fallback. Remove obsolete CLI flags and update tests/docs together. Keep independent backend controls such as vectorization, ordinary version capacity and diagnostics. PE off must not disable local Wordcode loop optimization.
- [ ] Separate checker work limits from optimization effort. Document when `check` enables symbolic diagnostics and how explicit opt-out works. Zero must not silently become `8192` or `-1` for runtime fusion.

**Gate:** compare effective settings and attempts at zero, default, small, large and unlimited budgets. Show equal opt-out behavior, bounded termination under adversarial recursion, real chunk folding and no dangling speculative state.

## 9. Phase 7 — finish handler specialization and retire the second symbolic heap

The present JIT has its own `LOC_VOBJ`, `VObj`, `VK_CLO`, `VK_LIST`, `VK_OBJ`, field operations, equality, call forwarding, graph traversal and materialization. That is more than a physical register choice. The target has **one owner of structural object knowledge: QIR PE**. Do not rename the JIT graph and call it a backend optimization.

### 9.1 Measure before deleting, without shipping two paths

- [ ] Before changing the JIT, capture a baseline for allocations avoided, surviving allocations by kind, code size, GC bytes, cold compilation and hot execution. Compare matched builds with existing JIT virtualization present and removed in an isolated measurement branch. No permanent comparison flag. Separate source PE, non-cyclic dynamic code, fused cycles, no-PE, `.qasm`, `@micro` and `.qbin` workloads, explicitly including `vm/prelude/prelude.qz`'s `Result` switch handler tables (`OkMeta@call` / `VK_OBJ`) and curried/Result vararg wrappers (`method2`/`method3`/`res_fn2`/`string.find`/`File.read` / `VK_LIST`).
- [ ] Classify each lost win: source PE, guarded block PE (including non-cyclic paths), region PE or physical selection. Fix missing folds in the same evaluator. No unconditional compile-on-entry, extra trigger or separate structural compiler.
- [ ] Non-QIR inputs must remain correct through normal Wordcode operations. Keep a measured local instruction-selection improvement only if it needs no symbolic graph, identity reasoning, cross-edge state or private materializer. If parity still fails, report the exact workload and block acceptance rather than silently retaining two heap semantics.

### 9.2 Remove the whole dependency chain (J1, D1)

| Surface | Required change |
|---|---|
| `vm/jit/ops.qz` | Delete virtual field/grow updates, virtual equality and closure-specific symbolic folds. Keep real layout guards, ordinary operations, checks and native selection. |
| `vm/jit/inline.qz`, `ffi.qz` | Delete virtual graph passing, sole-use and escape decisions. Calls obey the actual ABI and root concrete live arguments. |
| `vm/jit/state.qz` | Remove symbolic allocation, `vobj_reaches`, liveness/sweep/compaction, graph materialization and virtual-root traversal. Preserve ordinary register/stack liveness and GC maps. |
| `vm/jit/ctx.qz`, `emit.qz`, `rt.qz` | Remove `LOC_VOBJ`, object arrays, virtual snapshots, edge graph matching, special adapters and obsolete counters. Continue reconciling physical locations and guarded facts. |
| `vm/jit/{region,vec,qbin}.qz`, `vm/spec/jit_spec.qz` | Audit region assumptions, SIMD inputs, location numbering, serialized snapshots and relocation. Remove virtual-only cases, invalidate incompatible binaries and regenerate dependent artifacts. Do not delete unrelated vector views or runtime object kinds. |

- [ ] Inspect indirect consumers of `VVal`, `JitState`, fact packing, stub snapshots, root masks and generated layout sizes, not just symbol names. No stale serialized location tag may decode as a different kind. Check that removing an implicit materialization has not removed a required safepoint root or ABI conversion.
- [ ] Prove the result by source and generated-code inspection plus behavior. LBBV may know that a register points to a table with guarded shape S. It cannot own a mutable description of that table's symbolic fields. No JIT-only cache or helper may recreate the deleted heap.

**Backend deletion gate:** all covered input classes run without the second heap. Record before/after allocation and timing deltas, including non-cyclic and no-QIR cases. Investigate every unexpected lost elimination; meet the release criteria in §11 without relaxing semantic tests.

### 9.3 Lowering, persistence and deletion inventory

- [ ] One lowering route for fallback, residual helpers, chunks and fused results: seal/thread, validate, recompute structural marks, allocate homes, emit and verify Wordcode. For version installation continue through interpreter PE and §7. Preserve constants, argument bounds, locals, spans and debug anchors without redundant builder copies.
- [ ] Recompute `QLF_COUNTED` from final residuals, clearing stale bits. Prove a single relevant exit, consistent induction update and invariant bound/step across all paths. Confirm `LMARK_BACK` and `LMARK_COUNTED` reach the intended header. A counted mark is not proof of SIMD safety. Keep alias, bounds, overflow and target-feature checks.
- [ ] Distinguish frontend source, intermediate `H`, verified `W`, version-owned `V` and disposable scratch. Do not persist source or `H` for tracing. Audit `vm/jit/qbin.qz` and ABI, version incompatible layouts and regenerate seeds. Verified Wordcode suffices to specialize its interpreter again. Never serialize live version graphs, raw JIT pointers or scratch. Test loads with frontend and intermediate QIR absent.
- [ ] Standalone `.qasm` assembles and verifies `W`. Use exactly the same `L(W)` as for frontend-generated Wordcode. Its register-addressed QIR is the first version body. No decompiler, loader-generated replacement QIR or extra frontend linkage. After closure use the entire chain. Compare against original Wordcode including exits. Unsupported control or opaque `@micro` may decline fusion without changing execution; fallback alone does not pass the standalone cycle gate.
- [ ] Remove remaining obsolete `vm/sym`, `sreg`, symbolic threading and generated/module references. Keep the unrelated symbol table, normal loop/vector backend, SBBV, stack VM and micro-op interpreter. Keep `lib/vtrace*` as independent user libraries and comparison workloads, not compiler dependencies.
- [ ] Verify deletion of duplicate context encoders, inline bodies, lower-only chunk shim, speculative asm publication, rewind machinery, `"internal: no hook caller"` catches, duplicate budget controls and unused cache/history paths (and `preinit_top_types` in `vm/lang/cg_fn.qz` if retired once subsumed by QIR PE). Check sources, generated headers/C, build lists, CLI help and examples.
- [ ] Reconcile `README.md`, `QIR.md`, `QIR_PE.md`, `VM_GUIDE.md`, `METATRACE.md`, `PE.md`, `PE_STATE.md`, `GC.md`, `vm/prelude/BOUNDARY.md` and design notes. Mark historical proposals as such. Replace stale paths such as `vm/lang/qir_lower.qz` with `vm/qir/lower.qz`. Document one pipeline, symbolic heap, lifetime proof, guard/decline contract, CLI semantics and reproducible evidence.

### 9.4 Direct residual emission and compiled-first execution (M1, J1)

- [ ] Convert template families at their source (§4.4). For each converted family remove the C-body and interpreter override it replaces. Preserve generator dependencies, relocation checks and target-feature gates. Compare against a saved independent executable, not a second shipped semantic path.
- [ ] At verified residual emission in `vm/jit/emit.qz`, bind named operations to generated variants and patch operands. Check register classes, read-before-write overlap, width, branch targets, clobbers, stack extent, live roots and GC maps. `tile_h` / `ubuf_step` may pack compatible operations without changing the retained body. No allocator or recursive lowering during emission. A later fusion is a new top-level request and **must** run the existing allocator again.
- [ ] Compare the concrete Wordcode handler, its residual threaded operations and copy-patched execution from equivalent states. Inspect the `PUSH_R; PUSH_R; ADD_S; POP_R` example before and after handler PE. Require removal of private dead stack traffic, correct live-slot reconstruction, overflow and hook behavior. Include raw arithmetic, aliasing, side exits, calls, barriers, GC, vector/scalar parity and malformed residual rejection.
- [ ] Prove the supported JIT path executes native guest code from first block through guard miss, lazy successor, closure, refusion and re-entry. Count stack VM and threaded guest dispatches separately; require zero on this path. Compiler and runtime helper calls are not guest interpretation. Report unsupported fallbacks explicitly. Keep independent execution modes for differential testing.
- [ ] Measure handler preparation and PE separately from guest PE, variant generation, patching and execution. Record residual operation counts, spills, code bytes, cold time and steady state. Compare to the preserved backend at matched guest work. Pass §11 before claiming faster execution.

## 10. Required regression and architecture tests

Add deterministic fixtures to `tests/`, QIR self-tests and `tests/run.sh` as appropriate. Include timeouts on recursive and lock-sensitive tests. Test both successful and intentionally declined cases.

| Test | Must assert beyond exit status |
|---|---|
| Prelude/bootstrap | Candidate generated artifacts; loader accepts staged entry; ordinary CLI and self-generation work |
| H1 · semantic source | All descriptors generate both bindings; no handwritten sibling dispatch. Differential ladder (§5.4) passes with independent expected results and saved seeds. |
| H2 · threaded ABI | Enforced tail transfers, bounded host stack, valid roots on slow paths, optimized assembly and PE-specific timings (§5.5). |
| Scope/terminal | `t154` plus nested static/dynamic/C/inline transfers; verified cleanup exactly once |
| V1 · block specialization | Test proven, observed and unavailable facts, overflow, hooks, dead results with required effects, failures, edge moves and roots. Prove that the retained `V` is the handler residual used for execution and recomposition, not `H`. |
| K1 · predicates | Identical source and version tests learn the same facts. Outer test remains, dominated redundant test folds, mutation kills stale knowledge, hook equality does not imply identity. Run PE on the dump without JIT state. |
| Calls/effects | Concrete/virtual parity, branch aliases, rollback, escaped heap identity, hooks, multiple returns and failure order |
| Hooks · @ layer | Zero `g_hook_call` reentry during PE (compile-time and runtime under `g_jit_mu`); concrete QIR oracle parity across all metamethod families (`@add`, `@lt`/`@eq`/`@ne` fallback, `@not`, `@get` table+fn, `@set`, `@call`, `@iter`, `@check`, `@str`); hook-returning-non-bool (`EM`-style) tag soundness; staged `@if`/`@while`/`@for` `phase=3` return unwind; `QH_HOOK` preservation |
| P1 · allocation | Known field and nested projection eliminate allocations in residual QIR before JIT. Return two aliases → one allocation; call twice → different identities. |
| P1/P2 · heap graphs | Shared child, self-cycle, mutual cycle, closure capture of a table, unknown index, kind change, meta mutation, nil/absence, freeze and opaque mutation; compare values, identities and observed effects. |
| P2 · path sensitivity | One arm materializes, one returns, both update aliases, loop retains previous iterations, failed peel after a write. No stale slots or leaked state. |
| L2/R1 · lifetimes | Same-stack nested regions, caller destination, early exit, escaped child, recursive capture, collection during demand, unwind and teardown. No dangling references under GC audit. |
| K1/C1 · fusion heap | Red field in a virtual object, distinct green captures, argument aliases, dynamic guard failure after mutation, real object at entry. No duplicated allocations or effects on side exit. |
| J1/D1 · backend deletion | Standalone `.qasm` → verified `W` → `L(W)` → `V` without frontend QIR or separate lifter. Test opaque fallback. No Wordcode LBBV or virtual handles in adapters, FFI, snapshots or GC maps. |
| M1 · one handler definition | Trace template → QIR body → concrete, threaded and stencil outputs. Verify §9.4 parity, then pass the residual through a fresh guarded request. Reject duplicate C semantics or recursive lowering during emission. |
| P2 · real memory | A/B/C field fixture: count forwarded loads separately from eliminated stores at fixed header facts. Force alias, error and early-exit observations. Compare actual hot-loop memory traffic to native block fallthrough. |
| C2 · refusion | Traverse both paths through B, extend via D/E, revisit both after installation, verify joined memory and unchanged effects. Refuse incompatible extensions safely. Bound repeated identical requests. |
| Chunk/check | Actual folding when requested; no load-time effect leak, stale diagnostics, prior-program changes or leaked protos |
| C1 · first-peel handoff | With a weak header and stronger outgoing contract, inspect the emitted tests before PE. Actual live inputs start with updated values. No discovery lap, replay or assumption injection. |
| C1 · edge isolation | Two predecessors, differing tests and permuted homes. Exercise cache hit, collision, decline, failure and invalidation. No incompatible reuse or double moves. |
| C1 · effects | Assert `tick(1) → close → compose → H → lower → L → enter V → tick(2)`. Also test immediate exit and a changed key or shape after an interior effect. |
| C1 · region proof | Nonzero header, nested and cross-proto cycles, repeated versions, parallel updates, pending non-tail continuation and missing-transfer decline. |
| C2 · feedback | `H → B → C → H` produces H₁/W₁/V₁. Free H₁ and scratch. A new cycle through V₁ produces H₂/W₂/V₂. Execute V₂ and verify lineage from V₁. Unchanged recurrence terminates within shared caps. |
| K1/C2 · two-branch guarded fusion | Single PE pass over `if guards then NEW_LOOP else ORIGINAL_LOOP end` (`O(\|guards\| + \|NEW\| + \|ORIG\|)` single fallback): verify `¬G` negative refinement specializes `ORIGINAL_LOOP` in `else`, chained generation dispatch simplifies (`if G₂ then L₂ else (if G₁ then L₁ else L₀)`), and budget exhaustion falls back to an ordinary exit/call without quadratic blowup. |
| C2/B1 · fresh placement | Force an internal parameter shuffle and spill/reload. Show their bindings in old `V`, elimination where dead in new `H`, fresh allocation in new `W` and correct `V` execution. Force a miss where the value must survive. |
| C2 · fallthrough control | Matched LBBV baseline, separate late-fact and cross-version lifetime fixtures, semantic parity on escape and mutation, executed work and break-even evidence (§8.4). |
| Decline/install | Failure injection before publication, stable counts, no lock reentry, cache reuse, cap, GC and ordinary side exits |
| CLI | Both off forms give zero guest specialization attempts, including loaded binaries. Report backend handler work separately. |
| Wordcode | PE/no-PE differential across stack, interp, JIT, supported AOT and `.qasm` round trips; standalone QVM has no frontend linkage |
| Loops | `t156_unified_region`, `t161`, `t162`, positive/negative counted markers; scalar fallback and legal SIMD on capable hardware |
| Native guest | No VTrace import, `loadstring` or interpreted guest dispatch on the compiled path. Inspect residual, prove actual native first lap, miss, closure, refusion, entry and reuse. |

Separate attempts, commits, declines by reason, cache hits, actual candidate entry, fallback, ordinary loop optimization and SIMD success. `st.cycles` alone proves nothing. Capture ordered input `V` identities, edge bindings, guarded composition, `H`, verified `W`, output `V` and entries actually executed. Replay with constants and ordinary continuation fixtures, without version history. Opt-out must not attempt guest specialization. Keep test instrumentation off the normal hot path.

For heap fixtures, compare return values, alias/identity predicates, final reachable mutations, ordered effect logs, errors and cleanup with an unoptimized reference. Inspect **residual QIR before lowering**, then count actual runtime allocations on a controlled execution. A fast JIT must not hide a missed PE fold. Distinguish described identities, demands, distinct realizations, committed staged values and emitted allocations by kind. Check counts per path and per invocation, not only totals. Keep counters test-only where possible.

## 11. Phase 8 — release gates, all mandatory

Run in an isolated snapshot using a working generator. Rebuild stale dependencies explicitly. Record commands and logs. Historical test counts are not permission to skip failing tests.

```sh
make bootstrap && make -j"$(nproc)"
./quartz qir-test
make verify-fixpoint
make -j"$(nproc)" test
make test-gc
make test-embed
```

- [ ] Build with `-Wall -Wextra -Werror -Wno-unused-function` on relevant C units. Verify fresh headers, generated C, stencils, prelude header and binary. Require `verify-fixpoint OK`. Run the full suite including `tests/lsp/test_lsp.sh`. Compare coverage with the historical 1,795 cases and account for changes. No new exclusions.
- [ ] After a verified self-host build, refresh cold seeds with `make seed` if required. Test a clean cold build without a preinstalled Quartz in a separate copy; bootstrap it again and repeat fixpoint and startup checks. Prove no seed fallback masked a failing generator.
- [ ] Exercise GC stress/audit, small capacities, repeated failed fusion, vectorization on/off, stack/interpreter modes, AOT/hybrid behavior and supported multi-thread fallback. Run available memory and undefined-behavior checks on compiler paths. Report unsupported configurations explicitly.
- [ ] Preserve the performance gate: five interleaved paired rounds against the verified pre-yank binary on `examples/minilang_ast_jit.qz` and `examples/text_vtrace.qz`, same machine, affinity, inputs and warmup. Alternate order, verify results, report raw times and median paired candidate/baseline ratios per workload. Require each ratio ≤ 1.05. Report compilation time, steady-state time, code bytes and retained memory separately. Missing baseline means **unverified**, not passed.
- [ ] Add a separate pure `@.interpret` MiniLang AST walker benchmark with equivalent inputs and outputs. The existing MiniLang example imports `lib/vtrace_ast` and cannot prove native fusion. Require zero source-generation calls, measured fused entry execution and reuse, counted native loops and SIMD for a legal vectorizable case on AVX2 hardware. Compare against hand-written Quartz and VTrace separately using the same five-round method; require ≤ 1.05 against each matched reference on equivalent hot kernels. Report recursive cases separately. Never force non-tail recursion into a loop to meet timing.

## 12. Integration order and definition of done

| Order | Deliverable | Stop condition |
|---|---|---|
| 0 | Snapshot, recovery generator, baseline, failing fixtures | Inputs or recovery path missing |
| 1 | Terminal rules and prelude staging (§3) | Startup, self-generation or scope tests fail |
| 2 | Executable `QIR_OPS`, two bindings, handler inventory and first QIR-defined template (§4) | Duplicate semantics, unaccounted outcome or unsupported residual silently emitted |
| 3 | Generated threaded PE, explicit continuations, test oracle; delete recursive range driver (§5) | Differential, ABI, stack or PE cost gate fails |
| 4 | Shared symbolic heap, demand, joins, rollback and lifetime preservation (§6) | Aliasing, effect order, freshness, containment or GC proof fails |
| 5 | One call path, private construction, lock ownership; delete rewind (§7) | Decline mutates program, unsafe lock or stale edge remains |
| 6 | Compose register-addressed `V` bodies, guard, PE, reallocate, lower and specialize the interpreter again (§8) | Feedback from `H`, Wordcode LBBV, hidden assumptions, incorrect exit, missing standalone run (§9.3), no second generation or unbounded repetition |
| 7 | Finish template cutover, direct emission, heap deletion, persistence and docs (§9) | Duplicate semantics, heap or allocator, interpreted recording, unmeasured loss or broken round-trip |
| 8 | Differential suite, regeneration, cold build and performance evidence (§§10–11) | Any gate red, skipped or unmeasured |

Rerun prior gates at each step. If a defect appears, reduce it to a permanent test and fix the shared rule. Do not add a workload-specific exception, second evaluator, special-purpose bailout backend or code-reclamation scheme to make a benchmark pass.

**Done means:** one QIR PE, applied twice per generation. The scheduler composes the register-addressed output of interpreter PE. Guarded PE simplifies that computation, the existing registerizer assigns homes anew, and interpreter PE over the new Wordcode yields the next executable and recomposable body. Every invariant in §1.2 has passing evidence. A failed optimization is observationally harmless. A successful one is demonstrated by the program that actually ran.

## 13. Verified Phase 8 implementation notes and gate results

- **Final configuration (`qir-pe-remediation`):**
  - `INLINE_BUDGET = 0` in `vm/jit/ctx.qz` (speculative LBBV inlining disabled; call/loop specialization flows through QIR PE and native cycle fusion).
  - Exact reverse fixed-point backward liveness cache (`QPePqLive`) over `ProtoQir` (`PQIR_THREADED`) in `vm/qir/pe.qz`, with pointer-reuse invalidation in `pe_lower_builder_to_proto` before `qir_free_proto`; live-only loop-carried slots in `pe_start_residual_loop` and `K_LOOP_BODY`.
  - Left-deep `QH_STACK` 2-op operand-stack tree chaining in `vm/qir/lower.qz` (`ql_try_promote_stack`).
  - Preserved residual C `@call` table targets in `pe_call_sv_k` (`vm/qir/pe.qz`) when not compile-time foldable, keeping JIT `F2I`/`I2F`/`GROW_NEW`/`try_emit_meta_ctor` fast paths intact.
  - Fused-proto (`pe_gen > 0`) guard fallbacks route `TAILCALL_STATIC` to `ve.code` (never back to `ve.cycle_code`) via `g_jit.cur_proto` / `StubInfo.aux2`; LBBV cycle/loop fusion gated on `jit_tier == 0` (`--interp` safe).
  - Added `tests/t168_native_pe_cycle.qz` covering 5 zero-`@.interpret` native QIR PE cycle cases.
  - Added `--uops-qz` registerized Quartz micro-op pretty-printer (`vm/spec/cli_spec.qz`, `vm/jit/{emit,ops}.qz`), short-circuit compare-and-branch fusion (`pop.r R; push.r R; jf/jt`), lazy `push.l` before `getf`, power-of-2 `XDIV_FFK → XMUL_FFK` strength reduction, sealed-type `QCTX_SHAPE` guarding & method folding (`Q_IS(x, mt)` + live discovery), `proto_is_any_loop_hdr` cycle fusion, budget-only runtime cycle inlining (`g_pe.priv_fid >= 0 and pe_call_nwant <= 1`), and operator-hook-aware `compute_shape_pure()`.
- **Verified gates:**
  - `make -j8 bootstrap && make -j8 && make verify-fixpoint`: `verify-fixpoint OK`, zero C warnings (`-Wall -Wextra -Werror -Wno-unused-function`).
  - `./quartz qir-test`: `qir selftest: all checks passed`.
  - `make test-qir-oracle` and `GC_STRESS=1 ./build/test_qir_oracle`: all passed.
  - `make -j8 test`: `1857 passed, 0 failed`.
  - `make test-gc` (`GC_STRESS=1 ./tests/run.sh`): `2991 passed, 0 failed`.
  - `bash tests/lsp/test_lsp.sh`: all checks passed.
  - `make test-embed`: all checks passed.
  - Cold-start seed verification (`make seed`, isolated copy in `/tmp/quartz_cold_test` without `build/` or prebuilt binaries): `make -j8 && make -j8 bootstrap && make -j8 && make verify-fixpoint && ./quartz qir-test` → `verify-fixpoint OK`, `qir selftest: all checks passed`.
- **AWFY vs LuaJIT & Node (`luajit bench/awfy/run.lua`, `INLINE_BUDGET = 0`):**
  - Scale 1 (3 runs): geomean `int/ljo 1.52×`, `jit/lj 1.17×`, `aot/lj 1.25×`, `jit/nd 4.70×`, `aot/nd 5.03×`.
  - Scale 10 (3 runs): geomean `jit/lj 1.60×`, `aot/lj 1.64×`, `jit/nd 1.47×`, `aot/nd 1.50×` (`havlak` `4.48×`/`4.51×` LuaJIT, `cd` `3.22×`/`3.29×` LuaJIT, `richards` `2.40×`/`2.47×` LuaJIT).
- **`bench/csv2json.qz` (300k rows, ~17 MB, best of 5):** `163.8–168.5 ms` (`97.7–100.6 MB/s`) vs Node `941.6 ms` (`17.5 MB/s`) and LuaJIT `1034.1 ms` (`15.9 MB/s`).
