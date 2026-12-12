-- bench/gen_csv.lua — deterministic RFC 4180 input for bench/csv2json.{qz,lua}: CRLF rows, quoted fields with
-- commas, doubled quotes and embedded line breaks, empty fields, booleans, ints, decimals, non-ASCII text.
-- Usage: luajit bench/gen_csv.lua [rows] > /tmp/bench.csv      (default 300000 rows, ~17 MB)
local rows = tonumber(arg[1]) or 300000
local seed = 42
local function rnd(n) seed = (seed * 1103515245 + 12345) % 2147483648; return math.floor(seed / 65536) % n end
local names  = { "Alice", "Bob", "Chloé", "Dmitri", "Eve", "François", "Grace", "Héloïse", "Ivan", "Jun" }
local cities = { "Paris", '"New York, NY"', "São Paulo", "Tokyo", "Berlin", "Lagos", '"""The"" Hague"', "Montréal" }
local notes  = { "", "ok", "needs review", '"multi\nline, quoted"', "vip", "n/a" }
local out, w = io.stdout, {}
out:write("id,name,city,age,score,active,note,joined\r\n")
for i = 0, rows - 1 do
  w[#w + 1] = string.format("%d,%s,%s,%d,%d.%03d,%s,%s,2026-%02d-%02d\r\n", i, names[rnd(10) + 1],
    cities[rnd(8) + 1], 18 + rnd(73), rnd(100), rnd(1000), rnd(2) == 0 and "true" or "false",
    notes[rnd(6) + 1], 1 + rnd(12), 1 + rnd(28))
  if #w == 4096 then out:write(table.concat(w)); w = {} end
end
out:write(table.concat(w))
