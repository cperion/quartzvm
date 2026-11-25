-- t78: scope stacks (GC.md §3): per-iteration scopes, stack objects pointing to GC objects across collections,
--      a stack grow with a GC buffer, nested scopes on both stacks, slab overflow
module:
  proto main = 0
  define main [locals = 4]:
    label loop = ()
    label done = ()
    label inner = ()
    label idone = ()
    label loop2 = ()
    label done2 = ()
    mov.i r1 0
    mov.i r2 0
    bind loop
    push.r r1
    push.k 200000
    lt.s ()
    jf done
    scope.enter.s0 0
    obj.new.s0 ()              -- a table on S0, freed at the end of the iteration
    pop.r r3
    push.r r3
    obj.new ()                 -- a GC table, reachable only from the stack table
    obj.set.s sym.g
    push.r r3
    obj.get.s sym.g
    push.r r1
    obj.set.s sym.v
    push.r r2
    push.r r3
    obj.get.s sym.g
    obj.get.s sym.v
    add.s ()
    pop.r r2
    scope.exit.s0 0
    reg.inc r1
    jmp loop
    bind done
    push.r r2
    io.print.s ()              -- 19999900000

    -- a grow on S1 whose buffer comes from the GC, pushed through several reallocations and collections
    scope.enter.s1 1
    grow.new.s1 boxed
    pop.l 2
    mov.i r1 0
    bind inner
    push.r r1
    push.i 5000
    lt.s ()
    jf idone
    push.l 2
    obj.new ()
    grow.push.s ()
    push.l 2
    push.r r1
    grow.get.s ()
    push.r r1
    obj.set.s sym.i
    reg.inc r1
    jmp inner
    bind idone
    -- nested: S0 inside S1, 3000 tables (more than one slab), then exit both
    scope.enter.s0 3
    mov.i r1 0
    mov.i r2 0
    bind loop2
    push.r r1
    push.i 3000
    lt.s ()
    jf done2
    obj.new.s0 ()
    pop.r r3
    push.r r3
    push.r r1
    obj.set.s sym.x
    push.r r2
    push.r r3
    obj.get.s sym.x
    add.s ()
    pop.r r2
    reg.inc r1
    jmp loop2
    bind done2
    scope.exit.s0 3
    push.r r2
    io.print.s ()              -- 4498500
    push.l 2
    push.i 4321
    grow.get.s ()
    obj.get.s sym.i
    io.print.s ()              -- 4321
    scope.exit.s1 1
    mov.i r0 0
    ret.s ()
  end
  entry main
end
