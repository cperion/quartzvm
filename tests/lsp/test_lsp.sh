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
  frame "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"processId\":null,\"rootUri\":\"file://$(pwd)\",\"capabilities\":{}}}"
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
check_has "documentHighlight result" '"id":8.*"kind":1'
check_has "prepareRename range" '"id":9.*"start":\{"line":5,'
check_has "rename changes newText" '"id":10.*"newText":"sum_xy"'
check_has "inlayHint array" '"id":12,"result":\['
check_has "workspace/symbol add" '"id":13.*"name":"add"'
check_has "completion spread fields p & q" '"id":6.*"label":"p".*"label":"q"'
check_has "signatureHelp with doc and activeParameter 1" '"id":11.*"label":"fun add\(x, y\)".*"Add x and y together\.".*"activeParameter":1'
check_has "import goto-def lib/json.qz" '"id":14.*lib/json\.qz'
check_has "error publishDiagnostics" 'unknown name .bad_sym_xyz.'
check_has "shutdown null reply" '"id":7,"result":null'

echo "lsp: all checks passed"
