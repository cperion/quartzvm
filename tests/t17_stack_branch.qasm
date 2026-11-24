-- Conditional branches with values left on the Ertl stack: the pop shifts TOS(1) into
-- TOS(0), so flushing would overwrite the condition register -> edge splitting.
module:
  proto pick = 2
  proto deep = 3
  proto main = 0
  define pick [locals = 2]:
    label zero = ()
    stl r0 0
    stl r1 1
    push.l 0  -- keep a on the stack across the branch
    push.l 1
    jf zero  -- cond = b (top); a stays on the stack in both paths
    add.si 100
    pop.r r0
    ret.s ()
    bind zero
    sub.si 100
    pop.r r0
    ret.s ()
  end
  define deep [locals = 3]:  -- fused compare with a third value underneath
    label less = ()
    stl r0 0
    stl r1 1
    stl r2 2
    push.l 2  -- survivor
    push.l 0
    push.l 1
    lt.s ()
    jt less
    nop ()
    bind less
    pop.r r0
    ret.s ()
  end
  define main [locals = 1]:
    label lp = ()
    label out = ()
    push.i 0
    pop.l 0
    bind lp
    push.l 0
    push.i 6
    lt.s ()
    jf out
    reg.load r0 0
    push.l 0
    push.i 3
    lt.s ()
    pop.r r1  -- r1 = (i < 3)
    call pick
    push.r r0
    io.print.s ()
    reg.load r0 0
    mov.i r1 3
    mov.k r2 2.5
    call deep
    push.r r0
    io.print.s ()
    push.l 0
    add.si 1
    pop.l 0
    jmp lp
    bind out
    mov.i r0 0
    ret.s ()
  end
  entry main
end
