require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# Compound (merged) sticky headers whose constituent columns SHIFT OUT under a
# non-natural scroll order (embrace pivots: content scrolls out before its
# physically-left group header; shifted columns are compacted out of the grid, so
# their raw physical positions are meaningless). The compound's extent must
# exclude shifted-out constituents wherever a frame places it: a frame that
# places the bands and the layout pass (reposition_sticky_cells) must agree, or the
# header JUMPS when the next frame takes the other route. Each claim is read off a
# RENDERED frame (whatever placed the header in it) and pinned against independent
# geometry, then against the layout pass at the same scroll.
#
# Until the bands repaint damage, cv-coherency is BLIND to this class (both sticky
# checkers skip compound cells; cv skips sticky_ layers) - these specs are the
# sole guard.

# Expose the layout pass's sticky placement for direct-seam driving.
class CrymbleUI::VirtualMatrix
  def reposition_sticky_cells_for_spec
    reposition_sticky_cells
  end
end

class ShiftedCompoundAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  property cols : Int32

  def initialize(@rows : Int32, @cols : Int32,
                 @col_order : Array(Int32), @row_order : Array(Int32),
                 @merges : Array(Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))))
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: "#{row},#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    # Filter by the CURRENT counts so a shrink (property setter + invalidate_all!)
    # yields a consistent order; filtering preserves the sticky tail.
    {@row_order.select { |r| r < @rows }, @col_order.select { |c| c < @cols }}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    @merges.each do |tl, br|
      if row >= tl[0] && row <= br[0] && col >= tl[1] && col <= br[1]
        # Clamp to the CURRENT counts (a real adapter derives merges from its
        # structure, so a shrink shrinks them too) — lets the shrink tripwire
        # go BELOW the compound's constituent range.
        return {tl, { {br[0], @rows - 1}.min, {br[1], @cols - 1}.min }}
      end
    end
    { {row, col}, {row, col} }
  end
end

class ShiftedCompoundApp < CrymbleUI::App
  class_property adapter : ShiftedCompoundAdapter?

  def build : CrymbleUI::Widget
    m = CrymbleUI::VirtualMatrix.new(ShiftedCompoundApp.adapter.not_nil!, id: "shifted_grid")
    m.show_rulers = false
    m
  end
end

# File-private (top-level constants collide across spec files in a group compile).
private def col_pitch
  CrymbleUI::VirtualMatrix::GRID_SPACING_BASE.to_i + CrymbleUI::VirtualMatrix::DEFAULT_COLUMN_WIDTH * 20.0
end

private def row_pitch
  CrymbleUI::VirtualMatrix::GRID_SPACING_BASE.to_i + CrymbleUI::VirtualMatrix::DEFAULT_ROW_HEIGHT * 20.0
end

private def gspacing
  CrymbleUI::VirtualMatrix::GRID_SPACING_BASE
end

# Col 4 — the compound's RIGHT-EDGE constituent — scrolls out FIRST while its raw
# physical position is still inside the viewport (the arming order).
private def edge_shift_setup(col_order : Array(Int32))
  ShiftedCompoundApp.adapter = ShiftedCompoundAdapter.new(5, 20,
    col_order, [1, 2, 3, 4, 0], [{ {0, 1}, {0, 4} }])
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 300)
  app = ShiftedCompoundApp.new
  app.build_tree
  renderer.settle_rendering(app)
  matrix = app.find("shifted_grid").as(CrymbleUI::VirtualMatrix)
  constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 300.0))
  {renderer, app, matrix, constraints}
end

private def compound_cell(matrix)
  cell = (1..4).each.compact_map { |c| matrix.active_cells[{0, c}]? }.first?
  cell.should_not be_nil, "compound header cell missing from active_cells"
  cell.not_nil!
end

# A RENDERED frame at the scroll, then the layout pass at the same scroll, on the same warm fixture: returns
# {frame_width, layout_width, frame_x, layout_x}. Instrument: the frame placed the header (its extent changed from
# the unscrolled one), so the frame reading is not the settled layout's.
private def both_passes(renderer, app, matrix, scroll_x : Float64)
  w0 = compound_cell(matrix).bounds.width
  matrix.scroll_offset = CrymbleUI::Vec2.new(scroll_x, 0.0)
  renderer.render_frame(app)
  c = compound_cell(matrix)
  w_frame, x_frame = c.bounds.width, c.bounds.x
  (w_frame != w0).should be_true, "the frame left the header at its unscrolled width #{w0} - nothing placed it"
  matrix.reposition_sticky_cells_for_spec # what a layout pass computes at this scroll
  c = compound_cell(matrix)
  {w_frame, c.bounds.width, x_frame, c.bounds.x}
end

describe "Compound header extent under shifted-out constituents", tags: "slow" do
  # scroll=160 with pitch 103: col 4 is shifted (scroll_rank 0, num_shifted 1)
  # while its raw physical span (412..515 − 160) still lands in the viewport.
  it "a frame and the layout pass agree when an edge constituent has shifted out" do
    renderer, app, matrix, _constraints = edge_shift_setup([4, 1, 2, 3] + (5...20).to_a + [0])
    w_frame, w_layout, x_frame, x_layout = both_passes(renderer, app, matrix, 160.0)
    w_frame.should eq(w_layout),
      "compound width differs between a frame and the layout pass " \
      "(layout #{w_layout} vs frame #{w_frame}) — the header jumps when the next frame re-lays out"
    x_frame.should eq(x_layout)
  end

  it "the compound width excludes the shifted-out constituent (absolute pin)" do
    renderer, app, matrix, _constraints = edge_shift_setup([4, 1, 2, 3] + (5...20).to_a + [0])
    s = 160.0
    # Included: cols 2,3 (col 1 fully behind the boundary, col 4 shifted out).
    # Extent = right edge of col 3 (4*col_pitch − s) minus the pin (col_pitch) minus spacing.
    expected = 4.0 * col_pitch - s - col_pitch - gspacing # 146.0
    w_frame, w_layout, _x, _x2 = both_passes(renderer, app, matrix, s)
    w_frame.should eq(expected)
    w_layout.should eq(expected)
  end

  # scroll=240: only col 3 remains visible (cols 1,2 behind the boundary, col 4
  # shifted out) → the single-col disposition: UNCLAMPED at its content position,
  # regular cell size. Pinned against independent geometry — never against the
  # other pass — so this stays discriminating with one pass.
  it "single remaining constituent: absolute position and extent (a frame and the layout pass)" do
    renderer, app, matrix, _constraints = edge_shift_setup([4, 1, 2, 3] + (5...20).to_a + [0])
    s = 240.0
    expected_x = 3.0 * col_pitch - s # cum[3] − s = 69
    expected_w = col_pitch - gspacing      # 100
    w_frame, w_layout, x_frame, x_layout = both_passes(renderer, app, matrix, s)
    x_frame.should eq(expected_x)
    w_frame.should eq(expected_w)
    x_layout.should eq(expected_x)
    w_layout.should eq(expected_w)
  end

  it "natural order: a frame and the layout pass give the physically-clipped width (equivalence lock)" do
    renderer, app, matrix, _constraints = edge_shift_setup((1...20).to_a + [0])
    s = 160.0
    # Col 1 is both shifted AND physically behind the boundary (natural order:
    # the two notions coincide) — included: cols 2,3,4.
    expected = 5.0 * col_pitch - s - col_pitch - gspacing # 249.0
    w_frame, w_layout, _x, _x2 = both_passes(renderer, app, matrix, s)
    w_frame.should eq(expected)
    w_layout.should eq(expected)
  end

  # The frame after the scroll, then a frame that re-lays the grid out (a layout mark, as a resize or a rebuild
  # gives): the header stays where the first frame put it.
  it "a frame leaves the header where a re-laid-out frame puts it (no flip jump)" do
    renderer, app, matrix, _constraints = edge_shift_setup([4, 1, 2, 3] + (5...20).to_a + [0])
    w0 = compound_cell(matrix).bounds.width
    matrix.scroll_offset = CrymbleUI::Vec2.new(160.0, 0.0)
    renderer.render_frame(app) # the scroll's frame
    w_frame = compound_cell(matrix).bounds.width
    (w_frame != w0).should be_true # instrument: the frame placed the header (it left its unscrolled width)
    layouts = renderer.layout_count
    matrix.mark_needs_layout
    renderer.render_frame(app) # a re-laid-out frame
    (renderer.layout_count > layouts).should be_true # instrument: that frame laid out
    w_relaid = compound_cell(matrix).bounds.width
    w_frame.should eq(w_relaid),
      "header width flips between frames (the scroll's #{w_frame} vs a re-laid-out #{w_relaid})"
  end

  # Seam tripwire for the guards-dropped-by-proof decision: the proof rests on
  # flush_invalidate_all clearing size caches + active cells + forcing the full
  # rebuild TOGETHER. If a future edit splits that atomicity, this fails loudly
  # instead of becoming a release Heisenbug. Whatever places the bands in the
  # frame after the shrink reads post-shrink data only.
  it "announced column shrink with warm bands does not raise in the next frame" do
    renderer, app, matrix, _constraints = edge_shift_setup((1...20).to_a + [0])
    adapter = ShiftedCompoundApp.adapter.not_nil!
    (1..4).count { |c| matrix.active_cells[{0, c}]? }.should be > 0 # instrument: the compound header is shown
    # Shrink BELOW the compound's constituent range (cols 1..4 → clamped to 1..2)
    # so the compound path itself indexes post-shrink data.
    adapter.cols = 3
    adapter.invalidate_all!
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    renderer.render_frame(app) # must not raise IndexError (a frame exception fails the example too)
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq(swallowed)
    matrix.active_cells.should_not be_empty
    matrix.active_cells.keys.all? { |(_r, c)| c < 3 }.should be_true # the frame placed post-shrink cells only
  end

  it "Y axis (sticky-col compound): a frame and the layout pass agree on height (equivalence lock)" do
    ShiftedCompoundApp.adapter = ShiftedCompoundAdapter.new(20, 5,
      (1...5).to_a + [0], (1...20).to_a + [0], [{ {1, 0}, {4, 0} }])
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 300)
    app = ShiftedCompoundApp.new
    app.build_tree
    renderer.settle_rendering(app)
    matrix = app.find("shifted_grid").as(CrymbleUI::VirtualMatrix)

    s = 40.0
    first = ->{ (1..4).each.compact_map { |r| matrix.active_cells[{r, 0}]? }.first?.should_not(be_nil).not_nil! }
    h0 = first.call.bounds.height
    matrix.scroll_offset = CrymbleUI::Vec2.new(0.0, s)
    renderer.render_frame(app)
    h_frame = first.call.bounds.height
    (h_frame != h0).should be_true # instrument: the frame placed the header (it left its unscrolled height)
    matrix.reposition_sticky_cells_for_spec # what a layout pass computes at this scroll
    h_layout = first.call.bounds.height

    # Rows 2..4 visible below the sticky row (row 1 clipped behind it):
    # extent = bottom of row 4 (5*row_pitch − s) minus the pin (row_pitch) minus spacing.
    expected = 5.0 * row_pitch - s - row_pitch - gspacing # 49.0
    h_frame.should eq(expected)
    h_layout.should eq(expected)
  end
end
