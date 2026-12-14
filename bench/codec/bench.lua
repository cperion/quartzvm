-- bench/codec/bench.lua — hand-written decoder for the trades.bin format (LuaJIT ffi casts); best of 5, same checksum as bench.qz.
local ffi = require("ffi")
ffi.cdef[[ typedef struct { long s, ns; } ts_t; int clock_gettime(int, ts_t*); ]]
local tsv = ffi.new("ts_t")
local function now() ffi.C.clock_gettime(1, tsv); return tonumber(tsv.s) + tonumber(tsv.ns) * 1e-9 end
local f = assert(io.open(arg[1] or "/tmp/codec/trades.bin", "rb")); local s = f:read("*a"); f:close()
local bit = require("bit")
local u8 = ffi.cast("const uint8_t*", s)
local function i32(p) return ffi.cast("const int32_t*", u8 + p)[0] end
local function f64(p) return ffi.cast("const double*", u8 + p)[0] end
local function varint(p)
  local v, sh = 0, 0
  while true do
    local x = u8[p]; p = p + 1
    v = bit.bor(v, bit.lshift(bit.band(x, 127), sh)); sh = sh + 7
    if x < 128 then return v, p end
  end
end
local function run()
  local pos, sum, n = 0, 0, #s
  while pos < n do
    local len = i32(pos); local p = pos + 4
    local id; id, p = varint(p)
    local ts = i32(p); p = p + 4
    local vl; vl, p = varint(p)
    local venue = ffi.string(u8 + p, vl); p = p + vl
    local qty; qty, p = varint(p)
    p = p + 4
    local zz; zz, p = varint(p)
    local price = { mantissa = bit.bxor(bit.rshift(zz, 1), -bit.band(zz, 1)), exponent = u8[p] }; p = p + 1
    local fee = f64(p); p = p + 8
    local cn; cn, p = varint(p)
    local curve = ffi.new("double[?]", cn)
    for i = 0, cn - 1 do curve[i] = f64(p + i * 8) end
    local t = { id = id, ts = ts, venue = venue, qty = qty, price = price, fee = fee, curve = curve, ncurve = cn }
    sum = sum + t.id + t.ts % 1000 + #t.venue + t.qty % 1000 + math.fmod(t.price.mantissa, 1000) + t.price.exponent +
          math.floor(t.fee) + math.floor(t.curve[0]) + t.ncurve
    pos = pos + 4 + len
  end
  return sum
end
local best, r = 1e9, 0
for _ = 1, 5 do local t0 = now(); r = run(); best = math.min(best, now() - t0) end
print(string.format("luajit: %.1f ms, %d MB/s, checksum %.1f", best * 1000, math.floor(#s / 1048576 / best), r))
