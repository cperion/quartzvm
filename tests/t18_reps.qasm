-- Representations: raw ints, raw pointers, the double bank (f0..f5), mixed int/double,
-- overflow into the double bank, doubles across calls, raw pointers across GC.
module:
  proto scale = 2
  proto poly = 1
  proto main = 0
  define scale:  -- double in, double out (boxed at the call boundary)
    push.r r0
    push.r r1
    mul.s ()
    push.k 0.25
    add.s ()
    pop.r r0
    ret.s ()
  end
  define poly:  -- non-inlined: recursion guard via self-reference below
    push.r r0
    push.r r0
    mul.s ()
    push.r r0
    sub.s ()
    pop.r r0
    ret.s ()
  end
  define main [locals = 3]:
    label dl = ()
    label dd = ()
    label ol = ()
    label od = ()
    label al = ()
    label ad = ()
    label bad = ()
    -- mixed double loop: x = x * 1.5 - i, i int, 20 iterations
    mov.k r0 1.0
    mov.i r1 0
    bind dl
    push.r r1
    push.i 20
    lt.s ()
    jf dd
    push.r r0
    push.k 1.5
    mul.s ()
    push.r r1
    sub.s ()
    pop.r r0
    reg.inc r1
    jmp dl
    bind dd
    push.r r0
    io.print.s ()
    -- int overflow inside a loop -> continues in the double bank
    mov.k r0 2147483000
    mov.i r1 0
    bind ol
    push.r r1
    push.i 10
    lt.s ()
    jf od
    reg.add r0 100
    reg.inc r1
    jmp ol
    bind od
    push.r r0
    io.print.s ()
    -- double comparisons on the bank, both branch senses, NaN
    push.k 0.0
    push.k 0.0
    div.s ()
    pop.l 0
    push.l 0
    push.k 1.0
    lt.s ()
    jt bad
    push.l 0
    push.k 1.0
    ge.s ()
    jt bad
    push.k 2.5
    push.k 1.25
    gt.s ()
    io.print.s ()
    -- doubles through calls
    mov.k r0 3.0
    mov.k r1 2.0
    call scale
    push.r r0
    io.print.s ()
    mov.k r0 1.5
    call poly
    push.r r0
    io.print.s ()
    -- negation in the bank, -0.0
    push.k 0.0
    neg.s ()
    io.print.s ()
    push.k 2.5
    pop.r r2
    push.r r2
    neg.s ()
    push.r r2
    add.s ()
    io.print.s ()
    -- raw object pointer held in a register across many allocations (GC + evacuation)
    obj.new ()
    pop.r r3
    push.r r3
    push.i 77
    obj.set.s sym.keep
    push.i 0
    pop.l 1
    bind al
    push.l 1
    push.k 30000
    lt.s ()
    jf ad
    obj.new ()
    dup ()
    push.l 1
    obj.set.s sym.x
    pop.l 2
    push.l 1
    add.si 1
    pop.l 1
    jmp al
    bind ad
    push.r r3
    obj.get.s sym.keep
    io.print.s ()
    push.l 2
    obj.get.s sym.x
    io.print.s ()
    mov.i r0 0
    ret.s ()
    bind bad
    push.i -1
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
