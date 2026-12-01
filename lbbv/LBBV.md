# Writing Scalable, Self-Specializing Software with `lbbv/`

**A practical guide to the LBBV programming paradigm—and to building self-specializing VMs, DSLs, reactive object graphs, and typed SoA arenas with the [`lbbv/`](lbbv.qz) package, beside [DESIGN.md](../DESIGN.md) and [SPEC.md](../SPEC.md).**

### Package Layout

| Module | Role |
|---|---|
| [`lbbv/core.qz`](core.qz) | Core Lazy Basic Block Versioning engine (`machine`, `cap`, `fuse`, `nofuse`, deduped `host`) |
| [`lbbv/kit.qz`](kit.qz) | Shared VM primitives (`spec` type ladders, `dispatch` tail-call tables, `uid`, `call`, `scalar_key`) |
| [`lbbv/peg.qz`](peg.qz) | `qpeg` — LPeg-style PEG Parsing VM compiled via LBBV (`lbbv.peg`) |
| [`lbbv/tree.qz`](tree.qz) | Generic structured-AST runner, walker & recorder (`Flow`, `Cond`, `cond`, `expr`, `record`, `walk`, callable `compile`) |
| [`lbbv/activity.qz`](activity.qz) | LBBV-backed Quartz activities (`lbbv.activity Name nreg = def ... end`, `:extend`, `:cap`, `@call`) |
| [`lbbv/object.qz`](object.qz) | Lazy stateful, cross-object reactive & self-specializing `meta` objects + typed SoA arenas (`lazy`, `staged`, `query`, `memo`, `proc`, `:uses`, `cold`, `super`, `is`, `Class:arena ()`, `batch`, `plan_cap`) |
| [`lbbv/lbbv.qz`](lbbv.qz) | Unified facade & root policy spine (`lbbv.cap` / `fuse` / `nofuse` flow into all 5 builders; re-exported by [`lib/lbbv.qz`](../lib/lbbv.qz)) |

---

## The LBBV Software Philosophy

Conventional software forces a painful split: either write clean, layered, dynamic abstractions and accept interpretation/dispatch overhead, or hand-specialize fused fast paths and duplicate your domain logic across dozens of brittle cases.

`lbbv/` treats **Lazy Basic Block Versioning** not just as a compiler trick, but as a **general way to structure software that scales**—from tiny parsers and embedded DSLs up to reactive object graphs and million-row data arenas:

1. **Write Semantics Once, Synthesize Fast Paths on Demand.**
   Describe *what* an operation means once—as a grammar (`lbbv.peg`), a structured AST (`lbbv.tree`), an activity handler (`lbbv.activity`), or a class method (`lbbv.object`). Never hand-write fused fast paths or monomorphized duplicates; LBBV synthesizes them lazily on the exact shapes actually reached at runtime, and uncalled code compiles to zero bytes.
2. **Domain Invariants Are First-Class Facts.**
   Types (`int`, `dbl`, `str`), constants, proven bounds (`"ch"` proves `pos < len` and caches `s[pos]`), and return targets are propagated through the compiler as a small, **soundly-degrading fact lattice** (`const` / `tag`). Any fact can drop back to `unknown` without changing semantics—turning domain knowledge into eliminated checks, dead-branch pruning, and zero-cost specialization.
3. **Composition Compiles to Flatness.**
   Small reusable pieces—chained `lazy` mutations, multi-level `super` inheritance, composed grammar combinators, or stacked activities—fuse across boundaries into **one flat straight-line block or tight `for` loop**. Abstraction depth at authoring time costs nothing at execution time.
4. **Bounded Laziness Everywhere.**
   Unbounded laziness leaks memory and blows compile budgets. Every layer in `lbbv/` enforces explicit, composable bounds: `cap` caps versions per PC (degrading soundly to a generic fallback), `fuse` caps inline block length, `batch` auto-flushes deferred mutation queues into repeated unrolled native batches, and `plan_cap` hard-bounds distinct fused plans to `O(methods)`.
5. **Explicit Hot Working Sets Over Cold Data.**
   Separate the 1–8 values touched on the hot path (pinned in `g0..g7` / `:uses [...]`) from cold metadata, tables, and buffers (`host` / `cold "field"`). When scale flips from one object to thousands of identical objects, the exact same class definition transposes 90° into typed `grow.i32`/`grow.f64`/`grow.val` SoA columns (`Class:arena ()`) with zero rewrite of domain logic.
6. **Glass-Box Specialization (`show ()` and `stats`).**
   No black-box JIT magic. Every builder exposes the exact generated Quartz source (`show ()`) and counters (`stats`) so you can inspect fused plans, verify loop self-tail-calls, audit cache hits, and catch specialization leaks immediately.

Because Quartz's host LBBV + copy-and-patch x86-64 JIT compiles the generated closures directly to machine code with `g0..g7` pinned in `r0..r7`, building a ~50–2,500x engine reduces to three design choices:

1. **Hot state in parameters (`g0..g7`), cold state in `host`.**
2. **A well-chosen `pc` space and a small, soundly-degrading fact lattice (`const` / `tag`).**
3. **Clean per-instruction handlers** that distinguish guards, control splits, loop back-edges, and indirect jumps.

---

## 1. The Architecture

Every LBBV VM in this repository follows the same three-stage pipeline ([DESIGN.md §10](DESIGN.md#10-describe-then-run--and-extend-handler-tables-by-spread)):

```mermaid
flowchart LR
    D["1. Describe<br/>Pure AST / Grammar / Program"] --> L["2. Lower & Link<br/>Static peepholes, CFG / continuations"]
    L --> I["3a. Reference Interpreter<br/>Oracle & baseline"]
    L --> J["3b. lbbv.machine (1..8 regs)<br/>Handlers + Facts + Private host state"]
    J --> Q["@loadstring -> Quartz Host JIT<br/>g0..g7 in r0..r7, TAILCALL loops"]
```

1. **Describe** the guest program as plain, inspectable data (`union` AST, grammar, or decoded binary).
2. **Lower / Link** purely static structure once up front before LBBV ever runs (§6).
3. **Run** with **two engines over the exact same lowered representation**: a small reference interpreter (your oracle and baseline) and an `lbbv.machine` compiler wrapped in stacked policies (`cap`, `fuse`, `nofuse`).

### Reference VMs in This Repository

| VM | `pc` Space | Hot Registers (`g0..g7`) | Key LBBV Facts | Cold `host` State |
|---|---|---|---|---|
| [examples/lbbv.qz](../examples/lbbv.qz) | Bytecode offset | 4 guest regs (`n, cnt, d, t`) | `const` folding | — |
| [examples/mini_lang.qz](../examples/mini_lang.qz) | Linked AST node ID (`lbbv.tree`) | Up to 8 bound vars | `lbbv.kit.spec.refine` (`int -> dbl -> str -> dyn`) | Parsed via `lbbv.peg` |
| [lib/forth_jit.qz](../lib/forth_jit.qz) | Product `(ip << 8) \| (dc << 4) \| rc` | `g0..g5` DS cache, `g6..g7` RS cache | `const` + dead-slot zeroing; zero-code `move`/`swap` | Spill stacks `ds`/`rs`, linear `mem` |
| [lib/wasm.qz](../lib/wasm.qz) | Decoded op index | Up to 8 Wasm locals | Static Wasm types + `const` | Globals, callee table |
| [lib/nes.qz](../lib/nes.qz) | 6502 PC | CPU regs (`A, X, Y, SP, P, cyc`) | `const` flags / immediate operands | Bus, RAM, cartridge PRG |
| [lbbv/peg.qz](peg.qz) | PEG op index + synthetic `FAIL_PC = -1` | `s, len, pos, sp, cp, ch, fail_pc, ret_pc` | Lookahead cache `ch` (`nil -> "ch" -> const`), phantom `fail_pc`/`ret_pc` | Backtrack/call & capture `grow`s, `lbbv.kit.dispatch` |

---

## 2. Partitioning State: Hot Registers (`g0..g7`) vs. `host`

`lbbv.machine nreg` takes `1 <= nreg <= 8`. Every version compiles to:

```quartz
fun blk(g0, g1, ..., gN) = ... end
```

Values passed in `g0..gN` stay in registers across `blk(...)` self-loops and inter-block tail calls with zero heap or array traffic. Treat those 8 slots like precious hardware registers.

### The Four Hot-Register Archetypes

1. **Live machine state:** Cursors, counters, and guest registers mutated on every step (`s, len, pos, sp, cp` in `qpeg`; `A, X, Y, SP, P, cyc` in `nes`; locals in `mini_lang`/`wasm`). Cache invariant lengths like `s.len` in a register at entry rather than reloading `.len` on every check.
2. **Virtual stack cache:** Keep the top `k` stack slots in `g0..g{k-1}` and encode the live cache depth in `pc` (`forth_jit`). Stack shuffles (`DUP`, `SWAP`, `OVER`, `ROT`, `>R`, `R>`) become compile-time `move`/`swap` calls that emit **zero code**, and spill/refill only occurs when depth crosses `0` or `k`.
3. **Lookahead / proven cache:** Hold a recently loaded value in a register whose `tag` also proves a precondition. In `qpeg`, `tag(R_CH) == "ch"` proves **both** `pos < len` and `R_CH == s[pos]`, so a 6-way `TestChar` dispatch chain checks bounds and loads `s[pos]` **once** instead of six times.
4. **Phantom fact slots:** Registers that carry compile-time-only `const` metadata (`R_FAIL`, `R_RET` in `qpeg`) and simply pass `0` when unknown. When `known`, they turn indirect jumps (`Fail`, `Ret`) into static `jump`s; when cleared or past `cap`, the handler never reads the register and falls back to memory.

### Cold State via `host`

Everything that is large, mutable-in-place, or accessed only on slow paths belongs in private per-machine closures/buffers referenced with `host v`:

- **Typed `grow` buffers** (`grow.i32`, `grow.u8`, `grow.f64`, `grow.val`) for spill stacks, backtracking logs, capture logs, lookup bitmaps, and guest RAM. Auto-grow via a cold `if sp >= H_st.len then H_grow () end` guard.
- **Per-machine private state, never module globals** ([DESIGN.md §5.6](DESIGN.md#56-builders-activities-that-return-data)): allocate scratch buffers inside `compile_with(...)` so multiple compiled machines never interfere.
- **Side-channel result boxes:** When `halt expr` returns a scalar (e.g. `end_pos`), stash secondary outputs (like final capture count `res.cp`) in a 1-field `host` table right before `halt`.
- **Beware `let ..w` with captured `var`s:** Inside `translate_step w` after `let ..w`, mutate per-compiler counters via a 1-field table (`let uid = [ n = 0 ]`) rather than an outer `var`.

---

## 3. Designing `pc`

`lib/lbbv.qz` keys versions by `str pc` plus register facts. Choosing the right `pc` space eliminates entire classes of runtime branches and prevents wasting `cap`.

| `pc` Pattern | When to Use | Why It Works |
|---|---|---|
| **Flat bytecode index** (`0..code.len-1`) | Register VMs, PEG VMs, decoded binaries | Simple `advance ()` (`pc + 1`), natural `target <= cur_pc` back-edge test |
| **AST node ID** | Tree-walking languages (`lbbv.tree`) | Pre-link each statement to its continuation `after[id]` and `is_back[id]`; zero bytecode lowering |
| **Product `pc`** (`(ip << 8) \| (dc << 4) \| rc`) | Stack machines (`forth_jit`), multi-mode lexers | Small finite structural invariants (stack depth, lexer mode) live in `pc` instead of consuming `cap` versions per `ip` |
| **Synthetic cold `pc`** (`FAIL_PC = -1`) | Shared error/backtrack/deopt paths (`qpeg`) | Never compiled unless actually hit at runtime; keeps hot blocks small and straight-line; still specializes on incoming facts (`R_FAIL`) when reached |

---

## 4. Designing the Fact Lattice (`const` & `tag`)

Every register `r` in a version context carries either:
- a known constant: `const(r, v)` (keyed as `|r=v`, also infers its primitive tag),
- a known tag: `set_tag(r, t)` (keyed as `|r:t`), or
- nothing (`clear r`, omitted from the version key).

### The Sound Degradation Rule

When `per_pc[str pc]` reaches `cap`, `lib/lbbv.qz` routes new arrivals to the **generic context `ctx ()`** (all `known = false`, all `tag = nil`). Therefore:

> **Every fact you define must be a sound refinement of `unknown`.** Dropping any `const` or `tag` back to `nil` must always produce slower, more general code with **identical semantics**.

Never store a mandatory invariant (like stack depth or whether a register is live) in `const`/`tag` if dropping it to `nil` would miscompile—encode mandatory structural invariants in `pc` instead (§3).

### Choosing Between `const` and `tag`

- **Use `const(r, v)`** for low-cardinality exact values:
  - Constant folding of immediates and pure expressions (`known a and known b`).
  - Matched single bytes (`TestChar c` sets `const(R_CH, c)` on fall-through so the following `Char c` folds to `pos + 1`).
  - Static jump targets in phantom registers (`R_RET`, `R_FAIL`).
  - **Anti-pattern:** Putting high-cardinality values (raw arbitrary bytes `0..255`, loop induction variables `i = 0, 1, 2, ...`) into `const` at a shared merge point blows `cap` on the first few iterations and leaves dead specialized versions behind.
- **Use `set_tag(r, t)`** for small finite lattices:
  - **Speculative type ladder** (`lbbv.kit.spec.refine`):
    ```
    nil --(guard int)--> int
     \--(miss)---------> non_int --(guard dbl)--> dbl
                           \--(miss)------------> non_num --(guard str)--> str
                                                    \--(miss)------------> dyn
    ```
    Notice `capped ()`: once `pc` hits `cap`, jump straight to `"dyn"` instead of emitting a doomed guard.
  - **Proven-property tags** (`qpeg`): `"ch"` means `pos < len` is proven and `r` holds `s[pos]`.
  - **Character / token classes** (lexers/parsers): `"alpha"`, `"digit"`, `"ws"`, `"punct"` (5–10 tags instead of 256 byte constants).

### Dead-Slot Canonicalization

Before jumping to a loop header or shared cold stub, clear or normalize facts that are dead on the target path:

- In `forth_jit`, dead stack cache slots above `dc` are canonicalized to `const(r, 0)` so loop back-edges always match the loop header's key.
- In `qpeg`, conditional failure guards clear `R_CH` (about to be invalidated by restoring `pos`) and clear `R_RET` when `R_FAIL` is unknown—so all dynamic failures share **one** generic `FAIL_PC` version instead of creating spurious `FAIL_PC|5:ch|7=...` clones.

---

## 5. Writing Handlers: Control Flow, Loops & Indirect Jumps

### `guard` vs. `branch` / `branch_as`

Look closely at how `lib/lbbv.qz` treats the two:

- **`guard(test, cold_pc) refine`** does **not** set `flow.branched`. Calling `advance ()` afterward stays in the **same** basic block without spending `fuse` budget. Use `guard` for type checks, bounds checks, and cold failure edges (`FAIL_PC`).
- **`branch(test, target)` / `branch_as(test, target) refine`** marks a block boundary (`flow.branched = true`). Use `branch_as` for real control-flow splits where the taken arm refines context facts:

```quartz
-- Example from lib/qpeg.qz: TestChar propagates proven-loaded `ch` across alternatives
branch_as(operand R_POS .. " >= " .. operand R_LEN, t) (fun tx do tx.clear R_CH end)
compute_as(R_CH, "ch", operand R_S .. "[" .. operand R_POS .. "]")
branch_as(operand R_CH .. " != " .. str c, t) (fun tx do tx.set_tag(R_CH, "ch") end)
const(R_CH, c)
advance ()
```

### Loops: `exit` on Back-Edges & Inline `for` Kernels

- **Always use `exit target` on backward edges** (`target <= cur_pc` or `is_back[id]`):
  ```quartz
  fun jump_edge(target: int) =
    if target <= cur_pc then exit target else jump target end
  end
  ```
  `jump` fuses uncompiled targets inline, which would unroll a loop body into its pre-header. `exit` forces a version boundary at the loop header so the header compiles as its own closure and its back-edge resolves to `k == self_key` → a pure `blk(...)` self-tail-call.
- **Inline tight non-branching kernels:** When a guest instruction is itself a tight inner scan (like `Span` in `qpeg` scanning whitespace, digits, or unescaped string bytes), emit a Quartz `for` loop directly inside the block rather than bouncing through LBBV exits per byte:
  ```quartz
  -- Stateful Quartz `for` loads s[p] once per iteration and returns the stopping offset
  compute(R_POS,
    "for p = " .. operand R_POS .. ":\n" ..
    "    if p < " .. operand R_LEN .. " then\n" ..
    "      let c = " .. operand R_S .. "[p]\n" ..
    "      if (c >= 48 and c <= 57) then p + 1 end\n" ..
    "    end\n" ..
    "  end")
  ```

### Indirect Jumps, Calls & Returns (`Ret`, `Fail`, `br_table`)

`lib/lbbv.qz`'s `jump` / `exit` require a compile-time `pc`. For dynamic targets (deep `Ret`, dynamic `Fail` unwind, `call_indirect`, `br_table`), combine a **phantom-register fast path** with a **lazy tail-call dispatch table**:

```quartz
let disp = grow.val (code.len)
let mach_ref = [ m = nil, empty = nil ]

fun indirect(tpc: int, g0, g1, g2, g3, g4, g5, g6, g7) =
  var fn = disp[tpc]
  if fn == nil then
    fn = (mach_ref.m.version)(tpc, mach_ref.empty)
    disp[tpc] = fn
  end
  fn(g0, g1, g2, g3, g4, g5, g6, g7)
end
```

In the handler:
1. **Fast path:** If the phantom slot (`R_RET` / `R_FAIL`) is `known`, clear it and emit a static `jump (value r)` (zero memory read, zero indirect call, even fusable).
2. **Slow path:** Emit the lookup in tail position via `halt`:
   ```quartz
   let fn = H_disp[tpc]
   if fn != nil then fn(g0, g1, ...) else H_ind(tpc, g0, g1, ...) end
   ```
   Because `lib/lbbv.qz` chains all `if ... else` arms down to `halt`, both arms compile to strict `TAILCALL`s—giving unlimited recursion depth with zero VM stack growth.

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

let cond = lbbv.cond
let Cond = lbbv.tree.Cond

-- Define handlers once: each returns a `do ... end` block over LBBV's translator vocab.
-- Compose or extend handler tables freely with `..` spread or `Machine:extend extra`.
lbbv.activity Machine 3 = def
  fun set(r, k) = do const(r, k) end
  fun add(d, a, b) = do
    if known a and known b then const(d, value a + value b)
    else compute(d, operand a .. " + " .. operand b) end
  end
  fun lt(a, b) = cond do
    if known a and known b then Cond.Const (value a < value b)
    else Cond.Expr (operand a .. " < " .. operand b) end
  end
end

-- Now `Machine:` IS a Quartz activity whose body compiles straight to a self-tail-call JIT!
let sum_to = Machine:
  set(0, 0)
  while_ (lt(0, 1)):
    add(0, 0, 2)
  end
  ret 0
end

sum_to(0, 100000, 1)      -- callable directly via `@call`; also `.stats`, `.show ()`, `.run`
```

Built-in control-flow verbs in the opened block: `when_`, `if_`, `while_`, `loop_`, `for_range(idx, limit)`, `break_`, `continue_`, `ret`, `ret_expr`, plus policies right on the activity (`Machine:cap 8`, `Machine:fuse 4`, `Machine:nofuse`, `Machine:extend extra`). `lbbv.peg` compiled patterns also expose zero-alloc `@iter` match streams (`for tok in pat:scan text:` / `pat:scan_from(text, pos)`).

---

## 8. Self-Specializing Objects, Reactive Graphs & SoA Arenas (`lbbv.object`)

`lbbv.object` applies the exact same LBBV machinery to stateful domain models—giving you Quartz `meta` classes (`is` subtypes, multi-level inline-fused `super`) that scale seamlessly from one wide object, to reactive multi-object graphs, to homogeneous typed Structure-of-Arrays (SoA) arenas—all from **one** class definition:

```quartz
import lbbv.lbbv

lbbv.object Widget = do
  def
    fields = [ x = 0, y = 0, w = 100, h = 40, r = 0, g = 0, b = 0, a = 255, z = 0, tag = "" ]

    -- Shape-keyed lazy mutations (`:uses [...]` selects the <= 8 hot fields)
    move = (lazy 2 do
      compute(x, operand x .. " + " .. operand arg0)
      compute(y, operand y .. " + " .. operand arg1)
    end):uses ["x", "y"]

    resize = (lazy 2 do
      compute(w, operand arg0)
      compute(h, operand arg1)
    end):uses ["w", "h"]

    -- Opt-in compile-time staged constant mutation (scalar args only)
    fun set_layer(k) = (staged do const(z, k) end):uses ["z"]

    -- Fine-grained reactive memo query
    area = (memo 0 do operand w .. " * " .. operand h end):uses ["w", "h"]
  end
end
```

### Bounded Lazy Fusion & Wide Hot Slicing
- **Shape-keyed `lazy n_args` (default):** Keyed on `(field_tags, op_name, arg_type_tags)`, never on raw values—so `w:move(1, 2)` and `w:move(50, -3)` reuse the exact same fused native closure via a flat `q_args` buffer.
- **Opt-in `staged`:** Folds compile-time scalar constants (`nil`/`bool`/`int`/`dbl`/`str`, enforced via `lbbv.kit.scalar_key`) directly into the fused plan; rejects reference arguments with a clear error.
- **Bounded laziness (`batch` default 32, `plan_cap` default 64):** Auto-flushes once `_q.len >= batch` (turning loops of mutations into repeated hits of one N-way unrolled batch), and degrades to cached 1-op plans past `plan_cap`.
- **Wide objects (`> 8` fields):** `:uses [...]` pins up to 8 hot fields in `g0..g7`; rare fields are accessed via `cold "field"`. Uncalled `query`/`memo`/`proc` methods compile lazily on first call.

### Cross-Object Pull-Based Reactive Graphs (`memo`)
Every `lbbv.object` instance and every SoA arena maintains a flat per-field version vector `_ver` (`grow.i32`) and a `_dirty` flag. Inside any `memo` execution, a shared dynamic dependency stack (`ACTIVE_DEPS`) records every `(obj, fid, ver)` actually touched through:
- direct field reads (`other.field`),
- `query` calls on another object (`other:inner_w ()`),
- nested `memo` calls on another object (propagating transitive dependencies on **both** hits and misses), and
- SoA arena reads (`arena:col "w"`, `arena:cols("w", "h")`, `arena:icols("x", "y")`, `arena:get(row, "w")`).

On subsequent `memo` calls, `deps_valid` validates each recorded `(obj, fid, ver)`—automatically calling `obj:flush` if an upstream producer has queued lazy mutations! Dependency recording uses per-frame monotonic epoch stamps (`_seen[fid] == frame.id`) over SoA `(objs, fids, vers)` frames for **$O(1)$ deduplication per dependency**. Because the graph is purely **pull-based**:
- **Zero back-pointers, zero subscription leaks:** dropping a downstream observer requires no unsubscribe.
- **Dynamic re-parenting just works:** changing `child.parent = other_parent` invalidates the cached result on the next read and automatically tracks `other_parent` instead of the old parent.
- **Unrelated mutations stay cache hits:** mutating `theme.scale` never invalidates a child `memo` that only read `theme.font` and `parent.pad`.
- **Parameterized `memo n_args`** tracks dependencies independently per scalar argument key (and bypasses the cache for non-scalar reference arguments).

```mermaid
flowchart LR
    T["Theme (lazy font, scale)"] -->|"@get / query"| B["Box (memo inner_w)"]
    B -->|"transitive memo"| C["Child (memo layout_w)"]
    A["Widget:arena ()<br/>grow.i32 cols"] -->|"arena:col 'w'"| S["Summary (memo total_w)"]
```

### Homogeneous Typed SoA Arenas (`Class:arena ()`)
When you have thousands of instances of the same `lbbv.object` class, call `Class:arena ()` to transpose the exact same class 90° into typed Structure-of-Arrays columns—inferred from `fields` defaults:
- `int` default → `grow.i32` (VM-guaranteed `"int"` tag in compiled loops),
- `dbl` default → `grow.f64` (VM-guaranteed `"dbl"` tag),
- anything else → `grow.val` (polymorphic).

```quartz
let ui = Widget:arena ()
ui:spawn [ x = 0, y = 0, w = 100, h = 40 ]
ui:spawn [ x = 10, y = 20, w = 80, h = 30 ]

-- Queues 2 ops, then fuses BOTH into ONE native `for ai < an:` pass (dead loads skipped, args hoisted)!
ui:move(5, 10):resize(200, 50):flush

let xs = ui:col "x"                                             -- typed `grow.i32`, records reactive dep!
let tw = for acc = 0, w in ui:col "w" do acc + w end            -- 8-wide AVX2 vectorized fold!
let ta = for acc = 0, w, h in ui:cols("w", "h") do acc + w * h end -- zero-alloc multi-col zip + deps on w, h!
for row in ui do ... end                                        -- zero-alloc `@iter` row index stream
for i, x, y in ui:icols("x", "y") do ... end                    -- indexed multi-column zip
let va = for acc = 0, a in ui:eval "area" do acc + a end        -- lazy zero-buffer `@iter` over `query`/`memo`
ui:get(0, "w")                                                  -- 200 (also records reactive dep on "w")
ui:set(0, "w", 250)                                             -- bumps `_ver[w]`, invalidating downstream `memo`s
ui:show                                                         -- inspect the generated single-pass loop!
```

Columns are loaded lazily on first read inside the loop (zero dead loads for write-only or untouched columns), only modified columns are written back, arithmetic loops over `grow.f64`/`grow.i32` auto-vectorize with QuartzVM's AVX2+FMA vectorizer (`vm/jit/vec.qz`), and `_ver[fid]` is bumped **once** per modified column after the loop—so a downstream reactive `memo` depending on `ui:col "w"` or `ui:cols("w", "h")` stays a **cache hit** after `ui:move(...)`, and invalidates cleanly after `ui:resize(...)`, `ui:set(row, "w", ...)`, or `ui:spawn(...)`.

---

## 9. Minimal Low-Level VM Skeleton

A self-contained starting point for a custom bytecode/register VM on `lbbv.core` + `lbbv.kit`:

```quartz
import lbbv.lbbv

fun my_vm_module () =
  -- 1. Closed IR (`union Op = def ... end`) and lowering (`lower`)
  -- 2. Reference interpreter (`interpret`) over the exact same IR

  -- 3. LBBV compiler with private per-machine state
  fun compile_with(cfg, prog) =
    let code = prog.code
    let disp = lbbv.kit.dispatch(code.len, 4)

    fun step w =
      let ..w
      let cur_pc = pc
      fun jump_edge t = if t <= cur_pc then exit t else jump t end
      code[cur_pc] def
        -- ... one concise handler per Op variant ...
      end
    end

    -- Inside a `fun`, call the opened `fuse` (not `lbbv.fuse`) and close with `end` (not `endall`)
    let mach = lbbv.cap (cfg.cap):
      fuse (cfg.fuse):
        machine 4 step
      end
    end
    disp:bind mach

    let entry = (mach.entry) 0
    [ run = entry, stats = mach.stats, show = mach.show ]
  end

  -- 4. Stacked policy vocabulary (`my_vm.cap 4: fuse 8: compile prog endall`)
  fun policy_vocab cfg =
    def
      cap     = fun (n: int) body do body (policy_vocab [ ..cfg, cap = n ]) end
      fuse    = fun (n: int) body do body (policy_vocab [ ..cfg, fuse = n ]) end
      nofuse  = fun body do body (policy_vocab [ ..cfg, fuse = 0 ]) end
      compile = fun prog do compile_with(cfg, prog) end
    end
  end

  policy_vocab [ cap = 6, fuse = 16 ]
end

let my_vm = my_vm_module ()
```

---

## 10. Verification & Residue Checklist

1. **Differential oracle:** Assert `interpret` matches `compile` on every test input (happy paths, failures, edge cases, deep nesting).
2. **Exercise boundary policies:** Run the same test suite under **three** policy configurations:
   - default (`cap = 6, fuse = 16`),
   - **`cap 1`** — forces every generic `ctx ()` fallback path to execute and verifies the Sound Degradation Rule (§4),
   - **`nofuse`** — forces every block exit through patching cells and verifies argument passing across every boundary.
3. **Run all VM tiers and GC stress:**
   ```bash
   ./tests/run.sh tests/tNNN_my_vm.qz
   ./quartz --gc-stress tests/tNNN_my_vm.qz
   ```
4. **Read the generated Quartz (`m.show ()` and `m.stats`):**
   - Are inner loops showing up in `stats.self_loops` (or inline `for` loops)? If not, check for a missing `exit` on a back-edge or an uncanonicalized fact changing across iterations.
   - Are versions exploding on one `pc`? Look at `m.order` for repeated `pc|...` keys — a high-cardinality value leaked into `const`, or a dead register fact wasn't cleared on a shared edge.
   - Are bounds checks or loads repeating across fused branches? Promote the loaded value into a lookahead register with a proven `tag` and propagate it via `branch_as`.
