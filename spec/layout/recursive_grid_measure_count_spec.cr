require "../spec_helper"
require "../../src/layout/recursive_grid"
require "../../src/testing/perf_counters"

# A RecursiveGrid's layout costs one natural-width measure and one measure at its laid-out width per cell, however deep
# its grids nest: a nested grid asked again - by its parent's other pass, by its own layout - answers from what it
# found while nothing below it changed, never by measuring its cells again (which doubled the count per level). A
# change below a grid is measured at the next layout.

# A leaf that counts its measures; its width set at run time marks layout, as every size-changing write does
private class RgcLeaf < CrymbleUI::Widget
  getter measures = 0

  def initialize(@w : Float64 = 30.0)
    super()
  end

  def w=(@w : Float64) : Nil
    mark_needs_layout
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @measures &+= 1
    constraints.constrain(CrymbleUI::Size.new(@w, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, constraints.constrain(CrymbleUI::Size.new(@w, 12.0)))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A leaf as wide as 30 px at the zoom (a text's natural width follows the zoom)
private class RgcZoomLeaf < RgcLeaf
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(30.0 * CrymbleUI::FontSizing.zoom_factor, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end
end

# A chain of `depth` grids, each `[[leaf, the next grid]]`, the last `[[leaf]]`; the leaves outermost first
private def rgc_chain(depth : Int32) : {CrymbleUI::RecursiveGrid, Array(RgcLeaf)}
  leaves = Array.new(depth) { RgcLeaf.new }
  grid = CrymbleUI::RecursiveGrid.new(content: [[leaves.last.as(CrymbleUI::Widget)]])
  (depth - 2).downto(0) do |k|
    grid = CrymbleUI::RecursiveGrid.new(content: [[leaves[k].as(CrymbleUI::Widget), grid.as(CrymbleUI::Widget)]])
  end
  {grid, leaves}
end

private def rgc_loose : CrymbleUI::BoxConstraints
  CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))
end

private def rgc_lay_out(grid : CrymbleUI::RecursiveGrid) : Nil
  grid.layout(rgc_loose, CrymbleUI::Vec2.zero)
end

describe "RecursiveGrid: measure cost per nesting level" do
  it "measures every leaf of a chain of nested grids twice per layout, at every depth" do
    counts = (1..6).map do |depth|
      grid, leaves = rgc_chain(depth)
      rgc_lay_out(grid)
      leaves.map(&.measures)
    end
    counts.should eq((1..6).map { |depth| [2] * depth }) # natural, and at its laid-out width
  end

  it "measures every leaf of a grid of nested rows (no direct leaves) twice per layout, at every depth" do
    counts = (1..6).map do |depth|
      chain, leaves = rgc_chain(depth)
      outer = CrymbleUI::RecursiveGrid.new(content: [[chain.as(CrymbleUI::Widget)]])
      rgc_lay_out(outer)
      leaves.map(&.measures)
    end
    counts.should eq((1..6).map { |depth| [2] * depth })
  end

  it "measures a leaf's change at the next layout, at every level above it, as measure answers (a GUARD)" do
    grid, leaves = rgc_chain(4)
    rgc_lay_out(grid)
    before = grid.bounds.width
    leaves.last.w = 130.0
    rgc_lay_out(grid)
    grid.bounds.width.should eq(before + 100.0)
    grid.bounds.width.should eq(CrymbleUI::Layout.on_grid(grid.measure(rgc_loose).width)) # on the grid, as bounds are
    leaves.last.bounds.width.should eq(130.0)
  end

  it "measures a zoom at the next layout, though it marks only the root (a GUARD)" do
    leaf = RgcZoomLeaf.new
    grid = CrymbleUI::RecursiveGrid.new(content: [[RgcLeaf.new.as(CrymbleUI::Widget),
      CrymbleUI::RecursiveGrid.new(content: [[leaf.as(CrymbleUI::Widget)]]).as(CrymbleUI::Widget)]])
    rgc_lay_out(grid)
    before = leaf.bounds.width
    begin
      CrymbleUI::FontSizing.zoom_in.should be_true
      grid.mark_needs_layout # what a zoom marks: the root, here the outer grid - never the nested one
      rgc_lay_out(grid)
      leaf.bounds.width.should eq(CrymbleUI::Layout.on_grid(30.0 * CrymbleUI::FontSizing.zoom_factor))
      leaf.bounds.width.should_not eq(before)
    ensure
      CrymbleUI::FontSizing.reset_zoom
    end
  end

  it "lays a nested grid out, asked by itself, at the size it measures" do
    inner = CrymbleUI::RecursiveGrid.new(content: [[RgcLeaf.new.as(CrymbleUI::Widget), RgcLeaf.new.as(CrymbleUI::Widget)]])
    CrymbleUI::RecursiveGrid.new(content: [[RgcLeaf.new.as(CrymbleUI::Widget), inner.as(CrymbleUI::Widget)]])
    c = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(100.0, 20.0))
    inner.layout(c, CrymbleUI::Vec2.zero)
    inner.bounds.size.should eq(inner.measure(c))
  end

  # The bytes are this thread's own (PerfCounters' gc_bytes), not GC.stats' process-wide total, where the runtime's
  # monitor thread adds a few KB a second - wall time
  it "allocates, in a grid of nested rows, an amount linear in the cells of a row" do
    bytes = [] of Int64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      bytes = [50, 200].map do |k|
        row = CrymbleUI::RecursiveGrid.new(content: [Array(CrymbleUI::Widget).new(k) { RgcLeaf.new.as(CrymbleUI::Widget) }])
        outer = CrymbleUI::RecursiveGrid.new(content: [[row.as(CrymbleUI::Widget)]])
        counters.measure { rgc_lay_out(outer) }.gc_bytes
      end
      counters.close
    end
    # 4 x the cells: linear is about 4 x the bytes; content-column offsets made per cell made it about 16 x
    (bytes[1] < bytes[0] * 8).should be_true, "#{bytes[0]} bytes at 50 cells, #{bytes[1]} at 200"
  end
end
