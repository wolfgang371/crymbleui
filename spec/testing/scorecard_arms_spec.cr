require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/testing/scorecard_arms"

# The scorecard's measuring arms (src/testing/scorecard_arms.cr): each compiled in only under its flag, each a way of
# drawing every frame more whole than the library does - the full-redraw question's columns. This file runs in every
# build: without a flag it pins the library's own behaviour (what the arm changes), under the flag the arm's. Not
# under -Dcache_validation: its oracle draws too, so the draw counts would be its.
#   crystal spec spec/testing/scorecard_arms_spec.cr                                  # a normal build
#   crystal spec -Dscorecard_arm_fresh_prims spec/testing/scorecard_arms_spec.cr
#   crystal spec -Dscorecard_arm_full_layout spec/testing/scorecard_arms_spec.cr

# A 40 x 20 block of one colour that counts its draws (to_primitives) and its layouts (perform_layout)
class ArmCountingBlock < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder
  getter draws = 0
  getter layouts = 0

  def initialize(id : String, @color : CrymbleUI::Color)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(40.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts += 1
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(40.0, 20.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    @draws += 1
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 40.0, 20.0), @color) }
  end
end

private def arm_scene
  renderer = CrymbleUI::Testing::TestRenderer.new(100, 60)
  app = TestApp.new
  stack = CrymbleUI::VStack.new
  red = ArmCountingBlock.new("red", CrymbleUI::Color.new(255, 0, 0, 255))
  blue = ArmCountingBlock.new("blue", CrymbleUI::Color.new(0, 0, 255, 255))
  stack.add_child(red)
  stack.add_child(blue)
  window = CrymbleUI::Window.new("arms", 100, 60)
  window.add_child(stack)
  app.root_widget = window
  renderer.settle_rendering(app)
  {renderer, app, red, blue}
end

private def window_colour(renderer, x, y)
  renderer.backend.get_pixel(x, y).not_nil!
end

describe "the scorecard's arms" do
  it "FRESH_PRIMS: a pass draws every widget it records again; otherwise only the one marked" do
    renderer, app, red, blue = arm_scene
    blue_draws = blue.draws
    red.mark_needs_render # a pass of the layer both stand on; the blue block's primitives are still cached
    renderer.render_frame(app)
    {% if flag?(:scorecard_arm_fresh_prims) %}
      (blue.draws - blue_draws).should eq(1) # drawn again: its primitives are values of this pass, not a cache
    {% else %}
      (blue.draws - blue_draws).should eq(0) # the library: taken from its pull node
    {% end %}
    # either way the frame shows both blocks as they are (the arm renders correctly)
    window_colour(renderer, 10, 10).should eq(CrymbleUI::Color.new(255, 0, 0, 255))
    window_colour(renderer, 10, 30).should eq(CrymbleUI::Color.new(0, 0, 255, 255))
  end

  it "FRESH_PRIMS keeps the cache's invalidation: a widget marked draws once, not twice" do
    renderer, app, red, _ = arm_scene
    red_draws = red.draws
    red.mark_needs_render
    renderer.render_frame(app)
    (red.draws - red_draws).should eq(1)
  end

  it "FULL_LAYOUT: a frame with nothing changed lays out every widget from the root; otherwise none" do
    renderer, app, red, blue = arm_scene
    red_layouts = red.layouts
    blue_layouts = blue.layouts
    before = {red.bounds, blue.bounds}
    red.mark_needs_render # a frame that wakes without any layout need
    renderer.render_frame(app)
    {% if flag?(:scorecard_arm_full_layout) %}
      (red.layouts - red_layouts).should eq(1)
      (blue.layouts - blue_layouts).should eq(1)
    {% else %}
      (red.layouts - red_layouts).should eq(0)
      (blue.layouts - blue_layouts).should eq(0)
    {% end %}
    {red.bounds, blue.bounds}.should eq(before) # the layout is the same one
    window_colour(renderer, 10, 30).should eq(CrymbleUI::Color.new(0, 0, 255, 255))
  end
end
