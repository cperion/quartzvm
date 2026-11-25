#!/bin/bash
# Differential test: every program must print the same thing on the oracle and on
# the JIT in every mode (SPEC §14). Tests named *_err* are expected to fail with an error.
# .qasm tests run on standalone QuartzVM (`./qvm`); .qz tests run on the Quartz CLI (`./quartz`).
# Every (file, mode) pair is a parallel job (JOBS, default: all cores); pass file names to run a subset.
cd "$(dirname "$0")/.."
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
MODES=("" "--no-facts" "--gc-stress" "--no-facts --gc-stress" "--gc-audit" "--gc-audit --gc-stress" "--interp" "--interp --no-facts" "--interp --gc-stress" "--interp --gc-audit")
oracle() {                       # oracle output (and the .expect check) for one file
  t=$1; k=$2; bin=./quartz; [[ "$t" == *.qasm ]] && bin=./qvm
  $bin --oracle "$t" > "$D/$k.exp" 2>&1; rc=$?
  if [[ "$t" != *_err* && $rc -ne 0 ]]; then { echo "FAIL $t: oracle exited $rc"; tail -3 "$D/$k.exp"; } > "$D/$k.fail"; fi
  if [[ "$t" == *_err* && $rc -eq 0 ]]; then echo "FAIL $t: expected an error" > "$D/$k.fail"; fi
  if [ -f "${t%.qz}.expect" ] && [ ! -f "$D/$k.fail" ]; then
    if cmp -s <(cat "${t%.qz}.expect") <(cat "$D/$k.exp"); then echo pass > "$D/$k.x"
    else { echo "FAIL $t [expected]"; diff "${t%.qz}.expect" "$D/$k.exp" | head -8; } > "$D/$k.x"; fi
  fi
}
mode() {                         # one mode of one file against its oracle output
  t=$1; k=$2; m=$3; bin=./quartz; [[ "$t" == *.qasm ]] && bin=./qvm
  [ -f "$D/$k.fail" ] && return
  if cmp -s <($bin $m "$t" 2>&1) "$D/$k.exp"; then echo pass > "$D/$k.m$4"
  else { echo "FAIL $t [$m]"; diff "$D/$k.exp" <($bin $m "$t" 2>&1) | head -8; } > "$D/$k.m$4"; fi
}
export -f oracle mode; export D
if [ $# -gt 0 ]; then files=("$@"); else files=(tests/*.qasm tests/*.qz); fi
J=${JOBS:-$(nproc)}
for i in "${!files[@]}"; do printf '%s\0%s\0' "${files[$i]}" "$i"; done | xargs -0 -n2 -P "$J" bash -c 'oracle "$1" "$2"' _
for i in "${!files[@]}"; do for j in "${!MODES[@]}"; do printf '%s\0%s\0%s\0%s\0' "${files[$i]}" "$i" "${MODES[$j]}" "$j"; done; done |
  xargs -0 -n4 -P "$J" bash -c 'mode "$1" "$2" "$3" "$4"' _
pass=0; fail=0
for i in "${!files[@]}"; do
  if [ -f "$D/$i.fail" ]; then cat "$D/$i.fail"; fail=$((fail+1)); continue; fi
  for f in "$D/$i.x" "$D/$i".m*; do
    [ -f "$f" ] || continue
    if [ "$(cat "$f")" == pass ]; then pass=$((pass+1)); else cat "$f"; fail=$((fail+1)); fi
  done
done
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
