# QuartzVM & Quartz Documentation

QuartzVM is built around **one partial evaluator over QIR** (`vm/qir/pe.qz`), **one intermediate placement representation** (Stack Wordcode, lowered by `vm/qir/lower.qz`), **one versioning engine** (LBBV — lazy for JIT, eager for `.qbin` AOT), and **one copy-and-patch micro-op backend** generated from a single semantic source (`vm/gen/semantics.qz`).

```text
          ┌──────────── QIR ◄───────────────────────┐
          ▼                                         │
     Guarded PE (`vm/qir/pe.qz`)                    │
          ▼                                         │
     Registerization (`vm/qir/lower.qz`)            │
          ▼                                         │
       Wordcode (`.qasm` / `.qbin` boundary)        │
          ▼                                         │
   LBBV (`vm/jit/`) — lazy (JIT) or eager (AOT)     │
          ▼                                         │
   Copy-and-Patch Micro-ops (Tier 0 / Tier 1)       │
          ▼                                         │
   Version Cycle Closure ──► `H_0` Version-Tree Rebake (`wc_pe.qz`) ──┘
```

---

## Architecture

- **[QIR_PE.md](architecture/QIR_PE.md)** — The complete architecture: unified `QIR -> QIR` partial evaluation, guarded plain-table loop-field promotion, Wordcode as a temporary registerization/placement boundary, `L(W)` Wordcode interpreter specialization, clean `H_0` Version-Tree Rebake, and N-tier curried tailcall / closure-cycle fusion (`nupv <= 16`).
- **[QIR.md](architecture/QIR.md)** — QIR instruction set, SSA/slot representation, symbolic heap (`Constant | Dynamic | Ref`), analysis, and lowering to Wordcode.
- **[TREE_REGALLOC.md](architecture/TREE_REGALLOC.md)** — Recursive 2-pass $O(N)$ tree register allocation generalizing Sethi-Ullman from the 3-slot eval stack to the full structured QIR tree (`Q_LOOP`, `Q_IF`, `Q_BLOCK`, Version Trees).
- **[SPEC.md](architecture/SPEC.md)** — Normative QuartzVM & Quartz architecture specification (value representation, ABI, Wordcode opcodes, micro-op templates, and execution tiers).
- **[GC.md](architecture/GC.md)** — Per-actor Immix mark-region collector and static `S0`/`S1` lexical scope-stack escape analysis & destination specialization.

## Language

- **[SYNTAX.md](language/SYNTAX.md)** — Complete Quartz language reference (grammar, currying, metatables & `@` staging hooks, types, `grow`, actors, FFI, and PE fast-path patterns).
- **[DESIGN.md](language/DESIGN.md)** — Idiomatic Quartz style guide (vocabularies, `..` spread, activities, `defer`/outcomes, DSLs, PE/LBBV-friendly design, and anti-patterns).

## Guides & Subsystems

- **[VM_GUIDE.md](guides/VM_GUIDE.md)** — Automatic metatracing in plain Quartz: frozen bytecode loops vs. curried tailcall monad VMs (`@.freeze` + `@.stable`, QIR PE closure-cycle fusion & grow promotion; companions: [`examples/monad_vm.qz`](../examples/monad_vm.qz), [`examples/lua55_monad.qz`](../examples/lua55_monad.qz), [`examples/csv2json.qz`](../examples/csv2json.qz), [`examples/metatrace.qz`](../examples/metatrace.qz), [`examples/wasm.qz`](../examples/wasm.qz)).
- **[VTRACE_GUIDE.md](guides/VTRACE_GUIDE.md)** — Pure-Quartz Version-Cycle Tracing (`lib/vtrace.qz` + `lib/vtrace_ast.qz` → `@.loadstring`) for virtual-stack VMs, recursive parsers, and custom abstract semantics.
- **[CODEC.md](guides/CODEC.md)** — Schema-driven binary codec (`lib/codec.qz`) built on `@.freeze`.
- **[TUI.md](guides/TUI.md)** — Terminal UI library & inspector notes.
- **[immdb/IMMDB.md](../immdb/IMMDB.md)** — Persistent Immix-on-mmap B+Tree KV database (`lib/immdb.qz`).
- **[vm/prelude/BOUNDARY.md](../vm/prelude/BOUNDARY.md)** — C / Quartz runtime boundary (L0 `@core` leaves vs. L1 PE-staged resident prelude).

## Historical Design Notes

- **[history/README.md](history/README.md)** — Superseded and completed design documents kept for architectural provenance (early symbolic stack VM PE, 2-phase SBBV, Backward-Residual LBBV, and the completed QIR PE remediation plan).
