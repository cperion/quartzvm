-- Recursive Fibonacci — valid standalone .qasm AND valid Quartz DSL!
module:
  proto fib = 1
  define fib:
    local n = ()
    local a = ()
    when (lt r0 2):
      ret r0
    end
    local.set n r0
    reg.set r0 (sub.i r0 1)
    call fib
    local.set a r0
    reg.set r0 (sub.i n 2)
    call fib
    ret (add a r0)
  end

  func main = 0:
    reg.set r0 32
    call fib
    io.print r0
    ret 0
  end
  entry main
end
