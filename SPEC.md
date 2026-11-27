# QuartzVM (`qvm`) & Quartz (`quartz`) — Architecture and Specification

Quartz is a small, dynamically typed, lexically scoped language implemented across two staging transitions over **QuartzVM (`qvm`)**, a self-hosted virtual machine built from declarative specifications (`boot/spec/` and `gen/semantics.qz`), a subset-C compiler (`lib/c.qz`), a two-mode stack VM (`sv_*` concrete + `ss_*` symbolic), a single-pass Lazy Basic-Block Versioning (LBBV) JIT, and a copy-and-patch native stencil generator.

`SPEC.md` is the normative architectural specification of the current codebase, unifying the VM core, the symbolic stack-VM partial evaluator (originally in `PE.md`), the region/scope-stack allocation model (`GC.md`), the LBBV JIT, and the Quartz frontend and staging system.

---

## 1. Two-Transition Staging Architecture

Compilation and execution form a tower of small, well-separated representations:

```
  Source (.qz)
      │  [boot/lang.qz]  lex, parse, resolve, AST lowering, sa_* scope proof
      ▼
  Wordcode Protos (in memory or .qasm)
      │
      ├──► Transition 1: Symbolic Stack VM  [boot/sym.qz + gen/semantics.qz (ss_*)]
      │       Interprets the stack VM symbolically on Tier 1:
      │       • known words      = ordinary runtime Val values
      │       • unknown words    = SYM_U(loc) (0x7FFC)
      │       • virtual objects  = SYM_V(id)  (0x7FFD)
      │       Traces, constant-folds, beta-reduces, specializes cyclic calls,
      │       and serializes surviving compile-time heap graphs to residual bytecode.
      │       (Default for `quartz emit`; opt-in via `--pe` for `quartz run`.)
      ▼
  Residual Wordcode (.qasm text or direct Proto graph in memory)
      │  [boot/asm.qz]   lex/parse (if .qasm), verify, thread, shape fixpoint
      ▼
  Transition 2: Execution Tiers  [qvm / runtime]
      ├── --tier=stack  : Direct threaded stack VM (`sv_*` handlers or SVM stencils)
      ├── --tier=interp : LBBV-compiled micro-ops on Tier 1 switchless dispatcher
      └── --tier=jit    : LBBV-compiled micro-ops lowered to x86-64 copy-and-patch
                          machine code (`stencils.bin`, default)
```

### Design Principles

1. **Single source of semantics (`gen/semantics.qz`).** Every primitive (`PRIMS`, 20 ops), every wordcode instruction (`BC`, 76 entries / 139 encoded opcodes grouped into 51 `CLS_*` classes), every micro-op family (`317` `UopBase` families expanding to `103,076` concrete templates/stencils), every concrete stack-VM handler (`484` `sv_*` handlers + `970` stack-VM stencils), and every symbolic stack-VM sibling (`ss_*` handlers + `svm_sym_leader`/`svm_sym_exit`) is generated from one Quartz program (`gen/semantics.qz`).
2. **One symbolic VM per VM.** Partial evaluation does **not** live in an ad-hoc AST abstract interpreter or separate AST JIT. Transition 1 runs a symbolic sibling (`ss_*`) of the stack VM (`sv_*`) on Tier 1 directly over `Val` words. All pure arithmetic, shape/table/grow mechanics, closure creation, metatable lookup, and tail calls reuse the concrete runtime (`prim_fold*`, `table_get`, `table_set`, `ObjShape`, `ObjGrow`, etc.).
3. **Bytecode is statically scoped and register-partitioned.** Every `.qasm` function passes a static single-pass verifier (`boot/asm.qz`) guaranteeing bounded expression stack depth (`0..3`), balanced lexical scope enter/exit depth (`sdep`), immutable closed-over captures (`fresh`), and exact operand/return liveness (`live`, `ret_live`).
4. **Type and allocation specialization without profiling feedback.** Transition 2 specializes blocks solely via Lazy Basic-Block Versioning (LBBV) driven by runtime observations and stub-triggered recompilation, guarded by typed + constant object shapes (`shape_epoch`), without a separate tracing loop profiler.

---

## 2. Build, Bootstrap, and Repository Layout

| Path | Role |
| :--- | :--- |
| [`Makefile`](file:///home/cperion_ext/dev/quartzvm/Makefile) | Builds `quartzvm`, `qvm`, `quartz`, `build/c_actor_plugin.so`, and generated C/stencil artifacts (`bootstrap`, `seed`, `test`, `clean`) |
| [`src/objs.h`](file:///home/cperion_ext/dev/quartzvm/src/objs.h), [`src/vm.h`](file:///home/cperion_ext/dev/quartzvm/src/vm.h), [`src/tilevm_actor.h`](file:///home/cperion_ext/dev/quartzvm/src/tilevm_actor.h) | Hand-written C headers defining the ABI, value tagging, object headers, VM globals, and C->VM actor FFI |
| [`boot/spec/model.qz`](file:///home/cperion_ext/dev/quartzvm/boot/spec/model.qz) | Single-source struct & GC schema (`OBJECTS`, `PRIM_TYPES`, `IARG_NAMES`, `VM` & `MODEL` vocabularies) |
| [`boot/spec/cli_spec.qz`](file:///home/cperion_ext/dev/quartzvm/boot/spec/cli_spec.qz) | Shared CLI flags and help printer for `qvm` and `quartz` |
| [`boot/spec/jit_spec.qz`](file:///home/cperion_ext/dev/quartzvm/boot/spec/jit_spec.qz) | `JIT_VOCAB` micro-op encoders (`U1`..`UGFFF`), store helpers, and declarative 2/3/4-op superinstruction fusion rules |
| [`boot/spec/lang_spec.qz`](file:///home/cperion_ext/dev/quartzvm/boot/spec/lang_spec.qz) | Quartz tokens, 22 keywords, 13 builtins, 10 compiler hooks (`@if`..`@sig`), 43 AST node kinds, unary/binary folds |
| [`gen/semantics.qz`](file:///home/cperion_ext/dev/quartzvm/gen/semantics.qz) | Generates `sem_gen.{c,h}`, `int_table.c`, `st_int_*.c`, `st_jit_*.c`, `stencils_gen.h`/`stencils.bin`, `svm_gen.c`, `st_svm.c`, `svm_stencils_gen.h`/`svm_stencils.bin` |
| [`boot/shape.qz`](file:///home/cperion_ext/dev/quartzvm/boot/shape.qz) | Typed + constant hidden-class shape tree (`MAX_SHAPES = 65536`) and widening |
| [`boot/gc.qz`](file:///home/cperion_ext/dev/quartzvm/boot/gc.qz) | Per-actor Immix mark-region allocator, TLS scope stacks `g_sstk[2]`, thread roots |
| [`boot/runtime.qz`](file:///home/cperion_ext/dev/quartzvm/boot/runtime.qz) | TLS VM globals (`g_vm`, `g_alloc`, `g_r7`), dispatcher entrypoints, profiler/stub trampolines |
| [`boot/value.qz`](file:///home/cperion_ext/dev/quartzvm/boot/value.qz) | Diagnostics (`vm_error`), inline frame formatting, primitive fallback, property/metatable dispatch, `type_matches` |
| [`boot/grow.qz`](file:///home/cperion_ext/dev/quartzvm/boot/grow.qz) | `ObjGrow` dynamic typed vectors, strings, first-class types & unions, iterators, `NlRec` (`return`/`defer`), `@.apply`/`@.io`/`@.args` |
| [`boot/actor.qz`](file:///home/cperion_ext/dev/quartzvm/boot/actor.qz) | Isolated actor threads, `WireVal`/`ActorBox` mailboxes, typed `extern` FFI (`d->d`..`gi->d`), `CLayout` C structs |
| [`boot/micro.qz`](file:///home/cperion_ext/dev/quartzvm/boot/micro.qz) | `@micro` runtime Proto builder and `vm_mk_builtin` |
| [`boot/svm.qz`](file:///home/cperion_ext/dev/quartzvm/boot/svm.qz) | Stack VM loader, direct-threading (`svm_thread`), symbolic-threading (`svm_thread_sym`, `SymCode`) |
| [`boot/sym.qz`](file:///home/cperion_ext/dev/quartzvm/boot/sym.qz) | Symbolic Stack VM runtime (`sym_rt`, `sym_run`, `sym_run_chunk`), virtual heap, trace specialization, rollback |
| [`boot/asm.qz`](file:///home/cperion_ext/dev/quartzvm/boot/asm.qz) | `.qasm` assembler, static verifier, bytecode serializer (`asm_dump`), `shape_pure` fixpoint (`asm_finish`) |
| [`boot/jit.qz`](file:///home/cperion_ext/dev/quartzvm/boot/jit.qz) | LBBV JIT compiler (`Slot`, `VClo`, `VRet`, `KShape`, superinstruction window, lazy stubs, epoch guards, Tier 0/1 emitters) |
| [`boot/lang.qz`](file:///home/cperion_ext/dev/quartzvm/boot/lang.qz) | Quartz lexer, Pratt/recursive parser, resolver, AST lowering, `sa_*` scope-allocation pass, `@load*` chunk compiler |
| [`boot/qvm_main.qz`](file:///home/cperion_ext/dev/quartzvm/boot/qvm_main.qz), [`boot/quartz_main.qz`](file:///home/cperion_ext/dev/quartzvm/boot/quartz_main.qz) | Executable entrypoints (`qvm` and `quartz`) |
| [`lib/c.qz`](file:///home/cperion_ext/dev/quartzvm/lib/c.qz), [`lib/qasm.qz`](file:///home/cperion_ext/dev/quartzvm/lib/qasm.qz), [`lib/staged.qz`](file:///home/cperion_ext/dev/quartzvm/lib/staged.qz) | Self-hosted subset-C emitter, dual-backend `.qasm` DSL (`qasm.text`/`qasm.jit`), and typed multi-stage Quartz (`staged`) |
| `src/gen/seed/` | Pre-generated seed C and stencil files for Stage 0 compilation without a pre-existing `quartz` binary |

### Build Pipeline

- **`make` / default build:** Compiles `src/gen/seed/*.c` plus `boot/*.qz` (which are compiled to C via the seed or `make bootstrap`) with Clang (`-O2 -fno-strict-aliasing`, `-ffreestanding`/tail-call friendly flags in `STFLAGS`/`ITFLAGS`/`RTFLAGS`, `-no-pie -rdynamic -lm -pthread -ldl`), producing `quartz`, `qvm`, `quartzvm` (symlink/build alias), `build/c_actor_plugin.so`, and `build/svm_stencils_gen.h`.
- **`make bootstrap`:** Uses `./quartz` to compile `gen/semantics.qz` and `boot/*.qz` (`lib/c.qz`) into `build/`, splits the template tables across `NCHUNK = 16` translation units (`st_int_0..15.c`, `st_jit_0..15.c`), compiles them with Clang to ELF `.o` objects, extracts raw x86-64 machine code stencils (`extract` -> `stencils_gen.h`/`stencils.bin`; `extract-svm` -> `svm_stencils_gen.h`/`svm_stencils.bin`), and links the fresh binaries.
- **`make seed`:** Copies the regenerated artifacts from `build/` into `src/gen/seed/`.

---

## 3. Machine Model and Calling Convention

QuartzVM targets **x86-64 Linux (SysV / ELF64)**.

### Custom Register Calling Convention (`VM_CC`)

Both Tier 1 threaded micro-op handlers and Tier 0 copy-and-patch native stencils share Clang's `preserve_none` calling convention (`VM_CC`), keeping VM state resident in hardware registers across transitions with guaranteed tail calls (`VM_MUSTTAIL`):

- **Architectural VM register file:**
  - **11 GP register slots (`NREGS = 11`):** `r[0..7]` are the 8 architectural GP value registers exposed to bytecode (`r0..r7`); `r[8..10]` (`REG_T0 = 8`..`10`) are VM-internal temporary registers used by LBBV lowering and superinstructions.
  - **8 SSE/XMM floating-point slots (`NFREGS = 8`):** `f0..f7` hold unboxed IEEE-754 `double` values (`REP_F`).
- **Pinned interpreter state (`VM_ARGS` / `VM_IARGS`):** Pointers to the `regs` array (or pinned GPR register banks inside `preserve_none` templates), current `pc`/micro-op pointer, `fp` (frame pointer into `CallFrame[]`), `sp` (top of `Val` data stack), `globals`, `nrets` (multiple return count), `fregs` (FP bank for `VM_IARGS`), and TLS globals (`g_vm`, `g_alloc`, `g_r7`).
- **Scope allocator slow-path preservation:** Stack-and-region runtime helpers invoked from compiled code (notably `vm_salloc`) use `__attribute__((preserve_all))` so fast-path registers do not require caller spilling around slow-path slab allocation.

---

## 4. Value Representation and Symbolic Words

Every runtime value `Val` is an **unsigned 64-bit NaN-boxed word** (`uint64_t`):

| Word Pattern (Upper 16 bits / Value) | Tag Constant | Meaning |
| :--- | :--- | :--- |
| `<= CANON_NAN` (`0x7FF8000000000000`) or negative quiet IEEE floats | *(unboxed)* | IEEE-754 `double` (`NaN` canonicalized to `CANON_NAN`) |
| `0x7FF9_0000_0000_xxxx` | `TAG_SPECIAL` (`0x7FF9`) | Singleton constants: `nil`, `false`, `true`, `void` |
| `0x7FFA_0000_xxxx_xxxx` | `TAG_INT` (`0x7FFA`) | Signed 32-bit integer (`int32_t`) in low 32 bits |
| `0xFFFC_xxxx_xxxx_xxxx` | `TAG_PTR` (`0xFFFC`) | 48-bit heap pointer (`ObjHeader *`) in low 48 bits |
| `0x7FFC_xxxx_xxxx_xxxx` | `SYM_TAG_U` (`0x7FFC`) | **Symbolic Unknown word** (`SYM_U(loc)`, Transition 1 PE only) |
| `0x7FFD_xxxx_xxxx_xxxx` | `SYM_TAG_V` (`0x7FFD`) | **Symbolic Virtual Object** (`SYM_V(id)`, Transition 1 PE only) |

Additional runtime/symbolic sentinel:
- `SYM_RETS` (`0x10000`) marks variable/unknown multi-return counts inside the symbolic VM.

**Properties:**
1. Concrete runtime values (`TAG_SPECIAL`, `TAG_INT`, `TAG_PTR`, `double`) never collide with `SYM_TAG_U` or `SYM_TAG_V`.
2. Symbolic words never leak into Tier 0/Tier 2 user execution: before Transition 2, `boot/sym.qz` ensures every surviving virtual object is either eliminated (if dead/non-escaping) or materialized as a real heap constant in residual bytecode (`data` / `set.*`), and every unknown word lives purely as a stack/register/local slot manipulated by generated residual instructions.

---

## 5. Wordcode Format, `.qasm` Assembly, and Static Verifier

### 5.1 Instruction Encoding (`BC` and `u32` Words)

Every function (`Proto`) compiles to a stream of 32-bit unsigned bytecode words (`uint32_t *code`, length `ncode`). Word encoding reserves the low 8 bits (`[0..7]`) for the opcode (allowing **139** concrete opcode values across **76** `BC_*` definitions—`9` register-banked instructions expanding across `8` register variants `0..7` plus `67` unbanked opcodes—grouped into **51** `CLS_*` classes in [`src/gen/seed/sem_gen.h`](file:///home/cperion_ext/dev/quartzvm/src/gen/seed/sem_gen.h)). Immediate operands (`K` constants, register indices `A`/`B`, local slots, jump targets `T`, global indices, proto indices, arity/counts) pack either into upper bits of the instruction word or into trailing 32-bit words as defined by [`gen/semantics.qz`](file:///home/cperion_ext/dev/quartzvm/gen/semantics.qz).

Every `BC` entry carries a static effect signature `eff`:
- **`""` (pure):** Stack/register/local dataflow, arithmetic (`ADD_S`, `SUB_S`, `MUL_S`, `DIV_S`, comparisons, `CONCAT_S`, bitwise `% & | ^ << >> ~`), local/register moves, constants (`PUSH_K`, `PUSH_I`, literals), control-flow jumps (`JMP`, `JF`, `JT`). Note: division by zero raises a runtime error even though `DIV_S` is tagged pure for constant-folding (`prim_fold2` returns failure on error, letting the VM trap/residualize cleanly).
- **`r` (heap/state read):** `GETG`, `GETU`, `GETF`, `GETI`, `CHECK`, `IS`, `ITER`, `GET_RET`, `PUSH_NRETS`.
- **`w` (heap write):** `SETG`, `SETU`, `SETF`, `SETI`, `PUSH`.
- **`a` (allocation / scope):** `NEWOBJ`, `NEWGROW`, `NEWCLO`, `NEWOBJ_S`, `NEWGROW_S`, `SCOPE_ENTER`, `SCOPE_EXIT`.
- **`c` (call / transfer):** `CALL_STATIC`, `CALL_S`, `TAILCALL_STATIC`, `TAILCALL_S`, `RET`, `RET_N`, `RET_PASS`.
- **`W` (world / observable I/O):** `PRINT` (and calls to non-pure builtins).

### 5.2 Complete Instruction Groups (`BC` — 76 Entries)

| Category | Instructions |
| :--- | :--- |
| **Control / Meta** | `NOP`, `EXT` |
| **Banked Reg Ops (`r0..r7`)** | `PUSH_R`, `POP_R`, `INC_R`, `DEC_R`, `ADD_RI`, `MOVI_R`, `MOVK_R`, `LDL_R`, `STL_R` |
| **Locals & Stack** | `PUSH_L`, `POP_L`, `PUSH_I`, `PUSH_K`, `PUSH_NIL`, `PUSH_TRUE`, `PUSH_FALSE`, `DUP`, `DROP`, `SWAP` |
| **Binary Stack Ops** | `ADD_S`, `SUB_S`, `MUL_S`, `DIV_S`, `LT_S`, `LE_S`, `GT_S`, `GE_S`, `EQ_S`, `NE_S`, `CONCAT_S`, `MOD_S`, `BAND_S`, `BOR_S`, `BXOR_S`, `SHL_S`, `SHR_S` |
| **Stack-Imm & Unary Ops** | `ADD_SI`, `SUB_SI`, `MUL_SI`, `NEG_S`, `NOT_S`, `BNOT_S` |
| **Branches** | `JMP`, `JF`, `JT` |
| **Calls & Returns** | `CALL_STATIC`, `CALL_S`, `TAILCALL_STATIC`, `TAILCALL_S`, `RET`, `RET_N`, `RET_PASS`, `GET_RET`, `PUSH_NRETS` |
| **Iteration & Types** | `ITER`, `CHECK`, `IS` |
| **Globals & Upvalues** | `GETG`, `SETG`, `NEWCLO`, `SETU`, `GETU` |
| **Tables & Grows** | `NEWOBJ`, `GETF`, `SETF`, `NEWGROW`, `GETI`, `SETI`, `PUSH` |
| **Scope Stack Allocation** | `SCOPE_ENTER`, `SCOPE_EXIT`, `NEWOBJ_S`, `NEWGROW_S` |
| **I/O** | `PRINT` |

### 5.3 Quartz-DSL `.qasm` Assembly Format & Serialization

`.qasm` is both the human-readable/editable IR format accepted by `qvm` and emitted by `quartz --emit-bc`/`--qasm` (and `lib/qasm.qz`), and the wire serialization format for partially evaluated heaps (`asm_dump` / `asm_load`):

- **Module directives:** `module: <name>`, `entry <func>`, `global <name> [= <const>]`, `const <id> = <lit>`.
- **Serialized compile-time heap graph (from Transition 1 PE):**
  - `data table <id>` — allocates an immortal constant table.
  - `data grow <id> [<kind> <elem>...]` — allocates a constant grow array (`val`, `u8`, `i32`, `f64`).
  - `data clo <id> <proto> [<nupv>]` — allocates an immortal closure over `<proto>`.
  - `data path <id> <base> <segment>...` — reconstructs shared references across known object graphs.
  - `set.field <id> <key> <val>`, `set.meta <id> <meta>`, `set.grow <id> <idx> <val>`, `set.upv <id> <idx> <val>` — populates fields, metatables, elements, and immutable upvalues (supporting cyclic object graphs via forward declarations + `set.*` backpatching).
- **Functions & Prototypes:**
  - `proto <name> = [params = P, locals = L, upvs = U, vararg = ...]`
  - `define <name>: ... end` or combined `func <name> = [...]: ... end`
- **Mnemonics (`boot/asm.qz`):** Nested/flat forms such as `mov.i r0 1`, `add.s ()`, `add.si 1`, `call.static f (a, ...)`, `scope.enter.s0` / `scope.enter.s1`, `scope.exit.s0` / `scope.exit.s1`, `obj.new.s0` / `obj.new.s1`, `grow.new.s0` / `grow.new.s1`, `bind TOP`, `label L:`, `L:` targets, `jt L`, `jf L`, `jmp L`.

### 5.4 Static Verifier Guarantees (`boot/asm.qz`)

Before execution or JIT compilation, every `Proto` is statically verified:
1. **Stack discipline (`0 <= sd <= 3`):** Each instruction's stack effect must match uniformly at every merge point (`label`), keeping evaluation stack depth `sd` within `[0, 3]` and equal to `0` at every `RET*` / `TAILCALL*`.
2. **Scope stack discipline (`sdep`):** Tracks active region marks per stack (`S0`, `S1`); every path entering a scope must balance `SCOPE_ENTER` with `SCOPE_EXIT` before branch merges, and `sdep == 0` at every `RET*` and `TAILCALL*` (guaranteeing no leaked scope slabs across returns or tail calls).
3. **Register initialization (`defmask`):** Tracks an 8-bit `defmask` over `r0..r7` across basic blocks; reading an uninitialized register is rejected statically.
4. **Immutable capture (`fresh`):** `SETU` targets must only reference freshly created closures prior to publication/escaping, preserving upvalue immutability.
5. **Exact liveness (`live`, `ret_live`):** Computes backward liveness of registers/locals across CFG edges so the LBBV JIT never propagates dead slots across block boundaries or tail calls, and records `ret_live` masks for multi-return producers.
6. **Whole-program purity (`shape_pure`):** `asm_finish` computes the fixed point of which prototypes are free of side effects, consumed by the optimizer and verifier.

---

## 6. Runtime Frames and Stacks

Every invocation uses a compact `CallFrame` entry on the per-thread call stack (`CALL_STACK_DEPTH = 65,536` frames on the main thread; `4,096` frames on spawned actors) backed by a separate `Val` data stack (`DATA_STACK_SLOTS = 1,048,576` slots on main; `65,536` on actors):

- **Saved state per call:** Caller `Proto*`, saved continuation/PC, caller register window (`r0..r7`, saved around calls/spills), `nrets` & overflow return buffer for multi-return values (`RET_N`, `RET_PASS`, `GET_RET`), base index into the data stack (`fp->base`), optional vararg frame count, and current `ObjClosure*` (for upvalue resolution via `GETU`).
- **Inline frames (`jit_inline_frames`):** When Tier 0/Tier 2 self-inlines or call-inlines callees (`MAX_INLINE_DEPTH = 4`, `MAX_SELF_INLINE = 4`), `InlineSpan` metadata maps native machine PCs back to virtual call frames so runtime stack traces (`vm_error`) remain faithful without materializing physical frames on fast paths.

---

## 7. Transition 1: Scope Allocation & Symbolic Stack VM Partial Evaluation

Transition 1 executes in [`boot/lang.qz`](file:///home/cperion_ext/dev/quartzvm/boot/lang.qz) (`sa_pass`) followed by [`boot/sym.qz`](file:///home/cperion_ext/dev/quartzvm/boot/sym.qz) (`sym_run` / `sym_run_chunk`) when `quartz emit` runs (unless `--no-pe` is passed) or when `quartz run`/`check` is invoked with `--pe` (or `--pe-budget` / `--pe-rec`).

### 7.1 AST Scope Allocation Analysis & Specialization (`sa_pass` in `boot/lang.qz`)

Right after AST lowering and before bytecode emission, `sa_pass` proves which `table` (`N_TABLE`) and `grow` (`N_GROW`) allocations never escape their enclosing function scope:

- **Two region stacks (`S0`, `S1`):**
  - **`S0` (inner/body scope):** Non-escaping temporary objects whose lifetime ends cleanly before or at function exit (`SCOPE_ENTER`/`SCOPE_EXIT` bank `0`).
  - **`S1` (return/destination scope):** Destination-passed or caller-borrowed objects (`sa_version`) whose allocation belongs to a caller-supplied region (`bank 1`).
- **Conservative escape analysis (`sa_analyze`):** Tracks every local variable and temporary node, marking allocations as escaping if assigned to a `var`, stored into a global, field (`SETF`), grow array (`SETI`/`PUSH`), closure capture, non-local `return`/`defer` exit, loop-carried outer reference (unless safely scoped per loop body), or dynamic call not proven non-escaping. Loops that contain non-escaping allocations receive their own inner `SCOPE_ENTER`/`SCOPE_EXIT` pair so temporary objects inside tight loops never accumulate memory until function exit.
- **Destination specialization (`sa_version`):** Functions that allocate and return a freshly constructed `table` or `grow` can be cloned into a caller-destination variant taking an explicit pre-allocated target or `S1` region, keeping allocations off the Immix GC heap.

### 7.2 Partial Evaluation via Symbolic Stack VM

Quartz's partial evaluator realizes the classic Futamura projection directly on bytecode:

```
Source (.qz) ──► plain lowering ──► Wordcode Protos
                                          │
                                          ▼
                          Symbolic Stack VM  [ss_* + sym_rt]
                     (the symbolic sibling of Stack VM sv_*)
                                          │
                                          ▼
                   Residual Wordcode + Serialized Constant Objects
```

The interpreter loop IS the concrete stack VM (`sv_*`) with a generated symbolic sibling (`ss_*`). Because every VM instruction handler in `gen/semantics.qz` is built from modular micro-op compositions, generating `ss_*` alongside `sv_*` requires zero duplicated language semantics.

### 7.3 Symbolic Values

Every data-stack slot, register `r0..r7`, local `l[k]`, upvalue, global, and table field inside Transition 1 holds a single 64-bit `Val`:

| Tag | Meaning | Representation |
| :--- | :--- | :--- |
| Anything else | **Known** | Exact concrete Quartz `Val` (int, double, nil, bool, string, proto, closure, concrete table/grow) |
| `SYM_TAG_U` (`0x7FFC`) | **Unknown** | `SYM_U(loc)` — payload carries location / provenance (`U_HERE`, `LOC_NRETS`, `LOC_HEAP`, or specific binding) |
| `SYM_TAG_V` (`0x7FFD`) | **Virtual Object** | `SYM_V(id)` — payload `id` indexes the symbolic VM's virtual object table (`Rec`: table fields, metatable, grow elements, closure proto/upvalues, `once` provenance, `oid` identity, optional scope markers `sop`/`scid`) |

### 7.4 How `ss_*` Works (Two Cases Per Instruction)

For every bytecode instruction in `gen/semantics.qz`, the generated `ss_*` sibling dispatches automatically on the tags of its runtime inputs:

1. **Known case + locally handled forms:**
   - **Pure instructions (`eff == ""`):** If all popped/read inputs are **known** (neither `SYM_TAG_U` nor `SYM_TAG_V`), the handler executes the **exact concrete micro-operation** (e.g., `prim_fold2` / `prim_fold1`) and pushes the concrete `Val`. Nothing is emitted!
   - **Data movement (`PUSH_*`, `POP_*`, `MOV*`, `LDL`, `STL`, `DUP`, `DROP`, `SWAP`, jumps with known target/predicate):** Operates directly on the abstract registers/stack/locals whether slots hold known, unknown, or virtual values—preserving identities across local moves without touching residual code until necessary.
   - **Fallback / residualizing cases (`SYM_RT`):** Whenever an instruction encounters `SYM_U`, `SYM_V`, a heap/world effect (`r`, `w`, `a`, `W`), a branch on an unknown value, or a control transfer (`c`), the stencil jumps via `vm_sym_jmp` to `sym_rt()` in [`boot/sym.qz`](file:///home/cperion_ext/dev/quartzvm/boot/sym.qz).

### 7.5 Virtual Objects (`SYM_V`), `once`, Reads/Writes, and The Heap Rule

A virtual object `SYM_V(id)` models a compile-time allocated `table`, `grow`, or `closure` before deciding whether it vanishes (scalar-replaced) or escapes to runtime:

- **Provenance (`once` & `oid`):**
  - `once == 1` objects (allocated on a straight-line / non-looping path in `RF_MAIN`, e.g., top-level module tables, constructor templates, vtables) have unique known runtime identity. Unknown reads/writes against a `once == 1` table preserve known-field facts as long as no dynamic unknown-key aliasing or escape invalidates them.
  - `once == 0` objects (allocated inside loops or `RF_GENERIC` bodies) cannot maintain singleton field identity across iterations cleanly when unknown writes occur.
- **Concrete-key field/index operations (`GETF`, `SETF`, `GETI`, `SETI`, `PUSH`):**
  - Read (`GETF`/`GETI`) of a known field on a non-escaped `SYM_V` with a known key directly returns its recorded symbolic/known `Val` (no residual instruction!).
  - Write (`SETF`/`SETI`/`PUSH`) of a known key on a non-escaped `SYM_V` updates its virtual record in place **only if** that mutation does not cross a world escape or if it can still be folded/materialized cleanly.
- **Materialization & Escaping (`mat_rec`, `escape_real`, `escape_globals`):**
  - If a virtual object is stored into a global (`SETG`), passed to a world effect (`PRINT`, unknown builtin call), returned across a residual boundary (`RET`), captured by an escaped closure (`SETU`), accessed with an unknown dynamic key/index (`SYM_U`), or survives into a residualized branch/join:
    - If `escape_real` fires for an object with pending mutations at runtime (on a live code path rather than constant `RF_MAIN` initialization), `sym_rt` materializes the allocation (`NEWOBJ`/`NEWGROW`/`NEWCLO` + `SETF`/`SETI`/`SETU` replay) into residual bytecode before the escaping operation, and sets its slot to `SYM_U(LOC_HEAP)`.
    - If a purely static known object survives untouched to program entry / residual constants (e.g. a known lookup table or module struct constructed during `RF_MAIN`), it is **materialized into the residual constant heap** and serialized in `.qasm` as `data table` / `data grow` / `data clo` + `set.*`!
- **World / I/O (`eff` containing `W`):**
  - `PRINT` always emits `PRINT` (known argument materialized with `PUSH_K`/`PUSH_I`/etc., unknown argument left on stack). World effects never vanish and invalidate non-immortal mutable aliasing if exposed (`write_then_world`: a `SETF` before `PRINT` stays visible in order; if the object hasn't escaped prior to `PRINT`, only escaping writes flush).
- **Scoped virtual objects (`CLS_SCOPE_EXIT`):**
  - Each virtual object remembers its allocating scope ID (`scid`). On `SCOPE_EXIT`, virtual objects scoped to the exiting block are reclaimed or invalidated so they can never dangle past `SCOPE_EXIT`.

### 7.6 Control Flow: Branches, Joins, `Catch` Speculation, and Loop Headers

The symbolic VM evaluates programs over a CFG worklist (`run_worklist` in `boot/sym.qz`):

1. **Known branch (`JF` / `JT` on a concrete value):** Follows only the taken branch, pruning dead paths completely (constant folding conditionals, polymorphic dispatch on known types, etc.).
2. **Unknown branch (`JF` / `JT` on `SYM_U`):** Emits the conditional branch, saves a snapshot (`Catch`) of virtual heap / state, explores the fallthrough path up to join/exit, then **rolls back** to the branch point and explores the target path cleanly.
3. **Control-flow joins (`merge` / `fits`):**
   - At a forward join target, `merge` compares incoming abstract states (`regs`, stack, `locals`, and virtual records).
   - Identical known values stay known (`x` on both arms = `x`).
   - Differing values widen to `SYM_U` (emitting `MOVK` / `PUSH_K` materializations on the arm(s) that carried known values prior to the join so runtime SSA/stack agrees at the merge point!).
4. **Loop headers & termination (`header_enter` / `back_edge`):**
   - **Rule (`RF_MAIN` vs `RF_SPEC` vs `RF_GENERIC`):**
     - **Level 1 (`header_enter` / `back_edge` with `Header` generalization):** When entering a loop header (`sym.qz` + `SymCode.hdr` marked by `svm_thread_sym`), the symbolic VM snapshots its header state `Hdr`. On reaching a backward branch (`back_edge`) whose state differs from `Hdr`: if the header state still carried known loop induction variables (`i = 0`, `m` unknown), the symbolic VM **generalizes the varying slots to `SYM_U` at the header and rewinds (`longjmp` / `reenter`)** back to the header, re-evaluating the loop body **once** against unknown loop-carried state so cyclic code with unknown bounds always terminates in one generalized residue.
     - **Completely known loop (e.g. `for i in 1..10` with concrete body):** If every step preserves concrete known values (`pow(x, 3)` unrolling: `k = 3`, `k = 2`, `k = 1`, `k = 0`), the backward branch condition is known and unrolls cleanly without needing a residual loop!
     - **Level 2 (`RF_SPEC` function specialization):** Calls whose arguments contain at least one known value (or constant closure/table/type) are specialized per distinct argument tuple `(proto, known_args)`—even if the callee contains loops (`proto_has_loop` checks loops, specialization cap prevents explosion)—creating a dedicated residual `Proto` (e.g., specializing `pow(x, 3)` on known `n = 3` into `x * x * x`). Functions called with all-unknown arguments or exceeding specialization budget fall back to `RF_GENERIC` (`once = 0`).
     - **Re-entry convergence (`enter` / `reenter`):** If a specialized entry is re-entered with incompatible argument shapes/knownness (or recursive cycles), `reenter` widens conflicting parameters into `U` and restarts the trace for that specialization cleanly.

### 7.7 Builtins and Runtime Chunk Compilation (`@loadstring` / `@loadfile` / `@load`)

- **`try_builtin` (`boot/sym.qz`):** Pure builtins (`q.pure != 0`, e.g. math functions or pure helpers) called with all-known arguments inside `once != 0 && RF_MAIN` execute **at compile time** (`@env`, `staged`, pure constant computations). Impure builtins (`@io.open`, actor spawns, random, non-pure C calls) always residualize.
- **`sym_run_chunk` (`boot/lang.qz` + `boot/sym.qz`):** Dynamically compiled Quartz code (`@loadstring`, `@loadfile`, `@load`) runs through the exact same pipeline (`sa_pass` -> `assemble_reach` -> `sym_run_chunk`) before returning its entry closure at runtime.

### 7.8 Concrete Traces Illustrating Symbolic Execution

- **`pow(x, 3)`:** Called from `main` with `r0 = SYM_U(arg0)` (`x`), `r1 = 3` (known). `RF_SPEC` creates `pow$k1=3`. Loop unrolls statically while `r1` is known (`3 -> 2 -> 1 -> 0`); the 3 multiplications against `SYM_U` emit `MUL_S` over `x * x * x`, returning a residual specialization with zero loop overhead.
- **`write_then_world(x)`:** Allocates `t = [ a = 10 ]` (`SYM_V`), prints `"hi"` (`PRINT`, `eff = W`), reads `t.a` (`10`), updates `t.a = 20`, calls unknown external function `f(t)` (`t` escapes -> `mat_rec` emits `NEWOBJ`, `SETF a 20`, `CALL_S`). Unobserved dead writes vanish; writes observed before/at world interaction remain ordered.
- **`count(0, m)` (`0` known, `m` unknown):** Enters loop header with `i = 0`. First body iteration reaches `i < m` (`SYM_U`), branches, increments `i` to `1`, hits `back_edge`. Since `i` changed (`0 != 1`), `back_edge` generalizes `i` at the loop header to `SYM_U` and rewinds once; the second pass produces the compact residual loop `for i < m`.
- **Continuation-threaded semantic adapters (`SYNTAX.md §12`):** Expressing guest-language/VM handlers as `op(..., nxt)` closures paired with a guarded self-tail combinator (`while_op`) lets `RF_SPEC` + closure beta-reduction collapse the dispatch loop, operand decoding, and static stack pointers into one residual `tailcall step__s1` loop without emitting cyclic `SYM_V` closures. See [SYNTAX.md §12](SYNTAX.md#12-partial-evaluation-frontend-adapters--avoiding-slow-paths) for slow-path avoidance rules.

### 7.9 Three-Artifact Correctness Verification (`tests/pe/`)

Verification of Transition 1 does **not** rely on an AST oracle interpreter. Every test case (`p01`..`p09` in [`tests/pe/`](file:///home/cperion_ext/dev/quartzvm/tests/pe/run.sh)) states its own ground truth via three orthogonal artifacts:
1. **`.expect`:** Exact expected output when executing `quartz <file.qz>` (and in [`tests/run.sh`](file:///home/cperion_ext/dev/quartzvm/tests/run.sh), across all 14 Tier 0 / Tier 1 / Stack VM / `--no-facts` / `--gc-stress` / `--gc-audit` combinations).
2. **`.emit`:** Substring assertions (and `!`-prefixed forbidden substrings, with optional `$` end-of-line anchors) checked against `quartz emit <file.qz>` verifying expected residualization (`pow` loop eliminated, constant arithmetic folded away, dead allocations removed, known structures emitted as `data` / `set.*`).
3. **`.roundtrip`:** `quartz emit <file.qz>` output fed back into standalone `qvm` (`qvm <emitted.qasm>`), proving `.qasm` serialization of known objects and residual protos runs identically to `.expect` end-to-end without `boot/lang.qz`.

---

## 8. Object System, Hidden Shapes, Grows, Types, and Actors

All heap objects share a compact `ObjHeader` (kind `OBJ_*`, flags `OF_LARGE`, `OF_IMMORTAL`, mark/color metadata, plus kind-specific layout defined in [`boot/spec/model.qz`](file:///home/cperion_ext/dev/quartzvm/boot/spec/model.qz) and [`src/objs.h`](file:///home/cperion_ext/dev/quartzvm/src/objs.h)).

### 8.1 Object Kinds (`OBJ_*`)

| Kind | Constant | Size / Inline Layout & Semantics |
| :--- | :--- | :--- |
| **Closure** | `OBJ_CLOSURE = 1` | `Proto *p`, `uint16_t nupv`, flexible trailing `Val upv[]`. Upvalues are immutable after construction (`SETU` on `fresh` closures only). |
| **Table** | `OBJ_TABLE = 2` | `TABLE_SIZE = 80` bytes total (`ObjHeader`, `uint32_t shape`, `ObjTable *meta`, overflow `ObjArray *arr`, plus `TABLE_INLINE = 8` inline `Val slot[8]` slots). Tables double as structs, dictionaries, objects (with `meta` delegation up to 16 hops in `proto_get`), and namespaces. |
| **Raw** | `OBJ_RAW = 3` | Variable-length opaque/byte payload: interned/UTF-8 immutable strings (`str`), binary byte slabs, C-struct metadata (`CStructSpec`), or `extern` `dlopen` handle wrappers. |
| **Grow** | `OBJ_GROW = 4` | `GROW_SIZE = 40` bytes (`ObjHeader`, `kind`, `len`, `cap`, `data` pointer). Monotonically widened dynamic array: `GK_EMPTY (0) -> GK_U8 (1) -> GK_I32 (2) -> GK_F64 (3) -> GK_VAL (4)`. Any kind transition widens the backing buffer (`grow_widen`) and bumps `g_vm.shape_epoch`. |
| **Array** | `OBJ_ARRAY = 5` | Backing storage array for overflow table slots (`slot >= 8`) or `ObjGrow` `Val` buffers. |
| **Actor** | `OBJ_ACTOR = 6` | `ACTOR_SIZE = 32` bytes + isolated thread/mailbox pointer (`ActorBox`), mutex/condvar synchronized queue of deep-copied `WireVal` messages. |

### 8.2 Typed + Constant Shape Tree (`boot/shape.qz`)

- **`MAX_SHAPES = 65536`:** Global monotonic tree of hidden shapes indexed by `uint32_t shape_id`.
- **Shape transitions track both field name, property index/kind, and narrow value/constant tags:**
  - `TG_CLOSURE`, `TG_ACTOR`, and `@get` meta entries (`SYM_AT_GET`) can bind the exact constant `Proto*`, `Actor`, or metatable property directly in the shape (`shape_child_v`), enabling **direct monomorphic method and closure call devirtualization** guarded by a single shape check!
  - Mutations that violate a shape's narrowed field tag widen via `shape_widen` to a more general shape and bump **`g_vm.shape_epoch`**, invalidating cached in-flight shape assumptions in LBBV code (`CHECK_EPOCH_FP`).
  - Lookup hot paths use a thread-local hash cache (`sfind_cache[1024]`).

### 8.3 First-Class Types, Structs, Unions, and Non-Local `return`/`defer` (`boot/value.qz`, `boot/grow.qz`)

- **First-class types:** Primitive type constructors (`val`, `int`, `dbl`, `nil`, `bool`, `fn`, `table`, `grow`, `actor`, `str`, `void`), structural table types (`[ x = int, y = int ]`), arrow signatures (`int -> int`), custom predicate types (`@check` metatable hook), and disjoint unions (`union(A, B, ...)` producing tagged constructors + pattern/type matching dispatchers). Checked via `CHECK` (`is_type` error) and tested via `IS` (`is`).
- **Non-local `return` & `defer` (`NlRec`):** Implemented via `setjmp`/`longjmp` chains anchored to frames (`@.trap_return`), saving and restoring both the data stack, call frame depth, and scope stack marks (`NlRec.sstk` + `gc_sstack_mark/reset`) while executing pending `defer` blocks in LIFO order before unwinding!

### 8.4 Isolated Actors and C FFI (`boot/actor.qz`, [`src/tilevm_actor.h`](file:///home/cperion_ext/dev/quartzvm/src/tilevm_actor.h))

- **Zero shared mutable heap:** Spawned actors initialize their own `gc_thread_init` heap, TLS `g_vm` / `g_alloc` / `g_sstk[2]`, data stack (`65536` slots), and call stack (`4096` frames). Reading or writing module globals from a non-main actor raises `vm_error_actor_global` (`g_is_actor != 0`).
- **Message passing:** `WireVal` deep-serializes primitives, strings, tables, grows, and functions (by `Proto` + serializable state) into lock-protected `ActorBox` queues (`:send`, `:recv`, `:try_recv`).
- **Typed `extern` FFI:** Direct native signatures without `libffi` overhead (`d->d`, `dd->d`, `i->i`, `ii->i`, `g->d`, `gi->d` via `CALL_FFI_*`) plus dynamic `CStructSpec` layouts (`MAX_CFIELDS = 16`, supporting `i` int32 and `d` double fields via `CALL_CSTRUCT`) and C->VM actor injection (`tilevm_send_int`, `tilevm_send_dbl`, `tilevm_send_bytes`, `tilevm_send_f64_buf`, `tilevm_send_cstruct`).

---

## 9. Transition 2: Execution Tiers

Every loaded `Proto` executes cleanly under three user-selectable tiers (`--tier=jit|interp|stack`), plus Tier 1 execution inside Transition 1 (`boot/sym.qz`).

### 9.1 Stack VM (`--tier=stack`, `boot/svm.qz` + `gen/semantics.qz`)

- Direct-threaded VM (`svm_thread`) mapping each bytecode word + operands into direct handler pointers (`svm_fn[484]` `sv_*` handlers in `src/gen/seed/svm_gen.c`) or extracted native stack-VM stencils (`SVM_ST_COUNT = 970` stencils, `213,710` code bytes).
- **Symbolic threading (`svm_thread_sym`):** Populates `SymCode` arrays for every `Proto`, sets `SYMC_LEADER` (`0x80000000u`) on jump/loop targets, replaces backward branches with `svm_sym_rt_fn` traps so `back_edge` fires cleanly without runtime overhead inside straight-line sequences, and compiles `sv_*`'s exact sibling `ss_*` handlers.

### 9.2 Single-Pass LBBV Compiler (`boot/jit.qz`)

Lazy Basic-Block Versioning compiles micro-ops **lazily per reachable `(bc_pc, context)` version** up to `CAP = 64` versions per basic block header (`MAX_STUB_SITES = 16`, `NLOC = 16` tracked locals, `UBUF_CAP = 8` peephole window):

- **Unified Slot Lattice (`Slot`):** Every VM register (`r0..r7`), tracked local (`l0..l15`), temporary expression, and return value carries a static `RepKind` and specialization state (`K_DEAD..K_ALIAS`):
  - `REP_BOX`: NaN-boxed 64-bit `Val` in GPR
  - `REP_INT`: Unboxed signed 32-bit `int` in GPR (skipping NaN-tag/untag until escape/join)
  - `REP_PTR`: Raw 48-bit `ObjHeader*` pointer in GPR (`UNBOX_PTR` omitted across chained field/grow ops)
  - `REP_F`: Unboxed IEEE-754 `double` in SSE/XMM `f0..f7` (`G2F` / `F2G` / `XADD_FFF` / `XMUL_FFK` etc.)
- **Known Constants, Virtual Closures, and Virtual Returns (`KShape`, `VClo`, `VRet`):**
  - `KShape` (`MAX_KSHAPES = 8`): Tracks up to 8 live known object shape IDs (and known constant `Proto*`) per version so chained field reads/writes (`GET_FIELD`, `SET_FIELD`, `GET_FIELD_EXT`, `SET_FIELD_ADD`) execute as raw struct-offset loads/stores with zero shape re-checks!
  - `VClo` (`MAX_VCLOS = 8`, `MAX_VCLO_UPVS = 8`): Delays heap closure allocation until actual escape; if invoked or field-inlined locally, the closure allocation never happens.
  - `VRet`: Multi-return values passed directly in known register slots without pushing/popping the data stack when callee and caller agree.
- **Shape-Epoch Invalidation (`SAVE_EPOCH_FP`, `CHECK_EPOCH_FP`, `BUMP_EPOCH`):**
  - Instead of guarding every field/grow pointer inside a loop or across non-aliasing calls, compiled blocks record `g_vm.shape_epoch` in the frame (`SAVE_EPOCH_FP`). Any helper/callee call or operation capable of triggering `table_set` shape change or `grow_widen` increments `shape_epoch`, and a single `CHECK_EPOCH_FP` guard jumps to a lazy stub (`StubKind`) if shapes widened dynamically.
- **Function Inlining (`MAX_INLINE_DEPTH = 4`, `MAX_SELF_INLINE = 4`, `MAX_INLINE_WORDS = 64`):**
  - Small static/known-closure callees and bounded self-recursive calls (`--self-inline=N`, default `4`) inline directly into the caller's LBBV context, inheriting caller known types, `REP_INT`/`REP_F` unboxing, and virtual closures, while recording `InlineSpan` metadata for error stack traces (`vm_error`).
- **Lazy OSR Stubs (`UOP_LAZY_STUB`):**
  - Untaken guard/branch paths emit tiny cold stubs instead of eagerly compiling cold paths. When first executed at runtime, the stub calls back into `jit.qz` to compile the continuation block specialized to the exact observed types/shapes/representations and patches the branch directly (`Patch` cache).
- **Superinstruction Fusion (`boot/spec/jit_spec.qz` + `PendingOp`):**
  - A sliding window (`UBUF_CAP = 8`) in `boot/jit.qz` matches 2-, 3-, and 4-micro-op idioms generated in `gen/semantics.qz` (e.g., `ADD_RI_INC_MOV_JMP`, `BGE_RR_JMP`, `UNBOX_PTR_GET_FIELD`, `GET_FIELD_G2F`, `G2F_XMUL_FFK`, `XADD_FFK_DIV_K`, `BOX_INT_RET`) into single native stencils.

### 9.3 Tier 1 (`--tier=interp`) vs Tier 0 Copy-and-Patch (`--tier=jit`)

Both tiers execute the **exact same LBBV micro-op stream**:
- **Tier 1 (`--tier=interp`, `st_int_*.c`):** Emits an array of `(handler_fn, packed_immediates)` words executed by `vm_dispatch` via direct `preserve_none` tail-call chaining (`int_table.c` + `st_int_0..15.c`).
- **Tier 0 (`--tier=jit`, `st_jit_*.c` -> `stencils.bin`):** Emits native x86-64 machine code by copying pre-compiled ELF64 stencils into a contiguous **256 MB RWX code mmap** + **64 MB RWX stub mmap** allocated within ±2 GB (enabling 32-bit PC-relative calls/jumps and TLS relocations):
  - **ELF64 Binary Stencil Extractor (`gen/semantics.qz` §6):** Compiles `st_jit_*.c` and `st_svm.c` with Clang, inspects ELF `.o` sections, validates `.rodata` safety, strips trailing `E9 <NEXT>` tail-call jumps so contiguous stencils fall through straight-line, inverts mid-stencil / tail conditional jumps to patch direct jump targets, resolves `RK_TPOFF32` thread-local offsets (`g_vm`, `g_alloc`, `g_sstk`, `g_r7`, `g_is_actor`) relative to `main_tls_base`, and writes `ST_COUNT = 103,076` JIT stencils (`5,609,652` code bytes) + `SVM_ST_COUNT = 970` stack-VM stencils (`213,710` code bytes).

---

## 10. Memory Management: Per-Actor Immix GC & Scope Stacks (`S0`/`S1`)

QuartzVM pairs a per-actor **Immix mark-region collector** ([`boot/gc.qz`](file:///home/cperion_ext/dev/quartzvm/boot/gc.qz)) with **two lexical scope stacks (`S0`, `S1`)** for deterministic zero-GC temporary allocations.

### 10.1 Immix Collector (`boot/gc.qz`)

- **Blocks & Lines:** `BLOCK_SIZE = 32,768` B (`32` KiB), `LINE_SIZE = 128` B, `NLINES = 256` lines per block, reserving metadata in lines `0..2` (`FIRST_LINE = 3`).
- **Size classes:** Normal allocations (`<= MEDIUM_MAX = 8,192` B) bump-allocate inside recyclable free lines of Immix blocks; allocations `> 8,192` B go directly to an `OF_LARGE` malloc block list swept on collection.
- **Immortal objects (`OF_IMMORTAL`):** Bootstrapped builtins, constant strings, shapes, protos, and `.qasm` `data` graphs carry `OF_IMMORTAL` and are never reclaimed or scanned for reclamation.
- **Roots (`gc_collect`):** Scans TLS/active registers (`g_r7`, `GcRoots`), live data stack slots `[0..sp)`, call frames, globals (`g_globals`), per-actor roots, active virtual object roots if GC fires during compilation (`sym_gc_roots`), and live entries in scope stacks `g_sstk[2]`.
- **Debug Mode (`--gc-stress`):** Forces a collection cycle on allocations to expose missing root registrations immediately.

### 10.2 Lexical Scope Stacks (`S0`, `S1`)

| Mechanism | Description |
| :--- | :--- |
| **Per-thread slabs** | `g_sstk[0]` (`S0`, inner function/loop scope) and `g_sstk[1]` (`S1`, destination-passed return scope) are bump-pointer stacks built from chained `32,768`-byte `SSlab` blocks (`boot/gc.qz`). |
| **Bytecode ops** | `SCOPE_ENTER bank`, `SCOPE_EXIT bank`, `NEWOBJ_S bank`, `NEWGROW_S bank` (plus LBBV ops `SCOPE_ENTER_{0,1}`, `SCOPE_EXIT_{0,1}`, `SCOPE_EXIT_AUD_{0,1}`, `ALLOC_TABLE_S{0,1}`, `ALLOC_GROW_S{0,1}`). |
| **O(1) allocation & free** | `SCOPE_ENTER` saves the current slab cursor; `NEWOBJ_S` / `NEWGROW_S` bump-allocate directly in the slab (falling back to `vm_salloc` on slab overflow); `SCOPE_EXIT` restores the cursor in O(1) without touching the Immix heap. |
| **Safe scanning & unwinding** | GC traces objects inside `g_sstk[2]` (`sstack_trace`) up to each stack's live top pointer (`top`) so any surviving reference from a scoped object into the Immix heap stays rooted; non-local `return`/`defer` unwinds (`NlRec`) save/restore both scope cursors cleanly. |
| **Audit mode (`--gc-audit`)** | Emits `SCOPE_EXIT_AUD_{0,1}` -> `vm_sexit_audit`, which immediately overwrites freed slab slices with `0xDD` (decimal `221`) to catch any use-after-scope bug deterministically. |

---

## 11. Quartz Language (`.qz`) Frontend & Staged Metaprogramming

[`boot/lang.qz`](file:///home/cperion_ext/dev/quartzvm/boot/lang.qz) and [`boot/spec/lang_spec.qz`](file:///home/cperion_ext/dev/quartzvm/boot/spec/lang_spec.qz) implement the full frontend:

- **Lexicon & Operators:** **22 keywords** (`let`, `var`, `in`, `do`, `end`, `endall`, `def`, `fun`, `if`, `then`, `else`, `for`, `is`, `and`, `or`, `not`, `nil`, `true`, `false`, `print`, `return`, `defer`), **13 reserved builtins** (`int`, `dbl`, `bool`, `str`, `table`, `ptr`, `val`, `void`, `grow`, `actor`, `extern`, `union`, `string`), **17 binary operators** (`+ - * / < <= > >= == != .. % & | ^ << >>`), unary `-`, `not`, `~`, and **`@`-prefixed compiler intrinsics** (`@error`, `@io`, `@args`, `@fields`, `@sym_name`, `@apply`, `@micro`, `@env`, `@loadstring`, `@loadfile`, `@load`, `@trap_return`, `@same` (identity, never a hook), `@arity` (a function's parameter count, for generators), etc.).
- **Type & Function Annotations:** Optional typed bindings (`let int x = 1`, `fun add(int a, int b): int = ...`), variadic functions (`over` / varargs packed with `vm_pack_varargs`), typed struct constructors/checks, and method syntax `obj:m(x)` (`@call`, `@get`, `@set`, `@named`, `@iter`, `@check`, plus operator metamethods `@add`, `@sub`, `@mul`, `@div`, `@lt`, `@le`, `@gt`, `@ge`, `@eq`, `@ne`, `@neg`, `@not`, `@concat`, `@mod`, `@band`, `@bor`, `@bxor`, `@shl`, `@shr`, `@bnot`).
- **Compiler Staging Hooks (`HOOKS`):** User tables/values can define lexical/AST-level staging hooks `@if`, `@while`, `@for`, `@not`, `@let`, `@assign`, `@discard`, `@and`, `@or`, `@sig` plus `@named` field naming.
- **First-Class Libraries (`lib/`):**
  - [`lib/c.qz`](file:///home/cperion_ext/dev/quartzvm/lib/c.qz): Subset-C compiler embedded in Quartz that translates typed Quartz (`static fun`, `struct`, `ptr`, fixed arrays, bitfields/enums, `extern`) to C—used directly by `make bootstrap` to compile `gen/semantics.qz` and `boot/*.qz` cleanly.
  - [`lib/qasm.qz`](file:///home/cperion_ext/dev/quartzvm/lib/qasm.qz): Dual-backend Quartz DSL producing either standalone `.qasm` text (`qasm.text`) or live JIT-compiled `@micro` prototypes (`qasm.jit`).
  - [`lib/staged.qz`](file:///home/cperion_ext/dev/quartzvm/lib/staged.qz): First-class multi-stage programming (`staged fun`, `staged.jit`, `staged.text`, `staged.file`) building hygienic residual `.qz` modules over symbolic terms (`TM`) and compiling live at runtime via `@loadstring`.
- **Dynamic Compilation:** `@loadstring(src[, env])`, `@loadfile(path[, env])`, `@load(...)`, and `@env` run `lang_compile_chunk` (including `sa_pass` and `sym_run_chunk`), seamlessly invoking Transition 1 PE + Transition 2 LBBV JIT at runtime.

---

## 12. Limits and Built-in Capacities

| Resource | Limit | Source |
| :--- | :--- | :--- |
| Main thread data stack | `1,048,576` `Val` slots (`DATA_STACK_SLOTS`) | [`src/vm.h`](file:///home/cperion_ext/dev/quartzvm/src/vm.h) |
| Main thread call stack | `65,536` frames (`CALL_STACK_DEPTH`) | [`src/vm.h`](file:///home/cperion_ext/dev/quartzvm/src/vm.h) |
| Actor thread stacks | `65,536` data slots, `4,096` call frames | [`boot/gc.qz`](file:///home/cperion_ext/dev/quartzvm/boot/gc.qz) |
| Globals | `65,536` (`MAX_GLOBALS`) | [`src/vm.h`](file:///home/cperion_ext/dev/quartzvm/src/vm.h) |
| Shapes | `65,536` (`MAX_SHAPES`) | [`boot/shape.qz`](file:///home/cperion_ext/dev/quartzvm/boot/shape.qz) |
| Inline table fields | `8` slots (`TABLE_INLINE`, `80` B header+inline) | [`src/objs.h`](file:///home/cperion_ext/dev/quartzvm/src/objs.h) |
| Prototype metatable chain | `16` hops (`proto_get`) | [`boot/value.qz`](file:///home/cperion_ext/dev/quartzvm/boot/value.qz) |
| JIT block versions | `64` (`CAP`) per basic block header | [`boot/jit.qz`](file:///home/cperion_ext/dev/quartzvm/boot/jit.qz) |
| JIT stub sites per version | `16` (`MAX_STUB_SITES`) | [`boot/jit.qz`](file:///home/cperion_ext/dev/quartzvm/boot/jit.qz) |
| JIT tracked locals / shapes / vclos | `16` locals (`NLOC`), `8` `KShape`s, `8` `VClo`s (`8` upvs each) | [`boot/jit.qz`](file:///home/cperion_ext/dev/quartzvm/boot/jit.qz) |
| JIT inlining | Depth `4` (`MAX_INLINE_DEPTH`), self-inline `4` (`MAX_SELF_INLINE`), body `64` words | [`boot/jit.qz`](file:///home/cperion_ext/dev/quartzvm/boot/jit.qz) |
| JIT RWX mmaps | `256` MB code + `64` MB stubs (within ±2 GB) | [`boot/jit.qz`](file:///home/cperion_ext/dev/quartzvm/boot/jit.qz) |
| Immix block & scope slab | `32,768` B (`256 × 128` B lines, `MEDIUM_MAX = 8,192` B) | [`boot/gc.qz`](file:///home/cperion_ext/dev/quartzvm/boot/gc.qz) |
| C struct FFI fields | `16` (`MAX_CFIELDS`, `i` and `d`) | [`boot/actor.qz`](file:///home/cperion_ext/dev/quartzvm/boot/actor.qz) |

---

## 13. Command-Line Interface (`boot/spec/cli_spec.qz`)

### `qvm [options] <file.qasm>`
Runs verified `.qasm` assembly directly in Transition 2.

### `quartz [run|emit|check] [options] <file.qz>`
- **`run` (default):** Compiles `.qz` (plain lowering by default for immediate Tier 0 LBBV JIT execution; pass `--pe` to run Transition 1 symbolic partial evaluation first) and executes on QuartzVM.
- **`emit`:** Runs Transition 1 partial evaluation by default and emits portable residual `.qasm` to stdout or `-o FILE` (`--emit-bc` / `--qasm` are shorthand flags for `emit`; pass `--no-pe` for the plain lowering).
- **`check`:** Parses, lowers, and verifies bytecode without running (pass `--pe` to check partially evaluated residue).
- **`--pe` / `--no-pe`:** Explicitly enable or disable Transition 1 symbolic VM partial evaluation.
- **`--pe-budget=N`:** Maximum PE loop/recursion unroll steps per function trace before generalizing (implies `--pe` unless `--no-pe` was set; `-1` = unlimited, default `-1`).
- **`--pe-rec=N`:** Maximum active same-`Proto` recursive inline depth during PE before generalizing (implies `--pe` unless `--no-pe` was set; `-1` = unlimited, default `8`).

### Shared Runtime Flags (both `qvm` and `quartz`)

| Flag | Behavior |
| :--- | :--- |
| `--tier=jit\|interp\|stack`, `--jit`, `--interp`, `--stack` | Select Tier 0 copy-and-patch JIT (default), Tier 1 LBBV micro-op interpreter, or direct Stack VM |
| `--no-facts` | Disable LBBV cross-block fact propagation (for baseline benchmarking/debugging) |
| `--no-super` | Disable LBBV superinstruction fusion |
| `--self-inline=N` | Set self-recursion inline depth (`0..MAX_SELF_INLINE`, default `4`) |
| `--gc-stress` | Collect on every allocation (`gc_collect` stress test) |
| `--gc-audit` | Enable poison-on-exit (`0xDD`) auditing of `S0`/`S1` scope stacks |
| `--uops` | Dump lowered LBBV micro-ops before execution |
| `--profile-uops` | Count and print executed micro-op frequencies |
| `--stats` | Print JIT compilation statistics (versions, stubs, bytes, epochs) |
| `--time` | Print phase timings (compile / JIT / run) |
| `--dump FILE` | Dump disassembled/resolved `.qasm` to `FILE` |
| `-h`, `--help` | Print command help |

---

## 14. Verification & Test Suite

| Suite | Coverage | Location |
| :--- | :--- | :--- |
| **VM & Language (`make test`)** | `26` `.qasm` VM tests + `53` `.qz` language/library/actor/FFI/scope-stack tests checked against `.expect` across `14` execution configurations (Tier 0 JIT / Tier 1 `--interp` / `--tier=stack` combined with `--no-facts`, `--gc-stress`, and `--gc-audit`, plus `.emit` and `.roundtrip` checks) | [`tests/run.sh`](file:///home/cperion_ext/dev/quartzvm/tests/run.sh) |
| **Symbolic PE Acceptance (`tests/pe/run.sh`)** | `9` focused partial-evaluation acceptance suites (`p01_alloc_loop_runs` through `p09_known_objects_in_qasm`) validating `.expect`, `.emit`, and `.roundtrip` invariants | [`tests/pe/run.sh`](file:///home/cperion_ext/dev/quartzvm/tests/pe/run.sh) |
| **Microbenchmarks & AWFY** | Native comparisons against LuaJIT (`alloc`, `dbl`, `fib`, `field`, `inline`, `loop`, `nbody`, `quicksort`, `sieve`, `spectral`, `trees`, `closures`, `dispatch`, `matmul`, plus 15 Are-We-Fast-Yet benchmarks in `bench/awfy/`) | [`bench/run.sh`](file:///home/cperion_ext/dev/quartzvm/bench/run.sh) |

---

## 15. Departures from the Chevalier-Boisvert & Feeley LBBV Paper

QuartzVM retains the core lazy basic-block versioning insight of Chevalier-Boisvert & Feeley (ECOOP 2015) while departing substantially in seven areas:

1. **Whole-VM single-pass LBBV:** Whereas the paper targets intra-procedural JS type specialization, `boot/jit.qz` integrates LBBV directly with NaN-boxing, `REP_BOX`/`REP_INT`/`REP_PTR`/`REP_F` representation unboxing, known shape chains (`KShape`), delayed virtual closures (`VClo`), multi-return register passing (`VRet`), and cross-call inlining in a single pass without a separate SSA IR.
2. **Copy-and-patch native generation from declarative semantics:** Instead of hand-written assembler templates, Tier 0 native stencils (`103,076` JIT stencils + `970` stack-VM stencils) and Tier 1 handlers are extracted automatically from one C/Quartz semantic specification (`gen/semantics.qz`), complete with TLS offset patching and tail-jump elimination.
3. **Combined Symbolic Stack VM in Transition 1:** Constant folding, specialization across call graphs, closure beta-reduction, dead-allocation elimination, and loop-bound unrolling happen *prior* to LBBV in a symbolic sibling (`ss_*`) of the stack VM (`boot/sym.qz`), eliminating separate AST-level partial evaluators or multi-tier baseline profilers.
4. **Static register allocation + scope stacks (`S0`/`S1`) before bytecode emission:** `boot/lang.qz` lowers expressions into verified register homes (`r0..r7` + stack) and inserts explicit `SCOPE_ENTER`/`SCOPE_EXIT`/`NEWOBJ_S`/`NEWGROW_S` instructions (`S0`/`S1`) proven escape-free statically, offloading short-lived objects from Immix GC.
5. **Typed & constant shape tree with `shape_epoch`:** Hidden shapes track field value tags and constant closures/metatables (`shape_child_v`) rather than property names alone, backed by cheap frame-level epoch checks (`CHECK_EPOCH_FP`).
6. **Superinstruction fusion (`PendingOp`):** Adjacent micro-ops are fused declaratively via `boot/spec/jit_spec.qz` rules over an 8-op peephole buffer before Tier 0/Tier 1 emission.
7. **Self-hosted VM & C backend:** Every VM subsystem (`boot/*.qz`, `gen/semantics.qz`, `boot/spec/*.qz`) is written in typed Quartz compiled via [`lib/c.qz`](file:///home/cperion_ext/dev/quartzvm/lib/c.qz), with no hand-written `.c` implementation files in `src/`.
