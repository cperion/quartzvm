-- constants, arithmetic, folding, print
module:
  proto main = 0
  define main:
    push.i 2
    push.i 3
    add.s ()
    io.print.s ()  -- 5
    mov.i r0 7
    mov.i r1 6
    push.r r0
    push.r r1
    mul.s ()
    io.print.s ()  -- 42
    push.k 1.5
    push.i 2
    mul.s ()
    io.print.s ()  -- 3.0
    push.i 7
    push.i 2
    div.s ()
    io.print.s ()  -- 3.5
    push.nil ()
    io.print.s ()
    push.true ()
    not.s ()
    io.print.s ()  -- false
    mov.i r0 0
    ret.s ()
  end
  entry main
end
