require "../spec_helper"
require "../../src/testing/test_render_backend"
require "../../src/testing/test_renderer"

# Tests that verify ACTUAL pixel output from rendering
# Uses TestRenderBackend to check if content is really rendered (not white)

describe "Actual Rendering Output" do
  describe "Panel content rendering to layer texture" do
    it "renders button primitives to panel layer (not blank) - NEW recursive architecture" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
      button = CrymbleUI::Button.new("Click") { }
      panel.add_child(button)
      window.add_child(panel)
      app.root_widget = window
      renderer.settle_rendering(app)
      # The panel focuses its first control; with no keyboard focus the button shows its own plain fill.
      CrymbleUI::Widget.focus_manager.clear_focus
      renderer.settle_rendering(app)

      # The button's fill must be told apart from what shows where the button paints nothing: the panel
      # behind it.
      fill = CrymbleUI::Theme.current.button_background
      fill.should_not eq CrymbleUI::Theme.current.panel_background

      b = button.absolute_bounds
      b.width.should be > 6.0 # instrument: the button has a box inside the panel to sample
      b.height.should be > 6.0
      b.x.should be >= 100.0
      b.y.should be >= 100.0

      # On screen, just inside the button's border (clear of its 1px border and its centred label), the
      # panel layer composited the button's own fill.
      renderer.backend.get_pixel(b.x.to_i + 3, b.y.to_i + 3).should eq fill
      renderer.backend.get_pixel((b.x + b.width).to_i - 4, (b.y + b.height).to_i - 4).should eq fill
    end

    it "renders panel chrome to panel layer" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
      window.add_child(panel)

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      panel_layer = panel.layer.not_nil!

      # Create test backend
      backend = CrymbleUI::Testing::TestRenderBackend.fixture(
        panel_layer.bounds.width.to_i,
        panel_layer.bounds.height.to_i
      )

      # NEW architecture: Chrome widget is first in layer.widgets
      chrome = panel_layer.widgets[0]
      chrome.should be_a(CrymbleUI::WindowPanel::Chrome)

      # Widget-local coordinates: primitives start at (0,0)
      # To render to layer, we need: widget-local + (widget.absolute - layer.origin)
      chrome_primitives = chrome.get_primitives(chrome.bounds)

      # Widget-local to layer-local translation
      widget_offset_x = chrome.absolute_bounds.x - panel_layer.bounds.x
      widget_offset_y = chrome.absolute_bounds.y - panel_layer.bounds.y

      chrome_primitives.each do |primitive|
        case primitive
        when CrymbleUI::FillRect
          layer_bounds = CrymbleUI::Rect.new(
            primitive.bounds.x + widget_offset_x,
            primitive.bounds.y + widget_offset_y,
            primitive.bounds.width,
            primitive.bounds.height
          )
          backend.fill_rect(layer_bounds, primitive.color)
        when CrymbleUI::DrawRect
          layer_bounds = CrymbleUI::Rect.new(
            primitive.bounds.x + widget_offset_x,
            primitive.bounds.y + widget_offset_y,
            primitive.bounds.width,
            primitive.bounds.height
          )
          backend.draw_rect(layer_bounds, primitive.color)
        end
      end

      # Panel chrome should render (title bar, borders)
      # Check for non-white pixels
      white = CrymbleUI::Color.new(255, 255, 255, 255)
      non_white_count = 0

      50.times do |y|
        50.times do |x|
          pixel = backend.get_pixel(x, y)
          non_white_count += 1 if pixel && pixel != white
        end
      end

      # Chrome should be visible
      non_white_count.should be > 0
    end

    it "renders button in window root layer (not blank)" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      button = CrymbleUI::Button.new("Root Button") { }
      window.add_child(button)

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      root_layer = window.root_layer.not_nil!

      # Create test backend (use smaller size for testing)
      backend = CrymbleUI::Testing::TestRenderBackend.fixture(200, 200)

      # Render button
      button_primitives = button.get_primitives(button.bounds)

      button_primitives.each do |primitive|
        backend.execute_primitive(primitive)
      end

      # Check that button rendered (non-white pixels)
      white = CrymbleUI::Color.new(255, 255, 255, 255)
      non_white_count = 0

      100.times do |y|
        100.times do |x|
          pixel = backend.get_pixel(x, y)
          non_white_count += 1 if pixel && pixel != white
        end
      end

      # Button should be visible
      non_white_count.should be > 0
    end
  end

  describe "Layer offset coordinate translation" do
    it "translates widget absolute coords to layer-relative coords" do
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
      button = CrymbleUI::Button.new("Button") { }

      panel.add_child(button)
      window.add_child(panel)

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      panel_layer = panel.layer.not_nil!

      # With parent-relative bounds architecture:
      # - button.bounds is relative to panel (e.g., x=0, y=30)
      # - button.absolute_bounds is in window coordinates (e.g., x=100, y=130)
      # - layer.bounds is absolute (panel position - border, e.g., x=98, y=98)

      # When rendering to layer texture, we need layer-relative coords
      # For a button at absolute (100, 130) with layer at (98, 98):
      # button_local = (100, 130) - (98, 98) = (2, 32)

      layer_offset_x = panel_layer.bounds.x
      layer_offset_y = panel_layer.bounds.y

      # Button's local position in layer texture (using absolute bounds)
      button_abs = button.absolute_bounds
      button_local_x = button_abs.x - layer_offset_x
      button_local_y = button_abs.y - layer_offset_y

      # Local coords should be small positive numbers (relative to layer origin)
      button_local_x.should be >= 0
      button_local_y.should be >= 0
      button_local_x.should be < panel_layer.bounds.width
      button_local_y.should be < panel_layer.bounds.height
    end
  end
end
