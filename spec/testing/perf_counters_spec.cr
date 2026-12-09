require "../spec_helper"
require "../../src/testing/driver"
require "../../src/testing/perf_counters"
require "../support/thread_move"
require "../support/perf_competitors"

# THE CPU COUNTERS (CrymbleUI::Testing::PerfCounters): instructions:u and cycles:u of the CALLING thread
# (perf_event_open; a scenario opens them on the thread that runs its frames - CrymbleUI.on_gui_thread), and the
# bytes that thread asked the GC for - another thread's (the runtime's monitor, an app's spawns) never count. Without
# perf_event (kernel.perf_event_paranoid > 2) the instruction counts read -1. They open only on a fiber that stays on
# its thread: a spec process's default context is not one (its monitor moves a fiber blocked in a File open to
# another thread - spec/support/thread_move.cr), so every example counts on a pinned thread (CrymbleUI.on_gui_thread).

private class PcApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("P", 300, 600) do
      vstack do
        8.times { |i| button("b#{i}", id: "b#{i}") { } }
      end
    end
  end
end

describe CrymbleUI::Testing::PerfCounters do
  it "counts the instructions of a step run on the GUI thread, and more for more of the same work" do
    pending!("no perf_event here (perf_event_paranoid > 2)") unless CrymbleUI::Testing::PerfCounters.available?
    one = two = 0_i64
    CrymbleUI.on_gui_thread do
      app = PcApp.new
      ui = CrymbleUI::Testing::Driver.new(app, renderer: CrymbleUI::Testing::TestRenderer.new(300, 600, pixels: false))
      counters = CrymbleUI::Testing::PerfCounters.open
      ui.hover "b1" # warm
      one = counters.measure { ui.hover "b2"; ui.hover "b1" }.instructions
      two = counters.measure { 2.times { ui.hover "b2"; ui.hover "b1" } }.instructions
      counters.close
    end
    one.should be > 0
    (two > one * 1.5).should be_true, "twice the work: #{one} -> #{two}"
  end

  it "counts the bytes a block allocates: exactly what it asked the GC for" do
    kept = nil
    bytes = 0_i64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      bytes = counters.measure { kept = Array(Int64).new(100_000, 0_i64) }.gc_bytes
      counters.close
    end
    kept.not_nil!.size.should eq(100_000)
    bytes.should eq(instance_sizeof(Array(Int64)) + 800_000) # the Array, then its buffer
  end

  it "counts a buffer that grows: each move to a larger block" do
    kept = [] of Int64
    bytes = 0_i64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      bytes = counters.measure { 100_000.times { |i| kept << i.to_i64 } }.gc_bytes
      counters.close
    end
    kept.size.should eq(100_000)
    bytes.should be >= 800_000 # the last block alone holds the 100,000
  end

  it "counts a realloc only when the block moved: in place nothing, moved the new size" do
    block = GC.malloc_atomic(100)
    shrunk = moved = block
    in_place = grown = 0_i64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      in_place = counters.measure { shrunk = GC.realloc(block, 90) }.gc_bytes
      grown = counters.measure { moved = GC.realloc(shrunk, 100_000) }.gc_bytes
      counters.close
    end
    shrunk.should eq(block) # the GC kept the block: nothing new
    in_place.should eq(0)
    moved.should_not eq(shrunk)
    grown.should eq(100_000)
  end

  it "counts only the bytes of the thread it was opened on: another thread's allocations do not count" do
    mine = theirs = 0_i64
    kept = nil
    CrymbleUI.on_gui_thread do # the frame thread, as the scorecard's
      counters = CrymbleUI::Testing::PerfCounters.open
      mine = counters.measure do
        # 8 MB on another thread while this one waits for it
        Fiber::ExecutionContext::Isolated.new("other") do
          other = CrymbleUI::Testing::PerfCounters.open
          theirs = other.measure { kept = Array(Int64).new(1_000_000, 0_i64) }.gc_bytes
          other.close
        end.wait
      end.gc_bytes
      counters.close
    end
    kept.not_nil!.size.should eq(1_000_000)
    mine.should be < 4096                                       # this one only its own: starting and waiting for it
    theirs.should eq(instance_sizeof(Array(Int64)) + 8_000_000) # that thread's counter saw its bytes
  end

  # A counter holds the thread it was opened on (the pid-0 group, the thread-local's address); a fiber the runtime may
  # move to another thread would leave it there - the old thread's counts, idle once the fiber left, read as the
  # block's: measured, 775 K instructions and 53 KB of a block's 12 M and 800 KB, `counted` true. So it refuses to
  # open on one, saying why: the move is forced in the block (spec/support/thread_move.cr), so an open that did not
  # refuse reads that mixed count every run.
  {% if flag?(:unix) %}
    it "refuses to open on a fiber the runtime may move to another thread: never a count split between two" do
      in_a_context_of_its_own do
        expect_raises(Exception, /may move this fiber to another thread/) do
          counters = CrymbleUI::Testing::PerfCounters.open
          sample = counters.measure { move_to_another_thread; Array(Int64).new(100_000, 0_i64) }
          counters.close
          STDERR.puts "counted across a move: #{sample}"
        end
      end
    end

    # ...and only the fiber that opened it reads it: once that pinned fiber is done its thread goes back to the pool
    # (another context may take it, or it exits and its thread-local with it)
    it "refuses a read by any fiber but the one that opened it" do
      counters = nil
      CrymbleUI.on_gui_thread { counters = CrymbleUI::Testing::PerfCounters.open }
      expect_raises(Exception, /read by another fiber or on another thread/) { counters.not_nil!.read }
      counters.not_nil!.close
    end
  {% end %}

  # THE HARDWARE'S INSTRUCTIONS ARE NOT EXACT: instructions:u counts one more for every return from an interrupt or a
  # fault. The group reads the far transfers retired in user mode beside it, in one read(), and subtracts them; a
  # read that did not count the whole time (in error: no counters; or rotated) counts nothing.
  it "knows each vendor's far-transfer event: AMD 0xc6, Intel BR_INST_RETIRED.FAR_BRANCH, others none" do
    CrymbleUI::Testing::PerfCounters.far_transfer_event("AuthenticAMD").should eq(0xc6_u64)
    CrymbleUI::Testing::PerfCounters.far_transfer_event("GenuineIntel").should eq(0x40c4_u64)
    CrymbleUI::Testing::PerfCounters.far_transfer_event("HygonGenuine").should be_nil
    CrymbleUI::Testing::PerfCounters.far_transfer_event("").should be_nil
  end

  it "takes a group's read as counted only when it ran the whole time it was enabled, and whole" do
    words = Slice[3_u64, 1000_u64, 1000_u64, 7_u64, 8_u64, 9_u64, 0_u64, 0_u64]
    CrymbleUI::Testing::PerfCounters.counted?(words, 48, 3).should be_true
    CrymbleUI::Testing::PerfCounters.counted?(words, 40, 3).should be_false # read short
    CrymbleUI::Testing::PerfCounters.counted?(words, 48, 2).should be_false # another group size than opened
    multiplexed = Slice[3_u64, 1000_u64, 600_u64, 7_u64, 8_u64, 9_u64, 0_u64, 0_u64]
    CrymbleUI::Testing::PerfCounters.counted?(multiplexed, 48, 3).should be_false
    never = Slice[3_u64, 0_u64, 0_u64, 0_u64, 0_u64, 0_u64, 0_u64, 0_u64]
    CrymbleUI::Testing::PerfCounters.counted?(never, 48, 3).should be_false # never scheduled
    sample = CrymbleUI::Testing::PerfCounters::Sample.new(1000_i64, 5_i64, 0_i64, 3_i64)
    sample.exact_instructions.should eq(997)
    sample.copy_with(far_transfers: -1_i64).exact_instructions.should eq(-1) # no far-transfer event: no exact count
    sample.copy_with(counted: false).exact_instructions.should eq(-1)        # not counted: none
  end

  it "counts the same lock-free work the same, every time, as instructions minus far transfers" do
    pending!("no perf_event here (perf_event_paranoid > 2)") unless CrymbleUI::Testing::PerfCounters.available?
    # verified on AMD (Zen+); Intel's far-branch event is in the table, its exactness not yet measured
    pending!("exactness verified on AMD only") unless CrymbleUI::Testing::PerfCounters.vendor == "AuthenticAMD"
    samples = [] of CrymbleUI::Testing::PerfCounters::Sample
    fits = false
    CrymbleUI.on_gui_thread do
      fits = pinned_group_fits?
      counters = CrymbleUI::Testing::PerfCounters.open
      work = -> { s = 0_u64; 2_000_000.times { |i| s = s &+ (i.to_u64 ^ (s >> 3)) }; s }
      work.call # warm: its pages faulted in
      samples = (0...20).map { counters.measure { work.call } }
      counters.close
    end
    # the group is pinned: it counts the whole time, whatever else counts the process (below) - unless pinned events
    # before it leave it too few counters, the environment's matter, asked without the code under test
    pending!("a pinned group gets too few counters here: pinned events before it hold them") unless fits
    samples.all?(&.counted).should be_true
    exact = samples.map(&.exact_instructions)
    exact.uniq.size.should eq(1), "instructions - far transfers of the same work: #{exact.uniq}"
    exact.first.should be > 2_000_000
  end

  # A PMU has a few counters; every event open on the thread competes for them (an enclosing `perf stat`'s - its
  # default events alone are more than fit beside the group). A flexible group would be rotated with them, counting
  # part of the time: a scaled, partial count. The group is pinned: scheduled before every flexible event, it counts
  # the whole time - the same exact count every time.
  it "counts the whole time while other events want the counters: never multiplexed" do
    pending!("no perf_event here (perf_event_paranoid > 2)") unless CrymbleUI::Testing::PerfCounters.available?
    pending!("exactness verified on AMD only") unless CrymbleUI::Testing::PerfCounters.vendor == "AuthenticAMD"
    crowded = [] of CrymbleUI::Testing::PerfCounters::Sample
    fits = false
    CrymbleUI.on_gui_thread do
      fits = pinned_group_fits?
      work = -> { s = 0_u64; 2_000_000.times { |i| s = s &+ (i.to_u64 ^ (s >> 3)) }; s }
      work.call                              # warm: its pages faulted in
      with_competitors(16, pinned: false) do # more than any PMU has
        counters = CrymbleUI::Testing::PerfCounters.open
        crowded = (0...20).map { counters.measure { work.call } }
        counters.close
      end
    end
    pending!("a pinned group gets too few counters here: pinned events before it hold them") unless fits
    crowded.count(&.counted).should eq(20)
    exact = crowded.map(&.exact_instructions)
    exact.uniq.size.should eq(1), "instructions - far transfers of the same work beside them: #{exact.uniq}"
  end

  # ...and where pinned events before it (the CPU's, the thread's own) leave it too few counters it gets none: it says
  # it counted nothing, every hardware value -1 - never a partial count, never the last read's values
  it "says it counted nothing when pinned events before it leave it too few counters" do
    pending!("no perf_event here (perf_event_paranoid > 2)") unless CrymbleUI::Testing::PerfCounters.available?
    sample = nil
    CrymbleUI.on_gui_thread do
      with_competitors(16, pinned: true) do # more than any PMU has
        counters = CrymbleUI::Testing::PerfCounters.open
        sample = counters.measure { Array(Int64).new(1000, 0_i64) }
        counters.close
      end
    end
    got = sample.not_nil!
    got.counted.should be_false
    {got.instructions, got.cycles, got.far_transfers, got.exact_instructions}.should eq({-1, -1, -1, -1})
    got.gc_bytes.should eq(instance_sizeof(Array(Int64)) + 8000) # the GC bytes are the thread's own: counted still
  end
end
