#!/usr/bin/env luajit
-- Run and compare all 14 Are We Fast Yet benchmarks (best of N full process runs, ms):
--   - Quartz --tier=interp (+/- superinstructions) vs luajit -joff
--   - Quartz JIT           (+/- superinstructions) vs luajit
-- usage: luajit bench/awfy/run.lua [runs] [scale]
--   scale (default 1) multiplies every benchmark's iterations on both sides, so steady state outweighs
--   process startup and compilation

local ffi = require("ffi")
local bit = require("bit")
ffi.cdef [[
typedef struct { long tv_sec; long tv_nsec; } qz_timespec;
int clock_gettime(int clk, qz_timespec *ts);
typedef struct { char opaque[80]; } posix_spawn_file_actions_t;
int posix_spawn_file_actions_init(posix_spawn_file_actions_t *fa);
int posix_spawn_file_actions_destroy(posix_spawn_file_actions_t *fa);
int posix_spawn_file_actions_addopen(posix_spawn_file_actions_t *fa, int fd, const char *path, int oflag, int mode);
int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *fa, const char *path);
int posix_spawnp(int *pid, const char *file, const posix_spawn_file_actions_t *fa, const void *attrp,
                 char *const argv[], char *const envp[]);
int waitpid(int pid, int *status, int options);
extern char **environ;
]]

local CLOCK_MONOTONIC = 1
local O_WRONLY_CREAT_TRUNC = 1 + 64 + 512

local function now_ms()
  local ts = ffi.new("qz_timespec")
  ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
  return tonumber(ts.tv_sec) * 1000 + tonumber(ts.tv_nsec) / 1e6
end

local function slurp(p) local f = io.open(p); local s = f:read("*a"); f:close(); return s end

local OUT, ERR = os.tmpname(), os.tmpname()

-- run argv directly (no shell) in cwd; returns exit code, wall ms, stdout, stderr
local function spawn(argv, cwd)
  local cargs, keep = ffi.new("char*[?]", #argv + 1), {}
  for i, a in ipairs(argv) do
    local s = ffi.new("char[?]", #a + 1, a); keep[i] = s; cargs[i - 1] = s
  end
  local fa = ffi.new("posix_spawn_file_actions_t")
  ffi.C.posix_spawn_file_actions_init(fa)
  ffi.C.posix_spawn_file_actions_addopen(fa, 1, OUT, O_WRONLY_CREAT_TRUNC, 420)
  ffi.C.posix_spawn_file_actions_addopen(fa, 2, ERR, O_WRONLY_CREAT_TRUNC, 420)
  if cwd then ffi.C.posix_spawn_file_actions_addchdir_np(fa, cwd) end
  local pid, status = ffi.new("int[1]"), ffi.new("int[1]")
  local t0 = now_ms()
  if ffi.C.posix_spawnp(pid, argv[1], fa, nil, cargs, ffi.C.environ) ~= 0 then error("cannot run " .. argv[1]) end
  ffi.C.waitpid(pid[0], status, 0)
  local dt = now_ms() - t0
  ffi.C.posix_spawn_file_actions_destroy(fa)
  local st = status[0]
  local rc = bit.band(st, 0x7f) == 0 and bit.band(bit.rshift(st, 8), 0xff) or 128 + bit.band(st, 0x7f)
  return rc, dt, slurp(OUT), slurp(ERR)
end

local function bench_cmd(argv, cwd, runs, expect_true)
  local best = 1e9
  for _ = 1, runs do
    local rc, dt, out, err = spawn(argv, cwd)
    if rc ~= 0 then error("cmd failed: " .. table.concat(argv, " ") .. "\n" .. out .. "\n" .. err) end
    if expect_true and out:gsub("%s+$", "") ~= "true" then
      error(("wrong output for %s: %q"):format(table.concat(argv, " "), out))
    end
    if dt < best then best = dt end
  end
  return best
end

local function gmean(xs)
  local p = 1
  for _, x in ipairs(xs) do p = p * x end
  return p ^ (1 / #xs)
end

local function realpath(p)
  local h = io.popen("realpath '" .. p .. "'"); local r = h:read("*l"); h:close(); return r
end

local SELF = realpath(arg[0])
local ROOT = SELF:match("^(.*)/bench/awfy/[^/]*$")
local QUARTZ = ROOT .. "/quartz"
local AWFY_QZ = ROOT .. "/bench/awfy"
local AWFY_LUA = "/tmp/awfy/benchmarks/Lua"

-- { qz name, lua benchmark name, lua num_iters, lua inner_iters }
local BENCHMARKS = {
  { "bounce", "Bounce", 1, 100 }, { "list", "List", 1, 100 }, { "mandelbrot", "Mandelbrot", 1, 500 },
  { "nbody", "NBody", 1, 250000 }, { "permute", "Permute", 1, 100 }, { "queens", "Queens", 1, 100 },
  { "sieve", "Sieve", 1, 200 }, { "storage", "Storage", 1, 100 }, { "towers", "Towers", 1, 100 },
  { "richards", "Richards", 1, 2 }, { "deltablue", "DeltaBlue", 5, 100 }, { "json", "Json", 1, 5 },
  { "cd", "CD", 1, 100 }, { "havlak", "Havlak", 1, 1 },
}

local runs = tonumber(arg[1]) or 3
local scale = tonumber(arg[2]) or 1
local function exists(p) local f = io.open(p); if f then f:close() end; return f ~= nil end
local has_lj = os.execute("command -v luajit >/dev/null 2>&1")
has_lj = (has_lj == 0 or has_lj == true) and exists(AWFY_LUA .. "/harness.lua")

local hdr = ("%-11s | %7s %7s %5s | %7s %7s || %7s %7s %5s | %7s %7s"):format(
  "benchmark", "int-no", "int-sup", "sup", "lj-off", "int/ljo", "jit-no", "jit-sup", "sup", "luajit", "jit/lj")
print(hdr)
print(("-"):rep(#hdr))

local int_sups, int_ljo, jit_sups, jit_lj = {}, {}, {}, {}
for _, b in ipairs(BENCHMARKS) do
  local name, lclass, lnum, linner = b[1], b[2], b[3], b[4]
  local qz = AWFY_QZ .. "/" .. name .. ".qz"
  local sc = tostring(scale)
  local in_ = bench_cmd({ QUARTZ, "--tier=interp", "--no-super", qz, sc }, nil, runs, true)
  local is_ = bench_cmd({ QUARTZ, "--tier=interp", qz, sc }, nil, runs, true)
  local jn = bench_cmd({ QUARTZ, "--no-super", qz, sc }, nil, runs, true)
  local js = bench_cmd({ QUARTZ, qz, sc }, nil, runs, true)
  local ig, jg = in_ / is_, jn / js
  int_sups[#int_sups + 1] = ig; jit_sups[#jit_sups + 1] = jg
  if has_lj then
    local ln = tostring(lnum * scale)
    local ljo = bench_cmd({ "luajit", "-joff", "harness.lua", lclass, ln, tostring(linner) }, AWFY_LUA, runs)
    local lj = bench_cmd({ "luajit", "harness.lua", lclass, ln, tostring(linner) }, AWFY_LUA, runs)
    local ri, rj = ljo / is_, lj / js
    int_ljo[#int_ljo + 1] = ri; jit_lj[#jit_lj + 1] = rj
    print(("%-11s | %6.1fm %6.1fm %4.2fx | %6.1fm %6.2fx || %6.1fm %6.1fm %4.2fx | %6.1fm %6.2fx"):format(
      name, in_, is_, ig, ljo, ri, jn, js, jg, lj, rj))
  else
    print(("%-11s | %6.1fm %6.1fm %4.2fx | %7s %7s || %6.1fm %6.1fm %4.2fx | %7s %7s"):format(
      name, in_, is_, ig, "n/a", "n/a", jn, js, jg, "n/a", "n/a"))
  end
  io.stdout:flush()
end

print(("-"):rep(#hdr))
if has_lj then
  print(("%-11s | %7s %7s %4.2fx | %7s %6.2fx || %7s %7s %4.2fx | %7s %6.2fx"):format(
    "geomean", "", "", gmean(int_sups), "", gmean(int_ljo), "", "", gmean(jit_sups), "", gmean(jit_lj)))
else
  print(("%-11s | %7s %7s %4.2fx | %7s %7s || %7s %7s %4.2fx | %7s %7s"):format(
    "geomean", "", "", gmean(int_sups), "", "", "", "", gmean(jit_sups), "", ""))
end
os.remove(OUT); os.remove(ERR)
