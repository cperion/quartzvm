module:
  proto f = 1
  proto main = 0
  define f [locals = 2]:
    reg.inc r0
    call f
    ret.s ()
  end
  define main:
    mov.i r0 0
    call f
    ret.s ()
  end
  entry main
end
