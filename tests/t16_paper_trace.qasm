-- The paper's §7 worked trace. add1 is inlined; r0 = CONST(10); r1 = TYPED(int).
-- Expected residual for the trace: CALL/INC_R/RET 0 bytes, MUL_SI folds to 33,
-- PUSH_R r1 aliases, ADD_S emits one ADD_RI(t0, r1, 33), POP_R r2 aliases.
-- r1 is set before the call and read after it, exactly as in the paper: with register
-- windows (SPEC §8) r1 survives the call, and add1 writes only r0, so nothing is saved.
module:
  func add1 = 1:
    reg.inc r0
    ret r0
  end

  func main = 0:
    local x = ()
    local.set x 7
    reg.load r1 x
    reg.set r0 10
    call add1
    reg.set r2 (add (mul.i r0 3) r1)
    io.print r2
    ret 0
  end
  entry main
end
