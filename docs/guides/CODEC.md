# `lib/codec.qz` — Design

A binary codec built as an opcode machine: the canonical example of running a computation as a stream of
orthogonal ops, and of machines nested inside machines. Designed with [DESIGN.md](../language/DESIGN.md)'s process.

**Status:** slice 1 is implemented in [`lib/codec.qz`](../../lib/codec.qz) (`u8`, `i32`, `f64`, `varint`, `zigzag`,
`text`, `f64s`, `i32s`, `msg`; decode, encode, size), tested by [`tests/t160_codec.qz`](../../tests/t160_codec.qz), and
measured in §9. §4's sketch was the starting point; §10 lists what changed while building it.

## 0. Frame

**The job.** Decode and encode binary messages described by a schema (network protocols, file formats, save
files, RPC payloads) at close to hand-written speed, with schemas that may only be known at run time (loaded from
a file, received from a peer), and with no code generator.

**Concrete cases.**
- Decode a 50 MB file of 1M `Trade` records, each with nested messages, a string, and a packed `f64` array.
- Encode the result back: byte-identical to the input.
- Decode untrusted input: a truncated or lying length must fail cleanly, never read past the buffer.
- A peer sends a schema at startup; decoding with it is as fast as with a schema written in the source.

**What must not happen.**
- A read past the end of the buffer, or past the end of a nested message's own bytes.
- A half-built object escaping after an error.
- A nested decoder reaching state that belongs to its parent.
- A schema changing after its program was compiled.

**Out of scope for v1.** Schema evolution rules (optional/unknown field skipping beyond `skip`), streaming input
split across reads, big-endian formats.

## 1. The Idea: One Op Set, Every Interpretation

Interpretation overhead is a ratio: dispatch cost over work per op. An orthogonal op stream attacks both sides:
- **Orthogonal ops** (each with a closed, local effect) make specialization and fusion local, so the JIT can
  remove dispatch entirely with `@.interpret` (fine ops become straight-line code);
- **Coarse ops** (one op for a whole packed array) make dispatch negligible even when it is not removed.

A schema compiles to a **program**: a frozen `grow.i32` of 3-word instructions `op, a, b` plus a frozen `aux`
(shapes, names, child programs). Every op is one row of one table, and each row gives the op's meaning for
**every interpretation** of a program:

| Op | Operands | `decode` | `encode` | `size` | `check` |
|---|---|---|---|---|---|
| `U8` / `U32` / `I64` / `F64` | field `a` | read fixed LE, store field | load field, write | `+ width` | `pos + width <= end` |
| `VARINT` / `ZIGZAG` | field `a` | read LEB128 | write LEB128 | `+ varint_len` | terminates before `end` |
| `STR` | field `a` | read length, copy bytes | write length + bytes | `+ len` | length fits |
| `F64S` / `I32S` / `U8S` | field `a` | read count, **bulk copy** into `grow.f64`/… | count + bulk write | `+ n * width` | `n * width` fits |
| `LIST` | field `a`, child `b` | read count; run child `n` times | count; run child per item | sum of child sizes | each child checks |
| `MSG` | field `a`, child `b` | read length; run child on that slice | child to scratch, then length + bytes | `len + child` | slice inside parent |
| `CHOICE` | field `a`, table `b` | read tag; run the variant's child | tag + child | tag + child | tag known |
| `SKIP` | bytes `a` | `pos += a` | write `a` zero bytes | `+ a` | fits |
| `NEW` / `END` | shape `a` | start / finish a record of shape `a` | – | – | – |

- **Fine ops** (`U32`, `VARINT`, field stores) carry heterogeneous records; under `@.interpret` a record's
  program becomes straight-line loads and stores with no dispatch.
- **Coarse ops** (`F64S`, `I32S`, `STR`, `SKIP`) carry homogeneous data; one dispatch moves a whole array at
  `memcpy` speed, in the interpreter tier too.

From the same table: a **decoder**, an **encoder**, a **sizer** (exact output length, so encoding allocates
once), a **checker** (validate without building objects), and a **disassembler**. Adding an op is one row; every
interpretation follows. This is what `vm/gen/semantics.qz` does for QuartzVM itself, handed to a library.

## 2. Names and Values

| Name | Representation | Why |
|---|---|---|
| `Program` | `[ code = grow.i32 (frozen), aux = grow.val (frozen), shape ]` | `code[pc]` folds once `pc` is known |
| `Schema` | a table of named message types, each compiled to one `Program` | children are referenced by index in `aux` |
| record | a table with the message's fixed shape (fields in schema order) | built by one constructor per type: fast `GETF` |
| `Cursor` | locals `pos`, `end` of the running frame | hot state in registers, never a table |
| `Outcome` | `union`: `Ok = value`, `Fail = Error` | the only way a machine reports back to its owner |
| `Error` | `[ at = pos, msg = str, path = str ]` | `path` names the field chain (`trade.legs[3].price`) |

## 3. Machines Inside Machines

A schema is a graph of message types, and decoding is nested: a `Trade` contains `Leg`s, each containing a
`Price`. Each type is its own **machine**: its own program, its own slice of the input, its own result. The parent
owns its children:

- **The parent wires the child.** It gives the child a slice `[pos, pos + len)` of the parent's bytes and a
  continuation for the child's `Outcome`. The child cannot see anything else: no parent fields, no bytes outside
  its slice.
- **The parent owns the result.** A child's record exists only in the child's frame until it returns `Ok`; only
  the parent stores it into a field. On `Fail`, nothing the child built is reachable, so no half-built object
  escapes (temporaries live in the parent's scope stack, `S0`, and vanish with it).
- **The parent decides about failure.** The child's `Fail` reaches the parent's continuation, which either fails
  in turn (adding its field to `Error.path`) or recovers (an optional field, a `CHOICE` fallback).

**Logically separate, physically one loop.** Nesting is ownership, not host recursion. All machines run in one
dispatch loop with an explicit frame stack:

```
frame = [ prog, pc, pos, end, rec ]       -- one per active machine; the parent's frame is below
MSG / LIST / CHOICE  -> push a frame for the child (slice, fresh record), continue at (child.code, 0)
END                  -> pop; apply Ok rec to the parent's continuation (store into the parent's field)
any failure          -> pop frames, building Error.path, until an owner recovers or the root fails
```

This is the lesson from the Lua VM: calls inside one loop are the fastest calls (`fib` paid a host call per guest
call). Here a child is a green jump to `(child.code, 0)`, so `@.interpret` specializes across the boundary: a
fixed-size child message inlines into its parent's straight-line code, and a `LIST` of children becomes a version
loop.

## 4. The Machine

```quartz
fun run(root: Program, bytes: str, dir) =
  let fs = Frames (bytes.len)              -- the explicit frame stack, owned by this call
  var code = root.code
  var aux = @.stable (root.aux)
  var pc = 0
  var pos = 0
  var lim = bytes.len
  var rec = root:new ()
  for true do
    pc = @.interpret(code, pc)
    let op = code[pc]; let a = code[pc + 1]; let b = code[pc + 2]
    if op == U32 then
      if pos + 4 > lim then return fs:fail(pos, "truncated", a) end
      rec[a] = bytes:u32_le pos; pos = pos + 4; pc = pc + 3
    else if op == F64S then
      let n = bytes:u32_le pos
      if pos + 4 + n * 8 > lim then return fs:fail(pos, "array past end", a) end
      rec[a] = bytes:f64s(pos + 4, n); pos = pos + 4 + n * 8; pc = pc + 3     -- one op, one bulk copy
    else if op == MSG then
      let len = bytes:u32_le pos
      if pos + 4 + len > lim then return fs:fail(pos, "message past end", a) end
      fs:push(code, pc + 3, pos + 4 + len, lim, rec, a)                       -- the parent's continuation
      let child = aux[b]
      code = child.code; pc = 0; pos = pos + 4; lim = pos + len; rec = child:new ()
    else if op == END then
      if fs:empty () then return Outcome.Ok rec end
      let done = rec
      code, pc, pos, lim, rec = fs:pop ()                                   -- back in the owner
      rec[fs:field ()] = done                                                -- only the owner attaches it
    ...
    end
  end
end
```

`dir` selects decode or encode; each is one such loop over the same programs (the table rows give both bodies).

## 5. Edges and Staging

- **Input and output** are `str`/`grow.u8` buffers; the reads (`u32_le`, `f64s`) are the existing typed
  accessors, so the JIT keeps them unboxed.
- **Schemas** are values: written in Quartz (`codec.message "Trade" [ id = codec.varint, … ]`) or decoded from a
  schema message at run time. Compiling a schema to programs is plain Quartz; `@.freeze` seals the result, so a
  schema read from a file is as fast as one in the source.
- **When the schema is known ahead of time**, Transition-1 PE can specialize `run` on it (the first Futamura
  projection); `@.interpret` covers the run-time case. The same code serves both.
- **Tiers:** the interpreter tier benefits from coarse ops and the frame-stack design; the JIT additionally removes
  dispatch on fine ops.

## 6. Thin Slice

```quartz
import lib.codec
let ..codec

let Price = message "Price" [ mantissa = zigzag, exponent = i8 ]
let Leg   = message "Leg"   [ venue = str, qty = varint, price = msg Price ]
let Trade = message "Trade" [ id = varint, ts = i64, legs = list Leg, curve = f64s ]

let t = (Trade:decode bytes) def
  fun Ok v = v
  fun Fail e = @.error ("bad trade at " .. str e.at .. " (" .. e.path .. "): " .. e.msg)
end
let again = Trade:encode t          -- size first (one allocation), then write
```

Slice 1: `U8`/`U32`/`VARINT`/`STR`/`F64S`/`MSG`/`END`, decode + encode + size, root and one level of nesting.
Slice 2: `LIST`, `CHOICE`, `check`, error paths. Slice 3: schemas decoded at run time.

## 7. Verification

- **Round trip:** for generated values of every schema, `decode (encode v) == v` and `encode (decode b) == b`.
- **Hostile input:** every truncation and every corrupted length of a valid message fails with `Fail`, never reads
  past its slice (checked under `--gc-stress` and with a guard page after the buffer).
- **Ownership:** a child's `Fail` leaves no reference to its partial record anywhere reachable from the result.
- **Tiers agree:** identical results under `--tier=interp`, the JIT, `--no-cycle`, and PE on a known schema.
- **Residue:** `--stats` shows version loops on `LIST` bodies and no dispatch inside a fixed-size message.
- **Speed:** decode and encode throughput against a hand-written Quartz decoder for the same schema (target:
  within 1.2×), against the same format in Node (`Buffer` readers) and LuaJIT (`ffi` casts), and against the
  interpreter tier (coarse ops keep it within a small factor on array-heavy data).

## 8. Why This Is the Canonical Example

It exercises every lever at once, on a problem people actually have:
1. **One op table, every interpretation:** decoder, encoder, sizer, checker and disassembler from one source.
2. **Granularity on purpose:** fine ops where specialization removes dispatch, coarse ops where data is uniform.
3. **The three claims:** `@.freeze` (programs never change), `@.interpret` (this loop runs a program),
   `@.stable` (the `aux` table of a running program).
4. **Machines inside machines:** ownership and wiring are logical (slices, continuations, `Outcome`), execution is
   physical (one loop, one frame stack), so hygiene costs nothing at run time.

## 9. Measured (slice 1, 2026-12-13, low-power profile)

300,000 framed `Trade` records, 20.3 MB ([`bench/codec/`](../../bench/codec): `gen.qz` writes the file; every decoder
builds the same records and checksums every field; best of 3 runs of best-of-5):

| Decoder | Time | Throughput |
|---|---:|---:|
| Hand-written Quartz (JIT) | 21.0 ms | 919 MB/s |
| **`lib/codec.qz`, `records` sink (JIT)** | **38.8 ms** | **498 MB/s** |
| Node, hand-written (`Buffer` readers) | 60.9 ms | 318 MB/s |
| LuaJIT, hand-written (`ffi` casts) | 68.7 ms | 282 MB/s |
| `lib/codec.qz`, `records` sink (`--tier=interp`) | 139.5 ms | 138 MB/s |
| `lib/codec.qz` without the hints (JIT) | 232.9 ms | 83 MB/s |

- **The hints are the speed:** without `@.freeze` + `@.interpret` the same codec is 6× slower.
- **1.85× the hand-written decoder,** short of the 1.2× target; about 2× faster than hand-written decoders in
  Node and LuaJIT. Before sinks (records built by the loop itself) it was 34.7 ms: the sink's accumulator flows
  through handler returns, which costs a few shape guards.
- **Version loops do not apply here** (`--no-cycle` gives the same time): a record is a straight path through the
  program, and the loop that repeats is the caller's loop over records.

**Sinks** ([`bench/codec/sinks.qz`](../../bench/codec/sinks.qz), same file, JIT):

| Job | With a sink | Without (baseline) |
|---|---:|---:|
| Sum every field, no allocation | 22.0 ms (`sum`) | 8.4 ms (by hand) |
| Binary → JSON lines (53 MB out) | 777.6 ms (`json`, transcoding) | 739.6 ms (decode to records, then write) |

- The `sum` sink is 1.8× faster than building records (22.0 vs 38.8 ms): with nothing to allocate, the
  remaining cost is the machine itself, 2.6× hand-written code.
- JSON is dominated by number formatting (~60% of the time in libc's `printf` for doubles), so transcoding and
  decode-then-write cost the same; the gain from not building records is invisible until `str` of a `dbl` is fast.
- **Encoding** is the weak part: 310 ms for the same records (byte-identical output). It is not metatraced yet,
  walks the program twice (size, then write), and writes every scalar, and every byte of text, through a generic
  `@actor.c_write` call.

## 10. What Changed While Building It

1. **One frozen program, operands inline.** A program is one `grow.val` of `op, key, child` instructions instead of
   a `grow.i32` plus an `aux` table. `@.interpret(code, pc)` makes only `code` and `pc` green; a separate `aux` was
   widened at the loop's back edge and re-guarded on every op, and keys that did not fold became generic,
   string-interning stores. With operands in the frozen program, every operand folds.
2. **`ATTACH` is an op.** `MSG` is followed by `ATTACH key`; a finished child returns its record to the parent, which
   resumes at `ATTACH`, whose key is a constant again. Attaching from `END` with a popped field index made that store
   generic.
3. **No loops inside the dispatch body.** Varint and array decoding are helper functions: an inner loop's back
   edge widens the non-green constants folded from the program (the keys), turning stores generic. This rule
   belongs in VM_GUIDE.md.
4. **The innermost parent lives in locals;** only deeper parents spill to a frame `grow`, allocated on demand.
   Most schemas nest one level, so the common path allocates no frame (39.8 → 34.7 ms).
5. **`text`, not `str`:** `let ..codec` would shadow the global `str`.
6. **Encode and size are plain recursive walks** over the same programs, not yet the one metatraced loop the
   design describes.
7. **Sinks are bound into the program.** `bind(message, sink)` copies the programs with the sink in slot 0, so the
   sink is a constant in every specialized version and its handlers inline (`records`, `sum`, `json out`; any
   table with the nine handlers works).
8. **Starting is an op (`BEGIN`).** The root accumulator comes from `sink.root ()` executed inside the loop, after
   `@.interpret` has made the program a constant; calling it before the loop left the program unpromoted.
9. **A JIT gap found on the way, now fixed:** `@.interpret` promotes a value through the register that holds it,
   and reaches locals through the register's link to them (`PhysReg.sloc`). Loading a local whose fact was a shape
   or closure created no link (a special case from the first LBBV commit), and promotion reached only one local,
   not the others aliasing the same slot. So reading the program before the loop (which gave it a shape fact), or
   `var code = prog`, left the program's reads unfolded. Both are fixed in `vm/jit/state.qz` (`load_local` links
   every load; `promote_reg_const` promotes every value reading the linked slot); the links stay block-local, as
   before. AWFY: 1.02× geomean, no regression; full suite green.
