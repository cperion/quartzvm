#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

trap 'rm -rf /tmp/test_ranger*' EXIT

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

echo "=== 1. Check & AOT examples/ranger.qz ==="
./quartz check examples/ranger.qz && pass || fail "check examples/ranger.qz"
./quartz aot examples/ranger.qz -o /tmp/test_ranger.qbin && pass || fail "aot examples/ranger.qz"

echo "=== 2. Pure Unit Tests: Patricia Trie, Fuzzy Ranker, Egrep, Binary ==="
cat > /tmp/test_ranger_unit.qz <<'EOF'
import examples.ranger

fun ensure(ok: bool, msg: str) =
  if not ok then @.error ("RANGER UNIT FAILED: " .. msg) end
end

-- Build sample files and insert into compressed Patricia trie
let files = [
  [ rel = "src/ranger_core.qz",  base = "ranger_core.qz",  base_lo = "ranger_core.qz",  rel_lo = "src/ranger_core.qz",  path = "/x/src/ranger_core.qz" ],
  [ rel = "src/ranger.qz",       base = "ranger.qz",       base_lo = "ranger.qz",       rel_lo = "src/ranger.qz",       path = "/x/src/ranger.qz" ],
  [ rel = "lib/tui.qz",          base = "tui.qz",          base_lo = "tui.qz",          rel_lo = "lib/tui.qz",          path = "/x/lib/tui.qz" ],
  [ rel = "docs/readme.md",      base = "readme.md",       base_lo = "readme.md",       rel_lo = "docs/readme.md",      path = "/x/docs/readme.md" ],
  [ rel = "bin/ran_tool",        base = "ran_tool",        base_lo = "ran_tool",        rel_lo = "bin/ran_tool",        path = "/x/bin/ran_tool" ]
]
let tr = trie_new ()
var i = 0
for i < files.len do
  trie_insert(tr, files[i].base_lo, i)
  i = i + 1
end

let p_hits = trie_prefix_search(tr, "rang", 10)
ensure(p_hits.len == 2, "Patricia prefix 'rang' matches 2 files")
let exact_hits = trie_prefix_search(tr, "ranger.qz", 10)
ensure(exact_hits.len == 1 and exact_hits[0] == 1, "Patricia exact basename 'ranger.qz'")

let s_hits = index_search(files, tr, "ranger", 10)
ensure(s_hits.len == 2, "index_search ranks ranger files")
let f_hits = index_search(files, tr, "tui", 10)
ensure(f_hits.len >= 1 and f_hits[0].file.rel == "lib/tui.qz", "index_search finds lib/tui.qz first")

-- Smartcase egrep compiler & matcher (|, ^, $, .*)
let c1 = grep_compile "alpha|omega"
ensure(grep_match_line(c1, "ALPHA beta") == true, "smartcase lowercase matches ALPHA")
ensure(grep_match_line(c1, "zz_omega_1") == true, "alternation matches omega")
ensure(grep_match_line(c1, "gamma") == false, "unmatched line returns false")

let c2 = grep_compile "Alpha"
ensure(grep_match_line(c2, "Alpha") == true and grep_match_line(c2, "alpha") == false, "uppercase pattern enables case-sensitive smartcase")

let c3 = grep_compile "^let .*= 42$"
ensure(grep_match_line(c3, "let foo = 42") == true, "^...*$ wildcard anchor matches")
ensure(grep_match_line(c3, "  let foo = 42") == false, "^ anchor rejects leading spaces")
ensure(grep_match_line(c3, "let foo = 420") == false, "$ anchor rejects suffix")

-- Binary detection
let bin_s = (fun () do let b = string:new 4; b:put "a"; b:byte 0; b:put "b"; string b end) ()
ensure(is_binary_str bin_s == true and is_binary_str "hello\nworld" == false, "binary NUL detection")

print "ranger_unit_ok"
EOF
UOUT=$(RANGER_NO_MAIN=1 ./quartz /tmp/test_ranger_unit.qz)
[ "$UOUT" = "ranger_unit_ok" ] && pass || fail "Ranger unit test failed: $UOUT"

echo "=== 3. Multi-Actor & Vim Workflow Integration (Fake Term + Fixture Tree) ==="
mkdir -p /tmp/test_ranger_tree/alpha_dir/deep /tmp/test_ranger_tree/zebra_dir
cat > /tmp/test_ranger_tree/.secret_env <<'EOF'
SECRET_KEY=123
EOF
cat > /tmp/test_ranger_tree/main.qz <<'EOF'
-- main comment line
# heading line
let main_val = 10
let hit_one = "alpha marker line"
EOF
cat > /tmp/test_ranger_tree/alpha_dir/deep/needle.txt <<'EOF'
line one
omega target here
line three
EOF
cat > /tmp/test_ranger_tree/zebra_dir/other.txt <<'EOF'
nothing special
alpha second hit
EOF
printf 'ELF\x00\x01\x02bin' > /tmp/test_ranger_tree/raw.bin

cat > /tmp/test_ranger_e2e.qz <<'EOF'
import lib.tui
import examples.ranger
let ..tui

fun ensure(ok: bool, msg: str) =
  if not ok then @.error ("RANGER E2E FAILED: " .. msg) end
end

let ESC = (fun () do let b = string:new 1; b:byte 27; string b end) ()
let script = [
  nil,          -- let background indexer + preview settle on startup tick
  nil,
  nil,
  "l",          -- enter alpha_dir (dirs sort first -> idx 0)
  "l",          -- enter deep
  "h",          -- back to alpha_dir (remembers deep)
  "h",          -- back to root (remembers alpha_dir)
  "G",          -- bottom (zebra_dir or raw.bin depending on sort; wait dirs first, so files are bottom)
  "gg",         -- top (alpha_dir)
  " ",          -- mark alpha_dir & advance
  "zh",         -- toggle hidden (.secret_env appears)
  "f",          -- enter Patricia finder mode
  "n", "e", "e", "d", "l", "e",
  nil,
  "\r",         -- jump straight to alpha_dir/deep/needle.txt!
  "F",          -- enter 4-actor parallel egrep mode
  "o", "m", "e", "g", "a",
  "\r",         -- launch 4-actor egrep across indexed tree
  nil,          -- wait for workers to reply via tick
  nil,
  nil,
  nil,
  "\r",         -- jump directly to needle.txt line 2!
  ":",          -- enter : command mode
  "m", "k", "d", "i", "r", " ", "s", "u", "b", "2", "\r",
  "?",          -- show help pane
  "q"           -- quit & trigger cleanup (stops + joins all 6 actors!)
]

fun wait_ms ms =
  let until = @sys.clock () + (dbl ms) * 0.001
  for @sys.clock () < until do end
end

var step = 0
var overrun = 0
var entered = false
var left = false
let writes = grow ()
let term = def
  fun enter () = entered = true
  fun leave () = left = true
  fun size () = [ w = 100, h = 28 ]
  fun read_input _ =
    if step < script.len then
      let k = script[step]
      step = step + 1
      if k == nil then wait_ms 35 end
      return k
    end
    overrun = overrun + 1
    if overrun == 1 then return ESC end
    if overrun == 2 then return "q" end
    @.error "RANGER E2E FAILED: script overran without quitting"
  end
  fun write s = writes:push s
end

run_on term (Ranger "/tmp/test_ranger_tree")

ensure(entered and left, "terminal enter & leave ran (including 6-actor join cleanup)")
ensure(writes.len >= 5, "frames rendered")

-- Verify :mkdir created sub2 inside alpha_dir/deep (remember we jumped into alpha_dir/deep/needle.txt!)
let mk_ok = @fs.exists "/tmp/test_ranger_tree/alpha_dir/deep/sub2"
ensure(mk_ok, "Patricia finder + 4-actor egrep jumped into alpha_dir/deep and :mkdir created sub2 there")

-- Inspect rendered frames to confirm key UI transitions actually rendered
var saw_help = false
var saw_grep = false
var saw_finder = false
for wr in writes do
  if wr:find "Ranger Keys" >= 0 then saw_help = true end
  if wr:find "omega" >= 0 then saw_grep = true end
  if wr:find "needle.txt" >= 0 then saw_finder = true end
end
ensure(saw_help, "rendered help pane")
ensure(saw_grep, "rendered 4-actor egrep results")
ensure(saw_finder, "rendered Patricia finder & jumped target")

print "ranger_e2e_ok"
EOF
EOUT=$(RANGER_NO_MAIN=1 ./quartz /tmp/test_ranger_e2e.qz)
[ "$EOUT" = "ranger_e2e_ok" ] && pass || fail "Ranger E2E test failed: $EOUT"

echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
