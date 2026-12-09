require "../../spec_helper"
require "../../support/matrix_damage_support"

# A LINE RESIZE ON A VIRTUALMATRIX'S DAMAGE LAYER MOVES THE PIXELS PAST THE LINE (arc 2b CODE 5): a column / row drag
# frame consumes the shift as ONE RenderBackend#copy_within of the buffer past the line (the record's entries past it
# translated with it) and repaints the line and the strip the move uncovered as damage - only when the record is
# trusted and the frame neither resets nor recenters; otherwise the shift is dropped and the record diff repaints the
# moved cells. Asserted per drag frame by the WHOLE window against a clear-and-rerender of every layer the matrix
# shows (Vmd.rerender_diff), and by the content backend's moves and clear_region pixels.
#
# Was RED on main, each for the stated reason: the content layer was on the texture path (since removed) - a resize
# frame translated the buffer by an extract-and-blit through a temporary surface (content backend moves 0), cleared the
# strips by fill_rect (clear_region px 0) and kept no damage record. Instruments (the drag set a shift and the frame
# consumed it, no recenter, no reset) and the pixels were green on main; where an example's red line differs, its
# comment says so.

# Starts a drag on the border after line `index` (`col` or `row`) in its ruler; returns the press point
private def rs_press(fx : Vmd::Fixture, axis : Symbol, index : Int32) : CrymbleUI::Vec2
  m = fx.matrix
  pt = axis == :col ? Vmd.col_border(m, index) : Vmd.row_border(m, index)
  fx.app.handle_mouse_down(pt)
  want = axis == :col ? CrymbleUI::VirtualMatrix::ResizeAxis::Col : CrymbleUI::VirtualMatrix::ResizeAxis::Row
  {m.resize_axis, m.resize_index}.should eq({want, index}) # instrument: the press grabbed that line's border
  pt
end

private def rs_point(axis : Symbol, press : CrymbleUI::Vec2, pos : Float64) : CrymbleUI::Vec2
  axis == :col ? CrymbleUI::Vec2.new(press.x + pos, press.y) : CrymbleUI::Vec2.new(press.x, press.y + pos)
end

# The line's laid-out size in pixels
private def rs_size(m : CrymbleUI::VirtualMatrix, axis : Symbol, index : Int32) : Float64
  (axis == :col ? m.placed_col_sizes[index] : m.placed_row_sizes[index]).to_f64
end

# The record describes the buffer it was painted into (Layer#damage_record on the live backend)
private def rs_trusted?(fx : Vmd::Fixture) : Bool
  (rec = fx.layer.damage_record) ? rec.backend.same?(fx.layer.backend) && rec.background == fx.layer.background_color : false
end

record RsFrame, ledger : Hash(String, Int64), shift : Int32, size : Float64, pixels : {Int32, String}

# One drag frame: the pointer to `pos` past the press, a frame; the shift the drag set (the matrix's pending shift
# before the frame), the line's new size, and the window against a clear-and-rerender
private def rs_frame(fx : Vmd::Fixture, axis : Symbol, index : Int32, press : CrymbleUI::Vec2, pos : Float64,
                     &extra : -> Nil) : RsFrame
  m = fx.matrix
  shift = 0
  ledger = Vmd.frame(fx) do
    fx.app.handle_mouse_move(rs_point(axis, press, pos))
    shift = m.@resize_pending_shift_px
    extra.call
  end
  m.@resize_pending_shift_px.should eq 0 # instrument: the frame consumed the shift
  RsFrame.new(ledger, shift, rs_size(m, axis, index), Vmd.rerender_diff(fx))
end

private def rs_frame(fx : Vmd::Fixture, axis : Symbol, index : Int32, press : CrymbleUI::Vec2, pos : Float64) : RsFrame
  rs_frame(fx, axis, index, press, pos) { }
end

# The line plus the strip a move uncovers, in buffer pixels: (line + |delta| + the grid gap + 2) across the buffer
private def rs_line_strip(fx : Vmd::Fixture, axis : Symbol, size : Float64, delta : Int32) : Int64
  b = fx.backend
  across = axis == :col ? b.height : b.width
  ((size + delta.abs + fx.matrix.grid_spacing + 2).ceil.to_i64) * across
end

# A frame whose recenter dropped the shift damages the strips the recenter uncovered and the region past the line (the
# moved cells): {their area summed, the area of their bounding rect}. merge_damage's law (RENDERING_LAWS "Painting"):
# under half the buffer the damage is cut free of overlaps, so its sum bounds the clear; past half, one bounding rect.
private def rs_dropped(fx : Vmd::Fixture, axis : Symbol, index : Int32, moved : CrymbleUI::Vec2) : {Int64, Int64, Int64}
  b = fx.backend
  w, h = b.width, b.height
  o = fx.layer.buffer_origin
  dx, dy = moved.x.to_i, moved.y.to_i
  strips = [] of CrymbleUI::Rect # the buffer less what the recenter kept
  strips << CrymbleUI::Rect.new(dx > 0 ? (w - dx).to_f64 : 0.0, 0.0, dx.abs.to_f64, h.to_f64) if dx != 0
  strips << CrymbleUI::Rect.new(0.0, dy > 0 ? (h - dy).to_f64 : 0.0, w.to_f64, dy.abs.to_f64) if dy != 0
  line = axis == :col ? (fx.matrix.placed_col_start(index) - o.x).to_i.clamp(0, w) : (fx.matrix.placed_row_start(index) - o.y).to_i.clamp(0, h)
  past = axis == :col ? CrymbleUI::Rect.new(line.to_f64, 0.0, (w - line).to_f64, h.to_f64) : CrymbleUI::Rect.new(0.0, line.to_f64, w.to_f64, (h - line).to_f64)
  rects = strips + [past]
  sum = rects.sum { |r| (r.width * r.height).to_i64 }
  bound = rects.reduce { |a, r| a.union(r) }
  {sum, (bound.width * bound.height).to_i64, w.to_i64 * h}
end

# The frames of a drag with neither reset nor recenter, each: one move, by the frame's shift, clear px in (0, line +
# strip], a trusted record, pixels = a clear-and-rerender
private def rs_moves!(fx : Vmd::Fixture, axis : Symbol, frames : Array(RsFrame)) : Nil
  frames.each_with_index do |f, i|
    l = f.ledger
    l["swallowed"].should eq 0
    f.shift.should_not eq 0 # instrument: the drag frame moved the line
    {l["recentered"], l["full_recenters"], l["new_buffer"], l["content_clears"]}.should eq({0, 0, 0, 0}) # instrument: neither recenter nor reset
    f.pixels[0].should eq(0), "drag frame #{i + 1}: #{f.pixels[1]}" # green on main
  end
  frames.each_with_index do |f, i|
    l = f.ledger
    l["content_moves"].should eq(1), "drag frame #{i + 1} (shift #{f.shift}): #{l["content_moves"]} moves of the content buffer (GpuWork moves #{l["moves"]})"
    move = fx.backend.last_move.not_nil!
    (axis == :col ? {move[1], move[2]} : {move[2], move[1]}).should eq({f.shift, 0}) if i == frames.size - 1
    l["content_clear_px"].should be > 0, "drag frame #{i + 1}: the line was not repainted by clear_region"
    l["content_clear_px"].should be <= rs_line_strip(fx, axis, f.size, f.shift)
  end
  rs_trusted?(fx).should be_true, "the content layer keeps no damage record of its buffer"
end

describe "a VirtualMatrix's content layer: a line resize moves the pixels past the line" do
  {
    {"a data column, widen and shrink", :col, 3, [7.0, -3.0, 7.0, -3.0, 7.0, -3.0]},
    {"a data column, widen only", :col, 3, [6.0, 6.0, 6.0, 6.0]},
    {"a data column, shrink only", :col, 3, [-5.0, -5.0, -5.0, -5.0]},
    {"a pinned (sticky) column", :col, 0, [7.0, -3.0, 7.0, -3.0, 7.0, -3.0]},
    {"a data row, widen and shrink", :row, 4, [7.0, -3.0, 7.0, -3.0, 7.0, -3.0]},
  }.each do |(name, axis, index, steps)|
    # RED on main: content backend moves 0 (the shift is an extract-and-blit), clear_region px 0, no record
    it "#{name}: each drag frame one move by its shift, the line and strip repainted, pixels = a clear-and-rerender" do
      fx = Vmd.build(Vmd::Spec.new(60, 30, sticky: 2))
      press = rs_press(fx, axis, index)
      s0 = rs_size(fx.matrix, axis, index)
      pos = 0.0
      frames = steps.map do |dx|
        pos += dx
        rs_frame(fx, axis, index, press, pos)
      end
      rs_size(fx.matrix, axis, index).should eq(s0 + pos) # instrument: the line followed the pointer
      rs_moves!(fx, axis, frames)
    end
  end

  # RED on main: no move at all (clear_region px 0 too). The moved block leaves the buffer: nothing to copy, so at most
  # one move; the region past the line is repainted whole
  it "a widen that pushes the whole region past the line off the buffer's far edge repaints that region" do
    fx = Vmd.build(Vmd::Spec.new(60, 30, sticky: 2))
    m = fx.matrix
    vp = fx.layer.bounds
    index = (m.sticky_col_count...30).select { |c| Vmd.col_border(m, c).x < vp.right - 10.0 }.last
    press = rs_press(fx, :col, index)
    bw = fx.backend.width
    old_b = (m.placed_col_start(index + 1) - fx.layer.buffer_origin.x).to_i
    delta = bw - old_b + 20 # past the far edge
    f = rs_frame(fx, :col, index, press, delta.to_f64)
    l = f.ledger
    f.shift.should eq delta # instrument: the whole region past the line was pushed beyond the buffer
    {l["recentered"], l["full_recenters"], l["new_buffer"], l["swallowed"]}.should eq({0, 0, 0, 0})
    f.pixels[0].should eq(0), f.pixels[1] # green on main
    l["content_moves"].should be <= 1
    l["content_clear_px"].should be >= (bw - old_b).to_i64 * fx.backend.height
  end

  # Was RED on main: the recenter blit-shifted through widget textures (the texture path, since removed; content
  # backend moves 0), clear_region px 0
  it "a drag frame that also recenters drops the shift: one move (the recenter's), clear px <= strips + the moved cells (or the buffer past half of it)" do
    fx = Vmd.build(Vmd::Spec.new(400, 30, sticky: 2))
    press = rs_press(fx, :col, 3)
    rs_frame(fx, :col, 3, press, 7.0) # one plain drag frame first: the record is trusted
    origin = fx.layer.buffer_origin
    f = rs_frame(fx, :col, 3, press, 14.0) { fx.wheel(0.0, -8.0) } # 240 px down in the same frame
    l = f.ledger
    l["swallowed"].should eq 0
    f.shift.should eq 7 # instrument: the frame carried a shift...
    l["recentered"].should eq 1 # ...and recentred (with overlap kept)
    l["full_recenters"].should eq 0
    l["new_buffer"].should eq 0
    f.pixels[0].should eq(0), f.pixels[1] # green on main
    b = fx.backend
    moved = fx.layer.buffer_origin - origin
    l["content_moves"].should eq 1
    move = b.last_move.not_nil!
    {move[1], move[2]}.should eq({-moved.x.to_i, -moved.y.to_i}) # the recenter's move, not the shift's
    l["content_clear_px"].should be > 0
    sum, bounding, buffer = rs_dropped(fx, :col, 3, moved)
    (2 * sum).should be > buffer # instrument: this fixture takes the half-layer branch (one bounding rect)
    l["content_clear_px"].should be <= bounding
  end

  # The same under HALF the buffer: a row near the viewport's bottom in a tall window, dragged in a frame that also
  # recenters by one cache extent - the strip and the region past the line are both bands at the buffer's bottom
  it "a drag frame that recenters by one extent, its damage under half the buffer: clear px <= strips + the moved cells" do
    fx = Vmd.build(Vmd::Spec.new(400, 30, sticky: 2, h: 800))
    m = fx.matrix
    vp = fx.layer.bounds
    index = (m.sticky_row_count...400).select { |r| Vmd.row_border(m, r).y < vp.bottom - 10.0 }.last
    press = rs_press(fx, :row, index)
    rs_frame(fx, :row, index, press, 7.0) # one plain drag frame first: the record is trusted
    origin = fx.layer.buffer_origin
    f = rs_frame(fx, :row, index, press, 14.0) { fx.wheel(0.0, -4.0) } # 120 px down in the same frame
    l = f.ledger
    l["swallowed"].should eq 0
    f.shift.should eq 7         # instrument: the frame carried a shift...
    l["recentered"].should eq 1 # ...and recentred (with overlap kept)
    {l["full_recenters"], l["new_buffer"]}.should eq({0, 0})
    f.pixels[0].should eq(0), f.pixels[1]
    moved = fx.layer.buffer_origin - origin
    l["content_moves"].should eq 1
    {fx.backend.last_move.not_nil![1], fx.backend.last_move.not_nil![2]}.should eq({-moved.x.to_i, -moved.y.to_i})
    sum, _, buffer = rs_dropped(fx, :row, index, moved)
    (2 * sum).should be < buffer # instrument: under half the buffer, so the rects are cut free, not bounded
    l["content_clear_px"].should be > 0
    l["content_clear_px"].should be <= sum
  end

  # RED on main: the jump clears the content layer whole (a layer clear), not whole damage by clear_region
  it "a jump past the buffer during a drag is whole damage, no move" do
    fx = Vmd.build(Vmd::Spec.new(400, 30, sticky: 2))
    press = rs_press(fx, :col, 3)
    rs_frame(fx, :col, 3, press, 7.0)
    origin = fx.layer.buffer_origin
    f = rs_frame(fx, :col, 3, press, 14.0) { fx.wheel(0.0, -40.0) } # 1200 px
    l = f.ledger
    l["swallowed"].should eq 0
    f.shift.should eq 7 # instrument: the frame carried a shift
    b = fx.backend
    (fx.layer.buffer_origin.y - origin.y).abs.should be >= b.height # instrument: past the buffer
    f.pixels[0].should eq(0), f.pixels[1] # green on main
    l["content_moves"].should eq 0
    l["content_clear_px"].should be >= b.width.to_i64 * b.height - (b.width + b.height)
  end
end

# A matrix in a panel, and a second opaque panel the size of the window that covers it where the spec puts it
class RsCoveredApp < Vmd::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Covered", Vmd::W, Vmd::H)
    grid = CrymbleUI::WindowPanel.new("Grid", 10.0, 10.0, Vmd::W - 40.0, Vmd::H - 40.0, id: "grid")
    grid.add_child(super)
    window.add_child(grid)
    cover = CrymbleUI::WindowPanel.new("Cover", 0.0, 0.0, Vmd::W.to_f64, Vmd::H.to_f64, id: "cover")
    cover.add_child(SolidColorCell.new(CrymbleUI::Color.new(40, 40, 40, 255)))
    window.add_child(cover)
    window
  end
end

# The cover's close button, pressed through the App (a closed panel is hidden: it stays in the window)
private def rs_close(app : CrymbleUI::App, cover : CrymbleUI::WindowPanel) : Nil
  at = cover.close_button_rect.center
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
  cover.closed.should be_true # instrument: the click closed it
end

describe "a VirtualMatrix's content layer: a line dragged while the matrix is covered, then shown" do
  # Was RED on main: on the reveal the content backend made no move (the extract-and-blit of the summed shift, on the
  # texture path since removed). After CODE the record stays trusted across the covered skips and the stored shift is
  # REPLACED per drag frame: one move, by the LAST frame's delta; the cells the earlier deltas moved are repainted by
  # the record diff.
  it "the reveal moves once, by the last delta, and shows what a clear-and-rerender shows" do
    spec = Vmd::Spec.new(60, 30, sticky: 2)
    app = RsCoveredApp.new(spec)
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(spec.w, spec.h)
    fx = Vmd::Fixture.new(app, renderer, spec)
    cover = app.find("cover").not_nil!.as(CrymbleUI::WindowPanel)
    renderer.settle_rendering(app) # laid out: the close button is where the click goes
    rs_close(app, cover)           # away: the grid shows
    renderer.settle_rendering(app)
    m = fx.matrix
    press = Vmd.col_border(m, 3)
    m.on_mouse_down(press) # the press reaches the grid directly: no click can while it is covered
    m.resize_axis.should eq CrymbleUI::VirtualMatrix::ResizeAxis::Col # instrument: the border was grabbed
    cover.open # over the grid again
    cover.bring_to_front # in front: the press raised the grid's panel
    renderer.settle_rendering(app)
    pos = 0.0
    last = 0
    [7.0, 5.0, -3.0, 6.0].each do |dx|
      pos += dx
      l = Vmd.frame(fx) { m.on_mouse_move(CrymbleUI::Vec2.new(press.x + pos, press.y)) }
      l["content_pass"].should eq 0 # instrument: covered - the content layer is not painted
      CrymbleUI::LayerRenderer.rendered_layer_ids.should_not contain("panel_grid")
      last = dx.to_i
    end
    ledger = Vmd.frame(fx) { rs_close(app, cover) } # the cover goes
    ledger["swallowed"].should eq 0
    ledger["content_pass"].should eq 1 # instrument: the reveal paints the grid
    {ledger["recentered"], ledger["full_recenters"], ledger["new_buffer"]}.should eq({0, 0, 0})
    pixels = Vmd.rerender_diff(fx)
    pixels[0].should eq(0), pixels[1] # green on main
    ledger["content_moves"].should eq 1
    move = fx.backend.last_move.not_nil!
    {move[1], move[2]}.should eq({last, 0})
    rs_trusted?(fx).should be_true
  end
end
