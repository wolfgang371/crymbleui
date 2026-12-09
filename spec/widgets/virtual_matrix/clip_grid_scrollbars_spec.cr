require "../../spec_helper"
require "../../../src/testing/driver"
require "../../../src/testing/configurable_matrix_adapter"

# A CLIPPING GRID (shrink_to_content) HAS NO HORIZONTAL AXIS. It cuts off its right-most columns instead of
# scrolling sideways, so its chrome ScrollView must see no content wider than it can show. It used to be handed the
# full width while its vertical bar took 16 px of the viewport: the ScrollView then added a horizontal bar of its own
# (a phantom track over the bottom 16 px of cells, taking their clicks), its content region ended 16 px short of the
# grid, and paging down went 16 px past the grid's own limit.

private class ClipGridApp < CrymbleUI::App
  def initialize(@rows : Int32, @clip : Bool = true)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Clip", 600, 400)
    grid = CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(0, 0, 1, 1, @rows, 3), id: "clip_grid")
    grid.shrink_to_content = @clip
    grid.max_height = 150.0
    window.add_child(grid)
    window
  end
end

private def clip_grid(driver) : CrymbleUI::VirtualMatrix
  driver.find("clip_grid").as(CrymbleUI::VirtualMatrix)
end

private def clip_driver(rows : Int32, clip : Bool = true) : CrymbleUI::Testing::Driver
  CrymbleUI::Testing::Driver.new(ClipGridApp.new(rows, clip), 600, 400)
end

describe "a clipping grid's scrollbars" do
  it "takes a click just above its bottom edge itself (no horizontal track there)" do
    driver = clip_driver(40)
    grid = clip_grid(driver)
    b = grid.viewport_bounds
    driver.app.root.not_nil!.hit_test(CrymbleUI::Vec2.new(b.x + 40.0, b.bottom - 5.0)).should be(grid)
  end

  it "scrolls down by its vertical bar's arrow to its own limit, not past it" do
    driver = clip_driver(40)
    grid = clip_grid(driver)
    view = grid.content_scroll_view.not_nil!
    b = grid.viewport_bounds
    # The down arrow ends the vertical bar: at the bottom, or above a horizontal bar if one is shown.
    gutter = view.needs_horizontal_scrollbar? ? CrymbleUI::ScrollView::SCROLLBAR_WIDTH : 0.0
    arrow = CrymbleUI::Vec2.new(b.right - 8.0, b.bottom - gutter - 8.0)
    previous = -1.0
    200.times do
      break if grid.scroll_offset.y == previous
      previous = grid.scroll_offset.y
      click_at(driver.app, arrow)
      driver.settle
    end
    grid.scroll_offset.y.should be > 0.0 # instrument: the clicks scrolled
    grid.scroll_offset.y.should eq(view.content_size.height - grid.bounds.height)
  end

  it "lets its ScrollView's content region reach the grid's bottom edge" do
    driver = clip_driver(40)
    grid = clip_grid(driver)
    grid.content_scroll_view.not_nil!.sticky_regions[:content].bottom.should eq(grid.bounds.height)
  end

  it "shows no bars when its rows fit (control)" do
    driver = clip_driver(3)
    view = clip_grid(driver).content_scroll_view.not_nil!
    {view.needs_vertical_scrollbar?, view.needs_horizontal_scrollbar?}.should eq({false, false})
  end

  it "keeps a non-clipping grid's vertical bar (control)" do
    driver = clip_driver(40, clip: false)
    view = clip_grid(driver).content_scroll_view.not_nil!
    view.needs_vertical_scrollbar?.should be_true
  end
end
