# `immdb`: Persistent Immix Object Heap for Quartz

`immdb` is a **universal persistent object heap** on `mmap` (with an interchangeable in-memory backing for tests and ephemeral stores). Rather than treating storage as opaque fixed-size B-tree pages, the database file *is* an immutable, self-describing, garbage-collected **Immix heap** paired with an in-RAM **transaction nursery (`S_tx`)**—mirroring QuartzVM's own Immix + `S0`/`S1` runtime ([GC.md](../docs/architecture/GC.md)).

Because committed objects are immutable and traced by a single universal GC, **durability, MVCC snapshots, DAG sharing, O(1) Git-like branches/tags, structural-sharing diffs, and arbitrary persistent data structures** all emerge from one layered substrate.

---

## 1. Layered Architecture

```mermaid
flowchart TD
    L3["Layer 3: Store, Catalog, Branches/Tags & Activities (store.qz, immdb.qz)"]
    L2a["Layer 2a: Composite-Key B+Tree + Diff + Cursors (tree.qz)"]
    L2b["Layer 2b: Persistent 32-way Vector & Stripes (vec.qz)"]
    L1["Layer 1: NaN-Boxed Codec, Composite Order, Shapes, @named Record (value.qz)"]
    L0["Layer 0: Persistent Immix Heap + LOS + S_tx Nursery + Crash-Safe GC (heap.qz)"]
    Edge["Storage Edge: 64 MiB mmap Segments / Crash-Injectable Memory (backing.qz)"]

    L3 --> L2a & L2b & L1
    L2a --> L1
    L2b --> L1
    L1 --> L0
    L0 --> Edge
```

| File | Responsibility |
|---|---|
| `immdb/backing.qz` | Storage edge (`Backing` vocabulary): 64 MiB `mmap` segments (stable pointers across `ftruncate` growth), `flock`, `fdatasync` / dirty-range sync, hole-punching/truncation, CRC32, and a crash-injectable in-memory backing. |
| `immdb/heap.qz` | Layer 0: 32-bit signed `Ref`s, pure-RAM `S_tx` slab nursery, compacting promote-on-commit with DAG/cycle forwarding, Large Object Space (LOS), out-of-band crash-proof live-line bitset (`mark_ckpt_ref` + `alloc_delta_ref`), iterative GC & iterative evacuation compaction, reader pin table. |
| `immdb/value.qz` | Layer 1: 8-byte NaN-boxed slots, inline `0..6 B` strings, seamless LOS values (`> 32 KiB`), interned `Shape`s, explicit shared `Ref`s (DAGs), total composite key ordering, `@named` `Record` schemas with 0-alloc field access & `S0`/`S1`-friendly unpack. |
| `immdb/tree.qz` | Layer 2a: Persistent CoW + `S_tx`-mutable B+Tree with composite keys, full delete rebalancing (borrow/merge), forward & reverse pull cursors (`@iter`, `:rev`, `:filter`, `:map`, `:take`, `:drop`, `:fold`, `:refs`), and O(changed) structural-sharing `diff`. |
| `immdb/vec.qz` | Layer 2b: Persistent CoW + `S_tx`-mutable 32-way radix vector (`Val`, `f64`, `i32`, `u8`) with O(1) length, amortized O(1) push/pop, and zero-copy chunk pointers. |
| `immdb/store.qz` | Layer 3: Root catalog, Git-like branches, tags, commit history, `at` / `on_branch` / `tx` / `try_tx` / `read` / `with_store` / `with_mem` / `open_mem` activities, and zero-global stacked policy spines (`endall`). |
| `immdb/immdb.qz` | Public facade vocabulary (`Immdb`, `immdb`, `Store`, `Found`, `Tx`, `DiffOp`, `Ptr`; with `immdb.Record` and `immdb.new`). |
| `immdb/test_immdb.qz` | Standalone test suite covering Immix persistence, CoW B+Tree, vectors, DAG refs, diffs, GC, and compaction. |

---

## 2. Binary Layout & 32-Bit Signed `Ref` Encoding

### 2.1 Dual-Space `Ref` (Unboxed `int32`)

Every persistent reference is a plain Quartz `int` (zero heap allocation, passes in registers):

| Range | Space | Bit Layout | Mutability |
|---|---|---|---|
| `r == 0` | Null | `0` | — |
| `r > 0` | Committed (`mmap` / backing) | `(blk << 12) \| (boff >> 3)` (`blk ∈ 1..524287`, `boff ∈ 0..32760` step 8; **16 GiB max**) | **Strictly immutable** |
| `r < 0`, bit 30 = `0` | Transient `S_tx` slab | `0x80000000 \| (slab << 12) \| (off >> 3)` (32 KiB slabs, up to 8 GiB) | **Mutable in place** |
| `r < 0`, bit 30 = `1` | Transient `S_tx` LOS | `0xC0000000 \| los_idx` (objects `> 32 KiB` born in current tx) | **Mutable in place** |

Ownership check for *every* persistent data structure is a single integer test: **`r < 0`**. No `tx_owned` hash table is needed.

### 2.2 Block & Object Layout

- **Block 0 (32 KiB)** — Superblocks + Reader Pin Table:
  - `0..4095`: Superblock Slot 0 (4 KiB page)
  - `4096..8191`: Superblock Slot 1 (4 KiB page)
  - `8192..32767`: 1,536 Reader Pin Slots (`16 B` each: `{pid, tx_lo, root_ref, flags}`).
- **Blocks `1 .. nblocks - 1` (32 KiB each)** — **100% Pure Immutable Payload** (256 lines × 128 B):
  - **No mutable GC headers live inside data blocks.** Live-line marks live out-of-band (32 bytes per block = 1 bit per 128 B line).
  - **Small Objects (`<= 32,768 B`):** 8-byte header `{hdr: u32, len: u32}`:
    - `hdr = (kind << 8) | sub` (`K_BYTES = 1`, `K_SLOTS = 2`)
    - `len`: byte count for `K_BYTES`, slot count for `K_SLOTS`
    - Payload starts at `+8` (8-byte aligned).
  - **Large Objects (`> 32,768 B`, LOS):** Contiguous run of `nblocks = ceil((16 + payload_bytes) / 32768)` whole blocks starting at `boff = 0`:
    - 16-byte header `{hdr: u32, len: u32, nblocks: u32, pad: u32}` (`K_LOS_BYTES = 3`, `K_LOS_SLOTS = 4`)
    - Payload starts at `+16` (16-byte aligned; `SUB_F64` / `SUB_I32` stripes align cleanly for SIMD).
    - All 256 line bits of blocks `b .. b + nblocks - 1` are set in the live-line bitset, so small Immix allocations and LOS runs share one unified block pool.

### 2.3 Superblock Slot Layout (Ping-Pong, 64-bit `txid`, CRC32)

| Offset | Field | Meaning |
|---:|---|---|
| `+0` | `magic` | `0x494D4D33` (`"IMM3"`) |
| `+4` | `version` | `3` |
| `+8` | `tx_lo` | Low 32 bits of 64-bit monotonic transaction ID |
| `+12` | `tx_hi` | High 32 bits of 64-bit monotonic transaction ID |
| `+16` | `catalog_ref` | Root `Ref` of persistent catalog (`branches`, `tags`, `shapes`) |
| `+20` | `nblocks` | Active file block count (`>= 1`) |
| `+24` | `mark_ckpt_ref` | Committed `Ref` of clean live-line bitset snapshot (`K_BYTES`/`K_LOS_BYTES`) |
| `+28` | `alloc_delta_ref` | Head `Ref` of immutable allocation-delta chain since `mark_ckpt_ref` |
| `+32` | `ckpt_nblocks` | Block count covered by `mark_ckpt_ref` |
| `+36` | `flags` | Reserved / format flags |
| `+40` | `crc32` | IEEE CRC32 over bytes `0..39` |

`tx_lo` and `crc32` are written last after `sync_ranges` flushes all newly allocated blocks, followed by `sync_super`.

---

## 3. Transaction & Crash-Safety Model

```mermaid
sequenceDiagram
    participant Caller
    participant Tx as tx / try_tx (S_tx)
    participant Heap as Committed Heap (mmap)
    participant Super as Block 0 Superblock

    Caller->>Tx: enter activity (acquire LOCK_EX, refresh)
    Caller->>Tx: allocate / mutate in S_tx (r < 0)
    alt Tx.Abort or non-local return
        Note over Tx: defer rewinds S_tx slabs to 0 (O(1))
        Tx-->>Caller: Abort (0 bytes written to mmap!)
    else Commit
        Tx->>Heap: iterative promote(catalog_ref): pack survivors into free lines/LOS
        Tx->>Heap: append tiny immutable alloc_delta node
        Tx->>Heap: sync dirty blocks (fdatasync / msync ranges)
        Tx->>Super: write inactive superblock slot + sync_super
        Note over Tx: defer rewinds S_tx slabs to 0
        Tx-->>Caller: Commit result
    end
```

### Why GC and Compaction Are 100% Crash-Safe by Construction
- **Never overwrite live data or live metadata.**
  - **Commit** only writes into unmarked free lines/blocks, appends a tiny immutable `alloc_delta` node (`(blk, l0, l1)` spans), syncs dirty blocks, then flips the superblock.
  - **GC (`gc`)** traces `catalog_ref` + every root pinned in Block 0 iteratively in RAM → allocates a **new** `mark_ckpt_ref` in free space with `alloc_delta_ref = 0` → syncs → flips the superblock. A crash at *any* point leaves the previous superblock, previous `mark_ckpt_ref`, and all live objects untouched.
  - **Compaction (`compact`)** identifies sparse non-LOS blocks (`0 < live < EVAC_LIMIT`), iteratively evacuates `catalog_ref` into fresh blocks (preserving DAGs/cycles via an open-addressed remap table), commits the new `catalog_ref`, then runs `gc()` and returns freed tail blocks/holes to the OS.
  - **Multi-process writers:** When Process B acquires `LOCK_EX` and sees a newer `txid`, it loads `mark_ckpt_ref` (if changed) and replays only the tiny `alloc_delta_ref` chain since the last GC—no full-heap scan required.

---

## 4. Persistent Values, Composite Keys & `@named` Schemas

### 4.1 8-Byte NaN-Boxed Slot Encoding
- `nil`, `bool`, `int32`, `f64`, **inline strings `0..6 B`** (`TAG_ISTR_BASE`), and `TAG_REF` (`32-bit Ref`).
- Explicit DAG sharing: `immdb.Ptr` (or `put_ref` / `Record` `Ref` fields) stores a `TAG_REF` directly so primary tables, secondary indexes, and parent records all share one physical persistent object.

### 4.2 Total Composite Key Ordering
`Tree` compares keys directly against `mmap` / `S_tx` slots with zero unpacking:

```
nil  <  bool (false < true)  <  number (int & dbl unified numeric order)  <  str (bytewise)  <  tuple / grow (lexicographic)
```

Composite keys like `[98.5, 1]` or `["us", 2026, 42]` work natively for `get`, `put`, `del`, `range([90.0], [100.0])`, `prefix ["us"]`, and `:rev`!

### 4.3 `@named` `Record` Schemas & `S0`/`S1` Harmony
```quartz
def Schema =
  immdb.Record User = [ id = int, name = str, score = dbl ]
end
```
- Field reads (`User.score(view, u_ref)`) index directly into the `SUB_REC` slot in `mmap` (**0 allocations**).
- `User.unpack(view, u_ref)` builds a plain metatable-free table from a known non-recursive function, allowing Quartz's `sa_pass` ([GC.md §2.2](../docs/architecture/GC.md)) to **destination-specialize it onto `S0`/`S1`**.
- `User.with(tx, u_ref, patch)` mutates in place if `u_ref < 0` or CoWs into `S_tx` if `u_ref > 0`.

---

## 5. Persistent Catalog: Branches, Tags & Structural Diff

The catalog at `catalog_ref` is a normal persistent `SUB_CATALOG` slots object:
- `branches`: persistent `Tree` mapping `branch_name -> commit_ref` (default `"main"`).
- `tags`: persistent `Tree` mapping `tag_name -> commit_ref`.
- `shapes`: persistent `Tree` mapping `shape_sig -> shape_ref` (interned once across commits and reopens).
- Each `Commit` (`SUB_COMMIT`) holds: `{ roots_tree_ref, parent_commit_ref, tx_lo, tx_hi, msg }`.
  - `roots_tree_ref`: persistent `Tree` mapping `root_name -> root_ref` (any `Tree`, `Vec`, `Blob`, or custom `Ref`).
  - **O(1) `branch` / `tag` / `reset`:** one key insert in `branches` / `tags` pointing to the existing `commit_ref`.
  - **O(changed) `diff(tree_a, tree_b)`:** skips any subtree where `ref_a == ref_b` in one comparison, yielding `DiffOp.Added`, `DiffOp.Removed`, or `DiffOp.Changed`.

---

## 6. Idiomatic Quartz Surface ([DESIGN.md](../docs/language/DESIGN.md))

- **Zero module globals:** Policy spines (`immdb.durable:`, `nosync:`, `reserve n:`, `with_mem:` / `open_mem`) thread an immutable config record through opened vocabularies and close cleanly with `endall`.
- **Activities own boundaries with `defer`:** `with_store`, `tx`, `try_tx`, `read`, `at`, `on_branch` all release locks, pins, and `S_tx` via `defer` (surviving non-local `return`).
- **`union` outcomes:** `Found` (`Hit` / `Miss`), `Tx` (`Commit` / `Abort`), `DiffOp` (`Added` / `Removed` / `Changed`).
- **Actor-safe:** `immdb.new ()` constructs a fresh actor-local module instance with zero top-level `var`s.
