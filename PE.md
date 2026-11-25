# Partial evaluation: the symbolic sibling of each VM

Status: design. It replaces the current partial evaluation: the fact lattice, `attempt` and `run_thunk` in
`boot/lang.qz`, the LBBV and `jit_comptime` with its sandbox in `boot/jit.qz`, and the oracle (`boot/oracle.qz`).

## 1. The principle

Partial evaluation is evaluation that can carry unknown values. A partial evaluator is an interpreter that
remembers. It runs the program in its head, on real values, and when an operation reaches an unknown value it
emits that operation as code (the residue), using everything it knows at that moment. Then it continues with
the result marked unknown, and runs again as soon as values are known again.

It is not an analysis. Nothing is examined beforehand to be understood. Each operation has one question:
**can it run?** If yes, it runs. If no, it is emitted.

## 2. The tower

The VM is a tower of interpreters. Each level's residue is the next level's program.

```
AST ──lower──▶ stack wordcode ──▶ register micro-ops ──▶ native code
               stack VM            register VM            stencils
               (wordcode           (micro-op handlers,    (handler bodies with
                handlers)           one shared ABI:        their operands patched in)
                                    fp, ip, r0..r7, t0..t2, f0..f7)
```

- **Stack VM.** Each wordcode op has a handler. All handlers share one signature, so the code inside them is
  already register code: micro-ops. The stack VM is generated: each wordcode op is defined as a composition of
  micro-ops, and its handler is those micro-op bodies assembled into one handler. Stack caching and the handler
  shape are already solved by the ISA (register banks `r0..r7`) and the shared ABI. Assembling the handlers from
  micro-ops means the stack VM cannot diverge in semantics from the register VM.
- **Register VM.** Micro-ops are the instruction set of a second VM, which has its own interpreter: the
  threaded micro-op handlers (Tier 1).
- **Native code.** A stencil is a register-VM handler with its operands (holes) filled in. Tier 0
  (copy-and-patch) is the register interpreter partially evaluated on a micro-op program: decoding `ip` is known,
  so it disappears.

## 3. The symbolic sibling

Each VM level has a symbolic sibling: the **same** interpreter, with the same handlers, the same state and the
same semantics, where a value is either

- **known**: a real VM value, or
- **unknown**: a reference to code already emitted.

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

`residue(v)` materializes what the evaluator knows. If `v` is known, it emits `v` as a constant. If `v` is
unknown, it is the reference to the code already emitted for it.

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

### 4.2 Writes run in program order, until something unknown touches the object

```quartz
let t = [n = 0]
t.n = t.n + 5
if dyn then t.n = 9 end          -- dyn is unknown
print t.n
```

```
state / step                                      emitted
------------------------------------------------  ----------------------
NEWOBJ: build table T in the heap (ran)
t = T (known), T.n = 0
t.n + 5 → 5; T.n = 5             (ran: a real write)
JF dyn: dyn unknown              →                jf dyn, L
  then-path: t.n = 9; T reaches emitted code      setf T.n, 9
             → T is unknown from here
join: T is known on one path, emitted-to on the other → T unknown
print t.n: T unknown             →                L: getf T.n; print
```

The residue embeds the real table `T`, already holding `n = 5`: the first write happened at compile time. After
the branch on `dyn`, the read of `T.n` is emitted, because at runtime the emitted write may run before it.

### 4.3 A loop with an unknown condition

```quartz
fun count(i, n) = if i < n then count(i + 1, n) else i end
count(0, m)                      -- m unknown
```

```
state / step                                      emitted
------------------------------------------------  ----------------------
call count(0, m): enter, i = 0, n = unknown(m)
i < n: n unknown                 →                L: lt i, m; jf → E
  then-path: call count(i + 1, n): back to count's entry
  join at count's entry: i was 0, now 1 → differs → i unknown
  n is the same unknown on both paths → stays as is
  i + 1: i unknown               →                add i, 1; jmp L
  else-path: return i            →                E: ret i
```

The recursion becomes one loop. `i` is unknown because it changes around the loop under a condition the
evaluator cannot decide (§6).

## 5. Why there are no optimization passes

An optimization pass looks at code that has not run, and tries to predict what running it would do: which values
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
| executing initialization at compile time | the table and its first write exist before the program starts (4.2) |
| loop generalization / widening | `i` differs at the join, so it is unknown (4.3) |

None of these is built. They are the same thing: a handler with known inputs runs. That is why partial
evaluation is the central mechanism, and why it is small. It is the interpreter that already exists, generated a
second time with an emit path. There is nothing to tune, no pass order, no cap, and no pattern that a recognizer
could miss.

What partial evaluation does not do: anything about operations on unknown values. `x * 1` in 4.1 stays. The
residue contains exactly the operations that could not run.

## 6. Remembering where paths meet

The only extra state is at the points where paths join: after a branch on an unknown condition, and at a loop
head or function entry reached again. A value that is the same on every incoming path stays known. A value that
differs becomes unknown (4.2, 4.3). An argument passed along unchanged stays known. This is what the LBBV's
back-edge materialization already does. It is evaluation state, not an analysis.

## 7. What is known: the three bits

Three pieces of state say what the evaluator knows. Every handler tests them, and they change in exactly the
places listed here.

### 7.1 `known`, on each value

A value (`Sym`) is known (it holds a real VM value) or unknown (it holds a reference to emitted code).

It is unknown when it comes from:
- an input nobody knows yet. When the evaluator enters a function body to emit it, the parameters are unknown:
  `s->loc[i] = unknown(param_slot(i))`;
- the result of an emitted operation: `unknown(emit(...))`;
- a read from something unknown (7.2).

At a join, a value that differs between the incoming paths becomes unknown (7.3).

### 7.2 `OF_RESIDUAL`, on each object

Objects are real VM objects in the heap, and several values can point to the same one, so the bit lives in the
object's header.

It is set by `residue`. Once a reference to an object is materialized into emitted code, that code can read or
write the object at runtime. From then on its contents are unknown, and so are the contents of every object
reachable from it:

```c
static uint32_t residue(SymVM* s, Sym x) {
  if (!x.known) return x.res;
  if (is_ptr(x.v)) mark_residual(x.v);           // the object and everything it reaches
  return emit(s, BC_PUSH_K, add_const(s, x.v));
}
```

Handlers that look inside an object test it:

```c
static void sym_GETF(SymVM* s, uint32_t sym) {
  Sym o = spop(s);
  if (o.known && !is_residual(o.v)) { spush(s, known(vm_getf(o.v, sym))); return; }   // read now
  spush(s, unknown(emit(s, BC_GETF, residue(s, o), sym)));
}
```

### 7.3 `undecided`, on the path

A path is decided when it runs no matter what happens at runtime. It is undecided when it runs only if a runtime
condition holds. On an undecided path, pure computation still runs, but a write, or an error, cannot happen at
compile time: at runtime the path might not run.

- **Set by a branch on an unknown condition**, on both paths it continues:

```c
static void sym_JF(SymVM* s, int32_t target) {
  Sym c = spop(s);
  if (c.known) { if (is_falsy(c.v)) s->pc = target; return; }
  emit_branch(s, BC_JF, residue(s, c), target);
  SymVM taken = fork(s); taken.pc = target;
  taken.undecided = 1; s->undecided = 1;
  run_path(&taken);
}
```

- **Tested by every write.** A write runs at compile time only on a decided path, into an object whose contents
  are known. Otherwise it is emitted, and `residue` marks the object residual (as in 4.2):

```c
static void sym_SETF(SymVM* s, uint32_t sym) {
  Sym v = spop(s), o = spop(s);
  if (o.known && !is_residual(o.v) && v.known && !s->undecided) {
    vm_setf(o.v, sym, v.v);                       // a real write, at compile time
    return;
  }
  emit(s, BC_SETF, residue(s, o), residue(s, v), sym);
}
```

- **Restored at the join.** After the paths meet, the code runs either way, so `undecided` goes back to its
  value before the branch. Values that differ become unknown (7.1):

```c
static void join(SymVM* s, SymVM* other) {
  for each slot i: if (!same(s->slot[i], other->slot[i])) s->slot[i] = unknown(emit_merge(s, other, i));
  s->undecided = s->undecided_before_fork;
}
```

One simplification: on an undecided path, every write to a known object is emitted, even to an object created on
that same path. Telling the two apart would need each object to record when it was created relative to the
branch. It only costs compile-time computation inside objects built in a branch.

## 8. The levels

1. **AST to wordcode.** The front end lowers the AST to wordcode plainly. The symbolic stack VM runs that
   wordcode with what is known at compile time and emits residual wordcode. The front end does no partial
   evaluation of its own.
2. **Wordcode to micro-ops (lazy, at runtime).** The same symbolic stack VM runs lazily, when execution reaches
   code, with runtime facts: values, types and shapes that exist only once the program runs. It emits register
   micro-ops for what is still unknown. This is the LBBV's job, stated simply.
3. **Micro-ops to native code.** The symbolic register VM runs micro-ops in its head and emits residual
   micro-ops, or stencils for Tier 0, for what is unknown.

## 9. Generated, not written

`gen/semantics.qz` is the single source of truth. The micro-op templates are the only primitive semantics, and
each wordcode op is a composition of micro-ops. From that one source the generator produces, for each level, the
real handler (execution) and its symbolic sibling (partial execution):

| | real handler | symbolic sibling |
|---|---|---|
| stack VM | the op's micro-op bodies assembled into one handler | runs that composition when its inputs are known, emits the wordcode op otherwise |
| register VM | the micro-op handler (Tier 1); its stencil, with holes (Tier 0) | runs the micro-op when its inputs are known, emits it otherwise |

Execution and partial execution cannot drift apart, because they are the same definition.

Today only the register VM is generated. The stack VM has no handlers: its semantics are spread across the
runtime functions (`vm_prim2`, `vm_getf_m`, …), the LBBV's `compile` cases and the hand-written oracle. Making
the wordcode ops compositions of micro-ops in `semantics.qz` is the first piece of work.

## 10. Correctness

Correctness comes from the design and from expected results, not from comparing implementations. There is one
compiler and one semantics, so the hand-written oracle (`boot/oracle.qz`) and the differential harness that
compares every mode against it go away. Every test states what it expects:

- `.expect`: the program's output;
- `.emit`: lines the residue must contain.

Tests that have no `.expect` today, because they rely on the oracle's output, get one.

## 11. Consequences

- Known code runs at full speed with no cap. If known code diverges, compilation diverges.
- Objects built by known code live in the VM heap. The compile-time heap becomes the program's initial heap, and
  residual code refers to those objects (4.2). Nothing is rolled back.
- An object becomes residual when a reference to it, or to an object it is reachable from, reaches emitted
  code (7.2). From then on, operations on it are emitted, because emitted code runs before later operations and
  order must hold (4.2).

## 12. The world, and known objects in `.qasm`

- **Interfacing with the world is unknown.** I/O (`print`, files, FFI, actors) is always emitted, even with known
  arguments, as in 4.2. Its inputs may be known, but the world it acts on is not. Compiling, and `quartz emit`,
  never perform the program's output.
- **Known objects are written into `.qasm`.** Level 1's residue refers to objects in the compile-time heap
  (tables, grows, strings, closures, and the graph they form). `quartz emit` writes those objects into the `.qasm`
  file as data, and loading the file rebuilds them, so a program written by `quartz emit` and run by `qvm`
  behaves exactly like the same program compiled and run in one process. Today's
  `nil -- [[comptime: <table>]]` in `dump_const` goes away.

## 13. Acceptance tests

In `tests/pe/`, run by `tests/pe/run.sh` (no oracle, §10). Each test has a `.expect` (output). A `.emit` lists
substrings the residue must contain, and `!`-prefixed ones it must not. A `.roundtrip` marker means `qvm` on the
emitted `.qasm` must print the `.expect` too. Unknown values come from the world (`@.args`), the only source of
unknowns in a closed program (§12).

These fail with today's compiler, for the reason given:

| test | checks | today |
|---|---|---|
| `p01_alloc_loop_runs` | `run 1000`, which builds tables, leaves only `499500` | `run` is called and allocates |
| `p02_specialize_pow` | `pow(x, 3)` leaves the multiplications, no call (4.1) | `pow` is called |
| `p03_known_writes_in_order` | `Dog@get = Dog` runs before the method calls, which run too | runtime method lookups |
| `p04_write_then_world` | 4.2: the table and its first write exist at compile time, the read after the world-dependent branch is emitted | the table is built at runtime |
| `p08_world_input_unknown` | `@.args.len` is read when the program runs | folded to the compile run's arguments |
| `p09_known_objects_in_qasm` | known objects (`string`, the type `dbl`) are written into `.qasm` | written as `nil`; `qvm` fails |

These pass today, because today's compiler emits every write and every `print`. They keep the new evaluator from
breaking order and I/O once known code runs:

| test | checks |
|---|---|
| `p05_read_after_world_write` | after a world-dependent write, the read is emitted |
| `p06_write_after_world_write` | a known write after a world-dependent write is emitted, in order |
| `p07_print_known` | `print` with a known argument stays in the residue |
