-- bench/csv2json.lua — examples/csv2json.qz written idiomatically for LuaJIT (same reader, value rules and output,
-- byte-identical). Prints the best of 5 conversions. Usage: luajit bench/csv2json.lua in.csv out.json
local ffi = require("ffi")
ffi.cdef [[
typedef struct { long tv_sec; long tv_nsec; } ts_t;
int clock_gettime(int clk, ts_t *ts);
]]
local function now()
  local t = ffi.new("ts_t"); ffi.C.clock_gettime(1, t)
  return tonumber(t.tv_sec) + tonumber(t.tv_nsec) / 1e9
end

local byte, sub, find, gsub, format = string.byte, string.sub, string.find, string.gsub, string.format
local concat = table.concat

local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
              ['\b'] = '\\b', ['\f'] = '\\f' }
local function esc_char(c) return ESC[c] or format('\\u%04x', byte(c)) end
local function json_string(t)
  if not find(t, '[%c"\\]') then return t, true end            -- nothing to escape: the text itself
  return gsub(t, '[%c"\\]', esc_char), true
end

local function is_number(t)
  local c = byte(t, 1)
  if not (c == 45 or (c >= 48 and c <= 57)) then return false end
  local m = t:match('^%-?0') or t:match('^%-?[1-9]%d*')
  if not m then return false end
  local r = sub(t, #m + 1)
  local f = r:match('^%.%d+'); if f then r = sub(r, #f + 1) end
  local e = r:match('^[eE][+-]?%d+'); if e then r = sub(r, #e + 1) end
  return r == ''
end

-- the value's text, and whether it goes between quotes
local function value(t)
  if t == '' then return 'null', false end
  if t == 'true' or t == 'false' or is_number(t) then return t, false end
  return json_string(t)
end

local function csv_to_json(s)
  local n = #s
  local out, no = {}, 0
  local keys, header, col, rows = {}, true, 0, 0
  local i = 1
  local function field(t)
    if header then keys[#keys + 1] = '"' .. (json_string(t)) .. '": '
    else
      col = col + 1
      if col > #keys then error("row has more fields than the header") end
      local v, q = value(t)
      out[no + 1] = col == 1 and (rows == 0 and '[\n  {' or ',\n  {') or ', '
      out[no + 2] = keys[col]
      if q then out[no + 3] = '"'; out[no + 4] = v; out[no + 5] = '"'; no = no + 5
      else out[no + 3] = v; no = no + 3 end
      return
    end
    col = col + 1
  end
  local function row()
    if header then header = false
    else
      if col ~= #keys then error("row field count differs from the header") end
      no = no + 1; out[no] = '}'
      rows = rows + 1
    end
    col = 0
  end
  while i <= n do
    local t
    if byte(s, i) == 34 then
      local j = i + 1
      local parts = nil
      while true do
        local q = find(s, '"', j, true)
        if not q then error("unterminated quoted field") end
        if byte(s, q + 1) == 34 then
          parts = parts or {}; parts[#parts + 1] = sub(s, j, q); j = q + 2
        else
          if parts then parts[#parts + 1] = sub(s, j, q - 1); t = concat(parts) else t = sub(s, j, q - 1) end
          i = q + 1
          break
        end
      end
    else
      local j = find(s, '[,\r\n]', i) or n + 1
      t = sub(s, i, j - 1)
      i = j
    end
    field(t)
    if i > n then row()
    else
      local c = byte(s, i)
      if c == 44 then
        i = i + 1
        if i > n then field(''); row() end
      elseif c == 10 or c == 13 then
        if c == 13 then i = i + 1 end
        if byte(s, i) == 10 then i = i + 1 end
        row()
      else
        error("unexpected byte after a quoted field")
      end
    end
  end
  no = no + 1; out[no] = rows == 0 and '[]\n' or '\n]\n'
  return concat(out)
end

local f = assert(io.open(arg[1], 'rb')); local src = f:read('*a'); f:close()
local best, res = 1e9, nil
for _ = 1, 5 do
  local t = now(); res = csv_to_json(src); best = math.min(best, now() - t)
end
local o = assert(io.open(arg[2], 'wb')); o:write(res); o:close()
io.stderr:write(format("luajit: %.1f ms, %.1f MB/s\n", best * 1000, #src / 1048576 / best))
