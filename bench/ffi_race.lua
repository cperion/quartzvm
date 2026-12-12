-- bench/ffi_race.lua — bench/ffi_race.c in idiomatic LuaJIT: AoS over an `ffi` C struct array, SoA over
-- `double[?]` arrays. Same workload, same checksums. Usage: luajit bench/ffi_race.lua
local ffi = require("ffi")
ffi.cdef [[
typedef struct { double x, y, vx, vy, m; } Particle;
typedef struct { long tv_sec; long tv_nsec; } ts_t;
int clock_gettime(int clk, ts_t *ts);
]]
local ts = ffi.new("ts_t")
local function now() ffi.C.clock_gettime(1, ts); return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9 end

local N, STEPS, DT = 200000, 50, 0.005

local function init_aos(ps, n)
  for i = 0, n - 1 do
    local f = i / n
    local x = -1.8 + 3.6 * f
    local y = -1.5 + 3.0 * ((i * 97 % n) / n)
    local p = ps[i]
    p.x, p.y, p.vx, p.vy, p.m = x, y, 0.4 * y, -0.4 * x, 1.0 + 0.5 * f
  end
end

local function step_aos(ps, n, dt)
  for i = 0, n - 1 do
    local p = ps[i]
    local x, y, vx, vy = p.x, p.y, p.vx, p.vy
    local inv = 1.0 / (x * x + y * y + 0.25)
    vx = vx + ((-1.5 * x - 0.8 * y) * inv - 0.02 * vx) * dt
    vy = vy + ((-1.5 * y + 0.8 * x) * inv - 0.02 * vy) * dt
    x = x + vx * dt
    y = y + vy * dt
    if x > 2.0 then x = 2.0; vx = -0.9 * vx elseif x < -2.0 then x = -2.0; vx = -0.9 * vx end
    if y > 2.0 then y = 2.0; vy = -0.9 * vy elseif y < -2.0 then y = -2.0; vy = -0.9 * vy end
    p.x, p.y, p.vx, p.vy = x, y, vx, vy
  end
end

local function checksum_aos(ps, n)
  local s = 0.0
  for i = 0, n - 1 do
    local p = ps[i]
    s = s + p.x + p.y + 0.5 * p.m * (p.vx * p.vx + p.vy * p.vy)
  end
  return s
end

local function init_soa(xs, ys, vxs, vys, ms, n)
  for i = 0, n - 1 do
    local f = i / n
    local x = -1.8 + 3.6 * f
    local y = -1.5 + 3.0 * ((i * 97 % n) / n)
    xs[i], ys[i], vxs[i], vys[i], ms[i] = x, y, 0.4 * y, -0.4 * x, 1.0 + 0.5 * f
  end
end

local function step_vx(vxs, xs, ys, dt, n)
  for i = 0, n - 1 do vxs[i] = vxs[i] + (-1.5 * xs[i] - 0.8 * ys[i] - 0.02 * vxs[i]) * dt end
end
local function step_vy(vys, xs, ys, dt, n)
  for i = 0, n - 1 do vys[i] = vys[i] + (-1.5 * ys[i] + 0.8 * xs[i] - 0.02 * vys[i]) * dt end
end
local function step_pos(pos, vel, dt, n)
  for i = 0, n - 1 do pos[i] = pos[i] + vel[i] * dt end
end
local function checksum_soa(xs, ys, vxs, vys, ms, n)
  local s = 0.0
  for i = 0, n - 1 do s = s + xs[i] + ys[i] + 0.5 * ms[i] * (vxs[i] * vxs[i] + vys[i] * vys[i]) end
  return s
end

local psteps = N * STEPS
local ps = ffi.new("Particle[?]", N)
init_aos(ps, N); for _ = 1, STEPS do step_aos(ps, N, DT) end
local best_aos, chk_aos = 1e9, 0
for _ = 1, 3 do
  init_aos(ps, N)
  local t0 = now()
  for _ = 1, STEPS do step_aos(ps, N, DT) end
  best_aos = math.min(best_aos, now() - t0)
  chk_aos = checksum_aos(ps, N)
end

local xs, ys = ffi.new("double[?]", N), ffi.new("double[?]", N)
local vxs, vys, ms = ffi.new("double[?]", N), ffi.new("double[?]", N), ffi.new("double[?]", N)
local function soa_steps()
  for _ = 1, STEPS do
    step_vx(vxs, xs, ys, DT, N); step_vy(vys, xs, ys, DT, N)
    step_pos(xs, vxs, DT, N); step_pos(ys, vys, DT, N)
  end
end
init_soa(xs, ys, vxs, vys, ms, N); soa_steps()
local best_soa, chk_soa = 1e9, 0
for _ = 1, 3 do
  init_soa(xs, ys, vxs, vys, ms, N)
  local t0 = now()
  soa_steps()
  best_soa = math.min(best_soa, now() - t0)
  chk_soa = checksum_soa(xs, ys, vxs, vys, ms, N)
end

print(("AoS (ffi struct): %.3f ms (%.1f M psteps/s) chk=%.15g"):format(best_aos * 1e3, psteps / (best_aos * 1e6), chk_aos))
print(("SoA (ffi double): %.3f ms (%.1f M psteps/s) chk=%.15g"):format(best_soa * 1e3, psteps / (best_soa * 1e6), chk_soa))
