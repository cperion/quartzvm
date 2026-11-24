-- DUP/SWAP/DROP/NOT/JT, locals typed facts, globals
module:
  proto main = 0
  global counter = 0
  define main [locals = 4]:
    label lp = ()
    label out = ()
    push.i 1
    push.i 2
    swap ()
    sub.s ()
    io.print.s ()  -- 1
    push.i 5
    dup ()
    mul.s ()
    io.print.s ()  -- 25
    push.i 7
    push.i 8
    drop ()
    io.print.s ()  -- 7
    mov.i r0 3
    mov.i r1 4
    push.r r0
    push.r r1
    swap ()
    pop.r r0
    pop.r r1
    push.r r0
    io.print.s ()  -- 4
    push.r r1
    io.print.s ()  -- 3
    push.i 0
    not.s ()
    io.print.s ()  -- false
    push.nil ()
    not.s ()
    io.print.s ()  -- true
    mov.i r2 0
    bind lp
    global.get counter
    add.si 3
    global.set.s counter
    reg.inc r2
    push.r r2
    push.i 10
    eq.s ()
    jt out
    jmp lp
    bind out
    global.get counter
    io.print.s ()  -- 30
    push.k 2.5
    pop.l 3
    push.l 3
    push.l 3
    add.s ()
    io.print.s ()  -- 5.0
    push.i 1
    push.i 2
    push.i 3
    add.s ()
    mul.s ()
    io.print.s ()  -- 5
    mov.i r0 0
    ret.s ()
  end
  entry main
end
