require "../spec_helper"
require "../../src/testing/test_renderer"

# A WindowPanel has one layout path, its own layout: a resize frame lays the panel out (and its content through it),
# never its content beside it - so what the content is laid out at is what the panel's plan settled
# (a public class: the reconcile macro names it)

class LayoutPathPanel < CrymbleUI::WindowPanel
  getter layouts = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts &+= 1
    super
  end
end

describe "a WindowPanel resized by its edge" do
  it "lays itself out once a frame, its content at its new size" do
    window = CrymbleUI::Window.new("lp", 800, 600)
    panel = LayoutPathPanel.new("P", 50.0, 50.0, 300.0, 200.0, id: "lp")
    panel.add_child(CrymbleUI::Text.new("content"))
    window.add_child(panel)
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    app.root_widget = window
    renderer.settle_rendering(app)
    edge_y = panel.y + panel.height / 2.0
    app.handle_mouse_down(CrymbleUI::Vec2.new(panel.x + panel.width - 2.0, edge_y))
    renderer.render_frame(app)
    before = panel.layouts
    3.times do |i|
      app.handle_mouse_move(CrymbleUI::Vec2.new(panel.x + panel.width + 20.0 + i, edge_y))
      app.handle_mouse_move(CrymbleUI::Vec2.new(panel.x + panel.width + 30.0 + i, edge_y))
      renderer.render_frame(app)
    end
    (panel.layouts - before).should eq(3) # one a frame, however many moves
    panel.@content.bounds.width.should eq(panel.width - 2 * CrymbleUI::WindowPanel::CONTENT_PADDING)
    app.handle_mouse_up(CrymbleUI::Vec2.new(panel.x + panel.width, edge_y))
  end
end
