require "../spec_helper"
require "../../src/widgets/popup"
require "../../src/widgets/scroll_view"
require "../../src/widgets/button"
require "../../src/widgets/window"
require "../../src/layout/vstack"
require "../../src/testing/test_renderer"

# Test that ScrollView content renders correctly when nested inside Popup
# This tests the nested layer-owning widget architecture
describe "ScrollView inside Popup" do
  describe "content rendering" do
    it "ScrollView content renders inside Popup (its fill shows on the content layer)" do
      # Create Window to host the overlay
      window = CrymbleUI::Window.new("Test", 400, 300)

      # Create Popup containing ScrollView with content
      popup = CrymbleUI::Popup.new(width: 200.0, height: 150.0)
      scroll_view = CrymbleUI::ScrollView.new
      vstack = CrymbleUI::VStack.new

      # Add buttons to VStack (use add_child to set parent properly)
      buttons = [] of CrymbleUI::Button
      5.times do |i|
        btn = CrymbleUI::Button.new("Item #{i}") { }
        buttons << btn
        vstack.add_child(btn)
      end

      # Wire up the hierarchy
      scroll_view.set_content(vstack)
      popup.add_child(scroll_view)

      # Add popup as overlay
      window.add_overlay(popup)

      # Create app and render
      app = TestApp.new
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)

      # CRITICAL ASSERTION: the content was actually painted, not just created - read off the layer that paints it,
      # (its damage repaint); shown_count raises on a layer
      # with no buffer, so a read of nothing cannot pass
      first_button = buttons.first
      first_button.painting_layer.should be(scroll_view.content_layer) # instrument: it stands on the ScrollView's layer
      shown_count(first_button, first_button.background_color).should be > 0,
        "Button inside ScrollView inside Popup shows none of its fill - content not rendered"
    end

    it "ScrollView layer is collected when inside Popup" do
      # Create Window to host the overlay
      window = CrymbleUI::Window.new("Test", 400, 300)

      # Create Popup containing ScrollView
      popup = CrymbleUI::Popup.new(width: 200.0, height: 150.0)
      scroll_view = CrymbleUI::ScrollView.new
      vstack = CrymbleUI::VStack.new
      3.times { |i| vstack.add_child(CrymbleUI::Button.new("Item #{i}") { }) }
      scroll_view.set_content(vstack)
      popup.add_child(scroll_view)
      window.add_overlay(popup)

      # Create app and render
      app = TestApp.new
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)

      # Verify ScrollView's layer exists and has backend
      scroll_view.layer.should_not be_nil, "ScrollView should have a layer"
      scroll_view.layer.not_nil!.backend.should_not be_nil, "ScrollView layer should have backend"
    end

    it "ScrollView layer.widgets contains content" do
      # Create Window to host the overlay
      window = CrymbleUI::Window.new("Test", 400, 300)

      # Create Popup containing ScrollView
      popup = CrymbleUI::Popup.new(width: 200.0, height: 150.0)
      scroll_view = CrymbleUI::ScrollView.new
      vstack = CrymbleUI::VStack.new
      3.times { |i| vstack.add_child(CrymbleUI::Button.new("Item #{i}") { }) }
      scroll_view.set_content(vstack)
      popup.add_child(scroll_view)
      window.add_overlay(popup)

      # Create app and render
      app = TestApp.new
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)

      # Verify layer.widgets is populated (set during perform_layout)
      layer = scroll_view.layer.not_nil!
      layer.widgets.should_not be_empty, "ScrollView layer.widgets should contain content"
      layer.widgets.first.should eq vstack
    end

    it "ScrollView content renders to its own layer backend" do
      # Create Window to host the overlay
      window = CrymbleUI::Window.new("Test", 400, 300)

      # Create Popup containing ScrollView
      popup = CrymbleUI::Popup.new(width: 200.0, height: 150.0, padding: 4.0)
      scroll_view = CrymbleUI::ScrollView.new
      vstack = CrymbleUI::VStack.new
      5.times { |i| vstack.add_child(CrymbleUI::Button.new("Item #{i}") { }) }
      scroll_view.set_content(vstack)
      popup.add_child(scroll_view)
      window.add_overlay(popup)

      # Create app and render
      app = TestApp.new
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.render_frame(app)

      # Get ScrollView's layer backend
      layer = scroll_view.layer.not_nil!
      backend = layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)

      # Check for non-transparent pixels in the content area
      # For viewport_cache layers, content is offset by buffer_origin
      # buffer_origin = (-100, -100) means content at layer_local (0,0) renders at buffer (100, 100)
      buffer_offset_x = (-layer.buffer_origin.x).to_i
      buffer_offset_y = (-layer.buffer_origin.y).to_i

      non_transparent_count = 0
      10.times do |y|
        10.times do |x|
          pixel = backend.get_pixel(x + buffer_offset_x + 5, y + buffer_offset_y + 5)
          if pixel && pixel.a > 0
            non_transparent_count += 1
          end
        end
      end

      non_transparent_count.should be > 0,
        "ScrollView layer has no visible content at buffer position (#{buffer_offset_x}, #{buffer_offset_y})"
    end

    it "ScrollView content is composited to final window output (nested layer collected)" do
      # This test verifies the FINAL composited output contains ScrollView content
      # It will FAIL if ScrollView's layer is orphaned (not collected for rendering)

      # Create Window to host the overlay
      window = CrymbleUI::Window.new("Test", 400, 300)

      # Create Popup at specific position containing ScrollView
      popup = CrymbleUI::Popup.new(width: 200.0, height: 150.0, padding: 4.0)
      scroll_view = CrymbleUI::ScrollView.new
      vstack = CrymbleUI::VStack.new
      5.times { |i| vstack.add_child(CrymbleUI::Button.new("Item #{i}") { }) }
      scroll_view.set_content(vstack)
      popup.add_child(scroll_view)
      window.add_overlay(popup)

      # Create app and render
      app = TestApp.new
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.render_frame(app)

      # The window shows the buttons' own background inside the scroll view's viewport (the scrollbar strip excluded):
      # only the scroll view's content layer carries it there. Any window pixel has alpha > 0 (the headless window is
      # opaque white), so ink is told by its colour - a button's, which the popup's background is not.
      button = vstack.children.first.as(CrymbleUI::Button)
      button_bg = button.background_color
      button_bg.should_not eq(popup.background_color) # instrument: a button pixel can be told from the popup's
      final_backend = renderer.backend
      view = scroll_view.absolute_bounds
      x0, x1 = view.x.ceil.to_i, (view.x + view.width - CrymbleUI::ScrollView::SCROLLBAR_WIDTH).floor.to_i
      y0, y1 = view.y.ceil.to_i, (view.y + view.height).floor.to_i
      shown = 0
      (y0...y1).each { |y| (x0...x1).each { |x| shown += 1 if final_backend.get_pixel(x, y) == button_bg } }

      # The floor, measured from the first button: a quarter of its area inside the viewport (its text and border
      # take the rest)
      b = button.absolute_bounds
      bw = {b.x + b.width, x1.to_f}.min - {b.x, x0.to_f}.max
      bh = {b.y + b.height, y1.to_f}.min - {b.y, y0.to_f}.max
      floor = (bw * bh / 4).to_i
      floor.should be > 100 # instrument: the first button is in view

      # This test will FAIL if ScrollView's layer is not composited to window
      shown.should be >= floor,
        "the window shows #{shown} button-background pixels in the scroll view (want >= #{floor}) - nested layer NOT composited"
    end
  end
end
