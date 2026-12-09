require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"

# A MultiComboBox's list opens with its highlight on the LOWEST selected row (decision 7.4: as a ComboBox's opens on
# its selection), whatever order the selection was made in - and a relist puts it there again.

class HighlightStartApp < CrymbleUI::App
  property items = ["Apple", "Banana", "Cherry", "Date", "Elderberry"]

  def build : CrymbleUI::Widget
    window("Start", 400, 300) do
      combo_box(items: @items, selected: Set{3, 1}, width: 200.0, id: "mc") { |_s| }
    end
  end
end

private def hs_list(app) : CrymbleUI::ComboBoxPopup
  app.find("mc").not_nil!.as(CrymbleUI::MultiComboBox).current_popup.not_nil!
end

private def hs_open : {HighlightStartApp, CrymbleUI::Testing::TestRenderer}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = HighlightStartApp.new
  app.build_tree
  renderer.settle_rendering(app)
  b = app.find("mc").not_nil!.absolute_bounds
  at = CrymbleUI::Vec2.new(b.x + 20.0, b.y + b.height / 2.0)
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
  renderer.render_frame(app)
  {app, renderer}
end

describe "a MultiComboBox's highlight" do
  it "starts on the lowest selected row" do
    app, renderer = hs_open
    list = hs_list(app)
    list.highlighted_index.should eq(1)
    list.item_widgets[1].highlighted?.should be_true
    list.item_widgets[3].highlighted?.should be_false
  end

  it "goes back to the lowest selected row on a relist" do
    app, renderer = hs_open
    app.items = app.items + ["Fig"]
    app.rebuild
    renderer.render_frame(app)
    list = hs_list(app)
    list.item_widgets.size.should eq(6) # instrument: the list shows the new items
    list.highlighted_index.should eq(1)
  end
end

# A checkable row's natural width counts its check gutter, so the list opened from a narrow box is wide enough to
# show the longest label whole (decision 7.4: a plain bug fix - the label was cut by exactly the gutter)
class LongRowApp < CrymbleUI::App
  LONG = "A rather long label for a narrow box"

  def build : CrymbleUI::Widget
    window("LongRow", 600, 300) do
      combo_box(items: ["Short", LONG], selected: Set{0}, width: 100.0, id: "mc") { |_s| }
    end
  end
end

describe "a checkable row" do
  it "is laid out wide enough for its gutter and its whole label" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    app = LongRowApp.new
    app.build_tree
    renderer.settle_rendering(app)
    b = app.find("mc").not_nil!.absolute_bounds
    at = CrymbleUI::Vec2.new(b.x + 20.0, b.y + b.height / 2.0)
    app.handle_mouse_down(at)
    app.handle_mouse_up(at)
    renderer.render_frame(app)
    row = hs_list(app).item_widgets[1]
    row.label_text.should eq(LongRowApp::LONG) # instrument
    label = CrymbleUI::Widget.measure_text(LongRowApp::LONG, row.font_size).width
    # on the layout grid, both sides (RENDERING_LAWS "The layout grid", R1)
    CrymbleUI::Layout.on_grid(row.bounds.width).should be >= CrymbleUI::Layout.on_grid(label + CrymbleUI::ComboBoxItem::GUTTER_WIDTH + CrymbleUI::ComboBoxItem::PADDING * 2)
    marker = row.background_color.contrasting_neutral(CrymbleUI::PrimitiveBuilder::CLIPPED_MARKER_MIN_RATIO)
    row.to_primitives(row.bounds).count { |p| p.is_a?(CrymbleUI::FillRect) && p.color == marker }.should eq(0)
  end
end
