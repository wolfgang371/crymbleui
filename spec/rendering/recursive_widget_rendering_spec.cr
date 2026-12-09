require "../spec_helper"
require "../../src/testing/test_render_backend"

# Tests for recursive widget rendering
# PROBLEM: Panel content appears white because container widgets (VStack, HStack)
# are in layer.widgets but their children are not. The renderer only processes
# widgets in layer.widgets array, not recursively through the widget tree.
#
# Example hierarchy:
#   WindowPanel
#     └─ VStack (in layer.widgets, 0 primitives)
#         ├─ Button (NOT in layer.widgets, has primitives) ← NOT RENDERED
#         └─ Text (NOT in layer.widgets, has primitives)   ← NOT RENDERED

# Fixture colours: each differs from the panel background, the ghost an unpainted leaf leaves.
private FILL_A   = CrymbleUI::Color.new(20_u8, 160_u8, 90_u8, 255_u8)
private FILL_B   = CrymbleUI::Color.new(160_u8, 40_u8, 140_u8, 255_u8)
private BORDER_C = CrymbleUI::Color.new(230_u8, 120_u8, 10_u8, 255_u8)
private INK_D    = CrymbleUI::Color.new(10_u8, 40_u8, 200_u8, 255_u8)

# Renders through the production path (App + TestRenderer -> LayerRenderer), with no keyboard focus
# so each button shows its own fill, not its focus tint.
private def render_app(window : CrymbleUI::Window) : CrymbleUI::Testing::TestRenderer
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = TestApp.new
  app.root_widget = window
  renderer.settle_rendering(app)
  CrymbleUI::Widget.focus_manager.clear_focus
  renderer.settle_rendering(app)
  renderer
end

private def colored_button(label : String, fill : CrymbleUI::Color) : CrymbleUI::Button
  button = CrymbleUI::Button.new(label) { }
  button.background_color = fill
  button
end

describe "Recursive Widget Rendering" do
  describe "Container widgets with children" do
    it "VStack children have primitives but VStack itself does not" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("P1", 100.0, 100.0, 300.0, 200.0)
      vstack = CrymbleUI::VStack.new
      button = CrymbleUI::Button.new("Click") { }
      text = CrymbleUI::Text.new("Hello")

      vstack.add_child(button)
      vstack.add_child(text)
      panel.add_child(vstack)
      window.add_child(panel)

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      # VStack has no primitives (it's a layout container)
      vstack_primitives = vstack.get_primitives(vstack.bounds)
      vstack_primitives.size.should eq(0)

      # But its children DO have primitives
      button_primitives = button.get_primitives(button.bounds)
      button_primitives.size.should be > 0

      text_primitives = text.get_primitives(text.bounds)
      text_primitives.size.should be > 0

      # NEW architecture: VStack is a child of panel (managed by Content), NOT in layer.widgets
      # layer.widgets contains [Chrome, Content] only
      panel_layer = panel.layer.not_nil!
      panel_layer.widgets.size.should eq(2)  # Chrome + Content
      panel_layer.widgets[0].should be_a(CrymbleUI::WindowPanel::Chrome)
      panel_layer.widgets[1].should be_a(CrymbleUI::WindowPanel::Content)

      # VStack is in Content.children (panel.add_child redirects to Content.add_child)
      content = panel_layer.widgets[1].as(CrymbleUI::WindowPanel::Content)
      content.children.should contain(vstack)

      # Button and text are children of VStack (NOT in layer.widgets)
      # The renderer must traverse widget.children recursively to find them
      vstack.children.should contain(button)
      vstack.children.should contain(text)
    end

    it "renders children of HStack containers" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("P1", 100.0, 100.0, 300.0, 200.0)
      hstack = CrymbleUI::HStack.new
      btn1 = colored_button("B1", FILL_A)
      btn2 = colored_button("B2", FILL_B)

      hstack.add_child(btn1)
      hstack.add_child(btn2)
      panel.add_child(hstack)
      window.add_child(panel)
      renderer = render_app(window)

      bg = CrymbleUI::Theme.current.panel_background
      FILL_A.should_not eq(bg)
      FILL_B.should_not eq(bg)
      # Each button's own fill is on screen inside its own rect: the HStack's children were painted.
      pixels_of_color_in(renderer, btn1, FILL_A).should be > 20
      pixels_of_color_in(renderer, btn2, FILL_B).should be > 20
    end

    it "renders deeply nested widget trees" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("P1", 100.0, 100.0, 400.0, 300.0)
      outer_vstack = CrymbleUI::VStack.new
      inner_hstack = CrymbleUI::HStack.new
      button = colored_button("Deep", FILL_A)
      text = CrymbleUI::Text.new("Nested")
      text.color = INK_D

      # Deep nesting: Panel > VStack > HStack > Button/Text
      inner_hstack.add_child(button)
      inner_hstack.add_child(text)
      outer_vstack.add_child(inner_hstack)
      panel.add_child(outer_vstack)
      window.add_child(panel)
      renderer = render_app(window)

      bg = CrymbleUI::Theme.current.panel_background
      FILL_A.should_not eq(bg)
      INK_D.should_not eq(bg)
      # Both leaves, three levels below the panel content, are painted where they were laid out.
      pixels_of_color_in(renderer, button, FILL_A).should be > 20
      pixels_of_color_in(renderer, text, INK_D).should be > 0
    end
  end

  describe "Nested leaves through the production renderer" do
    # Obsolete: "OLD non-recursive rendering misses button" - demonstrates historical bug now fixed

    it "paints a button nested in a panel's VStack through the production renderer" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("P1", 100.0, 100.0, 300.0, 200.0)
      vstack = CrymbleUI::VStack.new
      button = colored_button("VISIBLE", FILL_A)

      vstack.add_child(button)
      panel.add_child(vstack)
      window.add_child(panel)
      renderer = render_app(window)

      # The button is NOT in the panel layer's widget list (only Chrome and Content are): the
      # renderer finds it by walking VStack's children.
      FILL_A.should_not eq(CrymbleUI::Theme.current.panel_background)
      b = button.absolute_bounds
      renderer.backend.get_pixel((b.x + 4).to_i, (b.y + 4).to_i).should eq(FILL_A)
    end

    it "paints every primitive of a nested button (fill, border and label)" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("P1", 100.0, 100.0, 300.0, 200.0)
      vstack = CrymbleUI::VStack.new
      button = colored_button("VISIBLE", FILL_B)
      button.border_color = BORDER_C
      button.text_color = INK_D

      vstack.add_child(button)
      panel.add_child(vstack)
      window.add_child(panel)
      renderer = render_app(window)

      bg = CrymbleUI::Theme.current.panel_background
      {FILL_B, BORDER_C, INK_D}.each { |c| c.should_not eq(bg) }
      # Every primitive of the nested button reaches the screen: its fill, its border and its label.
      pixels_of_color_in(renderer, button, FILL_B).should be > 20
      pixels_of_color_in(renderer, button, BORDER_C).should be > 20
      pixels_of_color_in(renderer, button, INK_D).should be > 0
    end
  end

  describe "Root layer containers" do
    it "HStack children have primitives in root layer" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      vstack = CrymbleUI::VStack.new
      button = CrymbleUI::Button.new("Root") { }

      vstack.add_child(button)
      window.add_child(vstack)

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      # VStack is in root layer, button is not
      root_layer = window.root_layer.not_nil!
      root_layer.widgets.should contain(vstack)

      # Same problem as panels - button has primitives but isn't in layer.widgets
      button_primitives = button.get_primitives(button.bounds)
      button_primitives.size.should be > 0

      # VStack has no primitives
      vstack_primitives = vstack.get_primitives(vstack.bounds)
      vstack_primitives.size.should eq(0)
    end
  end
end
