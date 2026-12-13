#!/usr/bin/env luajit
-- Run and compare all 14 Are We Fast Yet benchmarks (best of N full process runs, ms):
--   - Quartz --tier=interp (+/- superinstructions) vs luajit -joff
--   - Quartz JIT           (+/- superinstructions) vs luajit
--   - Quartz AOT           (`quartz aot` .qbin built once, untimed; timed: load + run) vs luajit
--   - node (V8) on the AWFY JavaScript harness, vs Quartz JIT and AOT
-- usage: luajit bench/awfy/run.lua [runs] [scale]
--   runs (default 3) is a maximum: each measurement stops repeating after AWFY_BUDGET_MS (default 1000) ms
--   The interpreter columns (Quartz --tier=interp, luajit -joff) run at scale 1 only: they compare interpreters
--   at startup sizes, and at scale 10 a single LuaJIT -joff havlak run takes ~30 s.
--   scale (default 1) multiplies every benchmark's iterations on both sides, so steady state outweighs
--   process startup and compilation
-- The reference harnesses come from a clone of the AWFY repository, in bench/awfy/ref (git-ignored) or $AWFY_REF:
--   git clone --depth 1 https://github.com/smarr/are-we-fast-yet bench/awfy/ref
-- The runner stops if the clone, luajit, or node is missing: a comparison is never silently left out.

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

-- Best of up to `runs` runs, stopping early once the runs so far took BUDGET_MS in total (always at least one):
-- fast cells get the full best-of-N, a cell that takes seconds per run (LuaJIT -joff on havlak) runs once.
local BUDGET_MS = tonumber(os.getenv("AWFY_BUDGET_MS")) or 1000
local function bench_cmd(argv, cwd, runs, expect_true)
  local best, spent = 1e9, 0
  for _ = 1, runs do
    if spent >= BUDGET_MS then break end
    local rc, dt, out, err = spawn(argv, cwd)
    spent = spent + dt
    if rc ~= 0 then error("cmd failed: " .. table.concat(argv, " ") .. "\n" .. out .. "\n" .. err) end
    if expect_true and out:gsub("%s+$", "") ~= "true" then
      error(("wrong output for %s: %q"):format(table.concat(argv, " "), out))
    end
    if dt < best then best = dt end
  end
  return best
end

local function gmean(xs)
  if #xs == 0 then return 0 / 0 end   -- a column not run at this scale prints nan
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
local AWFY_REF = os.getenv("AWFY_REF") or (ROOT .. "/bench/awfy/ref")
local AWFY_LUA = AWFY_REF .. "/benchmarks/Lua"
local AWFY_JS = AWFY_REF .. "/benchmarks/JavaScript"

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
local function have(cmd) local r = os.execute("command -v " .. cmd .. " >/dev/null 2>&1"); return r == 0 or r == true end
local function need(ok, what)
  if not ok then io.stderr:write("bench/awfy/run.lua: " .. what .. "\n"); os.exit(2) end
end
need(exists(AWFY_LUA .. "/harness.lua") and exists(AWFY_JS .. "/harness.js"),
  "no AWFY reference harnesses in " .. AWFY_REF ..
  "\n  git clone --depth 1 https://github.com/smarr/are-we-fast-yet " .. AWFY_REF)
need(have("luajit"), "luajit is not installed")
need(have("node"), "node is not installed")

local hdr = ("%-11s | %7s %7s %5s | %7s %7s || %7s %7s %5s | %7s %7s || %7s %7s || %7s %7s %7s"):format(
  "benchmark", "int-no", "int-sup", "sup", "lj-off", "int/ljo", "jit-no", "jit-sup", "sup", "luajit", "jit/lj",
  "aot", "aot/lj", "node", "jit/nd", "aot/nd")
print(hdr)
print(("-"):rep(#hdr))

local int_sups, int_ljo, jit_sups, jit_lj, aot_lj, jit_nd, aot_nd = {}, {}, {}, {}, {}, {}, {}
local AOT_DIR = os.getenv("TMPDIR") or "/tmp"
local function aot_build(name, qz)
  local qb = AOT_DIR .. "/awfy_" .. name .. ".qbin"
  local rc = spawn({ QUARTZ, "aot", qz, "-o", qb }, nil)
  if rc ~= 0 then error("aot failed: " .. qz) end
  return qb
end
for _, b in ipairs(BENCHMARKS) do
  local name, lclass, lnum, linner = b[1], b[2], b[3], b[4]
  local qz = AWFY_QZ .. "/" .. name .. ".qz"
  local sc = tostring(scale)
  local interp = scale == 1
  local in_ = interp and bench_cmd({ QUARTZ, "--tier=interp", "--no-super", qz, sc }, nil, runs, true) or 0/0
  local is_ = interp and bench_cmd({ QUARTZ, "--tier=interp", qz, sc }, nil, runs, true) or 0/0
  local jn = bench_cmd({ QUARTZ, "--no-super", qz, sc }, nil, runs, true)
  local js = bench_cmd({ QUARTZ, qz, sc }, nil, runs, true)
  local qb = aot_build(name, qz)
  local as = bench_cmd({ QUARTZ, qb, sc }, nil, runs, true)
  os.remove(qb)
  local ig, jg = in_ / is_, jn / js
  if interp then int_sups[#int_sups + 1] = ig end
  jit_sups[#jit_sups + 1] = jg
  local ln = tostring(lnum * scale)
  local ljo = interp and bench_cmd({ "luajit", "-joff", "harness.lua", lclass, ln, tostring(linner) }, AWFY_LUA, runs) or 0/0
  local lj = bench_cmd({ "luajit", "harness.lua", lclass, ln, tostring(linner) }, AWFY_LUA, runs)
  local nd = bench_cmd({ "node", "harness.js", lclass, ln, tostring(linner) }, AWFY_JS, runs)
  local ri, rj, ra, rjn, ran = ljo / is_, lj / js, lj / as, nd / js, nd / as
  if interp then int_ljo[#int_ljo + 1] = ri end
  jit_lj[#jit_lj + 1] = rj; aot_lj[#aot_lj + 1] = ra
  jit_nd[#jit_nd + 1] = rjn; aot_nd[#aot_nd + 1] = ran
  print(("%-11s | %6.1fm %6.1fm %4.2fx | %6.1fm %6.2fx || %6.1fm %6.1fm %4.2fx | %6.1fm %6.2fx || %6.1fm %6.2fx || %6.1fm %6.2fx %6.2fx"):format(
    name, in_, is_, ig, ljo, ri, jn, js, jg, lj, rj, as, ra, nd, rjn, ran))
  io.stdout:flush()
end

print(("-"):rep(#hdr))
print(("%-11s | %7s %7s %4.2fx | %7s %6.2fx || %7s %7s %4.2fx | %7s %6.2fx || %7s %6.2fx || %7s %6.2fx %6.2fx"):format(
  "geomean", "", "", gmean(int_sups), "", gmean(int_ljo), "", "", gmean(jit_sups), "", gmean(jit_lj), "", gmean(aot_lj),
  "", gmean(jit_nd), gmean(aot_nd)))
os.remove(OUT); os.remove(ERR)
