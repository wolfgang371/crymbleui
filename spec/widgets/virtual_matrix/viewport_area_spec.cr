require "../../spec_helper"
require "./snap_to_cursor_spec"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# THE MATRIX'S VIEWPORT IS ITS CELLS' AREA - the box less the bars' room, what its content layer spans - and an empty
# one serves nothing: each reader of the viewport's size, pinned where no other spec pins it.

describe "VirtualMatrix viewport (the cells' area)" do
  # flush_scroll: "An empty viewport keeps it for when it has a size"
  it "keeps a scroll written while its area is empty pending, and serves it once the area has a size" do
    matrix = CrymbleUI::VirtualMatrix.new(rows: 50, cols: 10, id: "empty_area")
    app = TestApp.new
    app.root_widget = matrix
    app.build_tree
    matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(0.0, 0.0)), CrymbleUI::Vec2.zero)

    matrix.content_scroll_view.not_nil!.scroll_offset = CrymbleUI::Vec2.new(0.0, 40.0) # the view's own write (a thumb's)
    matrix.input_flush_pending?.should be_true
    matrix.flush_before_input
    matrix.input_flush_pending?.should be_true # kept: there is nothing to serve it into

    matrix.mark_needs_layout
    matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0)), CrymbleUI::Vec2.zero)
    matrix.flush_before_input
    matrix.input_flush_pending?.should be_false
    matrix.active_cells.should_not be_empty
  end

  # snap_to_caret: the caret is followed to the bottom of the cells' area - above the horizontal bar, not under it
  it "follows the caret down to the bottom of the cells' area, above a horizontal scrollbar" do
    renderer = CrymbleUI::Testing::TestRenderer.new(200, 300)
    adapter = TallEditableAdapter.new(20, 5)
    matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "caret_above_bar")
    app = TestApp.new
    app.root_widget = matrix
    app.build_tree
    matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(200.0, 300.0)), CrymbleUI::Vec2.zero)
    renderer.settle_rendering(app)
    matrix.auto_size = true
    renderer.settle_rendering(app)

    area = matrix.content_layer.not_nil!.bounds
    area.height.should be < matrix.bounds.height # instrument: a horizontal bar takes the bottom strip
    matrix.set_cursor_from_cell({3, 1})
    matrix.snap_to_cursor
    matrix.on_key_down(SF::Keyboard::Key::Enter, false, false) # the caret opens at the value's END
    matrix.cursor_cell_draws_edit_caret?.should be_true

    cell = matrix.active_cells[{3, 1}].as(CrymbleUI::TextInput)
    caret = cell.caret_rect.not_nil!
    caret_bottom = cell.viewport_bounds.y + caret.y + caret.height
    caret_bottom.should be <= area.y + area.height + 0.5      # visible: not under the bar
    caret_bottom.should be >= area.y + area.height - caret.height # followed to the area's bottom edge
  end
end
