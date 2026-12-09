require "../../spec_helper"
require "../../support/band_damage_support"
require "../../../src/widgets/text_input"

# THE STICKY BANDS ON DAMAGE, SCENARIO BY SCENARIO (arc 2c): what the bands show in each scenario a user meets - the
# wheel and the thumb on each axis, small steps, a covered matrix scrolled then shown, merged cells in the sticky
# column band (the record-label spans), a row resize inside the sticky row band, hover over a header and a ruler, an
# editor caret in a sticky cell while scrolling, a DSL rebuild, a theme switch, zoom, a 0-column matrix, compound
# headers crossing the band edge, a fractional band size at zoom 1.5. Every frame: the WHOLE composited window against
# a fresh render (a new fixture, cleared and rendered whole), or - where a fresh build cannot hold the state (a drag, a
# hover, an open editor, a theme) - against a clear-and-rerender of every matrix layer.
#
# The pixels are the claim; under -Dcache_validation the validator also sees every band (Vbd.validated_since!:
# CacheValidation.validated of each band grows, with no band special case, zoom included).

# `steps` inputs, a frame each; the window against the oracle after every frame - {wrong frames, the worst}
private def bs_run(fx : Vmd::Fixture, steps : Int32, oracle : Symbol = :fresh, &input : Int32 -> Nil) : Nil
  cv0 = Vbd.validated(fx)
  bad = [] of String
  steps.times do |i|
    input.call(i)
    fx.frame
    d, where = oracle == :fresh ? Vmd.fresh_diff(fx) : Vmd.rerender_diff(fx)
    bad << "frame #{i + 1}: #{where}" if d > 0
  end
  bad.should eq([] of String), "#{bad.size} of #{steps} frames differ from the #{oracle == :fresh ? "fresh render" : "clear-and-rerender"}: #{bad.first(3).join("; ")}"
  Vbd.validated_since!(fx, cv0)
end

private def bs_thumb(fx : Vmd::Fixture, vertical : Bool, steps : Int32, deltas : Array(Float64)) : Nil
  sv = Vbd.sv(fx)
  abs = sv.absolute_bounds
  press = vertical ? CrymbleUI::Vec2.new(abs.x + abs.width - 8.0, abs.y + sv.vbd_vertical_thumb_center_y) : CrymbleUI::Vec2.new(abs.x + sv.vbd_horizontal_thumb_center_x, abs.y + abs.height - 8.0)
  sv.on_mouse_down(press)
  at = press
  s0 = fx.matrix.scroll_offset
  bs_run(fx, steps) do |i|
    d = deltas[i % deltas.size]
    at = vertical ? CrymbleUI::Vec2.new(at.x, at.y + d) : CrymbleUI::Vec2.new(at.x + d, at.y)
    sv.on_mouse_move(at)
  end
  sv.on_mouse_up(at)
  (vertical ? fx.matrix.scroll_offset.y != s0.y : fx.matrix.scroll_offset.x != s0.x).should be_true # instrument: it scrolled
end

# A matrix in a WindowPanel, and a second panel over it (covering it) or beside it
private class BsCoverApp < CrymbleUI::App
  getter adapter = Vmd::Adapter.new(400, 40, [] of Vmd::Merge, 2)

  def initialize(@covered : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    panel = CrymbleUI::WindowPanel.new("M", 10.0, 10.0, 420.0, 360.0, z_index: 1, id: "mp")
    panel.add_child(Vmd::Matrix.new(@adapter, id: "m"))
    window.add_child(panel)
    cover = CrymbleUI::WindowPanel.new("C", @covered ? 0.0 : 450.0, 0.0, @covered ? 460.0 : 200.0, @covered ? 400.0 : 120.0, z_index: 2, id: "cp")
    window.add_child(cover)
    window
  end
end

private def bs_cover(covered : Bool) : {BsCoverApp, CrymbleUI::Testing::TestRenderer}
  app = BsCoverApp.new(covered)
  app.build_tree
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.settle_rendering(app)
  {app, r}
end

private def bs_bands_of(m : CrymbleUI::VirtualMatrix) : Hash(String, CrymbleUI::Layer)
  sv = m.content_scroll_view.not_nil!
  {"row" => sv.sticky_row_layer, "col" => sv.sticky_col_layer, "corner" => sv.sticky_corner_layer}.compact_map { |n, l| l ? {n, l} : nil }.to_h
end

# The compound shape in a panel of a fractional size
private class BsFracApp < CrymbleUI::App
  getter adapter = Vmd::Adapter.new(202, 40, Vmd.compound_merges, 2)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    panel = CrymbleUI::WindowPanel.new("F", 10.0, 10.0, 517.4, 371.7, id: "fp")
    # no cursor wash: the cursor cell's highlight is the overlay's (its focus flash differs between a scrolled and a
    # fresh matrix), not the bands'
    panel.add_child(Vmd::Matrix.new(@adapter, id: "m", cursor_highlight_delta: 0))
    window.add_child(panel)
    window
  end
end

private def bs_frac : {BsFracApp, CrymbleUI::Testing::TestRenderer}
  app = BsFracApp.new
  app.build_tree
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.settle_rendering(app)
  {app, r}
end

# A TextInput in pinned-column cells (the rest solid): an editor in a sticky cell
private def bs_editor_cell : Proc(Int32, Int32, CrymbleUI::Widget?)
  ->(r : Int32, c : Int32) { c == 1 && r >= 2 ? CrymbleUI::TextInput.new("cell #{r} text").as(CrymbleUI::Widget?) : nil }
end

describe "the sticky bands on damage, by scenario (arc 2c)" do
  after_each do
    CrymbleUI::FontSizing.reset_zoom
    CrymbleUI::Theme.set(:light)
  end

  it "wheel, vertical" do
    fx = Vmd.build(Vmd.sticky)
    bs_run(fx, 10) { fx.wheel(0.0, -1.0) }
  end

  it "wheel, horizontal" do
    fx = Vmd.build(Vmd.sticky)
    bs_run(fx, 10) { fx.wheel(-1.0, 0.0) }
  end

  it "wheel, 3-px steps" do
    fx = Vmd.build(Vmd.sticky)
    bs_run(fx, 10) { fx.wheel(0.0, -0.1) }
  end

  it "thumb, vertical" do
    fx = Vmd.build(Vmd.sticky)
    bs_thumb(fx, true, 8, [1.0, 2.0, 3.0, -2.0])
  end

  it "thumb, horizontal" do
    fx = Vmd.build(Vmd.sticky)
    bs_thumb(fx, false, 8, [2.0, 4.0, 6.0, -3.0])
  end

  it "a covered matrix, scrolled, then shown" do
    app, r = bs_cover(true)
    m = app.find("m").not_nil!.as(Vmd::Matrix)
    cover = app.find("cp").not_nil!.as(CrymbleUI::WindowPanel)
    cv0 = {% if flag?(:cache_validation) %} bs_bands_of(m).to_h { |n, l| {n, CrymbleUI::CacheValidation.validated[l.id]} } {% else %} {} of String => Int32 {% end %}
    4.times { |i| m.scroll_offset = CrymbleUI::Vec2.new(13.0 * (i + 1), 21.0 * (i + 1)); r.render_frame(app) }
    cover.x = 450.0 # the cover moves away: the matrix shows
    cover.width = 200.0
    cover.height = 120.0
    r.settle_rendering(app)
    fresh_app, fresh = bs_cover(false)
    fm = fresh_app.find("m").not_nil!.as(Vmd::Matrix)
    fm.scroll_offset = m.scroll_offset
    fresh.settle_rendering(fresh_app)
    Vmd.each_matrix_layer(fm) { |l| l.mark_needs_clear_and_render }
    fresh.settle_rendering(fresh_app)
    fm.scroll_offset.should eq m.scroll_offset
    d, where = Vmd.window_diff(r, fresh)
    d.should eq(0), "the matrix shown after a covered scroll differs from a fresh render: #{where}"
    {% if flag?(:cache_validation) %}
      bs_bands_of(m).each { |n, l| CrymbleUI::CacheValidation.validated[l.id].should(be > (cv0[n]? || 0), "the validator did not validate the #{n} band (#{CrymbleUI::CacheValidation.validated[l.id]} frames)") }
    {% end %}
  end

  it "merged cells in the sticky column band (the record-label spans), wheel vertical" do
    fx = Vmd.build(Vmd.compound)
    Vbd.cells(fx).count { |k, _| k[1] < 2 && (bb = fx.matrix.get_bounding_box(k)) && bb[0] != bb[1] }.should be > 0 # instrument
    bs_run(fx, 12) { fx.wheel(0.0, -1.0) }
  end

  it "a row resize inside the sticky row band" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(-1.0, -1.0)
    fx.frame
    p = Vmd.row_border(fx.matrix, 1)
    h0 = fx.matrix.get_row_height(1)
    fx.app.handle_mouse_down(p)
    y = p.y
    bs_run(fx, 6, :rerender) { |i| y += i.even? ? 5.0 : -2.0; fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x, y)) }
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(p.x, y))
    fx.matrix.get_row_height(1).should_not eq h0 # instrument: the sticky row resized
  end

  it "hover on a header cell and on the rulers" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(-1.0, -1.0)
    fx.frame
    rb = Vbd.band(fx, "row").bounds
    cb = Vbd.band(fx, "col").bounds
    m = fx.matrix
    mabs = m.absolute_bounds
    points = [CrymbleUI::Vec2.new(rb.x + rb.width * 0.4, rb.y + rb.height * 0.75),           # a header cell
              CrymbleUI::Vec2.new(rb.x + rb.width * 0.6, mabs.y + m.ruler_row_height_pixels / 2.0), # the column ruler
              CrymbleUI::Vec2.new(mabs.x + m.ruler_col_width_pixels / 2.0, cb.y + cb.height * 0.5),  # the row ruler
              CrymbleUI::Vec2.new(rb.x + rb.width * 0.7, rb.y + rb.height * 0.75)]
    bs_run(fx, points.size, :rerender) { |i| fx.app.handle_mouse_move(points[i]) }
  end

  it "an editor caret in a sticky cell while scrolling" do
    fx = Vmd.build(Vmd.sticky, cell: bs_editor_cell)
    m = fx.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({4, 1})
    fx.renderer.settle_rendering(fx.app)
    m.on_key_down(SF::Keyboard::Key::Enter, false, false) # open the editor
    fx.renderer.settle_rendering(fx.app)
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: a caret is drawn in the sticky cell
    Vbd.band_of(fx, m.active_cells[{4, 1}]).should eq "col" # instrument: the edited cell is on the column band
    bs_run(fx, 6, :rerender) { |i| fx.wheel(0.0, -0.1 * (i + 1)) }
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: still editing
  end

  it "a DSL rebuild at a scroll on both axes" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(-1.0, -2.0)
    fx.frame
    bs_run(fx, 3) { fx.app.rebuild }
  end

  it "a theme switch" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(-1.0, -2.0)
    fx.frame
    bs_run(fx, 2, :rerender) { |i| CrymbleUI::Theme.set(i.even? ? :dark : :light) }
  end

  it "zoom in and out" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(-1.0, -2.0)
    fx.frame
    bs_run(fx, 3) { |i| i == 1 ? CrymbleUI::FontSizing.zoom_out : CrymbleUI::FontSizing.zoom_in }
  end

  it "a 0-column matrix, wheel" do
    fx = Vmd.build(Vmd::Spec.new(40, 0))
    bs_run(fx, 4, :rerender) { fx.wheel(0.0, -1.0) }
  end

  it "compound headers crossing the band edge, wheel horizontal" do
    fx = Vmd.build(Vmd.compound)
    bs_run(fx, 12) { fx.wheel(-1.0, 0.0) }
  end

  it "compound header bands, wheel on both axes" do
    fx = Vmd.build(Vmd.compound)
    bs_run(fx, 12) { |i| fx.wheel(i % 3 == 0 ? -0.5 : 0.0, -1.0) }
  end

  # The copy_within whole-pixel guard (CODE 3 covers the band rect to whole pixels): at zoom 1.5, in a panel of a
  # fractional size, the bands' sizes are fractional; slid by the wheel, each band's far-edge pixel column and row (the
  # partial ones) and the whole window against a fresh render. GREEN on main but for the switch (main never slides).
  it "a fractional band size at zoom 1.5, slid by the wheel: the far-edge pixel column" do
    CrymbleUI::FontSizing.zoom_in
    app, r = bs_frac
    m = app.find("m").not_nil!.as(Vmd::Matrix)
    bands = bs_bands_of(m)
    sizes = bands.values.map(&.size)
    sizes.any? { |z| z.width != z.width.floor || z.height != z.height.floor }.should be_true, "no band size is fractional: #{sizes}" # instrument
    cv0 = {% if flag?(:cache_validation) %} bands.to_h { |n, l| {n, CrymbleUI::CacheValidation.validated[l.id]} } {% else %} {} of String => Int32 {% end %}
    bad = [] of String
    8.times do |i|
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(i.even? ? -0.3 : 0.0, -0.4), m.absolute_bounds.center)
      r.render_frame(app)
      fresh_app, fresh = bs_frac
      fm = fresh_app.find("m").not_nil!.as(Vmd::Matrix)
      fm.scroll_offset = m.scroll_offset
      fresh.settle_rendering(fresh_app)
      Vmd.each_matrix_layer(fm) { |l| l.mark_needs_clear_and_render }
      fresh.settle_rendering(fresh_app)
      fm.scroll_offset.should eq m.scroll_offset
      d, where = Vmd.window_diff(r, fresh)
      bad << "frame #{i + 1}: #{where}" if d > 0
      bands.each do |n, l|
        b = l.bounds
        e = Vbd.region_diff(r, fresh, CrymbleUI::Rect.new(b.right.ceil - 1.0, b.y, 1.0, b.height)) +
            Vbd.region_diff(r, fresh, CrymbleUI::Rect.new(b.x, b.bottom.ceil - 1.0, b.width, 1.0))
        bad << "frame #{i + 1}: the #{n} band's far edge #{e} px" if e > 0
      end
    end
    m.scroll_offset.should_not eq CrymbleUI::Vec2.zero # instrument: it scrolled
    bad.should eq([] of String), bad.first(4).join("; ")
    {% if flag?(:cache_validation) %}
      bands.each { |n, l| CrymbleUI::CacheValidation.validated[l.id].should(be > (cv0[n]? || 0), "the validator did not validate the #{n} band (#{CrymbleUI::CacheValidation.validated[l.id]} frames)") }
    {% end %}
  end
end
