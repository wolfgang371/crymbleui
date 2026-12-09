require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# Bug: Rulers don't update when navigating with cursor keys.
# Root cause (then): snap_to_cursor changed scroll_offset but did not mark the rulers (the wheel did). The rulers
# now read their axis's scroll Source (ruler_scroll_x / _y), which every scroll writer goes through.

# Simple adapter with enough rows/cols to require scrolling
class RulerNavTestAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def initialize(@data_rows : Int32 = 30, @data_cols : Int32 = 30)
    @total_rows = 2 + @data_rows   # 2 sticky header rows
    @total_cols = 2 + @data_cols   # 2 sticky header cols
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    rows = (2...@total_rows).to_a + [1, 0]
    cols = (2...@total_cols).to_a + [1, 0]
    {rows, cols}
  end

  def get_sizes : {Array(Float64), Array(Float64)}
    row_heights = Array.new(@total_rows) { |r| r < 2 ? 1.5 : 1.0 }
    col_widths = Array.new(@total_cols) { |c| c < 2 ? 3.0 : 5.0 }
    {row_heights, col_widths}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("(#{row},#{col})")
  end
end

private def setup_ruler_nav_matrix(viewport_height = 200)
  adapter = RulerNavTestAdapter.new
  matrix = CrymbleUI::VirtualMatrix.new(adapter: adapter, id: "ruler_nav")

  app = TestApp.new
  app.root_widget = matrix
  app.build_tree

  renderer = CrymbleUI::Testing::TestRenderer.new(600, viewport_height)
  renderer.settle_rendering(app)

  CrymbleUI::Widget.focus_manager.focus(matrix)

  {matrix, app, renderer}
end

# The ruler widget a layer holds, by its id suffix ("_row_ruler" / "_col_ruler").
private def ruler_on(layer : CrymbleUI::Layer, suffix : String) : CrymbleUI::Widget
  layer.widgets.find! { |w| w.id.to_s.ends_with?(suffix) }
end

# Layout arithmetic for RulerNavTestAdapter at the default frame height 20: rulers 20px (top) and
# 40px (left); the 2 sticky header rows are 33px (3 + 1.5*20), the 2 sticky header cols 63px
# (3 + 3.0*20); data rows 23px (3 + 1.0*20), data cols 103px (3 + 5.0*20).
private RULER_NAV_DATA_TOP  = 20.0 + 2 * 33.0  # where data row 2 starts, unscrolled
private RULER_NAV_DATA_LEFT = 40.0 + 2 * 63.0  # where data col 2 starts, unscrolled

describe CrymbleUI::VirtualMatrix do
  describe "Ruler update on cursor key navigation" do
    it "row ruler numbers follow the grid after a cursor-key vertical scroll" do
      matrix, app, renderer = setup_ruler_nav_matrix(viewport_height: 200)
      row_ruler = ruler_on(matrix.content_scroll_view.not_nil!.sticky_col_layer.not_nil!, "_row_ruler")

      # Navigate down through the focus manager, as the keyboard does, enough to force a scroll.
      30.times do
        CrymbleUI::Widget.focus_manager.handle_key_down(SF::Keyboard::Key::Down, control: false, shift: false)
      end
      renderer.settle_rendering(app)

      row = matrix.cursor_rc[0]
      scroll = matrix.scroll_offset.y
      scroll.should be > 23.0 # the grid scrolled by more than a row, so a stale ruler is told apart

      # The cursor row's number, and its lower border where the grid now paints that row:
      # data row `row` ends at DATA_TOP + (row - 1) * 23 in content space, minus the scroll.
      prims = row_ruler.get_primitives(row_ruler.bounds)
      labels = prims.select(CrymbleUI::DrawText).map(&.as(CrymbleUI::DrawText).text)
      labels.should contain("#{row + 1}")
      border_y = RULER_NAV_DATA_TOP + (row - 1) * 23.0 - scroll
      borders = prims.select(CrymbleUI::DrawLine).map(&.as(CrymbleUI::DrawLine).from.y)
      borders.any? { |y| (y - border_y).abs <= 1.0 }.should be_true,
        "no row ruler border at y=#{border_y} for the cursor row #{row} (scroll #{scroll}): #{borders}"
    end

    it "column ruler labels follow the grid after a cursor-key horizontal scroll" do
      matrix, app, renderer = setup_ruler_nav_matrix(viewport_height: 400)
      col_ruler = ruler_on(matrix.content_scroll_view.not_nil!.sticky_row_layer.not_nil!, "_col_ruler")

      30.times do
        CrymbleUI::Widget.focus_manager.handle_key_down(SF::Keyboard::Key::Right, control: false, shift: false)
      end
      renderer.settle_rendering(app)

      col = matrix.cursor_rc[1]
      scroll = matrix.scroll_offset.x
      scroll.should be > 103.0 # the grid scrolled by more than a column

      prims = col_ruler.get_primitives(col_ruler.bounds)
      labels = prims.select(CrymbleUI::DrawText).map(&.as(CrymbleUI::DrawText).text)
      labels.should contain("c#{col + 1}")
      border_x = RULER_NAV_DATA_LEFT + (col - 1) * 103.0 - scroll
      borders = prims.select(CrymbleUI::DrawLine).map(&.as(CrymbleUI::DrawLine).from.x)
      borders.any? { |x| (x - border_x).abs <= 1.0 }.should be_true,
        "no column ruler border at x=#{border_x} for the cursor column #{col} (scroll #{scroll}): #{borders}"
    end
  end
end
