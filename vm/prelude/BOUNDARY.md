# The C / Quartz Runtime Boundary

**Where runtime functionality lives — C cores, the resident Quartz prelude, or the library — and how values and calls cross between them. Beside [DESIGN.md](../../docs/language/DESIGN.md) and [SPEC.md](../../docs/architecture/SPEC.md).**

## 1. The Rule

**C owns what Quartz cannot express or cannot make faster. Quartz owns everything compositional.**

| C | Quartz |
|---|---|
| Effects: syscalls, FFI, threads, the clock | Types and protocols (`Result`, `File` iteration surfaces) |
| Memory and object primitives: allocation, byte operations (`memcmp`, `memcpy`), GC-visible layout (`grow.collect`) | Combinators (`map`, `and_then`, `unwrap_or`) |
| Control & dispatch primitives: non-local exits, scopes, `@.apply`, `@.iter`, `@.iter_next` | Call-shape surfaces: currying, defaults, optional arguments, record assembly |
| VM introspection (`meta.of`, `@.arity`, `@.same`, `@.fields`) | Pure algorithms and lightweight wrappers over primitives |
| JIT intrinsics | |

The reason is visibility. QIR PE ([`vm/qir/pe.qz`](../qir/pe.qz)) and the JIT see through Quartz: they inline it, specialize it on facts, and scalar-replace its non-escaping closures, rest lists, and tables in `QPeVObj`. C is opaque, so every C builtin is an optimization barrier.

**What follows for C: every `@core` function is a leaf.** It is registered with its exact fixed arity (`0..7`) and called saturated through the standard `UOP_CALL_STATIC → UOP_CALL_C` path (preserving uniform stack-trace frames and Tier-1 `NOTE_IP` across `--jit`, `--interp`, and `--stack`). It never calls a user closure, and it returns flat primitive values or raw handles only — never a Quartz-level type (`Result`, `stat`/`exec` records, or iterator wrappers).

### Evidence

| Measurement | C | Quartz |
|---|---:|---:|
| Curried `s:sub p l`, 2.4M calls | 135–150 ms (C-built `Curry` object) | 86.6 ms incl. substring alloc (7 vobjs, 0 materialized) |
| Curried `s:starts_with pfx`, 2.4M calls | — | 40.0 ms (0 materialized, 0 extra heap allocs) |
| `Result` `map` + `unwrap`, 1M calls | 265 ms | **5.07 ms** with scalar-replaced `Ok`/`Err` in PE (0 materialized, 0 GC collections — 52x faster) |
| `File:lines` stream, 200k lines (20×10k) | — | 17.35 ms (`f:bytes`/`f:lines`/`f:chunks` virtualized `Iter` tables) |
| Moving one method only (Quartz `map` over C `Result`) | 265 ms | 283 ms (no gain: the objects stay opaque) |

*(Minimal program CLI startup `--time`: `0.000 s` / `< 1 ms`.)*

The last row is the key lesson. A move pays off when a whole **cluster** (type, constructors, accessors, combinators) is in Quartz, so the JIT can inline and scalar-replace across the entire chain.

---

## 2. Layers

| Layer | Where | Loaded | May use |
|---|---|---|---|
| **L0 core** | C, registered under `@core.<area>.<name>` | always | — |
| **L1 prelude** | [`vm/prelude/prelude.qz`](prelude.qz), emitted to `.qasm` at build time (`build/prelude_gen.h`, seeded in `src/gen/seed/`), assembled once by the first `asm_begin` | always, resident | L0, `@` intrinsics |
| **L2 library** | [`lib/*.qz`](../../lib) (`io`, `str`, `json`, `qpeg`, …) | on `import` | L1 (`@core` is internal) |
| **L3 user** | programs | — | L1, L2 (`@core` is internal) |

**L1 vs L2:** L1 holds only what the runtime must provide to every program: `Result`, methods and `@iter` surfaces on built-in types (`string`, `File`), and curried OS entry points (`@io`, `@fs`, `@sys`). Anything a program opts into stays in L2 — in particular, `Stream` pipelines (`stream`, `map`, `filter`, `flat_map`, `take`, `collect`, …) stay in [`lib/io.qz`](../../lib/io.qz), protecting prelude startup time while `File` in L1 implements the lightweight `@iter` protocol directly.

### How the prelude is built, assembled, and roundtripped

- **Build-time staging via PE:** `build/prelude_gen.h` is emitted by `QUARTZ_NO_PRELUDE=1 $(QZGEN) emit vm/prelude/prelude.qz`. Because a prelude-free runtime emits it, PE resolves every core through `@core` and never through a public name. `prelude.qz` asserts `core != nil` on every lookup so a missing core fails immediately at build time.
- **Bootstrap when `@core` grows:** When new C leaves are added to `@core`, bootstrap regenerates `src/gen/*.c` with `build/quartz.gen`, compiles and links `./quartz` against a minimal valid `prelude_gen.h` so the binary carries the new `@core` entries, runs `QUARTZ_NO_PRELUDE=1 ./quartz emit vm/prelude/prelude.qz` to produce the real `prelude_gen.h`, and relinks `quartz`/`quartzvm` (updating `build/quartz.gen` via `gencheck`) before `make seed` and `make verify-fixpoint`.
- **IIFE scoping (zero globals, 100% upvalues):** The entire body of `prelude.qz` is wrapped in `(fun () do … end) ()`. Every metatable (`OkMeta`, `ErrMeta`, `OkCtorMeta`, `ErrCtorMeta`, `Result`, `Iter`), constructor (`Ok`, `Err`), helper, and `@core` leaf is a **function-local `let`** captured as an immutable upvalue (`BC_GETU`), never a top-level global (`BC_GETG`). (`Ok`/`Err` use `OkCtorMeta`/`ErrCtorMeta` so calling `Ok v` / `Err e` dispatches to their `@call` hook instead of `g_meta_type`'s type-attachment `@call`, while still exposing `_inst_meta` and passing `is type`.) PE beta-reduces the IIFE at build time, emitting only `proto`/`define` and `data`/`set.*` records (`ctx.gbs.len == 0`) and leaving `main` empty (`asm_prelude` asserts `main` has `ncode <= 3` — no non-trivial instructions).
- **Fresh constant shapes, `.qasm` loading order & meta-root snapshot:** `asm_prelude` runs in the first `asm_begin` *after* C initialization and *before* the final `snapshot_meta_root`. Public fields and metatable entries are installed **fresh** (as the first write to each field), so shapes bind closures as constants and `snapshot_meta_root` records `OkMeta`, `ErrMeta` (via `Ok._inst_meta` / `Err._inst_meta`), and `Iter` (via `File._iter_meta`) as canonical `__meta` paths. `qasm.qz` accepts `@`-prefixed meta closure atoms/literals (`QT_META`) and executes `SK_FIELD`/`SK_GROW`/`SK_UPV` records *before* `SK_META` in `init_loaded_data` so `constify_meta_locked` constifies all closures on `OkCtorMeta`/`ErrCtorMeta` at load time.
- **`shape_pure` and `.qasm` roundtripping:**
  - `asm_prelude` runs the `shape_pure` fixpoint over prelude protos so pure accessors (`unwrap`, `is_ok`, `is_err`, `ok`, `err`, `unwrap_or`) never bump or guard `shape_epoch` even if called uninlined.
  - Resident prelude protos get `@`-prefixed names (`@fun`, …) and sit in `g_protos[0 .. g_base_nprotos - 1]`. `asm_find_base_proto` resolves `@...` names across `g_base_nprotos` after `drop_unit_names ()` so escaped curried prelude stages (`data _k = clo @...` / `clo.alloc @...`) roundtrip through `qvm`.
  - When QIR PE ([`vm/qir/pe.qz`](../qir/pe.qz)) specializes a `@`-prefixed prelude proto for a user call site (`asm_fn_open_fresh`), it strips the leading `'@'` (`p_<name>__s<n>`) so `asm_dump` emits the specialized definition into user `.qasm`.

---

## 3. Crossing Rules

1. **Calls go one way.** L1 calls L0 only through fixed-arity `@core` leaves. Dispatch through meta hooks (`@call`, `@get`, `@iter`, `@check`, `@eq`) is performed by the VM/JIT, never by hand-written C dispatchers. There is no higher-order C.
2. **Values cross as flat primitives plus a status.**
   - Fallible single-value cores return `(true, val)` or `(false, err_str)` via `g_vm.nrets = 2` (`UOP_CALL_C` initializes `g_vm.nrets = 1` *before* invoking `cfunc`, preserving multi-returns).
   - Fallible record-producing cores return flat primitive tuples instead of allocating tables in C: `@core.io.exec` returns `(true, out_str, exit_code)` (`nrets = 3`) and `@core.fs.stat` returns `(true, size, kind_str, mtime)` (`nrets = 4`). L1 wraps them in shallow 1-frame surfaces (`if ok then Ok [out = out, code = code] else Err out end`), keeping both `Ok` and the inner record scalar-replaceable in QIR PE.
3. **Names.** Cores live only under `@core`. Public names are installed fresh by `prelude.qz` (§2).
4. **Errors.** Variadic/curried L1 surfaces forward invalid argument counts to the fixed-arity core via `core(..., rest...)`, letting the VM's `check_call_arity` report arity errors uniformly; domain and type errors are raised by the core (or boundary `: str` / `: int` checks in L1).
5. **One declarative spec (`vm/spec/core_spec.qz`).** A single pure-data module lists every `@core` entry (`area`, `name`, `target`, `nargs`, `pure`, `surface`). Both [`vm/rt/io.qz`](../rt/io.qz) (C `@core` registration) and [`vm/prelude/prelude.qz`](prelude.qz) (compile-time PE loop installing generic surfaces) import `vm/spec/core_spec.qz` directly — zero external codegen scripts and zero drift.
6. **Scope-allocation arity contract (`sa_pass`).** In [`vm/lang/scope_alloc.qz`](../lang/scope_alloc.qz), `no_esc_recv` / `str_args_ok` treat curried string methods (`slice`, `find_from`, `replace`, `starts_with`, `ends_with`, `find`) as non-escaping **only** at their saturated call arity (`np.n`), so partial application (`let f = s:find_from 0`) conservatively marks scope-allocated receivers/arguments as escaping into the stage closure.

---

## 4. Placement of Every Builtin

### 4.1 Declarative `@core` Table (`vm/spec/core_spec.qz`)

| Area | `@core` Leaf | `nargs` | `pure` | Return Protocol | L1 Surface Installed By `prelude.qz` |
|---|---|---:|---|---|---|
| `string` | `sub` | 3 | 1 | `str` | `method2` → `string.sub`; `string.tail(s, st)` → `sub(s, st, s.len)` |
| `string` | `slice` | 4 | 0 | `dst` | `method3` → `string.slice` |
| `string` | `replace` | 3 | 1 | `str` | `method2` → `string.replace` |
| `string` | `find_from` | 3 | 1 | `int` | `method2` → `string.find_from`; `string.find(s, pat[, st])` |
| `string` | `eq_at` | 3 | 1 | `bool` | `string.starts_with(s, pfx)`, `string.ends_with(s, sfx)` |
| `io` | `open` | 2 | 0 | `(ok, File\|err)` | `res_fn2` → `@io.open` |
| `io` | `popen` | 2 | 0 | `(ok, File\|err)` | `res_fn2` → `@io.popen` |
| `io` | `exec` | 1 | 0 | `(ok, out\|err, code)` | `@io.exec` → `Ok [out, code]` / `Err` |
| `io` | `read_file` | 1 | 0 | `(ok, str\|err)` | `res_fn1` → `@io.read_file` |
| `io` | `write_file` | 2 | 0 | `(ok, nil\|err)` | `res_fn2` → `@io.write_file` |
| `fs` | `stat` | 1 | 0 | `(ok, sz\|err, kind, mtime)` | `@fs.stat` → `Ok [size, kind, mtime]` / `Err` |
| `fs` | `remove` | 1 | 0 | `(ok, nil\|err)` | `res_fn1` → `@fs.remove` |
| `fs` | `rename` | 2 | 0 | `(ok, nil\|err)` | `res_fn2` → `@fs.rename` |
| `fs` | `mkdir` | 1 | 0 | `(ok, nil\|err)` | `res_fn1` → `@fs.mkdir` |
| `fs` | `listdir` | 1 | 0 | `(ok, grow\|err)` | `res_fn1` → `@fs.listdir` |
| `sys` | `cwd` | 0 | 0 | `(ok, str\|err)` | `res_fn0` → `@sys.cwd` |
| `File` | `read` | 2 | 0 | `(ok, str\|err)` | `File.read(f[, bytes = 65536])` |
| `File` | `read_line` | 1 | 0 | `(ok, str_or_nil\|err)` | `res_method0` → `File.read_line` |
| `File` | `read_all` | 1 | 0 | `(ok, str\|err)` | `res_method0` → `File.read_all` |
| `File` | `write` | 2 | 0 | `(ok, int\|err)` | `res_method1` → `File.write` |
| `File` | `writeln` | 2 | 0 | `(ok, int\|err)` | `res_method1` → `File.writeln` |
| `File` | `flush` | 1 | 0 | `(ok, nil\|err)` | `res_method0` → `File.flush` |
| `File` | `seek_from` | 3 | 0 | `(ok, num\|err)` | `res_method2` → `File.seek_from`; `File.seek(f, off[, w = 0])` |
| `File` | `close` | 1 | 0 | `(ok, val\|err)` | `res_method0` → `File.close` |
| `File` | `next_line` | 1 | 0 | `str \| nil` (errors on `ferror`) | `File.@iter` / `File.lines` step |
| `File` | `next_chunk` | 2 | 0 | `str \| nil` (errors on `ferror`) | `File.chunks([sz = 65536])` step |
| `File` | `next_byte` | 1 | 0 | `int \| nil` (errors on `ferror`) | `File.bytes` step |

### 4.2 Summary by Subsystem

| Area | Stays Direct C Leaf / VM Primitive | Lives in L1 (`vm/prelude/prelude.qz`) |
|---|---|---|
| **string** | `new`, `put`, `byte`, `clear` (JIT intrinsics); `@concat`, `@str`, `@eq`..`@ge`; `upper`, `lower`, `to_int`, `cstr`, `hash`, `u16`..`i64`; destination-scoped `@._s{0,1}_{snew,sub,tail,lower,upper}`; `@core.string.{sub,slice,replace,find_from,eq_at}` | `sub`, `slice`, `replace`, `find_from`, `find`, `tail`, `starts_with`, `ends_with` |
| **grow** | constructors (`u8`, `i32`, `f64`, `val` — JIT-inlined via `h_g*` / `ALLOC_G{VAL,RAW}_H`), `push`, `pop` (intrinsics), `collect` (`gc_collect` trigger), `@str`, `@._s{0,1}_*` (including JIT-inlined `s{0,1}_g*` → `ALLOC_G{VAL,RAW}_S{0,1}`) | — *(iterator `collect` lives on `Stream` in `lib/io.qz`)* |
| **Result** | *none* (`g_result_union`, `g_ok_meta`, `g_err_meta`, `g_ok_ctor_meta`, `g_err_ctor_meta`, and `result_*` deleted) | `OkMeta`, `ErrMeta`, `Ok` (`_inst_meta = OkMeta`), `Err` (`e: str`, `_inst_meta = ErrMeta`), `Result` (`_is_union = true`); `@call` (1-arg, 0-arg via `@.arity`, constant-value, and `_` fallback), `@str`, `@eq`, `unwrap`, `unwrap_or`, `expect`, `is_ok`, `is_err`, `ok`, `err`, `map`, `and_then` |
| **File** | `VmFile = [ fp, flags ]` (`FILE_OWNED \| FILE_PIPE` only; `FILE_ITER_*` and `g_file_*_step_clo` deleted), `is_open`, `@str`, `@core.File.*` | `Result` surfaces (`read`, `read_line`, `read_all`, `write`, `writeln`, `flush`, `seek`, `seek_from`, `close`) and stateless `Iter` wrappers (`@iter`, `lines`, `chunks`, `bytes`) |
| **@io / @fs / @sys** | `eprint`, `stdin`, `stdout`, `stderr`, `File`; `@fs.exists`; `@sys.{env,clock,pid,exit,args}`; `@core.{io,fs,sys}.*` | `Result` & curried surfaces (`open`, `popen`, `exec`, `read_file`, `write_file`, `stat`, `remove`, `rename`, `mkdir`, `listdir`, `cwd`) |
| **control & iteration** | `@.same`, `@.arity`, `@.sym_name`, `@.fields`, `@.spread`, `@.error`, `@.scope`, `@.return_to`, `@.trap_return`, `@.apply` (target of `f(xs...)` lowering), `@.iter`, `@.iter_next` | — |
| **types, actors, FFI, obs, micro** | everything | — |

---

## 5. JIT & Reflection Architecture

> For unified structural virtualization (`QPeVObj`), escape analysis, and `L(W)` compilation, see [`QIR_PE.md`](../../docs/architecture/QIR_PE.md). The former duplicate JIT virtual object heap has been retired from `vm/jit/` in favor of QIR PE + `vm/qir/lower.qz` + `try_fold_builtin` (`meta.of` / `@.arity` constant folding in `vm/jit/ops.qz`) and layout/shape guards across branches and `SCOPE_ENTER`/`SCOPE_EXIT`.
