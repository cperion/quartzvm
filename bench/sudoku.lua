-- sudoku.lua — examples/sudoku.qz on LuaJIT, line for line (0-based tables via offsets)
-- Same puzzles, same search: both print the same node count.
--   luajit bench/sudoku.lua 5      vs      ./quartz examples/sudoku.qz 5
local bit = require("bit")
local band, bor, bxor, lshift = bit.band, bit.bor, bit.bxor, bit.lshift

local units = {}
local digit_of = {}
for cell = 0, 80 do
  local r = math.floor(cell / 9)
  local c = cell % 9
  units[3 * cell] = r
  units[3 * cell + 1] = 9 + c
  units[3 * cell + 2] = 18 + math.floor(r / 3) * 3 + math.floor(c / 3)
end
for k = 0, 8 do digit_of[lshift(1, k)] = k + 1 end

local function popcount(x)
  local n = 0
  while x ~= 0 do x = band(x, x - 1); n = n + 1 end
  return n
end

local function solve(g, masks, st)
  st[0] = st[0] + 1
  local best, best_n, best_m = -1, 10, 0
  local i = 0
  while i < 81 and best_n > 1 do
    if g[i] == 0 then
      local u = 3 * i
      local m = bxor(511, bor(masks[units[u]], masks[units[u + 1]], masks[units[u + 2]]))
      local n = popcount(m)
      if n < best_n then best, best_n, best_m = i, n, m end
    end
    i = i + 1
  end
  if best < 0 then return true end
  if best_n == 0 then return false end
  local u = 3 * best
  local r, c, b = units[u], units[u + 1], units[u + 2]
  local m = best_m
  while m ~= 0 do
    local lo = band(m, -m)
    m = bxor(m, lo)
    g[best] = lo
    masks[r] = bor(masks[r], lo); masks[c] = bor(masks[c], lo); masks[b] = bor(masks[b], lo)
    if solve(g, masks, st) then return true end
    masks[r] = bxor(masks[r], lo); masks[c] = bxor(masks[c], lo); masks[b] = bxor(masks[b], lo)
  end
  g[best] = 0
  return false
end

local function load(puzzle, g, masks)
  for i = 0, 80 do
    local ch = puzzle:byte(i + 1)
    local v = 0
    if ch >= 49 and ch <= 57 then v = lshift(1, ch - 49) end
    g[i] = v
    if v ~= 0 then
      local u = 3 * i
      masks[units[u]] = bor(masks[units[u]], v)
      masks[units[u + 1]] = bor(masks[units[u + 1]], v)
      masks[units[u + 2]] = bor(masks[units[u + 2]], v)
    end
  end
end

local PUZZLES = {
  "8..........36......7..9.2...5...7.......457.....1...3...1....68..85...1..9....4..",
  "4.....8.5.3..........7......2.....6.....8.4......1.......6.3.7.5..2.....1.4......",
  "52...6.........7.13...........4..8..6......5...........418.........3..2...87.....",
  "6.....8.3.4.7.................5.4.7.3..2.....1.6.......2.....5.....8.6......1....",
  "48.3............71.2.......7.5....6....2..8.............1.76...3.....4......5....",
  "....14....3....2...7..........9...3.6.1.............8.2.....1.4....5.6.....7.8...",
  ".....6....59.....82....8....45........3........6..3.54...325..6..................",
}

local ROUNDS = tonumber(arg[1]) or 3
local g, masks, st = {}, {}, {}
local nodes = 0
local t0 = os.clock()
for round = 1, ROUNDS do
  for p = 1, #PUZZLES do
    for j = 0, 26 do masks[j] = 0 end
    load(PUZZLES[p], g, masks)
    st[0] = 0
    assert(solve(g, masks, st))
    nodes = nodes + st[0]
  end
end
local dt = os.clock() - t0
print(("solved %d puzzles | %d search nodes in %d ms = %dk nodes/s"):format(ROUNDS * #PUZZLES, nodes, dt * 1000, nodes / dt / 1000))
