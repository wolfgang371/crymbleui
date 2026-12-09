; HIT: the caller keeps a prefix that is itself an aggregate. hit_half returns {double, double} (xmm0-xmm1) from a
; tail call returning {double x4}; llc still emits `jmp callee4`, and callee4's fourth double stays on the x87
; stack. Expected: exit 1, hit_half named.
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

define internal fastcc { double, double } @hit_half(ptr %p) noinline {
  %r = tail call fastcc { double, double, double, double } @callee4(ptr %p)
  %x = extractvalue { double, double, double, double } %r, 0
  %y = extractvalue { double, double, double, double } %r, 1
  %h0 = insertvalue { double, double } poison, double %x, 0
  %h1 = insertvalue { double, double } %h0, double %y, 1
  ret { double, double } %h1
}

define { double, double } @entry(ptr %p) {
  %x = call fastcc { double, double } @hit_half(ptr %p)
  ret { double, double } %x
}
