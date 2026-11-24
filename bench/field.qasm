module:
  proto main = 0
  define main:
    label top = ()
    label out = ()
    obj.new ()
    dup ()
    push.i 0
    obj.set.s sym.x
    pop.r r2
    mov.i r1 0
    bind top
    push.r r1
    push.k 50000000
    lt.s ()
    jf out
    push.r r2
    push.r r2
    obj.get.s sym.x
    add.si 1
    obj.set.s sym.x
    reg.inc r1
    jmp top
    bind out
    push.r r2
    obj.get.s sym.x
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
