require "../spec_helper"
require "../../src/testing/test_renderer"

# LayerRenderer.rendered_widgets: what the frame painted, in paint order (a damage pass paints parent-first), each as
# "Class#path_id" - the names the specs that read it compare against
describe "LayerRenderer.rendered_widgets" do
  it "names every widget a damage pass painted, parent-first, as Class#path_id" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 400, 300, id: "win")
    stack = CrymbleUI::VStack.new(id: "stack", spacing: 5.0, background_color: CrymbleUI::Color.new(40_u8, 40_u8, 90_u8))
    a = CrymbleUI::Button.new("A", id: "a") { }
    b = CrymbleUI::Button.new("B", id: "b") { }
    stack.add_child(a)
    stack.add_child(b)
    window.add_child(stack)
    app.root_widget = window
    renderer.settle_rendering(app)

    CrymbleUI::LayerRenderer.reset_frame_counters
    b.background_color = CrymbleUI::Color.new(200_u8, 30_u8, 30_u8) # draws differently: b's span repaints, over the stack's fill
    renderer.render_frame(app)

    CrymbleUI::LayerRenderer.rendered_widgets.should eq ["VStack#win/stack", "Button#win/stack/b"]
  end

  it "is empty at the start of the next example: the before-example hook releases the widgets a test renderer painted" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 400, 300, id: "win")
    window.add_child(CrymbleUI::Button.new("A", id: "a") { })
    app.root_widget = window
    renderer.render_frame(app)
    CrymbleUI::LayerRenderer.rendered_widgets.should_not be_empty # a test renderer never resets it itself

    CrymbleUI::Testing::AppReleaseHooks.before_example

    CrymbleUI::LayerRenderer.rendered_widgets.should be_empty
  end
end
