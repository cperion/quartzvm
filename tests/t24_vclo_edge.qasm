-- Edge cases for virtual closures (K_VCLO):
-- 1. Mutual cycle materialization (A -> B -> A)
-- 2. DUP identity sharing across escape (a == b after one escapes, SETU after DUP)
-- 3. Equality folding (same vclo, distinct vclos, vclo vs nil, vclo vs heap closure)
-- 4. SWAP with VU_REG upvalue
-- 5. Non-inlined CALL_VCLO (proto > 64 words or args+upvs <= 8)
-- 6. Mutable upvalue (SETU on escaped closure disables upv_immutable cleanly)
module:
  proto get0 = [params = 0, upvs = 1]
  proto pair_sum = [params = 1, upvs = 2]
  proto big_vclo = [params = 1, upvs = 5]
  proto main = 0
  define get0:
    upv.get 0
    pop.r r0
    ret.s ()
  end
  define pair_sum:
    push.r r0
    upv.get 0
    add.s ()
    upv.get 1
    add.s ()
    pop.r r0
    ret.s ()
  end
  define big_vclo:
    push.r r0
    upv.get 0
    add.s ()
    upv.get 1
    add.s ()
    upv.get 2
    add.s ()
    upv.get 3
    add.s ()
    upv.get 4
    add.s ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    nop ()
    pop.r r0
    ret.s ()
  end
  define main [locals = 4]:
    label lp = ()
    label done = ()
    -- 1. Identity & equality folding without materializing
    clo.alloc get0
    dup ()
    push.i 77
    upv.set.s 0
    dup ()
    eq.s ()
    io.print.s ()  -- true (same vclo)
    clo.alloc get0
    clo.alloc get0
    eq.s ()
    io.print.s ()  -- false (distinct vclos)
    clo.alloc get0
    push.nil ()
    eq.s ()
    io.print.s ()  -- false (vclo vs nil)
    -- 2. DUP identity sharing across escape to table + CALL_S
    clo.alloc get0
    dup ()
    push.i 123
    upv.set.s 0
    dup ()
    pop.r r1  -- r1 holds K_VCLO(0)
    obj.new ()
    swap ()
    obj.set.s sym.f  -- escapes TOS(0): materializes K_VCLO(0) and redirects r1!
    push.r r1
    call_s.s 0
    push.r r0
    io.print.s ()  -- 123
    -- 3. Mutual cycle (A.upv[0] = B, B.upv[0] = A) materialized via table store
    clo.alloc get0
    pop.r r1  -- A
    clo.alloc get0
    pop.r r2  -- B
    push.r r1
    push.r r2
    upv.set.s 0  -- A.upv[0] = B
    push.r r2
    push.r r1
    upv.set.s 0  -- B.upv[0] = A
    obj.new ()
    dup ()
    push.r r1
    obj.set.s sym.a  -- escapes A -> materializes mutual cycle A <-> B!
    obj.get.s sym.a
    call_s.s 0  -- A() -> B
    push.r r0
    call_s.s 0  -- B() -> A
    push.r r0
    push.r r1
    eq.s ()
    io.print.s ()  -- true (same A!)
    -- 4. SWAP with live VU_REG upvalue (max scratch depth 3)
    mov.i r3 10
    mov.i r4 20
    clo.alloc pair_sum
    dup ()
    push.r r3
    upv.set.s 0  -- stack: [K_VCLO] (depth 1)
    push.r r3
    push.r r4
    add.s ()  -- stack: [K_VCLO, 30] (depth 2, 30 is live REP_INT in t1)
    swap ()  -- stack: [30, K_VCLO] (swaps live t1 and K_VCLO)
    dup ()  -- stack: [30, K_VCLO, K_VCLO]
    pop.r r5  -- r5 = K_VCLO, stack: [30, K_VCLO]
    swap ()  -- stack: [K_VCLO, 30]
    upv.set.s 1  -- K_VCLO.upv[1] = 30 (depth 0)
    mov.i r0 5
    push.r r5
    call_s.s 1  -- 5 + 10 + 30 = 45
    push.r r0
    io.print.s ()  -- 45
    -- 5. Non-inlined CALL_VCLO (1 arg + 5 upvs in loop)
    mov.i r2 0
    mov.i r3 0
    bind lp
    push.r r2
    push.i 100
    lt.s ()
    jf done
    clo.alloc big_vclo
    dup ()
    push.r r2
    upv.set.s 0
    dup ()
    push.i 1
    upv.set.s 1
    dup ()
    push.i 2
    upv.set.s 2
    dup ()
    push.i 3
    upv.set.s 3
    dup ()
    push.i 4
    upv.set.s 4
    push.r r2
    pop.r r0
    call_s.s 1  -- 2*r2 + 10
    push.r r3
    push.r r0
    add.s ()
    pop.r r3
    reg.inc r2
    jmp lp
    bind done
    push.r r3
    io.print.s ()  -- sum_{i=0}^{99} (2*i + 10) = 9900 + 1000 = 10900
    -- 6. Mutable upvalue (SETU on escaped closure in local -> must NOT stale-fold)
    clo.alloc get0
    dup ()
    push.i 1
    upv.set.s 0
    pop.l 0
    push.l 0
    call_s.s 0
    push.r r0
    io.print.s ()  -- 1
    push.l 0
    push.i 99
    upv.set.s 0  -- mutate upv[0] on already-stored closure!
    push.l 0
    call_s.s 0
    push.r r0
    io.print.s ()  -- 99
    mov.i r0 0
    ret.s ()
  end
  entry main
end
