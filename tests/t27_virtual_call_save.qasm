-- A live virtual closure in logical r7 does not own physical r7.
module:
  proto capture = [params = 0, upvs = 1]
  proto identity = 1
  proto run = 8
  proto main = 0
  define capture:
    upv.get 0
    pop.r r0
    ret.s ()
  end
  define identity:
    ret.s ()
  end
  define run:
    clo.alloc capture
    dup ()
    push.r r7
    upv.set.s 0
    pop.r r7
    mov.k r0 identity
    mov.i r1 0
    global.get __meta
    obj.get.s sym.trap_return
    call_s.s 2
    push.r r7
    call_s.s 0
    push.r r0
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  define main:
    mov.i r0 0
    mov.i r1 0
    mov.i r2 0
    mov.i r3 0
    mov.i r4 0
    mov.i r5 0
    mov.i r6 0
    mov.i r7 42
    tailcall run
  end
  entry main
end
