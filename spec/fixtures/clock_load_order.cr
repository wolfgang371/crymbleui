# A spec program that reads the library clock before its spec_helper (and Spec) loads: spec/core/clock_load_order_spec.cr
# runs it. Its verdict: that read is the spec clock's epoch, as every read in a spec build is until a spec advances it.
require "../../src/core/clock"

at_load = CrymbleUI::Clock.now # before the spec runner and every spec hook loads

require "../spec_helper"

describe "a clock read before the spec_helper loads" do
  it "is held at the spec epoch" do
    at_load.should eq(CrymbleUI::Clock::SPEC_EPOCH)
    CrymbleUI::Clock.now.should eq(at_load)
  end
end
