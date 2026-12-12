# QuartzVM (`qvm`) & Quartz (`quartz`) v0.2.0

A fast x86-64 VM, JIT, and programming language in which **execution is tiling and optimization is tile removal**, built from *Tile Removal: Unifying a preserve_none Virtual Machine with Single-Pass Partial-Evaluation Copy-and-Patch Compilation*.

The repository builds two cleanly separated executables:
- **`quartzvm` (`qvm`)** — the standalone **QuartzVM** bytecode engine. Executes Quartz-DSL stack wordcode (`.qasm` — a strict valid-Quartz DSL subset with zero string names) on Tier 0 (copy-and-patch x86-64 JIT), Tier 1 (threaded micro-op interpreter), or the stack VM (direct-threaded wordcode handlers generated from [`vm/gen/semantics.qz`](vm/gen/semantics.qz)). Links **zero** frontend code.
- **`quartz`** — the **Quartz** language CLI (`run`, `emit`, `check`, `lsp`). Lowers `.qz` source with static scope-stack escape analysis (`S0`/`S1`) and embeds **QuartzVM**: `run`, `aot` and `emit` run one layer of **Transition-1 Symbolic Stack VM Partial Evaluation** ([`vm/sym/`](vm/sym/unit.qz)) by default (`--no-pe` skips it); `run` then executes through Transition-2 LBBV JIT, `aot` compiles the residue to a `.qbin`, and `emit` writes portable residual `.qasm`; `check` runs multi-error parsing (`BC_HOLE` recovery), lowering, bytecode verification, and symbolic checking (`sym_check`, opt-out via `--no-pe`), and `lsp` starts the built-in LSP server ([`lib/lsp.qz`](lib/lsp.qz)).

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
   │       Default for `quartz run`, `aot` and `emit`, plus `sym_check` in `quartz check`; `--no-pe` skips it
   │       Words:    known (Val) | unknown SYM_U / SYM_U_FAC (0x7FFC, UFact/UF_POISON) | virtual SYM_V (0x7FFD)
   │       Reduces:  prim_fold1/2, branches, loop generalization / specialization (RF_SPEC),
   │                 scalar-replaced tables/grows/closures, serialized constant heaps (`data` / `set.*`)
   │       Emits:    Residual Stack Wordcode (.qasm)
   │
   ▼  Standalone boundary (`quartz emit file.qz -o out.qasm`  -->  `qvm out.qasm`)
   │
   ▼  Transition 2 — `quartzvm` / `qvm` LBBV compiler (vm/jit/)
      Lattice:  Orthogonal (Fact, VVal, PhysReg) over unified js.v[0..10] with exact O(1)
                refcounts (`each_vval` / `verify_js`), locals, VObj (VK_CLO virtual closures,
                VK_LIST variadic lists, & VK_OBJ virtual tables, flat bottom-up cycle-safe materialization),
                LOC_VVIEW (zero-alloc C-struct views over GK_CARRAY), KShape, and VRet
      Reduces:  runtime types/shapes/representations (BOX, INT, PTR, F in xmm0..7), shape-epoch
                preservation across calls, symbolic length intervals (`FK_RANGE`: unchecked
                `_NB` grow accesses & overflow-free `i32` ops), Patricia guard trees (`SK_GTREE`),
                `GK_CARRAY:push`/sized-grow/`string:clear` intrinsics, F2I/I2F tiling, unified
                LogicalKey -> VEntry continuations, ONE universal parallel mover (`emit_abi_moves`),
                zero-copy inlining (separate self-tail loop + tiny/virtual/path-budget rule),
                O(1)-stack TAILCALL, 2–4-op superinstruction fusion (8-op window, 59 rules), and
                typed TraceOp AVX2+FMA loop vectorization (`vm/jit/vec.qz`)
      Emits:    Residual 3-Address Micro-op Program
                  ├── Tier 0 (`--tier=jit`):    133,451 copy-and-patch x86-64 stencils (510 templates)
                  └── Tier 1 (`--tier=interp`): threaded micro-op interpreter from the same semantics

   (Stack VM: `vm/exec/svm.qz` direct-threads wordcode into 492 `sv_*` handlers (`svm_gen.c`), `--tier=stack`)
```

---

## Core Design Highlights

- **Pinned registers (`preserve_none`):** `11` GPR slots (`r0..r7` architectural + `r8..r10` internal) and `8` hardware `xmm` double registers (`f0..f7`) pinned via Clang's `preserve_none` calling convention.
- **One semantic source ([vm/gen/semantics.qz](vm/gen/semantics.qz)):** every primitive (`20`), wordcode instruction (`80` entries / `143` encoded opcodes), micro-op template (`510` templates including `103` AVX2+FMA vectorization templates → `133,451` Tier-0 stencils with `TPOFF32` local-exec TLS relocations + Tier-1 handlers), and Stack VM handler (`492` concrete `sv_*` + `492` symbolic `ss_*` siblings) is generated from one Quartz program, including the ELF64 binary stencil extractor.
- **Shape-epoch preservation across calls:** typed + constant hidden classes (`shape_child_v`) track closures, actors, and `@get` targets directly; non-fresh shape/grow transitions bump `g_vm.shape_epoch`; non-inlined calls guard surviving `KShape`s with `SAVE_EPOCH_FP` / `CHECK_EPOCH_FP`.
- **Per-actor Immix GC & Scope Stacks ([vm/rt/gc.qz](vm/rt/gc.qz)):** non-moving per-actor mark-region collector (`32` KiB blocks / `128` B lines) paired with two O(1) lexical bump-pointer scope stacks (`S0` inner scope, `S1` caller-destination scope) for tables, grows (including in-place `gc_sextend` buffer growth), strings, and closures (`NEWCLO_S0`/`NEWCLO_S1`), verified statically by `vm/bc/verify.qz` and auditable via `--gc-audit` (which also runs the 7-invariant `verify_js` JIT state verifier).
- **Quartz language ([SYNTAX.md](SYNTAX.md)):** `22` keywords, unified `fun` parameter rule & flat currying, `def`/`[...]` tables & opened vocabulary blocks (`do … end`), multiple return values (`0..8`), unified `for` & `@iter`, auto-specializing `grow` (`u8`/`i32`/`f64`/`val`/`carray`) & strings, first-class types / progressive typing / `union`, `@` meta & lexical staging hooks, `@loadstring`/`@loadfile`/`@load`/`@env`, `@micro` DSL emitter, and concurrent `actor` + JIT-erased SysV `extern` C FFI.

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
./quartz examples/tour.qz                       # run on Tier 0 JIT (default, no Transition-1 PE)
./quartz run --pe examples/tour.qz              # run with Transition-1 symbolic PE first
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
| `--pe`, `--no-pe` | Enable or disable Transition-1 symbolic PE (on by default for `run`, `aot` and `emit`; `check` runs `sym_check` by default unless `--no-pe`) |
| `--pe-budget=N` | Cap PE loop/rec unroll steps (default `8` for `run`, `aot` and `emit`; `-1` = unlimited); implies `--pe`. Inlining depth is bounded by a native stack guard |
| `--no-facts`, `--no-super`, `--no-vec` | Disable Tier-2 LBBV tile removal, peephole superinstruction fusion, or AVX2+FMA loop vectorization |
| `--cap=N` | Max versions per bytecode position before generic fallback (`1..255`, default `255`) |
| `--self-inline=N`, `--gc-stress[=N]`, `--gc-audit` | Set recursive self-inline cap (default `4`), force GC every `N` allocs (default `13`; `1` = every alloc), or poison freed scope-stack memory + enable `verify_js` |
| `--uops`, `--profile-uops`, `--stats`, `--time`, `--dump FILE` | Inspection, profiling, and compiled code-arena dump |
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

Measured with `luajit bench/awfy/run.lua 5` (best of 5 full process runs; higher ratio = Quartz faster). LuaJIT is 2.1, Node is v22 (V8).
The runner expects the AWFY harnesses in `/tmp/awfy` (`git clone https://github.com/smarr/are-we-fast-yet /tmp/awfy`).
**AOT** is `quartz aot` (PE + SBBV to a `.qbin`, built once and not timed); its time is loading the `.qbin` plus running it.

| Benchmark | Quartz Tier-1 | LuaJIT `-joff` | **Tier-1 / LJ-off** | Quartz JIT | Quartz AOT | LuaJIT JIT | **JIT / LuaJIT** | **AOT / LuaJIT** |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `bounce` | 15.8 ms | 29.9 ms | **1.89×** | 5.9 ms | 4.2 ms | 5.8 ms | 0.98× | **1.38×** |
| `list` | 26.1 ms | 22.3 ms | 0.85× | 14.3 ms | 12.2 ms | 11.2 ms | 0.78× | 0.92× |
| `mandelbrot` | 56.2 ms | 145.6 ms | **2.59×** | 35.1 ms | 33.7 ms | 31.8 ms | 0.91× | 0.94× |
| `nbody` | 213.1 ms | 290.6 ms | **1.36×** | 32.1 ms | 30.0 ms | 29.3 ms | 0.91× | 0.98× |
| `permute` | 15.5 ms | 37.0 ms | **2.39×** | 5.9 ms | 5.3 ms | 6.8 ms | **1.15×** | **1.28×** |
| `queens` | 18.6 ms | 24.2 ms | **1.30×** | 7.1 ms | 6.3 ms | 7.7 ms | **1.08×** | **1.22×** |
| `sieve` | 15.5 ms | 25.9 ms | **1.67×** | 6.8 ms | 6.4 ms | 7.3 ms | **1.07×** | **1.14×** |
| `storage` | 20.4 ms | 67.4 ms | **3.30×** | 9.4 ms | 9.3 ms | 42.7 ms | **4.54×** | **4.59×** |
| `towers` | 43.1 ms | 64.8 ms | **1.50×** | 18.9 ms | 15.4 ms | 15.3 ms | 0.81× | 0.99× |
| `richards` | 22.1 ms | 33.8 ms | **1.53×** | 10.5 ms | 9.4 ms | 16.1 ms | **1.53×** | **1.71×** |
| `deltablue` | 31.9 ms | 11.8 ms | 0.37× | 28.3 ms | 16.7 ms | 11.4 ms | 0.40× | 0.68× |
| `json` | 26.5 ms | 21.9 ms | 0.83× | 24.2 ms | 15.3 ms | 15.5 ms | 0.64× | **1.01×** |
| `cd` | 188.5 ms | 368.8 ms | **1.96×** | 88.4 ms | 56.2 ms | 212.1 ms | **2.40×** | **3.77×** |
| `havlak` | 786.1 ms | 4023.5 ms | **5.12×** | 432.8 ms | 442.5 ms | 2589.6 ms | **5.98×** | **5.85×** |
| **Geomean** | — | — | **1.59×** | — | — | — | **1.23×** | **1.48×** |

At the standard sizes Node never finishes under ~77 ms, its startup alone, so Quartz is **4.60×** (JIT) and **5.56×** (AOT) faster than Node by geomean; `havlak` is the only benchmark Node wins at this size.

### Steady State (After Compilation)

The standard AWFY sizes run for 5–40 ms, so they mostly measure startup and warm-up: in `deltablue`, most of the JIT's 28 ms is LBBV compiling, which AOT removes (17 ms). Running every benchmark 10× longer (`luajit bench/awfy/run.lua 5 10`) and comparing only the extra time isolates compiled-code speed:

| Benchmark | JIT / LuaJIT | AOT / LuaJIT | JIT / Node | AOT / Node |
|---|---:|---:|---:|---:|
| `bounce` | **2.30×** | **2.27×** | 0.82× | 0.82× |
| `list` | **1.36×** | **1.35×** | 0.45× | 0.45× |
| `mandelbrot` | 0.97× | 0.98× | 0.93× | 0.93× |
| `nbody` | **1.08×** | **1.06×** | 0.64× | 0.63× |
| `permute` | 0.65× | 0.65× | **1.31×** | **1.31×** |
| `queens` | **1.42×** | **1.33×** | **1.01×** | 0.95× |
| `sieve` | **1.34×** | **1.44×** | **1.21×** | **1.31×** |
| `storage` | **6.90×** | **6.87×** | **1.49×** | **1.48×** |
| `towers` | **1.56×** | **1.57×** | 0.80× | 0.81× |
| `richards` | **2.78×** | **2.74×** | 0.41× | 0.41× |
| `deltablue` | **7.00×** | **7.96×** | **2.41×** | **2.74×** |
| `json` | **6.83×** | **6.19×** | **3.37×** | **3.06×** |
| `cd` | **6.91×** | **7.10×** | 0.73× | 0.75× |
| `havlak` | **6.06×** | **5.74×** | 0.26× | 0.25× |
| **Geomean** | **2.42×** | **2.42×** | **0.91×** | **0.91×** |

Against LuaJIT, steady-state Quartz is ahead on 12 of 14 benchmarks. Against V8 it is slightly behind overall (**0.91×**): well ahead on `deltablue`, `json`, `storage`, `permute`, and `sieve`, behind on `havlak` (~4×), `richards`, `list`, and `nbody`. AOT matches the JIT once compiled; its advantage is startup.

### Predictability

LBBV compiles each `(bytecode position, known types)` version the first time it is reached — no hotness counters, no trace selection, no aborts, `0 generic fallbacks` on every benchmark — so a deterministic program builds the same code on every run. User-space cycles for `permute`, 10 consecutive runs each (`perf stat -e cycles:u`):

```
LuaJIT:      226M  13M  1078M  230M  244M  248M  12M  263M  118M  22M
Quartz JIT:   18M  18M    18M   18M   21M   20M  18M   19M   18M  18M
Quartz AOT:   16M  16M    16M   16M   16M   16M  16M   16M   17M  16M
```

The tables report best-of-N, which shows LuaJIT's fastest runs; its median `permute` run here is ~228M cycles, ~12× Quartz.

### A Real Workload: CSV → JSON

[`examples/csv2json.qz`](examples/csv2json.qz) is a plain-Quartz RFC 4180 reader that hands each field to a closure and writes JSON straight from the source bytes. [`bench/csv2json.lua`](bench/csv2json.lua) is the same converter written idiomatically for LuaJIT; both produce byte-identical output. Input: 300,000 rows, 16.4 MB, from [`bench/gen_csv.lua`](bench/gen_csv.lua) (CRLF rows, quoted fields with commas, doubled quotes and embedded line breaks, empty fields, booleans, numbers, non-ASCII text). Each side times the best of 5 conversions in one process (startup and file I/O excluded), best over 5 runs:

| | Time | Throughput | **vs LuaJIT** |
|---|---:|---:|---:|
| LuaJIT 2.1 | 1006.5 ms | 16.4 MB/s | — |
| Quartz JIT | 174.7 ms | 94.3 MB/s | **5.76×** |
| Quartz AOT | 175.3 ms | 93.9 MB/s | **5.74×** |

```bash
luajit bench/gen_csv.lua > /tmp/bench.csv
luajit bench/csv2json.lua /tmp/bench.csv /tmp/out.json     # LuaJIT
./quartz bench/csv2json.qz /tmp/bench.csv                  # Quartz JIT
./quartz aot bench/csv2json.qz -o /tmp/csv2json.qbin && ./quartz /tmp/csv2json.qbin /tmp/bench.csv
```

---

## Examples & Tests

```bash
./quartz examples/tour.qz          # Quartz language tour
./quartz examples/lbbv.qz          # complete lbbv/ toolkit tour (8 chapters + `show`)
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
luajit bench/awfy/run.lua 5        # all 14 AWFY benchmarks: interp, JIT, AOT vs LuaJIT and Node (needs /tmp/awfy)
```

---

## Documentation & Layout

- **[DESIGN.md](DESIGN.md)** — Opinionated guide to designing and writing idiomatic Quartz programs (vocabularies, `..` spread, `let ..`, activities, `defer`/outcomes, builders, DSLs, states, PE/LBBV design, style, and anti-patterns — all code blocks runnable end to end).
- **[SYNTAX.md](SYNTAX.md)** — Complete Quartz language syntax, staging, and [PE adapter & fast-path guide](SYNTAX.md#12-partial-evaluation-frontend-adapters--avoiding-slow-paths).
- **[SPEC.md](SPEC.md)** — Normative QuartzVM & Quartz architecture specification (including Transition-1 symbolic PE, scope-stack GC, and §15 departures from the paper).
- **[PE.md](PE.md)** — Design & conceptual walkthrough of Transition-1 symbolic stack-VM partial evaluation.
- **[GC.md](GC.md)** — Design & proof notes for the `S0`/`S1` scope-stack escape analysis and destination specialization.
- **[lbbv/GUIDE.md](lbbv/GUIDE.md)** — Complete `lbbv/` course (8 hands-on lessons), exhaustive feature & API atlas across all 8 submodules, layer-selection cookbook, and staging golden rules (runnable companion: [examples/lbbv.qz](examples/lbbv.qz)).
- **[lbbv/LBBV.md](lbbv/LBBV.md)** — Architecture handbook for writing self-specializing VMs, DSLs, reactive object graphs, and typed SoA arenas with [`lbbv/`](lbbv/lbbv.qz).
- **[immdb/IMMDB.md](immdb/IMMDB.md)** — Internals & persistence layout of the pure-Quartz Immix-on-mmap KV database ([`immdb/`](immdb/immdb.qz)).
- **[vm/prelude/BOUNDARY.md](vm/prelude/BOUNDARY.md)** — C / Quartz runtime boundary (L0 `@core` leaves, L1 PE-staged resident prelude, `core_spec.qz`, and `VK_OBJ` virtual tables).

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
| `vm/gen/semantics.qz` | Pure-Quartz staging host (imports `lib/c.qz` + `vm/spec/`): `20` primitives, `80` bytecode entries (`143` encoded opcodes), `510` templates (incl. `103` AVX2+FMA vector templates → `st_vec_{jit,int}.c`) → `133,451` Tier-0 stencils (`7,996,247` B, `169,101` holes, `36` runtime symbols) + Tier-1 handlers, `492` concrete `sv_*` + `492` symbolic `ss_*` handlers, ELF64 stencil extractor (`TPOFF32` TLS) |
| `lib/c.qz`, `lib/c_arena.qz` | The C DSL (`c.unit` / `c.header`, types, declarations, `frame:`/`on_exit:`) and dual-stack `S0`/`S1`/`HEAP` `grow_vec` arenas |
| `lib/ffi.qz` | Zero-copy SysV C struct/array FFI sharing `lib/c.qz` type descriptors (`ffi.struct`, `ffi.array`, `ffi.view`, `ffi.sizeof`) |
| `lib/sdl3.qz`, `lib/sdl3/` | Pure-Quartz SDL3 bindings (`window`, `draw`, `gpu`, `input`, `audio`, `ttf`, `raw`) built on `extern` + `lib/ffi.qz` (`GK_CARRAY`) |
| `lib/immdb.qz`, `lib/query.qz` | Persistent Immix-on-mmap embedded KV database (CoW B+Tree, reader pins, GC/compaction) and staged columnar query compiler over `lib/immdb.qz` + `lib/staged.qz` (compiling to AVX2+FMA vectorized/fused loops) |
| `lib/{diag,json,rpc,lsp}.qz` | Thin `@.obs` overlay/pretty-error wrapper (`lib/diag.qz`; engine in `vm/rt/diag.qz`), JSON codec, JSON-RPC 2.0 transport, and the incremental Quartz LSP server (`quartz lsp`) |
| `lib/io.qz`, `lib/str.qz` | Idiomatic I/O (`Result` union `Ok`/`Err`, `with_file`, `with_pipe`, `exec`), lazy `@iter` zero-materialization `Stream` pipelines (`stream(src):map ...:filter ...:take n`), and string utilities (`split`, `split_iter`, `join`, `trim`, `build`) |
| `lib/staged.qz` | First-class staged Quartz (`staged fun`, `staged.text`/`staged.file` -> hygienic `.qz`, `staged.jit` -> `@loadstring` live LBBV JIT) |
| `lib/qasm.qz` | Dual-backend zero-string `.qasm` DSL (`qasm.text` -> `.qasm` for `qvm`, `qasm.jit` -> live `@micro` closures) |
| `vm/main/{quartz,qvm}.qz` | The **Quartz (`quartz`)** CLI (`run` / `emit` / `check` / `lsp`, tier & PE/JIT options, embedded QuartzVM) and standalone **QuartzVM (`quartzvm` / `qvm`)** CLI (no front end linked) |
| `vm/lang/*.qz` | Modular frontend (`ctx`, `lex`, `parse`, `inst`, `lower`, `scope_alloc`, `regalloc`, `cg_emit`, `cg_stage`, `codegen`, `cg_fn`, `load`, `unit`): flat `grow_vec` compiler on `S0`/`S1`, `BC_HOLE` recovery, `sa_*` escape proof & destination specialization, Option-A pure-op DCE + backward linear-scan register allocator, destination-driven codegen, `@load*` compiler -> `lang.c` |
| `vm/sym/*.qz` | Transition-1 Symbolic Stack VM (`ctx`, `state`, `ops`, `merge`, `emit`, `unit`): `SYM_TAG_U`/`SYM_U_FAC`/`SYM_TAG_V` words, `once`/`oid`, `RF_SPEC`/`RF_GENERIC`, loop generalization, `.qasm` `data`/`set.*` materialization, `sym_check` -> `sym.c` |
| `vm/jit/*.qz` | Transition-2 LBBV compiler (`ctx`, `state`, `emit`, `vec`, `inline`, `ops`, `ffi`, `rt`, `unit`): orthogonal `(Fact, VVal, PhysReg)` over `js.v[0..10]` with `O(1)` exact refcounts & `verify_js` (`--gc-audit`), `FK_RANGE` symbolic length intervals (unchecked `_NB` grow indexing, overflow-free `i32` arithmetic, edge coarsening & backedge widening), Patricia guard trees (`SK_GTREE`/`TEST_SHAPE_BIT`), unified `VObj` (`VK_CLO`, `VK_LIST`, & `VK_OBJ` virtual tables) with flat bottom-up cycle-safe materialization, constant-folded `meta.of`/`@.arity` & `@check` inlining, `LOC_VVIEW` C-struct views + inline `carray:push`, sized-grow & `string:clear` intrinsics, unified `LogicalKey -> VEntry` continuations, ONE universal parallel mover (`emit_abi_moves`), zero-copy inlining (separate self-tail loop & tiny/virtual/path-budget rule), `KShape`, shape-epoch preservation, `F2I`/`I2F` tiling, superinstruction fusion, typed `TraceOp` AVX2+FMA loop vectorization, SysV FFI erasure, lazy stubs, `CodeSpan`/`SK_ERR_*` traces, Tier-0 & Tier-1 emitters -> `jit.c` |
| `vm/bc/*.qz` | Unified bytecode builder (`build.qz`), static verifier & liveness (`verify.qz`), `.qasm` arena parser/serializer (`qasm.qz`), and `@micro` Proto builder (`micro.qz`) |
| `vm/exec/{runtime,svm}.qz` | `runtime.qz` (TLS VM globals `g_vm`, `g_globals`, `g_r7`, `g_vsave` and `preserve_none` asm trampolines `vm_dispatch`, `vm_tailcall_dyn`, `vm_sym_jmp`, `vm_resolve_tramp`, `vm_prof_tramp`) and `svm.qz` (`svm_thread`, `svm_pc_of_ip`, `svm_thread_sym`, `svm_load`) |
| `vm/rt/*.qz` | Focused runtime subsystems: `gc.qz` (Immix + `S0`/`S1` scope stacks), `shape.qz`, `symtab.qz`, `diag.qz` (`SrcFile`/`Span`/`Diag` structured diagnostics), `obs.qz` (Salsa-style incremental observation engine), `value.qz` + `proto_lookup.qz`, `grow.qz`, `types.qz`, `control.qz` (`NlRec`/`defer`), `io.qz` (L0 `@core.{string,io,fs,sys,File}.*` leaves, raw `VmFile` handles, `@.iter`/`@.iter_next`, direct `string` intrinsics/methods; `Result` and curried/streaming surfaces live in `vm/prelude/prelude.qz`), `actor.qz`, and `ffi.qz` |
