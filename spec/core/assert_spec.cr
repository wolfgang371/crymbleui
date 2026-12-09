require "spec"
require "../../src/core/assert"

private def narrowed_size(value : String | Int32) : Int32
  assert(value.is_a?(String))
  value.size # compiles only while the assert narrows `value` to String
end

describe "assert" do
  it "raises an InvariantViolation naming the call site, its message appended" do
    line = __LINE__ + 1
    error = expect_raises(CrymbleUI::InvariantViolation) { assert(1 > 2, "the reason") }
    error.message.should eq "INVARIANT VIOLATION @#{__FILE__}:#{line}: the reason"
  end

  it "raises an InvariantViolation naming the call site without a message" do
    line = __LINE__ + 1
    error = expect_raises(CrymbleUI::InvariantViolation) { assert(1 > 2) }
    error.message.should eq "INVARIANT VIOLATION @#{__FILE__}:#{line}"
  end

  it "raises for a literal false (no runtime condition)" do
    expect_raises(CrymbleUI::InvariantViolation) { assert(false) }
  end

  it "passes a holding invariant and narrows its type" do
    narrowed_size("four").should eq 4
    expect_raises(CrymbleUI::InvariantViolation) { narrowed_size(4) }
  end
end
