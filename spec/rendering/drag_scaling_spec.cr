require "../spec_helper"
require "../../src/testing/test_renderer"

# Critical test: Drag performance must NOT scale with number of child widgets
# Panel chrome rendering should be O(1), not O(n)
describe "Drag Performance Scaling" do
  it "drag primitive count is constant regardless of number of buttons in panel" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new

    # Test with 1, 10, 50, 100 buttons
    button_counts = [1, 10, 50, 100]
    drag_primitives = [] of Int32

    button_counts.each do |count|
      # Create fresh window and panel
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)

      # Add N buttons
      count.times do |i|
        button = CrymbleUI::Button.new("Btn#{i}") { }
        panel.add_child(button)
      end

      window.add_child(panel)
      app.root_widget = window

      # Layout
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))

      # Initial render (don't count this)
      renderer.render_frame(app)

      # Reset counters
      renderer.reset_counters

      # Start drag
      renderer.mouse_down(150.0, 115.0)
      renderer.render_frame(app)
      mouse_down_prims = renderer.primitive_count

      # Reset and move during drag
      renderer.reset_counters
      renderer.mouse_move(200.0, 115.0)  # +50px
      renderer.render_frame(app)
      mouse_move_prims = renderer.primitive_count

      # Use mouse_move primitives (the actual drag performance)
      drag_primitives << mouse_move_prims

    end

    # CRITICAL ASSERTION: All drag primitive counts should be approximately equal
    # (within 10% variance - allowing for minor differences)
    first = drag_primitives[0]

    # BEST CASE: All counts are 0 (perfect layer caching!)
    if first == 0
      drag_primitives.each_with_index do |count, i|
        count.should eq 0  # All should be zero (O(1) with perfect caching)
      end
    else
      # GOOD CASE: Consistent non-zero primitive count (O(1) but not cached)
      drag_primitives.each_with_index do |count, i|
        variance = (count - first).abs.to_f / first
        variance.should be < 0.15  # <15% variance

        if variance >= 0.15
        end
      end
    end

  end

  it "drag with 400 buttons is as fast as drag with 1 button" do
    # One drag step (+50px on the title bar) of a panel holding `count` buttons, through the App's mouse
    # path. Returns what that step cost, after the press frame has settled: {widgets painted (rendered or
    # repainted from cached primitives), primitives emitted, layer buffers cleared}.
    measure = ->(count : Int32) do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
      count.times { |i| panel.add_child(CrymbleUI::Button.new("B#{i}") { }) }
      window.add_child(panel)
      app.root_widget = window

      renderer.settle_rendering(app)
      # 400 buttons grow the panel past the window (its height floor is its content), and the layout moves
      # it up to fit, so the title bar is found where the panel settled: 15px below its top edge.
      start_x = panel.bounds.x
      grab_y = panel.bounds.y + 15.0
      renderer.mouse_down(150.0, grab_y)
      renderer.settle_rendering(app)
      renderer.reset_counters

      renderer.mouse_move(200.0, grab_y) # +50px
      renderer.render_frame(app)
      result = {renderer.frame_dispositions.size, renderer.primitive_count, renderer.layer_backend_clear_count}
      renderer.mouse_up(200.0, grab_y)

      # The drag really happened: the panel sits 50px right of where it started.
      panel.bounds.x.should eq start_x + 50.0
      result
    end

    painted_1, prims_1, clears_1 = measure.call(1)
    painted_400, prims_400, clears_400 = measure.call(400)

    # O(1) drag: moving the panel moves its cached layer; nothing inside it is repainted, so 399 more
    # buttons cost nothing more on the drag step. (A repaint of the panel's layer repaints every visible
    # button from its cached primitives: no new primitives, but one paint per button.)
    painted_400.should be <= painted_1
    prims_400.should be <= prims_1
    clears_400.should be <= clears_1
  end
end
