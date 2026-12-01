-- Spilling a child's capture must not sweep the parent being materialized.
module:
  proto inner = [params = 0, upvs = 1]
  proto outer = [params = 0, upvs = 1]
  proto run = 8
  proto main = 0
  global saved = nil
  define inner:
    upv.get 0
    pop.r r0
    ret.s ()
  end
  define outer:
    upv.get 0
    tailcall_s.s 0
  end
  define run:
    clo.alloc inner
    dup ()
    push.r r0
    upv.set.s 0
    pop.r r0
    clo.alloc outer
    dup ()
    push.r r0
    upv.set.s 0
    global.set.s saved
    push.r r1
    drop ()
    push.r r2
    drop ()
    push.r r3
    drop ()
    push.r r4
    drop ()
    push.r r5
    drop ()
    push.r r6
    drop ()
    push.r r7
    drop ()
    global.get saved
    call_s.s 0
    push.r r0
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  define main:
    mov.i r0 42
    mov.i r1 1
    mov.i r2 2
    mov.i r3 3
    mov.i r4 4
    mov.i r5 5
    mov.i r6 6
    mov.i r7 7
    tailcall run
  end
  entry main
end
