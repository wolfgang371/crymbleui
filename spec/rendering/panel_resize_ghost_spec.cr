require "../spec_helper"
require "../../src/testing/test_renderer"

# Tests for panel resize performance and correctness
#
# PERFORMANCE PRINCIPLE: ONLY render newly visible areas, never full panel re-renders
# - Small resize (within 20% buffer): Backend unchanged, render new strip only
# - Large resize (beyond 20% buffer): Backend recreated, but STILL only render new strip
#   (copy old pixels to new backend, then render newly visible area)
# - After resize ends (mouse_up): Screen should be CLEAN (no continuous re-renders)
#
# CORRECTNESS: No ghost rectangles from old panel borders
#
# Texture buffer: Layer backend is 20% over-allocated to avoid frequent recreation

# The border of a WindowPanel is drawn fresh onto the WINDOW each frame (LayerRenderer#chrome_border_of), never cached
# in its layer, so a resize leaves no ghost of the old edge. Asserted on what the window shows: after the drag, the old
# last column (or row) of the panel - the body, its inner part - equals the same pixels of a panel BUILT at the new
# size and rendered.
private def prg_assert_no_ghost(renderer, panel : CrymbleUI::WindowPanel, column : Int32? = nil, row : Int32? = nil) : Nil
  x, y, w, h = panel.x, panel.y, panel.width, panel.height
  fresh_renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  fresh_app = TestApp.new
  window = CrymbleUI::Window.new("Test", 800, 600)
  fresh = CrymbleUI::WindowPanel.new("Panel", x, y, w, h)
  fresh.add_child(CrymbleUI::Button.new("Button"))
  window.add_child(fresh)
  fresh_app.root_widget = window
  fresh_renderer.settle_rendering(fresh_app)

  border = panel.border_color
  border.should_not eq(panel.background_color) # instrument: a border pixel can be told from the body
  points = [] of {Int32, Int32}
  if c = column
    # the new last column is the border (the instrument: the sample can see one)
    fresh_renderer.backend.get_pixel((x + w - 1).to_i, (y + h / 2).to_i).should eq(border)
    ((y + 1).to_i...(y + h - 1).to_i).each { |py| points << {c, py} }
  elsif r = row
    fresh_renderer.backend.get_pixel((x + w / 2).to_i, (y + h - 1).to_i).should eq(border)
    ((x + 1).to_i...(x + w - 1).to_i).each { |px| points << {px, r} }
  end
  points.size.should be > 100 # instrument: the old edge spans the body
  ghost = points.select { |(px, py)| renderer.backend.get_pixel(px, py) != fresh_renderer.backend.get_pixel(px, py) }
  ghost.should be_empty, "#{ghost.size} of #{points.size} px of the old edge differ from a fresh panel (first: #{ghost.first?})"
end

describe "Panel Resize Ghost Rectangles" do
  it "small resize within texture buffer (< 20%) - no full re-renders during drag" do
    # Test WITHIN buffer: 200px + 10px = 5% growth
    # Backend NOT recreated, render only the 10px newly visible strip
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Small extend: 10px on 200px = 5% growth (well within 20% buffer)
    panel_right_edge = 100.0 + 200.0 - 1.0 # the panel's last column: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(panel_right_edge, 150.0)
    renderer.render_frame(app)

    # Reset counters before drag
    renderer.reset_counters

    # Drag - should NOT trigger full re-renders
    renderer.mouse_move(panel_right_edge + 10.0, 150.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # Check immediately - panel chrome may update (few primitives OK), but no full layer clear
    renderer.layer_backend_clear_count.should eq 0  # No full layer re-render
    renderer.primitive_count.should be < 20  # Panel chrome only, not all children
  end

  it "large resize beyond texture buffer (> 20%) - no full re-renders during drag" do
    # Test BEYOND buffer: 200px + 50px = 25% growth
    # Backend IS recreated, but should STILL only render the 50px newly visible strip
    # (NOT full panel re-render - copy old pixels, render new strip only)
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Large extend: 50px on 200px = 25% growth (exceeds 20% buffer)
    panel_right_edge = 100.0 + 200.0 - 1.0 # the panel's last column: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(panel_right_edge, 150.0)
    renderer.render_frame(app)

    # Reset counters before drag
    renderer.reset_counters

    # Drag - should NOT trigger full re-renders (even though backend recreated)
    renderer.mouse_move(panel_right_edge + 50.0, 150.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # Check immediately - panel chrome may update (few primitives OK), but no full layer clear
    renderer.layer_backend_clear_count.should eq 0  # No full layer re-render
    renderer.primitive_count.should be < 20  # Panel chrome only, not all children
  end

  it "extending panel height - no full re-renders during drag" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Extend panel height by dragging bottom edge down
    panel_bottom_edge = 100.0 + 150.0 - 1.0 # the panel's last row: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(150.0, panel_bottom_edge)
    renderer.render_frame(app)

    # Reset counters before drag
    renderer.reset_counters

    # Drag - should NOT trigger full re-renders
    renderer.mouse_move(150.0, panel_bottom_edge + 50.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # Check immediately - panel chrome may update (few primitives OK), but no full layer clear
    renderer.layer_backend_clear_count.should eq 0  # No full layer re-render
    renderer.primitive_count.should be < 20  # Panel chrome only, not all children
  end

  it "shrinking panel width - no full re-renders during drag" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 300.0, 150.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Shrink panel by dragging right edge to the left
    panel_right_edge = 100.0 + 300.0 - 1.0 # the panel's last column: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(panel_right_edge, 150.0)
    renderer.render_frame(app)

    # Reset counters before drag
    renderer.reset_counters

    # Drag - should NOT trigger full re-renders
    renderer.mouse_move(panel_right_edge - 100.0, 150.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # Check immediately - panel chrome may update (few primitives OK), but no full layer clear
    renderer.layer_backend_clear_count.should eq 0  # No full layer re-render
    renderer.primitive_count.should be < 20  # Panel chrome only, not all children
  end

  it "shrinking panel height - no full re-renders during drag" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 250.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Shrink panel by dragging bottom edge up
    panel_bottom_edge = 100.0 + 250.0 - 1.0 # the panel's last row: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(150.0, panel_bottom_edge)
    renderer.render_frame(app)

    # Reset counters before drag
    renderer.reset_counters

    # Drag - should NOT trigger full re-renders
    renderer.mouse_move(150.0, panel_bottom_edge - 100.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # Check immediately - panel chrome may update (few primitives OK), but no full layer clear
    renderer.layer_backend_clear_count.should eq 0  # No full layer re-render
    renderer.primitive_count.should be < 20  # Panel chrome only, not all children
  end

  it "no ghost border pixels after extending panel width (pixel test)" do
    # CORRECTNESS: Verify old border pixels are cleared when panel grows
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render at 200px width
    renderer.render_frame(app)

    # Extend panel width: 200px -> 250px (25% growth, exceeds buffer)
    panel_right_edge = 100.0 + 200.0 - 1.0 # the panel's last column: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(panel_right_edge, 150.0)
    renderer.render_frame(app)

    renderer.mouse_move(panel_right_edge + 50.0, 150.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # The old last column shows what a panel built at the new size shows there - not the border it had
    prg_assert_no_ghost(renderer, panel, column: 299)
  end

  it "no ghost border pixels after extending panel height (pixel test)" do
    # CORRECTNESS: Verify old border pixels are cleared when panel grows vertically
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
    button = CrymbleUI::Button.new("Button")
    panel.add_child(button)
    window.add_child(panel)
    app.root_widget = window

    # Initial render at 150px height
    renderer.render_frame(app)

    # Extend panel height: 150px -> 200px
    panel_bottom_edge = 100.0 + 150.0 - 1.0 # the panel's last row: it paints 100 .. 100 + size - 1
    size_before = {panel.width, panel.height}
    renderer.mouse_down(150.0, panel_bottom_edge)
    renderer.render_frame(app)

    renderer.mouse_move(150.0, panel_bottom_edge + 50.0)
    renderer.render_frame(app)
    ({panel.width, panel.height} != size_before).should be_true # instrument: the drag resized

    # The old last row shows what a panel built at the new size shows there - not the border it had
    prg_assert_no_ghost(renderer, panel, row: 249)
  end
end
