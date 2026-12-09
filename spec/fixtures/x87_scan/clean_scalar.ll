; CLEAN: tail calls whose callee returns one FP scalar, which sits in xmm0: nothing is ever on the x87 stack. The
; return types differ (double into {double}; {double, i64} into double), so a type check alone does not clear
; them; the FP count does. Expected: exit 0.
target triple = "x86_64-unknown-linux-gnu"

define internal fastcc double @scalar(ptr %p) noinline {
  %a = load double, ptr %p
  ret double %a
}

define internal fastcc { double, i64 } @one_fp(ptr %p) noinline {
  %a = load double, ptr %p
  %r0 = insertvalue { double, i64 } poison, double %a, 0
  %r1 = insertvalue { double, i64 } %r0, i64 7, 1
  ret { double, i64 } %r1
}

define internal fastcc { double } @clean_wrap(ptr %p) noinline {
  %x = tail call fastcc double @scalar(ptr %p)
  %r = insertvalue { double } poison, double %x, 0
  ret { double } %r
}

define internal fastcc double @clean_one_fp(ptr %p) noinline {
  %r = tail call fastcc { double, i64 } @one_fp(ptr %p)
  %x = extractvalue { double, i64 } %r, 0
  ret double %x
}

define double @entry(ptr %p) {
  %a = call fastcc { double } @clean_wrap(ptr %p)
  %x = extractvalue { double } %a, 0
  %y = call fastcc double @clean_one_fp(ptr %p)
  %s = fadd double %x, %y
  ret double %s
}
