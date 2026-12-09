require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# A matrix's gestures write their state plainly: what no layout of the matrix places by (the cursor - clamped where
# it is read - and a resize gesture's start) tells no layout, so a press, a cursor key or a cursor named by the host
# lays nothing out; what its layout does place by (a resize in progress) re-lays the matrix out once, through its
# own layout

private def gs_matrix
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  matrix = CrymbleUI::VirtualMatrix.new(50, 10)
  app.root_widget = matrix
  renderer.settle_rendering(app)
  {renderer, app, matrix}
end

describe "a matrix's gesture state" do
  it "is read by no layout of the matrix for its cursor" do
    _, _, matrix = gs_matrix
    matrix.@cursor_rc.read_by?(matrix, true).should be_false
  end

  it "shows a cursor the host names past the grid on its last cell at once" do
    _, _, matrix = gs_matrix
    matrix.set_cursor(500, 30)
    matrix.cursor_rc.should eq({49, 9})
  end

  it "lays nothing out for a cursor key or a cell click" do
    renderer, app, matrix = gs_matrix
    CrymbleUI::Widget.focus_manager?.not_nil!.focus(matrix)
    renderer.settle_rendering(app)
    layouts = CrymbleUI::Widget::Counters.full_layouts
    matrix.on_key_down(SF::Keyboard::Key::Down, false, false)
    renderer.settle_rendering(app)
    matrix.cursor_rc.should eq({1, 0}) # the instrument: the key moved the cursor
    point = matrix.absolute_bounds.position + CrymbleUI::Vec2.new(120.0, 80.0)
    matrix.on_mouse_down(point)
    matrix.on_mouse_up(point)
    renderer.settle_rendering(app)
    matrix.cursor_rc.should_not eq({1, 0}) # the instrument: the click moved it
    (CrymbleUI::Widget::Counters.full_layouts - layouts).should eq(0)
  end
end
