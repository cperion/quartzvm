# QuartzVM (`qvm`) & Quartz (`quartz`) v0.2.0

A fast x86-64 VM, JIT, and programming language in which **execution is tiling and optimization is tile removal**, built from *Tile Removal: Unifying a preserve_none Virtual Machine with Single-Pass Partial-Evaluation Copy-and-Patch Compilation*.

The repository builds two cleanly separated executables:
- **`quartzvm` (`qvm`)** — the standalone **QuartzVM** bytecode engine. Executes Quartz-DSL stack wordcode (`.qasm` — a strict valid-Quartz DSL subset with zero string names) on Tier 0 (copy-and-patch x86-64 JIT), Tier 1 (threaded micro-op interpreter), or the stack VM (direct-threaded wordcode handlers generated from [`vm/gen/semantics.qz`](vm/gen/semantics.qz)). Links **zero** frontend code.
- **`quartz`** — the **Quartz** language CLI (`run`, `emit`, `aot`, `check`, `lsp`). Lowers `.qz` source via AST -> QIR ([`vm/lang/qir_gen.qz`](vm/lang/qir_gen.qz)) with static scope-stack escape analysis (`S0`/`S1`) and unified **QIR Partial Evaluation** ([`vm/qir/pe.qz`](vm/qir/pe.qz)) by default (`--no-pe` skips it), then lowers verified QIR via [`vm/qir/lower.qz`](vm/qir/lower.qz) to QuartzVM Wordcode: `run` executes on Tier 0 JIT / Tier 1 / stack VM (with Wordcode interpreter PE [`L(W)`](vm/qir/wc_pe.qz) and guarded cycle fusion), `aot` compiles to relocatable `.qbin` (persisting verified Wordcode without frontend QIR), `emit` writes portable residual `.qasm`, `check` runs error-recovering checking + symbolic QIR PE diagnostics, and `lsp` starts the built-in LSP server ([`lib/lsp.qz`](lib/lsp.qz)).

---

## The Quartz Language

Quartz is small and regular: calls by juxtaposition, tables for everything, one rule for naming things, and
metatables (`@` hooks) that reach all the way into control flow. The compiler partially evaluates the program, so
the abstractions you build from these pieces mostly disappear before the code runs. Full reference:
**[docs/language/SYNTAX.md](docs/language/SYNTAX.md)**.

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

## Architecture: Recursive QIR Partial Evaluation & Eager/Lazy LBBV

```text
Quartz source (.qz)
   │  [vm/lang/]     lex, parse, AST -> QIR (`qir_gen.qz`), `sa_*` scope-stack escape proof (S0 / S1)
   ▼
   ┌───────────────────► Unified QIR Partial Evaluator (`vm/qir/pe.qz`)
   │                        Default for `quartz run`, `aot`, `emit`, and `check`; `--no-pe` disables guest PE
   │                        Single symbolic heap: `Constant | Dynamic | Ref` (`QPeVObj` scalar replacement for
   │                                              tables, grows, closures, alias tracking, shape/type/range PE)
   │                        Lowers via `vm/qir/lower.qz`: `qir_analyze` -> `qir_regalloc` -> verified Wordcode
   │
   │  Standalone boundary (`quartz emit file.qz -o out.qasm`  -->  `qvm out.qasm`)
   │
   │  `quartzvm` / `qvm` LBBV compiler (`vm/jit/`) — lazy for JIT, eager worklist (`sbbv.qz`) for `.qbin` AOT
   │     State:    Orthogonal `(Fact, VVal, PhysReg)` over `js.v[0..10]` with exact O(1)
   │               refcounts (`each_vval` / `verify_js`), locals, `LOC_VVIEW` (zero-alloc C-struct views
   │               over `GK_CARRAY`), `KShape`, and `VRet`
   │     Reduces:  runtime types/shapes/representations (BOX, INT, PTR, F in xmm0..7), shape-epoch
   │               preservation across calls, symbolic length intervals (`FK_RANGE`: unchecked
   │               `_NB` grow accesses & overflow-free `i32` ops), Patricia guard trees (`SK_GTREE`),
   │               F2I/I2F tiling, ONE universal parallel mover (`emit_abi_moves`), O(1)-stack TAILCALL,
   │               superinstruction fusion, and typed TraceOp AVX2+FMA loop vectorization (`vm/jit/vec.qz`)
   │     Emits:    Residual 3-Address Micro-op Program
   │                 ├── Tier 0 (`--tier=jit`):    111,035 copy-and-patch x86-64 stencils (498 templates)
   │                 └── Tier 1 (`--tier=interp`): threaded micro-op interpreter from the same semantics
   │
   └── Version Cycle Closure ──► `H_0` Version-Tree Rebake & curried closure-cycle fusion (`wc_pe.qz`)
                                 guarded composition (`vm/qir/wc_pe.qz`)

   (Stack VM: `vm/exec/svm.qz` direct-threads wordcode into 492 `sv_*` handlers (`svm_gen.c`), `--tier=stack`)
```

Full architectural reference: **[docs/architecture/QIR_PE.md](docs/architecture/QIR_PE.md)** (documentation hub: **[docs/README.md](docs/README.md)**).

---

## Core Design Highlights

- **Pinned registers (`preserve_none`):** `11` GPR slots (`r0..r7` architectural + `r8..r10` internal) and `8` hardware `xmm` double registers (`f0..f7`) pinned via Clang's `preserve_none` calling convention.
- **One semantic source ([vm/gen/semantics.qz](vm/gen/semantics.qz)):** every primitive (`20`), wordcode instruction (`80` entries), micro-op template (`498` templates including AVX2+FMA vectorization templates → `111,035` Tier-0 stencils with `TPOFF32` local-exec TLS relocations + Tier-1 handlers), and Stack VM handler (`492` `sv_*` handlers) is generated from one Quartz program, including the ELF64 binary stencil extractor.
- **Shape-epoch preservation across calls:** typed + constant hidden classes (`shape_child_v`) track closures, actors, and `@get` targets directly; non-fresh shape/grow transitions bump `g_vm.shape_epoch`; non-inlined calls guard surviving `KShape`s with `SAVE_EPOCH_FP` / `CHECK_EPOCH_FP`.
- **Per-actor Immix GC & Scope Stacks ([vm/rt/gc.qz](vm/rt/gc.qz)):** non-moving per-actor mark-region collector (`32` KiB blocks / `128` B lines) paired with two O(1) lexical bump-pointer scope stacks (`S0` inner scope, `S1` caller-destination scope) for tables, grows (including in-place `gc_sextend` buffer growth), strings, and closures (`NEWCLO_S0`/`NEWCLO_S1`), verified statically by `vm/bc/verify.qz` and auditable via `--gc-audit` (which also runs the 7-invariant `verify_js` JIT state verifier).
- **Quartz language ([docs/language/SYNTAX.md](docs/language/SYNTAX.md)):** `22` keywords, unified `fun` parameter rule & flat currying, `def`/`[...]` tables & opened vocabulary blocks (`do … end`), multiple return values (`0..8`), unified `for` & `@iter`, auto-specializing `grow` (`u8`/`i32`/`f64`/`val`/`carray`) & strings, first-class types / progressive typing / `union`, `@` meta & lexical staging hooks, `@loadstring`/`@loadfile`/`@load`/`@env`, `@micro` DSL emitter, and concurrent `actor` + JIT-erased SysV `extern` C FFI.

---

## Build & CLI Usage

Requires Clang ≥ 19 (built with `clang-22`; `make CC=...` to override).

```bash
make -j$(nproc)              # builds ./quartzvm, ./qvm (-> quartzvm), ./quartz, and test plugin
make -j$(nproc) test         # runs the test suite in parallel (e.g. `tests/t*.qz`, `tests/check/`, `tests/lsp/`; `make test-gc` sets `GC_STRESS=1`)
make -j$(nproc) bootstrap    # regenerate src/gen/*.c (23 units) from vm/ with ./quartz
make seed                    # refresh cold-start headers, tables, and stencils in src/gen/seed/
make verify-fixpoint         # verify byte-for-byte self-hosting fixpoint of all generated files
```

The VM and the Quartz front end are written in staged Quartz in `vm/` (using `lib/c.qz`, `lib/c_arena.qz`, and `vm/kit/c_kit.qz`); `make bootstrap` compiles the 23 units in parallel with `./quartz` to `src/gen/`, which the C build compiles. The headers (`build/objs.h`, `build/vm.h`), stencils, semantic tables, and resident prelude (`build/prelude_gen.h`, emitted from `vm/prelude/prelude.qz` via `QUARTZ_NO_PRELUDE=1 ./quartz emit`) are generated by `./quartz vm/spec/gen_headers.qz` and `./quartz vm/gen/semantics.qz` when `./quartz` exists, and copied from `src/gen/seed/` on a cold start, so a fresh checkout builds with only a C compiler.

### Quartz Language CLI (`./quartz`)

```bash
./quartz examples/tour.qz                       # run with QIR PE (default) on Tier 0 JIT
./quartz run --pe examples/tour.qz              # run with unlimited QIR PE budget first
./quartz run --tier=interp examples/tour.qz     # run on Tier 1 threaded interpreter
./quartz run --tier=stack examples/tour.qz      # run on the stack VM
./quartz emit examples/tour.qz                  # run PE and emit residual .qasm to stdout
./quartz emit examples/tour.qz -o tour.qasm     # emit portable specialized wordcode to a file
./quartz check examples/tour.qz                 # parse with error recovery, verify & symbolic check (`--no-pe` skips `sym_check`)
./quartz lsp                                    # launch the built-in Language Server Protocol server over stdio
./quartz --uops --stats --time examples/raymarch.qz
```

| Option | Description |
|---|---|
| `run` / `emit` / `check` / `lsp` | Subcommands (`run` is default; `--emit-bc` / `--qasm` aliases `emit`) |
| `--tier=jit\|interp\|stack` | Select QuartzVM execution tier (`--jit`, `--interp`, `--stack` shorthands) |
| `-o FILE`, `--output FILE` | Write emitted residual wordcode (`.qasm`) to `FILE` |
| `--pe`, `--no-pe` | Enable or disable QIR partial evaluation (on by default for `run`, `aot` and `emit`; `check` runs symbolic checks unless `--no-pe`) |
| `--pe-budget=N` | Cap PE loop/rec unroll steps (default `8` for `run`, `aot` and `emit`; `-1` = unlimited); implies `--pe`. Inlining depth is bounded by a native stack guard |
| `--no-facts`, `--no-super`, `--no-vec` | Disable Tier-2 LBBV tile removal, peephole superinstruction fusion, or AVX2+FMA loop vectorization |
| `--cap=N` | Max versions per bytecode position before generic fallback (`1..255`, default `255`) |
| `--self-inline=N`, `--gc-stress[=N]`, `--gc-audit` | Set recursive self-inline cap (default `2`), force GC every `N` allocs (default `13`; `1` = every alloc), or poison freed scope-stack memory + enable `verify_js` |
| `--uops`, `--uops-qz`, `--profile-uops`, `--stats`, `--time`, `--dump FILE` | Inspection (raw or registerized Quartz micro-ops), profiling, and compiled code-arena dump |
| `--pretty-errors`, `--no-pretty-errors`, `-V` / `--version` | Control caret-underlined error snippets (auto on TTY) or print version (`0.2.0`) |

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

## Benchmarks (Are We Fast Yet — All 14 Benchmarks vs LuaJIT and Node)

Measured with `luajit bench/awfy/run.lua 5` (best of up to 5 full process runs per cell, each cell stopping after
1 s of runs; higher ratio = Quartz faster) on 2026-12-12, in the laptop's low-power profile. LuaJIT is 2.1, Node is
v22 (V8). The runner expects the AWFY reference harnesses in `bench/awfy/ref` (git-ignored; `git clone --depth 1
https://github.com/smarr/are-we-fast-yet bench/awfy/ref`, or set `AWFY_REF`) and stops if they, `luajit`, or `node`
are missing. **AOT** is `quartz aot` (QIR PE + Eager LBBV to a `.qbin`, built once and not timed); its time is loading the
`.qbin` plus running it. (On the unified QIR PE + Eager LBBV architecture, `luajit bench/awfy/run.lua 3 10` at scale 10
measures **1.69×** JIT / **1.74×** AOT geomean vs LuaJIT and **1.46×** JIT / **1.50×** AOT vs Node.) Raw baseline results: [`bench/awfy/results_2026-12-12d.txt`](bench/awfy/results_2026-12-12d.txt).

| Benchmark | Quartz Tier-1 | LuaJIT `-joff` | **Tier-1 / LJ-off** | Quartz JIT | Quartz AOT | LuaJIT JIT | **JIT / LuaJIT** | **AOT / LuaJIT** |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `bounce` | 28.2 ms | 43.3 ms | **1.54×** | 10.0 ms | 10.1 ms | 8.0 ms | 0.80× | 0.79× |
| `list` | 34.3 ms | 35.4 ms | **1.03×** | 16.7 ms | 15.8 ms | 17.1 ms | **1.02×** | **1.08×** |
| `mandelbrot` | 75.4 ms | 214.4 ms | **2.84×** | 49.8 ms | 48.8 ms | 46.5 ms | 0.93× | 0.95× |
| `nbody` | 281.5 ms | 427.8 ms | **1.52×** | 44.3 ms | 43.3 ms | 43.1 ms | 0.97× | 1.00× |
| `permute` | 22.2 ms | 52.7 ms | **2.37×** | 8.4 ms | 8.1 ms | 9.2 ms | **1.10×** | **1.14×** |
| `queens` | 23.5 ms | 33.9 ms | **1.44×** | 8.8 ms | 7.1 ms | 10.5 ms | **1.19×** | **1.48×** |
| `sieve` | 26.3 ms | 39.3 ms | **1.49×** | 11.6 ms | 9.5 ms | 10.5 ms | 0.91× | **1.11×** |
| `storage` | 24.4 ms | 97.7 ms | **4.00×** | 13.1 ms | 11.6 ms | 63.4 ms | **4.84×** | **5.47×** |
| `towers` | 51.5 ms | 95.4 ms | **1.85×** | 15.5 ms | 14.3 ms | 21.2 ms | **1.37×** | **1.48×** |
| `richards` | 27.6 ms | 49.3 ms | **1.79×** | 14.5 ms | 12.4 ms | 21.5 ms | **1.48×** | **1.73×** |
| `deltablue` | 43.3 ms | 16.9 ms | 0.39× | 36.9 ms | 27.4 ms | 16.0 ms | 0.43× | 0.58× |
| `json` | 27.7 ms | 29.5 ms | **1.06×** | 21.4 ms | 17.7 ms | 22.4 ms | **1.05×** | **1.27×** |
| `cd` | 239.3 ms | 428.5 ms | **1.79×** | 99.9 ms | 88.0 ms | 241.3 ms | **2.42×** | **2.74×** |
| `havlak` | 1067.2 ms | 2773.5 ms | **2.60×** | 603.7 ms | 549.7 ms | 2212.0 ms | **3.66×** | **4.02×** |
| **Geomean** | — | — | **1.63×** | — | — | — | **1.29×** | **1.44×** |

At the standard sizes Node never finishes under ~107 ms (its startup alone, in this power profile), so Quartz is
**5.08×** (JIT) and **5.70×** (AOT) faster than Node by geomean; `havlak` is the only benchmark Node wins at this size.

### Steady State (After Compilation)

The standard AWFY sizes run for 7–60 ms, so they mostly measure startup and warm-up: in `deltablue`, most of the
JIT's 37 ms is LBBV compiling, which AOT cuts to 27 ms. Running every benchmark 10× longer (`luajit
bench/awfy/run.lua 5 10`) and comparing only the extra time isolates compiled-code speed:

| Benchmark | JIT / LuaJIT | AOT / LuaJIT | JIT / Node | AOT / Node |
|---|---:|---:|---:|---:|
| `bounce` | **1.20×** | **1.27×** | 0.51× | 0.54× |
| `list` | **1.57×** | **1.56×** | 0.37× | 0.37× |
| `mandelbrot` | 0.99× | 0.98× | 0.93× | 0.93× |
| `nbody` | **1.05×** | **1.06×** | 0.60× | 0.61× |
| `permute` | 0.55× | 0.56× | 0.93× | 0.94× |
| `queens` | **1.86×** | **1.90×** | 0.97× | 0.98× |
| `sieve` | **1.30×** | **1.29×** | 0.90× | 0.89× |
| `storage` | **7.19×** | **7.05×** | **1.23×** | **1.21×** |
| `towers` | **2.01×** | **2.04×** | 0.92× | 0.93× |
| `richards` | **3.31×** | **3.39×** | 0.40× | 0.41× |
| `deltablue` | **6.84×** | **6.26×** | **1.05×** | 0.96× |
| `json` | **3.74×** | **3.78×** | **1.54×** | **1.56×** |
| `cd` | **5.10×** | **5.06×** | 0.70× | 0.69× |
| `havlak` | **4.62×** | **4.53×** | 0.30× | 0.29× |
| **Geomean** | **2.23×** | **2.23×** | **0.73×** | **0.73×** |

Against LuaJIT, steady-state Quartz is ahead on 12 of 14 benchmarks (behind on `permute` and even on `mandelbrot`).
Against V8's compiled code it is behind overall (**0.73×**): ahead on `json`, `storage`, and `deltablue`, behind most
on `havlak` (~3×), `list`, `richards`, `bounce`, and `nbody`. AOT matches the JIT once compiled; its advantage is
startup.

### One Core

V8 compiles and collects garbage on background threads, so on an idle multi-core machine part of its work is free.
Pinned to one core (`taskset -c 0 luajit bench/awfy/run.lua 5 1`, 2026-12-12, before the Fibonacci inliner),
Quartz and LuaJIT stay the same while Node slows down by up to 2× (`havlak` 336 → 629 ms, `cd` 182 → 303 ms):
Quartz is then **6.22×** (JIT) and **6.93×** (AOT) faster than Node by geomean at the standard sizes, and
`havlak` narrows to 0.90×. Raw results: [`bench/awfy/results_2026-12-12_1core.txt`](bench/awfy/results_2026-12-12_1core.txt).

### Predictability

LBBV compiles each `(bytecode position, known types)` version the first time it is reached — no hotness counters, no trace selection, no aborts, `0 generic fallbacks` on every benchmark — so a deterministic program builds the same code on every run. User-space cycles for `permute`, 10 consecutive runs each (`perf stat -e cycles:u`):

```
LuaJIT:      226M  13M  1078M  230M  244M  248M  12M  263M  118M  22M
Quartz JIT:   18M  18M    18M   18M   21M   20M  18M   19M   18M  18M
Quartz AOT:   16M  16M    16M   16M   16M   16M  16M   16M   17M  16M
```

The tables report best-of-N, which shows LuaJIT's fastest runs; its median `permute` run here is ~228M cycles, ~12× Quartz.

### Real Workloads

Every program below is plain Quartz, compared with the same program written idiomatically for each runtime; every
pair produces the same output. Raw results: [`bench/races_2026-12-11.txt`](bench/races_2026-12-11.txt) and
[`bench/rails/results_2026-12-12.txt`](bench/rails/results_2026-12-12.txt).

**A web framework.** [`examples/quartz_rails.qz`](examples/quartz_rails.qz) is a single-file HTTP/1.1 framework:
incremental parsing, keep-alive, `SO_REUSEPORT` epoll workers as actors, streaming views, and
[`lib/immdb.qz`](lib/immdb.qz), a pure-Quartz B+tree database the workers share through `mmap`.
[`bench/rails/run_http.sh`](bench/rails/run_http.sh) serves the same app from Node (`node:http` + SQLite), measured
with `ab -k -n 40000 -c 32` over loopback (2026-12-12, low-power profile), 0 failed requests on every run:

| Requests per second | Quartz | Node | **Quartz / Node** |
|---|---:|---:|---:|
| `GET /posts` (cached HTML), 1 worker | 87,372 | 26,805 | **3.26×** |
| `GET /posts`, 4 workers | 106,675 | 64,176 | **1.66×** |
| `GET /api/posts/2` (database read + JSON), 1 worker | 46,448 | 21,675 | **2.14×** |
| `GET /api/posts/2`, 4 workers | 112,227 | 52,840 | **2.12×** |

In JavaScript the fast embedded database is SQLite, written in C; Quartz's is a B+tree written in Quartz. `ab` is a
single-threaded client and is likely the limit at ~110k req/s. (The script also runs Bun, whose numbers did not
scale from 1 to 4 workers in this setup; they are left out until that is understood.)

**Strings and objects: CSV → JSON.** [`examples/csv2json.qz`](examples/csv2json.qz) is an RFC 4180 reader that compiles
the header row into a frozen 4-opcode schema bytecode VM (`@.freeze`) and writes JSON straight from the source bytes, against
[`bench/csv2json.lua`](bench/csv2json.lua) and [`bench/csv2json.js`](bench/csv2json.js). Input: 300,000 rows, 16.4 MB
from [`bench/gen_csv.lua`](bench/gen_csv.lua) (quoted fields with commas, doubled quotes and line breaks, empty fields,
non-ASCII text); best of 5 conversions in one process, byte-identical output (2026-12-11, performance profile):

| | Time | **vs Quartz JIT** |
|---|---:|---:|
| Quartz AOT | 121.2 ms | — |
| Quartz JIT | 122.7 ms | — |
| Node | 651.0 ms | **5.3× slower** |
| LuaJIT 2.1 | 712.7 ms | **5.8× slower** |

**Actors.** Quartz actors are OS threads with their own heaps; Node's equivalent is `worker_threads`
(2026-12-11, performance profile):

| | Quartz | Node | **Quartz / Node** |
|---|---:|---:|---:|
| Log pipeline: 1M lines, split → parser actor → aggregator actor ([`bench/actors_pipeline.qz`](bench/actors_pipeline.qz)) | 284 ms | 412 ms | **1.45×** |
| Ping-pong round trip of a small record ([`bench/actors_race.qz`](bench/actors_race.qz)) | 6.76 µs | 10.06 µs | **1.49×** |

**FFI.** 10M calls to libm `hypot` through `extern` take 45.1 ms, against 40.9 ms for LuaJIT's `ffi` and 41.3 ms
for C ([`bench/ffi_calls.qz`](bench/ffi_calls.qz)). On a 200,000-particle simulation
([`bench/ffi_race.qz`](bench/ffi_race.qz)), plain `grow.f64` arrays run in 12.2 ms (C 8.0, LuaJIT 18.9, Node 34.6);
the same physics over an array of C structs takes 110 ms, against 30 ms for LuaJIT and C. Struct access itself
compiles to direct loads (a flat `grow.f64` with the same layout is no faster); the weak spot is float-heavy loop
bodies with more live values than the JIT's eight pinned XMM registers, which spill intermediates to the frame and
rebuild float constants at each use.

```bash
./bench/rails/run_http.sh                                   # HTTP: Quartz vs Node (and Bun)
luajit bench/gen_csv.lua > /tmp/bench.csv
./quartz bench/csv2json.qz /tmp/bench.csv                   # Quartz JIT
node bench/csv2json.js /tmp/bench.csv /tmp/out.json         # Node
luajit bench/csv2json.lua /tmp/bench.csv /tmp/out.json      # LuaJIT
luajit bench/gen_log.lua > /tmp/access.log
./quartz bench/actors_pipeline.qz /tmp/access.log           # actors; node bench/actors_pipeline.js for Node
```

---

## Examples & Tests

```bash
./quartz examples/tour.qz          # Quartz language tour
./quartz examples/metatrace.qz     # auto-metatracing guide: direct-threaded tailcall VMs + @.freeze/@.stable
./quartz examples/qpeg.qz          # LPeg-style PEG VM built on metatracing (lib/qpeg.qz)
./quartz --no-pe examples/vtrace_showcase.qz  # Version-Cycle Tracing showcase (lib/vtrace.qz)
./quartz --no-pe examples/forth_vtrace.qz     # Virtual-stack & recursive Forth JIT via lib/vtrace.qz
./quartz --no-pe examples/qpeg_vtrace.qz      # Native-stack PEG engine via lib/vtrace.qz
./quartz --no-pe examples/ast_jit_vtrace.qz   # Direct AST-walking JIT (pc = node_id) via lib/vtrace_ast.qz
./quartz --no-pe examples/lex_parse_vtrace.qz # Fused Lexer >>= Parser coroutine VMs via CPS `State` (lib/vtrace.qz)
./quartz examples/turtle.qz        # Logo / fractal geometry DSL
./quartz examples/raymarch.qz      # 3D SDF CSG & raymarcher DSL
./quartz examples/pipeline.qz      # push-based stream / query transducers
./quartz examples/autodiff.qz      # @-meta dual-number AD & optimizer
./quartz examples/micro_dsl.qz     # first-class staged Quartz: staged fun / staged.jit / staged.text (lib/staged.qz)
./quartz examples/qasm_dsl.qz      # zero-string Quartz-DSL .qasm metaprogramming emitter
./quartz examples/c_vm.qz          # a bytecode VM in C generated from one opcode table (lib/c.qz)
./quartz examples/c_scope_grow.qz  # dual-stack S0/S1 systems C programming (lib/c_arena.qz)
./quartz examples/markup.qz        # opened-block HTML / Markdown builder
./quartz examples/actors.qz        # parallel VM actors + JIT-erased C FFI
./quartz examples/vectorization.qz # AVX2+FMA loop vectorization across f64/i32/u8
./quartz examples/immdb_demo.qz    # persistent Immix-on-mmap KV database (lib/immdb.qz)
./quartz examples/forth.qz         # Forth interpreter with register-pinned tailcall dispatch + PE
./quartz examples/forth_direct.qz  # direct-threaded Forth variant
./quartz examples/lua_vm.qz        # Lua 5.4.8 bytecode VM (+ examples/lua2qz.qz transpiler)
./quartz --no-pe examples/lua55_meta.qz # Lua 5.5.1 .luac bytecode VM (@.freeze/@.stable)
./quartz examples/monad_vm.qz      # 32-register curried tailcall monad guest VM (6 hot pinned regs + 26 cold bank regs)
./quartz examples/lua55_monad.qz --bench # Curried tailcall monad Lua 5.5.1 .luac VM (beats C Lua 5.4 on all 5 benches, beats LuaJIT on tbl.x)
./quartz examples/quartz_rails.qz  # epoll-actor web framework + pull streams + ImmDB
./quartz examples/onebrc.qz        # Pure-Quartz 1BRC actor + tail-call parser
./quartz examples/futamura_staged.qz # staged Futamura projection walkthrough
./quartz examples/sdl3_demo.qz     # SDL3 window/GPU demo (`lib/sdl3.qz`, graphical/desktop)
./quartz examples/powder_toy.qz    # SDL3 cellular-automaton sandbox
./quartz examples/staged_actor_shader.qz # staged actor GPU shader demo

./tests/run.sh tests/t*.qz         # 912 checks across 8 modes (`+ GC_STRESS=1` for 14 modes); also `./tests/run.sh tests/check/*.qz`, `bash tests/lsp/test_lsp.sh`, `make test-embed`
./tests/pe/run.sh                  # 9 PE acceptance tests (.expect / .emit / .roundtrip)
luajit tests/fuzz_lang.lua 300     # Quartz front-end fuzzer vs a reference evaluator
bench/run.sh                       # microbenchmarks vs Lua 5.4 & C -O2 (last run: bench/results.txt)
luajit bench/awfy/run.lua 5        # all 14 AWFY benchmarks: interp, JIT, AOT vs LuaJIT and Node (needs bench/awfy/ref)
```

---

## Documentation & Layout

See **[docs/README.md](docs/README.md)** for the full index.

### Architecture
- **[docs/architecture/QIR_PE.md](docs/architecture/QIR_PE.md)** — Unified QIR PE architecture (`H` / `lower` / `L(W)` / clean `H_0` Version-Tree Rebake, curried closure-cycle fusion, and guarded loop-field promotion).
- **[docs/architecture/QIR.md](docs/architecture/QIR.md)** — QIR representation, symbolic heap, analysis, and Wordcode lowering.
- **[docs/architecture/SPEC.md](docs/architecture/SPEC.md)** — Normative QuartzVM & Quartz architecture specification.
- **[docs/architecture/GC.md](docs/architecture/GC.md)** — Per-actor Immix GC and static `S0`/`S1` scope-stack escape analysis & destination specialization.

### Language
- **[docs/language/SYNTAX.md](docs/language/SYNTAX.md)** — Complete Quartz language syntax, staging, and [PE adapter & fast-path guide](docs/language/SYNTAX.md#12-partial-evaluation-frontend-adapters--avoiding-slow-paths).
- **[docs/language/DESIGN.md](docs/language/DESIGN.md)** — Opinionated guide to designing and writing idiomatic Quartz programs (vocabularies, `..` spread, `let ..`, activities, `defer`/outcomes, builders, DSLs, states, PE/LBBV design, style, and anti-patterns — all code blocks runnable end to end).

### Guides & Subsystems
- **[docs/guides/VM_GUIDE.md](docs/guides/VM_GUIDE.md)** — Practical guide to automatic metatracing in plain Quartz via direct-threaded tailcall closures (`@.freeze` + `@.stable`, QIR PE closure-cycle fusion & grow promotion; runnable companions: [examples/metatrace.qz](examples/metatrace.qz), [examples/wasm.qz](examples/wasm.qz)).
- **[docs/guides/VTRACE_GUIDE.md](docs/guides/VTRACE_GUIDE.md)** — Practitioner guide to pure-Quartz **Version-Cycle Tracing** (`lib/vtrace.qz` + `lib/vtrace_ast.qz` -> `@.loadstring`).
- **[docs/guides/CODEC.md](docs/guides/CODEC.md)** — Schema-driven binary codec showcase (`lib/codec.qz`) built on `@.freeze` with composable sinks.
- **[docs/guides/TUI.md](docs/guides/TUI.md)** — Terminal UI library & inspector notes.
- **[immdb/IMMDB.md](immdb/IMMDB.md)** — Internals & persistence layout of the pure-Quartz Immix-on-mmap KV database ([`immdb/`](immdb/immdb.qz)).
- **[vm/prelude/BOUNDARY.md](vm/prelude/BOUNDARY.md)** — C / Quartz runtime boundary (L0 `@core` leaves, L1 PE-staged resident prelude, and `core_spec.qz`).
- **[docs/history/README.md](docs/history/README.md)** — Historical design notes & completed plans (`QIR_PE_REMEDIATION`, `SBBV`, `BACKWARD_RESIDUAL_LBBV`, `METATRACE`, `PE`, `PE_STATE`, `SYMBOLIC_REG_VM`, `RESIDUAL_FUNCTIONS`, `AST_WALK`).

| Path | What |
|---|---|
| `editors/tree-sitter-quartz/` | Tree-sitter grammar + queries (highlights, folds, indents, locals, C injections); `install-nvim.sh` sets up Neovim without touching its config |
| `vm/` | The VM and the Quartz front end, written in staged Quartz (`lib/c.qz` + `lib/c_arena.qz` + `vm/kit/c_kit.qz`); `make bootstrap` compiles the 23 units in parallel to `src/gen/*.c` |
| `vm/spec/` | Single-source specs (`abi.qz`, `bc_spec.qz`, `cli_spec.qz`, `core_spec.qz`, `jit_spec.qz`, `lang_spec.qz`, `op_spec.qz`) and `gen_headers.qz`, which generates `build/objs.h` and `build/vm.h` |
| `vm/prelude/prelude.qz` | L1 PE-staged resident runtime prelude: pure-Quartz `Result` union (`Ok`/`Err`), stateless `File` `@iter`/`lines`/`chunks`/`bytes`, and curried `string`/`@io`/`@fs`/`@sys` surfaces → `build/prelude_gen.h`, seeded in `src/gen/seed/` |
| `vm/kit/c_kit.qz` | Shared VM staged-C toolkit built on `lib/c.qz` + `lib/c_arena.qz`: `@named hash_map` & `stable_pool` on `grow_vec`, `VmUnwind`, and unwind-safe activities (`with_lock`, `with_root`, `with_catch`, `scoped`, `activity`) |
| `src/gen/*.c` | The 23 generated C translation units compiled by the build (do not edit: regenerate with `make bootstrap`) |
| `src/gen/seed/` | Cold-start headers (`objs.h`, `vm.h`), `prelude_gen.h`, stencils, and tables, copied to `build/` when there is no `./quartz` yet (`make seed` refreshes them) |
| `src/tilevm_actor.h` | Public C->VM actor embedding header (the only hand-written `.h`; internal `objs.h`/`vm.h` are generated into `build/`) |
| `vm/gen/semantics.qz` | Pure-Quartz staging host (imports `lib/c.qz` + `vm/spec/`): `20` primitives, `80` bytecode entries, `498` templates (incl. AVX2+FMA vector templates → `st_vec_{jit,int}.c`) → `111,035` Tier-0 stencils (`7,539,584` B, `135,020` holes, `37` runtime symbols) + Tier-1 handlers, `492` `sv_*` handlers, ELF64 stencil extractor (`TPOFF32` TLS) |
| `lib/c.qz`, `lib/c_arena.qz` | The C DSL (`c.unit` / `c.header`, types, declarations, `frame:`/`on_exit:`) and dual-stack `S0`/`S1`/`HEAP` `grow_vec` arenas |
| `lib/ffi.qz` | Zero-copy SysV C struct/array FFI sharing `lib/c.qz` type descriptors (`ffi.struct`, `ffi.array`, `ffi.view`, `ffi.sizeof`) |
| `lib/sdl3.qz`, `lib/sdl3/` | Pure-Quartz SDL3 bindings (`window`, `draw`, `gpu`, `input`, `audio`, `ttf`, `raw`) built on `extern` + `lib/ffi.qz` (`GK_CARRAY`) |
| `lib/immdb.qz`, `lib/query.qz` | Persistent Immix-on-mmap embedded KV database (CoW B+Tree, reader pins, GC/compaction) and staged columnar query compiler over `lib/immdb.qz` + `lib/staged.qz` (compiling to AVX2+FMA vectorized/fused loops) |
| `lib/{diag,json,rpc,lsp}.qz` | Thin `@.obs` overlay/pretty-error wrapper (`lib/diag.qz`; engine in `vm/rt/diag.qz`), JSON codec, JSON-RPC 2.0 transport, and the incremental Quartz LSP server (`quartz lsp`) |
| `lib/io.qz`, `lib/str.qz` | Idiomatic I/O (`Result` union `Ok`/`Err`, `with_file`, `with_pipe`, `exec`), lazy `@iter` zero-materialization `Stream` pipelines (`stream(src):map ...:filter ...:take n`), and string utilities (`split`, `split_iter`, `join`, `trim`, `build`) |
| `lib/vtrace.qz`, `lib/vtrace_ast.qz` | Pure-Quartz Version-Cycle Tracer (`vtrace.make` / `vtrace.machine` / `vtrace.with`, `arity`, `stack`, `spec_type`) and zero-string AST-walking JIT library (`vtrace_ast.slot`, `define`, `fn`, `let ..w`, nested AST trees) -> `@.loadstring` ([docs/guides/VTRACE_GUIDE.md](docs/guides/VTRACE_GUIDE.md)) |
| `lib/staged.qz` | First-class staged Quartz (`staged fun`, `staged.text`/`staged.file` -> hygienic `.qz`, `staged.jit` -> `@loadstring` live LBBV JIT) |
| `lib/qasm.qz` | Dual-backend zero-string `.qasm` DSL (`qasm.text` -> `.qasm` for `qvm`, `qasm.jit` -> live `@micro` closures) |
| `vm/main/{quartz,qvm}.qz` | The **Quartz (`quartz`)** CLI (`run` / `emit` / `check` / `lsp`, tier & PE/JIT options, embedded QuartzVM) and standalone **QuartzVM (`quartzvm` / `qvm`)** CLI (no front end linked) |
| `vm/lang/*.qz` | Modular frontend (`ctx`, `lex`, `parse`, `inst`, `lower`, `scope_alloc`, `regalloc`, `cg_emit`, `cg_stage`, `codegen`, `cg_fn`, `load`, `unit`): flat `grow_vec` compiler on `S0`/`S1`, `BC_HOLE` recovery, `sa_*` escape proof & destination specialization, Option-A pure-op DCE + backward linear-scan register allocator, destination-driven codegen, `@load*` compiler -> `lang.c` |
| `vm/qir/*.qz` | Unified QIR infrastructure (`qir.qz`), Wordcode registerizer/lowering (`lower.qz`), single `QIR -> QIR` partial evaluator, checker & guarded loop-field promoter (`pe.qz`), and Wordcode interpreter PE (`L(W)`) + clean `H_0` Version-Tree Rebake & curried closure-cycle composer (`wc_pe.qz`) -> `qir.c` |
| `vm/jit/*.qz` | LBBV compiler & `.qbin` codec (`ctx`, `state`, `emit`, `vec`, `inline`, `ops`, `ffi`, `sbbv`, `loop`, `qbin`, `rt`, `unit`): orthogonal `(Fact, VVal, PhysReg)` over `js.v[0..10]` with `O(1)` exact refcounts & `verify_js` (`--gc-audit`), `FK_RANGE` symbolic length intervals, Patricia guard trees, `LOC_VVIEW` C-struct views, `KShape`/shape-epoch guards, superinstruction fusion, typed `TraceOp` AVX2+FMA loop vectorization, SysV FFI erasure, eager LBBV AOT (`sbbv.qz`), lazy stubs, and Tier-0/Tier-1 emitters -> `jit.c` |
| `vm/bc/*.qz` | Unified bytecode builder (`build.qz`), static verifier & liveness (`verify.qz`), `.qasm` arena parser/serializer (`qasm.qz`), and `@micro` Proto builder (`micro.qz`) |
| `vm/exec/{runtime,svm}.qz` | `runtime.qz` (TLS VM globals `g_vm`, `g_globals`, `g_r7`, `g_vsave` and `preserve_none` asm trampolines `vm_dispatch`, `vm_tailcall_dyn`, `vm_sym_jmp`, `vm_resolve_tramp`, `vm_prof_tramp`) and `svm.qz` (`svm_thread`, `svm_pc_of_ip`, `svm_thread_sym`, `svm_load`) |
| `vm/rt/*.qz` | Focused runtime subsystems: `gc.qz` (Immix + `S0`/`S1` scope stacks), `shape.qz`, `symtab.qz`, `diag.qz` (`SrcFile`/`Span`/`Diag` structured diagnostics), `obs.qz` (Salsa-style incremental observation engine), `value.qz` + `proto_lookup.qz`, `grow.qz`, `types.qz`, `control.qz` (`NlRec`/`defer`), `io.qz` (L0 `@core.{string,io,fs,sys,File}.*` leaves, raw `VmFile` handles, `@.iter`/`@.iter_next`, direct `string` intrinsics/methods; `Result` and curried/streaming surfaces live in `vm/prelude/prelude.qz`), `actor.qz`, and `ffi.qz` |
