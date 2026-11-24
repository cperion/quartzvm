module:
  proto main = 0
  define main:
    label top = ()
    label out = ()
    mov.k r0 1.0
    mov.i r1 0
    bind top
    push.r r1
    push.k 50000000
    lt.s ()
    jf out
    push.r r0
    push.k 0.999999
    mul.s ()
    push.k 0.5
    add.s ()
    pop.r r0
    reg.inc r1
    jmp top
    bind out
    push.r r0
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
