require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/text_input"
require "../../src/widgets/window_panel"
require "../../src/widgets/tree_node"
require "../../src/widgets/expanded"
require "../../src/layout/vstack"
require "../../src/testing/test_renderer"

# grow-ghost regression: collapse a section → shrink the panel → expand it (auto-grows) →
# resize the panel taller. The matrix's TOP rows used to render BLANK and stay blank until a zoom.
# ROOT: a TreeNode collapse zeros its descendants' bounds; those cells survived in @active_cells at
# 0×0; update_visible_cells' creation loop skipped re-laying-out already-active cells, so the zeroed
# top rows never regained bounds and collect_all_widgets_recursive (correctly) dropped them.
#
# Guarded two ways, because headless retains a buffer's pixels where SFML may not (pixels alone cannot see a
# cell the frame dropped on a layer that repaints everything it holds):
#   - the window shows each top cell as a fresh render of the same state does (the user-visible claim);
#   - a forced fresh render reaches each top cell (a disposition: a DROPPED cell - zeroed bounds, out of the
#     walk - never reaches a paint point, whichever way the layer paints);
#   (a third way, that the frame itself painted each top cell, was asked only of the texture path, since removed: a
#     layer that repaints damage keeps its pixels with its record, so an unchanged cell is rightly not painted again.)
# `from`: the first row and column judged (1 with a pinned row and column: their sticky cells stand on the bands)
private def gg_top_cells(matrix : CrymbleUI::VirtualMatrix, from : Int32 = 0) : Array(CrymbleUI::Widget)
  (from..from + 4).flat_map { |r| (from...5).map { |c| matrix.active_cells[{r, c}]? } }.compact
end

# The claims above, after the frame under test has been rendered
private def gg_judge(renderer, app, matrix : CrymbleUI::VirtualMatrix, from : Int32 = 0) : Nil
  top_cells = gg_top_cells(matrix, from)
  top_cells.should_not be_empty
  layer = matrix.content_layer.not_nil!
  top_cells.each { |cell| painted_ink?(cell).should be_true, "#{cell.path_id} shows no ink" }
  shown = top_cells.map { |cell| shown_pixels(cell) }
  layer.mark_needs_clear_and_render # the oracle: the same state painted from scratch
  renderer.render_frame(app)
  top_cells.count { |cell| !renderer.widget_disposition(cell).nil? }.should eq(top_cells.size)
  top_cells.map { |cell| shown_pixels(cell) }.should eq(shown)
end

private class CellAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    40
  end

  def col_count : Int32
    5
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end
end

# The same cells with the first row and column PINNED (sticky): the collapsed frame's flush re-places the sticky cells
# (its sticky pass) while the content cells stay zeroed - so no single cell can stand for "the cells were zeroed"
private class PinnedCellAdapter < CellAdapter
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...row_count).to_a + [0], (1...col_count).to_a + [0]}
  end
end

private def gg_reexpand(adapter, from : Int32) : Nil
  CrymbleUI::Theme.set(:dark)
  renderer = CrymbleUI::Testing::TestRenderer.new(700, 950)
  app = TestApp.new
  window = CrymbleUI::Window.new("T", 700, 950)
  panel = CrymbleUI::WindowPanel.new("Shape", 20.0, 20.0, 520.0, 720.0)
  vstack = CrymbleUI::VStack.new(spacing: 4.0)
  vstack.add_child(CrymbleUI::Button.new("Header") { })
  tree = CrymbleUI::TreeNode.new("Perspective", expanded: true)
  matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "m")
  inner_exp = CrymbleUI::Expanded.new
  inner_exp.add_child(matrix)
  tree.add_child(inner_exp)
  outer_exp = CrymbleUI::Expanded.new
  outer_exp.add_child(tree)
  vstack.add_child(outer_exp)
  panel.add_child(vstack)
  window.add_child(panel)
  app.root_widget = window
  renderer.settle_rendering(app)
  tree.toggle # collapse (matrix + its cells → 0×0)
  renderer.render_frame(app)
  matrix.bounds.height.should eq(0.0) # instrument: the matrix really collapsed
  tree.toggle # re-expand back to the SAME size
  renderer.render_frame(app)
  gg_judge(renderer, app, matrix, from)
end

describe "VirtualMatrix grow-ghost: top rows survive collapse → expand → re-grow" do
  # Pinned first row and column: the content cells must come back too, not only the sticky ones
  it "paints the body after a plain collapse → re-expand with a pinned row and column" do
    gg_reexpand(PinnedCellAdapter.new, 1)
  end

  it "paints the top rows after a collapse zeros their cell bounds and the panel re-grows" do
    CrymbleUI::Theme.set(:dark)
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 950)
    app = TestApp.new
    window = CrymbleUI::Window.new("T", 700, 950)
    panel = CrymbleUI::WindowPanel.new("Shape", 20.0, 20.0, 520.0, 720.0)
    vstack = CrymbleUI::VStack.new(spacing: 4.0)
    vstack.add_child(CrymbleUI::Button.new("Header") { })
    tree = CrymbleUI::TreeNode.new("Perspective", expanded: true)
    matrix = CrymbleUI::VirtualMatrix.new(CellAdapter.new, id: "m")
    inner_exp = CrymbleUI::Expanded.new
    inner_exp.add_child(matrix)
    tree.add_child(inner_exp)
    outer_exp = CrymbleUI::Expanded.new
    outer_exp.add_child(tree)
    vstack.add_child(outer_exp)
    panel.add_child(vstack)
    window.add_child(panel)
    app.root_widget = window
    renderer.settle_rendering(app)

    # collapse → shrink → expand (auto-grows) → resize taller. One render per action (no settle —
    # settle's extra frames would heal a transient).
    ex = panel.x + panel.width / 2.0
    tree.toggle # collapse — zeros the matrix cells' bounds
    renderer.render_frame(app)
    gg_top_cells(matrix).all? { |cell| cell.bounds.width == 0.0 }.should be_true # instrument: zeroed
    panel.on_mouse_down(CrymbleUI::Vec2.new(ex, panel.y + panel.height - 3.0))
    panel.on_mouse_move(CrymbleUI::Vec2.new(ex, panel.y + 40.0)) # shrink small
    renderer.render_frame(app)
    panel.on_mouse_up(CrymbleUI::Vec2.new(ex, panel.y + 40.0))
    renderer.render_frame(app)
    tree.toggle # expand — auto-grows
    renderer.render_frame(app)
    panel.on_mouse_down(CrymbleUI::Vec2.new(ex, panel.y + panel.height - 3.0))
    panel.on_mouse_move(CrymbleUI::Vec2.new(ex, panel.y + 760.0)) # resize taller (the grow frame)
    renderer.render_frame(app)

    # The top rows (0..4) must show in the grow frame, not be dropped (before the fix: blank top).
    gg_judge(renderer, app, matrix)
  end

  # The uncovered scenario: a PLAIN collapse → expand (no intervening shrink/resize). The matrix goes
  # 0 → full directly; the zero size is never rendered (a culled layer early-bails without stamping
  # @last_rendered_bounds), so size_changed? reads false on the way back and the grow-repaint path
  # never fires → the whole viewport body is dropped (only a sticky Rank column would survive in the
  # app). On SFML the RenderTexture shows this as blank; headless retains its pixel array, so pixels alone
  # cannot guard it on a texture layer: gg_judge asks that layer's frame disposition too (see the header).
  it "paints the body after a plain collapse → re-expand (no resize in between)" do
    CrymbleUI::Theme.set(:dark)
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 950)
    app = TestApp.new
    window = CrymbleUI::Window.new("T", 700, 950)
    panel = CrymbleUI::WindowPanel.new("Shape", 20.0, 20.0, 520.0, 720.0)
    vstack = CrymbleUI::VStack.new(spacing: 4.0)
    vstack.add_child(CrymbleUI::Button.new("Header") { })
    tree = CrymbleUI::TreeNode.new("Perspective", expanded: true)
    matrix = CrymbleUI::VirtualMatrix.new(CellAdapter.new, id: "m")
    inner_exp = CrymbleUI::Expanded.new
    inner_exp.add_child(matrix)
    tree.add_child(inner_exp)
    outer_exp = CrymbleUI::Expanded.new
    outer_exp.add_child(tree)
    vstack.add_child(outer_exp)
    panel.add_child(vstack)
    window.add_child(panel)
    app.root_widget = window
    renderer.settle_rendering(app)

    tree.toggle # collapse (matrix + its cells → 0×0)
    renderer.render_frame(app)
    matrix.bounds.height.should eq(0.0) # instrument: the matrix really collapsed
    tree.toggle # re-expand back to the SAME size — no resize
    renderer.render_frame(app)

    gg_judge(renderer, app, matrix)
  end
end
