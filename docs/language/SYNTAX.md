# Quartz Syntax & Language Reference

Quartz (`.qz`) is a compact, expression-oriented, Microbe-inspired language compiled to **QuartzVM (`qvm`)** stack wordcode—specialized first by one layer of **Transition-1 Partial Evaluation & Residualization** (on by default in `quartz run`, `quartz aot` and `quartz emit`), then executed by the LBBV JIT or compiled ahead of time to a `.qbin`.

> **CLI:** `quartz run file.qz` · `quartz emit file.qz -o out.qasm` · `quartz check file.qz` · `quartz lsp` · `qvm out.qasm`

---

## 1. Lexical Structure

- **Comments:** `--` to end of line.
- **Line separators:** newlines and `;` separate statements. A newline right after an infix operator, `=`, `,`, or `(` continues the expression.
- **Keywords (22):** `let`, `var`, `in`, `do`, `end`, `endall`, `def`, `fun`, `if`, `then`, `else`, `for`, `is`, `and`, `or`, `not`, `nil`, `true`, `false`, `print`, `return`, `defer`.
- **Identifiers:** `[A-Za-z_][A-Za-z0-9_]*` (up to 40 chars).
- **Hook & root-meta names:** `@[A-Za-z_][A-Za-z0-9_]*` (up to 40 bytes total including `@`: `@add`, `@str`, `@get`, `@call`, `@iter`, `@if`, `@micro`, …; note `@meta` is not valid surface syntax — use `meta`, `meta.of`, and `meta.clear`).
- **Numbers:**
  - `int`: 32-bit signed integers (`0`, `42`, `-1`). Values beyond `2147483647` or arithmetic overflows automatically promote to `dbl`.
  - `dbl`: IEEE-754 64-bit floating-point (`3.14`, `1e-5`, `2.0`).
- **Strings:** double-quoted `"..."` with escapes `\n`, `\t`, `\r`, `\0`, `\\`, `\"`; or Lua-style long strings `[[...]]`, `[=[...]=]`, `[==[...]==]`, … — raw (no escapes), may span lines, a newline right after the opener is dropped, and only `]` + the same number of `=` + `]` closes one. `[[` always opens a long string: write a nested `grow` literal as `[ [1, 2], [3] ]`. Strings are mutable `grow(u8)` buffers stamped with `string` (`meta.of "hi" == string`).
- **Truthiness:** only `nil` and `false` are falsy; every other value (including `0`, `0.0`, `""`) is truthy.

### Whitespace-Sensitive Disambiguations

Quartz uses a small set of clean spacing rules (same family as Microbe / Ruby):

| Form | Meaning |
|---|---|
| `do(a, b) stmt` (no space before `(`) | Short lambda (single expression or assignment) |
| `do (x) … end` (space before `(`) | Opened block whose first line is `(x)` |
| `g[i]` (no space before `[`) | Indexing into `grow` `g` |
| `f [1, 2]` (space before `[`) | Calling `f` with a `grow` literal argument |
| `M@add` (no space before `@`) | Accessing hook field `@add` on metatable `M` |
| `f @grow` (space before `@`) | Calling `f` with root meta field `@.grow` |
| `f -1` / `f ~1` (space before `-`/`~`, touching atom) | Calling `f` with negative / bitwise-NOT atom `-1` / `~1` |
| `n - 1` (spaces around `-`) | Subtraction `n - 1` |
| `fun a:` / `fun (a, b):` | Line-ending `:` after parameters = `do` |
| `expr:` / `for cond:` | Line-ending `:` after anything else = opened block / body |

---

## 2. Operators & Precedence

From lowest to highest precedence:

| Precedence | Operators | Notes |
|---:|---|---|
| 1 (lowest) | `or` | Short-circuiting logical OR, or `@or` hook on LHS |
| 2 | `and` | Short-circuiting logical AND, or `@and` hook on LHS |
| 3 | `not` | Logical negation (truthiness), or `@not` hook |
| 4 | `==`, `!=`, `<`, `<=`, `>`, `>=`, `is` | Comparisons return `bool`; `x is T` checks type `T` |
| 5 | `..` | String / `@concat` concatenation |
| 6 | `\|` | Bitwise OR (`int32`) or `@bor` |
| 7 | `^` | Bitwise XOR (`int32`) or `@bxor` |
| 8 | `&` | Bitwise AND (`int32`) or `@band` |
| 9 | `<<`, `>>` | Bitwise shifts (`int32`, shift masked `& 31`) or `@shl`/`@shr` |
| 10 | `+`, `-` | Int/dbl arithmetic (auto-promotes on int32 overflow) or `@add`/`@sub` |
| 11 | `*`, `/`, `%` | `/` always produces `dbl`; `%` is `int32` modulo (`@mod`) |
| 12 | unary `-`, `~` | Negation (`@neg`) and bitwise NOT (`@bnot`) |
| 13 | juxtaposition calls `f x y`, `o:m x` | Left-associative unary application |
| 14 (highest) | `o.f`, `o@f`, `g[i]`, `f(a, b)` | Tight postfix access & parenthesized calls |

Statement-level mutators:
- `x = e`, `o.f = e`, `g[i] = e` — assignment
- `a, b = e1, e2` — parallel multi-assignment (RHS fully evaluated before writes; `a, b = b, a` swaps in place)

---

## 3. Bindings & Declarations

One rule covers every definition, and **`=` always marks it**. A `do … end` or trailing `:` block without `=` is a lambda being passed, never a definition.

```
let  <name> [: T] = <expr>                     -- a binding
var  <name> [: T] = <expr>                     -- a mutable binding
[let|var] <word> <name> <args…> [: T] = <expr> -- ≡ let name = word args… (expr)
<words…> fun <name> <params> = <body>          -- ≡ let name = words… (fun params body)
```

- **The name follows the word that defines it:** `let x`, `fun add`, `extern libm`, `int n`.
- **After `fun`, the arguments are parameters (they bind names in the body); after any other word they are values.**
- **`: T` checks a value; a word in front builds it** (`let x: int = 3.9` fails, `int x = 3.9` converts to 3).
- **A name is in scope inside its own definition when the initializer is a function** (`fun`, a lambda, a block): recursion.

### `let` (immutable) and `var` (mutable)
```quartz
let x = 10                    -- immutable (folded/substituted when known)
var count = 0                 -- mutable local; at top level, a global only if a function uses it
count = count + 1

let y = 20 in y * 2           -- expression-scoped let-in
let a, b = swap(1, 2)         -- multi-value destructuring
var p, _, q = triple ()       -- `_` discards a return slot
let ..vocab                   -- opens a table's fields into scope (fallback to outer names on nil)
let ..vocab in alpha + beta end
```

Top-level `fun` definitions are hoisted (supporting mutual recursion). Lexical closures capture enclosing `let` bindings by value (free) and automatically box captured `var`s in a shared 1-field cell `{v = init}` so mutations are visible across closures. Uncaptured `var`s stay unboxed in registers/locals.

### Word declarations
`<word> <name> <args…> = <expr>` means `let <name> = <word> <args…> (<expr>)`. The word is one atom (a name, `a.b`, or a parenthesized expression); the arguments are atoms, or a comma list touching the name (`name(a, b)`, one application with both, as in a call); the right-hand side is **one expression**, exactly as in `let`:
```quartz
int n = 42                              -- let n = int 42
int y = f 3 + 1                         -- let y = int (f 3 + 1)
var int count = 0                       -- `let`/`var` may prefix any declaration
union Shape = [Circle = dbl, Rect = [dbl, dbl], Empty = void]
extern libm "libm.so.6" = def           -- let libm = extern "libm.so.6" (def … end)
  sin = fun (dbl): dbl
end
route home("/", get) = do … end         -- let home = route("/", get) (do … end)
grow g = ()                             -- `= ()` calls the word with no arguments
```

**Named words.** A word whose metatable has `@named` is told the name it declares before its arguments: the declaration means `let <name> = word.@named(word, "<name>") <args…> (<expr>)`. Names stay lexical bindings, checked by the compiler, and a DSL that needs the name gets it from the declaration:
```quartz
export gc_alloc (ptr void) = do … end   -- C function `gc_alloc` (a word with `@named`, as in lib/c.qz)
pub_var_init gc_enabled c_int = 1       -- C global `gc_enabled`
struct_named Block = [ … ]              -- C `struct Block`
```

---

## 4. Functions & Currying

Quartz's parameter rule mirrors its call rule **1-to-1**:
- **Parentheses with commas = one uncurried stage:** `fun add(a, b) = a + b` ↔ called `add(1, 2)`; `fun now() = …` ↔ `now ()`
- **Space-separated stages = curried:** `fun vol a b c = a * b * c` ↔ called `vol 2 3 4`
- **Mixed stages:** `fun scale(k: dbl) v = v * k` ↔ `scale 2.5 4.0`, `fun clamp(lo: int, hi: int) x = …` ↔ `clamp(0, 10) x`

A body after a mid-line `=` (and `do(params) …`) is one inline expression or assignment (such as `o.x = v`, plus tuple returns / parallel assignments `a, b = b, a` outside comma-separated lists); an `=` ending the line opens lines closed by `end`.

### Named, Anonymous, Typed & Short Forms
```quartz
-- Definitions (name right after `fun`, then `=`)
fun inc x = x + 1
fun add(a, b) = a + b
fun fib(n: int): int =
  if n < 2 then n else fib (n - 1) + fib (n - 2) end
end

-- Curried functions parse as honest nested functions; proper TAILCALL +
-- Transition-1 partial evaluation of known calls eliminates closures & stack growth:
fun vol a b c = a * b * c
fun scale(k: dbl) v = v * k
fun area(w: dbl)(h: dbl): dbl = w * h

-- Anonymous functions are values: `do`, not `=`
let add2 = fun a b do a + b end
let double = do(x) x * 2               -- short lambdas (`do(` touching)
let sum2   = do(a, b) a + b

-- Decorators: words before `fun`, `let` or `var` wrap the value; the name is the decorated value
memo fun fib2(n) = if n < 2 then n else fib2(n - 1) + fib2(n - 2) end
export var c_int gc_enabled = 1

-- `return` is optional: the last value is the result; `return e` leaves early, even from a block
fun find(xs, k) =
  xs:each do(x) if x == k then return x end   -- leaves find, not just the block
  nil
end

-- `defer s` runs when the function exits, however it exits (last deferred first)
fun with_mutex m blk =
  lock m
  defer unlock m                              -- also when blk returns from its own function
  blk nil
end

-- Variadic: the last parameter takes the extra arguments as a list; `xs...` spreads a list into a call
-- (In LBBV, <= 8 rest args are virtualized as `VK_LIST` `VObj`s across inlined calls, linear forwarding, and loops)
fun sum(xs...) =
  var s = 0
  for x in xs do s = s + x end
  s
end
sum(1, 2, 3)                           -- 6
let nums = [5, 6, 7]
sum(1, nums...)                        -- 19

-- Up to 255 parameters: past 7, the compiler passes the rest in one hidden record (chunked 8 fields wide),
-- read in place; the JIT keeps it virtual, so a wide self-tail loop allocates nothing
fun rgba10(a, b, c, d, e, f, g, h, i, j) = a + j
rgba10(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)  -- 11

-- Function type signatures (first-class arrow types)
let BinOp = fun (dbl, dbl): dbl
```

### Calls of Known Code (Partial Evaluation)
Currying has no special case: Transition 1 partially evaluates every call whose callee is known (a named function, a
function literal, or a `let`-bound closure), one stage at a time (`f a b` is `(f a) b`):
- **A body that is a function literal** (a curried stage, a closure builder like `fun make_column(…) = do … end`, a block)
  is beta-reduced into the caller: the arguments are bound there and the literal is applied next, so `vol 2 3 4`
  builds no closure, and `vol 2 3 4` with constant arguments folds to `24` at compile time.
- **A callee that reads outer locals** is called through its lambda-lifted version (those locals become leading
  parameters, in declaration order): a curried function costs what the same function with a parameter tuple does, and a
  curried self call in tail position is a loop.
- **Otherwise** the call is direct. A closure that escapes (`apply2 (vol 2)`) is made where it escapes, specialized on
  what is known there.

---

## 5. Calls, Methods & Blocks

### Calls
Calls mirror the parameter rule:
- **Juxtaposition** applies one argument per curried stage: `inc 5`, `vol 2 3 4`, `f ()` (0 args).
- **Parenthesized calls** pass exact argument tuples: `add(1, 2)`, `run()`.
- Application ends at newline, `end`, `endall`, `then`, `else`, `in`, `)`, `,`, `=`, or an infix operator.

### Methods (`o:m`)
`o:m` passes `o` as the first (`self`) argument:
```quartz
v:len2                        -- v.len2(v)          (0 extra args)
v:dot w                       -- v.dot(v, w)        (juxtaposed)
s:slice(6, 5)                 -- s.slice(s, 6, 5)   (parenthesized)
v:scale(2):add(w):norm        -- chained method calls
```

### Opened Blocks (`do … end` / trailing `:`) & `endall`
An opened block `do … end` (or trailing `:`) is a 1-parameter function whose parameter's fields are in scope as a vocabulary (lexical names resolve first, then fields of the opened table):
```quartz
def html =
  fun h1 text = print ("<h1>" .. text .. "</h1>")
  fun p  text = print ("<p>"  .. text .. "</p>")
end
fun render vocab body = body vocab

render html:
  h1 "Quartz"
  p  "Clean DSLs with zero overhead"
end
```
`endall` closes every open block back to the top level in one keyword.

---

## 6. Tables, `meta` & 3-Step Lookup

```quartz
-- `meta` defines a metatable: methods, `@` hooks, callable attachment, and nominal type
meta Point = def
  fun norm self = self.x * self.x + self.y * self.y
  fun @str self = "(" .. self.x .. "," .. self.y .. ")"
end

-- Attach `Point` by calling it on a table (or `grow`); `.name` ≡ `name = name`, `..base` spreads
let p = Point [x = 3.0, y = 4.0]
let x, y = 3.0, 4.0
let q = Point [.x, .y]            -- ≡ Point [x = x, y = y]
def Pair = .x, .y end             -- `.name` also works in `def` tables
let r = [..p, x = 5.0]            -- spreads `p` (preserves `p`'s metatable; explicit fields win)

-- 3-step lookup on `p.k` / `p["k"]`:
--   1. own field of `p` (`p.x` -> 3.0)
--   2. own non-`@` entry of `Point` (`p:norm` -> `Point.norm(p)`, zero `@get` boilerplate!)
--   3. fallback `Point@get` (`fun @get(self, key)` or `@get = delegate_table`)
let n = p:norm
print (p is Point)                -- true (nominal check; or delegates to `Point@check` if defined)
print (meta.of p == Point)        -- true (`meta.clear x` / `meta nil x` strips a metatable)
```

Unescaped, unmutated tables (`let cfg = def a = 4; b = 6; mul = fun(x, y) do x * y end end`, as well as unescaped `Point [...]` instances) are **virtualized (`SYM_V`)** during Transition 1: static fields and `is Point` checks fold directly even when other fields are dynamic, and pure non-escaping tables emit zero `NEWOBJ`/`SETF` instructions. In Transition 2 (LBBV), short-lived non-escaping tables (`<= 8` fields, including `meta` instances such as `@io.Ok`/`@io.Err` and stateless iterators) are also virtualized as `VK_OBJ` `VObj`s with zero heap allocation.

---

## 7. Control Flow, Multi-Return & Unified `for`

### `if` and Pure 0-Value Termination
```quartz
let m = if a > b then a else b end
if cond then do_work () end   -- missing `else` yields 0 values (NOT nil)

-- Chained `else if` (same line, no newline between `else` and `if`) shares one `end`:
let sign = if x < 0 then -1
else if x == 0 then 0
else 1
end

-- `else` followed by a newline starts a normal `else` block (nested `if` has its own `end`):
if a then
  do_a ()
else
  if b then do_b () end
  do_rest ()
end
```
An empty branch produces **0 values** (distinct from `nil`, which is 1 value). Returning 0 values from a `for` body terminates the loop cleanly — there is no `break` keyword.

### Multiple Return Values (`0..8`)
```quartz
fun divmod(a, b) do
  let q = int (a / dbl b)
  q, a - q * b                -- bare comma returns 2 values
end
let q, r = divmod(17, 5)
```

### Unified `for`
```quartz
-- 1. While loop
var i = 0
for i < 10:
  i = i + 1
end

-- 2. Stateful loop (body returns next state values; 0 values stops)
let total = for i = 0, acc = 0:
  if i < 10 then i + 1, acc + i end
end

-- 3. Iterator loop (`in` calls @iter; works on closures, tables with @iter, and grows)
for x in [10, 20, 30]:
  print x
end

-- 4. Stateful iterator fold
let sum = for acc = 0, x in [1, 2, 3, 4]:
  acc + x
end
```

---

## 8. `grow` & Strings

`grow` is QuartzVM's auto-specializing flat contiguous buffer (`u8` / `i32` / `f64` / `val`):

```quartz
let xs = [1, 2, 3]            -- grow(i32) literal
let ys = grow.f64 16          -- typed pre-sized grow (grow.u8 / grow.i32 / grow.f64 / grow.val)
let empty = grow ()           -- empty auto-specializing grow
xs:push 4                     -- push (JIT-tiling fast path; also `grow.push(xs, 4)`)
xs[0] = xs[1] + xs.len        -- 0-based index read/write & .len

let s = "hello" .. " " .. "quartz"   -- strings are grow(u8) stamped with `string` (`string (grow.u8 0)`)
s:push 33                            -- mutable: appends '!'
s:clear ()                           -- resets len to 0 in place (JIT-inlined `UOP_GROW_CLEAR_U8`)

let buf = string:new                 -- mutable string/byte builder (`string:new`, `string:new cap`)
buf:put "hi "; buf:byte 65           -- appends string / byte (JIT-devirtualized inline fast path)
buf:slice s 0 5                      -- curried slice append (`src off len`)
print (s:sub 0 5)                    -- "hello" (curried slice; `s:tail 6` for suffix)
print (s:find "quartz")              -- 13 (`s:find_from pos pat`, `s:replace pat rep`)
```

Built-in OS namespaces and string surfaces are provided by the resident L1 prelude ([`vm/prelude/prelude.qz`](../../vm/prelude/prelude.qz), see [`vm/prelude/BOUNDARY.md`](../../vm/prelude/BOUNDARY.md)) over thin C `@core` leaves, using curried low-arity signatures and returning a pure-Quartz `Result` union (`@io.Ok v` / `@io.Err msg`):
- `@io`: `open path mode`, `popen cmd mode`, `exec cmd`, `read_file path`, `write_file path data`, `eprint msg`, `stdin`/`stdout`/`stderr`, `File` streams (`for line in f`, `lines`, `chunks`, `bytes`, `seek_from whence off`, `close` — using stateless virtualizable `Iter` tables safe to interleave concurrently on one handle)
- `@fs`: `stat path`, `exists path`, `remove path`, `rename old new`, `mkdir path`, `listdir path`
- `@sys`: `args`, `env name`, `cwd ()`, `clock ()`, `pid ()`, `exit [code]`
- `lib/io` & `lib/str`: `io.with_file`, `io.with_pipe`, lazy `@iter` `Stream` combinators (`stream(src):map ...:filter ...:take n`), and `strings` (`split`, `join`, `trim`, `build`).

---

## 9. First-Class Types, Progressive Typing, `type` & `union`

Built-in types & metatable words live in the global namespace (shadowable by `let`/`var`):
`int`, `dbl`, `bool`, `str`, `table`, `ptr` (alias of `table`), `val`, `void`, `cptr`, `grow`, `actor`, `extern`, `union`, `string`, `meta`, `type` (plus `@fn` / `@.fn` and `@.nil` on `@`).

```quartz
-- Callable constructors (int/dbl compile directly to 1-instruction F2I/I2F tiles!)
let n = int 3.9               -- 3
let d = dbl 42                -- 42.0
let s = str 123               -- "123"

-- Type predicates & progressive annotations
print (n is int)              -- true
let Vec2 = [x = dbl, y = dbl] -- structural record type
fun dot(a: Vec2, b: Vec2): dbl do a.x * b.x + a.y * b.y end

-- `type`: same `@named` word as `meta` for declaring runtime-sealed (`OF_SEALED`, immutable/unshadowable) nominal & checked types
-- (`meta` stays open and mutable; `type` defaults to fast nominal `meta.of v == T`; if `@check` is defined, runs it on `T [...]` construction too!)
type Positive = def
  fun @check(self, v) = v is int and v > 0
end
type Point [x = dbl, y = dbl] = def
  fun norm2(self: Point): dbl = self.x * self.x + self.y * self.y
end
type Node [val = int, next = type.opt type.self] = def
  fun new(cls, v: int, nxt: type.opt Node): Node = cls [val = v, next = nxt] end
end
let p: Positive = 7
let pt = Point [x = 3.0, y = 4.0]
print (Positive is type)      -- true (`is type` matches primitive types, unions, `meta`, `type`, `type.opt`, and tables with `@check`)

-- Generic / parameterized type constructors via `T: type`
fun Option(T: type): type = type [
  @check = fun (self, v) do v == nil or v is T end
]
let OptInt = Option int
let ok1: OptInt = 42
let ok2: OptInt = nil

-- Tagged unions & switching via application (zero switch bytecodes; fully JIT-inlined!)
union Shape = [Circle = dbl, Rect = [dbl, dbl], Empty = void]
let c = Shape.Circle 5.0
let area = c def
  fun Circle r     = 3.14159 * r * r
  fun Rect(w, h)   = w * h
  fun _ ()         = 0.0
end
```

---

## 10. `meta`, `@` Hooks, `@micro`, `actor` & `extern`

- **`meta`, `type` & `@` hooks:** `meta Name = def … end` (or anonymous `meta spec`) creates open/mutable metatables; `type Name = def … end` (or `type spec`) creates runtime-sealed (`OF_SEALED`), immutable, unshadowable metatables ([`GC.md §2.3`](../architecture/GC.md#23-sealed-type-devirtualization-of_sealed-sa_scan_types)); calling `Name target` attaches it to a `table` or `grow` (enforcing `Name@check(Name, target)` first if `@check` is defined) and returns `target`. `x is type` checks whether `x` is a type (primitive, `union`, `meta`, `type`, or any table with `@check`), enabling checked generic constructors like `fun Option(T: type): type = …`. `meta.of x` returns `x`'s metatable (or `nil`, constant-folding in LBBV alongside `@.arity`); `meta.clear x` (or `meta nil x`) removes it. `x is Name` and `x: Name` check nominal `meta.of x == Name` (compiling to `GUARD_SHAPE` or folding statically in LBBV), or delegate to `Name@check(Name, x)` if `Name` defines `@check` (which LBBV inlines on hot `is` checks). Supported `@` hooks: `@add`, `@sub`, `@mul`, `@div`, `@mod`, `@band`, `@bor`, `@bxor`, `@shl`, `@shr`, `@bnot`, `@lt`, `@le`, `@gt`, `@ge`, `@eq`, `@ne`, `@neg`, `@not`, `@and`, `@or`, `@get`, `@set`, `@call`, `@concat`, `@str`, `@check`, `@iter`, `@named`, plus staging hooks (`§11`). Field/string-key reads follow 3-step lookup: (1) own field of `x`, (2) own non-`@` entry on `meta.of x`, (3) fallback `@get` (`fun @get(self, key)` or `@get = delegate_table`). Constant methods and hooks on constant metatables inline directly into the caller in QuartzVM.
- **`@loadstring`, `@load`, `@loadfile`, `@env` & `lib/staged.qz`:** Lua-style runtime Quartz compilation (`@loadstring(src[, name[, env]])`, `@load(reader_or_str[, name[, env]])`, `@loadfile(path[, env])`) returning 0-arg closures compiled with `sa_pass` (plus Transition-1 PE via `sym_run_chunk` when PE is enabled via `--pe` / `lang_nope == 0`) and QuartzVM's unified LBBV JIT, plus `@env` (`@.env`) exposing the current lexical environment as a table (pass directly as `env` to `@loadstring`/`@load`/`@loadfile`). On top of `@loadstring`, [lib/staged.qz](../../lib/staged.qz) provides first-class staged Quartz (`staged fun`, `staged.text`, `staged.file`, `staged.jit`) from a single hygienic `.qz` emitter — Quartz's macro system in the same language (see [examples/micro_dsl.qz](../../examples/micro_dsl.qz)). Low-level binary `Proto` emission remains available via `@micro` (used by `lib/qasm.qz`).
- **`actor` & `extern`:** concurrent OS-thread actors with isolated Immix heaps and deep-copied `WireVal` message passing, unified with declarative SysV C FFI (`extern libm "libm.so.6" = def hypot = fun (dbl, dbl): dbl end`) whose calls erase to direct unboxed `CALL_SYSV_*` / `CALL_CSTRUCT` machine calls, plus zero-copy `CStructMeta` views and dynamic `GK_CARRAY` struct arrays via [lib/ffi.qz](../../lib/ffi.qz) (including `:push` — `a:push [x = .., y = ..]` lowers inline via `UOP_CARRAY_PUSH_PTR` without allocating the table) (see [examples/actors.qz](../../examples/actors.qz)).

---

## 11. Staging: Code Generators in Ordinary Quartz

A value whose metatable defines staging hooks is **symbolic**: ordinary `if`, `for`, `not`, `and`/`or`,
`let`, `x = e`, `return` and call statements on it call the hooks, so a code generator is written as
plain Quartz and emits code; known values still compute (an `if` on a known value picks its branch at
generation time). Hooks: `@if`, `@while`, `@for` (phases 0 begin, 1 else, 2 end, 3 return), `@not`, `@and`,
`@or`, `@let`, `@assign`, `@discard`, `@sig` — see [SPEC.md §11](../architecture/SPEC.md#11-quartz-language-qz-frontend--staged-metaprogramming) and `tests/t64_lang_staging.qz`:
```quartz
fun body(x, n) =                    -- run with x, n symbolic, this emits C:
  let y = x + 1                     --   int y = (x + 1);
  if y < n then return y end        --   if ((y < n)) { return y; }
  for k in range(0, n) do … end     --   for (int i = 0; i < n; i++) { … }
  y
end
```
A program that defines no hook pays nothing: hooks are fields written literally, and constructs whose
hook name appears nowhere in the program compile as if hooks did not exist.

**Generation-time variables in staged control flow.** A symbolic `if` runs both arms at generation time,
one after the other, and a symbolic loop runs its body once; the generated code decides at run time. So,
as in partial evaluation, each arm starts from the same generation-time state: a plain `var` declared
outside the construct and assigned in it is restored before the `else` arm, and its value must be the same
(identity) in both arms — or, without an `else`, the same as on entry — and unchanged by a loop body.
Otherwise generation stops with an error naming the variable. State that differs at run time is C state,
declared with a type word (`var int r = 0`, whose assignments emit code). The check covers assignments made
directly in the construct, not in functions called from it, and not mutations of tables.

`lib/c.qz` builds C on this ([SPEC.md §11](../architecture/SPEC.md#11-quartz-language-qz-frontend--staged-metaprogramming), [DESIGN.md §11.1](DESIGN.md#111-staged-c-as-a-systems-language-libcqz--libc_arenaqz)):
```quartz
import lib.c
c.unit demo = do
  include std.stdio
  struct Body = [ x = f64, y = f64, vx = f64, vy = f64 ]
  extern printf = variadic (fun (fmt: cstr): int)
  export fun step(b: ptr Body, dt: f64): void =
    b.x = b.x + b.vx * dt                    -- b->x = b->x + b->vx * dt;
    b.y = b.y + b.vy * dt
  end
  static fun fib(n: int): int =
    if n < 2 then return n end
    fib(n - 1) + fib(n - 2)
  end
end
demo:write "build"                           -- build/demo.c
```

## 12. Partial Evaluation, Frontend Adapters & Avoiding Slow Paths

Transition 1 is the **symbolic stack VM** ([SPEC.md §7](../architecture/SPEC.md#7-transition-1-scope-allocation--symbolic-stack-vm-partial-evaluation)): the stack VM's generated symbolic sibling (`ss_*`, from [`vm/gen/semantics.qz`](../../vm/gen/semantics.qz)) walks the plain-lowered wordcode in program order. One rule: **known code runs, unknown code is emitted.**

- **Known values are ordinary `Val`s.** Pure operations whose inputs are all known execute at compile time and emit nothing; unknowns are `SYM_U`, and unescaped compile-time allocations are virtual `SYM_V` records.
- **Reads, writes and calls on known objects run too** — field sets, `grow`s, and closures included. Only when unknown code touches a `SYM_V` object (global store, dynamic key, world effect, escaped return, cyclic self-capture) does PE materialize it (`NEWOBJ`/`SETF` at the escape point, or static `data`/`set.*` in `.qasm`).
- **Branches & loops:** a known branch takes only its arm; an unknown branch emits `JT`/`JF`, explores both arms, and widens differing slots at the join. Known loops unroll; loops with unknown carried state generalize at the header (`Hdr`) and emit one clean loop. Known calls specialize per known-argument tuple (`RF_SPEC`). In Transition 2 (LBBV), `FK_RANGE` symbolic length intervals (`for i < a.len`, `for i < a.len - k`, reverse `for i >= 0`) also elide redundant grow bounds checks (`_NB`) and provably safe `i32` overflow checks (`WADD`/`WSUB`/`WMUL`).
- **World effects** (`print`, I/O, actors/FFI, impure builtins) always stay residual, in order.

### Writing Fast Interpreters & Language Adapters with PE

Because Quartz passes up to `8` parameters directly in `r0..r7` with O(1) proper `TAILCALL` (matching QuartzVM's `preserve_none` register topology), a **frontend/DSL adapter** (e.g. a bytecode VM, Wasm-like stack machine, AST evaluator, or query engine) needs no bespoke compiler backend. Write generic instruction handlers as continuation-passing closures (`op(..., nxt)`):

```quartz
fun while_op(cond_fn, body_fn, after_fn) =
  fun step(st) =
    if cond_fn(st) then body_fn(step)(st) else after_fn(st) end
  end
  step
end

fun op_add(dst, a, b, nxt)  = fun (st) do st[dst] = st[a] + st[b]; nxt(st) end
fun op_addi(dst, a, k, nxt) = fun (st) do st[dst] = st[a] + k;     nxt(st) end
fun op_ret(r)               = fun (st) do st[r] end

let guest = while_op(
  fun (st) do st[0] > 0 end,
  fun (back) do op_add(1, 1, 0, op_addi(0, 0, -1, back)) end,
  op_ret 1
)
-- With `quartz emit` / `--pe`, PE specializes `step` (`step__s1`) against the known
-- handler graph and erases `while_op`, `op_add`, `op_addi`, `op_ret`, and even
-- compile-time stack pointers (`sp`) into one flat `tailcall step__s1` loop.
```

The specialization holds even when unknown calls run first (parsing `@sys.args`, FFI, I/O): `guest` is a `let` global, and unknown code can mutate the object a `let` global holds but never rebind it, so PE keeps the binding. A `var` global is forgotten at every unknown call.

The CLI defaults fit this workflow directly:
- **`quartz run` (PE on, `--pe-budget=8`):** PE burns away semantic adapters and unrolls at most 8 known steps per function; LBBV handles runtime specialization. `--no-pe` skips it.
- **`quartz aot` (PE on, `--pe-budget=8`):** the same residue, compiled with SBBV into a `.qbin` that loads without PE or JIT warm-up.
- **`quartz emit` (PE on, `--pe-budget=8`):** emit the residue as standalone `.qasm` for `qvm`.
- **`quartz check` (`sym_check` on, PE off):** multi-error parsing (`BC_HOLE` recovery), bytecode verification, and symbolic type/flow checking.

### Specialization Hints: `@.freeze` and `@.stable`

Two builtins state immutability or stability facts in plain Quartz so QIR PE and LBBV can fold reads and specialize continuations:

| Builtin | Claim | Effect |
|---|---|---|
| `@.freeze x` | `x` (a `grow`, string, or table) never changes | Writes trap from then on; constant-index reads, `.len`, and fields of `x` (including closures in a frozen dispatch table) fold to constants |
| `@.stable x` | `x` rarely changes; returns `x` | Guarded once per value via `GuardTree(GT_VAL)`, then a constant in the specialized code; a wrong guess costs a guard miss, never correctness |

To metatrace a bytecode interpreter or state machine automatically without annotations, thread each instruction into a small tail-calling closure stored in a `@.freeze` `jump` table — QIR PE closure-cycle fusion and loop-carried grow promotion collapse hot cycles into pure register loops:

```quartz
fun compile_threaded(code: grow.i32) =
  let n = int (code.len / 4)
  let jump = grow n
  var i = 0
  for i < n do
    let op = code[i * 4]; let a = code[i * 4 + 1]; let b = code[i * 4 + 2]; let c = code[i * 4 + 3]
    let nxt = i + 1
    if op == OP_ADD then jump[i] = fun (r: grow.i32) do r[a] = r[b] + r[c]; jump[nxt](r) end
    else jump[i] = fun (r: grow.i32) do r[a] end end
    i = i + 1
  end
  @.freeze jump
  jump[0]
end
```

See [VM_GUIDE.md](../guides/VM_GUIDE.md) and [tests/t173_tailcall_metatrace.qz](../../tests/t173_tailcall_metatrace.qz) for complete examples (including the WebAssembly VM in [lib/wasm.qz](../../lib/wasm.qz)).

### Slow-Path Traps to Avoid

1. **Flat `for` dispatch loops over a mutable `pc` (`let ins = prog[pc]; pc = ins.b`):**
   - At a `for` header with dynamic jumps, Transition-1 generalizes varying loop-carried slots (`pc` → `SYM_U`) so `prog[pc]` indexing and `op == ...` branches remain residual. Thread guest instructions as tail-calling closures in a `@.freeze` `jump` table (above) so QIR PE fuses hot cycles automatically, or use continuation-threaded combinators (`op(..., nxt)` + `while_op`) when control flow is known at compile time (`--pe`/`emit`).
2. **Cyclic self-capturing closures or mutable jump globals (`var loop_fn = nil`):**
   - Passing `loop` unconditionally into a combinator *inside `loop`'s own body* (`fun loop(s) = step(loop)(s)`) builds a cyclic self-upvalue closure (`set.upv _k i _k`), forcing PE to materialize the closure at runtime instead of specializing its body. Put the branch/guard inside `step` (`if cond_fn(...) then body_fn(step)(...) else after_fn(...) end`) as in `while_op` above, and avoid `var` globals on hot jump targets (`LOAD_GLOBAL_MUT` defeats constant/closure tracking in LBBV).
3. **Widening typed buffers with `SYM_U` (`[SYM_U, 0]`):**
   - Pushing an unknown runtime value into an initially unspecialized `grow` literal during PE widens its element kind to `grow val` (boxed slots). Use `grow.i32` / `grow.f64` / `grow.u8` (or a `[0, 0, ...]` literal initialized with known defaults before storing dynamic runtime inputs) so LBBV keeps emitting unboxed `GROW_GET_I32`/`GROW_SET_I32`/`GROW_GET_F64`.
4. **String-key indexing (`st["r0"]`) on hot VM state tables:**
   - Dynamic string subscripting on tables (`t[k]`) goes through generic `GETI`/`SETI` table lookup rather than cached field offsets (`t.r0`) or integer-indexed `grow` (`st[0]`). Store VM state in scalar parameters (`r0..r7` when fixed), `.field` table accesses, or `grow.i32`/`grow.f64`.
5. **Unlimited compile-time unrolling on huge constant bounds (`--pe-budget`):**
   - `run`, `aot` and `emit` all default to `--pe-budget=8`, which unrolls at most 8 steps per function. `--pe-budget=-1` executes fully known loops at compile time, however long: a `for i < 250000` with a known bound becomes 250,000 inlined copies. Feed unknown inputs via `@.args`/`@sys.args`/I/O, or pass `--pe-budget=N` explicitly. Known recursion inlines until the compiler's native stack slice runs low (about 180 nested calls), then becomes residual calls; tail-calling continuation chains do not nest and are unaffected.
   - **Always verify the residue:** `quartz emit file.qz` shows immediately whether your combinators collapsed into a clean `step__s1` loop (`tailcall step__s1`) or leaked residual `clo` / `tailcall_s` dispatches, and `quartz --stats --time` confirms LBBV version/stub counts.
