require "../../spec_helper"
require "../../../src/testing/driver"
require "../../../src/testing/configurable_matrix_adapter"

# A CHARACTER TYPED ON A READ-ONLY CELL IS IGNORED. A grid's cursor can rest on a cell that takes no text (a plain Text
# cell of a default grid, a FileDialog's Size or Date column): the keystroke has nowhere to go, as on any read-only
# widget. It used to fall through to the invariant written for "the cursor has no cell at all" and raise.

private class ReadOnlyGridApp < CrymbleUI::App
  def initialize(@grid : -> CrymbleUI::Widget)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("ReadOnly", 600, 400)
    window.add_child(@grid.call)
    window
  end
end

private def read_only_driver(&grid : -> CrymbleUI::Widget) : CrymbleUI::Testing::Driver
  CrymbleUI::Testing::Driver.new(ReadOnlyGridApp.new(grid), 600, 400)
end

# Rows 1-2 of column 1 are one merged region; its cells read-only (Text) or editable (the adapter's TextInputs)
private class MergedColumnAdapter < ConfigurableMatrixAdapter
  def initialize(@editable : Bool)
    super(0, 0, 1, 1, 6, 3)
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    return { {1, 1}, {2, 1} } if col == 1 && (row == 1 || row == 2)
    super
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @editable ? super : CrymbleUI::Text.new("#{row}.#{col}")
  end
end

private def dir_info : File::Info
  File.info(Dir.tempdir)
end

private def file_info : File::Info
  File.info(__FILE__)
end

describe "typing on a read-only grid cell" do
  it "is ignored on a default grid's Text cell" do
    driver = read_only_driver { CrymbleUI::VirtualMatrix.new(10, 4, id: "grid").as(CrymbleUI::Widget) }
    driver.click_cell("grid", 2, 1)
    driver.type("x")
    driver.cell_text("grid", 2, 1).should eq "2,1"
    driver.cursor("grid").should eq({2, 1})
    driver.press("Down") # the grid still answers the keyboard
    driver.cursor("grid").should eq({3, 1})
  end

  it "is ignored on a file list's Size column" do
    driver = read_only_driver do
      adapter = CrymbleUI::Widgets::DirBrowser::MatrixAdapter.new
      adapter.items = [{"sub/", "", "", dir_info}, {"notes.txt", "1.2 KB", "2026-10-26", file_info}]
      CrymbleUI::VirtualMatrix.new(adapter, id: "files").as(CrymbleUI::Widget)
    end
    driver.click_cell("files", 2, 1)
    driver.type("5")
    driver.cell_text("files", 2, 1).should eq "1.2 KB"
    driver.press("Right")
    driver.cursor("files").should eq({2, 2})
  end

  # The cursor on a merged region's lower cell, which holds no widget of its own: the region's widget answers
  {false, true}.each do |editable|
    it "follows the merged region's widget from a cell that is not its top-left (#{editable ? "editable, control" : "read-only"})" do
      driver = read_only_driver do
        CrymbleUI::VirtualMatrix.new(MergedColumnAdapter.new(editable), id: "merged").as(CrymbleUI::Widget)
      end
      driver.click_cell("merged", 3, 1)
      driver.press("Up")
      driver.cursor("merged").should eq({2, 1}) # instrument: the lower cell of the region, not its top-left
      driver.type("x")
      driver.press("Enter") if editable
      if editable
        driver.cell_text("merged", 1, 1).should contain "x"
      else
        driver.cell_text("merged", 1, 1).should eq "1.1"
      end
    end
  end

  it "reaches an editable cell (control)" do
    driver = read_only_driver do
      CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(0, 0, 1, 1, 5, 3), id: "edit").as(CrymbleUI::Widget)
    end
    driver.click_cell("edit", 1, 1)
    driver.type("x")
    driver.press("Enter")
    driver.cell_text("edit", 1, 1).should contain "x"
  end
end
