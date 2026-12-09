require "../spec_helper"
require "../../src/testing/test_renderer"

# Performance test: VStack should not measure children twice per layout
# Bug: When VStack has no Expanded children, Pass 1 still measures all children
# This doubles the measure calls and causes lag during panel resize
describe "VStack measure count optimization" do
  it "non-Expanded VStack only measures children once per layout" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new

    window = CrymbleUI::Window.new("Test", 400, 300)

    # Create VStack with 20 buttons (like stress_panel_demo)
    vstack = CrymbleUI::VStack.new
    20.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
    window.add_child(vstack)

    app.root_widget = window

    # Initial render to establish state
    renderer.render_frame(app)

    # Reset measure counter
    CrymbleUI::Widget::Counters.measure_count = 0

    # Trigger layout (simulates panel resize)
    # This calls VStack.perform_layout which should measure each child once
    vstack.mark_needs_layout
    renderer.render_frame(app)

    # Get measure count
    measure_count = CrymbleUI::Widget::Counters.measure_count

    # Debug output
    # puts "Measure count for 20 buttons: #{measure_count}"

    # Expected: 20 measures — ONE per button, in VStack.measure. perform_layout no longer
    # re-measures: it advances its cursor by each child's post-layout bounds (the child's actual
    # extent, which a fresh measure can contradict when the child skipped its layout).
    # Bug was: ~60 measures (VStack.measure + Pass 1 + Pass 2); then ~40 (2 per child).
    measure_count.should be <= 25 # 20 expected (1 per child), small headroom
  end

  it "Expanded VStack uses two-pass layout (acceptable overhead)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new

    window = CrymbleUI::Window.new("Test", 400, 300)

    # Create VStack with Expanded child containing buttons
    vstack = CrymbleUI::VStack.new
    5.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }

    # Add Expanded with a button inside
    expanded = CrymbleUI::Expanded.new
    expanded.add_child(CrymbleUI::Button.new("Expanded Button") { })
    vstack.add_child(expanded)

    window.add_child(vstack)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Reset and measure
    CrymbleUI::Widget::Counters.measure_count = 0
    vstack.mark_needs_layout
    renderer.render_frame(app)

    # With Expanded, two-pass layout is expected and acceptable - at most the 5 fixed buttons in Pass 1 AND Pass 2 plus
    # the Expanded button. Nothing under the buttons changed: each answers from its held answer (no measure at all)
    measure_count = CrymbleUI::Widget::Counters.measure_count
    measure_count.should be <= 11
  end
end
