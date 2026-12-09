require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/testing/gui_test_helpers"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"
require "../../src/layout/vstack"

# THE CLOSED MULTICOMBOBOX IS A COMBOBOX'S CLOSED BOX (decision 7.4): it fills a tight cell, clips its text to its
# text box and marks where it is cut, centres a value of several lines as a block, takes a background override and
# answers its content width.

private CL_LONG = "x" * 60

class CollapsedMultiApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Collapsed", 120, 100) do
      vstack(padding: 0.0, spacing: 0.0) do
        combo_box(items: ["Apple", "Banana"], selected: Set{0}, id: "mc", summary: ->(_s : Set(Int32)) { CL_LONG })
      end
    end
  end
end

private def cl_drawn(prims) : CrymbleUI::DrawText
  prims.compact_map(&.as?(CrymbleUI::DrawText)).first
end

describe "a closed MultiComboBox" do
  it "fills a tight cell" do
    mc = CrymbleUI::MultiComboBox.new(["Apple"], Set{0})
    mc.measure(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(150.0, 90.0))).should eq(CrymbleUI::Size.new(150.0, 90.0))
  end

  it "inks no glyph past its text box and marks the cut" do
    renderer = CrymbleUI::Testing::TestRenderer.new(120, 100)
    app = CollapsedMultiApp.new
    app.build_tree
    renderer.settle_rendering(app)
    mc = app.find("mc").not_nil!.as(CrymbleUI::MultiComboBox)
    b = mc.absolute_bounds
    right_edge = (b.width - CrymbleUI::MultiComboBox::PADDING).to_i
    shown = shown_pixels(mc)
    shown.size.should eq(b.height.to_i) # instrument: the whole span, so index = local
    text = CrymbleUI::Theme.current.combo_text
    inked = (0...b.width.to_i).select { |x| shown.any? { |row| row[x]? == text } }
    inked.should_not be_empty # instrument: it draws its text in that colour
    inked.select { |x| x >= right_edge }.should be_empty
    marker = CrymbleUI::Theme.current.combo_background.contrasting_neutral(CrymbleUI::PrimitiveBuilder::CLIPPED_MARKER_MIN_RATIO)
    mc.to_primitives(mc.bounds).count { |p| p.is_a?(CrymbleUI::FillRect) && p.color == marker }.should be > 0
  end

  it "centres a value of several lines as a block, where a ComboBox does" do
    value = "Line one\nLine two"
    bounds = CrymbleUI::Rect.new(0.0, 0.0, 200.0, 90.0)
    mine = cl_drawn(CrymbleUI::MultiComboBox.new([value], Set{0}).to_primitives(bounds))
    theirs = cl_drawn(CrymbleUI::ComboBox.new(items: [value]).to_primitives(bounds))
    mine.text.should eq(theirs.text) # instrument: the same string
    mine.position.should eq(theirs.position)
  end

  it "takes a background override and answers its content width and its shown value" do
    mc = CrymbleUI::MultiComboBox.new(["Apple"], Set{0})
    mc.responds_to?(:background_color=).should be_true
    mc.responds_to?(:content_width).should be_true
    mc.responds_to?(:shown_value).should be_true
    CrymbleUI::ComboBox.new(items: ["Apple"]).responds_to?(:shown_value).should be_true
  end
end

describe "a closed MultiComboBox's background and content width" do
  it "paints its background override, else the theme's" do
    tint = CrymbleUI::Color.new(200, 230, 200, 255)
    bounds = CrymbleUI::Rect.new(0.0, 0.0, 150.0, 24.0)
    mc = CrymbleUI::MultiComboBox.new(["Apple"], Set{0}, background_color: tint)
    mc.to_primitives(bounds).compact_map(&.as?(CrymbleUI::FillRect)).first.color.should eq(tint)
    mc.background_color = nil
    mc.to_primitives(bounds).compact_map(&.as?(CrymbleUI::FillRect)).first.color.should eq(CrymbleUI::Theme.current.combo_background)
  end

  it "answers the width of its summary without the name list, and the chrome" do
    items = ["Apple", "Banana", "Cherry", "Date", "Elderberry"]
    font = CrymbleUI::FontSizing.calculate_size(CrymbleUI::MultiComboBox::FONT_SCALE)
    chrome = (CrymbleUI::MultiComboBox::PADDING + CrymbleUI::MultiComboBox::BORDER_WIDTH) * 2
    {Set{0, 2, 4} => "»3 of 5", Set{1} => "»Banana", Set(Int32).new => "»(none)"}.each do |selection, drawn|
      CrymbleUI::MultiComboBox.new(items, selection).content_width.should eq(CrymbleUI::Widget.measure_text(drawn, font).width + chrome)
    end
  end
end
