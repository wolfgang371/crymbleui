require "../spec_helper"
require "../../src/widgets/scroll_view"
require "../../src/widgets/combo_box_popup"
require "../../src/widgets/highlight_widget"
require "../../src/widgets/window"
require "../../src/widgets/virtual_matrix"
require "../support/matrix_damage_support"

# A write to a field a size query reads changes the answer. In a laid-out tree the column above the widget holds
# the widget's answer; the next layout of the column (whatever caused it) asks again and must get the answer from
# the new value, never the one held from before the write (the held answer is stamped with the widget's layout
# revision, which a reactive read moves - a plain field's write moves nothing). One field each.

private def mr_column(n : Int32, width : Float64 = 80.0, height : Float64 = 20.0) : CrymbleUI::VStack
  column = CrymbleUI::VStack.new(spacing: 0.0)
  n.times { column.add_child(TestWidget.new(measured_size: CrymbleUI::Size.new(width, height))) }
  column
end

private def mr_tight : CrymbleUI::BoxConstraints
  CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
end

# A window { column { `widget` } } laid out, whose layout after the write - with the column re-laid out for another
# reason - gives `widget` its bounds: {before, after}
private def mr_sizes(widget : CrymbleUI::Widget, & : ->) : {CrymbleUI::Size, CrymbleUI::Size}
  win = CrymbleUI::Window.new("mr", 800, 600)
  column = CrymbleUI::VStack.new(spacing: 0.0)
  column.add_child(widget)
  win.add_child(column)
  win.layout(mr_tight, CrymbleUI::Vec2.zero)
  before = widget.bounds.size
  yield
  column.mark_needs_layout # another cause re-lays out the column: it asks the widget again
  win.layout(mr_tight, CrymbleUI::Vec2.zero)
  {before, widget.bounds.size}
end

# A window { panel { `content` } } laid out; after the write - with the panel re-laid out for another reason - its
# {width, height} before and after (a panel grows to its content's floor)
private def mr_panel(content : CrymbleUI::Widget, width : Float64, height : Float64, & : ->) : {CrymbleUI::Size, CrymbleUI::Size}
  win = CrymbleUI::Window.new("mr", 800, 600)
  panel = CrymbleUI::WindowPanel.new("p", x: 0.0, y: 0.0, width: width, height: height)
  panel.add_child(content)
  win.add_child(panel)
  win.layout(mr_tight, CrymbleUI::Vec2.zero)
  before = panel.bounds.size
  yield
  panel.mark_needs_layout
  win.layout(mr_tight, CrymbleUI::Vec2.zero)
  {before, panel.bounds.size}
end

private def mr_scroll(n : Int32, sv : CrymbleUI::ScrollView) : CrymbleUI::ScrollView
  sv.add_child(mr_column(n))
  sv
end

describe "a field a size query reads" do
  it "ScrollView#max_height" do
    sv = mr_scroll(10, CrymbleUI::ScrollView.new(max_height: 300.0))
    before, after = mr_sizes(sv) { sv.max_height = 60.0 }
    before.height.should eq 200.0 # instrument: sized to its content under the cap
    after.height.should eq 60.0
  end

  it "ScrollView#max_width" do
    sv = mr_scroll(1, CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Horizontal, max_width: 300.0))
    before, after = mr_sizes(sv) { sv.max_width = 40.0 }
    before.width.should_not eq 40.0 # instrument
    after.width.should eq 40.0
  end

  it "ScrollView#direction" do
    sv = mr_scroll(10, CrymbleUI::ScrollView.new(max_height: 60.0))
    before, after = mr_sizes(sv) { sv.direction = CrymbleUI::ScrollDirection::Horizontal }
    before.height.should eq 60.0    # instrument: a vertical one sizes to its cap
    after.height.should_not eq 60.0 # a horizontal one does not cap its height
  end

  it "ScrollView#keep_content_width (its min_intrinsic_width)" do
    sv = CrymbleUI::ScrollView.new
    sv.add_child(mr_column(1, width: 300.0))
    before, after = mr_panel(sv, 20.0, 100.0) { sv.keep_content_width = true }
    after.width.should be > before.width # the content's floor widens the panel now
  end

  it "ComboBoxPopup#explicit_width" do
    popup = CrymbleUI::ComboBoxPopup.new(items: ["Apple", "Banana"], selected_index: 0, max_height: 200.0)
    before, after = mr_sizes(popup) { popup.explicit_width = 333.0 }
    before.width.should_not eq 333.0 # instrument
    after.width.should eq 333.0
  end

  it "HighlightWidget#update" do
    hw = CrymbleUI::HighlightWidget.new(10.0, 10.0, CrymbleUI::Color.new(0, 0, 0))
    before, after = mr_sizes(hw) { hw.update(30.0, 40.0, CrymbleUI::Color.new(0, 0, 0)) }
    before.height.should eq 10.0 # instrument
    after.height.should eq 40.0
  end

  it "Window#width (its measure on an unbounded axis)" do
    win = CrymbleUI::Window.new("w", 400, 300) # a root: laid out by itself, unbounded
    win.layout(CrymbleUI::BoxConstraints.new, CrymbleUI::Vec2.zero)
    win.bounds.size.should eq CrymbleUI::Size.new(400.0, 300.0) # instrument
    win.width = 500
    win.layout(CrymbleUI::BoxConstraints.new, CrymbleUI::Vec2.zero)
    win.bounds.width.should eq 500.0
  end

  it "VirtualMatrix's row count (the fill path's min_intrinsic_height)" do
    adapter = Vmd::Adapter.new(0, 3)
    vm = CrymbleUI::VirtualMatrix.new(adapter)
    content = mr_column(1, height: 200.0) # a floor above the panel's minimum
    content.add_child(vm)
    before, after = mr_panel(content, 300.0, 20.0) do
      adapter.rows = 5
      adapter.invalidate_all!
      vm.pre_render_flush
    end
    after.height.should be > before.height # a first row's floor grows the panel
  end
end
