#!/usr/bin/env luajit
-- Differential fuzzing of the Quartz (.qz) front end: random programs (functions, calls in every operand
-- position, lets, ifs, objects, self tail loops) are evaluated here and run by `quartz` in several modes;
-- every output must match.  usage: luajit tests/fuzz_lang.lua [count] [seed]
-- Mismatching programs are kept in build/fuzz_lang/fail_N.qz.

local LIM = 2 ^ 29
local BIG = {}                                   -- raised when a value or the fuel runs out of range

local function choice(t) return t[math.random(#t)] end
local function randrange(n) return math.random(0, n - 1) end
local function chk(v)
  if math.abs(v) > LIM then error(BIG) end
  if v == 0 then return 0 end                    -- no -0: Quartz integers have none
  return v
end
local function append(t, x) local c = {} for i, v in ipairs(t) do c[i] = v end c[#c + 1] = x return c end

local Gen = {}
Gen.__index = Gen
local function new_gen() return setmetatable({ fns = {} }, Gen) end   -- fns: { name, params, kind, body }

-- one bare parameter, or a parenthesized list (SPEC §17.1)
function Gen:head(name, params)
  if #params == 1 and math.random() < 0.7 then return name .. " " .. params[1] end
  return name .. "(" .. table.concat(params, ", ") .. ")"
end

function Gen:expr(d, env)
  local c = d > 0 and randrange(12) or randrange(3)
  if c == 0 or (#env == 0 and c == 1) then return { "lit", choice({ math.random(-9, 9), math.random(-300, 300) }) } end
  if c == 1 or c == 2 then
    if #env > 0 then return { "var", choice(env) } end
    return { "lit", math.random(-5, 5) }
  end
  if c == 3 then return { "add", self:expr(d - 1, env), self:expr(d - 1, env) } end
  if c == 4 then return { "sub", self:expr(d - 1, env), self:expr(d - 1, env) } end
  if c == 5 then return { "mul", self:expr(d - 1, env), { "lit", math.random(-3, 3) } } end
  if c == 6 then
    return { "if", choice({ "<", "<=", ">", ">=", "==", "!=" }), self:expr(d - 1, env), self:expr(d - 1, env),
             self:expr(d - 1, env), self:expr(d - 1, env) }
  end
  if (c == 7 or c == 8) and #self.fns > 0 then
    local f = choice(self.fns)
    local args = {}
    for i = 1, #f.params do args[i] = self:expr(d - 1, env) end
    return { "call", f.name, args }
  end
  if c == 9 then
    local v = "v" .. randrange(1000)
    return { "letin", v, self:expr(d - 1, env), self:expr(d - 1, append(env, v)) }
  end
  if c == 10 then
    return { "obj", { { "x", self:expr(d - 1, env) }, { "y", self:expr(d - 1, env) } }, choice({ "x", "y" }), math.random() < 0.5 }
  end
  if c == 11 then return { "neg", self:expr(d - 1, env) } end
  return { "lit", math.random(-9, 9) }
end

function Gen:src(e)
  local k = e[1]
  if k == "lit" then return e[2] >= 0 and tostring(e[2]) or "(" .. e[2] .. ")" end
  if k == "var" then return e[2] end
  if k == "add" then return "(" .. self:src(e[2]) .. " + " .. self:src(e[3]) .. ")" end
  if k == "sub" then return "(" .. self:src(e[2]) .. " - " .. self:src(e[3]) .. ")" end
  if k == "mul" then return "(" .. self:src(e[2]) .. " * " .. self:src(e[3]) .. ")" end
  if k == "neg" then return "(-" .. self:src(e[2]) .. ")" end
  if k == "if" then
    return ("(if %s %s %s then %s else %s end)"):format(self:src(e[3]), e[2], self:src(e[4]), self:src(e[5]), self:src(e[6]))
  end
  if k == "call" then                            -- juxtaposition is unary; several arguments go in f(a, b)
    local args = e[3]
    if #args == 1 and math.random() < 0.6 then return "(" .. e[2] .. " " .. self:src(args[1]) .. ")" end
    if #args == 0 and math.random() < 0.5 then return "(" .. e[2] .. " ())" end
    local s = {}
    for i, a in ipairs(args) do s[i] = self:src(a) end
    return e[2] .. "(" .. table.concat(s, ", ") .. ")"
  end
  if k == "letin" then return ("(let %s = %s in %s end)"):format(e[2], self:src(e[3]), self:src(e[4])) end
  if k == "obj" then
    local s = {}
    for i, f in ipairs(e[2]) do s[i] = f[1] .. " = " .. self:src(f[2]) end
    return (e[4] and "(def %s end).%s" or "[%s].%s"):format(table.concat(s, ", "), e[3])
  end
  error("unknown node " .. k)
end

function Gen:ev(e, env, fuel)
  if fuel[1] <= 0 then error(BIG) end
  fuel[1] = fuel[1] - 1
  local k = e[1]
  if k == "lit" then return e[2] end
  if k == "var" then return env[e[2]] end
  if k == "add" then return chk(self:ev(e[2], env, fuel) + self:ev(e[3], env, fuel)) end
  if k == "sub" then return chk(self:ev(e[2], env, fuel) - self:ev(e[3], env, fuel)) end
  if k == "mul" then return chk(self:ev(e[2], env, fuel) * self:ev(e[3], env, fuel)) end
  if k == "neg" then return chk(-self:ev(e[2], env, fuel)) end
  if k == "if" then
    local a, b = self:ev(e[3], env, fuel), self:ev(e[4], env, fuel)
    local op, t = e[2], nil
    if op == "<" then t = a < b elseif op == "<=" then t = a <= b elseif op == ">" then t = a > b
    elseif op == ">=" then t = a >= b elseif op == "==" then t = a == b else t = a ~= b end
    return self:ev(t and e[5] or e[6], env, fuel)
  end
  if k == "call" then
    local args = {}
    for i, a in ipairs(e[3]) do args[i] = self:ev(a, env, fuel) end
    return self:call(e[2], args, fuel)
  end
  if k == "letin" then
    local v = self:ev(e[3], env, fuel)
    local env2 = {}
    for n, x in pairs(env) do env2[n] = x end
    env2[e[2]] = v
    return self:ev(e[4], env2, fuel)
  end
  if k == "obj" then
    local vals = {}
    for _, f in ipairs(e[2]) do vals[f[1]] = self:ev(f[2], env, fuel) end
    return vals[e[3]]
  end
end

function Gen:call(name, args, fuel)
  local f
  for _, g in ipairs(self.fns) do if g.name == name then f = g; break end end
  while true do
    local env = {}
    for i, p in ipairs(f.params) do env[p] = args[i] end
    if f.kind == "expr" then return self:ev(f.body, env, fuel) end
    if f.kind == "lines" then
      for _, l in ipairs(f.body.lets) do env[l[1]] = self:ev(l[2], env, fuel) end
      return self:ev(f.body.last, env, fuel)
    end
    -- loop: if i < n then self (i + 1) n (acc + step) else acc
    local i, n, acc = args[1], args[2], args[3]
    if i < n then args = { i + 1, n, chk(acc + self:ev(f.body, env, fuel)) } else return acc end
  end
end

function Gen:program()
  local out, expect = {}, {}
  for j = 0, math.random(2, 6) - 1 do
    local name = "f" .. j
    local kind = choice({ "expr", "lines", "loop" })
    if kind == "loop" then
      local params = { "i", "n", "acc" }
      local step = self:expr(2, params)
      self.fns[#self.fns + 1] = { name = name, params = params, kind = kind, body = step }
      out[#out + 1] = ("fun %s(i, n, acc) =\n  if i < n then %s(i + 1, n, acc + %s) else acc end\nend"):format(name, name, self:src(step))
    else
      local params = {}
      for k = 0, math.random(0, 5) - 1 do params[#params + 1] = "p" .. k end
      local body
      if kind == "expr" then
        body = self:expr(math.random(1, 4), params)
        if math.random() < 0.5 then out[#out + 1] = ("fun %s = %s"):format(self:head(name, params), self:src(body))
        else out[#out + 1] = ("let %s = do(%s) %s"):format(name, table.concat(params, ", "), self:src(body)) end
      else
        local env, lets, ls = { unpack(params) }, {}, {}
        for k = 0, math.random(1, 4) - 1 do
          local v = "l" .. k
          local e = self:expr(math.random(1, 3), env)
          lets[#lets + 1] = { v, e }; env[#env + 1] = v
          ls[#ls + 1] = ("  let %s = %s"):format(v, self:src(e))
        end
        local last = self:expr(math.random(1, 4), env)
        body = { lets = lets, last = last }
        out[#out + 1] = ("fun %s =\n%s\n  %s\nend"):format(self:head(name, params), table.concat(ls, "\n"), self:src(last))
      end
      self.fns[#self.fns + 1] = { name = name, params = params, kind = kind, body = body }
    end
  end
  for _ = 1, math.random(2, 6) do
    local e = self:expr(math.random(1, 5), {})
    out[#out + 1] = "print " .. self:src(e)
    expect[#expect + 1] = tostring(self:ev(e, {}, { 20000 }))
  end
  return table.concat(out, "\n") .. "\n", table.concat(expect, "\n")
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

local MODES = { "", "--no-facts", "--gc-stress", "--interp", "--tier=stack" }
local n = tonumber(arg[1]) or 300
math.randomseed(tonumber(arg[2]) or 1)
local dir = arg[0]:match("^(.*)/[^/]*$") or "."
local quartz = dir .. "/../quartz"
local path = os.tmpname()
os.execute("mkdir -p build/fuzz_lang")
local bad, done = 0, 0
while done < n do
  local g = new_gen()
  local ok, src, exp = pcall(g.program, g)
  if not ok then
    if src ~= BIG and not tostring(src):find("stack overflow") then error(src, 0) end
  else
    done = done + 1
    local f = io.open(path, "w"); f:write(src); f:close()
    for _, m in ipairs(MODES) do
      local p = io.popen(("timeout 60 %s %s %s 2>&1"):format(quartz, m, path))
      local got = trim(p:read("*a")); p:close()
      if got ~= exp then
        bad = bad + 1
        local keep = ("build/fuzz_lang/fail_%d.qz"):format(bad)
        local k = io.open(keep, "w"); k:write(src); k:close()
        print(("MISMATCH %s [%s]\n expected %q\n got      %q"):format(keep, m, exp:sub(1, 200), got:sub(1, 200)))
        break
      end
    end
  end
end
os.remove(path)
print(("%d programs x %d modes: %d mismatches"):format(n, #MODES, bad))
os.exit(bad > 0 and 1 or 0)
