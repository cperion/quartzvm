-- same code sees int, double, nil, bool, table: exercises peeking, guard chains, version cap
module:
  proto addone = 1
  proto istruthy = 1
  proto main = 0
  global g = nil
  define addone:
    push.r r0
    push.i 1
    add.s ()
    pop.r r0
    ret.s ()
  end
  define istruthy:
    label no = ()
    push.r r0
    jf no
    push.true ()
    pop.r r0
    ret.s ()
    bind no
    push.false ()
    pop.r r0
    ret.s ()
  end
  define main [locals = 2]:
    label loop = ()
    label skip = ()
    label done = ()
    push.i 0
    pop.l 1
    bind loop
    push.l 1
    push.i 100
    lt.s ()
    jf done
    -- alternate int/double argument through a dynamic call (no inlining)
    push.k addone
    global.set.s g
    push.l 1
    push.i 2
    div.s ()  -- double
    pop.r r0
    global.get g
    call_s.s 1
    push.r r0
    pop.l 0
    mov.i r0 3
    global.get g
    call_s.s 1
    push.l 0
    push.r r0
    add.s ()
    io.print.s ()
    -- truthiness of many types
    push.l 1
    push.i 5
    lt.s ()
    jf skip
    mov.i r0 0
    global.get g
    pop.r r1
    push.nil ()
    pop.r r0
    push.k istruthy
    call_s.s 1
    push.r r0
    io.print.s ()
    obj.new ()
    pop.r r0
    push.k istruthy
    call_s.s 1
    push.r r0
    io.print.s ()
    bind skip
    push.l 1
    add.si 1
    pop.l 1
    jmp loop
    bind done
    mov.i r0 0
    ret.s ()
  end
  entry main
end
