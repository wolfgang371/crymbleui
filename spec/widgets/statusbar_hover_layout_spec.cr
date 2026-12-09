require "../spec_helper"
require "../../src/testing/test_renderer"

# A hover that names what is under the pointer in the status bar - the wiring StatusBar's docs show - re-lays out only
# what the bar's size change affects: a text of the same height (one line, as every hover text is) repaints the bar
# and lays out nothing; a text with another line count changes the bar's height, and the window's panels move.
private class HoverStatusApp < CrymbleUI::App
  getter status = CrymbleUI::StatusBar.new("Ready", id: "sbh_status")

  def build : CrymbleUI::Widget
    on_hover_change { status.text = hovered_widget.try(&.user_data[:hover_text]?) || "Ready" }
    win = CrymbleUI::Window.new("hover", 800, 600)
    win.add_child(status)
    panel = CrymbleUI::WindowPanel.new("Panel", x: 50.0, y: 50.0, width: 300.0, height: 200.0, id: "sbh_panel")
    column = CrymbleUI::VStack.new(spacing: 4.0)
    {"sbh_a" => "Column A", "sbh_b" => "Column B", "sbh_two" => "two\nlines"}.each do |id, hover_text|
      column.add_child(CrymbleUI::Button.new(id, id: id).tap { |b| b.user_data[:hover_text] = hover_text })
    end
    panel.add_child(column)
    win.add_child(panel)
    win
  end
end

private def sbh_center(app : CrymbleUI::App, id : String) : {Float64, Float64}
  b = app.find(id).not_nil!.absolute_bounds
  {b.x + b.width / 2, b.y + b.height / 2}
end

# The layout work of moving the pointer onto `id` and drawing the frame: {root layouts, full layouts, measures}
private def sbh_hover(app : CrymbleUI::App, renderer, id : String) : {Int32, Int32, Int32}
  layouts = CrymbleUI::Widget::Counters.layout_count
  full = CrymbleUI::Widget::Counters.full_layouts
  measures = CrymbleUI::Widget::Counters.measure_count
  x, y = sbh_center(app, id)
  renderer.mouse_move(x, y)
  renderer.render_frame(app)
  {CrymbleUI::Widget::Counters.layout_count - layouts, CrymbleUI::Widget::Counters.full_layouts - full, CrymbleUI::Widget::Counters.measure_count - measures}
end

describe "a hover that changes the status text" do
  it "lays out nothing when the text keeps the bar's height" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = HoverStatusApp.new
    app.build_tree
    renderer.settle_rendering(app)
    sbh_hover(app, renderer, "sbh_a")
    app.status.text.should eq("Column A") # the instrument: the wiring names what is under the pointer
    height = app.status.bounds.height

    sbh_hover(app, renderer, "sbh_b").should eq({0, 0, 0})
    app.status.text.should eq("Column B")
    app.status.bounds.height.should eq(height)
  end

  it "re-lays the window out when the text changes the bar's height (a GUARD)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = HoverStatusApp.new
    app.build_tree
    renderer.settle_rendering(app)
    sbh_hover(app, renderer, "sbh_a")
    one_line = app.status.bounds.height
    window = app.root.as(CrymbleUI::Window)
    area_bottom = window.panel_area_bounds.bottom

    sbh_hover(app, renderer, "sbh_two")
    app.status.text.should eq("two\nlines")
    app.status.bounds.height.should be > one_line
    measured = app.status.measure(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))).height
    app.status.bounds.height.should eq(CrymbleUI::Layout.on_grid(measured)) # on the layout grid, as its bounds are
    window.panel_area_bounds.bottom.should eq(area_bottom - (app.status.bounds.height - one_line))

    sbh_hover(app, renderer, "sbh_b") # and back to one line
    app.status.bounds.height.should eq(one_line)
    window.panel_area_bounds.bottom.should eq(area_bottom)
  end
end
