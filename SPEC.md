# QuartzVM (`qvm`) & Quartz (`quartz`) — Specification v6

**QuartzVM (`quartzvm` / `qvm`)** is a VM + JIT for x86-64 built from the paper *Tile Removal: Unifying a preserve_none Virtual Machine with Single-Pass Partial-Evaluation Copy-and-Patch Compilation*. **Quartz (`quartz`)** is its companion language CLI, which performs Transition-1 Partial Evaluation & Residualization into stack wordcode (embedding QuartzVM for pure compile-time execution) and executes or emits residual wordcode directly.

Every executable unit in QuartzVM shares one `preserve_none` signature (12 GPRs + all 8 hardware `xmm0..xmm7` float registers). A single-pass, partial-evaluating LBBV compiler reads stack wordcode and writes a **residual 3-address micro-op program**. Execution is a tiling of that program; optimization is tile removal.

The same micro-op program has two backends, both built from the same templates (§15):

- **tier 0, JIT:** 94,182 Clang-compiled copy-and-patch stencils across 293 templates.
- **tier 1, interpreter:** threaded handlers. Embedded `jit_comptime` runs on either tier (`--ct-tier`, default tier 0).

There is no IR beyond the residual micro-op stream, no register allocator, no assembler, and no deoptimizer.

This document is normative. See **[SYNTAX.md](SYNTAX.md)** for the complete Quartz language syntax reference. **§16 lists every place this implementation departs from the paper, and why.**

---

## 0. Scope

| In | Out (later) |
|---|---|
| x86-64 Linux, Clang ≥ 19 (built with clang-22), Lua 5.4 staging host | ARM64, macOS (`MAP_JIT`), W^X |
| Hand-written wordcode via a text assembler, and Quartz (`.qz`, §17) | Modules, varargs |
| int32 / double / nil / bool / flat closures / shaped objects / `grow` & strings / actors + `@` metatables | |
| Multiple return values (`0..8`), virtual extra returns (`VRet`), pure 0-value termination, `@iter` protocol | |
| Fact lattice (`CONST` / `SHAPE` / `CLOSURE` / `VCLO` / `TYPED` / `DYN`), `ABS_ALIAS`, lazy peeking, guard chains | Loop-invariant code motion |
| Statically bound stack slots (`t[depth]`), 3-address micro-ops + 8-op superinstruction fusion, runtime `@micro` emitter | |
| Inlining via `fp_bias` (including capturing & virtual closures), shape & proto inline caches | Polymorphic IC dispatch beyond guard chains |
| Non-moving per-actor Immix mark-region GC with line recycling | Concurrent / generational GC |
| Interpreter tier over the same micro-op program (whole-program mode) | Mixing tiers within one run |
| Stack VM: wordcode handlers generated from the micro-op templates (`--tier=stack`) | |

---

## 1. Toolchain and staging host

- **Staging host:** `gen/semantics.qz` (pure Quartz importing `lib/c.qz`; `./quartz` regenerates all stencils and tables in `build/`, and a fresh checkout without `./quartz` copies them from `src/gen/seed/`, refreshed with `make seed`). It defines, once:
  1. **Value primitives** (`ADD SUB MUL DIV LT LE GT GE EQ NE NEG NOT`) as ordered rules over operand classes (`INT`, `DBL`, `NUM`, `SAME`, `ANY`). Each rule has a C kernel string, and the generator pastes that string into three binding-time products:
     - **const:** `prim_fold2/1`, C functions the JIT runs at compile time to fold constants.
     - **typed:** 3-address tiles, plus `prim_select`, which picks the rule and its tiles from operand tags.
     - **dyn:** `vm_prim2/1`, the same rules dispatched on runtime tags. Generic tiles use these, and so does the stack VM, whose handlers are built from generic tiles.
  2. **The bytecode table:** name, banking, operand kind, stack effect, register reads and writes, class, primitive, and fixed immediate. Each op also carries its effect class (`eff`). The assembler, verifier, stack VM generator and partial evaluator all consume it.
  3. **The micro-op templates:** prim-derived ones plus control, memory, object and call templates.
- **Products of `gen`:** `st_jit_N.c` (JIT stencils), `st_int_N.c` (interpreter handlers), `int_table.c` (handler addresses), `sem_gen.h/.c` (tables and functions). The extractor parses the stencil objects' ELF with `string.unpack` and writes `stencils_gen.h` (descriptors and holes) and `stencils.bin` (code, pulled in with `.incbin`).
- **Stencils** are compiled with `clang-22 -O3 -fno-pic -mcmodel=small -ffunction-sections -fno-asynchronous-unwind-tables -fno-stack-protector -fcf-protection=none -fno-jump-tables -fomit-frame-pointer -fno-vectorize -fno-slp-vectorize`, split into 16 chunks and built in parallel.
- **Runtime:** `-no-pie -fno-pic`, so runtime text and globals sit below 4 GB. The arena is mapped within ±2 GB of runtime text (hints from 1 GB upward, `MAP_FIXED_NOREPLACE`), because stencils reach helpers and `g_vm`/`g_alloc` with `rel32`.
- **Stack alignment:** C *calls* into VM code, so `rsp ≡ 8 (mod 16)` at every tile and handler entry. All transitions are jumps.

---

## 2. Machine model and ABI

```c
#define VM_FARGS double f0, double f1, double f2, double f3, double f4, double f5, double f6, double f7
#define VM_ARGS  Val* fp, Val r0, Val r1, Val r2, Val r3, Val r4, Val r5, Val r6, Val r7, Val t0, Val t1, Val t2, VM_FARGS
#define VM_IARGS Val* fp, const uint64_t* ip, Val r0, Val r1, Val r2, Val r3, Val r4, Val r5, Val r6, Val t0, Val t1, Val t2, VM_FARGS
```

On x86-64, `preserve_none` passes exactly **12** integer arguments in registers (verified: the 13th goes to the C stack). Double arguments travel separately in `xmm0..xmm7` (verified with clang-22: the 9th double spills to the stack), so the **8-register double bank `f0..f7`** costs no GPRs.

| Tier | fp | (ip) | r0 | r1 | r2 | r3 | r4 | r5 | r6 | r7 | t0 | t1 | t2 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| JIT | r12 | – | r13 | r14 | r15 | rdi | rsi | rdx | rcx | r8 | r9 | r11 | rax |
| interp | r12 | r13 | r14 | r15 | rdi | rsi | rdx | rcx | r8 | `g_r7` (memory) | r9 | r11 | rax |

| Double bank | f0 | f1 | f2 | f3 | f4 | f5 | f6 | f7 |
|---|---|---|---|---|---|---|---|---|
| x86 | xmm0 | xmm1 | xmm2 | xmm3 | xmm4 | xmm5 | xmm6 | xmm7 |
| home of | r0 | r1 | r2 | r3 | r4 | t0 | t1 | t2 |

- **Fixed double homes, no allocator:** a slot whose fact is `TYPED(DBL)` keeps its value in its f-home (§7.8). `r0..r4` and `t0..t2` all have dedicated f-homes (`f0..f7`); only `r5..r7` have no home and keep doubles in GPRs.
- **Free for Clang:** `rbx`, `rbp`, `r10`, and `xmm8–15`.
- **Slot index** i (0..10) is the position after `fp`; it indexes `regs[11]` arrays in both tiers.

| Bank | Regs | Rules (paper §2.1) |
|---|---|---|
| Control | fp (+ ip in the interpreter) | `fp` changes only at non-inlined CALL/RET; `cf` lives in `g_vm.cf`. |
| ABI & state | r0..r7 | Args 1–8 in, result in r0. **Register windows:** r1..r7 survive every CALL (each frame has its own window; §8). At entry, `r<k>` for k ≥ nargs is dead. |
| Scratchpad | t0..t2 | Stack slot k lives in `t[k]`, statically (§7.1). Dead across CALL and RET (depth must be 0). |

---

## 3. Values (NaN-boxing)

`Val` is `uint64_t`; `tag(v) = v >> 48`.

| tag(v) | Meaning | Payload |
|---|---|---|
| `0x7FF9` | special | `0` nil, `1` false, `2` true |
| `0x7FFA` | int32 | low 32 bits |
| `0xFFFC` | `Obj*` | low 48 bits |
| anything else | double | IEEE-754 bits |

- **NaN rule (MUST):** every NaN is either `0x7FF8000000000000` (from the runtime, assembler and folding, which canonicalize) or `0xFFF8…` (the SSE default NaN, or a sign-flipped canonical NaN). SSE arithmetic only propagates an input NaN or produces the default NaN, so **tiles never canonicalize**. Neither pattern collides with a tag. All NaNs print as `nan`.
- `is_ptr(v) := tag(v) == 0xFFFC`. Truthiness: only nil and false are falsy.
- Semantics, defined by the rules in `gen/semantics.qz`:
  - int ⊕ int gives an int32, or falls through to double on overflow. Any double operand gives a double. `DIV` always gives a double.
  - Comparisons are numeric across int and double.
  - `EQ`/`NE`: numbers compare numerically; the same non-numeric tag compares bits; different type categories are a literal false/true, decided from the types alone.

---

## 4. Wordcode

Each instruction is a `uint16_t`: `op = w >> 8`, `a = w & 0xFF`. Register-banked opcodes take 8 consecutive opcode numbers (`BASE + k`). `EXT hi` widens the next operand to 16 bits; the assembler emits it automatically.

Names marked **(paper)** are the paper's. The paper names only a subset, so the rest extrapolate its conventions: `_S` takes stack operands, `_SI` takes a stack operand plus an immediate, `_R` is register-banked.

| Opcode | Operand | Effect |
|---|---|---|
| `NOP`, `EXT` | –, hi | |
| `PUSH_R` (paper) ×8 | – | push R[k] |
| `POP_R` (paper) ×8 | – | R[k] = pop |
| `INC_R` (paper) ×8, `DEC_R` ×8 | – | R[k] ±= 1 |
| `ADD_RI` ×8 | i8 | R[k] += i8 |
| `MOVI_R` ×8, `MOVK_R` ×8 | i8, k | R[k] = int / K[k] |
| `LDL_R` ×8, `STL_R` ×8 | n | R[k] = L[n] / L[n] = R[k] |
| `PUSH_L`, `POP_L` | n | push L[n] / L[n] = pop |
| `PUSH_I`, `PUSH_K`, `PUSH_NIL/TRUE/FALSE` | i8, k, – | push |
| `DUP`, `DROP`, `SWAP` | – | |
| `ADD_S` (paper), `SUB_S`, `MUL_S`, `DIV_S` | – | tos0 = tos1 op tos0 |
| `ADD_SI`, `SUB_SI`, `MUL_SI` (paper) | i8 | tos0 = tos0 op i8 |
| `LT_S LE_S GT_S GE_S EQ_S NE_S` | – | tos0 = tos1 op tos0 (bool) |
| `NEG_S`, `NOT_S` | – | unary on tos0 |
| `JMP`, `JF`, `JT` | off | branch (JF/JT pop) |
| `CALL_STATIC` (paper) | k | call K[k] (a closure); args in R; depth must be 0 |
| `CALL_S` | nargs | callee = pop; depth must be 0 after the pop |
| `TAILCALL_STATIC` | k | O(1)-stack tail call to K[k] (reuses `fp` and `g_vm.cf`, forwards multi-returns); depth must be 0 |
| `TAILCALL_S` | nargs | O(1)-stack tail call to popped callee (reuses `fp` and `g_vm.cf`, forwards multi-returns); depth must be 0 after the pop |
| `RET` (paper) | – | return 1 value (`R[0]`, sets `g_vm.nrets = 1`); depth must be 0 |
| `RET_N` | n (0..8) | return `n` values (`R[0]` + `R[1..n-1]` into `g_vm.rets[1..n-1]`, sets `g_vm.nrets = n`); `n = 0` sets `R[0] = nil, nrets = 0`; depth must be 0 |
| `RET_PASS` | – | tail-forward `R[0]`, `g_vm.nrets`, and `g_vm.rets[1..nrets-1]` unchanged; depth must be 0 |
| `GET_RET` | k (0..7) | push return value `k` (`R[0]` if `k == 0`, else `g_vm.rets[k]` if `k < g_vm.nrets`, else `nil`) |
| `PUSH_NRETS` | – | push `g_vm.nrets` as int32 |
| `ITER` | – | resolve iterable on `tos0` into `(step, state)` (`tos0 = step`, `rets[1] = state`, `nrets = 2`): closure → `(fn, nil)`; table/grow with `@meta.@iter` → calls `@iter(v)`; standard `grow` → built-in `@grow_iter` |
| `GETG`, `SETG` | g | globals (`SETG` on a const global is a load error) |
| `NEWOBJ`, `GETF`, `SETF` | –, sym, sym | shaped objects |
| `NEWGROW`, `GETI`, `SETI`, `PUSH` | kind, –, –, – | `grow` buffers (`u8`/`i32`/`f64`/`val`) |
| `CHECK`, `IS` | –, – | runtime type assertion / predicate (first-class types, struct tables, unions, `@check`) |
| `NEWCLO`, `SETU`, `GETU` | k, i, i | flat closures: allocate closure for `K[k]`, write `clo->upv[i]`, push `cf->closure->upv[i]` |
| `PRINT` | – | pop and print |

- **Constants are per proto** (paper: `cf->closure->proto->consts`). Literals are numbers, `nil`/`true`/`false`, `sym.<field>` (interned symbol ID, including `sym.@meta`), `"str"` (string `grow(u8)`), function names, const global names, or `(ct k)` (in-process comptime constant).
- **Quartz-DSL `.qasm` assembly syntax (valid `.qz` DSL subset, zero string names):** `.qasm` is a strict syntactic subset of Quartz (`.qz`) opened-vocabulary DSL code (`--` line comments, `module: ... end`), parsed standalone by `boot/asm.qz` (zero front-end dependency) AND runnable natively inside `.qz` (see [examples/qasm_dsl.qz](examples/qasm_dsl.qz)) where Quartz `for`/`if`/`fun` act as hygienic compile-time macros:
  - **Declarations (all lexical `<head> <name> = <args>` / `let` bindings, zero strings):** `global g = 0`, `const k = 10`, `proto f = 1` / `proto f = [params = 1, upvs = 2]`, `define f [locals = M]: ... end`, `func f = [params = N, locals = M, upvs = K]: ... end`, `local x = ()`, `label top = ()`, `entry main`.
  - **Dual folded + flat stack forms & bare atoms:** folded expressions use curried juxtaposition (`(add (mul r0 3) r1)`, `(sub.i r0 1)`, `(obj.get pt sym.x)`, `(clo.new affine [r0, r1])`, `(ret (add a r0))`) with bare atoms in expression position (`r0..r7` → `PUSH_R`, named local → `PUSH_L`, `-128..127` → `PUSH_I`, `nil`/`true`/`false` → `PUSH_NIL/TRUE/FALSE`, `sym.f` / const / function / other literal → `PUSH_K`, and `ret r0` → bare `RET`). Flat stack-popping forms use fixed-arity `.s` / `()` (`add.s ()`, `sub.si 1`, `dup ()`, `drop ()`, `swap ()`, `obj.new ()`, `obj.get.s sym.x`, `obj.set.s sym.x`, `ret.s ()`, `ret.pass ()`, `io.print.s ()`).
  - **Structured control flow & labels:** `block exit: ... end`, `loop top: ... end`, `when cond: ... end`, `branch cond (do ... end) (do ... end)`, `br top`, `br_if lbl cond`, `br_unless lbl cond`, plus explicit `bind L` / `jmp L` / `jt L` / `jf L`.
- **Verifier (MUST pass before compilation):**
  - Stack depth is consistent at every join, within 0..3 (the paper's `tos_depth` range), and 0 at CALL and RET (`RET`, `RET_N`, `RET_PASS`).
  - Register definedness: an 8-bit forward dataflow, intersected at joins. Reading a dead register is a load error. A CALL defines r0 and leaves r1..r7 as they were (register windows, §8). The verifier also records each function's register write mask (`wmask`), per-pc 8-bit register liveness (`live`), and per-pc 8-bit multi-return liveness (`ret_live`: bit 0 = `nrets`, bits 1..7 = `rets[1..7]`), and the loader computes shape purity.
  - Branch targets are instruction starts. Indices are in range (`GETU` < `proto->nupv`). A `CALL_STATIC` callee is a 0-upvalue closure; a proto with `nupv > 0` may only be referenced by `NEWCLO` (never leaked via `PUSH_K`, `MOVK_R`, or global initializers).

---

## 5. Frames

`CallFrame { fp, closure }`. **The return address lives on the native stack:** VM calls are real x86 `call`/`ret` (§8), so the CPU's return-stack predictor works.

- **Call:** a non-inlined call pushes a CallFrame, sets `fp += 8·(fp_bias + nlocals(innermost))`, and executes a native `call`.
- **Prologue:** `PROLOGUE_n` (straight-line for n ≤ 8; a loop above that) checks the stack limit and nil-initializes the locals.
- **Return:** `RET` is `g_vm.cf--; ret` with r0 in rax.
- **After the call:** the call tile reloads `fp` from the callee's CallFrame and moves rax into r0. Every other register is re-created as undefined (`__asm__("" : "=r"(…))`), so Clang keeps nothing alive across the call.
- **Top level:** the entry function's `RET` returns straight to C.
- **Errors** `longjmp` out.

---

## 6. Facts

### 6.1 Lattice (paper §4.1)

`FACT_CONST(Val)` ⊑ `FACT_VCLO(id)` / `FACT_SHAPE(id)` / `FACT_CLOSURE(proto)` / `FACT_TYPED(tag)` ⊑ `FACT_DYN`.

`FACT_DEAD` lies outside the lattice. It marks a register whose content is meaningless: r1..r7 after a call, unused args, and scratch slots above depth that nothing aliases (and no virtual closure or virtual return references). A dead register is never read, never materialized, and never a GC root.

`BbvContext = { depth, ltag[16] (the paper's fp_tags), lvclo[16], lisc/lval[16], reg[11], clo_slot, clo_vclo, clo_const, last_nrets, ret[8], vclos[8] }`. Each `reg` entry carries its fact and its representation (§7.8); `clo_slot` names the frame slot holding the active inlined capturing closure (or `0xFF` to read `g_vm.cf->closure`); `clo_vclo` / `vclos[8]` track up to 8 unallocated virtual closures (up to 8 upvalues each: `VU_CONST`, `VU_REG`, `VU_SLOT`, `VU_VCLO`) that stay unallocated when inlined or passed via `CALL_VCLO` and only materialize on escape; `last_nrets` / `ret[8]` track virtual extra return values (`VR_MEM`, `VR_CONST`, `VR_REG`, `VR_VCLO`) across inlined multi-return calls and `ITER`.

`FACT_TYPED(tag)` uses the value tags (INT, DBL, NIL, BOOL, TABLE, CLOSURE, GROW, ACTOR). A field load gives `TYPED(field tag)` straight from the shape (§9). `FACT_CLOSURE(proto)` records a closure's immutable `Proto*` (produced by `NEWCLO` or a `GUARD_PROTO` peek), survives every call unchanged, and enables inlining and representation-specialized direct calls on capturing closures. `FACT_SHAPE(id)` also records `grow` element kind (`GK_U8`/`GK_I32`/`GK_F64`/`GK_VAL`) when `tag == TG_GROW`.

### 6.2 Version keys

- **Shared versions** are keyed by `(proto, pc, inline_stack, fp_bias, BbvContext)`. Aliases are flushed before the lookup. Scratch slots at or above depth are scrubbed to **DEAD**; the paper says DYN, but DYN would make junk registers GC roots.
- **Private continuations** (PEEK/OVERFLOW) start from a full JitState snapshot, aliases included.

### 6.3 Soundness invariant (MUST)

No compiled assumption can become false while code relying on it is reachable:

- **S1. CONST sources:** literals, proto constants, const globals, and folds of CONSTs. A mutable global is never CONST.
- **S2. SHAPE:**
  - A shape-transitioning `SETF` (new field, or a mismatched tag widening a field to ANY) sets the target's shape and widens every other SHAPE to `TYPED(TABLE)`.
  - A `SETF` whose value tag matches the field tag (or the field is ANY) keeps all shapes.
  - Non-inlined calls and generic helpers widen every SHAPE, except a call to a **shape-pure** function (no `SETF`, no `CALL_S`, static callees shape-pure; a fixpoint computed at load), which can change no shape.
  - Facts saved in inline frames (§8) are widened together with the registers, so restoring them at the inline RET is sound.
- **S3.** `ltag` changes only by stores to that local.
- **S4.** Peeked facts are guarded before use.
- **S6. Constant fields:** see §9.1.
- **S5. Field tags:** every object on shape *s* holds, in each field *i*, a value whose tag is `field_tag(s, i)`, or the field is ANY. The runtime store path (`table_set`) and the compiled `SETF` keep this by the same rule (§9), so a `GUARD_SHAPE` alone justifies the typed fact on a load.

Under S1–S4, no assumption is ever invalidated.

---

## 7. The single-pass compiler

### 7.1 State, aliases and the stack slots

**Disjoint-Set invariant (MUST, paper §4.2):** `ABS_ALIAS(src)` names a physical register whose slot is Live (DYN, TYPED or SHAPE). It never names an ALIAS, a CONST or a DEAD slot.

- **assign(dst ← src):** 0 bytes. A CONST is copied; `ALIAS(x)` is copied as `ALIAS(x)`; a Live src gives `ALIAS(src)`. If src is `ALIAS(dst)`, this is a no-op.
- **evict(dst):** if any slots alias dst, emit one `MOV_RR first, dst` and retarget the rest. This runs before any tile physically writes dst. It also runs before an *assign* changes the state of a Live, aliased dst. The paper doesn't say what happens there, and leaving the aliases in place would break the invariant (§16, item 9).
- **Constant locals:** for locals `0..15` (`NLOC = 16`, tracked via `uint16_t lisc` bitmask) the compiler also remembers a CONST stored there (the store still happens, so memory stays valid for the GC and for bails); reading the local gives the constant. Part of version keys and inline frames; cleared at back-edges (`materialize_consts`) so mutable loop counters keep their `ltag` without cloning per constant value.
- **Liveness** (from the verifier: for each pc, the registers read later on some path, `live`, plus `ret_live` for `nrets` and `rets[1..7]`). At every block exit (and immediately after instructions when `ret_live` drops to 0), dead extra returns and registers dead at the target(s) are dropped before the flush, so an alias or extra return nobody reads costs no `MOV` or memory store, and version keys only hold live state. A dead register that others still alias (or a live `VClo`/`VRet` references) is kept alive until freed. Inside inlined code, a caller's register counts as live if the caller reads it after the call and no callee in between writes it.
- **Virtual extra returns (`VRet`):** when an inlined callee executes `RET_N n` (or `ITER` sees a known closure), live extra returns `1..n-1` are recorded in `js->ret[1..n-1]` as `VR_CONST`, `VR_VCLO`, or `VR_REG(p)` (keeping the physical register and its unboxed representation `REP_INT`/`REP_PTR`/`REP_F` and `K_SHAPE` intact). `GET_RET k` aliases the register, returns the constant, or hands back the `K_VCLO` with zero emitted instructions; `PUSH_NRETS` folds `last_nrets` to a constant. If a `VR_REG(p)` register is about to be overwritten (`prep_write` or `reload_window`), `evict_vrets` relocates it to a free `r1..r7` (avoiding registers being reloaded) and only spills to `g_vm.rets[]` + `g_vm.nrets` (`flush_vrets`) if all 7 are busy, on `widen_generic`, before escaping `RET_PASS`, or before a generic helper that could run a metamethod.
- **flush** (block exit, non-inlined call, back-edge): every ALIAS becomes a `MOV_RR`. CONSTs are materialized with `MOV_IMM` at back-edges, for call arguments, and before entering a generic version. Cycle-free by the invariant.

**Static stack binding: stack slot k is register `t[k]`; `TOS(p) = t[depth-1-p]`.** (v4, at your request: this replaces the Ertl tos0-top cache restored in v2.)

- **push:** `depth++`; the new value goes into `t[depth-1]`. Nothing moves.
- **pop:** `depth--`; the slot above the new depth stays Live if something aliases it, otherwise it becomes DEAD.
- **binary op:** `TOS(1) ← TOS(1) op TOS(0)`, then pop. The result lands where the left operand was.
- **`POP_R k`:** `R[k] = ALIAS(TOS(0))`, then pop, exactly as in the paper's trace.
- **`DUP`:** push, then `TOS(0) = ALIAS(TOS(1))`, 0 bytes.
- Because a slot's register never depends on how deep the stack was when the value was pushed, there are no shift MOVs and no shift-induced evictions.

### 7.2 Three-address residual code (paper §3)

A binary primitive `dst = a p b` (for `ADD_S`: `dst = TOS(0)`, `a = TOS(1)`, `b = TOS(0)`):

1. Both CONST: fold with `prim_fold2`. 0 bytes.
2. Otherwise establish tags (known, or peeked and guarded; §7.4), and `prim_select` picks the rule.
   - **`lit` rules** (e.g. `EQ` across different type categories) fold from the types alone.
3. Operand forms:
   - `RR(dst, ra, rb)` with both operands in registers.
   - `RI`/`RK(dst, ra, imm)` with a CONST b.
   - A CONST a uses the commuted form, or the mirrored comparison: `RI(dst, rb, imm=a)`.
   - Other CONST operands are materialized into their own slot's register, whose content is dead.
4. Aliases among the dying operands aren't evicted; other aliases of dst are. When the next bytecode instruction is a non-branch-target `POP_R k` (and `k` has an f-home when emitting double-bank tiles), the compiler fuses `BINOP_S`/`BINOP_SI` + `POP_R k` directly into 3-address destination `r<k>`, skipping the intermediate `t[depth]` write and copy. Overflowing int tiles bail to an OVERFLOW continuation.

Your worked trace reproduces verbatim (`tests/t16_paper_trace.qasm`, `--uops`): `ADD_S` on `CONST(33)` and `ALIAS(r1)` emits exactly `ADD_RI t0, r1, 33`, and the call, `INC_R`, `RET`, `MUL_SI`, both `PUSH_R` and the `POP_R` emit nothing.

### 7.3 Bail safety (MUST)

- A tile that can bail writes no register on its bail path.
- Earlier tiles of the same instruction write only registers that are dead in the pre-instruction state.
- So a bail re-executes the instruction from the pre-instruction JitState with no repair. Guards come first.

### 7.4 Lazy peeking, guards, chains

- **Defer:** when an instruction needs the tag or shape of a DYN/TYPED slot, compilation stops at a PEEK stub.
- **Resolve:** when the stub runs, the resolver sees the real register values. It emits `GUARD_<tag>` / `GUARD_SHAPE` and compiles the rest from the pre-instruction state with the slot refined.
- **Chains:** the guard bails to a sibling PEEK stub, forming a chain.
- **Overflow:** OVERFLOW stubs re-execute the instruction skipping int rules (`prim_select(..., skip_iovf)`).
- **Cap:** continuations count against the version cap of their pc.

### 7.5 Branches

- **Fused compare + JF/JT** (when the JF/JT isn't a branch target): `B<cc>_RR` or `B<cc>_RI` for ints (JF uses the int negation `prim_ineg`; a CONST left operand uses `prim_mirror`). For doubles, `FB<cc>_RR` / `FBN<cc>_RR` (negated, because with NaN `!(a<b)` is not `a>=b`). BITS/generic comparisons compute a bool and branch on truthiness.
- **Edge splitting:** the branch reads its condition registers *before* the pops. A dry run of pops plus flush finds every register they would write. If one of them is a condition register, the branch is emitted first and each edge does its own pops and flush; the taken edge does this in an adapter in the stub arena.
- **In-place resolution:** if a stub's only referrer is a `JMP` whose end is the arena cursor, the resolver rewinds over it and compiles the target there.
- **Back-edges** widen CONST to TYPED and materialize. A fallthrough into a branch target ends the block.

### 7.6 Widening & unified power-of-two JIT caps

All compiler caps share four clean power-of-two tiers:

- **`4`:** `MAX_INLINE_DEPTH` (max nested inline frames), `MAX_SELF_INLINE` (default max self-recursive unroll depth).
- **`8`:** `MAX_VCLOS` (live virtual closures), `MAX_VCLO_UPVS` (upvalues per virtual closure), `UBUF_CAP` (peephole superinstruction fusion window).
- **`16`:** `NLOC` (tracked frame locals for `ltag`/`lisc`/`lvclo`), `MAX_STUB_SITES` (max branch sites per stub).
- **`64`:** `CAP` (versions + continuations per bytecode pc), `MAX_INLINE_WORDS` (max callee bytecode words to inline).

On a miss at `CAP`, every slot widens to DYN (an adapter materializes CONSTs, virtual closures, and virtual extra returns first), routed to one generic version. At a capped pc, an instruction that would need to peek uses a generic tile instead.

### 7.8 Representations (unboxed registers)

The fact fixes *which* value a Live register holds; the representation fixes *how* it holds it:

| rep | Allowed for | Register content |
|---|---|---|
| BOX | any fact | NaN-boxed `Val` in the GPR |
| INT | TYPED(INT) | raw int32, zero-extended, in the GPR |
| PTR | TYPED(TABLE/CLOSURE), SHAPE, CLOSURE | raw object pointer in the GPR |
| F | TYPED(DBL), slots with an f-home | raw double in the slot's f-home (GPR content dead) |

- **Representation is part of the version key.** A loop-carried int stays raw across the back-edge, and back-edge materialization of CONSTs uses the preferred representations (raw int; double in its home), so the loop compiles once.
- **Producers:**
  - Int tiles accept BOX or INT inputs (they read the low 32 bits) and produce INT.
  - Double-bank tiles (`X<op>_FFF/_FFK`, `X<cmp>_GFF`, `XB<cc>_FF`, `XNEG_FF`) produce F.
  - `ALLOC_TABLE` and `ALLOC_CLOSURE` produce PTR.
  - Memory loads produce BOX.
- **Boxing is tile removal in reverse:** a value is boxed only where it leaves registers.
  - Stores box on the way (`STORE_FP_I/_P/_F`; the register keeps its representation).
  - Values are boxed for dynamic call arguments and the return value, for generic helpers, `PRINT`, `SETG`, bit comparisons, field *values*, and `SETU` values.
  - Field and closure objects are unboxed in place (`UNBOX_PTR`), so a loop over one object masks the pointer once.
  - Inlined calls keep everything unboxed.
- **In-place changes are value-preserving:**
  - The conversions are `BOX_INT`, `BOX_PTR`, `UNBOX_PTR`, `G2F` and `F2G`.
  - Aliases share their source's representation.
  - A conversion inside an instruction also updates the pre-instruction snapshot and drops that instruction's pending bail stubs, so a later bail resumes from the converted state (bail safety, §7.3).
- **Placing double operands:** a boxed double with a free f-home moves there in place and stays. An int or constant operand is converted (`I2F`, `FMOV_IMM`) into a free f register: any f register whose home slot isn't currently rep F. If none is free, or the destination has no home, the GPR tiles (`F<op>_RR`, `D<op>_RR`) on boxed values are used.
- **GC:** at a safepoint, BOX registers go in the live mask and PTR registers in the raw mask. The non-moving GC marks raw pointers without modifying registers. INT and F registers are never roots.

### 7.7 Stubs

- Kinds: EDGE, PEEK, OVERFLOW, RETURN, ENTRY, ERR_CALL, ERR_ARITY. A resolved stub caches its result.
- **Tier 0:** `LAZY_STUB` stores its `StubInfo*` and jumps to the asm `vm_resolve_tramp`, which spills, calls `jit_resolve`, reloads and jumps.
- **Tier 1:** the `LAZY_STUB` handler calls `jit_resolve` directly.
- The JIT never allocates GC objects.

---

## 8. Calls and inlining (paper §5)

- **CALL_STATIC** pushes a frame and executes a native `call` to an entry version keyed by the argument facts **and representations** (v4). Arguments are not boxed: a raw int, a raw pointer or a double in its home (`f0..f4` for `r0..r4`) is passed as it is, and the callee's entry version is compiled for exactly those representations. CONST arguments are materialized unboxed. DYN arguments are boxed (there is nothing to unbox to). The entry key is computed after the arguments are materialized. Execution falls through into the reloads of the saved window (below), then into the return continuation: a shared version with r0 DYN (boxed) and r1..r7 as reloaded. **RET stays boxed.**
- **CALL_S** resolves its callee in four tiers:
  0. **Primitive type constructors (`int x`, `dbl x`):** when the callee is `FACT_CONST(T_INT)` or `FACT_CONST(T_DBL)` (with 1 argument) and the argument tag is known numeric, the compiler directly emits `F2I` (for `int` on `DBL`, trapping on NaN/out-of-range), `I2F` (for `dbl` on `INT`), or an identity move (0 tiles when already the target type), completely bypassing `CALL_META` and shape widening.
  1. `FACT_CONST(clo)` or `FACT_CLOSURE(proto)` with matching arity: inlined if eligible, otherwise a direct representation-specialized `CALL_STATIC` (0-upvalue or constant closure) or `CALL_CLO` (runtime capturing closure, setting `cf->closure = clo` from a register).
  2. `DYN` / `TYPED(CLOSURE)` below the version cap: lazy-peeks the callee's `Proto*`, emits `GUARD_CLOSURE` (if needed) + `GUARD_PROTO(_P)` (bailing to a sibling peek stub for polymorphic call sites), refines the slot to `FACT_CLOSURE(proto)`, and dispatches through (1).
  3. Generic fallback (at the cap, `--no-facts`, non-closure, or arity mismatch): `GUARD_CLOSURE`, `GUARD_ARITY` (bails go to error stubs), then `CALL_DYN`, a native indirect `call` through `proto->entry` with boxed arguments.
- **Tier 1:** the interpreter does the same with a native `call vm_dispatch` from the call handler, and the `RET` handler returns to it.
- **Stack checks** bail to a shared `ERROR_STACK` tile.
- **Register windows** (requested; §16, item 10). The register file is the top frame's window: a call gives the callee a fresh window, and the caller's r1..r7 are there again after the call. r0 carries the first argument in and the result out. Cost rules:
  - **Only runtime values that are read later are saved.** A CONST register is a fact and survives as one; DEAD registers, and registers the caller never reads after the call (liveness, §7.1), are skipped and become DEAD.
  - **Non-inlined calls & shape-epoch preservation:** (`CALL_STATIC`, `CALL_CLO`, `CALL_DYN`) store every Live `r1..r7` just above the caller's locals (`STORE_FP_*` box on the way to memory), and the callee's frame starts after them, so the call tile's callee-frame offset is per site. After the call they are reloaded eagerly — using direct `LOAD_FP_P` (raw `REP_PTR`) for known pointers and `LOAD_FP_F` (raw `REP_F`) for doubles with an f-home, or `LOAD_FP` (`REP_BOX`) otherwise. For shape-impure callees, any surviving `K_SHAPE` (table or `grow` kind) is preserved without re-guarding each object via a single GC-safe **shape epoch** slot (`SAVE_EPOCH_FP` before the call, `CHECK_EPOCH_FP` after, bailing to a widened fallback stub only if `g_vm.shape_epoch` changed; only non-fresh shape/grow-kind transitions execute `BUMP_EPOCH`). `FACT_CLOSURE` always survives.
  - **Inlined calls** save only the caller's Live registers that the callee writes: its write mask `wmask`, computed by the verifier. Saves go between the two frames (`fp_bias` grows by their count). When inlining a capturing closure (`q->nupv > 0`), one additional slot right after the saved registers holds its boxed `ObjClosure*` (recorded in `js->clo_slot`, saved/restored in `IFrame.clo_slot`), so `GETU` inside the inlined body emits `LOAD_FP_UPV` instead of reading `g_vm.cf->closure`. Registers the callee doesn't write keep their facts, aliases and representations through the inlined body at no cost. The inline frame records the saved and CONST facts, and is part of the version key. Saved facts are widened in step with the registers (S2), so at the inline RET they are restored exactly, SHAPE included: a field read on a reloaded object needs no new shape guard.
  - **No stale slots:** a call site writes exactly the slots it saves, so the GC (which scans every data-stack slot below the frame top, §11) never sees a value left by an earlier frame, and no prologue nil-fills a save area.
  - **Eager reload**, not lazy: a lazy "value is in slot k" fact would touch every register read in the compiler; measured cost is a few loads per non-inlined call.
- **Inlining** (known `Proto*`, ≤ 64 words, depth < 4, bias ≤ 255). **Recursive calls are inlined too** (v4): a proto may appear at most `jit_self_inline` times (default 4, `--self-inline=N`) on the inline stack, counting the outer function; beyond that the call is a direct `CALL_STATIC` / `CALL_CLO` to the shared entry version.
  - **CALL:** push `{ret_pc, proto, fp_bias, ltag}` and set `fp_bias += nlocals(caller)`. The only output is `STORE_FP_IMM nil` per callee local (GC safety).
  - **Inline RET:** saved registers are reloaded, CONST ones get their facts back, other registers the callee wrote become DEAD; restore the frame.
  - Frame accesses patch `8·(fp_bias + slot)`.

---

## 9. Objects and shapes

- `ObjTable { header(shape in aux), ext, slot[4] }` (48 B); `ObjArray`; `ObjClosure { header(nupv in aux), proto, upv[] }` (16 + 8·nupv B).
- **A global transition tree of typed shapes** (v4). A shape is a path of `(sym, tag)` edges from the root; each field records the tag of the values it holds, or `ANY`. Transition key: `(parent, sym, tag)`.
- **Store rule** (identical in `table_set` and in compiled `SETF`), for value tag *v*:
  - **New field:** transition to `child(s, sym, v)`.
  - **Existing field, tag == v or ANY:** stay on *s* (fast path, plain `SET_FIELD`).
  - **Existing field, tag != v:** transition to the sibling `widen(s, i)`, the shape with the same path but field *i* set to ANY (compiled as `SET_FIELD_ADD`: the store and the shape write).
- **Loads:** `GET_FIELD` on `FACT_SHAPE(s)` gives `FACT_TYPED(field_tag(s, i))` with no type guard; an ANY field gives DYN. An absent field folds to CONST nil.
- **Fast paths:** `GET_FIELD` / `GET_FIELD_EXT` / `SET_FIELD` / `SET_FIELD_EXT` / `SET_FIELD_ADD`, with field offsets and shape ids patched into instruction immediates. An ext-array field whose shape changes takes the generic helper.
- **Allocation:** `NEWOBJ` is `ALLOC_TABLE` (an Immix bump allocation) with fact `SHAPE(0)`.

### 9.1 Constant fields (requested with opened vocabularies)

- A field may also record a **constant closure**. Invariant (S6): every object on a shape whose field i is constant v holds exactly v in field i.
- **Store rule** (identical in `table_set` and in compiled `SETF`): a new field stored with a closure goes to the constant child for that closure, unless a constant child for a different closure already exists, in which case it goes to the plain child; so there are at most two children per (shape, field, tag) and shapes cannot explode when many closures are stored. Storing anything but v into a constant field moves to the sibling where the field is plain (tag kept if it matches, otherwise ANY).
- **Loads:** `GET_FIELD` on `SHAPE(s)` with a constant field gives `CONST(v)` with no load. A call through it is then a static call, inlined like any other: a vocabulary's words cost nothing compiled.
- **Compiled stores** need the stored closure at compile time to know the new shape; when it is not a CONST, the store goes through `GENERIC_SETF` and the runtime decides.
- Only closures become constants. Because the GC is non-moving (§11) and traces constant shape fields (`shape_trace`), both 0-upvalue and capturing closures may be constant fields and embedded in compiled code without moving or dangling.

---

## 10. Micro-op templates & superinstruction fusion

**293 templates generate 94,182 variants** over 11 GPRs and 8 f registers (spec strings like `"Df Af Bf"` select the bank per argument):

| Args | Variants per template | Used by |
|---|---|---|
| `das` | 1,331 | 3-address binary primitives, `grow` indexed loads/stores |
| `Df Af Bf` | 512 | double-bank 3-address arithmetic (`X<op>_FFF`) |
| `da` / `ds` | 121 | immediate/unary primitives, moves, fused branches, fields, superinstructions |
| `d` | 11 | single-register guards, boxing, loads/stores |

The JIT tier is **4.90 MB** (`5,135,025` bytes) of machine code across 16 stencil chunks.

| Family (from rules) | Tiles |
|---|---|
| int overflow / wrapping rules | `ADD_RR` `ADD_RI` `SUB_RR` `SUB_RI` `MUL_RR` `MUL_RI`, `NEG_R`; bail-free wrapping `WADD/WSUB/WMUL_RR/_RI`, `WNEG_R` (for `@micro`) |
| double rules | `X<op>_FFF` `X<op>_FFK` (double bank `f0..f7`), `F<op>_RR` `F<op>_RK` (boxed int-or-double, GPR fallback), `D<op>_RR` `D<op>_RK` (boxed doubles) |
| double compare (bank) | `X<cc>_GFF` (bool), `XB<cc>_FF`, `XBN<cc>_FF` |
| representations & casts | `BOX_INT` `BOX_PTR` `UNBOX_PTR` `G2F` `F2G` `FMOV` `FMOV_IMM` `I2F` `F2I` `LOAD_FP_P/_F` `STORE_FP_I/_P/_F` |
| int compare | `<cc>_RR`, `<cc>_RI` (bool result); `B<cc>_RR`, `B<cc>_RI` (fused branch, e.g. the paper's `BLT_RI`) |
| double compare | `F<cc>_RR`; `FB<cc>_RR`, `FBN<cc>_RR` |
| bits / not | `EQ_BITS_RR`, `NE_BITS_RR`, `FNEG_R`, `NOT_R` |
| generic (dyn) | `GENERIC2` `GENERIC2_K` `GENERIC1` `GENERIC_GETF` `GENERIC_SETF` `GENERIC_GETI` `GENERIC_SETI` `GENERIC_PUSH` `GENERIC_CHECK` `GENERIC_IS` `GENERIC_SETU` `GENERIC_ITER` `CALL_META` |
| movement / guards / epoch | `MOV_RR` `MOV_IMM` `SWAP_RR` `LOAD_FP` `STORE_FP` `STORE_FP_IMM`, `BUMP_EPOCH` `SAVE_EPOCH_FP` `CHECK_EPOCH_FP`, `GUARD_INT/DBL/NIL/BOOL/CLOSURE/TABLE/GROW/ACTOR(_K)/SHAPE(_P/_K)/PROTO(_P)/ARITY/GROW_STD_ITER` |
| objects / `grow` / closures / globals | `GET_FIELD(_EXT)` `SET_FIELD(_EXT/_ADD)` `SET_SHAPE` `ALLOC_TABLE` `ALLOC_GROW` `GROW_LEN` `GROW_GET/SET/PUSH_U8/I32/F64/VAL` `GROW_SET_VAL_K` `ALLOC_CLOSURE` `LOAD_UPV` `LOAD_FP_UPV` `COPY_FP_FIELD` `LOAD_GLOBAL` `STORE_GLOBAL(_K)` |
| multi-return | `RET_0` `RET_PASS` `RET_2..RET_8` `STORE_RET(_K/_I/_P/_F)` `STORE_NRETS` `LOAD_RET` `LOAD_NRETS` |
| control & FFI | `JMP` `BR_TRUTHY` `BR_FALSY` `CALL_STATIC` `CALL_CLO` `CALL_DYN` `TAILCALL_STATIC` `TAILCALL_CLO` `TAILCALL_DYN` `CALL_C` `CALL_FFI_*` `CALL_CSTRUCT` `RET` `PROLOGUE_0..8` `PROLOGUE` `LAZY_STUB` `ERROR_STACK` `ERROR_TYPE` `ERROR_BOUNDS` |
| superinstructions (peephole window `UBUF_CAP = 8`) | Back-end-agnostic 2- and 3-op fusions emitted directly by `uop_try_fuse()` for both JIT and `--interp` (e.g. `MOV_RR_JMP`, `ADD_RI_MOV`, `LOAD_FP_ADD_RR`, `LOAD_FP_UNBOX_PTR`, `GUARD_INT_INT`, `G2F_XMUL_FFF`, `I2F_XADD_FFF`, `XADD_FFF_F2G`, …); disabled with `--no-super` |

- **Holes (tier 0):**
  - `HOLE_NEXT/TARGET/BAIL` are `rel32`.
  - `HOLE_A/B/C` are `R_X86_64_32/32S` immediates or displacements.
  - `HOLE_K64/K64B` are `movabs` via inline asm (`R_X86_64_64`).
  - Runtime symbols can be PC32, 32, 32S or 64.
  - A relocation against `.rodata` or a section symbol is a build error.
- **Strip rule (MUST):** strip the last 5 bytes only if they are `E9` plus a PC32 relocation to `HOLE_NEXT` at `len-4`.
- **Branch inversion:** the C compiler may lay out `if (c) EXIT(); NEXT();` so the common path takes a branch: `jcc NEXT; jmp EXIT` at the tail, or `jcc +5; jmp EXIT` mid-stencil (clang 22 does both for every guard, compare-and-branch and overflow check). The extractor rewrites the first form to `j!cc EXIT` (5 bytes shorter; NEXT falls through) and the second to `j!cc EXIT; nop` (same length, so no offsets move). It does this only if no internal branch can target the removed `jmp`, checked by scanning every byte for a branch encoding (unrelocated displacements only), so a false match just leaves the stencil as it was. On `bench/loop` this takes the loop from 4 taken branches per iteration to 1 (194 → 71 ms).
- **Operands (tier 1):** a handler address word, then one operand word each, in the order A, B, C, K64, K64B, TARGET, BAIL. The generator derives each template's layout from its body.

---

## 11. GC: Non-moving Immix mark-region

- **Layout:** 32 KB blocks, 128 B lines. Lines 0–2 hold the block header and line marks.
  - **Small** objects are bump-allocated into holes.
  - **Medium** objects (≤ 8 KB) use an overflow block.
  - **Large** objects are malloc'd and swept.
- **Non-moving:** objects never relocate (no evacuation, forwarding pointers, or pin set). Compiled code and constant shape fields can hold closure pointers directly as long as they are traced as roots.
- **Allocation fast path:** in the `ALLOC_TABLE` and `ALLOC_CLOSURE` tiles. The slow path spills all 11 GPRs into `regs[]`, calls `vm_alloc_slow(size, regs, fp, extent, livemask, rawmask)`, and reloads them. Clang saves and restores the f registers around the call itself. In tier 1, `regs[7]` is `g_r7`.
- **Roots:**
  - Registers in the live mask: Live slots in BOX representation only, never ALIAS, CONST or DEAD.
  - Registers in the raw mask: raw pointers (PTR), marked in place without rewriting.
  - `data_stack[0 .. fp + extent)` (including saved register windows and inlined closure slots).
  - CallFrame closures and `g_vm.rets[1 .. g_vm.nrets - 1]`.
  - Globals, every proto's template closure and constants, and constant closure fields in shapes (`shape_trace`).
  - The fields of every immortal object (below).
- **Immortal objects:** an object the compiler creates while folding (a `CONCAT` of two constant strings) becomes a CONST baked into the shared code arena, so no actor heap may own or free it. The JIT folds inside `gc_immortal_begin/end`; there `gc_alloc` mallocs the object outside Immix with `OF_IMMORTAL` and records it in a global registry. `visit_obj` skips immortal objects; every collection traces their fields instead, because a folded string is still mutable (`s << v` can widen it to `val` and store heap values). Buffers that `grow_reserve`/`grow_widen` give an immortal grow are immortal too. Header initialization goes through `OBJ_INIT`, which keeps the allocator's flags (`OF_LARGE`, `OF_IMMORTAL`).
- **Precision:** frames are nil-initialized and pointers are recognized by `tag == 0xFFFC`. Tracing visits table `ext` and inline slots, array elements, and closure `upv[0..aux-1]`.
- **Collection:**
  1. Epoch marking with exact line spans.
  2. A line-granular sweep into free and recyclable lists.
  3. Heap limit = 2 × used blocks (minimum 64).

---

## 12. Limits

| | |
|---|---|
| Args / return values per call | 8 / 0..8 |
| Scratch depth | 3 |
| Locals per function | 255 (inlined region including bias ≤ 255; 16 tracked in `BbvContext`) |
| Upvalues per closure | 255 (8 per virtual closure `K_VCLO`, max 8 live) |
| Constants per proto / globals / symbols | 65,535 |
| Branch range | ±32,767 words |
| Inline depth / self-inline / callee size | 4 / 4 / 64 words |
| Versions per pc | 64 |
| Superinstruction fusion window | 8 ops |
| Data stack / call stack | 1 M slots / 64 K frames |
| Code arena + stub arena | 256 MB + 64 MB RWX, shared across actor threads via TLS |

---

## 13. Command line

Two binaries are built (`make`):

1. **Standalone QuartzVM (`quartzvm`, shorthand symlink `qvm`)** — executes stack wordcode (`.qasm`), never links the front end (`boot/lang.qz`):
   ```
   qvm [--tier=jit|interp|stack] [--no-facts] [--no-super] [--self-inline=N] [--gc-stress]
       [--uops] [--profile-uops] [--stats] [--time] [--dump FILE] <file.qasm>
   ```
2. **Quartz language CLI (`quartz`)** — compiles `.qz` via Transition-1 PE + embedded QuartzVM comptime, and runs, emits residual wordcode, or verifies:
   ```
   quartz [run|emit|check] [--tier=jit|interp|stack] [--emit-bc|-o FILE] [--no-pe] [--ct-tier=jit|interp]
          [--no-facts] [--no-super] [--self-inline=N] [--gc-stress]
          [--uops] [--profile-uops] [--stats] [--time] [--dump FILE] <file.qz>
   ```

| Command / Flag | Effect |
|---|---|
| `run` (default) | Compile `.qz` and execute on QuartzVM (`quartz` only). |
| `emit` / `--emit-bc` / `--qasm` | Compile `.qz` and emit residual stack wordcode (`.qasm`) to stdout or `-o FILE`. |
| `check` | Parse, partially evaluate, and verify wordcode without executing. |
| `--tier=jit\|interp\|stack` | Select execution tier (shorthands `--jit`, `--interp`, `--stack`). |
| `--no-pe` | Disable Transition-1 PE & comptime. Comptime evaluation is unbounded: closed pure code that diverges makes compilation diverge. |
| `--ct-tier=jit\|interp` | Tier that runs comptime evaluation: `jit` (tier 0, default) or `interp` (tier 1). Same results on both. |
| `--no-facts` | Turns Tier-2 tile removal off: everything DYN, generic tiles, no inlining, no fusion. |
| `--no-super` | Disables the peephole superinstruction fusion pass (`uop_try_fuse`). |
| `--profile-uops` | Runs tier 1 and prints top executed micro-ops and adjacent pairs to stderr. |
| `--self-inline=N` | Maximum occurrences of one proto on the inline stack (default 4; 1 = no recursive inlining). |
| `--gc-stress` | Forces GC collection at every allocation. |
| `--uops` / `--stats` / `--time` / `--dump FILE` | Print residual micro-ops, JIT/GC stats, execution time, or dump the compiled code arena. |

---

## 14. Verification

- **Tests** (`tests/run.sh`): 26 `.qasm` (on standalone `qvm`) and 53 `.qz` (on `quartz`) programs × 14 modes (**1106 checks**, all passing):
  - JIT, JIT `--no-facts`, JIT `--gc-stress`, JIT `--no-facts --gc-stress`, JIT `--gc-audit`, JIT `--gc-audit --gc-stress`;
  - interp, interp `--no-facts`, interp `--gc-stress`, interp `--gc-audit`;
  - stack, stack `--gc-stress`, stack `--gc-audit`, stack `--gc-audit --gc-stress`.

  Every output must equal the test's `.expect` (there is no oracle: each test states what it expects). Tests named
  `*_err*` must exit with an error. A `.emit` file lists substrings the residue must (or, with `!`, must not)
  contain, and a `.roundtrip` marker requires `qvm` on the emitted `.qasm` to print the `.expect` too.
  - **Coverage:** folding, overflow continuations, NaN and -0.0, inlining, recursion, dynamic calls, flat closures (`t23_closure.qasm`, `t32_lang_closure.qz`: multi-level captures, currying, capturing trailing blocks, tail and non-tail recursive capturing locals, polymorphic `CALL_S` proto guard chains, GC churn), shapes, guard chains, the version cap, Immix collection and line recycling, EXT operands, the paper's §7 trace, edge-split branches over a deep stack, raw-int, raw-pointer and double-bank representations, typed shapes (tag widening, aliases, ext fields, sibling shapes), register windows (registers read after inlined, recursive non-inlined and dynamic calls, in every representation, with a raw pointer across a collecting callee; shape facts across callees that change the caller's object through an argument, a global, and real recursive calls, and across a shape-pure call), and the three runtime errors.

### 14.1 Benchmarks (best of 7, ms; `bench/run.sh`)

Recorded when the reference interpreter (the oracle, since removed) was a tier; `bench/run.sh` now reports the stack
VM in that column.

```
bench      jit  nofacts  interp  oracle  lua5.4    C-O2  (ms)
fib         19       86      77     264     108       8
loop        52     1210     190    2110     627      33
dbl         85      832     109    1768     490      82
field       42     1190     414    1914     551      17
inline      81     1383     929    4252    2054      33
alloc       45      616     135    1132     790      70
```

**v4 simplifications, A/B against the v3 build on the same machine (best of 9, JIT ms):**

| | v3 | v4 | estimate | what moved it |
|---|---|---|---|---|
| fib | 32 | 19 | ~15 | recursive inlining, default cap 4 (cap 1/2/3/4 = 32/21/20/18 ms; code 1.0/2.3/5.0/10.6 KB), plus unboxed static-call args |
| inline | 95 | 81–85 | ~55 | static stack binding removed the shift MOVs |
| field | 46 | 42 | ~25 | typed shapes removed the load guard |
| alloc | 36 | 43 | — | **regression**, see below |
| loop, dbl | 52, 84 | 52–56, 84 | — | unchanged (noise) |

- **Field doesn't reach ~25:** the guard was cheap. The loop is bound by the loop-carried dependency through memory (`GET_FIELD → ADD → BOX → SET_FIELD → GET_FIELD`), i.e. store-to-load forwarding every iteration. Closing that needs the field kept in a register across the loop (scalar replacement), which this design doesn't have.
- **Inline doesn't reach ~55:** its counter lives in a local because r1..r7 are dead after any CALL, inlined ones included (§16, item 10), and `POP_R`'s alias still costs one `MOV_RR` when the next push writes that t register.
- **Alloc regresses:** its `prev` field holds nil, then a table, then nil. Under typed shapes, that is a genuine tag mismatch: the third store widens the field to ANY and writes the shape header (`SET_FIELD_ADD` instead of `SET_FIELD`), and two extra shapes exist. Workloads that store values of different types into the same field pay a shape write at the change.

| | JIT | LuaJIT 2.1 (same machine) | C -O2 |
|---|---|---|---|
| int loop | 52 | 55 | 33 |
| double loop | 85 | 81 | 82 |
| allocation | 45 | 388 | 70 |
| field | 42 | 29 | 17 |
| fib | 19 | 19 | 8 |
| inlined call | 81 | 54 | 33 |

- **Are We Fast Yet (`bench/awfy/run.lua`, all 14 benchmarks vs LuaJIT 2.1, best of 3 full process runs):**
  - **Quartz Tier-1 (`--tier=interp`)** reaches **0.99×** geomean of `luajit -joff` (beating LuaJIT `-joff` on 7/14: `sieve` 1.55×, `mandelbrot` 1.36×, `cd` 1.31×, `json` 1.25×, `havlak` 1.21×, `bounce` 1.19×, `permute` 1.06×).
  - **Quartz Tier-0 JIT (`--tier=jit`)** reaches **1.23×** geomean of `luajit` (beating LuaJIT on 8/14: `cd` 3.62×, `storage` 2.22×, `havlak` 1.80×, `json` 1.58×, `towers` 1.53×, `list` 1.46×, `queens` 1.14×, `bounce` 1.11×). See [README.md](README.md) for the full per-benchmark table.

## 15. The interpreter tier

The micro-op layer is a flat, register-addressed 3-address machine. Register operands are baked into the opcode, so there are about 40k opcodes, addressed directly by handler address. Each JIT stencil is that machine's handler with its operands patched in and its dispatch removed. The generator also compiles every template with different hole macros:

```c
#define NEXT()   do { ip += N; VM_MUSTTAIL return vm_dispatch(VM_IPASS); } while (0)
#define A32      ((int32_t)ip[1])        /* operands are words after the handler address */
#define TARGET() do { ip = (const uint64_t*)ip[k]; VM_MUSTTAIL return vm_dispatch(VM_IPASS); } while (0)
```

- **`vm_dispatch`** is the one-instruction asm thunk `jmp *(%r13)`. Clang can't emit an indirect tail call with 12 pinned arguments, so every handler tail-calls it directly.
- **r7:** `ip` takes a register, so r7 is the global `g_r7` in tier 1 (the reduced register file you chose).
- **Same program, two backends:** the partial evaluator emits the identical micro-op program for both tiers. Only the emitter differs: copy and patch a stencil, or write the handler address and operand words.
- **Use:** today the tier runs whole programs (`--interp`). It serves as a compact form of the residual code (`--stats` reports bytes per bytecode word). Running cold code in tier 1 and hot code in tier 0 within one run isn't built yet.

---

## 16. Departures from the paper (complete list)

**Forced by the platform:**

1. `preserve_none` needs Clang ≥ 19. It *passes* arguments in registers; it doesn't preserve them. x86-64 has 12 argument registers.
2. The 10-register machine became 12 pinned registers (`fp, r0..r7, t0..t2`), with `ip` and `cf` unpinned (agreed). The interpreter tier pins `ip` and moves r7 to memory (chosen).
3. Indirect transfers are native `call`s (tier 0 CALL_DYN) and the `vm_dispatch` thunk (tier 1), because Clang can't emit an indirect tail call with every tail-call register pinned.
4. Error checks in call and prologue tiles are bails to shared error code, so no hot tile keeps a stack frame open.
5. **NaN-box tags:** nil/bool are `0x7FF9` and int is `0x7FFA`. The paper's `0x7FF8` is the canonical NaN, so a NaN would read as nil.
6. **Pointer test:** `tag == 0xFFFC`, not a sign check, because negative doubles have bit 63 set.

**Semantic choices the paper left open:**

7. int32 overflow promotes to double, so int tiles have an overflow bail; the paper calls its trace's tile "guardless". `DIV` always gives a double.
8a. **The register file grew an 8-register double bank** (`f0..f7` in `xmm0..7`, with fixed homes `r0..r4` and `t0..t2`), and **registers carry a representation** (boxed, raw int, raw pointer, double in its home), chosen by facts and part of version keys (§7.8). Both were requested to close the performance gap.
8b. **VM calls are native `call`/`ret`.** The return address moved from the CallFrame to the native stack (requested).
8. **Scrubbing:** dead scratch slots become `FACT_DEAD`, not DYN, so junk registers are never GC roots.
9. **Eviction on assign:** when an assign changes the state of a Live, aliased slot, its aliases are evicted (one MOV). The paper only says to evict before a tile writes the register; leaving the aliases would break the Disjoint-Set invariant.
10. **Register windows: r1..r7 survive every CALL** (requested; §8). The paper states a caller-saved ABI, but its own §7 trace reads r1 after `CALL_STATIC`; the trace is now valid as written, and `t16` runs it unchanged, giving the paper's residual `ADD_RI t0, r1, 33`. Saving is done by the compiler: live registers around non-inlined calls, and only the registers an inlined callee writes.
11. **Edge splitting** when a flush would overwrite a branch's condition register. (With static stack binding, pops no longer move values, but the flush at a block exit still can.)
12. **Branch stubs** live in a separate stub arena; in-place resolution rewinds over the trailing `JMP` instead of overwriting a stub placed after the `jcc`. The resulting layout is the same.
13. **Constant materialization:** a CONST operand that has to be in a register goes into its own dead slot register rather than a temporary. There are no temporaries.

**v4 changes you requested (each changes the paper's design):**

14. **Static stack binding** (`t[depth]`) replaces the paper's Ertl tos0-top cache (§7.1).
15. **Typed shapes:** field tags in the shape tree, guard-free typed loads, widening sibling transitions (§9, S5). The paper's shapes carry no types. The tag set is the VM's value tags (INT, DBL, NIL, BOOL, TABLE, CLOSURE) plus ANY, not the four-way INT/DBL/PTR/ANY you sketched: a single PTR tag would leave TABLE vs CLOSURE to a guard on load, and the full set fits the 3 bits.
16. **Recursive inlining**, capped at 4 occurrences per proto. The paper excludes recursion from inlining.
17. **Representation-carrying static-call entry keys.** The paper's calls pass boxed values; dynamic calls and RET still do.

**Additions (not in the paper):**

- Lazy peeking (deferring compilation until runtime values are visible).
- The per-instruction version cap.
- Double-only (`D…`) tiles.
- Globals, `CALL_S`, the stack VM, the interpreter tier, `--uops`, and the GC itself (the paper names none of these).
- The Quartz (`.qz`) source language (§17), requested; the paper's front end is hand-written wordcode.
- Constant fields in shapes (§9.1) and constant locals (§7.1), requested with opened vocabularies.
- Flat closures (`NEWCLO`/`SETU`/`GETU`, `FACT_CLOSURE`, `GUARD_PROTO`, `CALL_CLO`, inlined closure slots) and non-moving per-actor Immix GC (§11, isolated `__thread` heaps + `RK_TPOFF32` local-exec TLS stencils).
- Primitive `grow` (`NEWGROW`/`GETI`/`SETI`/`PUSH`, auto-specializing `u8`/`i32`/`f64`/`val` tracked via `K_SHAPE`), strings (`"..."` as `grow(u8)` with `@meta = string`), `..` (`@concat`) & `@str`, first-class types as values & callable constructors (`CHECK`/`IS`, progressive typing with BBV fact narrowing/erasure, bodyless `fun (…): Ret` signatures, `union` + switch-via-application with JIT-inlined variant dispatchers, declarative `extern`), `@` meta hooks (`@check`, `@iter`, `@micro`, …), and unified `actor` concurrency + JIT-erased C FFI (`CALL_FFI_*` / `CALL_CSTRUCT` / `tilevm_actor.h`).
- Virtual closures (`K_VCLO`, `CALL_VCLO`, up to 8 live / 8 upvalues) with lazy materialization on escape; 8-op peephole superinstruction fusion (`uop_try_fuse`, shared by JIT and `--interp`); multiple return values (`0..8`, `RET_N`/`RET_PASS`/`GET_RET`/`PUSH_NRETS`/`ITER`) with virtual extra returns (`VRet`) driven by backward `ret_live` liveness; shape-epoch preservation across calls (`SAVE_EPOCH_FP` / `CHECK_EPOCH_FP` / `BUMP_EPOCH` + direct `LOAD_FP_P`/`LOAD_FP_F`); direct `F2I`/`I2F` primitive constructor tiling; 3-address `BINOP+POP_R` destination fusion; immediate `GROW_SET_VAL_K`; and Transition-1 unified PE (`F_VAL`, `F_FN`, `F_VOBJ`, `F_CLO`; known calls beta-reduced or lambda-lifted) backed by embedded QuartzVM `jit_comptime()` (tier 0 by default, `--ct-tier=interp` for tier 1).

---

## 17. Quartz (`.qz`)

A sharp, Microbe-inspired language compiled by `boot/lang.qz` (generated to `src/gen/lang.c`) into the `.qasm` assembly text of §4, which is then assembled and verified like any hand-written `.qasm` file (see **[SYNTAX.md](SYNTAX.md)** for the full syntax reference). `quartz run prog.qz` (or `quartz prog.qz`) compiles and runs it; `quartz emit prog.qz -o prog.qasm` emits the residual wordcode assembly directly for standalone `qvm prog.qasm`.

### 17.1 Syntax

Microbe's syntax (the inspiration). `fun` makes functions, `def` makes tables. **One symmetric rule for parameters (mirroring call syntax):** a parenthesized comma list is one uncurried stage (`fun (a, b) do … end`, `fun (n: int): int do … end`, `fun () do … end`, called `f(a, b)` / `f()`), while space-separated parameters or stages are curried (`fun add a b do … end`, `fun scale(k: dbl) v do … end`, `do(a)(b) a + b`, called `add 2 3` / `scale 2.5 4.0`; explicit `fun a fun b` is also accepted). **One sugar for names:** the name goes right after `fun` (`fun name a b …` ≡ `let name = fun a b …`, `fun name(…) …` ≡ `let name = fun (…) …`).

```
fun fib(n: int): int do                    -- ≡ let fib = fun (n: int): int do … end
  if n < 2 then n else fib (n - 1) + fib (n - 2) end
end
fun double x do x * 2 end                  -- one bare parameter
fun add a b do a + b end                   -- curried: add 2 3, or (add 2) 3
fun clamp(x, lo, hi) do … end              -- several parameters: called clamp(x, 0, 10)
def p = x = 3, y = 4 end                   -- def: a table (`def name = … end`); short form: `[x = 3, y = 4]`
def shapes =
  fun square x = x * x
  fun cube x = x * x * x
end
fun using v block do block v end           -- curried: `using shapes do … end` needs no parentheses
print using shapes do square 3 + cube 2 end   -- bare do: an opened vocabulary; compiles to 17
```

| Form | Meaning |
|---|---|
| `fun a b do lines end`, `fun (a: T, b): Ret do lines end` | an anonymous function. Parentheses group one uncurried stage (comma-separated, optional `: T` and `): Ret`, `fun () do … end` takes none); space-separated parameters/stages (or chained `fun`) are curried. A colon ending the line opens the body like `do` (`fun x:`, `(n: int): int:`). A *named* function is a definition and takes `=` instead: `fun name a b = expr`, or `=` ending the line, then lines, then `end` |
| `fun name a b …`, `fun name(…) …` | named-function sugar: `let name = fun a b …` / `let name = fun (…) …` (bodies, signatures like `fun sqrt(dbl): dbl` in `extern`, curried chains like `fun vol a b c do … end`, table entries, `… in … end`). The parenthesis touches the name; with a space, `fun a (b: int)` has `a` as stage 1 and `(b: int)` as stage 2 |
| `[let\|var] <word> <name> <args…> [: T] = <expr>` | the declaration rule: `let <name> = <word> <args…> (<expr>)` [checked as `T`]. The word is one atom (a name, `a.b`, a parenthesized expression); the name follows it; the arguments are atoms, or a comma list touching the name (`route home("/", get) = …` applies `route("/", get)`); the right-hand side is one expression, as in `let` (`int y = f 3 + 1` checks `f 3 + 1`). `=` marks every definition; a block without `=` is a lambda being passed. Works for types and constructors (`int n = 3.9`, `var int count = 0`), `union Shape = […]`, `extern libm "libm.so.6" = def … end`, DSL words (`export gc_alloc (ptr void) = do … end`), `grow g = ()` (`= ()` calls the word with no arguments), `… in … end`, and table entries (`BinOp hypot = dbl`). A word whose metatable has `@named` receives the declared name first (`word.@named(word, "name")` replaces it; evaluated once; folded when the word is known). A function-literal initializer sees its own name (recursion). `fun name <params> = body` is the same rule with `fun` as the word: its arguments are parameters; words before it decorate the function (`memo fun fib(n) = …` ≡ `let fib = memo (fun (n) …)`) |
| `fun (T1, T2): Ret` | a bodyless first-class function signature value (optional documentary names `fun (x: dbl, y: dbl): dbl`, `fun (): int`); lowers to `[@meta = @.arrow, in = ..., out = Ret]` and composes in functions (`fun BinOp T = fun (T, T): T`) and `extern` specs |
| `def x = e, y = e end` | a table (entries separated by `,` or newlines); `def end` is empty |
| `do(a, b) e`, `do(a)(b) e` | a lambda: comma-separated parameters in parentheses **touching** `do`, one expression for body (no `end`); touching stage chains `do(a)(b)` and `do(a) do(b)` parse as honest nested curried functions just like `fun a b`; as an argument it goes last or in parentheses |
| `[x = e, y = e]`, `[]` | a short table (Microbe-style; the same value and shapes as `def x = e, y = e end`; `[]` is an empty table). Struct types are ordinary tables of type values (`let Vec2 = [x = dbl, y = dbl]`). `{}` is free |
| `do lines end` | a function of one parameter, **opened**: inside, a name nothing binds is that parameter's field (Microbe §5). Lexical names first |
| a colon ending a line | `do`: after a function's parameters it opens the body; after an expression it is a trailing opened block (`using shapes:` … `end`) |
| `fun a b do … end`, `fun name a b = …` | curried: space-separated stages (an anonymous chain may also chain `fun`: `fun a fun b do … end`) parse directly as honest nested functions linked by `curry` (no parser worker rewriting); Transition-1 partially evaluates calls of known code one stage at a time (a literal body is beta-reduced, a body reading outer locals is called lambda-lifted), so known applications build no closures and curried self tail calls loop; dynamic ones use Transition-2 `K_VCLO` + hardware `TAILCALL` |
| `endall` | closes every open block, back to the top level |
| `let x [: T] = e` / `var x [: T] = e` | `let` is immutable (default); `var` is mutable (`x = e`, re-checking `: T` on assignment). Multi-binding (`let a, b = f()`, `let a: int, b: int = … in … end`, `_` discard) and parallel multi-assignment (`a, b = b, a`, `o.x, o.y = o.y, o.x`, `g[i], g[j] = g[j], g[i]`) unpack 0..8 values with `nil` padding for missing slots. Before `fun`/`def`, `=` may be dropped (`let shapes def …`, table entries `k fun …`). `fun f …` / `let f = fun …` / `let f = do(…)` binds `f` before the body |
| `e1, e2, …` | bare-comma multi-value expression (up to 8 values) in function return position, loop body tail, or RHS of multi-`let`/`var`/multi-assign; tail calls forward all return values via `RET_PASS` |
| `let x = e in lines end` | names a value for the body only (works for `var`, `fun`, multi-`let`/`var`, and word declarations too) |
| `v is T` | runtime type test returning a boolean (`int`, `dbl`, `bool`, `str`, `grow`, `table`, `actor`, `val`, struct tables `[x = dbl, y = dbl]`, unions, or custom `@check` hooks) |
| `int`, `dbl`, `bool`, `str`, `grow`, `table`, `ptr`, `val`, `void`, `union`, `actor`, `extern` | pre-bound global type/module values (shadowable by local `let`/`var`). Primitive types are also callable constructors via juxtaposition (`int 3.9`, `dbl 42`, `str 123`, `bool nil`, `grow ()`, `grow 5`) |
| `union Shape = […]` | tagged union value describing variant payload shapes (`T`, `[T1, T2]`, `[f = T]`, `void`). Construction (`Shape.V x y`) and switching (`v def fun V(x, y) = …; fun _() = … end`) are both plain application, lowering to verified runtime bytecode protos that JIT-inline via BBV shape guards; supports `is Shape`, `is Shape.V`, `@str`, and structural `@eq` |
| `for` (unified) | four forms sharing one keyword and pure 0-value termination (no `break` keyword): (1) while: `for cond do … end` / `for cond: … end` (value `nil`); (2) stateful: `for a = e1, b = e2: … end` (body yields next `a, b`, or 0 values to stop & return current `a, b`); (3) iterator: `for x, y in iter: … end`; (4) stateful iterator fold: `for acc = e0, x, y in iter: … end` (stops when either `iter` or the body yields 0 values, returning `acc`). `iter` may be a multi-return `(step, init)` expression, a closure `(fn, nil)`, any table/class with `@meta.@iter`, or a `grow` (built-in JIT-inlined `@grow_iter`). `nil` is 1 value, not a stop signal |
| `f x`, `f(a, b)`, `f ()` / `f()` | **juxtaposition applies one argument**: `f a b` is `(f a) b`; an argument is an atom (`f (g x)`), and a trailing `fun … end`, `do … end` or line-ending colon block is one. **Several arguments go in a comma-separated list touching the callee**, `f(a, b)`, whose arguments are full expressions; `f ()` and `f()` call with none. Parentheses always hold a comma list (parameters, arguments, signatures, lambdas). To call with several arguments and no parentheses, curry the function: `fun add a b = …` makes `add 2 3` two unary applications. Constructors follow the same rule (`Shape.Rect(3.0, 4.0)`, `Vec2(3.0, 4.0)`); `extern path spec` is curried, so its declaration is `extern libm "libm.so.6" = def … end` |
| `if c then lines else lines end` | an expression; without `else`, the missing branch produces **0 values** in a function tail (unless `: Ret` is declared) or stateful/fold `for` body (stopping the loop cleanly), and `nil` in single-value expression position |
| `o.x`, `o.x = e` | fields (typed shapes, §9); `o@meta`, `o@add`, `o@check`, `o@iter`, etc. drop `.` when `@` touches the receiver |
| `o:m a`, `o:m(a, b)`, `o:m ()`, `o:m` | Lua/Microbe method calls: evaluates `o` once and calls `(o.m) o …` with one juxtaposed argument or a parenthesized list (supports chaining `v:neg:scale 3.0`, `v:scale(2):len2`, and trailing colon blocks `o:apply: … end`); prototype methods on `@meta.@get` fold to constants and JIT-inline |
| `[e1, e2, …]`, `grow ()`, `g[i]`, `g[i] = e`, `g << e` | `grow` primitive: contiguous non-moving Immix buffer auto-specializing on element kind (`u8` / `i32` / `f64` / `val`); positional `[e1, e2, …]` and `grow ()` create grows; `g[i]` (touching `[`), `g[i] = e`, `g << e`, and `g.len` compile to specialized unboxed JIT tiles |
| `"…"`, `a .. b` | string literals (`grow(u8)` with `@meta = string`); `..` right-associative concatenation (`@concat` on tables/`grow`s, compile-time folded on constant strings/scalars); `print` honors `@str` |
| `@` meta hooks & `@micro` | `@` stays strictly for the meta/hook namespace (`@meta`, `@add..@ne`, `@neg`, `@get`, `@set`, `@call`, `@concat`, `@str`, `@check`, `@iter`, `@sym`, `@micro`). `@micro` is a verified runtime micro-op emitter (`begin`, `param` accepting first-class types/struct tables, `op/opi`, `shape`, `alloc`, `getf/setf`, `grow_*`, `label/br`, `ret`, `finish`), compiling directly to tier-0 stencils or tier-1 handlers |
| `actor` & `extern` | unified Actor + C FFI (`actor.spawn`, `self`, `send`, `recv`, `try_recv`, `ask`, `reply`, `join`, `c_open`, `c_fn`, `c_struct`; declarative `extern "libm.so.6" libm = def fun sqrt(dbl): dbl end`): OS-thread VM actors with isolated Immix heaps and flat shaped wire frames, JIT-erased unboxed VM→C calls (`CALL_FFI_*`), and C→VM messaging via `src/tilevm_actor.h` |
| `print e` | a form: prints the whole expression (invoking `@str` if defined); its value is nil |
| `+ - * / ..  == != < <= > >=`, `-x` | infix with the usual precedence (`..` between `+ -` and comparisons, right-associative); application binds tighter; comparisons do not chain |
| `nil true false`, `42`, `1.5`, `"hi"` | literals; `--` comments; newlines (or `;`) end lines |

- **Telling forms apart:** `do(` with the parenthesis touching is a lambda; `do` followed by a space or newline is an opened block (so `do (x) … end` is a block whose first line is `(x)`). `g[i]` with `[` touching is indexing; `f [1, 2]` with a space passes a `grow` literal to `f`. `a@meta` touching is meta-field access; `f @grow` with a space passes `@.grow`. After `fun`, one name then `do` (or a line-ending colon, or another `fun`) is a bare parameter; two names (`fun name x`) or a name touching `(` (`fun name(…)`) is a named function. A line-ending colon right after a function's parameters is its `do`; after anything else it is an opened block. `def` always makes a table.
- **Boundaries of an application:** a newline, `end`, `endall`, `then`, `else`, `in`, `)`, `,`, `=`, and infix operators. A newline right after an infix operator, `=`, `,` or `(` does not end the expression. `-1` touching its operand after a space is a negative atom (`f -1`); write `n - 1` to subtract.
- **Arity:** juxtaposition needs a known callee whose first stage takes exactly one parameter (each further argument applies the next curried stage); a parenthesized call passes exactly its arguments. Both are compile errors for known functions; calls through values check arity at run time.
- **Names:** top-level functions are bound before the top level's lines (mutual recursion). Top-level values are globals. Functions, lambdas, and opened blocks capture enclosing locals and parameters lexically at any nesting depth (flat capture-by-value, exact because `let` bindings are immutable; mutable shared state uses tables). In nested opened blocks, lexical names (including captured locals) resolve before the innermost block's vocabulary.
- **Truth:** only `nil` and `false` are false (the VM's rule, §3); comparisons give booleans.

### 17.2 Compilation (Transition-1 Partial Evaluation & Residualization)

- **Unified PE lattice (`Fact`, mirroring Transition-2 `Slot` in `jit.c`):** one pass over the AST evaluates statically known values and emits residual stack wordcode only for dynamic expressions (`--no-pe` disables Transition-1 PE for differential verification):
  - **Direct scalar folding (`F_VAL`):** `N_BIN`, `N_NEG`, `N_IF`, and dead loops fold directly via the shared `prim_fold1`/`prim_fold2` functions (zero thunk overhead); immutable `let` bindings of known scalars/functions need no storage (`V_NONE`, zero captures). Mutable string literals/concats are only baked as shared immortal `N_CONST` when `once == 1` (top-level outside loops).
  - **Virtual records (`F_VOBJ`):** provably unescaped, unmutated `def … end` tables without `@meta` track per-field facts even in mixed static+dynamic records (folding `m.pi` and `m.fn` while residualizing only dynamic fields); pure all-known non-escaping tables are eliminated completely (zero `NEWOBJ`/`SETF`).
  - **Known calls (`F_FN`, `F_CLO`):** a call whose callee is known (a named function, a function literal, a `let`-bound closure) is partially evaluated one stage at a time from the callee's unevaluated body (snapshot when parsing ends): a body that is a function literal is beta-reduced into the caller, so partial and full applications of curried functions build no closures; a body reading outer locals is called through its lambda-lifted version (those locals as leading parameters, memoized per function), so a curried self tail call is a loop; constant applications fold at comptime. No curry special case.
  - **Main-VM comptime (`jit_comptime`):** closed expressions requiring VM execution (`union`, `extern`, top-level constructors, pure function calls) run on **the main VM, on the tier chosen by `--ct-tier` (default: tier 0, copy-and-patch)**. The sandbox is two micro-op templates in `gen/semantics.qz`, so both tiers get them: `CT_CHECK` (emitted by the LBBV only where it cannot prove a value fresh or immutable; calls `vm_ct_verify` in `runtime.c`) and `CT_ABANDON`. Comptime may read only objects that cannot change before runtime and may mutate only objects it allocated; anything else abandons the fold and the code stays residual. Allocation uses transactional `OF_CT_FRESH` immortal GC commit/rollback, and thunks are cleaned up with `asm_pop_thunk`.
- **Honest nested currying & proper `TAILCALL`:** `fun f a b (c: T): R = body` and `do(a)(b)(c) expr` parse directly as honest nested functions (zero parser worker transformation). Tail-position calls emit `TAILCALL_STATIC` / `TAILCALL_S` (reusing `fp` and `g_vm.cf` with O(1) stack across JIT via `vm_tailcall_dyn`, Tier-1 interp, and the stack VM). On Tier-0 JIT, curried self tail-calls (`count (i + 1) (acc + 2)`) inline the outer stage into a zero-alloc `K_VCLO` and tail-jump directly back to the inner stage's unboxed entry version (`TAILCALL_VCLO`).
- **Closures & `var`:** a function or block that references enclosing locals emits `NEWCLO @f` + `SETU i` for each captured variable (or enclosing upvalue) and reads them with `GETU i`. Capturing a `let` copies its value (free); capturing a `var` automatically boxes that `var` in a 1-field cell `{v = init}` shared across closures. Uncaptured `var`s stay in registers/locals with zero allocation. A local `let f = with …` that captures becomes a local variable holding the closure; self tail calls still compile to `JMP TOP`, and non-tail recursive references capture `f` itself via a self-upvalue (`DUP; DUP; SETU`).
- **Meta layer (`@`) and `@micro`:** `o@meta` is stored in `Shape.meta` (traced by `shape_trace`), so reading `o@meta` folds to `CONST`, writing a constant metatable emits `SET_SHAPE`, and constant hook closures (`@add..@ne`, `@neg`, `@call`) inline directly into the caller via `GUARD_SHAPE_K` + `IFrame` (`ret_dst`). `@micro` exposes verified micro-op construction via `Proto.cfunc` (`CALL_C`), producing callable `ObjClosure*`s targeting tier 0 (JIT stencils) or tier 1 (interpreter handlers, also run by the stack VM).
- **Inner-to-outer variable homes:** with register windows a call overwrites only its argument registers `r0..r(m-1)` and `r0`. Innermost loops claim registers first (floats preferring double-home registers `r0..r4` → `f0..f4`, non-floats preferring `r5..r7`); outer locals and parameters take remaining free registers `r<k>` with `k ≥` every call arity bound in scope, spilling to frame locals only when no register is free. Self tail calls aren't calls: they evaluate the new arguments and `JMP` to the function's start, so a loop's variables stay in registers.
- **Scratch discipline (the verifier's rules):** the scratch stack never exceeds 3 and is empty at every call. An operand that would overflow it, or that contains a call while values are pending, is evaluated into a temporary local. Operands that only read variables may be reordered, deepest first; one call-containing argument is evaluated first, straight into its destination, when the others only read variables.
- **Peepholes:** `x ± k` with small k is `ADD_SI`/`SUB_SI`; a literal bound to a register is `MOVI_R`/`MOVK_R`. In a self tail call, an argument equal to its own parameter costs nothing, and `p ± k` into `p`'s register is an in-place `ADD_RI` after the other arguments have read the old value.

### 17.3 Verification and results

- `tests/t30–t61*.qz` (t32: flat closures, currying, recursion; t36: lambdas and brackets; t37: `@` meta layer, operator/call inlining, `@get`/`@set`/`@sym`; t38: `var` including captured shared cells + `for`; t39: `@micro` staged DSL across all tiers; t40: root `@` meta, primitive `grow`, strings, `..`/`@concat`/`@str`, `@micro` grow ops; t41: concurrent VM actors, JIT-erased VM→C FFI, C struct actors, and C→VM producer thread; t42: first-class global types & callable constructors, progressive typing `(a: T): Ret`/`is T`/`@check`, bodyless `fun` signatures, `@micro` struct params, and declarative `extern`; t43: `union` + switch via application, wildcard `_`, reusable handler tables, recursive AST unions, structural `@eq`/`@str`, and JIT-inlined polymorphic dispatch; t44: Lua/Microbe `o:m` methods, chaining, multi-hop `@get` prototype folding/inlining, and string methods; t45: compile-time folded strings surviving collections, §11; t46–t48: parenthesized parameter lists `(a: T, b): Ret`, their return check, and `fun name(…)`; t49–t53: symmetric currying & parameter rules (`fun vol a b c`, `do(a)(b)`); t54–t57: the call rule — unary juxtaposition, `f(a, b)`, methods, constructors, and the rejected forms; t58: multi-return `0..8`, `RET_PASS`, multi-`let`/`var`/parallel swap, pure 0-value termination, unified `for`, general `@iter` on tables & `grow`, and `VRet` virtual-register edge cases; t60: Transition-1 unified PE — scalar folding, `F_VOBJ` virtual records, partially evaluated known calls, main-VM `jit_comptime` purity/mutability boundaries, and `--no-pe` equivalence; t61: proper O(1)-stack `TAILCALL` across mutual recursion, dynamic/closure ping-pong, honest nested 3-stage curried tail recursion, multi-return forwarding, inlined tail calls, and `@call` hooks): each output must equal its `.expect` file in every mode (`tests/run.sh`).
- `examples/`: `tour.qz`, plus seven larger programs — `turtle.qz` (Logo/fractal geometry), `raymarch.qz` (3D SDF CSG & raymarcher, 1,536 rays), `pipeline.qz` (push-based stream/query transducers), `autodiff.qz` (`@`-meta dual-number AD + Newton + 2D Rosenbrock GD using ordinary `+ - * /`), `micro_dsl.qz` (a staged `micro` DSL written in Quartz on `@micro` + `@` metas), `markup.qz` (a Markaby-style document builder: one opened-block document rendered as HTML or as Markdown by swapping the vocabulary), and `actors.qz` (parallel 4-actor numerical integration + 200k JIT-erased C `hypot` calls + zero-copy `grow(f64)` to C + C physics struct actor + external C thread streaming events back into a VM actor).
- `tests/fuzz_lang.lua`: random programs (calls in every operand position, up to 5 arguments, lets, ifs, objects, self tail loops) are evaluated by a reference evaluator and run by `quartz` in 5 modes. **7,800+ programs, 0 mismatches** (4,500 of them after register windows).
- **Benchmarks** (`bench/*.qz`, column `jit-qz` of `bench/run.sh`, best of 7 ms; hand-written `.qasm` in parentheses): fib 17 (18), loop 57 (50), dbl 84 (84), field 41 (39), inline 58 (85), alloc 42 (41). Before register windows inline was 112; register windows took it to 64, liveness to 58.
  - **loop:** the micro-op loop is identical to the hand-written one (two `ADD_RI`s and a fused compare-and-branch); the remaining 10% is unexplained, probably code placement.
  - **inline:** with register windows `go`'s counter and accumulator stay in r2 and r1 across the inlined `add3`, which writes only r0, so nothing is saved: 112 → 64 ms. The hand-written `bench/inline.qasm` predates the change and keeps its counter in a frame local (87); rewritten with the counter in r1 it runs in 59. With liveness, the dead copy of `add3`'s result into r0 is gone; the loop is `ADD_RI t0, r1, 3`, `ADD_RI r2, r2, 1`, `MOV_RR r1, t0`, `JMP`.

### 17.5 Staging hooks

Code generators (the C DSL) are Quartz programs run at compile time over **symbolic values**: a symbolic
value is a table whose metatable defines staging hooks, and the ordinary constructs then emit code instead
of computing. Known values still compute, so unrolling, specialization and macros need no separate API.

| construct | hook calls, in order |
|---|---|
| `if c then a else b end` | `c.@if(c, 0, nil)`, `a`, `c.@if(c, 1, va)` (only with an `else`), `b`, `c.@if(c, 2, vb)` → the if's value |
| `for c do body end` | `c.@while(c, 0, nil)`, `body` once, `c.@while(c, 2, nil)` |
| `for x in e do body end` | `x = e.@for(e, 0, nil)` (more variables: further results), `body` once, `e.@for(e, 2, nil)` |
| `return v` inside a staged construct | that construct's hook with phase 3 and `v`; generation goes on after that branch |
| `not v` | `v.@not(v)` |
| `a and b`, `a or b` | `a.@and(a, b)`, `a.@or(a, b)` |
| `let x = v`, `var x = v`, word declarations | `x` binds `v.@let(v, "x", is_var)` (`is_var` true for `var`; not for literals, tables and functions written in place) |
| `x = e` on a `let` name or a word-declared name (`var u32 m = 0`) | `x.@assign(x, e)` (a `let` without the hook: "immutable" error; a word-declared `var`: plain assignment) |
| a call result dropped as a statement | `v.@discard(v)` |

The compiler runs a staged construct's parts in order and calls the hook between them: branch and loop
code is shared with the normal path (a hidden local holds the staged value or nil), no closure is created,
and the hook call saves and restores the scratch stack and r0..r2 around itself (functions define r0..r2 at
entry). **A construct whose hook name appears nowhere in the program (imports included) compiles exactly as
before**: hooks are fields written literally, so the compiler knows statically which ones can exist, and
programs that define none pay nothing.

**`@sig`.** A decorator before `fun` (`export fun f(p: T): R = …`) whose metatable has `@sig` is told the
function's signature first, like `@named` tells the name: `deco.@sig(deco, [name = "f", params = ["p"],
types = [T], ret = R])` replaces it; the types are evaluated where the function is defined. A code generator
uses it to stage the function on symbolic parameters. Type annotations (`p: T`, `): R`) accept a word
applied to atoms: `p: ptr Body`, `xs: arr u8 4`.

`return [e]` (§17.1) is optional: a function's last value is its result, `return` leaves early. It is a
statement; inside a block it returns from the enclosing `fun` (§17.5.2). `@.error(msg)` raises a runtime error
with a message.

### 17.5.1 Variadic functions

`fun f(a, rest...) = …` (also anonymous `fun (xs...) do … end` and `do(xs...) e`): the last parameter receives
the arguments from there on as a list (possibly empty). `f(a, xs...)` spreads a list as the last arguments
(`@.apply(f, a, xs)`). A static call is packed by the compiler; a dynamic call by the VM where it checks arity
(`vm_pack_varargs`: the hook callers). A variadic function's proto is ordinary (its
`nargs` counts the rest parameter) with `vararg = 1` in its header (`func f = [params = 2, vararg = 1]`); the
JIT's known-arity fast paths skip such protos, and a program with a variadic function routes dynamic calls
through the generic call (as a program with metatables does). Programs without one are unaffected. A known
callee taking any number of arguments (a variadic function, a builtin with `nargs = 255` such as `@.apply`) is
called through the generic call in every program: the JIT's exact-arity guard is only for exact arities.

Argument lists keep their values as passed: a list the compiler packs is `grow.new boxed` (`GK_VAL`, as in
`vm_pack_varargs`), never the number-widening kind of a list literal, so `f(1, 9, 0.5)` gives a rest list holding
the int 9.

### 17.5.1.1 More than 8 parameters

The VM passes 8 arguments (`r0..r7`); the language takes up to 255 parameters and arguments. A stage with more
than 8 parameters keeps its first 7 in registers and receives the rest as a list in its 8th parameter: its proto
has `nargs = 8` and `over = N` (the list's length; header `func f = [params = 8, over = N]`), and is not variadic,
so the generic-call routing of variadic programs does not apply. On entry the function checks that the 8th value
is a list of N and unpacks it into the parameters (with their type checks). A known call packs the arguments past
the 7th (`check_call`); a call of an unknown callee with more than 8 arguments is `@.apply(f, [a…])`, which packs
for an `over` callee and reports wrong arity otherwise; a method's receiver counts as a parameter. A self tail
call assigns the parameters directly and jumps past the unpacking: it is a loop without a list. A lambda-lifted
function (§17.2, known calls) whose captures and parameters exceed 8 uses the same layout. A rest parameter cannot follow
more than 8 parameters.

### 17.5.2 Non-local `return` and `defer`

`return e` leaves the innermost **`fun`**: blocks (`do … end`, a trailing `:`, `do(x) e`) are transparent, so a
block's `return` unwinds every frame up to its function (library functions like `each`, builtins calling
back) and that function returns `e`. Calling an escaped block that returns, after its function returned, is
an error. `defer s` (a statement, or `defer do … end`) runs when the innermost `fun` exits — normally, by
`return`, or by a non-local return unwinding through it — last deferred first; names are captured as in
closures. So cleanup lives in the library function: `fun with_mutex m blk = lock m; defer unlock m; blk nil`.

A function with `defer` or with a block that returns is a *scope*: its body runs as
`@.scope(token, defers, fun () do body end)`; `defer s` pushes `fun () do s end` onto `defers`; a block's
`return e` is `@.return_to(token, e)`, which jumps (setjmp/longjmp) to the innermost catch record that is its
target, has defers to run, or is a trap; that record restores the VM state saved at its entry (call frames,
GC roots, `g_r7`), runs its defers and returns, or forwards the return outward.
`@.trap_return(f, arg)` catches any return passing through it (`[returned, value]`): a code generator's
blocks use it (in `lib/c.qz`, a `return` inside `case`/`scope` is a C return and generation goes on). Inside a
staged construct a block's `return` is that construct's phase 3, as in the function itself. Functions with
neither compile as before. Errors still end the program and do not run defers.

### 17.6 `lib/c.qz`: C as staged Quartz

`import lib.c` gives `c`. `c.unit gc = do … end` generates `gc.c` (`c.header vm = do … end`: `vm.h` with a
guard); the block's unknown names are the unit's own names (enum members), then the C words below, else an
error. A unit's value has `text` and `write(dir)`. Declarations are pending until bound, so decorators apply
first; C function bodies are staged when the unit closes (recursion, mutual recursion, automatic prototypes).
The library itself never binds a C value with `let`/`var` nor compares one with `==` (the hooks would emit C).

| group | words |
|---|---|
| preprocessor | `include std.sys.mman` (`<sys/mman.h>`), `include local.vm` (`"vm.h"`), `define K = 64`, `static_assert(c, "msg")` |
| types | `void bool char schar uchar short ushort int uint long ulong llong ullong i8 u8 i16 u16 i32 u32 i64 u64 f32 f64 usize isize uintptr intptr cstr`; `ptr T`, `const T`, `volatile T`, `restrict T`, `arr T n`, `flex T`; a Quartz signature `fun (A, B): R` is a function type, `variadic (fun (cstr): int)` |
| type declarations | `struct S = [f = T, _ = union [ … ]]` (`_`: an anonymous member), `union U = [ … ]`, `enum E = [A = 0, B = 1]` or a computed list of `[name = "A", val = 0]` (members are unit names, `E.A`, `E["A"]`), `type V = u64`, `type T = opaque`, `struct S = forward` then `complete S [ … ]`, `struct S = extern [ … ]` (a header's record: fields known, nothing emitted) |
| storage | `var T x = e` (unit level: `static`), `let T x = e` (a const object: `const char *const names[4]`), `= undef` (no initializer), `= zero` (`{0}`), `= [f = 1]` / `= [1, 2]` (initializer lists), `extern var T x = undef` |
| functions | a C function is a `fun` with a decorator: `static fun`, `export fun`, `inline fun` (`static inline`); `extern f = fun (A): R` declares one; an undecorated `fun` is a generation-time helper (its uses inline into the C) |
| decorators | `export static inline extern tls tls_le noreturn noinline cold hot used`, `aligned(16)`, `section("s")`, `attr("…")`, `cname("sym")` (a C symbol other than the Quartz name) |
| expressions | operators, `p.f` (`->` through pointers), `p[i]`, `T e` (cast), `T [f = 1]` (compound literal), `char "a"`, `null`, `ref x`, `deref p`, `sizeof T`/`sizeof e`, `alignof T`, `offsetof S.f`, `select(c, a, b)`, `atomic.load/store/add/cas/fence`, `musttail(f(x))` (with `return`), `leave v` (a C `return` from a generation-time helper) |
| statements | `if`, `for c do`, `for i in range(a, b[, step])`, `for i in down(hi, lo)`, `for forever do`, `return`, `x = e`, call statements; `switch x:` with `case 1:` / `case(2, 3):` / `default:` blocks (`fallthrough ()`), `break ()`, `continue ()`, `label l = undef` / `goto l` / `place l`, `scope do … end`, `asm "…"` |
| escapes | `raw.expr(T, "…")`, `raw.stmt "…"`, `raw.decl "…"`, `raw.type "…"` |

C function values, `range` and `case` take any number of arguments as ordinary variadic Quartz functions.
See `tests/t67_lang_c_unit.qz` for every word and the C it generates.

### 17.4 Differences from Microbe (the inspiration)

- **Functions are `fun`, tables are `def`** (`fun x do … end`, `fun (a, b) do … end`, `def x = 1 end`) instead of `|a b| … end` and arrows; short forms are `do(a, b) e` lambdas and `[x = 1]` tables. Currying is a `fun` chain (`fun a fun b do … end`) instead of `|a|b|`. Types are progressive (`fun (n: int): int`). `endall` is new.
- **Loops & iteration:** unified `for` (while, stateful `for a = e1, b = e2:`, iterator `for x, y in iter:`, and stateful fold `for acc = 0, x in iter:`) with pure 0-value termination (empty branch stops, no `break` keyword) and general `@iter` protocol.
- **Not yet, because the VM lacks them:** modules, `eval`, varargs.
- **The VM's semantics, not Microbe's:** `nil`/`false` are false and comparisons give booleans (Microbe: only 0 is false, comparisons give 1/0). Integers are int32, promoting to double on overflow (Microbe: 48 bits). `print` answers nil (Microbe: 0). `fun` and `def` are keywords.
