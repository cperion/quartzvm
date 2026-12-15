# Designing and Writing Quartz

**An opinionated guide to designing and writing programs in Quartz, beside [SYNTAX.md](SYNTAX.md) (which owns the syntax rules) and [SPEC.md](../architecture/SPEC.md) (which owns the VM and partial evaluator).**

This guide is about discovering a clear, fast program rather than deriving one mechanically from a theory. Quartz's mechanisms shape the design questions (§1); concrete scenarios, diagrams, small prototypes, and code answer them. At the center sit three ideas:

- **Vocabularies first, types on demand.** Tables (`def` / `[...]`), spread (`..base`), and lexical opening (`let ..vocab`, `do … end`) let you group and compose behavior by name; progressive types (`: T`, `@check`) and `union` commit invariants and closed sets where boundaries demand them (§3).
- **Activities own boundaries.** Bounded work belongs in an activity function that owns setup, completion, and cleanup (`defer`), while its body speaks instructions in an opened block (§4–§5).
- **Describe, then specialize.** A description is plain data; an engine consumes it; Transition-1 partial evaluation (`quartz emit` / `--pe`) and staging (`@` hooks, [lib/staged.qz](../../lib/staged.qz)) erase the abstraction boundary before hot code runs (§10–§11).

All `quartz` code blocks below form **one runnable program**, read top to bottom: later sections build on earlier definitions. You can extract and run every block together with `./quartz` (and `./quartz run --pe`) to verify the examples directly. Diagrams use Mermaid.

---

## 0. Forms This Guide Relies On

| Form | Role |
|---|---|
| `fun f a b = e`, `fun f(a, b) = e` | curried stages (`f a b`) vs uncurried tuple (`f(a, b)`) |
| `do(x) e`, `fun x do … end` | short single-line lambda (non-local `return`) vs multi-line anonymous function (local `return`) |
| `do … end`, `f x: … end` | opened vocabulary block: 1-arg function whose table's fields are in scope |
| `endall` | closes a flat spine of trailing blocks |
| `def … end`, `[ … ]` | tables: vocabularies, records, modules, handler tables |
| `[..base, k = v]`, `def ..base … end` | keyed table spread: later spreads override earlier; explicit fields always win |
| `.name` | shorthand for `name = name` inside `[…]` and `def` |
| `let ..vocab`, `let ..vocab in … end` | opens a table's fields into lexical scope (with `nil` fallback to outer names) |
| `<word> <name> <args…> = <expr>` | word declaration (`@named` words receive `"<name>"` automatically) |
| `let T = [a = int, b = dbl]`, `@check` | structural record types and refinement predicates |
| `meta M = def … end`, `M [...]`, `meta.of` | metatables: methods (3-step lookup), `@` hooks, nominal `is M` / `: M` |
| `union U = def A = T; B = void end` | closed tagged sum types, constructed and matched by application |
| `x: T`, `fun f(x: T): R = …` | runtime boundary contracts, checked when values arrive |
| `return`, `defer` | early / non-local exit from blocks and guaranteed LIFO cleanup |
| `grow`, `[1, 2, 3]`, `grow.f64 n` | 0-indexed auto-specializing flat buffers (`u8` / `i32` / `f64` / `val`) |
| `@add`, `@str`, `@get`, `@if`, `@for`, … | operator/lookup metamethods and staging hooks on a `meta` |

Every code block below shares one tiny verification helper:

```quartz
fun ensure(ok: bool, msg: str) =
  if not ok then @error ("DESIGN.md check failed: " .. msg) end
end
```

---

# Part I — Designing

## 1. The Stance

Quartz gives you tables, closures, `grow` buffers, metatables, progressive types, `union`, and partial evaluation—without a class hierarchy or a separate macro language. Those mechanisms reward a specific set of habits:

| Principle | What it asks of you |
|---|---|
| **Values and functions first.** A program is tables, closures, and flat `grow` buffers. | Reach for a plain table and a function before inventing a hierarchy or a custom metatable. |
| **Compose by name; commit on demand.** `def`, `..`, and `let ..` group and layer names cheaply; types and `union` commit shapes and closed sets. | Start with vocabularies; add `: T`, `@check`, or `union` when a boundary, invariant, or closed set demands it (§3). |
| **An activity beats a flag bag.** Bounded work with setup and completion takes an opened block. | Extract the activity (§4–§5) and stack policies with `endall` before adding boolean options. |
| **Grow the vocabulary, not the syntax.** | Express a domain as verbs in an opened block, word declarations (`@named`), and tables (§5.7–§5.9). |
| **Describe, then run—and let PE erase the seam.** | Keep descriptions as inspectable data; run them with one engine, or let `--pe` / `staged` burn away the interpreter (§10–§11). |
| **Check at the edges.** Type annotations are contracts, not ceremony. | Put `: T` where untrusted or cross-module data arrives, not on every intermediate local (§3.3, §8). |
| **Model ordinary outcomes as `union` values.** | Return a `union` when callers must branch on structured outcomes; reserve `@error` for broken invariants and caller mistakes (§3.3). |
| **Own state per activity, never in module globals.** | Construct fresh state in an activity factory or pass it explicitly; keep module globals immutable (§3.1, §5.8). |
| **Write for the representation.** | In hot code, respect `grow` element kinds, `.field` shapes, scope-stack lifetimes, and PE specialization boundaries (§11). |

---

## 2. The Design Process

Start with the job, not the data structures. Revisit earlier decisions the moment a diagram, contract, or prototype contradicts an assumption.

```mermaid
flowchart TD
    F[0. Frame: job, examples, failure modes] --> M[1-4. Model names, activities, states, edges]
    M --> D[Draw the view that exposes the hard path]
    D --> Q{Does the scenario hold?}
    Q -- revise decision --> M
    Q -- test in code --> C[5. Build one thin vertical slice]
    C --> V[6. Verify behavior and residue]
    V -- new evidence --> M
    V -- requirements met --> R[Keep code, contracts, and rationale]
    D -. requirements unclear .-> F
```

| Step | Question | Working view | Ready for code when |
|---|---|---|---|
| **0. Frame** | What is the job and what must not happen? | Concrete inputs, outputs, scale, failure examples | Both success and rejection have concrete cases |
| **1. Names & values** | What do we talk about, and what needs an invariant or closed set? | Vocabularies first; structural types, `@check`, `union` where triggered | Verbs read cleanly; every contract and `union` has a concrete trigger |
| **2. Activities** | What bounded work happens, and who owns setup and completion? | Sequence diagram; opened context vocabulary | Setup, commit/rollback, and `defer` cleanup each have one owner |
| **3. States** | What has modes and illegal transitions? | State diagram or state/event table | Every `(state, event)` pair is explicit |
| **4. Edges & staging** | Where do effects enter, and what is known early vs late? | Component / dataflow view | Pure core is testable without I/O; compile-time vs runtime split is clear |
| **5. Thin slice** | Does it hold together end to end? | One runnable scenario including rejection | Runs cleanly on `./quartz` and passes contracts |
| **6. Verify** | Does it behave and specialize as intended? | Differential tests, refusal tests, `quartz emit` inspection | Requirements met and hot paths stay off slow paths |

### 2.1 Draw to discover

Diagrams are cheap ways to catch bad ownership before writing code. Pick the view that exposes what you are unsure about:

- **Sequence diagram**: who sets up, who calls whom, who owns cleanup (`defer`) or commit/abort?
- **Flowchart / activity view**: where does work branch, loop, or reject? (A flowchart box is not automatically a Quartz activity; sequence boundaries tell you where activities live.)
- **State diagram**: which events are valid in each mode, and what state remains after rejection?
- **Dataflow / staging view**: what is known at build/PE time vs unknown at run time, and where do `@io`, `extern`, or `actor` effects live?

Walk **both** a happy path and a failure/rejection path through the diagram, labeling arrows with actual values and verbs rather than vague labels like "uses".

### 2.2 A worked frame: a bounded edit

**The job.** Insert `n` characters into a document subject to a maximum length `cap`. An accepted edit updates `length`, advances `cursor`, and increments `edits`. A rejected edit leaves all three fields untouched and reports rejection.

A naive first attempt mutates `document` directly and checks `length > cap` afterward—which fails on the rejection path because `document` is already mutated. Undoing every mutation saddles every future editing verb with rollback code. Moving ownership instead discovers an activity (`try_edit`, §5.4): copy the document into a private draft, run the body's instructions against the draft, and commit back only on acceptance.

```mermaid
flowchart TD
    A[Request bounded edit] --> B[Copy document into private draft]
    B --> C[Run body instructions on draft]
    C --> D{Body outcome}
    D -- Abort --> E[Discard draft; document unchanged]
    D -- Commit --> F[Copy draft fields back to document]
```

---

## 3. Step 1: Names, Values, and Outcomes

### 3.1 Name structurally with vocabularies

Start with plain tables (`def` and `[...]`). Group related operations into small vocabularies and compose them with keyed spread (`..`). Later spreads override earlier ones, and explicit fields in the table always win—whether written before or after a spread—while duplicate explicit fields are caught at parse time.

```quartz
-- Small, stateless capability vocabularies
def Moves =
  fun left doc = if doc.cursor > 0 then doc.cursor = doc.cursor - 1 end
  fun right doc = if doc.cursor < doc.length then doc.cursor = doc.cursor + 1 end
end

def Edits =
  fun insert doc n =
    doc.length = doc.length + n
    doc.cursor = doc.cursor + n
  end
end

-- Compose vocabularies by spread; override explicitly when intended
def Editing =
  ..Moves
  ..Edits
end

let doc0 = [length = 0, cursor = 0, edits = 0]
Editing.insert doc0 5
Editing.left doc0
ensure(doc0.length == 5 and doc0.cursor == 4, "Editing spread works")
```

A function can accept a vocabulary as an argument or open it lexically with `let ..vocab` (or expression-scoped `let ..vocab in … end`). `let ..vocab` follows lexical stack order: inner bindings and later `let ..` openings shadow earlier ones, and missing (`nil`) keys fall back cleanly to enclosing scopes and builtins.

```quartz
fun type_twice(doc, n) =
  let ..Editing
  insert doc n
  insert doc n
end

type_twice(doc0, 2)
ensure(doc0.length == 9 and doc0.cursor == 8, "let ..Editing opens verbs into scope")

-- Scoped opening with fallback to outer lexical names
let step_size = 3
let moved_width = let ..[margin = 4] in doc0.length - margin + step_size end
ensure(moved_width == 8, "let .. in falls back to outer lexical bindings")
```

**Structural defaults need no constructor boilerplate.** A default record is just a table; a customized instance spreads it with overrides (and `.name` captures matching local names):

```quartz
let Margins = [left = 4, right = 4]
let right = 12
let wide_margins = [..Margins, .right]
ensure(wide_margins.left == 4 and wide_margins.right == 12, "structural defaults via spread")
```

**Stateless vs. stateful vocabularies.** `Editing` above is stateless: its verbs take `doc` as an argument and can be spread anywhere. A factory can instead return a *stateful* vocabulary whose verbs close over fresh per-activity state (an accumulator, a draft, a buffer). Spread copies function values, **not** their captured state—so never copy a stateful vocabulary expecting isolated state; call its factory at each activity boundary (§5.8).

### 3.2 Commit types, `meta`s, and `union`s on demand

Plain tables carry no identity and no closed set of alternatives. Introduce a structural type, `@check` refinement, `meta` prototype/brand, or `union` only when a concrete trigger appears:

| Trigger | Why a plain table isn't enough | Reach for |
|---|---|---|
| A boundary needs a shape contract (`start`, `stop` must be `int`) | Misspellings or wrong types surface late | Structural record type `[start = int, stop = int]` + `: T` |
| A value has a domain invariant (`start <= stop`, `n > 0`) | Shapes alone don't express relations | `meta` refinement with `fun @check(self, v)` |
| Values need custom behavior (`+`, `==`, `@str`, methods) or nominal identity | Plain tables only store fields | `meta Name = def … end` (`Name [...]`, `x is Name`, `: Name`) |
| Alternatives are a closed set and missing a case is a bug | Open tables don't enforce completeness | `union` |
| Crossing into native C memory | C requires exact ABI layout | `extern` / C struct (`lib/ffi.qz`) |

Because types and `meta`s in Quartz are first-class values, promoting a structural shape to a boundary contract requires zero wrapper classes:

```quartz
let Span = [start = int, stop = int]

meta ValidSpan = def
  fun @check(self, v) = (v is Span) and v.start <= v.stop
end

fun span_width(s: ValidSpan): int = s.stop - s.start

ensure(span_width [start = 2, stop = 9] == 7, "ValidSpan accepts valid span")
ensure(not ([start = 9, stop = 2] is ValidSpan), "ValidSpan rejects inverted span")
```

**Closed sets vs. open sets.** Use `union` when alternatives are closed and callers must handle every case (commands, outcomes, protocol states, AST nodes). Use a vocabulary table (`def` / `[...]`) when downstream code is meant to extend the set by spread (`..Base`), such as HTTP methods, opcodes, or plugin hooks.

```quartz
union Direction = def
  Left  = void
  Right = void
end

union Command = def
  Move   = Direction
  Insert = int
  Undo   = void
  Quit   = void
end
```

### 3.3 Outcomes and failures

Distinguish **ordinary outcomes** (things callers are expected to branch on) from **broken rules** (bugs and violated contracts):

| Situation | Express as | Example |
|---|---|---|
| Yes/no predicate | `bool` | `at_end`, `is_valid` |
| Absence or multiple outcomes with distinct payloads | `union` | `Found.Hit idx`, `Found.Miss ()`, `Outcome.Abort len` |
| Broken invariant or caller mistake | `@error "context: reason"` | Contract failure `: T`, invalid DSL sentence |
| Loop termination without a value | 0-value `if cond then next_state end` | Stateful `for` loops (§12) |

Never encode absence as `-1` or `""` when a `union` makes the caller's obligations explicit:

```quartz
union Found = def
  Hit  = int
  Miss = void
end

fun find_nonzero(xs: grow): Found =
  var i = 0
  for i < xs.len do
    if xs[i] != 0 then return Found.Hit i end
    i = i + 1
  end
  Found.Miss ()
end

let hit_index = (find_nonzero [0, 0, 7]) def
  fun Hit idx = idx
  fun Miss()  = -1
end
ensure(hit_index == 2, "union outcome matched cleanly")
```

---

## 4. Step 2: Activities

> **Entities own what persists. Activities own what is temporary for one piece of work. Functions express what happens inside.**

An **activity** is a curried function that sets up a temporary context, passes it into an opened block (`do … end` or trailing `:`), and owns completion and cleanup. Inside the block, calls written without a receiver are **instructions** resolved against the opened context.

Ask five questions along each use case to discover its activities:
1. **What persists** before and after this work?
2. **What must succeed or fail together** as one unit?
3. **What access or resource is temporary** (a draft, a lock, a buffer, a scope)?
4. **What must happen on exit**—both normally and on early `return`?
5. **What instructions belong to this activity** rather than to every caller of the entity?

---

## 5. Activities in Detail

### 5.1 Kinds of activity

| Kind | Setup | Completion | Example |
|---|---|---|---|
| **Working copy** | Copy entity into private draft | Commit or discard on outcome | `edit`, `try_edit` |
| **Scoped resource** | Acquire resource | `defer` release (survives non-local `return`) | `with_lock`, `with_file` |
| **Accumulator** | Create fresh private state | Return collected result | `collect_notes` |
| **Policy** | Optional setup/measurement | Clamp, count, retry, trace after body | `clamp_length`, `count_into` |
| **Builder** | Fresh vocabulary + collector | Return pure data description | `keymap`, `router` |

### 5.2 Enter an activity and speak its instructions

Put purpose-specific verbs on the activity's context rather than bloating the persistent entity with tentative operations:

```quartz
fun make_draft doc =
  let draft = [length = doc.length, cursor = doc.cursor, edits = doc.edits]
  def
    fun insert n =
      draft.length = draft.length + n
      draft.cursor = draft.cursor + n
      draft.edits  = draft.edits + 1
    end
    fun move_left() =
      if draft.cursor > 0 then draft.cursor = draft.cursor - 1 end
    end
    fun length() = draft.length
    fun cursor() = draft.cursor
    state = draft
  end
end

fun edit doc body =
  let ctx = make_draft doc
  body ctx
  doc.length = ctx.state.length
  doc.cursor = ctx.state.cursor
  doc.edits  = ctx.state.edits
end

let fresh_doc = [length = 0, cursor = 0, edits = 0]
var moved_by = 0
edit fresh_doc:
  insert 5
  let before = cursor ()
  move_left ()
  moved_by = before - cursor ()
end
ensure(moved_by == 1 and fresh_doc.length == 5 and fresh_doc.cursor == 4 and fresh_doc.edits == 1,
       "edit activity commits working copy")
```

Notice the rule: **read through the context to work; bind a `let` to remember a value across later instructions** (`let before = cursor ()`).

### 5.3 Completion: `union` outcomes vs. non-local `return` + `defer`

Quartz gives you **two** clean completion tools—use each for its right job:

1. **Use a `union` outcome when the activity itself must decide what to do** (commit vs. abort, retry vs. give up):

```mermaid
sequenceDiagram
    participant Caller as type_capped
    participant Activity as try_edit
    participant Doc as document
    participant Draft as draft context
    Caller->>Activity: body block
    Activity->>Doc: read fields
    Activity->>Draft: create private copy
    Activity->>Caller: run body with draft verbs
    Caller->>Draft: insert n, read length()
    alt length() > cap
        Caller-->>Activity: Outcome.Abort (length())
        Note over Activity,Draft: discard draft; document untouched
        Activity-->>Caller: false
    else accepted
        Caller-->>Activity: Outcome.Commit ()
        Activity->>Doc: write back draft fields
        Activity-->>Caller: true
    end
```

```quartz
union EditOutcome = def
  Commit = void
  Abort  = int
end

fun try_edit doc body =
  let ctx = make_draft doc
  let outcome: EditOutcome = body ctx
  let accepted = outcome def
    fun Commit()  = true
    fun Abort len = false
  end
  if accepted then
    doc.length = ctx.state.length
    doc.cursor = ctx.state.cursor
    doc.edits  = ctx.state.edits
  end
  accepted
end

fun type_capped(doc, n, cap) =
  try_edit doc:
    insert n
    if length () > cap then EditOutcome.Abort (length ())
    else EditOutcome.Commit () end
  end
end

let capped_doc = [length = 0, cursor = 0, edits = 0]
ensure(type_capped(capped_doc, 4, 10) == true and capped_doc.length == 4, "accepted edit commits")
ensure(type_capped(capped_doc, 9, 10) == false and capped_doc.length == 4 and capped_doc.edits == 1,
       "rejected edit preserves document")
```

2. **Use `defer` for resource cleanup in every scoped-resource activity**, because `do … end` blocks in Quartz support **non-local `return`** out of their enclosing `fun`. If a caller writes `return answer` inside `with_trace`, `defer` still runs in LIFO order:

```quartz
fun with_trace(log, tag) body =
  log:push ("enter:" .. tag)
  defer log:push ("exit:" .. tag)
  body []
end

fun search_with_trace(log, target) =
  with_trace(log, "outer"):
    with_trace(log, "inner"):
      if target == 42 then return "found" end
      log:push "after"
    end
  end
  "missed"
end

let trace_log = grow ()
ensure(search_with_trace(trace_log, 42) == "found", "non-local return leaves enclosing fun")
ensure(trace_log.len == 4 and trace_log[2] == "exit:inner" and trace_log[3] == "exit:outer",
       "defer runs LIFO across non-local return")
```

**Rule of thumb:** `defer` is mandatory whenever an activity acquires a resource or pushes temporary state (a lock, file, indentation depth, or stack frame) that *must* unwind even if the body returns early. Never rely on code *after* `body ctx` for cleanup unless non-local `return` is impossible.

### 5.4 Stack policies instead of adding options

Keep each policy in its own small activity and compose them in a flat spine closed by `endall`. The order of the spine is the exact order of completion, from inside out:

```quartz
fun clamp_length(doc, max_len) body =
  body []
  if doc.length > max_len then
    doc.length = max_len
    doc.cursor = max_len
  end
end

fun count_into stats body =
  body []
  stats.count = stats.count + 1
end

let stats = [count = 0]
let big_doc = [length = 0, cursor = 0, edits = 0]
count_into stats:
clamp_length(big_doc, 100):
edit big_doc:
  insert 250
endall
ensure(big_doc.length == 100 and stats.count == 1, "stacked policy activities compose inside-out")
```

### 5.5 Nesting and context vocabulary design

Nested opened blocks (`do … end` / `:`) and `let ..` openings resolve innermost-first and fall back to outer openings when a name is absent (`nil`):

```quartz
fun collect_notes body =
  let state = [notes = 0]
  body def
    fun note count = state.notes = state.notes + count
  end
  state.notes
end

fun type_logged(doc, n) =
  collect_notes:
    edit doc:
      insert n
      note 1
    end
  end
end

ensure(type_logged([length = 0, cursor = 0, edits = 0], 3) == 1, "nested activities compose")
```

Design each context vocabulary like a miniature language:
- **Verbs for state-changing operations** (`insert`, `move_left`, `note`) that preserve invariants.
- **Queries for reading** (`length ()`, `cursor ()`) or direct fields on immutable snapshots.
- **One responsibility per context.** If callers constantly bypass the context to mutate raw fields, a verb is missing or two activities were tangled together.
- **No generic name collisions across nested DSLs.** If two activities meant to nest both define `add` or `set`, rename at least one to carry its domain noun.

### 5.6 Builders: activities that return data

A **builder** is an activity whose context is a fresh vocabulary of declarative verbs and whose return value is a pure data description. Keep builders **pure and re-entrant**: create fresh state inside the builder call, never in a module-level mutable table.

```quartz
fun keymap body =
  let bindings = grow ()
  body def
    fun bind key command =
      bindings:push [.key, .command]
    end
  end
  bindings
end

let editor_keys = keymap:
  bind "h" (Command.Move (Direction.Left ()))
  bind "l" (Command.Move (Direction.Right ()))
  bind "u" (Command.Undo ())
end
ensure(editor_keys.len == 3 and editor_keys[0].key == "h", "builder returns inspectable data")
```

### 5.7 Word declarations and `@named`

When a DSL declares named things that other code should reference as real lexical variables (schemas, fields, routes, FFI bindings, C declarations as in [lib/c.qz](../../lib/c.qz)), prefer **word declarations** (`<word> <name> <args…> = <expr>`) with `@named` over string-keyed registration tables. The compiler checks every reference statically, and the word still learns the declared name:

```quartz
fun named_word f =
  meta [
    @named = fun (self, name) do fun arg do (f name) arg end end,
    @call  = fun (self, name) do f name end
  ] []
end

let Metric = named_word fun name unit do [name = name, unit = unit] end

def Telemetry =
  Metric latency = "ms"
  Metric throughput = "ops/s"
end

ensure(Telemetry.latency.name == "latency" and Telemetry.latency.unit == "ms",
       "@named word declarations keep names lexical")
```

### 5.8 Designing a small DSL in Quartz

Follow this order before reaching for staging hooks:

1. **Choose the mechanism for each phrase:**
   - **Data vocabulary** (`def`, `[...]`, `..`): constants, tokens, configurations, handler tables.
   - **Declarative builder** (`keymap:`, `router:`): constructs checked data descriptions.
   - **Word declaration (`@named`)**: introduces lexical bindings with domain metadata.
   - **Instruction activity** (`edit doc:`, `with_lock m:`): runs bounded work with setup/completion.
   - **Staging hooks (`@if`, `@for`, `@let`, [lib/staged.qz](../../lib/staged.qz))**: only when ordinary Quartz control flow itself must emit code or a graph.
2. **Write the sentences first.** Draft the user-facing call site, then derive the verbs from it.
3. **Validate in the builder.** Reject malformed sentences immediately with `@error` rather than failing later inside an engine.
4. **Extend dialects by spread.** Build a dialect by spreading the base token/verb vocabulary (`[..Methods, propfind = 7]`) into the same builder.

```quartz
let Methods = [get = 1, post = 2]

fun router verbs body =
  let routes = grow ()
  let seen = []
  let vocab = []
  for entry in @fields verbs do
    let mname = entry.name
    let mcode = entry.val
    vocab[mname] = fun path handler do
      if not (path is str) or path.len == 0 or path[0] != 47 then
        @error (mname .. ": path must start with '/'")
      end
      let key = mname .. ":" .. path
      if seen[key] != nil then @error ("duplicate route: " .. key) end
      seen[key] = true
      routes:push [method = mcode, .path, .handler]
    end
  end
  body vocab
  routes
end

let site = router Methods:
  get "/":
    200
  end
  post "/notes":
    200 + path.len
  end
end

fun dispatch(table, req) =
  for r in table do
    if req.method == r.method and req.path == r.path then
      return r.handler req
    end
  end
  404
end

ensure(site.len == 2 and site[1].path == "/notes", "test the description directly as data")
ensure(dispatch(site, [method = 1, path = "/"]) == 200, "router dispatches GET /")
ensure(dispatch(site, [method = 2, path = "/notes"]) == 206, "router handler opens request")
ensure(dispatch(site, [method = 1, path = "/missing"]) == 404, "router returns 404")

-- Extend the dialect by spread without forking the builder or engine
let DavMethods = [..Methods, propfind = 7]
let dav_site = router DavMethods:
  propfind "/":
    207
  end
end
ensure(dispatch(dav_site, [method = 7, path = "/"]) == 207, "dialect extends via spread")
```

Notice why `router` creates fresh `routes`, `seen`, and `vocab` inside each call: running `router` twice—or nesting builders—never leaks state across builds. (Compare this with mutable module-level globals, which break re-entrancy and test isolation.)

---

## 6. Step 3: States and Lifecycles

When something moves through distinct modes, draw the state diagram first, label every legal transition, and decide explicitly what happens to unexpected events in every mode.

```mermaid
stateDiagram-v2
    [*] --> Reading
    Reading --> Reading : Bytes
    Reading --> Rejected : BadLine
    Rejected --> Reading : next event
    Reading --> Closed : HangUp
    Closed --> [*]
```

Model the states and events as `union`s and write the transition rule as a pure function `(Conn, Event) -> Conn`:

```quartz
union Conn = def
  Reading  = int
  Rejected = int
  Closed   = void
end

union Event = def
  Bytes   = int
  BadLine = void
  HangUp  = void
end

fun step_conn(conn: Conn, ev: Event): Conn =
  conn def
    fun Reading n =
      ev def
        fun Bytes k   = Conn.Reading (n + k)
        fun BadLine() = Conn.Rejected n
        fun HangUp()  = Conn.Closed ()
      end
    end
    fun Rejected n = Conn.Reading 0
    fun Closed()   = Conn.Closed ()
  end
end

let c1 = step_conn(Conn.Reading 3, Event.Bytes 4)
let c2 = step_conn(c1, Event.BadLine ())
let c3 = step_conn(c2, Event.HangUp ())
ensure(c1 == Conn.Reading 7, "Reading + Bytes accumulates")
ensure(c2 == Conn.Rejected 7, "BadLine transitions to Rejected")
ensure(c3 == Conn.Reading 0, "Rejected resets on next event")
```

- **Avoid wildcard `_` traps on closed protocols.** Reaching for `fun _() = ...` hides newly added variants; prefer listing every variant explicitly in state transitions so a missing case fails immediately.
- **Collapse impossible combinations.** If two booleans (`is_open`, `has_error`) admit an invalid fourth combination, replace them with a 3-variant `union`.

---

## 7. Step 4: Composition, Edges, and Modules

```mermaid
flowchart LR
    subgraph Edges
        io["@io, extern FFI, actor mailboxes"] --- ad[adapters]
    end
    subgraph Core["Pure core"]
        fns[values -> values, engines, transitions]
    end
    root((entry point)) --> Edges
    root --> Core
```

- **Keep effects at the edges.** `@io`, `@fs`, `@sys`, `extern` C libraries, and `actor` messaging belong in thin edge modules; pass data or small capability vocabularies inward so the core runs deterministically in tests. Following [`vm/prelude/BOUNDARY.md`](../../vm/prelude/BOUNDARY.md), C `@core` leaves (`vm/rt/io.qz`) return flat primitives + status (`(true, v...)` / `(false, err)`), while pure-Quartz `Result` (`@io.Ok` / `@io.Err`), stateless `File` iterators (`for line in f`, `lines`, `chunks`, `bytes`), and curried surfaces live in the PE-staged L1 prelude (`vm/prelude/prelude.qz`) so LBBV inlines and scalar-replaces `Result` chains and iterators via `VK_OBJ` with zero heap allocation; meanwhile, direct `string` methods (`b:put`, `b:byte`) devirtualize via unified grow-class `ObjHeader.aux` (`UOP_GUARD_SHAPE(_P)`) and inline intrinsic lowering (`UOP_GROW_APPEND_U8` / `gpush_slots`).
- **Swap backends with vocabularies.** A storage backend, renderer, or clock is a table of functions. Testing a module against a fake means passing a different table—or `[..RealOps, write = fake_write]`—with no interface boilerplate.
- **One module, one vocabulary.** Write helpers as module locals and return (or expose) a clean vocabulary at the bottom (`def Api = .fn_a, .fn_b end`), or compose platform layers with `..Base`.
- **Isolate concurrency with `actor`s.** Quartz actors own separate Immix heaps and communicate by message passing (serializing scalars, tables, grows, and actor handles via `WireVal`; closures cannot be sent). Actors may read immutable top-level `let` globals, while mutable (`var`) globals are forbidden in actors; keep shared mutable state out of globals and make message protocols explicit `union`s or plain records.

```quartz
fun square x = x * x
fun double x = x * 2

def MathLib =
  .square
  .double
  area = square
end

def ScaledLib =
  ..MathLib
  fun double x = x * 3
end

ensure(MathLib.area 3 == 9 and ScaledLib.double 2 == 6 and ScaledLib.square 2 == 4,
       "module vocabularies compose and override by spread")
```

---

## 8. Steps 5 and 6: Thin Slices and Verification

Build one vertical slice early—including its rejection path—before filling out every feature:

1. Define concrete examples and any boundary types / `union`s.
2. Implement the pure core transition or engine with direct assertions.
3. Wrap it in its activity (`try_edit`, `with_trace`, `router`) and test both acceptance and rejection/unwinding.
4. Inspect the residue with `quartz emit` when performance or PE specialization matters.

**Check contracts at the edges, not everywhere.** Put `: T` on public entry points and cross-module boundaries. Inside tight private loops, rely on the validated types already proven at the boundary so neither readability nor JIT specialization is cluttered.

---

# Part II — Writing Idiomatic Quartz

## 9. Subject First, Body Last

Let calls read left to right like sentences: subject, verb, arguments, continuation block.

- Use `meta` and methods (`o:m`) when an entity owns behavior or identity and acts as the subject. Field and method reads follow **3-step lookup**—(1) own field of `o`, (2) own non-`@` entry on `meta.of o`, (3) fallback `@get`—so methods and `@` hooks sit side by side in `meta Name = def … end` with zero boilerplate, and `Name` doubles as a constructor (`Name [...]`) and nominal contract (`cur is Name`, `: Name`):

```quartz
meta Cursor = def
  fun move_left self =
    if self.position > 0 then self.position = self.position - 1 end
  end
  fun at_end self = self.position == self.length
end

let cur = Cursor [position = 2, length = 2]
cur:move_left
ensure(cur.position == 1 and not cur:at_end, "method calls put subject first")
ensure(cur is Cursor and meta.of cur == Cursor, "meta provides nominal identity and reflection")
```

- Put the block last when a function establishes a scope, iteration, or builder: `edit doc: … end`, `router Methods: … end`.

## 10. Describe, Then Run — and Extend Handler Tables by Spread

Keep **one** engine over a data description so builders, files, replays, and tests share the same path. Because `union` matches are just plain handler tables, you can even share and extend handler tables with `..`!

```quartz
fun make_interpreter doc =
  def
    fun Move dir =
      dir def
        fun Left()  = Editing.left doc
        fun Right() = Editing.right doc
      end
    end
    fun Insert n = Editing.insert doc n
    fun Undo()   = nil
    fun Quit()   = nil
  end
end

let script = [
  Command.Insert 5,
  Command.Move (Direction.Left ()),
  Command.Insert 1
]
let target_doc = [length = 0, cursor = 0, edits = 0]
let interp = make_interpreter target_doc
for cmd in script do cmd interp end
ensure(target_doc.length == 6 and target_doc.cursor == 5, "engine consumes command data")

-- Extend a handler table by spread (e.g., instrumenting one variant)
var inserts_seen = 0
let traced_interp = [
  ..interp,
  fun Insert n =
    inserts_seen = inserts_seen + 1
    Editing.insert target_doc n
  end
]
(Command.Insert 2) traced_interp
ensure(target_doc.length == 8 and inserts_seen == 1, "union handler tables compose by spread")
```

## 11. Designing for Quartz's Execution Model (PE, LBBV, and Scope Stacks)

Quartz is designed so clean abstractions cost nothing—provided you respect three boundaries documented in [SYNTAX.md §12](SYNTAX.md#12-partial-evaluation-frontend-adapters--avoiding-slow-paths), [PE.md](../history/PE.md), and [GC.md](../architecture/GC.md):

1. **Known code runs; unknown code is emitted.** Under `quartz emit` / `--pe`, known vocabularies, `..` table spreads, curried calls, and unescaped tables (`SYM_V`) fold away completely.
2. **Avoid the four hot-path traps:**
   - **Dynamic dispatch loops over a mutable `pc`:** if you are writing a guest interpreter meant to specialize under `--pe`, thread control with continuation combinators (`op(..., nxt)` + a guarded `while_op`) instead of `for` over a mutable `pc` index.
   - **Untyped `grow` buffers widened by unknown values:** initialize hot numeric buffers with `grow.i32` / `grow.f64` / `grow.u8` (or known typed literals) so LBBV emits unboxed machine loads/stores and can apply AVX2+FMA loop vectorization (`vm/jit/vec.qz`, covering `for x in a`, `zip`, affine slices, and reductions; inspect with `--stats` / `--no-vec`). Standard indexed loops (`for i < a.len`, `for i < a.len - k`, reverse `for i >= 0`) also benefit from `FK_RANGE` symbolic length intervals, eliding redundant bounds checks and provably safe `i32` overflow checks (`bounds + ovf elided` in `--stats`, alongside `guard trees`).
   - **Dynamic string keys (`t[k]`) on hot records:** prefer `.field` accesses (cached shape offsets) or integer-indexed `grow`s in inner loops.
   - **Cyclic self-capturing closures and mutable global jump targets:** keep hot dispatch functions as immutable `fun`/`let` bindings and put loop guards inside the step function.
   - **Small variadic wrappers and `xs...` spreads (`<= 8` rest args):** LBBV virtualizes rest-argument lists as `VK_LIST` `VObj`s across inlined calls, linear sole-use forwarding, and indexed loops without allocating on the heap unless the list escapes or is mutated while shared.
   - **Short-lived tables, `Result` chains, and iterators (`<= 8` fields):** LBBV virtualizes tables as `VK_OBJ` `VObj`s across inlined calls, branches, joins, and loops without heap allocation unless they escape or form cycles.
3. **Scope-stack friendly locals:** short-lived tables, `grow`s (including their backing buffers via `gc_alloc_for`/`gc_sextend`), strings, and closures (`NEWCLO_S0`/`NEWCLO_S1`) that do not escape a function or loop are automatically placed on Quartz's O(1) scope stacks (`S0`/`S1`) with zero GC overhead. Avoid storing temporary scratch tables into globals or closures unnecessarily.
4. **Verify residue, don't guess:** run `quartz emit file.qz` to confirm combinators collapsed, and `quartz --stats --time file.qz` to check JIT versions and stubs.

### 11.1 Staged C as a Systems Language (`lib/c.qz` + `lib/c_arena.qz`)

When a subsystem needs standalone C (native binaries, shared libraries, FFI kernels, embedded targets) with **zero GC and zero Immix**, do not write C-flavored Quartz full of `static fun`s and explicit C types. Write **Quartz**—and pay C's syntax *only* at the ABI edge:

1. **Plain Quartz `fun`s for 95% of the code.** Internal helpers (`filter`, `map`, `fold`, domain pipelines) are ordinary untyped, polymorphic, higher-order Quartz functions taking lambdas (`do(x) …`), types, and stacks. At C-generation time they inline completely—zero function pointers, zero template boilerplate, zero C signatures.
2. **Trailing-`:` activities + `on_exit` for deterministic memory.** Use [lib/c_arena.qz](../../lib/c_arena.qz) (`c_arena.setup ()`, `grow_vec`, `with_stacks`, `scoped S0:`, `activity D:`) so dual bump-pointer stacks (`S0`/`S1`) manage all allocations. Scratch goes on `T`, returned values go on `D`, and `on_exit` automatically rewinds `T` on normal exit, plain `return`, `break ()`, and `continue ()`.
3. **C types *only* at the ABI boundary.** Only `export fun` entry points (and `struct` layouts crossing that boundary) declare C types. Reach for `static fun …(k: known, …)` only when you genuinely want a shared out-of-line C function (e.g. recursion or avoiding code bloat).

```quartz
import lib.c
import lib.c_arena

c.unit arena_guide = do
  c_arena.setup ()
  grow_vec Ints = i32

  -- Plain polymorphic Quartz helpers: zero C signatures, zero function pointers
  fun filter(D, src, pred) =
    let VecTy = c.strip (src._t)
    activity D:
      var buf = tmp VecTy 4
      for x in src do if pred x then buf:push x end end
      var res = out VecTy (buf.len)
      for x in buf do res:push x end
      res
    end
  end

  fun fold(src, init, f) =
    let AccTy = init._t
    var AccTy acc = init
    for x in src do acc = f(acc, x) end
    acc
  end

  -- Only the exported ABI entry point carries C types
  export fun sum_evens(n: i32): i64 =
    var i64 total = 0
    scoped(S0, S1):
      var raw = grow_on S1 Ints 4
      for i in range(i32 1, n + 1) do raw:push i end
      let evens = filter(S0, raw, do(x) (x & 1) == 0)
      total = fold(evens, i64 0, do(a, v) a + i64 v)
    end
    total
  end
end

ensure(arena_guide.text.len > 0, "staged C unit emits standalone C with dual-stack arenas")
```

See [examples/c_scope_grow.qz](../../examples/c_scope_grow.qz) for a complete runnable program (verified with `clang -O2 -Wall -Wextra -Werror -fsanitize=address,undefined`).

### 11.2 The Plain Way Is the Fast Way

For hot code—a parser, a lexer, an interpreter—write **plain functions and loops**, with the hot state in locals and parameters. No grammar compiler, no combinator layer, no runtime code generation: QuartzVM's JIT is built to see through ordinary functions, `int`s, `s[i]`, locals, and loops, and every layer added on top is either free at best or a cost that shows up later (on cold start, in the inline budget, or when a value escapes).

A recursive descent parser written plainly is already a small VM: the input bytes are the program, `s[i]` is the opcode, one function dispatches on it, each grammar construct is a handler, and the host call stack is the VM's return stack. Give every handler the same parameter layout—static state first, the hot position next, extras last—so calls between handlers move nothing:

```quartz
-- `[1, [2, 3], []]`: lists of numbers. Every handler is `(s, n, i) -> position after it, or -1`
-- (an internal hot-path protocol; the boundary, `reads_list`, answers with a `bool`).
fun list_spaces(s: str, n: int, i: int): int =
  var j = i
  for j < n and s[j] == 32 do j = j + 1 end
  j
end

fun list_number(s: str, n: int, i: int): int =
  var j = i
  for j < n and s[j] >= 48 and s[j] <= 57 do j = j + 1 end
  if j == i then -1 else list_spaces(s, n, j) end
end

-- the dispatcher: the opcode is the byte at i
fun list_item(s: str, n: int, i: int): int =
  if i < n and s[i] == 91 then list_open(s, n, i) else list_number(s, n, i) end
end

-- nesting rides on the host call stack: `list_item` may call `list_open` again
fun list_open(s: str, n: int, i: int): int =
  var j = list_spaces(s, n, i + 1)
  if j < n and s[j] == 93 then return list_spaces(s, n, j + 1) end
  for j >= 0 do
    j = list_item(s, n, j)
    if j < 0 or j >= n then return -1 end
    let sep = s[j]
    j = list_spaces(s, n, j + 1)
    if sep == 93 then return j end
    if sep != 44 then return -1 end
  end
  -1
end

fun reads_list(src: str): bool =
  let n = src.len
  list_item(src, n, list_spaces(src, n, 0)) == n
end

ensure(reads_list "[1, [2, 3], []]", "plain handlers accept nested lists")
ensure(not (reads_list "[1, [2,, 3]]") and not (reads_list "[1, 2"), "plain handlers reject malformed lists")
```

Measured on an 11 KB JSON validator (all variants verified on the same accept/reject cases):

| Shape | Warm | Cold |
|---|---|---|
| **Plain recursive functions, one `(s, n, i)` layout** | **64 µs** | 4.9 ms |
| The same with inconsistent signatures and `s.len` recomputed | 73 µs | 1.5 ms |
| The same state in a `self` table, handlers as `meta` methods | 63 µs | 4.7 ms |
| Tail-calling handlers, nesting kept in a `grow` instead of the host stack | 80 µs | 2.0 ms |
| Continuation-passing handlers | 86–118 µs | 9.5–17 ms |
| Closure combinators built from a grammar description | 383 µs | 14.5 ms |
| A PEG grammar compiled lazily at run time | 162–186 µs | 235 ms |

And on an AArch64 simulator (real A64 encodings, decoded at run time, 2.2 M guest instructions):

| Interpreter loop | MIPS |
|---|---|
| **One plain function, `pc` and flags in locals** | **62** |
| `pc` and flags in a `self` table, the loop inside a method | 49 |
| One `exec` method per instruction on a `self` table | 35–42 |

What the tables say:
- **Plain wins.** The grammar compiler, the combinators, and CPS each cost more than the plain functions they replace; a runtime grammar compiler is the wrong kind of laziness, because its own compile-time code goes through the JIT and is paid for on every cold start.
- **State that changes every step belongs in locals and parameters.** In the interpreter, `pc` and the flags change on every guest instruction; written to a table they become stores, and the plain loop is fastest.
- **Nesting on the host stack is the fast default.** Keep it in a `grow` (tail-calling handlers) only when depth must be unbounded: that costs about a quarter at steady state.
- **Closures are helpers and vocabulary words.** One passed down to a callee that inlines it stays virtual and costs nothing; continuations that must outlive a call are paid for.

**A `self` table with handlers as methods** is a way to *organize* a machine—the `meta` is its definition, each table is one running machine, and while `self` stays virtual (at most 8 fields, not escaping, crossing only calls that inline) each handler holds only the fields it touches. It cost nothing in the JSON parser, where handlers are small and the position changes once per token. It is not a speed trick: in a tight dispatch loop, or behind a handler too large to inline, it is slower than the plain loop. Reach for it for structure; measure before relying on it for speed.

## 12. Connecting Behavior

| Need | Quartz idiom |
|---|---|
| Plain computation | Ordinary return value (or multi-return `q, r`) |
| Early exit across blocks | `return value` (from `do … end` or `do(x) …`) |
| Guaranteed cleanup | `defer cleanup ()` (and `on_exit:` / `frame:` inside `lib/c.qz`) |
| Loop stop without a value | `if cond then next_state end` (0-value termination in `for`) |
| Vocabulary / activity block | `f arg: … end` (opened block) |
| Lexical scope import | `let ..vocab` or `let ..vocab in … end` |
| Closed multi-way dispatch | `union` value applied to a handler table (`val def … end`) |
| Compile-time code generation | `quartz emit` / `--pe` first; `lib/staged.qz` or `@` hooks when emitting source |
| Fast parser, lexer, or interpreter | Plain functions and loops, hot state in locals and parameters, one handler layout (§11.2) |
| Zero-GC standalone C systems code | Plain Quartz `fun`s + `lib/c_arena.qz` (`activity D:`, `scoped S0:`, `grow_vec`) behind `export fun` ABI edges (§11.1) |

---

# Part III — House Style

## 13. Naming

> **Names carry the reading when parentheses disappear.**

- **`PascalCase`** for types, `union`s, prototypes/metatables, and structural vocabularies/namespaces (`Span`, `Command`, `Cursor`, `Editing`, `MathLib`).
- **`snake_case`** for functions, values, parameters, activities, and fields (`span_width`, `try_edit`, `fresh_doc`, `move_left`).
- **`PascalCase`** for `union` variant constructors (`Command.Insert`, `EditOutcome.Abort`, `Found.Hit`).

| Role | Convention | Examples |
|---|---|---|
| Record type / refinement / `union` | `PascalCase` noun | `Span`, `ValidSpan`, `Command` |
| Structural vocabulary / module | `PascalCase` noun | `Editing`, `Moves`, `Methods` |
| Instance / data table / parameter | `snake_case` role | `doc`, `wide_margins`, `editor_keys` |
| Action verb | imperative `snake_case` | `insert`, `dispatch`, `move_left` |
| Query / predicate | noun or proposition | `span_width`, `at_end`, `is_valid` |
| Activity function | verb phrase for effect, or `with_` + resource | `edit`, `try_edit`, `clamp_length`, `with_trace` |
| Word declaration (`@named`) | `PascalCase` or domain keyword | `Metric`, `Decl`, `route` |

**Drop redundant parentheses, never drop clarity.** Juxtaposition (`edit doc:`, `find_nonzero xs`, `Command.Insert 5`) reads best when names are full words (`document`, `position`, `bindings`, `problems`) rather than cryptic abbreviations (`d`, `pos`, `b`, `p` outside tiny math/index helpers). If a juxtaposed line looks ambiguous without parentheses, rename or split the call—don't bury bad names in extra punctuation.

**Let the receiver carry the subject:** `cursor:move_left`, not `cursor:move_cursor_left`.

## 14. Spelling Choices

| Form | Use for |
|---|---|
| `let x = e` | Default binding (immutable, foldable by PE) |
| `var x = e` | Local mutable state only when mutation is clearer than a stateful `for` |
| `fun f a b = e` | Curried verbs and activities (`edit doc body = …`) |
| `fun f(a, b) = e` | Multi-argument operations with symmetric or grouped inputs (`dot(a, b)`) |
| `do(x) e` | Short single-line callbacks (`xs:each do(x) ...`, non-local `return`) |
| `fun x do … end` | Multi-line anonymous functions (local `return`) |
| `f x: … end` | Opened vocabulary blocks (activities, builders, DSLs) |
| `endall` | Closing a flat spine of stacked activities |
| `[a = 1, b = 2]` | Compact records, literals, spreads (`[..base, a = 1]`), `.name` shorthand |
| `def Name = … end` | Multi-line vocabularies, prototypes, modules, and `union` blocks |
| `o:m` / `f ()` | 0-arg method call (`o:m`) vs 0-arg function call (`f ()`) |

## 15. Formatting

- **2-space indentation**, ~100-column soft line width.
- **Keep `:` or `do` on the owning call's line** (`edit doc:`, `for x in xs do`).
- **Align stacked activities in a flat spine** and close them together with `endall` (§5.4).
- **Group `import`s at the top**, followed by types/unions, pure helpers, activities, and the entry point.
- **One blank line between top-level definitions.**
- **Comments explain *why*, invariants, and completion obligations**—never restate what a clear name already says.

## 16. Anti-Patterns

| Anti-pattern | Prefer |
|---|---|
| Mutable module globals for builder/activity state (`OUT`, `Q`) | Fresh state created inside the activity factory (§5.6, §5.8) |
| Cleanup code placed *after* `body ctx` | `defer` so cleanup survives non-local `return` (§5.3) |
| Boolean flags configuring an activity (`edit(doc, true, false)`) | Stacked policy activities closed with `endall` (§5.4) |
| Copying a table field-by-field to override one entry | `[..base, key = value]` spread (§3.1) |
| Copying a stateful vocabulary by spread expecting fresh state | Call the vocabulary's factory per activity (§3.1) |
| Tentatively mutating a persistent entity and rolling back on error | Working-copy activity (`try_edit`) + `union` outcome (§5.3) |
| Magic sentinel values (`-1`, `""`, `nil`) for structured failure | A `union` outcome matched explicitly (§3.3) |
| Wildcard `fun _() = …` hiding new `union` cases in state machines | Explicit handlers for every variant (§6) |
| Long `if / else if … end` chains | `union` + handler table or `do(x)` functional predicates for declarative dispatch (§6, §10), or flat early `return`s |
| Type annotations on every intermediate local | Contracts (`: T`, `@check`) at module and activity edges (§8) |
| Flat `for` dispatch loop over mutable `pc` under `--pe` | Continuation-threaded combinators (`op(..., nxt)`) (§11) |
| Untyped `grow ()` widened by dynamic values in hot numeric loops | Typed `grow.i32` / `grow.f64` / `grow.u8` (§11) |
| Reaching for `@if`/`@for` staging hooks when data + PE suffices | Plain builder + engine + `quartz emit` first (§5.8, §11) |
| Writing C-style `static fun`s and manual cleanup everywhere in `lib/c.qz` | Plain polymorphic Quartz `fun`s + `lib/c_arena.qz` activities (`activity D:`, `scoped S0:`, `on_exit`) behind thin `export fun` ABI edges (§11.1) |

## 17. Review Checklist

- **Frame:** Can both a successful scenario and a rejected/failed scenario be traced concretely?
- **Vocabularies & types:** Are groupings plain tables until a trigger justifies `: T`, `@check`, `meta`, or `union`?
- **Activities & lifetimes:** Does every temporary resource use `defer`? Does every builder allocate fresh state instead of touching module globals?
- **Outcomes:** Are ordinary caller decisions returned as `union` values, and broken invariants signaled with `@error`?
- **DSLs:** Do calls read cleanly without unnecessary parentheses? Are bad sentences rejected by the builder? Is the description testable as data?
- **States:** Are all `(state, event)` combinations explicit and impossible combinations unrepresentable?
- **Edges & performance:** Are `@io` / `extern` / `actor` effects isolated at the edges? Do hot loops avoid dynamic string keys, untyped `grow` widening, and cyclic PE closures?
- **Verification:** Do tests cover the pure core, rejection/unwinding paths, and (where relevant) `quartz emit` residue?

---

## Maxim

> **Compose by name with tables, `..`, and `let ..`. Commit types and `union`s at the edges. Put bounded work in activities, guard resources with `defer`, and return `union` outcomes. Keep builders pure, engines singular, and hot code friendly to partial evaluation.**
