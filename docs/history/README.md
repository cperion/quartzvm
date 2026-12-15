# Historical Design Documents

These documents record earlier designs and completed implementation plans that shaped QuartzVM. They are preserved for provenance; for the current architecture, start at [docs/README.md](../README.md) and [QIR_PE.md](../architecture/QIR_PE.md).

| Document | What it was | Superseded by |
| --- | --- | --- |
| **[QIR_PE_REMEDIATION.md](QIR_PE_REMEDIATION.md)** | The 9-phase implementation and acceptance plan that replaced the legacy PE/loop stack with unified QIR PE and `L(W)` guarded cycle composition (all phases completed). | [QIR_PE.md](../architecture/QIR_PE.md) |
| **[SBBV.md](SBBV.md)** | Static Basic Block Versioning (2-phase `ANALYZE`/`EMIT` + `region.qz` lattice join). Replaced by **Eager LBBV** — a single worklist draining LBBV's own `compile()` + `jit_cap` (`vm/jit/sbbv.qz`). | [QIR_PE.md](../architecture/QIR_PE.md), [vm/jit/sbbv.qz](../../vm/jit/sbbv.qz) |
| **[BACKWARD_RESIDUAL_LBBV.md](BACKWARD_RESIDUAL_LBBV.md)** | Backward-Residual Loop Compilation (`LVal`/`LHeap` micro-op DAG optimizer in `vm/jit/loop.qz`), replaced by feeding closed version cycles back through unified QIR PE (`wc_pe.qz`). | [QIR_PE.md](../architecture/QIR_PE.md), [VM_GUIDE.md](../guides/VM_GUIDE.md) |
| **[METATRACE.md](METATRACE.md)** | Early metatracing architecture notes (`@.freeze` / `@.interpret` / `@.stable` over the older loop compiler). | [VM_GUIDE.md](../guides/VM_GUIDE.md), [QIR_PE.md](../architecture/QIR_PE.md) |
| **[PE.md](PE.md)** | Transition-1 symbolic stack-VM partial evaluator walkthrough (predating QIR). | [QIR_PE.md](../architecture/QIR_PE.md), [QIR.md](../architecture/QIR.md) |
| **[PE_STATE.md](PE_STATE.md)** | Working state notes for the pre-QIR symbolic stack VM partial evaluator. | [QIR_PE.md](../architecture/QIR_PE.md) |
| **[SYMBOLIC_REG_VM.md](SYMBOLIC_REG_VM.md)** | Exploration of a symbolic register VM representation prior to settling on QIR + Wordcode. | [QIR.md](../architecture/QIR.md), [QIR_PE.md](../architecture/QIR_PE.md) |
| **[RESIDUAL_FUNCTIONS.md](RESIDUAL_FUNCTIONS.md)** | Early design notes on residualizing specialized functions from PE. | [QIR_PE.md](../architecture/QIR_PE.md) |
| **[AST_WALK.md](AST_WALK.md)** | Early AST-walking interpreter / JIT exploration. | [VTRACE_GUIDE.md](../guides/VTRACE_GUIDE.md) (`lib/vtrace_ast.qz`) |
