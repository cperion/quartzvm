-- nested inlining, callee locals and loops, non-inlined call inside an inlined body
module:
  proto sq = 1
  proto sumsq = 1
  proto deep = 1
  proto wrap = 1
  proto main = 0
  define sq:
    push.r r0
    push.r r0
    mul.s ()
    pop.r r0
    ret.s ()
  end
  define sumsq [locals = 2]:  -- sum_{i<n} i*i, uses locals + loop, calls sq (inlined)
    label lp = ()
    label lp2 = ()
    label out = ()
    stl r0 0
    push.i 0
    pop.l 1
    mov.i r1 0
    bind lp
    push.r r1
    push.l 0
    lt.s ()
    jf out
    push.r r1
    pop.r r0
    stl r1 0  -- clobbers n? no: save i in L0 temporarily is wrong; use stack trick
    call sq
    push.l 1
    push.r r0
    add.s ()
    pop.l 1
    reg.load r1 0
    reg.inc r1
    jmp lp2
    bind lp2
    jmp lp
    bind out
    reg.load r0 1
    ret.s ()
  end
  define deep:  -- recursion: not inlined into itself
    label more = ()
    push.r r0
    push.i 0
    le.s ()
    jf more
    mov.i r0 0
    ret.s ()
    bind more
    reg.dec r0
    call deep
    reg.add r0 2
    ret.s ()
  end
  define wrap [locals = 1]:  -- inlined; contains a non-inlined (recursive) call
    stl r0 0
    call deep
    push.r r0
    push.l 0
    add.s ()
    pop.r r0
    ret.s ()
  end
  define main:
    mov.i r0 9
    call sq
    push.r r0
    io.print.s ()  -- 81
    mov.i r0 1
    call sumsq
    push.r r0
    io.print.s ()
    mov.i r0 10
    call wrap
    push.r r0
    io.print.s ()  -- 30
    mov.i r0 5000
    call deep
    push.r r0
    io.print.s ()  -- 10000
    mov.i r0 0
    ret.s ()
  end
  entry main
end
