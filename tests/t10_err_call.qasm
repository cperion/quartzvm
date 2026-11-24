module:
  proto main = 0
  define main:
    push.i 1
    io.print.s ()
    mov.i r0 1
    push.i 5
    call_s.s 1
    ret.s ()
  end
  entry main
end
