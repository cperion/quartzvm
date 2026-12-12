-- bench/ffi_calls.lua — raw C call overhead: 10M calls to libm `hypot` through LuaJIT `ffi`
-- (vs bench/ffi_calls.qz). Usage: luajit bench/ffi_calls.lua
local ffi = require("ffi")
ffi.cdef [[
double hypot(double, double);
typedef struct { long tv_sec; long tv_nsec; } ts_t;
int clock_gettime(int clk, ts_t *ts);
]]
local C = ffi.C
local ts = ffi.new("ts_t")
local function now() C.clock_gettime(1, ts); return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9 end
local function calls(n)
  local acc = 0.0
  for i = 0, n - 1 do acc = acc + C.hypot(i, 1.0) end
  return acc
end
local N = 10000000
local best, acc = 1e9, 0
for _ = 1, 3 do
  local t0 = now()
  acc = calls(N)
  best = math.min(best, now() - t0)
end
print(("10M hypot calls: %.1f ms (%.2f ns/call) acc=%.10g"):format(best * 1e3, best * 1e9 / N, acc))
