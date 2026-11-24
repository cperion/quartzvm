-- A raw object pointer held in a register (REP_PTR) while Immix evacuates its block.
-- Phase 1 keeps every 16th object (fragmenting blocks); r3 holds the first kept object.
-- Phase 2 churns allocations inline (no calls, so r3 stays in its register) to force
-- collections that pick fragmented blocks as candidates and evacuate them.
module:
  proto main = 0
  define main [locals = 5]:
    label p1 = ()
    label skip = ()
    label p1d = ()
    label p2 = ()
    label p2d = ()
    label sl = ()
    label sd = ()
    push.nil ()
    pop.l 0  -- keeper list head
    push.i 0
    pop.l 1  -- i
    push.i 0
    pop.l 2  -- c (every 16th)
    obj.new ()
    dup ()
    push.i 12345
    obj.set.s sym.v
    pop.r r3  -- r3: the object to watch
    bind p1
    push.l 1
    push.k 60000
    lt.s ()
    jf p1d
    obj.new ()
    dup ()
    push.l 1
    obj.set.s sym.v
    pop.l 3  -- o
    push.l 2
    add.si 1
    dup ()
    pop.l 2
    push.i 16
    lt.s ()
    jt skip
    push.i 0
    pop.l 2
    push.l 3
    push.l 0
    obj.set.s sym.next
    push.l 3
    pop.l 0
    bind skip
    push.r r3  -- touch r3 so it stays a raw pointer
    obj.get.s sym.v
    drop ()
    push.l 1
    add.si 1
    pop.l 1
    jmp p1
    bind p1d
    push.i 0
    pop.l 1
    bind p2
    push.l 1
    push.k 200000
    lt.s ()
    jf p2d
    obj.new ()
    dup ()
    push.l 1
    obj.set.s sym.w
    pop.l 4
    push.r r3
    obj.get.s sym.v
    drop ()
    push.l 1
    add.si 1
    pop.l 1
    jmp p2
    bind p2d
    push.r r3
    obj.get.s sym.v
    io.print.s ()  -- 12345
    push.i 0
    pop.l 1  -- sum of kept v
    push.l 0
    pop.l 3
    bind sl
    push.l 3
    push.nil ()
    eq.s ()
    jt sd
    push.l 1
    push.l 3
    obj.get.s sym.v
    add.s ()
    pop.l 1
    push.l 3
    obj.get.s sym.next
    pop.l 3
    jmp sl
    bind sd
    push.l 1
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
