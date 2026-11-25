# QuartzVM (`qvm`) & Quartz (`quartz`)

A fast x86-64 VM, JIT, and programming language in which **execution is tiling and optimization is tile removal**, built from *Tile Removal: Unifying a preserve_none Virtual Machine with Single-Pass Partial-Evaluation Copy-and-Patch Compilation*.

The repository builds two cleanly separated executables:
- **`quartzvm` (`qvm`)** — the standalone **QuartzVM** bytecode engine. Executes Quartz-DSL stack wordcode (`.qasm` — a strict valid-Quartz DSL subset with zero string names) on Tier 0 (copy-and-patch x86-64 JIT), Tier 1 (threaded micro-op interpreter), or the independent reference test oracle. Links **zero** frontend code.
- **`quartz`** — the **Quartz** language CLI (`run`, `emit`, `check`). Compiles `.qz` source via **Transition-1 Partial Evaluation & Residualization**, embedding **QuartzVM** to execute pure compile-time expressions (`jit_comptime`) and run the resulting residual wordcode (or emit it directly to `.qasm` for `qvm`).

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

def Vec =                                 -- tables are records, modules and classes
  fun len2 self = self.x * self.x + self.y * self.y
end
Vec@get = Vec                             -- a metatable: method lookup
let v = [x = 3, y = 4, @meta = Vec]
print v:len2                              -- 25
```

**Naming is by the head.** `fun f x = …` names a function; `<word> <name> <args…> = <expr>` lets any word declare
a name, and a word whose metatable has `@named` is told the name it declares. Words before `fun` / `let` / `var`
decorate the definition (`export fun …`). Declarations become a DSL's vocabulary:

```quartz
fun named f = [ @meta = [ @named = fun (self, name) do fun x do f(name, x) end end ] ]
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
let Trace = [ @if = fun (c, phase, v) do print ("@if " .. c.name .. ", phase " .. phase) end ]
let flag = [name = "flag", @meta = Trace]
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
  JIT and the compiler in `boot/` are written with it.
- **[examples/markup.qz](examples/markup.qz)**, **[examples/turtle.qz](examples/turtle.qz)** — document and drawing
  DSLs built on opened blocks.
- **[examples/raymarch.qz](examples/raymarch.qz)** — an SDF scene language; scene builders fold their constant
  geometry at compile time.
- **[examples/autodiff.qz](examples/autodiff.qz)** — one formula, evaluated on doubles or on dual numbers for exact
  derivatives, through operator metamethods.
- **[examples/qasm_dsl.qz](examples/qasm_dsl.qz)**, **[examples/micro_dsl.qz](examples/micro_dsl.qz)** — the VM's own
  assembly (`lib/qasm.qz`) and first-class staged Quartz (`lib/staged.qz`: `staged fun`, `staged.jit`, `staged.text`).

---

## Architecture: Two-Transition Partial Evaluation & Residualization

```
Quartz source (.qz)
   │
   ▼  Transition 1 — `quartz` frontend (boot/lang.qz + embedded QuartzVM comptime, Tier 0 by default)
      Lattice:  Fact (F_DYN, F_VAL, F_FN, F_VOBJ virtual records, F_CLO known closures)
      Reduces:  direct scalar folding (prim_fold1/2), dead branches/bindings, zero-capture V_NONE,
                mixed static/dynamic record fields, known calls beta-reduced or lambda-lifted, pure comptime calls
      Emits:    Residual Stack Wordcode (.qasm)
   │
   ▼  Standalone boundary (`quartz emit file.qz -o out.qasm`  -->  `qvm out.qasm`)
   │
   ▼  Transition 2 — `quartzvm` / `qvm` LBBV compiler (boot/jit.qz)
      Lattice:  Unified Slot (K_DEAD, K_DYN, K_TYPED, K_SHAPE, K_CLOSURE, K_CONST, K_VCLO, K_ALIAS)
                across registers, locals, saved caller windows, VClo upvalues, and virtual multi-returns
      Reduces:  runtime types/shapes/representations (BOX, INT, PTR, F in xmm0..7), shape-epoch
                preservation across calls, direct F2I/I2F type constructors, 3-address BINOP+POP_R
                fusion, inline frames, O(1)-stack hardware TAILCALL + TAILCALL_VCLO, 8-op superinstructions
      Emits:    Residual 3-Address Micro-op Program
                  ├── Tier 0 (`--tier=jit`):    94,182 copy-and-patch x86-64 stencils (293 templates)
                  └── Tier 1 (`--tier=interp`): threaded micro-op interpreter from the same templates

   (Independent test oracle: `boot/oracle.qz` — pure reference wordcode interpreter, never called by PE or JIT)
```

---

## Core Design Highlights

- **Pinned registers (`preserve_none`):** 12 GPRs (`fp, r0..r7, t0..t2`) and all **8 hardware `xmm` double registers (`f0..f7`: `r0..r4` → `f0..f4`, `t0..t2` → `f5..f7`)** are pinned directly via Clang's `preserve_none` calling convention. Register windows (`r1..r7`) survive calls; inner-to-outer home allocation gives innermost float loops `r0..r4` first.
- **One semantic source ([gen/semantics.qz](gen/semantics.qz)):** every primitive and micro-op template is written once in pure Quartz (using our C DSL [lib/c.qz](lib/c.qz)) and generates compile-time folders (`prim_fold1/2`), Tier-0 x86-64 stencils (`94,182` binary stencils with `TPOFF32` local-exec TLS relocations), Tier-1 threaded handlers, and generic fallbacks — plus the ELF64 stencil extractor itself.
- **Shape-epoch preservation across calls:** non-fresh shape/grow transitions bump `g_vm.shape_epoch`; non-inlined calls guard surviving `K_SHAPE`s with a 1-slot GC-safe `SAVE_EPOCH_FP` / `CHECK_EPOCH_FP` pair and reload raw pointers (`LOAD_FP_P`) and doubles (`LOAD_FP_F`) directly.
- **Per-actor Immix GC (`boot/gc.qz`):** non-moving per-actor mark-region collector with line recycling, bump allocation inside tiles, precise root masks, and transactional `OF_CT_FRESH` immortal allocation commit/rollback for compile-time evaluation.
- **Quartz language ([SYNTAX.md](SYNTAX.md)):** unified `fun` parameter rule & flat currying, `def`/`[...]` tables & opened vocabulary blocks (`do … end`), multiple return values (`0..8`) & pure 0-value termination, unified `for` & `@iter`, auto-specializing `grow` & strings, first-class types / progressive typing / `union` application switching, `@` meta hooks, `@micro` staged DSL emitter, and concurrent `actor` + JIT-erased `extern` C FFI.

---

## Build & CLI Usage

Requires Clang ≥ 19 (built with `clang-22`; `make CC=...` to override).

```bash
make -j$(nproc)              # builds ./quartzvm, ./qvm (-> quartzvm), ./quartz, and test plugin
make test                    # runs the full differential test suite in parallel (521 checks)
make bootstrap               # regenerate src/gen/*.c from boot/*.qz with ./quartz
make seed                    # refresh the cold-start stencils and tables in src/gen/seed/ from build/
```

The VM and the Quartz front end are written in Quartz, in `boot/*.qz` on the C DSL (`lib/c.qz`); `make bootstrap`
compiles them with `./quartz` to the C in `src/gen/`, which the build compiles. The stencils and semantic tables are
generated by `./quartz gen/semantics.qz` when `./quartz` exists, and copied from `src/gen/seed/` otherwise, so a
fresh checkout builds with only a C compiler. The bootstrap is a fixed point: a `quartz` built from `src/gen/`
regenerates `src/gen/` and the seeds byte for byte.

### Quartz Language CLI (`./quartz`)

```bash
./quartz examples/tour.qz                       # run on Tier 0 JIT (default)
./quartz run --tier=interp examples/tour.qz     # run on Tier 1 threaded interpreter
./quartz run --tier=oracle examples/tour.qz     # run on reference test oracle
./quartz emit examples/tour.qz                  # print residual stack wordcode to stdout
./quartz emit examples/tour.qz -o tour.qasm     # emit residual wordcode to a file
./quartz check examples/tour.qz                 # parse, partially evaluate & verify only
./quartz --no-pe --tier=oracle examples/tour.qz # bypass Transition-1 PE (differential check)
./quartz --uops --stats --time examples/raymarch.qz
```

| Option | Description |
|---|---|
| `run` / `emit` / `check` | Subcommands (`run` is default; `--emit-bc` / `--qasm` aliases `emit`) |
| `--tier=jit\|interp\|oracle` | Select QuartzVM execution tier (`--jit`, `--interp`, `--oracle` shorthands) |
| `-o FILE` | Write emitted residual wordcode (`.qasm`) to `FILE` |
| `--no-pe` | Disable Transition-1 PE (and comptime evaluation) |
| `--ct-tier=jit\|interp` | Tier that runs comptime evaluation (`--ct-jit` default, `--ct-interp`) |
| `--no-facts`, `--no-super` | Disable Tier-2 LBBV tile removal or peephole superinstruction fusion |
| `--self-inline=N`, `--gc-stress` | Set recursive self-inline cap (default `4`), or force GC on every alloc |
| `--uops`, `--profile-uops`, `--stats`, `--time`, `--dump FILE` | Inspection, profiling, and code-arena dump |

### Standalone QuartzVM CLI (`./qvm` / `./quartzvm`)

```bash
./qvm tests/t16_paper_trace.qasm                # run wordcode on Tier 0 JIT
./qvm --uops tests/t16_paper_trace.qasm         # print residual 3-address micro-ops
./qvm --tier=interp --stats bench/fib.qasm      # run on Tier 1 interpreter with stats
./qvm --tier=oracle tests/t16_paper_trace.qasm  # run on reference bytecode oracle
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
| `bounce` | 38.5 ms | 45.8 ms | **1.19×** | 9.4 ms | 10.4 ms | **1.11×** |
| `list` | 53.9 ms | 34.9 ms | 0.65× | 11.2 ms | 16.3 ms | **1.46×** |
| `mandelbrot` | 156.9 ms | 213.3 ms | **1.36×** | 55.2 ms | 50.6 ms | 0.92× |
| `nbody` | 561.1 ms | 428.3 ms | 0.76× | 58.0 ms | 45.4 ms | 0.78× |
| `permute` | 54.7 ms | 57.9 ms | **1.06×** | 11.1 ms | 9.9 ms | 0.89× |
| `queens` | 38.8 ms | 37.8 ms | 0.97× | 10.0 ms | 11.4 ms | **1.14×** |
| `sieve` | 26.8 ms | 41.5 ms | **1.55×** | 15.7 ms | 12.3 ms | 0.78× |
| `storage` | 132.6 ms | 101.1 ms | 0.76× | 29.2 ms | 64.6 ms | **2.22×** |
| `towers` | 106.1 ms | 98.9 ms | 0.93× | 16.0 ms | 24.4 ms | **1.53×** |
| `richards` | 55.8 ms | 51.4 ms | 0.92× | 27.0 ms | 23.2 ms | 0.86× |
| `deltablue` | 38.1 ms | 19.2 ms | 0.50× | 29.9 ms | 18.7 ms | 0.63× |
| `json` | 27.5 ms | 34.3 ms | **1.25×** | 16.9 ms | 26.8 ms | **1.58×** |
| `cd` | 404.8 ms | 529.9 ms | **1.31×** | 85.9 ms | 310.8 ms | **3.62×** |
| `havlak` | 2834.2 ms | 3421.2 ms | **1.21×** | 1432.9 ms | 2580.5 ms | **1.80×** |
| **Geomean** | — | — | **0.99×** | — | — | **1.23×** |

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

make test                          # 521 differential checks, in parallel (qvm on .qasm, quartz on .qz)
luajit tests/fuzz_lang.lua 300     # Quartz front-end fuzzer vs a reference evaluator
luajit tests/fuzz.lua 500          # QuartzVM bytecode fuzzer (JIT + Tier-1 vs oracle)
bench/run.sh                       # microbenchmarks vs Lua 5.4 & C -O2
luajit bench/awfy/run.lua          # all 14 AWFY benchmarks vs LuaJIT
```

---

## Documentation & Layout

- **[SYNTAX.md](SYNTAX.md)** — Complete Quartz language syntax & semantics reference.
- **[SPEC.md](SPEC.md)** — Normative QuartzVM & Quartz architecture specification (including §16 departures from the paper).

| Path | What |
|---|---|
| `editors/tree-sitter-quartz/` | Tree-sitter grammar + queries (highlights, folds, indents, C injections); `install-nvim.sh` sets up Neovim without touching its config |
| `boot/*.qz` | The VM and the Quartz front end, in Quartz on the C DSL; `make bootstrap` compiles each `boot/M.qz` to `src/gen/M.c` (`boot/spec/` holds the shared specs: model, language tables, CLI) |
| `src/gen/*.c` | The generated C the build compiles (do not edit: regenerate with `make bootstrap`) |
| `src/gen/seed/` | Cold-start stencils and tables, copied to `build/` when there is no `./quartz` yet (`make seed` refreshes them) |
| `src/objs.h`, `src/vm.h`, `src/tilevm_actor.h` | Hand-written headers: the value ABI (`NFREGS = 8`, tags, `i2d`, `val_todbl`), the VM interface, the actor C API |
| `gen/semantics.qz` | Pure-Quartz staging host (imports `lib/c.qz`): primitives, bytecode table, 293 templates → 94,182 Tier-0 stencils + Tier-1 handlers, semantic tables, ELF64 stencil extractor (`TPOFF32` TLS) |
| `lib/c.qz` | The C DSL: C as staged Quartz (`c.unit` / `c.header`, types, declarations, decorators, statements, `raw.*`) |
| `lib/staged.qz` | First-class staged Quartz (`staged fun`, `staged.text`/`staged.file` -> hygienic `.qz`, `staged.jit` -> `@loadstring` live LBBV JIT) |
| `lib/qasm.qz` | Dual-backend zero-string `.qasm` DSL (`qasm.text` -> `.qasm` for `qvm`, `qasm.jit` -> live `@micro` closures) |
| `boot/quartz_main.qz`, `boot/qvm_main.qz` | The **Quartz (`quartz`)** CLI (`run` / `emit` / `check`, tier & PE/JIT options, embedded QuartzVM) and the standalone **QuartzVM (`quartzvm` / `qvm`)** CLI (no front end linked) |
| `boot/lang.qz` | Quartz front end: lexer, parser, Transition-1 unified PE (`Fact` lattice: `F_VAL`, `F_FN`, `F_VOBJ`, `F_CLO`; known calls beta-reduced or lambda-lifted), embedded `jit_comptime()`, inner-to-outer register homes, residual wordcode emitter |
| `boot/jit.qz` | Transition-2 LBBV compiler over unified `Slot` lattice, `KShape`, shape-epoch preservation, `F2I`/`I2F` constructor tiling, `BINOP+POP_R` 3-address fusion, `jit_comptime()`, Tier-0 & Tier-1 emitters |
| `boot/asm.qz` | Quartz-DSL `.qasm` reader/lowerer (valid `.qz` DSL subset, zero strings), incremental comptime thunk assembly/pop, load-time verifier & backward liveness (`live`, `ret_live`, `shape_pure`) |
| `boot/oracle.qz` | Pure independent reference bytecode interpreter (`--tier=oracle`, tests only) |
| `boot/grow.qz` | Auto-specializing `grow` buffer + JIT-inlined `@iter`, first-class types, `union`, `string`, root `__meta` |
| `boot/actor.qz` | Concurrent OS-thread VM actors, zero-copy `grow` slabs, declarative `extern` + JIT-erased C FFI |
| `boot/micro.qz` | Unified GC-safe binary `Proto` builder (`@micro`) feeding `asm_register_proto` -> LBBV / Tier 0 / Tier 1 / oracle |
| `boot/gc.qz` | Non-moving per-actor Immix collector + transactional `OF_CT_FRESH` immortal allocation |
| `boot/shape.qz`, `boot/value.qz`, `boot/runtime.qz` | Lock-free cached hidden classes, `vm_dispatch`, resolver trampoline, comptime sandbox check (`vm_ct_verify`), Tier-1 profiling prefix handler |
