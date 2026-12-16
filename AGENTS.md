# AGENTS.md — Rules for AI agents working on QuartzVM

This file is for every agent (Claude, Gemini/Antigravity, others). Read it fully at the start of every
session **and again after every context compaction**. Where any other doc disagrees with this file,
this file wins. Where this file is unclear, ask the user.

## How to work

1. **Read before you design.** Before proposing or changing architecture, read the relevant docs and
   code paths end to end, not excerpts. Say what you read and what you did not read. Do not answer
   with literature (memo points, fuel, generalization schemes, "standard" JIT designs) when the user's
   design says otherwise.
2. **The user's design is the spec.** Docs in `docs/` were largely written by agents and contain
   drift. Do not cite them back against the user's stated principles. If a doc and the user conflict,
   say so and ask.
3. **Questions and reviews are read-only.** Do not edit, branch, commit, copy or move anything unless
   the user asked for that action.
4. **Answer the question asked.** If the user asks "why", answer why before doing anything else.
5. **Do not agree and then do something else.** If you disagree, say so plainly. "You're right" must
   be followed by acting on it.
6. **Redesigns are hard-yank.** Do not keep the old mechanism alive alongside the new one, and do not
   aim for green at every intermediate step. Delete what the new design makes unnecessary.
7. **No bolt-ons.** If a new case does not fit the mechanism, the mechanism or its input is wrong.
   Do not add a mode flag, a trigger heuristic, a special path or a per-shape entry point.
8. **No budgets, caps or magic numbers to hide a missing termination argument or a bug.** If
   something needs a counter to stop, the design is wrong.
9. **No test-driven patching.** Do not make a test or a benchmark pass by adding gates, raising caps
   or special-casing the example.
10. **Do the real piece of work.** When the correct fix is the bigger change, say so and do it (or
    ask). Do not keep extending the nearest existing code to avoid it.
11. **No leftover debug prints** (`fprintf(stderr, ...)` keyed on proto names, etc.).
12. **Build and tests:** always `make -j`. Run only the tests the user asked for; offer broader runs.
    "Rerun" means rerun only, without rebuilding.

## Architecture invariants (the user's design)

### One partial evaluator, per semantic node
- One PE over QIR. Each QIR op has one body in `vm/spec/qir_spec.qz`, instantiated by a binding:
  concrete (`vm/qir/concrete_unit.qz`) or partial (`vm/qir/pe.qz`). The partial handler is the same
  interpreter running on known/unknown values.
- Each op owns its whole meaning, including the continuations of control ops (`if`, `loop`, `block`,
  `scope`, `call`). No central logic that knows about other ops' internals.
- Known → evaluate (with the concrete implementation for pure ops). Unknown → residualize once.
- **No fuel, no budget, no bail-out-and-rollback in the PE.** Termination comes from the semantics:
  known control terminates iff the program does; unknown control is residualized once.
- **The PE never detects cycles or backedges.** A `Q_LOOP` with unknown control gets one residual
  body; slots written in the body are unknown at the header.

### LBBV owns the CFG
- Lazy basic block versioning where **the blocks are QIR blocks, not Wordcode blocks**. A version is
  a QIR block specialized on its incoming context (keyed by QIR node + context, never by Wordcode pc).
- A version executes by lowering its residual QIR to Wordcode. Wordcode is only placement
  (registerization, calling convention) — an intermediate that preallocates and can be relifted and
  partially evaluated away on the next cycle. It is not the unit LBBV versions.
- Known branches fold; unknown branches split into versioned edges.
- At backedges, constants that changed are generalized; `VF_FACT` constants (`@.stable`, `@.freeze`
  loads, green values) are never generalized. Staging is decided by the program, not by heuristics.
- The version table is the memo of specialization points. LBBV is the peel.

### Tracing = version loops
- A **version stack** records **every** version executed (one bump per version).
- On a backedge, if the stack repeats, the segment between the two repetitions **is the trace**.
  Function loops, tail-call chains, closure chains, frozen-table interpreters and green-`pc` loops are
  all the same thing: a cycle of versions. There are no kinds of cycle.
- The trace is **the cycle of versioned QIR blocks** on the stack. It is already QIR and already
  crosses calls (callee blocks are versions on the same stack), so there is no lifting, no CFG
  recovery and no inliner in the trace path.
- Compose: guards on entry, the cycle as the body, the original as fallback; run the ordinary PE;
  lower to Wordcode. The fused result is itself a version: it replaces its segment on the stack and
  can take part in a larger cycle.
- One recorder, one trigger, one composer.
- PE, LBBV and tracing are one operation — specialize QIR on what is known, emit residual QIR — at
  three granularities: function (compile time), block (LBBV), cycle (trace).

### Hot Quartz code style
- Plain functions and loops, state in locals and parameters. Step functions tail-call themselves with
  hot state in ≤ 8 parameters; curried groups are register tiers (leftmost hottest).
