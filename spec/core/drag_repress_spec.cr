require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# A PRESS DURING A DRAG. App#handle_mouse_down begins drag tracking on every press over a Draggable, so a press while a
# drag is still active (no release in between: a second button, a lost release) must end that drag first - its ghost
# released, its source told on_drag_end - before the new gesture pends. Otherwise the next move starts a second drag
# over the first: the first ghost's layer is overwritten unreleased and on_drag_start / on_drag_end no longer pair.
private class DrpSource < CrymbleUI::Widget
  include CrymbleUI::Draggable
  include CrymbleUI::PrimitiveBuilder
  getter log = [] of String

  def initialize(id : String)
    super(id: id)
  end

  def get_drag_data : CrymbleUI::DragData?
    CrymbleUI::TextDragData.new(id || "?")
  end

  def on_drag_start(data : CrymbleUI::DragData)
    @log << "start"
  end

  def on_drag_end(data : CrymbleUI::DragData, dropped : Bool)
    @log << "end"
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 50.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(100.0, 50.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 100.0, 50.0), CrymbleUI::Color.red) }
  end
end

private def drp_scene
  window = CrymbleUI::Window.new("DRP", 400, 200)
  row = CrymbleUI::HStack.new(spacing: 20.0)
  a = DrpSource.new("drp_a")
  b = DrpSource.new("drp_b")
  row.add_child(a)
  row.add_child(b)
  window.add_child(row)
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 200)
  renderer.settle_rendering(app)
  {app, renderer, a, b}
end

private def drp_drag_from(app, renderer, source : CrymbleUI::Widget) : Nil
  c = source.absolute_bounds
  at = CrymbleUI::Vec2.new(c.x + 50.0, c.y + 25.0)
  app.handle_mouse_down(at)
  app.handle_mouse_move(CrymbleUI::Vec2.new(at.x + 30.0, at.y + 30.0)) # past the threshold: the drag starts
  renderer.render_frame(app) # the ghost layer gets its surface
end

describe "a press during an active drag" do
  {% for second in [:same, :other] %}
    it "ends the first drag before the next begins: no leaked ghost, start / end paired (press on the {{ second.id }} source)" do
      app, renderer, a, b = drp_scene
      drp_drag_from(app, renderer, a)
      app.drag_manager.dragging?.should be_true # instrument: the first drag is active
      first_ghost = app.drag_manager.ghost_layer.not_nil!
      first_ghost.backend.should_not be_nil # instrument: it was painted
      drp_drag_from(app, renderer, {{ second == :same ? "a".id : "b".id }}) # pressed again, no release
      app.handle_mouse_up(CrymbleUI::Vec2.new(380.0, 180.0))
      renderer.settle_rendering(app)
      first_ghost.backend.should be_nil # released, not overwritten
      (a.log + b.log).count("start").should eq((a.log + b.log).count("end"))
      CrymbleUI::SurfaceCensus.strays.should be_empty
    end
  {% end %}
end
