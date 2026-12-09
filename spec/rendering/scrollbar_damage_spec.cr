require "../spec_helper"
require "../support/band_damage_support"
require "../support/scroll_damage_support"
require "../../src/widgets/combo_box"
require "../../src/widgets/window_panel"
require "../../src/rendering/cache_validation"

# EVERY SCROLLVIEW'S SCROLLBAR LAYER ON DAMAGE (arc 2d): a ScrollView paints its scrollbars (track, thumb, arrows) on a
# layer of its own, the ScrollView itself that layer's only widget. Once every layer repaints damage, the scrollbar
# layer does too, and no widget paints through a texture of its own. What must not break, scenario by scenario: a
# combo dropdown's scrollbar (the wheel, a thumb drag, the pointer over an arrow); a cell ScrollView's thumb dragged in a
# content cell and in a sticky-band cell of a matrix; a plain ScrollView's thumb hovered and pressed, an arrow pressed;
# a bar appearing and vanishing as the content grows and shrinks; WindowPanel-hosted views raised and resized; a DSL
# app's per-edit rebuild, which makes a NEW ScrollView - a new scrollbar layer - every time, frame by frame.
#
# Pixels are the WHOLE window against a fresh build of the same state (its scroll re-injected through the public API),
# or - where a fresh build cannot hold the state (the pointer over the bar, a thumb held, a drag in progress) - against a
# NODE-INVALIDATING clear-and-rerender: every scrollbar layer's widgets drop their primitives node, every layer is
# cleared and rendered whole (a clear-and-rerender alone would repaint a stale node's primitives).
#
# Each example judges pixels only, and ends by checking that there was a scrollbar layer to judge. The WindowPanel-hosted
# views raised and resized are the guards. Under -Dcache_validation, the validator's self-tests on the thumb: a seeded
# stale thumb pixel is flagged, the real backend flags nothing, and the scrollbar layers are validated.

private def sbd_pixels(r : CrymbleUI::Testing::TestRenderer) : Array(UInt32)
  r.backend.capture_region_pixels(0, 0, r.backend.width, r.backend.height)
end

private def sbd_count(a : Array(UInt32), b : Array(UInt32), w : Int32) : {Int32, String}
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

# The scrollbar layers in the app's tree (each owned by a ScrollView whose scrollbar layer it is)
private def sbd_scrollbar_layers(app : CrymbleUI::App) : Array(CrymbleUI::Layer)
  CrymbleUI::Layer.active_layers(app.root.not_nil!).select do |l|
    (o = l.owner_widget).is_a?(CrymbleUI::ScrollView) && o.scrollbar_layer.same?(l)
  end
end

# The window against a node-invalidating clear-and-rerender: the scrollbar layers' widgets drop their primitives node,
# every layer is cleared and rendered whole. Leaves the app re-rendered.
private def sbd_rerender_diff(app : CrymbleUI::App, r : CrymbleUI::Testing::TestRenderer) : {Int32, String}
  before = sbd_pixels(r)
  sbd_scrollbar_layers(app).each { |l| l.widgets.each(&.dispose_pull_nodes) }
  CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
  r.render_frame(app)
  sbd_count(before, sbd_pixels(r), r.backend.width)
end

private def sbd_rerender!(app, r, what : String) : Nil
  n, where = sbd_rerender_diff(app, r)
  n.should eq(0), "#{what}: the window differs from a node-invalidating clear-and-rerender: #{where}"
end

private def sbd_fresh!(r : CrymbleUI::Testing::TestRenderer, fresh : CrymbleUI::Testing::TestRenderer, what : String) : Nil
  n, where = sbd_count(sbd_pixels(r), sbd_pixels(fresh), r.backend.width)
  n.should eq(0), "#{what}: the window differs from a fresh build: #{where}"
end

# Last in each example: there was a scrollbar layer to judge (the pixels above judged it)
private def sbd_has_bar!(layers : Array(CrymbleUI::Layer)) : Nil
  layers.empty?.should be_false # instrument: there is a scrollbar layer to judge
end

# Window-space points of a ScrollView's vertical bar: the thumb's centre, the down arrow's centre
private def sbd_thumb(sv : CrymbleUI::ScrollView) : CrymbleUI::Vec2
  abs = sv.absolute_bounds
  CrymbleUI::Vec2.new(abs.x + abs.width - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, abs.y + sv.vbd_vertical_thumb_center_y)
end

private def sbd_down_arrow(sv : CrymbleUI::ScrollView) : CrymbleUI::Vec2
  abs = sv.absolute_bounds
  track = sv.needs_horizontal_scrollbar? ? abs.height - CrymbleUI::ScrollView::SCROLLBAR_WIDTH : abs.height
  CrymbleUI::Vec2.new(abs.x + abs.width - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0,
    abs.y + track - CrymbleUI::ScrollView::ARROW_SIZE / 2.0)
end

# Svd's combo dropdown, settled at the top, then wheeled to `offset` in ONE step and settled: the user's scroll, as the
# list under test was scrolled (an open list keeps a user's scroll through every later layout)
private def sbd_dropdown(offset : CrymbleUI::Vec2? = nil) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::ComboBoxPopup, CrymbleUI::ScrollView}
  app, r, popup, sv = Svd.dropdown
  offset.try do |o|
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -o.y / CrymbleUI::ScrollView::SCROLL_WHEEL_SPEED), sv.absolute_bounds.center)
    r.settle_rendering(app)
    sv.scroll_offset.should eq o # instrument: the dropdown shows that scroll
  end
  {app, r, popup, sv}
end

# A ScrollView of solid cells, for a matrix cell (a layer-owning cell)
private def sbd_sv_cell(r : Int32, c : Int32) : CrymbleUI::Widget
  sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
  col = CrymbleUI::VStack.new(spacing: 0.0)
  8.times { |i| col.add_child(SolidColorCell.new(Vmd.color(r * 7 + i, c))) }
  sv.set_content(col)
  sv
end

# Two WindowPanels: A holding a column ScrollView (scrolled by `offset`), B beside and over part of it; A's z-index and
# width (and height) given
private def sbd_panels(z_a : Int32, w_a : Float64, offset : CrymbleUI::Vec2, h_a : Float64 = 240.0) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel, CrymbleUI::ScrollView}
  window = CrymbleUI::Window.new("W", Svd::W, Svd::H)
  a = CrymbleUI::WindowPanel.new("A", 10.0, 10.0, w_a, h_a, z_index: z_a, id: "pa")
  sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, id: "sv")
  col = CrymbleUI::VStack.new(spacing: 4.0)
  30.times { |i| col.add_child(Svd::Card.new(200.0, i, height: 30.0)) }
  sv.set_content(col)
  a.add_child(sv)
  window.add_child(a)
  b = CrymbleUI::WindowPanel.new("B", 180.0, 60.0, 180.0, 160.0, z_index: 2, id: "pb")
  window.add_child(b)
  app = TestApp.new
  app.root_widget = window
  r = CrymbleUI::Testing::TestRenderer.new(Svd::W, Svd::H)
  r.settle_rendering(app)
  sv.scroll_offset = offset
  r.settle_rendering(app)
  {app, r, a, sv}
end

describe "every ScrollView's scrollbar layer on damage (arc 2d)" do
  after_each { CrymbleUI::Widget.focus_manager.clear_focus }

  # ===== The combo dropdown's scrollbar =====
  # RED on main by the switch and the census. Wheel steps over the open list: each frame the window against a fresh
  # dropdown at that scroll.
  it "repaints a combo dropdown's scrollbar on the wheel" do
    app, r, _, sv = sbd_dropdown
    sv.scrollbar_layer.should_not be_nil # instrument: the list shows a bar
    4.times do |i|
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), sv.absolute_bounds.center)
      r.render_frame(app)
      sv.scroll_offset.y.should be > 0.0 # instrument: it scrolled
      _, fresh, _, fsv = sbd_dropdown(sv.scroll_offset)
      fsv.scroll_offset.should eq sv.scroll_offset # instrument: the fresh list shows the same scroll
      sbd_fresh!(r, fresh, "wheel step #{i + 1}")
    end
    sbd_has_bar!([sv.scrollbar_layer.not_nil!])
  end

  # RED on main by the switch and the census. The thumb held and dragged, a frame each step (a node-invalidating
  # clear-and-rerender: the thumb is held), then released (a fresh dropdown at the scroll it reached).
  it "repaints a combo dropdown's dragged thumb" do
    app, r, _, sv = sbd_dropdown
    press = sbd_thumb(sv)
    sv.on_mouse_down(press)
    sv.interaction_mode.should eq CrymbleUI::ScrollbarInteractionMode::DraggingThumb # instrument: the thumb is held
    y = press.y
    4.times do |i|
      y += 6.0
      sv.on_mouse_move(CrymbleUI::Vec2.new(press.x, y))
      r.render_frame(app)
      sbd_rerender!(app, r, "thumb step #{i + 1}")
    end
    sv.on_mouse_up(CrymbleUI::Vec2.new(press.x, y))
    r.settle_rendering(app)
    sv.scroll_offset.y.should be > 0.0 # instrument: the thumb moved the list
    _, fresh, _, _ = Svd.dropdown(sv.scroll_offset) # at that scroll by the setter: no wheel reports a pointer there
    sbd_fresh!(r, fresh, "after the drag")
    sbd_has_bar!([sv.scrollbar_layer.not_nil!])
  end

  # RED on main by the switch and the census. The pointer moved onto the down arrow, then the up arrow, then off the
  # bar: a node-invalidating clear-and-rerender each frame
  it "repaints a combo dropdown's scrollbar under the pointer over its arrows" do
    app, r, _, sv = sbd_dropdown(CrymbleUI::Vec2.new(0.0, 60.0))
    abs = sv.absolute_bounds
    up = CrymbleUI::Vec2.new(abs.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, abs.y + CrymbleUI::ScrollView::ARROW_SIZE / 2.0)
    [sbd_down_arrow(sv), up, CrymbleUI::Vec2.new(abs.x + 20.0, abs.y + 20.0)].each_with_index do |p, i|
      app.handle_mouse_move(p)
      r.render_frame(app)
      sbd_rerender!(app, r, "pointer position #{i + 1}")
    end
    sv.scroll_offset.y.should eq 60.0 # instrument: hovering scrolled nothing
    sbd_has_bar!([sv.scrollbar_layer.not_nil!])
  end

  # ===== A cell ScrollView's thumb in a matrix =====
  # RED on main by the switch and the census. A layer-owning cell (a ScrollView) in a content cell and in a band cell,
  # its thumb dragged: a node-invalidating clear-and-rerender each step (the drag is in progress), then the scroll it
  # reached, released, against the same clear-and-rerender.
  {% for host in [{"a band cell", 5, 0}, {"a content cell", 5, 3}] %}
    it "repaints a cell ScrollView's dragged thumb in {{ host[0].id }}" do
      cell = ->(r : Int32, c : Int32) { r == {{ host[1] }} && c == {{ host[2] }} ? sbd_sv_cell(r, c).as(CrymbleUI::Widget?) : nil }
      fx = Vmd.build(Vmd.sticky, cell: cell, line_sizes: { {5 => 5.0}, {} of Int32 => Float64 })
      sv = fx.matrix.active_cells[{ {{ host[1] }}, {{ host[2] }} }].as(CrymbleUI::ScrollView)
      {% if host[2] == 0 %}Vbd.band_of(fx, sv).should eq "col"{% else %}Vbd.band_of(fx, sv).should be_nil{% end %} # instrument: the host
      layer = sv.scrollbar_layer.not_nil! # instrument: its scrollbar shows
      abs = sv.viewport_bounds
      press = CrymbleUI::Vec2.new(abs.x + abs.width - 6.0, abs.y + sv.vbd_vertical_thumb_center_y)
      sv.on_mouse_down(press)
      y = press.y
      4.times do |i|
        y += 3.0
        sv.on_mouse_move(CrymbleUI::Vec2.new(press.x, y))
        fx.frame
        sbd_rerender!(fx.app, fx.renderer, "{{ host[0].id }}, thumb step #{i + 1}")
      end
      sv.on_mouse_up(CrymbleUI::Vec2.new(press.x, y))
      fx.renderer.settle_rendering(fx.app)
      sv.scroll_offset.y.should be > 0.0 # instrument: the thumb moved its content
      sbd_rerender!(fx.app, fx.renderer, "{{ host[0].id }}, released")
      sbd_has_bar!([layer])
    end
  {% end %}

  # ===== A plain ScrollView's bar: hover, pressed, an arrow =====
  # RED on main by the switch and the census. The pointer over the thumb (the bar has no hover look: the window is the
  # fresh build's), then pressed and held (a node-invalidating clear-and-rerender), moved, released.
  it "repaints a ScrollView's thumb hovered, pressed and dragged" do
    fx = Svd.build(offset: CrymbleUI::Vec2.new(0.0, 100.0))
    t = sbd_thumb(fx.sv)
    fx.app.handle_mouse_move(t)
    fx.renderer.render_frame(fx.app)
    sbd_fresh!(fx.renderer, fx.fresh.renderer, "the pointer over the thumb")
    fx.app.handle_mouse_down(t)
    fx.renderer.render_frame(fx.app)
    fx.sv.interaction_mode.should eq CrymbleUI::ScrollbarInteractionMode::DraggingThumb # instrument: the thumb is held
    sbd_rerender!(fx.app, fx.renderer, "the thumb pressed")
    3.times do |i|
      fx.app.handle_mouse_move(CrymbleUI::Vec2.new(t.x, t.y + 5.0 * (i + 1)))
      fx.renderer.render_frame(fx.app)
      sbd_rerender!(fx.app, fx.renderer, "thumb drag step #{i + 1}")
    end
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(t.x, t.y + 15.0))
    fx.renderer.settle_rendering(fx.app)
    fx.sv.scroll_offset.y.should be > 100.0 # instrument: the drag scrolled
    sbd_fresh!(fx.renderer, fx.fresh.renderer, "after the drag")
    sbd_has_bar!([fx.sv.scrollbar_layer.not_nil!])
  end

  # RED on main by the switch and the census. The down arrow pressed (a line's scroll; held: a node-invalidating
  # clear-and-rerender), released (a fresh build at the scroll), three times
  it "repaints a ScrollView's bar when an arrow is pressed" do
    fx = Svd.build
    3.times do |i|
      y0 = fx.sv.scroll_offset.y
      p = sbd_down_arrow(fx.sv)
      fx.app.handle_mouse_down(p)
      fx.renderer.render_frame(fx.app)
      fx.sv.scroll_offset.y.should be > y0 # instrument: the arrow scrolled a line
      sbd_rerender!(fx.app, fx.renderer, "arrow press #{i + 1}, held")
      fx.app.handle_mouse_up(p)
      fx.renderer.settle_rendering(fx.app)
      sbd_fresh!(fx.renderer, fx.fresh.renderer, "arrow press #{i + 1}, released")
    end
    sbd_has_bar!([fx.sv.scrollbar_layer.not_nil!])
  end

  # ===== A bar appearing and vanishing =====
  # RED on main by the switch and the census. Four cards fit; grown taller they overflow (the bar appears), shrunk back
  # they fit again (it vanishes): the window against a fresh build with the cards at that height, each time.
  it "repaints a ScrollView's bar appearing and vanishing as the content grows and shrinks" do
    fx = Svd.build(count: 4)
    fx.sv.needs_vertical_scrollbar?.should be_false # instrument: no bar at first
    [{100.0, true}, {44.0, false}, {120.0, true}].each do |(h, bar)|
      fx.cards.each { |c| c.h = h }
      fx.renderer.settle_rendering(fx.app)
      fx.sv.needs_vertical_scrollbar?.should eq bar # instrument: the bar appeared / vanished
      tweak = Svd::Tweak.new { |cards| cards.each { |c| c.h = h } }
      sbd_fresh!(fx.renderer, fx.fresh(tweak).renderer, "cards #{h} px tall (bar #{bar ? "shown" : "gone"})")
    end
    sbd_has_bar!(fx.sv.scrollbar_layer.try { |l| [l] } || [] of CrymbleUI::Layer)
  end

  # ===== WindowPanel-hosted views =====
  # GUARD (green on main, pixels only): the panel holding a scrolled view raised over the other and lowered again,
  # each time against a fresh build at that z-index
  it "shows a WindowPanel-hosted ScrollView's bar raised and lowered (guard)" do
    o = CrymbleUI::Vec2.new(0.0, 90.0)
    app, r, a, sv = sbd_panels(1, 240.0, o)
    sv.needs_vertical_scrollbar?.should be_true # instrument: the bar shows
    [3, 1, 4].each do |z|
      a.z_index = z
      r.settle_rendering(app)
      _, fresh, _, _ = sbd_panels(z, 240.0, o)
      sbd_fresh!(r, fresh, "panel A at z #{z}")
    end
  end

  # GUARD (green on main, pixels only): the panel resized narrower and wider, its bar following the edge, each time
  # against a fresh build at that width
  it "shows a WindowPanel-hosted ScrollView's bar as its panel is resized (guard)" do
    o = CrymbleUI::Vec2.new(0.0, 90.0)
    app, r, a, sv = sbd_panels(3, 240.0, o)
    [200.0, 290.0, 230.0].each do |w|
      a.width = w
      r.settle_rendering(app)
      sv.needs_vertical_scrollbar?.should be_true # instrument: the bar shows
      _, fresh, _, _ = sbd_panels(3, w, o)
      sbd_fresh!(r, fresh, "panel A #{w} px wide")
    end
  end

  # GUARD (green on main, pixels only): the panel resized shorter and taller by a drag of its corner, the thumb's
  # length following the viewport (a frozen thumb was an SFML-only report), each step against a fresh build at that
  # height
  it "shows a WindowPanel-hosted ScrollView's thumb follow its panel's height through a resize drag (guard)" do
    o = CrymbleUI::Vec2.new(0.0, 90.0)
    app, r, a, sv = sbd_panels(3, 240.0, o)
    corner = CrymbleUI::Vec2.new(a.x + a.width - 4.0, a.y + a.height - 4.0)
    app.handle_mouse_down(corner)
    r.settle_rendering(app)
    a.interaction_mode.resizing?.should be_true # instrument: the drag resizes
    thumbs = [sv.vbd_vertical_thumb_center_y]
    [-40.0, 60.0, -30.0].each do |dy|
      corner += CrymbleUI::Vec2.new(0.0, dy)
      app.handle_mouse_move(corner)
      r.settle_rendering(app)
      thumbs << sv.vbd_vertical_thumb_center_y
      _, fresh, _, fresh_sv = sbd_panels(3, 240.0, sv.scroll_offset, a.height)
      fresh_sv.vbd_vertical_thumb_center_y.should eq thumbs.last
      sbd_fresh!(r, fresh, "panel A #{a.height} px tall")
    end
    app.handle_mouse_up(corner)
    thumbs.uniq.size.should eq 4 # instrument: every step moved the thumb
  end

  # ===== The per-edit rebuild =====
  # RED on main by the switch and the census. A DSL app whose build makes a new ScrollView each time (which takes its
  # predecessor's scrollbar layer), rebuilt after each edit (a card lit), scrolled: EVERY frame of the rebuild (not only
  # the settled one) against a fresh build of the same state - a frame without the bar, or with the old one, is a
  # flicker.
  it "shows no flicker frame of the scrollbar over a DSL app's per-edit rebuilds" do
    o = CrymbleUI::Vec2.new(0.0, 300.0)
    app, r = Svd.dsl(o)
    layers = [] of CrymbleUI::Layer
    [8, 9, 12].each do |lit|
      sv0 = app.sv
      app.lit = lit
      app.request_rebuild
      frames = 0
      while frames < 6 && (frames == 0 || r.loop_would_render?(app))
        r.render_frame(app)
        frames += 1
        _, fresh = Svd.dsl(o, lit)
        sbd_fresh!(r, fresh, "edit lighting card #{lit}, frame #{frames}")
      end
      app.sv.same?(sv0).should be_false # instrument: the rebuild made a new ScrollView
      app.sv.scroll_offset.should eq o   # instrument: its scroll carried over
      layers << app.sv.scrollbar_layer.not_nil!
    end
    layers.map(&.object_id).uniq.size.should eq 1 # instrument: each new ScrollView took its predecessor's bar
    sbd_has_bar!(layers)
  end
end

{% if flag?(:cache_validation) %}
  private def sbd_flags(layer : CrymbleUI::Layer) : Int32
    CrymbleUI::CacheValidation.failures.count { |f| f.layer_id == layer.id }
  end

  describe "the cache validator on the scrollbar layers (self-tests, arc 2d)" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # self-tests: the failures are the point

    # Was RED on main: no scrollbar layer was validated (the texture path, since removed), nor flagged. The real backend
    # over thumb drags of a plain view and a dropdown: each scrollbar layer validated, nothing flagged.
    it "validates the scrollbar layers with the real backend over thumb drags and flags nothing" do
      fx = Svd.build
      app2, r2, _, dsv = sbd_dropdown
      CrymbleUI::CacheValidation.clear_failures!
      cases = [{fx.app, fx.renderer, fx.sv}, {app2, r2, dsv}]
      cases.each do |(app, r, sv)|
        layer = sv.scrollbar_layer.not_nil!
        v0 = CrymbleUI::CacheValidation.validated[layer.id]
        press = sbd_thumb(sv)
        sv.on_mouse_down(press)
        4.times do |i|
          sv.on_mouse_move(CrymbleUI::Vec2.new(press.x, press.y + 5.0 * (i + 1)))
          r.render_frame(app)
        end
        sv.on_mouse_up(CrymbleUI::Vec2.new(press.x, press.y + 20.0))
        r.settle_rendering(app)
        sv.scroll_offset.y.should be > 0.0 # instrument: the drag scrolled
        sbd_flags(layer).should eq 0
        CrymbleUI::CacheValidation.validated[layer.id].should(be > v0,
          "the validator did not validate the scrollbar layer #{layer.id} (#{CrymbleUI::CacheValidation.validated[layer.id]} frames)")
      end
    end

    # RED on main: a wrong pixel over the thumb in the scrollbar layer's buffer, then a pass of that layer with nothing
    # changed (the layer marked for its one widget, no node touched: no damage, so nothing repaints the pixel): the
    # validator, which checks every pass, flags the stale pixel. On main the layer is not validated.
    it "flags a seeded stale thumb pixel" do
      fx = Svd.build(offset: CrymbleUI::Vec2.new(0.0, 100.0))
      CrymbleUI::CacheValidation.clear_failures!
      layer = fx.sv.scrollbar_layer.not_nil!
      b = layer.backend.as(CrymbleUI::Testing::TestRenderBackend)
      t = sbd_thumb(fx.sv)
      lx = (t.x - layer.bounds.x).to_i - 2
      ly = (t.y - layer.bounds.y).to_i - 2
      b.set_pixels(lx, ly, 4, 4, Array.new(16, CrymbleUI::Color.new(230, 20, 20, 255)))
      v0 = CrymbleUI::CacheValidation.validated[layer.id]
      layer.mark_needs_render
      fx.renderer.render_frame(fx.app)
      sbd_flags(layer).should(be > 0, "the validator flagged no stale thumb pixel in #{layer.id} (validated #{CrymbleUI::CacheValidation.validated[layer.id] - v0} frames since the seed)")
    end
  end
{% end %}
