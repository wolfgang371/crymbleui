require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# WHAT A PANEL'S DAMAGE REPAINT AND ITS CHILD CLIP MUST KEEP (guards around the change, green before it unless
# stated): a widget that leaves takes its pixels with it, a container that only draws a foreground is repainted
# where it moves, a clipped text field keeps its caret in sight, and the menu bar keeps its look and its place.

private class PgCard < CrymbleUI::VStack
  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(240, 200, 60, 255))] of CrymbleUI::DrawPrimitive
  end
end

# Draws only a foreground: a frame over its children (its left edge is sampled: the headless backend strokes 1 px)
private class PgFramed < CrymbleUI::DecoratedContainer
  FRAME = CrymbleUI::Color.new(30, 30, 200, 255)

  def draw_foreground(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::DrawRect.new(bounds, FRAME, 3.0)] of CrymbleUI::DrawPrimitive
  end
end

private class PgApp < CrymbleUI::App
  property cards = 4
  property pushed = 0 # rows put before the framed container, to move it
  property framed = true

  def build : CrymbleUI::Widget
    window("Guards", 600, 500) do
      window_panel("P", 10.0, 10.0, 500.0, 450.0, id: "panel") do
        vstack(spacing: 2.0) do
          cards.times { |i| widget(PgCard.new(padding: 4.0, id: "card#{i}").tap(&.add_child(CrymbleUI::Text.new("card #{i}")))) }
          pushed.times { |i| text("pushed #{i}") }
          widget(PgFramed.new(id: "framed").tap(&.add_child(CrymbleUI::Text.new("framed")))) if framed
        end
      end
    end
  end
end

private def pg_pixel(app, x : Float64, y : Float64) : CrymbleUI::Color?
  layer = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
  backend = layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
  backend.get_pixel((x - layer.content_rect.x).to_i, (y - layer.content_rect.y).to_i)
end

private def pg_app : {PgApp, CrymbleUI::Testing::TestRenderer}
  app = PgApp.new
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(600, 500)
  renderer.settle_rendering(app)
  {app, renderer}
end

# A fixed 100-wide box laying its one child out at 300: the child overflows it
private class PgBox < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 30.0)
  end

  def perform_min_intrinsic_width(height : Float64? = nil) : Float64
    100.0
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(100.0, 30.0))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(300.0, 30.0)), CrymbleUI::Vec2.zero) }
  end
end

# A box of a settable width laying its one child out at a fixed 300: what of the child shows follows the box
private class PgResizableBox < CrymbleUI::Widget
  property w = 100.0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(w, 30.0)
  end

  def perform_min_intrinsic_width(height : Float64? = nil) : Float64
    w
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(w, 30.0))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(300.0, 30.0)), CrymbleUI::Vec2.zero) }
  end
end

private class PgBar < CrymbleUI::Widget
  RED = CrymbleUI::Color.new(220, 30, 30, 255)

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 30.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(300.0, 30.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), RED)] of CrymbleUI::DrawPrimitive
  end
end

describe "a panel's damage repaint keeps" do
  # The code-gate review's case: the box paints nothing and so has no entry of its own; its unchanged child is what
  # it cuts. Under -Dcache_validation the panel's layer is validated each pass as well.
  it "a child cut where its shrinking parent now ends, and shown again where it grows back" do
    box = PgResizableBox.new.tap(&.add_child(PgBar.new))
    window = CrymbleUI::Window.new("Shrink", 600, 300)
    panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 500.0, 250.0, id: "panel")
    panel.add_child(CrymbleUI::VStack.new.tap(&.add_child(box)))
    window.add_child(panel)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    renderer.settle_rendering(app)
    b = box.absolute_bounds
    pg_pixel(app, b.x + 75.0, b.y + 15.0).should eq PgBar::RED # instrument: the child shows inside the box
    box.w = 50.0
    box.mark_needs_layout
    renderer.settle_rendering(app)
    pg_pixel(app, b.x + 75.0, b.y + 15.0).should_not eq PgBar::RED
    box.w = 100.0
    box.mark_needs_layout
    renderer.settle_rendering(app)
    pg_pixel(app, b.x + 75.0, b.y + 15.0).should eq PgBar::RED
  end

  it "nothing of a widget that left" do
    app, renderer = pg_app
    gone = app.find("card3").not_nil!.absolute_bounds
    pg_pixel(app, gone.x + 2.0, gone.y + 2.0).should eq CrymbleUI::Color.new(240, 200, 60, 255) # instrument: it painted
    app.cards = 3
    app.framed = false
    app.rebuild
    renderer.settle_rendering(app)
    pg_pixel(app, gone.x + 2.0, gone.y + 2.0).should_not eq CrymbleUI::Color.new(240, 200, 60, 255)
  end

  it "a foreground-only container's frame where it is, and none where it was" do
    app, renderer = pg_app
    before = app.find("framed").not_nil!.absolute_bounds
    pg_pixel(app, before.x, before.y + before.height / 2).should eq PgFramed::FRAME # instrument: the frame painted
    app.pushed = 3
    app.rebuild
    renderer.settle_rendering(app)
    after = app.find("framed").not_nil!.absolute_bounds
    after.y.should be > before.y # instrument: it moved
    pg_pixel(app, after.x, after.y + after.height / 2).should eq PgFramed::FRAME
    pg_pixel(app, before.x, before.y + before.height / 2).should_not eq PgFramed::FRAME
  end

  it "a clipped text field's caret inside what its parent shows (red until the field keeps it there)" do
    field = CrymbleUI::TextInput.new(value: "", id: "field")
    box = PgBox.new.tap(&.add_child(field))
    window = CrymbleUI::Window.new("Caret", 600, 300)
    panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 400.0, 200.0, id: "panel")
    panel.add_child(CrymbleUI::VStack.new.tap(&.add_child(box)))
    window.add_child(panel)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    renderer.settle_rendering(app)
    click_on(app, field)
    type_text("the quick brown fox jumps over")
    renderer.settle_rendering(app)
    caret = field.caret_rect.not_nil!
    fb = field.absolute_bounds
    shown = box.absolute_bounds
    (fb.x + caret.x).should be <= shown.right # the caret, and the last character typed, stay in sight
  end
end

describe "the menu bar of a panel" do
  it "spans the panel edge to edge, opens its first menu under it, and keeps the content where it was" do
    window = CrymbleUI::Window.new("Menu", 600, 400)
    panel = CrymbleUI::WindowPanel.new("P", 20.0, 20.0, 400.0, 300.0, id: "panel")
    bar = CrymbleUI::MenuBar.new(id: "bar")
    file = CrymbleUI::Menu.new("File", id: "file")
    file.add_child(CrymbleUI::MenuItem.new("Open"))
    bar.add_child(file)
    panel.add_child(bar)
    body = CrymbleUI::Button.new("body", id: "body") { }
    panel.add_child(body)
    window.add_child(panel)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
    renderer.settle_rendering(app)

    bb = bar.absolute_bounds
    (bb.x - panel.x).should eq 0.0                # flush with the panel's left edge
    (bb.right - (panel.x + panel.width)).should eq 0.0 # and its right edge
    (body.absolute_bounds.x - panel.x).should eq 8.0   # the content keeps its padding (measured on main)

    click_on(app, file)
    renderer.settle_rendering(app)
    file.open?.should be_true # instrument: the click opened it
    popup = file.current_popup.not_nil!
    popup.absolute_bounds.x.should eq file.absolute_bounds.x
    popup.absolute_bounds.y.should eq file.absolute_bounds.bottom
  end
end
