module:
  proto main = 0
  define main:
    label top = ()
    label out = ()
    mov.i r0 0
    mov.i r1 0
    mov.k r2 100000000
    bind top
    push.r r1
    push.r r2
    lt.s ()
    jf out
    reg.add r0 3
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
