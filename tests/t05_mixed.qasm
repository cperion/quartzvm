-- polymorphism: guard chains, doubles, NaN, comparisons, eq on mixed types
module:
  proto classify = 1
  proto main = 0
  global vals = nil
  define classify:
    label nonneg = ()
    label pos = ()
    push.r r0
    push.i 0
    lt.s ()
    jf nonneg
    push.i -1
    pop.r r0
    ret.s ()
    bind nonneg
    push.r r0
    push.i 0
    eq.s ()
    jf pos
    push.i 0
    pop.r r0
    ret.s ()
    bind pos
    push.i 1
    pop.r r0
    ret.s ()
  end
  define main [locals = 1]:
    label nlt = ()
    label nge = ()
    mov.i r0 -5
    call classify
    push.r r0
    io.print.s ()
    mov.k r0 0.0
    call classify
    push.r r0
    io.print.s ()
    mov.k r0 2.5
    call classify
    push.r r0
    io.print.s ()
    -- NaN comparisons
    push.k 0.0
    push.k 0.0
    div.s ()
    pop.l 0
    push.l 0
    push.l 0
    eq.s ()
    io.print.s ()  -- false
    push.l 0
    push.l 0
    ne.s ()
    io.print.s ()  -- true
    push.l 0
    push.i 1
    lt.s ()
    jf nlt
    push.i 111
    io.print.s ()
    bind nlt
    push.l 0
    push.i 1
    ge.s ()
    jf nge
    push.i 222
    io.print.s ()
    bind nge
    push.l 0
    io.print.s ()  -- nan
    -- mixed equality
    push.i 1
    push.k 1.0
    eq.s ()
    io.print.s ()  -- true
    push.nil ()
    push.false ()
    eq.s ()
    io.print.s ()  -- false
    push.nil ()
    push.i 0
    ne.s ()
    io.print.s ()  -- true
    push.true ()
    push.true ()
    eq.s ()
    io.print.s ()  -- true
    -- negation edge cases
    push.k -2147483648
    neg.s ()
    io.print.s ()  -- 2147483648.0
    push.k 0.0
    neg.s ()
    io.print.s ()  -- -0.0
    push.i 5
    neg.s ()
    io.print.s ()  -- -5
    -- int overflow in MUL
    push.k 65536
    push.k 65536
    mul.s ()
    io.print.s ()  -- 4294967296.0
    mov.i r0 0
    ret.s ()
  end
  entry main
end
