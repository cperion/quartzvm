# `lib/tui.qz` — Design

A small library for full-screen terminal tools, built on [DESIGN.md](../language/DESIGN.md)'s process (`lib/tui.qz`, `examples/top.qz`, `tests/tui/test_tui.sh`).

## 0. Frame

**The job.** Write interactive full-screen tools (a system monitor, a file browser, a REPL front end) in plain
Quartz, in a few dozen lines each, that start instantly as a `.qbin` and redraw without flicker.

**Concrete cases.**
- A monitor shows CPU bars, memory, and a process list; `j`/`k` move the selection, `s` changes the sort, `q` quits.
  It refreshes once per second and on every key.
- The terminal is resized: the next frame lays out for the new size.

**What must not happen.**
- The terminal is left in raw mode, on the alternate screen, or with the cursor hidden. This holds on normal exit,
  on non-local `return`, on nested `@.scope`/`@.return_to`, and on Ctrl-C (note: QuartzVM's `vm_error` / `@.error`
  currently aborts via `exit(1)` directly without unwinding `defer` frames).
- The whole screen is rewritten every frame (flicker, slow over SSH).
- An escape sequence split across two `read`s is decoded as separate keys.
- A wide character (CJK, emoji) or a multi-codepoint character (`é` as `e` + combining accent, a family emoji
  joined with zero-width joiners) is cut in half, drawn twice, or shifts the rest of its row.

**Out of scope for v1.** Mouse, 24-bit color, Windows, bidirectional text.

## 1. Names and values

| Name | Representation | Why |
|---|---|---|
| `Style` | one `int`: fg (9 bits w/ flag), bg (9 bits w/ flag), attributes (bold, dim, underline, reverse) | compares in one instruction in the diff |
| `StyleWord` | `meta` value `[bits]` with `@call` & `@bor` | composes style words (`bold green "hi"`, `bold green: ... end`) without parens |
| `Screen` | `w`, `h`, two pairs of typed buffers (`cells` and `styles`, both `grow.i32`, front and back), `focus`, cursor (`cx`, `cy`), and a cluster table | flat, unboxed, the diff is a plain loop |
| cell | one `i32` (§1.1) | every cell, wide or multi-codepoint, compares as one integer |
| `Rect` | `[x, y, w, h]` | plain table; virtual when it does not escape |
| `Key` | `union` (below) | one keypress; the input every component handles |
| component | a table: one handler per `Key` variant, plus `draw = do ... end` | the unit of a UI: its state, its keys, its look |
| a component's output | its own `union`, checked at creation with `handlers U` | the component's whole interface |
| `UI` | one module-level opened-block vocabulary (`[x, y, w, h, active, rows, cols, box, show, bold, green, ...]`) backed by `CTX` | zero per-frame `Ui` allocations; scoped cleanly by `defer` |

```quartz
union Key = def
  Char = int       -- a printable codepoint
  Ctrl = int       -- Ctrl+letter, as the letter's code
  Up = void; Down = void; Left = void; Right = void
  Home = void; End = void; Delete = void; PgUp = void; PgDn = void
  Enter = void; Esc = void; Backspace = void; Tab = void
end
```

There is no general event type. Resizes need no event (every frame lays out from the current size) and the timer
is a continuation `run` calls (§2). Inside `draw = do ... end`, styles are composable `StyleWord` values
(`bold`, `dim`, `underline`, `rev`, `plain`, `black..white`, `bright_black..bright_white`, `on_black..on_white`),
while dynamic styles can use packed `Style` bitmasks (`Style.fg Color.green`, `Style.bold`, `s1 | s2`) via `style`.

### 1.1 Characters: one `i32` per cell

The terminal works in columns; text arrives as UTF-8 bytes. A **character** here is a grapheme cluster: a base
codepoint plus any codepoints that draw on top of it or join it (combining marks, variation selectors, zero-width
joiner sequences). Its **width** is 0, 1, or 2 columns.

| Cell value | Meaning |
|---|---|
| `>= 0` | a single-codepoint character, the value is the codepoint |
| `-1` | continuation: the right half of the wide character to its left |
| `<= -2` | a multi-codepoint character: entry `-2 - v` in the screen's cluster table |

- **The cluster table** is a `grow` of strings plus a string-to-index map, owned by the screen and shared by front
  and back, so the same cluster has the same id in both frames and the diff still compares integers. It is cleared
  when it grows past a bound, and the next frame redraws everything.
- **Segmentation** (`next_char s i`) decodes UTF-8 and returns the character's end, its cell value, and its width.
  A base codepoint absorbs following combining marks (U+0300–U+036F and the other combining blocks), variation
  selectors (U+FE00–U+FE0F), skin-tone modifiers, and `U+200D` + the next codepoint. This is a practical subset of
  Unicode's grapheme rules, not all of UAX #29.
- **Width** (`width_of cp`) is a table of ranges: 2 for East Asian Wide and Fullwidth and for emoji presentation,
  0 for combining and zero-width codepoints, 1 otherwise. A cluster takes its base's width, or 2 if it contains an
  emoji presentation selector (U+FE0F).
- **Writing a wide character** puts its value in the first cell and `-1` in the second. It is drawn only if both
  cells are inside the clip; otherwise the visible cell gets a space. Overwriting either half of a wide character
  turns the other half into a space, so no half character ever reaches the terminal.
- **The diff** skips `-1` cells (the terminal fills them when it draws the wide character) and writes a cluster's
  string from the table. After any cell whose width the terminal might disagree with (emoji, clusters), the diff
  repositions the cursor explicitly instead of trusting it advanced by the expected width.
- **Input:** the decoder also assembles multi-byte UTF-8, so `Char` carries a full codepoint. Pasted text with
  clusters arrives as several `Char` keys; an `Input` field groups them with the same cluster segmentation when drawing.

Terminals disagree on some emoji widths; the explicit cursor moves keep one disagreement from shifting the rest
of the row, at the cost of a few bytes per such cell.

### 1.2 Components are continuations

In Quartz a union value applied to a handler table calls the handler for its variant: a union *is* continuation
passing (DESIGN.md §10). The whole component model follows from that:

- **Input is union application.** A component is a handler table for `Key`, so delivering a keypress is `key focus`.
  Nothing routes events through a tree.
- **A component's output is a union**, declared next to its factory. The parent passes a handler table for it when
  it creates the child: that table holds the parent's continuations, and passing it is the wiring. The library
  provides `handlers U` (a `@check` type that checks every variant of `U` is present), so a factory annotating
  `out: handlers ListOut` catches missing variants at creation time via Quartz's `: T` contract rather than when
  the variant later fires. The child emits by applying a value of its union to `out`.
- **Every handler returns the next focus:** the component table that receives the next key, or nothing to keep the
  current one (`run` updates focus only when a `table` is returned, so a stray value from an assignment or count
  cannot corrupt focus). Focus lives once on `Screen`; at rest the program is waiting in it.
- **Bubbling is a variant, not a protocol.** A child that does not use a key hands it on through a variant like
  `Other = Key`, and the parent's continuation decides what it means. `..Keys.forward ListOut.Other out` forwards
  every unhandled key variant automatically so parent bindings like `Tab` or `PgUp` are never swallowed.
- **Modes are continuations too.** An editor's normal mode returns its insert-mode table on `i`, and the insert table
  returns the normal one on `Esc`. No mode field, no `if mode == …`. Every mode table spreads the component's base
  and carries `owner = base`, so the component keeps one identity whichever mode holds focus.
- **The parent owns its children**: it keeps them in its own table, lays them out inside `draw = do ... end` using
  `rows` / `cols` / `box` / `show child`, and is the only one holding their continuations.

A curried factory builds a component from private state and its parent's continuations:

```quartz
union ListOut = def
  Picked = int     -- Enter on row i
  Other  = Key     -- any key the list does not use
end

fun List(items)(out: handlers ListOut) =
  let st = [items = items, sel = 0, top = 0, page = 10]
  def
    ..Keys.forward ListOut.Other out  -- forward unused keys cleanly; modal widgets use ..Keys.ignore
    fun Up()    = if st.sel > 0 then st.sel = st.sel - 1 end; nil
    fun Down()  = if st.sel + 1 < st.items.len then st.sel = st.sel + 1 end; nil
    fun Enter() = if st.items.len > 0 then return (ListOut.Picked st.sel) out end; nil
    fun set(self, xs) = st.items = xs; if st.sel >= xs.len then st.sel = 0 end; nil
    draw = do … end                  -- uses `w`, `h`, `active`, `style`, `fill_row`, `put`
  end
end
```

`Keys.ignore` is a companion vocabulary whose handlers all return nothing; modal dialogs spread it when they want
to trap unused keys, while normal components spread `Keys.forward`.

## 2. Activities & Draw Vocabulary

| Activity | Kind | Setup | Completion |
|---|---|---|---|
| `with_terminal: … end` | scoped resource | raw mode, alternate screen, hidden cursor | `defer` restores all three, in reverse |
| `with_terminal_on term: … end` | scoped resource | custom/fake `Term` `enter ()` | `defer term.leave ()` |
| `frame scr:` … `end` | working copy | clear back buffer, enter full-screen `UI` context | diff back against front, one `write`, swap |
| `run factory` / `run_on term factory` | engine | `with_terminal`; wires `app` (`Quit` / `app:quit`) and builds root | loop: resize check, draw, read a key, update focus if a `table` is returned |

```quartz
union App = def
  Quit = void
end
```

`run` builds the root with `factory app`, where `app` handles both `app:quit` and `(App.Quit ()) app`. It starts
with focus on `root.focus` (or `root`), calls `root.tick ()` every `root.every_ms` milliseconds without a key,
and stops when the root quits or Ctrl-C arrives.

```mermaid
sequenceDiagram
    participant Run as tui.run
    participant List as focused List
    participant Top as Top's continuations
    Run->>Run: draw root (frame scr (root.draw), one write)
    Run->>List: key Char q
    List->>Top: (ListOut.Other (Key.Char q)) out
    Top->>Run: app:quit
    Note over Run: running = false; defer restores the terminal
    Run->>List: key Down (another run)
    List-->>Run: nothing returned: focus stays on List
```

Drawing uses an opened block `draw = do ... end` whose parameter's fields (`UI`) are in scope directly — zero
manual rect plumbing and zero per-frame `Ui` allocations. Nested blocks push clip/slot state onto `CTX` and
restore it cleanly via `defer`.

| `UI` Word | Slot behavior | Does |
|---|---|---|
| `rows specs:` … `end` | claims 1 slot, splits vertically (`0` = flex) | pushes row slots; children claim slots in order |
| `cols specs:` … `end` | claims 1 slot, splits horizontally (`0` = flex) | pushes column slots; children claim slots in order |
| `box title:` … `end` | claims 1 slot | draws border + title in current style; runs block clipped to interior |
| `border:` … `end` | claims 1 slot | draws an untitled border; runs block clipped to interior |
| `pad n:` … `end` | claims 1 slot | shrinks region by `n` on all 4 sides (`slots = nil`) |
| `show child` | claims 1 slot | runs `child.draw UI` with `active = ((scr.focus.owner or scr.focus) == child)` |
| `text s` | claims 1 slot | writes `s` at `(0, 0)` of the slot |
| `bar ratio` | claims 1 slot | draws a horizontal gauge (`0.0..1.0`) across the slot |
| `fill ch` | claims 1 slot | fills the slot with `ch` |
| `put x y s` | coordinate (no slot) | writes `s` at `(x, y)` inside the current region |
| `fill_row y ch` | coordinate (no slot) | fills row `y` across `0..w` |
| `fill_rect x y rw rh ch` | coordinate (no slot) | fills a clipped rectangle inside the current region |
| `bar_at x y bw ratio` | coordinate (no slot) | draws a width-`bw` gauge at `(x, y)` |
| `at dx dy:` … `end` | coordinate (no slot) | enters offset sub-region clipped to parent |
| `sub dx dy rw rh:` … `end` | coordinate (no slot) | enters sized sub-region clipped to parent |
| `cursor x y` | coordinate (no slot) | places and shows hardware cursor when `active` |
| `w`, `h`, `x`, `y`, `active` | live state fields | current clipped region dimensions and focus status |
| `style mask:` … `end` | scopes style (no slot) | merges a `Style` int or `StyleWord` for the block |
| `bold green "LIVE"` / `dim:` … `end` | text claims 1 slot; block keeps slots | composable `StyleWord` values via `@call` and `@bor` (fg/bg override cleanly; `plain` resets) |

The library ships curried built-in components written in the exact same style: `List items out` (`selected`, `items`,
`set`) and `Input out` (`text`, `set`, output `Submit = str` / `Cancel = void` / `Other = Key`).

Layout helpers `split_rows r [3, 0, 1]` and `split_cols r [20, 0]` remain exported for direct rect math.

## 3. States

State lives in components, each owning its own. A component's transitions are its `Key` handlers, and a mode
change is returning a different handler table (§1.2). The library itself owns one small state machine, the input
decoder:

```mermaid
stateDiagram-v2
    [*] --> Ground
    Ground --> Ground : ASCII or control byte / emit
    Ground --> Utf8 : UTF-8 lead byte
    Utf8 --> Utf8 : continuation byte, more expected
    Utf8 --> Ground : last continuation byte / emit Char
    Ground --> Escape : ESC
    Escape --> CSI : [
    Escape --> Ground : other byte / emit Esc, then the byte
    Escape --> Ground : timeout / emit Esc
    CSI --> CSI : parameter byte
    CSI --> Ground : final byte / emit arrow or ignore
```

It is a pure curried function `decode state bytes` -> `[ state, keys ]`. The pending state survives between
`read`s, so a sequence split across reads still decodes as one key. A lone `ESC` is only emitted once the next read
times out (`decode_timeout state`).

## 4. Edges and staging

```mermaid
flowchart LR
    subgraph Edge["Edge: libc through extern"]
        tc[tcgetattr / tcsetattr] --- io[read / write / poll] --- sz[ioctl TIOCGWINSZ]
    end
    subgraph Core["Pure core"]
        dec[decode bytes -> keys] --- drw[draw vocab -> back buffer] --- dif[diff -> escape bytes]
    end
    App[components: Key handlers, draw = do..end, output unions] --> Core
    Core --> Edge
```

- **The edge is one vocabulary, `Term`**, with `enter`, `leave`, `size`, `read_input timeout_ms`, and `write`. The
  real one calls libc through `extern`: `tcgetattr`/`tcsetattr` for raw mode, `ioctl` (`TIOCGWINSZ`) for the size,
  `poll` + `read` for input with a timeout, `write` for output. Tests pass a fake `Term` that records writes and
  replays scripted input (DESIGN.md §7, "swap backends").
- **Raw mode through `termios`.** `enter` saves the user's settings with `tcgetattr`, clears echo, canonical mode,
  and signal keys on a copy, and applies it; `leave` reapplies the saved copy exactly. `termios`, `winsize`, and
  `pollfd` are declared via `@actor.c_def_struct` directly (rather than `import lib.ffi`, keeping `lib/c.qz` staging
  hooks out of user TUI programs). No shell is spawned (`stty` would fork twice per run and reset to its own defaults).
- **Output is one `write` per frame.** The diff appends escape sequences into one `string` buffer: move the cursor
  only when the next changed cell is not adjacent, and emit a style change only when the style differs. At frame
  start `screen` resets the hardware cursor to hidden (`cx = -1`); if the active `Input` set `cursor x y`, the diff
  places and shows the terminal cursor at `(cx, cy)` after writing changed cells, and hides it otherwise.
- **Resize** is detected by asking the size before each frame, not with a `SIGWINCH` handler: no signals, no
  event; the next frame lays out for the new size.
- **Ctrl-C** arrives as `Ctrl 99` in raw mode (no signal). `run` checks for it before applying a key to the focus
  and quits, so no component can swallow it and teardown always runs.
- **PE and JIT.** A key applied to a component is a call through a handler table, and an emitted output is a
  union value applied at once to the parent's table: both are small and short-lived, so they stay virtual and the
  handlers inline. `UI` is a single module-level vocabulary table (`enter_rect` / `defer restore_rect` uses 7 primitive
  arguments in registers, avoiding per-frame `Ui` allocations). The diff is a plain loop over `grow.i32` buffers,
  the shape LBBV compiles best (DESIGN.md §11.2).

## 5. Thin slice

The slice is the monitor, as [examples/top.qz](../../examples/top.qz): a root that owns one `List` and wires its output.

```quartz
import lib.tui
let ..tui

fun Top app =
  let cpu_prev = [ total = 0, idle = 0 ]
  let cpu = [ ratio = sample_cpu cpu_prev ]
  let items = read_procs ()
  let procs = List items def
    fun Picked i = nil                                   -- no detail view yet: keep focus
    fun Other k = k def
      ..Keys.ignore
      fun Char c = if c == "q"[0] then app:quit end
    end
  end
  def
    focus    = procs
    every_ms = 1000
    fun tick () =
      cpu.ratio = sample_cpu cpu_prev
      let next = read_procs ()
      procs:set next
    end
    draw = do
      rows [3, 0, 1]:
        box "cpu":
          green do bar cpu.ratio end
        end
        show procs
        dim "j/k move  q quit"
      end
    end
  end
end

run Top
```

The root never sees keys: focus starts on `procs`, and the only keys that reach `Top` are the ones `List` hands on
through `Other`, already decided by `List` to be someone else's.

## 6. Verification

- **Pure core, no terminal:** `decode` on byte strings (arrows, split sequences, lone `ESC`, UTF-8 split across
  reads); `diff` on two small screens produces exactly the expected escape bytes; `rows`/`cols`/`box`/`pad`/`sub`/`at`
  slot claiming, clipping, and early-`return` `defer` restoration; `StyleWord` composition, fg/bg override, and `plain`
  reset.
- **Characters:** `next_char` on `é` written both ways, a CJK string, a ZWJ family emoji, and a flag; a wide
  character clipped at a region edge becomes a space; overwriting half of one leaves no half on screen.
- **Teardown:** with the fake `Term`, normal exit, non-local `return`, nested `@.scope`/`@.return_to`, and Ctrl-C
  inside `run_on` all produce `leave`. (Note: QuartzVM `vm_error` / `@.error` exits directly with status `1` without
  unwinding `defer` frames.)
- **Components alone:** create a component with a recording table as its parent, apply a script of keys, check what
  was emitted, which component holds focus (mode switches keep `active` through `owner`), unused keys forward via
  `Keys.forward`, and active components place `cursor x y` on a small in-memory screen.
- **Wiring:** creating a component with a parent table missing one output variant fails at creation via `handlers U`.
- **Residue & LBBV:** `quartz emit examples/top.qz` shows `define diff` and `grow.get.s`; `--stats` runs the frame/diff
  loop with zero generic fallbacks.

## Decisions

1. **Raw mode:** `termios` via `@actor.c_def_struct` + `extern libc nil` (§4), not `stty` or `lib/ffi`.
2. **Components are continuations** (§1.2): keys are a union applied to the focused component, outputs are a
   union applied to the parent's wired table, handlers return the next focus. No event type, no bubbling protocol.
3. **Zero-alloc opened draw vocabulary** (§2): `draw = do ... end` receives one module-level `UI` vocabulary backed by
   `CTX` + `defer`, with curried combinators and composable `@call` style words so layout, styling, and wiring need
   no parenthesized builder calls.
4. **Characters:** wide and multi-codepoint characters are in v1 (§1.1). Segmentation is a practical subset of
   UAX #29; extending it changes `next_char` only, never the cell layout.
