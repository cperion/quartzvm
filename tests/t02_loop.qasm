-- int loop with overflow into double
module:
  proto main = 0
  define main:
    label loop = ()
    label done = ()
    mov.i r0 0  -- sum
    mov.i r1 0  -- i
    bind loop
    push.r r1
    push.k 100000
    lt.s ()
    jf done
    push.r r0
    push.r r1
    add.s ()
    pop.r r0
    reg.inc r1
    jmp loop
    bind done
    push.r r0
    io.print.s ()  -- 4999950000 (double after overflow)
    push.r r1
    io.print.s ()  -- 100000
    mov.i r0 0
    ret.s ()
  end
  entry main
end
