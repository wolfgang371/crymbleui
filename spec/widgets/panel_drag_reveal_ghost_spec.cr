require "../spec_helper"
require "../../src/widgets/window"
require "../../src/widgets/window_panel"
require "../../src/testing/test_renderer"

# Headless twin of a retired SFML autotest's drag-reveal ghost.
#
# When a front panel is dragged off an overlapping back panel, the strip it uncovers
# must repaint with the BACK panel's pixels — not a ghost of the front panel's old
# content. The original SFML-only symptom was a descendant layer whose bounds failed
# to follow the panel during a drag, so it kept compositing at the OLD location.
#
# This twin samples the WINDOW COMPOSITE (r.backend, the composited root — the same
# view compositing_z_index_spec.cr uses), not any single panel's own layer, because
# the reveal is a cross-layer compositing property. Two overlapping panels carry
# DISTINCT solid backgrounds (back = red, front = green) over the distinct default
# window background; the front is dragged away and the revealed strip is checked.
#
# The first example proves the headless window composite models overlap-repaint at all (else
# this were a harness gap, not a twin). The second is the reported case: the back panel holds
# a ScrollView, whose own layer must composite in the revealed strip - the layer that, on
# SFML, kept compositing at its old place (685adef's drag-layer hunk; pull-based bounds have
# since replaced it, so it is not revertible on its own).
private BACK_COLOR  = CrymbleUI::Color.new(200, 0, 0, 255)   # red
private FRONT_COLOR = CrymbleUI::Color.new(0, 200, 0, 255)   # green
private VIEW_COLOR  = CrymbleUI::Color.new(0, 0, 200, 255)   # blue: the back panel's ScrollView content
private FRONT_VIEW  = CrymbleUI::Color.new(200, 200, 0, 255) # yellow: the front panel's ScrollView content

# Build two overlapping panels (each holding a ScrollView of solid cells when `scroll_view`:
# VIEW_COLOR in the back, FRONT_VIEW in the front), render, then drag the FRONT panel down-right so it no longer covers the
# sample strip. Returns the settled renderer with the composite drawn.
private def render_after_reveal_drag(scroll_view : Bool = false) : {CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel}
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = TestApp.new
  window = CrymbleUI::Window.new("Test", 800, 600)

  back = CrymbleUI::WindowPanel.new("back", 100.0, 100.0, 400.0, 400.0, id: "back")
  back.background_color = BACK_COLOR
  back.z_index = 0

  front = CrymbleUI::WindowPanel.new("front", 250.0, 250.0, 300.0, 300.0, id: "front")
  front.background_color = FRONT_COLOR
  front.z_index = 10
  if scroll_view
    {back => VIEW_COLOR, front => FRONT_VIEW}.each do |panel, color|
      column = CrymbleUI::VStack.new(spacing: 0.0)
      30.times { column.add_child(SolidColorCell.new(color)) }
      panel.add_child(CrymbleUI::ScrollView.new.tap(&.set_content(column)))
    end
  end

  window.add_child(back)
  window.add_child(front)
  app.root_widget = window

  renderer.render_frame(app)
  renderer.settle_rendering(app)

  # Grab the front panel by its title bar (central, clear of the resize edges and the
  # close button) and drag it +200,+200 so the overlap strip is uncovered.
  down = CrymbleUI::Vec2.new(front.x + 150.0, front.y + front.title_bar_height * 0.5)
  renderer.mouse_down(down.x, down.y)
  renderer.render_frame(app)
  front.dragging?.should be_true

  renderer.mouse_move(down.x + 200.0, down.y + 200.0)
  renderer.render_frame(app)

  renderer.mouse_up(down.x + 200.0, down.y + 200.0)
  {renderer, front}
end

# Sample grid inside the revealed strip: points that WERE under the front panel
# (front originally covered 250..550) and, after the +200 drag (front now 450..750),
# are uncovered again while still inside the back panel (100..500) and below both
# title bars.
private SAMPLE_POINTS = [
  {300, 300}, {340, 340}, {380, 380}, {420, 420},
  {300, 420}, {420, 300},
]

describe "Panel drag reveal (back-panel repaint, no front ghost)" do
  it "PRE-CHECK: the headless window composite models overlap-repaint (reveal shows back)" do
    renderer, _front = render_after_reveal_drag

    # If this fails on current-good code, the composite cannot model the reveal — that is
    # a HARNESS GAP to surface, not a passing twin.
    SAMPLE_POINTS.each do |(sx, sy)|
      p = renderer.backend.get_pixel(sx, sy)
      p.should_not be_nil, "no composited pixel at (#{sx},#{sy})"
      px = p.not_nil!
      {px.r, px.g, px.b}.should eq({BACK_COLOR.r, BACK_COLOR.g, BACK_COLOR.b}),
        "revealed strip at (#{sx},#{sy}) is RGBA(#{px.r},#{px.g},#{px.b},#{px.a}), expected back red"
    end
  end

  it "shows the back panel's ScrollView in the revealed strip, the dragged one's where its panel went" do
    renderer, front = render_after_reveal_drag(scroll_view: true)
    moved = renderer.backend.get_pixel((front.x + 60.0).to_i, (front.y + 100.0).to_i).not_nil!
    {moved.r, moved.g, moved.b}.should eq({FRONT_VIEW.r, FRONT_VIEW.g, FRONT_VIEW.b}) # the dragged view followed its panel
    SAMPLE_POINTS.each do |(sx, sy)|
      px = renderer.backend.get_pixel(sx, sy).not_nil!
      {px.r, px.g, px.b}.should eq({VIEW_COLOR.r, VIEW_COLOR.g, VIEW_COLOR.b}),
        "revealed strip at (#{sx},#{sy}) is RGBA(#{px.r},#{px.g},#{px.b},#{px.a}), expected the ScrollView's blue"
    end
  end
end
