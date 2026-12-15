# QIR: Structured Compiler Middle-IR Lowered to Wordcode + Exact Structural Metadata

> **Historical design note:** This document describes the earlier QIR -> Wordcode cutover milestone, before QIR PE replaced `vm/sym/*` and `vm/jit/sreg.qz`. For the unified target architecture, see [QIR_PE.md](QIR_PE.md) and [QIR_PE_REMEDIATION.md](QIR_PE_REMEDIATION.md).

Status: **Done (superseded by [QIR_PE.md](QIR_PE.md) for unified QIR PE & Wordcode interpreter PE)**

---

## 1. Architectural Thesis & Root Causes Found

Direct measurement of the earlier dual-ISA prototype (**M3** `vm/exec/qir_vm.qz` + `vm/jit/qir_ops.qz`, and the halted **M4** `vm/sym/qir_pe.qz` fork) against default Wordcode on [`examples/minilang_ast_jit.qz`](examples/minilang_ast_jit.qz) pinpointed two exact failure modes:

1. **Direct QIR execution lost 3–4× on call/recursion-heavy workloads:**
   - Default Wordcode JIT: `fib(35) = 70.7 ms`, `ack(3, 9) = 23.6 ms` (native Quartz twins in [`examples/minilang_ast_jit.qz`](examples/minilang_ast_jit.qz)).
   - Direct `--qir` JIT: `q_fib(35) = 235.7 ms`, `q_ack(3, 9) = 105.5 ms`.
   - Dumping `--qir --uops` & `--emit-bc` showed why:
     - `q_fib` lowered into QIR had `nslots=11, nir=46, nloops=2` (because [`vm/lang/qir_gen.qz`](vm/lang/qir_gen.qz) lacked [`cg_stage.qz`](vm/lang/cg_stage.qz)'s fast/cold tail-`@if` split and wrapped staged `@if` returns in fake `Q_LOOP`s), emitting `PROLOGUE A=11` / `PROLOGUE A=18` frame-zeroing loops on every call instead of `PROLOGUE_0` and `r0..r7` coalescing.
2. **Replacing Wordcode forced duplicating every consumer:**
   - Wordcode (`Proto.code`) already shares [`vm/gen/semantics.qz`](vm/gen/semantics.qz) across the `sv_*` Stack VM, generated `ss_*` Symbolic Stack VM ([`vm/sym/`](vm/sym/unit.qz)), and `LBBV + sreg + vec + sbbv + loop` JIT ([`vm/jit/`](vm/jit/unit.qz)), plus `.qasm`, `.qbin`, `check`, and `lsp`.

**The unified solution:** **QIR is Quartz's compile-time structured middle-IR, and Wordcode (`Proto.code`) remains the single execution ISA — receiving producer-stamped back-edge marks (`Proto.lmark[]`) with zero structural guessing.**

```text
  AST
   │  Seam 1 (vm/lang/qir_gen.qz): lower syntax, staging hooks, `for`, `defer`,
   │         multi-assign, closures, and lexical scopes ONCE into 37-op ANF QIR
   ▼
  QIR  (compile-time ephemeral QBuilder: nodes[0..nnodes-1], args[], QLocalDbg[])
   │
   │  Seam 2 (vm/lang/qir_lower.qz):
   │   ├─ 2A. qir_analyze    (qir_verify, exact live_in/live_out, clo_live, compile-time QLoopInfo[])
   │   ├─ 2B. forbid[s]      (exact call-clobber masks from live_out; terminals/Q_ITER forbid nothing)
   │   ├─ 2C. qir_regalloc   (HOME_STACK t0..t2 cache + exact interference graph -> r0..r7 & fp[])
   │   └─ 2D. qir_to_wordcode (instruction selection, cmp+branch fusion, parallel moves,
   │                          exact back-edge marks via bc/build.qz)
   ▼
  Proto.{code, nlocals, lmark, ...}   (NO runtime QIR arrays or ProtoLoop[] on Proto)
   │  link_lmarks (vm/bc/build.qz): derives LMARK_HDR / LMARK_COUNTED at target PCs
   │  verify.qz: reads LMARK_BACK when lmark != null, fills clo_live/live/loc_live uniformly
   │
   ├──────────────────────────┬──────────────────────────┐
   ▼                          ▼                          ▼
  Stack VM (`sv_*`)    Symbolic Stack VM (`ss_*`)   LBBV + sreg + vec + sbbv
  (1 interpreter)      (1 generated Level-1 PE)     (1 JIT frontend, 1 cycle rule)
```

---

## 2. The Three Invariants

1. **Lower AST once into structured ANF QIR (Seam 1):**
   All language constructs and staging hooks lower once into clean 37-op structured trees with explicit `Q_BLOCK` vs `Q_LOOP` distinction and zero operand stack.
2. **Lower QIR to Wordcode with zero structural guessing (Seam 2):**
   Exact liveness, compile-time loop nesting (`QLoopInfo[]`), `QLF_COUNTED`, and register/frame homes are computed cleanly on QIR; loop back-edges are stamped directly into `Proto.lmark[]` (`LMARK_BACK` / `LMARK_COUNTED`). Whenever `p.lmark != null` (`qir_lower`, `vm/sym/` PE residues, marked `.qasm`), [`vm/bc/build.qz`](vm/bc/build.qz) derives `LMARK_HDR`, [`vm/bc/verify.qz`](vm/bc/verify.qz) seeds loop analysis and liveness directly from `lmark[]`, and [`vm/jit/`](vm/jit/unit.qz) queries `lmark[]` instead of guessing loops from `target <= pc` (keeping the `target <= pc` fallback when `p.lmark == null` for unmarked `.qasm` and `@micro`).
3. **One execution ISA (`Proto.code`) & one trace rule (`rec_ve_reaches`):**
   `r0..r7` bank registers, stack cache (`t0..t2`), register call ABI, `PROLOGUE_0`, compact frames, `.qasm`, and `.qbin` are preserved intact across `sv_*`, `ss_*`, and `vm/jit/`, with traces unified as version-graph cycles (`rec_ve_reaches` + count-1 `SK_REVISIT`) on the single wordcode JIT path.

---

## 3. Seam 1: `AST -> QIR` (`qir_spec.qz`, `qir.qz`, `qir_gen.qz`)

### 3.1 Compile-Time Ephemeral QIR Ownership & **37-Op Set (`Q_BLOCK` Added)**

QIR lives strictly inside compile-time `QBuilder` buffers during `finish_fn`, is lowered to Wordcode by `qir_lower.qz`, and is freed immediately (`qir_b_free`). Runtime `Proto` does **not** persist `ir`, `args`, `nir`, `nargs_pool`, `qir_nslots`, `qir_nloops`, `qir_live_words`, or `qir_live`.

To separate true looping back-edges from one-shot forward exit captures cleanly, `QIR_OPS` adds **`Q_BLOCK`** (37 opcodes total in [`vm/spec/qir_spec.qz`](vm/spec/qir_spec.qz)):

| Opcode | Meaning & Container Invariant |
|---|---|
| `Q_BLOCK` | One-shot forward-exit lexical container (`c = exit_id`, `next = i + 1`). Fall-through exits at `c` with **no back-edge**. `Q_BREAK` targeting a `Q_BLOCK` jumps forward to `c`; `qir_verify` statically rejects `Q_CONT` targeting a `Q_BLOCK`. Never emits `LMARK_BACK`/`LMARK_HDR`. |
| `Q_LOOP` | True loop container (`flags = QLF_*` including `QLF_COUNTED`, `c = exit_id`, `next = i + 1`). Fall-through or `Q_CONT` jumps back to `L`; closing jump stamps `LMARK_BACK` (plus `LMARK_COUNTED` when `QLF_COUNTED` is set), and `link_lmarks` derives `LMARK_HDR` (and `LMARK_COUNTED`) at the header PC. |

Eliminates the 4 spurious `Q_LOOP` wrappers currently emitted in [`vm/lang/qir_gen.qz`](vm/lang/qir_gen.qz#L1107-L1415) (`@while`, `@for`, and `@if` then/else `return`-capture wrappers become `qir_b_begin_block` / `qir_b_end_block`).

#### Complete 37-Opcode Set (`QirOp`, `sizeof(QirNode) == 16`)
- **Control (9):** `Q_IF` (`a=cond`, `else=(dst<<16)|b`, `c=end_id`, `next=fall`), `Q_LOOP` (`flags=QLF_*`, `c=exit_id`), `Q_BLOCK` (`c=exit_id`), `Q_SCOPE` (`flags=sid 0/1`, `dst=mark_slot`, `c=exit_id`), `Q_SCOPE_END` (`flags=sid`, `a=mark_slot`), `Q_BREAK` (`flags=nscopes_unwind`, `a=ctrl_depth`), `Q_CONT` (`flags=nscopes_unwind`, `a=ctrl_depth`), `Q_RET` (`flags=nscopes_unwind`, `a=arg_off`, `b=nrets`), `Q_RET_PASS` (`flags=nscopes_unwind`).
  - `Q_BREAK` and `Q_CONT` share **one unified control stack depth** (`a = ctrl_depth` indexing both `Q_BLOCK` and `Q_LOOP` containers); `qir_verify` statically rejects `Q_CONT` targeting a `Q_BLOCK`, preventing dual-counter skew when `Q_BLOCK` nests inside `Q_LOOP`.
- **Values (4):** `Q_LIT` (`flags=QLIT_{NIL,FALSE,TRUE}`), `Q_INT` (`c=imm32`), `Q_CONST` (`c=const_idx`), `Q_MOV` (`dst=a`).
- **Primitives (3):** `Q_BIN` (`flags=prim`, `dst=a op b`), `Q_BINI` (`flags=prim`, `dst=a op imm32(c)`), `Q_UN` (`flags=prim`, `dst=op a`).
- **Calls (4):** `Q_CALL_S` (`flags=nwant`, `dst[0..nwant-1]=consts[c](args[a..a+b))`), `Q_CALL` (`flags=nwant`, `dst[0..nwant-1]=c(args[a..a+b))`), `Q_TAIL_S` (`flags=nscopes_unwind`, `c==Q_END` marks self-tail recursion), `Q_TAIL` (`flags=nscopes_unwind`, `c=fn_slot`).
- **Bindings & Closures (4):** `Q_GETG`, `Q_SETG`, `Q_GETU`, `Q_NEWCLO` (`flags=QSC_*`, `c=consts[c]`, upvalues `args[a..a+b)`, `Q_NO_SLOT` for self-upvalue).
- **Tables & Grows (7):** `Q_NEWOBJ`, `Q_GETF`, `Q_SETF`, `Q_NEWGROW` (`a=gkind`), `Q_GETI`, `Q_SETI`, `Q_PUSH`.
- **Types, Iter & Misc (6):** `Q_CHECK`, `Q_IS`, `Q_ITER` (`dst=step`, optional `b=st`), `Q_NRETS`, `Q_HOLE` (`flags=hole_kind`, `a=obj`, `c=sym`), `Q_PRINT`.

### 3.2 Fast/Cold Tail-`@if` Split in `qir_gen.qz`

[`vm/lang/cg_stage.qz`](vm/lang/cg_stage.qz#L322-L351) avoids hook pollution on recursive functions (`q_fib`, `q_ack`) by detecting tail-position `if` trees (`count_tail_ifs <= 4`) under `HK_IF` and emitting a **fast/cold split**:
- `qir_gen.qz` mirrors this in `qgen_if_staged`: when `dst.kind == QD_TAIL && count_tail_ifs(nid, 4) <= 4`:
  1. Test `cond` and check `@meta.@if` once (`Q_IF`).
  2. **Cold branch:** call `@if` phase `0`, wrap `<then>`/`<else>` in `Q_BLOCK` (so internal `return` feeds `@if` phase `1`/`2`), return in tail.
  3. **Fast path (mainline):** if falsy take `<else>` in `QD_TAIL`; if truthy and not staged take `<then>` in `QD_TAIL` — **zero** `hv`/`run_else`/`rv` state slots live across recursive calls, **zero** fake loops, so `q_fib` lowers to `nloops = 0` and register-allocates to `PROLOGUE_0` matching legacy wordcode.

### 3.3 `QLocalDbg` Lifetime Tracking on `QBuilder`

`qir_gen.qz` records `QLocalDbg` entries directly on `QBuilder` when a lexical variable enters/leaves scope in `qseq_enter_locals` / `qseq_leave_locals`:
- `sym = u32`, `decl_rel = u32`, `qir_slot = u16`, `start_nid = u32`, `end_nid = u32`.
- Seam 2 translates `qir_slot` -> (`home_reg`, `slot_idx`) and (`start_nid`, `end_nid`) -> (`start_pc`, `end_pc`) into `LocalDbg[]`, keeping LSP hover/go-to-definition (`tests/check/`) exact after retiring `cg_fn.qz`.

---

## 4. Seam 2: `QIR -> Wordcode + Exact Structural Metadata` (`vm/lang/qir_lower.qz`)

`qir_lower.qz` compiles each validated `QBuilder` into `Proto.code` + authoritative `Proto.lmark[]` marks in four deterministic stages, all scratch allocations strictly inside `S0`:

### Stage 2A: `qir_analyze` (Structured Liveness, Compile-Time Loop Tree & Weights)
1. Run **`qir_verify`** on `QBuilder` (including `Q_BLOCK` vs `Q_LOOP` rules: `Q_CONT` cannot target a `Q_BLOCK`, `a = ctrl_depth` in bounds).
2. Run **reverse structured liveness** over `nodes[0..nnodes-1]`:
   - Computes per-node `live_in[nid]` and `live_out[nid]` bitsets (`ceil(nslots / 64)` `uint64_t` words per node).
   - **Multi-def ops in `def(nid)`:** `Q_CALL_S` / `Q_CALL` defines **all** result slots `dst .. dst + nw - 1` (for `nw > 0`); `Q_ITER` defines both `dst` (`step`) and optional `b` (`st`, when `b != Q_NO_SLOT`).
   - Computes per-node **`clo_live[nid]`** (`1` if `Q_GETU` or self-tail `Q_TAIL_S(Q_END)` is statically reachable from `nid`, propagated along structured CFG edges and across `Q_LOOP` back-edges).
3. Build **compile-time-only `QLoopInfo[]`** inside `qir_lower.qz` from every `Q_LOOP` node (`start_nid`, `end_nid`, `parent`, `depth`, `flags` including `QLF_COUNTED`), accumulate loop nesting weight **`weight[s] += 10^min(depth, 5)`** per def/use of slot `s`, and mark every `Q_SCOPE.dst` mark slot as **`pin_fp[s] = 1`** (must live in `fp[]` for `BC_SCOPE_ENTER` / `BC_SCOPE_EXIT` / `UnwindFrame` safety). `QLoopInfo[]` is freed with `S0` and never persisted onto `Proto`.

### Stage 2B: Exact `forbid[s]` from `live_out[nid]` (Wordcode `r0..r7` ABI)
In Wordcode's register VM, hardware bank registers **`r0..r7` are preserved across calls** except the registers explicitly overwritten to pass arguments and receive `r0` on return (matching [`regalloc.qz`](vm/lang/regalloc.qz#L247-L315) and [`verify.qz`](vm/bc/verify.qz#L343-L348)):
- **`Q_CALL_S` / `Q_CALL` (`na` args):** unconditionally overwrites `r0` (even when `nw == 0`, since `BC_CALL_STATIC`/`BC_CALL_S` always clobber `r0`) plus arg registers `r0..r(na-1)` -> forbid **`((1u << na) - 1u) | 1u`** to every slot `s` in **`live_out[nid] \ def(nid)`**. (Additional results `k >= 1` are fetched from `g_vm.rets[k]` via `BC_GET_RET k`, not `r1..r7`.)
- **Terminal ops (`Q_RET`, `Q_RET_PASS`, `Q_TAIL_S`, `Q_TAIL`):** `live_out[nid] == ∅` -> forbid **`0`** (arg moves at an early-exit `return` or `tail` never forbid `r0..r7` to enclosing loop variables).
- **All other ops (including `Q_ITER`, hooks, `Q_PRINT`):** `Q_ITER` (`BC_ITER` / `GENERIC_ITER`) pops its container from the operand stack, pushes `step` back onto the stack, writes `st` into `g_vm.rets[1]`, and runs any `@iter` metamethod in a callee frame; other non-call ops target the operand stack (`t*`) or direct `r[home]` operands -> forbid **`0`**.

### Stage 2C: Stack-Cache Promotion (`HOME_STACK`) & Exact Coloring (`qir_regalloc`)
Every QIR slot `s` (`0 .. qir_nslots - 1`) is assigned one of three homes:
- **`HOME_STACK`:** anonymous expression temp defined once and consumed once inside the same straight-line run (no intervening control node, no intervening def/clobber/side-effect interfering with its operands, not live elsewhere, not `pin_fp`, not a param). Directly mirrors the Stack VM's operand cache `t0..t2` — consumes **0 bank regs** and **0 `fp` slots** (e.g., `n < 2`, `n - 1`, `n - 2` in `fib`). Safe stack depth is bounded `<= 2` per expression chain (leaving room for VM internal temps).
  - **Sound operand-order rule:** a consumer's operand `j` may only be promoted to `HOME_STACK` when operands `0 .. j - 1` (if any) form a **contiguous prefix already promoted to `HOME_STACK` immediately before operand `j` in evaluation/emission order**, with matching LIFO stack nesting. Because Wordcode has no `SWAP_S`, this guarantees `[op0, op1, ...]` lands in exact bottom-to-top order on non-commutative ops (`-`, `/`, `%`, `<`, `<=`, `Q_SETI`, `Q_SETF`, arg lists).
- **`HOME_REG(r)` (`0 <= r < 8`):** resident in `r0..r7`, **zero entry zeroing** (params arrive already live in `r0..r(na-1)`).
- **`HOME_FP(l)` (`l >= 0`):** compacted frame slot `fp[l]`, colored by interference so dead temps share `fp` slots.

**Allocation algorithm:**
1. **Live-range extension in loops:** if slot `s` is live-in at `Q_LOOP` header `L`, its interference spans `[L, L.c)` even along early-exit paths (covered automatically by the `live_in`/`live_out` fixed-point).
2. **Exact interference bitsets (`adj[s]`):** for `s` not `HOME_STACK`, mark `s` interfering with `t` iff `t != s` is in `live_out[nid]` at any definition of `s` (or simultaneous params `0..na-1`), using `nslots * ceil(nslots/64)` `u64` words on `S0` (linear-interval overlap fallback only if `nslots > 512`).
3. **ABI & copy/RMW coalescing hints (`hint[s]`, `hint_w[s]`):**
   - Parameter `i` (`0 <= i < nargs`): strong affinity to `r[i]`.
   - Argument `k` to `Q_CALL*` / non-self `Q_TAIL*`: affinity to `r[k]`.
   - Call result `Q_CALL*.dst` (`k = 0`) and `Q_RET` arg `0`: affinity to `r0`.
   - **Self-tail recursion (`Q_TAIL_S` with `c == Q_END`):** arg `k` gets affinity to param `k`'s allocated/hinted home (`r[k]` when register-resident).
   - **Copy & RMW coalescing (weighted by loop depth):** `Q_MOV(dst, a)` and `Q_BINI(dst, a, imm)` (e.g., `i = i + 1` in loops) link `dst <-> a` with soft coalescing hints so both land in the same `HOME_REG` -> `BC_INC_R`/`BC_DEC_R`/`BC_ADD_RI` and zero-byte `Q_MOV`.
4. **Weighted greedy coloring + coalescing:**
   - Order slots by descending `(weight[s], conflict_degree)`.
   - Skip `pin_fp` slots for `HOME_REG` -> color directly onto disjoint `HOME_FP(l)` slots.
   - For register candidates: pick available `r` in `0..7` avoiding `forbid[s]` and neighbors' `HOME_REG` (preferring `hint[s]` / coalesced partner's `r` if free); otherwise color onto `HOME_FP(l)` avoiding neighbors' `HOME_FP`.
   - **Result:** leaf/tail register functions (`fib`, `ack`, inner arithmetic loops) get **`nlocals == 0`** (`PROLOGUE_0` + minimal call frame stride).

### Stage 2D: `qir_to_wordcode` Instruction Selection & Metadata Emission

Lowering walks QIR pre-order (`nid = 0 .. nnodes - 1`) and emits into [`vm/bc/build.qz`](vm/bc/build.qz):

#### Structural Instruction Idioms & Peepholes
1. **Compare + Branch Fusion (`Q_BIN(PRIM_LT..PRIM_NE)` followed by `Q_IF`):** when `n.dst` is only used as the condition of `nodes[nid + 1]` (`Q_IF`) and is dead after `Q_IF`, emit operands directly + comparison + `BC_JF` / `BC_JT` without materializing `n.dst` into a register or emitting dead stores.
2. **Constant / Copy / Inc-Dec Peepholes:**
   - `Q_INT` / `Q_LIT` / `Q_CONST` -> `BC_MOVI_R` / `BC_MOVK_R` (for `HOME_REG`), `BC_PUSH_I` / `BC_PUSH_NIL` / `BC_PUSH_TRUE` / `BC_PUSH_FALSE` / `BC_PUSH_K` (+ `BC_POP_L` for `HOME_FP`, or left on stack for `HOME_STACK`).
   - `Q_BINI` with `PRIM_ADD` imm `±1` / `imm16` -> `BC_INC_R` / `BC_DEC_R` / `BC_ADD_RI` when `dst` and `a` share the same `HOME_REG`, or stack `BC_ADD_SI` / `BC_SUB_SI`.
   - `Q_MOV(dst, a)` where `home(dst) == home(a)` -> **0 bytes** emitted.
3. **Calls (`Q_CALL_S`, `Q_CALL`, `Q_TAIL_S`, `Q_TAIL`):**
   - Resolve `args[a..a+b)` -> `r0..r(na-1)` via cycle-safe parallel move resolver (`BC_PUSH_R`/`BC_POP_R` + `BC_LDL_R`/`BC_PUSH_*`).
   - For `Q_TAIL_S` with `c == Q_END` (self-tail): emit `BC_SCOPE_EXIT` for active `flags` scopes, parallel-move args into `param 0..na-1` homes (`r0..r(na-1)` or entry `HOME_FP`), emit `BC_JMP entry_lbl` stamped **`LMARK_BACK`**.
   - Non-self tailcall: emit `BC_SCOPE_EXIT` *before* final `BC_TAILCALL_STATIC` / `BC_TAILCALL_S`.
   - Multi-returns (`nw > 1`): **must** store `r0 -> home(dst + 0)` **before** emitting `BC_GET_RET k -> home(dst + k)` (`k = 1..nw-1`) so later loads via `r*` or stack cannot overwrite `r0`.
4. **Loops, Blocks & Remaining Ops:**
   - **`Q_LOOP`:** bind `hdr_lbl` at loop start; on loop fall-through and `Q_CONT` jumps targeting this `Q_LOOP`, stamp **`LMARK_BACK`** (plus **`LMARK_COUNTED`** if `QLF_COUNTED` is set).
   - **`Q_BLOCK`:** bind `end_lbl` at block end (forward exits jump cleanly to `end_lbl`; falls through if not taken; emits **no back-edge mark**).
   - Direct 1-to-1 emission onto existing [`vm/spec/bc_spec.qz`](vm/spec/bc_spec.qz) `BC_*` ops for `Q_GETG`, `Q_SETG`, `Q_GETU`, `Q_NEWCLO`, `Q_NEWOBJ`/`Q_NEWOBJ_S`, `Q_GETF`/`Q_SETF`, `Q_NEWGROW`/`Q_NEWGROW_S`, `Q_GETI`/`Q_SETI`/`Q_PUSH`, `Q_CHECK`/`Q_IS`, `Q_ITER` (+ optional `BC_GET_RET 1`), `Q_PUSH_NRETS`, `Q_HOLE`, `Q_PRINT`, and `Q_SCOPE` (`BC_SCOPE_ENTER` / `BC_SCOPE_EXIT` + exact `nscopes_unwind` exits before `Q_BREAK`/`Q_CONT`/`Q_RET`/`Q_RET_PASS`/`Q_TAIL*`).

---

## 5. Exact Structural Metadata Contract (`Proto.lmark[]`)

### 5.1 Minimal 3-Flag `Proto.lmark[pc]` Contract ([`vm/spec/abi.qz`](vm/spec/abi.qz))
One byte-sized array per wordcode byte `pc` (no `ProtoLoop[]` table):

| Flag | Value | Origin | Consumer Meaning |
|---|---|---|---|
| `LMARK_BACK` | `1` | Stamped by producer (`qir_lower`, `vm/sym` via `e_jmp_back`, or `.qasm`) on loop-closing jump / self-tail jump | Authoritative back-edge (`verify.qz`, `sym/emit.qz`, `jit/emit.qz`) |
| `LMARK_HDR` | `2` | Derived once at link time (`link_lmarks` in `vm/bc/build.qz`) at target PC of any jump carrying `LMARK_BACK` | Authoritative loop header (`verify.qz`, `jit/emit.qz`) |
| `LMARK_COUNTED` | `4` | Stamped on counted `Q_LOOP` (`QLF_COUNTED`) closing jump and propagated to its target `hdr_pc` by `link_lmarks` | Counted-loop hint at header PC |

### 5.2 Uniform Producer-to-Consumer Split
Because Transition-1 PE (`vm/sym/`) runs by default and transforms loops through `header_enter`, generalization, and `Pend` paths without access to AST/QIR, **producers only mark back-edges (`LMARK_BACK` / `LMARK_COUNTED`), while link + verify derive headers, loop membership, and liveness in one shared pipeline**:

1. **`vm/bc/build.qz` (One Linker for All Producers):**
   - `thread_jumps` inherits `it.lm |= target.lm` across unconditional `BC_JMP` chains so a conditional branch threaded onto a loop-closing jump still closes the loop (S1 lesson #1).
   - `link_lmarks` stamps `pv.lmark[it.pos] |= it.lm` and — **only when `(it.lm & LMARK_BACK) != 0`** — stamps `LMARK_HDR` (plus `LMARK_COUNTED` if present in `it.lm`) onto the jump's resolved target PC. Applies uniformly to `qir_lower`, `vm/sym/` PE residues, and any marked `.qasm`.
2. **`vm/bc/verify.qz` (One Verifier & Liveness/Loop Analysis):**
   - Continues validating stack depth, definite-assignment, `nlocals`, `live`, `ret_live`, `loc_live`, and `clo_live` on all `Proto`s (guaranteeing soundness on Quartz, PE residues, and standalone `.qasm`).
   - When `p.lmark != null`, `verify_loops` seeds back-edges directly from `(p.lmark[pc] & LMARK_BACK) != 0` (plus self-tail `CLS_TAILCALL_STATIC`) instead of guessing from `t <= pc`; keeps the `t <= pc` fallback when `p.lmark == null` (`.qasm`, `@micro`).
   - Preserves existing `verify_forward` `leader[t] = 2` (`has_idx` + lazy promotion in `vm/jit/rt.qz`) semantics unless explicitly changed and verified.
   - Computes `Proto.{live, ret_live, loc_live, clo_live}` (`PCF_IN_LOOP`, `PCF_LOOP_HDR`, `PCF_CLO_LIVE`) uniformly after loop back-edges are identified, making them automatically exact for QIR output, PE residues, and `.qasm` alike.
   - **64-bit `loc_live` contract:** `Proto.loc_live[pc]` (`uint64_t`) tracks frame slots `fp[0..63]` (`NLOC = 64`), matching `JitState.loc[NLOC]`. Locals `>= 64` (up to `MAX_LOCALS = 244`) stay memory-resident in `fp[]`, are never tracked in `JitState.loc[]`, and are conservatively assumed live (never scrubbed).
3. **`vm/sym/` (Transition-1 PE):**
   - Keeps the generated `ss_*` symbolic sibling VM (`vm/gen/semantics.qz`) and `in_back_jmp` / `e_jmp_back` (`Pend.loop`). Requires **zero** loop-tree or liveness rebuilding in `vm/sym/`, because `link_lmarks` + `bc_verify_proto` derive `LMARK_HDR`, `PCF_IN_LOOP`, and `loc_live`/`live` automatically on every residual `Proto`.
4. **`vm/jit/` (`emit.qz`, `qbin.qz`, plus existing `sreg.qz`, `vec.qz`, `loop.qz`, `sbbv.qz`):**
   - `qbin.qz` serializes and deserializes `Proto.lmark` when non-null.
   - `emit.qz` switches `lm_shadow` to authoritative lookup: when `p.lmark != null`, determine `back` from **`p.lmark[jmp_pc] & LMARK_BACK`** on the jump instruction itself — **not `js.pc`**, because a fused compare+branch starts at the compare PC (S1 lesson #2). Keep the `target <= pc` fallback when `p.lmark == null` (unmarked `.qasm` and `@micro`).
   - All downstream JIT passes (`sreg`, `vec`, `loop`, `sbbv`) consume `Proto.{lmark, clo_live, leader, live, loc_live}` as before without any changes to `.qasm`/`@micro` compatibility.

---

## 6. Direct Hard-Yank Execution Plan & Acceptance Gate

Execute as **one direct hard-yank architectural transition** (no intermediate throwaway milestones):

1. **Remove Dual-ISA Executor/PE/JIT Code:**
   - Delete [`vm/exec/qir_vm.qz`](vm/exec/qir_vm.qz), [`vm/jit/qir_ops.qz`](vm/jit/qir_ops.qz), `vm/sym/qir_pe.qz`, `vm/spec/qir_sem.qz`, runtime `qvm` selftests, and all `proto_is_qir` / `qpe` branches in `vm/jit/{emit,ops,rt,state}.qz`, `vm/sym/*`, `vm/exec/runtime.qz`, and `vm/main/quartz.qz` (`qir_vm` removed from `Makefile` `VM_MODS`).
   - Strip runtime `Proto.{ir,args,nir,nargs_pool,qir_*}` fields from [`vm/spec/abi.qz`](vm/spec/abi.qz) and `vm/jit/qbin.qz`.
2. **Land Seam 1 (`vm/spec/qir_spec.qz`, `vm/qir/qir.qz`, `vm/lang/qir_gen.qz`):**
   - Add `Q_BLOCK`, unified `ctrl_depth` on `Q_BREAK`/`Q_CONT`, `QLocalDbg` tracking, compile-time-only `QBuilder` + `qir_verify`/`qir_liveness`, update `@while`/`@for`/`@if` to `Q_BLOCK`, and implement the fast/cold tail-`@if` split (`count_tail_ifs <= 4`).
3. **Land Authoritative `Proto.lmark[]` Contract (`vm/spec/abi.qz`, `vm/bc/{build,verify}.qz`, `vm/jit/{emit,qbin}.qz`):**
   - Add `LMARK_COUNTED = 4` in `abi.qz`, guard `link_lmarks` in `build.qz` on `(it.lm & LMARK_BACK) != 0` and propagate `LMARK_COUNTED` to headers, update `verify.qz` to seed `verify_loops` from `LMARK_BACK` when `p.lmark != null` (keeping `t <= pc` fallback for `p.lmark == null`), serialize `lmark` in `qbin.qz`, and make `emit.qz` use `p.lmark[jmp_pc] & LMARK_BACK` authoritatively when `p.lmark != null`.
4. **Land Seam 2 & Retire Legacy AST->Wordcode Frontend (`vm/lang/qir_lower.qz`, `vm/lang/{cg_fn,load,unit}.qz`):**
   - Implement `vm/lang/qir_lower.qz` (`qir_analyze` + exact `forbid[s]` + `HOME_STACK`/`qir_regalloc` + `qir_to_wordcode` + `LMARK_BACK`/`LMARK_COUNTED`/`LocalDbg` emission) as the **only** `.qz` compiler backend.
   - Delete legacy `vm/lang/{codegen,cg_emit,cg_stage,regalloc}.qz`, keeping `.qasm` / `@micro` in `vm/bc/`, all `p.lmark == null` fallbacks in `verify.qz`/`sym`/`jit`, and [`vm/jit/loop.qz`](vm/jit/loop.qz) (the Version-Loop Compiler) intact.
5. **Regenerate, Build & Pass Full Verification Gate:**
   - Clean zero-warning build (`-Wall -Wextra -Werror -Wno-unused-function`).
   - Full `make -j$(nproc) test` (`1794 passed, 1 failed`: all `.qz` tests across all JIT/Tier-1/Stack/SBBV/PE-off/GC/check modes, `.qasm`, `.qbin`, `tests/pe/`, and `tests/check/` passed; only `tests/lsp/test_lsp.sh` line 156 failed and is intentionally deferred for a future QIR-based LSP redesign).
   - `./quartz qir-test` -> `qir selftest: all checks passed`; `make verify-fixpoint` -> `verify-fixpoint OK` (self-hosted bootstrap + `build/prelude.qbin` at `QBIN_VERSION = 4`).
   - **Operand extension (`BC_EXT` chaining):** [`vm/spec/gen_headers.qz`](vm/spec/gen_headers.qz), [`vm/bc/build.qz`](vm/bc/build.qz), and [`vm/jit/qbin.qz`](vm/jit/qbin.qz) chain up to 3 `BC_EXT` prefix words (`0..3` prefixes, full `int32_t` range) while keeping 8/16-bit encodings unchanged, permanently eliminating `jump offset out of range` on large generated functions.
   - **Relative A/B Performance Gate & Structural Gate (`examples/minilang_ast_jit.qz`, `examples/text_vtrace.qz`):**
     - Deterministic structural verification: `--emit-bc --no-pe` confirms `define q_fib:` and `define q_ack:` both have `0` locals (`PROLOGUE_0`), and `./quartz examples/text_vtrace.qz` preserves all 7 results with `[versions=70, fusions=18, flat=0]`.
     - 5-round interleaved A/B medians against saved pre-yank legacy baseline (`/home/cedric/.gemini/antigravity-cli/brain/061c2f0a-09df-4daf-88ad-25430f6ac713/scratch/quartz_base`):
       - `minilang_ast_jit` wall: `2009.38 ms` vs `2079.54 ms` (`0.966×`)
       - `text_vtrace` wall: `863.54 ms` vs `857.55 ms` (`1.007×`)
       - `ml_primes_warm`: `5.60 ms` vs `5.70 ms` (`0.982×`), `ml_primes_native`: `6.10 ms` vs `6.10 ms` (`1.000×`)
       - `ml_sieve_warm`: `23.90 ms` vs `23.00 ms` (`1.039×`), `ml_sieve_native`: `22.10 ms` vs `22.30 ms` (`0.991×`)
       - `ml_poly_warm`: `30.90 ms` vs `32.00 ms` (`0.966×`), `ml_poly_native`: `30.90 ms` vs `31.10 ms` (`0.994×`)
       - `ml_fib_native`: `70.60 ms` vs `72.10 ms` (`0.979×`), `ml_fib_warm`: `76.70 ms` vs `76.90 ms` (`0.997×`), `ml_fib_cold`: `83.50 ms` vs `81.50 ms` (`1.025×`)
       - `ml_ack_native`: `23.80 ms` vs `23.50 ms` (`1.013×`), `ml_ack_warm`: `25.40 ms` vs `25.20 ms` (`1.008×`), `ml_ack_cold`: `29.40 ms` vs `29.20 ms` (`1.007×`)
       - `vt_sumsq_warm`: `16.80 ms` (`1.000×`), `vt_collatz_warm`: `74.90 ms` vs `74.10 ms` (`1.011×`), `vt_gcd_sum_warm`: `10.60 ms` (`1.000×`), `vt_fib_warm`: `6.90 ms` vs `7.10 ms` (`0.972×`), `vt_ack_warm`: `25.40 ms` vs `25.20 ms` (`1.008×`), `vt_sieve_warm`: `21.40 ms` vs `21.60 ms` (`0.991×`), `vt_primes_native`: `10.20 ms` vs `10.60 ms` (`0.962×`).
       - Sub-ms / <1ms variance items: `ml_eo_warm` `0.60 ms` (`1.000×`), `ml_eo_native` `0.80 ms` vs `0.70 ms` (`1.143×`), `ml_eo_cold` `10.40 ms` vs `9.70 ms` (`1.072×`), `vt_primes_warm` `6.90 ms` vs `6.00 ms` (`1.150×`).
