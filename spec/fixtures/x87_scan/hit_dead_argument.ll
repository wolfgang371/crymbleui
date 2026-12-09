; HIT: the real case, reduced from the --release IR of spec/fixtures/x87_tailcall_repro.cr (Crystal 1.22.1 /
; LLVM 22). In Crystal, `origin` returns a V2 ({double, double}) and `absolute_bounds` an R ({V2, Sz}). Dead-argument
; elimination rewrote both return types: origin is defined returning `double` (only .x is ever read), while its tail
; call still returns {%V2, %Sz}. So the types in the function NAME say nothing; only the IR's own types count. The
; named struct types must be resolved to find the four doubles. llc emits `jmp absolute_bounds`.
; Expected: exit 1, the origin function named.
target triple = "x86_64-unknown-linux-gnu"

%"X87TailcallRepro::V2" = type { double, double }
%"X87TailcallRepro::Sz" = type { double, double }

define internal fastcc double @"*X87TailcallRepro::origin<X87TailcallRepro::Node>:X87TailcallRepro::V2"(ptr readonly captures(none) %node) unnamed_addr {
alloca:
  %0 = tail call fastcc { %"X87TailcallRepro::V2", %"X87TailcallRepro::Sz" } @"*X87TailcallRepro::Node#absolute_bounds:X87TailcallRepro::R"(ptr %node)
  %newret = extractvalue { %"X87TailcallRepro::V2", %"X87TailcallRepro::Sz" } %0, 0
  %oldret = extractvalue %"X87TailcallRepro::V2" %newret, 0
  ret double %oldret
}

; (the real body recurses through the parent and adds its position; reduced to the loads)
define internal fastcc { %"X87TailcallRepro::V2", %"X87TailcallRepro::Sz" } @"*X87TailcallRepro::Node#absolute_bounds:X87TailcallRepro::R"(ptr readonly captures(none) %self) unnamed_addr noinline {
alloca:
  %x.in = getelementptr i8, ptr %self, i64 16
  %x = load double, ptr %x.in, align 8
  %y.in = getelementptr i8, ptr %self, i64 24
  %y = load double, ptr %y.in, align 8
  %w.in = getelementptr i8, ptr %self, i64 32
  %w = load double, ptr %w.in, align 8
  %h.in = getelementptr i8, ptr %self, i64 40
  %h = load double, ptr %h.in, align 8
  %v0 = insertvalue %"X87TailcallRepro::V2" poison, double %x, 0
  %v1 = insertvalue %"X87TailcallRepro::V2" %v0, double %y, 1
  %s0 = insertvalue %"X87TailcallRepro::Sz" poison, double %w, 0
  %s1 = insertvalue %"X87TailcallRepro::Sz" %s0, double %h, 1
  %r0 = insertvalue { %"X87TailcallRepro::V2", %"X87TailcallRepro::Sz" } poison, %"X87TailcallRepro::V2" %v1, 0
  %r1 = insertvalue { %"X87TailcallRepro::V2", %"X87TailcallRepro::Sz" } %r0, %"X87TailcallRepro::Sz" %s1, 1
  ret { %"X87TailcallRepro::V2", %"X87TailcallRepro::Sz" } %r1
}

define double @entry(ptr %node) {
  %x = call fastcc double @"*X87TailcallRepro::origin<X87TailcallRepro::Node>:X87TailcallRepro::V2"(ptr %node)
  ret double %x
}
