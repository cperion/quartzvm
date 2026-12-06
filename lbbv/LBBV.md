# Writing Scalable, Self-Specializing Software with `lbbv/`

**An architectural handbook to the LBBV programming paradigm—and to building self-specializing VMs, DSLs, reactive object graphs, and typed SoA arenas with the [`lbbv/`](lbbv.qz) package, beside [DESIGN.md](../DESIGN.md) and [SPEC.md](../SPEC.md).**

> **Looking for the step-by-step course & full API atlas?** Read [`lbbv/GUIDE.md`](GUIDE.md) (8-lesson course, complete feature & API reference across all 8 submodules, use-guide cookbook, and staging golden rules) and run the interactive companion [`examples/lbbv.qz`](../examples/lbbv.qz) (`./quartz examples/lbbv.qz`).

### Package Layout

| Module | Role |
|---|---|
| [`lbbv/cfg.qz`](cfg.qz) | Static CFG, Cooper–Harvey–Kennedy dominators, exact natural loops (`leader == 2`), backward liveness (`is_live` / `is_live_out`, `scrub` dead regs) |
| [`lbbv/ir.qz`](ir.qz) | Direct Basic-Block IR builder, jump-threading, iterated DSE, loop-depth-weighted interference coloring & copy coalescing (`lbbv.ir`) |
| [`lbbv/core.qz`](core.qz) | Plain-Quartz bytecode stencil LBBV engine on `@micro.arena` + `@micro.stamp` + `BC_PATCH` (`stencil`, `effect`, `as_tag`, `machine`, `with_cfg`, `hdrmap`, `want_tag`/`want_guard`, `dispatch`, `call_sub`/`tail_sub`/`ret_sub`, `cap`) |
| [`lbbv/kit.qz`](kit.qz) | Shared VM primitives (`spec` via `want_tag`, `uid`, `call`, `scalar_key`) |
| [`lbbv/peg.qz`](peg.qz) | `qpeg` — LPeg-style PEG Parsing VM compiled via stencil LBBV + automatic `lbbv.cfg` (`lbbv.peg`) |
| [`lbbv/tree.qz`](tree.qz) | Generic structured-AST runner, walker & recorder + automatic `lbbv.cfg` (`Flow`, `Cond`, `cond`, `expr`, `record`, `walk`, callable `compile`) |
| [`lbbv/activity.qz`](activity.qz) | LBBV-backed Quartz activities (`lbbv.activity Name nreg = def ... end`, `:extend`, `:cap`, `@call`) |
| [`lbbv/object.qz`](object.qz) | Staged OOP `meta` objects, reactive graphs & typed SoA arenas (`lazy fun`, `staged fun`, `query fun`, `memo fun`, `proc fun`, `super`, `is`, `is_ty`/`tag_of`, `Class:arena ()`, `batch`, `plan_cap`) |
| [`lbbv/lbbv.qz`](lbbv.qz) | Unified facade & root policy spine (`cap`/`with_cfg`/`inline_depth`/`self_inline`/`tail_hops`/`inline_budget`, `stencil`/`effect`/`as_tag`/`is_sym`/`tag_of`; re-exported by [`lib/lbbv.qz`](../lib/lbbv.qz)) |

---

## The LBBV Software Philosophy

Conventional software forces a painful split: either write clean, layered, dynamic abstractions and accept interpretation/dispatch overhead, or hand-specialize fused fast paths and duplicate your domain logic across dozens of brittle cases.

`lbbv/` treats **Lazy Basic Block Versioning** not just as a compiler trick, but as a **general way to structure software that scales**—from tiny parsers and embedded DSLs up to reactive object graphs and million-row data arenas:

1. **Write Semantics Once, Synthesize Fast Paths on Demand.**
   Describe *what* an operation means once—as a grammar (`lbbv.peg`), a structured AST (`lbbv.tree`), an activity handler (`lbbv.activity`), or a class method (`lbbv.object`). Never hand-write fused fast paths or monomorphized duplicates; LBBV synthesizes them lazily on the exact shapes actually reached at runtime, and uncalled code compiles to zero bytes.
2. **Domain Invariants Are First-Class Facts.**
   Types (`int`, `dbl`, `str`), constants, proven bounds (`"ch"` proves `pos < len` and caches `s[pos]`), and return targets are propagated through the compiler as a small, **soundly-degrading fact lattice** (`const` / `tag`). Any fact can drop back to `unknown` without changing semantics—turning domain knowledge into eliminated checks, dead-branch pruning, and zero-cost specialization.
3. **Composition Compiles to Flatness.**
   Small reusable pieces—plain Quartz `stencil`/`effect` handlers, chained `lazy` mutations, multi-level `super` inheritance, composed grammar combinators, or stacked activities—stamp and fuse across boundaries into **one flat bytecode arena or tight native loop**. Abstraction depth at authoring time costs nothing at execution time.
4. **Bounded Laziness Everywhere.**
   Unbounded laziness leaks memory and blows compile budgets. Every layer in `lbbv/` enforces explicit, composable bounds: `cap` caps versions per PC (degrading soundly to a generic fallback), `inline_depth`/`self_inline`/`tail_hops`/`inline_budget` bound subroutine inlining, `batch` auto-flushes deferred mutation queues into repeated unrolled native batches, and `plan_cap` hard-bounds distinct fused plans to `O(methods)`.
5. **Automatic Hot/Read/Write Working Sets Over Sparse State.**
   Keep the 1–8 values touched on the hot path of a custom machine (`lbbv.machine` / `lbbv.tree`) in `g0..g7` (with up to 230 flat registers total) and cold tables/buffers captured directly in plain Quartz `stencil`/`effect` closures. In `lbbv.object`, staged `SelfProxy` automatically infers the exact read/write fields touched by each plan, method, or SoA pass (no manual `:uses`/`cold` or 8-field limit). When scale flips from one object to thousands of identical objects, the exact same class definition transposes 90° into typed `grow.i32`/`grow.f64`/`grow.val` SoA columns (`Class:arena ()`) with zero rewrite of domain logic.
6. **Glass-Box Specialization (`show ()` and `stats`).**
   No black-box JIT magic. Every machine exposes its compiled arena versions (`show ()`, `versions`, `order`) and counters (`stats`: `versions`, `stamps`, `patches`, `linked`, `self_loops`, `peeks`, `scrubbed`, `inlined`), while `lbbv.object` prints generated staged plans (`Class:show ()`) so you can inspect specialization, verify loop back-edges, audit cache hits, and catch version leaks immediately.

Because `lbbv/core.qz` stamps pre-compiled Quartz bytecode stencils (`@micro.stamp`) directly into an appendable `@micro.arena` with `BC_PATCH`—which QuartzVM's host LBBV + copy-and-patch x86-64 JIT compiles straight to machine code with `g0..g7` pinned in `r0..r7` (zero `@loadstring`, zero re-parsing)—building a ~50–2,500x engine reduces to three design choices:

1. **Hot state in registers (`g0..g7` in hw regs, `g8..g229` in native frame locals), cold state captured in plain Quartz `stencil`/`effect` closures.**
2. **A well-chosen `pc` space and a small, soundly-degrading fact lattice (`const` / `tag`).**
3. **Clean per-instruction handlers** that compose plain Quartz stencils (`lbbv.stencil`, `lbbv.effect`, `lbbv.as_tag`) with guards, branches, loop back-edges, and inline PIC `dispatch`.

---

## 1. The Architecture

Every LBBV VM in this repository follows the same three-stage pipeline ([DESIGN.md §10](../DESIGN.md#10-describe-then-run--and-extend-handler-tables-by-spread)):

```mermaid
flowchart LR
    D["1. Describe<br/>Pure AST / Grammar / Program"] --> L["2. Lower & Link<br/>Static peepholes, CFG / continuations"]
    L --> I["3a. Reference Interpreter<br/>Oracle & baseline"]
    L --> J["3b. lbbv.machine (1..230 regs)<br/>Plain-Quartz Stencils + Facts + CFG"]
    J --> Q["@micro.arena + @micro.stamp + BC_PATCH<br/>Zero @loadstring -> Quartz Host JIT (g0..g7 in r0..r7)"]
```

1. **Describe** the guest program as plain, inspectable data (`union` AST, grammar, or decoded binary).
2. **Lower / Link** purely static structure once up front before LBBV ever runs (§6).
3. **Run** with **two engines over the exact same lowered representation**: a small reference interpreter (your oracle and baseline) and an `lbbv.machine` compiler configured with policies (`cap`, `with_cfg`, `inline_depth`, `self_inline`, `tail_hops`, `inline_budget`).

### Reference VMs in This Repository

| VM | `pc` Space | Hot Registers (`g0..g7`) | Key LBBV Facts | Cold State (Captured in Stencils) |
|---|---|---|---|---|
| [examples/lbbv.qz](../examples/lbbv.qz) | Bytecode / AST / Grammar / Object | 2–12 flat regs (`machine 12` + SoA cols) | `const`, `tag`, `guard`, `spec.refine`, `dispatch`, reactive `memo` | Private buffers, `lbbv.object` SoA arenas |
| [tests/t114_lbbv_lib.qz](../tests/t114_lbbv_lib.qz) | Bytecode offset (primes benchmark) | 4 guest regs (`n, cnt, d, t`) | `const` folding, `cap 1` parity | — |
| [examples/mini_lang.qz](../examples/mini_lang.qz) | Basic-Block IR (`lbbv.ir`) PC (`0..N-1`) from one-pass `lbbv.peg` lex + direct RD/Pratt | Live-range colored `nreg` (`g0..g7` in hw regs, `g8+` in native frame locals) | `want_tag` (`spec.refine` `int -> dbl -> str -> dyn`), `hdrmap`, DSE, copy coalescing | Flat token `grow` arrays, IR oracle |
| [examples/mini_tree.qz](../examples/mini_tree.qz) | Structured AST / Statement stream | Dynamic `nreg` via region planner | `spec.refine`, `want_tag`, region remapping | Region `frame`, `qpeg` tokenizers |
| [lib/forth_jit.qz](../lib/forth_jit.qz) | Product `(ip << 8) \| (dc << 4) \| rc` | `g0..g5` DS cache, `g6..g7` RS cache | `const` + dead-slot zeroing; zero-code `move`/`swap` | Spill stacks `ds`/`rs`, linear `mem` |
| [lib/wasm.qz](../lib/wasm.qz) | Decoded op index | Up to 8 Wasm locals | Static Wasm types + `const` | Globals, callee table |
| [lib/nes.qz](../lib/nes.qz) | 6502 PC | CPU regs (`A, X, Y, SP, P, cyc`) | `const` flags / immediate operands | Bus, RAM, cartridge PRG |
| [lbbv/peg.qz](peg.qz) | PEG op index + synthetic `FAIL_PC = -1` | `s, len, pos, sp, cp, ch, fail_pc, ret_pc` | Lookahead cache `ch` (`nil -> "ch" -> const`), phantom `fail_pc`/`ret_pc` | Backtrack/call & capture `grow`s, native `dispatch` PIC |

### Nesting Machines

A machine is an ordinary value, so one machine's step can run another. [`examples/mini_tree.qz`](../examples/mini_tree.qz) has multiple machines in two layers: the outer statement machine (`pc` = source byte offset) pulls its tokens from inner [`lbbv.peg`](peg.qz) machines, each a compiled grammar with its own PEG-op `pc`, facts, and `@micro.arena`, called as plain values.

- **Each level has its own register budget and `@micro.arena`.** An inner machine's `g0..g7` live in its own arena closure; nesting never widens the outer frame. Pick the smallest comfortable `n` per level (§2).
- **Each level has its own `pc` space, facts, `cap` and versions.** The outer key (`pc` + guest variable facts) and the inner key (`pc` + `"ch"`/`R_FAIL`) never mix, so neither multiplies the other's versions.
- **Nest at translate time or at run time.** Inner machines called from a step run while the outer machine *translates*: tokenizing is paid once per version and costs nothing once warm. A version's `stencil`/`effect` handler can also call another machine's `entry` at run time (captured directly in the Quartz closure): an object method calling a parser, an emulator CPU calling a sound-chip machine.
- **It is the same tower all the way down:** QuartzVM's host JIT compiles `@micro.arena` bytecode with copy-and-patch LBBV, and a machine's step may itself drive other LBBV machines.

---

## 2. Partitioning State: Hot Registers (`g0..g7`) vs. Wide Locals (`g8..g229`) vs. Plain Stencils

`lbbv.machine n` accepts any `1 <= n <= 230` registers in one appendable `@micro.arena`:

- **`g0..g7`** (up to 8 args): passed directly as the arena closure's parameters and kept in hardware registers `r0..r7` across direct `BC_JMP` back-edges and version transitions with zero heap or array traffic.
- **`g8..g229`** (`n > 8`): loaded once at arena entry from a per-machine staging array into native QuartzVM frame locals (`fp[8..]`) and accessed at zero allocation cost inside the arena. Call `m.entry pc` (1..8 args) or `m.entry_args pc` (takes a single `grow` of `1..nreg` values) to enter wide machines cleanly.

### Use the Smallest Comfortable `n`

Every live guest register occupies a local slot in the arena frame, and `r0..r7` hold the hottest 8 registers in hardware:

- Size the machine to the state the program actually uses, not to the maximum. A machine that only needs 4 values declares `machine 4`, never `machine 8` "just in case".
- Compute `n` before building the machine when it depends on the guest program, and size it to the widest *working set* (`lbbv.ir` colors non-overlapping live ranges and places innermost-loop variables into `g0..g7`).
- Past 8 values, pass `machine n` directly (`machine 12`, `machine 21`, up to `230`): keep the hottest 8 loop-carried registers in `g0..g7`, while `g8..` stay in native frame locals.

### The Four Hot-Register Archetypes

1. **Live machine state:** Cursors, counters, and guest registers mutated on every step (`s, len, pos, sp, cp` in `qpeg`; `A, X, Y, SP, P, cyc` in `nes`; locals in `mini_lang`/`wasm`). Cache invariant lengths like `s.len` in a register at entry rather than reloading `.len` on every check.
2. **Virtual stack cache:** Keep the top `k` stack slots in `g0..g{k-1}` and encode the live cache depth in `pc` (`forth_jit`). Stack shuffles (`DUP`, `SWAP`, `OVER`, `ROT`, `>R`, `R>`) become compile-time `move`/`swap` calls that emit **zero code**, and spill/refill only occurs when depth crosses `0` or `k`.
3. **Lookahead / proven cache:** Hold a recently loaded value in a register whose `tag` also proves a precondition. In `qpeg`, `tag(R_CH) == "ch"` proves **both** `pos < len` and `R_CH == s[pos]`, so a 6-way `TestChar` dispatch chain checks bounds and loads `s[pos]` **once** instead of six times.
4. **Phantom fact slots:** Registers that carry compile-time-only `const` metadata (`R_FAIL`, `R_RET` in `qpeg`) and simply pass `0` when unknown. When `known`, they turn indirect jumps (`Fail`, `Ret`) into direct `jump`s; when cleared or past `cap`, the handler never reads the register and falls back to memory.

### Plain-Quartz Bytecode Stencils (`lbbv.stencil`, `lbbv.effect`, `lbbv.as_tag`)

Handlers are written as **ordinary Quartz functions** compiled AOT once to bytecode `Proto`s — zero string templates, zero `@loadstring`, zero `host` wrapping:

- **`let op_add = lbbv.stencil fun (a, b) do a + b end`** — Pure stencil. When all arguments are compile-time constants (`not is_sym`), calling `op_add(2, 3)` **executes directly at Stage 0** and folds to `5` (zero emitted bytecode!). When any argument is a symbolic `Reg` or `Stamp`, it returns a lazy `Stamp` that `@micro.stamp` copies and remaps directly into `@micro.arena`.
- **`let ef_push = lbbv.effect fun (buf, v) do buf:push v end`** — Side-effecting stencil (never constant-folded at Stage 0). Pass it to `exec (ef_push(buf, reg 0))` for statement-only effects or `set(r, ef_pop buf)` when returning a value.
- **`lbbv.as_tag("int", op_add(reg 0, reg 1))`** — Attaches a proven result tag to a `Stamp` (so `kit.spec.store` preserves known types across stencil calls without extra guards).
- **Cold state lives in normal Quartz closures/values:** Allocate typed `grow` buffers (`grow.i32`, `grow.u8`, `grow.f64`, `grow.val`), lookup bitmaps, or side-channel output boxes inside `compile_with(...)` and pass them directly as stencil arguments (or capture them in a per-machine `effect`/`stencil` closure). Simple stencils inline directly into `@micro.arena` via `@micro.stamp` with zero call overhead; larger multi-loop stencils (e.g. cold grow/unwind helpers) automatically emit a compact direct call.

---

## 3. Designing `pc`

[`lbbv/core.qz`](core.qz) keys versions by `str pc` plus register facts. Choosing the right `pc` space eliminates entire classes of runtime branches and prevents wasting `cap`.

| `pc` Pattern | When to Use | Why It Works |
|---|---|---|
| **Flat bytecode index** (`0..code.len-1`) | Register VMs, PEG VMs, decoded binaries | Simple `advance ()` (`pc + 1`), natural `target <= cur_pc` back-edge test |
| **AST node ID** | Tree-walking languages (`lbbv.tree`) | Pre-link each statement to its continuation `after[id]` and `is_back[id]`; zero bytecode lowering |
| **Product `pc`** (`(ip << 8) \| (dc << 4) \| rc`) | Stack machines (`forth_jit`), multi-mode lexers | Small finite structural invariants (stack depth, lexer mode) live in `pc` instead of consuming `cap` versions per `ip` |
| **Synthetic cold `pc`** (`FAIL_PC = -1`) | Shared error/backtrack/deopt paths (`qpeg`) | Never compiled unless actually hit at runtime; keeps hot blocks small and straight-line; still specializes on incoming facts (`R_FAIL`) when reached |

---

## 4. Designing the Fact Lattice (`const` & `tag`)

Every register `r` in a version context carries either:
- a known constant: `set_const(r, v)` (keyed as `|r=v`, also infers its primitive tag),
- a known tag: `set_tag(r, t)` (keyed as `|r:t`), or
- nothing (`clear r`, omitted from the version key).

### The Sound Degradation Rule

When `per_pc[str pc]` reaches `cap`, `lbbv/core.qz` routes new arrivals to the **generic context `generic_ctx ()`** (all `known = false`, all `tag = "dyn"` so it never collides with peeked versions). Therefore:

> **Every fact you define must be a sound refinement of `unknown`/`"dyn"`.** Dropping any `const` or `tag` back to `nil`/`"dyn"` must always produce slower, more general code with **identical semantics**.

Never store a mandatory invariant (like stack depth or whether a register is live) in `const`/`tag` if dropping it to `nil` would miscompile—encode mandatory structural invariants in `pc` instead (§3).

### Choosing Between `const` and `tag`

- **Use `set_const(r, v)`** for low-cardinality exact values:
  - Constant folding of immediates and pure expressions (`known a and known b` or automatic Stage-0 `stencil` folding).
  - Matched single bytes (`TestChar c` sets `set_const(R_CH, c)` on fall-through so the following `Char c` folds to `pos + 1`).
  - Static jump targets in phantom registers (`R_RET`, `R_FAIL`).
  - **Anti-pattern:** Putting high-cardinality values (raw arbitrary bytes `0..255`, loop induction variables `i = 0, 1, 2, ...`) into `const` at a shared merge point blows `cap` on the first few iterations and leaves dead specialized versions behind.
- **Two ways to specialize types:**
  - **Runtime Peeking (`want_tag`, `want_guard`, `lbbv.kit.spec.refine`):** On first encounter, emits a `BC_PATCH` stub that captures live runtime register values (`peek`), then emits **one direct type/predicate guard** for the observed value (with exclusion bail-out tags `"!" .. tag` re-peeking on misses until `cap` degrades cleanly to `"dyn"`).
  - **Proven-property & domain tags (`set_tag`, `set_as`, `as_tag`):** `"ch"` in `qpeg` proves `pos < len` and `r == s[pos]`; lexers tag character classes (`"alpha"`, `"digit"`, `"ws"`).

### Dead-Slot Scrubbing & Canonicalization

With `with_cfg`, backward liveness (`CFG.is_live`) automatically runs `scrub_ctx` on every block edge and `hdrmap` generalizes changed induction constants on back-edges while preserving loop-invariant constants. Without a CFG, manually clear dead scratch registers (`clear r`) before jumping to a loop header or shared cold failure stub.

---

## 5. Writing Handlers: Control Flow, Loops, Inlining & Indirect Jumps

### `branch`/`branch_not` vs. `guard`/`guard_not` vs. `ret_if`/`ret_if_not`

All conditional verbs take a boolean (constant-folded at Stage 0!) or a `Stamp` predicate (e.g. `op_lt(reg a, reg b)`), and emit a direct arena conditional jump (`JFALSE`/`JTRUE`) to a lazy `BC_PATCH` edge or existing version:

- **`branch(test, target)` / `branch_not(test, target)`:** Conditional jump to `target` carrying the current context unchanged.
- **`guard(test, target) refine` / `guard_not(test, target) refine`:** Conditional jump to `target` where `refine tx` updates the taken arm's context copy (`tx.clear`, `tx.set_tag`, `tx.set_const`), while the fall-through continues in the current slice:

```quartz
-- Example from lbbv/peg.qz: TestChar propagates proven-loaded `ch` across alternatives
guard(op_ge(reg R_POS, reg R_LEN), t) (fun tx do tx.clear R_CH end)
set_as(R_CH, "ch", op_byte_at(reg R_S, reg R_POS))
guard(op_ne(reg R_CH, c), t) (fun tx do tx.set_tag(R_CH, "ch") end)
set_const(R_CH, c)
advance ()
```

- **`ret_if(test, expr)` / `ret_if_not(test, expr)`:** Direct early return from the arena without creating another version.

### Loops: `with_cfg` Natural Loops vs. `loop`/`exit` & Stencil Kernels

- **Best: attach `lbbv.cfg.analyze` via `with_cfg cfg:`** (used automatically by `lbbv.ir`, `lbbv.peg`, and `lbbv.tree`):
  Cooper–Harvey–Kennedy dominators find exact natural loop headers (`leader == 2`) — even when a loop body precedes its header (`target > src`). Each header is committed as a loop header in `@micro.arena` (so QuartzVM's host JIT compiles the arena backward `BC_JMP` directly into an x86-64 + AVX2/FMA native loop!), and `hdrmap` generalizes changed induction constants on back-edges while preserving loop-invariant constants.
- **Manual back-edges without a CFG (`cfg == nil`):** On-the-fly compilers can use `loop t` on backward jumps (`if t <= cur_pc then loop t else jump t end`), which marks `t` as a dynamic loop header so `hdrmap` widens changed induction constants across back-edges while closing directly into a backward `BC_JMP`; or use `exit t` to force a version boundary.
- **Guest subroutine inlining (`call_sub` / `tail_sub` / `ret_sub` / `drain_istack`):** Compile-time `istack` defaults match ~1/2 of the main JIT (`inline_depth 4` vs `8`, `self_inline 2` vs `4`, `tail_hops 2` vs `4`, `inline_budget 256` vs `512`, `cap 128` vs `255`), carrying caller constants and tags across nested guest calls and folding returns statically.
- **Tight inner scans as plain Quartz stencils:** When a guest instruction is itself a tight inner scan (like `Span` in `qpeg` scanning whitespace, digits, or unescaped string bytes), write a plain Quartz `for` loop in a `lbbv.stencil` function and stamp it with `set(R_POS, st_span_range(reg R_S, reg R_POS, reg R_LEN, lo, hi))`:
  ```quartz
  let st_span_range = lbbv.stencil fun (s, p0, n, lo, hi) do
    var p = p0
    for p < n and s[p] >= lo and s[p] <= hi do p = p + 1 end
    p
  end
  ```

### Indirect Jumps, Calls & Returns (`dispatch`)

`jump` / `exit` require a compile-time `pc`. For dynamic targets (deep `Ret`, dynamic `Fail` unwind, `call_indirect`, `br_table`), combine a **phantom-register fast path** with **`lbbv.core`'s built-in inline PIC `dispatch expr`**:

1. **Fast path:** If the phantom slot (`R_RET` / `R_FAIL`) is `known`, clear it and emit a static `jump (value r)` (zero memory read, zero guard).
2. **Slow path:** Call `dispatch target_pc_expr`. `lbbv/core.qz` stores the dynamic target PC into a per-machine dispatch box and emits a self-extending Polymorphic Inline Cache (`BC_PATCH` → `if target == k then BC_JMP version_k else next_pic`), jumping directly between versions inside the **same** `@micro.arena` with zero call overhead and zero stack growth!

---

## 6. Do Static Work Once Before LBBV Runs

LBBV specializes *dynamic* control flow and facts; don't make it rediscover static properties at runtime:

- **Fuse static runs:** Adjacent literal bytes → `Str` (one bounds check + inline compares); `Char`/`Set` unions and differences → one analyzed charset (`single`, `range`, `small`, `neg_small`, `neg_ctl_small`, or 256-byte `grow.u8`).
- **Lift predictable tests:** Flatten `Alt` chains and lift `TestChar`/`TestSet`/`TestAny` head-tests (`qpeg`) so non-matching branches never push/pop backtrack frames.
- **Standard peepholes:** Jump threading (`Jmp L1 -> Jmp L2`), tail-call elimination (`Call T; Ret -> Jmp T`), algebraic strength reduction (`2 mod 0=` → `(x & 1) == 0` in `forth_jit`).
- **Pre-link structured control flow:** Compute explicit continuation IDs and back-edge flags once (`lbbv.tree`, `wasm`).

---

## 7. LBBV-Backed Quartz Activities (`lbbv.activity`)

When you want a domain-specific Quartz activity (`MyDSL: ... end`, [DESIGN.md §4–§5](../DESIGN.md#4-step-2-activities)) to compile directly to native x86-64 via LBBV—without defining a separate AST or parser—**the handler table IS the opened vocabulary**:

```quartz
import lbbv.lbbv

let cond   = lbbv.cond
let Cond   = lbbv.tree.Cond
let op_add = lbbv.stencil fun (a, b) do a + b end
let op_lt  = lbbv.stencil fun (a, b) do a < b end

-- Define handlers once: each returns a `do ... end` block over LBBV's translator vocab.
-- Compose or extend handler tables freely with `..` spread or `Machine:extend extra`.
lbbv.activity Machine 3 = def
  fun set_k(r, k) = do set_const(r, k) end
  fun add(d, a, b) = do
    set(d, op_add(reg a, reg b))
  end
  fun lt(a, b) = cond do
    if known a and known b then Cond.Const (value a < value b)
    else Cond.Expr (op_lt(reg a, reg b)) end
  end
end

-- Now `Machine:` IS a Quartz activity whose body compiles straight into `@micro.arena`!
let sum_to = Machine:
  set_k(0, 0)
  while_ (lt(0, 1)):
    add(0, 0, 2)
  end
  ret 0
end

sum_to(0, 100000, 1)      -- callable directly via `@call`; also `.stats`, `.show ()`, `.run`
```

Built-in control-flow verbs in the opened block: `when_`, `if_`, `while_`, `loop_`, `for_range(idx, limit)`, `break_`, `continue_`, `ret`, `ret_expr`, plus policies right on the activity (`Machine:cap 8`, `Machine:extend extra`). `lbbv.peg` compiled patterns also expose zero-alloc `@iter` match streams (`for tok in pat:scan text:` / `pat:scan_from(text, pos)`).

---

## 8. Staged Self-Specializing Objects, Reactive Graphs & SoA Arenas (`lbbv.object`)

`lbbv.object` combines Quartz's first-class staged functions ([`lib/staged.qz`](../lib/staged.qz)) with LBBV—giving you Quartz `meta` classes (`is` subtypes, multi-level inline-fused `super`) written as plain Quartz methods that scale seamlessly from one wide object, to reactive multi-object graphs, to homogeneous typed Structure-of-Arrays (SoA) arenas—all from **one** class definition:

```quartz
import lbbv.lbbv

lbbv.object Widget = do
  fields [ x = 0, y = 0, w = 100, h = 40, r = 0, g = 0, b = 0, a = 255, z = 0, tag = "" ]

  -- Shape-keyed lazy mutations (arity inferred via `@.arity`; only touched fields loaded/written)
  lazy fun move(self, dx, dy) =
    self.x = self.x + dx
    self.y = self.y + dy
  end

  lazy fun resize(self, nw, nh) =
    self.w = nw
    self.h = nh
  end

  -- Opt-in compile-time staged constant mutation (scalar args folded into the plan key)
  staged fun set_layer(self, k) = self.z = k

  -- Fine-grained reactive memo query (reads `w` and `h` automatically)
  memo fun area self = self.w * self.h
end
```

### Bounded Staged Fusion, Type Specialization & Automatic Field Tracking
- **Ordinary Quartz methods (`lazy fun`, `staged fun`, `query fun`, `memo fun`, `proc fun`):** Arities are inferred automatically from `@.arity fn` (first parameter is `self`). A `SelfProxy` automatically infers read fields, written fields, and compile-time constants—with zero manual `:uses`, `cold`, or 8-field ceiling. (Declarative `def ... end` tables using `lbbv.lazy`/`lbbv.staged`/`lbbv.query`/`lbbv.memo`/`lbbv.proc` are also supported.)
- **Shape-keyed `lazy fun` (default):** Keyed on `(field_tags, op_name, arg_type_tags)`, never on raw argument values—so `w:move(1, 2)` and `w:move(50, -3)` reuse the exact same fused native closure via `_args`. Known branches (such as `if self.mode == 1` after `a:open ()`) fold away at Stage 0; assignments across dynamic `if` or `for` loops demote constants soundly.
- **Opt-in `staged fun`:** Folds compile-time scalar constants (`nil`/`bool`/`int`/`dbl`/`str`, enforced via `lbbv.kit.scalar_key`) directly into the fused plan; rejects reference arguments with a clear error.
- **Bounded laziness (`batch` default 32, `plan_cap` default 64):** Auto-flushes once `_q.len >= batch` (turning loops of mutations into repeated hits of one N-way unrolled batch), and degrades to cached 1-op plans past `plan_cap`.
- **Self-specializing `query fun` / `memo fun` / `proc fun`:** Compile lazily on first call (`uncalled = 0`). Methods can dispatch on `is_ty(v, T)` / `tag_of v` and loop with `for i in range(0, n) do ... end` or `for w in ... do ... end`: each version specializes on the touched field/arg type tags up to `cap`, degrading cleanly to runtime `is T` checks in the generic fallback (`cap 1` compiles 1 polymorphic version).
- **Multi-level inline-fused `super`:** Subclasses created via `Class:extend do ... end` inherit `is` subtype checks and can call `super(self, args...)` (or `self:super(args...)`) across `lazy`, `staged`, `query`, `memo`, and `proc`, fusing the parent and child bodies inline.

### Cross-Object Pull-Based Reactive Graphs (`memo`)
Every `lbbv.object` instance and every SoA arena maintains a flat per-field version vector `_ver` (`grow.i32`) and a `_dirty` flag. Inside any `memo` execution, a shared dynamic dependency stack (`ACTIVE_DEPS`) records every `(obj, fid, ver)` actually touched through:
- direct field reads (`other.field`),
- `query` calls on another object (`other:inner_w ()`),
- nested `memo` calls on another object (propagating transitive dependencies on **both** hits and misses), and
- SoA arena reads (`arena:col "w"`, `arena:cols("w", "h")`, `arena:icols("x", "y")`, `arena:get(row, "w")`, `arena:eval "area"`, `arena:eval_into(out, "area")`).

On subsequent `memo` calls, `deps_valid` validates each recorded `(obj, fid, ver)`—automatically calling `obj:flush` if an upstream producer has queued lazy mutations! Dependency recording uses per-frame monotonic epoch stamps (`_seen[fid] == frame.id`) over SoA `(objs, fids, vers)` frames for **$O(1)$ deduplication per dependency**. Because the graph is purely **pull-based**:
- **Zero back-pointers, zero subscription leaks:** dropping a downstream observer requires no unsubscribe.
- **Dynamic re-parenting just works:** changing `child.parent = other_parent` invalidates the cached result on the next read and automatically tracks `other_parent` instead of the old parent.
- **Unrelated mutations stay cache hits:** mutating `theme.scale` never invalidates a child `memo` that only read `theme.font` and `parent.pad`.
- **Parameterized `memo fun f(self, a0, ...)`** tracks dependencies independently per scalar argument key (and bypasses the cache for non-scalar reference arguments).

```mermaid
flowchart LR
    T["Theme (lazy font, scale)"] -->|"@get / query"| B["Box (memo inner_w)"]
    B -->|"transitive memo"| C["Child (memo layout_w)"]
    A["Widget:arena ()<br/>grow.i32 cols"] -->|"arena:col 'w'"| S["Summary (memo total_w)"]
```

### Homogeneous Typed SoA Arenas (`Class:arena ()`)
When you have thousands of instances of the same `lbbv.object` class, call `Class:arena ()` to transpose the exact same class 90° into typed Structure-of-Arrays columns—inferred from `fields` defaults:
- `int` default → `grow.i32` (known `"int"` tag in compiled loops),
- `dbl` default → `grow.f64` (known `"dbl"` tag),
- anything else → `grow.val` (polymorphic).

```quartz
let ui = Widget:arena ()
ui:spawn [ x = 0, y = 0, w = 100, h = 40 ]
ui:spawn [ x = 10, y = 20, w = 80, h = 30 ]

-- Fuses BOTH into ONE tight `for _row < _n do` pass (only touched columns loaded/stored)!
ui:move(5, 10):resize(200, 50):flush

let xs = ui:col "x"                                             -- typed `grow.i32`, records reactive dep!
let tw = for acc = 0, w in ui:col "w" do acc + w end            -- 8-wide AVX2 vectorized fold!
let ta = for acc = 0, w, h in ui:cols("w", "h") do acc + w * h end -- zero-alloc multi-col zip + deps on w, h!
for row in ui do ... end                                        -- zero-alloc `@iter` row index stream
for i, x, y in ui:icols("x", "y") do ... end                    -- indexed multi-column zip
let va = for acc = 0, a in ui:eval "area" do acc + a end        -- direct SoA row eval (no scratch row!)
ui:get(0, "w")                                                  -- 200 (also records reactive dep on "w")
ui:set(0, "w", 250)                                             -- bumps `_ver[w]`, invalidating downstream `memo`s
ui:show                                                         -- inspect the generated single-pass loop!
```

Columns and runtime arguments are hoisted once before the row loop only if touched (zero dead loads for write-only or untouched columns), arithmetic loops over `grow.f64`/`grow.i32` auto-vectorize with QuartzVM's AVX2+FMA vectorizer (`vm/jit/vec.qz`), `proc` methods compile directly to zero-copy SoA loops, `eval` / `eval_into` read only touched columns directly, and `_ver[fid]` is bumped **once** per modified column after the loop—so a downstream reactive `memo` depending on `ui:col "w"` or `ui:cols("w", "h")` stays a **cache hit** after `ui:move(...)`, and invalidates cleanly after `ui:resize(...)`, `ui:set(row, "w", ...)`, or `ui:spawn(...)`.

---

## 9. Minimal Low-Level VM Skeleton

A self-contained starting point for a custom bytecode/register VM on `lbbv.core` + `lbbv.kit`:

```quartz
import lbbv.lbbv

fun my_vm_module () =
  -- 1. Plain-Quartz AOT stencils (`lbbv.stencil` / `lbbv.effect`)
  let op_add = lbbv.stencil fun (a, b) do a + b end
  let op_lt  = lbbv.stencil fun (a, b) do a < b end

  -- 2. Closed IR (`union Op = def ... end`) and lowering (`lower`)
  -- 3. Reference interpreter (`interpret`) over the exact same IR

  -- 4. LBBV compiler with private per-machine state
  fun compile_with(cfg, prog) =
    let code = prog.code

    -- Inside a `fun`, close each policy + machine block with `end` (not `endall`)
    let mach = lbbv.cap (cfg.cap):
      machine 4:
        let cur_pc = pc
        fun jump_edge t = if t <= cur_pc then loop t else jump t end
        code[cur_pc] def
          -- ... one concise handler per Op variant (`set`, `branch`, `dispatch`, `halt`) ...
        end
      end
    end

    let entry = (mach.entry) 0
    [ run = entry, stats = mach.stats, show = mach.show ]
  end

  -- 5. Stacked policy vocabulary (`my_vm.cap 4: compile prog endall`)
  fun policy_vocab cfg =
    def
      cap     = fun (n: int) body do body (policy_vocab [ ..cfg, cap = n ]) end
      compile = fun prog do compile_with(cfg, prog) end
    end
  end

  policy_vocab [ cap = 128 ]
end

let my_vm = my_vm_module ()
```

---

## 10. Verification & Residue Checklist

1. **Differential oracle:** Assert `interpret` matches `compile` on every test input (happy paths, failures, edge cases, deep nesting).
2. **Exercise boundary policies:** Run the same test suite under:
   - default (`cap = 128`),
   - **`cap 1`** — forces every generic `generic_ctx ()` fallback path to execute and verifies the Sound Degradation Rule (§4).
3. **Run all VM tiers and GC stress:**
   ```bash
   ./tests/run.sh tests/tNNN_my_vm.qz
   ./quartz --gc-stress tests/tNNN_my_vm.qz
   ```
4. **Inspect the compiled arena (`m.show ()` and `m.stats`):**
   - Are inner loops showing up in `stats.self_loops`? If not, check for a missing `with_cfg` / `loop t` on a back-edge or an uncanonicalized fact changing across iterations.
   - Are versions exploding on one `pc`? Look at `m.order` for repeated `pc|...` keys — a high-cardinality value leaked into `const`, or a dead register fact wasn't cleared on a shared edge.
   - Are bounds checks or loads repeating across branches? Promote the loaded value into a lookahead register with a proven `tag` and propagate it via `guard`.
