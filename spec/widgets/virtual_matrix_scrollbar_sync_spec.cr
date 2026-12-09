require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# Tests for VirtualMatrix scrollbar sync bugs:
# (a) Content doesn't update when scrolling via scrollbar (thumb drag, arrow click)
# (b) Hit testing fails when content is scrolled - clicks select wrong cell
#
# Root cause: VirtualMatrix and ScrollView have disconnected scroll states.
# VirtualMatrix pushes @scroll_offset TO ScrollView, but never reads it back.
#
# Additional bugs:
# - Wheel scroll from initial position shows black areas (visible cells not updated)
# - Scrollbar drag calls update_visible_cells excessively (performance)

# Faithful minimal copy of tut-22's adapter: 2 sticky rows + 2 sticky cols, scale-factor sizes
# (sticky 1.5×, data 1.0×; cols 3×/5×). Used to reproduce the page-jump-too-much bug at scale.
class PageJumpTutAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def initialize(@data_rows : Int32, @data_cols : Int32)
    @total_rows = 2 + @data_rows
    @total_cols = 2 + @data_cols
  end

  def row_count : Int32
    @total_rows
  end

  def col_count : Int32
    @total_cols
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(2...@total_rows).to_a + [1, 0], (2...@total_cols).to_a + [1, 0]}
  end

  def get_sizes : {Array(Float64), Array(Float64)}
    {Array.new(@total_rows) { |r| r < 2 ? 1.5 : 1.0 }, Array.new(@total_cols) { |c| c < 2 ? 3.0 : 5.0 }}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("#{row},#{col}")
  end
end

describe "VirtualMatrix scrollbar sync" do
  # Reset instrumentation counter before each test
  before_each do
    CrymbleUI::VirtualMatrix.reset_update_visible_cells_counter
  end
  # === BUG (a): Scroll offset sync from ScrollView ===

  describe "scroll offset sync from ScrollView" do
    it "syncs scroll_offset FROM ScrollView on layout" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      # Create a matrix with enough rows to scroll
      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "sync_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Initial state
      matrix.scroll_offset.y.should eq 0.0

      # Simulate scrollbar interaction: directly set ScrollView's scroll_offset
      # (This is what happens when user drags scrollbar thumb)
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset = CrymbleUI::Vec2.new(0.0, 500.0)

      # Trigger layout (which should sync offset FROM ScrollView)
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # VirtualMatrix should have synced the offset from ScrollView
      matrix.scroll_offset.y.should eq 500.0
    end

    it "visible cells update after scrollbar scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      # 100 rows - initially only first ~13 visible (300px / 23px per row)
      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "visible_sync")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Initially row 50 should NOT be visible
      initial_visible = matrix.visible_cell_indices[:rows]
      initial_visible.includes?(50).should be_false

      # Simulate scrollbar: scroll to make row 50 visible
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset = CrymbleUI::Vec2.new(0.0, 1000.0)  # ~43 rows down

      # Trigger layout
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Now row 50 SHOULD be visible
      after_visible = matrix.visible_cell_indices[:rows]
      after_visible.includes?(50).should be_true
    end
  end

  # === BUG (b): Hit testing after scrollbar scroll ===

  describe "hit testing after scrollbar scroll" do
    it "point_to_cell uses synced scroll_offset" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "hit_sync")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Get initial cursor - should be at (0, 0)
      matrix.cursor_rc.should eq({0, 0})

      # Simulate scrollbar: scroll down ~40 rows
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset = CrymbleUI::Vec2.new(0.0, 920.0)  # 40 * 23 = 920

      # Trigger layout to sync offset
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Click at viewport top-left (where row ~40 should be visible)
      # After scrolling 920px, clicking past ruler offsets (+40 x, +20 y) should hit approximately row 40
      # ruler_col_width=40px, ruler_row_height=20px: click at (50, 30) → data coords (10, 10)
      click_point = CrymbleUI::Vec2.new(50.0, 30.0)
      matrix.on_mouse_down(click_point)

      # The clicked cell should be around row 40, not row 0
      # (row 0 is 920 pixels above the viewport now)
      clicked_row = matrix.cursor_rc[0]
      clicked_row.should be >= 38
      clicked_row.should be <= 42
    end

    it "cursor moves correctly after arrow keys following scrollbar scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "arrow_sync")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Simulate scrollbar scroll
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset = CrymbleUI::Vec2.new(0.0, 920.0)

      # Trigger layout
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Click to select a cell in the visible area
      # ruler_col_width=40px, ruler_row_height=20px: click at (50, 30) → data coords (10, 10)
      click_point = CrymbleUI::Vec2.new(50.0, 30.0)
      matrix.on_mouse_down(click_point)
      initial_row = matrix.cursor_rc[0]

      # Press Down arrow - should move to next row
      matrix.on_key_down(SF::Keyboard::Key::Down, false, false)
      matrix.cursor_rc[0].should eq(initial_row + 1)
    end

    it "click_at selects cell after scrollbar page-down (full event path)" do
      # Bug: After scrollbar page-down, clicking a visible cell does nothing.
      # Root cause: hit_test routes click to ScrollView instead of VirtualMatrix
      # because cell widgets have content-space bounds that don't match screen position.
      # Existing tests call matrix.on_mouse_down directly, bypassing hit_test routing.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "fullpath_click")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Verify initial state
      matrix.cursor_rc.should eq({0, 0})

      # Simulate scrollbar page-down: scroll ~29 rows
      scroll_view = matrix.content_scroll_view.not_nil!
      row_height = 23.0
      scroll_amount = 29.0 * row_height
      scroll_view.scroll_offset = CrymbleUI::Vec2.new(0.0, scroll_amount)

      # Layout + render to propagate scroll state
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Click at top-left of viewport using FULL APP EVENT PATH
      # After scrolling, row 29 should be near the top of the viewport
      # ruler_col_width=40px, ruler_row_height=20px: click at (50, 30) → data coords (10, 10)
      click_point = CrymbleUI::Vec2.new(50.0, 30.0)
      click_at(app, click_point)

      # Cursor should have moved to approximately row 29
      clicked_row = matrix.cursor_rc[0]
      clicked_row.should be >= 27
      clicked_row.should be <= 31
    end
  end

  # === BUG (c): Scrollbar click intercepted by cells ===

  describe "scrollbar click not intercepted by cells" do
    it "clicking scrollbar scrolls content (not intercepted by cell widgets)" do
      # Bug: VirtualMatrix cells extend into scrollbar area, intercepting clicks.
      # When clicking the scrollbar, hit_test returns a cell widget instead of
      # ScrollView, so on_mouse_down goes to VirtualMatrix (selecting a cell)
      # instead of ScrollView (scrolling).
      #
      # The fix: ScrollView.hit_test should prioritize scrollbar area.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "scrollbar_click_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      scroll_view = matrix.content_scroll_view.not_nil!
      initial_scroll = scroll_view.scroll_offset.y
      initial_scroll.should eq 0.0

      # Click on the scrollbar track (below the thumb)
      # Scrollbar is at right edge of ScrollView, 16px wide
      sv_bounds = scroll_view.absolute_bounds
      click_x = sv_bounds.x + sv_bounds.width - 8.0  # Middle of scrollbar
      click_y = sv_bounds.y + 150.0  # Middle of track (below thumb)

      # This should scroll the content via page-down, NOT select a cell
      app.handle_mouse_down(CrymbleUI::Vec2.new(click_x, click_y))
      app.handle_mouse_up(CrymbleUI::Vec2.new(click_x, click_y))

      # Verify scroll happened
      scroll_view.scroll_offset.y.should be > initial_scroll
    end

    it "hit_test on scrollbar area returns ScrollView not a cell widget" do
      # Direct test of the underlying bug: hit_test returns wrong widget
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "hit_test_scrollbar")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      scroll_view = matrix.content_scroll_view.not_nil!

      # Point in scrollbar area
      sv_bounds = scroll_view.absolute_bounds
      scrollbar_point = CrymbleUI::Vec2.new(
        sv_bounds.x + sv_bounds.width - 8.0,  # Middle of scrollbar
        sv_bounds.y + 100.0                    # In track area
      )

      # hit_test should return ScrollView (for scrollbar handling)
      # NOT a cell widget
      hit_widget = matrix.hit_test(scrollbar_point)
      hit_widget.should eq scroll_view
    end
  end

  # === Sync timing: on_mouse_down should sync before point_to_cell ===

  describe "on_mouse_down sync timing" do
    it "syncs scroll_offset before hit testing" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "click_sync")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Scroll via ScrollView WITHOUT triggering VirtualMatrix layout
      # (This simulates clicking scrollbar arrow which updates ScrollView but
      # might not trigger VirtualMatrix layout before click is processed)
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset = CrymbleUI::Vec2.new(0.0, 460.0)  # ~20 rows down

      # Click WITHOUT calling layout first
      # (on_mouse_down should sync scroll_offset before point_to_cell)
      # ruler_col_width=40px, ruler_row_height=20px: click at (50, 30) → data coords (10, 10)
      click_point = CrymbleUI::Vec2.new(50.0, 30.0)
      matrix.on_mouse_down(click_point)

      # Should click on row ~20, not row 0
      clicked_row = matrix.cursor_rc[0]
      clicked_row.should be >= 18
      clicked_row.should be <= 22
    end
  end

  # === BUG: Wheel scroll from initial position shows black areas ===

  describe "wheel scroll from initial position" do
    it "wheel scroll updates visible cells from initial position" do
      # Bug: When user wheel-scrolls immediately after app launch (no scrollbar interaction),
      # visible cells don't update because on_mouse_wheel only marks_needs_render, not layout.
      # This causes black areas where cells should appear.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      # Create matrix with enough rows to scroll
      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "wheel_initial")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Initial state: scroll_offset = 0, visible rows should start at 0
      initial_visible_rows = matrix.visible_cell_indices[:rows].dup
      initial_visible_rows.includes?(0).should be_true
      initial_visible_rows.includes?(50).should be_false

      # Wheel scroll down significantly (without any scrollbar interaction first)
      # delta.y negative = scroll down
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      5.times do
        matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -5.0), center)
        renderer.render_frame(app)
      end

      # After scrolling: scroll_offset should have changed
      matrix.scroll_offset.y.should be > 0.0

      # CRITICAL: visible cells should be updated to reflect new scroll position
      # Not just the old cells (which would show black areas for scrolled-in regions)
      new_visible_rows = matrix.visible_cell_indices[:rows]

      # ScrollView scroll syncs: VirtualMatrix.scroll_offset should be synced
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset.y.should eq matrix.scroll_offset.y

      # The first visible row should NOT be 0 anymore (we scrolled down)
      # This test will FAIL if visible cells aren't updated on wheel scroll
      new_visible_rows.first.should be > 0
    end

    it "small incremental wheel scrolls have visible cells (pre-buffered)" do
      # Optimization: Small scrolls (< 50px threshold) use early-exit optimization.
      # Cells are PRE-CREATED in a buffer (75px) around the viewport, so small
      # scrolls don't need to create new cells - they already exist.
      # This test verifies that cells remain visible after small scroll.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      # Create matrix with enough rows to scroll
      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "wheel_small")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Get initial visible rows and verify cells exist
      initial_visible = matrix.visible_cell_indices[:rows]
      initial_visible.size.should be > 0

      # Small scroll: delta = -1.0, SCROLL_SPEED = 30.0, so 30px per scroll
      # This is < 50px threshold, so early-exit optimization kicks in
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      renderer.render_frame(app)

      # After small scroll, cells should still be visible
      # The key invariant: visible cells should exist (pre-buffered)
      new_visible = matrix.visible_cell_indices[:rows]
      new_visible.size.should be > 0

      # Scroll offset should have changed
      matrix.scroll_offset.y.should be > 0.0

      # Active cells should cover the visible range (cells exist in buffer)
      # This verifies the pre-buffering works correctly
      active_rows = matrix.as(CrymbleUI::VirtualMatrix).visible_cell_indices[:rows]
      active_rows.any?.should be_true
    end
  end

  # === PERFORMANCE: Proper failing tests for scroll performance ===
  # These tests use RENDERER COUNTERS, not function call counts.
  # They should FAIL until the O(n log n) update_visible_cells is optimized.

  describe "scroll performance (viewport_cache optimization)" do
    it "scroll does not trigger widget layout (should use compositing)" do
      # BUG: Scrolling triggers O(n log n) work in update_visible_cells BEFORE
      # any early-exit check. This causes >80% CPU usage even for small scrolls.
      # Proper fix: viewport_cache handles scroll via compositing, not re-layout.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "scroll_layout_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)
      renderer.reset_counters

      # Scroll via mouse wheel
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      renderer.render_frame(app)

      # CRITICAL: layout_count should be 0 during scroll
      # (viewport_cache handles scroll via compositing, not re-layout)
      renderer.layout_count.should eq(0), "Scroll triggered #{renderer.layout_count} layout(s) - should be 0 (use viewport_cache compositing)"
    end

    it "scroll does not re-render all visible widgets" do
      # BUG: Every scroll re-renders ALL visible cells (~130 for a 100-row grid).
      # Expected: Only render 1-2 new widgets entering viewport, not all of them.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "scroll_render_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)
      CrymbleUI::LayerRenderer.reset_frame_counters

      # Small scroll
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      renderer.render_frame(app)
      # A step that creates no cell may run no content pass at all, so the ceiling below could hold on nothing: the
      # step scrolled, and the cells it shows still show their ink (the positive control)
      matrix.scroll_offset.y.should be > 0.0
      shown = matrix.visible_cell_indices
      cell = matrix.active_cells[{shown[:rows][shown[:rows].size // 2], shown[:cols].first}]
      painted_ink?(cell).should be_true

      # Should render at most a few new widgets entering viewport
      # NOT all ~130 visible cells (100 rows × ~13 visible = ~1300 cells if all rendered)
      # Being generous: allow up to 20 widgets (10 cols × 2 new rows)
      widget_count = CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count
      widget_count.should be <= 20, "Scroll rendered #{widget_count} widgets - should be <= 20 (only new cells, not all visible)"
    end

    it "scrollbar drag is O(1) layout per frame (amortized rendering)" do
      # OPTIMIZATION: Scrollbar drag should NOT trigger widget layout.
      # Rendering uses viewport_cache with amortized O(1) - may recenter buffer
      # for large scrolls, but no per-widget layout on every frame.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "drag_render_test")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      scroll_view = matrix.content_scroll_view.not_nil!
      sv_bounds = scroll_view.absolute_bounds

      # Start thumb drag: click on thumb
      thumb_x = sv_bounds.x + sv_bounds.width - 8.0  # Middle of scrollbar
      thumb_y = sv_bounds.y + 20.0  # Near top where thumb starts

      # Mouse down on thumb
      scroll_view.on_mouse_down(CrymbleUI::Vec2.new(thumb_x, thumb_y))
      renderer.render_frame(app)
      renderer.reset_counters
      origin = matrix.content_layer.not_nil!.buffer_origin

      # Simulate 10 drag steps (100px scrollbar = ~700px content scroll)
      10.times do |i|
        new_y = thumb_y + (i + 1) * 10.0
        scroll_view.on_mouse_move(CrymbleUI::Vec2.new(thumb_x, new_y))
        renderer.render_frame(app)
      end

      # KEY OPTIMIZATION: Should NOT re-layout on every drag
      # Layout is expensive (O(all_widgets)), scrolling should only composite
      renderer.layout_count.should eq(0), "Scrollbar drag triggered #{renderer.layout_count} layouts - should be 0"

      # NOTE: Layer backend clears are expected for large scrolls due to viewport_cache recentering.
      # With cache_extent=100 and ~700px scroll, expect 3-6 recenters (buffer=500px, scroll beyond needs recenter).
      # The cursor overlay and the scrollbar repaint WHOLE on every step (one widget
      # spanning each layer: whole-layer damage - clear_region, no whole clear; on the texture path, since removed, a
      # whole clear), so the ceiling held for either.
      # This is amortized O(1) - recenters happen infrequently, not on every frame.
      # The important metric is layout_count=0, proving no per-widget work during scroll.
      renderer.layer_backend_clear_count.should be <= 25, "Too many layer clears: #{renderer.layer_backend_clear_count} (expected <= 25 for ~700px scroll)"
      # Instruments for that ceiling (it would hold on a drag that did nothing): the content scrolled far and its
      # buffer recentred - a recenter moves the buffer (a damage layer: no clear; the texture path, since removed, cleared)
      matrix.scroll_offset.y.should be > 300.0
      matrix.content_layer.not_nil!.buffer_origin.should_not eq(origin)
    end

    it "scroll performance is O(1), not O(grid_size)" do
      # BUG: update_visible_cells runs O(n log n) on EVERY scroll, even for 1-pixel scrolls.
      # This makes 1000-row grids ~10× slower than 100-row grids.
      # Expected: O(visible) ≈ constant time regardless of total grid size.
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)

      # --- Small grid (100 rows) ---
      small_app = TestApp.new
      small_matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "small_grid")
      small_app.root_widget = small_matrix
      small_app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      small_matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(small_app)
      renderer.reset_counters

      # Primitives drawn into the layers (TestRenderer#primitive_count), whatever path drew them
      drawn = ->(r : CrymbleUI::Testing::TestRenderer) { r.primitive_count }
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      CrymbleUI::GpuWork.reset
      small_matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      renderer.render_frame(small_app)
      small_primitives = drawn.call(renderer)
      small_primitives.should be > 0 # positive control: the step drew (a ratio of 0 to 0 says nothing)

      # --- Large grid (1000 rows) ---
      large_renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      large_app = TestApp.new
      large_matrix = CrymbleUI::VirtualMatrix.new(rows: 1000, cols: 10, id: "large_grid")
      large_app.root_widget = large_matrix
      large_app.build_tree

      large_matrix.layout(constraints, CrymbleUI::Vec2.zero)
      large_renderer.settle_rendering(large_app)
      large_renderer.reset_counters

      CrymbleUI::GpuWork.reset
      large_matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), center)
      large_renderer.render_frame(large_app)
      large_primitives = drawn.call(large_renderer)

      # CRITICAL: 1000-row grid should NOT have 10× primitives
      # Both should be roughly equal (both O(visible) ≈ 130 cells)
      # Allow 3× margin to account for variance, but NOT 10×
      large_primitives.should be <= (small_primitives * 3), "1000-row grid rendered #{large_primitives} primitives vs 100-row's #{small_primitives} - should be roughly equal (O(visible), not O(grid_size))"
    end
  end

  # === BUG: Scrollbar drag calls update_visible_cells excessively ===

  describe "scrollbar drag performance" do
    it "coalesces cell updates to once-per-frame during a multi-event thumb drag" do
      # The freeze (5e2f3ee): during scrollbar thumb drag, sync_from_scroll_view ran
      # update_visible_cells on EVERY mouse event (~125Hz). When several events queue before a
      # repaint, that is N expensive cell updates with no frame between — the multi-second
      # freeze at large grids. The deferred path coalesces queued events to ONE update at the
      # next frame. (This test used to render after every move and assert `<= 30 moves`, which
      # passes even with NO coalescing — green while the feature is broken. Strengthened here to
      # the event-queue-backup scenario: many events, NO repaint between them.)
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      matrix = CrymbleUI::VirtualMatrix.new(rows: 1000, cols: 10, id: "drag_coalesce")
      app.root_widget = matrix
      app.build_tree
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      scroll_view = matrix.content_scroll_view.not_nil!
      sv_bounds = scroll_view.absolute_bounds
      thumb_x = sv_bounds.x + sv_bounds.width - 8.0
      thumb_y = sv_bounds.y + 20.0
      scroll_view.on_mouse_down(CrymbleUI::Vec2.new(thumb_x, thumb_y))

      CrymbleUI::VirtualMatrix.reset_update_visible_cells_counter

      # Event-queue backup: 10 drag events arrive BEFORE the next repaint (NO render between).
      10.times do |i|
        scroll_view.on_mouse_move(CrymbleUI::Vec2.new(thumb_x, thumb_y + (i + 1) * 12.0))
      end
      matrix.scroll_offset.y.should be > 0.0 # sanity: the drag actually scrolled far

      # Coalescing: the 10 queued events must NOT each run a full cell update.
      during = CrymbleUI::VirtualMatrix.update_visible_cells_call_count
      during.should be <= 1,
        "thumb-drag ran cell updates #{during}× across 10 queued events before any repaint — " \
        "that per-event work is the multi-second freeze (5e2f3ee); expected coalescing to once-per-frame."

      # The deferred work flushes on the next frame, showing the final scroll position.
      renderer.render_frame(app)
      CrymbleUI::VirtualMatrix.update_visible_cells_call_count.should be >= 1
      matrix.visible_cell_indices[:rows].max.should be > 100 # cells reflect where the thumb ended up

      scroll_view.on_mouse_up(CrymbleUI::Vec2.new(thumb_x, thumb_y + 120.0))
    end
  end

  # === BUG: Scrollbar thumb not updating on wheel scroll ===

  describe "scrollbar thumb updates on wheel scroll" do
    it "scrollbar layer is marked dirty after wheel scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 10, id: "thumb_wheel")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      scroll_view = matrix.content_scroll_view.not_nil!
      bar = scroll_view.scrollbar_layer.not_nil!
      bar_pixels = -> do
        b = bar.backend.as(CrymbleUI::Testing::TestRenderBackend)
        b.get_pixels(0, 0, bar.bounds.width.to_i, bar.bounds.height.to_i) # snap-exempt: whole-pixel layer bounds
      end
      shown = bar_pixels.call
      offset = matrix.scroll_offset

      # Wheel scroll on the matrix
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), center)

      # The scrollbar layer should be marked dirty so the thumb repaints
      # (the matrix's scroll write - its chrome view's offset - marks the bar's layer)
      # A MISSING scrollbar layer is a worse bug than the thumb not repainting — assert it exists (the
      # old graceful-skip passed when the layer was absent entirely), then that the scroll marked it dirty.
      scrollbar_layer = scroll_view.scrollbar_layer
      scrollbar_layer.should_not be_nil
      scrollbar_layer.not_nil!.needs_render?.should be_true, "Scrollbar layer not marked dirty after wheel scroll"
      # ...and what the user sees when its damage repaints the bar: the next frame
      # moves the thumb in the scrollbar layer's pixels
      matrix.scroll_offset.y.should be > offset.y # instrument: the wheel scrolled
      renderer.render_frame(app)
      shown.zip(bar_pixels.call).count { |(a, b)| a != b }.should be > 0
    end
  end

  # === BUG: Horizontal touchpad scrolling not working ===

  describe "horizontal touchpad scrolling" do
    it "delta.x scrolls horizontally without shift" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      # Need enough columns to have horizontal scroll content
      matrix = CrymbleUI::VirtualMatrix.new(rows: 20, cols: 50, id: "horiz_touchpad")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Initial state
      matrix.scroll_offset.x.should eq 0.0
      matrix.scroll_offset.y.should eq 0.0

      # Horizontal touchpad scroll: delta.x only, no shift
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(-3.0, 0.0), center)

      # Should scroll horizontally
      matrix.scroll_offset.x.should be > 0.0, "Horizontal touchpad scroll (delta.x) did not change scroll_offset.x"
      # Should NOT scroll vertically
      matrix.scroll_offset.y.should eq 0.0
    end

    it "diagonal touchpad scroll changes both axes" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 100, cols: 50, id: "diag_touchpad")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Diagonal touchpad scroll: both delta.x and delta.y
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(-2.0, -3.0), center)

      # Both axes should change
      matrix.scroll_offset.x.should be > 0.0, "Diagonal scroll did not change scroll_offset.x"
      matrix.scroll_offset.y.should be > 0.0, "Diagonal scroll did not change scroll_offset.y"
    end

    it "horizontal touchpad scroll syncs to ScrollView" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new

      matrix = CrymbleUI::VirtualMatrix.new(rows: 20, cols: 50, id: "horiz_sync")

      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Horizontal touchpad scroll
      center = CrymbleUI::Vec2.new(200.0, 150.0)
      matrix.on_mouse_wheel(CrymbleUI::Vec2.new(-3.0, 0.0), center)

      # ScrollView should be synced
      scroll_view = matrix.content_scroll_view.not_nil!
      scroll_view.scroll_offset.x.should eq matrix.scroll_offset.x
    end
  end

  # === BUG: track-click page-jump scrolls ~double in large grids ===

  describe "scrollbar track-click page jump" do
    it "pages by the data viewport (viewport minus the pinned sticky region), not the full viewport" do
      # Bug: a track-click page jump scrolled the FULL viewport height. But the sticky headers
      # + ruler are pinned inside that viewport and do not scroll — only the data area below
      # them does. Paging the full viewport overshoots by the sticky-region height, skipping the
      # rows that sat behind the headers (reported live in tut-22 at 10000²).
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      matrix = CrymbleUI::VirtualMatrix.new(adapter: PageJumpTutAdapter.new(10000, 10000), id: "pagejump")
      app.root_widget = matrix
      app.build_tree
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app)

      scroll_view = matrix.content_scroll_view.not_nil!
      sv_bounds = scroll_view.absolute_bounds
      viewport_h = scroll_view.viewport_size.height
      sticky_h = scroll_view.sticky_row_height
      sticky_h.should be > 0.0 # sanity: there IS a pinned region (2 sticky rows + ruler)
      initial = matrix.scroll_offset.y
      initial.should eq 0.0

      # Click the vertical track well below the thumb (thumb sits at the top at scroll=0).
      track_x = sv_bounds.x + sv_bounds.width - 8.0
      track_y = sv_bounds.y + 250.0
      app.handle_mouse_down(CrymbleUI::Vec2.new(track_x, track_y))
      app.handle_mouse_up(CrymbleUI::Vec2.new(track_x, track_y))

      jump = matrix.scroll_offset.y - initial
      # Scrollable data viewport = full viewport − the horizontal scrollbar (10000² has both
      # bars) − the pinned sticky region. Paging more than this skips rows behind the headers.
      sbw = CrymbleUI::ScrollView::SCROLLBAR_WIDTH
      expected = viewport_h - sbw - sticky_h
      jump.should be_close(expected, 2.0),
        "page-jump scrolled #{jump.round(1)}px, but the scrollable data viewport is only " \
        "#{expected.round(1)}px (viewport #{viewport_h.round(1)} − scrollbar #{sbw} − sticky #{sticky_h.round(1)}) — " \
        "it skips #{(jump - expected).round(1)}px of rows"
    end
  end

  # === BUG: point_to_cell clamps to last cell for points beyond data area ===

  describe "point_to_cell bounds" do
    it "returns nil for points beyond the last column" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new

      # Small matrix: 5 cols in an 800px wide widget — lots of empty space right of data
      matrix = CrymbleUI::VirtualMatrix.new(rows: 10, cols: 5, id: "bounds_col")
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Point well to the right of all 5 columns
      far_right = CrymbleUI::Vec2.new(790.0, 50.0)
      cell = matrix.point_to_cell(far_right)

      cell.should be_nil
    end

    it "returns nil for points beyond the last row" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new

      # Small matrix: 5 rows in a 600px tall widget — lots of empty space below data
      matrix = CrymbleUI::VirtualMatrix.new(rows: 5, cols: 10, id: "bounds_row")
      app.root_widget = matrix
      app.build_tree

      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      matrix.layout(constraints, CrymbleUI::Vec2.zero)
      renderer.render_frame(app)

      # Point well below all 5 rows
      far_down = CrymbleUI::Vec2.new(50.0, 590.0)
      cell = matrix.point_to_cell(far_down)

      cell.should be_nil
    end
  end
end
