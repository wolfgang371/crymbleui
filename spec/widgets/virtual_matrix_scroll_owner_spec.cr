require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"

# A matrix's scroll is its chrome view's: one value, never a copy synced at the next layout

private class ScrollOwnerAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def initialize(@rows : Int32, @cols : Int32)
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...@rows).to_a, (0...@cols).to_a}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    TestVisibleCell.new("R#{row}C#{col}")
  end
end

private def so_matrix
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  matrix = CrymbleUI::VirtualMatrix.new(ScrollOwnerAdapter.new(200, 30), id: "so")
  app.root_widget = matrix
  renderer.settle_rendering(app)
  {renderer, app, matrix}
end

describe "a matrix's scroll" do
  it "is its view's offset as soon as the view's is written" do
    _, _, matrix = so_matrix
    matrix.content_scroll_view.not_nil!.scroll_offset = CrymbleUI::Vec2.new(0.0, 90.0)
    matrix.scroll_offset.should eq(CrymbleUI::Vec2.new(0.0, 90.0))
  end

  it "is what its view shows as soon as the matrix's is written" do
    _, _, matrix = so_matrix
    matrix.scroll_offset = CrymbleUI::Vec2.new(40.0, 120.0)
    matrix.content_scroll_view.not_nil!.scroll_offset.should eq(CrymbleUI::Vec2.new(40.0, 120.0))
  end

  it "shows the cells at a view offset written from outside once the frame is settled" do
    renderer, app, matrix = so_matrix
    matrix.content_scroll_view.not_nil!.scroll_offset = CrymbleUI::Vec2.new(0.0, 900.0)
    renderer.settle_rendering(app)
    rows = matrix.@active_cells.keys.map(&.[0])
    rows.min.should be > 0
    matrix.@content_layer.not_nil!.scroll_offset.should eq(CrymbleUI::Vec2.new(0.0, 900.0))
  end
end
