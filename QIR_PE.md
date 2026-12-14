# QIR PE: two producers, one evaluator

**Target architecture, not current implementation.** This is the design decision. [QIR_PE_REMEDIATION.md](QIR_PE_REMEDIATION.md) owns the cutover, layer contracts and acceptance tests. The previous retained-source fusion design is superseded, not a second implementation option.

> **Execution is peeling. Version closure is tracing. Partial evaluation is residualization. The residual is executable again.**

```text
Quartz syntax ── frontend ───────────────────────────┐
                                                    ↓
                                           ordinary QIR → PE
                                                    ↑      │
                          compose the version loop ─┘      ↓
                                     ↑                residual QIR
                                     │                     │
                         semantic QIR fragments          lower
                                     ↑                     ↓
qasm → assemble → Wordcode → lazy block versioning ← Wordcode
                                     │
                              native execution
```

The frontend describes a computation from syntax. LBBV describes one from execution. Both emit QIR. PE knows neither which producer ran nor why. Wordcode remains the only production execution ISA.

## What LBBV emits

```text
                  one versioning decision
                            │
              ┌─────────────┴─────────────┐
              ▼                           ▼
        native binding               QIR binding
        physical homes               logical values
              │                           │
     test tag; jump on miss       if is_int(x) then … else …
     checked integer add          y = x + 1
              │                           │
              ▼                           ▼
       execute this lap           compose at cycle closure
```

Here `is_int` denotes an exact tag test. The addition must preserve the same overflow and fallback behavior on both sides.

When lazy versioning selects a micro-op, bind its semantic operands to logical QIR values and emit its meaning alongside the ordinary native tile. This translation is mechanical. It does not recursively optimize the region, infer the consequences of tests or reverse-engineer machine code.

- A value operation emits the equivalent QIR operation. A copy changes a logical binding; a spill is not a guest store.
- A check with success and failure successors emits a test and an ordinary `Q_IF`. The untraversed edge still has to work.
- Record all observable effects in order, even when the tile count is zero or several operations share a tile. A fused tile can expand to several QIR operations.
- If the exact test, transfer or effect cannot be represented, leave that region to ordinary execution. Do not substitute user-visible equality for pointer identity, or a throwing assertion for a branch.

There is no `Q_GUARD` requirement. A guard is the role of a branch whose other arm leaves the specialization. If QIR lacks a necessary pure test, specify that predicate, not another control-flow system.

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
3. LBBV composes the connected fragments into an ordinary structured loop with explicit transfers and alternatives. It owns the backedge. PE does not rediscover it by matching callees.
4. Run ordinary PE over this program, starting with its tests. The successful edges establish knowledge. PE folds dispatch, propagates memory and simplifies calls where justified. The result is not just the concatenated fragments.
5. Lower and install privately verified output. Enter from the closing edge with the **post-peel** values, or take the original jump with those same values. No replay.
6. LBBV versions the new Wordcode and emits fresh fragments. Another version loop can close. Reject unchanged work and bound the whole chain, not every new program independently.

## Why this can beat perfect LBBV fallthrough

LBBV already propagates facts to successors. It can remove redundant guards, pick typed tiles and lay out a path with no jumps between blocks. **Fallthrough removes the cost of crossing a boundary. It does not undo work already emitted on either side.**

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
Version fragments before PE                 Residual after PE

A   t = [x = x]                             ── no allocation
B   t.x = t.x + 1                           y = x + 1
C   return_to_loop(t.x)                     return_to_loop(y)
```

`return_to_loop` denotes the same loop-carried transfer on both sides. A describes an identity, B updates its symbolic field, and C consumes only that field. No runtime table is demanded. The addition keeps its normal overflow and error behavior. If an exit exposes `t`, materialize it there when legal; if an opaque call can mutate it, preserve the call and reload as required.

If LBBV already removed that allocation, this example offers no further win. The comparison is against **the same LBBV with region PE disabled**, not against an interpreter. Count the work removed and the cost of getting there. See the [performance experiment](QIR_PE_REMEDIATION.md#why-recompile-a-fallthrough-path).

## What disappears

No required frontend `ProtoQir` for runtime tracing, reverse map to original QIR, hidden PE context injection, `fuse_mode` in semantic handlers, call-based cycle discovery in PE, symbolic execution of `RecOp[]`, permanent fused-proto veto or second recording lap. Keep live edge bindings, continuations, scope ownership, roots, cache validity and failure paths: they are correctness obligations, not another IR.

**Acceptance:** a standalone `.qasm` fixture must reach region PE without frontend QIR. Dump its input and residual, show a retained first test and a derived fold, exercise the alternative, and demonstrate a second generation discovered from the residual's execution. See [the runtime contract](QIR_PE_REMEDIATION.md#8-phase-6--from-versioned-micro-ops-to-ordinary-qir).
