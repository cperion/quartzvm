# tree-sitter-quartz

Tree-sitter grammar and queries for Quartz (`.qz`): highlighting, folds, indentation, locals, C injections.

```sh
editors/tree-sitter-quartz/install-nvim.sh     # Neovim ≥ 0.11: parser + queries + ftdetect/ftplugin into ~/.local/share/nvim/site
```

This leaves the user's config alone. The parser is built into the site directory, and the queries,
`ftdetect/quartz.lua` (`.qz` → `quartz`) and `ftplugin/quartz.lua` are symlinks back here. The ftplugin
calls `vim.treesitter.start()` and sets tree-sitter folding, `commentstring`, and nvim-treesitter's
`indentexpr` when that plugin is installed. Edit a query and reopen the file to see the change. Edit
`grammar.js` or `src/scanner.c` and rerun the script.

## How the tree reads Quartz

The grammar follows the compiler's own reading, so it stays almost unambiguous. It declares seven small
GLR conflicts (note: `grammar.js` and `test/corpus/04_if_chains.txt` still parse `else if` as an `inline_body` requiring one `end` per branch, pending update to match the compiler's same-line single-`end` `else if`):

- **Statements with `=` are assignments.** The left side parses as an expression. A word declaration
  `struct Block = [ … ]` (`<word> <name> <args…> = <expr>`) is an assignment whose left side is the
  application `struct Block`: the function is the word, the first argument is the name.
- **Decorators are applications.** `export fun run(…) = …` applies `export` to a `function_definition`.
- **`let` / `var`** take names, or an application whose first argument is the name: `var int pc = 0`,
  `let (arr cstr 3) names = …`.
- **`fun name stages = …`** is a `function_definition`. `fun x do … end` is an `anonymous_function`.
  `fun (T, T): R` is a `signature`. `do(x) e` is a `lambda`, and `do … end` is a `block`.
- **Bodies.** A `body` opens on its own line (`then ⏎`, `do ⏎`, `: ⏎`, `= ⏎`). An `inline_body`
  continues its opener's line (`then x`, `else if …`).
- **Loop headers** (`for c do`, `for x in e:`, `for i = 0:`) use a separate condition grammar whose
  applications take no block arguments: the block belongs to the loop.

The external scanner (`src/scanner.c`) handles the whitespace-sensitive tokens:

- statement-separating line ends
- a `:` that ends its line (block colon)
- `f -1` / `f ~1` (a unary negative / bitwise-NOT argument)
- `endall`: zero-width `end`s for every block it closes; the word itself is an extra
- Lua-style long strings `[[…]]` / `[=[…]=]` (`LONG_OPEN`, `LONG_CONTENT`, `LONG_CLOSE`)

## Highlighting

`queries/highlights.scm` colours names by role:

| What | Capture |
|---|---|
| name bound by `fun f`, `let x`, `struct Block`, `[k = v]`, parameters | `@function`, `@variable`, `@type.definition`, `@property`, `@variable.parameter` |
| the word in a word declaration (`c.unit`, `Decl`, `extern`) | `@function.macro` |
| `struct` / `union` / `enum` / `type`, `define`, `label` | `@keyword.type` / `@keyword.directive`; their names are `@type.definition` / `@constant` / `@label` |
| the word in `let u32 n` / `var VM vm` | `@type` |
| decorators (`export`, `static`, `inline`, `aligned(16)` …) | `@attribute` |
| meta slots `@get` `@str` `@named` …, meta root `@` / `@.io` | `@attribute.builtin`, `@module.builtin` |
| types after `:`, in signatures, Capitalized names | `@type`; the C DSL's types (`i64`, `ptr`, `cstr` …) `@type.builtin` |
| `o:m`, `f(x)`, `f x` | `@function.method.call`, `@function.call` |

`injections.scm` highlights the strings in `raw.stmt "…"`, `raw.decl`, `raw.type`, `raw.<fn>(…, "…")`, `raw.expr(t, "…")`
and `lit(t, "…")` as C, the string in `asm "…"` as assembly, and `(comment)` nodes as `comment`.

`indents.scm` indents `body` nodes, not their containers. Neovim counts one indent per row, so the
nested bodies in legacy double-`end` `else if c then` formatting count once and the chain stays flat.

## Tests

```sh
cd editors/tree-sitter-quartz && tree-sitter generate && tree-sitter test
for f in lib/*.qz examples/*.qz vm/*/*.qz tests/*.qz; do tree-sitter parse -q -p editors/tree-sitter-quartz "$f"; done   # from the repo root
```
