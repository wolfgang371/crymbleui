require "../spec_helper"
require "../../src/testing/driver"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"

# A closed MultiComboBox with several items selected shows "N of M (name, name, …)", the name list trimmed with an
# ellipsis to the box's width. Brackets that would hold only an ellipsis are not shown: where not even one character
# of the list fits beside its ellipsis, the box shows "N of M"; where one does, the brackets show it. The widths are measured with the widget's own font.

class SummaryFitApp < CrymbleUI::App
  property box_width = 200.0

  def build : CrymbleUI::Widget
    window("Summary", 400, 100) do
      combo_box(items: ["Apple", "Banana", "Cherry"], selected: Set{0, 1}, width: @box_width, id: "mc") { |_s| }
    end
  end
end

private SF_BASE = "2 of 3"
private SF_LIST = "Apple, Banana"

private def sf_font : Float64
  CrymbleUI::FontSizing.calculate_size(CrymbleUI::MultiComboBox::FONT_SCALE)
end

private def sf_width(text : String) : Float64
  CrymbleUI::Widget.measure_text(text, sf_font).width
end

# The box width at which the room for the name list (inside the brackets) is exactly 0
private def sf_no_room_width : Float64
  CrymbleUI::MultiComboBox::PADDING * 2 + sf_width("»") + sf_width("#{SF_BASE} ()")
end

# The text the box shows at `width`, and the width its text box gives the summary (its "»" measured off)
private def sf_shown(width : Float64) : {String, Float64}
  app = SummaryFitApp.new
  app.box_width = width
  ui = CrymbleUI::Testing::Driver.new(app, 400, 100)
  ui.settle
  box = ui.find("mc")
  box.bounds.width.should eq(width) # instrument: the box has the width asked for
  {ui.text("mc"), box.bounds.width - CrymbleUI::MultiComboBox::PADDING * 2 - sf_width("»")}
end

describe "a closed MultiComboBox's summary of several items" do
  it "shows the whole name list where it fits" do
    shown, _ = sf_shown((sf_no_room_width + sf_width(SF_LIST)).ceil)
    shown.should eq("#{SF_BASE} (#{SF_LIST})")
  end

  it "trims the name list with an ellipsis where part of a name fits" do
    sf_width("Apple…").should be < sf_width("Apple,…") - 1.0 # instrument: the comma is wider than the rounding
    shown, _ = sf_shown((sf_no_room_width + sf_width("Apple…")).ceil)
    shown.should eq("#{SF_BASE} (Apple…)")
  end

  it "shows the brackets where exactly one character of the list fits beside the ellipsis" do
    width = (sf_no_room_width + sf_width("A…")).ceil
    (width - sf_no_room_width).should be < sf_width("Ap…") # instrument: room for one character, not for two
    shown, _ = sf_shown(width)
    shown.should eq("#{SF_BASE} (A…)")
  end

  it "shows no brackets where the room is positive but not one character fits beside the ellipsis" do
    width = sf_no_room_width.floor + 1.0
    (width - sf_no_room_width).should be > 0.0            # instrument: there is room
    (width - sf_no_room_width).should be < sf_width("A…") # instrument: but not for a character and its ellipsis
    shown, _ = sf_shown(width)
    shown.should eq(SF_BASE)
  end

  it "shows no brackets where there is no room for the name list" do
    shown, _ = sf_shown(sf_no_room_width.floor)
    shown.should eq(SF_BASE)
  end

  it "never shows a bare ellipsis in brackets, nor more than its text width, from no room to the whole list" do
    from = sf_no_room_width.floor.to_i
    to = (sf_no_room_width + sf_width(SF_LIST)).ceil.to_i
    (to - from).should be > 10 # instrument: the sweep covers the trimmed widths
    seen = Set(String).new
    (from..to).each do |w|
      shown, room = sf_shown(w.to_f)
      seen << shown
      shown.should_not eq("#{SF_BASE} (…)")
      sf_width(shown).should be <= room
    end
    seen.should contain(SF_BASE)                   # instrument: the sweep starts without the list
    seen.should contain("#{SF_BASE} (#{SF_LIST})") # instrument: and ends with it whole
    seen.should contain("#{SF_BASE} (A…)")         # and passes the list cut to one character
  end
end
