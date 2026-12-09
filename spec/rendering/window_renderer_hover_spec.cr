require "../support/hover_follow_support"
require "../support/window_renderer_double"

# THE WHEEL REPORTS THE POINTER AS A MOVE DOES, AND THE FRAME DERIVES THE HOVER ONCE (docs/RENDERING_LAWS.md, "Input
# follows paint") - through the WindowRenderer's own decoding of a real wheel event (WindowRenderer#tick over queued
# LibCSFML events), the path a window's wheel takes. A wheel step under a resting pointer runs one frame and one hover
# callback, naming what lies under the pointer then.
#
# RED on 62338249 over a ScrollView: the view re-detected the hover as it scrolled and the decoding ran a second hover
# update after the App's wheel handler - two callbacks per step. Over a grid the decoding's update was the only one
# (guard).

private alias HF = HoverFollow
private alias K = CrymbleUI::Testing::Keys

private def wrh_wheel(at : {Int32, Int32}) : LibCSFML::Event
  e = LibCSFML::Event.new
  e.mouse_wheel_scroll = LibCSFML::MouseWheelScrollEvent.new(type: LibCSFML::EventType::MouseWheelScrolled,
    wheel: LibCSFML::MouseWheel::Vertical, delta: -1.0_f32, position: LibCSFML::Vector2i.new(x: at[0], y: at[1]))
  e
end

# Ticks until one renders nothing (bounded); returns the frames rendered
private def wrh_quiet(r : SpecWindowRenderer) : Int32
  frames = 0
  60.times do
    return frames unless r.tick
    frames += 1
  end
  raise "the renderer never went quiet"
end

# What the callback should name at `at` now: the cell painted there over a grid, else the id of what a press reaches
private def wrh_expected(app : CrymbleUI::App, at : CrymbleUI::Vec2) : String
  w = app.widget_at(at)
  w.is_a?(CrymbleUI::VirtualMatrix) ? HF.painted_cell(w, at) : HF.under(app, at)
end

# Rests the pointer at the centre of `id`, then turns the wheel there three times, a step each; returns per step the
# frames, the callbacks, whether the view scrolled and whether the last callback named what lies there
private def wrh_steps(id : String) : Array({Int32, Int32, Bool, Bool})
  saved = CrymbleUI::Widget.spec_renderer_globals
  begin
    app = HF::MixApp.new
    r = SpecWindowRenderer.new(1000, 700)
    r.start(app)
    wrh_quiet(r)
    view = app.root.not_nil!.find_by_id(id).not_nil!
    c = view.viewport_bounds.center
    at = {c.x.to_i, c.y.to_i}
    point = CrymbleUI::Vec2.new(at[0].to_f, at[1].to_f)
    r.events << K.move_to(*at)
    wrh_quiet(r)
    Array.new(3) do
      shown = view.is_a?(CrymbleUI::VirtualMatrix) ? view.painted_scroll : view.as(CrymbleUI::ScrollView).scroll_offset
      c0 = app.calls
      r.events << wrh_wheel(at)
      frames = wrh_quiet(r)
      now = view.is_a?(CrymbleUI::VirtualMatrix) ? view.painted_scroll : view.as(CrymbleUI::ScrollView).scroll_offset
      {frames, app.calls - c0, now != shown, app.seen.last == wrh_expected(app, point)}
    end
  ensure
    CrymbleUI::Widget.spec_restore_renderer_globals(saved)
  end
end

describe "a real wheel event through the WindowRenderer under a resting pointer" do
  it "over a ScrollView: one frame and one callback per step, naming the button there (RED)" do
    wrh_steps("sv").should eq Array.new(3) { {1, 1, true, true} }
  end

  it "over a grid: one frame and one callback per step, naming the cell painted there (guard)" do
    wrh_steps("grid").should eq Array.new(3) { {1, 1, true, true} }
  end
end
