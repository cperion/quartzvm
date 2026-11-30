-- A closure returned from an inline frame must outlive its scratch register.
module:
  proto capture = [params = 0, upvs = 1]
  proto make_closure = 0
  proto main = 0
  global first = nil
  global second = nil
  define capture:
    upv.get 0
    pop.r r0
    ret.s ()
  end
  define make_closure:
    clo.alloc capture
    dup ()
    global.get first
    upv.set.s 0
    pop.r r0
    ret.s ()
  end
  define main:
    push.i 42
    global.set.s first
    push.i 99
    global.set.s second
    call make_closure
    push.r r0
    pop.r r7
    push.i 0
    push.i 0
    global.get second
    drop ()
    drop ()
    drop ()
    push.r r7
    call_s.s 0
    push.r r0
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
