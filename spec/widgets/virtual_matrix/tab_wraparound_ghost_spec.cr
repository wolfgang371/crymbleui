require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/widgets/text_input"
require "../../../src/widgets/button"
require "../../../src/testing/test_renderer"

# Tab/Shift+Tab wrapping around a VirtualMatrix in a SCROLLING (partial) viewport
# must not leave a ghost QuickEntry edit decoration on the cells the cursor swept
# through. The select-all highlight has since been removed from cell-nav mode (a
# fresh cell shows no highlight; typing overwrites via pending_replace), so NO cell
# shows it — the highlight-ghost class is eliminated by design. These tests guard
# that (no cell shows the highlight) + the deactivate_proxy_focus cache fix stays.
#
# Root cause: a proxy-focused QuickEntry cell bakes the highlight+caret into its
# per-widget cache; deactivate_proxy_focus only mark_needs_render's, and that
# transient flag is cleared by a later layout pass before the now-off-buffer cell
# re-renders during the wraparound scroll → the stale cached texture is fast-path
# blitted when the cell scrolls back into view. Fix: deactivate_proxy_focus clears
# @pending_replace and invalidate_primitive_cache (a persistent signal).
#
# These are GUI-behaviour tests: they drive Tab through the REAL dispatch
# (press_tab -> FocusManager), render each step, then assert on the pixels each cell
# shows on the layer that paints it — what the user actually sees — not internal flags.

private class GhostMatrixAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    20
  end

  def col_count : Int32
    5
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end
end

# True if the pixels the cell shows on the layer that paints it hold the select-all highlight colour. Read from the
# layer (shown_pixels, which raises on a missing buffer), not the cell's own texture: a cell that holds no texture
# would answer "no highlight" whatever is on screen. The colour is opaque in both themes, so it lands verbatim.
private def cell_shows_highlight?(widget : CrymbleUI::Widget) : Bool
  sel = CrymbleUI::Theme.current.input_selection
  shown_pixels(widget).any? do |row|
    row.any? { |c| c.r == sel.r && c.g == sel.g && c.b == sel.b }
  end
end

# VISIBLE (in-viewport) non-cursor cells that show the highlight.
private def visible_ghosts(matrix : CrymbleUI::VirtualMatrix) : Array(Tuple(Int32, Int32))
  vis = matrix.visible_cell_indices
  ghosts = [] of Tuple(Int32, Int32)
  vis[:rows].each do |r|
    vis[:cols].each do |c|
      next if {r, c} == matrix.cursor_rc
      w = matrix.active_cells[{r, c}]?
      ghosts << {r, c} if w && cell_shows_highlight?(w)
    end
  end
  ghosts
end

private def build_scrolling_matrix
  matrix = CrymbleUI::VirtualMatrix.new(GhostMatrixAdapter.new, id: "m")
  sibling = CrymbleUI::Button.new("Sibling", id: "sibling") { }
  root = CrymbleUI::VStack.new(spacing: 0.0, padding: 0.0)
  root.add_child(matrix)
  root.add_child(sibling)

  renderer = CrymbleUI::Testing::TestRenderer.new(330, 220)
  app = TestApp.new
  app.root_widget = root
  app.build_tree
  root.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(330.0, 200.0)), CrymbleUI::Vec2.zero)
  renderer.render_frame(app)

  CrymbleUI::Widget.focus_manager.focus(matrix)
  matrix.cursor_rc = {0, 0}
  renderer.render_frame(app)

  {app, matrix, renderer}
end

describe "VirtualMatrix Tab-wraparound ghost highlight" do
  it "leaves no ghost highlight on swept cells after forward Tab then scroll-back" do
    app, matrix, renderer = build_scrolling_matrix

    # Sweep forward (scrolls the partial view down), then retreat (scrolls swept
    # cells back into view) — the gesture that strands stale cached textures.
    60.times { press_tab(app); renderer.render_frame(app) }
    20.times { press_tab(app, shift: true); renderer.render_frame(app) }
    renderer.settle_rendering(app)

    # Preconditions: the view genuinely scrolled (partial view) and there are
    # visible non-cursor cells to inspect (guards against a vacuous pass).
    matrix.scroll_offset.y.should be > 0.0
    vis = matrix.visible_cell_indices
    (vis[:rows].size * vis[:cols].size).should be > 1

    visible_ghosts(matrix).should eq([] of Tuple(Int32, Int32))

    # Positive control: the probe sees a REAL selection on the layer - Ctrl+A in the cursor cell highlights it
    cursor_cell = matrix.active_cells[matrix.cursor_rc]?.should_not be_nil
    cell_shows_highlight?(cursor_cell).should be_false
    press_key(SF::Keyboard::Key::A, control: true)
    renderer.settle_rendering(app)
    cell_shows_highlight?(matrix.active_cells[matrix.cursor_rc]).should be_true
  end

  it "shows no select-all highlight on the fresh cursor cell (cell-nav mode)" do
    app, matrix, renderer = build_scrolling_matrix
    60.times { press_tab(app); renderer.render_frame(app) }
    20.times { press_tab(app, shift: true); renderer.render_frame(app) }
    renderer.settle_rendering(app)

    # Cell-nav mode has no select-all highlight (typing overwrites via
    # pending_replace) — the cursor cell, like every swept cell, shows none. The
    # select-all-ghost class is thus eliminated by design.
    cursor_cell = matrix.active_cells[matrix.cursor_rc]?
    cursor_cell.should_not be_nil
    cell_shows_highlight?(cursor_cell.not_nil!).should be_false
  end

  it "leaves no ghost highlight after Shift+Tab backward wrap" do
    app, matrix, renderer = build_scrolling_matrix

    # Shift+Tab from {0,0} wraps to the last cell, sweeping backward through scroll;
    # then Tab forward brings swept cells back into view.
    40.times { press_tab(app, shift: true); renderer.render_frame(app) }
    20.times { press_tab(app); renderer.render_frame(app) }
    renderer.settle_rendering(app)

    matrix.scroll_offset.y.should be > 0.0
    visible_ghosts(matrix).should eq([] of Tuple(Int32, Int32))
  end

  it "deactivate_proxy_focus tears down the QuickEntry edit state and cache" do
    cell = CrymbleUI::TextInput.new(value: "value", mode: CrymbleUI::TextInputMode::QuickEntry)
    cell.activate_proxy_focus
    cell.pending_replace.should be_true
    cell.get_primitives(CrymbleUI::Rect.new(0.0, 0.0, 60.0, 20.0)) # populate primitive cache
    cell.has_valid_primitive_cache?.should be_true

    cell.deactivate_proxy_focus
    cell.pending_replace.should be_false           # no leaked pending-replace
    cell.has_valid_primitive_cache?.should be_false # cache dropped → repaints clean
  end

  it "carries the cleared pending_replace across reconciliation" do
    # pending_replace is a reconcile_property; a deactivated cell must hand the
    # new instance false (not the old leaked true) on rebuild.
    old = CrymbleUI::TextInput.new(value: "value", mode: CrymbleUI::TextInputMode::QuickEntry)
    old.activate_proxy_focus
    old.deactivate_proxy_focus

    fresh = CrymbleUI::TextInput.new(value: "value", mode: CrymbleUI::TextInputMode::QuickEntry)
    fresh.copy_state_from(old)
    fresh.pending_replace.should be_false
  end

  # Under -Dcache_validation the validator does a 2nd ground-truth render per frame, inflating
  # primitive_count: the counter means nothing there, so the example exists only without it.
  {% unless flag?(:cache_validation) %}
    it "does not invalidate untouched cells on a cursor move (perf)" do
      app, matrix, renderer = build_scrolling_matrix
      renderer.settle_rendering(app)

      # One in-viewport cursor move repaints only the leaving + arriving cells (plus
      # the cursor overlay), NOT the whole viewport. A viewport-wide invalidation
      # (~15 cells) would blow this primitive bound.
      renderer.reset_counters
      press_tab(app)
      renderer.render_frame(app)
      renderer.primitive_count.should be < 100
    end
  {% end %}
end
