require "../spec_helper"
require "../../src/widgets/text_input"

# THE KEY TWINS' ASYMMETRIES: Left and Right, Up and Down and the clipboard chords are one rule each, read in a
# direction, and what differs between the two directions is pinned here where no other spec pins it - the edge each
# arrow stops at, which mode declines which arrow, when the field's owner is asked (TextInput#on_key: before the
# field's own handling and its mode, for an arrow with any modifiers, for Tab and Shift+Tab only), and which of two
# clipboard chords one key combination is.

private alias Key = SF::Keyboard::Key

# The field's owner takes the keys `taker` answers true for; every key it is asked about is recorded with its shift
private def offer_keys(input : CrymbleUI::TextInput, asked : Array({Key, Bool}), &taker : Key, Bool -> Bool) : Nil
  input.on_key = ->(key : Key, shift : Bool) { asked << {key, shift}; taker.call(key, shift) }
end

# the events the field tells, in order
private def told(input : CrymbleUI::TextInput) : Array(CrymbleUI::TextInputEvent)
  events = [] of CrymbleUI::TextInputEvent
  input.on_event = ->(_v : String, e : CrymbleUI::TextInputEvent) { events << e; nil }
  events
end

describe "TextInput's arrows at the value's edges" do
  it "Left at the start keeps the caret there, with and without Shift (no selection grows)" do
    input = CrymbleUI::TextInput.new(value: "ab")
    input.on_key_down(Key::Home, false, false)
    input.on_key_down(Key::Left, false, false).should be_true
    input.cursor_pos.should eq 0
    input.on_key_down(Key::Left, false, true).should be_true
    input.cursor_pos.should eq 0
    input.selected_text.should eq ""
  end

  it "Right at the end keeps the caret there, with and without Shift (no selection grows)" do
    input = CrymbleUI::TextInput.new(value: "ab")
    input.on_key_down(Key::End, false, false)
    input.on_key_down(Key::Right, false, false).should be_true
    input.cursor_pos.should eq 2
    input.on_key_down(Key::Right, false, true).should be_true
    input.cursor_pos.should eq 2
    input.selected_text.should eq ""
  end
end

describe "TextInput's arrows in QuickEntry" do
  it "declines Shift+Up and Shift+Down (the grid's), as it declines Up and Down, and still tells each" do
    input = CrymbleUI::TextInput.new(value: "ab", mode: CrymbleUI::TextInputMode::QuickEntry)
    events = told(input)
    input.on_key_down(Key::Up, false, true).should be_false
    input.on_key_down(Key::Down, false, true).should be_false
    input.on_key_down(Key::Down, false, false).should be_false
    events.should eq [CrymbleUI::TextInputEvent::ArrowUp, CrymbleUI::TextInputEvent::ArrowDown, CrymbleUI::TextInputEvent::ArrowDown]
  end
end

describe "TextInput's owner keys (on_key)" do
  it "asks the owner for an arrow before the field's mode: a QuickEntry field's taken Left and Right are consumed" do
    input = CrymbleUI::TextInput.new(value: "ab", mode: CrymbleUI::TextInputMode::QuickEntry)
    asked = [] of {Key, Bool}
    offer_keys(input, asked) { |_key, _shift| true }
    input.on_key_down(Key::Left, false, false).should be_true
    input.on_key_down(Key::Right, false, false).should be_true
    asked.map(&.[0]).should eq [Key::Left, Key::Right]
  end

  it "tells no ArrowUp or ArrowDown for a vertical arrow the owner took, and moves no caret" do
    input = CrymbleUI::TextInput.new(value: "ab\ncd", multiline: true)
    events = told(input)
    asked = [] of {Key, Bool}
    offer_keys(input, asked) { |_key, _shift| true }
    input.on_key_down(Key::Up, false, false).should be_true
    input.on_key_down(Key::Down, false, false).should be_true
    events.should be_empty
    input.cursor_pos.should eq 5
  end

  it "goes on as without an owner for an arrow the owner declined" do
    input = CrymbleUI::TextInput.new(value: "ab\ncd", multiline: true)
    events = told(input)
    asked = [] of {Key, Bool}
    offer_keys(input, asked) { |_key, _shift| false }
    input.on_key_down(Key::Up, false, false).should be_true
    input.cursor_pos.should eq 2
    input.on_key_down(Key::Left, false, false).should be_true
    input.cursor_pos.should eq 1
    input.on_key_down(Key::Down, false, false).should be_true
    input.cursor_pos.should eq 4
    input.on_key_down(Key::Right, false, false).should be_true
    input.cursor_pos.should eq 5
    events.should eq [CrymbleUI::TextInputEvent::ArrowUp, CrymbleUI::TextInputEvent::ArrowDown]
    asked.map(&.[0]).should eq [Key::Up, Key::Left, Key::Down, Key::Right]
  end

  it "asks the owner for an arrow with any modifiers, and tells it Shift" do
    input = CrymbleUI::TextInput.new(value: "ab")
    asked = [] of {Key, Bool}
    offer_keys(input, asked) { |_key, _shift| true }
    input.on_key_down(Key::Left, false, true)
    input.on_key_down(Key::Right, true, false)
    input.on_key_down(Key::Up, true, true)
    input.on_key_down(Key::Down, false, false, alt: true)
    asked.should eq [{Key::Left, true}, {Key::Right, false}, {Key::Up, true}, {Key::Down, false}]
    input.cursor_pos.should eq 2 # nothing moved: the owner took every one
  end

  it "asks the owner for Tab and Shift+Tab only: a Tab chord with Ctrl or Alt is no Tab, declined unasked" do
    input = CrymbleUI::TextInput.new(value: "ab")
    asked = [] of {Key, Bool}
    offer_keys(input, asked) { |_key, _shift| true }
    input.on_key_down(Key::Tab, true, false).should be_false
    input.on_key_down(Key::Tab, true, true).should be_false
    input.on_key_down(Key::Tab, false, false, alt: true).should be_false
    asked.should be_empty
    input.on_key_down(Key::Tab, false, true).should be_true
    input.on_key_down(Key::Tab, false, false).should be_true
    asked.should eq [{Key::Tab, true}, {Key::Tab, false}]
  end

  it "declines a Tab its owner declined, and one with no owner" do
    input = CrymbleUI::TextInput.new(value: "ab")
    input.on_key_down(Key::Tab, false, false).should be_false
    asked = [] of {Key, Bool}
    offer_keys(input, asked) { |_key, _shift| false }
    input.on_key_down(Key::Tab, false, false).should be_false
    asked.size.should eq 1
  end
end

describe "TextInput's clipboard chords" do
  it "copies on Ctrl+Shift+Insert: Ctrl+Insert's chord wins over Shift+Insert's paste" do
    CrymbleUI::Widget.clipboard.text = "zz"
    input = CrymbleUI::TextInput.new(value: "abc")
    input.on_key_down(Key::A, true, false) # select all
    input.on_key_down(Key::Insert, true, true).should be_true
    CrymbleUI::Widget.clipboard.text.should eq "abc"
    input.value.should eq "abc"
  end
end
