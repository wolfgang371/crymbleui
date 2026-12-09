require "../spec_helper"
require "../../src/layout/recursive_grid"
require "../../src/testing/test_renderer"

# A nested grid's column widths are an input of its layout: the outer grid hands each row's grid the shared column
# widths, so the columns line up across rows. When a cell of one row grows and the columns move while the row grids
# keep their total width (the outer grid fills a fixed width), every row grid must take the new widths - a layout
# skip on an unchanged size kept the other row's columns where they were.

# The outer grid laid out at a fixed size, as a parent filling a fixed width lays it out.
private def lay_out(grid : CrymbleUI::RecursiveGrid) : Nil
  grid.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(500.0, 100.0)), CrymbleUI::Vec2.zero)
end

private def cell(name : String) : CrymbleUI::Text
  CrymbleUI::Text.new(name, padding: 2.0)
end

describe "RecursiveGrid: nested grids under shared columns" do
  it "keeps the columns of every row aligned when one cell grows and the total width stays" do
    a = cell("a")
    b = cell("b")
    c = cell("c")
    d = cell("d")
    row0 = CrymbleUI::RecursiveGrid.new(content: [[a.as(CrymbleUI::Widget), b.as(CrymbleUI::Widget)]], spacing: 4.0)
    row1 = CrymbleUI::RecursiveGrid.new(content: [[c.as(CrymbleUI::Widget), d.as(CrymbleUI::Widget)]], spacing: 4.0)
    outer = CrymbleUI::RecursiveGrid.new(content: [[row0.as(CrymbleUI::Widget)], [row1.as(CrymbleUI::Widget)]],
      spacing: 4.0)
    lay_out(outer)
    b.absolute_bounds.x.should eq d.absolute_bounds.x # the instrument: aligned at the start

    c.text = "a much longer c" # column 0 widens; the outer grid fills the same width
    lay_out(outer)
    b.absolute_bounds.x.should eq d.absolute_bounds.x
  end

  it "keeps the rows of every column aligned when one cell grows taller and the total height stays" do
    a = cell("a")
    b = cell("b")
    c = cell("c")
    d = cell("d")
    col0 = CrymbleUI::RecursiveGrid.new(content: [[a.as(CrymbleUI::Widget)], [b.as(CrymbleUI::Widget)]], spacing: 4.0)
    col1 = CrymbleUI::RecursiveGrid.new(content: [[c.as(CrymbleUI::Widget)], [d.as(CrymbleUI::Widget)]], spacing: 4.0)
    outer = CrymbleUI::RecursiveGrid.new(content: [[col0.as(CrymbleUI::Widget), col1.as(CrymbleUI::Widget)]],
      spacing: 4.0)
    lay_out(outer)
    b.absolute_bounds.y.should eq d.absolute_bounds.y # the instrument: aligned at the start

    c.text = "c\nc\nc" # row 0 grows taller; the outer grid fills the same height
    lay_out(outer)
    b.absolute_bounds.y.should eq d.absolute_bounds.y
  end
end
