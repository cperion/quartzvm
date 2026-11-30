#!/bin/bash
# bench/rails/run_mixed_http.sh — Columnar analytics (`/api/stats`) & 4-worker mixed read/write HTTP benchmark
set -euo pipefail
cd "$(dirname "$0")/../.."

REQS=${REQS:-20000}
MIX_REQS=${MIX_REQS:-4000}
CONC=${CONC:-32}
WRITE_PCT=${WRITE_PCT:-10}
BASE_PORT=${BASE_PORT:-18900}

PIDS=()
TMPDBS=()
cleanup() {
  for p in "${PIDS[@]:-}"; do
    kill "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
  for d in "${TMPDBS[@]:-}"; do
    rm -f "$d" "$d-wal" "$d-shm"
  done
}
trap cleanup EXIT

wait_ready() {
  local label="$1" port="$2" pid="$3"
  local ok=0
  for _ in $(seq 1 80); do
    if curl -fsS "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
      ok=1
      break
    fi
    sleep 0.05
  done
  if [ "$ok" -ne 1 ]; then
    echo "FAIL $label: server did not become ready on port $port"
    cat /tmp/rails_mix_srv_"$port".log || true
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    return 1
  fi
}

check_stats_parity() {
  local label="$1" url="$2"
  local body
  body=$(curl -fsS "$url")
  node -e '
    const d = JSON.parse(process.argv[1]);
    if (d.n !== 2048 || d.views !== 99879 || d.revenue !== 669371.25) {
      console.error("PARITY FAIL", process.argv[2], d);
      process.exit(1);
    }
  ' "$body" "$label"
}

run_ab_stats() {
  local label="$1" port="$2" db="$3" path="$4"
  shift 4
  rm -f "$db" "$db-wal" "$db-shm"
  TMPDBS+=("$db")

  "$@" >/tmp/rails_mix_srv_"$port".log 2>&1 &
  local pid=$!
  PIDS+=("$pid")
  wait_ready "$label" "$port" "$pid"
  check_stats_parity "$label" "http://127.0.0.1:${port}${path}"

  ab -q -k -n 2000 -c "$CONC" "http://127.0.0.1:${port}${path}" >/dev/null 2>&1 || true
  local out rps p50 failed
  out=$(ab -k -n "$REQS" -c "$CONC" "http://127.0.0.1:${port}${path}" 2>&1)
  rps=$(echo "$out" | awk '/Requests per second:/ {print $4}')
  p50=$(echo "$out" | awk '/50%/ {print $2; exit}')
  failed=$(echo "$out" | awk '/Failed requests:/ {print $3}')
  printf "%-36s %11s req/s  (p50=%sms, failed=%s)\n" "$label" "$rps" "${p50:-?}" "${failed:-?}"

  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -f /tmp/rails_mix_srv_"$port".log
}

run_mixed() {
  local label="$1" port="$2" db="$3"
  shift 3
  rm -f "$db" "$db-wal" "$db-shm"
  TMPDBS+=("$db")

  "$@" >/tmp/rails_mix_srv_"$port".log 2>&1 &
  local pid=$!
  PIDS+=("$pid")
  wait_ready "$label" "$port" "$pid"

  node bench/rails/mixed_load.mjs "$port" "$MIX_REQS" "$CONC" "$WRITE_PCT" "$label" || true

  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -f /tmp/rails_mix_srv_"$port".log
}

echo "=== Part A: Columnar Analytics (2048 rows, ab -k -n $REQS -c $CONC) ==="
p=$BASE_PORT
run_ab_stats "Quartz (immdb AVX2) 1w /api/stats"    $((p))    "/tmp/qz_stat1.immdb" "/api/stats"     ./quartz run examples/quartz_rails.qz serve $((p)) 1 "/tmp/qz_stat1.immdb"
run_ab_stats "Bun    (SQLite SQL) 1w /api/stats"    $((p+1))  "/tmp/bn_stat1.db"    "/api/stats"     bun bench/rails/rails_bench.mjs serve $((p+1)) 1 "/tmp/bn_stat1.db"
run_ab_stats "Bun    (BLOB f64)   1w /api/stats/col" $((p+2)) "/tmp/bn_col1.db"     "/api/stats/col" bun bench/rails/rails_bench.mjs serve $((p+2)) 1 "/tmp/bn_col1.db"
run_ab_stats "Node   (SQLite SQL) 1w /api/stats"    $((p+3))  "/tmp/nd_stat1.db"    "/api/stats"     node --no-warnings bench/rails/rails_bench.mjs serve $((p+3)) 1 "/tmp/nd_stat1.db"
run_ab_stats "Node   (BLOB f64)   1w /api/stats/col" $((p+4)) "/tmp/nd_col1.db"     "/api/stats/col" node --no-warnings bench/rails/rails_bench.mjs serve $((p+4)) 1 "/tmp/nd_col1.db"

run_ab_stats "Quartz (immdb AVX2) 4w /api/stats"    $((p+5))  "/tmp/qz_stat4.immdb" "/api/stats"     ./quartz run examples/quartz_rails.qz serve $((p+5)) 4 "/tmp/qz_stat4.immdb"
run_ab_stats "Bun    (SQLite SQL) 4w /api/stats"    $((p+6))  "/tmp/bn_stat4.db"    "/api/stats"     bun bench/rails/rails_bench.mjs serve $((p+6)) 4 "/tmp/bn_stat4.db"
run_ab_stats "Bun    (BLOB f64)   4w /api/stats/col" $((p+7)) "/tmp/bn_col4.db"     "/api/stats/col" bun bench/rails/rails_bench.mjs serve $((p+7)) 4 "/tmp/bn_col4.db"
run_ab_stats "Node   (SQLite SQL) 4w /api/stats"    $((p+8))  "/tmp/nd_stat4.db"    "/api/stats"     node --no-warnings bench/rails/rails_bench.mjs serve $((p+8)) 4 "/tmp/nd_stat4.db"
run_ab_stats "Node   (BLOB f64)   4w /api/stats/col" $((p+9)) "/tmp/nd_col4.db"     "/api/stats/col" node --no-warnings bench/rails/rails_bench.mjs serve $((p+9)) 4 "/tmp/nd_col4.db"

echo ""
echo "=== Part B: Mixed Read/Write Live Load (4 workers, $MIX_REQS reqs, c=$CONC, ${WRITE_PCT}% durable POST writes) ==="
run_mixed "Quartz  4 workers mixed" $((p+10)) "/tmp/qz_mix4.immdb" ./quartz run examples/quartz_rails.qz serve $((p+10)) 4 "/tmp/qz_mix4.immdb"
run_mixed "Bun     4 workers mixed" $((p+11)) "/tmp/bn_mix4.db"    bun bench/rails/rails_bench.mjs serve $((p+11)) 4 "/tmp/bn_mix4.db"
run_mixed "Node    4 workers mixed" $((p+12)) "/tmp/nd_mix4.db"    node --no-warnings bench/rails/rails_bench.mjs serve $((p+12)) 4 "/tmp/nd_mix4.db"
