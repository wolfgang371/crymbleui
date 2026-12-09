require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# Adapter that returns TestVisibleCell widgets for pixel-level testing.
class VisibleCellTestAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def initialize(@rows : Int32, @cols : Int32)
  end

  def row_count : Int32
    @rows
  end

  def col_count : Int32
    @cols
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    TestVisibleCell.new("#{row},#{col}")
  end
end

# Regression test for black rows appearing after scroll in VirtualMatrix.
# Bug: After scrolling down, unrendered rows appear at the bottom of the
# visible area where newly scrolled-in cells should be.
#
# In SFML these appear as black rows. In the headless TestRenderBackend they
# appear as rows of the content layer's background (no cell ink) —
# meaning the cells were not rendered into those positions.
#
# This test verifies USER-VISIBLE behavior by sampling pixels from the
# composited window buffer after scrolling. It detects contiguous bands of
# rows without cell ink wider than GRID_SPACING (3px), which indicates
# rendering gaps rather than normal cell spacing.

# A row of the content layer's shown span is INKED when a sample hits a cell's fill (TestVisibleCell paints 45,50,55
# over its whole bounds); the longest run of un-inked rows is the gap. Only the grid spacing (3 px) may separate inked
# rows - a wider run is rows the scroll left unrendered (black in SFML). Samples stay inside the cells' shown span -
# the content layer's, less the rulers (layers of their own over it) and the scrollbars: those are ink of their own,
# which made the old scan's x = 10 column (the row ruler) count every row as inked.
private BR_CELL_FILL    = CrymbleUI::Color.new(45, 50, 55, 255)
private BR_MAX_GRID_GAP = 3

private def br_assert_no_gap(renderer, matrix : CrymbleUI::VirtualMatrix, label : String) : Nil
  matrix.scroll_offset.y.should be > 0.0 # instrument: the wheel scrolled
  CrymbleUI::Theme.current.grid_content_background.should_not eq(BR_CELL_FILL) # instrument: a gap can be told from a cell
  window = renderer.backend.as(CrymbleUI::Testing::TestRenderBackend)
  shown = matrix.content_layer.not_nil!.bounds
  abs = matrix.absolute_bounds
  bar = CrymbleUI::ScrollView::SCROLLBAR_WIDTH
  x0 = (shown.x + matrix.ruler_col_width_pixels).ceil.to_i
  y0 = (shown.y + matrix.ruler_row_height_pixels).ceil.to_i
  x1 = {shown.x + shown.width, abs.x + abs.width - bar}.min.floor.to_i
  y1 = {shown.y + shown.height, abs.y + abs.height - bar}.min.floor.to_i
  rows = (y0...y1).to_a
  rows.size.should be > 100 # instrument: the shown span has rows to scan
  inked = 0
  gap = run = 0
  rows.each do |y|
    if (x0...x1).step(7).any? { |x| window.get_pixel(x, y) == BR_CELL_FILL }
      inked += 1
      run = 0
    else
      run += 1
      gap = {gap, run}.max
    end
  end
  gap.should be <= BR_MAX_GRID_GAP,
    "Found #{gap}px contiguous band without cell ink #{label} (max grid spacing is #{BR_MAX_GRID_GAP}px) - rows left unrendered"
  inked.should be > rows.size // 2 # instrument (coverage): most shown rows carry cell ink (measured 231 of 264)
end

describe "VirtualMatrix black rows after scroll" do
  # NOTE: Tests previously used raw Text widgets, which are invisible to the pixel
  # scanner (TestRenderBackend skips DrawText, and Text emits no fill_rect).
  # TestVisibleCell emits fill_rect(45,50,55) over its whole bounds — distinguishable
  # from the content layer's background (asserted in br_assert_no_gap).
  it "no rendering gaps after scrolling down" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new

    # 100-row matrix — enough to scroll significantly
    adapter = VisibleCellTestAdapter.new(100, 8)
    matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "black_rows_test")

    app.root_widget = matrix
    app.build_tree

    constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
    matrix.layout(constraints, CrymbleUI::Vec2.zero)
    renderer.settle_rendering(app)

    # Scroll down incrementally using on_mouse_wheel (exercises full scroll path)
    # Each step scrolls ~60px (delta.y=-2.0, SCROLL_SPEED=30)
    center = CrymbleUI::Vec2.new(200.0, 150.0)
    5.times do
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -2.0), center)
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)
    end

    br_assert_no_gap(renderer, matrix, "after scroll")
  end

  it "no rendering gaps after large scroll past cache extent" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new

    adapter = VisibleCellTestAdapter.new(1000, 8)
    matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "black_rows_large")

    app.root_widget = matrix
    app.build_tree

    constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
    matrix.layout(constraints, CrymbleUI::Vec2.zero)
    renderer.settle_rendering(app)

    # Scroll down significantly — past the viewport cache extent (100px)
    # to trigger buffer recenter
    center = CrymbleUI::Vec2.new(200.0, 150.0)
    15.times do
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -2.0), center)
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)
    end

    br_assert_no_gap(renderer, matrix, "after large scroll")
  end

  it "no rendering gaps with small scroll steps (SFML-realistic delta=-1.0)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TestApp.new

    adapter = VisibleCellTestAdapter.new(100, 8)
    matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "black_rows_sfml")

    app.root_widget = matrix
    app.build_tree

    constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
    matrix.layout(constraints, CrymbleUI::Vec2.zero)
    renderer.settle_rendering(app)

    # SFML mouse wheel sends delta.y=-1.0 (not -2.0) → 30px per step
    # With threshold=50px, each step is below threshold.
    # Bug: early-exit resets baseline, so full update never triggers.
    center = CrymbleUI::Vec2.new(200.0, 150.0)
    10.times do
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)
    end

    br_assert_no_gap(renderer, matrix, "with small scroll steps")
  end
end
