; CLEAN: the half shape with a callee that returns {double, double}: both come back in xmm0-xmm1 (fastcc and the
; C convention alike), so dropping the second loses nothing on the x87 stack. Expected: exit 0.
target triple = "x86_64-unknown-linux-gnu"

define internal fastcc { double, double } @callee2(ptr %p) noinline {
  %a = load double, ptr %p
  %r0 = insertvalue { double, double } poison, double %a, 0
  %r1 = insertvalue { double, double } %r0, double 1.0, 1
  ret { double, double } %r1
}

define internal fastcc double @clean_two(ptr %p) noinline {
  %r = tail call fastcc { double, double } @callee2(ptr %p)
  %x = extractvalue { double, double } %r, 0
  ret double %x
}

define double @entry(ptr %p) {
  %x = call fastcc double @clean_two(ptr %p)
  ret double %x
}
