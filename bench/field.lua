local o = {x = 0} local i = 0
while i < 50000000 do o.x = o.x + 1 i = i + 1 end
print(o.x)
