module:
  proto main = 0
  define main:
    label lp = ()
    obj.new ()
    pop.r r1
    mov.i r2 0
    bind lp
    push.r r2
    push.i 1
    add.s ()
    pop.r r2
    push.r r2
    push.i 3
    lt.s ()
    jt lp
    push.r r2
    io.print.s ()
    push.r r1
    push.i 1
    add.s ()
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
