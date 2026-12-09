require "../spec_helper"
require "../../src/testing/perf_counters"

# Leaving a DSL container allocates nothing: the builder pops its container stack back to the depth on entry one
# element at a time, where `Array#pop(n)` would return the popped ones in a new array per container built. The
# bytes are this thread's own (PerfCounters' gc_bytes): deterministic, no wall clock.

# A widget that builds `count` empty containers with the DSL, or the same widgets made and added by hand
private class ContainerLeaveHost < CrymbleUI::VStack
  def build_with_dsl(count : Int32) : Nil
    count.times { vstack { } }
  end

  def build_by_hand(count : Int32) : Nil
    count.times { add_child(CrymbleUI::VStack.new) }
  end
end

describe "leaving a DSL container" do
  it "allocates nothing: the DSL's bytes per container are the bytes of making and adding the stack by hand" do
    dsl = [] of Int64
    hand = [] of Int64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      ContainerLeaveHost.new.build_with_dsl(4) # the first build makes the container stack: not what is measured
      [20, 220].each do |count|
        host = ContainerLeaveHost.new
        dsl << counters.measure { host.build_with_dsl(count) }.gc_bytes
        host = ContainerLeaveHost.new
        hand << counters.measure { host.build_by_hand(count) }.gc_bytes
      end
      counters.close
    end
    # 200 more containers: the DSL costs what the hand-built stacks cost, byte for byte
    (dsl[1] - dsl[0]).should eq(hand[1] - hand[0]), "DSL #{dsl}, by hand #{hand}"
  end
end
