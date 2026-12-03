# The Complete `lbbv/` Course, Feature Atlas & Use Guide

**Everything in [`lbbv/lbbv.qz`](lbbv.qz) ([`lib/lbbv.qz`](../lib/lbbv.qz)) taught progressively from first principles — an 8-lesson hands-on course with real `show ()` walkthroughs, an exhaustive API & feature atlas across all 8 submodules, a layer-selection cookbook, and the Staging Golden Rules.**

> **Companion Map**
> - **This guide ([`lbbv/GUIDE.md`](GUIDE.md))**: Progressive 8-lesson course, full API/feature atlas for `cfg`, `core`, `kit`, `ir`, `peg`, `tree`, `activity`, and `object`, cookbook recipes, and debugging/staging golden rules.
> - **Runnable 8-Chapter Tour ([`examples/lbbv.qz`](../examples/lbbv.qz))**: Self-verifying program exercising every single chapter below (`./quartz examples/lbbv.qz`, or `./quartz examples/lbbv.qz show` to dump generated Quartz versions and SoA plans).
> - **Architecture Handbook ([`lbbv/LBBV.md`](LBBV.md))**: VM design philosophy, CFG/dominators/native-loops/peeking architecture, hot/cold state tradeoffs, `pc` encodings, and host JIT mapping.
> - **Production Reference Engines**: [`examples/mini_lang.qz`](../examples/mini_lang.qz) (single-pass `qpeg` lex -> `lbbv.ir` polymorphic JIT), [`examples/mini_tree.qz`](../examples/mini_tree.qz) (zero-AST `qpeg` + region-planned JIT), [`examples/qpeg.qz`](../examples/qpeg.qz) (JSON/calc/log PEGs), [`examples/lazy_object.qz`](../examples/lazy_object.qz) (reactive OOP & SoA arenas), [`lib/forth_jit.qz`](../lib/forth_jit.qz), [`lib/wasm.qz`](../lib/wasm.qz), [`lib/nes.qz`](../lib/nes.qz), [`tests/t114_lbbv_lib.qz`](../tests/t114_lbbv_lib.qz), [`tests/t121_lbbv_pkg.qz`](../tests/t121_lbbv_pkg.qz), [`tests/t122_lbbv_object.qz`](../tests/t122_lbbv_object.qz), [`tests/t126_lbbv_true.qz`](../tests/t126_lbbv_true.qz), [`tests/t127_lbbv_ir.qz`](../tests/t127_lbbv_ir.qz), [`tests/t129_lbbv_bc.qz`](../tests/t129_lbbv_bc.qz).

---

## Table of Contents

- [Architecture at a Glance](#architecture-at-a-glance)
- [Part I — Progressive Hands-On Course (Lessons 1–8)](#part-i--progressive-hands-on-course-lessons-18)
  - [Lesson 1 — The Mental Model (Plain-Quartz Stencils + Lazy Versioning)](#lesson-1--the-mental-model-plain-quartz-stencils--lazy-versioning)
  - [Lesson 2 — Your First `lbbv.machine n:` (`stencil`, `reg`, `set`, `advance_to`, `m.version`, `show`)](#lesson-2--your-first-lbbvmachine-n)
  - [Lesson 3 — Facts, Lattices & Sound Degradation (`const`, `tag`, `guard`, `cap`)](#lesson-3--facts-lattices--sound-degradation)
  - [Lesson 4 — Scaling State Beyond 8 Registers (Captured Cold State, Stack Caches, Wide Locals `1..230`, `dispatch`, Stencil Loops)](#lesson-4--scaling-state-beyond-8-registers)
  - [Lesson 5 — `lbbv.kit`, Runtime Peeking (`want_tag`/`want_guard`), Subroutine Inlining & Zero-AST Frontends](#lesson-5--lbbvkit-runtime-peeking-want_tagwant_guard-subroutine-inlining--zero-ast-frontends)
  - [Lesson 6 — Pull-Based Parsing & Scanning (`lbbv.peg`)](#lesson-6--pull-based-parsing--scanning-lbbvpeg)
  - [Lesson 7 — Structured ASTs (`lbbv.tree`) & Custom JIT Activities (`lbbv.activity`)](#lesson-7--structured-asts-lbbvtree--custom-jit-activities-lbbvactivity)
  - [Lesson 8 — Staged OOP, Reactive `memo` Graphs & Typed SoA Arenas (`lbbv.object`)](#lesson-8--staged-oop-reactive-memo-graphs--typed-soa-arenas-lbbvobject)
- [Part II — Complete Feature & API Atlas](#part-ii--complete-feature--api-atlas)
  - [0. Static CFG, Dominators, Natural Loops & Liveness (`lbbv.cfg` / `lbbv/cfg.qz`)](#0-static-cfg-dominators-natural-loops--liveness-lbbvcfg--lbbvcfgqz)
  - [0b. Basic-Block IR & Loop-Weighted Regalloc (`lbbv.ir` / `lbbv/ir.qz`)](#0b-basic-block-ir--loop-weighted-regalloc-lbbvir--lbbvirqz)
  - [1. Unified Root Facade (`lbbv` / `lbbv/lbbv.qz`)](#1-unified-root-facade-lbbv--lbbvlbbvqz)
  - [2. Core LBBV Engine (`lbbv.core` / `lbbv/core.qz`)](#2-core-lbbv-engine-lbbvcore--lbbvcoreqz)
  - [3. Shared VM Building Blocks (`lbbv.kit` / `lbbv/kit.qz`)](#3-shared-vm-building-blocks-lbbvkit--lbbvkitqz)
  - [4. LPeg-Style PEG Engine (`lbbv.peg` / `lbbv/peg.qz`)](#4-lpeg-style-peg-engine-lbbvpeg--lbbvpegqz)
  - [5. Generic Structured-AST Runner (`lbbv.tree` / `lbbv/tree.qz`)](#5-generic-structured-ast-runner-lbbvtree--lbbvtreeqz)
  - [6. LBBV-Backed Activities (`lbbv.activity` / `lbbv/activity.qz`)](#6-lbbv-backed-activities-lbbvactivity--lbbvactivityqz)
  - [7. Staged Objects, Reactive Graphs & SoA Arenas (`lbbv.object` / `lbbv/object.qz`)](#7-staged-objects-reactive-graphs--soa-arenas-lbbvobject--lbbvobjectqz)
- [Part III — Use Guide & Cookbook ("Which Layer Do I Reach For?")](#part-iii--use-guide--cookbook-which-layer-do-i-reach-for)
- [Part IV — Debugging, Performance Tuning & Golden Rules](#part-iv--debugging-performance-tuning--golden-rules)

---

## Architecture at a Glance

The VM, IR, parser, tree, and activity layers (`core`, `kit`, `ir`, `peg`, `tree`, `activity`) compile **plain-Quartz bytecode stencils** (`lbbv.stencil` / `lbbv.effect`) directly into QuartzVM's appendable `@micro.arena` via `@micro.stamp` + `BC_PATCH` — zero `@loadstring`, zero re-parsing, straight to QuartzVM's copy-and-patch x86-64 + AVX2/FMA JIT. `lbbv.object` builds staged OOP classes, reactive `memo` graphs, and SoA arenas atop [`lib/staged.qz`](../lib/staged.qz):

```mermaid
flowchart TB
    M["@micro.arena + @micro.stamp + BC_PATCH (VM Bytecode Copy-and-Patch)"]
    S["lib/staged.qz — Staged Quartz Expressions (used by lbbv.object)"]
    G["lbbv.cfg (cfg.qz) — Dominators, Natural Loops, Leaders, Backward Liveness"]
    C["lbbv.core (core.qz) — Plain-Quartz Stencils, hdrmap, scrub_ctx, want_tag/want_guard, dispatch PIC, call_sub/ret_sub, Wide Regs (<=230)"]
    K["lbbv.kit (kit.qz) — spec.refine / spec.store, uid, call, scalar_key"]
    I["lbbv.ir (ir.qz) — Basic-Block IR, Jump-Threading, DSE, Loop-Weighted Regalloc & Copy Coalescing"]
    P["lbbv.peg (peg.qz) — Grammar Algebra, Lowering + CFG, Oracle Interpret, Stencil LBBV JIT + scan"]
    T["lbbv.tree (tree.qz) — Flow/Cond Unions, Linker + CFG, walk Oracle & compile JIT"]
    A["lbbv.activity (activity.qz) — Embedded DSL Activities with :extend & :cap"]
    O["lbbv.object (object.qz) — Staged Classes, super/is, Reactive memo Graphs, Typed SoA Arenas"]
    F["lbbv (lbbv.qz / lib/lbbv.qz) — Unified Facade & Policy Spine (cap / with_cfg / inline_depth / self_inline / tail_hops / inline_budget)"]

    M --> C
    G --> C
    C --> K
    S --> O
    G --> I
    C --> I
    K --> I
    G --> P
    G --> T
    C --> P
    C --> T
    K --> P
    K --> T
    K --> O
    T --> A
    F --> G
    F --> C
    F --> K
    F --> I
    F --> P
    F --> T
    F --> A
    F --> O
```

All high-level layers share **one root policy spine**: wrapping code in `lbbv.cap n:` propagates `cap` across `machine`, `ir`, `peg`, `tree`, `activity`, and `object`, while `with_cfg g:` / `inline_depth n:` / `self_inline n:` / `tail_hops n:` / `inline_budget n:` configure `lbbv.machine`. `lbbv.ir`, `lbbv.peg`, and `lbbv.tree` (and thus `lbbv.activity`) run `lbbv.cfg.analyze` automatically.

---

## Part I — Progressive Hands-On Course (Lessons 1–8)

### Lesson 1 — The Mental Model (Plain-Quartz Stencils + Lazy Versioning)

Conventional JITs build custom IRs, custom register allocators, and custom assemblers inside an opaque engine. `lbbv/` achieves native speed through two clean, composable abstractions:

1. **AOT Plain-Quartz Bytecode Stencils (`lbbv.stencil` / `lbbv.effect`):**
   Write your operation semantics once as ordinary Quartz functions (`let op_add = lbbv.stencil fun (a, b) do a + b end`). Quartz compiles each function once AOT into a bytecode `Proto`. Inside a translator:
   - Calling `op_add(2, 3)` with all compile-time constants **folds immediately at Stage 0** to `5` (zero emitted bytecode!).
   - Calling `op_add(reg 0, 1)` with a symbolic `Reg` or `Stamp` returns a lazy `Stamp`; `set`, `branch`, `guard`, `exec`, and `halt` stamp its bytecode directly into `@micro.arena` via `@micro.stamp`, remapping parameters onto the arena's guest registers (`g0..gN`).
2. **Control-flow lazy versioning (`lbbv/core.qz` on `@micro.arena` + `BC_PATCH`):**
   Every compiled `(pc, context)` version lives as a bytecode block inside **one** appendable `@micro.arena` closure:
   ```mermaid
   flowchart LR
       E["Jump to (tpc, tx)"] -->|"k == self_key"| L["BC_JMP self_pc<br/>Native arena loop"]
       E -->|"versions[k] != nil"| D["BC_JMP target_pc<br/>Direct arena jump"]
       E -->|"versions[k] == nil"| S["BC_PATCH sid<br/>One-shot stub: compile -> patch to BC_JMP"]
   ```
   - On first execution of an uncompiled `(pc, context)` edge, `BC_PATCH` invokes `lbbv`'s callback (passing live runtime register values for peeking), compiles the target version into the arena, and **in-place rewrites `BC_PATCH` into a direct `BC_JMP`** — every subsequent execution jumps directly with zero dispatch overhead and zero profiling counters.
   - Sequential (`advance ()`) and non-loop forward (`jump t`) edges stamp straight into the current slice; loop headers and backward edges emit a direct `BC_JMP` back-edge so QuartzVM's host JIT compiles the loop straight to register-pinned x86-64 machine code (`g0..g7` in `r0..r7`).

---

### Lesson 2 — Your First `lbbv.machine n:` (and Static CFG Loops)

Inside `lbbv.machine n: ... end`, your block body runs once per guest instruction being compiled into the active version. All translator verbs (`pc`, `entry_pc`, `at_entry`, `vm`, `reg`, `set`, `set_as`, `set_const`, `exec`, `branch`, `branch_not`, `guard`, `guard_not`, `jump`, `exit`, `loop`, `dispatch`, `advance`, `advance_to`, `halt`) are opened automatically — no string concatenation and no `@loadstring`.

When you also supply static control-flow info via `lbbv.cfg.analyze [...]` + `with_cfg cfg:`:
- **Induction variables generalize cleanly:** write plain `set(r, op_add(reg r, k))` — `hdrmap` keeps loop-invariant constants across back-edges (`scale = 5`) and widens changed induction constants (`k = 1 -> 2 -> ...`) to their proven type tag (`"int"` / `"dbl"`).
- **Natural loop headers (`leader == 2`) commit with `is_hdr = true`** in `@micro.arena` so QuartzVM's host JIT compiles the backward `BC_JMP` directly to a native loop.
- **Dead register facts are scrubbed automatically** along block edges (`scrub_ctx`).

```quartz
import lbbv.lbbv

-- Plain-Quartz AOT stencils (pure ops fold at Stage 0 when all args are constants!)
let op_gt     = lbbv.stencil fun (a, b) do a > b end
let op_muladd = lbbv.stencil fun (d, a, b) do d + a * b end
let op_add    = lbbv.stencil fun (a, b) do a + b end

-- Compute sum_{k=1..n} (k * scale) in 4 registers: g0=n, g1=scale, g2=acc, g3=k
-- Includes an inline 2-slot instruction `InitPair` to demonstrate `advance_to`.
union Op = [
  InitPair = int,            -- consumes inline Imm at pc + 1
  Imm      = int,
  Jgt      = [int, int, int],
  MulAdd   = [int, int, int],
  AddI     = [int, int],
  Jmp      = int,
  Halt     = int
]

let prog = [
  Op.InitPair 2,             -- 0: acc = 0, k = prog[1]
  Op.Imm 1,                  -- 1: immediate word (skipped by advance_to)
  Op.Jgt(3, 0, 7),           -- 2: natural loop header! if k > n goto 7
  Op.MulAdd(2, 3, 1),        -- 3: acc += k * scale
  Op.AddI(3, 1),             -- 4: k += 1
  Op.Jmp 2,                  -- 5: loop back-edge (`2` detected by CFG)
  Op.Imm 0,                  -- 6: padding slot
  Op.Halt 2                  -- 7: return acc
]

let cfg = lbbv.cfg.analyze [
  n_pcs = prog.len, entry = 0, nreg = 4,
  succs  = fun p do ... end,
  reads  = fun p do ... end,
  writes = fun p do ... end
]

let m = lbbv.with_cfg cfg:
  machine 4:
    let cur = pc
    prog[cur] def
      fun InitPair r_acc =
        let k0 = prog[cur + 1] def
          fun Imm v = v; fun InitPair x = 0; fun Jgt(a,b,t) = 0
          fun MulAdd(d,a,b) = 0; fun AddI(r,k) = 0; fun Jmp t = 0; fun Halt r = 0
        end
        set_const(r_acc, 0)
        set_const(r_acc + 1, k0)
        advance_to (cur + 2)
      end
      fun Imm v = advance ()
      fun Jgt(a, b, t) = branch(op_gt(reg a, reg b), t); advance () end
      fun MulAdd(d, a, b) = set(d, op_muladd(reg d, reg a, reg b)); advance () end
      fun AddI(r, k) = set(r, op_add(reg r, k)); advance () end
      fun Jmp t = jump t
      fun Halt r = halt (reg r)
    end
  end
end

let run = m.entry 0
print (run(100, 3, 0, 0))   -- 15150
```

#### Reading `m.show ()`: Inspecting Compiled Arena Versions

Calling `m.show ()` prints the arena counters and every compiled `(pc, context)` version alongside its bytecode PC offset in `@micro.arena`:

```text
lbbv: versions=4 stamps=5 patches=3 linked=1 self_loops=1 peeks=0 scrubbed=1 inlined=0
  pc 7: 0
  pc 18: 2|2=0|3=1
  pc 39: 2|3:int
  pc 62: 7
```

And with a pre-seeded constant context (`scale = 5`) via `m.version(0, ctx_scale5)`, `hdrmap` keeps `g1 = 5` invariant across the back-edge into a dedicated constant-folded loop (`2|1=5|3:int`), while `r3` is scrubbed at exit `7` (`stats.scrubbed`).

#### Sizing `n`: Use the Smallest Comfortable `n`

QuartzVM pins 8 registers (`r0..r7`) in hardware. Always size `machine n` to what the guest actually needs (for example, [`examples/mini_lang.qz`](../examples/mini_lang.qz) uses `lbbv.ir` regalloc to pack hot loop variables into `g0..g7` and minimize `nreg`).

---

### Lesson 3 — Facts, Lattices & Sound Degradation

Each register slot in a context carries one of three states:
- **Constant:** `set_const(r, v)` (keyed `|r=v`, also sets `infer_tag v`),
- **Tag:** `set_tag(r, t)` or `set_as(r, t, v)` (keyed `|r:t`),
- **Unknown:** `clear r` (omitted from the key).

> **The Sound Degradation Rule:** Once a `pc` hits `cap` compiled versions, `lbbv.core` routes arrivals to `generic_ctx ()` (all `known = false`, all `tag = "dyn"`). **Every fact (`const` or `tag`) must be a sound refinement of `unknown`/`"dyn"`** — dropping any fact must yield slower, more general code with **identical behavior**. Mandatory structural invariants (stack cache depth, lexer state) belong in `pc`, never in context facts.

#### `branch`/`branch_not` vs. `guard`/`guard_not` vs. `ret_if`/`ret_if_not`

| Construct | Intended Use | Context Refinement |
|---|---|---|
| `branch(test, target)` / `branch_not(test, target)` | Conditional jump when `test` is truthy / falsy | Unchanged on taken arm |
| `guard(test, target) refine` / `guard_not(test, target) refine` | Type checks, bounds checks, and splits where the taken arm learns or clears facts | `refine tx` updates only the taken arm's context copy (`tx.clear`, `tx.set_tag`, `tx.set_const`) |
| `ret_if(test, expr)` / `ret_if_not(test, expr)` | Direct early return from the arena without jumping to another PC | No continuation needed |

Look at [`examples/lbbv.qz`](../examples/lbbv.qz) Chapter 2a:

```quartz
if pc == 0 then
  guard(op_eq(reg 0, 0), 99) (fun tx do tx.set_const(0, 0) end)
  set_tag(0, "nz")          -- `"nz"` flows directly into pc 1!
  advance ()
else if pc == 1 then
  if tag 0 != "nz" then branch(op_eq(reg 0, 0), 99) end
  set(2, op_div(reg 1, reg 0))  -- zero runtime divisor check emitted on specialized block!
  halt (reg 2)
end end
```

#### Convergence Techniques

1. **With `with_cfg` (`lbbv.cfg.analyze`):** `hdrmap` + `scrub_ctx` automatically generalize changed induction constants on back-edges (`i = 0, 1, 2...` -> `i:int`), keep loop-invariant constants, and scrub dead registers along edges!
2. **Without a CFG (`cfg == nil`):** Use `loop t` on backward jumps so `t` is marked as a dynamic loop header (activating `hdrmap` generalization), and clear scratch slots (`clear r`) before jumping to a shared merge/failure PC.

#### Policies: `cap`, `with_cfg`, `inline_depth`, `self_inline`, `tail_hops`, `inline_budget`

```quartz
-- Top-level / trailing spine (`endall` closes all open policy + machine blocks):
let m = lbbv.cap 4: with_cfg my_cfg: inline_depth 4: machine 4: ... endall

-- Inside a `fun`, ALWAYS close each nested block with `end` (`endall` would close the `fun` too!):
fun make_m(c, g) =
  lbbv.cap c: with_cfg g: machine 4: ... end end end
end
```

---

### Lesson 4 — Scaling State Beyond 8 Registers

#### 1. Cold State & Private Scratch Buffers (Plain Quartz Closures / Stencil Args)

Large buffers (`grow.i32`, `grow.f64`, `grow.val`), tables, side-channel output boxes, and helper functions live in ordinary per-machine Quartz variables and pass straight into `lbbv.stencil` / `lbbv.effect` handlers:

```quartz
let ef_push = lbbv.effect fun (buf, v) do buf:push v end
let log_nz  = grow.i32 0
-- Inside machine:
exec (ef_push(log_nz, 1))
exec (ef_push(log_nz, 2))
```

#### 2. Zero-Code Virtual Stack Caches (`move` / `swap` + Product `pc`)

Stack shuffles inside a fixed register window emit **zero runtime code** when constants/aliases are tracked or emit minimal register moves:

```quartz
if pc == 0 then swap(0, 1); advance ()
else if pc == 1 then set(0, op_sub(reg 0, reg 1)); advance ()
else if pc == 2 then move(1, 0); advance ()
else halt (op_add(reg 0, reg 1)) end end end
```

Pair this with a product `pc` (`(ip << 8) | (dc << 4) | rc`, as in [`lib/forth_jit.qz`](../lib/forth_jit.qz)) so spill/refill boundaries are statically known from `pc`.

#### 3. Wide Flat Registers (`lbbv.machine n:` for `9..230`)

`lbbv.machine n` accepts up to **230 flat registers** in one `@micro.arena`. `g0..g7` stay in hardware registers `r0..r7`, while `g8..g229` live in native QuartzVM frame locals (`fp[8..]`) with zero heap traffic inside loops. Use `m.entry_args 0` (which takes a single `grow` of `1..nreg` initial values) whenever `n > 8`:

```quartz
let op_ge    = lbbv.stencil fun (a, b) do a >= b end
let op_step  = lbbv.stencil fun (acc, i, a3, a4, a5, a6, a7, a8, a9, a11) do
  acc + (a3 + a4 + a5 + a6 + a7 + a8 + a9) * i + a11
end
let op_add   = lbbv.stencil fun (a, b) do a + b end
let op_fin   = lbbv.stencil fun (acc, a10, a11) do acc * a10 + a11 end

let m = lbbv.machine 12:
  if pc == 0 then
    branch(op_ge(reg 1, reg 0), 2)
    set(2, op_step(reg 2, reg 1, reg 3, reg 4, reg 5, reg 6, reg 7, reg 8, reg 9, reg 11))
    set(1, op_add(reg 1, 1))
    loop 0
  else
    halt (op_fin(reg 2, reg 10, reg 11))
  end
end

let run = m.entry_args 0
let res = run [5, 0, 0, 1, 1, 1, 1, 1, 1, 1, 3, 2]   -- 242
```

Notice the placement rule: put the 8 hottest loop-carried variables/registers in `g0..g7` so they stay in hardware registers.

#### 4. Indirect Jumps (`dispatch`) & Tight Stencil Loops

- **Built-in `dispatch target_pc_expr`:** For computed jumps (`RET`, `br_table`, dynamic `Fail`), call `dispatch expr` directly inside a handler! `lbbv/core.qz` emits a self-extending Polymorphic Inline Cache (`BC_PATCH` → compare + `BC_JMP` directly to the compiled version inside the **same** `@micro.arena`) with zero VM stack growth.
- **Tight inner scans as plain Quartz stencils:** Tight byte/array scans inside one opcode shouldn't bounce through LBBV edges per element — write a plain Quartz `for` loop inside `lbbv.stencil`:
  ```quartz
  let st_parse_int = lbbv.stencil fun (s, p0) do
    var p = p0
    var acc = 0
    for p < s.len and s[p] >= 48 and s[p] <= 57 do
      acc = acc * 10 + (s[p] - 48)
      p = p + 1
    end
    acc
  end
  -- Inside machine:
  halt (st_parse_int(reg 0, reg 1))
  ```

*(See Chapter 2 & Chapter 3 of [`examples/lbbv.qz`](../examples/lbbv.qz).)*

---

### Lesson 5 — `lbbv.kit`, Runtime Peeking (`want_tag`/`want_guard`), Subroutine Inlining & Zero-AST Frontends

#### 1. Speculative Typing via Runtime Peeking (`spec.refine`, `want_tag`, `want_guard`)

When compiling dynamically typed guest languages (`int`, `dbl`, `str`, ...), `lbbv.kit.spec.refine(vm, r, ladder)` uses **`want_tag r`** directly on `@micro.arena`'s `BC_PATCH` peek mechanism:
- On first encounter, `want_tag r` defers once via `BC_PATCH`, captures the actual live runtime value in register `r`, and emits **one direct type guard** for the observed type (`int`/`dbl`/`str`/`bool`/`nil`) — zero wasted ladder misses!
- On a guard miss, the bail-out path records an exclusion tag `"!" .. tag` and re-peeks the new runtime type until `cap` degrades cleanly to `"dyn"`.

```quartz
let spec    = lbbv.kit.spec
let op_cat  = lbbv.stencil fun (a, b) do a .. b end
let ta = spec.refine(vm, r0, spec.VAL)   -- observes live runtime type; emits one direct guard!
let ts = spec.refine(vm, r1, spec.VAL)
if ta == nil or ts == nil then
  advance ()                             -- deferred to BC_PATCH stub on first encounter
else if ta == "str" or ts == "str" then
  spec.store(vm, r0, lbbv.as_tag("str", op_cat(reg r0, reg r1)))
...
```

For custom runtime predicates (tags, array bounds, sign/parity checks), use `want_guard(q, classify_fn)`:

```quartz
let op_lt = lbbv.stencil fun (a, b) do a < b end
let op_ge = lbbv.stencil fun (a, b) do a >= b end

let tg = want_guard(0, fun (v, r) do
  if v >= 0 then [ tag = "nonneg", fail_cond = op_lt(r, 0) ]
  else [ tag = "neg", fail_cond = op_ge(r, 0) ] end
end)
```

#### 2. Guest Subroutine Inlining (`call_sub` / `tail_sub` / `ret_sub` / `drain_istack`)

Propagate caller constants and tags across nested guest subroutine calls with zero call/return overhead — aligned at ~half of QuartzVM's main JIT caps (`lbbv.DEFAULTS`: `inline_depth = 4`, `self_inline = 2`, `tail_hops = 2`, `inline_budget = 256`):
- `call_sub(target_pc, ret_pc)` pushes `(target_pc, ret_pc)` onto the compile-time `istack` and returns `true` (`false` if `inline_depth`, `self_inline`, `inline_budget`, or `cap` is reached).
- `tail_sub(target_pc)` tail-transfers within the top inlined frame without growing `idepth ()` (converting self tail-recursion on `target_pc` into a loop, and capping mutual tail chains at `tail_hops`).
- `ret_sub ()` pops the top inlined frame and jumps back to `ret_pc`.
- `drain_istack ()` materializes any outer virtual frames onto the guest runtime stack if an inner call hits an inline cap and falls back to `dispatch`.

#### Zero-AST Frontends ([`examples/mini_tree.qz`](../examples/mini_tree.qz))

Pair `spec.refine` with **`pc` = source byte offset**: lex one token at `pc` inside the translator, skip inactive `{ ... }` blocks statically when `not lbbv.is_sym cond` proves a constant branch condition false, and cache close-brace return/loop edges in a `close_target` map. Dead branches are never even parsed or compiled!

*(See Chapter 4 of [`examples/lbbv.qz`](../examples/lbbv.qz), [`examples/mini_lang.qz`](../examples/mini_lang.qz), and [`examples/mini_tree.qz`](../examples/mini_tree.qz).)*

---

### Lesson 6 — Pull-Based Parsing & Scanning (`lbbv.peg`)

`lbbv.peg` provides a full LPeg-style PEG engine with pattern algebra, recursive `grammar:` blocks, post-match capture evaluation, bytecode lowering, a reference interpreter oracle (`interpret`), an 8-register LBBV JIT (`compile`), and `@iter` streaming scanners (`scan` / `scan_from`):

```quartz
import lbbv.lbbv
fun to_int_str(s: str): int = s:to_int ()

let g_arith = lbbv.peg.grammar:
  let ws     = chars " \t":star
  let num    = (range("0", "9"):plus):capture:map to_int_str
  let op_add = (chars "+-"):capture
  forward expr = ()
  rule list_sum = (text "[" * ws * expr:sep_by (ws * text "," * ws):opt:collect * ws * text "]") / (fun xs do
    var s = 0; for x in xs do s = s + x end; s
  end)
  rule atom = ws * (list_sum + num) * ws
  -- Tip: `:group` bundles each repeated `(op, rhs)` pair into one step for left-assoc `:fold`!
  define expr ((atom * (op_add * atom):group:star):fold (fun (acc, op, rhs) do
    if op == "+" then acc + rhs else acc - rhs end
  end))
  start expr
end

let compiled = lbbv.peg.compile g_arith
let r_jit = (compiled:parse "[10, 20 + 5] - 3") def fun Ok(p, v) = v; fun Fail() = -1 end
let r_int = (lbbv.peg.interpret(g_arith, "[10, 20 + 5] - 3")) def fun Ok(p, v) = v; fun Fail() = -1 end
-- r_jit == 32 == r_int

-- Stateful accumulator (`fold_from`), `position ()`, `behind n`, `constant v`:
let tag_pat = let ..lbbv.peg.patterns in
  let item = (text "#" * position () * (range("a", "z"):plus):capture):group
  let p = (item * (text "," * item):star):fold_from((fun () do "" end), (fun (acc, pos, w) do
    acc .. w .. "@" .. str pos .. ";"
  end))
  lbbv.peg.compile (p * behind 1 * constant "OK")
end
-- tag_pat:parse "#foo,#bar" -> Ok(9, ["foo@1;bar@6;", "OK"])

-- Zero-alloc `@iter` stream with compiled FIRST-set prefilter (`scan` / `scan_from`):
let num_pat = lbbv.peg.compile ((lbbv.peg.patterns.range("0", "9")):plus:capture:map to_int_str)
for n in num_pat:scan "cpu=12ms mem=48mb disk=5%" do print n end   -- 12, 48, 5
```

Note on single-line `def` arms in Quartz: `fun Ok(p, v) = v; fun Fail() = -1 end` has **one** `end` (closing `def`), NOT an `end` per single-line `fun`.

*(See Chapter 5 of [`examples/lbbv.qz`](../examples/lbbv.qz) and [`examples/qpeg.qz`](../examples/qpeg.qz).)*

---

### Lesson 7 — Structured ASTs (`lbbv.tree`) & Custom JIT Activities (`lbbv.activity`)

#### Option A — Bring Your Own AST (`lbbv.tree`)

Define your language as a structured `union` and project it into `lbbv.tree.Flow` via one tiny `shape` function. The **same `shape` function** drives both `lbbv.tree.walk` (tree-walker oracle) and `lbbv.tree.compile` (pre-linked LBBV JIT):

```quartz
let Flow = lbbv.tree.Flow
let Cond = lbbv.tree.Cond

union TStmt = def
  SetK = [int, int]; AddReg = [int, int]; IfConst = [bool, val, val]
  WhileLt = [int, int, val]; WhenEq = [int, int, val]
  Seq = grow; Ret = int; Break = void; Continue = void; Nop = void
end

fun tstmt_shape(s: TStmt): Flow =
  s def
    fun SetK(r, k) = Flow.Step s; fun AddReg(d, x) = Flow.Step s
    fun IfConst(b, t, e) = Flow.Branch([ const_b = b ], t, e)
    fun WhileLt(a, b, body) = Flow.Loop([ a = a, b = b ], body)
    -- Important: pass TStmt.Nop () (not Flow.Skip ()!) so recursive `shape_fn` receives a TStmt
    fun WhenEq(r, k, body) = Flow.Branch([ r = r, k = k ], body, TStmt.Nop ())
    fun Seq ss = Flow.Seq ss; fun Ret r = Flow.Ret r
    fun Break() = Flow.Break (); fun Continue() = Flow.Continue (); fun Nop() = Flow.Skip ()
  end
end
```

Returning `Cond.Const b` from `emit_cond` eliminates dead branches before translation; returning `Cond.Expr tm` emits runtime branch edges while `is_back` automatically converts loop back-edges into `exit`s.

You can also use `lbbv.tree.record` directly to record structured `Flow.Seq` trees using `when_`, `if_`, `while_`, `loop_`, `for_range`, `break_`, `continue_`, `ret`, `ret_expr`, and `step` — when doing so inside `lbbv.tree.compile`, wrap `w` with `lbbv.tree.enrich w` and unwrap `CondFn`/`ExprFn` payloads (as Chapter 6b of [`examples/lbbv.qz`](../examples/lbbv.qz) shows).

#### Option B — Custom Embedded JIT Activities (`lbbv.activity`)

`lbbv.activity` handles `record` + `enrich` + `CondFn`/`ExprFn` + `compile` automatically:

```quartz
let cond      = lbbv.cond
let expr      = lbbv.expr
let op_muladd = lbbv.stencil fun (d, a, b) do d + a * b end
let op_sub    = lbbv.stencil fun (a, b) do a - b end
let op_add    = lbbv.stencil fun (a, b) do a + b end
let op_even   = lbbv.stencil fun x do (x % 2) == 0 end

lbbv.activity Calc 4 = def
  R_ACC = 0                                               -- plain register constants allowed!
  fun set_k(r, k)      = do set_const(r, k) end           -- returns Step translator fn
  fun add_mul(d, a, b) = do set(d, op_muladd(reg d, reg a, reg b)) end
  fun is_even r        = cond do Cond.Expr (op_even (reg r)) end
  fun res_plus(r, k)   = expr do op_add(reg r, k) end
end

let CalcExt = (Calc:extend (def
  fun sub_k(r, k) = do set(r, op_sub(reg r, k)) end
end)):cap 4

let prog = CalcExt:
  set_k(R_ACC, 0)
  for_range(1, 3):             -- structured 0..reg 3-1 loop with auto-`refine`
    when_ (is_even 1):
      add_mul(R_ACC, 1, 2)
    end
  end
  sub_k(R_ACC, 1)
  ret_expr (res_plus(R_ACC, 6))
end

print (prog(0, 0, 3, 10))      -- 65 (direct @call; also `.stats`, `.show ()`, `.run`)
```

*(See Chapter 6 & Chapter 7 of [`examples/lbbv.qz`](../examples/lbbv.qz).)*

---

### Lesson 8 — Staged OOP, Reactive `memo` Graphs & Typed SoA Arenas (`lbbv.object`)

`lbbv.object` removes both the 8-register cap and manual read/write boilerplate. Define a class once — using either the block `do ... end` form (`fields [...]`, `field x = v`, `<kind> fun ...`) or declarative `def ... end` (`fields = [...]`, `lbbv.lazy (...)`):

```quartz
lbbv.object Theme = def
  fields = [ font = 12, pad = 4, title = "light" ]
  set_pad = lbbv.lazy (fun (self, p) do self.pad = p end)
  rename  = lbbv.lazy (fun (self, t) do self.title = t end)
end

lbbv.object Box = do
  fields [ w = 10, h = 5 ]
  field theme = nil
  lazy fun resize(self, dw, dh) = self.w = self.w + dw; self.h = self.h + dh end
  staged fun scale_k(self, k)   = self.w = self.w * k; self.h = self.h * k end
  query fun area self           = self.w * self.h
  memo fun outer_area self      =
    let p = self.theme.pad
    (self.w + 2 * p) * (self.h + 2 * p)
  end
  proc fun accumulate(self, step, n) =
    for _ in range(0, n) do
      if is_ty(self.w, str) or is_ty(step, str) then self.w = self.w .. step
      else self.w = self.w + step end
    end
    self.w
  end
end
```

#### Inheritance, Reactivity, Bounded Laziness & Typed SoA Arenas

1. **Multi-level `is` & inline-fused `super`:**
   `Box:extend (do fields [ border = 1 ]; memo fun outer_area self = super(self) + self.border * 4 end)` creates a subtype passing `x is Box` and inlining parent bodies directly into child methods (works across 3+ levels and across `lazy`/`staged`/`query`/`memo`/`proc`).
2. **Pull-based reactive `memo` graphs:**
   Every field read, cross-object `@get`, `query`, transitive `memo`, and SoA `arena` access inside a `memo` pushes `(obj, fid, ver)` onto `ACTIVE_DEPS` (O(1) per-frame dedup).
   - Mutating an unrelated field (`th:rename "dark"`) leaves `sb:outer_area ()` as a cache hit.
   - Enqueuing `th:set_pad 10` does **not** execute eagerly — when `sb:outer_area ()` validates deps, `deps_valid` automatically calls `th:flush`, sees `_ver[pad]` bumped, and recomputes `sb:outer_area ()`.
   - Rewriting an `int`/`dbl`/`bool` field to the **same value** skips bumping `_ver`, preserving downstream memo hits.
   - Re-parenting (`sb.theme = th2`) automatically switches tracked edges to `th2` (mutations to `th1` stop invalidating `sb`, zero unsubscribe needed!).
   - Parameterized `memo fun scaled(self, mul)` caches independently per scalar argument key.
3. **Policy syntax note for `batch` / `plan_cap`:**
   Use `let MyClass = lbbv.object.batch 4: plan_cap 8: define (do ... end) end end` (or nested `object MyClass = do ... end` inside `batch 4:`). Do **not** wrap `lbbv.object.batch ...` on the right-hand side of `lbbv.object Name = ...`.
4. **90° Typed SoA Arenas (`Class:arena ()`):**
   `let ar = MetricBox:arena ()` transposes `int` fields into `grow.i32`, `dbl` fields into `grow.f64`, and others into `grow.val`:
   - `ar:move(5, 5):resize(3, 4):double_w ():flush` fuses all queued ops into **one tight `for _row < _n do` loop**, hoisting only touched column arrays before the loop and bumping `_ver[fid]` once per modified column afterwards.
   - `ar:widen_all 1` runs `proc` zero-copy over all rows.
   - `ar:col "w"`, `ar:cols("w", "h")` (1–4 cols), `ar:icols("x", "w")` (1–3 cols + row index), `@iter` (`for row in ar`), `ar:get(row, "w")`, `ar:set(row, "w", 3)`, `ar:eval "area"`, and `ar:eval_into(out_g, "area")` all participate in `ACTIVE_DEPS` tracking, so a reactive `memo` `Summary` watching `(self.arena):cols("w", "h")` stays cached across `ar:move(...)`!

*(See Chapter 8 of [`examples/lbbv.qz`](../examples/lbbv.qz) and [`examples/lazy_object.qz`](../examples/lazy_object.qz).)*

---

## Part II — Complete Feature & API Atlas

### 0. Static CFG, Dominators, Natural Loops & Liveness (`lbbv.cfg` / `lbbv/cfg.qz`)

Compute exact static CFG structure once up front for any bytecode/IR/AST program using iterative Cooper–Harvey–Kennedy dominators and backward dataflow liveness:

| Symbol | Arguments / Signature | Behavior |
|---|---|---|
| `lbbv.cfg.analyze spec` | `[ n_pcs, entry?, succs, nreg?, reads?, writes? ]` -> `cfg` | Runs DFS RPO, Cooper–Harvey–Kennedy idoms, exact back-edges (`dominates(h, u)`), natural loops, leaders, and backward liveness (even for inverted-PC loops where `target > src`!) |
| `cfg.dominates(a, b)` | `bool` | Returns `true` iff `a` dominates `b` (`a` must reach `entry`) |
| `cfg.is_back_edge(u, v)` | `bool` | Returns `true` iff edge `u -> v` is reachable and `dominates(v, u)` |
| `cfg.leader_of pc` | `int` (`0` / `1` / `2`) | `2` = natural loop header; `1` = entry/merge/branch-target leader; `0` = interior linear PC |
| `cfg.in_loop(h, pc)` | `bool` | Returns `true` iff `pc` belongs to the natural loop headed at `h` |
| `cfg.loop_depth pc` | `int` | Nesting depth (`0` = outside loops, `1+` = inside `k` nested natural loops) |
| `cfg.loop_of pc` | `int` or `nil` | Innermost enclosing loop header PC (smallest natural loop body) |
| `cfg.loop_writes_reg(h, r)` | `bool` | `true` iff any PC in loop `h` writes register `r` (when `writes` given) |
| `cfg.is_live(pc, r)` | `bool` | `true` iff register `r` is live-in at `pc` (or if `reads` omitted) |
| `cfg.is_live_out(pc, r)` | `bool` | `true` iff register `r` is live-out at `pc` (used by `lbbv.ir` DSE & interference) |
| `cfg.reachable pc` | `bool` | Static reachability from `entry` |
| `cfg.show ()` | — | Prints leaders, dominators, natural loops, and live-in registers per PC |

---

### 0b. Basic-Block IR & Loop-Weighted Regalloc (`lbbv.ir` / `lbbv/ir.qz`)

Direct Basic-Block IR target for recursive-descent / Pratt compilers — removes AST overhead, eliminates dead pure stores, coalesces copies, packs non-overlapping live ranges into minimal physical registers, pins innermost-loop variables in `g0..g6`, and lowers straight onto `lbbv.with_cfg`:

| Symbol | Signature / Behavior | Notes |
|---|---|---|
| `lbbv.ir.builder ()` | -> `IRBuilder` | Mutable basic-block IR builder starting with entry block `0` |
| `b:vreg(name...)` / `b:param(name...)` | -> `vreg: int` | Allocate virtual register; `:param` keeps entry params mutually interfering at `pc 0` |
| `b:block(name...)`, `:at bb`, `:cur ()`, `:is_open ()`, `:set_entry bb` | Block management | Open blocks append ops until a terminator (`:jmp`, `:branch`, `:ret`) closes them |
| `b:emit(pl, r, w)` / `b:emit_pure(pl, r, w)` / `b:emit_copy(pl, dst, src)` | Append op | `emit_pure` enables iterated DSE; `emit_copy` feeds interference-free copy coalescing |
| `b:jmp tgt`, `b:branch(pl, r, t, e)`, `b:ret(pl, r)` | Terminators | Close the current open block |
| `b:finalize ()` | -> `Program` | Jump-threading + RPO flatten -> iterated DSE -> loop-depth interference coloring + copy coalescing -> physical `cfg` (`Program.ins`, `.nreg`, `.color`, `.param_phys`, `.cfg`, `.stats`, `:show ()`, `:compile h`) |
| `lbbv.ir.compile(prog, h)` | `h = [ emit_op, emit_cond, emit_ret, on_entry? ]` -> `CompiledIR` | Callable `@call(args...)`, `.run`, `.call`, `:call_args(args)`, `.entry`, `.nreg`, `.cfg`, `.ir_stats`, `.stats`, `.versions`, `.order`, `.show ()`; policy verb: `cap` |

---

### 1. Unified Root Facade (`lbbv` / `lbbv/lbbv.qz`)

Import via `import lbbv.lbbv` (or `import lib.lbbv`). `lbbv.DEFAULTS` sets budgets to roughly half of QuartzVM's host JIT ([vm/jit/ctx.qz](../vm/jit/ctx.qz)): `cap = 128` (vs `255`), `inline_depth = 4` (vs `8`), `self_inline = 2` (vs `4`), `tail_hops = 2` (vs `4`), `inline_budget = 256` (vs `512`), `batch = 32`, `plan_cap = 64`. `lbbv.cap` propagates across all builders; `with_cfg` / `inline_depth` / `self_inline` / `tail_hops` / `inline_budget` propagate into `lbbv.machine`.

| Symbol | Kind | Default / Behavior | Notes |
|---|---|---|---|
| `lbbv.DEFAULTS` | Record | `[ cap = 128, inline_depth = 4, self_inline = 2, tail_hops = 2, inline_budget = 256, batch = 32, plan_cap = 64 ]` | Coherent ~1/2 host-JIT budget baseline across all `lbbv/` modules |
| `lbbv.cap (n: int): ...` | Policy verb | Propagates `cap = n` (`n >= 1`, default `128`) | Bounds specialized versions per PC / method |
| `lbbv.with_cfg g: ...` | Policy verb | Attaches `lbbv.cfg` analysis `g` to `machine` | Enables natural loop header commitment, `hdrmap`, and liveness scrubbing |
| `lbbv.inline_depth (n: int): ...` | Policy verb | Sets max `call_sub` depth (default `4`) | `0` disables `call_sub` inlining cleanly |
| `lbbv.self_inline (n: int): ...` | Policy verb | Sets max recursive `call_sub` copies (default `2`) | Counts callee `target` PCs on `itargets` |
| `lbbv.tail_hops (n: int): ...` | Policy verb | Sets max `tail_sub` hops per frame (default `2`) | Bounds mutual tail chains without growing `idepth ()` |
| `lbbv.inline_budget (n: int): ...` | Policy verb | Sets max inlined instructions per version (default `256`) | Bounds cumulative guest ins translated while `idepth () > 0` |
| `lbbv.cfg` | Module | `lbbv/cfg.qz` | Static CFG, dominators, natural loops, liveness analyzer |
| `lbbv.machine` | Activity (`core`) | Module default `cap = 128, inline_depth = 4, self_inline = 2, tail_hops = 2, inline_budget = 256` | Flat `nreg` (`1..230`: `g0..g7` in hw regs, `g8..g229` in native frame locals) |
| `lbbv.core` / `lbbv.kit` | Modules | Direct exports | Core stencil versioning engine & shared VM building blocks |
| `lbbv.ir` | Module | Policy-bound `lbbv/ir.qz` (`cap = 128`, auto-CFG + regalloc) | `builder`, `compile`, `cap` |
| `lbbv.peg` | Module | Policy-bound `lbbv/peg.qz` (`cap = 8`, auto-CFG) | `grammar`, `patterns`, `lower`, `interpret`, `compile`, `.cfg` |
| `lbbv.tree` | Module | Policy-bound `lbbv/tree.qz` (`cap = 128`, auto-CFG) | `Flow`, `Cond`, `record`, `link`, `walk`, `compile`, `.cfg` |
| `lbbv.activity` | Builder fn | Policy-bound (`cap = 128`, auto-CFG via `tree`) | `lbbv.activity Name nreg = def ... end` |
| `lbbv.object` | Activity/Builder | Policy-bound (`cap = 128, batch = 32, plan_cap = 64`) | `lbbv.object Name = do ... end` or `def ... end` |
| `lbbv.stencil` / `effect` / `as_tag` / `is_sym` | Shortcuts | Forwarded from `lbbv.core` | Plain-Quartz AOT bytecode stencils, side-effect stencils, result tagging & symbolic check |
| `lbbv.cond` / `lbbv.expr` | Helpers | Shortcuts to `lbbv.tree.cond` / `.expr` | Tag condition & return handlers in `tree` / `activity` |
| `lbbv.lazy` / `staged` / `query` / `memo` / `proc` / `is_ty` | Shortcuts | Forwarded from policy-bound `lbbv.object` | Declarative `def ... end` classes & type predicates |
| `lbbv.tag_of v` | Unified helper | `lbbv.core.tag_of v` if `is_sym v`, else `lbbv.object.tag_of v` | Works uniformly on `Reg`, `Stamp`, `lbbv.object` `TM`, and runtime scalars |

---

### 2. Core LBBV Engine (`lbbv.core` / `lbbv/core.qz`)

#### Policies & Machine Handle

- **Stencils:** `lbbv.core.stencil fn` (pure AOT stencil with Stage-0 constant folding), `lbbv.core.effect fn` (side-effecting AOT stencil), `lbbv.core.as_tag(t, v)` (attaches proven type tag `t` to a `Stamp`), `is_sym v`, `is_reg v`, `is_stamp v`, `tag_of v`.
- **Policies:** `lbbv.core.cap n:` (`n >= 1`, default `128`), `with_cfg cfg:` (default `nil`), `inline_depth n:` (default `4`), `self_inline n:` (default `2`), `tail_hops n:` (default `2`), `inline_budget n:` (default `256`), `machine nreg:`.
- **`nreg`:** integer `1..230` (`g0..g7` in hw regs, `g8..g229` in native arena frame locals).
- **Returned machine record:**
  - `entry(pc)` -> entry closure for `(pc, empty_ctx)`.
  - `entry_args(pc)` -> entry closure accepting a single `grow` of `1..nreg` values (ideal for `nreg > 8`).
  - `version(pc, ctx)` -> lookup or register entry closure for `(pc, seed_ctx)`.
  - `ctx ()` -> `[ known = grow.i32 nreg, val = grow.val nreg, tag = grow.val nreg, istack = grow.i32 0, itargets = grow.i32 0, ihops = grow.i32 0 ]`.
  - `cfg` -> attached `lbbv.cfg` analysis (or `nil`).
  - `stats` -> `[ versions, stamps, patches, linked, self_loops, peeks, scrubbed, inlined ]`.
  - `versions` -> map `key -> arena bytecode pc`.
  - `order` -> `grow` of version keys in creation order.
  - `show ()` -> prints arena stats and every compiled version key + arena PC.

#### Complete Translator Vocabulary (Inside `machine ...: ... end`)

| Category | Symbols | Exact Semantics |
|---|---|---|
| **Position & Meta** | `pc`, `entry_pc`, `at_entry`, `vm` | Current PC; version entry PC; `true` only on first ins of version; opened `words` table |
| **Read** | `reg r` | Stage-0 scalar if `known r`, else symbolic `Reg(r, tag[r])` |
| **Write & Effects** | `set(r, v)`, `set_as(r, t, v)`, `exec expr` | Scalar `v` -> `set_const(r, v)`; `Reg`/`Stamp` -> stamps directly into guest reg `r` (`set_as` sets tag `t`); `exec` stamps side-effecting `Stamp` discarding result |
| **Facts** | `known r`, `value r`, `set_const(r, v)` | Test constantness; read constant; record constant and `infer_tag v` (`nil`/`bool`/`int`/`dbl`/`str`) |
| **Tags & Caps** | `has_tag r`, `tag r`, `set_tag(r, t)`, `clear r`, `capped ()` | Query/set/clear string tag; `set_tag` clears `known` if constant's inferred tag disagrees; `true` if `count_of pc >= CAP` |
| **Aliasing** | `move(dst, src)`, `swap(a, b)` | Copy or exchange register value, `known`, `val`, `tag`, and peek validity |
| **Symbolic Helpers** | `is_sym v`, `is_reg v`, `is_stamp v`, `tag_of v`, `as_tag(t, v)` | Inspect symbolic `Reg`/`Stamp` handles and infer or attach type tags |
| **Runtime Peeking** | `peek r`, `want_tag r`, `want_guard(r, fn)` | Inspect live runtime register values via `BC_PATCH` (`peek` -> `[ok, val]`; `want_tag` emits ONE direct type guard; `want_guard` emits custom `fail_cond` guard with `"!" .. tag` exclusion bail-out). Returns `nil` when deferred |
| **Subroutine Inlining** | `call_sub(t, ret)`, `tail_sub t`, `ret_sub ()`, `idepth ()`, `drain_istack ()` | Push/tail-hop/pop compile-time frames (bounded by `inline_depth` 4, `self_inline` 2, `tail_hops` 2, `inline_budget` 256) carrying facts across guest calls; `drain_istack ()` materializes outer frames when falling back |
| **Conditionals** | `branch(test, t)`, `branch_not(test, t)`, `guard(test, t) fn`, `guard_not(test, t) fn`, `ret_if(test, expr)`, `ret_if_not(test, expr)` | Conditional jumps (constant-folded at Stage 0 when `test` is `bool`, else stamped with `JFALSE`/`JTRUE`); `guard`/`guard_not` refine the taken arm's context copy; `ret_if`/`ret_if_not` return early |
| **Terminators** | `advance ()`, `advance_to t`, `jump t`, `exit t`, `loop t`, `dispatch expr`, `halt expr` | Continue `pc + 1`; continue `t`; jump (stamps inline or links); forced version edge; dynamic loop header + `hdrmap` back-edge generalization; inline PIC dynamic target jump; return `expr` |

---

### 3. Shared VM Building Blocks (`lbbv.kit` / `lbbv/kit.qz`)

| Symbol | Signature / Behavior | Notes |
|---|---|---|
| `kit.uid ()` | `:next(prefix: str): str` | Counter box safe inside `lbbv.machine` blocks (`"v1"`, `"v2"`, ...) |
| `kit.call(fn, args: grow)` | `fn(args[0], ...)` | Fast unrolled dispatch for 0..8 args, fallback `fn(args...)` |
| `kit.scalar_key v` | `"nil"`, `"T"`/`"F"`, `"<len>:<str>"`, `str v`, or `nil` | Injective cache key for scalars; `nil` for reference values |
| `kit.spec.NUM` / `VAL` | `["int", "dbl"]` / `["int", "dbl", "str"]` | Standard speculative tag ladders |
| `kit.spec.tag_of v` / `is_num t` | `lbbv.core.tag_of v` / `t == "int" or t == "dbl"` | Tag inspection helpers |
| `kit.spec.store(w, r, v)` | — | Scalar -> `w.set_const`; tagged `Reg`/`Stamp` -> `w.set_as`; untagged -> `w.set` |
| `kit.spec.refine(w, r, ladder)` | -> tag string, `nil`, or `"dyn"` | Delegates to `w.want_tag r` (emitting one direct runtime type guard; `nil` defers cleanly to `BC_PATCH` peek stub) |

---

### 4. LPeg-Style PEG Engine (`lbbv.peg` / `lbbv/peg.qz`)

| Category | Exports / Methods | Notes |
|---|---|---|
| **Policies** | `cap` (8) | Stack before `compile` |
| **Outcome** | `Match.Ok(end_pos: int, val)`, `Match.Fail()` | Returned by `parse`, `parse_at`, `interpret`, `interpret_at` |
| **`Pat` Operators** | `a * b`, `a + b`, `a - b`, `-a`, `~a`, `a / fn`, `a ^ n` | Seq, Alt, Diff, Not (`-`), And (`~`), Map (`/`), Repetition (`n >= 0` at least, `n < 0` at most). Auto-coerces strings, ints (`0`, `+n`, `-n`), bools |
| **`Pat` Quantifiers** | `:star`, `:plus`, `:opt`, `:times n`, `:at_least n`, `:at_most n`, `:sep_by sep`, `:between(open, close)` | Subject-first methods |
| **`Pat` Captures** | `:capture`, `:collect`, `:group`, `:map fn`, `:as v`, `:fold fn`, `:fold_from(init_fn, step_fn)` | Zero-alloc capture log evaluated post-match |
| **`peg.patterns`** | `text`, `chars`, `range(lo, hi)`, `ranges("az", ...)`, `any`, `any_n`, `eof`, `empty`, `fail`, `behind`, `position`, `constant`, `capture`, `collect`, `group`, `opt`, `star`, `plus`, `not_p`, `and_p`, `fold`, `fold_from` | Stateless vocab suitable for `let ..lbbv.peg.patterns in ... end` |
| **`peg.grammar:`** | `rule pat`, `forward ()`, `define(target, pat)`, `start(target)` (+ all `patterns` verbs) | Supports Quartz declaration sugar (`rule name = pat`, `forward name = ()`) |
| **Lower & Oracle** | `lower(pat_or_prog) -> Program` (`code`, `rule_addrs`, `:disasm`), `interpret(pat, s)`, `interpret_at(pat, s, pos)`, `compile(pat_or_prog)` | Fuses `Str`, analyzes `Set`/`Span` shapes, lifts `TestChar`/`TestSet`/`TestAny`, threads jumps & tail-calls |
| **`Compiled` Handle** | `:parse(s)`, `:parse_at(s, pos)`, `:matches(s)`, `:scan(s)`, `:scan_from(s, pos)`, `:show`, `:disasm`, `.program`, `.cfg`, `.stats`, `.versions`, `.order` | `scan`/`scan_from` return zero-alloc `@iter` stream with FIRST-set prefilter loop; compiles with automatic `lbbv.cfg.analyze` CFG |

---

### 5. Generic Structured-AST Runner (`lbbv.tree` / `lbbv/tree.qz`)

| Symbol | Variants / Signature / Purpose |
|---|---|
| `Flow` union | `Skip = void`, `Step = val`, `Seq = grow`, `Branch = [val, val, val]`, `Loop = [val, val]`, `Ret = val`, `Break = void`, `Continue = void` |
| `Cond` union | `Const = bool`, `Expr = val` |
| `CondFn`, `ExprFn`, `cond`, `expr` | Handler wrapper types & constructors |
| `enrich w` | Extends `lbbv.core` vocab `w` with `.spec`, `.Cond`, and `.refine(r, ladder)` |
| `record(make_vocab, body)` | Opens control flow (`cond`, `expr`, `step`, `emit_step`, `when_`, `if_`, `while_`, `loop_`, `for_range`, `break_`, `continue_`, `ret`, `ret_expr`) + custom vocab -> `Flow.Seq` |
| `link(root, shape_fn)` | Pre-computes flat `nodes`, `after`, `is_back`, `is_loop_head`, `entry`, `halt_id` |
| `walk(root, handlers)` | Reference interpreter `[ shape, run_step, eval_cond, eval_ret, on_halt? ]` |
| `compile(nreg, root, handlers)` | Policy-aware (`cap` 128), `[ shape, emit_step, emit_cond, emit_ret, on_halt? ]` -> `Compiled` (`@call`, `.run`, `.cfg`, `.stats`, `.versions`, `.order`, `.show`, `.linked`); attaches auto-analyzed `lbbv.cfg` |

---

### 6. LBBV-Backed Activities (`lbbv.activity` / `lbbv/activity.qz`)

| Symbol / Method | Behavior |
|---|---|
| `lbbv.activity Name nreg = def ... end` | Creates `Activity` (`nreg` `1..230`; default `cap = 128`). Verbs returning `fun w do ... end` emit `Flow.Step`; `cond`/`expr` wrap `CondFn`/`ExprFn`; plain values act as constants |
| `Name: body end` (`@call`) | Records structured block via `lbbv.tree.record` (inheriting `when_`, `if_`, `while_`, `loop_`, `for_range`, `break_`, `continue_`, `ret`, `ret_expr`) & compiles via `lbbv.tree.compile` -> `Compiled` |
| `Name:cap n` | Returns derived `Activity` with updated `cap` policy |
| `Name:extend extra_handlers` | Merges handler tables (`[ ..self._handlers, ..extra_handlers ]`) |
| `cond`, `expr`, `make_with(cfg)` | Re-exported wrappers & policy-bound constructor |

---

### 7. Staged Objects, Reactive Graphs & SoA Arenas (`lbbv.object` / `lbbv/object.qz`)

| Target | Members & Notes |
|---|---|
| **Declaration Forms** | `lbbv.object Name = do fields [...]; field name = val; lazy/staged/query/memo/proc fun ... end` **or** `lbbv.object Name = def fields = [...]; m = lbbv.lazy (...) end` |
| **Policy Vocab** | `cap` (128), `batch` (32), `plan_cap` (64), `define`, `object`, `make_with` |
| **Opened Staged Helpers** | `int`, `dbl`, `bool`, `str`, `grow`, `table`, `val`, `lift`, `range`, `down`, `forever`, `tailcall`, `is_ty`, `tag_of`, `new_table`, `grow_u8`, `grow_i32`, `grow_f64`, `grow_val`, `push`, `print_v`, `super` |
| **Class (`Class`)** | `Class [...]` (`@call`), `x is Class` (`@check`), `Class:extend (...)`, `Class:arena ()`, `Class:show ()`, `Class:stats ()` |
| **Class `:stats`** | `fused_plans`, `single_plans`, `plan_hits`, `plan_fallbacks`, `auto_flushes`, `compiled_methods`, `memo_hits`, `memo_misses`, `method_versions` |
| **Instance** | Field `@get`/`@set`, `:flush ()`, `:pending ()`, plus declared `lazy`/`staged`/`query`/`memo`/`proc` methods |
| **Arena (`Class:arena ()`)** | `:spawn(init?) -> row_id`, `:len ()`, `:flush ()`, `:pending ()`, `:show ()`, `:stats ()` |
| **Arena Data Access** | `:col(fname)`, `:cols(f1..f4)`, `:icols(f1..f3)`, `@iter` (`for row in ar`), `:get(row, fname)`, `:set(row, fname, v)` — auto-flush & record reactive `memo` deps |
| **Arena Compute & Stats** | `ar:<lazy/staged> (...)`, `ar:<proc> (...)`, `ar:eval(mname, args...)`, `ar:eval_into(out_g, mname, args...)`; stats: `[ fused_plans, single_plans, plan_hits, plan_fallbacks, auto_flushes ]` |

---

## Part III — Use Guide & Cookbook ("Which Layer Do I Reach For?")

### Decision Matrix

| Problem Shape | Reach For | Key Pattern | Reference |
|---|---|---|---|
| **Custom bytecode / hardware CPU VM** (`<= 8` hot regs) | `lbbv.machine n:` + `lbbv.stencil` / `effect` | Minimal `n`, `const`/`tag`, `guard` vs `branch`, `loop`/`with_cfg` on back-edges | [`examples/lbbv.qz`](../examples/lbbv.qz), [`lib/nes.qz`](../lib/nes.qz), [`lib/wasm.qz`](../lib/wasm.qz) |
| **Stack VM** (`Forth`, JVM, postfix VM) | `lbbv.machine 8:` + product `pc` | Top `k` cache in `g0..g5`, depth encoded in `pc`, `move`/`swap` | [`lib/forth_jit.qz`](../lib/forth_jit.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 2b |
| **VM needing `9..230` registers** | `lbbv.machine n:` (`1..230`) + `entry_args` | Put hottest 8 regs in `g0..g7`; `g8..` stay in native arena frame locals | [`examples/mini_lang.qz`](../examples/mini_lang.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 3 |
| **Indirect calls / returns / `br_table`** | `dispatch target_pc_expr` | Phantom `R_RET` fast path + built-in arena inline PIC `dispatch` | [`lbbv/peg.qz`](peg.qz), [`tests/t126_lbbv_true.qz`](../tests/t126_lbbv_true.qz) |
| **Language compiler via `qpeg` -> RD/Pratt -> BB IR** | `lbbv.peg` + `lbbv.ir` (`with_cfg` + `spec.refine`) | One-pass lex, lower direct to `lbbv.ir`, pack hot vars in `g0..g7` | [`examples/mini_lang.qz`](../examples/mini_lang.qz), [`tests/t127_lbbv_ir.qz`](../tests/t127_lbbv_ir.qz) |
| **Parser, protocol decoder, log extractor** | `lbbv.peg` | Composable grammars, `:fold`/`:group`, `interpret` oracle, `pat:scan` | [`examples/qpeg.qz`](../examples/qpeg.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 5 |
| **Compiler for an existing AST `union`** | `lbbv.tree` (`walk` + `compile`) | Shared `shape_fn` between reference walker and LBBV JIT | [`tests/t121_lbbv_pkg.qz`](../tests/t121_lbbv_pkg.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 6 |
| **Embedded Quartz block DSL** (`MyDSL: ... end`) | `lbbv.activity` | Handler table IS the DSL vocab; `:extend` + `for_range`/`when_` | [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 7 |
| **Wide domain model, UI/spreadsheet graph** | `lbbv.object` (`lazy`, `memo`, `query`, `super`) | Any field count; automatic read/write tracking; pull reactivity | [`examples/lazy_object.qz`](../examples/lazy_object.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 8 |
| **10,000+ records & numeric pipelines** | `Class:arena ()` (`lbbv.object`) | 90° SoA `grow.i32`/`grow.f64`, fused column loops, AVX2 loops | [`examples/lazy_object.qz`](../examples/lazy_object.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 8b |

### Cookbook Recipes

#### Recipe 1: Differential Oracle + Boundary Policy Harness

Always parameterize your compiler by `cap` so tests exercise both default specialization and generic fallback (`cap 1`) against your interpreter oracle:

```quartz
fun check_prog(prog, args, expected) =
  let interp   = run_interpreter(prog, args)
  let jit_def  = compile_with(128, prog)
  let jit_cap1 = compile_with(1, prog)       -- forces every generic_ctx fallback!
  assert_eq(interp, expected)
  assert_eq(jit_def(args...), expected)
  assert_eq(jit_cap1(args...), expected)
end
```

*(Note: inside `compile_with(cap_n, prog)`, write `lbbv.cap cap_n: machine ... end end` with explicit `end`s, not `endall`.)*

#### Recipe 2: Zero-Cost Parser + Pull Extractor Pair

Keep shared tokens in one `let ..lbbv.peg.patterns in def ... end` table, verify grammar parses against `lbbv.peg.interpret`, and compile standalone field extractors with `compile` + `:scan` so large logs skip non-matching bytes at native scan speed.

#### Recipe 3: Mixing `lbbv.object` Instances & SoA Arenas in One Reactive Graph

Keep singular config/theme/camera state as `lbbv.object` instances (with `lazy` mutators), store homogeneous simulation entities in `Entity:arena ()`, and read `arena:cols("w", "h")` inside downstream `Summary` `memo fun` queries. Mutating unrelated entity columns (`x`, `y`) bumps `_ver[x]`/`_ver[y]` without invalidating `Summary`!

---

## Part IV — Debugging, Performance Tuning & Golden Rules

### Reading `show ()` and `stats`

1. **Missing loops (`stats.self_loops == 0`):**
   - Prefer attaching a static CFG via `with_cfg (lbbv.cfg.analyze ...)` so natural loop headers commit as loop headers automatically and `hdrmap` generalizes induction constants cleanly.
   - When running without a CFG (`cfg == nil`), backward jumps should call `loop t` (not `jump t`), and dead scratch slots should be cleared before jumping back.
2. **Version blowup (`for k in m.order do print k end`):**
   Repeated keys like `4|0=10`, `4|0=11`, `4|0=12` indicate an unbounded value leaked into `set_const` without `with_cfg`/`hdrmap` or on a non-header PC. Replace exact values with `want_tag` / `set_tag` or clear before merge points.
3. **Peeking & subroutine inlining (`stats.peeks`, `stats.inlined`, `stats.scrubbed`):**
   - High `stats.scrubbed` means backward liveness is stripping dead constants at block exits cleanly (`with_cfg`).
   - Inside `want_guard(q, classify_fn)`, return `[ tag = ..., fail_cond = op_lt(r, 0) ]` using a plain-Quartz `lbbv.stencil` predicate.
4. **`lbbv.object` health (`Class:stats` / `arena:stats`):**
   - High `plan_fallbacks`: distinct call sequences exceeded `plan_cap` (default 64) — switch high-cardinality constant args from `staged fun` to `lazy fun` or raise `plan_cap`.
   - Unexpected `memo_misses`: check if a helper mutated a string/table field unconditionally (which always bumps `_ver`) or passed a non-scalar reference argument to a parameterized `memo`.

### Golden Rules (Stencils, Translators & `lbbv.object`)

| Rule | Wrong | Right | Why |
|---|---|---|---|
| **1. Pure vs. side-effect stencils** | Wrapping `buf:push x` in `lbbv.stencil` | Use `lbbv.effect` + `exec` for side effects | `lbbv.stencil` executes at Stage 0 when all arguments are constants |
| **2. Preserving lazy `Stamp` order** | Writing `let v = op_top(reg 2); set(2, ...); dispatch v` | Execute `effect` or bind to a register before mutating inputs (`set(tmp, v)` or `ef_pop`) | A `Stamp` reads its `Reg` arguments when stamped (`set`/`dispatch`/`halt`), not when constructed |
| **3. Mutable parameters inside stencils** | `lbbv.stencil fun (p) do p = p + 1; p end` | `lbbv.stencil fun (p0) do var p = p0; p = p + 1; p end` | Quartz function parameters are immutable (`let`); rebind with `var` |
| **4. Wide machines (`nreg > 8`)** | Calling `(m.entry 0)(a0..a11)` through a rest-param wrapper | Use `let run = m.entry_args 0; run [a0..a11]` | QuartzVM rest-params cap at 8 args; `entry_args` loads `g8..g229` directly into arena frame locals |
| **5. `end` vs `endall` inside `fun`** | `fun mk () = lbbv.cap 4: machine 4: ... endall` | `fun mk () = lbbv.cap 4: machine 4: ... end end` | `endall` closes **every** open block including the enclosing `fun` |
| **6. Outer lexical shadowing** | Helper `fun branch(...)` shadowing `machine`'s `branch` | Qualify via `vm.branch(...)` / `vm.set(...)` | Module-scope bindings take precedence over opened `words` (`lib/nes.qz` pattern) |
| **7. `tree.shape_fn` type consistency** | Returning raw `Flow.Skip ()` inside `TStmt` children | Return a typed AST variant (`TStmt.Nop ()`) | `link_stmt` recurses `shape_fn` on branch/loop children |
| **8. `lbbv.object` staged `TM` rules** | `if v == w` / `var tot = 0; for w in ar:col "w"` inside `lbbv.object` | `is_ty`/`tag_of`, `var int tot = 0`, `if p >= len then grow_buf (); nil end` | `lbbv.object` uses `lib/staged.qz` `TM`s where `@eq`/`@if`/`for` emit staged Quartz |
| **9. Main-thread `lbbv.object` building** | Compiling `lbbv.object` classes inside an `actor` | Define/warm `lbbv.object` classes on the main thread | `lbbv.object` compiles staged plans via `@loadstring` (main-thread only) |

### Verification Checklist

Run every machine, parser, AST compiler, activity, or `lbbv.object` system through:

```bash
./quartz my_suite.qz               # Tier-0 JIT
./quartz my_suite.qz show          # Inspect generated code & loop structure
./quartz --tier=interp my_suite.qz # Tier-1 interpreter equivalence
./quartz --gc-audit my_suite.qz    # Poison scope stacks + JIT verifier (`verify_js`)
./quartz --gc-stress my_suite.qz   # Forced frequent GC cycles
./quartz check --no-pe my_suite.qz # Static syntax & type verification
```
