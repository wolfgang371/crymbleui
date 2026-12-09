; HIT: the minimal shape (the LLVM-only reduction of the miscompile). hit_direct tail-calls a function returning
; {double x4} and returns only element 0; llc emits `jmp callee4`, so the element callee4 returns on the x87 stack
; is never popped. Expected: exit 1, hit_direct named.
target triple = "x86_64-unknown-linux-gnu"

; Returns four doubles: under fastcc on x86_64 three come back in xmm0-xmm2 and the fourth on the x87 stack.
define internal fastcc { double, double, double, double } @callee4(ptr %p) noinline {
  %a = load double, ptr %p
  %r0 = insertvalue { double, double, double, double } poison, double %a, 0
  %r1 = insertvalue { double, double, double, double } %r0, double 1.0, 1
  %r2 = insertvalue { double, double, double, double } %r1, double 2.0, 2
  %r3 = insertvalue { double, double, double, double } %r2, double 3.0, 3
  ret { double, double, double, double } %r3
}

define internal fastcc double @hit_direct(ptr %p) noinline {
  %r = tail call fastcc { double, double, double, double } @callee4(ptr %p)
  %x = extractvalue { double, double, double, double } %r, 0
  ret double %x
}

define double @entry(ptr %p) {
  %x = call fastcc double @hit_direct(ptr %p)
  ret double %x
}
