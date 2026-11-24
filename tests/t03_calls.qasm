-- inlined calls, non-inlined recursion, const globals, dynamic calls
module:
  proto add1 = 1
  proto twice = 1
  proto fib = 1
  proto main = 0
  global fnvar = twice
  define add1:
    reg.inc r0
    ret.s ()
  end
  define twice:
    push.r r0
    dup ()
    add.s ()
    pop.r r0
    ret.s ()
  end
  define fib [locals = 1]:
    label rec = ()
    push.r r0
    push.i 2
    lt.s ()
    jf rec
    ret.s ()
    bind rec
    stl r0 0
    reg.dec r0
    call fib
    reg.load r1 0
    stl r0 0  -- fib(n-1)
    push.r r1
    sub.si 2
    pop.r r0
    call fib
    push.l 0
    push.r r0
    add.s ()
    pop.r r0
    ret.s ()
  end
  define main:
    mov.i r0 10
    call add1  -- inlined -> folds to 11
    push.r r0
    push.i 3
    mul.s ()
    io.print.s ()  -- 33
    mov.i r0 20
    call fib
    push.r r0
    io.print.s ()  -- 6765
    mov.i r0 21
    global.get fnvar
    call_s.s 1  -- dynamic call to twice
    push.r r0
    io.print.s ()  -- 42
    push.k add1
    global.set.s fnvar
    mov.i r0 41
    global.get fnvar
    call_s.s 1
    push.r r0
    io.print.s ()  -- 42
    mov.k r0 2.5
    call twice
    push.r r0
    io.print.s ()  -- 5.0
    mov.i r0 0
    ret.s ()
  end
  entry main
end
