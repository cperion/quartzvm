-- Fragment the heap (keep 1 node in 4), churn garbage so collections run,
-- then verify the surviving list. Exercises Immix evacuation + forwarding.
module:
  proto cons = 2
  proto build = 1
  proto filter16 = 1
  proto sum = 1
  proto churn = 1
  proto main = 0
  define cons:
    obj.new ()
    dup ()
    push.r r0
    obj.set.s sym.head
    dup ()
    push.r r1
    obj.set.s sym.tail
    pop.r r0
    ret.s ()
  end
  define build [locals = 2]:  -- list n-1 .. 0
    label lp = ()
    label out = ()
    stl r0 0
    push.nil ()
    pop.l 1
    bind lp
    push.l 0
    push.i 0
    gt.s ()
    jf out
    push.l 0
    sub.si 1
    pop.l 0
    reg.load r0 0
    reg.load r1 1
    call cons
    stl r0 1
    jmp lp
    bind out
    reg.load r0 1
    ret.s ()
  end
  define filter16 [locals = 3]:  -- keep every 16th node (relink in place)
    label lp = ()
    label skip = ()
    label cut = ()
    label out = ()
    stl r0 0
    stl r0 1
    bind lp
    push.l 1
    push.nil ()
    eq.s ()
    jt out
    push.l 1
    obj.get.s sym.tail
    pop.l 2  -- cursor
    mov.i r2 15
    bind skip
    push.l 2
    push.nil ()
    eq.s ()
    jt cut
    push.l 2
    obj.get.s sym.tail
    pop.l 2
    reg.dec r2
    push.r r2
    push.i 0
    gt.s ()
    jt skip
    push.l 1
    push.l 2
    obj.set.s sym.tail
    push.l 2
    pop.l 1
    jmp lp
    bind cut
    push.l 1
    push.nil ()
    obj.set.s sym.tail
    bind out
    reg.load r0 0
    ret.s ()
  end
  define sum [locals = 1]:
    label lp = ()
    label out = ()
    push.i 0
    pop.l 0
    bind lp
    push.r r0
    push.nil ()
    eq.s ()
    jt out
    push.l 0
    push.r r0
    obj.get.s sym.head
    add.s ()
    pop.l 0
    push.r r0
    obj.get.s sym.tail
    pop.r r0
    jmp lp
    bind out
    reg.load r0 0
    ret.s ()
  end
  define churn [locals = 1]:
    label lp = ()
    label out = ()
    stl r0 0
    bind lp
    push.l 0
    push.i 0
    gt.s ()
    jf out
    obj.new ()
    dup ()
    push.l 0
    obj.set.s sym.x
    drop ()
    push.l 0
    sub.si 1
    pop.l 0
    jmp lp
    bind out
    mov.i r0 0
    ret.s ()
  end
  define main [locals = 1]:
    mov.k r0 80000
    call build
    call filter16
    stl r0 0
    call sum
    push.r r0
    io.print.s ()  -- sum of multiples of 16 below 80000
    mov.k r0 200000
    call churn
    mov.k r0 200000
    call churn
    reg.load r0 0
    call sum
    push.r r0
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
