require "../spec_helper"
require "../../src/testing/test_renderer"

# Performance tests for panel drag with widget-local coordinates
# These tests verify that drag performance meets requirements:
# - Drag should NOT regenerate primitives (widget-local coords)
# - Only changed widgets should repaint (their damage)
# - Hover should only re-render the hovered widget

# Asks for one rebuild the first time it draws - the shape of "state settles on the second frame".
private class RebuildOnceWidget < CrymbleUI::Widget
  @asked = false

  def initialize(@app : CrymbleUI::App)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(20.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(20.0, 20.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    unless @asked
      @asked = true
      @app.request_rebuild
    end
    [CrymbleUI::FillRect.new(bounds, CrymbleUI::Color.new(1, 2, 3, 255)).as(CrymbleUI::DrawPrimitive)]
  end
end

describe "Panel Drag Performance with Widget-Local Coordinates" do
  describe "drag with widget-local coordinates" do
    it "only moves the cached panel during a position-only drag (no layout, no layer re-render, no primitives)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 300.0, 250.0)
      # Enough content that a full re-render of the panel costs far more than the bound below.
      8.times { |i| panel.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
      title_red = CrymbleUI::Color.new(200_u8, 30_u8, 30_u8, 255_u8)
      panel.title_bar_color = title_red
      window.add_child(panel)
      app.root_widget = window
      renderer.settle_rendering(app)

      # Press on the title bar (y 100 + 15) and let the press settle (focus, topmost) first.
      renderer.mouse_down(150.0, 115.0)
      renderer.settle_rendering(app)
      renderer.reset_counters

      # 10 position-only drag steps, 5px each: one frame per step.
      10.times do |i|
        renderer.mouse_move(150.0 + (i + 1) * 5.0, 115.0)
        renderer.render_frame(app)
      end

      # The drag is seen: the title bar now spans x 150..450 (moved 50px right); x 120 is uncovered.
      title_red.should_not eq(renderer.background_color)
      renderer.backend.get_pixel(150 + 200, 103).should eq(title_red)
      renderer.backend.get_pixel(120, 103).should_not eq(title_red)

      # Position-only: only the cached layer moves. Nothing is laid out again, no layer buffer is
      # cleared for a re-render, and no primitive is regenerated, not even the chrome's.
      renderer.layout_count.should eq 0
      renderer.layer_backend_clear_count.should eq 0
      renderer.primitive_count.should eq 0

      renderer.mouse_up(200.0, 115.0)
      renderer.render_frame(app)
    end

    it "only re-renders panel chrome during drag, not content" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 300.0, 200.0)

      # Add MANY buttons to test that only damage repaints
      20.times do |i|
        button = CrymbleUI::Button.new("Button #{i}") { }
        panel.add_child(button)
      end

      window.add_child(panel)
      app.root_widget = window
      

      # Initial layout and render
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      renderer.render_frame(app)

      initial_primitive_count = renderer.primitive_count

      # Reset for drag test
      renderer.reset_counters

      # Single drag frame, pressed on the title bar where the panel IS after layout (it settles at another y than
      # it was built with; a press at the old y landed on a content button and moved focus - not a drag)
      title_y = panel.y + panel.title_bar_height / 2.0
      renderer.mouse_down(150.0, title_y)
      renderer.mouse_move(160.0, title_y)  # Small move
      renderer.render_frame(app)

      drag_primitive_count = renderer.primitive_count

      # During drag with widget-local coords:
      # - Panel chrome re-renders (~10-15 primitives)
      # - Button content does NOT re-render (cached at local 0,0)
      # Should be MUCH less than initial render

      ratio = drag_primitive_count.to_f / initial_primitive_count
      ratio.should be < 0.2  # Drag should use <20% of initial render primitives

    end
  end

  describe "hover performance with selective rendering" do
    it "only re-renders hovered button, not entire panel" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 300.0, 200.0)

      # Add multiple buttons
      buttons = [] of CrymbleUI::Button
      5.times do |i|
        button = CrymbleUI::Button.new("Button #{i}") { }
        panel.add_child(button)
        buttons << button
      end

      window.add_child(panel)
      app.root_widget = window
      

      # Initial layout and render
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      renderer.render_frame(app)

      # Reset for hover test
      renderer.reset_counters

      # Hover over first button
      # (Need to calculate actual button position - depends on layout)
      # For now, test that hover triggers a damage repaint
      button_x = buttons[0].bounds.x + 10.0
      button_y = buttons[0].bounds.y + 10.0

      renderer.mouse_move(button_x, button_y)
      renderer.render_frame(app)

      hover_primitive_count = renderer.primitive_count

      # Hover should only re-render ONE button (~5-10 primitives)
      # Not the entire panel (100+ primitives)
      hover_primitive_count.should be < 20

    end
  end

  describe "render counting accuracy" do
    it "tracks layer render calls correctly" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)

      window.add_child(panel)
      app.root_widget = window
      

      # Layout
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))

      renderer.reset_counters

      # The per-frame counters are reset per frame by SFMLRenderer; headless, the spec resets them.
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.render_frame(app)
      CrymbleUI::LayerRenderer::FrameCounters.frame_layer_count.should be > 0 # the first frame renders the layers
      renderer.render_frame(app)
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.render_frame(app)
      CrymbleUI::LayerRenderer::FrameCounters.frame_layer_count.should eq 0 # an unchanged frame renders none
      renderer.render_frame_count.should eq 3
    end

    # settle_rendering renders until the live loop would idle. It used to render all max_frames frames
    # always - its stop test counted the window's per-frame clear - so a GUI suite composited ~10x.
    it "settles a static app in one frame" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      app.root_widget = CrymbleUI::Window.new("Test", 800, 600)
      app.build_tree
      renderer.reset_counters
      renderer.settle_rendering(app)
      renderer.render_frame_count.should eq 1
    end

    it "settles in one more frame when the first frame requests a rebuild" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      window.add_child(RebuildOnceWidget.new(app))
      app.root_widget = window
      app.build_tree
      renderer.reset_counters
      renderer.settle_rendering(app)
      renderer.render_frame_count.should eq 2
    end

    it "tracks primitive counts correctly" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new

      window = CrymbleUI::Window.new("Test", 800, 600)
      button = CrymbleUI::Button.new("Click") { }

      window.add_child(button)
      app.root_widget = window  # Connect window to app

      renderer.reset_counters
      renderer.render_frame(app)

      # Button renders to root_layer backend (not window backend)
      # Total primitives across all layer backends should include button's primitives
      # Button has at least: background fill + border (text may be separate)
      renderer.primitive_count.should be >= 2
    end
  end
end
