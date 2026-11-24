-- GC: linked list kept live through locals + registers, churn garbage, ext arrays
module:
  proto cons = 2
  proto wide = 1
  proto sum = 1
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
  define wide [locals = 1]:
    obj.new ()
    pop.l 0
    push.l 0
    push.r r0
    obj.set.s sym.a
    push.l 0
    push.r r0
    obj.set.s sym.b
    push.l 0
    push.r r0
    obj.set.s sym.c
    push.l 0
    push.r r0
    obj.set.s sym.d
    push.l 0
    push.r r0
    obj.set.s sym.e
    push.l 0
    push.r r0
    obj.set.s sym.f
    push.l 0
    push.r r0
    obj.set.s sym.g
    push.l 0
    push.r r0
    obj.set.s sym.h
    push.l 0
    push.r r0
    obj.set.s sym.i
    push.l 0
    pop.r r0
    ret.s ()
  end
  define sum [locals = 1]:
    label loop = ()
    label done = ()
    push.i 0
    pop.l 0
    bind loop
    push.r r0
    push.nil ()
    eq.s ()
    jt done
    push.l 0
    push.r r0
    obj.get.s sym.head
    add.s ()
    pop.l 0
    push.r r0
    obj.get.s sym.tail
    pop.r r0
    jmp loop
    bind done
    reg.load r0 0
    ret.s ()
  end
  define main [locals = 3]:
    label loop = ()
    label built = ()
    push.nil ()
    pop.l 0  -- list
    push.i 0
    pop.l 1  -- i
    bind loop
    push.l 1
    push.k 3000
    lt.s ()
    jf built
    -- garbage
    reg.load r0 1
    call wide
    push.r r0
    obj.get.s sym.i
    pop.l 2
    -- live list
    reg.load r0 1
    reg.load r1 0
    call cons
    stl r0 0
    push.l 1
    add.si 1
    pop.l 1
    jmp loop
    bind built
    reg.load r0 0
    call sum
    push.r r0
    io.print.s ()  -- 4498500
    push.l 2
    io.print.s ()  -- 2999
    -- object held only in a register across allocations
    obj.new ()
    pop.r r1
    push.r r1
    push.i 42
    obj.set.s sym.v
    obj.new ()
    drop ()
    obj.new ()
    drop ()
    push.r r1
    obj.get.s sym.v
    io.print.s ()  -- 42
    mov.i r0 0
    ret.s ()
  end
  entry main
end
