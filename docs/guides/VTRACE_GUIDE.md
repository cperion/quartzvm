# Version-Cycle Tracing (`lib/vtrace.qz`): Model the Right VM, Get a Native JIT for Free

**`lib.vtrace`** ([lib/vtrace.qz](../../lib/vtrace.qz)) is a self-contained, single-file meta-JIT library written entirely in pure Quartz on top of `@.loadstring`—with **zero C code, zero VM tracing hooks, and zero trace-recording counters**.

Its central insight is simple: **a trace is just a cycle (or hot reachable subgraph) in a lazily specialized version graph.** Instead of building a separate interpreter profiler, trace recorder, IR, register allocator, and machine-code backend, you translate instructions into an abstract register/fact model:
- `lib.vtrace` specializes basic blocks on demand over `(pc, const, tag, fact)` (`v.pc`, constants, type/domain tags, and structural facts),
- watches directed version edges until specialized blocks close a cycle back onto a canonical header (or warm a whole DAG rule when `fuse_entry = true`), and
- fuses that subgraph via `@.loadstring` into plain structured Quartz `for` loops, `if`/`else` branches, scalar `var g0..gN` locals, and direct early `return`s—which QuartzVM's native JIT immediately lowers to machine code at **~1.0× hand-written native speed**.

> **Companion files**
> - **[lib/vtrace.qz](../../lib/vtrace.qz)** — The complete single-file library (idiomatic `@`-hook `vtrace.machine:` & CPS `state`/`label`/`goto`, low-level `vtrace.make`, version-graph SCC/DAG fusion, `ipdom` join-point factoring, stub warmup, `arity` narrowing `0..nreg`, `@named` `fact`/`stack`, `spec_type`, dual-mode callable `Func`)
> - **[lib/vtrace_ast.qz](../../lib/vtrace_ast.qz)** — Minimal zero-string companion library built on `lib.vtrace` (`vtrace_ast.slot`, `vtrace_ast.define`, `vtrace_ast.fn`) for nested AST trees or integer arenas (`seq`, `branch`, `loop`, `loop_for`, `break_loop`, `continue_loop`, implicit `done ()`, `let ..w` opening)
> - **[examples/vtrace_showcase.qz](../../examples/vtrace_showcase.qz)** — 4-workload tutorial & benchmark (`sum_loop`, nested `primes`, live `two_phase` re-fusion, polymorphic `int`/`dbl` `dyn_arith` matching native Quartz at `0.9x–1.0x`)
> - **[examples/forth_vtrace.qz](../../examples/forth_vtrace.qz)** — Virtual-stack Forth JIT (`DS_CAP=6`, `RS_CAP=4`, `sp`/`rp` in `v.fact`, `cap = 4..128` sweep) plus recursive Forth `fib(35)` (`1.0×` native Quartz, `3.8×` faster than `forth_direct`) & `ack(3, 9)` (`1.3×` native Quartz, `4.3×` faster than `forth_direct`) built with the `@`-hook API
> - **[examples/qpeg_vtrace.qz](../../examples/qpeg_vtrace.qz)** — Ground-up PEG engine using Quartz's **native call stack** for recursive grammar rules (`fuse_entry = true`) and a virtualized `v.fact` choice stack (`201.7–229.2 MB/s` JSON validator, `0.5–0.6 ms` JSON parser)
> - **[examples/ast_jit_vtrace.qz](../../examples/ast_jit_vtrace.qz)** — Direct AST-walking JIT on **`lib/vtrace_ast.qz`** using nested AST tables (`Break`/`For`, `spec_type` across `int`/`dbl`/`str`, `arity = 1` `fib(35)`, `ack(3, 9)`, and forward-declared `let` slots for mutually recursive `is_even`/`is_odd`)
> - **[examples/minilang_ast_jit.qz](../../examples/minilang_ast_jit.qz)** — Complete end-to-end MiniLang guest language: source text -> lexer + RD parser -> nested AST tables -> reference AST tree-walker + direct `lib/vtrace_ast.qz` JIT (`0.7×–1.0×` native Quartz, `>200×` over AST interp, zero bytecode)
> - **[examples/lex_parse_vtrace.qz](../../examples/lex_parse_vtrace.qz)** — Nested coroutine VM (`lex_next` `>>=` parser states) via Stage-0 CPS (`state`, `label`, `goto`, `fact`) + native-stack `(...)` recursion (`vtrace.slot`/`m:bind`), deforesting token arrays cleanly (`106.2 MB/s`, `2.3×` vs 2-pass and `0.4×` time / `2.8×` faster than native 1-pass closure parser)
> - **[tests/t163_vtrace.qz](../../tests/t163_vtrace.qz)** — Automated regression tests covering loops, nested 3-level/sequential loops, refusion, `v.host`, `v.guard`, `v.fact`, `v.swap`, `nreg = 10`, idiomatic `@`-hook DSL, `vtrace.with`, `arity = 0` & `arity < nreg`, `stack`, 3-tier `spec_type`, `lib.vtrace_ast`, and first-class CPS `State` continuations (`state`/`label`/`goto`/`fact`/`stack`/`m:bind`)
> - **[VM_GUIDE.md](VM_GUIDE.md)** — Companion guide to QuartzVM's built-in metatracing hooks (`@.freeze` + `@.interpret` + `@.stable`, needed for `.qbin` AOT / standalone `qvm`)

---

## 1. How `lib.vtrace` Works

```
v.pc + (const, tag, fact)
        │
        ▼
┌──────────────────────────────────────────────────────────────────────┐
│ 1. Lazy Block Versioning (`compile_version`)                         │
│    Specializes 1 basic block until jump/halt/branch, compiling      │
│    targets lazily through mutable stub cells (`cells[key]`).        │
│    Above `cap` versions per `pc`, `ctx_generic` drops const/tag      │
│    while preserving all custom `v.fact` structural invariants!       │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ edge closes cycle (or `fuse_entry`)
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ 2. Unified Loop & Entry Root Fusion                                     │
│    • Loop headers `H`: fuse cyclic SCC once backedges hit `warmup`.   │
│    • Entry roots `R`: fuse reachable structured graph at `warmup`     │
│      calls whenever no subloop already owns `R` (so loops, DAGs, and  │
│      recursive functions share ONE model with zero mode flag).        │
└───────────────────────────────┬──────────────────────────────────────┘
                                │
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ 3. Structured Quartz Codegen (`try_structured_trace` -> @.loadstring)│
│    • Arbitrarily nested & sequential inner loops (`for __goN do`)   │
│    • Immediate post-dominator (`ipdom`) join-point factoring         │
│    • Single-use tail temporary folding directly into `gK = expr`     │
│    • Parallel-safe register edge flush (`__svN` save-before-write)   │
│    • Reference-deduped `v.host` lifting (arrays, strings, fns, rules)│
│    • Cold/untaken exits stay `return (E[0])(...)` outside the loop   │
│    • Automatic flat state-machine fallback if irreducible / >budget  │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ cold exit closes a new path later
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ 4. Live Trace-Tree Growth (Re-fusion)                                │
│    When a cold exit executes and links back into an already-fused    │
│    header or entry root, `lib.vtrace` re-fuses live (`stats.refusions`)│
│    with zero manual deopt guards or trace-stitching code.             │
└──────────────────────────────────────────────────────────────────────┘
```

Because every trace is just standard Quartz source fed once to `@.loadstring`:
- Local registers `p0..pN` live in mutable `var g0..gN` locals inside the generated function—automatically promoted to hardware registers by QuartzVM's JIT.
- Known constants (`v.const`) bake directly into `gK = 42` or fold away completely before `trace_fn` is even generated.
- Unrolled literal comparisons (`Op.Str`), specialized loops (`Op.Span`, Forth inner `do..loop`), and type-narrowed arithmetic (`dyn_add`) become idiomatic Quartz control flow with zero dispatch tax.

---

## 2. Complete API Reference

`lib.vtrace` exposes two complementary interfaces over the same tracer core:
1. **Idiomatic Quartz `@`-Hook API (`vtrace.machine:`)** — declarative `reg` / `regs N` bindings, plain Quartz operators (`+`, `<`, `==`), plain `if`/`for`/`=`, stacked policy activities, and first-class `self_func` + `tailcall`.
2. **Low-Level Builder API (`vtrace.make(opts, fun v do ... end)`)** — explicit string expressions and register indices (`v.operand r`, `v.compute(r, expr)`), with zero staging-hook translation.

### 2.1 Idiomatic Quartz `@`-Hook API (`vtrace.machine:`)

Stack configuration policies with Quartz's `:` activity chain (qualify `vtrace.` on the first policy and use bare names inside the opened chain; terminate with `endall` at top level, or matching `end`s inside a `fun`):

```quartz
import lib.vtrace

let m =
  vtrace.cap 4:            -- stacked policies: arity N:, warmup N:, eager:, blocks_only:, max_nodes N:
  machine:
    reg n = 0              -- @named virtual register 0 (or `let ds = regs 3`)
    let fib = self_func () -- recursive self-entry `Func` (`tailcall` & `@call` aware)

    step fun pc do
      if n < 2 then halt n end
      halt (fib (n - 1) + fib (n - 2))
    end
  endall

let fn = m:entry 0
print (fn 20)              -- 6765
m:show ()
```

- **Policies (stackable before `machine:`):**
  - `vtrace.cap n` — max versions per `pc` before widening (default `64`)
  - `arity n` — native entry & `self_func` parameter arity (`0 <= arity <= nreg`, default `nreg`), initializing remaining local frame slots to `0` so recursive/entry wrappers stay narrow while keeping internal locals unboxed (`fun trace_fn(p0)` or `fun trace_fn ()`)
  - `warmup n` / `eager` / `blocks_only` — set `fuse_after` (`n`, `0`, or `-1`; default `1`)
  - `max_nodes n` — structured trace node cap before flat fallback (default `1024`)
  - `vtrace.with opts:` — inject a runtime policy table (`cap`, `arity`, `warmup`, `fuse_after`, `eager`, `blocks_only`, `max_nodes`; advanced overrides `whole_function`, `fuse_entry`, `fuse_subloops` if needed) directly into `machine:` without duplicating blocks
- **Builder & Machine Vocabulary (`machine:` + `step fun pc do ... end` or `state`/`sub`):**
  - **Self-handle `vm`:** inside `machine:`, `vm` holds the active builder vocab so reusable submachine constructors (`fun MySub(m, ...)` opening `let ..m`) can be defined anywhere and mounted cleanly into a parent machine (`let lex = ExprLexer(vm, buf, len)`).
  - **Declarations:** `reg name = 0` (`@named`), `let ds = regs N` (`RegBank` supporting `ds[i]` reads and `ds[i] = rhs` assignments), `fact name = default` (`@named` `FactCell` supporting `:get`, `:set`, `=`, `:clear` with collision-free per-instance keys and canonical default normalization), `stack name = ()` (`@named` `FactStack` supporting `:push`, `:pop`, `:peek`, `:empty`, `:depth`, `:raw`, `:set_raw`, preserving `State`/`Sub` objects natively and collision-free per instance), `state name = fun () do ... end` & forward `label name = ()` + `name:define fun () do ... end` (zero-string CPS `State`s), `sub name = fun done do ... end` & forward `sub name = ()` + `name:define fun done do ... end` (first-class CPS submachine handlers with private continuation stack `_k` — `:to cont`, `:ret ()`, `:pop_k ()`, `:peek_k ()`, `:state ()`), `let h = host val`, `let fh = frozen_host val` (`@.freeze` sealed table/array host lift), `let f = self_func ()` / `self_func_at pc0`
  - **Symbolic Ops & Types:** arithmetic (`+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`), comparisons (`<`, `<=`, `>`, `>=`, `==`, `!=`), `and`/`or`/`not`, unary `-`/`~`, `concat(a, b)`, `is_const x`, indexing/fields (`@get`/`@set`), native method calls `r:send("meth", args...)` / `r:mcall("meth", args...)` (and on `Host`/`Expr`), type & value guards (`x:is_int`, `x:is_dbl`, `x:is_bool`, `x:is_str`, `x:to_int`, `x:to_dbl`, `idiv(a, b)`, `spec_type r` 3-tier cascading guard `nil -> int -> dbl -> dyn`, `stable x` / `x:stable ()` emitting `@.stable`)
  - **Control & Locals (`@if`, `@while`, `@assign`):** plain `if ... then ... else ... end` (pure jump arms become `branch_as`; early `return expr` becomes `if ... then return ... end`; side-effecting arms emit inline `if`/`else`), plain `for cond do ... end`, scoped trace-time mutables `var local k = expr` (`@named`), and register/fact helpers `r:known`, `r:value`, `r:tag`, `r:set_tag`, `r:clear`, `r:swap other`, `cur_pc ()`, `fact k` / `set_fact(k, v)`, `guard cond fail_pc: ... end`, `re_guard cond: ... end`, `branch_to cond tpc: ... end`, `call_args(fn, args_grow)`, `tailcall(fn, args...)` / `tailcall_args(fn, args_grow)`, `goto target` (`State`, `Sub`, or `int`), `child:to cont`, `child:ret ()`, `next ()`, `next_to npc`, `jump tpc`, `halt expr`, `halt_if(cond, expr)`
  - **Machine Exports & Callable `Func` Handles:** the `machine:` block's return value is stored on `m:exports` (and if it returns a `State` or `Sub`, it becomes the default entry for `m:entry ()`, `m:cell ()`, `m:func ()`, and `m:bind slot`, while explicit `pc0` stays supported). Full handles: `m:entry [pc]`, `m:entry_from pc: ... end`, `m:cell [pc]` / `m:cell_from pc: ... end`, `m:func [pc]` / `m:func_from pc: ... end`, `m:bind(slot, [pc0])` / `m:bind_from(slot, pc0): ... end`, `m:exports`, `m:invoke(fn, args_grow)`, `m:arity ()`, `m:stats ()`, `m:fusions ()`, `m:show ()`. A `Func` (`vtrace.slot arity`, `m:func ...`, `vtrace_ast.fn`) is **directly callable outside a trace** (`fib 35`, `main ()`, plus `f:entry`, `f:invoke`, `f:stats`, `f:show`) and emits `@.stable`-devirtualized direct native calls inside a trace.

### 2.2 Companion Zero-String AST-Walker Library (`lib/vtrace_ast.qz`)

**`lib.vtrace_ast`** ([lib/vtrace_ast.qz](../../lib/vtrace_ast.qz)) builds directly on `vtrace.with`, `arity`, `stack "k"`, `call_args`, `tailcall_args`, `spec_type`, `is_const`, and dual-mode `Func` with **zero string registries**:

- **3 Constructors (`walk` opens `w` via `let ..w`):**
  - `vtrace_ast.slot arity` — forward-declare a callable `Func` in a `let` binding (for mutual recursion, just like Lua).
  - `vtrace_ast.define(slot, opts, walk)` — compile an AST `opts.root` (nested table/`meta`/`union` auto-interned lazily, or `int` + `opts.nodes` arena) onto `slot` and return `slot`.
  - `vtrace_ast.fn(opts, walk)` — allocate `slot` + `define` in one step.
- **Walker Vocabulary (`let ..w`):**
  - **Entry & nodes:** `step fun nd do ... end` receives the AST node directly; non-control handlers implicitly advance via `done ()` on return.
  - **Structured control (no `pc` args):** `seq stmts`, `branch(cond, th, el)`, `loop(cond, body)`, `loop_for(cond, step_nd, body)`, `break_loop ()`, `continue_loop ()`, `ret expr`.
  - **Calls & state:** `call(fn, args_grow)`, `tailcall(fn, args_grow)`, `self_fn`, `locals` (`RegBank`), `local`, `spec_type r`, `host`, `is_const`, `idiv`, `concat`, `guard`, `halt_if`, `fact`, `stack` (plus live `@if`/`@while` for short-circuit `and`/`or` and inline specialization).

### 2.3 Low-Level API (`vtrace.make`)

Construct a machine directly with `vtrace.make(opts, translate_ins)`:

```quartz
import lib.vtrace

let m = vtrace.make([
  nreg          = 6,     -- virtual registers 0..nreg-1 (1..32 supported; default 4)
  cap           = 64,    -- max specialized versions per `pc` before widening (default 64)
  fuse_after    = 1,     -- warmup hits before fusing (-1=blocks only, 0=eager, N=after N calls; default 1)
  max_nodes     = 1024,  -- structured emitter node budget before flat fallback (default 1024)
  fuse_entry    = true,  -- unified default: fuses entry root on warmup if no subloop & structured succeeds
  fuse_subloops = true   -- unified default: fuses cyclic SCC headers automatically
], fun v do
  -- translate ONE guest instruction at `v.pc` (loops inside block until branch/jump/halt)
end)
```

### Machine Object Surface

| Member | Meaning |
| --- | --- |
| `m.entry pc0` | Returns a callable function starting at `pc0` with unknown initial registers (`?`) and empty facts. |
| `m.entry_with(pc0, fun sv do ... end)` | Same, seeding entry knowledge (`sv.const`, `sv.tag`/`sv.set_tag`, `sv.set_fact`) before compiling block 0. |
| `m.entry_cell_with(pc0, fun sv do ... end)` | Returns the raw mutable 1-element cell `[ fn ]` directly—call `(cell[0])(a0, ...)` inside self/mutually recursive compiled VMs to avoid wrapper-closure overhead. |
| `m.stats` | Live counters table: `.versions`, `.stubs`, `.fusions`, `.refusions`, `.flat_fallbacks`. |
| `m.fusions` | `grow` of fused trace records (`[ hdr, size, kind, refusion, src ]`). |
| `m.show ()` | Prints `m.stats` and every generated Quartz trace function (indispensable when tuning a VM). |

### Instruction Translator Vocabulary (`v`)

| Category | API | Behavior & Notes |
| --- | --- | --- |
| **Inspect state** | `v.pc` | Current instruction index being lowered into the basic block. |
| **Known values** | `v.known r`, `v.value r`, `v.const(r, val)`, `v.clear r` | Query/set/drop compile-time scalar constants (`nil`/`bool`/`int`/`dbl`/`str`). Widened at `cap`. |
| **Tags** | `v.tag r`, `v.set_tag(r, t)` | Propagate domain/type tags (`"int"`, `"dbl"`, `"bool"`, etc.) in the version key without requiring a constant value. Widened at `cap`. |
| **Structural facts** | `v.fact k`, `v.set_fact(k, val)` | Attach arbitrary immutable metadata (`sp`, `rp`, `bt`, `cs`, `cs_bt`). **Preserved by `ctx_generic` even after `cap` widens constants and tags!** Set to `nil` when cleared. |
| **Zero-cost reg ops** | `v.move(dst, src)`, `v.swap(a, b)` | Symbolic rebinding (`v.const`/`v.move`/`v.swap`) at translate time; emits zero code until flushed cleanly across a jump/branch edge (`__svN` handles parallel cycles like `v.swap`). |
| **Operands & hosts** | `v.operand r`, `v.host val` | `v.operand r` returns `__RN__`, `__VN__`, or a literal string for embedding in expressions/statements. `v.host val` lifts closures, `grow`s, tables, or recursive rule cells into the compiled chunk's environment (deduped by reference). |
| **Emit code** | `v.compute(r, expr)`, `v.compute_as(r, tg, expr)`, `v.exec stmt` | `compute`/`compute_as` bind a fresh SSA expression into register `r` (clearing any constant and setting tag `nil` or `tg`); `exec` emits a side-effect statement (mutating arrays, inline `for` loops, early `return -1`). |
| **Branch & Guard** | `v.branch(cond, tpc)`, `v.branch_as(cond, tpc, refine)`, `v.guard(cond, fail_pc, refine)` | If `cond` is true (for `guard`: if `not cond`), jumps to `tpc`/`fail_pc`; execution falls through in the current block (`v.advance`/`v.jump` sets fallthrough target). In `branch_as`/`guard`, mutations in `refine(tv)` (`tv.const`, `tv.set_tag`, `tv.set_fact`, **`tv.move`**, **`tv.clear`**) apply **only on the taken exit edge**! |
| **Flow termination** | `v.advance ()`, `v.advance_to npc`, `v.jump tpc`, `v.halt expr` | Every `translate_ins` call must invoke one of these to step to `pc + 1`, step to `npc`, end the basic block with an unconditional jump to `tpc`, or halt returning `expr`. |

> **Critical rule on virtual registers:** Whenever a handler uses `v.pc`, keep all guest state you want folded/scalarized in `0..nreg-1` (`r0..r{n-1}`) or `v.fact`s—never capture mutable outer locals in closures used during trace execution.

---

## 3. Designing the Right VM: Five Blueprints

Using `lib.vtrace` well is a **modeling exercise**: design your bytecode/IR and choose what lives in **version context** vs **virtual registers** vs **`v.fact`** vs **`v.host`**.

### Blueprint 1: Register Bytecode VM (`examples/vtrace_showcase.qz`)
For classic loops and numeric/table VMs (`sum_loop`, `primes`, `two_phase`):
- Put guest machine registers directly in `r0..r{K-1}`.
- If both inputs to an op are `v.known`, fold with `v.const(dst, ...)` at translate time; otherwise emit `v.compute_as(dst, "int", ...)` and let `lib.vtrace` fold single-use temporaries directly into `gK = expr` at loop backedges.
- Keep `fuse_after = 1..8` when loops nest (so the outer loop captures already-warm inner versions cleanly).

### Blueprint 2: Speculative Polymorphic VM (`dyn_arith` in `examples/vtrace_showcase.qz`)
When your VM handles dynamic values (`int`/`dbl`, array kinds, object shapes):
- On unknown `v.tag r`, emit a speculative `v.guard`:
  ```quartz
  if tg == nil then
    v.guard(v.operand r .. " is int", v.pc, fun tv do tv.set_tag(r, "dbl") end)
    v.set_tag(r, "int")
    ...
  ```
- Re-entering `v.pc` on the guard failure creates a second specialized path tagged `"dbl"`, fusing **two separate unboxed native loops (`int` and `dbl`) inside one `lib.vtrace` machine** (`cap >= 4`).

### Blueprint 3: Virtual-Stack VM (`examples/forth_vtrace.qz`)
For stack machines (Forth, Wasm, JVM/Python/Lua operand stacks, postfix calculators):
- Cache the hot top `DS_CAP` data slots and `RS_CAP` return-stack slots in virtual registers (`r0..r{DS_CAP-1}`, `r{DS_CAP}..r{N-1}`), spilling only slots `>= CAP` into `v.host ds_buf` / `rs_buf`.
- Store static stack depths `sp` and `rp` in **`v.set_fact("sp", sp)` / `v.set_fact("rp", rp)`**.
  - Because `sp` and `rp` live in `facts`, **every stack pointer update vanishes completely**, `dup`/`drop`/`swap`/`over`/`rot`/`>r`/`r>` become zero-cost `v.move`/`v.swap` rebindings, AND `ctx_generic` preserves `sp`/`rp` even after `cap` widens data values!
- Track comparison results with `v.compute_as(ts, "bool", ...)` (`tag == "bool"`) so `0=` / `JZ` branches on `not cond` directly without materializing `-1`/`0` integers.
- Fold `+ 0` and known constants directly in helper ops (`ds_bin`), letting constant offsets (`flags i +`) collapse to `H0[g9]`.

### Blueprint 4: Recursive-Descent & Backtracking VMs on the Native Stack (`examples/qpeg_vtrace.qz`)
Non-looping tree walkers, recursive grammars, and backtracking DSLs fail under pure loop fusion in two naive ways:
1. A software return stack (`Call`/`Ret`) cannot jump back through `lib.vtrace` if callers return to dynamic PCs.
2. Acyclic `Alt`/`Opt` dispatch graphs don't close SCC cycles on their own, leaving cold chains of block closures.

**The right model** solves both cleanly ([examples/qpeg_vtrace.qz](../../examples/qpeg_vtrace.qz)):
- **Greedy rule-graph cycle breaking (`analyze_rules`):** Build the call/jump graph between rules and pick minimal `native_rule` cut vertices (e.g., `value` in JSON, `expr` in Calc). Non-recursive rules inline completely via a compile-time `v.fact "cs"` return-PC stack (`Call` pushes `v.pc + 1`, `Ret` pops and jumps)!
- **Native Quartz recursion:** Compile each `native_rule` as its own `lib.vtrace` machine using **`m.entry_cell_with(rule_pc, ...)`** + **`[ fuse_entry = true, fuse_subloops = false, fuse_after = 8 ]`**. Calls to `native_rule` emit `(H_cell[0])(args...)` directly onto Quartz's **native call stack** (and tail-call directly when stacks are empty!). `fuse_entry = true` fuses the entire acyclic dispatch DAG + inner loops of that rule into **one** self-contained Quartz function (`ipdom` factoring keeps `Opt`/`Alt` diamonds linear!).
- **Virtualized backtracking with edge restoration:** Store the active fail-PC stack in `v.fact "bt"` and the saved call-stack snapshot in `v.fact "cs_bt"`, saving `pos`/`cp` in `r3..r{N-1}` up to `BT_CAP` (spilling deeper frames to `v.host bt_pos`/`bt_cap`). On conditional failure, `v.branch_as(cond, fail_pc, fun tv do ... end)` restores `pos`, `cp`, `bt`, `cs`, and `cs_bt` **only along the backtrack edge**—leaving the hot success path completely free of save/restore overhead.

### Blueprint 5: More Domains & What to Put Where

| Workload | What `pc` represents | Virtual Regs (`r0..rK`) | Compile-Time `v.fact` | `v.host` Lifts | Suggested Flags |
| --- | --- | --- | --- | --- | --- |
| **Query / ETL Filter-Map-Agg** | Plan operator index (`0..steps.len`) | Row index `i`, accumulator(s), current row value/tuple fields | Current schema mode / active predicate version | Columnar `grow` arrays, user closures (`pred`, `map`), output sinks | Default (`fuse_entry = false`), small `cap = 4..8` |
| **Regex / NFA / Glob / Binary Frame FSM** | NFA/FSM state ID | Cursor `pos`, length `n`, frame checksum / field accumulators | Bitmask/depth of open capture groups or sub-FSM return stack | Input byte buffer / string, 256-byte byteclass tables | `fuse_entry = false` (cyclic FSM) or `fuse_entry = true` (acyclic frame parser) |
| **Retro CPU / Emulator** | Guest instruction PC (or basic-block index) | Guest CPU registers (`A, X, Y, PC_lo` or `R0..R7`), flags (`Z, C, N`) | Decoder mode flags (`16-bit vs 8-bit`, privilege/bank mode) | Memory array, MMIO read/write handlers | Default, `cap = 4..16` (avoid peeling data registers!), `fuse_after = 2..8` |
| **DSP Audio / Shader Node Graph** | Topological node index `0..N` | Sample index `t`, active wire signals `w0..wK` | Channel count / sample format | Coefficient buffers, LUTs, state delay lines | Default (`fuse_entry = false`), `cap = 4` |
| **Decision Tree / Rule Engine** | Tree node index `0..N-1` | Input feature vector slots or object reference `x`, score accumulator | Active path constraints (redundant split pruning!) | Feature thresholds/weights tables, leaf action fns | `fuse_entry = true`, `fuse_subloops = false`, `fuse_after = 1..4` |

---

## 4. Observed Benchmarks

All numbers below were directly measured on this codebase using `./quartz --no-pe ...` (with comparisons against interpreters, ahead-of-time staged compilation, and hand-written native Quartz):

### A. Register VM Showcase ([examples/vtrace_showcase.qz](../../examples/vtrace_showcase.qz))

| Workload | Interpreter | `vtrace` Blocks Only (`fuse_after = -1`) | `vtrace` Steady Trace | Native Quartz | Ratio vs Native |
| --- | ---: | ---: | ---: | ---: | ---: |
| `sum_loop` (50M iters) | `850.8 ms` | `259.7 ms` | **`31.1 ms`** | `32.2 ms` | **`1.0×`** |
| `primes` (< 100k, nested loops) | `50.7 ms` | `23.0 ms` | **`2.9 ms`** | `3.0 ms` | **`1.0×`** |
| `two_phase` (20M iters, live refusion) | `485.7 ms` | `177.0 ms` | **`18.6 ms`** | `18.5 ms` | **`1.0×`** |
| `dyn_arith` (`int` + `dbl` via `v.guard`) | `876.1 ms` | — | **`13.7` / `18.5 ms`** | `12.4` / `18.5 ms` | **`1.0×`** |

### B. Virtual-Stack Forth JIT & `cap` Sweep ([examples/forth_vtrace.qz](../../examples/forth_vtrace.qz))

`cap = 4..128` across all 4 classic Forth benchmarks (`sum_sq=333833500`, `gcd_sum=592724`, `collatz_sum=10753840`, `sieve=1899`, **`flat_fallbacks == 0` everywhere**):

| `cap` | `sum_sq(1000)` warm | `gcd_sum(200000)` warm (`forth_direct`: `11.0–12.2 ms`) | `collatz_sum(100000)` cold / warm (`forth_direct`: `78.6–78.7 ms`) | `sieve (8192 x 1000)` cold / warm (`forth_direct`: `76.5–79.9 ms`) |
| ---: | ---: | --- | --- | --- |
| **4** | `0.1 ms` (`v=5, fuse=1`) | **`9.6 ms`** (`13.9×` interp, `v=15, fuse=3`) | `101.1 ms` / **`76.5 ms`** (`18.6×` interp, `v=28`) | `84.4 ms` / **`57.2 ms`** (`43.8×` interp, `v=23`) |
| **16** | `0.1 ms` (`v=5, fuse=1`) | **`9.6 ms`** (`13.2×` interp, `v=15, fuse=3`) | `115.2 ms` / **`75.9 ms`** (`18.8×` interp, `v=74`) | `91.6 ms` / **`54.8 ms`** (`45.4×` interp, `v=47`) |
| **32** | `0.1 ms` (`v=5, fuse=1`) | **`9.6 ms`** (`13.1×` interp, `v=15, fuse=3`) | `129.0 ms` / `77.4 ms` (`v=131`) | `99.6 ms` / `57.3 ms` (`v=79`) |
| **64** | `0.1 ms` (`v=5, fuse=1`) | **`9.6 ms`** (`13.2×` interp, `v=15, fuse=3`) | `161.0 ms` / `78.9 ms` (`v=246`) | `115.0 ms` / `56.5 ms` (`v=143`) |
| **128** | `0.1 ms` (`v=5, fuse=1`) | **`9.6 ms`** (`13.3×` interp, `v=15, fuse=3`) | `222.3 ms` / `86.3 ms` (`v=484`) | `158.4 ms` / `57.5 ms` (`v=271`) |

**Key lesson from the sweep:** Version-cycle fusion scales cleanly up to hundreds of specialized versions with zero fallbacks (`484` versions in Collatz at `cap=128`), yet **`cap = 4..16` is the sweet spot** for steady-state loop performance—larger `cap` values just spend extra cold compile time peeling constant entry iterations before entering the same steady-state fused loop.

#### Recursive Forth (`@`-Hook API + `whole_function` + `self_func` + `tailcall`, `cap=16`)

`compile_forth_rec_vtrace` in [examples/forth_vtrace.qz](../../examples/forth_vtrace.qz) models Forth `recurse` and `exit` directly on Quartz's native stack using `vtrace.cap`, `eager`, `whole_function`, `machine:`, `regs 3`, `self_func ()`, and `tailcall`:

| Benchmark | Result | Native Quartz | `forth_direct` (AOT) | `lib.vtrace` Cold | **`lib.vtrace` Warm** | Ratio (`v`, `fuse`, `flat`) |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `fib(35)` | `9227465` | `107.3 ms` | `428.6 ms` | `124.9 ms` | **`111.9 ms`** | **`1.0×` native / `3.8×` vs `forth_direct`** (`v=3, fuse=2, flat=0`) |
| `ack(3, 9)` | `4093` | `30.0 ms` | `170.2 ms` | `47.5 ms` | **`39.7 ms`** | **`1.3×` native / `4.3×` vs `forth_direct`** (`v=5, fuse=4, flat=0`) |

### C. Native-Stack PEG Engine ([examples/qpeg_vtrace.qz](../../examples/qpeg_vtrace.qz) vs [lib/qpeg.qz](../../lib/qpeg.qz))

| Workload | `qpeg.interpret` | `qpeg.compile` (`@.interpret`) | **`qpeg_vtrace` (`lib.vtrace`)** | Notes (`flat = 0` everywhere) |
| --- | ---: | --- | --- | --- |
| **JSON Parser** (`11,165 B`, `120` objects) | `55.8 ms` | `cold=10.5 ms` / `warm=0.4 ms` | `cold=250.7 ms` / **`warm=0.5 ms`** (`113.3×` interp) | Hand-written `lib/json.qz`: `0.4 ms` |
| **JSON Validator** (`0` caps, `100` reps avg) | — | `~188.4–202.9 MB/s` | **`~214.7–229.2 MB/s`** (**`1.1×–1.3×`** vs old) | `v=101, fuse=2`, zero `pack_flat` or `@.freeze` |
| **Recursive Arithmetic Calc** (`5` exprs) | exact | exact | **exact (`match=true`)** | `native=1`, `v=63, fuse=2` |
| **Structured Log Scanner** (`3` lines) | exact | exact | **exact (`match=true`)** | `native=0`, `v=59, fuse=3` |

### D. Direct AST-Walking JIT ([examples/ast_jit_vtrace.qz](../../examples/ast_jit_vtrace.qz) & [examples/minilang_ast_jit.qz](../../examples/minilang_ast_jit.qz) on [lib/vtrace_ast.qz](../../lib/vtrace_ast.qz))

For an end-to-end guest scripting language (source lexer + recursive-descent parser -> plain nested AST -> reference interpreter + `lib/vtrace_ast.qz` JIT, zero bytecode IR), see **[examples/minilang_ast_jit.qz](../../examples/minilang_ast_jit.qz)** (`primes`, `sieve`, 3-tier `poly_sum`, `fib(35)`, `ack(3, 9)`, mutual `is_even`/`is_odd` parsed from guest source and matching `0.7×–1.2×` of native Quartz with `flat=0`).

Zero bytecode compiler and zero string registries: plain nested AST node tables are auto-interned to `pc`, guest locals live in `regs nlocals` with narrow native `arity`, `For`/`Break`/`Continue` lower via `lib/vtrace_ast.qz` continuations (`stack "k"`), `spec_type` guards polymorphism safely across 3 runtime types (`int`, `dbl`, `str` -> `dyn`), and forward `let` bindings (`vtrace_ast.slot` / `define`) wire mutually recursive functions directly onto Quartz's native stack:

| Workload | Expected | AST Tree-Walker | `ast_jit_vtrace` Warm | Native Quartz | Ratio (`v`, `fuse`, `flat`) |
| --- | ---: | ---: | ---: | ---: | --- |
| `primes` (`< 100k`, `For`+`Break`, `arity=1`) | `9592` | `1041.2 ms` | **`6.6 ms`** | `6.7 ms` | **`158.1×` interp / `1.0×` native** (`v=24, fuse=1, flat=0`) |
| `sieve` (`8192 x 500`, `For`, `arity=1`) | `1899` | `~3893.4 ms` | **`24.3 ms`** | `19.6 ms` | **`160.4×` interp / `1.2×` native** (`v=58, fuse=5, flat=0`) |
| `poly_sum` (`20M int + 20M dbl + str`) | `6e7`/`1e7`/`"dyn_ok"` | `~5010.2 ms` | **`12.5` + `18.6 ms`** | `13.0` + `18.5 ms` | **`1.0×` native** (`v=14, fuse=2, flat=0`) |
| `fib(35)` (`arity=1, nlocals=3`) | `9227465` | — | **`95.3 ms`** | `107.8 ms` | **`0.9×` native** (`v=3, fuse=2, flat=0`) |
| `ack(3, 9)` (`tailcall`) | `4093` | — | **`32.5 ms`** | `29.8 ms` | **`1.1×` native** (`v=5, fuse=4, flat=0`) |
| `even/odd` (`200 x 20`, `slot`/`define`) | `2200` | `~21.1 ms` | **`0.4 ms`** | `0.5 ms` | **`57.4×` interp / `0.8×` native** (`v=23, fuse=6, flat=0`) |

### E. CPS & Nested Coroutine VMs ([examples/lex_parse_vtrace.qz](../../examples/lex_parse_vtrace.qz))

For simple linear pull pipelines (`map`/`filter`/`fold`), use Quartz's lazy `@iter` (`lib/io.qz` `stream`). `lib.vtrace` CPS shines when **two stateful VMs compose two ways** (nested coroutines, e.g., **Lexer `>>=` Parser**) or follow a **runtime graph/grammar**:
- Store bounded/coroutine return continuations as first-class `State` values in `fact`/`stack` (`lex_k = after_num; goto lex_next` and `goto (lex_k:get ())`), so `vtrace` specializes the producer to the consumer's resume state and fuses both loops together with **zero token buffer and zero indirect calls**.
- Escape unbounded recursion (parenthesized sub-expressions `(...)`) onto Quartz's native stack with `vtrace.slot` + `m:bind`.

Measured on a `17,479 B × 25` arithmetic expression (`436,975 B`, exact `365917`):

| Engine | Time (`--no-pe`) | Throughput | Notes |
| --- | ---: | ---: | --- |
| **2-pass lex + RD parse** | `9.1 ms` | `45.6 MB/s` | Allocates token `grow`s |
| **Native 1-pass closure parser** | `11.0 ms` | `37.9 MB/s` | Closure upvalues on `next_tok`/`p_expr` |
| **`vtrace` Fused Lexer `>>=` Parser** | **`2.3 ms`** | **`180.2 MB/s`** | **`3.9×` vs 2-pass, `0.2×` time (`4.8×` faster) vs native 1-pass** (`v=78, fuse=30, flat=0`; `--pe`: `2.3 ms` / `179.9 MB/s`) |

### F. Unified Nested Machines (Interpreters, Coroutines, and VM-Objects)

Every interpreter, coroutine, opcode handler, and VM-object shares one unified shape:

```quartz
-- Child submachine (defined anywhere; mounts onto `vm`)
fun AluSub(m, reg_acc, reg_rhs) =
  let ..m
  sub add = fun done do reg_acc = reg_acc + reg_rhs; done () end
  sub mul = fun done do reg_acc = reg_acc * reg_rhs; done () end
  def .add .mul end
end

-- Parent interpreter wires children's continuations (`ops[op]:to dispatch`)
let m = vtrace.arity 2: machine:
  reg acc = 0; reg rhs = 0
  let alu = AluSub(vm, acc, rhs)
  let ops = [ alu.add, alu.mul ]
  label dispatch = ()
  dispatch:define fun () do
    ...
    ops[op]:to dispatch
  end
  dispatch   -- returned as default entry (`m:func ()`)
endall
```

Parents have two composition choices per child:
- **CPS-inlined submachine (`child:to cont` / `child:ret ()` / `child:to (self:pop_k ())`):** `vtrace` specializes the child's private continuation stack `_k` and fuses parent + child into a single trace (`ExprLexer` `>>=` Parser in [examples/lex_parse_vtrace.qz](../../examples/lex_parse_vtrace.qz), `RowSchema` + `CsvReader`/`JsonWriter` in [examples/csv2json_vtrace.qz](../../examples/csv2json_vtrace.qz)).
- **Outlined child machine (`ChildMachine():func ()`):** runs as its own trace called through a `@.stable`-devirtualized direct call on the native stack — best for recursive submachines or heavy shared kernels.

### G. VM-OOP RFC 4180 CSV -> JSON ([examples/csv2json_vtrace.qz](../../examples/csv2json_vtrace.qz))

Three collaborating VM-objects (`mk_reader`, `mk_writer`, `mk_schema`) with compile-time `fact prof` column specialization (`? -> P|I|N|B|G`), `re_guard` downgrades, `frozen_host` classifiers, and `send` writes. Measured on `300,000` rows (`16.4 MB` -> `42,673,398 B`, byte-identical to [examples/csv2json.qz](../../examples/csv2json.qz) and [bench/csv2json.lua](../../bench/csv2json.lua), `--no-pe` same session):

| Implementation | Best-of-5 Time | Throughput | Notes |
| --- | ---: | ---: | --- |
| [`examples/csv2json.qz`](../../examples/csv2json.qz) (`@.freeze` + `@.interpret`) | `279.1 ms` | `59.0 MB/s` | Baseline meta-traced VM |
| [`examples/csv2json_vtrace.qz`](../../examples/csv2json_vtrace.qz) (`vtrace-cached`) | **`309.0 ms`** | **`53.3 MB/s`** | `v=37, fuse=2, refuse=0, flat=0` (`--pe`: `327.6 ms`) |
| [`examples/csv2json_vtrace.qz`](../../examples/csv2json_vtrace.qz) (`vtrace-fresh`) | `375.2 ms` | `43.9 MB/s` | Includes schema `@.loadstring` compile (`--pe`: `426.3 ms`) |
| [`bench/csv2json.lua`](../../bench/csv2json.lua) (`luajit`) | `1011.2 ms` | `16.3 MB/s` | ~`3.3×` slower than `vtrace-cached` |

---

## 5. Eight Rules for Modeling Fast `vtrace` VMs

1. **Separate volatile values (`v.const`/`v.tag`) from structural invariants (`v.fact`).**
   Loop induction variables and input data should use `v.const` / `v.tag` so they widen cleanly at `cap`. Virtual stack pointers (`sp`, `rp`), active rule return stacks (`cs`), and backtrack stacks (`bt`) belong in `v.fact` so `ctx_generic` never drops them and stack-manipulation ops fold away completely.
2. **Pick a sensible `cap` (`4–16` for loops, `1–4` for parsers).**
   The default `cap = 64` allows aggressive peeling for small constant programs, but tight dynamic loops (`sieve`, `collatz`) run fastest at `cap = 4..16` with much lower cold `@.loadstring` compile time.
3. **Keep `nreg` small (`<= 8–10`) and spill cold depths to `v.host` arrays.**
   Every live register becomes a parameter passed into cold stubs and native recursive rule calls. In Forth, `DS_CAP=6, RS_CAP=4` (`nreg=10`) fits `sieve`'s entire nested `do..loop` in scalars; in `qpeg_vtrace`, shrinking `BT_CAP` to `3` (`nreg=6` without captures) cut recursive argument passing in half while still auto-spilling depth `>= 3`.
4. **Tune one unified `warmup` threshold (not two modes):**
   Both hot loop headers and repeated entry roots (recursive functions, DAG rules, parsers) fuse automatically under the same defaults (`fuse_entry = true, fuse_subloops = true`). Keep `warmup = 1..8` (`eager` for small recursive functions), keep `nreg` narrow with `arity`, and call `m:bind(slot, pc0)` for recursive functions — reserving `fuse_subloops = false` only for specialized grammars like `qpeg_vtrace` that explicitly opt out of inner subloop fusion.
5. **Emit tight inner scan loops & fast early exits with `v.exec` (never capture closures).**
   If an instruction scans bytes (`Op.Span`, `Str`) or returns immediately on empty backtrack (`if cond then return -1 end`), emit an inline `v.exec` loop with a fresh unique local name (`var _sp17 = ...`) rather than compiling byte-by-byte block edges.
6. **Put cold register restores inside `v.branch_as` / `v.guard` refine hooks.**
   When restoring saved state only on backtrack or guard bailouts, mutate `tv.move`/`tv.clear`/`tv.set_fact` inside `branch_as`/`guard`—those writes compile exclusively onto the taken branch and add zero instructions to the fallthrough hot path.
7. **Always `v.host` invariant arrays, lookup tables, user callbacks, and recursive rule cells.**
   `v.host` deduplicates identical arrays/tables/closures per machine and binds them directly into the generated chunk's environment. Avoid embedding mutable arrays per-value via `lit_str`.
8. **Always inspect `m.show ()` once.**
   Verify `flat_fallbacks == 0` (`kind=structured`), confirm inner loops became `for __goN do` rather than unrolling, and check that dead stack copies folded cleanly via single-use tail folding.

---

## 6. Choosing Between `lib.vtrace`, `@.interpret` Metatracing, and `lib.staged`

Quartz now gives you **three complementary staging tools** depending on your deployment target and workload:

| Tool | Mechanism | Cold Cost | Steady-State Speed | Virtual Stacks & Domain Simplifications | Works in `.qbin` AOT / `qvm`? | Best For… |
| --- | --- | --- | --- | --- | --- | --- |
| **`@.freeze` + `@.interpret`** ([VM_GUIDE.md](VM_GUIDE.md)) | Built-in Backward-Residual Version Loops (`vm/jit/loop.qz`) | **Very low (`~1–11 ms`)** | **Up to `545 M ops/s`, `134–498 MB/s`**, beats C Lua 5.5 on all 6 benchmarks + **AVX2 vectorizable** | Uses fixed-arity interpreter locals (`reg0..reg4`, `LHeap` constant-index homing) | **Yes** (`--jit`, `--tier=interp`, `quartz aot` / `qvm`) | Full production VMs needing `.qbin` AOT / `--tier=interp` compatibility, sub-10 ms warmup, or huge `>100`-opcode interpreters (`lua55_meta`, `wasm`, `codec`, `qpeg`). |
| **`lib.vtrace`** ([lib/vtrace.qz](../../lib/vtrace.qz)) | Pure-Quartz Version-Cycle & DAG Tracing -> `@.loadstring` | Medium (`20–250 ms`) | **Matches native Quartz (`0.9×–1.0×`)**; beats staged Forth (`54.8 vs 79.9 ms`) & `@.interpret` PEG validator (`229 vs 188 MB/s`) | **Maximum control:** virtualized stacks (`sp`/`rp`, `bt`/`cs`), type-tag elision, unrolled `Str`/`Span`/`guard` specialization, native call stack recursion | No (requires frontend `@.loadstring` at runtime) | Custom VMs, compilers, query/regex/PEG engines, & DSLs in pure Quartz where **expressing the abstract semantics** cleanly eliminates stacks, loops, and dispatch with zero C hooks. |
| **`lib.staged`** | Multi-stage `@` AST/text staging -> `@loadstring` | Low–Medium (`10–50 ms`) | Native Quartz + **AVX2+FMA** (`lib/query.qz`) | Explicit AoS $\to$ SoA column layout transforms and compile-time formula specialization | Yes via `staged.text` / `staged.file` codegen (`staged.jit` uses `@loadstring`) | Long-lived columnar queries, AoS $\to$ SoA transformations, statically known pipelines (`lib/immdb.qz`, `lib/query.qz`). |

**Rule of thumb:**
- Use **`lib.vtrace`** when you have a VM, state machine, stack language, parser, or rule engine and want **virtual-stack elimination, custom `fact`-driven specialization, and trace-level code emission** in ~150 lines of pure Quartz.
- Use **`@.freeze` + `@.interpret` ([VM_GUIDE.md](VM_GUIDE.md))** when you want **fast warmup, standalone `.qbin`/`qvm` AOT, `--tier=interp`, or C-speed VM loops** written directly as a standard Quartz interpreter.
- Use **`lib.staged`** when the main win is **AoS $\to$ SoA memory layout rewriting or vectorized analytical kernels** generated ahead of time.
