require "spec"
require "../platform/x87_guard"

# THE x87 SPEC GATE: an example that leaves an x87 fault nobody answered fails the run. A fault is answered by a
# raise that names it (a frame's end under LayerRenderer.fail_undeclared_swallows, X87Guard.assert_clean!), so an
# example that makes one on purpose and catches that raise with expect_raises passes. Any other - one a renderer
# reported without raising (a run that did not opt in, as core's), or the stack this hook itself finds dirty when
# the example ends - is held against the example that made it.
#
# A hook cannot fail its own example: Spec reports the example before its around_each and after_each hooks finish,
# and a raise there aborts the whole run. So the example is recorded (file:line) and the NEXT example's before_each
# fails, naming it. A pending example runs no hooks, so a record waits past it. The last example's record, and
# faults made outside any example, fail the run after Spec's summary: `at_exit { exit 1 }`, registered inside
# after_suite (one registered at the top level would run before the suite).
#
# Requires only the guard and "spec", so a spec group that does not load the GUI can use it:
# `require "crymble-ui/testing/x87_spec_hooks"`.
module CrymbleUI
  module Testing
    module X87SpecHooks
      # Examples that left an unanswered fault, not yet failed by a later example's before_each.
      class_getter offenders = [] of String
      # Unanswered faults counted against an example, so after_suite can tell the ones outside any example.
      class_property attributed = 0

      def self.unanswered : Int32
        X87Guard.faults_detected &- X87Guard.faults_answered
      end

      # Repairs a dirty stack (the check counts the fault).
      def self.repair_if_dirty : Nil
        X87Guard.repair if X87Guard.check
      end
    end
  end
end

Spec.around_each do |example|
  hooks = CrymbleUI::Testing::X87SpecHooks
  hooks.repair_if_dirty # a fault made before this example (a before_all, a file-level fixture) is not its own
  before = hooks.unanswered
  begin
    example.run
  ensure # an example that fails is still recorded - and only recorded: raising here would abort the run
    hooks.repair_if_dirty # the example's own end-of-example check
    left = hooks.unanswered &- before
    if left > 0
      hooks.attributed &+= left
      at = "#{Path[example.example.file].relative_to(Dir.current)}:#{example.example.line}"
      hooks.offenders << "crystal spec #{at} # #{example.example.description}: #{left} unanswered x87 " \
                         "#{left == 1 ? "fault" : "faults"}"
    end
  end
end

Spec.before_each do
  offenders = CrymbleUI::Testing::X87SpecHooks.offenders
  next if offenders.empty?
  named = offenders.join("; ")
  offenders.clear
  raise "an earlier example left the x87 FPU stack unclean (a miscompile, or a leak nobody answered): #{named}. " \
        "This example did not run - see docs/BUGFIXING.md"
end

Spec.after_suite do
  hooks = CrymbleUI::Testing::X87SpecHooks
  outside = hooks.unanswered &- hooks.attributed
  hooks.offenders << "#{outside} outside any example (a before_all, a file-level fixture)" if outside > 0
  next if hooks.offenders.empty?
  at_exit do
    STDERR.puts "\nX87 FAULTS NOBODY ANSWERED:\n  #{hooks.offenders.join("\n  ")}"
    exit 1
  end
end
