require "../spec_helper"
require "../../src/testing/test_renderer"

# The placement channel's own-write rule covers a widget's own computation frame only: a maximize a press triggers,
# a child's layout writing its parent's placement field, are told like any other write

private def pr_settled(window : CrymbleUI::Window)
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = TestApp.new
  app.root_widget = window
  renderer.settle_rendering(app)
  {app, renderer}
end

private def pr_panel_app
  window = CrymbleUI::Window.new("pr", 800, 600)
  panel = CrymbleUI::WindowPanel.new("P", 50.0, 50.0, 300.0, 200.0, id: "panel")
  col = CrymbleUI::VStack.new
  col.add_child(CrymbleUI::Text.new("content"))
  panel.add_child(col)
  window.add_child(panel)
  app, renderer = pr_settled(window)
  {app, renderer, panel}
end

describe "a double-click on a panel's title bar" do
  it "lays the panel's content out at the maximized size" do
    app, renderer, panel = pr_panel_app
    at = CrymbleUI::Vec2.new(panel.x + 40.0, panel.y + panel.title_bar_height / 2.0)
    app.handle_mouse_down(at); app.handle_mouse_up(at); renderer.settle_rendering(app)
    app.handle_mouse_down(at); app.handle_mouse_up(at); renderer.settle_rendering(app)
    panel.maximized.should be_true
    content = panel.@content
    content.bounds.width.should eq(panel.width - 2 * CrymbleUI::WindowPanel::CONTENT_PADDING) # its padding either side
    panel.@chrome.bounds.width.should eq(panel.width)
  end
end


# A parent placing its child by `shift`; the child, laid out, writes the parent's shift (not its own layout's write)
private class PrPlacer < CrymbleUI::Widget
  reactive_property shift : Float64 = 0.0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(200.0, 40.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    s = shift
    @children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(@bounds.size), position + CrymbleUI::Vec2.new(s, 0.0)) }
  end
end

private class PrWriter < CrymbleUI::Widget
  property target : PrPlacer? = nil
  property armed = false

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(20.0, 10.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    if armed && (t = target)
      @armed = false
      t.shift = 30.0
    end
  end
end

describe "a child's layout writing what its parent's perform_layout read" do
  it "places the child by the written value once settled" do
    window = CrymbleUI::Window.new("pr", 800, 600)
    placer = PrPlacer.new
    writer = PrWriter.new
    writer.target = placer
    placer.add_child(writer)
    window.add_child(placer)
    app, renderer = pr_settled(window)
    x0 = writer.bounds.x
    writer.armed = true
    writer.mark_needs_layout
    renderer.settle_rendering(app)
    writer.bounds.x.should eq(placer.bounds.x + 30.0)
  end
end

