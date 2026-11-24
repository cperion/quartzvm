-- Direct wordcode test for closures, folded expressions, inlining, and polymorphic call_s.
module:
  func adder = [params = 1, upvs = 1]:
    ret (add r0 (upv.get 0))
  end

  func make_adder = 1:
    ret (clo.new adder [r0])
  end

  func linear = [params = 1, upvs = 2]:
    ret (add (mul r0 (upv.get 0)) (upv.get 1))
  end

  func make_linear = 2:
    ret (clo.new linear [r0, r1])
  end

  func apply = 2:
    push.r r0
    reg.set r0 r1
    call_s.s 1
    ret r0
  end

  func main = 0:
    local a    = ()
    local lin  = ()
    label done = ()
    label lp   = ()

    reg.set r0 10
    call make_adder
    local.set a r0
    reg.set r0 3
    reg.set r1 5
    call make_linear
    local.set lin r0

    -- call both through apply (polymorphic call_s)
    reg.load r0 a
    reg.set r1 32
    call apply
    io.print r0                              -- 42
    reg.load r0 lin
    reg.set r1 10
    call apply
    io.print r0                              -- 35

    -- tight loop calling capturing closure
    reg.set r2 0
    reg.set r3 0
    block done:
      loop lp:
        br_unless done (lt r2 1000)
        reg.set r0 r2
        call_s 1 lin
        reg.set r3 (add r3 r0)
        reg.inc r2
        br lp
      end
    end
    io.print r3                              -- sum_{i=0}^{999} (3*i + 5) = 1503500
    ret 0
  end
  entry main
end
