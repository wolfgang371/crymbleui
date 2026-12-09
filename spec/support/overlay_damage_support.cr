require "./band_damage_support"
require "../../src/widgets/text_input"

# Shared by the matrix-overlay specs (overlay_*_spec.cr, arc 2d): a VirtualMatrix's two overlays - the cursor overlay
# (the row / column bands, the cell flash, the change highlights; Additive or Subtractive by the theme) and the drag
# overlay (the source decal - the cut marker - and the target decal; Normal blend at the layer's opacity) - on Vmd's
# fixtures. Two oracles, each named where it is used:
# - a FRESH BUILD (Vod.fresh): a new fixture of the same shape, model and scroll, its transient state (the cursor, the
#   focus and an open editor, the cut decal, an explicit highlight delta) put back through the public API, every
#   layer cleared and rendered whole - for the stale-node class: an overlay whose node did not see a change repaints
#   the same stale primitives on a clear-and-rerender, so only a build that never had the old state tells;
# - a NODE-INVALIDATING clear-and-rerender (Vod.node_rerender_diff): the overlays' primitives nodes dropped first, then
#   every layer cleared and rendered - where the state cannot be put back (a flash phase, a highlight mid-fade, a drag
#   in progress).
module Vod
  # One cursor-flash period (VirtualMatrix::CURSOR_FLASH_MS)
  FLASH_TICK = CrymbleUI::VirtualMatrix::CURSOR_FLASH_MS.milliseconds

  def self.overlays(m : CrymbleUI::VirtualMatrix) : Hash(String, CrymbleUI::Layer)
    out = {} of String => CrymbleUI::Layer
    m.cursor_overlay_layer.try { |l| out["cursor"] = l }
    m.drag_overlay_layer.try { |l| out["drag"] = l }
    out
  end

  def self.overlay(m : CrymbleUI::VirtualMatrix, name : String) : CrymbleUI::Layer
    overlays(m)[name]? || raise "the matrix has no #{name} overlay"
  end

  def self.window(r : CrymbleUI::Testing::TestRenderer) : Array(UInt32)
    r.backend.capture_region_pixels(0, 0, r.backend.width, r.backend.height)
  end

  # How many pixels of two window captures differ, and where
  def self.pixels_diff(a : Array(UInt32), b : Array(UInt32), w : Int32) : {Int32, String}
    return {-1, "window sizes differ"} unless a.size == b.size
    n = 0
    minx, miny, maxx, maxy = Int32::MAX, Int32::MAX, -1, -1
    a.each_with_index do |v, i|
      next if v == b[i]
      n += 1
      x, y = i % w, i // w
      minx, maxx, miny, maxy = Math.min(minx, x), Math.max(maxx, x), Math.min(miny, y), Math.max(maxy, y)
    end
    {n, n > 0 ? "#{n} px at x=#{minx}..#{maxx} y=#{miny}..#{maxy}" : ""}
  end

  # The NODE-INVALIDATING clear-and-rerender: every overlay widget of every matrix in the tree drops its primitives
  # node (a node that missed a change would repaint its stale primitives on a plain clear), every layer is cleared and
  # rendered; the window before against after. Leaves the app re-rendered.
  def self.node_rerender_diff(app : CrymbleUI::App, r : CrymbleUI::Testing::TestRenderer) : {Int32, String}
    before = window(r)
    root = app.root.not_nil!
    each_matrix(root) do |m|
      overlays(m).each_value { |l| l.widgets.each(&.dispose_pull_nodes) }
    end
    CrymbleUI::Layer.active_layers(root).each(&.mark_needs_clear_and_render)
    r.render_frame(app)
    n, where = pixels_diff(before, window(r), r.backend.width)
    {n, n > 0 ? "#{where} differ from a node-invalidating clear-and-rerender" : ""}
  end

  def self.node_rerender_diff(fx : Vmd::Fixture) : {Int32, String}
    node_rerender_diff(fx.app, fx.renderer)
  end

  def self.each_matrix(w : CrymbleUI::Widget, &block : CrymbleUI::VirtualMatrix ->) : Nil
    block.call(w) if w.is_a?(CrymbleUI::VirtualMatrix)
    w.children.each { |c| each_matrix(c, &block) }
  end

  # The transient state a fresh build is given back through the public API
  record State, cursor : {Int32, Int32}, focus : Bool = false, editor : Bool = false,
    cut : {Int32, Int32}? = nil, delta : Int32? = nil

  # The FRESH BUILD: `spec`, `cell`, `seed`, `line_sizes` as given, scrolled to `offset`; its state put back through the
  # public API (the cursor placed as a click places it, the focus, Enter for the editor, the cut with the host's
  # public signal, the delta), then every layer cleared and rendered whole. Builds focus the global focus manager:
  # take the oracle BEFORE the fixture under test is focused, or re-focus it after.
  def self.fresh(spec : Vmd::Spec, state : State, offset : CrymbleUI::Vec2 = CrymbleUI::Vec2.zero,
                 cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil, seed : Int32 = 0,
                 line_sizes : {Hash(Int32, Float64), Hash(Int32, Float64)}? = nil) : Vmd::Fixture
    fx = Vmd.build(spec, cell: cell, seed: seed, line_sizes: line_sizes, offset: offset == CrymbleUI::Vec2.zero ? nil : offset)
    inject(fx, state)
    fx.matrix.scroll_offset.should eq offset # instrument: the fresh build shows the same scroll
    fx
  end

  def self.inject(fx : Vmd::Fixture, state : State) : Nil
    inject(fx.app, fx.renderer, fx.matrix, state)
  end

  # Put `state` back on matrix `m` through the public API, then clear and render every layer of the app whole
  def self.inject(app : CrymbleUI::App, r : CrymbleUI::Testing::TestRenderer, m : CrymbleUI::VirtualMatrix,
                  state : State) : Nil
    state.delta.try { |d| m.cursor_highlight_delta = d }
    CrymbleUI::Widget.focus_manager.focus(m) if state.focus || state.editor
    m.set_cursor_from_cell(state.cursor)
    r.settle_rendering(app)
    if state.editor
      m.on_key_down(SF::Keyboard::Key::Enter, false, false)
      r.settle_rendering(app)
      m.cursor_cell_draws_edit_caret?.should be_true # instrument: the oracle's editor is open
    end
    if c = state.cut
      m.drag_source_cell = c
      m.mark_drag_overlay_dirty # the host's public signal
    end
    r.settle_rendering(app)
    CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
    r.settle_rendering(app)
  end

  # The window of a fresh build (Vod.fresh), as pixels - taken first, so the build's focus does not reach the fixture
  # under test
  def self.fresh_pixels(spec : Vmd::Spec, state : State, offset : CrymbleUI::Vec2 = CrymbleUI::Vec2.zero,
                        cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil,
                        line_sizes : {Hash(Int32, Float64), Hash(Int32, Float64)}? = nil) : Array(UInt32)
    f = fresh(spec, state, offset, cell, line_sizes: line_sizes)
    px = window(f.renderer)
    CrymbleUI::Widget.focus_manager.clear_focus
    px
  end

  # A TextInput cell (QuickEntry, as a spreadsheet cell) for the keys `editable` answers, else the solid cell
  def self.editors(&editable : Int32, Int32 -> Bool) : Proc(Int32, Int32, CrymbleUI::Widget?)
    ->(r : Int32, c : Int32) {
      editable.call(r, c) ? CrymbleUI::TextInput.new(value: "cell #{r},#{c} with a long value", mode: CrymbleUI::TextInputMode::QuickEntry).as(CrymbleUI::Widget?) : nil
    }
  end

  # The cursor overlay's pixels over its shown extent
  def self.overlay_pixels(m : CrymbleUI::VirtualMatrix, name : String) : Array(UInt32)
    Vbd.band_pixels(overlay(m, name))
  end
end

class Vmd::Adapter # spec-side: a merge change the model announces (invalidate_all! after it)
  def merges=(@merges : Array(Vmd::Merge))
  end
end

class CrymbleUI::VirtualMatrix # spec-side: drop the dimension caches the way a structural change leaves them, with no
  # dimension Source moved (the state the overlay's compute meets between a drop and the next placement)
  def vod_drop_dimension_caches_quietly : Nil
    @cached_col_sizes = nil
    @cached_row_sizes = nil
    @cached_col_physical_cum = nil
    @cached_row_physical_cum = nil
  end
end
