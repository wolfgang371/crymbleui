require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

describe CrymbleUI::VirtualMatrix do
  describe "Variable Cell Sizes" do
    it "allows setting custom row heights" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 10, cols: 5, id: "row_height")

      # Set some rows to be taller (in frame_height multiples)
      matrix.row_height(0, 2.0)  # Row 0 is 2x normal height
      matrix.row_height(5, 3.0)  # Row 5 is 3x normal height

      matrix.get_row_height(0).should eq(2.0)
      matrix.get_row_height(5).should eq(3.0)
      matrix.get_row_height(3).should eq(CrymbleUI::VirtualMatrix::DEFAULT_ROW_HEIGHT)
    end

    it "allows setting custom column widths" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 10, cols: 5, id: "col_width")

      # Set some columns to be wider (in frame_height multiples)
      matrix.col_width(0, 10.0)  # Column 0 is wider
      matrix.col_width(2, 8.0)   # Column 2 is wider

      matrix.get_col_width(0).should eq(10.0)
      matrix.get_col_width(2).should eq(8.0)
      matrix.get_col_width(1).should eq(CrymbleUI::VirtualMatrix::DEFAULT_COLUMN_WIDTH)
    end

    it "positions cells correctly with variable row heights" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 10, cols: 5, id: "var_row_pos")

      # Row 0 is double height
      matrix.row_height(0, 2.0)

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)

      # Layout arithmetic at frame height 20: the column ruler is 20px; row 0's pitch is
      # 3 + 2.0*20 = 43px (its cell box 40px), an ordinary row's 3 + 1.0*20 = 23px.
      cell_00 = matrix.active_cells[{0, 0}].viewport_bounds
      cell_10 = matrix.active_cells[{1, 0}].viewport_bounds
      cell_20 = matrix.active_cells[{2, 0}].viewport_bounds
      cell_00.y.should be_close(20.0, 0.5)
      cell_00.height.should be_close(40.0, 0.5)
      # Row 1 starts after row 0's DOUBLE pitch, not a default one (20 + 23 = 43)
      cell_10.y.should be_close(20.0 + 43.0, 0.5)
      cell_20.y.should be_close(20.0 + 43.0 + 23.0, 0.5)
    end

    it "positions cells correctly with variable column widths" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 5, cols: 10, id: "var_col_pos")

      # Column 0 is double width
      matrix.col_width(0, 10.0)

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
      renderer.settle_rendering(app)

      # Layout arithmetic at frame height 20: the row ruler is 40px; column 0's pitch is
      # 3 + 10.0*20 = 203px (its cell box 200px), an ordinary column's 3 + 5.0*20 = 103px.
      cell_00 = matrix.active_cells[{0, 0}].viewport_bounds
      cell_01 = matrix.active_cells[{0, 1}].viewport_bounds
      cell_02 = matrix.active_cells[{0, 2}].viewport_bounds
      cell_00.x.should be_close(40.0, 0.5)
      cell_00.width.should be_close(200.0, 0.5)
      # Column 1 starts after column 0's DOUBLE pitch, not a default one (40 + 103 = 143)
      cell_01.x.should be_close(40.0 + 203.0, 0.5)
      cell_02.x.should be_close(40.0 + 203.0 + 103.0, 0.5)
    end

    it "visibility calculation handles variable sizes" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 50, id: "var_vis")

      # Make some rows very tall
      matrix.row_height(0, 5.0)
      matrix.row_height(1, 5.0)
      matrix.row_height(2, 5.0)

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree

      # With tall rows, fewer rows should be visible
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      visible_rows = matrix.visible_cell_indices[:rows]
      # With 5x height rows, should see fewer rows than with normal height
      visible_rows.size.should be <= 10
    end

    it "sticky algorithm works with variable sizes_pixel" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 20, cols: 20, id: "sticky_var")

      # Mix of sizes
      matrix.row_height(0, 3.0)
      matrix.col_width(0, 8.0)
      matrix.col_width(1, 2.0)
      matrix.col_width(2, 10.0)

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      # Should not crash and should have visible cells
      matrix.visible_cell_indices[:rows].should_not be_empty
      matrix.visible_cell_indices[:cols].should_not be_empty
    end

    it "scroll calculations respect variable sizes" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 50, id: "scroll_var")

      # Make first 10 rows very tall
      (0...10).each { |r| matrix.row_height(r, 5.0) }

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)

      # Wheel 200px down, as a user does.
      wheel_by_px(app, renderer, CrymbleUI::Vec2.new(200.0, 150.0), dy: 200.0)
      matrix.scroll_offset.y.should be_close(200.0, 0.5)

      # Layout arithmetic at frame height 20: the column ruler is 20px; each of the first 10 rows has
      # pitch 3 + 5.0*20 = 103px. Content y 200 lies in row 1 (103..206), so row 2 starts on screen at
      # 20 + 206 - 200 = 26 and the 280px data area shows rows 1..4 (row 4 ends at 515 > 480).
      # Default-height rows (23px) would instead put row 8 at the top and some 13 rows on screen.
      cell_20 = matrix.active_cells[{2, 0}]?
      cell_20.should_not be_nil, "row 2 must be on screen after a 200px scroll through 103px rows"
      cell_20.not_nil!.viewport_bounds.y.should be_close(26.0, 0.5)
      cell_20.not_nil!.viewport_bounds.height.should be_close(100.0, 0.5)

      on_screen = matrix.active_cells.select do |_key, w|
        vb = w.viewport_bounds
        vb.y + vb.height > 20.0 && vb.y < 300.0
      end.keys.map(&.[0]).uniq.sort
      on_screen.should eq([1, 2, 3, 4])
    end
  end
end
