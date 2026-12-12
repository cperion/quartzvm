#!/bin/bash
# Every program must print its .expect in every mode (PE.md §10: no oracle, each test states what it expects).
# Tests named *_err* must exit with an error; the others must exit 0.
# .qasm tests run on standalone QuartzVM (`./qvm`); .qz tests run on the Quartz CLI (`./quartz`).
#   X.emit       one check per line on the residue (`quartz emit X.qz`): a line must appear as a substring;
#                a line starting with `!` must not appear
#   X.roundtrip  (empty marker) `qvm` on the emitted .qasm must print X.expect too
#   X.emitflags  extra arguments for `quartz emit` (e.g. `--pe-budget=-1` to test full compile-time execution)
# Every (file, mode) pair is a parallel job (JOBS, default: all cores); pass file names to run a subset.
cd "$(dirname "$0")/.."
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
MODES=("" "--no-facts" "--gc-audit" "--interp" "--interp --no-facts" "--interp --gc-audit"
       "--tier=stack" "--tier=stack --gc-audit" "--sbbv")
PE_MODES=("--no-pe" "--pe-budget=0")
# collecting at every allocation is slow: opt in with GC_STRESS=1 (`make test-gc`)
if [ -n "$GC_STRESS" ]; then
  MODES+=("--gc-stress" "--no-facts --gc-stress" "--gc-audit --gc-stress" "--interp --gc-stress"
          "--tier=stack --gc-stress" "--tier=stack --gc-audit --gc-stress" "--sbbv --gc-stress")
fi
mode() {                         # one mode of one file against its .expect
  t=$1; k=$2; m=$3; bin=./quartz; [[ "$t" == *.qasm ]] && bin=./qvm
  b=${t%.*}
  if [ ! -f "$b.expect" ]; then echo "FAIL $t: no $b.expect" > "$D/$k.m$4"; return; fi
  $bin $m "$t" > "$D/$k.$4.out" 2>&1; rc=$?
  if [[ "$t" != *_err* && $rc -ne 0 ]]; then { echo "FAIL $t [$m]: exited $rc"; tail -3 "$D/$k.$4.out"; } > "$D/$k.m$4"; return; fi
  if [[ "$t" == *_err* && $rc -eq 0 ]]; then echo "FAIL $t [$m]: expected an error" > "$D/$k.m$4"; return; fi
  if cmp -s "$b.expect" "$D/$k.$4.out"; then echo pass > "$D/$k.m$4"
  else { echo "FAIL $t [$m]"; diff "$b.expect" "$D/$k.$4.out" | head -8; } > "$D/$k.m$4"; fi
}
residue() {                      # the .emit and .roundtrip checks of one .qz file
  t=$1; k=$2; b=${t%.*}
  [[ "$t" == *.qz ]] || return
  [ -f "$b.emit" ] || [ -f "$b.roundtrip" ] || return
  ef=(); [ -f "$b.emitflags" ] && read -ra ef < "$b.emitflags"
  ./quartz emit "${ef[@]}" "$t" > "$D/$k.qasm" 2>&1
  : > "$D/$k.r"
  if [ -f "$b.emit" ]; then
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      if [ "${line:0:1}" == "!" ]; then
        pat="${line:1}"
        if [ "${pat: -1}" == "$" ]; then
          p="${pat%?}"
          awk -v s="$p" 'index($0, s) && substr($0, length($0)-length(s)+1) == s { f=1 } END { exit !f }' "$D/$k.qasm" && echo "FAIL $t [emit]: residue contains '$p'" >> "$D/$k.r"
        else
          grep -qF -- "$pat" "$D/$k.qasm" && echo "FAIL $t [emit]: residue contains '$pat'" >> "$D/$k.r"
        fi
      else
        grep -qF -- "$line" "$D/$k.qasm" || echo "FAIL $t [emit]: residue lacks '$line'" >> "$D/$k.r"
      fi
    done < "$b.emit"
  fi
  if [ -f "$b.roundtrip" ] && ! cmp -s <(./qvm "$D/$k.qasm" 2>&1) "$b.expect"; then
    { echo "FAIL $t [roundtrip]"; diff "$b.expect" <(./qvm "$D/$k.qasm" 2>&1) | head -4; } >> "$D/$k.r"
  fi
  [ -s "$D/$k.r" ] || echo pass > "$D/$k.r"
}
check_test() {                   # static/check test (`tests/check/*.qz`)
  t=$1; k=$2; b=${t%.*}; flags=""
  [[ "$t" == *pretty* ]] && flags="--pretty-errors"
  if [ ! -f "$b.expect" ]; then echo "FAIL $t [check]: no $b.expect" > "$D/$k.chk"; return; fi
  ./quartz check $flags "$t" > "$D/$k.chk.out" 2>&1; rc=$?
  if [[ "$t" != *_err* && $rc -ne 0 ]]; then { echo "FAIL $t [check]: exited $rc"; tail -5 "$D/$k.chk.out"; } > "$D/$k.chk"; return; fi
  if [[ "$t" == *_err* && $rc -eq 0 ]]; then echo "FAIL $t [check]: expected an error" > "$D/$k.chk"; return; fi
  if cmp -s "$b.expect" "$D/$k.chk.out"; then echo pass > "$D/$k.chk"
  else { echo "FAIL $t [check]"; diff "$b.expect" "$D/$k.chk.out" | head -12; } > "$D/$k.chk"; fi
}
qbin_roundtrip() {               # `.qbin` save (`quartz aot`) + standalone load (`qvm`) roundtrip
  t=$1; k=$2; b=${t%.*}
  [[ "$t" == *.qz ]] || return
  [ -f "$b.expect" ] || return
  # Tests using frontend-only compiler builtins at runtime (`@loadstring`, `lib/staged`, `lib/lsp`, `micro`)
  # or external C plugins (`extern`) are outside standalone `qvm` execution.
  case "$(basename "$t")" in
    t39_lang_micro.qz|t40_lang_grow_string.qz|t42_lang_types_extern.qz|t69_lang_micro_unit.qz|\
    t74_lang_staged_text.qz|t75_lang_load.qz|t98_lang_load_reader_err.qz|t107_obs_salsa.qz|\
    t113_immdb_query.qz|t117_vararg_spread_peek.qz|t122_lbbv_object.qz|t123_lbbv_staged_err.qz)
      return ;;
  esac
  ./quartz aot -o "$D/$k.qbin" "$t" > "$D/$k.aot.out" 2>&1; rc=$?
  if [[ "$t" == *_err* ]]; then
    if [ $rc -ne 0 ]; then
      if cmp -s "$b.expect" "$D/$k.aot.out"; then echo pass > "$D/$k.qb"
      else { echo "FAIL $t [qbin aot err]"; diff "$b.expect" "$D/$k.aot.out" | head -8; } > "$D/$k.qb"; fi
      return
    fi
    ./qvm "$D/$k.qbin" > "$D/$k.qb.out" 2>&1; rc2=$?
    if [ $rc2 -eq 0 ]; then echo "FAIL $t [qbin]: expected an error" > "$D/$k.qb"; return; fi
    if cmp -s "$b.expect" "$D/$k.qb.out"; then echo pass > "$D/$k.qb"
    else { echo "FAIL $t [qbin err]"; diff "$b.expect" "$D/$k.qb.out" | head -8; } > "$D/$k.qb"; fi
  else
    if [ $rc -ne 0 ]; then { echo "FAIL $t [qbin aot]: exited $rc"; tail -3 "$D/$k.aot.out"; } > "$D/$k.qb"; return; fi
    ./qvm "$D/$k.qbin" > "$D/$k.qb.out" 2>&1; rc2=$?
    if [ $rc2 -ne 0 ]; then { echo "FAIL $t [qbin]: exited $rc2"; tail -3 "$D/$k.qb.out"; } > "$D/$k.qb"; return; fi
    if cmp -s "$b.expect" "$D/$k.qb.out"; then echo pass > "$D/$k.qb"
    else { echo "FAIL $t [qbin]"; diff "$b.expect" "$D/$k.qb.out" | head -8; } > "$D/$k.qb"; fi
  fi
}
export -f mode residue check_test qbin_roundtrip; export D
files=(); chk_files=()
if [ $# -gt 0 ]; then
  for a in "$@"; do
    if [[ "$a" == tests/check/* ]]; then chk_files+=("$a"); else files+=("$a"); fi
  done
else
  files=(tests/*.qasm tests/*.qz)
  chk_files=(tests/check/*.qz)
fi
J=${JOBS:-$(nproc)}
if [ ${#files[@]} -gt 0 ]; then
  for i in "${!files[@]}"; do printf '%s\0%s\0' "${files[$i]}" "$i"; done | xargs -0 -n2 -P "$J" bash -c 'residue "$1" "$2"' _
  for i in "${!files[@]}"; do printf '%s\0%s\0' "${files[$i]}" "$i"; done | xargs -0 -n2 -P "$J" bash -c 'qbin_roundtrip "$1" "$2"' _
  for i in "${!files[@]}"; do
    for j in "${!MODES[@]}"; do printf '%s\0%s\0%s\0%s\0' "${files[$i]}" "$i" "${MODES[$j]}" "$j"; done
    if [[ "${files[$i]}" == *.qz ]]; then
      for j in "${!PE_MODES[@]}"; do printf '%s\0%s\0%s\0%s\0' "${files[$i]}" "$i" "${PE_MODES[$j]}" "pe$j"; done
    fi
  done | xargs -0 -n4 -P "$J" bash -c 'mode "$1" "$2" "$3" "$4"' _
fi
if [ ${#chk_files[@]} -gt 0 ]; then
  for i in "${!chk_files[@]}"; do printf '%s\0%s\0' "${chk_files[$i]}" "$i"; done | xargs -0 -n2 -P "$J" bash -c 'check_test "$1" "$2"' _
fi
pass=0; fail=0
for i in "${!files[@]}"; do
  for f in "$D/$i.r" "$D/$i.qb" "$D/$i".m*; do
    [ -f "$f" ] || continue
    if [ "$(cat "$f")" == pass ]; then pass=$((pass+1)); else cat "$f"; fail=$((fail+1)); fi
  done
done
for i in "${!chk_files[@]}"; do
  f="$D/$i.chk"
  [ -f "$f" ] || continue
  if [ "$(cat "$f")" == pass ]; then pass=$((pass+1)); else cat "$f"; fail=$((fail+1)); fi
done
if [ $# -eq 0 ] && [ -f tests/lsp/test_lsp.sh ]; then
  if lsp_out=$(bash tests/lsp/test_lsp.sh 2>&1); then
    pass=$((pass+1))
  else
    echo "$lsp_out"
    fail=$((fail+1))
  fi
fi
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
