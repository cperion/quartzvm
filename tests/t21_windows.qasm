-- Register windows (SPEC §8): r1..r7 survive every call. Covers inlined callees that write
-- caller-live registers, non-inlined (recursive, past the inline cap) and dynamic calls, and every
-- representation across a call: raw int, double bank, raw pointer (moved by GC in the callee),
-- constants and aliases.
module:
  proto clobber = 1
  proto deep = 1
  proto churn = 1
  proto main = 0
  global fnv = nil
  define clobber:  -- writes r1..r5 (inlined: the caller's live ones are saved)
    mov.i r1 91
    mov.i r2 92
    mov.k r3 9.5
    mov.i r4 94
    mov.i r5 95
    push.r r0
    push.r r1
    add.s ()
    pop.r r0
    ret.s ()
  end
  define deep:  -- recursive: past the inline cap the calls are real
    label rec = ()
    push.r r0
    push.i 0
    le.s ()
    jf rec
    ret.s ()
    bind rec
    push.r r0
    pop.r r3  -- r3 = n (must survive the recursive call)
    reg.dec r0
    mov.i r5 77  -- a CONST across the call
    call deep
    push.r r0
    push.r r3
    add.s ()
    push.r r5
    sub.si 76
    add.s ()
    pop.r r0  -- deep(n) = deep(n-1) + n + 1
    ret.s ()
  end
  define churn [locals = 1]:  -- allocates: a collection may move the caller's objects
    label top = ()
    label out = ()
    push.i 0
    pop.l 0
    bind top
    push.l 0
    push.k 3000
    lt.s ()
    jf out
    obj.new ()
    dup ()
    push.l 0
    obj.set.s sym.g
    pop.r r6  -- written: the caller's r6 must come back
    push.l 0
    add.si 1
    pop.l 0
    jmp top
    bind out
    ret.s ()
  end
  define main:
    mov.i r1 5  -- CONST
    mov.k r2 2.5
    push.r r2
    push.k 0.25
    add.s ()
    pop.r r2  -- r2 = 2.75 (double bank)
    push.r r1
    add.si 1000
    pop.r r3  -- r3 = 1005 (raw int)
    obj.new ()
    dup ()
    push.i 42
    obj.set.s sym.v
    pop.r r4  -- r4 = object (raw pointer)
    push.r r3
    pop.r r7  -- r7 = alias of r3
    mov.i r0 1
    call clobber  -- inlined, writes r1..r5
    push.r r0
    io.print.s ()  -- 92
    push.r r1
    push.r r2
    add.s ()
    io.print.s ()  -- 7.75
    push.r r3
    push.r r7
    add.s ()
    io.print.s ()  -- 2010
    push.r r4
    obj.get.s sym.v
    io.print.s ()  -- 42
    mov.i r0 30
    call deep  -- real calls below the inline cap
    push.r r0
    io.print.s ()  -- 30*31/2 + 30 = 495
    push.r r3
    push.r r2
    add.s ()
    io.print.s ()  -- 1007.75
    mov.i r6 6
    mov.i r0 0
    call churn  -- allocates 3000 objects
    push.r r4
    obj.get.s sym.v
    push.r r6
    add.s ()
    io.print.s ()  -- 48: r4 (moved?) and r6 survive
    push.k clobber
    global.set.s fnv
    mov.i r0 2
    global.get fnv
    call_s.s 1  -- dynamic call
    push.r r0
    push.r r1
    add.s ()
    push.r r3
    add.s ()
    io.print.s ()  -- 93 + 5 + 1005 = 1103
    push.r r4
    obj.get.s sym.v
    io.print.s ()  -- 42
    mov.i r0 0
    ret.s ()
  end
  entry main
end
