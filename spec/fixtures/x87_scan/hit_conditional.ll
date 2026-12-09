; HIT: a conditional tail call. llc folds the branch into the jump (`jne callee4`), which a matcher for a plain
; `jmp` misses. Expected: exit 1, hit_conditional named.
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

define internal fastcc double @hit_conditional(ptr %p, i1 %c) noinline {
  br i1 %c, label %a, label %b
a:
  %r = tail call fastcc { double, double, double, double } @callee4(ptr %p)
  %x = extractvalue { double, double, double, double } %r, 0
  ret double %x
b:
  ret double 0.0
}

define double @entry(ptr %p, i1 %c) {
  %x = call fastcc double @hit_conditional(ptr %p, i1 %c)
  ret double %x
}
