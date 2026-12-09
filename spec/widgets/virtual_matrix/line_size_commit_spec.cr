require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# A matrix's layout places its cells by the line sizes committed: a host's row_height / col_width write commits, and
# re-lays out the matrix alone (nothing above it - its size does not move); a fill grid's resize drag sizes are in flight -
# its moves are served by the frame's flush, its press lays nothing out - until its release commits them

private def lsc_setup
  renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
  app = TestApp.new
  window = CrymbleUI::Window.new("lsc", 600, 400)
  matrix = CrymbleUI::VirtualMatrix.new(20, 6)
  window.add_child(matrix)
  app.root_widget = window
  renderer.settle_rendering(app)
  {renderer, app, window, matrix}
end

describe "a matrix's committed line sizes" do
  it "re-lay out the matrix alone on a host's col_width write" do
    renderer, app, window, matrix = lsc_setup
    serial = matrix.@layout_serial
    roots = CrymbleUI::Widget::Counters.layout_count
    window_serial = window.@layout_serial
    matrix.col_width(0, matrix.get_col_width(0) * 2.0)
    renderer.settle_rendering(app)
    matrix.@layout_serial.should_not eq(serial) # the matrix re-laid out
    (CrymbleUI::Widget::Counters.layout_count - roots).should eq(0)
    window.@layout_serial.should eq(window_serial)
  end

  it "lay nothing out for a resize press" do
    renderer, app, window, matrix = lsc_setup
    serial = matrix.@layout_serial
    cell = matrix.active_cells[{1, 0}].absolute_bounds
    edge = cell.x + cell.width
    app.handle_mouse_down(CrymbleUI::Vec2.new(edge, matrix.absolute_bounds.y + 8.0))
    renderer.render_frame(app)
    matrix.resize_axis.should eq(CrymbleUI::VirtualMatrix::ResizeAxis::Col) # the instrument: the press is on the edge
    matrix.@layout_serial.should eq(serial)
    app.handle_mouse_up(CrymbleUI::Vec2.new(edge, matrix.absolute_bounds.y + 8.0))
  end
end
