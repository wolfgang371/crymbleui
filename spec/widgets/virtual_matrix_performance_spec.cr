require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"
require "../../src/testing/configurable_matrix_adapter"

# Adapter with sticky headers (a sticky row and column) for the sticky-band performance tests
class StickyBlitTestAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def initialize(@rows : Int32, @cols : Int32)
  end

  # Sticky: row 0 scrolls out LAST → sticky_row_count = 1
  # Sticky: col 0 scrolls out LAST → sticky_col_count = 1
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...@rows).to_a + [0], (1...@cols).to_a + [0]}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    TestVisibleCell.new("R#{row}C#{col}")
  end
end

# The cells standing on the matrix's sticky BAND layers (its chrome ScrollView's sticky row / column / corner layers)
private def vmp_band_cells(matrix : CrymbleUI::VirtualMatrix) : Hash({Int32, Int32}, CrymbleUI::Widget)
  matrix.active_cells.select { |_key, w| w.render_layer.try(&.id.starts_with?("sticky_")) || false }
end

# What a whole repaint of the bands draws: every widget on the sticky layers (cells and rulers), its primitives
private def vmp_whole_band_primitives(matrix : CrymbleUI::VirtualMatrix) : Int32
  sv = matrix.content_scroll_view.not_nil!
  {sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer}.sum do |layer|
    layer ? layer.widgets.sum { |w| w.get_primitives(w.bounds).size } : 0
  end
end

# How many window pixels differ from a fresh render of a new matrix (`make`) at the same scroll and size: scrolled
# there, settled, then every layer the matrix shows cleared and rendered whole (a scroll's own frame is not the
# oracle - it takes the path under test)
private def vmp_fresh_diff(renderer : CrymbleUI::Testing::TestRenderer, matrix : CrymbleUI::VirtualMatrix,
                           & : -> CrymbleUI::VirtualMatrix) : Int32
  w, h = renderer.backend.width, renderer.backend.height
  fresh_renderer = CrymbleUI::Testing::TestRenderer.new(w, h)
  app = TestApp.new
  fresh = yield
  app.root_widget = fresh
  app.build_tree
  fresh.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(w.to_f, h.to_f)), CrymbleUI::Vec2.zero)
  fresh_renderer.settle_rendering(app)
  fresh.scroll_offset = matrix.scroll_offset
  fresh_renderer.settle_rendering(app)
  fresh.scroll_offset.should eq(matrix.scroll_offset) # instrument: the fresh render shows the same scroll
  sv = fresh.content_scroll_view.not_nil!
  {fresh.content_layer, fresh.cursor_overlay_layer, fresh.drag_overlay_layer, sv.content_layer, sv.scrollbar_layer,
   sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer}.each { |l| l.try(&.mark_needs_clear_and_render) }
  fresh_renderer.settle_rendering(app)
  a = renderer.backend.capture_region_pixels(0, 0, w, h)
  b = fresh_renderer.backend.capture_region_pixels(0, 0, w, h)
  a.zip(b).count { |(x, y)| x != y }
end


# Performance tests for VirtualMatrix
# Verifies O(visible) behavior, not O(total grid size)

describe "VirtualMatrix performance" do
  describe "virtual rendering (O(visible))" do
    it "active_cell_count is proportional to viewport, not total grid" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      # 1000x50 = 50,000 total cells, but only ~100 should be visible
      matrix = CrymbleUI::VirtualMatrix.new(rows: 1000, cols: 50, id: "big_grid")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Should have FAR fewer than 50,000 active cells
      # Viewport of 400x300 with ~100px cells should show maybe 4x12 = 48 cells max
      matrix.active_cell_count.should be < 200, "Too many active cells: #{matrix.active_cell_count} (expected < 200 for viewport)"
    end

    it "active_cell_count stays bounded during scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 1000, cols: 50, id: "scroll_bound")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      initial_count = matrix.active_cell_count

      # Scroll multiple times
      10.times do |i|
        matrix.scroll_offset = CrymbleUI::Vec2.new(0.0, i * 100.0)
        matrix.layout(constraints, CrymbleUI::Vec2.zero)
        renderer.render_frame(app)
      end

      # Active count should NOT have grown significantly (cells are recycled)
      # Allow 2x variance for buffer zone cells (creation_buffer creates cells beyond viewport)
      matrix.active_cell_count.should be <= (initial_count * 2).to_i, "Active cell count grew unbounded: #{matrix.active_cell_count} vs initial #{initial_count}"
    end
  end

  describe "scroll performance" do
    it "scroll does not scale with total grid size (primitive count)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)

      # Test with 100 rows
      app_100 = TestApp.new
      matrix_100 = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "grid_100")
      app_100.root_widget = matrix_100
      app_100.build_tree
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix_100.layout(constraints, CrymbleUI::Vec2.zero)

      # Primitives drawn into the layers (TestRenderer#primitive_count): the cells a damage layer draws into the layer
      # included
      drawn = ->{ renderer.primitive_count }
      renderer.settle_rendering(app_100)
      renderer.reset_counters
      CrymbleUI::GpuWork.reset
      matrix_100.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
      renderer.render_frame(app_100)
      prims_100 = drawn.call
      prims_100.should be > 0 # positive control: the step drew (a ratio of 0 to 0 says nothing)

      # Test with 1000 rows (10x more)
      app_1000 = TestApp.new
      matrix_1000 = CrymbleUI::VirtualMatrix.new(rows: 1000, cols: 10, id: "grid_1000")
      app_1000.root_widget = matrix_1000
      app_1000.build_tree
      matrix_1000.layout(constraints, CrymbleUI::Vec2.zero)

      renderer.settle_rendering(app_1000)
      renderer.reset_counters
      CrymbleUI::GpuWork.reset
      matrix_1000.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
      renderer.render_frame(app_1000)
      prims_1000 = drawn.call

      # O(visible) means primitive count should be similar (not 10x)
      # Allow 3x variance for edge effects, but definitely not 10x
      prims_1000.should be <= prims_100 * 3, "Primitive count scaled with grid size: #{prims_1000} vs #{prims_100} (expected similar)"
    end

    it "widget iteration count is O(visible), not O(total)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)

      # Test with 100 rows
      app_100 = TestApp.new
      matrix_100 = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "iter_100")
      app_100.root_widget = matrix_100
      app_100.build_tree
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix_100.layout(constraints, CrymbleUI::Vec2.zero)

      renderer.settle_rendering(app_100)
      CrymbleUI::LayerRenderer.reset_frame_counters
      matrix_100.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
      renderer.render_frame(app_100)
      # Visits: the record diff's walk of a damage layer's tree
      iter_100 = CrymbleUI::LayerRenderer::FrameCounters.frame_damage_diff_visits
      iter_100.should be > 0 # positive control: the step's frame visited the cells (a ratio of 0 to 0 says nothing)

      # Test with 1000 rows (10x more)
      app_1000 = TestApp.new
      matrix_1000 = CrymbleUI::VirtualMatrix.new(rows: 1000, cols: 10, id: "iter_1000")
      app_1000.root_widget = matrix_1000
      app_1000.build_tree
      matrix_1000.layout(constraints, CrymbleUI::Vec2.zero)

      renderer.settle_rendering(app_1000)
      CrymbleUI::LayerRenderer.reset_frame_counters
      matrix_1000.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
      renderer.render_frame(app_1000)
      iter_1000 = CrymbleUI::LayerRenderer::FrameCounters.frame_damage_diff_visits

      # O(visible) means iteration count should be similar (not 10x)
      # Allow 3x variance, but definitely not 10x
      iter_1000.should be <= iter_100 * 3, "Widget iteration scaled with grid size: #{iter_1000} vs #{iter_100}"
    end
  end

  describe "layout performance" do
    # NOTE: This test documents current behavior - VirtualMatrix may need layout during scroll
    # to update visible cells. The key is that it's O(visible), not O(total).
    it "layout during scroll is bounded" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "layout_scroll")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)
      renderer.reset_counters

      # Scroll 10 times
      10.times do
        matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
        renderer.render_frame(app)
      end

      # Layout count should be bounded (might be > 0 since scroll updates visible cells)
      # The key is it's not growing unbounded
      renderer.layout_count.should be <= 10, "Excessive layouts during scroll: #{renderer.layout_count}"
    end
  end

  describe "sticky layers on a scroll step" do
    # A scroll step does not re-render the sticky bands whole. A band repaints damage and slides its pixels, so the
    # frame draws fewer primitives than a whole repaint of the bands would (measured 13 on the texture path, since
    # removed, 12 on a damage band, of 26), and the bands show what a fresh render at the same scroll shows.
    it "sticky layers are not re-rendered whole on a scroll step" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      adapter = StickyBlitTestAdapter.new(50, 10)
      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "band_step_test")
      matrix.show_rulers = false

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)
      before = matrix.active_cells.dup
      renderer.reset_counters
      CrymbleUI::LayerRenderer.reset_frame_counters
      CrymbleUI::GpuWork.reset

      # Scroll one step
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      renderer.render_frame(app)

      matrix.scroll_offset.y.should be > 0.0 # instrument: the step scrolled
      band = vmp_band_cells(matrix)
      band.size.should be > 0 # instrument: the bands hold cells (measured 26)
      # instrument: the step changed what the sticky column shows - a row header entered it (measured 2)
      band.count { |k, w| !before[k]?.same?(w) }.should be > 0
      drawn = renderer.primitive_count
      drawn.should be > 0 # positive control: the step drew (the cells it brought in)
      whole = vmp_whole_band_primitives(matrix)
      drawn.should be < whole, "the step drew #{drawn} primitives, a whole repaint of the bands draws #{whole}"
      vmp_fresh_diff(renderer, matrix) do
        CrymbleUI::VirtualMatrix.new(StickyBlitTestAdapter.new(50, 10), id: "band_step_test").tap(&.show_rulers=(false))
      end.should eq(0)
    end

    it "does not re-render sticky cell primitives on scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      adapter = StickyBlitTestAdapter.new(50, 10)
      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "no_rerender_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      # Count sticky cells for reference
      sticky_rows = matrix.sticky_row_count
      sticky_cols = matrix.sticky_col_count
      sticky_cell_count = matrix.active_cells.count { |key, _|
        key[0] < sticky_rows || key[1] < sticky_cols
      }
      sticky_cell_count.should be > 0, "Expected sticky cells to exist"

      renderer.reset_counters
      CrymbleUI::LayerRenderer.reset_frame_counters

      # Scroll one step
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      renderer.render_frame(app)

      # Primitive count should be low — sticky cells should NOT have re-rendered their primitives. (The layers'
      # primitive_count: on a content layer that repaints damage the entering cells draw into the layer and are in it;
      # the bound held on the texture path, since removed, too, measured.)
      # Only newly-visible content cells at the edge should contribute primitives
      # The sticky cells keep their primitives (a band's pixels slid), so the total is
      # much less than if all sticky cells fully re-rendered
      max_expected_primitives = sticky_cell_count * 2  # Allow headroom for edge content cells
      renderer.primitive_count.should be <= max_expected_primitives,
        "Too many primitives on scroll: #{renderer.primitive_count} (sticky_cells=#{sticky_cell_count}, " \
        "expected <= #{max_expected_primitives}: the sticky cells keep their primitives)"
    end

    it "sticky row cells appear at correct positions after vertical scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      adapter = StickyBlitTestAdapter.new(50, 10)
      matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "position_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      # Get sticky row layer
      scroll_view = matrix.content_scroll_view.not_nil!
      sticky_row_layer = scroll_view.sticky_row_layer
      sticky_row_layer.should_not be_nil, "Sticky row layer should exist"

      layer = sticky_row_layer.not_nil!
      backend = layer.backend
      backend.should_not be_nil, "Sticky row layer should have backend"

      # Scroll down
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      3.times { matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center) }
      renderer.render_frame(app)

      # Verify sticky row layer has non-transparent pixels in header area
      # Row 0 header should be rendered at the top of the sticky layer
      test_backend = layer.backend.as(CrymbleUI::Testing::TestRenderBackend)
      # Sample pixels at y=5 (should be in first header row)
      non_transparent_count = 0
      (5..50).step(10) do |x|
        next if x >= test_backend.width
        pixel = test_backend.get_pixel(x, 5)
        next unless pixel
        non_transparent_count += 1 if pixel.a > 0
      end

      non_transparent_count.should be > 0,
        "Sticky row layer should have visible pixels at header position after scroll"
    end
  end

  # Regression tests: compound cells + rulers ON = the real-world demo setup.
  # The sticky-step tests above use non-compound cells and show_rulers=false, which masks the regression that
  # occurs with compound headers: the bands re-rendered whole every frame (via mark_needs_layout) once rulers were
  # on.
  describe "compound cells + rulers hscroll performance" do
    it "hscroll with compound headers and rulers has bounded render cost" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 400)
      app = TestApp.new

      # ConfigurableMatrixAdapter with 2-level hierarchical headers — matches demo setup
      adapter = ConfigurableMatrixAdapter.new(2, 2, 3, 3, 10, 10)
      matrix = CrymbleUI::VirtualMatrix.new(adapter: adapter, id: "perf_compound_rulers")
      # show_rulers defaults to true — DO NOT set to false (that's the point of this test)

      app.root_widget = matrix
      app.build_tree
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 400.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      # Count sticky cells for reference
      sticky_rows = matrix.sticky_row_count
      sticky_cols = matrix.sticky_col_count
      sticky_cell_count = matrix.active_cells.count { |key, _|
        key[0] < sticky_rows || key[1] < sticky_cols
      }
      sticky_cell_count.should be > 0, "Expected sticky cells to exist for compound header test"
      matrix.col_ruler_widget.should_not be_nil # instrument: the rulers are on

      renderer.reset_counters
      CrymbleUI::LayerRenderer.reset_frame_counters
      CrymbleUI::GpuWork.reset

      # 5 horizontal scroll steps (shift+wheel = hscroll)
      center = CrymbleUI::Vec2.new(400.0, 200.0)
      x0 = matrix.scroll_offset.x
      5.times do
        matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center, shift: true)
        renderer.render_frame(app)
      end
      (matrix.scroll_offset.x > x0).should be_true # instrument: the steps scrolled sideways

      # The cost bound, on what was drawn (the GPU ledger's draws less clears: a damage band's cells draw into the band
      # - the ledger sees them). The bug re-rendered every widget of the bands every frame; five frames of that draw at
      # least five whole repaints of the bands (118 primitives each here). Measured: 509 drawn on the texture path,
      # since removed (which also counted each re-rendered widget's clear of its own surface), 350 on a damage band.
      drawn = renderer.primitive_count
      drawn.should be > 0 # positive control: the steps drew (the ruler's moved labels, the entered columns)
      whole = vmp_whole_band_primitives(matrix)
      drawn.should be < whole * 5,
        "Too many primitives during hscroll: #{drawn} drawn over 5 steps, a whole repaint of the bands draws #{whole} " \
        "(#{sticky_cell_count} sticky cells + the rulers)"
      vmp_fresh_diff(renderer, matrix) do
        CrymbleUI::VirtualMatrix.new(adapter: ConfigurableMatrixAdapter.new(2, 2, 3, 3, 10, 10), id: "perf_compound_rulers")
      end.should eq(0)
    end
  end

  describe "memory efficiency" do
    it "large grid does not allocate all cells upfront" do
      # This is mostly a sanity check - if it takes forever, we're allocating too much
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 10000, cols: 100, id: "huge_grid")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # 10000x100 = 1,000,000 total cells
      # Should only create cells for visible area
      cells_created = matrix.active_cells.size
      cells_created.should be < 500, "Created too many cells: #{cells_created} (expected < 500 for viewport)"
    end
  end
end
