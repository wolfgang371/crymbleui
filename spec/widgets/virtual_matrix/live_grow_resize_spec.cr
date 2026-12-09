require "../../spec_helper"
require "../../support/matrix_damage_support"
require "../../../src/testing/configurable_matrix_adapter"

# A CONTENT-SIZED GRID (shrink_to_content) FOLLOWS A RESIZE DRAG LIVE: its edge, and what is laid out beside and
# below it, stand where its new size puts them after EVERY move's frame, the window equals a fresh build with the same
# line sizes, and the release (or a gesture ended as one - FocusLost) changes no pixel. A grid whose size does not
# stand on its lines lays nothing out under the moves, as before. All through real mouse events.
#
# RED on main 73858d48: the grid grew only at the release (its measure read the sizes the release committed), so
# after a move the row beside it stood where it was, and the release moved it.

private class LgApp < CrymbleUI::App
  # `place`: where the row puts the grid - :left (first), :right (after a spacer), :center (between two); :nested -
  # centred inside a column of its own (what its growth moves is that column, an ancestor, not the grid in it); :alone
  # - no row, the grid in the column itself, which hands it the window's width (a row hands its children an
  # unbounded one)
  def initialize(@width : Int32 = 900, @max_height : Float64 = 300.0, @place : Symbol = :left)
    super()
  end

  def build : CrymbleUI::Widget
    window("lg", @width, 500) do
      vstack(spacing: 4.0) do
        text("a table beside its tools", id: "title")
        if @place == :alone
          widget(grid)
        else
          hstack(spacing: 8.0, id: "row") do
            spacer unless @place == :left
            if @place == :nested
              vstack(id: "card") { widget(grid) }
            else
              widget(grid)
            end
            vstack(spacing: 4.0, id: "side") { 4.times { |i| button("tool #{i}") { } } }
            spacer if @place == :center || @place == :nested
          end
        end
        text("footer under the row", id: "footer")
      end
    end
  end

  # 13 x 5 lines: header row 0 and header column 0 pinned (scroll_order), 12 x 4 data cells
  private def grid : CrymbleUI::VirtualMatrix
    CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 12, 4, 1, 1), id: "m").tap do |m|
      m.shrink_to_content = true
      m.max_height = @max_height
    end
  end
end

private record LgFx, renderer : CrymbleUI::Testing::TestRenderer, app : LgApp, width : Int32, max_height : Float64,
  place : Symbol do
  def grid : CrymbleUI::VirtualMatrix
    app.find("m").as(CrymbleUI::VirtualMatrix)
  end

  def side : CrymbleUI::Widget
    app.find("side").not_nil!
  end

  def footer : CrymbleUI::Widget
    app.find("footer").not_nil!
  end

  # what holds the grid in the column: the row, or the grid alone
  def row : CrymbleUI::Widget
    app.find("row") || grid
  end

  def frame : Nil
    renderer.render_frame(app)
  end
end

private def lg_build(width : Int32 = 900, max_height : Float64 = 300.0, place : Symbol = :left) : LgFx
  renderer = CrymbleUI::Testing::TestRenderer.new(width, 500)
  app = LgApp.new(width, max_height, place)
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  LgFx.new(renderer, app, width, max_height, place)
end

# A fresh build with the live grid's line sizes, focused as the press focused the live grid, settled; the focus goes
# back to the live grid afterwards (one focus manager)
private def lg_fresh(fx : LgFx) : CrymbleUI::Testing::TestRenderer
  live = fx.grid
  cols = (0...live.cols).map { |c| live.get_col_width(c) }
  rows = (0...live.rows).map { |r| live.get_row_height(r) }
  fresh = lg_build(fx.width, fx.max_height, fx.place)
  cols.each_with_index { |w, c| fresh.grid.col_width(c, w) }
  rows.each_with_index { |h, r| fresh.grid.row_height(r, h) }
  CrymbleUI::Widget.focus_manager.focus(fresh.grid)
  fresh.renderer.settle_rendering(fresh.app)
  CrymbleUI::Widget.app = fx.app
  CrymbleUI::Widget.focus_manager.focus(fx.grid)
  fresh.renderer
end

# What a user sees after a move: the row's neighbour at the grid's edge, the footer under the row, the window as a
# fresh build paints it
private def lg_follows!(fx : LgFx, what : String) : Nil
  m = fx.grid
  unless fx.place == :alone
    fx.side.absolute_bounds.x.should eq(m.absolute_bounds.right + 8.0), "#{what}: the side column is not at the grid's edge"
  end
  fx.footer.bounds.y.should eq(fx.row.bounds.bottom + 4.0), "#{what}: the footer is not under the row"
  d, where = Vmd.window_diff(fx.renderer, lg_fresh(fx))
  d.should eq(0), "#{what}: the window differs from a fresh build with the same line sizes: #{where}"
end

private def lg_pixels(fx : LgFx) : Array(UInt32)
  b = fx.renderer.backend
  b.capture_region_pixels(0, 0, b.width, b.height)
end

private def lg_changed(a : Array(UInt32), b : Array(UInt32)) : Int32
  a.zip(b).count { |x, y| x != y }
end

# A resize drag by real events: press at `at`, `moves` moves of `step` each along the axis (one frame after each, the
# grid checked after each), then the release at the last point. The release changes no pixel and moves nothing.
private def lg_drag(fx : LgFx, at : CrymbleUI::Vec2, step : CrymbleUI::Vec2, moves : Int32, axis, &check : Int32 ->) : Nil
  fx.renderer.mouse_down(at.x, at.y)
  fx.grid.resize_axis.should eq(axis) # instrument: the press is on the edge
  (1..moves).each do |i|
    p = at + step * i.to_f64
    fx.renderer.mouse_move(p.x, p.y)
    fx.frame
    fx.grid.resize_axis.should eq(axis) # instrument: still dragging
    yield i
  end
  last = at + step * moves.to_f64
  before = lg_pixels(fx)
  bounds = {fx.grid.bounds, fx.row.bounds, fx.footer.bounds}
  fx.renderer.mouse_up(last.x, last.y)
  fx.renderer.settle_rendering(fx.app)
  {fx.grid.bounds, fx.row.bounds, fx.footer.bounds}.should eq(bounds), "the release moved the grid or its neighbours"
  lg_changed(before, lg_pixels(fx)).should eq(0), "the release changed pixels"
end

private alias LgAxis = CrymbleUI::VirtualMatrix::ResizeAxis

describe "a content-sized grid under a resize drag" do
  it "widens live on every move of a data column's drag, the row beside it following" do
    fx = lg_build
    w0 = fx.grid.bounds.width
    lg_drag(fx, Vmd.col_border(fx.grid, 2), CrymbleUI::Vec2.new(6.0, 0.0), 5, LgAxis::Col) do |i|
      fx.grid.bounds.width.should eq(w0 + 6.0 * i) # instrument: the pointer's travel
      lg_follows!(fx, "move #{i}")
    end
  end

  it "narrows live below its content, down to the minimum width" do
    fx = lg_build
    m = fx.grid
    w0 = m.bounds.width
    lg_drag(fx, Vmd.col_border(m, 2), CrymbleUI::Vec2.new(-30.0, 0.0), 5, LgAxis::Col) { |i| lg_follows!(fx, "move #{i}") }
    fx.grid.bounds.width.should be < w0 # instrument: it narrowed
    fx.grid.get_col_width(2).should eq(CrymbleUI::VirtualMatrix::MIN_COL_WIDTH) # instrument: past the minimum
  end

  it "widens live on a pinned column's drag" do
    fx = lg_build
    fx.grid.sticky_col_count.should eq(1) # instrument: column 0 is pinned
    w0 = fx.grid.bounds.width
    lg_drag(fx, Vmd.col_border(fx.grid, 0), CrymbleUI::Vec2.new(7.0, 0.0), 4, LgAxis::Col) do |i|
      fx.grid.bounds.width.should eq(w0 + 7.0 * i)
      lg_follows!(fx, "move #{i}")
    end
  end

  it "heightens live on a row's drag up to its max_height, and stands at it after" do
    fx = lg_build(max_height: 340.0)
    h0 = fx.grid.bounds.height
    (340.0 - h0).should be > 0.0 # instrument: room below the cap
    lg_drag(fx, Vmd.row_border(fx.grid, 3), CrymbleUI::Vec2.new(0.0, 12.0), 6, LgAxis::Row) do |i|
      fx.grid.bounds.height.should eq({h0 + 12.0 * i, 340.0}.min)
      lg_follows!(fx, "move #{i}")
    end
    (h0 + 12.0 * 6).should be > 340.0 # instrument: the drag went past the cap
  end

  # (TestRenderer delivers a point outside the window as the app gets it; whether a platform reports it while the
  # button is held is the backend's - this covers the app's path)
  it "widens live up to the width it is given, and stands there while the pointer goes on past the window" do
    fx = lg_build(width: 560, place: :alone)
    w0 = fx.grid.bounds.width
    given = fx.grid.@last_constraints.not_nil!.max_width
    (given < 560.0).should be_true # instrument: the column hands it a finite width
    at = Vmd.col_border(fx.grid, 3)
    lg_drag(fx, at, CrymbleUI::Vec2.new(40.0, 0.0), 6, LgAxis::Col) do |i|
      fx.grid.bounds.width.should eq({w0 + 40.0 * i, given}.min)
      lg_follows!(fx, "move #{i}")
    end
    (w0 + 40.0 * 6).should be > given # instrument: the drag went past what it is given
    (at.x + 40.0 * 6).should be > 560.0 # ... and the pointer past the window
  end

  # A real drag brings several moves a frame: each is laid out as it comes, also when one of them crosses the cap
  it "follows several moves a frame, across its max_height" do
    fx = lg_build(max_height: 340.0)
    h0 = fx.grid.bounds.height
    at = Vmd.row_border(fx.grid, 3)
    fx.renderer.mouse_down(at.x, at.y)
    [[10.0, 20.0, 30.0], [45.0, 70.0, 95.0], [80.0, 60.0, 61.0], [62.0, 5.0, 2.0]].each_with_index do |ys, f|
      ys.each { |y| fx.renderer.mouse_move(at.x, at.y + y) }
      fx.frame
      fx.grid.bounds.height.should eq({h0 + ys.last, 340.0}.min), "frame #{f}"
      lg_follows!(fx, "frame #{f}")
    end
    (h0 + 95.0).should be > 340.0 # instrument: a frame's moves crossed the cap
    before = lg_pixels(fx)
    fx.renderer.mouse_up(at.x, at.y + 2.0)
    fx.renderer.settle_rendering(fx.app)
    lg_changed(before, lg_pixels(fx)).should eq(0), "the release changed pixels"
  end

  # Capped and scrolled to its end, a row shrunk shrinks the content under the bar: the frame's layout clamps the
  # scroll by as much, which slides the lines above the row down. The size is still the press size plus the
  # pointer's travel - the clamp is not the pointer's (counted as travel, the row collapsed at twice the pointer's pace)
  it "sizes a row of a capped grid scrolled to its end by the pointer's travel while the scroll clamps" do
    fx = lg_build(max_height: 200.0)
    m = fx.grid
    c = m.absolute_bounds.center
    20.times { fx.app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), c); fx.frame }
    fx.renderer.settle_rendering(fx.app)
    s0 = m.scroll_offset.y
    s0.should be > 20.0 # instrument: scrolled to its end
    row = 11
    at = Vmd.row_border(m, row)
    (at.y < m.absolute_bounds.bottom).should be_true # instrument: the edge is shown
    h0 = m.get_row_height(row)
    fh = CrymbleUI::VirtualMatrix::FRAME_HEIGHT_BASE * CrymbleUI::FontSizing.zoom_factor
    fx.renderer.mouse_down(at.x, at.y)
    m.resize_axis.should eq(LgAxis::Row) # instrument
    (1..3).each do |i|
      fx.renderer.mouse_move(at.x, at.y - 2.0 * i)
      fx.frame
      m.get_row_height(row).should be_close(h0 - 2.0 * i / fh, 1e-9), "move #{i}"
    end
    m.scroll_offset.y.should be < s0 # instrument: the scroll clamped under the moves
    fx.renderer.mouse_up(at.x, at.y - 6.0)
  end

  it "heightens live on a pinned row's drag" do
    fx = lg_build(max_height: 400.0)
    fx.grid.sticky_row_count.should eq(1) # instrument: row 0 is pinned
    h0 = fx.grid.bounds.height
    lg_drag(fx, Vmd.row_border(fx.grid, 0), CrymbleUI::Vec2.new(0.0, 5.0), 4, LgAxis::Row) do |i|
      fx.grid.bounds.height.should eq(h0 + 5.0 * i)
      lg_follows!(fx, "move #{i}")
    end
  end

  it "lowers live below its content, the footer following it up" do
    fx = lg_build(max_height: 400.0)
    h0 = fx.grid.bounds.height
    lg_drag(fx, Vmd.row_border(fx.grid, 2), CrymbleUI::Vec2.new(0.0, -8.0), 5, LgAxis::Row) { |i| lg_follows!(fx, "move #{i}") }
    fx.grid.bounds.height.should be < h0 # instrument: it lowered
    fx.grid.get_row_height(2).should eq(CrymbleUI::VirtualMatrix::MIN_ROW_HEIGHT) # instrument: past the minimum
  end

  # Right-aligned, its growth moves the grid's origin left by all of it (the dragged edge stands still); centred, by
  # half; nested in a centred column, the column moves (an ancestor's move, made in the same layout). The size is the
  # press size plus the pointer's travel either way - the move the drag's own layout makes is not the pointer's (taken
  # as such, each frame's growth was added again: a column running away from a pointer at rest).
  {% for place in [:right, :center, :nested] %}
    it "sizes the line by the pointer's travel when its growth moves its own origin ({{ place.id }})" do
      fx = lg_build(place: {{ place }})
      x0 = fx.grid.absolute_bounds.x
      w0 = fx.grid.bounds.width
      lg_drag(fx, Vmd.col_border(fx.grid, 2), CrymbleUI::Vec2.new(6.0, 0.0), 5, LgAxis::Col) do |i|
        fx.grid.bounds.width.should eq(w0 + 6.0 * i), "move #{i}: the size is not the pointer's travel"
        lg_follows!(fx, "move #{i}")
      end
      fx.grid.absolute_bounds.x.should be < x0 # instrument: the growth moved the grid's origin
      fx.grid.bounds.x.should eq(0.0) if fx.place == :nested # instrument: ... by its column's move alone
    end
  {% end %}

  it "keeps its live size when the window loses the focus mid-drag (the gesture ends as its release)" do
    fx = lg_build
    at = Vmd.col_border(fx.grid, 2)
    fx.renderer.mouse_down(at.x, at.y)
    fx.renderer.mouse_move(at.x + 20.0, at.y)
    fx.frame
    lg_follows!(fx, "the move")
    before = lg_pixels(fx)
    bounds = {fx.grid.bounds, fx.side.bounds}
    fx.renderer.deliver(fx.app, [CrymbleUI::Testing::Keys.focus_lost])
    fx.renderer.settle_rendering(fx.app)
    fx.grid.resize_axis.should eq(LgAxis::None) # instrument: the gesture ended
    {fx.grid.bounds, fx.side.bounds}.should eq(bounds)
    lg_changed(before, lg_pixels(fx)).should eq(0), "ending the gesture changed pixels"
  end

  it "keeps following across a rebuild mid-drag" do
    fx = lg_build
    old = fx.grid
    w0 = old.bounds.width
    at = Vmd.col_border(old, 2)
    fx.renderer.mouse_down(at.x, at.y)
    fx.renderer.mouse_move(at.x + 10.0, at.y)
    fx.frame
    lg_follows!(fx, "before the rebuild")
    fx.app.request_rebuild
    fx.renderer.settle_rendering(fx.app)
    fx.grid.same?(old).should be_false # instrument: a new grid
    lg_follows!(fx, "after the rebuild")
    fx.renderer.mouse_move(at.x + 25.0, at.y)
    fx.frame
    fx.grid.bounds.width.should eq(w0 + 25.0)
    lg_follows!(fx, "a move after the rebuild")
    # a move that reaches the new grid before its first layout: a rebuild, then the move, then the frame
    fx.app.request_rebuild
    fx.app.rebuild
    fx.renderer.mouse_move(at.x + 31.0, at.y)
    fx.frame
    fx.grid.bounds.width.should eq(w0 + 31.0)
    lg_follows!(fx, "a move before the new grid's first layout")
    fx.renderer.mouse_up(at.x + 31.0, at.y)
  end
end

# GUARD (green on main): a grid that fills its place lays nothing out under the moves - its moves are served by the
# frame's flush, the release re-lays out the grid alone
private class LgFillApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("lgf", 700, 400) do
      hstack(spacing: 8.0) do
        widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 30, 6, 1, 1), id: "m"))
        vstack(spacing: 4.0, id: "side") { 2.times { |i| button("tool #{i}") { } } }
      end
    end
  end
end

describe "a grid that fills its place under a resize drag" do
  it "lays nothing out under the moves; the release re-lays out the grid alone" do
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 400)
    app = LgFillApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer.settle_rendering(app)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    side = app.find("side").not_nil!
    at = Vmd.col_border(m, 2)
    renderer.mouse_down(at.x, at.y)
    m.resize_axis.should eq(LgAxis::Col) # instrument
    serial = m.@layout_serial
    side_serial = side.@layout_serial
    w = m.get_col_width(2)
    5.times do |i|
      renderer.mouse_move(at.x + 6.0 * (i + 1), at.y)
      renderer.render_frame(app)
      m.@layout_serial.should eq(serial), "move #{i + 1} laid the grid out"
    end
    m.get_col_width(2).should be > w # instrument: the drag widened the column
    renderer.mouse_up(at.x + 30.0, at.y)
    renderer.settle_rendering(app)
    m.@layout_serial.should_not eq(serial) # the release laid the grid out
    side.@layout_serial.should eq(side_serial)
  end
end

# THE EDGE STAYS UNDER THE POINTER WHEN SOMETHING ELSE MOVES THE LINE (as on main): a wheel step while the resize is
# held, another widget re-laying the grid out mid-drag. The pointer is in the resized line's space; only the move the
# drag's own layout makes is not counted - so after such a move, the next pointer move puts the edge under the pointer
# again (fill grid and content-sized grid alike). Within a pixel: a line is placed at its whole pixel.
private class LgEdgeApp < CrymbleUI::App
  def initialize(@shrink : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window("lge", 700, 400) do
      hstack(spacing: 8.0) do
        text("lead", id: "lead")
        widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 30, 6, 1, 1), id: "m").tap do |m|
          if @shrink
            m.shrink_to_content = true
            m.max_height = 300.0
          end
        end)
      end
    end
  end
end

private def lg_edge_build(shrink : Bool) : {CrymbleUI::Testing::TestRenderer, LgEdgeApp, CrymbleUI::VirtualMatrix}
  renderer = CrymbleUI::Testing::TestRenderer.new(700, 400)
  app = LgEdgeApp.new(shrink)
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  {renderer, app, app.find("m").as(CrymbleUI::VirtualMatrix)}
end

describe "a resize drag's edge under the pointer" do
  {% for shrink in [false, true] %}
    it "follows the pointer after a wheel step while a row's resize is held ({{ shrink ? "content-sized".id : "fill".id }} grid)" do
      renderer, app, m = lg_edge_build({{ shrink }})
      row = 4
      at = Vmd.row_border(m, row)
      renderer.mouse_down(at.x, at.y)
      m.resize_axis.should eq(LgAxis::Row) # instrument: the press is on the edge
      renderer.mouse_move(at.x, at.y + 5.0)
      renderer.render_frame(app)
      Vmd.row_border(m, row).y.should be_close(at.y + 5.0, 1.0) # instrument: the edge under the pointer
      s0 = m.scroll_offset.y
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at + CrymbleUI::Vec2.new(40.0, 0.0))
      renderer.render_frame(app)
      (m.scroll_offset.y - s0).should be > 20.0 # instrument: the wheel scrolled the line up under a pointer at rest
      m.resize_axis.should eq(LgAxis::Row)      # instrument: still resizing
      renderer.mouse_move(at.x, at.y + 6.0)
      renderer.render_frame(app)
      Vmd.row_border(m, row).y.should be_close(at.y + 6.0, 1.0)
      renderer.mouse_up(at.x, at.y + 6.0)
    end

    it "follows the pointer after another widget re-lays the grid out mid-drag ({{ shrink ? "content-sized".id : "fill".id }} grid)" do
      renderer, app, m = lg_edge_build({{ shrink }})
      col = 2
      at = Vmd.col_border(m, col)
      renderer.mouse_down(at.x, at.y)
      m.resize_axis.should eq(LgAxis::Col) # instrument
      renderer.mouse_move(at.x + 10.0, at.y)
      renderer.render_frame(app)
      Vmd.col_border(m, col).x.should be_close(at.x + 10.0, 1.0) # instrument: the edge under the pointer
      x0 = m.absolute_bounds.x
      app.find("lead").as(CrymbleUI::Text).text = "a much longer lead text"
      renderer.render_frame(app)
      (m.absolute_bounds.x - x0).should be > 40.0 # instrument: the lead's growth moved the grid right
      m.resize_axis.should eq(LgAxis::Col)       # instrument: still resizing
      renderer.mouse_move(at.x + 70.0, at.y)
      renderer.render_frame(app)
      Vmd.col_border(m, col).x.should be_close(at.x + 70.0, 1.0)
      renderer.mouse_up(at.x + 70.0, at.y)
    end
  {% end %}
end

# THE SAME, WITHIN ONE FRAME: a move and an external move in the same frame, either order - the external one still
# moves the line under the pointer (it is not the drag's, though one frame lays both out)
describe "a resize drag's edge under the pointer, an external move in the move's frame" do
  {% for shrink in [false, true] %}
    {% kind = shrink ? "content-sized".id : "fill".id %}
    it "follows the pointer after a wheel step in a move's frame, after the move ({{ kind }} grid)" do
      renderer, app, m = lg_edge_build({{ shrink }})
      row = 4
      at = Vmd.row_border(m, row)
      renderer.mouse_down(at.x, at.y)
      m.resize_axis.should eq(LgAxis::Row) # instrument
      renderer.mouse_move(at.x, at.y + 5.0)
      renderer.render_frame(app)
      s0 = m.scroll_offset.y
      renderer.mouse_move(at.x, at.y + 6.0)
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at + CrymbleUI::Vec2.new(40.0, 0.0))
      renderer.render_frame(app)
      (m.scroll_offset.y - s0).should be > 20.0 # instrument: the wheel scrolled
      renderer.mouse_move(at.x, at.y + 7.0)
      renderer.render_frame(app)
      Vmd.row_border(m, row).y.should be_close(at.y + 7.0, 1.0)
      renderer.mouse_up(at.x, at.y + 7.0)
    end

    {% for order in [:move_first, :relayout_first] %}
      it "follows the pointer after another widget re-lays the grid out in a move's frame ({{ order.id }}, {{ kind }} grid)" do
        renderer, app, m = lg_edge_build({{ shrink }})
        col = 2
        at = Vmd.col_border(m, col)
        renderer.mouse_down(at.x, at.y)
        m.resize_axis.should eq(LgAxis::Col) # instrument
        renderer.mouse_move(at.x + 10.0, at.y)
        renderer.render_frame(app)
        x0 = m.absolute_bounds.x
        lead = app.find("lead").as(CrymbleUI::Text)
        {% if order == :move_first %}
          renderer.mouse_move(at.x + 20.0, at.y)
          lead.text = "a much longer lead text"
        {% else %}
          lead.text = "a much longer lead text"
          renderer.mouse_move(at.x + 20.0, at.y)
        {% end %}
        renderer.render_frame(app)
        (m.absolute_bounds.x - x0).should be > 40.0 # instrument: the lead's growth moved the grid right
        renderer.mouse_move(at.x + 70.0, at.y)
        renderer.render_frame(app)
        Vmd.col_border(m, col).x.should be_close(at.x + 70.0, 1.0)
        renderer.mouse_up(at.x + 70.0, at.y)
      end
    {% end %}
  {% end %}
end

# An ANCESTOR's scroll clamped by the grid's own shrink is the drag's too: a content-sized grid in a vertical
# ScrollView scrolled to its end, a row shrunk - the view's range shrinks with the grid and clamps its scroll, which
# moves the grid under a pointer that only travelled 2 px a move
private class LgScrolledApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("lgs", 600, 200) do
      scroll_view(id: "outer") do
        widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 12, 4, 1, 1), id: "m").tap do |m|
          m.shrink_to_content = true
        end)
      end
    end
  end
end

describe "a content-sized grid in a scrolled view under a resize drag" do
  it "sizes a shrunk row by the pointer's travel while the view's scroll clamps" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 200)
    app = LgScrolledApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer.settle_rendering(app)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    outer = app.find("outer").as(CrymbleUI::ScrollView)
    outer.scroll_offset = CrymbleUI::Vec2.new(0.0, 100_000.0)
    renderer.settle_rendering(app)
    s0 = outer.scroll_offset.y
    s0.should be > 20.0 # instrument: the view scrolled to its end
    row = 11
    at = m.to_window(Vmd.row_border(m, row)) # the edge where it shows
    (at.y > 0.0 && at.y < 200.0).should be_true # instrument: shown
    h0 = m.get_row_height(row)
    fh = CrymbleUI::VirtualMatrix::FRAME_HEIGHT_BASE * CrymbleUI::FontSizing.zoom_factor
    renderer.mouse_down(at.x, at.y)
    m.resize_axis.should eq(LgAxis::Row) # instrument
    (1..4).each do |i|
      p = at - CrymbleUI::Vec2.new(0.0, 2.0 * i)
      renderer.mouse_move(p.x, p.y)
      renderer.render_frame(app)
      m.get_row_height(row).should be_close(h0 - 2.0 * i / fh, 1e-9), "move #{i}"
    end
    outer.scroll_offset.y.should be < s0 # instrument: the view's scroll clamped under the moves
    renderer.mouse_up(at.x, at.y - 8.0)
  end
end
