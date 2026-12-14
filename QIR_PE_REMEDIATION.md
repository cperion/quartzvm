# QIR PE — hard-yank remediation plan

**Status: target, not a completion report.** [QIR_PE.md](QIR_PE.md) states the architecture. This document defines its implementation and acceptance gates. Replace each competing path when its replacement lands. No second compiler behind a migration flag. The historical `vm/sym` and `sreg` engines stay deleted.

## 1. Target and scope

> **Execution is peeling. Version closure is tracing. Partial evaluation is residualization. The residual is executable again.**

```text
frontend    : syntax → QIR
versioning  : executing Wordcode → native tiles + semantic QIR fragments
composition : closed version path → ordinary QIR with tests, alternatives and loop
evaluation  : QIR → residual QIR
lowering    : residual QIR → Wordcode → ordinary execution and versioning again
```

Composition is the last step of the LBBV producer, not an optimization pass. The frontend and LBBV supply the same verified representation. Only PE derives consequences across the region. The evaluator gets no version stack, observed branch outcomes, JIT register file or privileged fact map. Its resource limits, effect permissions and diagnostic sink are not specialization assumptions.

```text
     Quartz source                     Executing Wordcode
           │                                    │
     vm/lang/qir_gen                      LBBV versions ───→ native tiles
           │                                    │
           │                           semantic fragments
           │                                    │
           │                          version loop closes
           │                                    │
           │                           tests + body + exits
           └──────────────────┬─────────────────┘
                              ▼
                     verified ordinary QIR
                              │
                 ┌────────────▼────────────┐
                 │     one interpreter     │
                 │   slots → values        │
                 │   identities → contents │
                 │   branches → local facts│
                 └────────────┬────────────┘
                              ▼
                         residual QIR
                              │
                 mark loops · allocate · lower
                              ▼
  .qasm ──→ assemble ──→ Wordcode ──→ stack VM
                              │
                              └────→ LBBV again ↺
```

### 1.1 What crosses the boundaries

- **Computation** is explicit in QIR: values, tests, branches, operations, calls, loops, exits and cleanup. An assumption is visible as a test with an alternative. An ordinary source branch and a version-produced branch refine values identically (§4.2).
- **Execution state** stays with QVM: actual arguments, live homes, continuation, outstanding scopes and roots. Adapters move values, not semantic assumptions. Check the post-peel transfer contract in §8.
- **Compiler knowledge** lives in the current evaluation: logical slots, symbolic identities, heap descriptions and path-local facts. Virtualization is partial evaluation of memory (§6), not a parallel pass or a second JIT heap.
- **Lifetime** is independent of knowledge. The frontend proves lexical destinations where available; the version producer preserves verified execution lifetimes. PE must preserve those guarantees or decline. GC sees only concrete references.

Observable equivalence includes result count, identity and sharing, mutation order, hooks, exceptions, cleanup, termination and fallback. Compare both outcomes of every retained test. Invalid generated IR is a compiler bug, not an ordinary decline.

### 1.2 Invariant ledger

| ID / accountable layer | Guarantee | Check at the boundary |
|---|---|---|
| S1 · `vm/spec/`, `vm/gen/semantics.qz` | Operand order, representations, primitive outcomes, hooks and errors have one definition. | Compare with independent Wordcode execution; regenerate, never edit generated C. |
| H1 · handler generator | One QIR semantic body per operation, concrete test and partial production bindings. | Reject missing/duplicate bindings; differential ladder (§5.4). |
| H2 · handler ABI | Tail transfers, bounded continuations, valid roots across helpers and unwind. | Inspect assembly and stress deep transfers. |
| L1 · `vm/lang/` | Desugaring preserves evaluation order, captures, hooks, result conventions and spans. | Verify source QIR before PE. |
| L2 · scope analysis and both producers | Every scoped allocation has a valid owner, destination and containment proof. | Preserve across transformation or decline (§6.6). |
| V1 · `vm/jit/` semantic emission | Each version describes the executed computation, including dependencies of removed tiles. | Compare fragment behavior to the original version before testing PE. |
| Q1 · QIR builder/verifier | Both producers use logical operands, valid constants, scopes and successors. Input is immutable during a request. | Verify composed input and residual; reject leaked physical locations. |
| P1 · symbolic memory | Aliases share identity; realization preserves freshness and sharing. | Demand and graph tests (§6). |
| P2 · control/effects | Facts hold at each use, effects occur exactly once, rollback restores state. | Test joins, writes, exceptional exits and decline. |
| P3 · calls | One continuation convention for real and described closures. | Preserve arity, result count and non-tail work. |
| K1 · predicates | A test establishes only its proven implication on the corresponding edge. | Check dominance, operand generations, invalidation and joins. |
| C1 · LBBV closure | The connected version path determines the region and its closing edge supplies post-peel inputs. | No replay, no additional recording lap, no unproved path selection. |
| C2 · re-entry | Each installed residual runs as ordinary Wordcode; subsequent versions produce fresh fragments. | Two generations and a bounded unchanged recurrence. |
| B1 · `vm/qir/lower.qz`, `vm/bc/` | Homes, parallel transfers, scope exits and marks implement QIR. | Verify Wordcode independently and compare tiers. |
| J1 · backend | Physical layouts, adapters and tiles implement Wordcode without another symbolic heap. | Check register reconciliation, scalar fallback and roots. |
| J2 · installer | Only verified, rooted candidates become visible. | One lock owner, bounded cache and failure injection (§7). |
| R1 · runtime | No compiler handle reaches a `Val`, external call, actor message or safepoint root. | GC stress, scope audit, unwind and FFI tests. |
| D1 · load and persistence | Execution and version emission need neither frontend linkage nor source QIR. | Cold build, standalone `.qasm`, binary round trip. |
| O1 · checker/LSP | Observations preserve spans and dependencies without committing effects. | Recovery and incremental checks against fresh analysis. |

### 1.3 One walk, different requests

Source programs and chunks may stage only explicitly permitted work. Repeatable helpers preserve fresh allocations. Check/LSP collect diagnostics without publishing. Runtime region requests supply an ordinary QIR program and forbid execution of pending guest effects. No-PE lowers source directly and runs ordinary Wordcode without constructing specialization candidates. A source decline lowers the original; a runtime decline takes the original edge.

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

**What exists:** `vm/spec/qir_spec.qz` enumerates 37 operations and operand metadata. `vm/qir/qir.qz` verifies and threads structural successors. `vm/gen/semantics.qz` already generates primitive folds, dynamic helpers, typed tiles and stack handlers (`sv_emit_handler`, `NEXT`, `BAIL`, `TARGET`), guards its CLI entry point and exports `SEM = [ PRIMS, T, BC ]`. `vm/qir/pe.qz:pe_walk_range` is still a handwritten recursive switch. A descriptor saying `eff = read` is not an executable definition of a read.

**What changes:** apply the existing staging technique to QIR. Quartz runs the handler definition twice **while generating C**. The resulting programs differ in value representation and treatment of unresolved work; neither calls a runtime interface to discover which interpreter it is. This is the same stencil *shape*, not a requirement to copy and patch PE machine code at runtime.

```text
QIR_OPS: slots, encoding, targets ─────┐
                                      ├─ one Quartz body per operation family
primitive rules / runtime contracts ──┘                 │
                              ┌────────────────────────┴────────────────────┐
                     bind concrete                                bind partial
                    Val + real memory                   symbolic values + heap + output
                              ↓                                             ↓
                generated test handlers                        generated PE handlers
                              └──── same verified QirNode[] input ─────────┘
                                                                            ↓
                                                       ordinary residual QirNode[]
                                                                            ↓
                                                      existing lower → Wordcode → QVM
```

- [ ] Keep `QIR_OPS` as the sole encoding inventory. Give each descriptor an unambiguous semantic family and operand binding; use an exhaustive generation-time mapping if required to avoid an import cycle. Generate decoders, dispatch entries and coverage from it. Reject duplicate IDs, missing families, invalid operand kinds, missing bindings or unhandled variants. Do not hardcode a second opcode count.
- [ ] Put the executable bodies in one importable Quartz source (proposed `vm/qir/handlers.qz`), composed by `vm/qir/unit.qz`. Keep `vm/gen/semantics.qz` as the existing primitive/tile generator. Reuse its generated helpers; extract `PRIMS` into a lightweight side-effect-free `vm/spec/prim_spec.qz` (alongside `vm/spec/op_spec.qz`) so `vm/qir/handlers.qz` and `vm/gen/semantics.qz` share the exact primitive rules without evaluating 2,470 lines of stencil templates on every `src/gen/qir.c` regeneration. Do not import a generator CLI for its side effects or copy `PRIMS`.
- [ ] The body owns operand order, meaning, possible outcomes, result binding and semantic successor. Bindings supply representation, proof, demand, effects and scheduling. A binding cannot implement a second `switch(qir_op)` under another name. Extend a shared rule first when behavior changes. For an operation without a safe partial rule, preserve it as ordinary residual QIR with conservative facts and correct effects. Never default an unknown opcode to a no-op.
- [ ] QIR and Wordcode are distinct. The concrete oracle and PE consume the same QIR. Generate the LBBV producer's logical operation bindings at the semantic micro-op selection sites (§8.1). Use the same primitive rules and operand conventions; never reverse-engineer register moves or parse emitted stencil text. Generating new QIR during execution is not recovering the frontend's original program.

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

Illustrative **Quartz generator** shape, not a new runtime object protocol. `h` is known at generation time. `h.write`, `h.prim2` and `h.next` expand into straight-line C or explicit continuations. Resolve primitive/operand variants at generation or dispatch, not through a vtable.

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

The current `case Q_IF` in `vm/qir/pe.qz` already selects known truth values and visits both arms of an unknown condition. The missing general rule is to carry what the condition proves into each arm. **Folding uses a fact. Refinement learns a fact.** Implement this once for source and version-generated code.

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

**Phase 2 gate:** generate a coverage report from the actual descriptors, check the two binding surfaces against it, and trace `MOV`, immediate arithmetic, field lookup, dynamic branching and a tail transfer from each shared body to both emitted forms. A generated wrapper that calls the old opcode switch fails this gate.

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

- [ ] Preserve the corrected phase-1 switch binary for an isolated dispatch comparison, separate from the pre-yank application baseline. Measure the same verified QIR, semantic work, fuel and outputs. Cover mostly known arithmetic, mostly residual code, branch-heavy input, memory/closures, calls, checking, prelude generation and runtime fusion. Include preparation time, total PE time, nodes visited/emitted, allocations, code size and peak scratch. Report cycles/node and branch/cache counters where available.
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

Consult [GC.md](GC.md), `vm/lang/scope_alloc.qz`, `vm/qir/{pe,lower}.qz`, `vm/bc/verify.qz` and `vm/rt/gc.qz`. The frontend's destination and temporary stacks are distinct: a callee may construct a result in its caller's destination. Its own temporary scope must not free that result.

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
- [ ] One publication boundary: validate QIR → mark and lower privately → verify Wordcode → prepare execution entry → publish program/cache and redirect eligible sites. Refactor early-publishing assembler helpers; freeing only `QBuilder` is not rollback.
- [ ] On decline, budget exhaustion, unsupported effects, diagnostic unwind, validation error or installation failure, release scratch and restore roots and entry state. No new registered proto, constant, global mutation, stale pointer, cache entry, unreachable stub or consumed version slot. Diagnostic counters and fallback patching are allowed.
- [ ] Use the §6.4 checkpoint for each attempt, including pending specs and cycle flags. Charge attempted work even after rollback. Remove dead state such as `fuse_abort` if no producer remains.
- [ ] Root temporary objects, residual constants, cached facts and published protos across allocations. Audit unwind and teardown. Nested compilation must not clear an active request: use invocation state or decline unsupported reentry before mutation.

### 7.3 One lock owner; no code rewind (J2)

- [ ] `resolve_revisit` already holds `g_jit_mu`. Return a candidate to the JIT. Remove `jit_attach_proto` from PE. Use one installation body with a caller-held-lock contract and a locking wrapper for external callers. No recursive mutex. Document lock order with assembler, proto and GC operations; avoid user callbacks and inverted locks during resolution.
- [ ] Keep lazy/single-thread restrictions until concurrency is proven. Prepare representation adapters before publication. Patch only sites whose facts imply the key. Failed guards must reach a valid ordinary version with the correct live state. Never redirect unrelated callers of the same proto.
- [ ] Delete fusion-only `code_mark`, `call_mark`, `ext_refs`, `non_tail_calls`, their maintenance in `emit`, `inline`, `rt`, and the rewind/invalidation section of `resolve_revisit`. Remove unused ABI fields and generators. Retain unrelated arena/debug facilities. Old code and return addresses remain valid for the arena lifetime.
- [ ] Look up existing variants before checking capacity. At capacity, decline new variants before allocating or emitting. Measure retained discovery code and adapters. A full cache must not compile uncached variants forever.

**Gate:** inject failures before each commit stage and repeat them. Program counts, cache contents, active code and roots remain valid. Test lock ownership and successful installation with a synthetic candidate now; repeat with real fusion in §8. Two contexts get distinct identities and subsequent requests reuse them. Existing non-tail returns and external edges survive installation.

## 8. Phase 6 — from versioned micro-ops to ordinary QIR

**LBBV is the peel. The version loop is the trace.** Native execution does the guest work and discovers what to test. The semantic output of the same versioning decisions is the program to optimize. LBBV constructs that program; PE evaluates it. No separate recording iteration, reverse map to frontend QIR or special trace compiler.

### 8.1 Mechanical translation at micro-op selection (V1, K1)

- [ ] Reuse the lazy version lifecycle in `vm/jit/{ctx,emit,ops,inline,state,rt}.qz`. When selecting a semantic micro-op, emit its QIR meaning using logical operand bindings alongside the native tile. Attach a bounded fragment to the version. A fragment consists of ordinary QIR plus input/output bindings and successors, not another executable language. Reuse `QBuilder`. Do not charge a recorder on every hot execution.
- [ ] Bind logical operands before destructive register allocation, fusion or elision loses information. `rec_push_op` currently records physical operands and links; `rec_commit_slice` is conditional. Reuse useful edge plumbing, not the assumption that `RecOp[]` contains every semantic action. No symbolic walk over `RecOp[]`. Keep backend records only where a measured backend consumer requires them.
- [ ] In `vm/gen/semantics.qz` and `vm/spec/{bc_spec,jit_spec,qir_spec}.qz`, give each reachable micro-op family an explicit mapping: value operation, predicate/edge, logical binding, representation-only, or unsupported. Generate coverage checks. Emit semantic operations once, not once per tile and again at the Wordcode level. No optimizing switch at translation time.

| Selected operation | Mechanical QIR output | Required condition |
|---|---|---|
| Immediate, logical copy, constant | Literal/constant or bind the existing logical value | Preserve the defining input. A speculative constant needs its justifying branch. |
| Arithmetic, comparison, field/index read or write | Matching primitive or memory operation on logical operands | Preserve exact overflow, hook, bounds and error behavior. A raw field access is not an arbitrary hook-dispatching lookup. |
| `GUARD_INT`, `GUARD_SHAPE`, target check | Appropriate predicate followed by `Q_IF` with both successors | Reuse existing checks. Never replace a raw test by a superficially similar language operation. |
| Fused load/test/unbox | Logical read and test once; bind the success value | Preserve failure position, prerequisite tag checks and alternate values. |
| Spill, reload, shuffle, box/unbox | Update the binding; no guest operation for a pure home change | A conversion that checks, traps or changes observable bits is not a pure home change. |
| Calls, captures, returns | Ordinary call and results, or the traversed body with its continuation | Never both. Include entry assumptions behind inlining. Preserve pending work, result count and cleanup. |
| Eliminated operation | Alias or constant justified by a dominating test; otherwise retain the semantic operation | No vanished effect, test dependency or live definition simply because no machine tile was emitted. |
| Unrepresentable operation, opaque `@micro` or incomplete fragment | Keep ordinary execution, decline region | Never invent missing semantics or skip a middle segment. |

Mechanical means translating meaning, not requiring a one-to-one count. Physical tile operands alone need not identify the logical value or the fallback. Preserve the information at selection. A translation may be conservative; it must not discard the checks that made a selected fast tile sound.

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
     PE → lower → install                 │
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
selected fragments:      H₀ → B₃ → C₁ → H₀
guest state:             σ₀              σ₁
```

- [ ] Track the bounded active chain of connected version edges, not compilation order or proto membership. At the first compatible return to a version, select the nearest closed suffix. Preserve order and repeated occurrences. Exclude P and untraversed alternatives from the hot path, not from program semantics. Recover already-linked edges only when unambiguous. Decline incomplete or stale ancestry.
- [ ] Support local nonzero-PC loops, cross-proto dispatch, nested reductions and cycles in newly versioned output. No `pc == 0`, `Proto.qir`, intrinsic-presence or `PQIR_FUSED` requirement. A return with a different outstanding continuation is not automatically a loop. Keep the live outer prefix when an inner cycle reduces.
- [ ] Before the closing jump distinguish three things: the next header's logical operands, the facts worth testing about them, and the actual live state that will enter either successor. The first two build the QIR program. Only the third supplies runtime values. Never bake red scalar samples into constants.
- [ ] `emit_edge_to_ve` can reconcile into a weaker layout. Preserve outgoing semantic evidence before losing it; describe the actual runtime homes at the stub after any already-executed moves. `emit_revisit_stub` can share `ve.cyc_si`; never overwrite a predecessor's distinct edge contract. `resolve_revisit` must not use `v0.snap` as the sole evidence or assume it describes pre-move registers.

#### Closing-edge algorithm

```text
on_close(edge, suspended_state):
    path = connected_closed_suffix(edge)
    if disabled or incomplete(path): take_original_edge()
    inputs, exits = logical_boundary(path, edge)
    if not representable(inputs, exits): take_original_edge()
    program = compose_QIR(path.fragments, inputs, exits, edge.tests)
    validate(program)
    if compatible_cache_hit(program, edge): enter_checked_candidate(suspended_state)
    if exhausted or unchanged: take_original_edge()
    residual = PE(program)                 # no path, facts or cycle mode argument
    if declined or no_progress: take_original_edge()
    candidate = verify_lower_install(residual)
    if not installed: take_original_edge()
    enter_checked_candidate(suspended_state)
```

Each transfer is terminal. Do not mutate suspended guest state to build the candidate. Charge composition as well as PE against the budget; a cheap lookup may precede composition if it proves the same program and boundary contract. Every reused entry still enforces the required tests. Never execute a second lap to collect evidence.

### 8.3 Composition owns control; PE owns inference

- [ ] Rename fragment-local logical values into one builder. Bind live-ins, constants, captures, result state, aliases and scopes; connect outgoing values to the next fragment's inputs simultaneously. Keep only the correspondence needed for current execution boundaries, not a Wordcode-to-original-QIR map. Verify both sides of each transfer.
- [ ] Express facts required by the version as ordinary test/branch pairs. Reuse an existing dominating test instead of duplicating a guard prefix. If an incoming fact justified removed work and is not otherwise established, include its exact test before dependent operations. Keep interior decisions at their valid points. An entry test cannot justify a mutable dependency after a write.
- [ ] Form `Q_LOOP` and an explicit `Q_CONT` with simultaneous updates for the closing edge. Place tests inside the loop when they must be rechecked. An external prefix suffices only for invariant facts; otherwise leave a test at recurrence or exit. Reuse parallel moves or temporary slots for swaps, rotations and shared references. A call may disappear into the loop only if its outstanding continuation and cleanup are preserved.
- [ ] Both arms must have executable semantics. Prefer ordinary structured alternatives, `Q_BREAK`, `Q_RET` or tail calls to representable continuations. At an entry failure, take the original unpatched continuation without re-entering the same failed candidate. An interior failure resumes at the corresponding remaining work with reconstructed aliases, not the start of an effectful prefix. No arbitrary jump to a native address in QIR.
- [ ] Prove the existing call/return ABI can carry live values, captures, results, open scope owners, stack extent and cleanup. A nonzero-PC region may include its remaining continuation if expressible. If no exact exit is available, decline; do not invent an OSR engine or silently assume a whole function can restart. Verify the composed input **before** PE.
- [ ] PE runs only ordinary handlers. `Q_IF` performs §4.2 refinement, memory follows §6, calls follow §7.1, and loop joins preserve only justified invariants. No `fuse_mode`, version ancestry, proto-on-cycle queries or implicit feedback channel inside PE. Region-specific decisions end at the producer boundary.

#### Worked example: the first check stays, the second disappears

Suppose an interpreter's first traversal changes `(pc=3, acc=10, ticks=0)` to `(3,13,1)`. `pc` is an exact integer dispatch key; `acc` and `ticks` are red. For clarity `next_pc` and the loop exit are shown symbolically. The failure continuation implements ordinary execution at this boundary.

```text
LBBV-produced QIR                        after ordinary PE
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

The second comparison represents a dispatch decision already present in the region. The emitter does not fold it. The first true edge proves `pc=3` and PE derives the fold. A changed `pc` on the next lap must take the alternative. If another ordinary lap runs, the accumulator reaches 16 and the counter reaches 2. Compilation never calls `tick`. A different invocation may reuse the code with a different accumulator. Test the actual IR and effect log, not this schematic spelling.

### 8.4 Publish, re-version and stop (C2)

```text
 W₀   P → H₀ → B₃ → C₁ → H₀       first closed version path
             └─────┬─────┘
                   ▼
           compose → PE → lower
                   │
 W₁                └──→ D₂ → E₀ → D₂       newly exposed cycle
                         └────┬────┘
                              ▼
                      compose → PE → lower
                              │
 W₂                           └──→ ordinary LBBV execution
                                   unchanged cycle → reuse or decline
```

Each row is actual execution. The vertical arrows are compilation. `W₁` produces its own fragments; the second request does not need the frontend's QIR or the previous compiler's scratch state.

1. Validate residual QIR, recompute marks, allocate homes, lower, verify Wordcode and publish under §7. Actual inputs enter at `σ₁` on either result. Never replay `σ₀` or apply both adapters.
2. Cache on the producer side using a stable region/edge identity, normalized test operands, dependency validity and continuation contract. Compare full identities on hash hits. No raw red payload, scratch handle or hidden PE assumption. Invalidate stale dependencies; bound fragments, unsuccessful attempts and installed variants across the lineage.
3. The next LBBV execution of the residual emits **fresh** semantic fragments. Neither the old graph nor the residual's QIR arrays are required. Newly exposed inner or outer cycles repeat the same process. Prevent equivalent reinstallation independent of fresh names, slots and generation IDs. Exhaustion retains the best working ordinary version.
4. Remove runtime dependence on frontend `ProtoQir`, `QPeCtx` injection, `pe_callee_on_cycle`, `pe_callee_matches_header`, `qir_fuse_cycle` as a special evaluator, fusion-only state and exclusion bits. Replace the resolver's request with composition plus the ordinary evaluator. Keep backend `loop_try_vec_plain` separate; SIMD is not evidence of region PE.

**Gate:** show a standalone `.qasm` cycle with no frontend QIR, an exact pre/post fold, a failed test after an effect, a nonzero header, an unsupported-edge decline and a second closure on the newly versioned residual. Run with source QIR discarded. Compare against original execution. Demonstrate bounded repetition of an unchanged cycle.

#### Why recompile a fallthrough path?

LBBV propagates facts forward and may already eliminate every dispatch between versions. The target is fewer operations **within** that path. The outgoing state can justify tests at the next header, and the complete region lets PE defer representation decisions across version boundaries. Re-lowering then assigns homes to the surviving computation. No observation about a later block retroactively licenses deleting an earlier effect.

```text
                 same native fallthrough in both cases
baseline    A: allocate/store ── B: load/add/store ── C: load/use
region PE   A: describe #1    ── B: update #1.x   ── C: use #1.x
native                         add ──────────────────── use
```

The middle row is compiler activity, not executed guest code. The bottom row is a target for a non-escaping, hook-free temporary, not a guarantee about every trace. The version producer must preserve the allocation, field operations and logical identity across A/B/C in the **input** QIR. PE, not the emitter, should establish that the object is never demanded. A real object carried into the region is not a fresh allocation.

- [ ] **Isolate timing of knowledge.** Build a path where C establishes a useful fact absent from the original A contract. Show its test in composed QIR, a derived fold in A on the next traversal and a correct failure path when the fact changes. Do not count ordinary A → B forward propagation as a regional win.
- [ ] **Isolate scope of evaluation.** Hold the header facts fixed. Use the A/B/C temporary in [QIR_PE.md](QIR_PE.md#why-this-can-beat-perfect-lbbv-fallthrough). Verify one logical identity spans the fragments, no residual allocation on the non-escaping path and exact identity on an exposing exit. Add an opaque-mutation variant that must not fold the subsequent read. If the baseline already eliminates the allocation, report parity and choose another measured source of work for the speed claim.
- [ ] **Compare like with like.** Use identical source PE, Wordcode, inputs, ordinary LBBV facts, inline policy, layout options and local loop/SIMD settings. In matched test builds suppress only the region request at closure for the control. Do not use `--no-pe`, `--no-facts` or a switch that also disables backend loop work. Check disassembly or executed edges to establish the baseline already falls through.
- [ ] **Prove the cause.** Compare generated fragments, composed QIR, residual QIR and executed native paths. Report allocations, field loads/stores, guards, calls, spills and branches per guest iteration where measurable. Separate reductions made by LBBV, PE and final lowering. Do not infer native savings from QIR node counts or claim dead-store removal, loop hoisting or SIMD without evidence.
- [ ] **Include the cost.** Use §11's paired runs. Report cold time, first closure, composition/PE/lowering, re-versioning, code bytes, steady-state time and end-to-end time. Include fragment production overhead, even for paths that never close. For positive per-lap savings estimate break-even as incremental setup time divided by time saved per lap; otherwise report no measured break-even. Require correct effects and a measured steady-state improvement on a controlled fixture before claiming faster-than-fallthrough execution.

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

- [ ] Normalize CLI options once in `vm/main/quartz.qz` and `vm/spec/cli_spec.qz` for source, `.qbin`, AOT, check, runtime chunks and embedding. `--no-pe` and `--pe-budget=0` disable both source PE and all generations of region PE. Define conflicting-option precedence and reject malformed/out-of-range values. Document `-1`, zero and positive budgets. No unchecked multiplication.
- [ ] One allowance per specialization request. Charge nodes visited/emitted, calls and unroll attempts consistently, including failed speculation. Derived caps must be monotone and saturating. Separate representation/safety bounds from profitability; unlimited effort never disables safety checks. Replace scattered `450`, `16`, `4`, `180`, `64`, `250`, `32` gates with justified named safety constraints or the shared policy. Do not simply move magic numbers to a struct.
- [ ] Retire the independent structural Fibonacci inline policy for QIR specialization. Keep only demonstrably backend-local leaf/calling-convention work or non-QIR fallback. Remove obsolete CLI flags and update tests/docs together. Keep independent backend controls such as vectorization, ordinary version capacity and diagnostics. PE off must not disable local Wordcode loop optimization.
- [ ] Separate checker work limits from optimization effort. Document when `check` enables symbolic diagnostics and how explicit opt-out works. Zero must not silently become `8192` or `-1` for runtime fusion.

**Gate:** compare effective settings and attempts at zero, default, small, large and unlimited budgets. Show equal opt-out behavior, bounded termination under adversarial recursion, real chunk folding and no dangling speculative state.

## 9. Phase 7 — retire the second symbolic heap

The present JIT has its own `LOC_VOBJ`, `VObj`, `VK_CLO`, `VK_LIST`, `VK_OBJ`, field operations, equality, call forwarding, graph traversal and materialization. That is more than a physical register choice. The target has **one owner of structural object knowledge: QIR PE**. Do not rename the JIT graph and call it a backend optimization.

### 9.1 Measure before deleting, without shipping two paths

- [ ] Before changing the JIT, capture a baseline for allocations avoided, surviving allocations by kind, code size, GC bytes, cold compilation and hot execution. Compare matched builds with existing JIT virtualization present and removed in an isolated measurement branch. No permanent comparison flag. Separate source PE, non-cyclic dynamic code, fused cycles, no-PE, `.qasm`, `@micro` and `.qbin` workloads, explicitly including `vm/prelude/prelude.qz`'s `Result` switch handler tables (`OkMeta@call` / `VK_OBJ`) and curried/Result vararg wrappers (`method2`/`method3`/`res_fn2`/`string.find`/`File.read` / `VK_LIST`).
- [ ] Classify each lost win: known at source PE, exposed by a traversed version cycle or genuinely backend-local. Fix missing source folds in the shared walk. Non-cyclic runtime observations do not independently launch a second structural compiler. Do not add a separate entry-specialization trigger, mid-function guessing or unconditional compile-on-entry to hide a regression.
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

- [ ] One finalization route for fallback, residual helpers, chunks and fused results: seal/thread, validate, recompute structural marks, allocate homes, lower, verify, then publish. Avoid replaying an entire node array only to overwrite it with `memcpy`. Preserve constants, argument-pool bounds, locals, source spans and debug anchors.
- [ ] Recompute `QLF_COUNTED` from final residuals, clearing stale bits. Prove a single relevant exit, consistent induction update and invariant bound/step across all paths. Confirm `LMARK_BACK` and `LMARK_COUNTED` reach the intended header. A counted mark is not proof of SIMD safety. Keep alias, bounds, overflow and target-feature checks.
- [ ] Frontend QIR may live through source specialization, checking, chunk compilation and diagnostics. Do not require `Proto.qir` for runtime versioning or persist frontend arrays solely for fusion. Remove unused ownership and wire fields; document any remaining consumer. Audit `vm/jit/qbin.qz` and ABI, bump the format if incompatible and regenerate seeds. Never serialize fragment caches, scratch, raw JIT pointers or live history. Test loads without source QIR, incompatible layouts, `.qasm`, `@micro` and C builtins.
- [ ] Remove remaining obsolete `vm/sym`, `sreg`, symbolic threading and generated/module references. Keep the unrelated symbol table, normal loop/vector backend, SBBV, stack VM and micro-op interpreter. Keep `lib/vtrace*` as independent user libraries and comparison workloads, not compiler dependencies.
- [ ] Verify deletion of duplicate context encoders, inline bodies, lower-only chunk shim, speculative asm publication, rewind machinery, `"internal: no hook caller"` catches, duplicate budget controls and unused cache/history paths (and `preinit_top_types` in `vm/lang/cg_fn.qz` if retired once subsumed by QIR PE). Check sources, generated headers/C, build lists, CLI help and examples.
- [ ] Reconcile `README.md`, `QIR.md`, `QIR_PE.md`, `VM_GUIDE.md`, `METATRACE.md`, `PE.md`, `PE_STATE.md`, `GC.md`, `vm/prelude/BOUNDARY.md` and design notes. Mark historical proposals as such. Replace stale paths such as `vm/lang/qir_lower.qz` with `vm/qir/lower.qz`. Document one pipeline, symbolic heap, lifetime proof, guard/decline contract, CLI semantics and reproducible evidence.

## 10. Required regression and architecture tests

Add deterministic fixtures to `tests/`, QIR self-tests and `tests/run.sh` as appropriate. Include timeouts on recursive and lock-sensitive tests. Test both successful and intentionally declined cases.

| Test | Must assert beyond exit status |
|---|---|
| Prelude/bootstrap | Candidate generated artifacts; loader accepts staged entry; ordinary CLI and self-generation work |
| H1 · semantic source | All descriptors generate both bindings; no handwritten sibling dispatch. Differential ladder (§5.4) passes with independent expected results and saved seeds. |
| H2 · threaded ABI | Enforced tail transfers, bounded host stack, valid roots on slow paths, optimized assembly and PE-specific timings (§5.5). |
| Scope/terminal | `t154` plus nested static/dynamic/C/inline transfers; verified cleanup exactly once |
| V1 · translation | Cover every selected micro-op family or explicit decline. Compare pre-PE version QIR with ordinary execution, including tile elision, fused checks, aliasing and alternate targets. |
| K1 · predicates | Identical source and version tests learn the same facts. Outer test remains, dominated redundant test folds, mutation kills stale knowledge, hook equality does not imply identity. Run PE on the dump without JIT state. |
| Calls/effects | Concrete/virtual parity, branch aliases, rollback, escaped heap identity, hooks, multiple returns and failure order |
| Hooks · @ layer | Zero `g_hook_call` reentry during PE (compile-time and runtime under `g_jit_mu`); concrete QIR oracle parity across all metamethod families (`@add`, `@lt`/`@eq`/`@ne` fallback, `@not`, `@get` table+fn, `@set`, `@call`, `@iter`, `@check`, `@str`); hook-returning-non-bool (`EM`-style) tag soundness; staged `@if`/`@while`/`@for` `phase=3` return unwind; `QH_HOOK` preservation |
| P1 · allocation | Known field and nested projection eliminate allocations in residual QIR before JIT. Return two aliases → one allocation; call twice → different identities. |
| P1/P2 · heap graphs | Shared child, self-cycle, mutual cycle, closure capture of a table, unknown index, kind change, meta mutation, nil/absence, freeze and opaque mutation; compare values, identities and observed effects. |
| P2 · path sensitivity | One arm materializes, one returns, both update aliases, loop retains previous iterations, failed peel after a write. No stale slots or leaked state. |
| L2/R1 · lifetimes | Same-stack nested regions, caller destination, early exit, escaped child, recursive capture, collection during demand, unwind and teardown. No dangling references under GC audit. |
| K1/C1 · fusion heap | Red field in a virtual object, distinct green captures, argument aliases, dynamic guard failure after mutation, real object at entry. No duplicated allocations or effects on side exit. |
| J1/D1 · backend deletion | Standalone Wordcode needs no retained frontend QIR. Version-produced QIR uses the same symbolic heap. No virtual handles in edge adapters, FFI, binary snapshots or GC maps. |
| Chunk/check | Actual folding when requested; no load-time effect leak, stale diagnostics, prior-program changes or leaked protos |
| C1 · first-peel handoff | With a weak header and stronger outgoing contract, inspect the emitted tests before PE. Actual live inputs start with updated values. No discovery lap, replay or assumption injection. |
| C1 · edge isolation | Two predecessors, differing tests and permuted homes. Exercise cache hit, collision, decline, failure and invalidation. No incompatible reuse or double moves. |
| C1 · effects | In §8.3 assert `tick(1) → close → compose → PE → enter residual → tick(2)`. Also test immediate exit and a changed key or shape after an interior effect. |
| C1 · region proof | Nonzero header, nested and cross-proto cycles, repeated versions, parallel updates, pending non-tail continuation and missing-transfer decline. |
| C2 · feedback | `H → B → C → H` produces W₁. Executing W₁ produces fresh fragments for `D → E → D` and W₂. Execute W₂. No frontend or previous residual QIR needed. Unchanged recurrence terminates within shared caps. |
| C2 · fallthrough control | Matched LBBV baseline, separate late-fact and cross-version lifetime fixtures, semantic parity on escape and mutation, executed work and break-even evidence (§8.4). |
| Decline/install | Failure injection before publication, stable counts, no lock reentry, cache reuse, cap, GC and ordinary side exits |
| CLI | Both off forms give zero PE/fusion attempts, including loaded binaries; local backend remains usable |
| Wordcode | PE/no-PE differential across stack, interp, JIT, supported AOT and `.qasm` round trips; standalone QVM has no frontend linkage |
| Loops | `t156_unified_region`, `t161`, `t162`, positive/negative counted markers; scalar fallback and legal SIMD on capable hardware |
| Native guest | No VTrace import, no `loadstring`, successful fusion, residual loop inspected, fused entry actually executed and reused |

Separate attempts, commits, declines by reason, cache hits, actual candidate entry, fallback, ordinary loop optimization and SIMD success. `st.cycles` alone proves nothing. Capture ordered version IDs, logical inputs/outputs, the composed QIR before PE, residual QIR, input/output generation IDs and versions actually entered. Replay dumped programs with constants and ordinary continuation fixtures, without version history. Opt-out must not attempt. Keep test instrumentation off the normal hot path.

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
| 2 | Shared semantic bodies, bindings and opcode coverage (§4) | Missing binding, duplicated rule or unaccounted outcome |
| 3 | Generated threaded PE, explicit scheduler, test oracle; delete recursive switch (§5) | Differential, ABI, stack or PE cost gate fails |
| 4 | Shared symbolic heap, demand, joins, rollback and lifetime preservation (§6) | Aliasing, effect order, freshness, containment or GC proof fails |
| 5 | One call path, private construction, lock ownership; delete rewind (§7) | Decline mutates program, unsafe lock or stale edge remains |
| 6 | Emit semantic QIR at micro-op selection, compose ordinary branches/loops, PE and re-version (§8) | Hidden assumptions, no standalone or second-generation success, incorrect exit, unbounded repetition or inconsistent opt-out |
| 7 | Remove JIT symbolic graph, finalize lowering, persistence and docs (§9) | Duplicate heap semantics, unmeasured loss or broken round-trip |
| 8 | Differential suite, regeneration, cold build and performance evidence (§§10–11) | Any gate red, skipped or unmeasured |

Rerun prior gates at each step. If a defect appears, reduce it to a permanent test and fix the shared rule. Do not add a workload-specific exception, second evaluator, special-purpose bailout backend or code-reclamation scheme to make a benchmark pass.

**Done means:** two QIR producers, one semantic source, one partial evaluator, one symbolic heap, one transfer convention, one lowering route and one execution ISA. Every invariant in §1.2 has passing evidence. A failed optimization is observationally harmless. A successful one is demonstrated by the program that actually ran.
