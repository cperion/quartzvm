#!/bin/bash
# Benchmarks (SPEC §14): best of N wall-clock runs, in seconds.
# jit = full (hand-written .qasm); jit-qz = the same program written in Quartz (.qz); nofacts = same JIT with tile removal off (all DYN, generic tiles, no inlining);
# interp = the same residual micro-op program run by the threaded interpreter tier;
# stack = the stack VM (wordcode handlers generated from micro-ops, generic paths only, no LBBV); lua5.4 = PUC Lua 5.4; C -O2 = ceiling.
cd "$(dirname "$0")"
N=${N:-5}
[ -x bench_c ] || ${CC:-clang-22} -O2 bench.c -o bench_c
LUA=${LUA:-$(command -v lua5.4 || echo lua)}
best() { local b=999999; for i in $(seq $N); do local s=$(date +%s%N); "$@" > /dev/null 2>&1; local e=$(date +%s%N);
  local t=$(( (e - s) / 1000000 )); [ $t -lt $b ] && b=$t; done; printf "%6d" $b; }
printf "%-7s %6s %6s %8s %7s %7s %7s %7s  (ms)\n" bench jit jit-qz nofacts interp stack lua5.4 "C-O2"
for b in fib loop dbl field inline alloc; do
  j=$(best ../qvm $b.qasm); t=$(best ../quartz $b.qz); n=$(best ../qvm --no-facts $b.qasm); i=$(best ../qvm --interp $b.qasm)
  o=$(best ../qvm --tier=stack $b.qasm); l=$(best $LUA $b.lua); c=$(best ./bench_c $b)
  printf "%-7s %6s %6s %8s %7s %7s %7s %7s\n" $b $j $t $n $i $o $l $c
done
