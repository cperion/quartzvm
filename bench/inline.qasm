module:
  proto add3 = 1
  proto main = 0
  define add3:
    push.r r0
    add.si 3
    pop.r r0
    ret.s ()
  end
  define main [locals = 1]:
    label top = ()
    label out = ()
    mov.i r0 0
    push.i 0
    pop.l 0
    bind top
    push.l 0
    push.k 100000000
    lt.s ()
    jf out
    call add3
    push.l 0
    add.si 1
    pop.l 0
    jmp top
    bind out
    push.r r0
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
