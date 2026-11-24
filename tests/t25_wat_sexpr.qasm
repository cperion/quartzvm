-- t25: Quartz-DSL .qasm features — zero strings, folded expressions, bare atoms,
--      lexical locals/labels, structured block/loop/when/branch, clo.new, obj/grow ops,
--      and O(1)-stack mutual tailcall.
module:
  global acc   = 0
  const  scale = 10

  -- Mutual O(1)-stack tail recursion
  proto even = 1
  proto odd  = 1

  define even:
    branch (eq r0 0) (do
      ret true
    end) (do
      reg.dec r0
      tailcall odd
    end)
  end

  define odd:
    branch (eq r0 0) (do
      ret false
    end) (do
      reg.dec r0
      tailcall even
    end)
  end

  -- Closure factory + folded upvalues
  func affine = [params = 1, upvs = 2]:
    ret (add (mul r0 (upv.get 0)) (upv.get 1))
  end

  func mk_affine = 2:
    ret (clo.new affine [r0, r1])
  end

  func main = 0:
    local pt   = ()
    local arr  = ()
    local fn   = ()
    label exit = ()
    label top  = ()

    -- Structured loop + block + br_unless + global.get/set
    reg.set r1 1
    block exit:
      loop top:
        br_unless exit (le r1 10)
        global.set acc (add (global.get acc) r1)
        reg.inc r1
        br top
      end
    end
    io.print (global.get acc)                -- 55

    -- Folded object & grow ops with bare atoms & sym.<field>
    local.set pt (obj.new ())
    obj.set pt sym.x 3
    obj.set pt sym.y 4
    io.print (add (mul (obj.get pt sym.x) (obj.get pt sym.x)) (mul (obj.get pt sym.y) (obj.get pt sym.y)))  -- 25

    local.set arr (grow.new i32)
    grow.push arr 10
    grow.push arr 20
    reg.set r0 (add (grow.get arr 0) (grow.get arr 1))
    grow.set arr 1 r0
    io.print (grow.get arr 1)                -- 30

    -- Folded clo.new + const global + call_s
    reg.set r0 3
    reg.set r1 scale
    call mk_affine
    local.set fn r0
    reg.set r0 7
    call_s 1 fn
    io.print r0                              -- 31

    -- O(1)-stack mutual tailcall (50,000 steps)
    reg.set r0 50000
    call even
    io.print r0                              -- true
    reg.set r0 49999
    call even
    io.print r0                              -- false
    ret 0
  end
  entry main
end
