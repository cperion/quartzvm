# Scope allocation: proven GC-free objects on Goose stacks

Status: implemented ([`vm/lang/scope_alloc.qz`](vm/lang/scope_alloc.qz), [`vm/rt/gc.qz`](vm/rt/gc.qz), [`vm/bc/verify.qz`](vm/bc/verify.qz); companion to [SPEC.md §10](SPEC.md#10-memory-management-per-actor-immix-gc--scope-stacks-s0s1)). The GC stays as it is (non-moving Immix). This adds one thing: an object the compiler **proves** never outlives a scope goes on a scope stack, and is freed when that scope ends. That scope can be the caller's: following Goose, a function builds the value it returns directly in its caller's scope (the *destination*, passed down through calls). The GC never sees these objects (except when scanning live stack roots for references into the GC heap). Everything else is allocated by the GC as usual.

There are no write barriers, no promotion, no runtime escape checks and no runtime destination: safety comes
only from the proof, and destinations are static. As in Goose, which "specializes functions for each root", a
function that builds at its destination is specialized per destination.

## 1. Two stacks

Each thread has two scope stacks, `S0` and `S1`, plus the GC heap. Each stack is a bump pointer over 32 KiB slabs.

A function version has a **destination** `D`, one of `S0`, `S1` or the heap, fixed when it is compiled (§2.6). It
also has a **temporary stack** `T`: the other stack when `D` is a stack, and `S0` when `D` is the heap. The function keeps its own objects on `T`, and
builds the values it returns on `D`. Its scopes (the body, each loop iteration) mark `T` on entry and restore it on
exit. It never restores `D`. So a callee's scope exit never frees the result it is building for its caller.

Lifetimes stay strictly nested on each stack: whatever a call pushes on a stack above another value is popped
before the call returns. That holds for its own scopes on `T`, and for any callee's scopes. The values a call
builds on `D` sit in its caller's scope, which is the caller's `T`, and are freed when that scope exits.

## 2. The proof

The proof (`sa_pass` in [`vm/lang/scope_alloc.qz`](vm/lang/scope_alloc.qz)) runs immediately after AST lowering (`lower_fn`) and **before** bytecode emission and Transition-1 symbolic PE (`sym_run`). It is disabled when lexical staging hooks (`L.hk_any != 0`) are active.

**Sites.** A site is an allocation (a table literal `N_OBJ`, a grow literal `N_ARR`, a closure with upvalues `N_FN` → `NEWCLO_S0`/`NEWCLO_S1`, a scope-allocated builtin call such as `grow.*`, `string:new`, `str`, `sub`, `tail`, `lower`, `upper` → `@._s{0,1}_*`, or `..` string concatenation → `@._s{0,1}_concat`) or a **destination call**: a call to a known non-vararg, non-tail callee (`sa_dest_callee`) that builds values at its destination (§2.3). A site's **scope** is the innermost loop body containing it, or else the function body.

### 2.1 Local sites

A site is **local** when every use of its value, along every flow, is *harmless*. A value flows from the site into
the expressions and variables that receive it: `let`, `=`, the `if` arms, the last value of a block. Every use of
every expression or variable it flows into must be harmless:

| Harmless use of local value `v` | Why it is safe |
|---|---|
| reading it: `v.f`, `v[i]`, `v.len`, iteration over it | gives a value out, keeps nothing |
| comparing it with a scalar literal: `v == nil`, `v != 0` | identity only: no hook can run (`v` has no metatable, and a scalar has none either) |
| writing *into* it a value that is not local: `v.f = e`, `v[i] = e`, `v:push e` | `v` keeps `e` alive, not the reverse |
| binding it to a variable declared in the site's scope or a scope inside it | that variable dies with the scope |
| passing it to a known function whose parameter does not escape (§2.4), in a call that is not a tail call | the callee keeps nothing |
| primitive type checks (`v is T`, `v: T` where `T` is in `sa_prim_type`) | built-in tag checks never retain `v` |
| non-escaping builtins/methods: `print v`, `@.scope`, `@.fields`, `@.arity`, `@.same`, saturated `string` calls (`put`, `byte`, `clear`, and `slice`/`find_from`/`replace`/`starts_with`/`ends_with`/`find` at exact arity `np.n`), grow methods (`push`, `pop`, `clear`) | read/mutate `v` without storing `v` outward (partial application conservatively escapes receiver/arguments into the stage closure) |

**Any other use escapes**, except returning (§2.2). That includes:
- storing `v` anywhere: into another object (local or not), a global, an upvalue;
- binding `v` to a variable declared in an enclosing scope;
- capturing `v` in an escaping closure (non-escaping local closures such as activity blocks are scope-allocated via `NEWCLO_S0`/`NEWCLO_S1`);
- passing `v` to an unknown or dynamic callee, an escaping builtin, or a parameter that escapes;
- setting `v`'s metatable, or using `v` as an operand that could call a hook;
- comparing `v` with anything but a scalar literal: comparing two objects can run the *other* operand's `@eq` hook,
  which receives `v`;
- a non-primitive type check (`v is T`, a typed `let` or parameter on a user `meta`/`type`/`@check` or structural record): a user type's `@check` hook receives `v`;
- passing `v` to a **tail call**: the frame and its scopes are gone before the callee runs;
- using `v` as a table key.

A local allocation is placed on the function's `T`. A local destination call calls the callee's version whose
destination is this function's `T` (§2.6). Either way the value is freed when its scope exits.

### 2.2 Destination sites (returning)

A site whose value is **returned** (a tail value, `return v`, a value of a multi-return), and whose other uses
are all harmless, is a **destination site**. Its "scope" for the harmless rules is the whole function body. It is
placed on the function's destination `D`:
- **a destination allocation** is allocated at `D`;
- **a destination call** calls the callee's version whose destination is this function's `D`.

In the heap version, a destination allocation is an ordinary GC object.

### 2.3 Which functions build at their destination

A function **builds at its destination** if it has at least one destination site. Only calls to such functions are
destination calls. A call to any other function, or to an unknown one, is not a site: its result is whatever the
callee returned, a GC object or a value that already exists, never something on the caller's stacks.

Returning something that is not a destination site (a parameter, a field read, a GC object) is always safe: the
caller only uses it in harmless ways, which never extend a lifetime.

### 2.4 Parameters that do not escape

For each parameter `p` of a function `f`: `p` **does not escape** if every use of `p` inside `f` is harmless under
§2.1 (with `f`'s body as `p`'s scope), and `p` is not returned. Summaries are computed bottom-up over the call
graph. A parameter of a function in a recursive cycle escapes, and so does any parameter of a function without a
summary. Destination sites are computed the same way, and a recursive cycle has none.

### 2.5 The two restrictions that keep it simple

- **Locals are never stored into objects**, not even into other locals. So a read from any object never yields a
  local value, and the analysis tracks no aliasing through fields. Nested literals (`[p = [x = 1]]`) make the inner
  one escape. Because a local is never stored, it is also never given a metatable, so no hook ever sees it.
- **No hoisting**, except through returns. A value never moves to an enclosing scope of the same function: if it
  flows there, it escapes to the GC. A loop that keeps one object per iteration in an outer variable allocates
  those objects on the GC, never piling them up on an outer scope. The only way a value outlives its scope is
  being returned, into the caller's scope, which the caller has proven local itself.

### 2.6 Destination by specialization

A function that builds at its destination has up to three versions, one per destination: the **heap** version
(the original), and the **`S0`** and **`S1`** versions. A version's destination and temporary stack are
constants of its code.

- **Making the versions (`sa_version` in `vm/lang/scope_alloc.qz`).** A version is cloned from the pre-lowered AST snapshot (`op.src`) via `inst_node`/`inst_var` (`ICtx` maps on `S1`), run through `lower_fn`, and memoized in `op.sa_ver[0..2]` (`0` heap, `1` `S0`, `2` `S1`). `sa_pass` processes newly appended versions iteratively, so cloned versions specialize their own callees and can also rewrite local upvalued builder closures (`sa_rewrite`).
- **Choosing a version.** A call site picks a version from the static facts it has: a local destination call takes
  the version for the caller's `T`, a destination call that is a destination site takes the version for the
  caller's `D`, and any other call takes the heap version.
- **Unknown callers** (dynamic calls, hooks, other threads, the runtime) always reach the heap version, through
  the function's ordinary closure. So the heap version is the only one that escapes, and it is correct for any
  caller.
- **The number of versions is bounded.** There are at most three per function, and only for functions that have
  a destination site. A function in a recursive cycle has none (§2.4), so specialization always terminates.

## 3. Runtime

- **Stacks.** `S0` and `S1` per thread, over a per-thread slab pool (`32,768`-byte `SSlab`s). Slabs are never given to the GC heap, and never freed while the thread lives.
- **No runtime destination.** `D` and `T` are constants of each version (§2.6). There is no `g_dest`, no
  destination op, and no frame slot for it.
- **`SCOPE_ENTER` / `SCOPE_EXIT`.** Entering a scope saves `T`'s pointer in a frame slot; exiting restores it, one
  store. A scope gets them only if one of its local sites, or a callee building at a destination it passes, can
  allocate on `T`.
- **Allocation & backing buffers.** `NEWOBJ_S`/`NEWGROW_S`/`NEWCLO_S0`/`NEWCLO_S1` bump-allocate on `S0` or `S1` (`vm_salloc` on slab overflow). They are used for local allocations (on `T`) and for destination allocations in the `S0`/`S1` versions (on `D`). In the heap version, destination allocations are ordinary `NEWOBJ`/`NEWGROW`/`NEWCLO`. Grow and table-overflow backing buffers are also allocated and extended in place on `S0`/`S1` via `gc_alloc_for`, `grow_new_on`, and `gc_sextend` (guarded by `ObjHeader.sdepth == g_sdepth[k]`); stack objects may point to GC objects.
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

- **No object points to it.** Locals and destination values are never stored (§2.5).
- **No global, upvalue or closure holds it.** All of those escape (§2.1).
- **No variable outside the scope holds it.** Binding to an enclosing scope's variable escapes; the scope's own
  variables are dead.
- **No caller holds it.** What reaches the caller is built on `D`, not `T` (§1).
- **No callee keeps it.** Callees are known, and their parameter does not escape (§2.4).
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
- **The full suite across all modes (`make test` / `make test-gc`):** [`tests/run.sh`](tests/run.sh) runs `--gc-audit` across Tier 0 (`--jit`), Tier 1 (`--interp`), and `--tier=stack` by default (plus `--gc-stress` with `make test-gc`), ensuring scope allocation never changes program behavior.
- **Dedicated scope-stack & escape tests:** [`tests/t78_scope_stacks.qasm`](tests/t78_scope_stacks.qasm), [`tests/t79_lang_scope_alloc.qz`](tests/t79_lang_scope_alloc.qz), [`tests/t109_scope_types_activities.qz`](tests/t109_scope_types_activities.qz), and [`tests/t124_boundary_vk_obj.qz`](tests/t124_boundary_vk_obj.qz) cover loop and function temporaries, destination-built constructors and strings, pass-through returns, escape rules, non-escaping parameters, scope-allocated closures (`NEWCLO_S0`/`NEWCLO_S1`), `sa_pass` curried string capture safety, and `@.scope` / `@.return_to` unwinding.
- **Measurements:** `--stats` reports JIT and GC statistics alongside `bench/`.

## 6. Implementation

1. **Runtime ([`vm/rt/gc.qz`](vm/rt/gc.qz), [`vm/rt/grow.qz`](vm/rt/grow.qz), [`vm/rt/control.qz`](vm/rt/control.qz)):** `g_sstk[2]`, `g_sdepth[2]`, `vm_salloc`, `gc_alloc_for`, `gc_sextend`, `sstack_trace`, `NlRec` save/restore, and `vm_sexit_audit` (`0xDD` poisoning).
2. **Verifier ([`vm/bc/verify.qz`](vm/bc/verify.qz)):** Balanced `sdep` across CFG merges and `sdep == 0` at every `RET*` / `TAILCALL*`.
3. **Frontend & Codegen ([`vm/lang/scope_alloc.qz`](vm/lang/scope_alloc.qz), [`vm/lang/codegen.qz`](vm/lang/codegen.qz)):** `sa_pass` escape summaries, `sa_version` destination specialization, and emission of `SCOPE_ENTER`/`SCOPE_EXIT`/`NEWOBJ_S`/`NEWGROW_S`/`NEWCLO_S0`/`NEWCLO_S1` and `@._s{0,1}_*` builtins.
4. **Transition 1 & Transition 2 ([`vm/sym/`](vm/sym/unit.qz), [`vm/jit/`](vm/jit/unit.qz)):** Symbolic tracking/reclamation of scoped `Rec`s (`scid`/`sop`) and native `ALLOC_*_S{0,1}` / `SCOPE_ENTER_{0,1}` / `SCOPE_EXIT_{0,1}` / `SCOPE_EXIT_AUD_{0,1}` micro-op lowering (plus `VK_OBJ` `stk` demotion across `SCOPE_ENTER`/`SCOPE_EXIT` to prevent out-of-scope slab emission).

## 7. Possible future extensions

- **Locals inside locals** (nested literals such as `[p = [x = 1]]`), with alias tracking through fields.
