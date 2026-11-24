local last = nil local i = 0
while i < 10000000 do local o = {a = i, prev = last} last = o o.prev = nil i = i + 1 end
print(last.a)
