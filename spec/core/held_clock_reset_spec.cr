require "../spec_helper"

# Every example starts on the spec clock: held at the one instant CrymbleUI::Clock::SPEC_EPOCH, whatever the
# example before it did to the clock (CrymbleUI::Clock itself, in every spec build: no hook, no require order). The
# two examples below must stay in this ONE file, in this order, and never run with --order random: the second reads
# what the first left behind.
# Read while the file loads, outside every example: the clock is held there too, at the epoch
private HCR_AT_LOAD = CrymbleUI::Clock.now

describe "the library's clock after an example that moved it" do
  it "is held outside the examples too: a file's load reads the epoch" do
    HCR_AT_LOAD.should eq(CrymbleUI::Clock::SPEC_EPOCH)
  end

  it "may be moved by an example" do
    CrymbleUI::Clock.now.should eq(CrymbleUI::Clock::SPEC_EPOCH) # instrument: the example starts at the epoch
    CrymbleUI::Clock.advance(10.seconds)
    CrymbleUI::Clock.now.should eq(CrymbleUI::Clock::SPEC_EPOCH + 10.seconds)
  end

  it "starts the next example at the epoch again, held" do
    CrymbleUI::Clock.now.should eq(CrymbleUI::Clock::SPEC_EPOCH)
  end
end
