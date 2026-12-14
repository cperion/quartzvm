# One walker: specialization, loops, inlining and metatracing as `walk(node, context)`

Status: design. Companion to [PE.md](PE.md) (the symbolic sibling of each VM) and
[SYMBOLIC_REG_VM.md](SYMBOLIC_REG_VM.md) (level 2 over recorded micro-ops).

## 1. The observation

The runtime compiler reads wordcode and recorded micro-ops. Both are flattened forms of the AST, and a large
part of the compiler exists to get the tree back:

| What the AST states | Where the compiler reconstructs it today |
|---|---|
| a loop: `N_LOOP`, its header, its exit, its back edge | `taken <= pc` back-edge guess ([`vm/jit/emit.qz`](vm/jit/emit.qz) `branch_ex`), `rec_ve_reaches` BFS, `loop_dfs_rpo` + dominators + `region_rebuild_cfg` ([`vm/jit/loop.qz`](vm/jit/loop.qz)), `sreg_discover_region` BFS ([`vm/jit/sreg.qz`](vm/jit/sreg.qz)), `loop_s`/`loop_e` ([`vm/lang/regalloc.qz`](vm/lang/regalloc.qz)) |
| an expression is a tree | value numbering and the backward tree builder over register moves (`loop.qz`), `SVal` links in `sreg` |
| a variable is one slot | `STORE_FP`/`LOAD_FP` forwarding, MOV-chain collapsing, header alias discovery |
| a variable has one representation per path | box/unbox and `G2F`/`F2G` ping-pong removal after the fact |
| a call is a subtree to walk | inlining gates, splicing recorded callee ops |

Codegen knows all of this exactly ([`vm/lang/codegen.qz`](vm/lang/codegen.qz) `gen_while_loop`,
`gen_state_loop`, `gen_iter_loop`: `lt`, `le`, the final `BC_JMP lt`), and emits it as plain jumps.

[`lib/vtrace_ast.qz`](lib/vtrace_ast.qz) shows the alternative works: MiniLang, a tree-walking interpreter run
through vtrace's lazy versioning, reaches the speed of hand-written Quartz on every benchmark
(`examples/minilang_ast_jit.qz`: primes, sieve, polymorphic sum, fib, ack, mutual recursion), with no bytecode
and no IR.

## 2. One operation

The compiler is one walk over the AST with an abstract context:

```
walk(node, ctx) -> residue
```

`ctx` holds, for each slot, a symbolic value (known, or unknown with a tag/shape/range fact), the virtual
objects, the inlined call stack, and the green values. What every optimization becomes:

| Today | In the walk |
|---|---|
| constant folding, dead branches | a node whose inputs are known runs; a branch on a known condition walks one arm |
| type specialization, guards | a fact in `ctx`, obtained once by peeking + guard, as level 2 does today (PE.md §8.1) |
| inlining | walking the callee's body subtree in the caller's context |
| peeling, unrolling | revisiting a loop node with a *different* context |
| loop formation | revisiting a loop node with an *equal* context |
| generalization, version cap | widening `ctx` at a node; the only source of termination |
| scalar replacement | virtual objects in `ctx` (PE.md §7.2), unchanged |
| metatracing | a green value is part of `ctx`; see §4 |

There is no pass pipeline. Like PE.md §1: each node has one question, *can it run?* If yes it runs; if no it is
emitted with everything known at that moment.

## 3. Cycles are an AST fact

A version is `(node, ctx)`. A loop is a revisit of an `N_LOOP` node (or a function entry, for recursion) with a
`ctx` that fits an existing version there. Detection is a lookup in that node's version list; there is no graph
search, no back-edge guess and no region discovery:

- **region** = the subtree of the loop node, plus inlined callee subtrees walked from it;
- **nesting** = the tree;
- **exits** = `break`/`return` nodes leaving the subtree, plus failed guards;
- **irreducible control flow** cannot occur.

Revisit policy is the one in PE.md §6, now stated per node instead of per pc:

- **static knowledge** (level 1 today): one residue; at a revisit through residual control flow, generalize the
  header context and re-walk until it fits.
- **runtime knowledge** (level 2 today): one version per reached context, at most `CAP` per node, then widen to
  generic.

The two levels stop being two evaluators over two IRs. They are one walker with two join policies, which is what
PE.md §8 already says they are ("the levels share one semantics and differ in where their knowledge comes from").

## 4. Metatracing is the same rule

A guest interpreter is a Quartz loop:

```
for true do
  let op = @.interpret(code, pc)     -- `pc` is green
  ...dispatch...
end
```

The dispatch loop is an `N_LOOP` node. Green values are part of `ctx`, so walking the dispatch loop with green
`pc = 17` and later revisiting it with green `pc = 17` and a fitting context is a revisit like any other:

- host loop: loop node revisited with an equal context;
- guest loop: dispatch-loop node revisited with an equal green `pc` (and a fitting context).

Revisits of the dispatch loop with *different* green values are unrolling (§2): the walker continues into the
next guest instruction, as vtrace does. The guest cycle's region is the chain of dispatch-loop visits between two
visits with the same green key; the walker builds it as it goes, so nothing has to be searched afterwards.

## 5. One source of truth

The walker is not a second evaluator. Its rules come from what already exists:

- **node kinds**: `NODE_KINDS` in [`vm/spec/lang_spec.qz`](vm/spec/lang_spec.qz) (44 kinds);
- **operators**: `BINOPS` / `UNOP_FOLDS` already map node operators to primitives (`B_ADD → PRIM_ADD`, ...);
- **primitive semantics**: [`vm/gen/semantics.qz`](vm/gen/semantics.qz) at its three binding times: `const`
  (`prim_fold1/2`), `typed` (micro-op templates), `dyn` (`vm_prim1/2`).

A node's rule is its codegen lowering read as a composition: what codegen would emit for the node, executed in
the head where inputs are known and emitted where they are not. That is how PE.md §9 builds the symbolic stack VM
from handler compositions; the walker does it one level up. This is the difference from the removed AST partial
evaluator (`boot/lang.qz`): that one was a separate implementation of the semantics; this one has no semantics of
its own.

## 6. Residues

The walker's output is a residue in a target language. Backends plug in at emission:

| Residue | Consumer | Exists today as |
|---|---|---|
| micro-ops | Tier 0 stencils / Tier 1 handlers | the LBBV's `tile_h` emission |
| wordcode | stack VM; `quartz emit` | `vm/sym` output |
| Quartz source | `@.loadstring` | `lib/vtrace`, `lib/vtrace_ast` |
| C | `lib/c` | `c.within` staging through `@if`/`@while`/`@let` hooks |

The staging hooks (`HOOKS` in `lang_spec`) are already this idea in the language: the same AST interpreted in
another domain. The walker makes the JIT one more domain.

Wordcode stays: it is what the baseline interpreter runs, and where exits resume (§7). It stops being the
compiler's input.

## 7. Exits

A failed guard or an untaken cold branch resumes in the baseline interpreter. A resume point is `(node, ctx)`,
and the baseline runs wordcode, so codegen records a **resume map**:

- per node: the wordcode pc where its evaluation starts and where it ends, and the operand-stack depth there;
- per `N_LOOP`: header pc, exit pc, back-edge pcs (this is the loop table).

An exit at node `n` writes the unknown slots of `ctx` to their frame slots, pushes the values of the sibling
subexpressions already evaluated (post-order is fixed by codegen, so their order and count are known), and jumps
to the pc where `n` ends. The exit stubs are what level 2 emits today; only their description changes from a
`JitState` at a pc to a `ctx` at a node.

## 8. What changes, what goes away

Goes away once the walker owns a region:
- `taken <= pc` back-edge classification and `rec_ve_reaches` ([`vm/jit/emit.qz`](vm/jit/emit.qz));
- `loop_extract_dag`, `region_rebuild_cfg`, `loop_dfs_rpo`, dominator computation ([`vm/jit/loop.qz`](vm/jit/loop.qz));
- `sreg_discover_region` and the reconstruction parts of `sreg_step` (forwarding, alias, coercion links)
  ([`vm/jit/sreg.qz`](vm/jit/sreg.qz));
- regalloc's private loop discovery (`loop_s`/`loop_e`).

Stays:
- `semantics.qz`, the micro-op templates, stencils, Tier 1;
- facts, guards, virtual objects, the version cap and `widen_generic`;
- exit stubs, GC masks, the register ABI;
- wordcode and the stack VM as baseline and resume target.

## 9. Slices

Each slice is usable on its own and measured against the current compiler.

**S1: resume map and loop table, shadow mode.** Codegen records, per proto, the loop table (header pc, exit pc,
back-edge pcs, parent) and node start/end pcs. The JIT computes back edges from the table *next to* today's
`taken <= pc` and counts disagreements over the test suite and benchmarks. No behavior change. Every disagreement
is either a heuristic bug or a codegen shape the table misses.

*S1 status: done.* Loops are marked by whoever creates them, as per-pc `Proto.lmark` (`LMARK_BACK` on the
closing jump, `LMARK_HDR` on its target, derived at link):
- codegen: `emit_jmp_back` in `gen_while_loop`, `gen_state_loop`, `gen_iter_loop` (plain and `@for`),
  `gen_while_staged`, and `emit_jmp_top` (a self tail call is a loop through the function entry);
- regalloc carries the flag on the `VK_JMP` item; the assembler records it (`asm_fn_jmp_back`, `link_lmarks`);
- jump threading (`thread_jumps`): a jump that hops through a marked jump closes the same loop and inherits the
  mark (an `if` at the end of a loop body becomes a conditional back edge);
- PE (`vm/sym`): a residual jump closing a header is marked when the input jump that reached it was marked,
  including pending paths created by a forked input back edge (`Pend.loop`); forward joins of pending paths are
  not marked.
- the JIT looks the mark up on the jump instruction itself (a fused compare + branch starts at the compare).

Shadow results (`--stats`, line `loop marks`): 0 disagreements and 0 unmarked backward jumps on wasm, qpeg,
forth_vtrace, minilang_ast_jit, codec bench, and lua55_meta fib/loop/dbl/field/inline/alloc/mutual/chain/tak.
Protos without marks are protos without loops, plus producers that do not mark (qasm prelude, micro arenas),
which keep `target <= pc`.

**S2: switch back edges and regions to the table.** Back edges, cycle closing and region membership (pc range
`[header, exit)`) come from the table; delete `taken <= pc`, `rec_ve_reaches`, the CFG rebuild in `loop.qz` and
the BFS in `sreg_discover_region`.

**S3: walker core for host code.** Keep the AST of each proto alive (node arena per proto). A C walker over the
subset `N_INT N_NUM N_NIL N_TRUE N_FALSE N_STR N_VAR N_BIN N_NEG N_NOT N_AND N_OR N_IF N_LOOP N_SEQ N_LET
N_ASSIGN N_RETURN N_CALL(direct) N_GETI N_SETI N_GETF N_SETF`, runtime join policy, micro-op residue, exits
through the resume map. Anything outside the subset is a residual call into the baseline for that node. Compare
with the current JIT on plain-loop and recursion benchmarks.

**S4: green context.** Metatracing through the walker (§4). Measured on `lua55_meta`, `wasm`, `metatrace`; `sreg`
regions retire when it matches them.

**S5: static policy.** Level 1 as the walker's static join policy; `vm/sym` retires when `quartz emit` output
matches.

**S6: Quartz-side walker.** Export the AST to Quartz (`@.parse`, tables shaped by `NODE_KINDS`), so `vtrace_ast`
can walk Quartz itself with a Quartz-source residue.

## 10. Open questions

1. **AST lifetime.** Nodes live in compile-time arenas today. S3 needs them per proto at runtime: memory cost,
   and protos without source (`.qasm`, prelude, micro arenas) keep the wordcode path.
2. **Hooks.** Staged constructs (`gen_while_staged`, `hk_for`) change a node's meaning at compile time. The walker
   must walk what codegen walked, after hook expansion.
3. **Resume inside expressions.** §7 relies on codegen's evaluation order being fixed and recorded; calls with
   multiple results and `N_MASSIGN` need checking.
4. **Rules from codegen.** §5 says a node's rule is its lowering read as a composition. Whether that can be
   generated mechanically from `codegen.qz`, or needs a small per-node table in `lang_spec`, is decided in S3.
