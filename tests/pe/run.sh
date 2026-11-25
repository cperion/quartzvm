#!/bin/bash
# PE acceptance tests (PE.md §13). No oracle: each test states what it expects.
#   X.expect     the program's output under `quartz`
#   X.emit       one check per line on the residue (`quartz emit X.qz`): a line must appear as a substring;
#                a line starting with `!` must not appear
#   X.roundtrip  (empty marker) `qvm` on the emitted .qasm must print X.expect too
cd "$(dirname "$0")/../.."
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
pass=0; fail=0
note() { echo "FAIL $1: $2"; fail=$((fail+1)); }
for t in ${@:-tests/pe/*.qz}; do
  b=${t%.qz}; ok=1
  if [ -f "$b.expect" ]; then
    if ! cmp -s <(./quartz "$t" 2>&1) "$b.expect"; then note "$t" "output"; diff "$b.expect" <(./quartz "$t" 2>&1) | head -6; ok=0; fi
  fi
  if [ -f "$b.emit" ]; then
    ./quartz emit "$t" > "$D/r.qasm" 2>&1
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      if [ "${line:0:1}" == "!" ]; then
        grep -qF -- "${line:1}" "$D/r.qasm" && { note "$t" "residue contains '${line:1}'"; ok=0; }
      else
        grep -qF -- "$line" "$D/r.qasm" || { note "$t" "residue lacks '$line'"; ok=0; }
      fi
    done < "$b.emit"
  fi
  if [ -f "$b.roundtrip" ]; then
    ./quartz emit "$t" > "$D/rt.qasm" 2>&1
    if ! cmp -s <(./qvm "$D/rt.qasm" 2>&1) "$b.expect"; then note "$t" "qvm on emitted .qasm"; diff "$b.expect" <(./qvm "$D/rt.qasm" 2>&1) | head -4; ok=0; fi
  fi
  [ $ok -eq 1 ] && pass=$((pass+1))
done
echo "$pass passed, $fail failed checks"
[ $fail -eq 0 ]
