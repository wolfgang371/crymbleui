require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# Test adapter with configurable scroll_order for sticky positioning tests
class StickyPositioningAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  @col_scroll_order : Array(Int32)
  @row_scroll_order : Array(Int32)

  def initialize(@rows : Int32, @cols : Int32,
                 col_scroll_order : Array(Int32)? = nil,
                 row_scroll_order : Array(Int32)? = nil)
    @col_scroll_order = col_scroll_order || (0...@cols).to_a
    @row_scroll_order = row_scroll_order || (0...@rows).to_a
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {@row_scroll_order, @col_scroll_order}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("#{row},#{col}")
  end

  # No sticky_row_count / sticky_col_count overrides!
  # Stickiness derived from scroll_order.
end

# Column 1 paints red, column 2 blue, every other column green.
class StickyPosColorAdapter < StickyPositioningAdapter
  COL1  = CrymbleUI::Color.new(220_u8, 0_u8, 0_u8, 255_u8)
  COL2  = CrymbleUI::Color.new(0_u8, 0_u8, 220_u8, 255_u8)
  OTHER = CrymbleUI::Color.new(0_u8, 200_u8, 0_u8, 255_u8)

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    SolidColorCell.new(col == 1 ? COL1 : (col == 2 ? COL2 : OTHER))
  end
end

# Helper to set up a matrix with adapter and layout it
private def setup_sticky_matrix(adapter, viewport_width = 400.0, viewport_height = 300.0)
  matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "sticky_pos_test")

  app = TestApp.new
  app.root_widget = matrix
  app.build_tree

  constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(viewport_width, viewport_height))
  matrix.layout(constraints, CrymbleUI::Vec2.zero)
  matrix
end

describe CrymbleUI::VirtualMatrix do
  describe "StickyMath-based Cell Positioning" do
    it "positions cells identically to legacy behavior for sequential scroll_order" do
      # Sequential scroll_order should produce identical positions to (0...col).sum
      adapter = StickyPositioningAdapter.new(10, 10)
      matrix = setup_sticky_matrix(adapter)

      # Check that cells are positioned correctly
      # Cell (0,0) should be at ruler offset (rulers are on by default)
      ruler_x = matrix.ruler_col_width_pixels
      ruler_y = matrix.ruler_row_height_pixels
      if cell = matrix.active_cells[{0, 0}]?
        cell.bounds.x.should eq(ruler_x)
        cell.bounds.y.should eq(ruler_y)
      else
        fail "Cell (0,0) not found"
      end

      # Cell (0,1) should be at ruler_offset + col_width_pixels(0)
      if cell = matrix.active_cells[{0, 1}]?
        expected_x = ruler_x + matrix.get_col_width(0) * 20.0 + CrymbleUI::VirtualMatrix::GRID_SPACING_BASE.to_i
        cell.bounds.x.should eq(expected_x)
      end

      # Cell (1,0) should be at ruler_offset + row_height_pixels(0)
      if cell = matrix.active_cells[{1, 0}]?
        expected_y = ruler_y + matrix.get_row_height(0) * 20.0 + CrymbleUI::VirtualMatrix::GRID_SPACING_BASE.to_i
        cell.bounds.y.should eq(expected_y)
      end
    end

    it "positions cells using StickyMath output with non-sequential scroll_order" do
      # scroll_order [2,3,4,1,0] means col 2 scrolls out first, col 0 last (sticky-like)
      adapter = StickyPositioningAdapter.new(5, 5,
        col_scroll_order: [2, 3, 4, 1, 0])
      matrix = setup_sticky_matrix(adapter, 600.0, 300.0)

      # At scroll_offset=0, all cols visible, positions should be same as sequential
      # because offset=0 and positions accumulate from index 0.
      # Col 0 is sticky (last in scroll_order), so new_x = true_x = ruler_col_width_pixels + 0
      # ruler_col_width_pixels = RULER_COL_WIDTH * frame_height = 2.0 * 20.0 = 40.0
      if cell_00 = matrix.active_cells[{0, 0}]?
        expected_ruler_x = CrymbleUI::VirtualMatrix::RULER_COL_WIDTH * 20.0
        cell_00.bounds.x.should eq(expected_ruler_x)
      end

      # Now scroll to shift col 2 out (first in scroll_order)
      col_w = (CrymbleUI::VirtualMatrix::GRID_SPACING_BASE.to_i + CrymbleUI::VirtualMatrix::DEFAULT_COLUMN_WIDTH * 20.0)
      scroll_x = col_w + 5.0  # Scroll past one column width

      matrix.scroll_offset = CrymbleUI::Vec2.new(scroll_x, 0.0)
      # Re-layout to pick up scroll
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(600.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      # Col 2 should be shifted out (first in scroll_order)
      # Remaining cols: 0, 1, 3, 4 should have positions based on StickyMath
      # The key: col 0 (last in scroll_order, sticky-like) should still be visible
      visible = matrix.visible_cell_indices
      visible[:cols].should contain(0)  # Col 0 is last to scroll out, should be visible
      visible[:cols].should contain(1)  # Col 1 is second-to-last
    end

    it "sticky col position is correct regardless of scroll_x" do
      # Col 0 is sticky (last in scroll_order)
      adapter = StickyPositioningAdapter.new(5, 5,
        col_scroll_order: [2, 3, 4, 1, 0])
      matrix = setup_sticky_matrix(adapter, 600.0, 300.0)

      # Cell (0,0) should exist at ruler_col_width_pixels initially (col 0 is sticky, new_x = true_x)
      # ruler_col_width_pixels = RULER_COL_WIDTH * frame_height = 2.0 * 20.0 = 40.0
      if cell = matrix.active_cells[{0, 0}]?
        expected_ruler_x = CrymbleUI::VirtualMatrix::RULER_COL_WIDTH * 20.0
        cell.bounds.x.should eq(expected_ruler_x)
      end

      # After scrolling, sticky col 0 should still be visible
      col_w = (CrymbleUI::VirtualMatrix::GRID_SPACING_BASE.to_i + CrymbleUI::VirtualMatrix::DEFAULT_COLUMN_WIDTH * 20.0)
      matrix.scroll_offset = CrymbleUI::Vec2.new(col_w * 2, 0.0)
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(600.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      # Col 0 should still be in visible indices
      matrix.visible_cell_indices[:cols].should contain(0)
    end

    it "places each unscrolled cell at the sum of the pitches before it" do
      # Sequential scroll order, no scroll: no line is sticky, every cell sits at its absolute
      # content-space position, the sum of the pitches before it.
      adapter = StickyPositioningAdapter.new(5, 5)
      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "sticky_pos_abs")
      app = TestApp.new
      app.root_widget = matrix
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
      renderer.settle_rendering(app)

      # Layout arithmetic at frame height 20: rulers 40px (left) and 20px (top); a column's pitch is
      # 3 + 5.0*20 = 103px, a row's 3 + 1.0*20 = 23px; a box is its pitch less the 3px gutter.
      [{0, 0}, {1, 1}, {2, 2}, {4, 3}].each do |(row, col)|
        cell = matrix.active_cells[{row, col}].viewport_bounds
        cell.x.should be_close(40.0 + col * 103.0, 0.5), "cell (#{row},#{col}) x: #{cell}"
        cell.y.should be_close(20.0 + row * 23.0, 0.5), "cell (#{row},#{col}) y: #{cell}"
        cell.width.should be_close(100.0, 0.5), "cell (#{row},#{col}) width: #{cell}"
        cell.height.should be_close(20.0, 0.5), "cell (#{row},#{col}) height: #{cell}"
      end
    end

    it "shifting col content-space position accounts for offset" do
      # Sequential scroll order: col 0 scrolls out first. Ten columns, so the 600px view can scroll.
      adapter = StickyPosColorAdapter.new(5, 10, col_scroll_order: (0...10).to_a)
      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "sticky_pos_shift")
      app = TestApp.new
      app.root_widget = matrix
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
      renderer.settle_rendering(app)

      # The fixture's column colours must differ from what shows between and behind cells.
      {CrymbleUI::Theme.current.app_background, CrymbleUI::Theme.current.grid_content_background}.each do |bg|
        bg.should_not eq StickyPosColorAdapter::COL1
        bg.should_not eq StickyPosColorAdapter::COL2
      end

      # Scroll 108px right with the wheel, as a user does: col 0 (pitch 103)
      # is fully out and col 1 is the shifting column, 5px under the left edge of the data area.
      wheel_by_px(app, renderer, CrymbleUI::Vec2.new(300.0, 150.0), dx: 108.0)
      matrix.scroll_offset.x.should be_close(108.0, 0.5)

      # Layout arithmetic at frame height 20: rulers 40px (left) and 20px (top); column c's box starts at
      # 40 + 103*c in content space and is 100px wide; row 1 spans y 43..63. On screen everything moves
      # left by the whole scroll: col 1's box is x 35..135 (its first 5px under the row ruler), col 2's 138..238.
      backend = renderer.backend.as(CrymbleUI::Testing::TestRenderBackend)
      y = 53
      reds = (40...600).select { |x| backend.get_pixel(x, y) == StickyPosColorAdapter::COL1 }
      blues = (40...600).select { |x| backend.get_pixel(x, y) == StickyPosColorAdapter::COL2 }
      reds.should_not be_empty, "the shifting column 1 is not painted on row 1 (y=#{y})"
      blues.should_not be_empty, "column 2 is not painted on row 1 (y=#{y})"
      {reds.first, reds.last}.should eq({40, 134}), "column 1 painted at x #{reds.first}..#{reds.last}"
      {blues.first, blues.last}.should eq({138, 237}), "column 2 painted at x #{blues.first}..#{blues.last}"
    end
  end
end
