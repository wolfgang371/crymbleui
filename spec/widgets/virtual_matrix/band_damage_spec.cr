require "../../spec_helper"
require "../../support/band_damage_support"

# THE STICKY BANDS ON DAMAGE (arc 2c): a VirtualMatrix's sticky bands (the chrome ScrollView's sticky row, column and
# corner layers) repaint damage from a record, as every other layer does, instead of the blit plan of the texture path
# (since removed); a scroll step SLIDES a band's pixels by the change of the scroll it was painted at (its axis: the row
# band in x, the
# column band in y, the corner never) and repaints only what changed. What makes that cheap is fixed at its source: a
# band cell moved position-only no longer re-derives value-equal primitives (its version stays), and a sticky
# compound cell is placed by one rule, not laid out twice per step.
#
# Each example states its claim through a seam: value-equal version moves and position-only
# node touches (Widget.position_touch_probe), no slide (TestRenderBackend#move_count of each band buffer), the bound
# (each band buffer's clears against the area a correct pass repaints - LayerRenderer#merged_damage_for_spec for its
# half-band branch), the pairing keys (LayerRenderer.damage_key_probe: no band pass on main records any).

private def bd_wheel_steps(fx : Vmd::Fixture, n : Int32, dx : Float64, dy : Float64) : Nil
  n.times { fx.wheel(dx, dy); fx.frame }
end

# Per wheel step, which bands ran a damage pass (LayerRenderer.rendered_layer_ids, reset each frame): name => passes
private def bd_band_passes(fx : Vmd::Fixture, steps : Int32, dx : Float64, dy : Float64) : Hash(String, Array(Int32))
  ids = Vbd.bands(fx).transform_values(&.id)
  out = ids.keys.to_h { |n| {n, [] of Int32} }
  steps.times do
    fx.wheel(dx, dy)
    CrymbleUI::LayerRenderer.reset_frame_counters
    fx.frame
    ids.each { |n, id| out[n] << CrymbleUI::LayerRenderer.rendered_layer_ids.count(id) }
  end
  out
end

describe "the sticky bands on damage (arc 2c)" do
  after_each { CrymbleUI::FontSizing.reset_zoom }

  # RED (the sticky pass marks all three bands whenever any sticky cell moved or left): on a vertical step nothing on
  # the row band (column headers, the column ruler - its axis is x) nor on the corner changes, so they run no damage
  # pass; the column band, which slides, runs one each step. Counted per band layer.
  it "runs no pass on the row band or the corner on a vertical wheel step" do
    fx = Vmd.build(Vmd.sticky)
    passes = bd_band_passes(fx, 8, 0.0, -1.0)
    Vmd.fresh_diff(fx)[0].should eq 0
    passes["col"].should eq([1] * 8), "column band passes per vertical step: #{passes["col"]}" # instrument: it slides
    {passes["row"].sum, passes["corner"].sum}.should eq({0, 0}), "damage passes per vertical step: row band #{passes["row"]}, corner #{passes["corner"]}"
  end

  # After a scroll on both axes every band shows its cells, and the pixels are a fresh render's.
  it "shows every band's cells as a fresh render after a scroll on both axes" do
    fx = Vmd.build(Vmd.sticky)
    bd_wheel_steps(fx, 3, -1.0, -1.0)
    cells = Vbd.cells(fx)
    cells.size.should be > 0 # instrument: band cells
    Vbd.bands(fx).size.should eq 3
    Vmd.fresh_diff(fx)[0].should eq 0 # the ink shown is a fresh render's
  end

  # RED on main: band cells re-derive value-equal primitives every step (a position-only move touches the node; a
  # sticky compound cell is laid out twice per step at two sizes) - compound: 50 value-equal moves and 91
  # position-only touches over 8 horizontal steps. The plain shapes are red on main by the switch only: main's blit
  # plan moves plain band cells without a layout, so the producer shows once every band step places its cells. The
  # instrument reads a version only where the node was already valid before its own get. Positive control below.
  {% for shape in [{"plain", "Vmd.sticky", 0.0, -1.0}, {"plain, horizontal", "Vmd.sticky", -1.0, 0.0}, {"compound", "Vmd.compound", -1.0, 0.0}, {"compound, vertical", "Vmd.compound", 0.0, -1.0}] %}
    it "moves no band cell's version with value-equal output over scroll steps ({{ shape[0].id }} bands)" do
      fx = Vmd.build({{ shape[1].id }})
      equal, real, touches, where = Vbd.version_moves(fx, 8) { fx.wheel({{ shape[2] }}, {{ shape[3] }}) }
      summary = "#{equal} band-cell versions moved with value-equal primitives and size over 8 steps (#{where.first(8).join(" ")}), #{real} with a real change; #{touches} position-only moves touched a band cell's primitives node"
      equal.should eq(0), summary
      touches.should eq(0), summary
    end
  {% end %}

  # GUARD (green on main), the positive control of the instrument: a compound header crossing the band edge is
  # clamped - its size changes on the steps that move the edge through it, and its version moves with it
  it "moves the version of a band cell whose size changed (positive control)" do
    fx = Vmd.build(Vmd.compound)
    equal, real, _, _ = Vbd.version_moves(fx, 12) { fx.wheel(-1.0, 0.0) }
    real.should be > 0
  end

  # RED on main: the slide. A scroll step slides the band of its axis (one move of its buffer per step), the other band
  # and the corner do not move; the pixels are a fresh render's.
  {% for axis in [{"vertical", 0.0, -1.0, "col", "row"}, {"horizontal", -1.0, 0.0, "row", "col"}] %}
    it "slides the {{ axis[3].id }} band on every {{ axis[0].id }} step, the others not" do
      fx = Vmd.build(Vmd.sticky)
      moves = {} of String => Array(Int32)
      6.times do
        st = Vbd.step(fx) { fx.wheel({{ axis[1] }}, {{ axis[2] }}) }
        st.each { |n, s| (moves[n] ||= [] of Int32) << s.moves }
      end
      Vmd.fresh_diff(fx)[0].should eq 0
      moves[{{ axis[3] }}].should eq([1] * 6), "the {{ axis[3].id }} band's buffer moved #{moves[{{ axis[3] }}]} times per {{ axis[0].id }} step (one slide each expected)"
      moves[{{ axis[4] }}].sum.should eq 0
      moves["corner"].sum.should eq 0
    end
  {% end %}

  it "slides the row band on x and the column band on y on a diagonal step, never the corner" do
    fx = Vmd.build(Vmd.sticky)
    moves = Hash(String, Int32).new(0)
    6.times { Vbd.step(fx) { fx.wheel(-1.0, -1.0) }.each { |n, s| moves[n] += s.moves } }
    Vmd.fresh_diff(fx)[0].should eq 0
    moves["corner"].should eq 0
    {moves["row"], moves["col"]}.should eq({6, 6}), "band moves over 6 diagonal steps: #{moves}"
  end

  # RED on main by the switch (no band moves on main either): a column drag - of a sticky column or a data column -
  # slides nothing; the pixels are a clear-and-rerender's
  {% for col in [{"sticky", 0}, {"data", 3}] %}
    it "slides no band on a {{ col[0].id }}-column drag" do
      fx = Vmd.build(Vmd.sticky)
      p = Vmd.col_border(fx.matrix, {{ col[1] }})
      fx.app.handle_mouse_down(p)
      pos = 0.0
      moves = Hash(String, Int32).new(0)
      6.times do |i|
        pos += i.even? ? 7.0 : -3.0
        Vbd.step(fx) { fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + pos, p.y)) }.each { |n, s| moves[n] += s.moves }
      end
      Vmd.rerender_diff(fx)[0].should eq 0
      fx.app.handle_mouse_up(CrymbleUI::Vec2.new(p.x + pos, p.y))
      moves.values.sum.should eq(0), "band moves during the drag: #{moves}"
    end
  {% end %}

  # RED on main by the switch (main clears the band whole anyway): a jump past the band's extent along its axis keeps
  # nothing - whole damage (the band's shown extent: BandStep#area), no move
  it "repaints a band whole, with no move, on a jump past its extent" do
    fx = Vmd.build(Vmd.sticky)
    col = Vbd.band(fx, "col")
    st = Vbd.step(fx) { fx.matrix.scroll_offset = CrymbleUI::Vec2.new(0.0, col.bounds.height * 3.0) }
    Vmd.fresh_diff(fx)[0].should eq 0
    st["col"].moves.should eq 0
    st["col"].clear_px.should be >= st["col"].area
  end

  # RED on main: the band clear-px bound. Per step, each band's clears <= c x what a correct pass repaints (cells
  # entered / left / resized / moved off the slide, the ruler strips whose axis moved, the uncovered strips), or -
  # where merge_damage's own predicate collapses those rects - their bounding rect, snapped. Plain shapes c = 1.5 over
  # 16-step runs: also the index-key mutation's red (it repaints whole bands from step 8). Compound, merged and
  # fractional shapes c = 2.5 - they bound cost, not pairing.
  {% for run in [{"plain, vertical", "Vmd.sticky", 1.5, 0.0, -1.0}, {"plain, horizontal", "Vmd.sticky", 1.5, -1.0, 0.0}, {"plain, diagonal", "Vmd.sticky", 1.5, -1.0, -1.0}, {"compound header bands, horizontal", "Vmd.compound", 2.5, -1.0, 0.0}, {"merged sticky column, vertical", "Vmd.compound", 2.5, 0.0, -1.0}, {"compound, diagonal", "Vmd.compound", 2.5, -1.0, -1.0}] %}
    it "keeps every band's clear px within its bound per step ({{ run[0].id }}, c = {{ run[2] }})" do
      fx = Vmd.build({{ run[1].id }})
      over = Vbd.over_bound(fx, 16, {{ run[2] }}) { fx.wheel({{ run[3] }}, {{ run[4] }}) }
      Vmd.fresh_diff(fx)[0].should eq 0
      over.should eq([] of String), "#{over.size} band steps over the bound (band@step clear/bound(expected px)): #{over.first(8).join(", ")}"
    end
  {% end %}

  it "keeps every band's clear px within its bound per step (fractional scroll by the thumb at zoom 1.5, c = 2.5)" do
    CrymbleUI::FontSizing.zoom_in
    fx = Vmd.build(Vmd.compound)
    sv = Vbd.sv(fx)
    abs = sv.absolute_bounds
    press = CrymbleUI::Vec2.new(abs.x + abs.width - 8.0, abs.y + sv.vbd_vertical_thumb_center_y)
    sv.on_mouse_down(press)
    y = press.y
    over = Vbd.over_bound(fx, 12, 2.5) { |i| y += [0.7, 1.3, 0.9, 2.1][i % 4]; sv.on_mouse_move(CrymbleUI::Vec2.new(press.x, y)) }
    fx.matrix.scroll_offset.y.should_not eq fx.matrix.scroll_offset.y.floor # instrument: a fractional scroll
    sv.on_mouse_up(CrymbleUI::Vec2.new(press.x, y))
    Vmd.fresh_diff(fx)[0].should eq 0
    over.should eq([] of String), "#{over.size} band steps over the bound: #{over.first(8).join(", ")}"
  end

  # The rebuild bound (same adapter): the formula above on each rebuild's frame (margin cells left / entered, rulers
  # under their role keys, new instances paired by value under the different-widget rule). A rebuild keeps the band
  # layers (the matrix's chrome ScrollView pairs with its successor, its layers carry), so a rebuild with nothing
  # changed is expected to clear 0 px. Measured before the carry (2026-10-29, scrolled (-1, -2), two rebuilds each):
  # row 28908 + column 83148 + corner 16236 px per rebuild, each band's shown extent, against an expected area of 0.
  {% for run in [{"plain", "Vmd.sticky", 1.5}, {"compound", "Vmd.compound", 2.5}] %}
    it "keeps every band's clear px within its bound on a DSL rebuild ({{ run[0].id }}, c = {{ run[2] }})" do
      fx = Vmd.build({{ run[1].id }})
      4.times { fx.wheel(-1.0, -2.0); fx.frame }
      fx.matrix.scroll_offset.x.should be > 0.0 # instrument: scrolled on both axes (the bands off scroll 0)
      fx.matrix.scroll_offset.y.should be > 0.0
      swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
      over = Vbd.over_bound(fx, 3, {{ run[2] }}) { fx.app.rebuild }
      CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq swallowed
      Vmd.fresh_diff(fx)[0].should eq 0
      over.should eq([] of String), "#{over.size} band rebuilds over the bound (band@rebuild clear/bound(expected px)): #{over.first(8).join(", ")}"
    end
  {% end %}

  # RED on main: no band pass records a key. On every band pass a ruler-like widget pairs by its role (bit 62, one key
  # per role, the same across steps and a rebuild) and a cell by the matrix's canonical key; misses 0.
  it "pairs band rulers by role key and band cells by their canonical key, across steps and a rebuild" do
    fx = Vmd.build(Vmd.sticky)
    roles = Vbd.rulers(fx.matrix).to_h { |r, w| {w.object_id, r} }
    seen = Vbd.keys_during do
      bd_wheel_steps(fx, 3, -1.0, -1.0)
      fx.app.rebuild
      fx.renderer.settle_rendering(fx.app)
      roles.merge!(Vbd.rulers(fx.matrix).to_h { |r, w| {w.object_id, r} })
      bd_wheel_steps(fx, 3, -1.0, 0.0)
    end
    hits = 0
    misses = [] of String
    role_keys = Hash(String, Set(UInt64)).new { |h, k| h[k] = Set(UInt64).new }
    seen.each do |(lid, w, k)|
      if r = roles[w.object_id]?
        role_keys[r] << k
        if k & Vbd::ROLE_BIT != 0 && k >> 63 == 0
          hits += 1
        else
          misses << "#{lid} #{r} key=#{k.to_s(16)}"
        end
      elsif want = Vbd.cell_key(fx.matrix, w)
        k == want ? (hits += 1) : misses << "#{lid} cell key=#{k.to_s(16)} want=#{want.to_s(16)}"
      end
    end
    hits.should be > 0, "no band pass recorded a pairing key (#{seen.size} band keys seen: no band pass ran)"
    misses.should eq([] of String), "#{misses.size} band keys missed: #{misses.first(6).join("; ")}"
    role_keys.each { |r, ks| ks.size.should eq(1), "the #{r} paired by #{ks.size} keys across steps and the rebuild" }
    role_keys.values.map(&.first).uniq.size.should eq role_keys.size # one key per role
  end

  # RED on main by the switch (main repaints a new adapter whole too): a new adapter instance is a new world - every
  # band repaints whole (its shown extent)
  it "repaints every band whole when the adapter is a new instance" do
    fx = Vmd.build(Vmd.sticky, new_adapter: true)
    bd_wheel_steps(fx, 2, -1.0, -1.0)
    st = Vbd.step(fx) { fx.app.rebuild }
    Vmd.fresh_diff(fx)[0].should eq 0
    st.each { |n, s| s.clear_px.should be >= s.area }
  end
end
