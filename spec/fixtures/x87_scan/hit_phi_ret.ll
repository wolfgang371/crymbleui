; HIT: the tail calls' results reach `ret` only through a phi in the ret block. CodeGenPrepare duplicates the ret
; into each predecessor, and llc emits `jmp callee4` on both paths: a scanner that wants the ret right after the
; call misses it. Expected: exit 1, hit_phi_ret named.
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

define internal fastcc double @hit_phi_ret(ptr %p, ptr %q, i1 %c) noinline {
  br i1 %c, label %a, label %b
a:
  %r1 = tail call fastcc { double, double, double, double } @callee4(ptr %p)
  br label %done
b:
  %r2 = tail call fastcc { double, double, double, double } @callee4(ptr %q)
  br label %done
done:
  %r = phi { double, double, double, double } [ %r1, %a ], [ %r2, %b ]
  %x = extractvalue { double, double, double, double } %r, 0
  ret double %x
}

define double @entry(ptr %p, ptr %q, i1 %c) {
  %x = call fastcc double @hit_phi_ret(ptr %p, ptr %q, i1 %c)
  ret double %x
}
