#!/bin/bash
# bench/rails/run_http.sh — Live HTTP/1.1 loopback benchmark via `ab` (keep-alive):
#   Quartz (`examples/quartz_rails.qz serve`) vs Bun (`Bun.serve`) vs Node (`node:http`)
set -euo pipefail
cd "$(dirname "$0")/../.."

REQS=${REQS:-40000}
CONC=${CONC:-32}
BASE_PORT=${BASE_PORT:-18800}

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

run_one() {
  local label="$1" port="$2" db="$3" path="$4"
  shift 4
  rm -f "$db" "$db-wal" "$db-shm"
  TMPDBS+=("$db")

  "$@" >/tmp/rails_srv_"$port".log 2>&1 &
  local pid=$!
  PIDS+=("$pid")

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
    cat /tmp/rails_srv_"$port".log || true
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    return 1
  fi

  # Warmup
  ab -q -k -n 4000 -c "$CONC" "http://127.0.0.1:${port}${path}" >/dev/null 2>&1 || true
  local out
  out=$(ab -k -n "$REQS" -c "$CONC" "http://127.0.0.1:${port}${path}" 2>&1)
  local rps p50 failed
  rps=$(echo "$out" | awk '/Requests per second:/ {print $4}')
  p50=$(echo "$out" | awk '/50%/ {print $2; exit}')
  failed=$(echo "$out" | awk '/Failed requests:/ {print $3}')
  printf "%-32s %12s req/s  (p50=%sms, failed=%s)\n" "$label" "$rps" "${p50:-?}" "${failed:-?}"

  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -f /tmp/rails_srv_"$port".log
}

echo "=== Live HTTP/1.1 Loopback (ab -k -n $REQS -c $CONC) ==="
echo "--- Endpoint: GET /posts (cached HTML + PRAGMA data_version) ---"
p=$BASE_PORT
run_one "Quartz  1 worker  /posts" $((p))   "/tmp/qz_http_1.db" "/posts" ./quartz run examples/quartz_rails.qz serve $((p)) 1 "/tmp/qz_http_1.db"
run_one "Bun     1 worker  /posts" $((p+1)) "/tmp/bn_http_1.db" "/posts" bun bench/rails/rails_bench.mjs serve $((p+1)) 1 "/tmp/bn_http_1.db"
run_one "Node    1 worker  /posts" $((p+2)) "/tmp/nd_http_1.db" "/posts" node --no-warnings bench/rails/rails_bench.mjs serve $((p+2)) 1 "/tmp/nd_http_1.db"

run_one "Quartz  4 workers /posts" $((p+3)) "/tmp/qz_http_4.db" "/posts" ./quartz run examples/quartz_rails.qz serve $((p+3)) 4 "/tmp/qz_http_4.db"
run_one "Bun     4 workers /posts" $((p+4)) "/tmp/bn_http_4.db" "/posts" bun bench/rails/rails_bench.mjs serve $((p+4)) 4 "/tmp/bn_http_4.db"
run_one "Node    4 workers /posts" $((p+5)) "/tmp/nd_http_4.db" "/posts" node --no-warnings bench/rails/rails_bench.mjs serve $((p+5)) 4 "/tmp/nd_http_4.db"

echo ""
echo "--- Endpoint: GET /api/posts/2 (uncached SQLite SELECT + JSON) ---"
run_one "Quartz  1 worker  /api/posts/2" $((p+6)) "/tmp/qz_http_api1.db" "/api/posts/2" ./quartz run examples/quartz_rails.qz serve $((p+6)) 1 "/tmp/qz_http_api1.db"
run_one "Bun     1 worker  /api/posts/2" $((p+7)) "/tmp/bn_http_api1.db" "/api/posts/2" bun bench/rails/rails_bench.mjs serve $((p+7)) 1 "/tmp/bn_http_api1.db"
run_one "Node    1 worker  /api/posts/2" $((p+8)) "/tmp/nd_http_api1.db" "/api/posts/2" node --no-warnings bench/rails/rails_bench.mjs serve $((p+8)) 1 "/tmp/nd_http_api1.db"

run_one "Quartz  4 workers /api/posts/2" $((p+9))  "/tmp/qz_http_api4.db" "/api/posts/2" ./quartz run examples/quartz_rails.qz serve $((p+9))  4 "/tmp/qz_http_api4.db"
run_one "Bun     4 workers /api/posts/2" $((p+10)) "/tmp/bn_http_api4.db" "/api/posts/2" bun bench/rails/rails_bench.mjs serve $((p+10)) 4 "/tmp/bn_http_api4.db"
run_one "Node    4 workers /api/posts/2" $((p+11)) "/tmp/nd_http_api4.db" "/api/posts/2" node --no-warnings bench/rails/rails_bench.mjs serve $((p+11)) 4 "/tmp/nd_http_api4.db"
