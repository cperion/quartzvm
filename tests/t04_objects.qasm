-- shapes, inline + ext fields, transitions, generic paths, aliasing
module:
  proto mk = 1
  proto main = 0
  define mk:
    obj.new ()
    dup ()
    push.r r0
    obj.set.s sym.x
    pop.r r0
    ret.s ()
  end
  define main [locals = 2]:
    label loop = ()
    label done = ()
    obj.new ()
    pop.l 0
    push.l 0
    push.i 1
    obj.set.s sym.a
    push.l 0
    push.i 2
    obj.set.s sym.b
    push.l 0
    push.i 3
    obj.set.s sym.c
    push.l 0
    push.i 4
    obj.set.s sym.d
    push.l 0
    push.i 5
    obj.set.s sym.e  -- 5th field -> ext array
    push.l 0
    push.i 6
    obj.set.s sym.f
    push.l 0
    obj.get.s sym.a
    io.print.s ()
    push.l 0
    obj.get.s sym.e
    io.print.s ()
    push.l 0
    obj.get.s sym.f
    io.print.s ()
    push.l 0
    obj.get.s sym.zz
    io.print.s ()  -- nil
    push.l 0
    push.k 9.5
    obj.set.s sym.b  -- overwrite existing
    push.l 0
    obj.get.s sym.b
    io.print.s ()
    -- two references to the same object, transition via one
    push.l 0
    pop.r r1
    push.l 0
    pop.r r2
    push.r r1
    push.i 77
    obj.set.s sym.g
    push.r r2
    obj.get.s sym.g
    io.print.s ()  -- 77
    -- loop building objects with different shapes
    push.i 0
    pop.l 1
    bind loop
    push.l 1
    push.i 6
    lt.s ()
    jf done
    reg.load r0 1
    call mk
    push.r r0
    obj.get.s sym.x
    io.print.s ()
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
