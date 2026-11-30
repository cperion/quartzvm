-- Restoring a caller register must preserve the first result under eight-register pressure.
module:
  proto values = 0
  proto main = 0
  global source = nil
  define values:
    global.get source
    pop.r r0
    global.get source
    pop.r r1
    global.get source
    pop.r r2
    global.get source
    pop.r r3
    global.get source
    pop.r r4
    global.get source
    pop.r r5
    global.get source
    pop.r r6
    global.get source
    pop.r r7
    ret.n 8
  end
  define main [locals = 1]:
    push.i 42
    global.set.s source
    global.get source
    pop.r r1
    call values
    stl r0 0
    ret.get 1
    ret.get 2
    add.s ()
    ret.get 3
    add.s ()
    ret.get 4
    add.s ()
    ret.get 5
    add.s ()
    ret.get 6
    add.s ()
    ret.get 7
    add.s ()
    io.print.s ()
    push.l 0
    io.print.s ()
    push.r r1
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
