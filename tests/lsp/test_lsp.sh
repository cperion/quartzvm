#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

QBIN="./quartz"
URI="file://$(pwd)/tests/lsp/__virtual_lsp.qz"
IMP_URI="file://$(pwd)/tests/lsp/__virtual_imp.qz"

frame() {
  local body="$1"
  printf 'Content-Length: %d\r\n\r\n%s' "${#body}" "$body"
}

DOC_OK='-- Add x and y together.\nfun add(x, y) = x + y\nlet base = [ p = 42 ]\nlet ext = [ ..base, q = 9 ]\nfun use () =\n  add(ext.p, ext.q)\nend\n'
DOC_COMP='-- Add x and y together.\nfun add(x, y) = x + y\nlet base = [ p = 42 ]\nlet ext = [ ..base, q = 9 ]\nfun use () =\n  ext.\nend\n'
DOC_SIG='-- Add x and y together.\nfun add(x, y) = x + y\nlet base = [ p = 42 ]\nlet ext = [ ..base, q = 9 ]\nfun use () =\n  add(ext.p, )\nend\n'
DOC_ERR='fun broken () = bad_sym_xyz + 1\n'
DOC_IMP='import lib.json\nlet j = json.encode [ a = 1 ]\n'

IN_STREAM=$(mktemp)
OUT_STREAM=$(mktemp)
trap 'rm -f "$IN_STREAM" "$OUT_STREAM"' EXIT

{
  frame "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"processId\":null,\"rootUri\":\"file://$(pwd)\",\"capabilities\":{\"general\":{\"positionEncodings\":[\"utf-8\",\"utf-16\"]}}}}"
  frame '{"jsonrpc":"2.0","method":"initialized","params":{}}'
  frame "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"$URI\",\"languageId\":\"quartz\",\"version\":1,\"text\":\"$DOC_OK\"}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/documentSymbol\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":10}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":10}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"textDocument/references\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":10}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"textDocument/documentHighlight\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":2}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"textDocument/prepareRename\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":2}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"textDocument/rename\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":2},\"newName\":\"sum_xy\"}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"textDocument/inlayHint\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":6,\"character\":0}}}}"
  frame '{"jsonrpc":"2.0","id":13,"method":"workspace/symbol","params":{"query":"add"}}'
  frame "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":\"$URI\",\"version\":2},\"contentChanges\":[{\"text\":\"$DOC_COMP\"}]}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"textDocument/completion\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":6}}}"
  frame "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":\"$URI\",\"version\":3},\"contentChanges\":[{\"text\":\"$DOC_SIG\"}]}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"textDocument/signatureHelp\",\"params\":{\"textDocument\":{\"uri\":\"$URI\"},\"position\":{\"line\":5,\"character\":13}}}"
  frame "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"$IMP_URI\",\"languageId\":\"quartz\",\"version\":1,\"text\":\"$DOC_IMP\"}}}"
  frame "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"$IMP_URI\"},\"position\":{\"line\":0,\"character\":11}}}"
  frame "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":\"$URI\",\"version\":4},\"contentChanges\":[{\"text\":\"$DOC_ERR\"}]}}"
  frame '{"jsonrpc":"2.0","id":7,"method":"shutdown","params":null}'
  frame '{"jsonrpc":"2.0","method":"exit","params":null}'
} > "$IN_STREAM"

"$QBIN" lsp < "$IN_STREAM" > "$OUT_STREAM"

check_has() {
  local label="$1"
  local pat="$2"
  if ! grep -qE -- "$pat" "$OUT_STREAM"; then
    echo "FAIL [lsp]: missing $label (pattern: $pat)"
    echo "--- LSP output ---"
    cat "$OUT_STREAM"
    exit 1
  fi
}

check_has "initialize encoding utf-8" '"id":1.*"positionEncoding":"utf-8"'
check_has "clean publishDiagnostics" '"method":"textDocument/publishDiagnostics".*"diagnostics":\[\]'
check_has "hierarchical documentSymbol" '"id":2.*"name":"add".*"children":\[.*"name":"x"'
check_has "markdown hover int=42 on ext.p" '"id":3.*"kind":"markdown".*int = 42'
check_has "spread goto-def line 2" '"id":4.*"line":2,'
check_has "references result" '"id":5.*"uri":"file://'
check_has "documentHighlight Write/Read kinds" '"id":8.*"kind":3.*"kind":2'
check_has "prepareRename range" '"id":9.*"start":\{"line":5,'
check_has "rename changes newText" '"id":10.*"newText":"sum_xy"'
check_has "inlayHint array" '"id":12,"result":\['
check_has "workspace/symbol add" '"id":13.*"name":"add"'
check_has "completion spread fields p & q" '"id":6.*"label":"p".*"label":"q"'
check_has "signatureHelp with doc and activeParameter 1" '"id":11.*"label":"fun add\(x, y\)".*"Add x and y together\.".*"activeParameter":1'
check_has "import goto-def lib/json.qz" '"id":14.*lib/json\.qz'
check_has "error publishDiagnostics" 'unknown name .bad_sym_xyz.'
check_has "shutdown null reply" '"id":7,"result":null'
if grep -q '"relatedInformation":null' "$OUT_STREAM"; then
  echo "FAIL [lsp]: unexpected null relatedInformation in output"
  exit 1
fi

python3 - "$QBIN" "$(pwd)" << 'PY'
import sys, os, json, subprocess

qbin = sys.argv[1]
repo = sys.argv[2]

def frame(obj):
    b = json.dumps(obj).encode("utf-8")
    return f"Content-Length: {len(b)}\r\n\r\n".encode("ascii") + b

def read_all(data):
    msgs = []
    i = 0
    while i < len(data):
        hdr_end = data.find(b"\r\n\r\n", i)
        assert hdr_end >= 0, f"bad header at {i}: {data[i:i+80]!r}"
        hdr = data[i:hdr_end].decode("ascii")
        clen = None
        for line in hdr.split("\r\n"):
            if line.lower().startswith("content-length:"):
                clen = int(line.split(":")[1].strip())
        assert clen is not None, f"missing Content-Length in {hdr!r}"
        body = data[hdr_end+4:hdr_end+4+clen]
        assert len(body) == clen, f"truncated body: {len(body)} != {clen}"
        msgs.append(json.loads(body.decode("utf-8")))
        i = hdr_end + 4 + clen
    return msgs

def run_lsp(reqs):
    proc = subprocess.run([qbin, "lsp"], cwd=repo, input=b"".join(frame(r) for r in reqs), capture_output=True)
    return proc.returncode, read_all(proc.stdout), proc.stderr.decode("utf-8", "replace")

def by_id(msgs):
    return {m["id"]: m for m in msgs if "id" in m}

# 1. Lifecycle: pre-init -32002, post-shutdown -32600, exit without shutdown -> rc=1
rc_early, msgs_early, err_early = run_lsp([
    {"jsonrpc":"2.0","id":1,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///x.qz"},"position":{"line":0,"character":0}}},
    {"jsonrpc":"2.0","method":"exit","params":None},
])
assert rc_early == 1, f"expected exit 1 before shutdown, got {rc_early}"
assert by_id(msgs_early)[1]["error"]["code"] == -32002, msgs_early
assert err_early == "", err_early

rc_post, msgs_post, _ = run_lsp([
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":None,"rootUri":"file://"+repo,"capabilities":{}}},
    {"jsonrpc":"2.0","method":"initialized","params":{}},
    {"jsonrpc":"2.0","id":2,"method":"shutdown","params":None},
    {"jsonrpc":"2.0","id":3,"method":"workspace/symbol","params":{"query":""}},
    {"jsonrpc":"2.0","method":"exit","params":None},
])
assert rc_post == 0, f"expected exit 0 after shutdown, got {rc_post}"
assert by_id(msgs_post)[1]["result"]["capabilities"]["positionEncoding"] == "utf-16"
assert "positionEncoding" not in by_id(msgs_post)[1]["result"]
assert by_id(msgs_post)[3]["error"]["code"] == -32600

# 2. Crash resilience: malformed lex/parse inputs & bad import span
u_bad = "file://" + repo + "/tests/lsp/__bad.qz"
for label, bad_src, expect_substr in [
    ("unterminated_str", 'let s = "hello\n', "unterminated string literal"),
    ("unterminated_long", 'let s = [[hello\n', "unterminated long string literal"),
    ("bad_escape", 'let s = "\\q"\n', "unknown escape"),
    ("bad_number", 'let n = 12abc\n', "bad number"),
    ("dup_fun", "fun f x = x\nfun f y = y\n", "defined twice"),
    ("bad_import", "import no.such.mod\nlet x = 1\n", "cannot open"),
]:
    rc, msgs, err = run_lsp([
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":None,"rootUri":"file://"+repo,"capabilities":{}}},
        {"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":u_bad,"languageId":"quartz","version":1,"text":bad_src}}},
        {"jsonrpc":"2.0","id":2,"method":"shutdown","params":None},
        {"jsonrpc":"2.0","method":"exit","params":None},
    ])
    assert rc == 0, f"{label} crashed with rc={rc}, err={err}"
    diags = [m["params"]["diagnostics"] for m in msgs if m.get("method") == "textDocument/publishDiagnostics"][0]
    assert any(expect_substr in d["message"] for d in diags), f"{label} missing diag {expect_substr}: {diags}"
    for d in diags:
        assert "relatedInformation" not in d

# 3. UTF-16 position handling with surrogate pairs + incremental didChange
u_utf16 = "file://" + repo + "/tests/lsp/__utf16.qz"
src_u16 = 'let a = "🚀"; let val_x = 42; val_x\n'
# utf16 offset of val_x at end: 'let a = "' (9) + '🚀' (2) + '"; let val_x = 42; ' (19) = 30
rc, msgs, _ = run_lsp([
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":None,"rootUri":"file://"+repo,"capabilities":{}}},
    {"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":u_utf16,"languageId":"quartz","version":1,"text":src_u16}}},
    {"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":u_utf16},"position":{"line":0,"character":31}}},
    {"jsonrpc":"2.0","id":3,"method":"textDocument/definition","params":{"textDocument":{"uri":u_utf16},"position":{"line":0,"character":31}}},
    {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":u_utf16,"version":2},"contentChanges":[{"range":{"start":{"line":0,"character":26},"end":{"line":0,"character":28}},"text":"99"}]}},
    {"jsonrpc":"2.0","id":4,"method":"textDocument/hover","params":{"textDocument":{"uri":u_utf16},"position":{"line":0,"character":31}}},
    {"jsonrpc":"2.0","id":5,"method":"shutdown","params":None},
    {"jsonrpc":"2.0","method":"exit","params":None},
])
assert rc == 0
res_m = by_id(msgs)
assert "int = 42" in res_m[2]["result"]["contents"]["value"], res_m[2]
assert res_m[2]["result"]["range"] == {"start":{"line":0,"character":30},"end":{"line":0,"character":35}}, res_m[2]
assert res_m[3]["result"]["range"] == {"start":{"line":0,"character":18},"end":{"line":0,"character":23}}, res_m[3]
assert "int = 99" in res_m[4]["result"]["contents"]["value"], res_m[4]

# 4. Methods, member completion, curried symbols, references includeDeclaration, rename validation, sigHelp commas, didClose
u_feat = "file://" + repo + "/tests/lsp/__feat.qz"
u_other = "file://" + repo + "/tests/lsp/__other.qz"
src_feat = "\n".join([
    "import lib.json",
    "export fun sum i n acc =",
    "  if i < n then sum (i + 1) n (acc + i) else acc end",
    "end",
    "meta Vec = def",
    "  fun len2 self = self.x * self.x",
    "end",
    "fun add2(a, b) = a + b",
    "let v = Vec [x = 3]",
    "let m = v:len2",
    'let s = add2("a, b", 2)',
    "let t = add2([1, 2], 3)",
    "for item in [10, 20] do print item end",
    ""
])
src_other = "let unique_other_sym = 123\n"
src_unk_comp = "let z = unknown_var.\n"
src_str_comp = 'let s = "hi"\ns:\n'
src_vec_comp = "meta Vec = def\n  fun len2 self = self.x * self.x\nend\nlet v = Vec [x = 3]\nv:\n"
src_sig_str = 'fun add2(a, b) = a + b\nlet r = add2("a, b", )\n'
src_sig_brk = 'fun add2(a, b) = a + b\nlet r = add2([1, 2], )\n'

rc, msgs, _ = run_lsp([
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":None,"rootUri":"file://"+repo,"capabilities":{"general":{"positionEncodings":["utf-8"]}}}},
    {"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":u_feat,"languageId":"quartz","version":1,"text":src_feat}}},
    {"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":u_other,"languageId":"quartz","version":1,"text":src_other}}},
    {"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":u_feat},"position":{"line":9,"character":11}}},
    {"jsonrpc":"2.0","id":3,"method":"textDocument/definition","params":{"textDocument":{"uri":u_feat},"position":{"line":9,"character":11}}},
    {"jsonrpc":"2.0","id":4,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":u_feat}}},
    {"jsonrpc":"2.0","id":5,"method":"textDocument/references","params":{"textDocument":{"uri":u_feat},"position":{"line":7,"character":4},"context":{"includeDeclaration":False}}},
    {"jsonrpc":"2.0","id":6,"method":"textDocument/references","params":{"textDocument":{"uri":u_feat},"position":{"line":7,"character":4},"context":{"includeDeclaration":True}}},
    {"jsonrpc":"2.0","id":7,"method":"textDocument/rename","params":{"textDocument":{"uri":u_feat},"position":{"line":7,"character":4},"newName":"if"}},
    {"jsonrpc":"2.0","id":8,"method":"textDocument/rename","params":{"textDocument":{"uri":u_feat},"position":{"line":7,"character":4},"newName":"123bad"}},
    {"jsonrpc":"2.0","id":9,"method":"workspace/symbol","params":{"query":"unique_other_sym"}},
    {"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":u_other}}},
    {"jsonrpc":"2.0","id":10,"method":"workspace/symbol","params":{"query":"unique_other_sym"}},
    {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":u_feat,"version":2},"contentChanges":[{"text":src_unk_comp}]}},
    {"jsonrpc":"2.0","id":11,"method":"textDocument/completion","params":{"textDocument":{"uri":u_feat},"position":{"line":0,"character":20}}},
    {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":u_feat,"version":3},"contentChanges":[{"text":src_str_comp}]}},
    {"jsonrpc":"2.0","id":12,"method":"textDocument/completion","params":{"textDocument":{"uri":u_feat},"position":{"line":1,"character":2}}},
    {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":u_feat,"version":4},"contentChanges":[{"text":src_vec_comp}]}},
    {"jsonrpc":"2.0","id":13,"method":"textDocument/completion","params":{"textDocument":{"uri":u_feat},"position":{"line":4,"character":2}}},
    {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":u_feat,"version":5},"contentChanges":[{"text":src_sig_str}]}},
    {"jsonrpc":"2.0","id":14,"method":"textDocument/signatureHelp","params":{"textDocument":{"uri":u_feat},"position":{"line":1,"character":21}}},
    {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":u_feat,"version":6},"contentChanges":[{"text":src_sig_brk}]}},
    {"jsonrpc":"2.0","id":15,"method":"textDocument/signatureHelp","params":{"textDocument":{"uri":u_feat},"position":{"line":1,"character":21}}},
    {"jsonrpc":"2.0","id":16,"method":"shutdown","params":None},
    {"jsonrpc":"2.0","method":"exit","params":None},
])
assert rc == 0
res_m = by_id(msgs)

# Method hover & goto-def on v:len2
assert "fun len2(self)" in res_m[2]["result"]["contents"]["value"], res_m[2]
assert res_m[3]["result"]["range"]["start"]["line"] == 5, res_m[3]

# Document symbols: curried sum, Vec, len2, add2, item, and range >= selectionRange
syms = res_m[4]["result"]
def walk_syms(lst):
    out = {}
    for s in lst:
        r0, r1 = s["range"]["start"], s["range"]["end"]
        s0, s1 = s["selectionRange"]["start"], s["selectionRange"]["end"]
        assert (r0["line"], r0["character"]) <= (s0["line"], s0["character"])
        assert (r1["line"], r1["character"]) >= (s1["line"], s1["character"])
        out[s["name"]] = s
        out.update(walk_syms(s.get("children", [])))
    return out
smap = walk_syms(syms)
assert "sum" in smap and smap["sum"]["detail"] == "fun sum i n acc", smap.get("sum")
assert {"i", "n", "acc"}.issubset({c["name"] for c in smap["sum"]["children"]}), smap["sum"]
assert "Vec" in smap and "len2" in smap and "item" in smap, list(smap.keys())

# References includeDeclaration
assert len(res_m[5]["result"]) == 2, res_m[5]
assert len(res_m[6]["result"]) == 3, res_m[6]

# Rename identifier validation
assert res_m[7]["error"]["code"] == -32602
assert res_m[8]["error"]["code"] == -32602

# didClose drops symbol from workspace/symbol
assert len(res_m[9]["result"]) == 1
assert len(res_m[10]["result"]) == 0

# Member completion on unknown receiver has zero pollution
assert res_m[11]["result"]["items"] == [], res_m[11]

# String & Vec colon completion
str_labels = {it["label"] for it in res_m[12]["result"]["items"]}
assert {"len", "@concat"}.issubset(str_labels), str_labels
vec_labels = {it["label"] for it in res_m[13]["result"]["items"]}
assert {"x", "len2"}.issubset(vec_labels), vec_labels

# Signature help ignores commas in strings & brackets
assert res_m[14]["result"]["activeParameter"] == 1, res_m[14]
assert res_m[15]["result"]["activeParameter"] == 1, res_m[15]
PY

echo "lsp: all checks passed"
