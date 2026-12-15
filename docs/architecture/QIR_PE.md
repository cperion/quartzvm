# QIR PE: compilation is partial evaluation under guards

**Implemented architecture** (see [the remediation history](../history/QIR_PE_REMEDIATION.md) for the cutover log). Unified `QIR → QIR` partial evaluation ([`vm/qir/pe.qz`](../../vm/qir/pe.qz)), Wordcode lowering ([`vm/qir/lower.qz`](../../vm/qir/lower.qz)), Wordcode interpreter PE `L(W)` + **Version-Tree Rebake from clean `H_0`** ([`vm/qir/wc_pe.qz`](../../vm/qir/wc_pe.qz)), and count-1 `SK_REVISIT` fusion in LBBV ([`vm/jit/rt.qz`](../../vm/jit/rt.qz)).

> **One partial evaluator, applied twice per generation.** The second result is both the computation we execute and the computation we feed back to the first application. Every fusion goes through the whole chain, including fresh registerization.

```text
H(P, F, P_alt) = PE(guard(F, P, P_alt))           two-branch guarded computation → QIR
W              = lower(H(P, F, P_alt))            existing registerizer → Wordcode
L(W)           = PE(Wordcode interpreter, W)      known code → register-addressed QIR

V(P, F, P_alt) = L(lower(H(P, F, P_alt)))         complete version body
Vnext          = V(compose(V₁, …, Vₙ), Fnext, Vprev)   same chain, larger computation
```

`H` and `L` name applications of the same PE, not different evaluators. `guard` builds ordinary structured `Q_IF` (`if F then P else P_alt end`) with exact tests and a working original-loop/prior-version alternative when within budget (or an ordinary exit/call beyond budget). In `L`, the interpreter is a QIR program and the verified instruction stream is its known input. The values in registers generally remain dynamic.

```text
 Quartz syntax → frontend → QIR
                             │
                             ▼
                 guarded QIR input ◄────────────────────────┐
                             │                              │
                            PE                              │
                             ▼                              │
                high-level residual H                       │
                             │                              │
              analyze → allocate → lower                    │
                             ▼                              │
 .qasm → assemble ──────→ Wordcode W                        │
                             │                              │
                PE(interpreter, W)                          │
                             ▼                              │
            register-addressed QIR V ───→ retain V          │
                             │                │             │
                    thread or patch           │             │
                             ▼                ▼             │
                         execution ──→ LBBV composes V’s    │
                                       and adds tests ──────┘
```

**Retain `V`, not `H`, for fusion.** The threaded register interpreter and copy-and-patch execute the same computation that LBBV later composes. No need to recover it from native code. Wordcode is the production execution ISA and the point where standalone QVM joins the pipeline. Its placement decisions serve this generation; they do not prescribe the next one.

## Write the machine semantics once

A **micro-op is a named QIR computation with a precompiled native implementation**. Define its behavior once in QIR. A Wordcode handler composes these definitions. [semantics.qz](../../vm/gen/semantics.qz) generates the concrete implementations from that source; the same definitions are input to PE. Do not write a C template and then describe its meaning again for the optimizer.

```text
                  guest QIR + checked assumptions
                               │
                              PE         remove guest work
                               ▼
                      high-level residual H
                               │
                   existing registerization
                               ▼
                         verified Wordcode
                               │
 QIR definitions of handlers ──┤ bind instructions, operands, homes
 and their micro-ops           ▼
                              PE         remove VM work
                               ▼
               register-addressed QIR V ───→ next guarded input
                  (residual micro-ops)
                         ╱                ╲
                 threaded run          copy-and-patch
                                             │
                                      native execution
```

This is the first Futamura projection: specialize the interpreter on known code. For **execution now**, the resulting operations already have homes. Thread or patch them directly. For **a later fusion**, compose their QIR meanings and start again at the top. Only that new request goes back through lowering.

```text
Wordcode          handler computation (schematic)     after handler PE
PUSH_R r0         stack[k]   = r0                     ┐
PUSH_R r1         stack[k+1] = r1                     ├─ r2 = add(r0, r1)
ADD_S             stack[k]   = add(stack[k],          │
                                   stack[k+1])        │
POP_R r2          r2 = stack[k]                       ┘
```

If the temporary stack cells are private and dead, PE forwards through them. `add` still includes every required check and alternative. Knowing **where** `r0` lives does not prove **what** it contains. The right column names the remaining computation, not a promise of one tile. Raw arithmetic, checked guest arithmetic and overloaded addition have distinct meanings.

The correspondence is by definition: one named micro-op, one QIR body. A body can contain several QIR operations. The [backend contract](../history/QIR_PE_REMEDIATION.md#44-wordcode-handlers-are-qir-programs-m1) specifies how to preserve exact leaves and check the residual.

## Registers are variables again

A register is a binding in the computation, not a permanent name for a value. Suppose A passes its result in `r0`, B receives it in `r1`, and the only use of the other registers is this transfer:

```text
retained low-level bodies             next guarded request
A: r2 = add(r0, 1)                    t = add(x, 1)
   r0 = r2                            a = t
edge: r1 = r0                         b = a
B: r0 = mul(r1, 2)                    y = mul(b, 2)
                                                │
                                           ordinary PE
                                                ▼
                                      y = mul(add(x, 1), 2)
                                                │
                                      allocate anew → W′ → L(W′)
```

The edge tells us which value B receives. The two definitions of `r0` are not the same value. PE can remove internal copies and forward private frame accesses. It must preserve the arithmetic's exact behavior and any state observable on a miss, call, exception or safepoint. The next allocation need not choose `r2` at all. Parameter registers are pinned where the calling convention still applies.

The same holds for private memory loads and stores (`STORE_FP`/`LOAD_FP`, private stack cells, and unaliased object fields). Modeling them as ordinary variables in PE's symbolic memory lets store-to-load forwarding and dead-store elimination turn previous-generation spills and hot-loop field accesses into plain scalars in `H`, which fresh registerization (`lower`) can promote directly into physical registers in `W′ → V′`:

```text
retained low-level bodies                 next guarded request → H         next W′ → V′
A: fp[k] = t            store to frame    forward fp[k] → t                scalar promoted to reg:
B: r1    = fp[k]        load from frame   drop dead fp[k] store           y = mul(r2, 2)
   r0    = mul(r1, 2)                     y = mul(t, 2)                    (retain spill only at live exit)
```

Stores remain wherever an external call, alias, safepoint root, or side exit can still observe the frame slot or object field.

## QIR is the semantic vocabulary

`Q_BIN`, `Q_GETF`, `Q_CALL` and `Q_IF` name the computations. Associate executable definitions with the existing [QIR descriptors](../../vm/spec/qir_spec.qz) and reuse the ordered primitive rules. Generate two bindings, not a third optimizing machine.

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

The first test proves the second. It does not prove that `x + 1` fits. PE preserves the overflow alternative. If `x` is instead proved exactly 3, PE can bind 4 before placement. Only the surviving computation goes through [the existing lowering](../../vm/qir/lower.qz): `ql_analyze`, `ql_regalloc`, parameter moves and Wordcode emission. No block-specific allocator.

## What LBBV schedules

[VTrace](../../lib/vtrace.qz) is the precedent. The motivating observation was that some guests written on VTrace ran faster than handwritten Quartz. That suggested giving Quartz itself the same opportunity to recompile a larger computation. It is not a performance result for this target.

```text
                         VTrace                     QuartzVM
one version              block → loadstring         block → H → lower → L
lazy successor           cells[key]                 compiled continuation entry
cycle or expanded cycle  structured source          compose register QIR
                         → loadstring again         → H → lower → L again
```

The native path needs neither generated source nor a recording interpreter. Compile the first block, execute native code, resolve a missing edge by compiling its successor, and keep executing. The first lap is useful guest work. Threaded execution remains independently available; it is not a required tracing tier. Verify the compiled-only path rather than counting a fallback as native execution.

```text
         V(A, FA)          V(B, FB)          V(C, FC)
             │                 │                 │
             ▼                 ▼                 ▼
             A′ ─────────────→ B′ ─────────────→ C′
             ▲                                   │
             └────── first compatible return ────┘
                              │
                              ▼
              V(compose(A′, B′, C′), Fnext)
```

Here `A′`, `B′` and `C′` are the register-addressed results of interpreter PE. LBBV chooses a QIR boundary, observes inputs, reuses or requests a version, and links its executable entry. At closure it connects the bodies and their continuations. It does not fold tests or optimize the loop. The following examples use readable names for the connected values, not recovered source code.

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

### Version-Tree Rebake from clean `H_0`

Rather than re-lifting already-lowered Wordcode `W_k` into `V_k = L(W_k)` on every subsequent specialization (which compounds register shuffles, spill slots, and nested `loop_xexit` blocks), `qir_fuse_cycle` resolves any fused proto back to its clean `pe_gen == 0` root `H_0`, appends the newly discovered `(ctx, cycle)` arm to the root's accumulated version tree (stored transactionally on `root->qpe_cache`, uncapped by any fixed arm limit), and compiles the **entire version tree in one top-down PE pass**:

```text
if guards_0(params) then
    arm_0  (clean H_0 root + clean H_0 cycle protos)
else if guards_1(params) then
    arm_1  (clean H_0 root + clean H_0 cycle protos)
...
else
    H_0 fallback
end
  ──single PE──▶  verified H_new (retained on w_proto->qir)  ──lower──▶  W_new
```

- **Zero `W → L(W)` layering drift**: every generation is compiled directly from clean `H_0` with fresh registerization (`lower`), and `wc_finish_composed_gen_ex` retains the verified `H_new` directly on `w_proto->qir` (eliminating the redundant post-lowering `qir_specialize_wordcode` pass at runtime; `L(W)` remains the entry path for standalone `.qasm` / `.qbin` without frontend QIR).
- **Count-1 trigger**: LBBV uses zero-counter one-shot `SK_REVISIT` stubs — fusion fires on the first closing back-edge and patches the site permanently.
- **Curried tailcall & closure-cycle fusion**: `qir_fuse_loop_cont` and `qir_fuse_clo_cycle` support up to `nupv <= 16` upvalues (hoisting into trailing params when `nargs + nupv <= 8`, preserving upvalues otherwise), polymorphic `GUARD_CUR_CLO` chaining, and recursive sealed-upvalue DAG fusion.
- **Guarded plain-table loop-field promotion & `Q_CHECK` elision**: `qir_promote_loop_grows` promotes invariant plain-table `Q_GETF`/`Q_SETF` and constant-string `Q_GETI`/`Q_SETI` into scalar loop-carried slots behind `if bsl is table and bsl@meta == nil` (with the unmodified loop in the `else` branch), and `pe_check_op` elides redundant `Q_CHECK`s when the symbolic value already proves the target type.

### Two-branch guarded fusion (`O(|guards| + |NEW| + |ORIG|)`)

When a guard opens a `Q_IF`, its `else` arm does not have to stop at an opaque bailout: putting the original loop (or previous version `Vprev`) directly into `else` turns both branches into ordinary QIR for the same PE traversal:

```text
   single test G                        multiple tests G₁, …, Gₖ
   if G then        ← PE knows G        ok = G₁ && … && Gₖ   (or short-circuit block)
       NEW_LOOP                         if ok then
   else             ← PE knows ¬G           NEW_LOOP
       ORIGINAL_LOOP                    else                 ← one copy of ORIG
   end                                      ORIGINAL_LOOP
                                        end
```

1. **Free fallback specialization (`¬G`)**: PE descends into `ORIGINAL_LOOP` knowing the guard failed. Loop-invariant tests in `ORIGINAL_LOOP` that contradict `G` fold away without extra observation or execution (producing loop unswitching from a single trace).
2. **Version dispatch becomes QIR**: Chained generations (`if G2 then L2 else (if G1 then L1 else L0)`) let PE simplify its own earlier specialization decisions—dropping subsumed checks, contradictory arms and dead fallbacks.
3. **Single-fallback $O(n)$ shape**: Regardless of guard count, emit at most one copy of `ORIGINAL_LOOP` per guarded region (`¬G` when $k=1$; `¬(G₁ ∧ … ∧ Gₖ)` when $k>1$) so each fusion runs in $O(|guards| + |NEW| + |ORIG|)$ rather than pairwise $O(n^2)$ across versions. Guard inlined `ORIGINAL_LOOP` expansion with a node/slot/generation cap, falling back to a direct edge/call once past budget so repeated refusion never triggers quadratic $1 + 2 + \dots + n$ code growth.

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
                              PE → allocate → Wordcode
                                          ↓
                              PE(interpreter, Wordcode)
                                          ↓
                               enter H′ with live values
                                          ↓
                              LBBV discovers new loops ↺
```

1. LBBV executes and versions `H → B → C`. This is the useful first iteration. It already performed its effects.
2. Immediately before `C → H`, a compatible version closes the path. Use the actual outgoing bindings, not just the old `H` snapshot. Express useful incoming assumptions as tests of the next header inputs. Keep interior tests where they are justified.
3. LBBV connects the retained residual bodies into an ordinary structured loop with explicit transfers and alternatives. It owns the backedge. PE does not rediscover it by matching callees.
4. Run ordinary PE over this program, starting with its tests. The successful edges establish knowledge. PE folds dispatch, propagates memory and simplifies calls across the old block boundaries.
5. Registerize the simplified loop anew, emit verified Wordcode and specialize the interpreter on it. Install the verified register-addressed result. Enter with the **post-peel** values or take the original jump with those same values. No replay.
6. The new low-level residual can participate in another cycle, even with versions from earlier generations. Reject equivalent work and bound the whole chain.

## Side paths and refusion

```text
first closure                     later traversal adds D and E
    ┌──────────────┐                  ┌─────────────────────┐
    ▼              │                  ▼                     │
    A → B ───→ C ──┘                  A → B ─────────→ C ───┘
        ╲                                 ╲           ▲
         cold continuation                 D ──→ E ───┘
```

A guard miss takes an ordinary continuation. If that path rejoins and participates in the cycle, request `V(loop(A; B; if p then D; E end; C), Fnext)` over the connected version bodies. Keep the actual condition and both routes. The first closed path triggers compilation; it does not permanently bound the region. Paths that cannot be safely included remain exits.

A recurring transition between fused regions is itself a fusion opportunity. Repeated fusion can expose computation across calls, library boundaries and interpreter dispatch. Convergence is not a correctness requirement: new contexts can keep arriving, and incompatible transfers or budgets can prevent further fusion.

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
                   fresh homes → Wordcode → handler PE
                                  ▼
                        native fallthrough again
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

If block PE already removed that allocation, this example offers no further win. Compare against **the same LBBV with region PE disabled**, not an interpreter. Count the work removed and the cost of getting there. See the [performance experiment](../history/QIR_PE_REMEDIATION.md#why-recompile-a-fallthrough-path).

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

**Acceptance:** start with standalone `.qasm` and no frontend QIR. Show that interpreter PE produces the version bodies. Compose those bodies, eliminate a previous placement transfer, reallocate, run interpreter PE again and execute the result. Repeat from that result. Check both guard outcomes and the [post-peel transfer](../history/QIR_PE_REMEDIATION.md#82-first-closure-and-the-pre-jump-transfer-c1).
