require "../../spec_helper"
require "../../../src/crymble-ui"
require "../../../src/testing/test_renderer"

# A layout that sweeps the edited cell out of the matrix's cells (its box shrank) commits the edit inside the
# matrix's own layout (update_visible_cells -> detach_cell), and a host that refits on its write moves the lines from
# there. The lines it moved are served by the layout flush the enclosing layout ends in - never by a layout of the
# matrix inside its own, at the constraints it is being laid out away from.

private class RilAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter
  getter log = [] of {Int32, Int32, String}
  property on_assign : Proc(Int32, Int32, Nil)? = nil

  def row_count : Int32
    60
  end

  def col_count : Int32
    3
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end

  def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
    @log << {row, col, value}
    on_assign.try(&.call(row, col))
    {row, col}
  end
end

# A matrix noting the deepest nesting of its own layouts
class RilMatrix < CrymbleUI::VirtualMatrix
  @depth = 0
  property deepest = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @depth += 1
    @deepest = {@deepest, @depth}.max
    begin
      super
    ensure
      @depth -= 1
    end
  end
end

private class RilApp < CrymbleUI::App
  getter adapter = RilAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("R", 600, 600)
    window.add_child(RilMatrix.new(@adapter, id: "m").tap(&.auto_size = true))
    window
  end

  def matrix : RilMatrix
    find("m").not_nil!.as(RilMatrix)
  end
end

describe "an edit swept out of the matrix by its own layout, whose commit refits the grid" do
  it "lays the matrix out once more after its layout, at its new box - none inside it" do
    app = RilApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(600, 600)
    r.settle_rendering(app)
    m = app.matrix
    app.adapter.on_assign = ->(row : Int32, col : Int32) { m.fit_cell_to_content(row, col, 420.0, 14.0, 1); nil }
    last = m.active_cells.keys.max_by(&.[0])[0] # the lowest live row: the shrink sweeps it out
    m.set_cursor_from_cell({last, 0})
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(m)
    fm.handle_text_input('X')
    app.adapter.log.should be_empty # the instrument: the edit is open
    m.deepest = 0
    r.resize(600, 120)
    r.settle_rendering(app)
    app.adapter.log.should eq([{last, 0, "X"}]) # committed by the sweep
    m.active_cells.has_key?({last, 0}).should be_false
    m.deepest.should eq(1)
    m.bounds.height.should be < 120.0
    m.content_layer.not_nil!.bounds.height.should be <= m.bounds.height
  end
end
