require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# INPUT FOLLOWS PAINT (RENDERING_LAWS). A point belongs to a widget iff it lies in the widget's half-open rect
# [left, right) x [top, bottom): an empty rect holds no point, and an edge two siblings share belongs to exactly one,
# the right/lower one, whose pixels start there. The panel's resize handle is the 8 columns (rows) inside each edge.

# A fixed-size widget, so every edge is on a whole pixel
private class IfpCell < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(50.0, 30.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(50.0, 30.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(90, 90, 200, 255))] of CrymbleUI::DrawPrimitive
  end
end

private def ifp_app(root : CrymbleUI::Widget) : {TestApp, CrymbleUI::Testing::TestRenderer}
  app = TestApp.new
  app.root_widget = root
  renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
  renderer.settle_rendering(app)
  {app, renderer}
end

describe "input follows paint" do
  it "never lands on a hidden tab page, not even at the widget's exact origin" do
    hidden_clicks = 0
    tabs = CrymbleUI::Tabs.new(id: "tabs")
    tabs.add_tab("Shown", CrymbleUI::Button.new("shown", id: "shown") { })
    tabs.add_tab("Hidden", CrymbleUI::Button.new("hidden", id: "hidden") { hidden_clicks += 1 })
    window = CrymbleUI::Window.new("Tabs", 600, 400)
    window.add_child(CrymbleUI::VStack.new(padding: 20.0).tap(&.add_child(tabs)))
    app, renderer = ifp_app(window)
    origin = tabs.absolute_bounds.position
    app.find("hidden").not_nil!.absolute_bounds.size.empty_extent?.should be_true # instrument: the page is hidden
    click_at(app, origin)
    renderer.settle_rendering(app)
    hidden_clicks.should eq 0
    app.widget_at(origin).try(&.id).should_not eq "hidden"
  end

  it "splits an edge two siblings share: each column, and each row, belongs to one of them" do
    left = IfpCell.new(id: "left")
    right = IfpCell.new(id: "right")
    upper = IfpCell.new(id: "upper")
    lower = IfpCell.new(id: "lower")
    window = CrymbleUI::Window.new("Edges", 600, 400)
    column = CrymbleUI::VStack.new(spacing: 0.0)
    column.add_child(CrymbleUI::HStack.new(spacing: 0.0).tap { |r| r.add_child(left); r.add_child(right) })
    column.add_child(upper)
    column.add_child(lower)
    window.add_child(column)
    app, _ = ifp_app(window)
    edge = right.absolute_bounds.x
    (left.absolute_bounds.right).should eq edge # instrument: they share the edge, on a whole pixel
    y = left.absolute_bounds.y + 10.0
    app.widget_at(CrymbleUI::Vec2.new(edge, y)).try(&.id).should eq "right"
    app.widget_at(CrymbleUI::Vec2.new(edge - 1.0, y)).try(&.id).should eq "left"
    shared = lower.absolute_bounds.y
    upper.absolute_bounds.bottom.should eq shared # instrument
    x = upper.absolute_bounds.x + 10.0
    app.widget_at(CrymbleUI::Vec2.new(x, shared)).try(&.id).should eq "lower"
    app.widget_at(CrymbleUI::Vec2.new(x, shared - 1.0)).try(&.id).should eq "upper"
  end

  it "resizes a panel from the 8 columns (rows) inside each edge, on every side, and not from beside it" do
    # A press at `at`, dragged by `by`: what of the panel's size changed
    resized = ->(at : CrymbleUI::Vec2, by : CrymbleUI::Vec2) do
      window = CrymbleUI::Window.new("Resize", 600, 400)
      panel = CrymbleUI::WindowPanel.new("P", 100.0, 100.0, 300.0, 200.0, id: "panel")
      window.add_child(panel)
      app, renderer = ifp_app(window)
      w, h = panel.width, panel.height
      renderer.mouse_down(at.x, at.y)
      renderer.mouse_move(at.x + by.x, at.y + by.y)
      renderer.mouse_up(at.x + by.x, at.y + by.y)
      {panel.width != w, panel.height != h}
    end
    v = ->(x : Float64, y : Float64) { CrymbleUI::Vec2.new(x, y) }
    outward = v.call(30.0, 0.0)
    down = v.call(0.0, 30.0)
    # left: columns 100 .. 107
    resized.call(v.call(107.0, 200.0), v.call(-30.0, 0.0))[0].should be_true
    resized.call(v.call(108.0, 200.0), v.call(-30.0, 0.0))[0].should be_false
    # right: columns 392 .. 399 (the panel paints 100 .. 399)
    resized.call(v.call(392.0, 200.0), outward)[0].should be_true
    resized.call(v.call(391.0, 200.0), outward)[0].should be_false
    resized.call(v.call(400.0, 200.0), outward)[0].should be_false
    # top: rows 100 .. 107 (a press below them, on the title bar, drags instead)
    resized.call(v.call(250.0, 107.0), v.call(0.0, -30.0))[1].should be_true
    resized.call(v.call(250.0, 108.0), v.call(0.0, -30.0))[1].should be_false
    # bottom: rows 292 .. 299
    resized.call(v.call(250.0, 292.0), down)[1].should be_true
    resized.call(v.call(250.0, 291.0), down)[1].should be_false
    resized.call(v.call(250.0, 300.0), down)[1].should be_false
    # the bottom-right corner pixel resizes both ways
    resized.call(v.call(399.0, 299.0), v.call(30.0, 30.0)).should eq({true, true})
  end
end
