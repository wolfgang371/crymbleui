require "../spec_helper"
require "../../src/testing/test_renderer"

# INSTRUMENTATION NEVER RAISES. The always-on counters are cumulative and never reset in production, so a checked
# Int32 `+=` raised OverflowError after 2^31 bumps - and from then on every hover and every frame failed, for good
# (one mouse move over a 200-row list costs thousands of parent-chain steps). Each example seeds a counter just
# below Int32::MAX, acts, and asserts the counter really wrapped, so a green run cannot be vacuous. The tripwire
# that holds every bump site is instrument_tripwires_spec (k).

private def list_app(rows : Int32)
  app = TestApp.new
  window = CrymbleUI::Window.new("Wrap", 400, 300)
  scroll = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, id: "list")
  stack = CrymbleUI::VStack.new(spacing: 2.0)
  rows.times { |i| stack.add_child(CrymbleUI::Button.new("Row #{i}", id: "row_#{i}") { }) }
  scroll.set_content(stack)
  window.add_child(scroll)
  app.root_widget = window
  {app, stack}
end

describe "instrument counters wrap instead of raising" do
  it "keeps hover working once the parent-chain step counter passes Int32::MAX" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app, stack = list_app(200)
    renderer.render_frame(app)
    row = stack.children[5].as(CrymbleUI::Button)
    at = row.viewport_bounds.center # taken before seeding: only the hover itself crosses the wrap

    seed = Int32::MAX - 200
    saved = CrymbleUI::Widget::Counters.absolute_bounds_count
    begin
      CrymbleUI::Widget::Counters.absolute_bounds_count = seed
      app.update_hover(at)
      CrymbleUI::Widget::Counters.absolute_bounds_count.should be < seed # the hover crossed the wrap
      row.hovered.should be_true
    ensure
      CrymbleUI::Widget::Counters.absolute_bounds_count = saved
    end
  end

  # The render loop's counter: shown_rect (what of a layer shows - occlusion, the loop's skip path) runs for every
  # collected layer in every frame.
  it "keeps frames rendering once the render loop's counters pass Int32::MAX" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app, _ = list_app(200)
    renderer.render_frame(app)

    seed = Int32::MAX # one call or visit crosses the wrap
    saved_shown = CrymbleUI::LayerRenderer::Counters.shown_rect_calls
    begin
      CrymbleUI::LayerRenderer::Counters.shown_rect_calls = seed
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(60.0, 60.0)) # the list scrolls
      renderer.render_frame(app) # a raise in the frame fails this example (spec_helper: undeclared swallows)
      CrymbleUI::LayerRenderer::Counters.shown_rect_calls.should be < seed # the frame crossed the wrap
      renderer.render_frame(app) # and the next frame too: no frame is lost for good
    ensure
      CrymbleUI::LayerRenderer::Counters.shown_rect_calls = saved_shown
    end
  end
end
