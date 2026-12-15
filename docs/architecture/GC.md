# Scope allocation: proven GC-free objects on Goose stacks

Status: implemented ([`vm/lang/scope_alloc.qz`](../../vm/lang/scope_alloc.qz), [`vm/rt/gc.qz`](../../vm/rt/gc.qz), [`vm/bc/verify.qz`](../../vm/bc/verify.qz); companion to [SPEC.md §10](SPEC.md#10-memory-management-per-actor-immix-gc--scope-stacks-s0s1)). The GC stays as it is (non-moving Immix). This adds one thing: an object the compiler **proves** never outlives a scope goes on a scope stack, and is freed when that scope ends. That scope can be the caller's: following Goose, a function builds the value it returns directly in its caller's scope (the *destination*, passed down through calls). The GC never sees these objects (except when scanning live stack roots for references into the GC heap). Everything else is allocated by the GC as usual.

There are no write barriers, no promotion, no runtime escape checks and no runtime destination: safety comes
only from the proof, and destinations are static. As in Goose, which "specializes functions for each root", a
function that builds at its destination is specialized per destination.

## 1. Two stacks

Each thread has two scope stacks, `S0` and `S1`, plus the GC heap. Each stack is a bump pointer over 32 KiB slabs.

A function version has a **destination** `D`, one of `S0`, `S1` or the heap, fixed when it is compiled (§2.4). It
also has a **temporary stack** `T`: the other stack when `D` is a stack, and `S0` when `D` is the heap. The function keeps its own objects on `T`, and
builds the values it returns on `D`. Its scopes (the body, each loop iteration) mark `T` on entry and restore it on
exit. It never restores `D`. So a callee's scope exit never frees the result it is building for its caller.

Lifetimes stay strictly nested on each stack: whatever a call pushes on a stack above another value is popped
before the call returns. That holds for its own scopes on `T`, and for any callee's scopes. The values a call
builds on `D` sit in its caller's scope, which is the caller's `T`, and are freed when that scope exits.

## 2. The proof

The proof (`sa_pass` in [`vm/lang/scope_alloc.qz`](../../vm/lang/scope_alloc.qz)) runs immediately after AST lowering (`lower_fn`) and **before** bytecode emission and Transition-1 symbolic PE (`sym_run`). It is disabled when lexical staging hooks (`L.hk_any != 0`) are active.

It uses a **2-slot union-find lifetime lattice** (`SaGrp`: `self` + lazy `content`) over a 4-point lattice (`ST_NONE < ST_LOCAL(sc) < ST_RET < ST_HEAP`), **Tarjan SCC fixed-point summaries** (`SaSum`) for recursion, a **2-stack nesting check** (`sa_resolve_scopes`), and **closed `type` devirtualization** (`sa_scan_types`).

**Sites.** A site is an allocation (`N_OBJ`, `N_ARR`, a closure with upvalues `N_FN` → `NEWCLO_S0`/`NEWCLO_S1`, a scope-allocated builtin call such as `grow.*`, `string:new`, `str`, `sub`, `tail`, `lower`, `upper` → `@._s{0,1}_*`, or `..` string concatenation → `@._s{0,1}_concat`) or a **destination call** (`sa_dest_callee`) to a known non-vararg callee (including recursive SCC callees and closed-`type` methods) that builds values at its destination (§2.2). A site's syntactic scope is the innermost loop body containing it, or else the function body.

### 2.1 Lifetime groups & containment (`SaGrp`)

Every allocation site, local `Var`, parameter, upvalue, and return slot belongs to a union-find group `SaGrp` with:
- `state` (`ST_NONE`, `ST_LOCAL(sc)`, `ST_RET`, `ST_HEAP`);
- `content` (lazy group of values stored *inside* fields/elements of objects in this group);
- `flags` (`GF_META`: may have metatable hooks, `GF_EXT`: reachable from a caller-owned param/upvalue, `GF_SITE`: contains a callee-created allocation site).

**Core rules:**
- **Containment (`grp_store_into`):** Storing `v` into `dst` (`[f = v]`, `[v]`, `dst.f = v`, `dst[i] = v`, `dst:push v`, or capturing `v` in closure `dst`) unifies `content(dst)` with `v` and enforces `state(content(dst)) >= state(dst)` monotonically (so if `dst` becomes `ST_RET` or `ST_HEAP`, all stored children promote with it). Spreads (`[..src, ...]`) store `content(src)` into `dst`.
- **Reads (`N_GETF`, `N_GETI`, `for x in iter`, `g:pop`):** Yield `content(dst)` rather than `dst`, so leaking a scalar/GC field (`G = v.x`) or one container element (`for x in arr do G = x end`) only promotes `content(dst)` without escaping `dst` itself.
- **External mutation guard (`GF_EXT`):** Parameters and upvalues carry `GF_EXT` (propagated along `content` edges). If a callee-created allocation (`GF_SITE`) ever lands in `content(g)` of a `GF_EXT` root, it promotes to `ST_HEAP` — preventing a callee, closure, or `@.scope`/`defer` body from storing a shorter-lived object into a caller-owned container. `NlRec` (`@.scope` / `@.trap_return` in [`vm/rt/control.qz`](../../vm/rt/control.qz)) bumps `g_sdepth[0..1]` on entry and restores on exit/unwind so pre-scope `S0`/`S1` `grow`/table owners never extend backing buffers above an unwind mark.
- **2-stack nesting check (`sa_resolve_scopes`):** Merging `ST_LOCAL(sc1)` and `ST_LOCAL(sc2)` lifts to `ST_LOCAL(lca(sc1, sc2))` (allowing e.g. a loop to populate an outer local container on `T`). Before classification, any `ST_LOCAL(target_sc)` site executing inside a deeper scope `site_sc` is checked along `sa_scpar`: if any intermediate loop emits `SCOPE_ENTER`/`SCOPE_EXIT` on `T` (`sa_need[x] != 0`), that group demotes to `ST_HEAP`. `ST_RET` sites never conflict because a function never pops `D`.
- **Loop-overwrite anti-leak guard:** Reassigning an outer `var` or loop accumulator (`N_ASSIGN` / `N_LOOP` back-edge) from inside a loop promotes loop-local RHS values to `ST_HEAP`, preventing dead previous iterations from accumulating on an outer bump stack.
- **Harmless uses** (keep group unchanged): reading fields/elements on metatable-free groups, `==`/`!=` against a scalar literal or between two `GF_META == 0, GF_EXT == 0` locals, primitive or hook-free closed-`type` checks (`is`/`check`), non-escaping builtins/methods (`print`, `@.scope`, `@.fields`, `@.arity`, `@.same`, saturated `string` methods, `grow` `push`/`pop`/`clear`), and calls to known functions whose `SaSum` does not escape the argument.
- **Escaping uses (`ST_HEAP`):** storing into a global, boxed var, or `GF_EXT` container; passing to an unknown/dynamic callee or escaping param; passing a `ST_LOCAL` argument to a tail call (`np.tail != 0` or `np.sa_tc != 0`); setting `@meta` directly; table keys (`N_GETI`/`N_SETI`); non-local `return` (`@.return_to`); returning an upvalue or its content from a closure (protects higher-order calls and `@.scope`).

### 2.2 Destination sites & recursion (Tarjan SCC fixed-point)

Any site whose group converges to `ST_RET` (including owned children stored inside a returned struct/array/tree, and general tail calls targeting `D`) is a **destination site** (`sa_k = 2`), allocated on `D`.

Functions are analyzed bottom-up over **Tarjan SCCs** of the call graph (`sa_tarjan` / `sa_analyze_scc`):
- Non-recursive functions run once (`sa_analyze_one`).
- Recursive SCCs initialize optimistically (`SaSum` escapes = `0`, `builds = 1`) and iterate monotonically to a fixed point.
- Each function's `SaSum` records bitmasks for up to 8 params (`pesc`, `pcesc`, `pmeta`, `pret`, `pret_c`, `pcret`, `pcret_c`, `pinto[8]`, `palias[8]`, `pcinto[8]`), return flags (`ret_esc`, `ret_cesc`, `ret_meta`, `builds`), and upvalue escape masks (`uesc`, `ucesc`).
- In `sa_version`, `op.sa_ver[d] = l` is registered *before* rewriting `l`, so recursive `S0`/`S1` builders call their own specialized clone (and recursive local-temp builders ping-pong cleanly between `S0` and `S1` in ≤ 2 clones).

### 2.3 Sealed `type` devirtualization (`OF_SEALED`, `sa_scan_types`)

`type Foo = def ... end` creates a runtime-sealed nominal type (`OF_SEALED` in `ObjHeader.flags`; `meta` remains open and mutable):
- **Immutable type table & unshadowable methods:** Mutating an `OF_SEALED` table raises `"cannot mutate sealed type"` ([`vm/rt/value.qz`](../../vm/rt/value.qz), compile-time shape-guarded in [`vm/jit/ops.qz`](../../vm/jit/ops.qz)). Adding a field on an instance (or attaching a sealed `type` to a table) whose name matches a method (`OBJ_CLOSURE`) of the sealed `type` raises `"cannot shadow method … of sealed type"`.
- Because sealed `type`s cannot be mutated or shadowed, `meta.of` and type exports never disqualify devirtualization (only `meta.clear` / `meta nil` closes types in a unit, and subtype method overrides are marked `overridden`).
- For closed hook-free types (`has_hooks == 0`), `Foo [...]` (and `cls [...]` inside `Foo.new` when `Foo` has no subclasses) does not escape the literal table, `is`/`check` and `meta.of` do not escape, and `Foo:m(...)` / `v:m(...)` on statically known non-nil `Foo` receivers devirtualize to direct static/destination calls.

### 2.4 Destination by specialization

A function with `sa_builds != 0` has up to three versions: **heap** (the original), **`S0`**, and **`S1`**. A version's `D` and `T` are constants of its code:
- **Making the versions (`sa_version`):** Cloned from `op.src` via `inst_node`/`inst_var`, lowered via `lower_fn`, memoized in `op.sa_ver[0..2]` before rewriting, and classified against finalized `SaSum`s.
- **Choosing a version (`sa_rewrite`):** A local destination call takes the version for caller's `T`; a `ST_RET` destination call takes the version for caller's `D`; any other call takes the heap version. Unknown/dynamic callers always reach the heap version.
- **Bounded versions:** At most 3 versions per destination-building function, even for recursive SCCs.

## 3. Runtime

- **Stacks.** `S0` and `S1` per thread, over a per-thread slab pool (`32,768`-byte `SSlab`s). Slabs are never given to the GC heap, and never freed while the thread lives.
- **No runtime destination.** `D` and `T` are constants of each version (§2.4). There is no `g_dest`, no
  destination op, and no frame slot for it.
- **`SCOPE_ENTER` / `SCOPE_EXIT`.** Entering a scope saves `T`'s pointer in a frame slot; exiting restores it, one
  store. A scope gets them only if one of its local sites, or a callee building at a destination it passes, can
  allocate on `T`.
- **Allocation & backing buffers.** `NEWOBJ_S`/`NEWGROW_S`/`NEWCLO_S0`/`NEWCLO_S1` (plus JIT-inlined sized grow allocations `ALLOC_GVAL_S{0,1}` / `ALLOC_GRAW_S{0,1}` and slow path `vm_salloc_grow_slow`) bump-allocate on `S0` or `S1` (`vm_salloc` on slab overflow). They are used for local allocations (on `T`) and for destination allocations in the `S0`/`S1` versions (on `D`). In the heap version, destination allocations are ordinary `NEWOBJ`/`NEWGROW`/`NEWCLO` (`ALLOC_GVAL_H` / `ALLOC_GRAW_H`). Grow and table-overflow backing buffers are also allocated and extended in place on `S0`/`S1` via `gc_alloc_for`, `grow_new_on`, and `gc_sextend` (guarded by `ObjHeader.sdepth == g_sdepth[k]`); stack objects may point to GC objects.
- **GC roots.** At each collection the GC walks the live part of `S0` and `S1` (`sstack_trace`: objects are contiguous, sizes come from `obj_size`) and traces their fields as roots.
- **The GC ignores stack objects.** `visit_obj` skips objects in blocks the heap doesn't own (`block_of(o).owner != h`), so a stale register pointing at a popped object is harmless: its slab is still mapped, and never a heap block.
- **Every exit restores.** Loop iteration end, function `return`, self-tail-loop `JMP 0`, tail calls, and fallthrough all execute `SCOPE_EXIT`. `NlRec` saves and restores both scope cursors (`g_sstk[2]`, `g_sdepth[2]`). The verifier checks that enter and exit balance on every path (`sdep == 0` at every `RET*` and `TAILCALL*`).
- **Threads.** Each thread has its own stacks. Stack objects never cross threads, because passing to a builtin,
  such as `:send`, escapes (and `WireVal` deep-copies values across actor mailboxes).

**Cost.** A function with no sites compiles exactly as today. The added work is one store to enter a scope and
one to leave it, in scopes that need them. Destinations cost nothing at run time; their price is code size, up
to two extra versions of each function that builds at its destination.

## 4. Why a scope exit never frees a reachable object

At the exit of a scope of a call, the objects it frees are those allocated on the call's `T` above the scope's
mark. They come from its local sites, and from callees building at the destination it passed them. Each is
unreachable:

- **No longer-lived object points to it.** Containment (`grp_store_into`) ensures any object stored into a container lives at least as long as the container, and `GF_EXT` prevents storing callee-created sites into caller-owned params/upvalues.
- **No global, upvalue or escaping closure holds it.** All of those promote to `ST_HEAP` (and closures returning captured locals escape them).
- **No outer scope or popped loop holds it.** Reassigning outer vars escapes, and `sa_resolve_scopes` demotes any cross-scope `T` site if an intermediate loop pops `T`.
- **No caller holds it.** What reaches the caller is built on `D`, not `T` (§1).
- **No callee keeps it.** Callees are known, and their parameter does not escape (§2.1–§2.2).
- **Registers holding it are dead.** If one is still a GC root, `visit_obj` ignores it (§3).

**What a call builds on `D`** lives in the caller's scope. The caller called the version for its `T` only after
proving that result local (§2.1), or the version for its own `D` only because the result is its own destination
site (§2.2). So the same argument applies there, one level up. Any other caller reaches the heap version, which
builds on the GC. Nothing a call leaves
on `D` is freed by the call itself, because it only restores `T` (§1).

**The GC** never frees a stack object, because it never marks or sweeps scope slabs. It never misses a GC object
referenced from a stack, because it scans both stacks as roots.

## 5. Audit and tests

- **`--gc-audit`:** `vm_sexit_audit` overwrites popped scope-stack slices with `0xDD` (`221`). Any use of a freed object hits an invalid type tag or poisoned pointer at runtime (`visit_obj` skips non-heap blocks without an explicit `0xDD` abort check).
- **The full suite across all modes (`make test` / `make test-gc`):** [`tests/run.sh`](../../tests/run.sh) runs `--gc-audit` across Tier 0 (`--jit`), Tier 1 (`--interp`), and `--tier=stack` by default (plus `--gc-stress` with `make test-gc`), ensuring scope allocation never changes program behavior.
- **Dedicated scope-stack & escape tests:** [`tests/t78_scope_stacks.qasm`](../../tests/t78_scope_stacks.qasm), [`tests/t79_lang_scope_alloc.qz`](../../tests/t79_lang_scope_alloc.qz), [`tests/t109_scope_types_activities.qz`](../../tests/t109_scope_types_activities.qz), [`tests/t124_boundary_vk_obj.qz`](../../tests/t124_boundary_vk_obj.qz), [`tests/t130_scope_escape_proof.qz`](../../tests/t130_scope_escape_proof.qz), [`tests/t131_sealed_type_nlrec.qz`](../../tests/t131_sealed_type_nlrec.qz), and [`tests/t132_err_sealed_mutate.qz`](../../tests/t132_err_sealed_mutate.qz)–[`t134_err_sealed_ctor_shadow.qz`](../../tests/t134_err_sealed_ctor_shadow.qz) cover loop and function temporaries, owned nested objects & containers, 2-stack nesting conflicts, recursive SCC builders & ping-pong, `NlRec` `g_sdepth` unwind safety, sealed-`type` immutability/unshadowability, multi-level containment, multi-returns, and spreads.
- **Measurements:** `--stats` reports JIT and GC statistics alongside `bench/`.

## 6. Implementation

1. **Runtime ([`vm/rt/gc.qz`](../../vm/rt/gc.qz), [`vm/rt/grow.qz`](../../vm/rt/grow.qz), [`vm/rt/control.qz`](../../vm/rt/control.qz)):** `g_sstk[2]`, `g_sdepth[2]`, `vm_salloc`, `gc_alloc_for`, `gc_sextend`, `sstack_trace`, `NlRec` save/restore, and `vm_sexit_audit` (`0xDD` poisoning).
2. **Verifier ([`vm/bc/verify.qz`](../../vm/bc/verify.qz)):** Balanced `sdep` across CFG merges and `sdep == 0` at every `RET*` / `TAILCALL*`.
3. **Frontend & Codegen ([`vm/lang/scope_alloc.qz`](../../vm/lang/scope_alloc.qz), [`vm/lang/qir_gen.qz`](../../vm/lang/qir_gen.qz), [`vm/qir/lower.qz`](../../vm/qir/lower.qz)):** `sa_pass` escape summaries, `sa_version` destination specialization, and emission of `SCOPE_ENTER`/`SCOPE_EXIT`/`NEWOBJ_S`/`NEWGROW_S`/`NEWCLO_S0`/`NEWCLO_S1` and `@._s{0,1}_*` builtins (`s0_g*`/`s1_g*`/`h_g*` sized-grow intrinsics in `vm/spec/op_spec.qz`).
4. **QIR PE & Tier-0/Tier-1 Lowering ([`vm/qir/`](../../vm/qir/unit.qz), [`vm/jit/`](../../vm/jit/unit.qz)):** Symbolic lifetime tracking (`QSC_S0`/`QSC_S1` promotion/demotion in `vm/qir/pe.qz`) and native `ALLOC_*_S{0,1}` / `ALLOC_G{VAL,RAW}_S{0,1}` / `ALLOC_G{VAL,RAW}_H` / `SCOPE_ENTER_{0,1}` / `SCOPE_EXIT_{0,1}` / `SCOPE_EXIT_AUD_{0,1}` micro-op lowering.

## 7. Possible future extensions

- **Polymorphic / open-type stack allocation in QIR PE + LBBV** (combining guarded inline-cache devirtualization with scoped allocation for open OOP hierarchies such as `JsonValue` / `Constraint`).
