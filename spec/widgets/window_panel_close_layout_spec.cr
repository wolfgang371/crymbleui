require "../spec_helper"
require "../../src/testing/test_renderer"

# A panel's `closed` is what it paints (skip_render?, its chrome's primitives), never its size or its place: a close,
# an open or a toggle lays nothing out, and the frame still shows the change.
private def wpc_settled : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  window = CrymbleUI::Window.new("wpc", 400, 300)
  panel = CrymbleUI::WindowPanel.new("P", x: 40.0, y: 40.0, width: 200.0, height: 150.0, id: "wpc_panel")
  panel.add_child(CrymbleUI::Text.new("inside"))
  window.add_child(panel)
  app.root_widget = window
  renderer.settle_rendering(app)
  {app, renderer, panel}
end

describe "a WindowPanel closed, opened or toggled" do
  it "lays nothing out, and the frame shows it hidden and shown again" do
    app, renderer, panel = wpc_settled
    shown = renderer.backend.get_pixel(140, 120)
    {->{ panel.close }, ->{ panel.open }, ->{ panel.toggle }, ->{ panel.toggle }}.each_with_index do |change, i|
      full = CrymbleUI::Widget::Counters.full_layouts
      change.call
      renderer.settle_rendering(app)
      {i, CrymbleUI::Widget::Counters.full_layouts - full}.should eq({i, 0})
      {i, renderer.backend.get_pixel(140, 120) == shown}.should eq({i, !panel.closed}) # the instrument: hidden, shown
    end
  end
end
