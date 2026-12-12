#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

trap 'rm -f /tmp/test_tui_*' EXIT

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

echo "=== 1. Check, AOT & Residue Emit ==="
./quartz check lib/tui.qz && pass || fail "check lib/tui.qz"
./quartz check examples/top.qz && pass || fail "check examples/top.qz"
./quartz aot examples/top.qz -o /tmp/test_tui_top.qbin && pass || fail "aot examples/top.qz"
./quartz emit examples/top.qz > /tmp/test_tui_top.emit
grep -q "define diff" /tmp/test_tui_top.emit && grep -q "grow\.get\.s" /tmp/test_tui_top.emit && pass || fail "emit examples/top.qz missing define diff or grow.get.s"

echo "=== 2. Pure Core: Decoder, Characters, Layout, Styles & Diff ==="
cat > /tmp/test_tui_core.qz <<'EOF'
import lib.tui
let ..tui

fun ensure(ok: bool, msg: str) =
  if not ok then @.error ("TUI TEST FAILED: " .. msg) end
end

fun make_str bytes =
  let b = string:new (bytes.len)
  for by in bytes do b:byte by end
  string b
end

let ESC = make_str [ 27 ]

-- 2a. Decoder: ASCII, Ctrl, Enter, Tab, Backspace, arrows, nav keys
let d0 = decoder_new ()
let r0 = decode d0 (make_str [ 97, 3, 13, 9, 127 ])
ensure(r0.keys.len == 5, "decode basic 5 keys")
let got0 = grow ()
for k in r0.keys do
  k [
    ..Keys.ignore,
    Char      = fun c do got0:push ("Char:" .. str c) end,
    Ctrl      = fun c do got0:push ("Ctrl:" .. str c) end,
    Enter     = fun () do got0:push "Enter" end,
    Tab       = fun () do got0:push "Tab" end,
    Backspace = fun () do got0:push "BS" end
  ]
end
ensure(got0[0] == "Char:97" and got0[1] == "Ctrl:99" and got0[2] == "Enter" and got0[3] == "Tab" and got0[4] == "BS", "basic keys match")

-- Split CSI across 3 reads: ESC then '[' then 'A'
let s1 = decode d0 ESC
ensure(s1.keys.len == 0 and s1.state.mode == 2, "ESC waits in escape mode")
let s2 = decode s1.state "["
ensure(s2.keys.len == 0 and s2.state.mode == 3, "ESC [ enters csi")
let s3 = decode s2.state "A"
ensure(s3.keys.len == 1 and s3.state.mode == 0, "ESC [ A emits Up")
ensure(s3.keys[0] == Key.Up (), "split CSI == Key.Up")

-- CSI nav keys
let s4 = decode d0 (ESC .. "[H" .. ESC .. "[F" .. ESC .. "[3~" .. ESC .. "[5~" .. ESC .. "[6~")
ensure(s4.keys.len == 5, "nav keys count")
ensure(s4.keys[0] == Key.Home () and s4.keys[1] == Key.End () and s4.keys[2] == Key.Delete () and s4.keys[3] == Key.PgUp () and s4.keys[4] == Key.PgDn (), "nav keys exact")

-- Lone ESC on timeout
let ts = decode_timeout s1.state
ensure(ts.keys.len == 1 and ts.keys[0] == Key.Esc () and ts.state.mode == 0, "timeout emits Esc")

-- ESC + 'x' emits Esc then Char 120
let ex = decode d0 (ESC .. "x")
ensure(ex.keys.len == 2 and ex.keys[0] == Key.Esc () and ex.keys[1] == Key.Char 120, "ESC+x emits Esc then Char")

-- UTF-8 split byte-by-byte: é (C3 A9), 中 (E4 B8 AD), 🚀 (F0 9F 9A 80)
let ustr = "é中🚀"
var ust = d0
let ukeys = grow ()
var ui = 0
for ui < ustr.len do
  let ur = decode ust (ustr:sub(ui, 1))
  ust = ur.state
  for k in ur.keys do ukeys:push k end
  ui = ui + 1
end
ensure(ukeys.len == 3, "split utf8 emits 3 Chars")
ensure(ukeys[0] == Key.Char 233 and ukeys[1] == Key.Char 20013 and ukeys[2] == Key.Char 128640, "split utf8 codepoints match")

-- 2b. Characters: precomposed vs decomposed, CJK, ZWJ family emoji, flag
let c_pre = next_char "é" 0
ensure(c_pre.width == 1 and c_pre.cell == 233 and c_pre.next == 2, "precomposed é")

fun mk_decomposed () =
  let b = string:new 4
  b:put "e"
  b:byte 204; b:byte 129    -- U+0301 combining acute accent
  string b
end
let e_dec_s = mk_decomposed ()
let cd = next_char e_dec_s 0
ensure(cd.width == 1 and cd.cell <= -2 and cd.next == 3, "decomposed e + combining acute")

let c_cjk = next_char "中文" 0
ensure(c_cjk.width == 2 and c_cjk.cell == 20013 and c_cjk.next == 3, "CJK width 2")

fun mk_family () =
  let b = string:new 32
  for by in [240,159,145,168, 226,128,141, 240,159,145,169, 226,128,141, 240,159,145,167, 226,128,141, 240,159,145,166] do
    b:byte by
  end
  string b
end
fun mk_flag_fr () =
  let b = string:new 8
  for by in [240,159,135,171, 240,159,135,183] do b:byte by end
  string b
end
let fam_s = mk_family ()
let c_zwj = next_char fam_s 0
ensure(c_zwj.width == 2 and c_zwj.cell <= -2 and c_zwj.next == fam_s.len, "ZWJ family emoji single cluster w=2")

let flag_s = mk_flag_fr ()
let c_flag = next_char flag_s 0
ensure(c_flag.width == 2 and c_flag.cell <= -2 and c_flag.next == flag_s.len, "Flag FR single cluster w=2")

-- 2c. Screen clipping, wide overwrite cleanup, box, and diff via opened `frame scr:`
let scr = Screen 6 3
let _ = diff scr

let _ = frame scr do
  sub 1 0 3 1:
    put 0 0 "ab中"
    put 0 1 "XYZ"
  end
end
ensure(scr.back_cells[1] == 97 and scr.back_cells[2] == 98 and scr.back_cells[3] == 32 and scr.back_cells[4] == 32, "clipped wide char becomes space")
ensure(scr.back_cells[6] == 32 and scr.back_cells[7] == 32, "draw outside clip writes nothing")

-- Overwrite right half of wide char clears left half; overwrite left half clears continuation
let _ = frame scr do put 0 0 "中" end
ensure(scr.back_cells[0] == 20013 and scr.back_cells[1] == -1, "wide char written with -1 continuation")
let _ = frame scr do put 0 0 "中"; put 1 0 "A" end
ensure(scr.back_cells[0] == 32 and scr.back_cells[1] == 65, "overwrite right half clears left half to space")
let _ = frame scr do put 2 0 "文"; put 2 0 "B" end
ensure(scr.back_cells[2] == 66 and scr.back_cells[3] == 32, "overwrite left half clears -1 continuation to space")

-- Diff emits minimal CSI writes; cursor hidden when unset, shown when set
let _ = frame scr do nil end
let bytes1 = frame scr do
  green do put 2 1 "hi" end
end
ensure(bytes1:find (ESC .. "[2;3H") >= 0, "diff moves cursor to row 2 col 3")
ensure(bytes1:find "32m" >= 0 and bytes1:find "hi" >= 0, "diff writes green SGR and text")
ensure(bytes1:find (ESC .. "[?25l") >= 0, "diff hides cursor when unset")

let bytes2 = frame scr do
  green do
    put 2 1 "hi"
    cursor 4 1
  end
end
ensure(bytes2:find (ESC .. "[2;5H") >= 0 and bytes2:find (ESC .. "[?25h") >= 0, "diff positions and shows active cursor")

-- Box draws border, title, and scopes interior w/h
let scr_b = Screen 8 4
let _ = diff scr_b
var bw = -1
var bh = -1
let _ = frame scr_b do
  box "hi":
    bw = w
    bh = h
  end
end
ensure(bw == 6 and bh == 2, "box sets interior w == 6, h == 2")
ensure(scr_b.back_cells[0] == 9484 and scr_b.back_cells[1] == 9472 and scr_b.back_cells[7] == 9488, "box top border")
ensure(scr_b.back_cells[2] == 104 and scr_b.back_cells[3] == 105, "box title hi")
ensure(scr_b.back_cells[8] == 9474 and scr_b.back_cells[15] == 9474, "box side borders")
ensure(scr_b.back_cells[24] == 9492 and scr_b.back_cells[25] == 9472 and scr_b.back_cells[31] == 9496, "box bottom border")

-- 2d. Opened layout slots, StyleWord composition/override/reset, and early return defer restore
let scr_l = Screen 12 6
let _ = diff scr_l
let bytes_s = frame scr_l do
  rows [3, 1, 2]:
    box "top":
      green do bar 0.5 end
    end
    cols [6, 0]:
      pad 0 do bold green "hi" end
      dim:
        plain green "p"
      end
    end
    cols [4, 0]:
      green red "x"
      on_blue white "z"
    end
  end
end
ensure(scr_l.back_cells[13] == 9608 and scr_l.back_cells[17] == 9608 and scr_l.back_cells[18] == 9617, "bar inside box drew 5 filled and shaded")
ensure(scr_l.back_styles[13] == Style.fg Color.green, "green do bar end used fg green")
ensure(scr_l.back_cells[36] == 104 and scr_l.back_cells[37] == 105, "cols left text hi")
ensure(scr_l.back_styles[36] == (Style.bold | Style.fg Color.green), "bold green composes bold + fg green")
ensure(scr_l.back_cells[42] == 112 and scr_l.back_styles[42] == Style.fg Color.green, "plain clears outer dim before green")
ensure(scr_l.back_cells[48] == 120 and scr_l.back_styles[48] == Style.fg Color.red, "green red overrides fg cleanly")
ensure(scr_l.back_cells[52] == 122 and scr_l.back_styles[52] == (Style.fg Color.white | Style.bg Color.blue), "on_blue white sets both fg and bg")
ensure(bytes_s:find ";37;44m" >= 0, "diff emits white fg 37 and blue bg 44")

-- Early return inside nested `box:` + `green:` still restores parent slots & style via `defer`
let scr_r = Screen 10 4
let _ = diff scr_r
let early_comp = def
  draw = do
    fun inner () =
      box "e":
        green do
          put 0 0 "in"
          return nil
        end
      end
    end
    inner ()
  end
end
let _ = frame scr_r do
  rows [3, 1]:
    show early_comp
    red "after"
  end
end
ensure(scr_r.back_cells[11] == 105 and scr_r.back_cells[12] == 110, "early return child drew in box interior")
ensure(scr_r.back_cells[30] == 97 and scr_r.back_cells[31] == 102 and scr_r.back_styles[30] == Style.fg Color.red, "after early return sibling slot & style restored cleanly")

-- `border:` + `at:` clipping inside current region
let scr_a = Screen 6 4
let _ = diff scr_a
let _ = frame scr_a do
  border:
    at 1 1 do put 0 0 "ABCD" end
  end
end
ensure(scr_a.back_cells[14] == 65 and scr_a.back_cells[15] == 66 and scr_a.back_cells[16] == 67 and scr_a.back_cells[17] == 9474, "border + at clips ABCD inside right border")

print "core_ok"
EOF
OUT=$(./quartz /tmp/test_tui_core.qz)
[ "$OUT" = "core_ok" ] && pass || fail "Pure core test failed: $OUT"

echo "=== 3. Teardown Guarantees (Fake Term: Normal, Return, Nested @.scope/@.return_to) ==="
cat > /tmp/test_tui_td.qz <<'EOF'
import lib.tui
let ..tui

fun ensure(ok: bool, msg: str) =
  if not ok then @.error ("TEARDOWN TEST FAILED: " .. msg) end
end

fun make_fake_term log =
  def
    fun enter () = log:push "enter"
    fun leave () = log:push "leave"
    fun size () = [ w = 40, h = 10 ]
    fun read_input _ = nil
    fun write s = log:push ("write:" .. str (s.len))
  end
end

-- Normal exit
let log1 = grow ()
with_terminal_on (make_fake_term log1) fun _ do log1:push "body" end
ensure(log1.len == 3 and log1[0] == "enter" and log1[1] == "body" and log1[2] == "leave", "normal exit leaves terminal")

-- Non-local return from outer function
let log2 = grow ()
fun do_early () =
  with_terminal_on (make_fake_term log2) fun _ do
    log2:push "early"
    return 77
  end
end
let ret = do_early ()
ensure(ret == 77 and log2.len == 3 and log2[0] == "enter" and log2[1] == "early" and log2[2] == "leave", "non-local return leaves terminal")

-- Nested @.scope / @.return_to unwinds with_terminal_on defer frames cleanly
let log3 = grow ()
let OUTER_TAG = [ name = "outer_tui" ]
let INNER_TAG = [ name = "inner_tui" ]
let sret = @.scope(OUTER_TAG, nil, fun () do
  with_terminal_on (make_fake_term log3) fun _ do
    @.scope(INNER_TAG, nil, fun () do
      log3:push "nested"
      @.return_to(OUTER_TAG, 99)
    end)
  end
end)
ensure(sret == 99 and log3.len == 3 and log3[0] == "enter" and log3[1] == "nested" and log3[2] == "leave", "nested @.scope/@.return_to leaves terminal")

print "td_normal_ret_ok"
EOF
OUT=$(./quartz /tmp/test_tui_td.qz)
[ "$OUT" = "td_normal_ret_ok" ] && pass || fail "Teardown normal/return/scope failed: $OUT"

echo "=== 4. Components, Wiring Contracts, Modes (owner), & Engine run_on ==="
cat > /tmp/test_tui_comp.qz <<'EOF'
import lib.tui
let ..tui

fun ensure(ok: bool, msg: str) =
  if not ok then @.error ("COMPONENT TEST FAILED: " .. msg) end
end

-- 4a. List + Keys.forward + drawing + resize clamping
let emitted = grow ()
let lst = List ["alpha", "beta", "gamma", "delta"] def
  fun Picked i =
    emitted:push ("Picked:" .. str i); nil
  end
  fun Other k =
    k [
      ..Keys.ignore,
      Tab  = fun () do emitted:push "Tab"; nil end,
      Esc  = fun () do emitted:push "Esc"; nil end,
      Char = fun c do emitted:push ("Char:" .. str c); nil end
    ]
    nil
  end
end

var focus = lst
fun send_key k =
  let next = k focus
  if next is table then focus = next end
end

send_key (Key.Char 106)   -- 'j' -> sel 1
send_key (Key.Down ())    -- sel 2
send_key (Key.Up ())      -- sel 1
send_key (Key.Enter ())   -- Picked:1
send_key (Key.Tab ())     -- Tab forwarded via Keys.forward!
send_key (Key.Char 120)   -- 'x' forwarded!
send_key (Key.Esc ())     -- Esc forwarded!
ensure(lst:selected == 1 and (lst:items).len == 4, "list selected == 1 and items accessible")
ensure(emitted.len == 4 and emitted[0] == "Picked:1" and emitted[1] == "Tab" and emitted[2] == "Char:120" and emitted[3] == "Esc", "Keys.forward & Picked match")

-- Drawing into small 2-row screen after jumping to End clamps st.top cleanly
send_key (Key.End ())     -- sel 3 ("delta")
let scr = Screen 10 2
scr.focus = lst
let _ = frame scr do show lst end
-- Row 0 should be "gamma" ('g'=103), Row 1 "delta" ('d'=100) highlighted with reverse!
ensure(scr.back_cells[0] == 103 and scr.back_cells[10] == 100, "List scrolled cleanly to show delta")
ensure((scr.back_styles[10] & Style.reverse) != 0, "Selected row uses Style.reverse when active")

-- 4b. Input + UTF-8 + hardware cursor
let inp_events = grow ()
let inp = Input def
  fun Submit s =
    inp_events:push ("Sub:" .. s); nil
  end
  fun Cancel() =
    inp_events:push "Cancel"; nil
  end
  fun Other k =
    inp_events:push "Other"; nil
  end
end
focus = inp
send_key (Key.Char 72)      -- 'H'
send_key (Key.Char 233)     -- 'é'
send_key (Key.Char 33)      -- '!'
send_key (Key.Left ())      -- before '!'
send_key (Key.Backspace ()) -- remove 'é' -> "H!"
ensure(inp:text == "H!", "Input editing gives H!")
scr.focus = inp
let _ = frame scr do show inp end
ensure(scr.back_cells[0] == 72 and scr.back_cells[1] == 33, "Input draws H!")
ensure(scr.cx == 1 and scr.cy == 0, "Input places hardware cursor via cursor")
send_key (Key.Enter ())
send_key (Key.Esc ())
ensure(inp_events[0] == "Sub:H!" and inp_events[1] == "Cancel", "Input Submit & Cancel")

-- 4c. Modal component with `owner = base` keeps `active == true` after mode switch
fun make_modal_editor () =
  let st = [ buf = "ok", is_insert = false, saw_active = false ]
  var base = nil
  var insert_mode = nil
  base = def
    ..Keys.ignore
    fun Char c =
      if c == 105 then st.is_insert = true; return insert_mode end; nil
    end
    draw = do
      st.saw_active = active
      if st.is_insert then cursor 2 0 end
      put 0 0 st.buf
    end
  end
  insert_mode = def
    ..base
    owner = base
    fun Esc() =
      st.is_insert = false; base
    end
    fun Char c =
      st.buf = st.buf .. "+"; nil
    end
  end
  [ comp = base, st = st ]
end
let ed = make_modal_editor ()
let es = Screen 10 1
es.focus = ed.comp
focus = ed.comp
send_key (Key.Char 105)   -- switch to insert_mode
ensure(focus != ed.comp and focus.owner == ed.comp, "focus switched to insert_mode with owner = base")
send_key (Key.Char 97)    -- inserts '+'
es.focus = focus
let _ = frame es do show (ed.comp) end
ensure(ed.st.saw_active == true, "show keeps active true via owner")
ensure(es.cx == 2 and es.cy == 0, "modal editor in insert mode shows cursor")

-- 4d. Full `run_on` engine with scripted fake Term (mid-run resize + `app:quit`)
let term_writes = grow ()
let script = grow ()
let esc_dn = (fun () do let b = string:new 4; b:byte 27; b:put "[B"; string b end) ()
script:push esc_dn
script:push "\r"
script:push "q"
var si = 0
var entered = false
var left = false
var cur_w = 30
let fake_term = def
  fun enter () = entered = true
  fun leave () = left = true
  fun size () =
    if si == 2 then cur_w = 40 end    -- simulate resize mid-run!
    [ w = cur_w, h = 10 ]
  end
  fun read_input _ =
    if si < script.len then
      let s = script[si]; si = si + 1; return s
    end
    nil
  end
  fun write s = term_writes:push s
end

var picked_row = -1
run_on fake_term fun app do
  let child = List ["item0", "item1", "item2"] def
    fun Picked idx =
      picked_row = idx; nil
    end
    fun Other k = k def
      ..Keys.ignore
      fun Char c = if c == 113 then app:quit end
    end
  end
  def
    focus = child
    draw  = do show child end
  end
end
ensure(entered and left and picked_row == 1 and term_writes.len >= 3, "run_on script completed cleanly")

-- 4e. Ctrl-C exits even when focus ignores all keys (..Keys.ignore)
let ctrl_c = (fun () do let b = string:new 1; b:byte 3; string b end) ()
var cc_left = false
var cc_idx = 0
let cc_term = def
  fun enter () = nil
  fun leave () = cc_left = true
  fun size () = [ w = 20, h = 5 ]
  fun read_input _ =
    if cc_idx == 0 then cc_idx = 1; return ctrl_c end
    nil
  end
  fun write _ = nil
end
run_on cc_term fun _ do
  def
    ..Keys.ignore
    draw = do nil end
  end
end
ensure(cc_left, "Ctrl-C breaks out even on ..Keys.ignore")

-- 4g. app:suspend leaves/re-enters terminal cleanly & root.cleanup runs on exit
let sc_log = grow ()
var sc_step = 0
let sc_term = def
  fun enter () = sc_log:push "enter"
  fun leave () = sc_log:push "leave"
  fun size () = [ w = 20, h = 5 ]
  fun read_input _ =
    if sc_step == 0 then sc_step = 1; return "s" end
    if sc_step == 1 then sc_step = 2; return "q" end
    nil
  end
  fun write _ = nil
end
run_on sc_term fun app do
  def
    ..Keys.ignore
    fun Char c =
      if c == 115 then
        let res = app:suspend fun () do sc_log:push "child_proc"; 42 end
        sc_log:push ("ret:" .. str res)
      else if c == 113 then
        app:quit
      end
      nil
    end
    fun cleanup () = sc_log:push "cleanup"
    draw = do text "x" end
  end
end
ensure(
  sc_log.len == 7 and
  sc_log[0] == "enter" and
  sc_log[1] == "leave" and
  sc_log[2] == "child_proc" and
  sc_log[3] == "enter" and
  sc_log[4] == "ret:42" and
  sc_log[5] == "cleanup" and
  sc_log[6] == "leave",
  "app:suspend & root.cleanup order exact"
)

print "comp_ok"
EOF
OUT=$(./quartz /tmp/test_tui_comp.qz)
[ "$OUT" = "comp_ok" ] && pass || fail "Component/run test failed: $OUT"

# 4f. Missing output variant caught at creation by `handlers U`
cat > /tmp/test_tui_wiring_err.qz <<'EOF'
import lib.tui
let ..tui

let bad = List ["x"] def
  fun Picked i = nil
end
EOF
WERR=$(./quartz /tmp/test_tui_wiring_err.qz 2>&1 || true)
echo "$WERR" | grep -qi "type check failed" && pass || fail "handlers U failed to catch missing variant at creation: $WERR"

echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
