module CrymbleUI
  # The library's one clock: what the timers, the double-click checks and anything else that measures time read.
  # Wall time (Time.instant) unless a test has set it - then it stands still until the test advances it, so a spec or
  # the fuzzer decides what counts as "0.4 s later" with no real time passing.
  #
  # A SPEC'S TIME MOVES ONLY WHEN THE SPEC MOVES IT. In a spec build the clock is never wall time: unheld it stands at
  # SPEC_EPOCH, one instant for the whole process, and every example starts there again; `advance` is how time passes
  # in a spec. By construction, not by a hook a spec_helper must require first: a read at load before any helper, in a
  # hook or between two examples is the spec's time, never the machine's - left on wall time, a verdict would depend on
  # how much real time passed between two lines (a double-click that is one only when the machine is quick, a timer
  # due only when it is slow). This file is the clock's one owner: spec code only reads it (now) and moves it
  # (advance) - the spec clock tripwire, tools/spec_clock.cr, refuses anything else it does with a Clock.
  module Clock
    @@fixed : Time::Instant? = nil

    def self.now : Time::Instant
      @@fixed || unheld
    end

    # Hold the clock at `instant` (a test only).
    def self.set(instant : Time::Instant) : Nil
      @@fixed = instant
    end

    # Move a held clock forward; a running one is held at now + span.
    def self.advance(span : Time::Span) : Nil
      @@fixed = now + span
    end

    # Back to unheld: wall time; in a spec build the spec epoch.
    def self.reset : Nil
      @@fixed = nil
    end

    # A spec build is one the spec runner is compiled into: a `Spec` that registers `after_each` hooks. Decided once the
    # whole program is read (`finished`), so no require order changes it.
    macro finished
      {% if @top_level.has_constant?("Spec") && @top_level.constant("Spec").class.has_method?("after_each") %}
        # The instant a spec build's clock stands at: one read of the real clock, made once
        SPEC_EPOCH = Time.instant

        private def self.unheld : Time::Instant
          SPEC_EPOCH
        end

        # Every example starts at the epoch, whatever the one before it moved
        ::Spec.after_each { CrymbleUI::Clock.reset }
      {% else %}
        private def self.unheld : Time::Instant
          Time.instant
        end
      {% end %}
    end
  end
end
