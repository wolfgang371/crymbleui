require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# Alignment guards: with a STICKY adapter (2 sticky rows + 2 sticky
# cols), the content block must start directly after the sticky band on
# the very first render — and stay there across reconciliation cycles.
#
# History (2026-06-05): an apparent "content offset" during the embrace
# commit-graph spike was hunted through three headless mirror variants
# (all green) while SFML captures kept showing a ~100px shift. The
# resolution: buffers and the live compositor were CORRECT all along —
# capture_composited_frame plain-blitted viewport-cache layers from
# (0,0), shifting their content by the cache margin in every captured
# PNG. The instrument was the bug (fixed via the shared
# Layer#viewport_sample_origin; see spec/core/layer_viewport_sample_spec).
# These examples stay as the headless alignment net that made the
# elimination possible.

# Single-color visible cell (TestVisibleCell with a parameterised color).
class OffsetColorCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@color : CrymbleUI::Color)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    w = constraints.max_width.finite? ? constraints.max_width : 100.0
    h = constraints.max_height.finite? ? constraints.max_height : 20.0
    CrymbleUI::Size.new(w, h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @color)
    end
  end
end

class StickyOffsetAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  TOTAL_ROWS = 12
  TOTAL_COLS =  5
  STICKY     = CrymbleUI::Color.new(0_u8, 200_u8, 0_u8, 255_u8)  # green
  CONTENT    = CrymbleUI::Color.new(220_u8, 0_u8, 0_u8, 255_u8)  # red

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(2...TOTAL_ROWS).to_a + [1, 0], (2...TOTAL_COLS).to_a + [1, 0]}
  end

  def get_sizes : {Array(Float64), Array(Float64)}
    {Array.new(TOTAL_ROWS, 1.0), Array.new(TOTAL_COLS, 4.0)}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    sticky = row < 2 || col < 2
    OffsetColorCell.new(sticky ? STICKY : CONTENT)
  end
end

# DSL-style app: builds a FRESH window + matrix on every build() call,
# so rebuilds go through reconciliation like real apps.
class RebuildOffsetApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("offset rebuild", 700, 360) do
      widget(CrymbleUI::VirtualMatrix.new(adapter: StickyOffsetAdapter.new, id: "offset_rebuild"))
    end
  end
end

# Layout arithmetic for StickyOffsetAdapter at frame height 20 (independent of the renderer):
# the column ruler is 20px and the row ruler 40px; rows are 3 + 1.0*20 = 23px, columns 3 + 4.0*20 = 83px.
# The sticky band is ruler + 2 sticky rows: it ends 20 + 2*23 = 66px below the matrix top, and the
# first content row's box starts right there. The sticky columns end 40 + 2*83 = 206px right of the
# matrix's left edge, so x = left + 226 is inside content column 2.
private OFFSET_BAND_BOTTOM = 20 + 2 * 23
private OFFSET_CONTENT_X   = 40 + 2 * 83 + 20

private def offset_green?(p : CrymbleUI::Color?) : Bool
  !p.nil? && p.g > 150 && p.r < 100
end

private def offset_red?(p : CrymbleUI::Color?) : Bool
  !p.nil? && p.r > 150 && p.g < 100
end

# Scans ONE content column top to bottom: the last sticky-coloured pixel row above the first
# content-coloured one (the sticky band's bottom IN THIS COLUMN), and that first content row.
private def offset_column_scan(renderer, matrix : CrymbleUI::Widget) : {Int32, Int32, Int32, Int32}
  # the fixture's colours must differ from what a shifted content layer would leave showing
  {CrymbleUI::Theme.current.app_background, CrymbleUI::Theme.current.grid_content_background}.each do |bg|
    offset_red?(bg).should be_false
    offset_green?(bg).should be_false
  end
  backend = renderer.backend.as(CrymbleUI::Testing::TestRenderBackend)
  ab = matrix.absolute_bounds
  top = ab.y.to_i
  x = ab.x.to_i + OFFSET_CONTENT_X
  first_red = (top...top + 360).find { |y| offset_red?(backend.get_pixel(x, y)) } || Int32::MAX
  last_green = (top...{first_red, top + 360}.min).select { |y| offset_green?(backend.get_pixel(x, y)) }.max? || -1
  {top, x, last_green, first_red}
end

private def offset_diagnosis(top, x, last_green, first_red)
  "column x=#{x}: sticky(green) ends y #{last_green}, content(red) starts y #{first_red}; " \
  "expected band bottom y #{top + OFFSET_BAND_BOTTOM}"
end

describe "VirtualMatrix content/sticky alignment on first render" do
  it "content block starts directly after the sticky band (no initial offset)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 360)
    app = TestApp.new
    matrix = CrymbleUI::VirtualMatrix.new(adapter: StickyOffsetAdapter.new, id: "offset_test")
    app.root_widget = matrix
    app.build_tree

    constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(700.0, 360.0))
    matrix.layout(constraints, CrymbleUI::Vec2.zero)
    renderer.settle_rendering(app)

    top, x, last_green, first_red = offset_column_scan(renderer, matrix)
    diagnosis = offset_diagnosis(top, x, last_green, first_red)
    last_green.should be >= top, "no sticky row in the content column — #{diagnosis}"

    # The sticky band ends where the arithmetic says, and the content begins within grid
    # spacing (3px, + slack) of it — not ~100px below.
    (top + OFFSET_BAND_BOTTOM - last_green).should be <= 8, diagnosis
    # THE CLAIM: in this content column the first content row starts right at the band's bottom
    # (its box starts there; Int32::MAX = no content at all in the column).
    first_red.should be <= top + OFFSET_BAND_BOTTOM + 3, "content does not start right below the sticky band — #{diagnosis}"
    offset_y = first_red - last_green - 1
    offset_y.should be <= 8, "content starts #{offset_y}px below the sticky band — #{diagnosis}"
  end

  # Same assertion, with the matrix inside a Window widget root and
  # layout driven by the renderer settle (no manual matrix.layout).
  it "content block aligns with the matrix inside a Window root" do
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 360)
    app = TestApp.new
    win = CrymbleUI::Window.new("offset test", 700, 360)
    matrix = CrymbleUI::VirtualMatrix.new(adapter: StickyOffsetAdapter.new, id: "offset_test_w")
    win.add_child(matrix)
    app.root_widget = win
    app.build_tree
    renderer.settle_rendering(app)

    top, x, last_green, first_red = offset_column_scan(renderer, matrix)
    diagnosis = offset_diagnosis(top, x, last_green, first_red) + "; matrix.absolute_bounds=#{matrix.absolute_bounds}"
    last_green.should be >= top, "no sticky row in the content column — #{diagnosis}"
    (top + OFFSET_BAND_BOTTOM - last_green).should be <= 8, diagnosis
    # THE CLAIM: in this content column the first content row starts right at the band's bottom
    # (its box starts there; Int32::MAX = no content at all in the column).
    first_red.should be <= top + OFFSET_BAND_BOTTOM + 3, "content does not start right below the sticky band — #{diagnosis}"
    offset_y = first_red - last_green - 1
    offset_y.should be <= 8, "content starts #{offset_y}px below the sticky band — #{diagnosis}"
  end

  # Third mirror step: DSL-style app that builds a FRESH tree on every
  # build() — rebuilds reconcile the new matrix against the old one
  # (copy_state_from), which the SFML repro exercised and the variants
  # above never did.
  it "content stays aligned across rebuild/reconciliation cycles" do
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 360)
    app = RebuildOffsetApp.new
    app.build_tree
    renderer.settle_rendering(app)
    3.times do
      app.request_rebuild
      renderer.settle_rendering(app)
    end

    matrix = app.find("offset_rebuild").not_nil!
    top, x, last_green, first_red = offset_column_scan(renderer, matrix)
    diagnosis = offset_diagnosis(top, x, last_green, first_red) + " (after rebuilds)"
    last_green.should be >= top, "no sticky row in the content column — #{diagnosis}"
    (top + OFFSET_BAND_BOTTOM - last_green).should be <= 8, diagnosis
    # THE CLAIM: in this content column the first content row starts right at the band's bottom
    # (its box starts there; Int32::MAX = no content at all in the column).
    first_red.should be <= top + OFFSET_BAND_BOTTOM + 3, "content does not start right below the sticky band — #{diagnosis}"
    offset_y = first_red - last_green - 1
    offset_y.should be <= 8, "content starts #{offset_y}px below the sticky band after rebuilds — #{diagnosis}"
  end
end
