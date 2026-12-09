require "../../spec_helper"
require "../../support/band_damage_support"

# THE RULERS ON THE STICKY BANDS (arc 2c): each ruler reads its own axis's scroll (two Sources on the matrix, scroll_x
# and scroll_y - a step on one axis leaves the other axis's ruler alone) and follows its axis's line sizes through a
# dimension Source (row_dims_rev / col_dims_rev - bumped wherever that axis's line sizes or counts change), so a
# structural change repaints the rulers it changes and nothing marks them by hand. Merged cells in pinned lines (the
# record-label spans) take their pinned-axis size from their span, whatever resized the line.
#
# RED on main, each through a seam: the cross-axis ruler re-derives and repaints on a one-axis step (its version, and
# its band buffer's clear log); the rulers after a structural change and the 0-column ruler (the whole window against
# a fresh render - the stale-ruler class); a column drag repaints the column ruler but not the corner ruler; a merged
# pinned cell's size after its line was resized.

# The corner, row and column rulers of a matrix with sticky rows and columns, and their bands
private RULER_BAND = {"col_ruler" => "row", "row_ruler" => "col", "corner_ruler" => "corner", "corner_row_strip" => "corner"}

# Merged cells in pinned lines whose pinned-axis size is not their span's: {checked, stale, examples}
private def rb_stale_spans(fx : Vmd::Fixture) : {Int32, Int32, String}
  m = fx.matrix
  sr, sc = m.sticky_row_count, m.sticky_col_count
  checked = 0
  stale = [] of String
  gap = m.grid_spacing
  m.active_cells.each do |k, w|
    tl, br = m.get_bounding_box(k)
    next if tl == br
    if k[1] < sc # a pinned column: its width is its span's columns
      want = (tl[1]..br[1]).sum { |c| m.placed_col_cum[c + 1] - m.placed_col_cum[c] } - gap
      checked += 1
      stale << "#{k} w=#{w.bounds.width} want=#{want}" if (w.bounds.width - want).abs > 0.5
    end
    if k[0] < sr # a pinned row: its height is its span's rows
      want = (tl[0]..br[0]).sum { |r| m.placed_row_cum[r + 1] - m.placed_row_cum[r] } - gap
      checked += 1
      stale << "#{k} h=#{w.bounds.height} want=#{want}" if (w.bounds.height - want).abs > 0.5
    end
  end
  {checked, stale.size, stale.first(3).join("; ")}
end

# One pinned-line resize on the compound shape (record-label spans in sticky cols 0 / 1, header spans in sticky rows
# 0 / 1), after a scroll on both axes: the window against a fresh build with the same line sizes (a drag's, an API
# setter's or auto-size's alike), then every merged pinned cell's size against its span
private def rb_pinned_case(&act : Vmd::Fixture -> Nil) : Nil
  fx = Vmd.build(Vmd.compound)
  fx.wheel(-0.5, -1.0)
  fx.frame
  checked0, _, _ = rb_stale_spans(fx)
  checked0.should be > 0 # instrument: merged cells in pinned lines are shown
  act.call(fx)
  fx.renderer.settle_rendering(fx.app)
  d, where = Vbd.fresh_sized_diff(fx)
  checked, stale, ex = rb_stale_spans(fx)
  d.should eq(0), "the window differs from a fresh build with the same line sizes: #{where} (merged pinned cells stale: #{stale}/#{checked} #{ex})"
  stale.should eq(0), "#{stale} of #{checked} merged pinned cells are not their span's size: #{ex}"
end

# The rulers' versions (each read only where its node is valid) and the px of their rects their band buffers cleared,
# over one frame after `input`
private def rb_ruler_work(fx : Vmd::Fixture, &input) : Hash(String, {Bool?, Int32})
  rulers = Vbd.rulers(fx.matrix)
  v0 = rulers.transform_values { |w| Vbd.valid_version(w) }
  Vbd.arm_clear_logs(fx)
  yield
  fx.frame
  out = {} of String => {Bool?, Int32}
  rulers.each do |role, w|
    moved = v0[role].try { |v| w.primitives_version != v }
    out[role] = {moved, Vbd.repainted(fx, RULER_BAND[role], Vbd.local_rect(fx, w))}
  end
  out
end

# A matrix in a WindowPanel of the window, `w` x `h`
private class RbPanelApp < CrymbleUI::App
  getter adapter : Vmd::Adapter

  def initialize(@w : Float64, @h : Float64)
    super()
    @adapter = Vmd::Adapter.new(400, 40, [] of Vmd::Merge, 2)
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, @w, @h, id: "p")
    panel.add_child(Vmd::Matrix.new(@adapter, id: "m"))
    window.add_child(panel)
    window
  end
end

private def rb_panel(w : Float64, h : Float64) : {RbPanelApp, CrymbleUI::Testing::TestRenderer}
  app = RbPanelApp.new(w, h)
  app.build_tree
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.settle_rendering(app)
  {app, r}
end

describe "the rulers on the sticky bands (arc 2c)" do
  after_each { CrymbleUI::FontSizing.reset_zoom }

  # RED on main: each ruler captures the matrix's whole scroll_offset, so a step on EITHER axis re-derives both rulers
  # and their bands repaint them. The cross-axis ruler: version unmoved and 0 px repainted; the ruler of the step's
  # axis does repaint (positive control); the pixels are a fresh render's.
  {% for axis in [{"vertical", 0.0, -1.0, "col_ruler", "row_ruler"}, {"horizontal", -1.0, 0.0, "row_ruler", "col_ruler"}] %}
    it "repaints 0 px of the cross-axis ruler on a {{ axis[0].id }} step" do
      fx = Vmd.build(Vmd.sticky)
      fx.wheel(-0.5, -0.5)
      fx.renderer.settle_rendering(fx.app)
      work = rb_ruler_work(fx) { fx.wheel({{ axis[1] }}, {{ axis[2] }}) }
      Vmd.fresh_diff(fx)[0].should eq 0
      work[{{ axis[4] }}][1].should be > 0 # positive control: the ruler of the step's axis repainted
      moved, px = work[{{ axis[3] }}]
      moved.should_not be_nil # instrument: its node was valid before the step
      {moved, px}.should eq({false, 0}), "the {{ axis[3].id }} (the other axis) re-derived=#{moved} and repainted #{px} px on a {{ axis[0].id }} step"
    end
  {% end %}

  # RED on main (the stale-ruler class): a line resized through the API leaves its ruler's cached primitives stale
  # (mark_ruler_widgets_dirty runs on the drag path only) - the ruler shows the old lines. The window against a fresh
  # build whose model has that line size (the live content cells follow the setter too), and no ruler's cache stale.
  it "shows the new row lines in the row ruler after row_height through the API" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, m.placed_row_cum[5] - m.placed_row_cum[1] + 12.0)
    fx.renderer.settle_rendering(fx.app)
    m.row_height(5, m.get_row_height(5) + 0.5)
    fx.renderer.settle_rendering(fx.app)
    d, where = Vbd.fresh_sized_diff(fx)
    d.should eq(0), "after row_height(5) the window differs from a fresh build with that row height: #{where}"
    Vbd.stale_rulers(fx).should eq([] of String)
  end

  it "shows the new column lines in the column ruler after col_width through the API" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.scroll_offset = CrymbleUI::Vec2.new(m.placed_col_cum[4] - m.placed_col_cum[2] + 9.0, 0.0)
    fx.renderer.settle_rendering(fx.app)
    m.col_width(4, m.get_col_width(4) + 0.7)
    fx.renderer.settle_rendering(fx.app)
    d, where = Vbd.fresh_sized_diff(fx)
    d.should eq(0), "after col_width(4) the window differs from a fresh build with that column width: #{where}"
    Vbd.stale_rulers(fx).should eq([] of String)
  end

  # Structural changes the API setters are not: each must reach its axis's dimension Source, so the rulers follow once
  # nothing marks them by hand (CODE 5 drops the explicit mark_ruler_widgets_dirty calls) and a scroll no longer
  # re-derives them (CODE 4). The window against a fresh build, and no ruler's cache stale (the cache a damage pass
  # paints). GUARD (green on main: the explicit marks and the whole-scroll capture still refresh them)
  it "shows the rulers of the new dimensions after invalidate_all! with more rows and columns" do
    fx = Vmd.build(Vmd.sticky(60, 12))
    fx.wheel(-1.0, -1.0)
    fx.renderer.settle_rendering(fx.app)
    fx.adapter.rows = 90
    fx.adapter.cols = 18
    fx.adapter.invalidate_all!
    fx.renderer.settle_rendering(fx.app)
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), "after invalidate_all! with new dimensions the window differs from a fresh build: #{where}"
    Vbd.stale_rulers(fx).should eq([] of String)
  end

  # GUARD (green on main), as above
  it "shows the rulers of the lines auto_size sized" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    fx.wheel(-0.5, -0.5)
    fx.renderer.settle_rendering(fx.app)
    m.auto_size = true
    fx.renderer.settle_rendering(fx.app)
    m.fit_cell_to_content(5, 4, m.get_col_width(4) * 12.0 + 30.0, 40.0, 2)
    fx.renderer.settle_rendering(fx.app)
    d, where = Vbd.fresh_sized_diff(fx)
    d.should eq(0), "after auto_size fitted a cell the window differs from a fresh build with those line sizes: #{where}"
    Vbd.stale_rulers(fx).should eq([] of String)
  end

  # RED on main: a model that adds a row (a commit on the last row, announced as the contract says) leaves the row
  # ruler's cache stale (32 cached vs 34 fresh primitives) until a scroll re-derives it - hidden on main by the texture
  # path; the pixels are green on main
  it "shows the row ruler of a row the model added" do
    fx = Vmd.build(Vmd.sticky(30, 12))
    fx.wheel(0.0, -20.0)
    fx.renderer.settle_rendering(fx.app)
    fx.adapter.insert_row(fx.adapter.rows)
    fx.renderer.settle_rendering(fx.app)
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), "after a row was added the window differs from a fresh build: #{where}"
    Vbd.stale_rulers(fx).should eq([] of String)
    fx.wheel(0.0, -5.0) # and scrolled onto it
    fx.renderer.settle_rendering(fx.app)
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), "after a row was added and scrolled to the window differs from a fresh build: #{where}"
  end

  # RED on main: an announced structural change with the same dimensions (other line sizes from the model) - the row
  # ruler shows the old lines (2028 px, the ruler strip)
  it "shows the rulers of line sizes the model changed and announced" do
    fx = Vmd.build(Vmd::Spec.new(400, 40, sticky: 2, zero_rows: [] of Int32))
    fx.wheel(-0.5, -0.5)
    fx.renderer.settle_rendering(fx.app)
    fx.adapter.@zero_rows.concat([3, 4, 6])
    fx.adapter.invalidate_all!
    fx.renderer.settle_rendering(fx.app)
    fresh = Vmd.build(Vmd::Spec.new(400, 40, sticky: 2, zero_rows: [3, 4, 6]), offset: fx.matrix.scroll_offset)
    d, where = Vmd.window_diff(fx.renderer, fresh.renderer)
    d.should eq(0), "after an announced change of line sizes the window differs from a fresh build: #{where}"
    Vbd.stale_rulers(fx).should eq([] of String)
  end

  # RED on main: a column drag repaints the column ruler (its axis's lines); the row ruler and the corner row strip stay
  # (0 px of their rects repainted), and so does the corner ruler - it labels the sticky columns, which a drag of a data
  # column leaves as they were (it re-derives, and draws the same); the pixels are a clear-and-rerender's
  it "repaints the column ruler on a column drag, the row ruler, the corner ruler and the corner row strip 0 px" do
    fx = Vmd.build(Vmd.sticky)
    p = Vmd.col_border(fx.matrix, 3)
    fx.app.handle_mouse_down(p)
    work = rb_ruler_work(fx) { fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + 9.0, p.y)) }
    Vmd.rerender_diff(fx)[0].should eq 0
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(p.x + 9.0, p.y))
    px = work.transform_values(&.[1])
    {px["row_ruler"], px["corner_row_strip"], px["corner_ruler"]}.should eq({0, 0, 0}), "repainted px of the ruler rects on a column drag: #{px}"
    (px["col_ruler"] > 0).should be_true, "the column ruler not repainted on a column drag: #{px}"
  end

  # Green on main (the viewport-change ruler mark stays): a panel shrink - the corner row strip reads the matrix's
  # bounds - against a fresh render at the shrunk size
  it "shows the corner row strip of a shrunk panel as a fresh render does (guard)" do
    app, r = rb_panel(560.0, 360.0)
    m = app.find("m").not_nil!.as(Vmd::Matrix)
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(-1.0, -1.0), CrymbleUI::Vec2.new(200.0, 200.0))
    r.settle_rendering(app)
    panel = app.find("p").not_nil!.as(CrymbleUI::WindowPanel)
    panel.width = 470.0
    panel.height = 300.0
    r.settle_rendering(app)
    fresh_app, fresh = rb_panel(470.0, 300.0)
    fm = fresh_app.find("m").not_nil!.as(Vmd::Matrix)
    fm.scroll_offset = m.scroll_offset
    fresh.settle_rendering(fresh_app)
    Vmd.each_matrix_layer(fm) { |l| l.mark_needs_clear_and_render }
    fresh.settle_rendering(fresh_app)
    fm.scroll_offset.should eq m.scroll_offset
    strip = m.@corner_row_strip_widget.not_nil!
    strip.bounds.width.should be > 0 # instrument
    d, where = Vmd.window_diff(r, fresh)
    d.should eq(0), "after a panel shrink the window differs from a fresh render: #{where}"
  end

  # RED on main: the 0-column matrix's row ruler is never marked (the rulers joined their bands only once there are
  # cells) - it does not follow the wheel
  it "scrolls the 0-column matrix's row ruler with the wheel" do
    fx = Vmd.build(Vmd::Spec.new(40, 0))
    Vbd.rulers(fx.matrix)["row_ruler"]?.should_not be_nil # instrument
    6.times do |i|
      fx.wheel(0.0, -1.0)
      fx.frame
      d, where = Vmd.rerender_diff(fx)
      d.should eq(0), "wheel step #{i + 1}: the 0-column matrix differs from a clear-and-rerender: #{where}"
    end
    fx.matrix.scroll_offset.y.should be > 0.0
  end

  # RED on main (the cross-axis ruler): a DSL rebuild at a nonzero scroll on both axes re-derives scroll_x / scroll_y
  # from the final scroll (not reconciled); then a one-axis step - both rulers as a fresh render shows them, the
  # other-axis ruler 0 px
  it "keeps both rulers right across a DSL rebuild at a scroll on both axes, then a one-axis step" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(-1.5, -2.0)
    fx.renderer.settle_rendering(fx.app)
    fx.app.rebuild
    fx.renderer.settle_rendering(fx.app)
    Vmd.fresh_diff(fx)[0].should eq 0
    work = rb_ruler_work(fx) { fx.wheel(0.0, -1.0) }
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), "after the rebuild and a vertical step the window differs from a fresh render: #{where}"
    work["row_ruler"][1].should be > 0 # positive control
    work["col_ruler"].should eq({false, 0}), "the column ruler (other axis) re-derived / repainted px after the rebuild's vertical step: #{work["col_ruler"]}"
  end

  # Merged cells in pinned lines (the record-label spans in the sticky columns, header spans in the sticky rows),
  # their line resized by a drag, the API or auto-size: the window against a fresh build whose model has the same line
  # sizes (after an API call, the band layers' buffers against the fresh build's - the setters leave the content cells
  # and the cursor overlay stale, a defect of its own whose window-level claim is its first red, still to be written), and
  # every merged pinned cell its span's size on the pinned axis. RED on main: one merged pinned cell outside the shown
  # band keeps its old width (latent, CODE 2(a)'s both-axes rule: {22, 0} w=100 want=123 after the drag); after the API
  # calls the band buffers differ (the stale-ruler class)
  it "resizes merged cells in a pinned column dragged wider" do
    rb_pinned_case do |fx|
      p = Vmd.col_border(fx.matrix, 0)
      fx.app.handle_mouse_down(p)
      fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + 12.0, p.y)); fx.frame
      fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + 23.0, p.y)); fx.frame
      fx.app.handle_mouse_up(CrymbleUI::Vec2.new(p.x + 23.0, p.y))
    end
  end

  # GUARD (green on main: no merged cell in the pinned rows changes its pinned-axis size here, and the drag path marks
  # the rulers)
  it "resizes merged cells in a pinned row dragged taller" do
    rb_pinned_case do |fx|
      p = Vmd.row_border(fx.matrix, 0)
      fx.app.handle_mouse_down(p)
      fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x, p.y + 11.0)); fx.frame
      fx.app.handle_mouse_up(CrymbleUI::Vec2.new(p.x, p.y + 11.0))
    end
  end

  it "resizes merged cells in a pinned column widened through col_width" do
    rb_pinned_case { |fx| fx.matrix.col_width(0, fx.matrix.get_col_width(0) + 0.7) }
  end

  it "resizes merged cells in a pinned row heightened through row_height" do
    rb_pinned_case { |fx| fx.matrix.row_height(0, fx.matrix.get_row_height(0) + 0.6) }
  end

  it "resizes merged cells in a pinned column auto_size widened" do
    rb_pinned_case do |fx|
      m = fx.matrix
      m.auto_size = true
      fx.renderer.settle_rendering(fx.app)
      m.fit_cell_to_content(7, 0, m.get_col_width(0) * 10.0 + 40.0, 18.0, 1)
    end
  end
end
