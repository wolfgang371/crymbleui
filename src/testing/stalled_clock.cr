# THE STALLED CLOCK (`-Dstalled_clock`): every read of the real clock finds a stall since the read before it.
#
# A spec's verdict must not depend on how much real time passes between two of its lines: under load a fiber is
# preempted, a GC pause or a page fault lands, and any amount of time passes between two lines. This makes that happen
# at every read, on purpose: `Time.instant` (the real clock - the one CrymbleUI::Clock reads when nothing holds it,
# and the one a spec reads itself) returns the real instant plus STALL for every read so far, so between any two reads
# at least STALL passed - more than any interval the library times (a double-click, a flash, a caret blink, a timer's
# delay) and any budget a spec could set on elapsed time. A spec that is green here is green however slow the machine;
# one that goes red here read the real clock for its verdict.
#
# `crystal spec -Dstalled_clock -- --tag '~slow'` - the whole suite, as the fast run. An app's spec_helper requires it
# too (`crymble-ui/testing/stalled_clock`, as core's does) and runs its own suites so; without the flag it is nothing.
# Only user code is stalled: the runtime (sleep, select timeouts, the event loop) reads Crystal::System::Time.instant,
# which this leaves alone.
{% if flag?(:stalled_clock) %}
  module StalledClock
    STALL = 10.seconds

    @@reads = Atomic(Int64).new(0)

    # How many stalls have passed by this read (the first read finds one)
    def self.stalls : Int64
      @@reads.add(1) &+ 1
    end
  end

  def Time.instant : Time::Instant
    Crystal::System::Time.instant + StalledClock::STALL * StalledClock.stalls
  end
{% end %}
