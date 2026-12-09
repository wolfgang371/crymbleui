require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# A PREDICTOR OF A DRAW COMPARES, EXACTLY, THE INPUTS THE DRAW CONSUMES (docs/RENDERING_LAWS.md, the PixelSnap policy).
#
# VirtualMatrix#update_ink_regions skips a cell's repaint when PrimitiveBuilder#ink_moves_under? says its ink did not
# move. That answer once re-derived the draw's rounding with Float#round, which takes a tie to EVEN (18.5 -> 18), while
# the draw snaps with PixelSnap.snap = floor(v + 0.5) (18.5 -> 19): a label sliding half a scroll step onto an x.5 tie
# was judged unmoved and showed its old glyph row for a frame. Read here as the screen shows it - the window against a
# twin app at the same scroll with every cell repainted - and as the predictor's own answer against the primitives a
# repaint emits.

private class TieShape
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def initialize(@texts = {} of Tuple(Int32, Int32) => String)
  end

  def row_count : Int32
    30
  end

  def col_count : Int32
    6
  end

  # A sticky header row and a sticky column (the trailing 0 of each order).
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...30).to_a + [0], (1...6).to_a + [0]}
  end

  def cell_get_bounding_box(row : Int32, col : Int32)
    { {row, col}, {row, col} }
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: @texts[{row, col}]? || "#{row}.#{col}", multiline: true)
  end
end

private TIE_W = 600
private TIE_H = 300

# The fixture of one_line_hold_spec's "keeps a value overflowing a taller row where it sits at rest": rows 5 and 14
# 2.5 lines tall, a six-line value in column 2 of each.
private def tie_matrix
  six = (0...6).map { |i| ('A' + i).to_s }.join("\n")
  shape = TieShape.new({ {5, 2} => six, {14, 2} => six })
  rows = Array.new(shape.row_count, 1.0)
  rows[5] = 2.5
  rows[14] = 2.5
  shape.custom_row_heights = rows
  matrix = CrymbleUI::VirtualMatrix.new(shape, id: "tie")
  app = TestApp.new
  app.root_widget = matrix
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(TIE_W, TIE_H)
  matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(TIE_W.to_f64, TIE_H.to_f64)),
    CrymbleUI::Vec2.zero)
  renderer.settle_rendering(app)
  {renderer, app, matrix}
end

# One pixel of wheel, as the user scrolls: the matrix moves `delta * 30 * zoom` per notch.
private def wheel_one_pixel(renderer, app) : Nil
  app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0 / (30.0 * CrymbleUI::FontSizing.zoom_factor)),
    CrymbleUI::Vec2.new(TIE_W / 2.0, TIE_H / 2.0))
  renderer.render_frame(app)
end

private def window(renderer) : Array(CrymbleUI::Color)
  renderer.backend.get_pixels(0, 0, TIE_W, TIE_H)
end

private def texts_y(w) : Array(Float64)
  w.get_primitives(w.bounds).select(CrymbleUI::DrawText).map(&.position.y)
end

# The sweep: 300 one-pixel wheel steps; per step the window against the twin at the same scroll, every cell of it
# repainted. Returns {scrolls whose window differed (scroll => px), ties drawn, frames a sticky-column cell was held}.
private def sweep_window_vs_twin
  renderer, app, m = tie_matrix
  twin_r, twin_a, twin = tie_matrix
  differing = {} of Float64 => Int32
  ties = 0
  sticky_held = 0
  300.times do
    wheel_one_pixel(renderer, app)
    twin.scroll_offset = m.scroll_offset
    twin_r.render_frame(twin_a)
    twin.active_cells.each_value(&.mark_needs_render)
    # a mark alone repaints only what changed: every layer of the twin cleared, so the reference is painted whole
    {twin.content_layer, twin.cursor_overlay_layer, twin.drag_overlay_layer}.each { |l| l.try(&.mark_needs_clear_and_render) }
    twin.content_scroll_view.try { |sv| {sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer}.each { |l| l.try(&.mark_needs_clear_and_render) } }
    twin_r.render_frame(twin_a) # the reference: every cell painted now
    shown = window(renderer)
    fresh = window(twin_r)
    px = (0...shown.size).count { |i| shown[i] != fresh[i] }
    differing[m.scroll_offset.y] = px if px > 0
    # The DRAWN quantity: a TextInput emits its lines at widget-local y, and its span starts on a whole pixel
    twin.active_cells.each_value do |w|
      ties += texts_y(w).count { |y| y - y.floor == 0.5 }
    end
    sticky_held += 1 if twin.active_cells.any? do |key, w|
                          key[0] >= twin.sticky_row_count && key[1] < twin.sticky_col_count && w.ink_region
                        end
  end
  m.scroll_offset.y.should be > 290.0 # instrument: the wheel scrolled the sweep
  {differing, ties, sticky_held}
end

# Placement for a field whose region is `band_lo` px cut at the top of its 60px box (a one-line hold of 20px).
private def tie_region(band_lo : Float64) : CrymbleUI::Widget::InkRegion
  CrymbleUI::Widget::InkRegion.new(0.0, 60.0, band_lo, 60.0, 20.0)
end

private def tie_field(value : String) : CrymbleUI::TextInput
  field = CrymbleUI::TextInput.new(value: value, multiline: true)
  field.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(100.0, 60.0)), CrymbleUI::Vec2.zero)
  field
end

# Draws the field under `region` as the renderer does (its cached primitives) and answers their text positions.
private def draw_under(field, region) : Array(Float64)
  field.ink_region = region
  field.mark_needs_render
  texts_y(field)
end

describe "ink on a pixel tie" do
  after_each { CrymbleUI::FontSizing.reset_zoom }

  it "shows what a fully repainted grid shows at every pixel of a scroll" do
    differing, ties, sticky_held = sweep_window_vs_twin
    (ties > 0).should be_true         # instrument: the sweep drew ink on x.5 ties
    (sticky_held > 0).should be_true  # instrument: a sticky-column cell was held in the band
    differing.should eq({} of Float64 => Int32)
  end

  # At 1.5 the boxes and the line step are fractional and labels slide onto ties of their own (0.8, 0.9 and 1.1 put
  # no emitted y of this fixture on an x.5).
  it "shows what a fully repainted grid shows at every pixel of a scroll at zoom 1.5" do
    3.times { CrymbleUI::FontSizing.zoom_in }
    CrymbleUI::FontSizing.zoom_factor.should eq(1.5) # instrument
    differing, ties, sticky_held = sweep_window_vs_twin
    (ties > 0).should be_true
    (sticky_held > 0).should be_true
    differing.should eq({} of Float64 => Int32)
  end

  # No rounding table: the predictor's answer against the primitives a repaint under the new region emits.
  it "says a cell's ink moved exactly when a repaint would emit its text elsewhere" do
    field = tie_field("x")
    moved = still = 0
    wrong = [] of String
    (0..160).each do |q|
      drawn = draw_under(field, tie_region(0.0))
      region = tie_region(q * 0.25)
      said = field.ink_moves_under?(region)
      field.ink_region = region
      emitted = field.to_primitives(field.bounds).select(CrymbleUI::DrawText).map(&.position.y)
      differs = emitted != drawn
      differs ? (moved += 1) : (still += 1)
      wrong << "band_lo=#{q * 0.25}: drawn=#{drawn} emitted=#{emitted} said=#{said}" unless said == differs
    end
    (moved > 0 && still > 0).should be_true # instrument: the regions moved some placements and held others
    wrong.should eq([] of String)
  end

  # The remembered ink is the last DRAWN placement: a host asking where the caret is must not overwrite it.
  it "keeps the drawn placement when a host asks where the caret is" do
    field = tie_field("x")
    field.proxy_focused = true
    draw_under(field, tie_region(0.0))
    drawn = field.remembered_ink
    moved = tie_region(30.0)
    field.ink_region = moved
    field.ink_moves_under?(moved).should be_true # instrument: the new region places the ink elsewhere
    field.caret_rect.should_not be_nil           # instrument: the field draws a caret
    field.remembered_ink.should eq(drawn)
  end

  {% if flag?(:cache_validation) %}
    # ...and neither may the cache validator, which re-places every cell it checks.
    it "keeps every cell's drawn placement through a validated frame" do
      CrymbleUI::CacheValidation.suite_gate = false # the pixel claim is the sweeps'; this one is the memory
      renderer, app, m = tie_matrix
      checked = 0
      wrong = [] of String
      300.times do
        before = {} of Tuple(Int32, Int32) => {UInt64, typeof(CrymbleUI::TextInput.new.remembered_ink)}
        m.active_cells.each { |key, w| before[key] = {w.primitives_version, w.remembered_ink} if w.is_a?(CrymbleUI::TextInput) }
        wheel_one_pixel(renderer, app)
        m.active_cells.each do |key, w|
          next unless w.is_a?(CrymbleUI::TextInput)
          version, ink = before[key]? || next
          next unless w.primitives_version == version # repainted: it remembers what it drew
          checked += 1
          wrong << "#{key} at #{m.scroll_offset.y}: #{ink} -> #{w.remembered_ink}" unless w.remembered_ink == ink
        end
      end
      CrymbleUI::CacheValidation.clear_failures!
      (checked > 0).should be_true # instrument: cells went through validated frames unpainted
      wrong.should eq([] of String)
    end
  {% end %}
end
