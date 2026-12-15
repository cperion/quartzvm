# Recursive Tree Register Allocation for Hybrid Stack-Register Wordcode

> **Design & discovery note.** Generalizes Sethi-Ullman expression-tree allocation from the 3-slot Wordcode eval stack (`stk[0..2]`) to the entire structured QIR control-flow tree (`Q_LOOP`, `Q_IF`, `Q_BLOCK`, `Q_SCOPE`), replacing the $O(S^2)$ interference bitmatrix in [`vm/qir/lower.qz`](../../vm/qir/lower.qz) with a 2-pass $O(N)$ recursive allocator.

---

## 1. The Discovery: The Hybrid Machine & The Fibonacci Partition

QuartzVM's execution ISA (Stack Wordcode) is neither a pure stack machine nor a pure register machine — it is a **hybrid machine** with three storage tiers:

| Tier | Hardware / ISA Meaning | Role |
|---|---|---|
| **Eval stack** (`stk[0..2]`, 3 slots) | Ephemeral LIFO expression stack (`tos_depth` statically verified `0..3`) | Swallows pure expression trees at **0 register cost** |
| **Physical registers** (`r0..r7`, 8 GPRs) | Pinned x86-64 GPRs, pre-registerized for copy-and-patch stencils | Holds loop-carried state, ABI parameters, and live values |
| **Frame slots** (`fp[0..255]`) | Spill slots in the call frame (`LOAD_FP` / `STORE_FP`) | Cold state and overflow when live demand exceeds 8 |

And in Quartz's execution loop, **PE virtualizes all three tiers back into ordinary symbolic variables** whenever a larger region fuses (`H_0` Version-Tree Rebake / `L(W)`). That leaves `lower.qz` with one clean job: map a strictly structured QIR tree onto `(stk[0..2], r0..r7, fp[])`.

### The Fibonacci Symmetry (`1, 2, 3, 5, 8`)

Notice the recursive split between **carried state** ($F_{n-1}$) and **working/expression budget** ($F_{n-2}$) at every level of the machine:

```text
  8 physical regs  =  5 loop-carried state   +  3 working / inner scratch
  5                =  3 inner hot vars       +  2 operands
  3 eval stack     =  2 binary operands      +  1 TOS result
  2                =  1 held left child      +  1 right child
```

- At the **expression level**, Sethi-Ullman on the 3-slot stack absorbs whole expression trees (`su_need <= 3`) without consuming any of `r0..r7`.
- At the **control-flow level**, QIR is **strictly structured** (no arbitrary CFG jumps — every control construct is a tree node: `Q_IF`, `Q_LOOP`, `Q_BLOCK`, `Q_SCOPE`).
- Therefore, **register allocation does not need an arbitrary-CFG $O(S^2)$ interference graph**. The exact same recursive principle that solves expression trees solves the entire function in **two linear passes over the QIR tree**!

---

## 2. Why This Matters for `H_0` Version-Tree Rebake

In `H_0` Version-Tree Rebake ([`QIR_PE.md`](QIR_PE.md)), a hot root function compiles into a multi-arm tree:

```text
if guards_0(params) then
    arm_0   (clean H_0 loop)
else if guards_1(params) then
    arm_1   (clean H_0 loop)
...
else
    H_0 fallback
end
```

With an uncapped number of arms, total QIR slots $S$ grows linearly with the number of arms, even though the **simultaneous live set** inside any single arm is still tiny ($\le 8$).

- The current `ql_regalloc` builds an $O(S^2)$ bitmatrix for $S \le 1024$ and falls back to coarse `[first_nid..last_nid]` interval overlap above $1024$ slots.
- A **recursive tree allocator** runs in **$O(N)$ time** regardless of $S$: every `Q_IF` arm is disjoint, so every arm receives the **exact same `R_avail`** and gets full access to `r0..r7` with zero quadratic blowup.

---

## 3. The Algorithm (3 Linear Passes, $O(N)$)

### Pass 0: 3-Depth Sethi-Ullman Stack-Tree Promotion *(already implemented in `ql_try_promote_stack`)*

Before any register is allocated, promote single-def, single-use expression subtrees to `QH_STACK`:

- For each node $u$, compute:
  - `tree_lo[u]`: start of the contiguous promoted expression subtree rooted at $u$.
  - `su_need[u]`: peak eval-stack depth required to evaluate `[tree_lo[u] .. u]` and leave its result on TOS.
- For a $k$-ary stack consumer $u$ with operands $(s_0, \dots, s_{k-1})$ pushed left-to-right, a contiguous prefix $(s_0, \dots, s_{m-1})$ is promoted to `QH_STACK` iff:
  $$\forall j \in [0, m):\quad j + \text{su\_need}[\text{def}(s_j)] \le 3$$
  preserving exact left-to-right evaluation order (100% safe with traps/metamethods).
- Every `QH_STACK` and `QH_CONST` slot is completely invisible to Passes 1 & 2.

---

### Pass 1: Bottom-Up Liveness, Demand & Priority (`demand(region)`)

Walk the structured QIR tree bottom-up (one pass over `[0 .. nnodes)`):

1. **Exact structured liveness**:
   - Each slot $s$ has its last-use point inside the enclosing `Q_LOOP` / `Q_BLOCK` / `Q_IF` (already computed by `ql_analyze` via backwards dataflow).
   - A slot is **loop-carried** at `Q_LOOP L` if it is live-in at `L`'s header (or live-in at any `Q_CONT` / `Q_BREAK` target of `L`).
   - A slot is **live-across** a child region $C$ if it is live-in at $C$'s entry AND live-out at $C$'s exit (or live at a `Q_BREAK`/`Q_CONT` escaping $C$).
2. **Weighted priority score** per slot $s$:
   - Every use/def at loop nesting depth $d$ adds $W(d) = 10^{\min(d, 6)}$ (so inner-loop variables strictly outrank outer-loop variables).
   - ABI parameter/call/tailcall hints (`r0..r(nargs-1)`) and `Q_MOV` coalescing weights are recorded alongside priority.
3. **Bottom-up register demand** per structural node:
   - **Leaf / straight-line op**: `demand = 0` if `QH_STACK` / `QH_CONST`, else `1` if it defines a live non-stack slot.
   - **`Q_IF(c, A, B)`**: arms are disjoint → `demand = max(demand(A), demand(B))`.
   - **`Q_BLOCK(body)`**: `demand = demand(body)`.
   - **`Q_LOOP(body)`**: `demand = |carried(L)| + demand_inner(body)`, tracking the max inner-loop weight `max_w(L)` so an outer loop knows when an inner loop is hotter than its own cold carried state.

---

### Pass 2: Top-Down Recursive Assignment `alloc(lo, hi, R_avail, F_avail)`

Maintain two bitsets of currently free homes:
- `R_avail` (`u8` bitmask of free physical registers in `r0..r7`, initially `0xFF` minus `r0..r(nargs-1)` pinned to live entry params).
- `F_avail` (bitset of free `fp[]` spill slots, so dead frame slots are reused across disjoint `Q_IF` arms and sequential scopes just like registers!).

Define **`pick_home(s, R_avail, F_avail)`**:
1. If `s` is pinned to `fp` (`pin_fp[s]`, e.g. scope-stack mark or address-taken): allocate lowest free bit in `F_avail`.
2. If `R_avail != 0`:
   - If `s` has an ABI hint `r` (param / call arg / return reg) and `r ∈ R_avail`: pick `r`.
   - Else if `s` has a `Q_MOV`-coalesced partner `p` already assigned `r` and `r ∈ R_avail`: pick `r`.
   - Else pick lowest free bit `r ∈ R_avail`.
3. Else (`R_avail == 0`): spill `s` to lowest free bit in `F_avail`.

Now recurse over the QIR tree `alloc(lo, hi, R_avail, F_avail)`:

#### Rule 1 — Sequence (`S_1; S_2`)
- Process node $i$:
  - Any operand slot $x$ whose **last use** is $i$ (and is not live-out of $i$) releases its home back into `R_avail` / `F_avail` **immediately after** $i$ (or before allocating `dst` if `dst` can reuse `x`'s register, avoiding a move!).
  - If node $i$ defines an unallocated non-stack slot `dst`, assign `pick_home(dst, R_avail, F_avail)` and clear its bit from `R_avail` / `F_avail`.

#### Rule 2 — `Q_IF(cond) { then } else { else }`
- Compute `R_after_cond` (releasing `cond` if dead after the branch).
- Any slot live-out of `Q_IF` (or live at an enclosing loop header) stays **pinned** (not released inside either arm).
- Recurse on **both** arms with the **exact same** `(R_after_cond, F_after_cond)`:
  ```text
  alloc(then_lo, else_lo, R_after_cond, F_after_cond)
  alloc(else_lo, end_id,  R_after_cond, F_after_cond)
  ```
- Slots defined in *both* arms and live-out of `Q_IF` (phi/join slots) are pre-allocated **before** recursing into either arm, so both arms write into the exact same register/fp home with zero join-point shuffles!

#### Rule 3 — `Q_LOOP { body }`
- Identify `carried(L)`: slots live-in at `L`'s header that are used or modified inside `L`.
- Identify `inner_hot(L)`: high-priority slots defined inside nested inner loops of `L` (`max_w(inner) > weight(s)`).
- Partition `R_avail`:
  1. Keep already-allocated `live_across(L)` slots in their homes — **except** if `|live_across(L)| + demand(L) > 8`, cold outer slots (unused inside `L` or lower weight than `inner_hot(L)`) can be assigned `QH_FP` so the inner loop keeps `r0..r7`!
  2. Assign unallocated `carried(L)` slots in descending priority order (respecting inner-loop reservation `R_inner` when `L` contains a hotter inner loop).
  3. Recurse: `alloc(L + 1, L.end, R_body, F_body)`.
- After `L` exits: release all slots that are dead in `live_out(L)` back into `R_avail` / `F_avail`.

#### Rule 4 — `Q_BLOCK { body }` & `Q_SCOPE { body }`
- Pre-allocate any slot defined inside `body` that is live-out of the block/scope (so `Q_BREAK` paths and fall-through agree on one home).
- Recurse `alloc(body_lo, body_hi, R_avail, F_avail)`.
- Release block-local dead slots on exit.

---

## 4. Complexity & Properties

| Property | Current `ql_regalloc` | Recursive Tree Allocator |
|---|---|---|
| Time complexity | $O(N + S^2)$ (bitmatrix for $S \le 1024$) | **$O(N)$** (pure tree walk) |
| Space complexity | $O(S^2 / 8)$ bitmatrix | **$O(N + S)$** |
| Multi-arm Version Trees | Interval fallback past 1024 slots | **Exact per-arm register reuse** at any arm count |
| Expression temporaries | Already handled by Pass 0 (Sethi-Ullman `stk[0..2]`) | Same Pass 0, 0 regs consumed |
| Inner-loop priority | Global priority sort | Bottom-up demand + weight partition |
| Join/phi agreement | Bitmatrix + coalescing | Pre-allocated at `Q_IF` / `Q_BLOCK` / `Q_LOOP` header |

---

## 5. Implementation & Verification Plan

1. **Prototype behind a clean toggle** in [`vm/qir/lower.qz`](../../vm/qir/lower.qz) (comparing `ql_regalloc_tree` vs `ql_regalloc` head-to-head on identical QIR).
2. **Verify correctness**:
   - `make -j$(nproc) test` (1,869 tests, including `bc_verify_proto` static `tos_depth <= 3` and liveness verification on every function).
   - `make verify-fixpoint` (self-hosted compiler fixpoint).
3. **Benchmark head-to-head**:
   - `bench/tailcall_sm.qz`, `examples/monad_vm.qz`, `examples/lua55_monad.qz --bench`, `bench/csv2json.qz`, and AWFY scale 10 — checking both runtime speed and compile time / `fp[]` spill counts.
4. Once `ql_regalloc_tree` matches or beats `ql_regalloc` across all suites, remove the $O(S^2)$ interference bitmatrix completely.
