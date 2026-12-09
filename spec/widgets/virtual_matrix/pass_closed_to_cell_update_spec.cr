require "../../spec_helper"
require "../../../src/crymble-ui"
require "../../../src/testing/test_renderer"

# A DETACH PASS IS CLOSED TO ITS OWN CELL UPDATE (MATRIX_LAWS, "Cells"). A cell that leaves has its open edit committed
# (detach_cell) - adapter code, run inside the pass. An adapter that refits on its write (fit_cell_to_content, as an
# auto-sizing host does) changes the geometry from there, and the refit's cell update must wait until the pass has
# released what it detached: run inside it, it releases the pass's other cells too early (a runtime_assert). Each
# pass that can meet an open edit is driven here through App with a refitting adapter: the matrix leaving for good
# (its root replaced, its popup closed), the edited cell scrolled out of view, a cell invalidation of it.

private class PcuAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter
  getter log = [] of {Int32, Int32, String}
  getter data = {} of {Int32, Int32} => String
  property on_assign : Proc(Int32, Int32, Nil)? = nil

  def row_count : Int32
    60
  end

  def col_count : Int32
    3
  end

  def cell_read(row : Int32, col : Int32) : String
    @data[{row, col}]? || "R#{row}C#{col}"
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: cell_read(row, col), mode: CrymbleUI::TextInputMode::QuickEntry)
  end

  def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
    @log << {row, col, value}
    @data[{row, col}] = value
    on_assign.try(&.call(row, col))
    {row, col}
  end
end

private class PcuApp < CrymbleUI::App
  getter adapter = PcuAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("P", 600, 300)
    matrix = CrymbleUI::VirtualMatrix.new(@adapter, id: "pcu_matrix")
    matrix.auto_size = true
    window.add_child(matrix)
    window
  end
end

private REFIT_WIDTH = 420.0

# The host's refit on its own write: the written cell's column grows to REFIT_WIDTH
private def pcu_refitting(app : CrymbleUI::App, adapter : PcuAdapter) : Nil
  adapter.on_assign = ->(row : Int32, col : Int32) do
    app.find("pcu_matrix").as?(CrymbleUI::VirtualMatrix).try(&.fit_cell_to_content(row, col, REFIT_WIDTH, 14.0, 1))
    nil
  end
end

# "XY" typed into the cursor cell (0, 0)
private def pcu_type(matrix : CrymbleUI::Widget) : Nil
  fm = CrymbleUI::Widget.focus_manager
  fm.focus(matrix)
  fm.handle_text_input('X')
  fm.handle_text_input('Y')
end

private def pcu_app : {PcuApp, CrymbleUI::Testing::TestRenderer}
  app = PcuApp.new
  app.build_tree
  r = CrymbleUI::Testing::TestRenderer.new(600, 300)
  r.settle_rendering(app)
  pcu_refitting(app, app.adapter)
  pcu_type(app.find("pcu_matrix").not_nil!)
  app.adapter.log.should be_empty # instrument: not committed yet
  {app, r}
end

describe "a detach pass meeting an edit whose commit refits the grid" do
  # RED on HEAD: the release's commit refits, the refit's cell update runs inside leaving_for_good's pass and
  # releases the pass's other cells early - runtime_assert "N detached cell(s) never reached release_detached"
  it "lets the matrix leave for good when a second build_tree replaces its root: no raise, one commit" do
    app, r = pcu_app
    app.build_tree
    app.adapter.log.should eq([{0, 0, "XY"}])
    r.settle_rendering(app)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end

  # A control on HEAD (passes): the outside click's focus change commits the edit before the popup's matrix leaves
  # - the close's pass meets no open edit. Kept: the same gesture with the refitting adapter must stay quiet
  it "lets the matrix leave for good when an outside click closes its popup: no raise, one commit" do
    adapter = PcuAdapter.new
    window = CrymbleUI::Window.new("P", 600, 300)
    app = TestApp.new
    app.root_widget = window
    r = CrymbleUI::Testing::TestRenderer.new(600, 300)
    r.settle_rendering(app)
    popup = CrymbleUI::Popup.new(width: 500.0, height: 250.0, padding: 0.0)
    matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "pcu_matrix")
    matrix.auto_size = true
    popup.add_child(matrix)
    popup.on_click_outside_callback = -> { window.remove_overlay(popup); nil }
    window.add_overlay(popup)
    window.mark_needs_layout
    r.settle_rendering(app)
    pcu_refitting(app, adapter)
    pcu_type(matrix)
    adapter.log.should be_empty # instrument
    app.handle_mouse_down(CrymbleUI::Vec2.new(590.0, 290.0))
    app.handle_mouse_up(CrymbleUI::Vec2.new(590.0, 290.0))
    adapter.log.should eq([{0, 0, "XY"}])
    r.settle_rendering(app)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end

  # RED on HEAD: the sweep detaches the edited cell, its commit refits and re-enters. With the guard the refit lands
  # after the sweep: column 0's live cells (the viewport and its buffer) all show one width, the grown one
  it "scrolls the edited cell out of view: no raise, one commit, and the live cells show the grown column" do
    app, r = pcu_app
    matrix = app.find("pcu_matrix").as(CrymbleUI::VirtualMatrix)
    before = matrix.active_cells[{0, 0}].bounds.width
    at = CrymbleUI::Vec2.new(matrix.absolute_bounds.x + 40.0, matrix.absolute_bounds.y + 40.0)
    12.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -10.0), at); r.settle_rendering(app) }
    app.adapter.log.should eq([{0, 0, "XY"}])
    matrix.active_cells.has_key?({0, 0}).should be_false # instrument: the edited cell left
    widths = matrix.active_cells.select { |rc, _| rc[1] == 0 }.map { |_, cell| cell.bounds.width }.uniq
    widths.size.should eq(1)
    (widths.first > before + 100.0).should be_true
  end

  # RED on HEAD: a cell invalidation of the edited cell (another write announced to it) detaches it in
  # flush_cell_invalidations; its commit refits and re-enters (inside a frame: the frame swallows the invariant and
  # the spec_helper's swallowed-frame check fails the example)
  it "lets a cell invalidation detach the edited cell: no raise, one commit" do
    app, r = pcu_app
    app.adapter.invalidate_cell!(0, 0)
    r.settle_rendering(app)
    app.adapter.log.should eq([{0, 0, "XY"}])
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end
