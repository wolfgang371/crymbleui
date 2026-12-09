require "../../spec_helper"
require "../../support/matrix_damage_support"

# A reload (invalidate_all!) that keeps the line counts can still move everything the matrix's layout derives from its
# lines: the bars (whether the content overflows), the rulers' extents (they span the cells' area), the sticky bands
# (they exist for sticky lines or rulers). The matrix's geometry after a reload is what its layout makes of the new
# lines - on a kept instance and on the one a rebuild makes, which lays out once, on the reload's lines.

class ReloadGeometryMatrix < Vmd::Matrix
  class_property layouts = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    ReloadGeometryMatrix.layouts += 1
    super
  end
end

class ReloadGeometryApp < CrymbleUI::App
  getter adapter : Vmd::Adapter

  def initialize(rows : Int32, cols : Int32, @rulers : Bool = true, @shrink : Bool = false,
                 @auto_size : Bool = false, sticky : Int32 = 0)
    super()
    @adapter = Vmd::Adapter.new(rows, cols, sticky: sticky)
  end

  def build : CrymbleUI::Widget
    ReloadGeometryMatrix.new(@adapter, id: "m").tap do |m|
      m.show_rulers = @rulers
      m.shrink_to_content = @shrink
      m.auto_size = @auto_size
    end
  end

  def matrix : ReloadGeometryMatrix
    find("m").not_nil!.as(ReloadGeometryMatrix)
  end
end

private def rg_settled(rows : Int32, cols : Int32, rulers : Bool = true, shrink : Bool = false,
                       auto_size : Bool = false, sticky : Int32 = 0) : {ReloadGeometryApp, CrymbleUI::Testing::TestRenderer}
  app = ReloadGeometryApp.new(rows, cols, rulers, shrink, auto_size, sticky)
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  renderer.settle_rendering(app)
  {app, renderer}
end

# The cells' area (the content layer, the bars' room off the matrix) and the column ruler's width over it
private def rg_ruler_and_cells(app : ReloadGeometryApp) : {Float64, Float64}
  m = app.matrix
  {m.col_ruler_widget.not_nil!.bounds.width, m.content_layer.not_nil!.bounds.width}
end

# Row 0 made far taller than the view: the content overflows, the vertical bar takes its room off the cells
private def rg_tall_first_row(app : ReloadGeometryApp) : Nil
  app.adapter.line_sizes = { {0 => 200.0}, {} of Int32 => Float64 }
  app.adapter.invalidate_all!
end

describe "a reload that keeps the line counts" do
  it "re-lays the column ruler over the cells' area when the bar appears (a kept instance)" do
    app, renderer = rg_settled(5, 3)
    ruler, cells = rg_ruler_and_cells(app)
    ruler.should eq(cells) # the instrument: the ruler spans the cells' area
    rg_tall_first_row(app)
    3.times { renderer.render_frame(app) }
    ruler2, cells2 = rg_ruler_and_cells(app)
    cells2.should be < cells # the bar appeared
    ruler2.should eq(cells2)
  end

  it "lays the rebuilt matrix out once, on the reload's lines" do
    app, renderer = rg_settled(5, 3)
    _, cells = rg_ruler_and_cells(app)
    ReloadGeometryMatrix.layouts = 0
    rg_tall_first_row(app)
    app.request_rebuild
    3.times { renderer.render_frame(app) }
    ruler2, cells2 = rg_ruler_and_cells(app)
    cells2.should be < cells
    ruler2.should eq(cells2)
    ReloadGeometryMatrix.layouts.should eq(1)
  end

  it "creates the sticky band a line made sticky asks for (no rulers, a kept instance)" do
    app, renderer = rg_settled(30, 8, rulers: false)
    app.matrix.content_scroll_view.not_nil!.sticky_row_layer.should be_nil # the instrument: no band yet
    app.adapter.sticky = 1
    app.adapter.invalidate_all!
    3.times { renderer.render_frame(app) }
    app.matrix.content_scroll_view.not_nil!.sticky_row_layer.should_not be_nil
  end

  it "lays a rebuilt matrix sized to its content out once (its size answers the lines it shows)" do
    app, renderer = rg_settled(5, 3, shrink: true)
    ReloadGeometryMatrix.layouts = 0
    app.adapter.seed += 1
    app.adapter.invalidate_all!
    app.request_rebuild
    3.times { renderer.render_frame(app) }
    ReloadGeometryMatrix.layouts.should eq(1)
  end

  it "sizes a matrix sized to its content to the lines a reload gave it" do
    app, renderer = rg_settled(5, 3, shrink: true)
    before = app.matrix.bounds.height
    rg_tall_first_row(app)
    3.times { renderer.render_frame(app) }
    app.matrix.bounds.height.should be > before
  end
end

# Every reload ends in the same check of what the layout derives from the lines, whatever the row count: a reload to
# no rows is one, for a matrix that sizes its lines to their content too.
describe "an auto-sized matrix reloaded to no rows" do
  it "shrinks when it is sized to its content" do
    app, renderer = rg_settled(5, 3, shrink: true, auto_size: true)
    before = app.matrix.bounds.height
    app.adapter.rows = 0
    app.adapter.invalidate_all!
    3.times { renderer.render_frame(app) }
    app.matrix.bounds.height.should be < before
  end

  it "drops its bar, its scroll range and the band of its sticky row" do
    app, renderer = rg_settled(60, 3, rulers: false, auto_size: true, sticky: 1)
    sv = app.matrix.content_scroll_view.not_nil!
    app.matrix.scroll_offset = CrymbleUI::Vec2.new(0.0, 300.0)
    3.times { renderer.render_frame(app) }
    # the instrument: the rows overflow, the view is scrolled, the sticky row has its band
    sv.needs_vertical_scrollbar?.should be_true
    app.matrix.scroll_offset.y.should be > 0.0
    sv.sticky_row_layer.should_not be_nil
    app.adapter.rows = 0
    app.adapter.invalidate_all!
    3.times { renderer.render_frame(app) }
    sv.needs_vertical_scrollbar?.should be_false
    sv.content_size.height.should eq(0.0)
    app.matrix.scroll_offset.y.should eq(0.0)
    sv.sticky_row_layer.should be_nil
  end
end

describe "a fit between a reload's announce and its flush" do
  it "lays nothing out on the lines the reload replaces" do
    app, renderer = rg_settled(5, 3, auto_size: true)
    ReloadGeometryMatrix.layouts = 0
    app.adapter.invalidate_all!
    app.matrix.fit_cell_to_content(0, 1, 400.0, 14.0, 1) # a host's refit on a write: a wider column
    ReloadGeometryMatrix.layouts.should eq(0)
    3.times { renderer.render_frame(app) }
    # the reload re-measured every line to what it was: the lines its last layout derived from did not move
    ReloadGeometryMatrix.layouts.should eq(0)
  end
end

# A column laying out a matrix sized to its content above a sibling, as a panel's form does
class ReloadGeometryColumn < CrymbleUI::VStack
  class_property layouts = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    ReloadGeometryColumn.layouts += 1
    super
  end
end

class ReloadGeometryColumnApp < CrymbleUI::App
  getter adapter = Vmd::Adapter.new(5, 3)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Reload", Vmd::W, Vmd::H)
    panel = CrymbleUI::WindowPanel.new("Form", 10.0, 10.0, 420.0, 400.0, id: "form")
    column = ReloadGeometryColumn.new(spacing: 0.0)
    column.add_child(ReloadGeometryMatrix.new(@adapter, id: "m").tap(&.shrink_to_content = true))
    column.add_child(CrymbleUI::Text.new("below", id: "below"))
    panel.add_child(column)
    window.add_child(panel)
    window
  end

  def matrix : ReloadGeometryMatrix
    find("m").not_nil!.as(ReloadGeometryMatrix)
  end
end

# `w` is in the tree of `root` (the told list is the process's: other examples' trees leave theirs)
private def rg_in_tree?(w : CrymbleUI::Widget, root : CrymbleUI::Widget) : Bool
  node = w
  while node
    return true if node.same?(root)
    node = node.parent
  end
  false
end

describe "a matrix sized to its content, in a column, whose reload makes a row taller" do
  it "moves the sibling below it in the frame of the reload, and lays the column out once - none left for later" do
    app = ReloadGeometryColumnApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
    renderer.settle_rendering(app)
    below = app.find("below").not_nil!
    before = app.matrix.bounds.height
    below.absolute_bounds.y.should eq(app.matrix.absolute_bounds.bottom) # the instrument: the sibling sits below it
    ReloadGeometryColumn.layouts = 0
    app.adapter.line_sizes = { {0 => 3.0}, {} of Int32 => Float64 }
    app.adapter.invalidate_all!
    renderer.render_frame(app)
    app.matrix.bounds.height.should be > before
    below.absolute_bounds.y.should eq(app.matrix.absolute_bounds.bottom)
    # the matrix's size moved in the render phase: who laid it out is laid out in that same flush, and not told again
    CrymbleUI::Widget.pending_layouts.select { |w| rg_in_tree?(w, app.root.not_nil!) }.should be_empty
    2.times { renderer.render_frame(app) }
    ReloadGeometryColumn.layouts.should eq(1)
  end
end
