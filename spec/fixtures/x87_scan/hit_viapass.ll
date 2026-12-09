; HIT: a two-level pass-through. clean_pass returns callee4's whole result (same type: nothing is discarded, so it
; is clean); hit_viapass tail-calls clean_pass and keeps only element 0 (`jmp clean_pass`, which jumps on to
; callee4). Expected: exit 1, hit_viapass named, clean_pass not.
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

define internal fastcc { double, double, double, double } @clean_pass(ptr %p) noinline {
  %r = tail call fastcc { double, double, double, double } @callee4(ptr %p)
  ret { double, double, double, double } %r
}

define internal fastcc double @hit_viapass(ptr %p) noinline {
  %r = tail call fastcc { double, double, double, double } @clean_pass(ptr %p)
  %x = extractvalue { double, double, double, double } %r, 0
  ret double %x
}

define double @entry(ptr %p) {
  %x = call fastcc double @hit_viapass(ptr %p)
  ret double %x
}
