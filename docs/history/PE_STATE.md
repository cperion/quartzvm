# PE State — Design

> **Historical design note:** Describes the persistent-map state design for the former `vm/sym/` symbolic stack VM, now superseded by [QIR_PE.md](../architecture/QIR_PE.md) (`vm/qir/pe.qz`).

The former partial evaluator's state ([PE.md](PE.md) §6–§7): what it holds, how it is copied, compared and merged, and a
representation whose cost follows what changed instead of how much is known. Status: historical (`vm/sym/` retired in favor of QIR PE).

## 1. Problem

Measured on generated programs where `n` objects are written under `n` branches on unknown conditions
(`quartz emit`, PE time only):

| n | 100 | 200 | 400 | 800 | 1600 |
|---|---|---|---|---|---|
| PE time | 1.5 ms | 8.3 ms | 50 ms | 356 ms | 2.7 s |

About 7× per doubling, near cubic. On `bench/awfy/json.qz`, 41% of `emit` time is state handling (`merge` alone
20%) against 2% in symbolic dispatch. The PE budget does not bound this: it grows with code length and live
state, not with loops.

The causes are in the representation, not the semantics:

1. **Every snapshot is a deep copy.** `st_capture`/`st_dup`/`st_apply` clone every record and every record's field
   vector, even when the path changes nothing.
2. **Every lookup is a linear scan.** `rec_index`, `real_rec_in`, `fld_find`, `field_in`, `gw_find`, `add_key`.
3. **`merge`, `fits` and `stub` look at everything.** A join rebuilds every field of every record (allocating new
   field vectors), and finding each record in each incoming state is itself a scan: about `records²` per join,
   once per branch.
4. **Local-slot GC (`loc_gc`) and scope exits walk every live record.** `mark_st` (run twice per join) and
   `loc_used_in_st` (in `fits`) walk every record and every field, and `SCOPE_EXIT` scans all records even when
   none belong to the closing scope.

## 2. What the state is used for

The semantics stay as they are (PE.md §6, §7.2). The design must serve exactly these uses:

| Use | Where | Needs |
|---|---|---|
| live state | `g_sym.L` + `g_sym.regs` + `fr.fp` | read and write fields, records, globals |
| pending path | `Pend.st` (fork targets, `push_pend`) | capture now, restore later, merge with others |
| loop header | `Hdr.snap`, `Hdr.g` | restore on generalize; `fits` against `g`; merge into `g` |
| frame entry | `Frame.entry` | restore when an inline restarts (`enter` / `reenter`) |
| frame returns | `Frame.ret` | merge all return states at `frame_done` |
| catch | `Catch.snap` | restore on a caught error |
| join | `join_at`, `back_edge`, `frame_done` | `merge(n states)` then two-pass `stub` from each path |
| unknown-call escape | `op_call` | escape all unescaped real records in `L.rrecs` |
| scope exit | `op_scope`, `catch_restore` | drop virtual records with `scid == closed` |
| local-slot GC | `loc_gc` (`mark_st`), `fits` (`loc_used_in_st`) | union of residual local IDs across `L` and saved states |
| record GC | `rec_gc` | drop virtual records unreachable from live roots |
| GC roots | `sym_gc_roots` | visit every `Val` / `ObjHeader` pointer held by every state |

Paths are not a stack. PE suspends several paths and joins them later in program order (`next_path` picks the
lowest pc), so states form a DAG. A pure undo log (trail) only serves depth-first backtracking; it does not fit.

## 3. Design: persistent maps on a per-function bump arena

### 3.1 One structure: canonical bitmap-compressed 16-way radix trie (`PmHdr`)

Every keyed part of the state uses the same persistent map (`vm/sym/pmap.qz`): an immutable bitmap-compressed
16-way array-mapped trie keyed by `u32`, parameterized at C-generation time over value kind (`Val` vs `ptr (const RecNode)`).

```
enum PmFlags = [ PM_LEAF = 1, PM_HAS_PTR = 2, PM_HAS_SCOPED = 4 ]

PmHdr (48 B):
  gc_epoch : u32         -- visited-once stamp for sym_gc_roots
  key      : u32         -- PM_LEAF: exact u32 key
  mask     : u16         -- PM_BRANCH: 16-bit child occupancy bitmap
  shift    : u8          -- PM_BRANCH: 0, 4, 8, ..., 28
  flags    : u8          -- PmFlags
  loc_mask : u64[4]      -- bottom-up 256-bit union of residual local IDs (MAX_LOCALS = 244)

Payload on SymArena immediately following PmHdr:
  PM_LEAF:   val : u64
  PM_BRANCH: ch[popcount(mask)] : u64
             (at shift == 0: direct u64 leaf values; at shift > 0: ptr PmHdr)
```

- **The keys are small and dense.** Virtual record ids (`g_sym.nvrecid`), real-object ids (`g_sym.real_ids` /
  `nrrecid`), field keys (interned symbol indices), and global slots all are small dense integers. A radix trie
  needs no hashing, stays shallow (at most 3 levels for 4096 keys), and keeps keys in ascending order.
- **Bitmap compression keeps small maps tiny.** A 1-field record is a single 56 B `PM_LEAF`; a 2–4 field record
  is a single 64–80 B `PM_BRANCH(shift=0)`.
- **Strictly canonical shape.** Empty map is `null`; 1 entry is `PM_LEAF`; `PM_BRANCH(shift=0)` always has ≥ 2
  children (collapsing to `PM_LEAF` on removal); `PM_BRANCH(shift>0)` strips any single-`PM_LEAF` child and any
  root with `mask == 1` (slot 0 only) downward. `pm_put` returns the existing root unchanged when the stored
  `u64` is already identical. Two maps with identical content have identical canonical structure.
- **Bottom-up summaries.** Every `PmHdr` computes `loc_mask`, `PM_HAS_PTR`, and `PM_HAS_SCOPED` once at
  construction from its children (`PM_HAS_PTR` for `Val` or nested `RecNode`; `PM_HAS_SCOPED` for `scid != 0`):
  - `mark_st` in `loc_gc` and `loc_used_in_st` in `fits` read `loc_mask` in `O(1)` (four 64-bit ORs/tests).
  - `sym_gc_roots` skips `!PM_HAS_PTR` subtrees in `O(1)` and stamps `gc_epoch` to trace shared nodes once.
  - `SCOPE_EXIT` skips `!PM_HAS_SCOPED` subtrees in `O(1)`.
- **Equal pointers mean equal content.** `pm_diff2` and `pm_merge` walk states side by side and skip every
  subtree whose node pointer matches, so join/fit/stub work scales with what changed since the fork.

### 3.2 Split `vrecs`/`rrecs` and immutable `RecNode`

Virtual and real records have opposite merge rules and different lifecycles, so `St` holds them separately:
- **`vrecs` (`id -> ptr const RecNode`):** virtual allocations (`nvrecid` reset per `eval_rf`). `merge` uses
  **intersection** (missing on any path → drop, pruning `null` subtrees in `O(1)`). `rec_gc` and `SCOPE_EXIT`
  touch only `vrecs`.
- **`rrecs` (`id -> ptr const RecNode`):** real compile-time heap objects touched in `RF_MAIN` (`real_ids` /
  `nrrecid`). `merge` uses **union** (missing on a path → untouched real heap). Unknown-call escape and
  `fits`'s extra-real check touch only `rrecs`.
- **`gw` (`global -> Val`):** modified globals (`merge` uses **union**).

`RecNode` is immutable (`ptr (const RecNode)` in all readers), hoisting `meta` and `nfields` out of `fields`:

```
St = [
  regs   = arr Val 11,
  slots  = ptr Val, nslot = i32,         -- immutable arena-allocated frame slice
  vrecs  = ptr PmHdr,                    -- PMap (u32 -> ptr const RecNode), virtual only
  rrecs  = ptr PmHdr,                    -- PMap (u32 -> ptr const RecNode), real only
  gw     = ptr PmHdr,                    -- PMap (u32 -> Val), globals
  once, oid, epoch, scopes, srets, snrets
]

RecNode = [
  gc_epoch = u32, id = u32,
  kind = u8, escaped = u8, has_meta = u8, gkind = u8, sop = i8,
  res = i32, scid = i32, nfields = u32,
  real = ptr ObjHeader, proto = ptr Proto,
  meta = Val,                            -- explicit (RK_TABLE only): avoids SYM_META=0 ordering & speeds @meta
  fields = ptr PmHdr,                    -- PMap (u32 -> Val); null iff empty
  ord = ptr (const OrdNode),             -- RK_TABLE only: reverse insertion cons-list { prev, key }
  loc_mask = arr u64 4                   -- union of bit(res), word_bit(meta), and fields.loc_mask
]
```

Explicit `(has_meta, meta)` on `RK_TABLE` prevents `SYM_META` (`0`) from sorting before own fields in
`mat_rec` (which would fire `@set` hooks or sealed-type guards prematurely), leaves key `0` in `fields` for
`RK_GROW` and `RK_CLO` (index/upvalue 0), makes `rec_is_clean` an `O(1)` check (`escaped == 0 && fields == null
&& has_meta == 0`), and accelerates hot `@meta` queries without touching the field trie.
An immutable `OrdNode { prev, key }` chain on `SymArena` (appended only when adding a new field to `RK_TABLE`,
copied untouched on updates, and merged via `merge_ord` with an `O(1)` pointer-equality fast path) preserves
table field insertion order in `mat_rec`, `escape_real`, and `table_copy_into`, keeping residual `Shape` layouts
(used by `lib/c`, FFI structs, `lib/json`, and `pairs`) identical.
`nfields` keeps `RK_GROW` `.len` and bounds checks `O(1)`.

### 3.3 Memory: per-`eval_rf` bump arena (`SymArena`)

Nothing in `St`, `PmHdr`, `RecNode`, or `St.slots` outlives a single `eval_rf` invocation (`RFn` only retains
`Val E[8]` and `Val clo`). All trie nodes, `RecNode`s, and `St.slots` slices allocate from a singly-linked list
of 64 KiB `ArenaSlab`s on `g_sym.arena`:
- `eval_rf` rewinds `g_sym.arena` to `head` at entry (and on `sj == 2` bailout), reusing already-allocated
  slabs and capping peak memory in `quartz check` / `obs` mode to one function.
- `sym_reset` frees all slabs in `arena_free`.
- No reference counts, no per-branch `malloc`/`free`, and **`st_free` is deleted**; `st_dup` is `dst[0] = src[0]`.

### 3.4 Two-pass `stub` and Operations

Because `mat_rec` and `escape_real` transitively escape reachable objects and update `g_sym.L.{vrecs,rrecs}`
mid-walk, `stub` runs **two parallel walks**:
1. **Pass 1 (Escapes):** walk `(m.vrecs, L.vrecs)` and `(m.rrecs, L.rrecs)` for differing nodes with
   `mr.escaped != 0`, re-checking current `vrec_get`/`rrec_get` before calling `mat_rec`/`escape_real`.
2. **Pass 2 (Flushes & Moves):** walk `(m.vrecs, g_sym.L.vrecs)`, `(m.rrecs, g_sym.L.rrecs)`, and `(m.gw, g_sym.L.gw)`
   against the **updated** `g_sym.L` roots to emit `BC_SETF`/`BC_SETG` flushes and push `dsts`/`srcs` moves.

| Operation | Today | New |
|---|---|---|
| `st_capture` | deep copy of all records & fields + `malloc` | `O(nslot)` arena bump + `memcpy` |
| `st_apply` | `st_free` + deep copy + `malloc` | `O(nslot)` `memcpy` + pointer copy |
| `st_dup` | deep copy + `malloc` | **`O(1)`** (`dst[0] = src[0]`) |
| `st_free` | recursive `free` walks | **deleted** |
| record / field / global read | linear scan | `O(depth)` (`O(1)` for `@meta` & `grow.len`) |
| record / field / global write | linear scan + push | `O(depth)` path copy on arena |
| `merge(n)` | `O(n × records² × fields)` | `O(n × changed × depth)` bottom-up |
| `fits(g)` / `stub(m)` | `O(records² × fields)` | `O(changed × depth)` (`stub` in 2 safe passes) |
| `loc_gc` (`mark_st`) / `loc_used_in_st` | `O(states × records × fields)` | **`O(states × nslot)`** (`O(1)` per `PMap`) |
| `SCOPE_EXIT` | `O(records)` | `O(scoped_in_scope × depth)` (`O(1)` if none) |
| `rec_gc` | mark/sweep over record array | `O(live_vrecs)` (`rrecs` untouched) |
| `sym_gc_roots` | visit every state fully | `O(unique_ptr_nodes)` via `PM_HAS_PTR` + `gc_epoch` |

## 4. Interface

Records become immutable (`ptr (const RecNode)`), so all ~100 sites in `vm/sym/` move to an explicit
interface on `g_sym.L`:

| Today | New |
|---|---|
| `rec_of id` (mutable `ref` into `recs`) | `vrec_get id` / `rrec_get id` → `ptr (const RecNode)` |
| `rec_index st id`, `real_rec_in st h` | `vrec_get_in st id`, `rrec_get_in st id`, `rrec_of_real h` |
| `fld_find r key` + `r.f[i].w` | `fld_get r key` → `ptr (const Val)` (`null` = absent; dispatches `SYM_META` to `r.meta`) |
| `fld_set r key w` | `vfld_put id key w` / `rfld_put id key w` |
| `(rec_of id).f:clear ()` | `vrec_clear_fields id` / `rrec_clear_fields id` |
| `.escaped = 1; .res = l` | `vrec_escape id res` / `rrec_escape id` |
| `gw_find` / `gw_set` | `gw_get` (`ptr const Val`) / `gw_put` |
| `new_rec kind real` + post-init mutation | `new_vtable(sop, scid)`, `new_vgrow(gkind, sop, scid)`, `new_vclo(proto, sop, scid)`, `rrec_ensure h` |
| manual `recs` scan in `SCOPE_EXIT` / `catch_restore` | `vrec_drop_scope(closed, regs, fr)` |

## 5. What does not change

- PE's semantics, its rules at joins and headers, and the residue it emits.
- `regs`, operand stack depth, scopes, `srets`/`snrets`, `once`/`oid`/`epoch`.
- Local allocation in the residue (`loc_used`, `new_local`, `loc_gc` semantics) and `mword`.
- The restart mechanism (`setjmp` sites in `eval_rf`, `enter`, catch).

## 6. Plan

1. `vm/sym/pmap.qz`: `SymArena` + canonical `PmHdr` (`get`, `put`, `del`, `iter`, `filter`, `diff2`, bottom-up
   `merge` inter & union) with `loc_mask`, `PM_HAS_PTR`, and `PM_HAS_SCOPED` summaries. Standalone C unit test
   under ASan/UBSan.
2. `ctx.qz`, `state.qz`, `unit.qz`: split `vrecs`/`rrecs`, immutable `RecNode` with `(has_meta, meta)` and
   `nfields`, arena-backed `St.slots`, `eval_rf` arena rewind, delete `st_free`, implement §4 interface.
3. `emit.qz`, `ops.qz`: migrate every record/global access to `ptr (const RecNode)` and §4 helpers; emit
   `SYM_META` last in `mat_rec`; wire `O(1)` `loc_mask` into `mark_st_skip` and `vrec_drop_scope` into
   `SCOPE_EXIT` / `catch_restore`.
4. `merge.qz`: rewrite `merge`, `fits`, and two-pass `stub` as parallel trie walks; update `rec_gc` and
   `sym_gc_roots`.
5. Verify against baseline `.qasm` outputs, run all test suites (`test`, `test-gc`, `tests/pe/run.sh`,
   `test-embed`, `verify-fixpoint`), and benchmark `json.qz` and the §1 scaling test.

## 7. Acceptance

- **Same residue.** `quartz emit` produces byte-identical `.qasm` for every test in `tests/`, `tests/pe/` and
  `bench/awfy/`. Any difference is investigated: field iteration order changes from insertion order to symbol-ID
  order (with `SYM_META` always emitted last in `mat_rec`), which may renumber locals; that is acceptable only
  once shown to be the cause.
- **All suites green:** `tests/run.sh`, `tests/pe/run.sh`, `make test-gc` (`GC_STRESS=1` + `--gc-audit`),
  `make test-embed`, `make verify-fixpoint`, AWFY under JIT, AOT and `emit` + `qvm`.
- **Scaling.** The test of §1 grows about linearly: 1600 written objects under 1600 branches in tens of
  milliseconds instead of 2.7 s.
- **json.** State handling drops from 41% of `emit` time to a small share; total `emit` time does not regress on
  any AWFY program.

## 8. Open questions

- **Field maps of very large records** (a module table with hundreds of fields, like `lib/sdl3`'s raw module) are
  tries too, so a write costs `O(depth)` either way. Bitmap-compressed `PmHdr` already shrinks 1–4 field records
  to 56–80 B; a sorted inline array is only worth considering if profiling still shows trie overhead there.
- **`slots` copies** are `O(nslot)` per capture. With `MAX_LOCALS = 244` that is at most about 2 KB on the bump
  arena; making `slots` persistent too is possible but not needed unless profiling says so.
