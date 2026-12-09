require "./types"
require "./clock"

module CrymbleUI
    # A scheduled timer, as App#every / App#after return it: `cancel` stops it. Cancelling a timer
    # that has already fired (or was cancelled) does nothing.
    struct Timer
        def initialize(@scheduler : Scheduler, @id : Int32)
        end

        def cancel : Nil
            @scheduler.cancel(@id)
        end
    end

    # Timer-based scheduler for animations and delayed actions
    # Manages a priority queue of timers sorted by wake time
    class Scheduler
        # Timer entry in the queue
        private class Entry
            getter id : Int32
            property wake_time : Time::Instant  # Monotonic time
            getter interval : Time::Span?
            getter callback : Proc(Nil)

            def initialize(@id : Int32, @wake_time : Time::Instant, @interval : Time::Span?, @callback : Proc(Nil))
            end

            def repeating?
                !@interval.nil?
            end
        end

        @timers : Array(Entry)
        @next_id : Int32
        @cancelled_ids : Set(Int32) = Set(Int32).new

        def initialize
            @timers = [] of Entry
            @next_id = 0
        end

        # Schedule a timer
        # Returns timer ID that can be used to cancel
        def schedule(delay : Time::Span, repeating : Bool = false, &block : -> Nil) : Int32
            id = @next_id
            # Wraps rather than raises. After 2^32 schedules an id repeats: a live timer outliving 4e9 later ones is
            # not a real case, but a stale holder's cancel(old_id) would then cancel an unrelated new timer.
            @next_id &+= 1

            wake_time = Clock.now + delay
            interval = repeating ? delay : nil

            timer = Entry.new(id, wake_time, interval, block)
            @timers << timer

            # Keep sorted by wake time
            @timers.sort_by! &.wake_time

            id
        end

        # Cancel a timer by ID
        def cancel(timer_id : Int32)
            @timers.reject! { |t| t.id == timer_id }
            @cancelled_ids.add(timer_id)
        end

        # Number of timers currently scheduled (pending or repeating). `cancel` reject!s
        # synchronously, so this reflects the live count immediately after a stop.
        def pending_count : Int32
            @timers.size
        end

        # Earliest scheduled wake time (nil if empty). Exposed for tests that verify the
        # absolute-grid reschedule; the queue is kept sorted so `first` is the soonest.
        def first_wake_time : Time::Instant?
            @timers.first?.try(&.wake_time)
        end

        # Get time until next timer fires
        # Returns nil if no timers scheduled
        def next_wake_time : Time::Span?
            return nil if @timers.empty?

            now = Clock.now
            next_timer = @timers.first
            remaining = next_timer.wake_time - now

            # Return 0 if already expired
            remaining > Time::Span.zero ? remaining : Time::Span.zero
        end

        # Run all expired timers
        # Returns number of timers that fired.
        # The time is Clock's, as schedule's and next_wake_time's: one clock (a spec moves it with Clock.advance). Read
        # once: a callback that moves the clock changes neither which timers this pass fires nor where they reschedule.
        def run_expired_timers : Int32
            return 0 if @timers.empty?
            now = Clock.now

            fired_count = 0

            # Find all expired timers
            expired = [] of Entry
            @timers.each do |timer|
                break if timer.wake_time > now
                expired << timer
            end

            # Remove expired timers
            @timers.shift(expired.size)

            # Fire callbacks and reschedule repeating timers
            @cancelled_ids.clear
            expired.each do |timer|
                timer.callback.call
                fired_count += 1

                # Reschedule if repeating — but skip if callback self-cancelled
                if timer.repeating? && (iv = timer.interval) && !@cancelled_ids.includes?(timer.id)
                    # Reschedule on an ABSOLUTE grid (wake_time + interval), NOT from the clock.
                    # Rescheduling from `Time.instant` here made every period drift by however late
                    # this fire was serviced (a GC pause, competing timers, render time), so e.g. the
                    # cursor blink wandered "off longer/shorter". Advancing the scheduled wake keeps
                    # every repeating timer phase-locked to T0 + k·interval.
                    timer.wake_time += iv
                    if timer.wake_time <= now
                        # Fell behind by more than one interval (e.g. a long GC pause) — skip the
                        # missed ticks so we resume just after `now` instead of firing a catch-up burst.
                        missed = ((now - timer.wake_time).total_nanoseconds / iv.total_nanoseconds).to_i + 1
                        timer.wake_time += iv * missed
                    end
                    @timers << timer
                end
            end

            # Re-sort if we rescheduled any timers
            @timers.sort_by! &.wake_time unless expired.select(&.repeating?).empty?

            fired_count
        end

        # Check if any timers are scheduled
        def has_timers? : Bool
            !@timers.empty?
        end

        # Clear all timers
        def clear
            @timers.clear
        end
    end
end
