require "../../spec_helper"
require "../../../src/crymble-ui"
require "../../../src/testing/test_renderer"
require "../../../src/testing/configurable_matrix_adapter"

# A WIDGET INSIDE A STICKY HEADER CELL REPAINTS IN THE STICKY BAND. A header cell is painted into its sticky layer (its
# render_layer), and so is everything inside it: a checkbox in a row of a header cell that app code checks must mark
# THAT layer dirty. It used to walk up to the matrix's content layer, so the band kept the unchecked box.
#
# The oracle is a fresh render of the end state; the cache validator does not cover sticky layers.

# Row 0 is the sticky column header (one cell across the three columns, top-left {0, 0}); {2, 1} a data cell. Both
# hold an HStack of a label and a checkbox.
private class StickyNestedAdapter < ConfigurableMatrixAdapter
  getter boxes = {} of {Int32, Int32} => CrymbleUI::Checkbox

  def initialize(@checked : Bool)
    super(0, 1, 1, 1, 8, 3)
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    return super unless {row, col} == {0, 0} || {row, col} == {2, 1}
    line = CrymbleUI::HStack.new(spacing: 2.0)
    box = CrymbleUI::Checkbox.new("", checked: @checked)
    line.add_child(CrymbleUI::Text.new("include"))
    line.add_child(box)
    @boxes[{row, col}] = box
    line
  end
end

private class StickyNestedApp < CrymbleUI::App
  getter adapter : StickyNestedAdapter

  def initialize(checked : Bool)
    super()
    @adapter = StickyNestedAdapter.new(checked)
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Sticky", 600, 400)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "m"))
    window
  end
end

private def sticky_settled(checked : Bool) : StickyNestedApp
  app = StickyNestedApp.new(checked)
  app.build_tree
  CrymbleUI::Testing::TestRenderer.new(600, 400).tap(&.settle_rendering(app))
  app
end

# The pixels of the layer that paints `cell`'s checkbox
private def sticky_band(app : StickyNestedApp, cell : {Int32, Int32}) : Array(UInt32)
  backend = app.adapter.boxes[cell].painting_layer.not_nil!.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
  backend.capture_region_pixels(0, 0, backend.width, backend.height)
end

describe "a widget nested in a sticky header cell" do
  {({0, 0}), ({2, 1})}.each do |cell|
    it "shows the checkbox app code checked (#{cell == {0, 0} ? "sticky header" : "data cell, control"})" do
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
      app = StickyNestedApp.new(false)
      app.build_tree
      renderer.settle_rendering(app)
      app.adapter.boxes[cell].checked = true
      renderer.settle_rendering(app)

      shown = sticky_band(app, cell)
      expected = sticky_band(sticky_settled(true), cell)
      shown.size.should eq expected.size
      shown.zip(expected).count { |(a, b)| a != b }.should eq 0
    end
  end
end
