# QuartzVM (`qvm`) & Quartz (`quartz`) v0.1.0

A fast x86-64 VM, JIT, and programming language in which **execution is tiling and optimization is tile removal**, built from *Tile Removal: Unifying a preserve_none Virtual Machine with Single-Pass Partial-Evaluation Copy-and-Patch Compilation*.

The repository builds two cleanly separated executables:
- **`quartzvm` (`qvm`)** — the standalone **QuartzVM** bytecode engine. Executes Quartz-DSL stack wordcode (`.qasm` — a strict valid-Quartz DSL subset with zero string names) on Tier 0 (copy-and-patch x86-64 JIT), Tier 1 (threaded micro-op interpreter), or the stack VM (direct-threaded wordcode handlers generated from [`vm/gen/semantics.qz`](vm/gen/semantics.qz)). Links **zero** frontend code.
- **`quartz`** — the **Quartz** language CLI (`run`, `emit`, `check`). Lowers `.qz` source with static scope-stack escape analysis (`S0`/`S1`) and embeds **QuartzVM**: `emit` runs **Transition-1 Symbolic Stack VM Partial Evaluation** ([`vm/sym/`](vm/sym/unit.qz)) by default to produce portable residual `.qasm` (opt-in for `run` via `--pe` / `--pe-budget` / `--pe-rec`), while `run` executes directly through Transition-2 LBBV JIT unless `--pe` is passed.

---

## The Quartz Language

Quartz is small and regular: calls by juxtaposition, tables for everything, one rule for naming things, and
metatables (`@` hooks) that reach all the way into control flow. The compiler partially evaluates the program, so
the abstractions you build from these pieces mostly disappear before the code runs. Full reference:
**[SYNTAX.md](SYNTAX.md)**.

```quartz
fun fib n = if n < 2 then n else fib (n - 1) + fib (n - 2) end
fun vol a b c = a * b * c                 -- curried stages:      vol 2 3 4
fun add(a, b) = a + b                     -- one stage of two:    add(1, 2)
let double = do(x) x * 2                  -- a short lambda

meta Vec = def                            -- `meta` defines a metatable (methods + `@` hooks + nominal type)
  fun len2 self = self.x * self.x + self.y * self.y
end
let v = Vec [x = 3, y = 4]
print v:len2                              -- 25 (3-step lookup: own field -> Vec methods -> Vec@get)
print (v is Vec)                          -- true
```

**Naming is by the head.** `fun f x = …` names a function; `<word> <name> <args…> = <expr>` lets any word declare
a name, and a word whose metatable has `@named` is told the name it declares. Words before `fun` / `let` / `var`
decorate the definition (`export fun …`). Declarations become a DSL's vocabulary:

```quartz
fun named f = meta [ @named = fun (self, name) do fun x do f(name, x) end end ] []
let Field = named do(name, v) [name = name, v = v]
Field answer = 42                         -- answer.name == "answer"
```

**Blocks open vocabularies.** A `do … end` block (or a trailing `:`) is a function of one table whose fields are
in scope inside it, so a library hands a block its words without any global names:

```quartz
def html =
  fun h1 text = print ("<h1>" .. text .. "</h1>")
  fun p text = print ("<p>" .. text .. "</p>")
end
fun render vocab body = body vocab
render html:
  h1 "Quartz"
  p "the opened table's fields are in scope"
end
```

**Control flow is open too.** When a value's metatable defines `@if`, `@while`, `@for`, `@let`, `@assign`, `@and`,
`@or` or `@not`, the language construct over that value calls the hook instead of deciding at run time. A library
can then make `if x then … end` *build* something (a branch in another language, a node in a graph) while the
same code over ordinary values just runs. Programs that use no such hook pay nothing for them.

```quartz
meta Trace = [ @if = fun (c, phase, v) do print ("@if " .. c.name .. ", phase " .. phase) end ]
let flag = Trace [name = "flag"]
if flag then print "then-branch" end      -- @if flag, phase 0 / then-branch / @if flag, phase 2
```

Also: non-local `return` and `defer`, multiple return values, rest parameters and spreads (and up to 255
parameters), `for` over anything with `@iter`, first-class types with progressive typing (`x: T`, `fun …: R`),
`union`, auto-specializing `grow` arrays and strings, actors, and a declarative C FFI (`extern`).

### What the language enables

Each of these is an ordinary Quartz library or program built from the features above, not a compiler feature:
- **[lib/c.qz](lib/c.qz) — C as staged Quartz.** Declaration words (`struct`, `extern`, `export fun`) and staging
  hooks make a Quartz program over C values emit C: helpers and tables run while generating, and only what they
  emit remains ([examples/c_vm.qz](examples/c_vm.qz) generates a bytecode VM from one opcode table). The VM, the
  JIT and the compiler in `vm/` are written with it (`lib/c.qz` + `lib/c_arena.qz` + `vm/kit/c_kit.qz`).
- **[examples/markup.qz](examples/markup.qz)**, **[examples/turtle.qz](examples/turtle.qz)** — document and drawing
  DSLs built on opened blocks.
- **[examples/raymarch.qz](examples/raymarch.qz)** — an SDF scene language; scene builders fold their constant
  geometry at compile time.
- **[examples/autodiff.qz](examples/autodiff.qz)** — one formula, evaluated on doubles or on dual numbers for exact
  derivatives, through operator metamethods.
- **[examples/qasm_dsl.qz](examples/qasm_dsl.qz)**, **[examples/micro_dsl.qz](examples/micro_dsl.qz)** — the VM's own
  assembly (`lib/qasm.qz`) and first-class staged Quartz (`lib/staged.qz`: `staged fun`, `staged.jit`, `staged.text`).

---

## Architecture: Two-Transition Staging & Execution

```
Quartz source (.qz)
   │  [vm/lang/]     lex, parse, AST lowering, sa_* scope-stack escape proof (S0 / S1)
   ▼
   ├──► Transition 1 — Symbolic Stack VM (vm/sym/ + ss_* handlers on Tier 1)
   │       Default for `quartz emit` (opt-in via `--pe` / `--pe-budget` / `--pe-rec` for `run`)
   │       Words:    known (Val) | unknown SYM_U (0x7FFC) | virtual object SYM_V (0x7FFD)
   │       Reduces:  prim_fold1/2, branches, loop generalization / specialization (RF_SPEC),
   │                 scalar-replaced tables/grows/closures, serialized constant heaps (`data` / `set.*`)
   │       Emits:    Residual Stack Wordcode (.qasm)
   │
   ▼  Standalone boundary (`quartz emit file.qz -o out.qasm`  -->  `qvm out.qasm`)
   │
   ▼  Transition 2 — `quartzvm` / `qvm` LBBV compiler (vm/jit/)
      Lattice:  Unified Slot (K_DEAD..K_ALIAS) across registers, locals, VClo upvalues,
                KShape constant/typed shapes, and virtual multi-returns (VRet)
      Reduces:  runtime types/shapes/representations (BOX, INT, PTR, F in xmm0..7), shape-epoch
                preservation across calls, F2I/I2F tiling, inline frames, O(1)-stack hardware
                TAILCALL + TAILCALL_VCLO, 8-op superinstruction fusion
      Emits:    Residual 3-Address Micro-op Program
                  ├── Tier 0 (`--tier=jit`):    111,685 copy-and-patch x86-64 stencils (377 templates)
                  └── Tier 1 (`--tier=interp`): threaded micro-op interpreter from the same semantics

   (Stack VM: `vm/exec/svm.qz` direct-threads wordcode into 484 `sv_*` handlers / 970 stencils, `--tier=stack`)
```

---

## Core Design Highlights

- **Pinned registers (`preserve_none`):** `11` GPR slots (`r0..r7` architectural + `r8..r10` internal) and `8` hardware `xmm` double registers (`f0..f7`) pinned via Clang's `preserve_none` calling convention.
- **One semantic source ([vm/gen/semantics.qz](vm/gen/semantics.qz)):** every primitive (`20`), wordcode instruction (`76` entries / `139` encoded opcodes), micro-op template (`377` templates → `111,685` Tier-0 stencils with `TPOFF32` local-exec TLS relocations + Tier-1 handlers), and Stack VM handler (`484` concrete `sv_*` / `970` stencils + `ss_*` symbolic siblings) is generated from one Quartz program, including the ELF64 binary stencil extractor.
- **Shape-epoch preservation across calls:** typed + constant hidden classes (`shape_child_v`) track closures, actors, and `@get` targets directly; non-fresh shape/grow transitions bump `g_vm.shape_epoch`; non-inlined calls guard surviving `KShape`s with `SAVE_EPOCH_FP` / `CHECK_EPOCH_FP`.
- **Per-actor Immix GC & Scope Stacks ([vm/rt/gc.qz](vm/rt/gc.qz)):** non-moving per-actor mark-region collector (`32` KiB blocks / `128` B lines) paired with two O(1) lexical bump-pointer scope stacks (`S0` inner scope, `S1` caller-destination scope) verified statically by `vm/bc/verify.qz` and auditable via `--gc-audit`.
- **Quartz language ([SYNTAX.md](SYNTAX.md)):** `22` keywords, unified `fun` parameter rule & flat currying, `def`/`[...]` tables & opened vocabulary blocks (`do … end`), multiple return values (`0..8`), unified `for` & `@iter`, auto-specializing `grow` (`u8`/`i32`/`f64`/`val`) & strings, first-class types / progressive typing / `union`, `@` meta & lexical staging hooks, `@loadstring`/`@loadfile`/`@load`/`@env`, `@micro` DSL emitter, and concurrent `actor` + JIT-erased `extern` C FFI.

---

## Build & CLI Usage

Requires Clang ≥ 19 (built with `clang-22`; `make CC=...` to override).

```bash
make -j$(nproc)              # builds ./quartzvm, ./qvm (-> quartzvm), ./quartz, and test plugin
make -j$(nproc) test         # runs the full differential test suite in parallel (1,432 checks)
make -j$(nproc) bootstrap    # regenerate src/gen/*.c (21 units) from vm/ with ./quartz
make seed                    # refresh cold-start headers, tables, and stencils in src/gen/seed/
make verify-fixpoint         # verify byte-for-byte self-hosting fixpoint of all generated files
```

The VM and the Quartz front end are written in staged Quartz in `vm/` (using `lib/c.qz`, `lib/c_arena.qz`, and `vm/kit/c_kit.qz`); `make bootstrap` compiles the 21 units in parallel with `./quartz` to `src/gen/`, which the C build compiles. The headers (`build/objs.h`, `build/vm.h`), stencils, and semantic tables are generated by `./quartz vm/spec/gen_headers.qz` and `./quartz vm/gen/semantics.qz` when `./quartz` exists, and copied from `src/gen/seed/` on a cold start, so a fresh checkout builds with only a C compiler.

### Quartz Language CLI (`./quartz`)

```bash
./quartz examples/tour.qz                       # run on Tier 0 JIT (default, no Transition-1 PE)
./quartz run --pe examples/tour.qz              # run with Transition-1 symbolic PE first
./quartz run --tier=interp examples/tour.qz     # run on Tier 1 threaded interpreter
./quartz run --tier=stack examples/tour.qz      # run on the stack VM
./quartz emit examples/tour.qz                  # run PE and emit residual .qasm to stdout
./quartz emit examples/tour.qz -o tour.qasm     # emit portable specialized wordcode to a file
./quartz check examples/tour.qz                 # parse, lower & verify only
./quartz --uops --stats --time examples/raymarch.qz
```

| Option | Description |
|---|---|
| `run` / `emit` / `check` | Subcommands (`run` is default; `--emit-bc` / `--qasm` aliases `emit`) |
| `--tier=jit\|interp\|stack` | Select QuartzVM execution tier (`--jit`, `--interp`, `--stack` shorthands) |
| `-o FILE` | Write emitted residual wordcode (`.qasm`) to `FILE` |
| `--pe`, `--no-pe` | Enable or disable Transition-1 symbolic PE (`emit` enables PE by default; `run`/`check` skip PE by default) |
| `--pe-budget=N`, `--pe-rec=N` | Cap PE loop/rec unroll steps (default `-1`, unlimited) or recursive inline depth (default `8`); both imply `--pe` |
| `--no-facts`, `--no-super` | Disable Tier-2 LBBV tile removal or peephole superinstruction fusion |
| `--self-inline=N`, `--gc-stress`, `--gc-audit` | Set recursive self-inline cap (default `4`), force GC on every alloc, or poison freed scope-stack memory |
| `--uops`, `--profile-uops`, `--stats`, `--time`, `--dump FILE` | Inspection, profiling, and code-arena dump |

### Standalone QuartzVM CLI (`./qvm` / `./quartzvm`)

```bash
./qvm tests/t16_paper_trace.qasm                # run wordcode on Tier 0 JIT
./qvm --uops tests/t16_paper_trace.qasm         # print residual 3-address micro-ops
./qvm --tier=interp --stats bench/fib.qasm      # run on Tier 1 interpreter with stats
./qvm --tier=stack tests/t16_paper_trace.qasm   # run on the stack VM
```

`.qasm` is a **valid Quartz DSL subset** (zero string names — every function, global, local, and label is a lexical `<head> <name> = ...` / `let` binding, fields use `sym.<field>`, folded expressions use curried S-expressions `(add (mul r0 3) r1)` with bare atoms, and `block`/`loop`/`when`/`branch` provide structured control flow). The exact same code runs standalone on `./qvm` or inside `./quartz` with Quartz `for`/`if`/`fun` as compile-time macros (see [examples/qasm_dsl.qz](examples/qasm_dsl.qz)):

```quartz
module:
  proto fib = 1
  define fib:
    local n = ()
    local a = ()
    when (lt r0 2):
      ret r0
    end
    local.set n r0
    reg.set r0 (sub.i r0 1)
    call fib
    local.set a r0
    reg.set r0 (sub.i n 2)
    call fib
    ret (add a r0)
  end
  entry fib
end
```

---

## Benchmarks (Are We Fast Yet — All 14 Benchmarks vs LuaJIT)

Measured with `luajit bench/awfy/run.lua` (best of 3 full process runs, ms; higher ratio = Quartz faster than LuaJIT):

| Benchmark | Quartz Tier-1 | LuaJIT `-joff` | **Tier-1 / LJ-off** | Quartz JIT | LuaJIT JIT | **JIT / LuaJIT** |
|---|---:|---:|---:|---:|---:|---:|
| `bounce` | 31.3 ms | 40.2 ms | **1.28×** | 6.9 ms | 10.2 ms | **1.48×** |
| `list` | 40.8 ms | 32.4 ms | 0.79× | 9.4 ms | 21.0 ms | **2.25×** |
| `mandelbrot` | 74.4 ms | 146.4 ms | **1.97×** | 45.1 ms | 37.6 ms | 0.83× |
| `nbody` | 341.8 ms | 259.7 ms | 0.76× | 35.4 ms | 36.2 ms | **1.02×** |
| `permute` | 48.9 ms | 43.2 ms | 0.88× | 10.0 ms | 6.4 ms | 0.64× |
| `queens` | 34.7 ms | 31.9 ms | 0.92× | 7.3 ms | 9.7 ms | **1.33×** |
| `sieve` | 15.7 ms | 33.7 ms | **2.15×** | 7.0 ms | 9.4 ms | **1.33×** |
| `storage` | 52.0 ms | 82.4 ms | **1.58×** | 21.3 ms | 59.5 ms | **2.80×** |
| `towers` | 73.7 ms | 75.5 ms | **1.02×** | 11.0 ms | 16.8 ms | **1.53×** |
| `richards` | 40.3 ms | 38.3 ms | 0.95× | 19.4 ms | 18.9 ms | 0.97× |
| `deltablue` | 19.3 ms | 15.6 ms | 0.81× | 14.8 ms | 16.6 ms | **1.12×** |
| `json` | 16.1 ms | 25.7 ms | **1.59×** | 8.9 ms | 26.9 ms | **3.03×** |
| `cd` | 379.6 ms | 435.5 ms | **1.15×** | 67.0 ms | 363.4 ms | **5.42×** |
| `havlak` | 2584.9 ms | 3376.8 ms | **1.31×** | 1767.2 ms | 2825.8 ms | **1.60×** |
| **Geomean** | — | — | **1.16×** | — | — | **1.53×** |

---

## Examples & Tests

```bash
./quartz examples/tour.qz          # Quartz language tour
./quartz examples/turtle.qz        # Logo / fractal geometry DSL
./quartz examples/raymarch.qz      # 3D SDF CSG & raymarcher DSL
./quartz examples/pipeline.qz      # push-based stream / query transducers
./quartz examples/autodiff.qz      # @-meta dual-number AD & optimizer
./quartz examples/micro_dsl.qz     # first-class staged Quartz: staged fun / staged.jit / staged.text (lib/staged.qz)
./quartz examples/qasm_dsl.qz      # zero-string Quartz-DSL .qasm metaprogramming emitter
./quartz examples/c_vm.qz          # a bytecode VM in C generated from one opcode table (lib/c.qz)
./quartz examples/markup.qz        # opened-block HTML / Markdown builder
./quartz examples/actors.qz        # parallel VM actors + JIT-erased C FFI

make test                          # 1,106 checks across 14 modes, in parallel (`qvm` on .qasm, `quartz` on .qz)
./tests/pe/run.sh                  # 9 PE acceptance tests (.expect / .emit / .roundtrip)
luajit tests/fuzz_lang.lua 300     # Quartz front-end fuzzer vs a reference evaluator
bench/run.sh                       # microbenchmarks vs Lua 5.1 & C -O2
luajit bench/awfy/run.lua          # all 14 AWFY benchmarks vs LuaJIT
```

---

## Documentation & Layout

- **[DESIGN.md](DESIGN.md)** — Opinionated guide to designing and writing idiomatic Quartz programs (vocabularies, `..` spread, `let ..`, activities, `defer`/outcomes, builders, DSLs, states, PE/LBBV design, style, and anti-patterns — all code blocks runnable end to end).
- **[SYNTAX.md](SYNTAX.md)** — Complete Quartz language syntax, staging, and [PE adapter & fast-path guide](SYNTAX.md#12-partial-evaluation-frontend-adapters--avoiding-slow-paths).
- **[SPEC.md](SPEC.md)** — Normative QuartzVM & Quartz architecture specification (including Transition-1 symbolic PE, scope-stack GC, and §15 departures from the paper).

| Path | What |
|---|---|
| `editors/tree-sitter-quartz/` | Tree-sitter grammar + queries (highlights, folds, indents, C injections); `install-nvim.sh` sets up Neovim without touching its config |
| `vm/` | The VM and the Quartz front end, written in staged Quartz (`lib/c.qz` + `lib/c_arena.qz` + `vm/kit/c_kit.qz`); `make bootstrap` compiles the 21 units in parallel to `src/gen/*.c` |
| `vm/spec/` | Single-source specs (`abi.qz`, `bc_spec.qz`, `cli_spec.qz`, `jit_spec.qz`, `lang_spec.qz`) and `gen_headers.qz`, which generates `build/objs.h` and `build/vm.h` |
| `vm/kit/c_kit.qz` | Shared VM staged-C toolkit built on `lib/c.qz` + `lib/c_arena.qz`: `@named hash_map` & `stable_pool` on `grow_vec`, `VmUnwind`, and unwind-safe activities (`with_lock`, `with_root`, `with_catch`, `scoped`, `activity`) |
| `src/gen/*.c` | The 21 generated C translation units compiled by the build (do not edit: regenerate with `make bootstrap`) |
| `src/gen/seed/` | Cold-start headers (`objs.h`, `vm.h`), stencils, and tables, copied to `build/` when there is no `./quartz` yet (`make seed` refreshes them) |
| `src/tilevm_actor.h` | Public C->VM actor embedding header (the only hand-written `.h`; internal `objs.h`/`vm.h` are generated into `build/`) |
| `vm/gen/semantics.qz` | Pure-Quartz staging host (imports `lib/c.qz` + `vm/spec/`): `20` primitives, `76` bytecode entries, `377` templates → `111,685` Tier-0 stencils + Tier-1 handlers, `484` Stack VM handlers / `970` stencils + `ss_*` symbolic siblings, ELF64 stencil extractor (`TPOFF32` TLS) |
| `lib/c.qz`, `lib/c_arena.qz` | The C DSL (`c.unit` / `c.header`, types, declarations, `frame:`/`on_exit:`) and dual-stack `S0`/`S1`/`HEAP` `grow_vec` arenas |
| `lib/io.qz`, `lib/str.qz` | Idiomatic I/O (`Result` union `Ok`/`Err`, `with_file`, `with_pipe`, `exec`), lazy `@iter` zero-materialization `Stream` pipelines (`stream(src):map ...:filter ...:take n`), and string utilities (`split`, `split_iter`, `join`, `trim`, `build`) |
| `lib/staged.qz` | First-class staged Quartz (`staged fun`, `staged.text`/`staged.file` -> hygienic `.qz`, `staged.jit` -> `@loadstring` live LBBV JIT) |
| `lib/qasm.qz` | Dual-backend zero-string `.qasm` DSL (`qasm.text` -> `.qasm` for `qvm`, `qasm.jit` -> live `@micro` closures) |
| `vm/main/{quartz,qvm}.qz` | The **Quartz (`quartz`)** CLI (`run` / `emit` / `check`, tier & PE/JIT options, embedded QuartzVM) and standalone **QuartzVM (`quartzvm` / `qvm`)** CLI (no front end linked) |
| `vm/lang/*.qz` | Modular frontend (`ctx`, `lex`, `parse`, `homes`, `inst`, `lower`, `scope_alloc`, `codegen`, `load`, `unit`): flat `grow_vec` compiler on `S0`/`S1`, `sa_*` escape proof & destination specialization, typed direct-binary emitter, `@load*` compiler -> `lang.c` |
| `vm/sym/*.qz` | Transition-1 Symbolic Stack VM (`ctx`, `state`, `ops`, `merge`, `emit`, `unit`): `SYM_TAG_U`/`SYM_TAG_V` words, `once`/`oid`, `RF_SPEC`/`RF_GENERIC`, loop generalization, `.qasm` `data`/`set.*` materialization -> `sym.c` |
| `vm/jit/*.qz` | Transition-2 LBBV compiler (`ctx`, `state`, `emit`, `inline`, `ops`, `ffi`, `rt`, `unit`): unified `Slot` lattice, `KShape`, shape-epoch preservation, `F2I`/`I2F` constructor tiling, superinstruction fusion, SysV FFI erasure, lazy stubs, Tier-0 & Tier-1 emitters -> `jit.c` |
| `vm/bc/*.qz` | Unified bytecode builder (`build.qz`), static verifier & liveness (`verify.qz`), `.qasm` arena parser/serializer (`qasm.qz`), and `@micro` Proto builder (`micro.qz`) |
| `vm/exec/{runtime,svm}.qz` | Dispatcher tables, `vm_dispatch`, and the Stack VM loader (`svm_thread` for `--tier=stack`, `svm_thread_sym` for `SymCode`) |
| `vm/rt/*.qz` | Focused runtime subsystems: `gc.qz` (Immix + `S0`/`S1` scope stacks), `shape.qz`, `symtab.qz`, `value.qz` + `proto_lookup.qz`, `grow.qz`, `types.qz`, `control.qz` (`NlRec`/`defer`), `io.qz` (`@io`/`@fs`/`@sys`, `Result` union, `File`/subprocesses, `@.iter`/`@.iter_next`, `string` methods), `actor.qz`, and `ffi.qz` |
