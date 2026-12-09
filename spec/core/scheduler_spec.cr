require "../spec_helper"

describe CrymbleUI::Scheduler do
    describe "timer scheduling" do
        it "schedules a one-shot timer" do
            scheduler = CrymbleUI::Scheduler.new
            fired = false

            timer_id = scheduler.schedule(10.milliseconds) {
                fired = true
            }

            timer_id.should be >= 0
            fired.should be_false # Not fired yet
        end

        it "schedules a repeating timer" do
            scheduler = CrymbleUI::Scheduler.new
            fired = false

            timer_id = scheduler.schedule(10.milliseconds, repeating: true) {
                fired = true
            }

            timer_id.should be >= 0
            fired.should be_false # Not fired yet
        end

        it "returns unique timer IDs" do
            scheduler = CrymbleUI::Scheduler.new
            id1 = scheduler.schedule(10.milliseconds) { }
            id2 = scheduler.schedule(10.milliseconds) { }

            id1.should_not eq(id2)
        end
    end

    # The spec clock is held (src/core/clock.cr): time passes here only by Clock.advance, so every bound is exact.
    describe "next_wake_time" do
        it "returns nil when no timers scheduled" do
            scheduler = CrymbleUI::Scheduler.new
            scheduler.next_wake_time.should be_nil
        end

        it "returns time until next timer" do
            scheduler = CrymbleUI::Scheduler.new
            scheduler.schedule(100.milliseconds) { }
            scheduler.next_wake_time.should eq(100.milliseconds)
            CrymbleUI::Clock.advance(30.milliseconds)
            scheduler.next_wake_time.should eq(70.milliseconds)
            CrymbleUI::Clock.advance(100.milliseconds)
            scheduler.next_wake_time.should eq(Time::Span.zero) # overdue: zero, never negative
        end

        it "returns soonest timer when multiple scheduled" do
            scheduler = CrymbleUI::Scheduler.new
            scheduler.schedule(100.milliseconds) { }
            scheduler.schedule(50.milliseconds) { }
            scheduler.schedule(150.milliseconds) { }
            scheduler.next_wake_time.should eq(50.milliseconds)
        end
    end

    describe "run_expired_timers" do
        it "fires timer after delay" do
            scheduler = CrymbleUI::Scheduler.new
            fired = false
            scheduler.schedule(10.milliseconds) { fired = true }

            CrymbleUI::Clock.advance(10.milliseconds) # due exactly now
            scheduler.run_expired_timers.should eq(1)
            fired.should be_true
        end

        it "does not fire timer before delay" do
            scheduler = CrymbleUI::Scheduler.new
            fired = false
            scheduler.schedule(50.milliseconds) { fired = true }

            CrymbleUI::Clock.advance(49.milliseconds)
            scheduler.run_expired_timers.should eq(0)
            fired.should be_false
        end

        it "fires multiple expired timers" do
            scheduler = CrymbleUI::Scheduler.new
            count1 = 0
            count2 = 0
            scheduler.schedule(10.milliseconds) { count1 += 1 }
            scheduler.schedule(15.milliseconds) { count2 += 1 }

            CrymbleUI::Clock.advance(20.milliseconds)
            scheduler.run_expired_timers.should eq(2)
            count1.should eq(1)
            count2.should eq(1)
        end

        it "repeating timer fires once per interval" do
            scheduler = CrymbleUI::Scheduler.new
            fire_count = 0
            scheduler.schedule(20.milliseconds, repeating: true) { fire_count += 1 }

            3.times do
                CrymbleUI::Clock.advance(20.milliseconds)
                scheduler.run_expired_timers
            end
            fire_count.should eq(3)
        end

        it "one-shot timer fires only once" do
            scheduler = CrymbleUI::Scheduler.new
            fire_count = 0
            scheduler.schedule(10.milliseconds) { fire_count += 1 }

            CrymbleUI::Clock.advance(15.milliseconds)
            scheduler.run_expired_timers
            CrymbleUI::Clock.advance(15.milliseconds)
            scheduler.run_expired_timers
            fire_count.should eq(1)
        end

        it "reads the clock once per pass: a callback that moves it fires nothing more in that pass" do
            scheduler = CrymbleUI::Scheduler.new
            fired = [] of Symbol
            scheduler.schedule(10.milliseconds) { fired << :first; CrymbleUI::Clock.advance(1.second) }
            scheduler.schedule(20.milliseconds) { fired << :second }

            CrymbleUI::Clock.advance(10.milliseconds)
            scheduler.run_expired_timers.should eq(1)
            fired.should eq([:first])
            scheduler.run_expired_timers.should eq(1) # the next pass reads the moved clock
            fired.should eq([:first, :second])
        end
    end

    describe "cancel" do
        it "prevents timer from firing" do
            scheduler = CrymbleUI::Scheduler.new
            fired = false
            timer_id = scheduler.schedule(10.milliseconds) { fired = true }

            scheduler.cancel(timer_id)
            CrymbleUI::Clock.advance(15.milliseconds)
            scheduler.run_expired_timers.should eq(0)
            fired.should be_false
        end

        it "stops repeating timer" do
            scheduler = CrymbleUI::Scheduler.new
            fire_count = 0
            timer_id = scheduler.schedule(10.milliseconds, repeating: true) { fire_count += 1 }

            CrymbleUI::Clock.advance(10.milliseconds)
            scheduler.run_expired_timers
            fire_count.should eq(1) # instrument: it ran

            scheduler.cancel(timer_id)
            CrymbleUI::Clock.advance(20.milliseconds)
            scheduler.run_expired_timers
            fire_count.should eq(1)
        end

        it "does nothing for invalid timer ID: the scheduled timer stays and fires" do
            scheduler = CrymbleUI::Scheduler.new
            fired = false
            scheduler.schedule(10.milliseconds) { fired = true }

            scheduler.cancel(9999)
            scheduler.pending_count.should eq(1)
            CrymbleUI::Clock.advance(10.milliseconds)
            scheduler.run_expired_timers.should eq(1)
            fired.should be_true
        end
    end

    describe "repeating-timer reschedule grid (steady cursor blink)" do
        it "reschedules on an absolute grid, not from the (late) service time" do
            scheduler = CrymbleUI::Scheduler.new
            scheduler.schedule(100.milliseconds, repeating: true) { }
            t0 = scheduler.first_wake_time.not_nil! # scheduled wake = start + 100ms

            # Service the timer 250ms LATE (past 2 full intervals) — a long GC pause / busy loop.
            CrymbleUI::Clock.advance(350.milliseconds) # t0 + 250ms
            scheduler.run_expired_timers

            # Absolute grid: the next wake is the first t0 + k·100ms strictly after `now`
            # (t0+100, +200 are <= now; +300 lands). A "reschedule from now" regression would
            # give (t0+250)+100 = t0+350ms and drift permanently.
            scheduler.first_wake_time.not_nil!.should eq(t0 + 300.milliseconds)
        end

        it "does not carry sub-interval lateness into the next period" do
            scheduler = CrymbleUI::Scheduler.new
            scheduler.schedule(100.milliseconds, repeating: true) { }
            t0 = scheduler.first_wake_time.not_nil!

            CrymbleUI::Clock.advance(115.milliseconds) # t0 + 15ms
            scheduler.run_expired_timers # serviced 15ms late
            scheduler.first_wake_time.not_nil!.should eq(t0 + 100.milliseconds)
        end
    end
end
