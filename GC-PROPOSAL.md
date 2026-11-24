# Proposal: leased bump blocks with one-way escape

Status: alternative design, not an implementation. Keep `GC.md` as the original proposal.

## 1. Goal and deliberate tradeoff

Make temporary allocation a bump, reclaim ordinary temporary batches without tracing, preserve object
addresses, and keep the fallback collector small. Do not optimize merely for a low collection count:
measure total allocation, escape, reclamation, and collection work.

The key simplification is **one-way escape**:

- A new object belongs to the current reclaimable region, or directly to the heap outside regions.
- If it must survive that region, it becomes ordinary heap-owned memory, in place.
- Heap-owned objects never become region-owned again.
- We do not repeatedly promote objects through parent depths.

This deliberately loses one useful property of the original design: an object escaping an inner region
into an outer region is now collected by tracing, not automatically when the outer region ends.
The benefit is simpler metadata, no cascading depth promotion, and bounded bookkeeping per block.
Whether that tradeoff wins is a benchmark question.

## 2. Three ownership classes

| Class | Lifetime | May reference |
|---|---|---|
| Region-owned | Until its region ends | Heap objects, frozen shared objects, same/ancestor-region objects |
| Heap-owned | Until the thread's tracing collector reclaims it | Heap objects and frozen shared objects |
| Frozen shared | Process lifetime in v1 | Frozen shared objects only |

Each actor owns its region allocator and ordinary heap. Messages remain copies.
Heap objects do not migrate between actors, and mutable globals remain main-thread-only.

There are two lifetime invariants:

1. **A heap-owned object never points to a region-owned object.**
2. **A region-owned object never points into a descendant region.**

A region-to-region reference into an ancestor is safe. A descendant reference is converted to a
heap reference before the store. Stack roots are handled separately at region exit.

## 3. Physical layout: reuse the existing block/line idea

Start with the existing 32 KiB blocks and 128-byte lines. These are starting parameters, not promises
that these sizes are optimal.

A block can contain both heap-owned objects and temporary region objects. However, **only one active
region can allocate temporary objects in a given block**. Call this leasing the block to the region.

Each block has:

- actor/heap ownership;
- a pointer to its leasing allocator context (region or heap), or null when not leased;
- a retained-line bitmap: lines occupied by heap-owned survivors;
- free-run metadata for allocation, kept separate from the retained-line bitmap;
- list links and a largest-free-run summary.

All-zero retained bits mean no retained lines. Fresh zero-filled metadata therefore has the right state.
No 64 GiB reservation or 512 MiB tag mapping is required.

Each object has a `HEAP_OWNED` flag, plus the existing type, mark, flags, and size information.
A region-owned object's region is obtained from its block. Heap-owned objects ignore the lease field.
Do not add a region pointer to every object.

The TLS fast-path state stays approximately:

```c
struct AllocState { unsigned char *cur, *limit; };
struct AllocContext { AllocState saved; BlockList leases; };
struct Region { Region *parent; uint32_t level; AllocContext alloc; };
/* One additional AllocContext serves direct heap allocation outside regions. */
```

A region record stays valid until its leases have been retired. Levels are execution nesting levels,
not reusable object lifetime tags. Use a sufficiently wide counter and report exhaustion rather than
silently merging scopes; normal calls without regions do not increase this counter.

Large objects use dedicated aligned extents with ownership metadata at the same known header
location as ordinary blocks. The object's header resides in the first block of the extent, so an
object-header pointer has an O(1) ownership lookup. Interior data pointers must retain their backing
object, as with the existing grow buffers; arbitrary interior pointers are not independent GC roots.
Keep a dedicated extent path instead of forcing every request through fragmented small-object holes.

## 4. Allocation

The common path is unchanged:

```text
p = cur
if size <= limit - cur:
    cur += size
    initialize object header with the current allocation mode (region or HEAP_OWNED)
    return p
else:
    alloc_slow(size, roots)
```

Use aligned, overflow-checked sizes. Header and pointer fields must be initialized before a safepoint.

The slow path takes the next suitable free run from the current allocator context's leased blocks,
or leases another block from the heap's free/recyclable lists. It never allocates over retained lines.
Regions with no allocations need no blocks. A block leased by the direct-heap allocator is also
unavailable to region allocators until that lease ends.

Free-run selection must not rescan all previously retained blocks. Index available blocks by free-run
capacity; update summaries when blocks enter or leave those lists. A block scan has a fixed small
bound, but repeated failure on the same unsuitable blocks is not an acceptable search algorithm.

Keep allocation occupancy separate from retention. A region allocation consumes its run even though
it does not set retained bits. Tenuring an object behind the cursor does not invalidate the unused
suffix of that already established run. Once a region exits, its unused and discarded runs can be
reconstructed from the retained bitmap.

Outside reclaimable regions, allocate directly as HEAP_OWNED. The heap allocator reserves each run
when acquiring it; the bump path need not mark individual lines. Before releasing a block lease,
conservatively retain its allocated runs. A full collection replaces that conservative retention
with marks from actual live objects. This trades temporary line retention for a cheap bump path.
The allocation mode supplies the header flag; it does not require two object layouts.

## 5. The escape barrier: tenure once

All pointer writes, including runtime helper writes and backing-buffer replacement, obey:

```text
store(container, value):
    if value is a region-owned pointer:
        if container is heap-owned:
            tenure(value)
        else if region(value).level > region(container).level:
            tenure(value)
    perform the store
```

Globals and other long-lived runtime roots act as heap-owned containers. Frozen shared containers
cannot be mutated. Stores initializing a new current-region object can omit the region comparison
when the compiler proves the value already belongs to the same/ancestor region or the heap.
Calls and escaping stores invalidate assumptions about a container remaining region-owned.

`tenure` walks the reachable region-owned graph:

```text
tenure(root):
    if root is not region-owned: return
    set HEAP_OWNED(root); enqueue(root)
    while queue is not empty:
        o = dequeue()
        retain every line covered by o
        for each GC-visible child c of o:
            if c is region-owned:
                set HEAP_OWNED(c); enqueue(c)
```

Setting the flag before enqueuing deduplicates cycles. A heap-owned child terminates the walk because
its closure was already established. An ancestor-region object reachable from the escaped graph also
becomes heap-owned: the invariant requires this, even if its region has not ended.

An object undergoes this transition at most once. Each transitioning object's fields and covered
lines are visited once during its transition. There is still an unbounded worst-case pause if a large
graph escapes; this is not an incremental or real-time barrier.

The barrier must complete before the pointer store. It must not run language callbacks or trigger GC
while a partially processed graph is marked heap-owned. Use a native worklist; allocation failure
must fail without resuming normal execution with an incomplete ownership transition.

Grow/extension buffers are ordinary traced objects. Attaching a fresh buffer to a heap-owned owner
tenures it and its children before attachment. Later, allocation directly as heap-owned can eliminate
this initial walk, but only when every initialization store still maintains the invariant.

## 6. Region entry and exit

A push saves TLS allocation state in the parent's stable allocator context and starts an empty lease
list. A child does not consume the parent's current run: that keeps temporary ownership block-local.
On exit, reload the parent's context, not a private snapshot stored in the child. GC may have reset
the direct-heap context while a child was running. This is a deliberate nesting/space cost.

A pop does three things, in this order:

1. Tenure surviving values owned by the region being closed; leave ancestor-region values alone.
2. Remove all discarded region pointers from anything the GC can subsequently enumerate.
3. Retire the region's leased blocks and restore the parent's allocator state.

Retiring a block:

- With no retained lines: reset it and return it to the free-block pool.
- With retained lines: retain those lines and return the other runs to the recyclable pool.
- With no reusable lines: place it on the full-block list.

The block stops belonging to the region before it becomes available to another region.
A large extent is either released/pooled whole, or retained as heap-owned whole. A promoted extent
still on an active region's lease list is not freed by GC; collection can clear its retention state
if dead, and the region's pop performs the release.

No region rewinds through a global address range of old survivors. Each leased block is processed
once at retirement. Clean exit is O(number of leased blocks), not literally one pointer store for
an arbitrarily large region. The common one-block/no-escape case can be constant-time.

A child can tenure an object in a suspended parent's block. That updates the parent's retained bitmap
but does not disturb its cursor. Retention and allocation occupancy remain separate.

### Root hygiene is part of the region instruction

The current VM scans the data stack through `fp + extent`. It is not sufficient to supply `outs` and
leave dead temporary pointers in those slots.

`RPOP` needs compiler-generated surviving-value locations and discarded-root locations. Clear dead
pointer-capable slots, remove dead register roots, and account for spill windows, inlined frames,
`rets`, closure roots, and the entire registered C root chain. A complete precise stack-map system
can replace clearing later. Do not enable a region boundary whose root cleanup cannot be proved.

A C helper may not retain a region pointer beyond that region's exit. Cross-boundary return values
and explicit long-lived C handles must tenure their graphs. An opaque raw pointer is not a lifetime
contract; FFI needs an explicit scoped borrow or retained handle.

All exits use this protocol: fallthrough, break, continue, return, tail call, and unwind.
Unwinding stops at intermediate pending-defer records, preserves their payloads and target tokens,
runs defers with valid ownership, and resumes. Region-stack restoration belongs in `NlRec`.

## 7. Compiler placement

Do not create a region for every lexical brace or every tiny call.

Start with allocation-capable loop iterations and explicitly selected batch/function boundaries.
Functions without their own region allocate into the caller's current region. Omit regions for
non-allocating code. Verify balanced entry/exit and root cleanup on every control-flow path.

An outer variable is not automatically a live-out: require actual liveness after the exit.
Conversely, a pointer retained in a runtime root is a live-out even if no source variable names it.

Ordinary returning constructors should not be wrapped indiscriminately: if their whole result
escapes, eager tenuring just adds a walk. Later escape summaries can allocate such results directly
in the caller's region or heap, without changing the ownership invariants.

## 8. The micro-GC

"Micro" means a small implementation and mostly local ownership, not bounded pause times.
The fallback is a full, non-moving mark/line-sweep for one actor.

At a root-safe allocation slow path:

1. Trace from live VM roots, registered C roots, globals owned by this actor, and runtime handles.
2. Traverse both region-owned and heap-owned objects. A live temporary can keep heap objects alive.
3. Rebuild retained-line maps from marked heap-owned objects.
4. Reset the direct-heap allocator context, release its leases, and sweep unleased blocks/extents.
5. Leave all active regions' allocated storage and allocation frontiers intact.

Active regions therefore still reclaim their temporary objects at pop. Dead heap objects inside an
active leased block may lose retained bits, but their space is not reused underneath the region's
existing allocations. Updated retained maps take effect when that block is retired.

### Allocator state at a collection

Flush the current TLS cursor into its allocator context before collection. The heap context's
cursor/run state is invalidated even when it is suspended beneath regions: direct heap objects are
traced normally and their dead storage can be reused. Resume that context with a slow allocation.

Region contexts retain their cursors and their allocated-run metadata. Do not rebuild an active
region's usable runs from its new retained bitmap: the bitmap deliberately omits its temporary
objects. Newly unretained lines become generally reusable only when the region releases its lease.

Direct-heap runs that were conservatively retained are rebuilt from live marks at collection.
Any remaining heap allocator leases are released before blocks are made globally available.

### Trigger and progress

Charge newly obtained capacity, retained lines, and large extents, not a global high-water address.
Track direct-heap allocation plus newly tenured bytes as a second collection budget. Do not charge
already-reclaimed temporary allocation against that budget: a clean loop reusing a block should not
periodically collect just because it has bumped many bytes. Keep headroom for the pending request.
An allocation retries collection at most once before growing the heap or reporting OOM.

A high retained fraction calls for more heap capacity, not immediate repeated collections.
Record both payload live bytes and retained-line bytes so fragmentation is visible.

During collection, preserve active-region storage even if it is dead; its region is the reclamation
unit. This can retain substantial memory in a badly placed long-running region. If benchmarks show
that case, choose finer regions before adding a second collector inside active regions.

## 9. Shared objects: an explicit language decision

The preferred rule is: **shared means deeply frozen**. Build and validate a frozen graph before
publishing its root under the appropriate synchronization. Shared code and shape metadata reference
only such graphs. Arbitrary actor-entry closures require actor-local capture copies or an explicit
freeze operation; do not silently freeze an existing mutable graph in place. Build frozen copies
in a separate shared arena so actor teardown never has to preserve fragments of local heap pages.

This is NOT fully compatible with today's mutable comptime-folded objects and arbitrary mutable
shape metadata. Resolve this separately before implementation. Possible routes are:

- Adopt frozen shared constants and actor-local mutable values, documenting the semantic changes.
- Preserve mutable shared objects in a separate synchronized immortal domain, with publication
  barriers and a complete reader/writer protocol. Children stored there also become immortal.

The second route preserves more behavior but leaks replaced published graphs and adds synchronization
cost. Neither x86 TSO nor non-moving allocation makes unsynchronized compound mutation safe.
The local allocator does not depend on pretending this problem has already been solved.

## 10. Expected costs and honest limitations

| Operation | Expected work |
|---|---|
| Allocate within a run | Bump, bounds check, header initialization |
| Store a non-pointer / heap pointer | Tag/ownership checks; no graph walk |
| Store a temporary into an older owner | One-way transitive tenure |
| Pop a clean one-block region | Root cleanup plus constant block bookkeeping |
| Pop a larger/escaping region | Root cleanup plus bounded work per leased block |
| Full collection | Live graph traversal plus managed block metadata |

Do not advertise the barrier as two byte loads: region ownership lookup and the escaping graph walk
are real costs. Compiler elimination is valuable for constructor stores.

Loop-carried allocations, caches, captured mutable cells, and large escaping graphs can still produce
frequent tracing collections. Sparse survivors waste line capacity, and non-moving collection cannot
repair all fragmentation. Deep allocating region nesting leases at least one block per active region.

This proposal does not promise Goose's exact cost model. It aims for Goose-like cheap temporary
batches while keeping the exceptional path understandable and compatible with stable object addresses.

## 11. Prototype and go/no-go tests

First build an executable ownership/allocator model, not JIT stencils. Test:

- cycles and aliasing during tenure;
- a child tenuring an object in its suspended parent's block;
- partial-line retention and mixed heap/region blocks;
- collection while several regions are suspended;
- collection resetting the heap context while an active region suspends it;
- dead stack pointers after pop, including C roots and extra returns;
- nonlocal exits with defers and tail calls;
- large extent escape, collection, and teardown;
- one survivor per iteration: verify allocation-search work grows linearly, not quadratically.

Then implement behind a runtime switch and compare against the existing Immix allocator and oracle.
Use allocation-heavy numeric temporaries, parsers/AST builders, grow replacement, captured cells,
long-lived containers, recursion, FFI, and actors—not only ideal no-escape loops.

Measure wall time, cycles per allocation, tenure objects/bytes, lines examined, bytes retained per
payload byte, root-cleanup work, collection time/count, peak RSS, and worst individual pause.

**Go/no-go criterion:** total runtime and memory behavior improve on representative programs.
Fewer GC invocations alone do not count as success.

