-- Restoring a caller register must not overwrite the callee's result.
module:
  proto answer = 0
  proto main = 0
  define answer:
    mov.i r0 77
    ret.s ()
  end
  define main:
    mov.i r6 123
    call answer
    push.r r0
    io.print.s ()
    push.r r6
    io.print.s ()
    mov.i r0 0
    ret.s ()
  end
  entry main
end
