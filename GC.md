# Memory model: Goose regions + Micro-Immix heap

Status: design. It replaces SPEC §11 (non-moving Immix) once implemented.

## 1. Idea

Goose is fast because **every value is born in the scope that owns it**: memory is a set of bump-allocated
regions, and freeing a scope costs a single store. QuartzVM adopts the same model. The compiler decides
where each object should be born; the runtime only has to catch what the compiler could not prove.

- **Regions.** Each function and loop body that allocates owns a region. A region is a bump cursor over
  32 KiB slabs, freed all at once. A loop back-edge resets its region with one store, so the same slab
  stays hot in L1.
- **Destinations.** A function builds its return value directly in the caller's destination region.
  Values stored into a container are built at the container's depth.
- **Heap `H`.** Long-lived and unanalyzable data live in a small non-moving Immix heap with a mark-region
  collector (the "Micro-GC"). Only `H` is ever traced and swept.
- **Safety net.** A write barrier and an assignment guard catch dynamic escapes. An escaping object is
  promoted to `H` **in place**: its slab changes owner. Nothing ever moves, and every raw pointer stays
  valid: C builtins, `REP_PTR`, interior grow pointers, constants baked into code.

The pieces that keep this simple:
- one invariant (`depth(child) <= depth(parent)`);
- objects of a region live only in slabs that region owns;
- promotion changes which list a slab belongs to, and never copies data.

## 2. Depths and storage

| Depth | Name | Holds | Storage | Freed by |
|---|---|---|---|---|
| 0 | **published** | comptime folds, `meta_init` objects, proto constants, template closures, shape constants and metas, const globals | immortal `malloc`, or pinned lines in `H` | never |
| 1 | **heap `H`** | mutable globals, loop-carried state, tail-call arguments, dynamic escapes | `H` blocks (Immix lines) and `H` large objects | Micro-GC |
| 2..254 | **region `R[d]`** | function and loop-iteration objects | slabs and large objects owned by `R[d]` | `RRESET` / `RPOP` |

`D` is the depth of the innermost open region (1 when none is open). Every live value has depth `<= D`.

## 3. Invariants

- **I1 (depth):** `depth(child) <= depth(parent)` for every heap pointer. Published objects therefore
  reach only published objects.
- **I2 (placement):** a slab or large object owned by `R[d]` holds only objects of depth `d`. When an
  object is promoted, its slab or large object moves to `H` with it.
  - Consequence: an `H` block can hold **lodgers**, objects of depth `>= 2` that were neighbours of a
    promoted object. They stay valid for as long as their region lives.
- **I3 (frames):** a variable declared in scope `s` holds values of depth `<= depth(s)`. A variable
  bounded to `H` (§7.4) holds depth `<= 1`.
- **I4 (calls):** a call returns values of depth `<= dest`, where `dest` is the destination the caller
  set (§5.3).

## 4. Data structures (per thread)

```c
typedef struct ObjHeader { uint8_t type, mark, flags, depth; uint32_t aux; } ObjHeader;
enum { OF_LARGE = 1, OF_CT_FRESH = 4 };   /* OF_IMMORTAL disappears: depth == 0 says it                    */

typedef struct Block {                    /* 32 KiB aligned: block_of(p) = p & ~32767                      */
    struct Block *prev, *next;            /* in its owner's list                                           */
    uint8_t  owner;                       /* 1 = H, 2..254 = R[owner]                                      */
    uint8_t  state;                       /* H only: FREE / RECYCLABLE / FULL                              */
    uint8_t  pinned;                      /* 1 if some line holds a published object                       */
    uint8_t  marks[256];                  /* H only: 0 free, 1 marked, 2 published (pinned forever)        */
} Block;                                  /* payload starts at line 3 (offset 384)                         */

typedef struct Large {                    /* prefix of objects > 8 KiB (header has OF_LARGE)               */
    struct Large *prev, *next; uint32_t size; uint8_t owner, pinned;
} Large;

typedef struct Region {
    uint8_t *cur, *limit;                 /* bump cursor; NULL until the first allocation (lazy)           */
    Block   *first;                       /* kept across RRESET                                            */
    Block   *slabs;  Large *larges;       /* everything this region owns                                   */
} Region;

typedef struct AllocState { uint8_t *cur, *limit; uint8_t flags, depth; } AllocState; /* TLS, stencils */

TLS AllocState g_alloc;                   /* the current allocation target: R[depth], or H when depth == 1 */
TLS Region     R[255];                    /* R[2..D]                                                       */
TLS uint8_t    D, skipped;                /* skipped: pushes merged into R[254] (§5.2)                     */
TLS uint8_t    g_dest;                    /* destination passed to the next call (§5.3)                    */
TLS Heap       H;                         /* Immix: blocks, free/recyclable lists, hole cursor, larges     */
TLS Block     *pool;                      /* free slabs, shared by regions and H                           */
```

## 5. Runtime operations

### 5.1 Allocation

The inline fast path stays a bump and compare, with one header store (`ALLOC_TABLE`, `ALLOC_CLOSURE`,
`ALLOC_GROW`):

```c
*(uint64_t*)&o->h = TYPE | (uint64_t)g_alloc.flags << 16 | (uint64_t)g_alloc.depth << 24 | (uint64_t)aux << 32;
```

- `g_alloc.flags` is `0` during normal execution and `OF_CT_FRESH` during `jit_comptime` (where `cur = limit = NULL`, `depth = 0`, and region ops are no-ops, so `ALLOC_*` never clobbers `OF_CT_FRESH`).

The slow path `alloc_at(depth, size)` serves all three kinds of storage:
- **`depth >= 2`:** bump in `R[depth]`. When the slab is full, take one from `pool`. Objects over 8 KiB
  go on `R[depth].larges` with `OF_LARGE`. **It never collects.**
- **`depth == 1`:** Immix in `H`, as today's allocator:
  - small objects go into holes in recyclable blocks;
  - medium objects go into an overflow block;
  - large objects go on `H.larges` with `OF_LARGE`.

  It runs the Micro-GC first when `H` blocks plus `H` large bytes exceed `heap_limit`. Large bytes count
  toward the trigger, which closes today's large-object leak.
- **`depth == 0`:** published allocation (`malloc`'d immortal, with comptime transactions as today).

The C runtime calls `alloc_at` with an explicit depth. Results go at `dest`, buffers at their owner's
depth, and temporaries at `D`.

### 5.2 Regions

```
RPUSH:   if D == 254: skipped++                    // merging into the parent is always safe
         else: D++; R[D] = {0}                     // lazy: no slab until the first allocation
         target = D
RRESET:  if skipped: nothing                       // the loop back-edge; equivalent to RPOP; RPUSH
         else: if first == NULL and slabs != NULL: first = slabs
               give R[D]'s slabs except first back to pool, free its larges,
               g_alloc.cur = R[D].cur = first ? first + 384 : NULL
               g_alloc.limit = R[D].limit = first ? first + 32768 : NULL   // steady state: one store
RPOP:    if skipped: skipped--
         else: give all of R[D]'s slabs back to pool, free its larges; D--
         target = D
```

In debug and audit builds, every slab returned to the pool—and `[first + 384, old_cur)` on `RRESET`—is
filled with `0xDD`, so stale headers read as an invalid type (§10). Every unpinned slab returned to `pool`
has its `marks[0..255]` cleared to `0`.

### 5.3 Targets and destinations

- **`RAT src`** sets the allocation target, where `src` is:
  - `CUR` (= `D`);
  - `HEAP` (= 1);
  - a register holding an int depth, or an object (if `!IS_PTR(v)`, falls back to `CUR`), in which case
    its depth is used.

  The depth is always clamped to `[1, D]` (never `0`: mutating a published object relies on `WB` in §8.3,
  so `g_dest` and `g_alloc.depth` can never accidentally leak depth `0` into unrelated allocations).
  Switching saves `g_alloc` into the old target's record and loads the new one; `RAT` to the current target
  costs nothing.
- **`DEST src`** sets `g_dest` just before a call. `src` takes the same forms as for `RAT` (clamped to
  `[1, D]`).
- **`RDEST r`** is the prologue of a function that uses its destination, before its `RPUSH`. It sets
  `r := clamp(g_dest, 1, D)`. Clamping makes a stale `g_dest` harmless: at worst the value is placed
  shallower than needed, never in a dead region and never at depth 0.
- **Runtime-initiated calls** (`vm_call_meta`, `g_hook_call`, iteration callbacks, builtins calling back
  into the VM) set `g_dest = D` before the call.
- **Target discipline:** the target is `CUR` at every `RPUSH`, `RRESET`, `RPOP`, call, and `RET`, and the
  verifier checks this. So a callee never depends on the incoming target, and a caller finds `CUR` again
  after any call.
- **Tail calls:** a function that makes another call before a `TAILCALL` snapshots `RDEST r_dest` in its
  prologue and emits `DEST r_dest` before `TAILCALL`, preserving the caller's destination across tail calls.
- **Call contract (I4):** a callee returns values of depth `<= dest`. It either allocates them at `DEST`,
  or guards them (`RGUARD`) before `RET`. The generic builtin-call path guards builtin results the same
  way.

### 5.4 Write barrier and assignment guard

```c
WB(o, v):         if (IS_PTR(v) && depth(v) > depth(o))  vm_promote(v, depth(o) == 0 ? 0 : 1);
RGUARD(v, bound): if (IS_PTR(v) && depth(v) > bound)     vm_promote(v, bound == 0 ? 0 : 1);
```

- `vm_promote` is `preserve_all`, so the fast path spills no registers.
- Promotion always goes to `H` (or to published). Depth 1 is shallower than any parent of depth `>= 1`,
  so I1 holds.
- Never promoting into a region `R[d]` is deliberate: a slab moved into a long-lived region would keep its
  dead neighbours alive with no collector to reclaim them.

**Where they apply:**
- **`WB`:** every pointer store into a heap object (`SETF`, `SETU`, grow set and push, table `ext`, shared
  `var` cells, and the C runtime's stores through one macro). Mutable globals act as one object of
  depth 1: `SETG` is `WB(globals, v)`.
- **`RGUARD`:**
  - assignments to a variable declared outside the innermost open region, with the variable's bound;
  - `RET`, `RET_PASS` and multi-returns, with `dest`;
  - tail-call arguments, with `HEAP`;
  - unwinding (§5.6).
- **Elision:** the compiler emits store and guard variants without the check only where §7.5 proves it
  unnecessary.

### 5.5 Promotion and publication

```
vm_promote(p, t):                       // t is 1 (H) or 0 (published); precondition depth(p) > t
  depth(p) = t; push p
  while the worklist is not empty:
    o = pop
    container = (o->flags & OF_LARGE) ? large_of(o) : block_of(o)
    if container.owner >= 2:            // still owned by a region: move it to H, in O(1)
        unlink it from R[owner]; link it into H (blocks as FULL until the next GC, or H.larges)
        // check limit == (uint8_t*)B + 32768 (safe even when cur == limit at slab end!)
        if g_alloc.depth == owner and g_alloc.limit == end(container): g_alloc.cur = g_alloc.limit = NULL
        if R[owner].limit == end(container):                           R[owner].cur = R[owner].limit = NULL
        if R[owner].first == container:                                R[owner].first = NULL
    if t == 0: pin o's lines (marks = 2) or its Large; container.pinned = 1
    for each child c of o: if depth(c) > t: depth(c) = t; push c
```

- The other objects in a moved slab keep their depth and stay valid as lodgers (I2). They die when their
  region would have freed them, and the next Micro-GC reclaims their lines.
- A moved block is `FULL` until a GC computes its line marks, so `H` never allocates over a lodger.
- **Publishing** is `vm_promote(v, 0)`. It runs before the release store that makes `v` reachable from
  shared structure: a proto constant, a shape, or an actor entry.

### 5.6 Unwinding

`NlRec` (`@.scope`) and the top-level handler save `D`, `skipped`, `g_dest`, and the target. Unwinding to a
record does this:
1. `RGUARD` the thrown value, `rec.target` (the return token), and the defers grow to the saved `D`.
2. Restore `skipped = rec.skipped`, then `RPOP` down to the saved `D`.
3. Restore `g_dest` and the target.

### 5.7 Micro-GC (heap `H` only)

```
gc():
  epoch++; in H blocks clear marks 1 → 0 (2 stays pinned)
  roots: data_stack[0 .. fp+extent), registers (mask, rawmask), GcRoots chain, rets[1..nrets-1],
         CallFrame closures, mutable globals (main thread)
  visit(o): skip if depth(o) == 0 or mark == epoch
            mark; if !(o->flags & OF_LARGE) and block_of(o)->owner == 1: mark its lines (keeps lodgers)
            if (o->flags & OF_LARGE) and large_of(o)->owner == 1: mark it
            push o                                           // region objects are traversed, never swept
  sweep H only: blocks → FREE (clear marks, to pool) / RECYCLABLE / FULL; free unmarked, unpinned H larges
  reset H.cur_block and H.over; if g_alloc.depth == 1: g_alloc.cur = g_alloc.limit = NULL
  heap_limit = max(HEAP_MIN, 2 * (used_H_blocks * 32768 + live_H_large_bytes))
```

Region slabs are never marked or swept. Objects in regions are traversed only because they may point
into `H`.

## 6. Bytecode and verifier

| Op | Meaning |
|---|---|
| `RPUSH` / `RRESET` / `RPOP` | Open a region, reset it at a loop back-edge, close it (§5.2). |
| `RAT src` | Set the allocation target (§5.3). |
| `DEST src` | Set the call destination (§5.3). |
| `RDEST r` | Prologue: snapshot the clamped destination (§5.3). |
| `RGUARD r, bound` | Promote `r` if it is deeper than `bound`, where `bound` is `HEAP` or a register (§5.4). |
| store ops | Barriered by default; a no-barrier bit when §7.5 proves the barrier unnecessary. |

**The verifier checks:**
- Regions are balanced on every path, like stack depth.
- `RRESET` only occurs inside a loop.
- `TAILCALL` is preceded by `RPOP` of the function's region (and `DEST r_dest` if `g_dest` was modified).
- The target is `CUR` at every `RPUSH`, `RRESET`, `RPOP`, call, and `RET`.

**The oracle** treats all six region ops as no-ops and allocates everything in `H`. Regions therefore never
change program meaning, and the oracle checks that.

**Tiers:**
- `RRESET`, `RAT` to the same target, and `RPOP` of a region with at most one slab and no larges are
  inline.
- `RGUARD` and `WB` have inline fast paths.
- Everything else calls the runtime.

## 7. Region inference (`lang.qz`)

The inference is one pass over each function's residual AST after `pe_fn`, just before `gen()`. Its
outputs are:
- the target of every allocating node (`N_OBJ`, `N_ARR`, `N_FN` with upvalues, concat, and allocating
  builtins);
- the destination of every call;
- the bound of every variable;
- which functions and loops need a region;
- which stores and guards can drop their check.

**Inference only affects performance. Safety comes from §5.4 and §7.5.**

### 7.1 Depth sources

Within a function the sources are ordered:

```
PUB(0) < HEAP(1) < DEST <= ENTRY < FN < LOOP_1 < LOOP_2 < ...      (loops nested in the function)
OBJ(x) <= ub(x)                                                   (the current depth of object x)
```

- `ENTRY` is `D` at function entry, the depth of the arguments.
- `FN` is the function's region.
- `LOOP_k` is the region of the k-th nested loop.
- Merged regions (past depth 254) only turn `<` into `<=`, and every rule below uses `<=`.

A **region expression** is a set of sources that means their minimum, which `RAT` and `DEST` compute at
runtime. Normalization:
- drop every source that another source in the set dominates;
- `HEAP` absorbs everything except `PUB`;
- sets larger than 2 become `{HEAP}`.

### 7.2 Upper bounds

`ub(e)` is a static upper bound on the depth of `e`'s value. **Upper bounds are permanent, because
promotion only lowers depths.**

| Expression | `ub` |
|---|---|
| constant, scalar | `PUB` |
| allocation | its target |
| variable `v` | `bound(v)` |
| parameter | `ENTRY` |
| field or element read `x.f`, `x[i]` | `ub(x)` (by I1) |
| call | its `dest` (by I4) |

### 7.3 Flow constraints

`e → p` means "`e`'s value flows into place `p`". It requires `target(e) ⊑ bound(p)`, and the constraint
propagates through the allocation sites inside `e` (fields and elements of a constructor, the operands of
a concat). Bounds start at the declaring scope and only decrease, so the fixpoint terminates.

| Construct | Constraint |
|---|---|
| `let v = e` in scope `s` | `bound(v) = s` initially; `e → v` |
| `v = e` | `e → v` |
| `v = e` inside a loop nested within `v`'s scope | additionally `bound(v) ⊑ HEAP` |
| `return e`, tail value | `e → DEST` |
| `break e`, `for` expression result | `e → target(loop)` |
| `x.f = e`, `x[i] = e`, push into `x` | `e → OBJ(x)` |
| a closure capturing `u` | `u → closure` |
| `G = e` (mutable global) | `e → HEAP` |
| tail-call argument | `→ HEAP` |
| call `f(a…)` | `dest(call)` = the call node's own target; arguments follow `f`'s summary (§7.4) |

The loop rule is what stops `var s = init; for … do s = step(s) end` from accumulating ten million dead
states in the function's region. Dead states go to `H`, where the Micro-GC reclaims them, while `step`'s
temporaries are freed on every call.

The tail-call rule exists because the function's region pops before the call. A tail-recursive loop is a
loop whose carried state is its arguments.

### 7.4 Callee summaries

A summary is computed bottom-up over the call graph, iterating to a fixpoint inside recursive cycles.
For each parameter `p_i` it records where `p_i` flows. Values read out of `p_i` count as `p_i` itself, by
I1.

| `p_i` flows to | Caller constraint on argument `a_i` |
|---|---|
| `DEST` | `a_i → dest(call)` |
| `HEAP` (global, tail call, unknown) | `a_i → HEAP` |
| `OBJ(p_j)` | `a_i → OBJ(a_j)` |
| nowhere | none: `a_i` stays in the caller's current region |

Unknown callees add no constraint. If such a callee does make an argument escape, its own `WB` or `RGUARD`
promotes it.

### 7.5 Elision: when a check can be dropped

**Bounds can be trusted; exact depths cannot.** `ub` holds forever, but an object's exact depth can drop
whenever a promotion reaches it. A promotion can reach an object only once that object is stored, passed,
returned, captured or guarded. So an object's exact depth is known only while it is **fresh**: allocated,
and since then held only in the frame's own slots and registers.

| Check | Dropped when |
|---|---|
| `WB(o, v)` | `v` is a scalar or `PUB`; or `o` is fresh with target `T_o`, and `ub(v) ⊑ T_o` statically |
| `RGUARD(e, p)` | `ub(e) ⊑ bound(p)` statically |

- Here "fresh" is the JIT's `fresh` fact, plus "allocated at a target the compiler knows".
- Freshness alone is not enough: a fresh object allocated at `DEST` or `HEAP` is not in the innermost
  region.
- Virtual closures (`K_VCLO` in `jit.qz`): a `K_VCLO` allocated while `target != CUR` either records its
  target depth or materializes eagerly, so delayed materialization after `RAT CUR` never allocates in the
  wrong region.
- Common cases that need no check: constructor initialization (`ALLOC` followed by `SETF` of values built
  for it), stores of constants, and returning values allocated at `DEST`.

### 7.6 Region placement

- A function gets `RPUSH`/`RPOP` only if some allocation targets `FN`.
- A loop gets `RPUSH` before it, `RRESET` on its back-edge and `RPOP` on every exit, only if some
  allocation targets its `LOOP_k`.
- A function snapshots `RDEST` only if some target, bound, `RGUARD`, or `TAILCALL` (after an earlier call)
  mentions `DEST`.
- Numeric code and pure functions emit none of this.

## 8. Threads and publication

Each thread owns its regions, its `H` and its slab pool. Objects of depth `>= 1` are never visible to
another thread, and four rules guarantee that:

1. **Messages are copied** (`WireVal`), and unpacked at the receiver's `dest`.
2. **Shared structure holds only published values.** Proto constants and template closures are published
   at registration, `meta_init` objects and comptime folds are allocated published, and const globals are
   published when defined. A shape records a constant field (`shape_child_v`) only if the value is already
   published; otherwise the field is simply not constant-specialized. `shape_set_meta` publishes the
   metatable (`vm_promote(meta, 0)`) before recording it. `actor.spawn` publishes the entry closure.
3. **Storing into a published object publishes the stored value**, by `WB` with `depth(o) == 0`. This is
   memory-safe by I1. Its cost is a value that is never freed, and it only happens when code mutates a
   folded constant.
4. **Mutable globals belong to the main thread.** An actor that executes `GETG` or `SETG` on a mutable
   global gets a runtime error (one TLS flag test).

When an actor exits, its whole pool is freed: regions, `H` blocks and larges, except pinned blocks and
larges.

## 9. Why a pop never frees a reachable object

`RPOP` and `RRESET` of `R[k]` free exactly the slabs and large objects that `R[k]` owns. By I2 these hold
only objects of depth `k`. After the pop, nothing live can reach such an object:

- **Heap objects** of depth `< k` point only to depth `< k` (I1, kept by `WB`).
- **Frames:**
  - Variables declared in `k` are dead.
  - Variables declared outside `k` hold depth `<=` their scope's depth `< k` (I3, kept by `RGUARD` or
    static proof).
  - Return values hold depth `<= dest < k` (I4, guarded before `RPOP`).
  - No temporary crosses a region boundary: the compiler treats one that would as an assignment to an
    outer variable.
- **Globals** hold depth `<= 1` (`WB`). Code and shapes hold depth 0.
- **C frames** of builtins that call back into the VM hold values from before the call, of depth
  `<= D_before < k`.
- **Promoted objects** left `R[k]` together with their whole slab, so the pop does not free them.

The Micro-GC frees only unmarked lines and larges in `H`. Everything reachable is marked, including
lodgers, and pinned lines are never freed.

## 10. Audit mode and tests

Because elision and `RPOP` without operands rely on the compiler, an inference bug becomes a memory-safety
bug. `--gc-audit` makes those bugs deterministic:
- Every elided `WB` and `RGUARD` becomes a check that aborts on failure.
- Freed slabs are poisoned with `0xDD`, so a stale pointer hits an invalid type tag, and the GC aborts if
  it visits a poisoned object.
- `gc_stress` runs a Micro-GC at every `H` slow-path allocation.

Tests:
- the full suite (`tests/run.sh`) in all modes against the oracle, in normal and audit modes;
- regressions for the two bugs found in the current GC: an actor storing into a global, and growth from
  large objects alone;
- region-specific tests: loop-carried state, builders (`results:push(make(i))`), tail recursion, escapes
  through unknown callees, and unwinding across regions.

## 11. What goes away and what stays

**Goes away:**
- tracing the immortal registry on every collection under a global mutex;
- proto, template-closure and `shape_trace` roots;
- `owns_large`, `OF_IMMORTAL` and `Block.owner == heap` checks;
- clearing line marks over the whole heap;
- the cross-heap use-after-free with actors and globals.

**Stays:**
- the inline bump fast path;
- `GcRoots` and the masks;
- the mark stack and the epoch;
- Immix for `H`;
- `alloc_immortal` with comptime transactions.

## 12. Costs and limits

- **Inference is the main work.** Its precision decides how much memory reaches `H`, but never decides
  correctness. Measure the fraction of bytes allocated in regions versus `H` on `bench/` and `tests/`;
  don't assume it.
- **The barrier.** An unproven pointer store costs two byte loads and a compare.
- **One escape keeps a slab's dead neighbours** alive until the next Micro-GC. Inference exists to make
  that rare.
- **Destinations for unknown callees** are not inferred. Escapes through them are handled dynamically.
- **No defragmentation**, as in today's GC. Regions don't need it, and `H` only holds what escapes.
- **Depth is limited to 254.** Deeper nesting merges into `R[254]`: that is correct, but memory lives
  longer.

## 13. Implementation order

1. `objs.h`: the header `depth` byte, `AllocState.depth`, and the depth in the `ALLOC_*` header store
   (stencils regenerated).
2. `boot/gc.qz`:
   - `Block` and `Large` with owners, regions, the pool, and `alloc_at`;
   - `RPUSH`/`RRESET`/`RPOP`, `vm_promote`, `WB`, `RGUARD`, publication;
   - the Micro-GC on `H`, with the large-byte trigger.
3. Barriers at every store site, in the JIT templates and the C runtime. Buffers allocated at their
   owner's depth, results at `g_dest`, and runtime-initiated calls setting `g_dest = D`.
4. Publication points and the actor rule for mutable globals.
5. The six region ops in `gen/semantics.qz`, the verifier rules, the oracle no-ops, and `NlRec`
   unwinding.
6. Audit mode, then turn it on in `tests/run.sh`.
7. Region inference in `lang.qz`: sources, `ub`, constraints, summaries, elision, placement.
   - Until this lands, the front end can emit regions only around loop bodies, with every allocation at
     `CUR` and every check kept. That is safe by §9, and a useful baseline for measuring the inference.
