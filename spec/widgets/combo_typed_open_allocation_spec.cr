require "../spec_helper"
require "../../src/testing/perf_counters"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"

# A TYPED OPEN WIRES ITS LIST FOR NO MORE BYTES THAN A CLICKED ONE: the arrows a typed open adds (handed back in a
# grid) read the open list when they fire, so they capture only the box and share the one closure context the other
# handlers of `wire_popup` share - none of their own. The bytes are this thread's own (PerfCounters' gc_bytes):
# deterministic, no wall clock. Measured: `wire_popup` on lists made beforehand, N and N + K of each kind; the bytes
# per wire of a typed list equal the bytes per wire of a clicked one, byte for byte.

class CrymbleUI::ComboBox
  def probe_wire(popup : CrymbleUI::ComboBoxPopup) : Nil
    wire_popup(popup)
  end
end

class CrymbleUI::MultiComboBox
  def probe_wire(popup : CrymbleUI::ComboBoxPopup) : Nil
    wire_popup(popup)
  end
end

private TYPED_OPEN_ITEMS = ["Apple", "Banana", "Blueberry"]

private def make_lists(count : Int32, typed : Bool) : Array(CrymbleUI::ComboBoxPopup)
  Array(CrymbleUI::ComboBoxPopup).new(count) do
    CrymbleUI::ComboBoxPopup.new(items: TYPED_OPEN_ITEMS, selected_index: 0, max_height: 200.0).tap(&.type_to_filter = typed)
  end
end

# the bytes `wire` takes to wire each of `lists` (made beforehand, so only the wiring is counted)
private def wire_bytes(counters, lists : Array(CrymbleUI::ComboBoxPopup), &wire : CrymbleUI::ComboBoxPopup ->) : Int64
  counters.measure { lists.each { |list| wire.call(list) } }.gc_bytes
end

# bytes per wire, from the difference of a long run and a short one (what the first wire makes once drops out)
private def per_wire(counters, typed : Bool, &wire : CrymbleUI::ComboBoxPopup ->) : Float64
  short_run = make_lists(20, typed)
  long_run = make_lists(220, typed)
  wire.call(make_lists(1, typed).first) # warm-up
  short = wire_bytes(counters, short_run, &wire)
  long = wire_bytes(counters, long_run, &wire)
  (long - short) / 200.0
end

describe "wiring a typed open's list" do
  it "costs a ComboBox no more bytes than a clicked open's" do
    typed = clicked = 0.0
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      box = CrymbleUI::ComboBox.new(items: TYPED_OPEN_ITEMS) { |_i, _v| }
      clicked = per_wire(counters, false) { |list| box.probe_wire(list) }
      typed = per_wire(counters, true) { |list| box.probe_wire(list) }
      counters.close
    end
    clicked.should be > 0.0 # the wiring is measured at all
    typed.should eq(clicked), "typed #{typed} B per wire, clicked #{clicked} B"
  end

  it "costs a MultiComboBox no more bytes than a clicked open's" do
    typed = clicked = 0.0
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      box = CrymbleUI::MultiComboBox.new(items: TYPED_OPEN_ITEMS, selected: Set(Int32).new) { |_s| }
      clicked = per_wire(counters, false) { |list| box.probe_wire(list) }
      typed = per_wire(counters, true) { |list| box.probe_wire(list) }
      counters.close
    end
    clicked.should be > 0.0
    typed.should eq(clicked), "typed #{typed} B per wire, clicked #{clicked} B"
  end
end
