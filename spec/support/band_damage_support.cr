require "./matrix_damage_support"

# merge_damage itself, and whether it collapsed `damage` to its bounding rect (its own predicate on its own pieces) -
# a spec's bound on a damage pass asks the function the pass runs
module CrymbleUI::LayerRenderer
  def merged_damage_for_spec(damage : Array(CrymbleUI::Rect), whole : CrymbleUI::Rect) : {Array(CrymbleUI::Rect), Bool}
    merged = cut_damage(damage, whole)
    {merge_damage(damage, whole), damage_collapses?(merged, whole)}
  end
end

# Shared by the sticky-band damage specs (band_damage*_spec.cr, arc 2c): a VirtualMatrix's three sticky bands (the
# chrome ScrollView's sticky_row_layer - pinned rows, the column ruler, slides in x -, sticky_col_layer - pinned
# columns, the row ruler, slides in y - and sticky_corner_layer - the corner cells, the corner ruler and the corner
# row strip, which never slide), on Vmd's fixtures. What the specs read: the bands' own buffers (clears, moves, which
# part a pass repainted), the cells' and rulers' band-local rects, their primitives versions where a node is already
# valid, the pairing keys a band's damage pass gave its widgets, and pixels of the WHOLE composited window against a
# fresh render (Vmd.fresh_diff: a new fixture, cleared and rendered whole).
module Vbd
  BANDS = {"row", "col", "corner"}

  # The key a ruler-like widget pairs by on a band (its role, in a namespace of its own: bit 62, never a cell's bit 63
  # nor an index)
  ROLE_BIT = 1_u64 << 62

  def self.sv(fx : Vmd::Fixture) : CrymbleUI::ScrollView
    fx.matrix.content_scroll_view || raise "the matrix has no chrome ScrollView"
  end

  def self.bands(fx : Vmd::Fixture) : Hash(String, CrymbleUI::Layer)
    s = sv(fx)
    out = {} of String => CrymbleUI::Layer
    s.sticky_row_layer.try { |l| out["row"] = l }
    s.sticky_col_layer.try { |l| out["col"] = l }
    s.sticky_corner_layer.try { |l| out["corner"] = l }
    out
  end

  def self.band(fx : Vmd::Fixture, name : String) : CrymbleUI::Layer
    bands(fx)[name]? || raise "the matrix has no #{name} band"
  end

  def self.backend(l : CrymbleUI::Layer) : CrymbleUI::Testing::TestRenderBackend
    l.backend.as?(CrymbleUI::Testing::TestRenderBackend) || raise "band #{l.id} has no buffer"
  end

  def self.band_of(fx : Vmd::Fixture, w : CrymbleUI::Widget) : String?
    bands(fx).each { |n, l| return n if w.render_layer.same?(l) }
    nil
  end

  # The active cells on a band, by {row, col}
  def self.cells(fx : Vmd::Fixture) : Hash({Int32, Int32}, CrymbleUI::Widget)
    b = bands(fx).values
    fx.matrix.active_cells.select { |_, w| (l = w.render_layer) && b.any?(&.same?(l)) }
  end

  # The ruler-like widgets, by role
  def self.rulers(m : CrymbleUI::VirtualMatrix) : Hash(String, CrymbleUI::Widget)
    out = {} of String => CrymbleUI::Widget
    m.col_ruler_widget.try { |w| out["col_ruler"] = w }
    m.row_ruler_widget.try { |w| out["row_ruler"] = w }
    m.corner_ruler_widget.try { |w| out["corner_ruler"] = w }
    m.@corner_row_strip_widget.try { |w| out["corner_row_strip"] = w }
    out
  end

  def self.ruler(fx : Vmd::Fixture, role : String) : CrymbleUI::Widget
    rulers(fx.matrix)[role]? || raise "the matrix has no #{role}"
  end

  # A widget's rect in its band's buffer (band cells and rulers hold the matrix's space in their bounds)
  def self.local_rect(fx : Vmd::Fixture, w : CrymbleUI::Widget) : CrymbleUI::Rect
    l = w.render_layer || raise "#{w.class} is on no layer"
    mabs = fx.matrix.absolute_bounds
    o = l.content_rect
    b = w.bounds
    CrymbleUI::Rect.new(mabs.x + b.x - o.x, mabs.y + b.y - o.y, b.width, b.height)
  end

  # Every widget on a band, by a stable identity (a cell its {row, col}, a ruler its role): {band, band-local rect}
  def self.rects(fx : Vmd::Fixture) : Hash(String, {String, CrymbleUI::Rect})
    m = fx.matrix
    keys = m.active_cells.to_h { |k, w| {w.object_id, k} }
    roles = rulers(m).to_h { |r, w| {w.object_id, r} }
    out = {} of String => {String, CrymbleUI::Rect}
    bands(fx).each do |bn, l|
      l.widgets.each do |w|
        id = if k = keys[w.object_id]?
               "c#{k}"
             elsif r = roles[w.object_id]?
               "r#{r}"
             else
               "w#{w.object_id}"
             end
        out["#{bn}:#{id}"] = {bn, local_rect(fx, w)}
      end
    end
    out
  end

  # What a band's buffer did in one step: its clears (a whole clear counted as the buffer), moves and the last move;
  # `area`, the band's shown extent (the layer's size covered to whole pixels) - what whole damage of a damage layer
  # repaints (its buffer is over-allocated past it: a margin nothing composites)
  record BandStep, clear_px : Int64, moves : Int32, whole_clears : Int32, new_buffer : Bool, area : Int64

  # One frame after `input`: per band, what its buffer did
  def self.step(fx : Vmd::Fixture, &input) : Hash(String, BandStep)
    before = bands(fx).transform_values do |l|
      b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
      {b, b.try(&.clear_region_pixels) || 0_i64, b.try(&.clear_count) || 0, b.try(&.move_count) || 0}
    end
    yield
    fx.frame
    out = {} of String => BandStep
    bands(fx).each do |n, l|
      b1 = backend(l)
      b0, cpx, cl, mv = before[n]? || {nil, 0_i64, 0, 0}
      same = b1.same?(b0)
      area = CrymbleUI::PixelSnap.cover(l.size.width).to_i64 * CrymbleUI::PixelSnap.cover(l.size.height)
      whole = b1.clear_count - (same ? cl : 0)
      px = b1.clear_region_pixels - (same ? cpx : 0_i64) + whole * (b1.width.to_i64 * b1.height)
      out[n] = BandStep.new(px, b1.move_count - (same ? mv : 0), whole, !same, area)
    end
    out
  end

  # Arm every band buffer's clear log (cleared), so repainted(...) can tell what a pass repainted
  def self.arm_clear_logs(fx : Vmd::Fixture) : Nil
    bands(fx).each_value { |l| backend(l).clear_log = [] of CrymbleUI::Rect }
  end

  # The pixels of `rect` (band-local) the band's buffer cleared since its log was armed - rasterised, an overlap once
  def self.repainted(fx : Vmd::Fixture, band : String, rect : CrymbleUI::Rect) : Int32
    b = backend(band(fx, band))
    log = b.clear_log || raise "the #{band} band's clear log is not armed"
    x0 = rect.x.floor.to_i.clamp(0, b.width)
    x1 = rect.right.ceil.to_i.clamp(0, b.width)
    y0 = rect.y.floor.to_i.clamp(0, b.height)
    y1 = rect.bottom.ceil.to_i.clamp(0, b.height)
    return 0 if x0 >= x1 || y0 >= y1
    n = 0
    (y0...y1).each do |y|
      (x0...x1).each do |x|
        n += 1 if log.any? { |r| x + 0.5 > r.x && x + 0.5 < r.right && y + 0.5 > r.y && y + 0.5 < r.bottom }
      end
    end
    n
  end

  # A widget's primitives version - only for a node that already exists and is valid, so the reading's own get
  # computes nothing (a margin cell computed by the probe is no move); nil otherwise
  def self.valid_version(w : CrymbleUI::Widget) : UInt64?
    node = w.primitives_node
    return nil unless node && node.valid?
    w.primitives_version
  end

  # Over `steps`, the band cells whose version moved: {value-equal (the same primitives and size: a re-derive with
  # nothing new), real (a change), position-only touches of band cells}
  def self.version_moves(fx : Vmd::Fixture, steps : Int32, &input : Int32 -> Nil) : {Int32, Int32, Int32, Array(String)}
    equal = 0
    real = 0
    touches = 0
    where = [] of String
    band_ids = Set(UInt64).new
    CrymbleUI::Widget.position_touch_probe = ->(w : CrymbleUI::Widget) do
      touches += 1 if band_ids.includes?(w.object_id)
      nil
    end
    begin
      steps.times do |i|
        cs = cells(fx)
        band_ids.clear
        cs.each_value { |w| band_ids << w.object_id }
        known = {} of {Int32, Int32} => {UInt64, UInt64, Array(CrymbleUI::DrawPrimitive), CrymbleUI::Size}
        cs.each do |k, w|
          next unless v = valid_version(w)
          known[k] = {w.object_id, v, w.get_primitives(w.bounds).dup, w.bounds.size}
        end
        input.call(i)
        fx.frame
        cells(fx).each do |k, w|
          next unless (was = known[k]?) && was[0] == w.object_id
          v = w.primitives_version
          next if v == was[1]
          if w.get_primitives(w.bounds) == was[2] && w.bounds.size == was[3]
            equal += 1
            where << "#{k}@#{i + 1}"
          else
            real += 1
          end
        end
      end
    ensure
      CrymbleUI::Widget.position_touch_probe = nil
    end
    {equal, real, touches, where}
  end

  # ===== The band clear-px bound (arc 2c T2) =====
  # Per step and band: the rects a correct pass must repaint - cells that entered or left, cells whose size changed
  # (both places), cells that moved off the slide (both places: clamped compound labels), a ruler's strip when its
  # axis moved or its size changed, and the strip the slide uncovers - in the band's buffer
  def self.expected_rects(fx : Vmd::Fixture, before : Hash(String, {String, CrymbleUI::Rect}),
                          after : Hash(String, {String, CrymbleUI::Rect}), ps0 : CrymbleUI::Vec2,
                          ps1 : CrymbleUI::Vec2) : Hash(String, Array(CrymbleUI::Rect))
    out = {} of String => Array(CrymbleUI::Rect)
    bands(fx).each do |bn, l|
      bw, bh = backend(l).width, backend(l).height
      rects = [] of CrymbleUI::Rect
      sx = bn == "row" ? (ps0.x - ps1.x).to_i : 0 # snap-exempt: painted_scroll is whole
      sy = bn == "col" ? (ps0.y - ps1.y).to_i : 0 # snap-exempt: painted_scroll is whole
      b = before.select { |_, v| v[0] == bn }
      a = after.select { |_, v| v[0] == bn }
      (a.keys - b.keys).each { |k| rects << a[k][1] }
      (b.keys - a.keys).each { |k| rects << b[k][1] }
      (a.keys & b.keys).each do |k|
        r0, r1 = b[k][1], a[k][1]
        if k.includes?(":r")
          rects << r1 if (bn == "row" && sx != 0) || (bn == "col" && sy != 0) || r0.size != r1.size
        elsif r0.size != r1.size || (r1.x - r0.x).round != sx || (r1.y - r0.y).round != sy
          rects << r0 << r1
        end
      end
      if sx != 0 || sy != 0
        kx0, kx1 = Math.max(0, sx), Math.min(bw, bw + sx)
        ky0, ky1 = Math.max(0, sy), Math.min(bh, bh + sy)
        rects << CrymbleUI::Rect.new(0.0, 0.0, kx0.to_f64, bh.to_f64) if kx0 > 0
        rects << CrymbleUI::Rect.new(kx1.to_f64, 0.0, (bw - kx1).to_f64, bh.to_f64) if kx1 < bw
        rects << CrymbleUI::Rect.new(0.0, 0.0, bw.to_f64, ky0.to_f64) if ky0 > 0
        rects << CrymbleUI::Rect.new(0.0, ky1.to_f64, bw.to_f64, (bh - ky1).to_f64) if ky1 < bh
      end
      out[bn] = rects
    end
    out
  end

  # The rects' area in whole pixels of a bw x bh buffer, an overlap once
  def self.raster(rects : Array(CrymbleUI::Rect), bw : Int32, bh : Int32) : Int64
    grid = Bytes.new(bw * bh)
    rects.each do |r|
      x0 = r.x.floor.to_i.clamp(0, bw)
      x1 = r.right.ceil.to_i.clamp(0, bw)
      y0 = r.y.floor.to_i.clamp(0, bh)
      y1 = r.bottom.ceil.to_i.clamp(0, bh)
      (y0...y1).each { |y| (x0...x1).each { |x| grid[y * bw + x] = 1_u8 } }
    end
    grid.count(1_u8).to_i64
  end

  # The bound of one band's step: c x the expected rects' area, or - where merge_damage's own predicate collapses the
  # expected rects to their bounding rect (more than DAMAGE_RECTS_MAX pieces, or over half the band) - that bounding
  # rect, covered to whole pixels (the spans' own quantization). {bound, collapsed, expected px}
  def self.bound(renderer : CrymbleUI::Testing::TestRenderer, rects : Array(CrymbleUI::Rect), bw : Int32, bh : Int32,
                 c : Float64) : {Float64, Bool, Int64}
    whole = CrymbleUI::Rect.new(0.0, 0.0, bw.to_f64, bh.to_f64)
    px = raster(rects, bw, bh)
    return {0.0, false, 0_i64} if px == 0
    merged, collapsed = renderer.merged_damage_for_spec(rects, whole)
    if collapsed
      u = merged.reduce { |x, y| x.union(y) }
      x0, x1 = u.x.floor.clamp(0.0, bw.to_f64), u.right.ceil.clamp(0.0, bw.to_f64)
      y0, y1 = u.y.floor.clamp(0.0, bh.to_f64), u.bottom.ceil.clamp(0.0, bh.to_f64)
      {(x1 - x0) * (y1 - y0), true, px}
    else
      {c * px, false, px}
    end
  end

  # `steps` inputs, each band's clear px against its bound; the steps over it, as "band@step clear/bound(expected)"
  def self.over_bound(fx : Vmd::Fixture, steps : Int32, c : Float64, &input : Int32 -> Nil) : Array(String)
    over = [] of String
    steps.times do |i|
      before = rects(fx)
      ps0 = fx.matrix.painted_scroll
      st = step(fx) { input.call(i) }
      exp = expected_rects(fx, before, rects(fx), ps0, fx.matrix.painted_scroll)
      bands(fx).each do |bn, l|
        s = st[bn]
        b = backend(l)
        bd, collapsed, px = bound(fx.renderer, exp[bn]? || [] of CrymbleUI::Rect, b.width, b.height, c)
        if s.clear_px > bd
          over << "#{bn}@#{i + 1} #{s.clear_px}/#{bd.round.to_i64}(#{px}#{collapsed ? " collapsed" : ""}#{s.whole_clears > 0 ? " whole_clears=#{s.whole_clears}" : ""})"
        end
      end
    end
    over
  end

  # ===== Pairing keys =====
  # The pairing keys the band layers' damage passes gave their top-level widgets during the block: {layer id,
  # widget, key} per widget per pass
  def self.keys_during(&) : Array({String, CrymbleUI::Widget, UInt64})
    seen = [] of {String, CrymbleUI::Widget, UInt64}
    CrymbleUI::LayerRenderer.damage_key_probe = ->(l : CrymbleUI::Layer, w : CrymbleUI::Widget, k : UInt64) do
      seen << {l.id, w, k} if l.id.starts_with?("sticky_")
      nil
    end
    begin
      yield
    ensure
      CrymbleUI::LayerRenderer.damage_key_probe = nil
    end
    seen
  end

  # A cell's canonical key (the matrix's: its merged region's top-left, bit 63)
  def self.cell_key(m : CrymbleUI::VirtualMatrix, w : CrymbleUI::Widget) : UInt64?
    k = m.active_cells.find { |_, c| c.same?(w) }.try(&.[0]) || return nil
    tl = m.get_bounding_box(k)[0]
    (1_u64 << 63) | (tl[0].to_u64 << 32) | tl[1].to_u64
  end

  # ===== Pixels =====
  # A fresh build whose model answers `fx`'s line sizes from its first frame (every line whose size is not the
  # default's), at `fx`'s spec, model seed and scroll - cleared and rendered whole: the oracle after a line resize
  # (Vmd.fresh rebuilds at the default sizes; setting the sizes through the API afterwards would take the path under test)
  def self.fresh_sized(fx : Vmd::Fixture) : Vmd::Fixture
    m = fx.matrix
    defaults = Vmd::Adapter.new(fx.spec.rows, fx.spec.cols, fx.spec.merges, fx.spec.sticky, fx.spec.zero_rows).get_sizes
    rows = {} of Int32 => Float64
    cols = {} of Int32 => Float64
    m.rows.times { |i| rows[i] = m.get_row_height(i) if i >= defaults[0].size || (m.get_row_height(i) - defaults[0][i]).abs > 1e-9 }
    m.cols.times { |i| cols[i] = m.get_col_width(i) if i >= defaults[1].size || (m.get_col_width(i) - defaults[1][i]).abs > 1e-9 }
    o = m.scroll_offset
    fresh = Vmd.build(fx.spec, cell: fx.app.cell, seed: fx.adapter.seed, line_sizes: {rows, cols},
      offset: o == CrymbleUI::Vec2.zero ? nil : o)
    fresh.matrix.scroll_offset.should eq o # instrument: the fresh render shows the same scroll
    fresh.matrix.placed_row_cum.should eq m.placed_row_cum # instrument: the same lines
    fresh.matrix.placed_col_cum.should eq m.placed_col_cum
    fresh
  end

  def self.fresh_sized_diff(fx : Vmd::Fixture) : {Int32, String}
    Vmd.window_diff(fx.renderer, fresh_sized(fx).renderer)
  end

  # The window pixels inside `rect` (window space) that differ between two renderers
  def self.region_diff(a : CrymbleUI::Testing::TestRenderer, b : CrymbleUI::Testing::TestRenderer,
                       rect : CrymbleUI::Rect) : Int32
    n, _ = Vmd.window_diff(a, b)
    return 0 if n == 0
    w = a.backend.width
    pa = a.backend.capture_region_pixels(0, 0, w, a.backend.height)
    pb = b.backend.capture_region_pixels(0, 0, w, b.backend.height)
    count = 0
    pa.each_with_index do |v, i|
      next if v == pb[i]
      count += 1 if rect.contains_point(CrymbleUI::Vec2.new(i % w + 0.5, i // w + 0.5))
    end
    count
  end

  # A band's rect in window space
  def self.window_rect(l : CrymbleUI::Layer) : CrymbleUI::Rect
    l.bounds
  end
end

class CrymbleUI::ScrollView # spec-side: the thumb's geometry, for a press on it (private in src)
  def vbd_vertical_thumb_center_y : Float64
    (bar = scrollbar(true)).thumb_start { scroll_offset } + bar.thumb_length / 2.0
  end

  def vbd_horizontal_thumb_center_x : Float64
    (bar = scrollbar(false)).thumb_start { scroll_offset } + bar.thumb_length / 2.0
  end
end

module Vbd
  # The rulers whose cached primitives (a valid node's memo - what a damage pass paints) differ from a fresh
  # to_primitives: a stale ruler cache, by role
  def self.stale_rulers(fx : Vmd::Fixture) : Array(String)
    rulers(fx.matrix).compact_map do |role, w|
      next unless w.has_valid_primitive_cache?
      cached = w.get_primitives(w.bounds)
      fresh = CrymbleUI::PrimitiveBuilder.not_drawing { w.to_primitives(w.bounds) }
      "#{role} (#{cached.size} cached vs #{fresh.size} fresh primitives)" unless cached == fresh
    end
  end
end

module Vbd
  # Under -Dcache_validation: how many frames each band was validated in (CacheValidation.validated), by band name;
  # empty in other builds
  def self.validated(fx : Vmd::Fixture) : Hash(String, Int32)
    out = {} of String => Int32
    {% if flag?(:cache_validation) %}
      bands(fx).each { |n, l| out[n] = CrymbleUI::CacheValidation.validated[l.id] }
    {% end %}
    out
  end

  # Under -Dcache_validation: every band was validated again since `before` (validated(fx) then) - the validator sees
  # the bands, with no band special case. A no-op in other builds.
  def self.validated_since!(fx : Vmd::Fixture, before : Hash(String, Int32)) : Nil
    {% if flag?(:cache_validation) %}
      now = validated(fx)
      grew = now.select { |n, v| v > (before[n]? || 0) }.keys
      grew.sort.should eq(now.keys.sort), "the validator validated the bands #{grew} of #{now.keys} (frames: #{before} -> #{now})"
    {% end %}
  end
end

module Vbd
  # A band's buffer over its shown extent (the layer's size covered to whole pixels): what the band holds for the
  # composite to show
  def self.band_pixels(l : CrymbleUI::Layer) : Array(UInt32)
    backend(l).capture_region_pixels(0, 0, CrymbleUI::PixelSnap.cover(l.size.width), CrymbleUI::PixelSnap.cover(l.size.height))
  end

  private def self.pixels_diff(name : String, a : Array(UInt32), b : Array(UInt32)) : Int32
    return -1 unless a.size == b.size
    a.each_with_index.count { |(v, i)| v != b[i] }
  end

  # The band layers' buffers (each its shown extent) against the same tree with every layer it shows cleared and
  # rendered whole: the bands' own claim, apart from what composites over them (the matrix's overlays). For what a
  # fresh build cannot hold - focus, an open editor, its caret.
  def self.band_rerender_diff(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer,
                              bands : Array(CrymbleUI::Layer)) : {Int32, String}
    before = bands.map { |l| band_pixels(l) }
    CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
    renderer.render_frame(app)
    parts = bands.map_with_index { |l, i| {l.id, pixels_diff(l.id, before[i], band_pixels(l))} }
    {parts.sum(&.[1]), parts.reject { |(_, d)| d == 0 }.map { |(id, d)| "#{id} #{d} px" }.join(", ")}
  end

  def self.band_rerender_diff(fx : Vmd::Fixture) : {Int32, String}
    band_rerender_diff(fx.app, fx.renderer, bands(fx).values)
  end

end
