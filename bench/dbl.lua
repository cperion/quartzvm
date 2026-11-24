local x = 1.0 local i = 0
while i < 50000000 do x = x * 0.999999 + 0.5 i = i + 1 end
print(x)
