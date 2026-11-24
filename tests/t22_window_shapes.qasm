-- Shape facts across calls (SPEC §8, S2): a reloaded register keeps its SHAPE only when no
-- shape change can reach it. Callees here change the shape of the caller's object: through an
-- argument while writing the caller's register (saved fact), without writing it (live fact),
-- through a global it was never passed, and from a recursive call past the inline cap.
module:
  proto grow_w = 1
  proto grow_g = 0
  proto grow_rec = 1
  proto pure = 1
  proto main = 0
  global G = nil
  define grow_w:  -- writes r1 and r2: the caller's r1 is saved
    mov.i r1 0
    mov.i r2 0
    push.r r0
    push.k 2.5
    obj.set.s sym.b  -- new field: shape transition on the caller's object
    mov.i r0 0
    ret.s ()
  end
  define grow_g:  -- never sees the object as an argument
    global.get G
    push.i 7
    obj.set.s sym.c
    mov.i r0 0
    ret.s ()
  end
  define grow_rec:  -- recursion: the deepest calls are real
    label rec = ()
    push.r r0
    push.i 0
    le.s ()
    jf rec
    global.get G
    push.k 9.5
    obj.set.s sym.a  -- existing int field widened to ANY: a shape change
    ret.s ()
    bind rec
    reg.dec r0
    call grow_rec
    ret.s ()
  end
  define pure:  -- shape-pure: the caller's shape fact survives a real call
    push.r r0
    push.r r0
    mul.s ()
    pop.r r0
    ret.s ()
  end
  define main:
    obj.new ()
    dup ()
    push.i 1
    obj.set.s sym.a
    pop.r r1  -- r1 = object {a:int}
    push.r r1
    global.set.s G
    push.r r1
    pop.r r0
    call grow_w  -- inlined; r1 saved; object gains b
    push.r r1
    obj.get.s sym.b
    io.print.s ()  -- 2.5
    call grow_g  -- inlined; r1 not written: live fact widened
    push.r r1
    obj.get.s sym.c
    io.print.s ()  -- 7
    mov.i r0 12
    call grow_rec  -- real calls at depth: field a becomes a double
    push.r r1
    obj.get.s sym.a
    push.k 0.5
    add.s ()
    io.print.s ()  -- 10.0
    mov.i r0 6
    call pure
    push.r r1
    obj.get.s sym.b
    push.r r0
    add.s ()
    io.print.s ()  -- 38.5
    push.r r1
    obj.get.s sym.a
    io.print.s ()  -- 9.5
    mov.i r0 0
    ret.s ()
  end
  entry main
end
