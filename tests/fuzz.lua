#!/usr/bin/env luajit
-- Differential fuzzer: random verified programs, JIT (all modes) vs oracle (SPEC §14).
-- usage: luajit tests/fuzz.lua [count] [seed]

local FIELDS = { "a", "b", "c", "d", "e", "f" }

local function choice(t) return t[math.random(#t)] end
local function randrange(n) return math.random(0, n - 1) end
local function copy(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end
local function same(a, b, n) for i = 0, n - 1 do if a[i] ~= b[i] then return false end end return true end

-- value typing of registers / locals: "none" = undefined, "num", "any", "obj"
local function meet(xs, ys, n)
  local m = {}
  for i = 0, n - 1 do
    local x, y = xs[i], ys[i]
    if x == y then m[i] = x elseif x == "none" or y == "none" then m[i] = "none" else m[i] = "any" end
  end
  return m
end

local Gen = {}
Gen.__index = Gen

local function new_gen(nlocals, nargs, callees)
  local g = setmetatable({ out = {}, lbl = 0, nlocals = nlocals, callees = callees,
                           regs = {}, locs = {}, reserved = {} }, Gen)
  for i = 0, 7 do g.regs[i] = i < nargs and "num" or "none" end
  for i = 0, nlocals - 1 do g.locs[i] = "any" end
  return g
end

function Gen:emit(s) self.out[#self.out + 1] = "    " .. s end
function Gen:label() self.lbl = self.lbl + 1; return "L" .. self.lbl end

function Gen:numsrc()
  local c, l = {}, {}
  for i = 0, 7 do if self.regs[i] == "num" then c[#c + 1] = i end end
  for i = 0, self.nlocals - 1 do if self.locs[i] == "num" then l[#l + 1] = i end end
  return c, l
end

-- push a value; returns its type
function Gen:leaf(want)
  local c, l = self:numsrc()
  local opts = { "i", "k" }
  if #c > 0 then opts[#opts + 1] = "r"; opts[#opts + 1] = "r" end
  if #l > 0 then opts[#opts + 1] = "l"; opts[#opts + 1] = "l" end
  if want == "any" then for _, o in ipairs({ "nil", "bool", "anyr", "anyl", "field" }) do opts[#opts + 1] = o end end
  local o = choice(opts)
  if o == "i" then
    self:emit("push.i " .. choice({ 0, 1, 2, -1, 7, 100, 127, -128, math.random(-120, 120) })); return "num"
  elseif o == "k" then
    self:emit("push.k " .. choice({ "2147483647", "-2147483648", "65536", "0.5", "-3.25", "1e300", "0.0", "-0.0", "3", "1000000" }))
    return "num"
  elseif o == "r" then self:emit("push.r r" .. choice(c)); return "num"
  elseif o == "l" then self:emit("push.l " .. choice(l)); return "num"
  elseif o == "nil" then self:emit("push.nil ()"); return "any"
  elseif o == "bool" then self:emit(choice({ "push.true ()", "push.false ()" })); return "any"
  elseif o == "anyr" then
    local d = {}
    for i = 0, 7 do if self.regs[i] ~= "none" then d[#d + 1] = i end end
    if #d > 0 then self:emit("push.r r" .. choice(d)) else self:emit("push.nil ()") end
    return "any"
  elseif o == "anyl" then
    if self.nlocals > 0 then self:emit("push.l " .. randrange(self.nlocals)) else self:emit("push.nil ()") end
    return "any"
  else -- field
    local objs = {}
    for i = 0, self.nlocals - 1 do if self.locs[i] == "obj" then objs[#objs + 1] = i end end
    if #objs > 0 then self:emit(("obj.get (local.get %d) sym.%s"):format(choice(objs), choice(FIELDS)))
    else self:emit("push.nil ()") end
    return "any"
  end
end

-- push an expression at stack height h
function Gen:expr(h, want, budget)
  if budget <= 0 or h >= 3 or math.random() < 0.3 then return self:leaf(want) end
  local k = math.random()
  if want == "num" then k = choice({ 0.1, 0.7, 0.9, 0.95 }) end   -- only number-producing forms
  if k < 0.45 and h + 2 <= 3 then                                   -- binary arithmetic
    self:expr(h, "num", budget - 1); self:expr(h + 1, "num", budget - 1)
    self:emit(choice({ "add.s ()", "sub.s ()", "mul.s ()", "add.s ()", "sub.s ()", "mul.s ()", "div.s ()" })); return "num"
  end
  if k < 0.65 and h + 2 <= 3 then                                   -- comparison
    if math.random() < 0.6 then
      self:expr(h, "num", budget - 1); self:expr(h + 1, "num", budget - 1)
      self:emit(choice({ "lt.s ()", "le.s ()", "gt.s ()", "ge.s ()", "eq.s ()", "ne.s ()" }))
    else
      self:expr(h, "any", budget - 1); self:expr(h + 1, "any", budget - 1)
      self:emit(choice({ "eq.s ()", "ne.s ()" }))
    end
    return "any"
  end
  if k < 0.8 then
    self:expr(h, "num", budget - 1)
    self:emit(choice({ "add.si " .. math.random(-100, 100), "sub.si " .. math.random(-100, 100),
                       "mul.si " .. math.random(-9, 9), "neg.s ()" }))
    return "num"
  end
  if k < 0.88 then self:expr(h, "any", budget - 1); self:emit("not.s ()"); return "any" end
  if k < 0.94 and h + 2 <= 3 then
    self:expr(h, "num", budget - 1); self:expr(h + 1, "num", budget - 1)
    self:emit("swap ()"); self:emit(choice({ "sub.s ()", "add.s ()" })); return "num"
  end
  if h + 2 <= 3 then
    self:expr(h, "num", budget - 1); self:emit("dup ()"); self:emit(choice({ "mul.s ()", "add.s ()" })); return "num"
  end
  return self:leaf(want)
end

function Gen:free_locals()
  local fl = {}
  for i = 0, self.nlocals - 1 do if not self.reserved[i] then fl[#fl + 1] = i end end
  return fl
end

function Gen:stmt(depth)
  local k = math.random()
  local fl = self:free_locals()
  if k < 0.18 then
    self:expr(0, "any", 3); self:emit("io.print.s ()")
  elseif k < 0.32 then
    local t = self:expr(0, choice({ "num", "any" }), 3); local i = randrange(8)
    self:emit("pop.r r" .. i); self.regs[i] = t
  elseif k < 0.42 and #fl > 0 then
    local t = self:expr(0, choice({ "num", "any" }), 3); local i = choice(fl)
    self:emit("pop.l " .. i); self.locs[i] = t
  elseif k < 0.47 then
    local i = randrange(8); self:emit(("mov.i r%d %d"):format(i, math.random(-50, 50))); self.regs[i] = "num"
  elseif k < 0.52 then
    local c = self:numsrc()
    if #c > 0 then
      self:emit(choice({ ("reg.add r%d %d"):format(choice(c), math.random(-5, 5)),
                         "reg.inc r" .. choice(c), "reg.dec r" .. choice(c) }))
    end
  elseif k < 0.57 and #fl > 0 then
    local c = {}
    for i = 0, 7 do if self.regs[i] ~= "none" then c[#c + 1] = i end end
    if #c > 0 then
      local i, n = choice(c), choice(fl)
      self:emit(("stl r%d %d"):format(i, n)); self.locs[n] = self.regs[i]
    end
  elseif k < 0.62 and #fl > 0 then
    local n, i = randrange(self.nlocals), randrange(8)
    self:emit(("reg.load r%d %d"):format(i, n)); self.regs[i] = self.locs[n]
  elseif k < 0.70 and #fl > 0 then                                  -- objects
    local objs = {}
    for _, i in ipairs(fl) do if self.locs[i] == "obj" then objs[#objs + 1] = i end end
    if #objs == 0 or math.random() < 0.3 then
      local n = choice(fl); self:emit("obj.new ()"); self:emit("pop.l " .. n); self.locs[n] = "obj"
    else
      local n = choice(objs); self:emit("push.l " .. n); self:expr(1, choice({ "num", "any" }), 2)
      self:emit("obj.set.s sym." .. choice(FIELDS))
    end
  elseif k < 0.80 and depth < 2 then                                -- if / else
    self:expr(0, "any", 3)
    local l1, l2 = self:label(), self:label()
    self:emit(choice({ "jf", "jt" }) .. " " .. l1)
    local br, bl = copy(self.regs), copy(self.locs)
    self:block(depth + 1, math.random(1, 3))
    local ar, al = copy(self.regs), copy(self.locs)
    self:emit("jmp " .. l2); self:emit("bind " .. l1)
    self.regs, self.locs = copy(br), copy(bl)
    self:block(depth + 1, math.random(1, 3))
    self:emit("bind " .. l2)
    self.regs = meet(ar, self.regs, 8); self.locs = meet(al, self.locs, self.nlocals)
  elseif k < 0.88 and depth < 2 and #fl > 0 then                    -- bounded loop
    local n = choice(fl); self.reserved[n] = true
    local top, done = self:label(), self:label()
    self:emit(("local.set %d 0"):format(n)); self.locs[n] = "num"
    local ar, al = copy(self.regs), copy(self.locs)
    local mark_out, mark_lbl = #self.out, self.lbl
    local converged = false
    for _ = 1, 30 do                                                -- iterate loop-header typing to a fixed point
      for i = #self.out, mark_out + 1, -1 do self.out[i] = nil end
      self.lbl = mark_lbl
      self.regs, self.locs = copy(ar), copy(al)
      self:emit("bind " .. top)
      self:emit(("br_unless %s (lt (local.get %d) %d)"):format(done, n, math.random(1, 12)))
      self:block(depth + 1, math.random(1, 4))
      self:emit(("local.set %d (add.i (local.get %d) 1)"):format(n, n)); self:emit("br " .. top)
      local mr, ml = meet(ar, self.regs, 8), meet(al, self.locs, self.nlocals)
      if same(mr, ar, 8) and same(ml, al, self.nlocals) then converged = true; break end
      ar, al = mr, ml
    end
    if not converged then error("loop typing did not converge") end
    self:emit("bind " .. done)
    self.regs, self.locs = copy(ar), copy(al)
    self.locs[n] = "num"; self.reserved[n] = nil
  elseif #self.callees > 0 then                                     -- call
    local c = choice(self.callees)
    for i = 0, c.nargs - 1 do self:expr(0, "num", 2); self:emit("pop.r r" .. i) end
    if c.dyn then self:emit(("call_s %d (global.get g_%s)"):format(c.nargs, c.name))
    else self:emit("call " .. c.name) end
    -- register windows (SPEC §8): r0 = result, r1..r7 survive (arguments keep their values)
    local regs = { [0] = "any" }
    for i = 1, 7 do regs[i] = i < c.nargs and "num" or self.regs[i] end
    self.regs = regs
  end
end

function Gen:block(depth, n) for _ = 1, n do self:stmt(depth) end end

local function labels(g)
  local t = {}
  for i = 1, g.lbl do t[#t + 1] = ("    label L%d = ()\n"):format(i) end
  return table.concat(t)
end

local function gen_program(seed)
  math.randomseed(seed)
  local lines, funcs, callees = {}, {}, {}
  for fi = 0, math.random(0, 3) - 1 do
    local name, nargs, nl = "f" .. fi, math.random(0, 3), math.random(1, 4)
    local g = new_gen(nl, nargs, copy(callees))
    g:block(0, math.random(2, 6))
    g:expr(0, "any", 2); g:emit("pop.r r0"); g:emit("ret.s ()")              -- a value in r0
    funcs[#funcs + 1] = ("  func %s = [params = %d, locals = %d]:\n%s%s\n  end"):format(name, nargs, nl, labels(g), table.concat(g.out, "\n"))
    local dyn = math.random() < 0.4
    callees[#callees + 1] = { name = name, nargs = nargs, dyn = dyn }
    if dyn then lines[#lines + 1] = ("  global g_%s = %s"):format(name, name) end
  end
  local nl = math.random(2, 5)
  local g = new_gen(nl, 0, callees)
  g:block(0, math.random(6, 18))
  g:emit("ret 0")
  funcs[#funcs + 1] = ("  func main = [params = 0, locals = %d]:\n%s%s\n  end"):format(nl, labels(g), table.concat(g.out, "\n"))
  for _, f in ipairs(funcs) do lines[#lines + 1] = f end
  return "module:\n" .. table.concat(lines, "\n") .. "\n  entry main\nend\n"
end

-- run ./qvm; returns exit code and stdout+stderr
local function run(mode, path)
  local p = io.popen(("timeout 30 ./qvm %s %s 2>&1; echo \"@@rc=$?\""):format(mode, path))
  local out = p:read("*a"); p:close()
  local body, rc = out:match("^(.-)@@rc=(%d+)%s*$")
  return tonumber(rc), body
end

local function split_lines(s)
  local t = {}
  for l in (s .. "\n"):gmatch("(.-)\n") do t[#t + 1] = l end
  if t[#t] == "" then t[#t] = nil end
  return t
end

local count = tonumber(arg[1]) or 200
local seed0 = tonumber(arg[2]) or 1
os.execute("mkdir -p build/fuzz")
local MODES = { "", "--no-facts", "--gc-stress", "--interp", "--interp --gc-stress" }
local bad, errs, verify_fail = 0, 0, 0
for s = seed0, seed0 + count - 1 do
  local path = ("build/fuzz/p%d.qasm"):format(s)
  local f = io.open(path, "w"); f:write(gen_program(s)); f:close()
  local rc, exp = run("--oracle", path)
  if rc == 2 then
    verify_fail = verify_fail + 1
  else
    if rc ~= 0 then errs = errs + 1 end
    for _, mode in ipairs(MODES) do
      local rc2, got = run(mode, path)
      if rc2 == 124 then got = "TIMEOUT" end
      if got ~= exp then
        bad = bad + 1
        print(("MISMATCH seed %d mode [%s] -> %s"):format(s, mode, path))
        local el, gl = split_lines(exp), split_lines(got)
        for i = 1, math.max(#el, #gl) do
          local a, b = el[i] or "<none>", gl[i] or "<none>"
          if a ~= b then print(("  line %d: oracle %q  jit %q"):format(i, a, b)); break end
        end
        break
      end
    end
  end
end
print(("%d programs: %d mismatches, %d ended in runtime errors (same on both), %d rejected by verifier"):format(count, bad, errs, verify_fail))
os.exit(bad > 0 and 1 or 0)
