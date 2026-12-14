# QIR PE — hard-yank remediation plan

**Status: implementation contract, not a completion report.** This plan starts from the audited working tree and supersedes conflicting instructions in [QIR_PE.md](QIR_PE.md). The old `vm/sym` and `sreg` engines are already absent. Do not restore them, even as a migration strategy.

> **Execution is peeling. Version closure is tracing. Partial evaluation is residualization. The residual is executable again.**

**The discovery mechanism is ordinary LBBV execution.** The first traversal of a version loop performs guest work and establishes facts. At the closing jump, before taking it, we have the ordered region and the post-peel state that would enter its header. Bind those facts to the region's high-level QIR **before PE executes its first handler**. Recompile for the next traversal, not the one already executed. Feed the residual through normal lowering and LBBV again. No second recording lap, no unseeded rediscovery, no terminal optimization tier.

**The implementation mechanism is one semantic source.** Generate the partial evaluator as a threaded interpreter of verified QIR. Generate a concrete test oracle from the **same handler bodies**. Resolve the choice of binding in Quartz at generation time, not inside the dispatch loop. Wordcode remains the only production execution ISA. See §§4–5 for generated handlers, [§8](#8-phase-6--lbbv-peels-the-version-loop-is-the-trace) for the execution contract and §12 for implementation order.

## 1. Target and scope

Quartz owns syntax. QVM owns execution. Source PE and runtime PE interpret the same QIR semantics. Runtime PE gets a region and an initial environment from the execution that just reached its closing edge. It does not get permission to perform that execution's effects again.

```text
Quartz AST → structured QIR → source PE or direct lowering
                                      ↓
                      retained QIR R₀ + verified Wordcode W₀
                                      ↓
                  ┌── LBBV versions Wᵢ as execution proceeds
                  │       │                         │
                  │       │ ordinary execution      └─ version cycle closes
                  │       ↓                                      ↓
                  │    native code           end of peel, BEFORE the jump
                  │                          path + outgoing facts → PE seed
                  │                                              ↓
                  │                         trace the WHOLE region in Rᵢ
                  │                          with the generated QIR PE
                  │                                              ↓
                  │                                  residual QIR Rᵢ₊₁
                  │                                              ↓
                  └── retain Rᵢ₊₁, verify, mark, lower and install Wᵢ₊₁

qasm → assemble → Wordcode → ordinary stack VM / LBBV (no QIR required)
```

A compile-time decline lowers the original QIR. A runtime decline keeps the existing version. Checking only reports diagnostics and observations. A malformed residual is a compiler bug, not an ordinary decline.

**Hard yank means one final path, not one unreviewable edit.** Use the ordered changes below on one integration branch. Delete competing implementations in the same changes that replace them. Merge only the complete cutover. No parallel legacy engines, migration switches, production concrete QIR tier, custom deoptimization backend or compiler dependency on generated Quartz source. Normal unspecialized execution remains mandatory.

| Owner | Owns | Excludes |
|---|---|---|
| `vm/lang/` | Syntax, lexical scopes, desugaring, source metadata | Native versions, structural specialization |
| `vm/qir/qir.qz`, `vm/spec/qir_spec.qz` | Builder invariants, canonical facts, validation, loop marks | Native register inspection |
| Quartz handler generator (§4.1) | One executable meaning per QIR operation, instantiated for concrete tests and production PE | Handwritten sibling opcode switches or runtime binding selection |
| `vm/qir/pe.qz` | Partial bindings, symbolic values, effect rules, residual construction and requests | Independent opcode interpreter, JIT locks, code patching, publishing speculative protos |
| `vm/qir/lower.qz`, `vm/bc/` | Homes, moves, scope exits, Wordcode, validation and registration | Specialization policy |
| `vm/jit/` | Discover traversed version cycles, supply boundary facts, install and re-version each residual | Interpreting recorded machine operations as the semantic trace |
| CLI, `vm/rt/obs.qz`, LSP | Requests, diagnostics and dependency tracking | A separate checker semantics |

Keep QVM linkable without `lang.o`. Keep generated C, headers and seeds derived from Quartz. Extract a helper only to remove a duplicated decision, enforce an invariant or separate lifetimes. No new framework of passes.

### 1.1 The semantic center: evaluation includes memory

A virtual object is an allocation whose identity and contents the evaluator can still describe. It is not a new runtime type, a special kind of green value, a post-PE scalar-replacement pass or a second interpreter. Arithmetic computes or emits a value. Memory operations read or update the same evaluator's knowledge, or emit the operation when that knowledge is insufficient.

```text
                         one QIR walk
                 ┌──────────────────────────┐
  facts ────────→│ environment: slot → value│
  input QIR ────→│ heap: identity → contents│──→ residual QIR + constants
                 │ control + effects + fuel │
                 └──────────────────────────┘
                    │         │          │
             compute now   describe    emit once
```

Three questions must remain separate: **PE** decides whether an allocation is needed; **lifetime analysis** proves where a surviving allocation may live; **the runtime** manages actual storage and reclamation. The lifetime proof starts before PE, even though its consequences apply after it. PE must preserve or conservatively reject that proof when it transforms code.

**Observable-equivalence rule:** for every input satisfying the entry assumptions, the residual program has the same results, identity and alias relationships, mutation order, hook calls, errors, cleanup and termination behavior as ordinary execution. On a failed assumption execution resumes at a semantically equivalent point. Eliminating unobservable work is allowed; duplicating or discarding an observable operation is not.

### 1.2 Invariant ledger — read down the pipeline

Each row names the producer of a guarantee. A consumer either checks the guarantee at its boundary or has a documented reason to trust it. Failure to establish an optimization premise is a decline. Invalid source is a diagnostic; invalid generated IR is a compiler failure. Do not mask the latter as a missed optimization.

| ID / accountable layer | Guarantee at handoff | Consumer check or conservative response |
|---|---|---|
| S1 · `vm/spec/`, `vm/gen/semantics.qz` | Operand roles, tags, primitive semantics, hook and error behavior agree across generated consumers. | Compare folding with stack execution; leave unsupported or effectful operations residual. Regenerate artifacts, never patch generated C. |
| H1 · Quartz handler generator | One semantic body per QIR operation; both bindings cover the same verified nodes and successors. | Reject missing, duplicate or unbound rules at generation; run differential tests including an independent Wordcode path. |
| H2 · generated dispatch and continuations | Uniform register-oriented ABI per family; all handler transfers are tail transfers. Live state survives helpers, collection, branch suspension and unwind. | Compile with enforced tail calls, inspect emitted code and stress deep transfers with bounded host stack. |
| L1 · `vm/lang/{lower,qir_gen}.qz` | Evaluation order, lexical bindings, captures, hooks, cleanup, call/result arity and spans are explicit. Slots are logical values, not machine homes. | Verify structured QIR; no semantic recovery from register moves later. |
| L2 · `vm/lang/scope_alloc.qz` | Each scoped allocation/call has a valid owner, destination and containment proof, including aliases, captures and loop iterations. | PE preserves the proof or uses §6.6. Absence of proof is not permission to allocate on a stack. |
| Q1 · QIR builder and verifier | Structured targets, scope depths, argument pools, definitions, constants and spans are valid. Sealed input is immutable and outlives the walk. | Validate source, retained and residual QIR. Never expose scratch handles after sealing. |
| P1 · PE value and heap semantics | One live identity per described allocation instance; aliases observe the same writes. No unresolved compiler identity crosses a runtime boundary. | Read via the heap, demand via one path, test aliasing and freshness (§6). |
| P2 · PE control and effects | Facts hold on every incoming path where used. Effects occur in source order exactly as often as required; a rollback restores the pre-attempt state. | Verify dominance, merge only compatible facts, residualize or abandon uncertain work. |
| P3 · PE call and driver | One call convention for concrete and described closures. Request policy controls permitted effects, not operator meaning. | Validate continuation, arity, captures, result count and budget before expansion. |
| K1 · canonical facts and JIT entry adapter | Each relied-on runtime fact is proved or guarded; compatible keys have identical meaning. No request-local ID is a cache key. | Round-trip facts, validate capture bounds and guards; weaken facts or decline (§8.1). |
| C1 · LBBV peel → QIR region PE | The version loop is the trace. Its first traversal both executes the peel and establishes the next header's inputs. Supply them before the first PE handler runs. | Check the closing edge, not just the old header snapshot. Never execute another discovery lap, replay effects or assume an unguarded fact persists. |
| C2 · residual re-entry | Every installed region is ordinary retained QIR plus corresponding Wordcode. LBBV versions it afresh and can discover another region. | Test two successive generations and bounded rejection of unchanged cycles. Never mark an entire residual ineligible. |
| B1 · `vm/qir/lower.qz`, `vm/bc/` | Every remaining operation has concrete operands, valid homes, scope exits and exact structural marks. Wordcode is sufficient to execute without PE. | Verify Wordcode independently and compare execution tiers; reject invalid output. |
| J1 · LBBV, loop, vector and native backends | Machine representations, adapters, stack maps and guards implement Wordcode. No independent structural heap semantics. | Reconcile edges and roots, retain scalar/general path if an optimization cannot be justified. |
| J2 · runtime installer | Only a verified, rooted, fully executable candidate becomes visible. One lock owner, bounded cache, valid old entries. | Inject failures, check publication and ordinary fallback under timeouts (§7.2). |
| R1 · `vm/rt/`, GC, actors, FFI | Every live concrete reference is rooted; scope references never outlive their owners. No compiler handle enters a `Val`, external call or actor message. | Check safepoints, unwind and lifetime boundaries under GC stress/audit. |
| D1 · `.qbin`, `.qasm`, bootstrap | Executable semantics survive load without process pointers, ephemeral heap state or frontend linkage. QIR is optional metadata. | Validate wire layout and references, cold-build, round-trip and compare outputs. |
| O1 · check, observations, LSP | Diagnostics preserve source identity and dependency validity; analysis cannot publish program mutations. | Test recovery and incremental edits against a fresh check, including declined PE. |

### 1.3 One walk, different requests

| Request | Initial knowledge and permitted work | Result and boundary |
|---|---|---|
| Source program / prelude | Lexical constants and proven initial globals; permit only language-defined staging with proven execution multiplicity. | Residual program and committed staged exports, or unchanged source lowered on decline. |
| Function / helper | Known parameters and captures; repeated execution is possible. | Residual body; no sharing of fresh runtime allocations across invocations. |
| Dynamic chunk | Requested entry, captures and current environment with valid proofs only. | New reachable chunk only; existing program unchanged except successful registration. |
| Check / LSP | Abstract arguments, recovery values and observed dependencies. | Facts and diagnostics only; never perform user-visible effects or install code. |
| Runtime region PE | LBBV has already peeled the version loop. Project the live pre-jump state onto the destination's logical QIR inputs; retain path-local facts at their justified points. | Specialize the whole region for the next traversal. Lower and re-enter ordinary LBBV from that very edge, or take the original jump. |
| No PE / no QIR | No structural assumptions. | Direct lowering or existing Wordcode. No symbolic heap required for execution. |

The same value rules apply in all rows. Separate invocation-local knowledge from global program data. Cached results hold only stable program-owned facts and code, never a walker frame, debug observation buffer or symbolic heap.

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
| JIT and PE disagreed about green tags; shape, grow, closure and capture facts were lost | Canonical keys and round-trip tests (§8.1) |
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
- [ ] QIR and Wordcode are **not** identical streams. Concrete and partial QIR handlers take identical QIR nodes; `sv_*` handlers take Wordcode-derived threaded operands. Reuse primitive kernels, lookup/hook contracts and control conventions across those representations. Do not force register allocation, backend operand selection or machine guards into the semantic body. No QIR-to-Wordcode-to-QIR round trip.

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

**Three different guards:** a compiler proof branches on known facts and emits nothing; a source branch with unknown truth needs both residual arms; a speculative runtime assumption requires a checked fallback with live state. An unresolved primitive need not expand into a tree of residual type guards: emit the original primitive once and let QVM dispatch. Never emit both the fallback operation and the effect it would perform. Known arguments alone do not authorize a hook, mutation, allocation with observable freshness or I/O.

### 4.3 Hook and metamethod contract (S1, H1, P1, P2)

- [ ] **No hidden `g_hook_call` reentry during PE:** save and clear `g_hook_call` for the entire duration of every PE request so C runtime helpers (`vm_vals_eq`, `vm_is_type`, `vm_getf`, `vm_iter_init`, `schema_field_matches`, `vm_prim1`/`vm_prim2`) can **never** silently execute user Quartz hooks during compile-time PE or live under `g_jit_mu` during runtime region PE (§8). Delete all `"internal: no hook caller"` string-comparison catches in `vm/qir/pe.qz`.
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
- [ ] Begin with `ip`, environment base, output builder, frame, request and fuel in the 6 `preserve_none` GPR argument slots. Because `preserve_none` has no callee-saved registers across calls to ordinary SysV C helpers (which would spill/reload all 6 hot arguments), keep fast paths (`pe_mov`, `pe_lit`, `pe_int`, `pe_const`, integer `pe_bin`/`pe_bini`) leaf/inline, and outline slow paths (residual emission, `vm_catch_enter`/`setjmp` hooks/folds) into `VM_CC` tail-called slow handlers that invoke bounded regular C helpers before tail-returning to `PE_NEXT`. Keep heap and continuation storage in the request; do not pass symbolic aggregates by value or pin arbitrary program slots. Keep handles stable across growing buffers and reload invalidated bases after growth.
- [ ] Handler-local storage expires on a tail call. Never pass a pointer to a local temporary or leave an active cleanup record in that frame. Store suspended state in request-owned storage. Before a safepoint, publish live concrete roots, frame/node position, needed cursors and unwind state; reload after calls. A `setjmp` target cannot belong to a frame already tail-called away. Keep catch/unwind ownership in the live driver or a bounded helper.
- [ ] Dispatch by opcode-indexed handler table over immutable verified nodes first. This is indirect tail dispatch, not a direct-threaded pointer stream. A measured optional prepared table must be request-local, disposable and never serialized. Do not add a threaded executable ISA or rewrite `ProtoQir` with C addresses.
- [ ] Specialize common primitive variants or fuse handlers only after measuring. Avoid a Cartesian product of tags, slots and modes. Keep slow helpers out of hot handlers when profiles support it; residual emission may itself be hot. Defer formatting and expensive span work, but retain exact attribution for every emitted operation and diagnostic.

### 5.2 Control is a continuation, not recursive range walking

`qir_thread_next` in `vm/qir/qir.qz` supplies structural edges, not a complete PE scheduler. Derive arm boundaries using `qir_if_else` and the verified node ranges. `Q_IF.next` is the post-arm continuation, **not** the true arm. Empty arms go directly to their completion. `Q_LOOP.next` enters the body; fallthrough can return to the header. `Q_BREAK` and `Q_CONT` target distinct structural destinations. `Q_SCOPE_END` closes its owner. Returns and tails have `Q_END`, which is a sentinel, never a dispatch index.

- [ ] Represent pending work explicitly using bounded request-owned frames (`K_IF_ELSE`, `K_IF_JOIN`, `K_LOOP_BODY`, `K_SCOPE`, `K_CALL_RET`): caller result/return, alternate arm, join, loop completion, scope cleanup and finish. Keep the resume node, expected boundary, target identity, result convention and necessary snapshot handles. No second VM stack for residual execution. A plain straight-line instruction pushes nothing.
- [ ] A known branch selects one arm. An unknown branch emits `Q_IF`, checkpoints once, schedules then and else with the same input state, retains both outputs, joins reaching edges and resumes exactly once. Intercept transfers leaving an active range **before** dispatching the destination, including jumps over it, empty arms and terminal paths. Early termination (`Q_RET`/`Q_BREAK`/`Q_CONT`, including from an inlined callee) unwinds through the **same** continuation frames (`K_IF_ELSE`, `K_IF_JOIN`, `K_LOOP_BODY`, `K_SCOPE`, `K_CALL_RET`) as normal boundary reach, guaranteeing that an arm return still runs `else`, `qir_b_end_if`, `qir_b_end_scope`, and `qir_b_end_loop` properly.
- [ ] A static loop may follow bounded concrete iterations. For an unknown loop, widen carried facts, visit the residual body, record incoming edges and finish the loop instead of chasing its `.next` forever. Preserve `break`, `continue` and cleanup targets. Charge work on every iteration and bounded auxiliary walk.
- [ ] At a known call install arguments and an explicit caller continuation, then dispatch into the callee. Return binds results and resumes the caller; an effective tail transfer reuses the continuation only after cleanup. Opaque calls emit and continue. Cycle closure is a residual control transfer, not a recursive C invocation.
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
R = specialize(original QIR, proved facts)
C = concrete(R, corresponding input)
D = stack(lower(R), corresponding input)
E = JIT(lower(R), corresponding input)
require A ≡ B ≡ C ≡ D ≡ E for valid assumptions
```

- [ ] Use independent fresh equivalent initial worlds, deterministic inputs and captured effect logs. Include staged exports/effects exactly once in the specialized observation. Compare results and arity, error kind/order/span, observable mutations, reachable alias graphs up to identity renaming, hooks and cleanup. Do not compare raw addresses or counts of unobservable allocations.
- [ ] For violated assumptions test the guarded installed entry and fallback against ordinary execution, not an unguarded residual with invalid inputs. For decline verify the original remains runnable and untouched. For analysis-only holes check recovery diagnostics and rejection from executable code.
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
- [ ] Delete duplicate virtual-closure frame setup, recursion gates, result block, walk and rollback. One call path chooses fold, cycle close, inline or residual. One frame setup/teardown handles inline returns and failure. Test identical bodies reached through concrete and virtual closures, including escaping, shared captures and multiple results.

### 7.2 Commit only validated output (J2)

**Complete this before making more cycles match.** Fixing equality alone would expose nested locking and unsafe transfers. Remove the existing publication path rather than hiding it behind a flag.

Files: `vm/qir/pe.qz` (`qir_fuse_cycle`, program/spec/helper drivers), `vm/bc/build.qz`, `vm/spec/abi.qz`, `vm/jit/{rt,ctx}.qz`.

- [ ] Build residual nodes, arguments, spans, constants and unresolved references in invocation-owned scratch. Keep input `ProtoQir` immutable. Reuse builders and arenas; do not introduce another IR.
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

## 8. Phase 6 — LBBV peels, the version loop is the trace

**The version loop is the trace. LBBV is the peel.** The first traversal is useful execution, not a warm-up lap followed by a recording lap. As it versions and executes the path, LBBV establishes facts. At the first compatible closing edge, immediately **before** jumping back, it has both the traversed region and the input state for the next traversal. Inject that knowledge into the generated QIR interpreter up front. Specialize the whole region, lower the new residual and let LBBV version it again.

```text
                  actual execution: effects happen once
H(σ₀) ──→ B ──→ C ──→ [outgoing σ₁, about to jump to H]
                                  │
                       project σ₁ into H's QIR slots
                                  │
             PE(QIR of H → B → C → H, facts at σ₁)
                                  │
                   ┌──────────────┴───────────────┐
             success / cache hit               decline
                   ↓                              ↓
          residual H′(σ₁) → LBBV               H(σ₁)
```

`σ₀` is the state that entered the peel. `σ₁` is the state it produced. The destination version identifies **where** to specialize; the outgoing edge tells us **with what**. These can be different even when the version matches. The compiler does not need another trip around the loop to discover `σ₁`, and must never restart from `σ₀`.

This supersedes the entry-only `pc == 0` trigger, proto-membership in `pe_callee_on_cycle`, the split that restricted QIR PE to `pc == 0` while routing all intra-proto loops only to `loop_try_vec_plain`, and the `PQIR_FUSED` eligibility veto. It does **not** make recorded micro-ops, native addresses or Wordcode the PE input, and backend `loop_try_vec_plain` remains a separate backend pass on resulting, declined, or non-QIR Wordcode loops. There is no separate trace language.

### 8.1 Canonical facts

Files: `vm/spec/{qir_spec,abi,gen_headers}.qz`, `vm/qir/{qir,pe}.qz`, `vm/jit/{emit,state,ops}.qz`.

- [ ] Replace independent context encoders in `qpe_build_ctx_from_js` and `pe_ctx_slot_of_sv` with thin adapters feeding shared constructors. Define one normalization, equality and hash contract for `(source proto, argument facts, captured facts)`. Equality checks actual fields, not just hash. Derive eligibility from canonical facts.
- [ ] Unknown is explicit. Red scalar constants normalize to tags. Promoted green values include a consistent tag and equality-compatible payload. Define numeric corner cases, string equality and immutable references according to real runtime guards. Never treat a mutable address as structural knowledge merely because it was observed.
- [ ] Preserve closure target plus proven immutable captures, table shape, grow kind and tags. Bound capture traversal; widen or decline on cycles or overflow. Never truncate arity or use omitted captures as proof of equality.
- [ ] Seed the symbolic environment from **all** represented facts, including `clo_sv` and upvalues. A shape does not imply known field contents. Invalidate facts on aliasing writes and unknown effects. Since the 37-op QIR has no `Q_GUARD_SHAPE` opcode, an unsealed concrete `FK_SHAPE` seed may survive across a residual backedge only when the closed region is proven shape-pure (leaving field-layout checks to LBBV's native `UOP_GUARD_SHAPE` on residual `W₁` ops); across shape-mutating writes or unknown calls, widen unsealed `FK_SHAPE` to `shape_meta(S)` (guardable in QIR via `Q_GETF(SYM_META)` + `@.same` + `Q_IF`) or to `FK_TBL`.
- [ ] Define `@.interpret` (both arities) and `@.stable` against their runtime semantics. Prove assumptions or emit guards with correct residual failure paths. Leave an operation residual if it cannot safely resume. Guard before dependent effects; never replay effects on failure.
- [ ] Test JIT observation → canonical key → PE seed → canonical key for every kind, including matching hashes. Distinct green payloads/captures must not alias; red `i=0` and `i=1` must share a tag key. Test forced hash collisions, different shapes, mutable captures and GC.

### 8.2 The trigger is the first closed version path (C1)

```text
observed versions:   P → A₀ → B₃ → C₁ → A₀
selected region:         [A₀ → B₃ → C₁] → A₀
not selected:        P, untraversed versions of B, unrelated code in A
```

- [ ] Use the connected lazy LBBV version transitions themselves (`src_ve → dst_ve`), with bounded active ancestry in `g_jit.vstack`. Keep stable identities, generation, QIR origins and justified facts. Do not equate emission order, a list of visited protos or a set of hot blocks with a traversed path. A speculative compile edge is not a runtime observation.
- [ ] A resolved direct edge may not enter the lazy resolver again. Include it only when the existing version links and observed transfer unambiguously establish the intervening path. Never silently concatenate disconnected resolver events or assume an ambiguous branch. Decline an incomplete region. Do not add a per-operation trace log, a second tracing interpreter or a mandatory hot-path profiling counter.
- [ ] On a recurrent compatible version (reached via `emit_revisit_stub`), select the nearest valid closed suffix, including the closing edge. Preserve order and repetitions: `A → B₁ → B₂ → A` is not `A → B → A`. Version identity distinguishes the program point and version contract; physical register layouts may require an adapter, not new semantic facts. Validate the edge chain and pending continuations. A return to a caller is not by itself a loop.
- [ ] Apply the same trigger to an intra-proto loop header, a cross-proto dispatch cycle and a cycle in a prior residual. No mandatory `pc == 0`, local green intrinsic or guest-specific recognizer. An entry is merely an easy boundary. A cycle requests region PE; normal profitability, proof and budget checks may decline it.
- [ ] Complete an inner reduction without forgetting the live outer prefix. Reconnect history only through actual installed entry and exit transitions; do not fabricate traversal of newly generated code. Expire invalid or incomplete history on overflow, unrelated execution, invalidation and teardown. No stale version handles.

### 8.2.1 Preserve the correspondence and continuation contract during lowering (Q1, B1)

- [ ] `vm/qir/lower.qz` and `vm/bc/build.qz` must retain the association between each eligible Wordcode boundary/edge and its **current** verified QIR point and successor. Anchor sparse `QirBoundary` records to assembler labels (`ql.entry_lbl`, `hdr_l`) so `pb_layout` resolves exact final Wordcode `pc`s through instruction fusion, eliminated copies, label binding, inlining and relocation (note that live-in slots at `Q_LOOP` headers are always `QH_REG`/`QH_FP`/`QH_CONST`, never `QH_STACK`). Reuse existing liveness, homes and structural marks. A source text span or backedge bit alone is not a slot map.
- [ ] At eligible boundaries provide enough information to bind live logical slots, constants, captures, closure, result state, active scopes and relevant continuation to the current version's values. Compose the lowering map with LBBV's physical state; distinguish a proven literal from a dynamic operand currently in a register. Include the inverse transfer required by side exits. Keep this sparse at legal boundaries rather than copying a full environment per instruction.
- [ ] **Zero-deopt nonzero-PC entry/exit contract:** when a cycle closes at a nonzero-PC loop header `L` inside function `F`, compile `R₁` as a standalone continuation-to-return `Proto` starting at `L` and continuing through `F`'s remaining QIR `[L.c .. end)` to `Q_RET`, taking `L`'s live-in slots (and required captures/scope marks) as parameters. Entry from `W₀` at `L` is a register-reconciled tail jump sharing `F`'s return continuation (no mid-function OSR exit back into `W₀`, and any enclosing outer loop naturally remains in `R₁` for Generation 2). Decline explicitly if live-in count, `fp`/`nlocals`, `g_vm.cf->closure`, or open `Q_SCOPE` marks cannot be transferred soundly.
- [ ] Prefer structured loop headers and call boundaries with an exact contract. If a candidate starts inside a fused instruction, has unmappable live state or an unsupported continuation, decline explicitly. Do not guess missing values, restart a function that already performed effects, or reconstruct the source loop by analyzing `RecOp[]`. Ordinary local loop and SIMD optimization remain available on decline and on non-QIR inputs.
- [ ] Validate boundary metadata against the matching QIR and Wordcode generation. Persist portable indices or rebuild them on load when supported; never serialize machine locations or stale version handles. A loaded program lacking required correspondence runs normally without that region optimization.

### 8.2.2 The pre-jump handoff is the binding point (C1, K1)

- [ ] At the actual lazy closing transfer, preserve the outgoing LBBV facts and live operand bindings **before** a generic target merge, register reconciliation or patch can discard precision. In `vm/jit/{emit,rt}.qz`, audit `emit_revisit_stub` and `resolve_revisit`: unpacking only `v0.snap` recovers the old destination contract, not necessarily the facts on the arriving edge. Pass the edge's justified state or an equivalent lossless projection. A stub shared by edges must not mix incompatible assumptions.
- [ ] Apply the edge's logical parallel assignment, argument/capture transfer and scope/continuation changes to obtain the next header environment. This is a projection of already computed values, not another execution of the body. Map by logical identity, not matching physical register numbers. Protect live roots across compilation and preserve the ordinary jump on decline.
- [ ] Before dispatching the first PE handler, bind every live input to its most precise justified fact and residual operand. A promoted guest PC can be known, a closure target known with dynamic captures, and a numeric accumulator red with a known tag. The actual accumulator value travels to the residual at runtime; it does not become a constant because it was in a register at closure.
- [ ] Supply the ordered peel evidence up front as well. A fact established only after an interior guard belongs at that point unless it provably holds at the new header. A write may have invalidated it. A recurrent version proves compatibility with its entry contract, not invariance of every stronger incoming fact. Prove, guard or widen each assumption on later residual backedges and alternate entries.
- [ ] No second recorder, hotness lap, empty-environment discovery walk or replay of the peeled iteration. On cache miss compile at the closing edge; on hit reuse the compatible candidate. With no usable evidence or an incomplete transfer, follow the original edge. This does not prohibit bounded compile-time evaluation of an independently static loop.

#### Closing-edge algorithm — the order is contractual

The following names describe operations, not a requirement for new layers. `arriving` is the state on the actual source edge after its final guest operation. `header` is the version that would receive the jump. `transfer` describes the simultaneous assignment into the header's logical inputs. Resolve the decision once at the edge, not at every instruction.

```text
on_close(arriving, transfer, header):
    path = connected_suffix_ending_in(transfer, header)
    if incomplete(path) or disabled: take_original_jump(arriving)

    # Preserve the precision of the incoming edge, not merely the target's minimum contract.
    live, seed = bind_header_inputs(arriving, transfer, header.qir_boundary)
    if not sound(live, seed): take_original_jump(arriving)

    key = region_identity(path, header, canonical(seed), continuation)
    if compatible_installed(key): enter_candidate(live)
    if unchanged_decline(key) or exhausted: take_original_jump(arriving)

    # This walk is compilation. The guest has already executed the peel.
    residual = specialize(current_QIR(path), header, seed, path.evidence, limits)
    if declined or no_progress: take_original_jump(arriving)
    candidate = verify_lower_install(residual, key)
    if not installed: take_original_jump(arriving)
    enter_candidate(live)       # ordinary LBBV starts here, with post-peel values
```

Every `take` or `enter` is terminal. Binding is a logical projection, not a destructive update of the suspended guest. Keep the original transfer available until commit. Execute **one** physical transfer: the original edge adapter on decline or the candidate adapter on success, never both. Cache lookup may use an existing result only after checking its assumptions. The compiler receives symbolic operands; `live` supplies their current values to execution. Red values must not enter the cache key by accident.

#### What the first traversal gives us

| Evidence available at closure | Use in specialization | What it does not prove |
|---|---|---|
| Connected versions and chosen edges | Identify the exact region and select high-level successors. | That the same branch will always be taken. |
| Facts still true on the outgoing edge | Seed mapped header slots, captures and aliases before handler one. | That every subsequent backedge or external entry preserves a stronger fact. |
| Interior guards and intervening effects | Guide the walk at their mapped QIR points; discharge guards implied by the seed. | That a fact observed before a write survives the write or can be hoisted above it. |
| Live values, representations and continuation | Construct the entry adapter and preserve ordinary fallback. | That observed scalar payloads, mutable contents or physical homes are constants. |

There are two distinct closures. **LBBV closure** says the traversed path returned to a compatible version and supplies a specialization opportunity. **Residual closure** proves that the next iteration can satisfy the residual header contract. If a stronger arriving fact is not invariant, guard it at the relevant recurrence, widen it, or leave through a valid continuation. Never assume that observing one lap proves all future laps. This proof is performed by the seeded walk, not by executing the guest another time.

#### Worked example — use the result of the peel, not its starting state

Suppose an interpreter visits guest positions `0 → 1 → 0`. Its first instruction increments a dynamic accumulator by three and the second increments an observable iteration counter. The dispatch target is a known closure, the program is immutable and the state layout was established by a guard during the peel. The original header admitted a less precise state.

```text
initial entry       H(pc=0, acc=10, count=0)
actual peel         H → add → tick → [about to jump to H]
outgoing state      pc=0, acc=13, count=1, proven shape S, target T
PE input at node 1  green pc=0, red acc:int, red count:int, shape S, target T
residual entry      H′(acc=13, count=1, …)
after next lap      acc=16, count=2
```

PE can remove dispatch and inline `T` immediately if the facts justify it. It must not compile `acc=13` into the loop or execute `tick` while compiling. With an exit after two laps the final count is two, not three. A decline enters `H` with `13,1`; a cache hit enters a compatible `H′` with the current red values, even if they differ on this invocation. If the shape changes during a later lap, the correct remaining work executes once via the guarded alternative (either a QIR-level `Q_GETF(SYM_META)` guard when `H′` tracks `shape_meta(S)`, or LBBV's native `UOP_GUARD_SHAPE` / widened re-entry when the backedge stays shape-pure under `FK_SHAPE`).

#### Cutover points in the audited implementation

- [ ] `vm/jit/emit.qz`: `emit_edge_to_ve` currently reconciles into the target layout early. Preserve the source-edge fact projection before that loss of precision. If the runtime stub runs after physical reconciliation, describe where the live values actually are at the stub. Never interpret post-move registers using a pre-move map.
- [ ] `emit_revisit_stub` currently shares `ve.cyc_si` and may overwrite the source association. Preserve the identity of the arriving edge and its transfer contract. Share only provably equivalent requests or distinguish them at resolution. One predecessor's evidence must never specialize another's state.
- [ ] `vm/jit/rt.qz`: replace `v0.snap` as the sole PE seed in `resolve_revisit`. Use the destination snapshot to check compatibility, the outgoing projection to specialize and the actual suspended state to enter or resume. Apply this to both newly resolved and already-linked closing transfers, and do not blindly patch every `v0.in_sites[i]` (`vm/jit/rt.qz:498`) to the specialized entry when `σ₁` is stronger than `v0.snap`—redirect only the triggering transfer `si` and incoming sites whose arriving contract provably implies `key`.
- [ ] `vm/qir/pe.qz`: replace header-only initialization and unordered membership checks with this ordered, seeded request. Allocate neither a fresh runtime object for an existing input nor an artificial iteration to learn its facts. Guarded facts, not raw register samples, drive the first handler.

### 8.2.3 The trace is taken at QIR level (H1, P1–P3)

- [ ] Pass the selected segment and boundary contract to the **same generated QIR interpreter**. Start at the mapped header, not unconditionally node zero of the head proto. Seed symbolic slots from proven live inputs. Follow the selected high-level successors across all constituent blocks and calls, including operations that emitted no native tile. Thread one environment/heap and effect history through the region, using normal call frames and continuations.
- [ ] Use the ordered version edges to guide choices, not as evidence that an unobserved branch is impossible. Prove a decision, guard it with a correct high-level alternative, or preserve both branches. A side exit may use an ordinary QIR continuation, residual branch, call or return with a verified boundary contract. If there is no legal continuation after completed effects, decline the region rather than replay the prefix.
- [ ] Account for every edge of the selected cycle in order, even when folding erases all its operations. A helper may stay an ordinary residual call when its complete behavior and continuation are preserved. Do not claim whole-region specialization after only walking the head, matching callee proto membership, or dropping an unsupported middle segment. Abort the private candidate if the remaining path cannot be justified.
- [ ] The output is structured residual QIR, including necessary guards, branches, loop-carried data, exits and cleanup. The input path need not survive as a linear trace. Do not paste native fragments, run PE over recorded micro-ops or add a trace interpreter.

### 8.3 Safe closure

- [ ] At the LBBV → PE boundary supply only concrete entry operands and reproducible guarded facts. Never import a JIT `VObj` number, assume an existing object is fresh, or key on a `QPeVObj` index. At a backedge classify each live description: dead, safely scalar-carried, or demanded with the correct lifetime. Recheck alias assumptions across captures and arguments. If a required relationship cannot be proved, do not close.
- [ ] On a side exit, reconstruct shared identity once for all outgoing operands, including closure captures and nested references. Ensure cleanup and state agree with the ordinary target. No hidden virtual object may survive solely in a discarded compiler frame.

- [ ] Close when control returns to the selected high-level header with a compatible live-state contract and continuation. A local `Q_LOOP` backedge is not a function call. For a call replaced directly by a backedge, require effective tail position through every inlined frame. A completed non-tail call may be inside the region; its return and remaining work must be represented. Never discard post-call arithmetic, cleanup, pending results or incompatible scopes.
- [ ] Evaluate all next arguments before overwriting loop-carried values. Reuse parallel-copy logic or stage conflicting sources in fresh QIR temporaries. Validate swaps, rotations, duplicates and captured aliases. Green facts must remain valid across the backedge.
- [ ] Target the actual enclosing loop with `Q_CONT`. Off-cycle calls and returns retain normal semantics. If no verified backedge survives rollback, decline the cycle request. Suppress unchanged work by region and assumptions, never by banning a residual proto.
- [ ] Test direct and mutual tail recursion, nested loops, a call underneath a non-tail inline, recursive arithmetic, differing captures, changing guest PC, guard miss after mutation and an unrelated repeat of the same entry. Assert expected close/decline and compare output with stack execution.

### 8.4 Feed every residual back to LBBV (C2)

1. Verify and retain the region's residual QIR. Run the normal mark, lowering, allocation and Wordcode verification route. Generate **fresh** boundary correspondence for that exact residual (preserving the continuation-to-return exit contract of §8.2.1 for nonzero-PC headers so outer loops and exits remain directly compilable). The original source ancestry is useful for diagnostics, not the next PE input.
2. Publish using §7.2–7.3. Enter the residual **from the triggering transfer** with the post-peel live values `σ₁`. Redirect other edges only if their contracts imply the same seed assumptions. Let ordinary LBBV form new versions lazily. Do not copy the old version graph or assume that its branch choices, register homes or loop structure survive PE.
3. Observe actual transitions in the new versions. A newly exposed inner loop, a different outer cycle or stronger facts can now trigger another whole-region QIR trace. Read the new residual QIR, not the original head and not the native code. This is execution-driven feedback, not synchronous PE repeatedly compiling its own output.
4. Keep cache lookup specific to the current validated region and entry assumptions. Bound the entire chain across generations, not just each new proto. Reject equivalent residuals under unchanged assumptions using normalized structure and facts independent of fresh IDs, names and addresses; confirm equality on hash hits. Charge work and retained code to a shared lineage budget. Cache declines until relevant evidence changes. No infinite sequence of renamed copies.
5. Remove `PQIR_FUSED` as a trigger exclusion in both discovery and PE. If retained for diagnostics or wire compatibility, it conveys provenance only. At saturation, disabled PE, missing QIR or unprofitable repetition, keep executing the best installed ordinary version. Backend vectorization remains a separate decision and is never evidence that region PE occurred.

**Required two-generation test:** construct a deterministic interpreter whose first cycle `A₀ → B₃ → C₁ → A₀` folds a dispatch and exposes a second loop. Assert that the first region includes B and C, the resulting `R₁` lowers to `W₁`, LBBV actually versions `W₁` and discovers `D₂ → E₀ → D₂`, and the second PE request consumes `R₁` to produce `R₂`. Execute `W₂`, take an exit and compare state, effects and cleanup with unoptimized execution. Repeat an unchanged cycle and assert bounded attempts, code bytes and prototype count.

**Gate:** require the two-generation test, an intra-proto nonzero-PC header, a cross-proto cycle, nested reduction, repeated versions of one proto, a changed branch after specialization, a missing-map decline and a non-tail continuation test. A pure Quartz `@.interpret` workload must execute a verified residual `Q_LOOP` and intended `Q_CONT` under timeout. A head-only clone, one-shot fusion or local SIMD success does not pass.

### 8.5 One walk across all requests
- [ ] Keep one operation walk. Use shared semantic helpers for primitive folding; test overflow, doubles, NaN, signed zero, truthiness, hooks, errors and unsupported operands against the stack VM. Never fold a metamethod dispatch as an unconditional primitive.
- [ ] Dynamic branches share one snapshot/join rule. Merge live differences, discard terminated arms, preserve aliases and materialize an escaping virtual object once. Unknown loops widen changed facts, retain proven invariants and never commit a failed peel. Check stores, calls, exceptions and `defer` ordering against unoptimized execution.
- [ ] Collapse repeated driver setup into one operation for seeding a frame, walking it and returning a result. Program, helper, checker, chunk and cycle requests supply roots, facts, continuation and permitted effects. Keep distinct policy only where semantics differ. No mode-specific copies of the operator switch.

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
- [ ] Verify `vm/jit/qbin.qz` and ABI for optional QIR, counts, offsets, argument pools, node targets, constant references, ownership and cache reset. Preserve v5 if wire-compatible; bump once if serialized layout changes. Never serialize process pointers, active history, caches or scratch. Test round trips, rejected invalid/old layouts and read-only loaded code. `.qasm`, `@micro` and C builtins must work without QIR.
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
| Facts | Cross-producer round trips, hash collisions, red collapse, green distinction, captures, shape and grow invalidation |
| Calls/effects | Concrete/virtual parity, branch aliases, rollback, escaped heap identity, hooks, multiple returns and failure order |
| Hooks · @ layer | Zero `g_hook_call` reentry during PE (compile-time and runtime under `g_jit_mu`); concrete QIR oracle parity across all metamethod families (`@add`, `@lt`/`@eq`/`@ne` fallback, `@not`, `@get` table+fn, `@set`, `@call`, `@iter`, `@check`, `@str`); hook-returning-non-bool (`EM`-style) tag soundness; staged `@if`/`@while`/`@for` `phase=3` return unwind; `QH_HOOK` preservation |
| P1 · allocation | Known field and nested projection eliminate allocations in residual QIR before JIT. Return two aliases → one allocation; call twice → different identities. |
| P1/P2 · heap graphs | Shared child, self-cycle, mutual cycle, closure capture of a table, unknown index, kind change, meta mutation, nil/absence, freeze and opaque mutation; compare values, identities and observed effects. |
| P2 · path sensitivity | One arm materializes, one returns, both update aliases, loop retains previous iterations, failed peel after a write. No stale slots or leaked state. |
| L2/R1 · lifetimes | Same-stack nested regions, caller destination, early exit, escaped child, recursive capture, collection during demand, unwind and teardown. No dangling references under GC audit. |
| K1/C1 · fusion heap | Red field in a virtual object, distinct green captures, argument aliases, dynamic guard failure after mutation, real object at entry. No duplicated allocations or effects on side exit. |
| J1/D1 · backend deletion | Non-cyclic and no-QIR inputs run independently of the QIR heap; edge adapters, FFI, binary snapshots and GC maps contain no virtual handles. |
| Chunk/check | Actual folding when requested; no load-time effect leak, stale diagnostics, prior-program changes or leaked protos |
| C1 · first-peel handoff | Use a weak original header and an arriving edge with a stronger shape/target fact. Record the seed before node one. Assert specialization at first closure, no recording lap, one visible effect per logical iteration, red accumulator starts at its updated value, and fallback sees that same value. Change the shape later to exercise guard failure. |
| C1 · edge isolation | Two predecessors reach the same weak version with different strong facts and permuted homes. Exercise miss, cache hit, decline and installation failure. Check both seed and live adapter inputs; no cross-edge reuse of incompatible facts or double moves. |
| C1 · no extra lap | In the §8.2.2 example assert event order `tick(1) → close → seed → PE → enter residual → tick(2)`. Also test immediate exit at the next header, invalidated interior facts and ambiguous history. The effect log must match ordinary execution. |
| C1 · region proof | Actual ordered cycle, mapped nonzero header, whole high-level path and exits covered. Non-tail continuations survive; incompatible or missing maps decline. |
| C2 · feedback | Two executed generations with distinct cycles, second trace consumes first residual, ordinary LBBV re-versions both. Equivalent recurrence terminates within shared caps (§8.4). |
| Decline/install | Failure injection before publication, stable counts, no lock reentry, cache reuse, cap, GC and ordinary side exits |
| CLI | Both off forms give zero PE/fusion attempts, including loaded binaries; local backend remains usable |
| Wordcode | PE/no-PE differential across stack, interp, JIT, supported AOT and `.qasm` round trips; standalone QVM has no frontend linkage |
| Loops | `t156_unified_region`, `t161`, `t162`, positive/negative counted markers; scalar fallback and legal SIMD on capable hardware |
| Native guest | No VTrace import, no `loadstring`, successful fusion, residual loop inspected, fused entry actually executed and reused |

Separate `fusion_attempts`, `fusion_commits`, `fusion_declines` by reason, `cache_hits`, `fused_entries_executed`, local loop optimizations and SIMD successes in test instrumentation. The current shared `st.cycles` counter is not proof. For the feedback fixture record ordered input version edges, mapped QIR origins, input and output generation IDs, and new versions actually entered. Assert that the next request references the previous output. Opt-out must not attempt. Avoid permanent hot-path overhead for testing.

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
| 6 | Version cycle → whole-region QIR trace → residual → fresh LBBV versions (§8) | No executed second-generation cycle, incorrect exit, unbounded repetition or inconsistent opt-out |
| 7 | Remove JIT symbolic graph, finalize lowering, persistence and docs (§9) | Duplicate heap semantics, unmeasured loss or broken round-trip |
| 8 | Differential suite, regeneration, cold build and performance evidence (§§10–11) | Any gate red, skipped or unmeasured |

Rerun prior gates at each step. If a defect appears, reduce it to a permanent test and fix the shared rule. Do not add a workload-specific exception, second evaluator, special-purpose bailout backend or code-reclamation scheme to make a benchmark pass.

**Done means:** one semantic source, generated concrete test and partial production bindings, one symbolic heap, one canonical specialization identity, one residual transfer convention, one lowering route and one execution ISA. Every invariant in §1.2 has an owner, a boundary check and passing evidence. A failed optimization is observationally harmless. A successful optimization is demonstrated by the program that actually ran.
