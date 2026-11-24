-- Typed shapes (SPEC §9): field tags, widening to ANY on a mismatched store, aliases seeing
-- the widened shape, ext fields widening, and shared shapes splitting into siblings.
module:
  proto main = 0
  define main [locals = 4]:
    label l1 = ()
    label dbl = ()
    label nx = ()
    label d1 = ()
    -- o.x is an int for 10 iterations, then a double, and the loop reads it typed each time
    obj.new ()
    pop.l 0
    push.l 0
    push.i 0
    obj.set.s sym.x
    mov.i r1 0
    bind l1
    push.r r1
    push.i 20
    lt.s ()
    jf d1
    push.r r1
    push.i 10
    lt.s ()
    jf dbl
    push.l 0
    push.l 0
    obj.get.s sym.x
    push.i 3
    add.s ()
    obj.set.s sym.x
    jmp nx
    bind dbl
    push.l 0
    push.l 0
    obj.get.s sym.x
    push.k 0.5
    add.s ()
    obj.set.s sym.x
    bind nx
    reg.inc r1
    jmp l1
    bind d1
    push.l 0
    obj.get.s sym.x
    io.print.s ()
    -- alias: L1 = L0; widen via L1 by storing a table, read via L0
    push.l 0
    pop.l 1
    obj.new ()
    pop.l 2
    push.l 2
    push.i 7
    obj.set.s sym.y
    push.l 0
    push.i 1
    obj.set.s sym.z
    push.l 1
    push.l 2
    obj.set.s sym.z
    push.l 0
    obj.get.s sym.z
    obj.get.s sym.y
    io.print.s ()
    -- store an int back into the now-ANY field: same shape, read gives int
    push.l 1
    push.i 41
    obj.set.s sym.z
    push.l 0
    obj.get.s sym.z
    push.i 1
    add.s ()
    io.print.s ()
    -- ext field (5th) widened from int to nil-able double
    push.l 2
    push.i 1
    obj.set.s sym.a
    push.l 2
    push.i 2
    obj.set.s sym.b
    push.l 2
    push.i 3
    obj.set.s sym.c
    push.l 2
    push.i 4
    obj.set.s sym.e
    push.l 2
    push.k 2.25
    obj.set.s sym.e
    push.l 2
    obj.get.s sym.e
    push.l 2
    obj.get.s sym.a
    add.s ()
    io.print.s ()
    -- two objects sharing a shape: widening one leaves the other on the typed shape
    obj.new ()
    pop.l 3
    push.l 3
    push.i 5
    obj.set.s sym.x
    obj.new ()
    pop.l 1
    push.l 1
    push.i 6
    obj.set.s sym.x
    push.l 1
    push.k 1.5
    obj.set.s sym.x
    push.l 3
    obj.get.s sym.x
    push.l 1
    obj.get.s sym.x
    mul.s ()
    io.print.s ()
    push.i 0
    pop.r r0
    ret.s ()
  end
  entry main
end
