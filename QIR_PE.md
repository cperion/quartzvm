# QIR PE: compilation is partial evaluation under guards

**Target architecture, not current implementation.** [The remediation plan](QIR_PE_REMEDIATION.md) owns the cutover and acceptance tests. This replaces Wordcode-level versioning and dual emission of tiles and QIR.

> **One partial evaluator, applied twice.** First specialize the guest computation under guards. Then specialize the Wordcode handlers for the resulting instruction stream. Write both computations in QIR. LBBV schedules the first; the backend requests the second.

```text
C(P, F) = PE(guard(F, P))

source      C(source QIR, static knowledge)
block       C(block QIR, version assumptions)                   → A′, B′, C′
region      C(loop(A′ → B′ → C′ → A′), next-entry assumptions) → R′
again       C(a new unit of R′, its assumptions)
```

`guard` builds ordinary QIR, not a second argument to PE. Static truths already in the program need no runtime test. A speculative fact needs an exact test and a working alternative. An observation tells us what to test, not what to assume unconditionally.

```text
 Quartz syntax → frontend → QIR ─────────┐
                                        ▼
 LBBV requests a guarded unit ──────→ same PE
            ▲                           │
            │                           ▼
            │                      residual QIR ─────→ retain version body
            │                           │                      │
            │                      existing lowering           │
            │                      analyze → allocate          │
            │                           ▼                      │
            │                        Wordcode                  │
            │                           ▼                      │
            └── observations ─────── execution                 │
            ▲                                                  │
            └── at closure: compose the traversed residuals ────┘
```

Keep the guest residual to compile again; lower that same result to run it. The execution arrow above includes a second application of PE. Wordcode remains the production execution ISA; register-addressed micro-ops are its physical implementation, not a second guest program format.

## Write the machine semantics once

A **micro-op is a named QIR computation with a precompiled native implementation**. Define its behavior once in QIR. A Wordcode handler composes these definitions. [semantics.qz](vm/gen/semantics.qz) generates the concrete implementations from that source; the same definitions are input to PE. Do not write a C template and then describe its meaning again for the optimizer.

```text
                  guest QIR + checked assumptions
                               │
                              PE         remove guest work
                               ▼
                      guest residual QIR ─────→ recompose later
                               │
                   existing registerization
                               ▼
                         verified Wordcode
                               │
 QIR definitions of handlers ──┤ bind instructions, operands, homes
 and their micro-ops           ▼
                              PE         remove VM work
                               ▼
                  residual register-addressed µops
                         ╱                ╲
                 threaded run          copy-and-patch
                                             │
                                      native execution
```

The second input is the **implementation of the handler**, not another walk over the guest program. Known instruction operands and stack positions are constants; the values in those positions need not be. Machine operations already have homes. Emit the surviving named operations directly, without another registerizer or a trip back through Wordcode.

```text
Wordcode          handler computation (schematic)     after handler PE
PUSH_R r0         stack[k]   = r0                     ┐
PUSH_R r1         stack[k+1] = r1                     ├─ r2 = add(r0, r1)
ADD_S             stack[k]   = add(stack[k],          │
                                   stack[k+1])        │
POP_R r2          r2 = stack[k]                       ┘
```

If the temporary stack cells are private and dead, PE forwards through them. `add` still includes every required check and alternative. Knowing **where** `r0` lives does not prove **what** it contains. The right column names the remaining computation, not a promise of one tile. Raw arithmetic, checked guest arithmetic and overloaded addition have distinct meanings.

The correspondence is by definition: one named micro-op, one QIR body. A body can contain several QIR operations. The [backend contract](QIR_PE_REMEDIATION.md#44-wordcode-handlers-are-qir-programs-m1) specifies how to preserve exact leaves and check the residual.

## QIR is the semantic vocabulary

`Q_BIN`, `Q_GETF`, `Q_CALL` and `Q_IF` name the computations. Associate executable definitions with the existing [QIR descriptors](vm/spec/qir_spec.qz) and reuse the ordered primitive rules. Generate two bindings, not a third optimizing machine.

```text
                    QIR_OPS + primitive rules
                       ╱                 ╲
            concrete / Val           partial / SymVal
                   │                        │
            test oracle only       guest QIR · handler QIR
                                            ▼
                                       residual QIR
```

### One addition through the compiler

```text
requested block               block residual             execution
if raw_int(x) then            if raw_int(x) then          test or miss
    if raw_int(x) then            y = x + 1               checked add
        y = x + 1                 next(y)                 transfer
        next(y)               else fallback(x)
    else other(x)
else fallback(x)
```

The first test proves the second. It does not prove that `x + 1` fits. PE preserves the overflow alternative. If `x` is instead proved exactly 3, PE can bind 4 before placement. Only the surviving computation goes through [the existing lowering](vm/qir/lower.qz): `ql_analyze`, `ql_regalloc`, parameter moves and Wordcode emission. No block-specific allocator.

## What LBBV schedules

[VTrace](lib/vtrace.qz) is the precedent. The motivating observation was that some guests written on VTrace ran faster than handwritten Quartz. That suggested giving Quartz itself the same opportunity to recompile a larger computation. It is not a performance result for this target.

```text
                         VTrace                     QuartzVM
one version              block → loadstring         guarded block → PE
lazy successor           cells[key]                 compiled continuation entry
cycle or expanded cycle  structured source          composed residual QIR
                         → loadstring again         → same PE again
```

The native path needs neither generated source nor a recording interpreter. Compile the first block, execute native code, resolve a missing edge by compiling its successor, and keep executing. The first lap is useful guest work. Threaded execution remains independently available; it is not a required tracing tier. Verify the compiled-only path rather than counting a fallback as native execution.

```text
         C(A, FA)          C(B, FB)          C(C, FC)
             │                 │                 │
             ▼                 ▼                 ▼
             A′ ─────────────→ B′ ─────────────→ C′
             ▲                                   │
             └────── first compatible return ────┘
                              │
                              ▼
              C(compose(A′, B′, C′), Fnext)
```

LBBV chooses a QIR boundary, observes inputs, reuses or requests a version, and links its executable entry. A successor can be requested lazily. At closure LBBV connects the **already compiled bodies** and their continuations. It does not fold the tests or optimize the loop. There is no separate trace language.

### Why the guards compose

Suppose shape `S` proves a plain table with a fixed field `x`, but says nothing about the value stored there. The left column is the input to region PE, not a replay of the first lap. Here the plain update preserves `S` and nothing else can change it.

```text
guarded composition                       after the same PE
if shape(state) == S then                 if shape(state) == S then
    loop                                      loop
 A′     if !table(state) exit A                   x = state.x
        x = state.x                               if !raw_int(x) exit B
 B′     if !raw_int(x) exit B                     y = x + 1
        y = x + 1                                 state.x = y
 C′     if shape(state) != S exit C               continue
        state.x = y                           end
        continue                          else fallback(state)
    end
else fallback(state)
```

`exit B` resumes with the value already read. The shape test is exact and safe on non-tables. It proves the table test and, here, the later layout check. The integer test stays. If a call can change the shape, keep a check after it. If the backedge can change the shape, recheck at recurrence. Put every justified next-entry test up front, not every observation from the peel.

A guard is an ordinary predicate and `Q_IF` with a valid alternative. No `Q_GUARD`, privileged fact map or trace-specific simplifier.

## What PE learns

Assume `pc` is an integer and the comparison is exact and hook-free. The following is readable pseudocode for ordinary QIR, not a new syntax:

```text
before PE                              after PE
if pc == 3 then                        if pc == 3 then
    if pc == 3 then                        use(4)
        use(pc + 1)                    else
    else                                   fallback(pc)
        other()                        end
    end
else
    fallback(pc)
end
```

The first test is unknown, so it stays. On its true edge, `pc` is 3. That makes the second test true and the addition constant. The same rule works for a source `if`. **Folding consumes knowledge; following an edge produces it.** A cache hit or an observed path is not a proof that a test may be removed.

```text
                      pc == 3 ?       ← unknown: keep the test
                       ╱     ╲
                    true     false
                     │          └──→ fallback(pc)
              learn pc = 3
                     │
                 pc == 3 ?            ← known: fold the test
                     │
                  pc + 1              ← known: fold the value
                     ▼
                   use(4)
```

## When the work happens

```text
              LBBV executes the first lap
          ┌────────────────────────────────┐
          ▼                                │
          H ─────→ B ─────→ C ─────→ before the jump
                                          │
                               compose H, B, C as QIR
                                          ↓
                              PE → residual QIR → lower
                                          ↓
                               enter H′ with live values
                                          ↓
                              LBBV discovers new loops ↺
```

1. LBBV executes and versions `H → B → C`. This is the useful first iteration. It already performed its effects.
2. Immediately before `C → H`, a compatible version closes the path. Use the actual outgoing bindings, not just the old `H` snapshot. Express useful incoming assumptions as tests of the next header inputs. Keep interior tests where they are justified.
3. LBBV connects the retained residual bodies into an ordinary structured loop with explicit transfers and alternatives. It owns the backedge. PE does not rediscover it by matching callees.
4. Run ordinary PE over this program, starting with its tests. The successful edges establish knowledge. PE folds dispatch, propagates memory and simplifies calls across the old block boundaries.
5. Lower and install privately verified output. Enter from the closing edge with the **post-peel** values, or take the original jump with those same values. No replay.
6. Execution of the lowered result can request further versions of its **QIR**. Another version loop can close. Reject unchanged work and bound the whole chain, not every generation independently.

## Side paths and refusion

```text
first closure                     later traversal adds D and E
    ┌──────────────┐                  ┌─────────────────────┐
    ▼              │                  ▼                     │
    A → B ───→ C ──┘                  A → B ─────────→ C ───┘
        ╲                                 ╲           ▲
         cold continuation                 D ──→ E ───┘
```

A guard miss takes an ordinary continuation. If that path rejoins and participates in the cycle, LBBV can request `PE(guard(F, loop(A; B; if p then D; E end; C)))`. Keep the actual condition and both routes. The first closed path triggers compilation; it does not permanently bound the region. Refusion is another request on a larger graph, not a side-trace compiler. Paths that cannot be safely included remain exits.

## Why this can beat perfect LBBV fallthrough

Block PE can already remove redundant tests. Lowering can select typed tiles and lay out a path with no jumps between blocks. **Fallthrough removes the cost of crossing a boundary. It does not undo work already emitted on either side.**

```text
First traversal: information flows forward as code is emitted

    A ── facts ──→ B ── facts ──→ C ──→ about to re-enter A
    │              │              │                 │
    emit A         emit B         emit C            │
                                                    │
Next traversal: express still-valid facts as tests  │
    ┌───────────────────────────────────────────────┘
    ▼
    if tests pass then [ A ; B ; C ; backedge ] else fallback
                       └──────────┬───────────┘
                         one PE environment
                         one symbolic heap
                                  ▼
                      smaller residual program
                                  ▼
                    LBBV → native fallthrough again
```

The closing edge gives us two opportunities. First, a fact learned late in the peel can help specialize the **next** visit to A, if it still holds and is checked where needed. Second, PE can see how C consumes a value created by A **before committing to a runtime representation for it**. The second opportunity exists even if the closing edge adds no new type facts.

For example, suppose `t` is a fresh plain table, nothing else observes it, and the original versions materialize it at a boundary:

```text
Block residuals before region PE            Residual after region PE

A   t = [x = x]                             ── no allocation
B   t.x = t.x + 1                           y = x + 1
C   return_to_loop(t.x)                     return_to_loop(y)
```

`return_to_loop` denotes the same loop-carried transfer on both sides. A describes an identity, B updates its symbolic field, and C consumes only that field. No runtime table is demanded. The addition keeps its normal overflow and error behavior. If an exit exposes `t`, materialize it there when legal; if an opaque call can mutate it, preserve the call and reload as required.

If block PE already removed that allocation, this example offers no further win. Compare against **the same LBBV with region PE disabled**, not an interpreter. Count the work removed and the cost of getting there. See the [performance experiment](QIR_PE_REMEDIATION.md#why-recompile-a-fallthrough-path).

### A real object can have symbolic contents

```text
block residuals                          one region PE environment
A   state.y = state.x + 1                a = state.x + 1; remember y → a
B   state.z = state.y * 2                b = a * 2;       remember z → b
C   state.x = state.z                    remember x → b
```

Even if `state` already exists, a proven plain store can supply a subsequent read. Forwarding a read does **not** make the store dead. Keep writes observable through aliases, exits, errors, hooks or calls. If only final `x` is observable, the intermediate stores can disappear. If the loop can carry `x` as a scalar and reconstruct required state on every exit, even the `x` load and store can move out of the hot loop. The existing registerizer sees a scalar, not a guest register file.

This is the same reasoning that removed the temporary stack traffic in the handler example. The objects, observers and proof obligations differ; the evaluator does not.

## What disappears

No semantic Wordcode LBBV, parallel `VVal` evaluator, tile-to-QIR recorder, symbolic execution of `RecOp[]`, hidden PE context, `fuse_mode`, permanent fused-proto veto or second recording lap. Keep live edge bindings, continuations, scope ownership, roots, cache validity and failure paths.

**Acceptance:** replay a guarded block and a composed loop through the same PE without JIT state. Show both alternatives, a new fold at region scope and a second generation from the retained residual. Standalone QVM must also demonstrate the [runtime contract](QIR_PE_REMEDIATION.md#8-phase-6--schedule-guarded-qir-at-block-and-region-scope) without linking the Quartz frontend.
