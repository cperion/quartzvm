-- bench/gen_log.lua — deterministic web access log for bench/actors_pipeline.{qz,js}:
--   "<ip> <method> <path> <status> <bytes> <ms>" per line, LF line ends.
-- Usage: luajit bench/gen_log.lua [lines] > /tmp/access.log      (default 1000000 lines, ~45 MB)
local lines = tonumber(arg[1]) or 1000000
local seed = 7
local function rnd(n) seed = (seed * 1103515245 + 12345) % 2147483648; return math.floor(seed / 65536) % n end
local methods = { "GET", "GET", "GET", "POST", "PUT", "DELETE" }
local roots = { "/api/items/", "/api/users/", "/static/img/", "/search?q=", "/api/orders/" }
local statuses = { 200, 200, 200, 200, 200, 201, 304, 404, 500 }
local out, w = io.stdout, {}
for _ = 1, lines do
  w[#w + 1] = string.format("10.%d.%d.%d %s %s%d %d %d %d.%03d\n", rnd(4), rnd(256), rnd(256),
    methods[rnd(#methods) + 1], roots[rnd(#roots) + 1], rnd(5000), statuses[rnd(#statuses) + 1],
    200 + rnd(50000), rnd(300), rnd(1000))
  if #w == 4096 then out:write(table.concat(w)); w = {} end
end
out:write(table.concat(w))
