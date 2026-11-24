local function add3(x) return x + 3 end
local s = 0 local i = 0
while i < 100000000 do s = add3(s) i = i + 1 end
print(s)
