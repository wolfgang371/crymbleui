require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/text_input"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"
require "../../src/input/focus_cycler"

# Tests that editing a sticky (header) cell in VirtualMatrix repaints it on the
# sticky layer, not the content layer. This is a regression test for a bug
# where header cell edits were invisible until a full rebuild.

# Reuse the sticky adapter pattern from virtual_matrix_sticky_ghosting_spec.cr
class StickyEditTestAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  @data : Hash({Int32, Int32}, String)

  def initialize(@rows : Int32, @cols : Int32)
    @data = Hash({Int32, Int32}, String).new
  end

  # Sticky: row 0 scrolls out LAST, col 0 scrolls out LAST
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...@rows).to_a + [0], (1...@cols).to_a + [0]}
  end

  def cell_data(row : Int32, col : Int32) : String
    @data[{row, col}]? || "R#{row}C#{col}"
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(
      value: cell_data(row, col),
      mode: CrymbleUI::TextInputMode::QuickEntry
    )
  end

  # For write-back from TextInput widgets
  def cell_write(row : Int32, col : Int32, value : String)
    @data[{row, col}] = value
  end
end

# A sticky-edit matrix, laid out, the matrix focused (cursor {0,0}, the sticky corner cell); `typed` typed into it
# BEFORE its first frame when given (a fresh render of that edit: no frame before it, so no pixel from before it)
private def sticky_edit_app(typed : Char? = nil)
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  matrix = CrymbleUI::VirtualMatrix.new(StickyEditTestAdapter.new(20, 5), id: "sticky_edit")
  app.root_widget = matrix
  app.build_tree
  matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0)), CrymbleUI::Vec2.zero)
  if typed
    CrymbleUI::Widget.focus_manager.focus(matrix)
    CrymbleUI::Widget.focus_manager.handle_text_input(typed)
  else
    renderer.settle_rendering(app)
    CrymbleUI::Widget.focus_manager.focus(matrix)
  end
  renderer.settle_rendering(app)
  {renderer, app, matrix}
end

# The window's pixels over a widget's (unscrolled) rect
private def sticky_edit_pixels(renderer, widget : CrymbleUI::Widget) : Array(UInt32)
  b = widget.absolute_bounds
  renderer.backend.capture_region_pixels(b.x.to_i, b.y.to_i, b.width.to_i, b.height.to_i)
end

describe "VirtualMatrix sticky header cell editing" do
  # The cell sits on the sticky corner layer; its edit must repaint it THERE (the bug: the cell's mark went to the
  # content layer, so the edit stayed invisible until a full rebuild)
  it "typing in a sticky corner cell repaints it on screen (pixels = a fresh render of the edit)" do
    renderer, app, matrix = sticky_edit_app
    matrix.cursor_rc.should eq({0, 0})
    sticky_corner_layer = matrix.content_scroll_view.not_nil!.sticky_corner_layer.not_nil!
    cell_00 = matrix.active_cells[{0, 0}]?.not_nil!
    cell_00.render_layer.should be(sticky_corner_layer) # instrument: the cell is painted on the sticky corner
    before = sticky_edit_pixels(renderer, cell_00)

    CrymbleUI::Widget.focus_manager.handle_text_input('X')
    renderer.settle_rendering(app)

    cell_00.as(CrymbleUI::TextInput).value.should_not eq("R0C0") # instrument: the edit reached the cell
    after = sticky_edit_pixels(renderer, cell_00)
    after.should_not eq(before), "the sticky corner cell's pixels did not change after typing"
    fresh_renderer, _, fresh_matrix = sticky_edit_app('X')
    fresh_cell = fresh_matrix.active_cells[{0, 0}]?.not_nil!
    fresh_cell.as(CrymbleUI::TextInput).value.should eq(cell_00.as(CrymbleUI::TextInput).value) # instrument
    fresh_cell.absolute_bounds.should eq(cell_00.absolute_bounds) # instrument: the same rect
    diff = after.zip(sticky_edit_pixels(fresh_renderer, fresh_cell)).count { |(a, b)| a != b }
    diff.should eq(0), "sticky corner cell: #{diff} px differ from a fresh render of the edit"
  end

  it "sticky header cell pixels change after typing" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new

    adapter = StickyEditTestAdapter.new(20, 5)
    matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "sticky_pixel")

    app.root_widget = matrix
    app.build_tree

    constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
    matrix.layout(constraints, CrymbleUI::Vec2.zero)
    renderer.settle_rendering(app)

    # Focus at {0,0} (sticky corner)
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(matrix)
    renderer.settle_rendering(app)

    # Read pixels from sticky corner layer before edit
    sv = matrix.content_scroll_view.not_nil!
    sticky_corner_layer = sv.sticky_corner_layer.not_nil!
    raw_backend = sticky_corner_layer.backend
    raw_backend.should_not be_nil, "sticky_corner_layer should have a backend after rendering"
    backend = raw_backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)

    before_pixels = [] of CrymbleUI::Color
    cell_00 = matrix.active_cells[{0, 0}].not_nil!
    abs_bounds = cell_00.absolute_bounds
    layer_bounds = sticky_corner_layer.bounds
    # Convert to layer-local coordinates
    local_x_start = abs_bounds.x.to_i - layer_bounds.x.to_i
    local_y_start = abs_bounds.y.to_i - layer_bounds.y.to_i
    local_x_end = local_x_start + [abs_bounds.width.to_i, 40].min
    local_y_end = local_y_start + [abs_bounds.height.to_i, 30].min
    # Sample a grid of pixels across the cell area (layer-local coords)
    (local_y_start...local_y_end).each do |y|
      (local_x_start...local_x_end).each do |x|
        px = backend.get_pixel(x, y)
        before_pixels << px if px
      end
    end

    before_pixels.should_not be_empty, "Should have sampled some pixels before edit"

    # Verify cell value before edit
    cell_00.as(CrymbleUI::TextInput).value.should eq("R0C0")

    # Type a character to change cell content
    fm.handle_text_input('Z')

    # Verify cell value changed
    cell_00.as(CrymbleUI::TextInput).value.should_not eq("R0C0"),
      "TextInput value didn't change after typing"

    renderer.settle_rendering(app)

    # Re-get backend (may have been recreated)
    backend_after = sticky_corner_layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)

    # Read pixels after — they should differ
    after_pixels = [] of CrymbleUI::Color
    (local_y_start...local_y_end).each do |y|
      (local_x_start...local_x_end).each do |x|
        px = backend_after.get_pixel(x, y)
        after_pixels << px if px
      end
    end

    after_pixels.should_not eq(before_pixels),
      "Expected sticky corner cell pixels to change after typing, but they didn't. " \
      "The edit was not visually applied to the sticky layer."
  end
end
