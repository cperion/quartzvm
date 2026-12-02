# The Complete `lbbv/` Course, Feature Atlas & Use Guide

**Everything in [`lbbv/lbbv.qz`](lbbv.qz) ([`lib/lbbv.qz`](../lib/lbbv.qz)) taught progressively from first principles — an 8-lesson hands-on course with real `show ()` walkthroughs, an exhaustive API & feature atlas across all 8 submodules, a layer-selection cookbook, and the Staging Golden Rules.**

> **Companion Map**
> - **This guide ([`lbbv/GUIDE.md`](GUIDE.md))**: Progressive 8-lesson course, full API/feature atlas for `cfg`, `core`, `kit`, `ir`, `peg`, `tree`, `activity`, and `object`, cookbook recipes, and debugging/staging golden rules.
> - **Runnable 8-Chapter Tour ([`examples/lbbv.qz`](../examples/lbbv.qz))**: Self-verifying program exercising every single chapter below (`./quartz examples/lbbv.qz`, or `./quartz examples/lbbv.qz show` to dump generated Quartz versions and SoA plans).
> - **Architecture Handbook ([`lbbv/LBBV.md`](LBBV.md))**: VM design philosophy, CFG/dominators/native-loops/peeking architecture, hot/cold state tradeoffs, `pc` encodings, and host JIT mapping.
> - **Production Reference Engines**: [`examples/mini_lang.qz`](../examples/mini_lang.qz) (single-pass `qpeg` lex -> `lbbv.ir` polymorphic JIT), [`examples/qpeg.qz`](../examples/qpeg.qz) (JSON/calc/log PEGs), [`examples/lazy_object.qz`](../examples/lazy_object.qz) (reactive OOP & SoA arenas), [`lib/forth_jit.qz`](../lib/forth_jit.qz), [`lib/wasm.qz`](../lib/wasm.qz), [`lib/nes.qz`](../lib/nes.qz), [`tests/t114_lbbv_lib.qz`](../tests/t114_lbbv_lib.qz), [`tests/t121_lbbv_pkg.qz`](../tests/t121_lbbv_pkg.qz), [`tests/t122_lbbv_object.qz`](../tests/t122_lbbv_object.qz), [`tests/t126_lbbv_true.qz`](../tests/t126_lbbv_true.qz), [`tests/t127_lbbv_ir.qz`](../tests/t127_lbbv_ir.qz).

---

## Table of Contents

- [Architecture at a Glance](#architecture-at-a-glance)
- [Part I — Progressive Hands-On Course (Lessons 1–8)](#part-i--progressive-hands-on-course-lessons-18)
  - [Lesson 1 — The Mental Model (Two-Stage Execution + Lazy Versioning)](#lesson-1--the-mental-model-two-stage-execution--lazy-versioning)
  - [Lesson 2 — Your First `lbbv.machine n:` (`reg`, `set`, `advance_to`, `m.version`, `show`)](#lesson-2--your-first-lbbvmachine-n)
  - [Lesson 3 — Facts, Lattices & Sound Degradation (`const`, `tag`, `guard`, `sym`, `cap`, `fuse`)](#lesson-3--facts-lattices--sound-degradation)
  - [Lesson 4 — Scaling State Beyond 8 Registers (`host`, Stack Caches, Wide Flat Overflow, `dispatch`, Inline Loops)](#lesson-4--scaling-state-beyond-8-registers)
  - [Lesson 5 — `lbbv.kit`: Speculative Typing & Zero-AST Frontends](#lesson-5--lbbvkit-speculative-typing--zero-ast-frontends)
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
- [Part IV — Debugging, Performance Tuning & Staging Golden Rules](#part-iv--debugging-performance-tuning--staging-golden-rules)

---

## Architecture at a Glance

Every layer in `lbbv/` sits atop [`lib/staged.qz`](../lib/staged.qz) and mirrors QuartzVM's true host LBBV architecture (`vm/jit/`), compiling residual Quartz via `@loadstring` directly to QuartzVM's copy-and-patch x86-64 + AVX2/FMA JIT:

```mermaid
flowchart TB
    S["lib/staged.qz — First-Class Staged Quartz Values (TM), line_count/truncate & build_fn"]
    G["lbbv.cfg (cfg.qz) — Dominators, Natural Loops, Leaders, Backward Liveness"]
    C["lbbv.core (core.qz) — Native for-true Loops, hdrmap, scrub_ctx, SK_PEEK, call_sub/ret_sub, Wide Regs (<=255)"]
    K["lbbv.kit (kit.qz) — SK_PEEK spec.refine, Indirect Tail dispatch, uid, scalar_key"]
    I["lbbv.ir (ir.qz) — Basic-Block IR, Jump-Threading, DSE, Loop-Weighted Regalloc & Copy Coalescing"]
    P["lbbv.peg (peg.qz) — Grammar Algebra, Lowering + CFG, Oracle Interpret, LBBV JIT + scan"]
    T["lbbv.tree (tree.qz) — Flow/Cond Unions, Linker + CFG, walk Oracle & compile JIT"]
    A["lbbv.activity (activity.qz) — Embedded DSL Activities with :extend & Inline Policies"]
    O["lbbv.object (object.qz) — Staged Classes, super/is, Reactive memo Graphs, Typed SoA Arenas"]
    F["lbbv (lbbv.qz / lib/lbbv.qz) — Unified Facade & Policy Spine (cap / fuse / nofuse / with_cfg / noloops / inline_depth / self_inline / tail_hops / inline_budget)"]

    S --> C
    G --> C
    S --> K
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

All high-level layers share **one root policy spine**: wrapping code in `lbbv.cap n:` / `fuse n:` / `nofuse:` / `with_cfg g:` / `noloops:` / `inline_depth n:` / `self_inline n:` propagates policies cleanly, while `lbbv.peg` and `lbbv.tree` (and thus `lbbv.activity`) run `lbbv.cfg.analyze` automatically.

---

## Part I — Progressive Hands-On Course (Lessons 1–8)

### Lesson 1 — The Mental Model (Two-Stage Execution + Lazy Versioning)

Conventional JITs build custom IRs, custom register allocators, and custom assemblers inside an opaque engine. `lbbv/` achieves native speed through two clean, composable abstractions:

1. **Value-level staging (`lib/staged.qz`):**
   Values inside an LBBV translator are either **Stage-0 Quartz scalars** (`int`, `dbl`, `bool`, `str`, `nil`) or **staged `TM` handles** referencing generated Quartz SSA expressions (`reg 0 + 1`). Stage-0 arithmetic folds at compile time (`2 + 3 -> 5` with zero emitted code); `TM` operations emit residual Quartz (`let v1 = g2 + g3`).
2. **Control-flow lazy versioning (`lbbv/core.qz`):**
   Execution splits into small closures `blk(g0, ..., gN)`, keyed by `(pc, context)`:
   ```mermaid
   flowchart LR
       E["Jump to (tpc, tx)"] -->|"k == self_key"| L["blk(...)<br/>TAILCALL self-loop"]
       E -->|"versions[k] != nil"| D["X0(...)<br/>Direct link"]
       E -->|"versions[k] == nil"| S["X0.f(...)<br/>One-shot stub: compile -> patch cell -> jump"]
   ```
   - On arrival at an uncompiled `(pc, context)` edge, the stub cell compiles the target version lazily, overwrites `cell.f`, and tail-calls it — **every subsequent execution calls the compiled target directly** with zero dispatch overhead and zero profiling counters.
   - Sequential (`advance ()`) and eligible forward (`jump t`) edges translate **inline** into the same closure up to `fuse` blocks (`16` by default).
   - A backward jump resolving to `self_key` emits `blk(...)`, giving a register-pinned native loop (`g0..g7` in `r0..r7`).

---

### Lesson 2 — Your First `lbbv.machine n:` (and Static CFG Loops)

Inside `lbbv.machine n: ... end`, your block body runs once per instruction being compiled into the active version. All translator verbs (`pc`, `entry_pc`, `at_entry`, `vm`, `reg`, `set`, `set_const`, `sym`, `branch`, `jump`, `exit`, `advance`, `advance_to`, `halt`) are opened automatically — no lambda wrapper and no string concatenation.

When you also supply static control-flow info via `lbbv.cfg.analyze [...]` + `with_cfg cfg:`:
- **No manual `sym (value r)` workaround is needed on induction variables:** write plain `set(r, reg r + k)` — `hdrmap` keeps loop-invariant constants across back-edges (`scale = 5`) and widens changed induction constants (`k = 1 -> 2 -> ...`) to their proven type tag (`"int"` / `"dbl"`).
- **Natural loop headers (`leader == 2`) compile into real `for true do ... end` loops** with `var rK = gK` SSA-phi updates, `let rK = gK` loop invariants, and direct `return` exits — exposing guest loops to QuartzVM's host AVX2+FMA loop vectorizer.
- **Dead register facts are scrubbed automatically** along block edges (`scrub_ctx`).

```quartz
import lbbv.lbbv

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
      fun Jgt(a, b, t) = branch(reg a > reg b, t); advance () end
      fun MulAdd(d, a, b) = set(d, reg d + reg a * reg b); advance () end
      fun AddI(r, k) = set(r, reg r + k); advance () end   -- plain `reg r + k`!
      fun Jmp t = jump t
      fun Halt r = halt (reg r)
    end
  end
end

let run = m.entry 0
print (run(100, 3, 0, 0))   -- 15150
```

#### Reading `m.show ()`: What LBBV Actually Compiled

Calling `m.show ()` on [`examples/lbbv.qz`](../examples/lbbv.qz) Chapter 1 prints the exact compiled Quartz closures:

```quartz
── version 0 ──                    -- pc 0..1 known consts passed cleanly into peeled first iteration
fun blk(g0, g1, g2, g3) =
  X0.f(g0, g1, 0, 1)
end

── version 2|2=0|3=1 ──            -- Peeled first iteration (acc=0, k=1) exits into 2|3:int / generic loop
fun blk(g0, g1, g2, g3) =
    if 1 > g0 then return X0.f(g0, g1, 0, 1) end
    let v1 = 0 + 1 * g1
    return X1.f(g0, g1, v1, 2)
end

── version 2 ──                    -- Native Quartz `for true do` loop (`r2`, `r3` in hardware regs)!
fun blk(g0, g1, g2, g3) =
  var r2 = g2
  var r3 = g3
  for true do
    if r3 > g0 then return X0.f(g0, g1, r2, r3) end
    let v1 = r2 + r3 * g1
    let v2 = r3 + 1
    r2 = v1
    r3 = v2
  end
end

── version 7 ──
fun blk(g0, g1, g2, g3) =
  g2
end
```

And with a pre-seeded constant context (`scale = 5`) via `m.version(0, ctx_scale5)`, `hdrmap` keeps `g1 = 5` invariant across the back-edge into a dedicated constant-folded native loop (`2|1:int` where `* 5` folds via `1=5` specialization in the peeled/inlined entry, while `r3` is scrubbed at exit `7`):
- Always check `m.stats.native_loops` and `m.stats.scrubbed` alongside `m.stats.self_loops`.

#### Sizing `n`: Use the Smallest Comfortable `n`

QuartzVM pins 8 registers (`r0..r7`) shared by **parameters AND temporaries** (`let v1 = ...`). Declaring `machine 8` for a 4-variable loop wastes 4 ABI parameters and starves temporaries; once live values + temps exceed 8, the front end moves locals to frame memory. Always size `machine n` to what the guest uses (e.g., [`examples/mini_lang.qz`](../examples/mini_lang.qz) computes exact variable count dynamically before building the machine).

---

### Lesson 3 — Facts, Lattices & Sound Degradation

Each register slot in a context carries one of three states:
- **Constant:** `set_const(r, v)` (keyed `|r=v`, also sets `infer_tag v`),
- **Tag:** `set_tag(r, t)` or `set_as(r, t, v)` (keyed `|r:t`),
- **Unknown:** `clear r` (omitted from the key).

> **The Sound Degradation Rule:** Once a `pc` hits `cap` compiled versions, `lbbv.core` routes arrivals to `ctx ()` (every register `unknown`). **Every fact (`const` or `tag`) must be a sound refinement of `unknown`** — dropping any fact to `nil` must yield slower, more general code with **identical behavior**. Mandatory structural invariants (stack cache depth, lexer state) belong in `pc`, never in context facts.

#### `guard` vs. `branch` / `branch_as` vs. `ret_if`

| Construct | Splits block? | Intended Use | Context Refinement |
|---|---|---|---|
| `guard(test, cold_pc) refine` | **No** (`advance ()` stays in current block, zero `fuse` cost) | Type checks, bounds checks, non-zero divisors | `refine tx` updates only the cold arm's copy |
| `branch(test, target)` | **Yes** (`flow.branched = true`) | Runtime control split; keep fall-through facts as-is | Unchanged on taken arm |
| `branch_as(test, target) refine` | **Yes** (`flow.branched = true`) | Runtime split where taken arm learns/clears facts | `refine tx` updates taken arm (`tx.clear`, `tx.set_tag`, `tx.set_const`) |
| `ret_if(test, expr)` | Emits `if test then <expr> else` | Direct early-return fast path without jumping to another PC | No continuation needed |

Look at [`examples/lbbv.qz`](../examples/lbbv.qz) Chapter 2a:

```quartz
if pc == 0 then
  guard(reg 0 == 0, 99) (fun tx do tx.set_const(0, 0) end)
  set_tag(0, "nz")          -- `guard` did NOT split the block: `"nz"` flows directly into pc 1!
  advance ()
else if pc == 1 then
  if tag 0 != "nz" then branch(reg 0 == 0, 99) end
  set(2, reg 1 / reg 0)     -- zero runtime divisor check emitted on specialized block!
  halt (reg 2)
end end
```

#### Trap-Avoidance & Convergence Techniques

1. **With `with_cfg` (`lbbv.cfg.analyze`):** `hdrmap` + `scrub_ctx` automatically generalize changed induction constants on back-edges (`i = 0, 1, 2...` -> `i:int`), keep loop-invariant constants, scrub dead registers along edges, and emit structured `for true do ... end` loops with cycle-safe parallel updates and intra-loop `if/else` diamonds!
2. **Without a CFG (`cfg == nil`):** Never let `0, 1, 2, ...` enter a back-edge as `const` — demote initial values with `sym (value i)` before incrementing, use `exit t` on backward jumps, and clear scratch slots (`clear r`) before jumping to a shared merge/failure PC.

#### Policies: `cap`, `fuse`, `nofuse`, `with_cfg`, `noloops`, `inline_depth`, `self_inline`

```quartz
-- Top-level / trailing spine (`endall` closes all open policy + machine blocks):
let m = lbbv.cap 4: fuse 8: with_cfg my_cfg: inline_depth 4: machine 4: ... endall

-- Inside a `fun`, ALWAYS close each nested block with `end` (`endall` would close the `fun` too!):
fun make_m(c, f, g) =
  lbbv.cap c: fuse f: with_cfg g: machine 4: ... end end end end
end
```

---

### Lesson 4 — Scaling State Beyond 8 Registers

#### 1. Cold State & Private Scratch Buffers (`host v`)

Large buffers (`grow.i32`, `grow.f64`, `grow.val`), tables, side-channel output boxes, and helper functions live in per-machine private closures and enter staged blocks via `host v`:

```quartz
let log_nz = grow.i32 0
-- Inside machine:
let h1 = host log_nz
let h2 = host log_nz      -- automatically deduplicated to the SAME H0 variable!
h1:push 1
h2:push 2
```

#### 2. Zero-Code Virtual Stack Caches (`move` / `swap` + Product `pc`)

Stack shuffles inside a fixed register window emit **zero runtime code** by renaming SSA names & facts in place:

```quartz
if pc == 0 then swap(0, 1); advance ()         -- zero emitted code!
else if pc == 1 then set(0, reg 0 - reg 1); advance ()
else if pc == 2 then move(1, 0); advance ()    -- zero emitted code!
else halt (reg 0 + reg 1) end end end
```

Pair this with a product `pc` (`(ip << 8) | (dc << 4) | rc`, as in [`lib/forth_jit.qz`](../lib/forth_jit.qz)) so spill/refill boundaries are statically known from `pc`.

#### 3. Wide Flat Registers (`lbbv.machine n:` for `9..255`)

No currying is needed: `lbbv.machine n` accepts up to **255 flat registers**. Past 7 arguments, Quartz keeps `g0..g6` pinned in `r0..r6` and passes `g7..` in one hidden record chunked 8 fields wide (`[_n = count, _0.._6, _r]`), read in place with zero unpacking and kept virtual (`VK_OBJ`) by the JIT — giving **zero allocation across self-tail loops** and clean flat call / spread ergonomics (`entry(args...)`):

```quartz
-- 12 flat registers: put hottest loop-carried state in `g0..g6` (`r0..r6`),
-- while `g7..g11` travel in a virtualized 8-field overflow chunk.
let m = lbbv.machine 12:
  let cur = pc
  if cur == 0 then
    branch(reg 1 >= reg 0, 2)
    set(2, reg 2 + (reg 3 + reg 4 + reg 5 + reg 6 + reg 7 + reg 8 + reg 9) * reg 1 + reg 11)
    set(1, reg 1 + 1)
    exit 0
  else
    halt (reg 2 * reg 10 + reg 11)
  end
end

let r1 = (m.entry 0)(5, 0, 0, 1, 1, 1, 1, 1, 1, 1, 3, 2)   -- 242
let wide_args = [5, 0, 0, 1, 1, 1, 1, 1, 1, 1, 3, 2]
let r2 = (m.entry 0)(wide_args...)                           -- 242
```

Actual Quartz generated by `m.show ()`:
```quartz
── version 0 ──
fun blk(g0, g1, g2, g3, g4, g5, g6, g7, g8, g9, g10, g11) =
  if g1 >= g0 then X0.f(g0, g1, g2, g3, g4, g5, g6, g7, g8, g9, g10, g11) else
  let v1 = g2 + (g3 + g4 + g5 + g6 + g7 + g8 + g9) * g1 + g11
  let v2 = g1 + 1
  blk(g0, v2, v1, g3, g4, g5, g6, g7, g8, g9, g10, g11)
  end
end
```

Notice the placement rule: put the 7 hottest variables/registers in `g0..g6` so they stay in hardware registers, and note that rest-parameter functions (`fun f(args...)`) still cap at `<= 8` args at their own call site (call `m.entry pc` directly for `9..255` args).

#### 4. Indirect Tail-Call Dispatch (`lbbv.kit.dispatch`), `call_fn` & Inline Staged Loops

- **`lbbv.kit.dispatch(n_pcs, nreg)`:** Works up to `nreg <= 254`. For computed jumps (`RET`, `br_table`, dynamic `Fail`), bind `disp:bind mach` and end handlers with `disp:emit_tail(vm, target_pc_tm, [arg0, ..., argN])`. Both arms (cached `D[tpc]` fast path and lazy compiler slow path) execute in strict tail position (`TAILCALL`).
- **8+ argument calls (`call_fn`):** QuartzVM's `@call` metamethod accepts at most 7 user args (`self` + 7 = 8); use `call_fn(callee_tm, args_grow)` (`staged.call`) inside translators for arbitrary argument counts (up to 255).
- **Inline staged `for` kernels:** Tight byte/array scans inside one opcode shouldn't bounce through LBBV exits per element. Use `lbbv.core`'s re-exported staged types/loops (`int`, `dbl`, `bool`, `str`, `range`, `down`, `forever`):
  ```quartz
  var int p = reg 1
  var int acc = 0
  let s = reg 0
  for p < s.len and hs(s[p]) do
    acc = acc * 10 + (s[p] - 48)
    p = p + 1
  end
  halt acc
  ```

*(See Chapter 2 & Chapter 3 of [`examples/lbbv.qz`](../examples/lbbv.qz).)*

---

### Lesson 5 — `lbbv.kit`, `SK_PEEK` Peeking, Subroutine Inlining & Zero-AST Frontends

#### 1. Speculative Typing via `SK_PEEK` (`spec.refine`, `want_tag`, `want_guard`)

When compiling dynamically typed guest languages (`int`, `dbl`, `str`, ...), `lbbv.kit.spec.refine(vm, r, ladder)` automatically uses **true `SK_PEEK` runtime peeking (`want_tag r`)**:
- The very first version defers to a one-shot `P0` peek stub, captures the actual runtime register values `(g0..gN)`, and emits **ONE direct guard** (`if not g0 is str then return P0.f(...) end`) for the type actually seen at runtime — **zero `!0`/`!1` ladder miss versions**!
- Under `cap 1` or once `count_of pc >= CAP`, it routes cleanly to a cached `generic_versions` specialization (`"dyn"`), never deferring again.

```quartz
let spec = lbbv.kit.spec
let ta = spec.refine(vm, r0, spec.VAL)   -- SK_PEEK observes runtime type; emits single direct guard!
let ts = spec.refine(vm, r1, spec.VAL)
if ta == nil or ts == nil then
  advance ()                             -- truncated cleanly to `P0.f(...)` on defer!
else if ta == "str" or ts == "str" then
  spec.store(vm, r0, reg r0 .. reg r1)
...
```

For custom runtime predicates (tags, array bounds, sign/parity checks), use `want_guard(q, classify_fn)`:

```quartz
let tg = want_guard(0, fun (v, r) do
  if v >= 0 then [ tag = "nonneg", fail_cond = r < 0 ]
  else [ tag = "neg", fail_cond = r >= 0 ] end
end)
```

*(Golden rule inside `want_guard`: never bind `r < 0` with `let` or test `fail_cond != nil` — `TM.@let` / `TM.@ne` would intercept! Return `[ tag = ..., fail_cond = r < 0 ]` directly.)*

#### 2. Guest Subroutine Inlining (`call_sub` / `tail_sub` / `ret_sub` / `drain_istack`)

Propagate caller constants and tags across nested guest subroutine calls with zero call/return overhead — aligned at ~half of QuartzVM's main JIT caps (`lbbv.DEFAULTS`: `inline_depth = 4`, `self_inline = 2`, `tail_hops = 2`, `inline_budget = 256`):
- `call_sub(target_pc, ret_pc)` pushes `(target_pc, ret_pc)` onto the compile-time `istack` and returns `true` (`false` if `inline_depth`, `self_inline`, `inline_budget`, or `cap` is reached).
- `tail_sub(target_pc)` tail-transfers within the top inlined frame without growing `idepth ()` (converting self tail-recursion on `target_pc` into a loop, and capping mutual tail chains at `tail_hops`).
- `ret_sub ()` pops the top inlined frame and jumps back to `ret_pc`.
- `drain_istack ()` materializes any outer virtual frames onto the guest runtime stack if an inner call hits an inline cap and falls back to `lbbv.kit.dispatch`.

#### Zero-AST Frontends ([`examples/mini_lang.qz`](../examples/mini_lang.qz))

Pair `spec.refine` with **`pc` = source byte offset**: lex one token at `pc` inside the translator, skip inactive `{ ... }` blocks statically when `is_sym` proves a constant branch condition false, and cache close-brace return/loop edges in a `close_target` map. Dead branches are never even parsed or compiled!

*(See Chapter 4 of [`examples/lbbv.qz`](../examples/lbbv.qz) and [`examples/mini_lang.qz`](../examples/mini_lang.qz).)*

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
let cond = lbbv.cond
let expr = lbbv.expr

lbbv.activity Calc 4 = def
  R_ACC = 0                                               -- plain register constants allowed!
  fun set_k(r, k)      = do set_const(r, k) end           -- returns Step translator fn
  fun add_mul(d, a, b) = do set(d, reg d + reg a * reg b) end
  fun is_even r        = cond do Cond.Expr ((reg r % 2) == 0) end
  fun res_plus(r, k)   = expr do reg r + k end
end

let CalcExt = (Calc:extend (def
  fun sub_k(r, k) = do set(r, reg r - k) end
end)):cap 4:fuse 8

let prog = CalcExt:
  set_k(R_ACC, 0)
  for_range(1, 3):             -- structured 0..reg 3-1 loop with auto-`sym` counter & `refine`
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
| `lbbv.ir.compile(prog, h)` | `h = [ emit_op, emit_cond, emit_ret, on_entry? ]` -> `CompiledIR` | Callable `@call(args...)`, `:call_args(args)`, `.nreg`, `.cfg`, `.ir_stats`, `.stats`, `.show ()`; policy verbs: `cap`, `fuse`, `nofuse`, `noloops` |

---

### 1. Unified Root Facade (`lbbv` / `lbbv/lbbv.qz`)

Import via `import lbbv.lbbv` (or `import lib.lbbv`). `lbbv.DEFAULTS` sets budgets to roughly half of QuartzVM's host JIT ([vm/jit/ctx.qz](../vm/jit/ctx.qz)): `cap = 128` (vs `255`), `fuse = 16`, `inline_depth = 4` (vs `8`), `self_inline = 2` (vs `4`), `tail_hops = 2` (vs `4`), `inline_budget = 256` (vs `512`), `batch = 32`, `plan_cap = 64`. `lbbv.cap` / `fuse` / `nofuse` propagate across all builders; `with_cfg` / `noloops` / `inline_depth` / `self_inline` / `tail_hops` / `inline_budget` propagate into `lbbv.machine`.

| Symbol | Kind | Default / Behavior | Notes |
|---|---|---|---|
| `lbbv.DEFAULTS` | Record | `[ cap = 128, fuse = 16, inline_depth = 4, self_inline = 2, tail_hops = 2, inline_budget = 256, batch = 32, plan_cap = 64 ]` | Coherent ~1/2 host-JIT budget baseline across all `lbbv/` modules |
| `lbbv.cap (n: int): ...` | Policy verb | Propagates `cap = n` (`n >= 1`, default `128`) | Bounds specialized versions per PC / method |
| `lbbv.fuse (n: int): ...` | Policy verb | Propagates `fuse = n` (default `16`) | Max inline-fused successor blocks (`0` = no fusion) |
| `lbbv.nofuse: ...` | Policy verb | Shorthand for `fuse 0` | Forces exit stubs across every block boundary |
| `lbbv.with_cfg g: ...` | Policy verb | Attaches `lbbv.cfg` analysis `g` to `machine` | Enables native `for true do` loops, `hdrmap`, and liveness scrubbing |
| `lbbv.noloops: ...` | Policy verb | Sets `loops = false` on `machine` | Keeps CFG `hdrmap` & liveness scrubbing while compiling tail-call blocks |
| `lbbv.inline_depth (n: int): ...` | Policy verb | Sets max `call_sub` depth (default `4`) | `0` disables `call_sub` inlining cleanly |
| `lbbv.self_inline (n: int): ...` | Policy verb | Sets max recursive `call_sub` copies (default `2`) | Counts callee `target` PCs on `itargets` |
| `lbbv.tail_hops (n: int): ...` | Policy verb | Sets max `tail_sub` hops per frame (default `2`) | Bounds mutual tail chains without growing `idepth ()` |
| `lbbv.inline_budget (n: int): ...` | Policy verb | Sets max inlined instructions per version (default `256`) | Bounds cumulative guest ins translated while `idepth () > 0` |
| `lbbv.cfg` | Module | `lbbv/cfg.qz` | Static CFG, dominators, natural loops, liveness analyzer |
| `lbbv.machine` | Activity (`core`) | Module default `cap = 128, fuse = 16, inline_depth = 4, self_inline = 2, tail_hops = 2, inline_budget = 256` | Flat `nreg` (`1..255`: `1..8` in regs, `9..255` via virtualized overflow chunks) |
| `lbbv.core` / `lbbv.kit` | Modules | Direct exports | Core versioning engine & shared VM building blocks |
| `lbbv.ir` | Module | Policy-bound `lbbv/ir.qz` (`cap = 128, fuse = 16`, auto-CFG + regalloc) | `builder`, `compile`, `cap`, `fuse`, `nofuse`, `noloops` |
| `lbbv.peg` | Module | Policy-bound `lbbv/peg.qz` (`cap = 128, fuse = 16`, auto-CFG) | `grammar`, `patterns`, `lower`, `interpret`, `compile`, `.cfg` |
| `lbbv.tree` | Module | Policy-bound `lbbv/tree.qz` (`cap = 128, fuse = 16`, auto-CFG) | `Flow`, `Cond`, `record`, `link`, `walk`, `compile`, `.cfg` |
| `lbbv.activity` | Builder fn | Policy-bound (`cap = 128, fuse = 16`, auto-CFG via `tree`) | `lbbv.activity Name nreg = def ... end` |
| `lbbv.object` | Activity/Builder | Policy-bound (`cap = 128, fuse = 16, batch = 32, plan_cap = 64`) | `lbbv.object Name = do ... end` or `def ... end` |
| `lbbv.cond` / `lbbv.expr` | Helpers | Shortcuts to `lbbv.tree.cond` / `.expr` | Tag condition & return handlers in `tree` / `activity` |
| `lbbv.lazy` / `staged` / `query` / `memo` / `proc` / `is_ty` / `tag_of` | Shortcuts | Forwarded from policy-bound `lbbv.object` | Declarative `def ... end` classes & type predicates |

---

### 2. Core LBBV Engine (`lbbv.core` / `lbbv/core.qz`)

#### Policies & Machine Handle

- **Policies:** `lbbv.core.cap n:` (`n >= 1`, default `128`), `fuse n:` (default `16`), `nofuse:`, `with_cfg cfg:` (default `nil`), `noloops:`, `inline_depth n:` (default `4`), `self_inline n:` (default `2`), `tail_hops n:` (default `2`), `inline_budget n:` (default `256`), `machine nreg:`.
- **`nreg`:** integer `1..255` -> flat `fun blk(g0..g{n-1})` (`g0..g6` pinned in `r0..r6`; `g7+` in virtualized 8-field overflow chunks).
- **Returned machine record:**
  - `entry(pc)` -> entry closure for `(pc, empty_ctx)`.
  - `version(pc, ctx)` -> lookup or compile closure for `(pc, ctx)`.
  - `ctx ()` -> `[ known = grow.i32 nreg, val = grow.val nreg, tag = grow.val nreg, istack = grow.i32 0, itargets = grow.i32 0, ihops = grow.i32 0 ]`.
  - `cfg` -> attached `lbbv.cfg` analysis (or `nil`).
  - `stats` -> `[ versions, exits, linked, self_loops, native_loops, fused, peeks, inlined, scrubbed, bytes ]`.
  - `sources` -> map `key -> generated Quartz source string`.
  - `order` -> `grow` of version keys in creation order.
  - `show ()` -> prints every version key and source.

#### Complete Translator Vocabulary (Inside `machine ...: ... end`)

| Category | Symbols | Exact Semantics |
|---|---|---|
| **Position & Meta** | `pc`, `entry_pc`, `at_entry`, `vm`, `self_fn` | Current PC; version entry PC; `true` only on first ins of version; opened `words` table; staged `TM` `"blk"` |
| **Read & SSA** | `reg r`, `reg_id r` | Stage-0 scalar if `known r`, else staged `TM` (`name[r]`, `tag[r]`); `nil` if known else current SSA variable string |
| **Write** | `set(r, v)`, `set_as(r, t, v)` | Scalar `v` -> `set_const(r, v)`; staged `TM` -> emits `let vN = v` (`set` clears tag; `set_as` sets tag `t`) |
| **Facts** | `known r`, `value r`, `set_const(r, v)` | Test constantness; read constant; record constant and `infer_tag v` (`nil`/`bool`/`int`/`dbl`/`str`) |
| **Tags & Caps** | `has_tag r`, `tag r`, `set_tag(r, t)`, `clear r`, `capped ()` | Query/set/clear string tag; `set_tag` clears `known` if constant's inferred tag disagrees; `true` if capped |
| **Aliasing** | `move(dst, src)`, `swap(a, b)` | Copy or exchange SSA variable name, `known`, `val`, `tag`, and peek validity with zero emitted instructions |
| **Runtime Peeking (`SK_PEEK`)** | `peek r`, `want_tag r`, `want_guard(r, fn)` | Inspect live runtime value via shared per-ins `P<k>` peek stub (`peek` -> `[ok, val]`; `want_tag` emits ONE direct `is T` guard; `want_guard` emits custom `fail_cond` guard). Returns `nil` when truncated/deferred |
| **Subroutine Inlining** | `call_sub(t, ret)`, `tail_sub t`, `ret_sub ()`, `idepth ()`, `drain_istack ()` | Push/tail-hop/pop compile-time frames (bounded by `inline_depth` 4, `self_inline` 2, `tail_hops` 2, `inline_budget` 256) carrying facts across guest calls; `drain_istack ()` materializes outer frames when falling back |
| **Lifting & `TM`** | `host v`, `sym v`, `is_sym v`, `same_sym(a, b)`, `sym_code v`, `call_fn(callee, args)` | Deduped host slot (`grow`, plain `table`, `fn` share `H`-slot); demote scalar to `TM`; `TM` inspection; `staged.call` |
| **Staged Forms** | `int`, `dbl`, `bool`, `str`, `val`, `range`, `down`, `forever`, `is_ty`, `is_ty_rt`, `tag_of`, `gpush`, `gpop` | Forwarded from `lib/staged.qz` for inline `var int p = ...` loops & runtime checks |
| **Conditionals** | `branch(test, t)`, `branch_as(test, t) fn`, `guard(test, t) fn`, `ret_if(test, expr)` | Inside natural loop regions, intra-loop branches emit structured `if ... then ... else ... end` diamonds and exits emit `return ...`; outside loops, emit tail-call arms |
| **Terminators** | `advance ()`, `advance_to t`, `jump t`, `exit t`, `loop t`, `halt expr` | Continue `pc + 1`; continue `t`; jump (fuses or loops to `for true do` back-edge); forced non-fusing exit stub/link; dynamic loop header + `hdrmap` back-edge generalization; return `expr` |

---

### 3. Shared VM Building Blocks (`lbbv.kit` / `lbbv/kit.qz`)

| Symbol | Signature / Behavior | Notes |
|---|---|---|
| `kit.uid ()` | `:next(prefix: str): str` | Counter box safe inside `lbbv.machine` blocks (`"v1"`, `"v2"`, ...) |
| `kit.call(fn, args: grow)` | `fn(args[0], ...)` | Fast unrolled dispatch for 0..8 args, fallback `fn(args...)` |
| `kit.scalar_key v` | `"nil"`, `"T"`/`"F"`, `"<len>:<str>"`, `str v`, or `nil` | Injective cache key for scalars; `nil` for reference values |
| `kit.spec.NUM` / `VAL` | `["int", "dbl"]` / `["int", "dbl", "str"]` | Standard speculative tag ladders |
| `kit.spec.quote s` / `lit v` | `: str` | Escaped string literal / scalar literal formatter |
| `kit.spec.tag_of v` / `is_num t` | `staged.tag_of v` / `t == "int" or t == "dbl"` | Tag inspection helpers |
| `kit.spec.store(w, r, v)` | — | Scalar -> `w.set_const`; tagged `TM` -> `w.set_as`; untagged `TM` -> `w.set` |
| `kit.spec.refine(w, r, ladder)` | -> tag string, `nil`, or `"dyn"` | Uses true `SK_PEEK` (`w.want_tag r`) when available (emitting one direct runtime guard on the observed type; `nil` truncates cleanly to defer stub); falls back to guard ladder if `want_tag == nil` |
| `kit.dispatch(n_pcs, nreg)` | `:bind(mach)`, `:emit_tail(w, tpc, arg_vals)` | Lazy indirect tail-call table (`nreg` `1..254`); both fast & slow paths run in tail position |

---

### 4. LPeg-Style PEG Engine (`lbbv.peg` / `lbbv/peg.qz`)

| Category | Exports / Methods | Notes |
|---|---|---|
| **Policies** | `cap` (128), `fuse` (16), `nofuse` | Stack before `compile` |
| **Outcome** | `Match.Ok(end_pos: int, val)`, `Match.Fail()` | Returned by `parse`, `parse_at`, `interpret`, `interpret_at` |
| **`Pat` Operators** | `a * b`, `a + b`, `a - b`, `-a`, `~a`, `a / fn`, `a ^ n` | Seq, Alt, Diff, Not (`-`), And (`~`), Map (`/`), Repetition (`n >= 0` at least, `n < 0` at most). Auto-coerces strings, ints (`0`, `+n`, `-n`), bools |
| **`Pat` Quantifiers** | `:star`, `:plus`, `:opt`, `:times n`, `:at_least n`, `:at_most n`, `:sep_by sep`, `:between(open, close)` | Subject-first methods |
| **`Pat` Captures** | `:capture`, `:collect`, `:group`, `:map fn`, `:as v`, `:fold fn`, `:fold_from(init_fn, step_fn)` | Zero-alloc capture log evaluated post-match |
| **`peg.patterns`** | `text`, `chars`, `range(lo, hi)`, `ranges("az", ...)`, `any`, `any_n`, `eof`, `empty`, `fail`, `behind`, `position`, `constant`, `capture`, `collect`, `group`, `opt`, `star`, `plus`, `not_p`, `and_p`, `fold`, `fold_from` | Stateless vocab suitable for `let ..lbbv.peg.patterns in ... end` |
| **`peg.grammar:`** | `rule pat`, `forward ()`, `define(target, pat)`, `start(target)` (+ all `patterns` verbs) | Supports Quartz declaration sugar (`rule name = pat`, `forward name = ()`) |
| **Lower & Oracle** | `lower(pat_or_prog) -> Program` (`code`, `rule_addrs`, `:disasm`), `interpret(pat, s)`, `interpret_at(pat, s, pos)`, `compile(pat_or_prog)` | Fuses `Str`, analyzes `Set`/`Span` shapes, lifts `TestChar`/`TestSet`/`TestAny`, threads jumps & tail-calls |
| **`Compiled` Handle** | `:parse(s)`, `:parse_at(s, pos)`, `:matches(s)`, `:scan(s)`, `:scan_from(s, pos)`, `:show`, `:disasm`, `.program`, `.cfg`, `.stats`, `.sources`, `.order` | `scan`/`scan_from` return zero-alloc `@iter` stream with FIRST-set prefilter loop; compiles with automatic `lbbv.cfg.analyze` CFG |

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
| `compile(nreg, root, handlers)` | Policy-aware (`cap` 128, `fuse` 16, `nofuse`), `[ shape, emit_step, emit_cond, emit_ret, on_halt? ]` -> `Compiled` (`@call`, `.run`, `.cfg`, `.stats`, `.sources`, `.order`, `.show`, `.linked`); attaches auto-analyzed `lbbv.cfg` |

---

### 6. LBBV-Backed Activities (`lbbv.activity` / `lbbv/activity.qz`)

| Symbol / Method | Behavior |
|---|---|
| `lbbv.activity Name nreg = def ... end` | Creates `Activity` (`nreg` `1..255`; default `cap = 128, fuse = 16`). Verbs returning `fun w do ... end` emit `Flow.Step`; `cond`/`expr` wrap `CondFn`/`ExprFn`; plain values act as constants |
| `Name: body end` (`@call`) | Records structured block via `lbbv.tree.record` (inheriting `when_`, `if_`, `while_`, `loop_`, `for_range`, `break_`, `continue_`, `ret`, `ret_expr`) & compiles via `lbbv.tree.compile` -> `Compiled` |
| `Name:cap n`, `:fuse n`, `:nofuse` | Returns derived `Activity` with updated policy |
| `Name:extend extra_handlers` | Merges handler tables (`[ ..self._handlers, ..extra_handlers ]`) |
| `cond`, `expr`, `make_with(cfg)` | Re-exported wrappers & policy-bound constructor |

---

### 7. Staged Objects, Reactive Graphs & SoA Arenas (`lbbv.object` / `lbbv/object.qz`)

| Target | Members & Notes |
|---|---|
| **Declaration Forms** | `lbbv.object Name = do fields [...]; field name = val; lazy/staged/query/memo/proc fun ... end` **or** `lbbv.object Name = def fields = [...]; m = lbbv.lazy (...) end` |
| **Policy Vocab** | `cap` (128), `fuse` (16), `nofuse`, `batch` (32), `plan_cap` (64), `define`, `object`, `make_with` |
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
| **Custom bytecode / hardware CPU VM** (`<= 8` hot regs) | `lbbv.machine n:` + `lbbv.kit` | Minimal `n`, `const`/`tag`, `guard` vs `branch_as`, `exit` on back-edges | [`examples/lbbv.qz`](../examples/lbbv.qz), [`lib/nes.qz`](../lib/nes.qz), [`lib/wasm.qz`](../lib/wasm.qz) |
| **Stack VM** (`Forth`, JVM, postfix VM) | `lbbv.machine 8:` + product `pc` | Top `k` cache in `g0..g5`, depth encoded in `pc`, zero-code `move`/`swap` | [`lib/forth_jit.qz`](../lib/forth_jit.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 2b |
| **VM needing `9..255` registers** | `lbbv.machine n:` (`1..255`) | Put hottest 7 regs in `g0..g6`; `g7..` stay virtualized in 8-field chunks | [`examples/mini_lang.qz`](../examples/mini_lang.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 3 |
| **Indirect calls / returns / `br_table`** | `lbbv.kit.dispatch(n_pcs, nreg)` | Phantom `R_RET` fast path + lazy tail-call table slow path | [`lbbv/peg.qz`](peg.qz), [`tests/t121_lbbv_pkg.qz`](../tests/t121_lbbv_pkg.qz) |
| **Language compiler via `qpeg` -> RD/Pratt -> BB IR** | `lbbv.peg` + `lbbv.ir` (`with_cfg` + `spec.refine`) | One-pass lex, lower direct to `lbbv.ir`, pack hot vars in `g0..g6` | [`examples/mini_lang.qz`](../examples/mini_lang.qz), [`tests/t127_lbbv_ir.qz`](../tests/t127_lbbv_ir.qz) |
| **Parser, protocol decoder, log extractor** | `lbbv.peg` | Composable grammars, `:fold`/`:group`, `interpret` oracle, `pat:scan` | [`examples/qpeg.qz`](../examples/qpeg.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 5 |
| **Compiler for an existing AST `union`** | `lbbv.tree` (`walk` + `compile`) | Shared `shape_fn` between reference walker and LBBV JIT | [`tests/t121_lbbv_pkg.qz`](../tests/t121_lbbv_pkg.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 6 |
| **Embedded Quartz block DSL** (`MyDSL: ... end`) | `lbbv.activity` | Handler table IS the DSL vocab; `:extend` + `for_range`/`when_` | [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 7 |
| **Wide domain model, UI/spreadsheet graph** | `lbbv.object` (`lazy`, `memo`, `query`, `super`) | Any field count; automatic read/write tracking; pull reactivity | [`examples/lazy_object.qz`](../examples/lazy_object.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 8 |
| **10,000+ records & numeric pipelines** | `Class:arena ()` (`lbbv.object`) | 90° SoA `grow.i32`/`grow.f64`, fused column loops, AVX2 loops | [`examples/lazy_object.qz`](../examples/lazy_object.qz), [`examples/lbbv.qz`](../examples/lbbv.qz) Ch. 8b |

### Cookbook Recipes

#### Recipe 1: Differential Oracle + Boundary Policy Harness

Always parameterize your compiler by policy so tests exercise **all three policy corners** against your interpreter oracle:

```quartz
fun check_prog(prog, args, expected) =
  let interp = run_interpreter(prog, args)
  let jit_def = compile_with(6, 16, prog)
  let jit_cap1 = compile_with(1, 16, prog)     -- forces every generic ctx fallback!
  let jit_nof = compile_with(6, 0, prog)       -- forces exit stubs across all edges!
  assert_eq(interp, expected)
  assert_eq(jit_def(args...), expected)
  assert_eq(jit_cap1(args...), expected)
  assert_eq(jit_nof(args...), expected)
end
```

*(Note: inside `compile_with(cap_n, fuse_n, prog)`, write `lbbv.cap cap_n: fuse fuse_n: machine ... end end end` with explicit `end`s, not `endall`.)*

#### Recipe 2: Zero-Cost Parser + Pull Extractor Pair

Keep shared tokens in one `let ..lbbv.peg.patterns in def ... end` table, verify grammar parses against `lbbv.peg.interpret`, and compile standalone field extractors with `compile` + `:scan` so large logs skip non-matching bytes at native scan speed.

#### Recipe 3: Mixing `lbbv.object` Instances & SoA Arenas in One Reactive Graph

Keep singular config/theme/camera state as `lbbv.object` instances (with `lazy` mutators), store homogeneous simulation entities in `Entity:arena ()`, and read `arena:cols("w", "h")` inside downstream `Summary` `memo fun` queries. Mutating unrelated entity columns (`x`, `y`) bumps `_ver[x]`/`_ver[y]` without invalidating `Summary`!

---

## Part IV — Debugging, Performance Tuning & Staging Golden Rules

### Reading `show ()` and `stats`

1. **Missing loops (`stats.native_loops == 0` and `stats.self_loops == 0`):**
   - Prefer attaching a static CFG via `with_cfg (lbbv.cfg.analyze ...)` so natural loop headers compile to structured `for true do ... end` loops automatically (`stats.native_loops >= 1`) and `hdrmap` generalizes induction constants cleanly without `sym`.
   - When running without a CFG (`cfg == nil`), backward jumps must call `exit t` (not `jump t`), initial loop counters must be demoted with `sym (value r)`, and dead scratch slots must be cleared before jumping back.
2. **Version blowup (`for k in m.order do print k end`):**
   Repeated keys like `4|0=10`, `4|0=11`, `4|0=12` indicate an unbounded value leaked into `set_const` without `with_cfg`/`hdrmap` or on a non-header PC. Demote with `sym` or replace exact values with `want_tag` / `set_tag`.
3. **Peeking & subroutine inlining (`stats.peeks`, `stats.inlined`, `stats.scrubbed`):**
   - High `stats.scrubbed` means backward liveness is stripping dead constants at block exits cleanly (`with_cfg`).
   - Inside `want_guard(q, classify_fn)`, never bind `r < 0` with `let` or write `if fail_cond != nil` — `TM.@let` / `TM.@ne` emit Stage-1 code. Return `[ tag = ..., fail_cond = r < 0 ]` directly.
4. **`lbbv.object` health (`Class:stats` / `arena:stats`):**
   - High `plan_fallbacks`: distinct call sequences exceeded `plan_cap` (default 64) — switch high-cardinality constant args from `staged fun` to `lazy fun` or raise `plan_cap`.
   - Unexpected `memo_misses`: check if a helper mutated a string/table field unconditionally (which always bumps `_ver`) or passed a non-scalar reference argument to a parameterized `memo`.

### Staging Golden Rules (Inside Translators & `lbbv.object`)

| Rule | Wrong (Breaks at Stage 0) | Right (Clean Residual Stage 1) | Why |
|---|---|---|---|
| **1. `TM` identity checks** | `if v == other_v then ...` | `if same_sym(v, other_v) then ...` | `TM` overloads `@eq` to build a staged AST `TM` (always truthy at Stage 0) |
| **2. Runtime `nil` checks** | `branch(v != nil, t)` | `branch(staged.ne_nil v, t)` | Quartz short-circuits `table != nil` as `true` without calling `@ne` |
| **3. Mutable Stage-0 accumulators** | `var acc = reg 0` across staged `if`/`for` | `let acc = [ v = reg 0 ]` or `var int acc = reg 0` | Stage-0 `var` rebinding inside staged CF loses symbolic state |
| **4. Accumulators in `lbbv.object` loops** | `var tot = 0; for w in ar:col "w" do ...` | `var int tot = 0; for w in ar:col "w" do ...` | Staged loops run in generated code: accumulate into `var T` or `for tot = 0, ...` |
| **5. Statement-only staged `if`** | `if p >= len then grow_buf () end` | `if p >= len then grow_buf (); nil end` | Without `; nil`, `TM.@if` tries to capture a void expression into `var _t = nil` |
| **6. `end` vs `endall` inside `fun`** | `fun mk () = lbbv.cap 4: machine 4: ... endall` | `fun mk () = lbbv.cap 4: fuse 8: machine 4: ... end end end` | `endall` closes **every** open block including the enclosing `fun` |
| **7. Outer lexical shadowing** | Helper `fun branch(...)` shadowing `machine`'s `branch` | Qualify via `vm.branch(...)` / `vm.set(...)` | Module-scope bindings take precedence over opened `words` (`lib/nes.qz` pattern) |
| **8. `tree.shape_fn` type consistency** | Returning raw `Flow.Skip ()` inside `TStmt` children | Return a typed AST variant (`TStmt.Nop ()`) | `link_stmt` recurses `shape_fn` on branch/loop children |
| **9. 8+ argument staged calls** | Calling `@call` with `>= 8` args or forwarding `>= 9` args via `(args...)` rest param | `call_fn(callee, [a0..aN])` (`staged.call`), or fixed-arity `lbbv.machine n` (`1..255`) | QuartzVM `@call` caps at 7 user args (`self` + 7 = 8); fixed wide functions (`<= 255`) use virtualized overflow chunks |
| **10. Main-thread building** | Calling `@loadstring` / compiling `lbbv` inside an `actor` | Build (and cache) LBBV machines on the main thread | `@loadstring` is restricted to the main thread |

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
