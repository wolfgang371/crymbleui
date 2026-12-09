require "../../spec_helper"
require "../../support/band_damage_support"
require "../../../src/testing/configurable_matrix_adapter"

# LINE SIZES CHANGING ON A LIVE MATRIX. Two rules, each asserted through real events or the public API, never pixels
# alone:
# - A resize gesture's pointer is in the RESIZED LINE's space, fixed by the line: a sticky line's edge does not
#   scroll, a scrolling line's does - wherever the pointer goes (into the sticky band the drag itself widens, or out
#   of it). So every move's size is the press size plus the pointer's travel.
# - A live content cell stands where its box's top-left is placed, whatever moved the lines: a host's col_width /
#   row_height, a drag (also for a merge keyed at its dynamic handle - its top-left scrolled under the band), a
#   rebuild after either. The window then equals a fresh build with the same line sizes.
#
# RED on main 4497b594, each for its own reason: the gesture re-decides its basis per move by whether the pointer is
# left of the band (a sticky column pressed on the near side of its edge at a scroll: 31, 6, 32, 7, ... ; a content
# column dragged into the band: MIN); the API setters leave every live content cell at its old box (only a drag's
# branch re-placed them); that branch placed a dynamic-handle merge at its KEY's column, not its top-left's.

private def lls_fh(m : CrymbleUI::VirtualMatrix) : Float64
  CrymbleUI::VirtualMatrix::FRAME_HEIGHT_BASE * CrymbleUI::FontSizing.zoom_factor
end

# Live content cells not at their box's top-left placement: {checked, stale, examples}
private def lls_stale_cells(m : CrymbleUI::VirtualMatrix) : {Int32, Int32, String}
  sr, sc = m.sticky_row_count, m.sticky_col_count
  gap = m.grid_spacing
  checked = 0
  stale = [] of String
  m.active_cells.each do |k, w|
    next if k[0] < sr || k[1] < sc
    tl, br = m.get_bounding_box(k)
    want = CrymbleUI::Rect.new(m.placed_col_start(tl[1]), m.placed_row_start(tl[0]),
      (m.placed_col_cum[br[1] + 1] - m.placed_col_cum[tl[1]] - gap).to_f64,
      (m.placed_row_cum[br[0] + 1] - m.placed_row_cum[tl[0]] - gap).to_f64)
    checked += 1
    stale << "#{k} at #{w.bounds} want #{want}" unless w.bounds == want
  end
  {checked, stale.size, stale.first(3).join("; ")}
end

private def lls_cells_placed!(fx : Vmd::Fixture, what : String) : Nil
  checked, stale, ex = lls_stale_cells(fx.matrix)
  checked.should be > 0 # instrument: live content cells are shown
  stale.should eq(0), "#{what}: #{stale} of #{checked} live content cells are not at their placement: #{ex}"
end

private def lls_window!(fx : Vmd::Fixture, what : String) : Nil
  d, where = Vbd.fresh_sized_diff(fx)
  d.should eq(0), "#{what}: the window differs from a fresh build with the same line sizes: #{where}"
end

# A resize drag by real events: press at `at`, one frame per move, release at the last; the line's size after each
# move
private def lls_drag(fx : Vmd::Fixture, at : CrymbleUI::Vec2, moves : Array(CrymbleUI::Vec2),
                     col : Bool, index : Int32) : Array(Float64)
  fx.app.handle_mouse_down(at)
  axis = col ? CrymbleUI::VirtualMatrix::ResizeAxis::Col : CrymbleUI::VirtualMatrix::ResizeAxis::Row
  fx.matrix.resize_axis.should eq(axis) # instrument: the press is on the edge
  fx.matrix.resize_index.should eq(index)
  sizes = moves.map do |p|
    fx.app.handle_mouse_move(p)
    fx.frame
    col ? fx.matrix.get_col_width(index) : fx.matrix.get_row_height(index)
  end
  fx.app.handle_mouse_up(moves.last)
  fx.renderer.settle_rendering(fx.app)
  sizes
end

# What each move's size must be: the press size plus the pointer's travel, MIN-clamped
private def lls_expected(start : Float64, travels : Array(Float64), fh : Float64, min : Float64) : Array(Float64)
  travels.map { |t| {start + t / fh, min}.max }
end

private def lls_close!(got : Array(Float64), want : Array(Float64), what : String) : Nil
  ok = got.size == want.size && got.zip(want).all? { |g, w| (g - w).abs < 1e-9 }
  ok.should be_true, "#{what}: sizes #{got}, want #{want}"
end

private class LlsClipApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("lls", 600, 400)
    grid = CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(0, 0, 1, 1, 5, 3), id: "clip")
    grid.shrink_to_content = true
    window.add_child(grid)
    window
  end
end

describe "a resize gesture on a live matrix" do
  {% for axis in [:col, :row] %}
    it "sizes a sticky {{ axis.id }} pressed on the near side of its edge at a scroll by the pointer's travel" do
      {% if axis == :col %}
        fx = Vmd.build(Vmd.sticky, offset: CrymbleUI::Vec2.new(510.0, 0.0))
        edge = Vmd.col_border(fx.matrix, 1)
        at = CrymbleUI::Vec2.new(edge.x - 2.0, edge.y)
        start = fx.matrix.get_col_width(1)
        min = CrymbleUI::VirtualMatrix::MIN_COL_WIDTH
      {% else %}
        fx = Vmd.build(Vmd.sticky, offset: CrymbleUI::Vec2.new(0.0, 510.0))
        edge = Vmd.row_border(fx.matrix, 1)
        at = CrymbleUI::Vec2.new(edge.x, edge.y - 2.0)
        start = fx.matrix.get_row_height(1)
        min = CrymbleUI::VirtualMatrix::MIN_ROW_HEIGHT
      {% end %}
      travels = [10.0, 20.0, 30.0, 40.0, 50.0, 43.0, 36.0, 29.0, 22.0, 15.0]
      moves = travels.map { |t| {% if axis == :col %} CrymbleUI::Vec2.new(at.x + t, at.y) {% else %} CrymbleUI::Vec2.new(at.x, at.y + t) {% end %} }
      sizes = lls_drag(fx, at, moves, {{ axis == :col }}, 1)
      lls_close!(sizes, lls_expected(start, travels, lls_fh(fx.matrix), min), "a sticky {{ axis.id }} at a scroll")
    end

    it "narrows a scrolling {{ axis.id }} dragged across into the band by the pointer's travel, not to its minimum" do
      # its edge 13 px past the band (two sticky lines of 103 / 23 px): scrolled so, then dragged 20 px into the band
      # (the row made 3 units tall, so the travel does not reach its minimum)
      {% if axis == :col %}
        fx = Vmd.build(Vmd.sticky, offset: CrymbleUI::Vec2.new(90.0, 0.0))
        m = fx.matrix
        edge = Vmd.col_border(m, 2)
        (edge.x - (m.absolute_bounds.x + m.ruler_col_width_pixels + m.sticky_col_width_pixels)).should eq(13.0) # instrument
        moves = [CrymbleUI::Vec2.new(edge.x - 20.0, edge.y)]
        start = m.get_col_width(2)
        min = CrymbleUI::VirtualMatrix::MIN_COL_WIDTH
      {% else %}
        fx = Vmd.build(Vmd.sticky, offset: CrymbleUI::Vec2.new(0.0, 50.0), line_sizes: { {2 => 3.0}, {} of Int32 => Float64 })
        m = fx.matrix
        edge = Vmd.row_border(m, 2)
        (edge.y - (m.absolute_bounds.y + m.ruler_row_height_pixels + m.sticky_row_height_pixels)).should eq(13.0) # instrument
        moves = [CrymbleUI::Vec2.new(edge.x, edge.y - 20.0)]
        start = m.get_row_height(2)
        min = CrymbleUI::VirtualMatrix::MIN_ROW_HEIGHT
      {% end %}
      sizes = lls_drag(fx, edge, moves, {{ axis == :col }}, 2)
      lls_close!(sizes, lls_expected(start, [-20.0], lls_fh(m), min), "a scrolling {{ axis.id }} into the band")
    end
  {% end %}

  # GUARD (green on main since the committed line sizes: the release commits, the measure reads the commit)
  it "lets a shrink_to_content grid grow back to its intrinsic width after a narrowing drag" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
    app = LlsClipApp.new
    app.build_tree
    renderer.settle_rendering(app)
    grid = -> { app.find("clip").as(CrymbleUI::VirtualMatrix) }
    w0 = grid.call.bounds.width
    widths = [-60.0, 60.0].map do |d|
      m = grid.call
      x, pitch = m.painted_col(0)
      p = CrymbleUI::Vec2.new(m.absolute_bounds.x + x + pitch, m.absolute_bounds.y + m.ruler_row_height_pixels / 2.0)
      app.handle_mouse_down(p)
      m.resize_axis.should eq(CrymbleUI::VirtualMatrix::ResizeAxis::Col) # instrument: the press is on the edge
      6.times { |i| app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + d * (i + 1) / 6, p.y)); renderer.render_frame(app) }
      app.handle_mouse_up(CrymbleUI::Vec2.new(p.x + d, p.y))
      renderer.settle_rendering(app)
      grid.call.bounds.width
    end
    widths[0].should be_close(w0 - 60.0, 1.0) # instrument: the narrowing shrank the grid
    widths[1].should eq(w0)
  end
end

describe "a live matrix's content cells" do
  {% for api in [{"col_width", "a content column", 4, 0.7}, {"col_width", "a content column", 4, 7.0},
                 {"row_height", "a content row", 5, 0.6}, {"row_height", "a content row", 5, 6.0},
                 {"col_width", "a pinned column", 0, 0.7}, {"row_height", "a pinned row", 0, 0.6}] %}
    it "follow an API {{ api[0].id }} (+{{ api[3] }}) on {{ api[1].id }}" do
      fx = Vmd.build(Vmd.compound)
      fx.wheel(-0.5, -1.0)
      fx.frame
      m = fx.matrix
      lls_cells_placed!(fx, "before") # instrument: placed before the change
      {% if api[0] == "col_width" %}
        m.col_width({{ api[2] }}, m.get_col_width({{ api[2] }}) + {{ api[3] }})
      {% else %}
        m.row_height({{ api[2] }}, m.get_row_height({{ api[2] }}) + {{ api[3] }})
      {% end %}
      fx.renderer.settle_rendering(fx.app)
      lls_cells_placed!(fx, "after {{ api[0].id }}")
      lls_window!(fx, "after {{ api[0].id }}")
    end
  {% end %}

  # GUARD (green on main: a rebuild makes every cell anew)
  it "follow an API col_width across a rebuild" do
    fx = Vmd.build(Vmd.compound)
    fx.wheel(-0.5, -1.0)
    fx.frame
    m = fx.matrix
    m.col_width(4, m.get_col_width(4) + 7.0)
    fx.renderer.settle_rendering(fx.app)
    fx.app.request_rebuild
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.same?(m).should be_false # instrument: a new matrix
    lls_cells_placed!(fx, "after col_width and a rebuild")
    lls_window!(fx, "after col_width and a rebuild")
  end

  it "follow a drag whose move and release come in one frame" do
    fx = Vmd.build(Vmd.compound)
    fx.wheel(-0.5, -1.0)
    fx.frame
    edge = Vmd.col_border(fx.matrix, 4)
    fx.app.handle_mouse_down(edge)
    fx.matrix.resize_index.should eq(4) # instrument: the press is on the edge
    fx.app.handle_mouse_move(CrymbleUI::Vec2.new(edge.x + 37.0, edge.y))
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(edge.x + 37.0, edge.y))
    fx.renderer.settle_rendering(fx.app)
    lls_cells_placed!(fx, "after a move and its release in one frame")
    lls_window!(fx, "after a move and its release in one frame")
  end

  it "follow the rulers shown and hidden on a live matrix" do
    fx = Vmd.build(Vmd.compound)
    fx.wheel(-0.5, -1.0)
    fx.frame
    {false, true}.each do |shown|
      fx.matrix.show_rulers = shown
      fx.renderer.settle_rendering(fx.app)
      fx.matrix.ruler_col_width_pixels.should eq(shown ? 40.0 : 0.0) # instrument: the rulers' room moved
      lls_cells_placed!(fx, "after show_rulers = #{shown}")
    end
  end

  it "keep a merge whose top-left is under the band at its top-left while an inner border is dragged" do
    fx = Vmd.build(Vmd.compound, offset: CrymbleUI::Vec2.new(560.0, 200.0))
    m = fx.matrix
    key = m.active_cells.keys.find { |k| m.get_bounding_box(k) == { {10, 6}, {12, 8} } }
    key.should eq({10, 7}) # instrument: the merge is keyed at its dynamic handle (its top-left under the band)
    edge = Vmd.col_border(m, 7)
    fx.app.handle_mouse_down(edge)
    m.resize_index.should eq(7) # instrument: the press is on the inner border
    fx.app.handle_mouse_move(CrymbleUI::Vec2.new(edge.x + 15.0, edge.y))
    fx.frame
    lls_cells_placed!(fx, "during the drag")
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(edge.x + 15.0, edge.y))
    fx.renderer.settle_rendering(fx.app)
    lls_cells_placed!(fx, "after the release")
    lls_window!(fx, "after the release")
  end
end
