module:
  proto main = 0
  define main:
    label top = ()
    label out = ()
    mov.i r1 0
    push.nil ()
    pop.r r2
    bind top
    push.r r1
    push.k 10000000
    lt.s ()
    jf out
    obj.new ()
    dup ()
    push.r r1
    obj.set.s sym.a
    dup ()
    push.r r2
    obj.set.s sym.prev
    pop.r r2
    push.r r2
    push.nil ()
    obj.set.s sym.prev
    reg.inc r1
    jmp top
    bind out
    push.r r2
    obj.get.s sym.a
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
