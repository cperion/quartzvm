#!/bin/bash
# PE acceptance tests (PE.md §13). No oracle: each test states what it expects.
#   X.expect     the program's output under `quartz`
#   X.emit       one check per line on the residue (`quartz emit X.qz`): a line must appear as a substring;
#                a line starting with `!` must not appear
#   X.roundtrip  (empty marker) `qvm` on the emitted .qasm must print X.expect too
#   X.emitflags  extra arguments for `quartz emit` (e.g. `--pe-budget=-1` to test full compile-time execution)
cd "$(dirname "$0")/../.."
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
pass=0; fail=0
note() { echo "FAIL $1: $2"; fail=$((fail+1)); }
for t in ${@:-tests/pe/*.qz}; do
  b=${t%.qz}; ok=1
  ef=(); [ -f "$b.emitflags" ] && read -ra ef < "$b.emitflags"
  if [ -f "$b.expect" ]; then
    for m in "" "--no-pe" "--pe-budget=0" "--pe-budget=8" "--pe-budget=-1"; do
      if ! cmp -s <(./quartz $m "$t" 2>&1) "$b.expect"; then
        note "$t [$m]" "output"
        diff "$b.expect" <(./quartz $m "$t" 2>&1) | head -6
        ok=0
      fi
    done
  fi
  if [ -f "$b.emit" ]; then
    ./quartz emit "${ef[@]}" "$t" > "$D/r.qasm" 2>&1
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      if [ "${line:0:1}" == "!" ]; then
        pat="${line:1}"
        if [ "${pat: -1}" == "$" ]; then
          p="${pat%?}"
          awk -v s="$p" 'index($0, s) && substr($0, length($0)-length(s)+1) == s { f=1 } END { exit !f }' "$D/r.qasm" && { note "$t" "residue contains '$p'"; ok=0; }
        else
          grep -qF -- "$pat" "$D/r.qasm" && { note "$t" "residue contains '$pat'"; ok=0; }
        fi
      else
        grep -qF -- "$line" "$D/r.qasm" || { note "$t" "residue lacks '$line'"; ok=0; }
      fi
    done < "$b.emit"
  fi
  if [ -f "$b.roundtrip" ]; then
    ./quartz emit "${ef[@]}" "$t" > "$D/rt.qasm" 2>&1
    if ! cmp -s <(./qvm "$D/rt.qasm" 2>&1) "$b.expect"; then note "$t" "qvm on emitted .qasm"; diff "$b.expect" <(./qvm "$D/rt.qasm" 2>&1) | head -4; ok=0; fi
  fi
  [ $ok -eq 1 ] && pass=$((pass+1))
done
echo "$pass passed, $fail failed checks"
[ $fail -eq 0 ]
