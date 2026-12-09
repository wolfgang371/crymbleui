require "../../src/crymble-ui"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/window_panel"
require "../../src/testing/test_renderer"
require "./solid_color_cell"

# Shared by the VirtualMatrix-content damage specs (matrix_damage*_spec.cr, arc 2b): a matrix of solid-colour cells
# (each cell its own colour, keyed by its merged region's top-left, so a cell painted in another's place is a wrong
# pixel; no anti-aliasing; SolidColorCell places no ink a scroll moves), plain / compound / sticky shapes, a DSL app
# (a new matrix each build, the same adapter unless asked), a fresh render of the same scroll, a clear-and-rerender of
# every layer the matrix shows, and the ledger of one frame. What the specs assert is pixels of the WHOLE composited
# window (bands + content + overlays + scrollbars) and counters of the frame.
module Vmd
  W = 700
  H = 420

  alias Merge = {Tuple(Int32, Int32), Tuple(Int32, Int32)}

  # compound_scroll's kinds: row-spanning headers in col 0 and 1, column-spanning headers in row 0 and 1, merged data
  # blocks of mixed size
  def self.compound_merges : Array(Merge)
    merges = [] of Merge
    (0...50).each { |k| merges << { {2 + k * 4, 0}, {5 + k * 4, 0} } }
    (0...25).each { |k| merges << { {2 + k * 8, 1}, {9 + k * 8, 1} } }
    (0...9).each { |k| merges << { {0, 2 + k * 4}, {0, 5 + k * 4} } }
    (0...19).each { |k| merges << { {1, 2 + k * 2}, {1, 3 + k * 2} } }
    (0...20).each { |k| merges << { {10 + k * 9, 6 + (k % 5) * 6}, {12 + k * 9, 8 + (k % 5) * 6} } }
    merges
  end

  def self.color(row : Int32, col : Int32, seed : Int32 = 0) : CrymbleUI::Color
    CrymbleUI::Color.new(((row * 37 + col * 73 + 50 + seed * 29) % 200 + 30).to_i, ((row * 59 + col * 41 + 80) % 200 + 30).to_i,
      ((row * 83 + col * 17 + 110 + seed * 53) % 200 + 30).to_i, 255)
  end

  # Rows x cols of SolidColorCells; `merges` (top-left, bottom-right) inclusive; the first `sticky` rows and cols
  # pinned; `zero_rows` laid out at height 0; `cell` replaces the solid cell for the keys it answers (layer-owning or
  # overflowing cells); `seed` changes every colour (a model that differs)
  class Adapter
    include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

    property rows : Int32
    property cols : Int32
    property seed : Int32 = 0
    property writes = {} of {Int32, Int32} => CrymbleUI::Color
    property cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil
    property start_frames : Int32 = 0
    property on_start_frame : Proc(Nil)? = nil
    # Row inserts (+1) and deletes (-1) applied to the model, in order: {at, delta} - a cell paints the colour of the
    # row it came from, an inserted row its own
    property row_edits = [] of {Int32, Int32}

    # The trailing lines of each axis that are sticky (its scroll order), changed by a reload
    setter sticky : Int32

    def initialize(@rows : Int32, @cols : Int32, @merges : Array(Merge) = [] of Merge, @sticky : Int32 = 0,
                   @zero_rows : Array(Int32) = [] of Int32)
    end

    def row_count : Int32
      @rows
    end

    def col_count : Int32
      @cols
    end

    def get_scrollorder : {Array(Int32), Array(Int32)}
      s_r = Math.min(@sticky, @rows)
      s_c = Math.min(@sticky, @cols)
      {(s_r...@rows).to_a + (0...s_r).to_a.reverse, (s_c...@cols).to_a + (0...s_c).to_a.reverse}
    end

    # Line sizes the model answers instead of the defaults (frame-height multiples, by row / by column): a fresh build
    # with another fixture's line sizes from its first frame
    property line_sizes : {Hash(Int32, Float64), Hash(Int32, Float64)}? = nil

    def get_sizes : {Array(Float64), Array(Float64)}
      rows, cols = super
      @zero_rows.each { |r| rows[r] = 0.0 if r < rows.size }
      if ls = @line_sizes
        ls[0].each { |r, v| rows[r] = v if r < rows.size }
        ls[1].each { |c, v| cols[c] = v if c < cols.size }
      end
      {rows, cols}
    end

    def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
      tl = cell_get_bounding_box(row, col)[0]
      if (c = @cell) && (w = c.call(tl[0], tl[1]))
        return w
      end
      SolidColorCell.new(@writes[tl]? || source_color(tl[0], tl[1]))
    end

    private def source_color(row : Int32, col : Int32) : CrymbleUI::Color
      src = row
      @row_edits.reverse_each do |(at, delta)|
        if delta > 0
          return Vmd.color(at + 500, col, 7) if src == at
          src -= 1 if src > at
        else
          src += 1 if src >= at
        end
      end
      Vmd.color(src, col, @seed)
    end

    def cell_get_bounding_box(row : Int32, col : Int32) : Merge
      @merges.each { |tl, br| return {tl, br} if row >= tl[0] && row <= br[0] && col >= tl[1] && col <= br[1] }
      { {row, col}, {row, col} }
    end

    def start_frame : Nil
      @start_frames += 1
      @on_start_frame.try(&.call)
    end

    # A write the model announces, as an adapter does: the cell repaints in its new colour
    def write(row : Int32, col : Int32, color : CrymbleUI::Color) : Nil
      @writes[{row, col}] = color
      invalidate_cell!(row, col)
    end

    def insert_row(at : Int32) : Int32
      @rows += 1
      @row_edits << {at, 1}
      invalidate_all!
      at
    end

    def delete_row(at : Int32)
      @rows -= 1
      @row_edits << {at, -1}
      invalidate_all!
    end
  end

  # A matrix that notes, at each of its flushes that ran work, whether its content layer had already had its pass this
  # frame (LayerRenderer.rendered_layer_ids holds a layer from the moment its pass starts). The flush-before-the-gate
  # rule (arc 2b CODE 2) is "the flush runs before its first layer's gate", so before that layer's pass.
  class Matrix < CrymbleUI::VirtualMatrix
    getter flushes = [] of Bool # per flush since the last take: true = it ran BEFORE the content layer's pass

    def pre_render_flush : Bool
      id = content_layer.try(&.id)
      before_pass = !(id && CrymbleUI::LayerRenderer.rendered_layer_ids.includes?(id))
      ran = super
      @flushes << before_pass if ran
      ran
    end

    def take_flushes : Array(Bool)
      out = @flushes.dup
      @flushes.clear
      out
    end
  end

  record Spec, rows : Int32 = 200, cols : Int32 = 40, merges : Array(Merge) = [] of Merge, sticky : Int32 = 0,
    zero_rows : Array(Int32) = [] of Int32, w : Int32 = W, h : Int32 = H

  def self.plain(rows = 200, cols = 40, w = W, h = H) : Spec
    Spec.new(rows, cols, w: w, h: h)
  end

  def self.compound : Spec
    Spec.new(202, 40, compound_merges, 2)
  end

  def self.sticky(rows = 400, cols = 40) : Spec
    Spec.new(rows, cols, sticky: 2)
  end

  # DSL-style: a new matrix each build; the adapter a new instance only when `new_adapter` is set (the reconcile's
  # adapter-swap rule), else the app's one instance, as an app keeps its model
  class App < CrymbleUI::App
    property new_adapter : Bool = false
    getter adapter : Adapter
    property cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil

    def initialize(@spec : Spec)
      super()
      @adapter = make_adapter
    end

    def make_adapter : Adapter
      Adapter.new(@spec.rows, @spec.cols, @spec.merges, @spec.sticky, @spec.zero_rows).tap { |a| a.cell = @cell }
    end

    def build : CrymbleUI::Widget
      if @new_adapter
        @adapter = make_adapter.tap { |a| a.seed = @adapter.seed; a.rows = @adapter.rows; a.cols = @adapter.cols }
      end
      Matrix.new(@adapter, id: "m")
    end

    def matrix : Matrix
      find("m").not_nil!.as(Matrix)
    end
  end

  record Fixture, app : App, renderer : CrymbleUI::Testing::TestRenderer, spec : Spec do
    def matrix : Matrix
      app.matrix
    end

    def adapter : Adapter
      app.adapter
    end

    def layer : CrymbleUI::Layer
      matrix.content_layer || raise "the matrix has no content layer"
    end

    def backend : CrymbleUI::Testing::TestRenderBackend
      layer.backend.as?(CrymbleUI::Testing::TestRenderBackend) || raise "content layer #{layer.id} has no buffer"
    end

    # The matrix's chrome ScrollView's own internal layer (it holds no widget; its passes only recenter)
    def chrome_layer : CrymbleUI::Layer
      matrix.content_scroll_view.not_nil!.content_layer || raise "the chrome ScrollView has no internal layer"
    end

    # A point over the content cells (window space)
    def inside : CrymbleUI::Vec2
      b = layer.bounds
      CrymbleUI::Vec2.new(b.x + 50.0, b.y + 50.0)
    end

    def wheel(dx : Float64, dy : Float64) : Nil
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(dx, dy), inside)
    end

    def frame : Nil
      renderer.render_frame(app)
    end
  end

  def self.build(spec : Spec = Spec.new, offset : CrymbleUI::Vec2? = nil, new_adapter : Bool = false,
                 cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil, seed : Int32 = 0,
                 cursor : {Int32, Int32}? = nil,
                 line_sizes : {Hash(Int32, Float64), Hash(Int32, Float64)}? = nil) : Fixture
    app = App.new(spec)
    app.cell = cell
    app.adapter.cell = cell
    app.adapter.seed = seed
    app.adapter.line_sizes = line_sizes
    app.new_adapter = new_adapter
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(spec.w, spec.h)
    renderer.settle_rendering(app)
    fx = Fixture.new(app, renderer, spec)
    cursor.try { |(r, c)| fx.matrix.set_cursor(r, c) }
    if o = offset # scrolled after the first frame, then every layer cleared: a whole render at that scroll
      fx.matrix.scroll_offset = o
      renderer.settle_rendering(app)
      clear_all(fx)
      renderer.settle_rendering(app)
    end
    renderer.settle_rendering(app)
    fx.matrix.take_flushes
    fx
  end

  # Every layer the frame composites, marked for a clear and a whole render
  def self.clear_all(fx : Fixture) : Nil
    each_matrix_layer(fx.matrix) { |l| l.mark_needs_clear_and_render }
  end

  def self.each_matrix_layer(m : CrymbleUI::VirtualMatrix, &block : CrymbleUI::Layer ->) : Nil
    seen = Set(CrymbleUI::Layer).new
    {m.content_layer, m.cursor_overlay_layer, m.drag_overlay_layer}.each { |l| l.try { |x| block.call(x) if seen.add?(x) } }
    if sv = m.content_scroll_view
      {sv.content_layer, sv.scrollbar_layer, sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer}.each do |l|
        l.try { |x| block.call(x) if seen.add?(x) }
      end
    end
  end

  # A fresh fixture of the same shape, model and cursor, rendered whole at `fx`'s scroll
  def self.fresh(fx : Fixture) : Fixture
    o = fx.matrix.scroll_offset
    fresh = build(fx.spec, cell: fx.app.cell, seed: fx.adapter.seed, cursor: fx.matrix.cursor_rc,
      offset: o == CrymbleUI::Vec2.zero ? nil : o)
    fresh.adapter.writes = fx.adapter.writes.dup
    unless fx.adapter.writes.empty? && fx.adapter.row_edits.empty? && fx.adapter.rows == fresh.adapter.rows &&
           fx.adapter.cols == fresh.adapter.cols
      fresh.adapter.rows = fx.adapter.rows
      fresh.adapter.cols = fx.adapter.cols
      fresh.adapter.row_edits = fx.adapter.row_edits.dup
      fresh.adapter.invalidate_all!
      fresh.renderer.settle_rendering(fresh.app)
      fresh.matrix.scroll_offset = o
      fresh.renderer.settle_rendering(fresh.app)
      clear_all(fresh)
      fresh.renderer.settle_rendering(fresh.app)
    end
    fresh.matrix.scroll_offset.should eq o # instrument: the fresh render shows the same scroll
    fresh
  end

  # How many pixels of the two windows differ, and where (the composited frame: what the user sees)
  def self.window_diff(a : CrymbleUI::Testing::TestRenderer, b : CrymbleUI::Testing::TestRenderer,
                       exclude : CrymbleUI::Rect? = nil) : {Int32, String}
    w, h = a.backend.width, a.backend.height
    return {-1, "window sizes differ"} unless {w, h} == {b.backend.width, b.backend.height}
    pa = a.backend.capture_region_pixels(0, 0, w, h)
    pb = b.backend.capture_region_pixels(0, 0, w, h)
    n = 0
    minx, miny, maxx, maxy = Int32::MAX, Int32::MAX, -1, -1
    pa.each_with_index do |v, i|
      next if v == pb[i]
      x, y = i % w, i // w
      next if exclude && exclude.contains_point(CrymbleUI::Vec2.new(x + 0.5, y + 0.5))
      n += 1
      minx, maxx, miny, maxy = Math.min(minx, x), Math.max(maxx, x), Math.min(miny, y), Math.max(maxy, y)
    end
    {n, n > 0 ? "#{n} px at x=#{minx}..#{maxx} y=#{miny}..#{maxy}" : ""}
  end

  # The window against a fresh render of the same scroll and model
  def self.fresh_diff(fx : Fixture) : {Int32, String}
    window_diff(fx.renderer, fresh(fx).renderer)
  end

  # The window against the same tree with every layer the matrix shows cleared and rendered whole (the oracle where a
  # fresh build cannot hold the state: a drag in progress, a hidden frame). Leaves the fixture re-rendered.
  def self.rerender_diff(fx : Fixture) : {Int32, String}
    renderer = fx.renderer
    w, h = renderer.backend.width, renderer.backend.height
    before = renderer.backend.capture_region_pixels(0, 0, w, h)
    clear_all(fx)
    renderer.render_frame(fx.app)
    after = renderer.backend.capture_region_pixels(0, 0, w, h)
    n = before.zip(after).count { |(x, y)| x != y }
    {n, n > 0 ? "#{n} px differ from a clear-and-rerender" : ""}
  end

  # Content-space rects of the content cells, by {row, col} key
  def self.cells(fx : Fixture) : Hash({Int32, Int32}, CrymbleUI::Rect)
    m = fx.matrix
    l = fx.layer
    cr = l.content_rect
    mabs = m.absolute_bounds
    out = {} of {Int32, Int32} => CrymbleUI::Rect
    m.active_cells.each do |k, w|
      next unless w.render_layer.same?(l)
      b = w.bounds
      out[k] = CrymbleUI::Rect.new(mabs.x + b.x - cr.x, mabs.y + b.y - cr.y, b.width, b.height)
    end
    out
  end

  # The pairing bound's denominator (arc 2b Step 0): the area of the cells whose {row, col} entered or left
  # active_cells this step, plus the recenter strips (the buffer less what the move kept), clipped to the content
  # buffer at the frame's buffer_origin - rasterised, so an overlap counts once; the whole buffer when `whole`
  def self.denominator(bw : Int32, bh : Int32, before : Hash({Int32, Int32}, CrymbleUI::Rect),
                       after : Hash({Int32, Int32}, CrymbleUI::Rect), o0 : CrymbleUI::Vec2, o1 : CrymbleUI::Vec2,
                       whole : Bool) : {Int64, Int32, Int32}
    entered = after.keys - before.keys
    left = before.keys - after.keys
    return {bw.to_i64 * bh, entered.size, left.size} if whole
    grid = Bytes.new(bw * bh)
    paint = ->(r : CrymbleUI::Rect) do
      x0 = (r.x - o1.x).floor.to_i.clamp(0, bw)
      x1 = (r.right - o1.x).ceil.to_i.clamp(0, bw)
      y0 = (r.y - o1.y).floor.to_i.clamp(0, bh)
      y1 = (r.bottom - o1.y).ceil.to_i.clamp(0, bh)
      (y0...y1).each { |y| (x0...x1).each { |x| grid[y * bw + x] = 1_u8 } }
      nil
    end
    entered.each { |k| paint.call(after[k]) }
    left.each { |k| paint.call(before[k]) }
    if o0 != o1
      dx = (o0.x - o1.x).to_i
      dy = (o0.y - o1.y).to_i
      kx0, kx1 = Math.max(0, dx), Math.min(bw, bw + dx)
      ky0, ky1 = Math.max(0, dy), Math.min(bh, bh + dy)
      (0...bh).each do |y|
        (0...bw).each { |x| grid[y * bw + x] = 1_u8 unless x >= kx0 && x < kx1 && y >= ky0 && y < ky1 }
      end
    end
    {grid.count(1_u8).to_i64, entered.size, left.size}
  end

  # One frame after `input`, and what it cost: the GPU ledger by name, plus the content layer's pass (1 if it ran),
  # its backend's clear_region pixels, moves and whole clears, whole-layer clears of any layer, the chrome internal layer's texture passes, the
  # cells that entered / left, the bound's denominator, ink moves, the matrix's flushes, swallowed frame exceptions
  def self.frame(fx : Fixture, &input) : Hash(String, Int64)
    m = fx.matrix
    m.take_flushes
    before_cells = cells(fx)
    o0 = fx.layer.buffer_origin
    b0 = fx.layer.backend.as?(CrymbleUI::Testing::TestRenderBackend)
    cpx0 = b0.try(&.clear_region_pixels) || 0_i64
    mv0 = b0.try(&.move_count) || 0
    cl0 = b0.try(&.clear_count) || 0
    yield
    CrymbleUI::GpuWork.reset
    CrymbleUI::LayerRenderer.reset_frame_counters
    clears = fx.renderer.layer_backend_clear_count
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    ink0 = CrymbleUI::VirtualMatrix.ink_changes
    fx.renderer.render_frame(fx.app)
    ledger = CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
    b1 = fx.layer.backend.as?(CrymbleUI::Testing::TestRenderBackend)
    same = !b0.nil? && b1.same?(b0)
    ledger["content_clear_px"] = (b1.try(&.clear_region_pixels) || 0_i64) - (same ? cpx0 : 0_i64)
    ledger["content_moves"] = ((b1.try(&.move_count) || 0) - (same ? mv0 : 0)).to_i64
    ledger["new_buffer"] = same ? 0_i64 : 1_i64
    ledger["content_clears"] = ((b1.try(&.clear_count) || 0) - (same ? cl0 : 0)).to_i64 # whole clears of its buffer
    ids = CrymbleUI::LayerRenderer.rendered_layer_ids
    ledger["content_pass"] = ids.count(fx.layer.id).to_i64
    chrome = fx.chrome_layer
    ledger["chrome_pass"] = ids.count(chrome.id).to_i64
    ledger["layer_clears"] = (fx.renderer.layer_backend_clear_count - clears).to_i64
    ledger["full_recenters"] = CrymbleUI::LayerRenderer::FrameCounters.frame_full_recenter_count.to_i64
    ledger["swallowed"] = (CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed - swallowed).to_i64
    ledger["ink_changes"] = CrymbleUI::VirtualMatrix.ink_changes - ink0
    o1 = fx.layer.buffer_origin
    ledger["recentered"] = o0 == o1 ? 0_i64 : 1_i64
    after_cells = cells(fx)
    ledger["entered"] = (after_cells.keys - before_cells.keys).size.to_i64
    ledger["left"] = (before_cells.keys - after_cells.keys).size.to_i64
    if b1
      whole = ledger["full_recenters"] > 0 || !same
      denom, _, _ = denominator(b1.width, b1.height, before_cells, after_cells, o0, o1, whole)
      ledger["denominator"] = denom
    else
      ledger["denominator"] = 0_i64
    end
    fl = m.take_flushes
    ledger["flushes"] = fl.size.to_i64
    ledger["flushes_after_pass"] = fl.count(false).to_i64
    ledger
  end

  # The flush-before-the-gate rule on a frame's ledger: the matrix flushed, and no flush of it ran after its content
  # layer's pass had started
  def self.flushed_before_gate!(ledger : Hash(String, Int64)) : Nil
    ledger["flushes"].should be > 0
    ledger["flushes_after_pass"].should eq(0), "#{ledger["flushes_after_pass"]} of #{ledger["flushes"]} matrix flushes ran inside the content layer's pass (after its gate)"
  end

  # The window point at the right border of column `col` in the column ruler (a resize handle), or of row `row` in
  # the row ruler
  def self.col_border(m : CrymbleUI::VirtualMatrix, col : Int32) : CrymbleUI::Vec2
    x = m.ruler_col_width_pixels + m.placed_col_cum[col + 1] - painted_x_scroll(m, col)
    CrymbleUI::Vec2.new(m.absolute_bounds.x + x, m.absolute_bounds.y + m.ruler_row_height_pixels / 2.0)
  end

  def self.row_border(m : CrymbleUI::VirtualMatrix, row : Int32) : CrymbleUI::Vec2
    y = m.ruler_row_height_pixels + m.placed_row_cum[row + 1] - painted_y_scroll(m, row)
    CrymbleUI::Vec2.new(m.absolute_bounds.x + m.ruler_col_width_pixels / 2.0, m.absolute_bounds.y + y)
  end

  private def self.painted_x_scroll(m : CrymbleUI::VirtualMatrix, col : Int32) : Float64
    col < m.sticky_col_count ? 0.0 : m.scroll_offset.x
  end

  private def self.painted_y_scroll(m : CrymbleUI::VirtualMatrix, row : Int32) : Float64
    row < m.sticky_row_count ? 0.0 : m.scroll_offset.y
  end
end
