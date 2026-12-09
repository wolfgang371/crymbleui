require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

describe CrymbleUI::VirtualMatrix do
  describe "Compound/Merged Cells" do
    it "allows defining merged cells via bounding_box" do
      adapter = MergeableTestAdapter.new(10, 10)
      adapter.add_merge({1, 2}, {2, 4})

      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "merge_def")

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      bounding = matrix.get_bounding_box({1, 2})
      bounding.should eq({ {1, 2}, {2, 4} })

      # Non-merged cells have themselves as bounding box
      bounding_single = matrix.get_bounding_box({5, 5})
      bounding_single.should eq({ {5, 5}, {5, 5} })
    end

    it "merged cell spans multiple positions visually" do
      adapter = MergeableTestAdapter.new(10, 10)
      adapter.add_merge({0, 0}, {1, 1})

      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "merge_span")

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)

      # Layout arithmetic at frame height 20: rulers 40px (left) and 20px (top); a column's pitch is
      # 3 + 5.0*20 = 103px, a row's 3 + 1.0*20 = 23px, and a box is its pitch less the 3px gutter.
      # The 2x2 merge covers two pitches each way: 2*103 - 3 = 203 wide, 2*23 - 3 = 43 tall.
      merged = matrix.active_cells[{0, 0}].viewport_bounds
      merged.x.should be_close(40.0, 0.5)
      merged.y.should be_close(20.0, 0.5)
      merged.width.should be_close(203.0, 0.5), "a 2x2 merge must be two columns wide: #{merged}"
      merged.height.should be_close(43.0, 0.5), "a 2x2 merge must be two rows tall: #{merged}"

      # The plain cells beside and below it start where the merge ends, at their own box size.
      beside = matrix.active_cells[{0, 2}].viewport_bounds
      beside.x.should be_close(40.0 + 2 * 103.0, 0.5)
      beside.width.should be_close(100.0, 0.5)
      below = matrix.active_cells[{2, 0}].viewport_bounds
      below.y.should be_close(20.0 + 2 * 23.0, 0.5)
      below.height.should be_close(20.0, 0.5)
    end

    it "only creates widget for top-left cell of merged region" do
      adapter = MergeableTestAdapter.new(10, 10)
      adapter.add_merge({0, 0}, {1, 1})

      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "merge_single")

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      # Only top-left cell (0,0) should have a widget created
      active_keys = matrix.active_cells.keys.to_set
      active_keys.includes?({0, 0}).should be_true
      active_keys.includes?({0, 1}).should be_false  # Covered by merge
      active_keys.includes?({1, 0}).should be_false  # Covered by merge
      active_keys.includes?({1, 1}).should be_false  # Covered by merge
    end

    it "hit testing returns top-left cell of merged region" do
      adapter = MergeableTestAdapter.new(10, 10)
      adapter.add_merge({2, 2}, {3, 3})

      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "merge_hit")

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      # Click anywhere in merged region should return top-left
      result = matrix.get_top_left_cell({2, 3})  # Inside the merged region
      result.should eq({2, 2})  # Returns top-left

      result = matrix.get_top_left_cell({3, 3})  # Bottom-right of merged region
      result.should eq({2, 2})  # Still returns top-left
    end

    it "merged cells are visible in viewport" do
      adapter = MergeableTestAdapter.new(10, 10)
      adapter.add_merge({2, 2}, {3, 3})

      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "merge_visible")

      app = TestApp.new
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)

      # Merged cell rows/cols should be visible
      matrix.visible_cell_indices[:rows].should contain(2)
      matrix.visible_cell_indices[:cols].should contain(2)
    end
  end
end
