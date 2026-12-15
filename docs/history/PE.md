# Partial evaluation: the symbolic sibling of each VM

> **Historical design note:** This document describes the earlier Transition-1 Symbolic Stack VM (`vm/sym/*` + `ss_*` handlers), which has been replaced by unified QIR PE ([vm/qir/pe.qz](../../vm/qir/pe.qz)) and Wordcode interpreter PE ([vm/qir/wc_pe.qz](../../vm/qir/wc_pe.qz)). See [QIR_PE.md](../architecture/QIR_PE.md) and [QIR_PE_REMEDIATION.md](QIR_PE_REMEDIATION.md).

Status: superseded by unified QIR PE in [QIR_PE.md](../architecture/QIR_PE.md) (companion to [SPEC.md §7](../architecture/SPEC.md#7-transition-1-scope-allocation--symbolic-stack-vm-partial-evaluation)). The old AST partial evaluator (`boot/lang.qz`), JIT comptime sandbox, and oracle (`boot/oracle.qz`) have been removed.

## 1. The principle

Partial evaluation is evaluation that can carry unknown values. A partial evaluator is an interpreter that
remembers. It runs the program in its head, on real values, and when an operation reaches an unknown value it
emits that operation as code (the residue), using everything it knows at that moment. Then it continues with
the result marked unknown, and runs again as soon as values are known again.

It is not an analysis. Nothing is examined beforehand to be understood. Each operation has one question:
**can it run?** If yes, it runs. If no, it is emitted.

## 2. The tower

The VM is a tower of interpreters. Each level residualizes: it runs what it knows and leaves a residue, and that
residue is the next level's program. Nothing in the tower is "compiling to native code". The last residue is
micro-ops, and running it is a separate choice: the micro-op interpreter, or stencils where the platform allows.

```
AST ──lower──▶ stack wordcode ──▶ register micro-ops ──▶ run by Tier 1 (threaded interpreter)
               stack VM            register VM             or by Tier 0 (stencils: handler bodies
               (wordcode           (micro-op handlers,      with their operands patched in)
                handlers)           one shared ABI:
                                    fp, ip, r0..r7, t0..t2, f0..f7)
```

- **Stack VM.** Each wordcode op has a handler. All handlers share one signature, so the code inside them is
  already register code: micro-ops. The stack VM is generated: each wordcode op is defined as a composition of
  micro-ops, and its handler is those micro-op bodies assembled into one handler. Stack caching and the handler
  shape are already solved by the ISA (register banks `r0..r7`) and the shared ABI. Assembling the handlers from
  micro-ops means the stack VM cannot diverge in semantics from the register VM.
- **Register VM.** Micro-ops are the instruction set of a second VM, which has its own interpreter: the
  threaded micro-op handlers (Tier 1).
- **Running the residue.** Tier 1 interprets micro-ops. Tier 0 (copy-and-patch) runs them as stencils: a stencil
  is a register-VM handler with its operands (holes) filled in, so Tier 0 is the register interpreter partially
  evaluated on a micro-op program, with decoding `ip` gone. Tier 0 is used where the platform allows generating
  executable code. What the compiler world calls "optimized code" is, here, simply the residue: what is left once
  everything known has run.

## 3. The symbolic sibling

Each VM level has a symbolic sibling: the **same** interpreter, with the same handlers, the same state and the
same semantics, where a value is either

- **known**: a real VM value, or
- **unknown**: its value exists only at runtime, in a residual slot.

At level 1 an unknown value lives in the same slot in the residue as in the original code (a stack slot
`t0..t2`, a register `r0..r7`, a local). A known value has no slot until an emitted op needs it, and then it is
materialized there. So level 1 needs no register allocation. Fields that move into slots (7.2) get fresh locals.

Each handler does what the real handler does when its inputs are known. That part is the real handler, never a
reimplementation. When an input is unknown, it emits the operation:

```
ADD:    b = pop; a = pop
        if known(a) and known(b): push(a + b)                     -- the real add, executed
        else: push(unknown(emit(ADD, residue(a), residue(b))))
JF L:   c = pop
        if known(c): take the branch it decides
        else: emit(JF, residue(c)); continue on both paths from the current state
CALL f: f known: enter f and keep evaluating, with whatever is known
        f unknown: emit the call
```

`residue(v)` materializes what the evaluator knows. If `v` is known, it emits `v` as a constant into its slot. If
`v` is unknown, it is already in its slot.

**Known inputs are not enough to run.** Each op in [`vm/spec/bc_spec.qz`](../../vm/spec/bc_spec.qz) / [`vm/gen/semantics.qz`](../../vm/gen/semantics.qz) carries its effect class (`eff`: `""`, `r`, `w`, `a`, `c`, `e`, `W`) as data:

| effect | runs at compile time when its inputs are known and… |
|---|---|
| pure (`""`) | always |
| reads the heap (`r`) | the object's field is known (7.2) |
| writes the heap (`w`) | the path runs once (7.3) and the object's identity has not escaped (7.2) |
| allocates (`a`) | always: a real object on a path that runs once, a virtual object otherwise (7.2) |
| calls (`c`) | the callee is known: the evaluator enters it (or evaluates `pure` builtins via `try_builtin` on `once && RF_MAIN` paths) |
| may error (`e`) | wrapped in `Catch` (`vm_catch_enter`/`vm_catch_restore`): errors on a path that runs once halt compilation (or emit diagnostics in `check_mode`); otherwise the op is emitted |
| world (`W`) | never (§12) |

An op runs when its inputs are known and its effect is allowed on the current path. Otherwise it is emitted.

## 4. Execution in its head: three traces

In each trace, the left column is what the symbolic VM does and the right column is what it emits. Everything
not in the right column happened in its head and leaves no code.

### 4.1 A call with one known argument

```quartz
fun pow(b, e) = if e == 0 then 1 else b * pow(b, e - 1) end
fun g x = pow(x, 3)
```

Evaluating the body of `g`, with `x` unknown (it is `g`'s parameter, held in `r0`):

```
state / step                                      emitted
------------------------------------------------  ----------------------
x = unknown(r0)
call pow(x, 3): pow is known, enter it
  b = unknown(r0), e = 3
  e == 0      → 3 == 0 → false   (ran)
  JF false    → take the else branch   (ran)
  e - 1       → 2                (ran)
  call pow(b, 2): enter
    e == 0 → false; e - 1 → 1   (ran)
    call pow(b, 1): enter
      e == 0 → false; e - 1 → 0 (ran)
      call pow(b, 0): enter
        e == 0 → true            (ran)
        result 1                 (known)
      b * 1: b unknown           →                t1 = mul r0, 1
    b * t1: unknown              →                t2 = mul r0, t1
  b * t2: unknown                →                t3 = mul r0, t2
return t3                        →                ret t3
```

The residue of `g` is three multiplications. The comparisons, the subtractions, the branches and the four calls
ran in the evaluator's head and left nothing. `x * 1` stays, because `x` is unknown: the evaluator emits an
operation on an unknown value, it does not rewrite it.

### 4.2 Writes run in program order; objects are virtual, field by field

```quartz
let t = [n = 0]
t.n = t.n + 5
if dyn then t.n = 9 end          -- dyn is unknown (it comes from the world)
print t.n
```

```
state / step                                      emitted
------------------------------------------------  ----------------------
NEWOBJ on a run-once path: table T, a real
  compile-time object; field n = 0        (ran)
t.n + 5 → 5; field n = 5         (ran: a real write)
JF dyn: dyn unknown              →                jf dyn, L
  then-path (not run once): t.n = 9
    → field n now lives in slot s                 push.i 9; pop.l s
  else-path: field n is still 5
join: field n is 5 on one path and in s on the
  other → materialize 5 into s on the else-path   push.i 5; pop.l s
  → field n is unknown, in slot s
print t.n: field n is in s       →                L: push.l s; io.print
```

The first write happened at compile time. After the branch on `dyn`, `t.n` is unknown, but it lives in a slot:
the residue never builds or reads a table, because no code needed `T` itself, only its field (§7.2).

### 4.3 A loop with an unknown condition (level 1)

```quartz
fun count(i, n) = if i < n then count(i + 1, n) else i end
count(0, m)                      -- m unknown
```

```
state / step                                      emitted
------------------------------------------------  ----------------------
call count(0, m): enter count; snapshot at the
  entry (state, residue position)
  entry state: i = 0, n = unknown(m)
i < n: n unknown                 →                (lt 0, m; jf …)
  then-path: count(i + 1, n) → i + 1 = 1: a
    re-entry through residual control (i < n was
    unknown), so the entry is a header (§6);
    i was 0, now 1 → state differs
  generalize the header state: i unknown
  restore the snapshot: drop the residue and the
    symbolic state since the header
re-enter with i unknown: materialize 0 into i     push.i 0; pop.r i
L: i < n: unknown                →                L: lt i, m; jf E
  then-path: i + 1, back to the header: i
    unknown, n unchanged → fits the header state  add i, 1; jmp L
  else-path: return i            →                E: ret i
```

The recursion becomes one loop. The first evaluation, with `i = 0`, is discarded, because the state at the back
edge did not fit the header state (§6). Level 1 could also keep it as a peeled first iteration without
speculating; the design chooses a single generalized loop.

## 5. Why there are no optimization passes

("Optimized code" is the old name for what this design calls the residue.) An optimization pass looks at code
that has not run, and tries to predict what running it would do: which values
are constant, which branches are dead, which calls are worth inlining. It needs analyses to make those
predictions, recognizers to find the patterns, heuristics and caps to limit the damage, and an order between
passes that interact. Every one of those is an approximation of running the program.

The symbolic VM does not predict. It runs, and what it learns by running is exact. Every classic optimization is
a moment in the traces above:

| What a compiler would call it | Where it happens in the traces |
|---|---|
| constant folding | `e - 1 → 2` ran (4.1) |
| constant propagation | `e` holds 3, then 2, then 1: the values are in the evaluator's state (4.1) |
| dead branch elimination | `JF false` took its branch; the other was never visited (4.1) |
| inlining | `call pow` entered `pow` and kept evaluating (4.1) |
| specialization on arguments | `pow(x, 3)` left only what depends on `x` (4.1) |
| loop unrolling | the recursion on a known `e` ran out completely (4.1) |
| executing initialization at compile time | the table and its first write happened at compile time (4.2) |
| scalar replacement / escape analysis | `t.n` lives in a slot and no table reaches the residue, because only its field was needed (4.2, 7.2) |
| loop generalization / widening | `i` differs at the loop header, so it becomes unknown and the body is evaluated again (4.3) |

None of these is built. They are the same thing: a handler with known inputs runs. That is why partial
evaluation is the central mechanism, and why it is small. It is the interpreter that already exists, generated a
second time with an emit path. There is nothing to tune, no pass order, no cap, and no pattern that a recognizer
could miss.

What partial evaluation does not do: anything about operations on unknown values. `x * 1` in 4.1 stays. The
residue contains exactly the operations that could not run.

## 6. Remembering where paths meet

The only extra state is at the points where paths join. Each level has its own policy there, because each level
has its own source of knowledge (§8).

**Level 1: one residue.** Level 1 never makes versions: what differs between paths depends on which way a runtime
condition goes, which is a runtime fact.
- **Forward joins** (after a branch on an unknown condition): values and fields that differ become unknown. A
  value known on one incoming path is materialized into its slot on that path (4.2). The code after the join is
  emitted once.
- **Statically decided repetition keeps executing.** A loop whose condition is known at every iteration, or a
  recursion decided by known values at every step, simply runs in the head: `pow(x, 3)` → `pow(x, 2)` →
  `pow(x, 1)` → `pow(x, 0)` unrolls (4.1). Nothing is generalized. If such repetition never ends, compilation
  never ends (§11).
- **A residual cycle closes at a header.** A loop header or function entry acts as a header only for a back edge
  or re-entry reached **through residual control flow**, that is, after crossing a branch on an unknown condition
  since the header. That is the case in `count` (4.3), where the recursion passes through `i < n` with `n`
  unknown. On entry the evaluator takes a snapshot, holding the symbolic state (slots, fields, escape flags,
  materializations) and the residue position. When a back edge arrives with a state that fits the header state,
  it emits the jump back. When it does not fit, the header state
  is generalized (what differs becomes unknown), the snapshot is restored, and the body is evaluated again from
  the generalized state (4.3). Restoring the snapshot undoes everything done since the header: residue, field
  slots, escape flags, materializations, emitted errors.
- **Termination**: generalization only turns known into unknown, and the state compared at a header is finite
  (6.1). So the evaluation of a loop restarts a finite number of times.

**Level 2: versions, at most 255 per block.** Level 2 runs lazily with runtime facts. Code at a join point is
emitted once per state that execution actually reaches, as a version, and is never regenerated. A state that
matches an existing version jumps to it. A state that does not match makes a new version. Each block gets at most
255 versions. Past that, the state is widened to generic and the generic version is used, as the LBBV does today
(`CAP = 255`, `widen_generic` in `vm/jit/`).

### 6.1 The state compared at a header is finite

- the slots: `t0..t2`, `r0..r7`, the locals;
- the fields of objects that existed before the loop;
- objects allocated inside the loop, identified by their allocation site (`pc` and call context). An object
  allocated in the loop that is still referenced at the back edge has its identity materialized (it escapes,
  7.2), so the header state never holds a growing set of virtual objects;
- recursive contexts: a function entry is a header like a loop's when it is re-entered through residual control
  flow, and a re-entry with a differing state generalizes there. Statically decided recursion is not a header (§6).

The rule for objects allocated in a loop is the simplest one that keeps the state finite. It can be refined once
tests show it costs something.

## 7. What is known

Three pieces of state say what the evaluator knows: `known` on each value, the fields of each object, and
`once` on the path. Every handler tests them, and they change in exactly the places listed here. All three are
evaluator state, so they are forked and joined with the path.

> **Implementation note (`vm/sym/{ctx,state,ops,merge,emit,unit}.qz`):** The C-like sketches in §7.2–§7.3 are conceptual pseudocode. In the actual implementation, symbolic words live in `Val` via `SYM_TAG_U` (`0x7FFC`, including `SYM_U_FAC(loc, fac)` for `UF_POISON`/`UFact` propagation in `quartz check` and `obs.qz`) and `SYM_TAG_V` (`0x7FFD`), path state lives in `St` (`regs[11]`, `slots`, `once`, `oid`/`OidEntry`, `epoch`, `recs`), objects use `Rec` (`RK_TABLE`, `RK_GROW`, `RK_CLO`), materialization/escaping uses `mat_rec` and `escape_real`, loop headers use `Hdr`, and residual entries use `RF_MAIN`, `RF_SPEC`, and `RF_GENERIC`.

### 7.1 `known`, on each value

A value (`Sym`) is known (it holds a real VM value) or unknown (its value exists only at runtime, in a residual
slot; §3).

It is unknown when it comes from:
- an input nobody knows yet. When the evaluator enters a function body to emit it, the parameters are unknown:
  `s->loc[i] = unknown(param_slot(i))`;
- the result of an emitted operation: `unknown(emit(...))`;
- a field that lives in a slot, or a field of an object whose identity escaped (7.2).

At a join, a value that differs between the incoming paths becomes unknown (§6).

### 7.2 Objects are virtual, field by field

Knowledge about an object is not all or nothing. For each object it knows, the evaluator's state holds:
- each **field** as its own value: known, or unknown and living in a residual slot;
- whether the object's **identity** has escaped.

**Where objects come from.** On a path that runs once (7.3), `NEWOBJ` builds a real compile-time object, and its
fields are mirrored in the state. On a path that does not run once (an emitted loop or function body, a branch
on an unknown condition), every runtime execution must create a fresh object, so `NEWOBJ` builds a **virtual**
object: it exists only in the evaluator's state.

**Fields are used directly.** As long as the identity has not escaped, reads and writes go to the field:

```c
static void sym_GETF(SymVM* s, uint32_t sym) {
  Sym o = spop(s);
  Obj* x = obj_of(s, o);                          // the evaluator's record for o, or null if o is unknown
  if (x && !x->escaped) { spush(s, field(x, sym)); return; }      // known value, or unknown(its slot)
  spush(s, unknown(emit(s, BC_GETF, residue(s, o), sym)));
}

static void sym_SETF(SymVM* s, uint32_t sym) {
  Sym v = spop(s), o = spop(s);
  Obj* x = obj_of(s, o);
  if (x && !x->escaped) {
    if (s->once && v.known) {                     // run-once path: the write happens now
      set_field(x, sym, v);
      if (x->real) vm_setf(x->real, sym, v.v);    // a real compile-time object: the heap is written too
    } else {
      set_field(x, sym, unknown(emit_store_slot(s, field_slot(x, sym), residue(s, v))));   // the field lives in a slot
    }
    return;
  }
  emit(s, BC_SETF, residue(s, o), residue(s, v), sym);
}
```

A field the residue touches therefore lives in a slot (a local), and no table is built or read for it (4.2).

Heap ops always go through the object's record (`obj_of`), real objects included. A real compile-time object
whose field moved into a slot still has a known reference, but its heap field is stale: reading the heap there
would be wrong. A path that has no record at all skips the lookup with one test.

**The identity escapes** when a reference to the object reaches code the evaluator cannot see:
- an argument to an unknown callee, or to a world builtin (§12);
- a store into another object whose identity escaped, or into a global;
- a return to an unknown caller;
- an identity comparison;
- any other use of the reference itself, other than the field access above.

Only then is the box needed, and `residue` materializes it:

```c
static uint32_t residue_obj(SymVM* s, Obj* x) {
  if (x->escaped) return x->res;
  uint32_t r = x->real ? emit_const(s, x->real) : emit(s, BC_NEWOBJ);     // the compile-time object, or a fresh one
  x->escaped = 1; x->res = r;                                              // identity first: a field that refers back
                                                                           // to x gets r, so cycles end here
  for each field f of x: {                                                 // then every field, known or not
    if (is_obj(f.value)) residue_obj(s, obj_of(s, f.value));               // a reachable object escapes too, even when
                                                                           // no store is emitted for this field
    if (x->real == 0 || !f.value.known) emit_setf(s, r, f.sym, residue(s, f.value));
  }
  for each field f of x: f.value = unknown_field();                        // unknown code may change it from here on
  return r;
}
```

The identity is registered before the fields are walked, so materializing a cyclic graph terminates. Every
object-valued field is walked, including known fields of a real object that need no store: an object reachable
from an escaped one is reachable by unknown code, so it escapes too.

After the escape, every operation on the object is emitted, in program order, because unknown code can read and
write it.

**Unknown code may rebind mutable globals, but not `let` globals.** At an unknown call, every `var` global is
stored if it has a pending value and then forgotten. A `let` global (`gonce`) is written only by its own
definition in main, so a concretely known binding stays known; only the object it holds escapes. This is what
keeps a continuation-threaded guest (SYNTAX.md) specializing after the program has parsed its arguments.
A top-level `var` that no function references is not a global at all: lowering makes it a local of main
(`localize_top_vars` in [`vm/lang/lower.qz`](../../vm/lang/lower.qz)), so it lives in a slot and is never forgotten.

**Scope allocation keeps the region proof's decision.** The region proof ([`GC.md`](../architecture/GC.md)) runs before wordcode emission (`sa_pass` in [`vm/lang/scope_alloc.qz`](../../vm/lang/scope_alloc.qz)) and marks non-escaping allocations `NEWOBJ_S`, `NEWGROW_S`, and `NEWCLO_S0`/`NEWCLO_S1` on a scope stack (`S0`/`S1`) between `SCOPE_ENTER` and `SCOPE_EXIT`. The symbolic evaluator treats an `_S` allocation like `NEWOBJ`: a real GC object on a `once && RF_MAIN` path, or a virtual `Rec` recording `sop` and `scid` otherwise. On `CLS_SCOPE_EXIT`, virtual `Rec`s with `scid == closed` are cleared; if an object's identity escapes earlier, `mat_rec` emits the corresponding `_S`/`_S0`/`_S1` op, and `SCOPE_ENTER`/`SCOPE_EXIT` pass through unchanged. The proof stays valid: partial evaluation only removes allocations or moves their fields into slots, it never makes an object outlive its scope.

**Aliases survive forks and joins.** Values refer to the evaluator's object records, not to copies. A fork
copies the records together, so two values pointing to the same object still point to the same record on each
path. A join merges records, not values: a field that differs between paths becomes unknown, in a slot. An object
that escaped on one path is materialized at the join on the other path, and is escaped after it.

### 7.3 `once`, on the path

A path runs once when it runs exactly once at this point of compile-time execution. It does not run once:
- after a branch on an unknown condition, on both paths it continues;
- inside an emitted loop body;
- inside an emitted function body.

On a path that runs once, known code runs completely: allocations build real compile-time objects, and writes
happen. On a path that does not run once, pure computation still runs, but nothing may happen only once at
compile time for something that happens zero or many times at runtime:
- allocations build virtual objects (7.2);
- writes to fields of objects whose identity has not escaped go to slots (7.2);
- writes to escaped objects, world operations (§12) and errors are emitted.

- **Cleared by a branch on an unknown condition**, on both paths it continues:

```c
static void sym_JF(SymVM* s, int32_t target) {
  Sym c = spop(s);
  if (c.known) { if (is_falsy(c.v)) s->pc = target; return; }
  emit_branch(s, BC_JF, residue(s, c), target);
  s->once = 0;
  push_pending(s, target);                         // the taken path: its state, evaluated later (9.1)
}                                                  // evaluation continues on the fall-through path
```

- **Cleared on entry** to an emitted loop body or an emitted function body.
- **Restored at the join, only if every path reaches it.** `once` goes back to its value before the branch only
  when every path that left the branch arrives at the join normally. If any path can leave instead (a `return`, a
  non-local exit, an error), the code after the join runs only when that path is not taken, so `once` stays
  cleared: in `if dyn then return end; x.a = 5`, the write is emitted. A path that diverges at runtime does not
  count as leaving: a compile-time write after it cannot be observed, and a compile-time error after it means the
  program would not have reached that point anyway. Values and fields that differ become unknown (7.1, 7.2):

```c
static void join(SymVM* s, SymVM* other) {
  for each slot and each field i: if (!same(s->v[i], other->v[i])) s->v[i] = unknown(emit_merge(s, other, i));
  s->once = s->once_before_fork && every_path_arrived(s);
}
```

## 8. The levels: two sources of knowledge

The levels share one semantics and differ in where their knowledge comes from, and therefore in their policy at
joins (§6).

1. **AST to wordcode (`vm/sym/`, default for `quartz emit`, opt-in `--pe` for `quartz run`, `sym_check` in `quartz check`):** The front end lowers the AST to wordcode plainly (with `sa_pass` scope proof). The symbolic stack VM (`vm/sym/` + generated `ss_*` handlers) runs that wordcode with compile-time knowledge: literals, results of known code, known callees and arguments. All of it is the same on every execution, so specializing on it is safe (`pow(x, 3)`: 3 is 3 on every run). Level 1 makes no basic-block versions (§6). Its residue is portable, generic wordcode.
2. **Wordcode to micro-ops (`vm/jit/`, lazy at runtime):** The single-pass LBBV compiler in [`vm/jit/`](../../vm/jit/unit.qz) (including AVX2+FMA loop vectorization in [`vm/jit/vec.qz`](../../vm/jit/vec.qz)) lazily specializes wordcode using runtime tags, shapes (`shape_epoch`), representations, and virtual closures, variadic lists, and tables (`VK_CLO`, `VK_LIST`, `VK_OBJ`, `LOC_VVIEW`), emitting residual micro-ops directly to Tier 0 stencils or Tier 1 threaded handlers (there is no separate Level-3 symbolic register VM). Transition-1 PE also stages the resident runtime prelude at build time ([`vm/prelude/prelude.qz`](../../vm/prelude/prelude.qz) → `build/prelude_gen.h`, see [`vm/prelude/BOUNDARY.md`](../../vm/prelude/BOUNDARY.md)).

Consequences:
- **Wordcode stays the generic ISA.** It never expresses fast paths or variants. The stack VM's handlers are
  compositions of generic micro-ops (§9). Typed paths, shape caching and polymorphism belong to level 2.
- **Specializing on what can change between runs never happens at level 1**, so level 1 never guesses which
  states execution might reach. Generating versions eagerly would be that guess, and laziness exists to avoid it.
- **Level 2 never re-derives what holds for every run.** Level 1 already folded it into the wordcode.

### 8.1 Partial knowledge at level 2

At level 2 a value can be partly known: its value unknown, but its tag (integer, double, table, …) or its shape
known. Knowledge comes from peeking at the value the running program holds when the code is reached, and it is
always protected by an emitted guard:
- the guard checks the tag or shape at runtime. Past the guard, the tag or shape is known on that path, and the
  value itself stays unknown;
- a value that was peeked is never treated as a constant. Only its guarded tag or shape is known, because the
  next execution may hold another value;
- when a guard fails, execution leaves for the version made for the other tag or shape (§6, level 2).

The design of level 2 (which facts to peek, guard placement, versions) is done with level 2.

## 9. Generated, not written

[`vm/gen/semantics.qz`](../../vm/gen/semantics.qz) and [`vm/spec/bc_spec.qz`](../../vm/spec/bc_spec.qz) are the single source of truth. The micro-op templates are the primitive semantics, and each wordcode op is a composition of micro-ops. From that one source the generator produces:

| Level | Real handler | Symbolic sibling |
|---|---|---|
| Stack VM | `492` concrete `sv_*` direct-threaded handlers (`svm_gen.c`) | `492` `ss_*` siblings + `ss_LEADER` + `ss_EXIT` (`986` total functions), compiled from the same micro-op compositions |
| Register VM | `510` templates → `133,451` Tier-0 stencils (`stencils.bin`, `7,996,247` bytes) and Tier-1 threaded handlers (`st_int_*.c`, `st_vec_int.c`) | *(Transition 2 is implemented by the LBBV compiler in `vm/jit/` rather than a symbolic register VM)* |

Stack VM execution and Transition-1 partial evaluation cannot drift apart, because both are generated from the same definitions.

### 9.1 The symbolic VM is micro-ops too

A symbolic handler is a decorator around the real handler: it checks that the inputs are known and runs the real
body, or it intercepts and emits. Each of those pieces is a micro-op:
- **known check**: a tag test, like the existing guards. A symbolic value is one machine word: a known value is
  the ordinary `Val`, and unknown is a reserved tag ("unknown, lives in residual slot *n*");
- **real body**: the composition the real handler is made of, unchanged, because known values are real `Val`s;
- **emit**: a call into the emitter runtime, like the existing `CALL_C` and `vm_*` calls.

```
sym ADD_S at depth 2:   if KNOWN(t0) && KNOWN(t1): <ADD_S composition on t0, t1>      -- ran
                        else: t0 = emit(BC_ADD_S, residue(t0), residue(t1))           -- emitted
                        NEXT
```

So the symbolic handlers are generated exactly like the real stack VM handlers: micro-op compositions from
`semantics.qz`, with the same signature (`fp, ip, r0..r7, t0..t2` hold symbolic words). There is no hand-written
symbolic VM. What remains hand-written is the small runtime the emit path calls: the emitter, snapshots and
restores (§6), joins, object records (7.2), and the list of paths still to evaluate after a fork. That cold
state is reached through TLS, like `g_vm`. Emitting, forks and joins touch it, and so do heap ops, which consult
the object records (7.2). Arithmetic, locals and branches on known values do not.

A virtual object (7.2) is a second reserved tag, "virtual object *n*", whose payload indexes the evaluator's
object records. `GETF` and `SETF` test the tag and go to the record. Any other use of the value is a use of the
reference itself, so the object escapes and is materialized first (7.2). A real compile-time object stays an
ordinary pointer, and its record is found by lookup. Neither reserved tag reaches the heap or the residue:
`residue` materializes before anything is emitted.

### 9.2 Futamura all the way down

Conceptually, the tower uses micro-ops to partially evaluate interpreters:
- Tier 0 (copy-and-patch) is the register interpreter partially evaluated on a micro-op program (§2), Futamura's first projection;
- the LBBV partially evaluates programs over the register VM with runtime facts.

In the current codebase, `svm_thread_sym` ([`vm/exec/svm.qz`](../../vm/exec/svm.qz)) threads wordcode into `SymCode` (`svm_sym_fn[492]` + `svm_sym_leader` + `svm_sym_exit`), which `vm/sym/` executes directly on Tier 1 `vm_dispatch` (the symbolic VM itself is not currently run through LBBV versioning):
- **Threading is the specialization key.** Before *P*'s wordcode is evaluated, it is threaded, as the real stack
  VM's loader does it: each instruction becomes its symbolic handler with its operands. The wordcode location is
  then a code position, not a value in a register. Copy-and-patch on that threaded sequence removes the symbolic
  interpreter's dispatch, as Tier 0 removes the register interpreter's. Versioning on knownness alone would not
  do this: the LBBV never versions on values, and `ip` is a value.
- **Known checks become versions.** BBV boundaries are the branches, and each known check is a branch. So the
  LBBV versions the symbolic VM's handlers on the knownness of the registers, lazily, for the patterns evaluation
  reaches. An op whose inputs are always known gets a version that is the real body with no check left. An op
  whose inputs are never known gets a version that is pure emission. Mixed cases get both, behind a guard.
- **What is versioned is the tag**, known or unknown (plus the types of known values), never the known value
  itself. The same op evaluated many times in the head sees different known values, and a peeked value is never
  a constant (8.1).
- **No circularity.** The register VM's interpreter (Tier 1) runs any micro-op program, the symbolic VM
  included, and Tier 0 removes its dispatch without the LBBV. The LBBV only adds versions on runtime facts.
- **Tier 0 where the platform allows it.** Copy-and-patch is used wherever the platform permits generating
  executable code, and can be turned off where it does not (an iPad, for instance). Then the symbolic VM runs on
  the LBBV and Tier 1: the LBBV still versions away the known checks, threading still makes the wordcode location
  a code position, and the threaded micro-op interpreter runs the result. Level 1 stays fast without Tier 0.

Runtime specialization therefore has two uses:
- it specializes **the user program** on runtime tags and shapes (level 2);
- it specializes **the evaluator** on known versus unknown, while the evaluator runs level 1.

The second does not break level 1's "no versions" rule (§6). The evaluator's own residue gets versions, and its
output remains one generic wordcode residue.

The result: the LBBV residualizing the symbolic VM while it evaluates a threaded program *P* yields residual
micro-ops, run by Tier 1 or Tier 0, that, given *P*'s compile-time knowledge, emit *P*'s residue (*P*'s
generating extension). Compile-time evaluation of code that is always known runs close to the speed of the real
program, and code that is always unknown becomes a straight emitter. Known code runs on the real VM, through the
same tiers as any program, without a sandbox, because what the real VM runs is the symbolic VM, whose own rules
(known checks, `once`, effect classes, the world) govern every effect.

## 10. Correctness

Correctness comes from the design and from expected results, not from comparing against an oracle. There is one compiler and one semantics (`boot/oracle.qz` was removed). Every test in [`tests/`](../../tests/run.sh) (`31` `.qasm`, `113` `t*.qz`, `3` `tests/check/*.qz`) and [`tests/pe/`](../../tests/pe/run.sh) (`9` `.qz`) states what it expects:

- `.expect`: the program's output;
- `.emit`: substrings the residue must contain, and `!`-prefixed ones it must not;
- `.roundtrip`: `qvm` on the emitted `.qasm` must print the `.expect` too.

## 11. Consequences

- Known code runs in the symbolic VM on Tier 1 `vm_dispatch`, bounded by `--pe-budget=N` (default `8` for `run`, `aot` and `emit`, `-1` unlimited on request, capped at `8192` in `quartz check`). Inlining is bounded by the compiler's own native stack: each PE run reserves a slice below its starting frame (a quarter of `RLIMIT_STACK`, clamped to 256 KiB–2 MiB, about 180 nested inlines), and `stack_low` turns further calls into residual calls. When either limit is hit, the evaluator widens loops and recursions cleanly (`budget_trip`) rather than hanging or overflowing.
- Objects built on a run-once path are real objects in the VM heap. Those whose identity escapes into the residue
  are part of the program's initial heap. Writes on a run-once path are not rolled back, so frames and loop headers
  that have already mutated real compile-time objects are never restarted or rewound and instead widen at the
  re-entry or back-edge point.
- Objects are virtual, field by field (7.2). A field the residue needs lives in a slot. The box is built, or the
  compile-time object referenced, only when the object's identity escapes. From then on, operations on it are
  emitted in program order.

## 12. The world, and known objects in `.qasm`

- **Interfacing with the world is unknown.** I/O (`print`, files, FFI, actors) is always emitted, even with known
  arguments, as in 4.2. Its inputs may be known, but the world it acts on is not. Compiling, and `quartz emit`,
  never perform the program's output. Input from the world (`@.args` and its alias `@.sys.args`, files, time) is unknown at
  compile time and read when the program runs, also in an AOT `.qbin`.
- **Known objects are written into `.qasm`.** Level 1's residue refers to objects in the compile-time heap
  (tables, grows, strings, closures, and the graph they form). `asm_dump` (`quartz emit`) serializes those objects into the `.qasm` file via `data <name> = table ()` / `grow` / `clo` / `path` and `set.field` / `set.meta` / `set.grow` / `set.upv`, and `qvm` rebuilds them inside `with_immortal`, so a program written by `quartz emit` and run by `qvm` behaves identically to the same program compiled and run in one process.

## 13. Acceptance tests

In [`tests/pe/`](../../tests/pe/run.sh), run by `./tests/pe/run.sh` (14 passed, 0 failed checks). Each test has a `.expect` (output); `.emit` lists required and `!`-forbidden substrings in `quartz emit`; `.roundtrip` checks that `qvm` on the emitted `.qasm` prints `.expect`; `.emitflags` gives extra `emit` arguments (`p01` and `p14` use `--pe-budget=-1` to test full compile-time execution). Unknown values come from the world (`@.args`), the source of unknowns in a closed program (§12). (Static symbolic checking via `sym_check` / `SYM_U_FAC` / `UF_POISON` is additionally covered in [`tests/check/`](../../tests/run.sh) `c01`..`c03`.)

| test | checks |
|---|---|
| `p01_alloc_loop_runs` | `run 1000`, which builds tables, runs at compile time and leaves only `499500` |
| `p02_specialize_pow` | `pow(x, 3)` specializes and unrolls to multiplications with no `pow` call (4.1) |
| `p03_known_writes_in_order` | `Dog@get = Dog` runs in order before the method calls, which fold away |
| `p04_write_then_world` | 4.2: the first write happens at compile time; after the world-dependent branch `t.n` lives in a slot with no table allocated |
| `p05_read_after_world_write` | after a world-dependent write, `x.a` lives in a slot; `x` is never built (7.2) |
| `p06_write_after_escape` | once `x`'s identity escapes (into the world), a later known write and read on it are emitted, in order (7.2) |
| `p07_print_known` | `print` with a known argument stays in the residue |
| `p08_world_input_unknown` | `@.args.len` is read when the program runs (`LOC_HEAP`), not folded to the compile run's arguments |
| `p09_known_objects_in_qasm` | known objects (`string`, the type `dbl`) serialize as `data` / `set.*` in `.qasm` and roundtrip through `qvm` |
| `p10_abandoned_inline_heap_write` | an inline abandoned at the budget does not leave its heap writes in the initial heap |
| `p11_tail_ctor_ret_count` | a function ending in a tail call to a type constructor returns its value (`snrets` stays `1`) |
| `p12_sys_args_unknown` | `@.sys.args.len` is read when the program runs, like `@.args` |
| `p13_let_global_survives_unknown_call` | after an unknown call, a `let` global stays known and the continuation-threaded guest still collapses to `tailcall step__s1` |
| `p14_deep_known_recursion_folds` | 150 nested calls on a known argument fold to one constant: recursion is bounded by the native stack guard, not a fixed depth |
