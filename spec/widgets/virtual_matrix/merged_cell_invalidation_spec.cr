require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"
require "../../../src/testing/driver"

# invalidate_cell!(r, c) refreshes the cell that SHOWS (r, c), whichever constituent of a merged cell the adapter
# names: the top-left, another one, or - for a content compound whose top rows scrolled out - the top-left, though
# the cell's widget then lives at its first visible row.
private class LabelledMerges < MergeableTestAdapter
  getter labels = {} of {Int32, Int32} => String

  def initialize(rows : Int32, cols : Int32, @tall : Bool = false)
    super(rows, cols)
    add_merge({2, 0}, {2, 2})              # a wide one: three columns of row 2
    add_merge({4, 1}, {40, 1}) if @tall # a tall one, longer than the viewport
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new(@labels[{row, col}]? || "#{row},#{col}")
  end

  def cell_natural_size(row : Int32, col : Int32)
    {width: 60.0, height: 20.0, lines: 1}
  end
end

private class GridApp < CrymbleUI::App
  getter grid : CrymbleUI::VirtualMatrix

  def initialize(adapter : LabelledMerges)
    super()
    @grid = CrymbleUI::VirtualMatrix.new(adapter, id: "grid")
  end

  def build : CrymbleUI::Widget
    window("Grid", 400, 200) { vstack { expanded { widget(grid) } } }
  end
end

# The label the grid's widget for `cell` shows (whichever key it lives under), after a settle.
private def shown(app : GridApp, renderer, cell : {Int32, Int32}) : String
  renderer.settle_rendering(app)
  grid = app.grid
  box = grid.get_bounding_box(cell)
  texts = grid.active_cells.compact_map do |key, widget|
    inside = (box[0][0]..box[1][0]).includes?(key[0]) && (box[0][1]..box[1][1]).includes?(key[1])
    widget.as(CrymbleUI::Text).text if inside
  end
  texts.size.should eq 1 # the instrument: exactly one widget shows the merged cell
  texts.first
end

describe "VirtualMatrix#invalidate_cell! on a merged cell" do
  it "refreshes the cell whichever constituent is named" do
    named = { {0, 0} => "by its top-left (the control)", {0, 1} => "by its middle", {0, 2} => "by its last column"}
    named.each do |at, name|
      adapter = LabelledMerges.new(10, 4)
      app = GridApp.new(adapter)
      ui = CrymbleUI::Testing::Driver.new(app, 400, 200)
      renderer = ui.renderer
      shown(app, renderer, {2, 0}).should eq "2,0"
      adapter.labels[{2, 0}] = "new"
      adapter.invalidate_cell!(2, at[1])
      shown(app, renderer, {2, 0}).should eq("new"), "invalidated #{name}"
    end
  end

  it "refreshes a tall compound whose top row scrolled out, named by its top-left" do
    adapter = LabelledMerges.new(50, 4, tall: true)
    app = GridApp.new(adapter)
    ui = CrymbleUI::Testing::Driver.new(app, 400, 200)
    renderer = ui.renderer
    app.grid.scroll_offset = CrymbleUI::Vec2.new(0.0, 200.0) # rows 4.. of the compound are above the viewport
    renderer.settle_rendering(app)
    key = app.grid.active_cells.keys.find { |k| k[1] == 1 && (4..40).includes?(k[0]) }.not_nil!
    key.should_not eq({4, 1}) # the instrument: the widget lives at the first visible row
    adapter.labels[{4, 1}] = "new"
    adapter.invalidate_cell!(4, 1)
    shown(app, renderer, {4, 1}).should eq "new"
  end
end
