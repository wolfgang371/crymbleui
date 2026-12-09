require "../spec_helper"
require "../support/frame_ledger"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/rendering/cache_validation"

# EVERY LAYER NOT OWNED BY A SCROLLING WIDGET REPAINTS DAMAGE (arc 1b). A popup's or a Menu dropdown's layer, a
# Fitted's SCALED layer, the drag ghost's and the drop highlight's: a change damages the spans it touches, the damage
# is cleared and repainted, and the buffer ends as a fresh render of the end state would leave it. Asserted by the GPU
# ledger (GpuWork) and by pixels - the window's, or the layer's own buffer - never by internals alone. Each example
# says whether it was RED on main (the texture path, since removed) and why, or a GUARD (green there), as measured.

private PF_A           = CrymbleUI::Color.new(200, 40, 40, 255)
private PF_B           = CrymbleUI::Color.new(40, 40, 200, 255)
private PF_LIT         = CrymbleUI::Color.new(40, 200, 40, 255)
private PF_HOVER       = CrymbleUI::Color.new(250, 120, 0, 255)
private PF_POP         = CrymbleUI::Color.new(230, 230, 180, 255)
private PF_EDGE        = CrymbleUI::Color.new(90, 0, 90, 255)
private PF_INK         = CrymbleUI::Color.new(0, 140, 140, 255)
private PF_WASH        = CrymbleUI::Color.new(255, 0, 255, 255)
private PF_GREY        = CrymbleUI::Color.new(200, 200, 200, 255)
private PF_NAVY        = CrymbleUI::Color.new(0, 0, 120, 255)

# A block of a fixed size and one colour (another once lit), that counts the presses it gets.
private class PfSwatch < CrymbleUI::Widget
  reactive_property lit : Bool = false
  property on_down : (-> Nil)? = nil

  def initialize(@w : Float64, @h : Float64, @color : CrymbleUI::Color, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, @h))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), lit ? PF_LIT : @color)] of CrymbleUI::DrawPrimitive
  end

  def on_mouse_down(point : CrymbleUI::Vec2, button : CrymbleUI::MouseButton = CrymbleUI::MouseButton::Left)
    @on_down.try(&.call)
  end
end

# A container of a fixed size, painting nothing, that lays its children at its origin: tight to its size (a Fitted's
# box) or loose (a DSL popup's container).
private class PfFrame < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64, @tight : Bool = true, id : String? = nil)
    super(id: id)
  end

  def resize_to(w : Float64, h : Float64) : Nil
    @w = w
    @h = h
    mark_needs_layout
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_min_intrinsic_width(height : Float64? = nil) : Float64
    @w
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, @h))
    inner = @tight ? CrymbleUI::BoxConstraints.tight(@bounds.size) : CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(2000.0, 2000.0))
    children.each { |c| c.layout(inner, CrymbleUI::Vec2.zero) }
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A fixed 100 x 30 box whose one child is laid out wider: the child overflows its parent.
private class PfOverflowBox < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 30.0)
  end

  def perform_min_intrinsic_width(height : Float64? = nil) : Float64
    100.0
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(100.0, 30.0))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(1000.0, 30.0)), CrymbleUI::Vec2.zero) }
  end
end

# A DSL app (new instances on every build): a popup placed in a small box and larger than it - its target is clamped
# to the box's start, so most of it lies outside the box.
private class PfDslPopupApp < CrymbleUI::App
  property clicks = 0

  def build : CrymbleUI::Widget
    window("Pop", 500, 400) do
      vstack(spacing: 0.0) do
        box = widget(PfFrame.new(80.0, 40.0, tight: false, id: "box"))
        with_container(box) do
          popup(x: 300.0, y: 200.0, width: 200.0, height: 120.0, padding: 10.0, background_color: PF_POP, border_color: PF_EDGE, id: "pop") do
            widget(PfSwatch.new(180.0, 100.0, PF_INK, id: "ink").tap(&.on_down=(-> { @clicks += 1; nil })))
          end
        end
      end
    end
  end
end

private def pf_hstack(*children : CrymbleUI::Widget) : CrymbleUI::HStack
  CrymbleUI::HStack.new(spacing: 0.0).tap { |s| children.each { |c| s.add_child(c) } }
end

private def pf_vstack(*children : CrymbleUI::Widget) : CrymbleUI::VStack
  CrymbleUI::VStack.new(spacing: 0.0).tap { |s| children.each { |c| s.add_child(c) } }
end

private def pf_run(window : CrymbleUI::Window, w : Int32 = 600, h : Int32 = 400) : {TestApp, CrymbleUI::Testing::TestRenderer}
  app = TestApp.new
  app.root_widget = window
  CrymbleUI::Widget.app = app
  renderer = CrymbleUI::Testing::TestRenderer.new(w, h)
  renderer.settle_rendering(app)
  {app, renderer}
end


private def pf_window_pixels(renderer : CrymbleUI::Testing::TestRenderer) : Array(UInt32)
  b = renderer.backend
  b.capture_region_pixels(0, 0, b.width, b.height)
end

private def pf_differing(a : Array(UInt32), b : Array(UInt32)) : Int32
  a.size == b.size ? a.zip(b).count { |(x, y)| x != y } : -1
end

# Pixels of `rect` (window space, whole pixels) that differ between two renderers' windows, skipping `skip`.
private def pf_region_differing(a : CrymbleUI::Testing::TestRenderer, b : CrymbleUI::Testing::TestRenderer,
                                rect : CrymbleUI::Rect, skip : CrymbleUI::Rect? = nil) : Int32
  n = 0
  (rect.y.floor.to_i...rect.bottom.ceil.to_i).each do |y|
    (rect.x.floor.to_i...rect.right.ceil.to_i).each do |x|
      next if skip.try(&.contains_point(CrymbleUI::Vec2.new(x + 0.5, y + 0.5)))
      n += 1 if a.backend.get_pixel(x, y) != b.backend.get_pixel(x, y)
    end
  end
  n
end

private def pf_count(buffer : CrymbleUI::Testing::TestRenderBackend, color : CrymbleUI::Color, rect : CrymbleUI::Rect? = nil) : Int32
  r = rect || CrymbleUI::Rect.new(0.0, 0.0, buffer.width.to_f, buffer.height.to_f)
  n = 0
  ({r.y.floor.to_i, 0}.max...{r.bottom.ceil.to_i, buffer.height}.min).each do |y|
    ({r.x.floor.to_i, 0}.max...{r.right.ceil.to_i, buffer.width}.min).each do |x|
      n += 1 if buffer.get_pixel(x, y) == color
    end
  end
  n
end

private def pf_px(renderer : CrymbleUI::Testing::TestRenderer, x : Float64, y : Float64) : CrymbleUI::Color?
  renderer.backend.get_pixel(x.floor.to_i, y.floor.to_i)
end

private def pf_grow(r : CrymbleUI::Rect, by : Float64) : CrymbleUI::Rect
  CrymbleUI::Rect.new(r.x - by, r.y - by, r.width + 2 * by, r.height + 2 * by)
end

private def pf_click(app, at : CrymbleUI::Vec2) : Nil
  app.handle_mouse_move(at)
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
end

private def pf_find(app, id : String) : CrymbleUI::Widget
  app.find(id) || raise "no widget #{id}"
end

# ---- a Menu dropdown -------------------------------------------------------------------------------------------

private def pf_menu_window : {CrymbleUI::Window, CrymbleUI::Menu, Array(CrymbleUI::MenuItem)}
  window = CrymbleUI::Window.new("Menu", 500, 400)
  bar = CrymbleUI::MenuBar.new
  menu = CrymbleUI::Menu.new("File", id: "file")
  items = (0...3).map { |i| CrymbleUI::MenuItem.new("Item #{i}", id: "item#{i}", hover_color: PF_HOVER) { } }
  items.each { |i| menu.add_child(i) }
  bar.add_child(menu)
  window.add_child(pf_vstack(bar, PfSwatch.new(300.0, 200.0, PF_GREY)))
  {window, menu, items}
end

# ---- Fitted ----------------------------------------------------------------------------------------------------

# A Fitted showing a 101 x 41 row (a: 60 wide, b: 41 wide) in a box of exactly 101f x 41f: drawn at factor f.
private def pf_fitted_window(f : Float64, lit : Bool = false) : CrymbleUI::Window
  window = CrymbleUI::Window.new("Fit", 600, 400)
  b = PfSwatch.new(41.0, 41.0, PF_B, id: "b")
  b.lit = lit
  fitted = CrymbleUI::Fitted.new(id: "f").tap(&.add_child(pf_hstack(PfSwatch.new(60.0, 41.0, PF_A, id: "a"), b)))
  frame = PfFrame.new(101.0 * f, 41.0 * f, id: "frame").tap(&.add_child(fitted))
  window.add_child(pf_vstack(frame))
  window
end

# The centre of the last device pixel a fill reaching `edge` paints (its centre inside: PixelSnap.fill_edge).
private def pf_last_pixel(edge : Float64) : Float64
  (CrymbleUI::PixelSnap.fill_edge(edge) - 1).to_f + 0.5
end

# ---- drags -----------------------------------------------------------------------------------------------------

private def pf_chip : CrymbleUI::Widget
  CrymbleUI::DraggableBox.new(CrymbleUI::TextDragData.new("x"), id: "chip").tap(&.add_child(PfSwatch.new(20.0, 20.0, PF_NAVY)))
end

private def pf_zone(id : String, w : Float64, h : Float64) : CrymbleUI::DropZoneBox
  CrymbleUI::DropZoneBox.new(accept_types: ["text"], hover_color: PF_WASH, highlight_opacity: 1.0, id: id)
    .tap(&.add_child(PfSwatch.new(w, h, PF_GREY)))
end

private def pf_drag_start(app, renderer, at : CrymbleUI::Vec2) : Nil
  from = pf_find(app, "chip").viewport_bounds.center
  app.handle_mouse_down(from)
  app.handle_mouse_move(from + CrymbleUI::Vec2.new(0.0, 12.0))
  pf_drag_move(app, renderer, at)
end

private def pf_drag_move(app, renderer, at : CrymbleUI::Vec2) : Nil
  app.handle_mouse_move(at)
  app.handle_mouse_move(at)
  renderer.render_frame(app)
end

describe "damage repaint on a popup, a Menu dropdown and a Fitted (arc 1b)" do
  # ---- 1. a Menu dropdown --------------------------------------------------------------------------------------

  # RED on main (measured): the open makes 10 surfaces (3 item textures among them), and a hover moving between two
  # items repaints their textures and copies them in (4 blits, 0 damage clears).
  it "opens a Menu dropdown with its layer's one surface, and repaints a hovered item's span only" do
    window, menu, items = pf_menu_window
    app, renderer = pf_run(window, 500, 400)
    open, _ = frame_ledger(renderer, app) { pf_click(app, menu.viewport_bounds.center) }
    menu.open?.should be_true # instrument: the dropdown opened
    popup = items[0].parent.not_nil!
    popup.should be_a(CrymbleUI::Popup)
    app.handle_mouse_move(items[0].viewport_bounds.center)
    renderer.settle_rendering(app)
    hover, layer_clears = frame_ledger(renderer, app) { app.handle_mouse_move(items[1].viewport_bounds.center) }
    spans = {items[0], items[1]}.sum { |i| b = i.viewport_bounds; b.width * b.height }
    i1 = items[1].viewport_bounds
    pf_px(renderer, i1.x + 2.0, i1.center.y).should eq PF_HOVER # instrument: the hover moved, on screen
    open["surfaces_created"].should eq 1 # its layer's buffer, and no other surface
    {hover["surfaces_created"], hover["layer_blits"]}.should eq({0, 0})
    hover["layer_clear_regions"].should be >= 1
    hover["layer_clear_regions"].should be <= 2 # the item left and the item entered (or their merge)
    hover["layer_clear_region_pixels"].should be_close(spans, 2 * (items[0].bounds.width + 2 * items[0].bounds.height) + 4)
    layer_clears.should eq 0
  end

  # GUARD (green on main, measured: the item is still `hovered` after the Escape, yet the reopened window equals a
  # fresh render, 0 px differ): an item hovered when the menu closes is shown unhovered when it reopens.
  it "shows no stale highlight on a Menu dropdown closed with an item hovered and reopened" do
    window, menu, items = pf_menu_window
    app, renderer = pf_run(window, 500, 400)
    label = menu.viewport_bounds.center
    pf_click(app, label)
    renderer.settle_rendering(app)
    app.handle_mouse_move(items[1].viewport_bounds.center)
    renderer.settle_rendering(app)
    i1 = items[1].viewport_bounds
    pf_px(renderer, i1.x + 2.0, i1.center.y).should eq PF_HOVER # instrument: hovered on screen
    app.handle_escape
    renderer.settle_rendering(app)
    menu.open?.should be_false # instrument: closed with the item hovered
    pf_click(app, label)
    renderer.settle_rendering(app)
    menu.open?.should be_true
    fresh_window, fresh_menu, _ = pf_menu_window
    fresh_app, fresh = pf_run(fresh_window, 500, 400)
    pf_click(fresh_app, fresh_menu.viewport_bounds.center)
    fresh.settle_rendering(fresh_app)
    pf_px(renderer, i1.x + 2.0, i1.center.y).should_not eq PF_HOVER
    pf_differing(pf_window_pixels(renderer), pf_window_pixels(fresh)).should eq 0
  end

  # ---- 2. a popup outside its container ----------------------------------------------------------------------

  # GUARD (green on main; the guard for CODE 2: a popup is the OWNER of its layer, clipped by nothing in its buffer).
  it "shows a DSL popup that reaches outside its container whole, and clickable where it shows" do
    app = PfDslPopupApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(500, 400)
    renderer.settle_rendering(app)
    box = pf_find(app, "box").viewport_bounds
    popup = pf_find(app, "pop").as(CrymbleUI::Popup)
    shown = popup.viewport_bounds
    ink = pf_find(app, "ink").viewport_bounds
    (shown.right > box.right + 50.0 && shown.bottom > box.bottom + 50.0).should be_true # instrument: mostly outside
    outside = CrymbleUI::Vec2.new(ink.right - 10.0, ink.bottom - 10.0)
    box.contains_point(outside).should be_false
    # the window: the whole child shows, its far corner too
    pf_count(renderer.backend, PF_INK, ink).should eq((ink.width * ink.height).to_i)
    pf_px(renderer, outside.x, outside.y).should eq PF_INK
    # the popup's own buffer holds it whole
    layer = popup.layer.not_nil!
    pf_count(layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend), PF_INK).should eq((ink.width * ink.height).to_i)
    pf_click(app, outside)
    app.clicks.should eq 1
  end

  # GUARD (green on main): a Menu dropdown opened from a menu bar in a small panel hangs out of the panel and shows
  # whole - its last item's hover colour shows below the panel.
  it "shows a Menu dropdown hanging out of its WindowPanel whole" do
    window = CrymbleUI::Window.new("Menu", 500, 400)
    panel = CrymbleUI::WindowPanel.new("P", 20.0, 20.0, 220.0, 90.0, id: "panel")
    bar = CrymbleUI::MenuBar.new
    menu = CrymbleUI::Menu.new("File", id: "file")
    items = (0...5).map { |i| CrymbleUI::MenuItem.new("Item #{i}", hover_color: PF_HOVER) { } }
    items.each { |i| menu.add_child(i) }
    bar.add_child(menu)
    panel.add_child(bar)
    window.add_child(panel)
    app, renderer = pf_run(window, 500, 400)
    pf_click(app, menu.viewport_bounds.center)
    renderer.settle_rendering(app)
    last = items.last.viewport_bounds
    p = panel.viewport_bounds
    (last.y > p.bottom).should be_true # instrument: the last item lies wholly below the panel
    app.handle_mouse_move(last.center)
    renderer.settle_rendering(app)
    items.last.hovered.should be_true # instrument
    pf_px(renderer, last.x + 2.0, last.center.y).should eq PF_HOVER
    pf_px(renderer, last.right - 3.0, last.bottom - 2.0).should eq PF_HOVER
  end

  # ---- 3. Fitted ---------------------------------------------------------------------------------------------------

  # A runtime loop, not a macro one: `--location file:line` selects these (a split runner re-runs by it)
  [0.5, 0.75, 1.333, 2.0].each do |f|
    # Was RED on main (measured at every factor): the pixels already equalled a fresh render, but a Fitted layer
    # kept per-widget textures (since removed) - the change repainted b's texture and copied it in (2 blits) with no
    # damage clear (0).
    it "repaints a child's content change on a Fitted at #{f} in SCALED pixels, as a fresh render" do
      app, renderer = pf_run(pf_fitted_window(f))
      fitted = pf_find(app, "f").as(CrymbleUI::Fitted)
      fitted.scale.should be_close(f, 1e-9) # instrument: drawn at the factor
      b = pf_find(app, "b").as(PfSwatch)
      ledger, layer_clears = frame_ledger(renderer, app) { b.lit = true }
      shown = b.viewport_bounds # its scaled span, in window space
      shown.width.should be_close(41.0 * f, 1e-6)
      pf_px(renderer, shown.center.x, shown.center.y).should eq PF_LIT # instrument: the change painted
      _, fresh = pf_run(pf_fitted_window(f, lit: true))
      pf_differing(pf_window_pixels(renderer), pf_window_pixels(fresh)).should eq 0
      ledger["surfaces_created"].should eq 0
      ledger["layer_blits"].should eq 0
      ledger["layer_clear_regions"].should eq 1
      ledger["layer_clear_region_pixels"].should be_close(shown.width * shown.height, 2 * (shown.width + shown.height) + 4)
      layer_clears.should eq 0
    end
  end

  # GUARD (green on main, measured: 3 layer clears, pixels = a fresh render): a factor change repaints the whole layer.
  it "repaints a Fitted's whole layer across a re-fit, as a fresh render at the new factor" do
    app, renderer = pf_run(pf_fitted_window(0.75))
    frame = pf_find(app, "frame").as(PfFrame)
    fitted = pf_find(app, "f").as(CrymbleUI::Fitted)
    ledger, layer_clears = frame_ledger(renderer, app) { frame.resize_to(101.0 * 1.333, 41.0 * 1.333) }
    renderer.settle_rendering(app)
    fitted.scale.should be_close(1.333, 1e-9) # instrument: re-fitted
    extent = fitted.layer.not_nil!.size
    # the whole layer repainted: a layer clear, or damage over its whole extent (not its over-allocated buffer)
    (layer_clears >= 1 || ledger["layer_clear_region_pixels"] >= (extent.width * extent.height).floor.to_i64).should be_true
    _, fresh = pf_run(pf_fitted_window(1.333))
    pf_differing(pf_window_pixels(renderer), pf_window_pixels(fresh)).should eq 0
  end

  # ---- 4. the validator on a scaled layer ------------------------------------------------------------------------

  {% if flag?(:cache_validation) %}
    # Was RED on main (measured: validated 0 -> 0, no failure): a Fitted's layer was on the texture path (since
    # removed) and never validated. (On main the overflowing bar's own ink already lay where the seed goes - unclipped.)
    it "validates a Fitted's scaled layer and flags ink seeded outside a child's parent (a self-test)" do
      CrymbleUI::CacheValidation.suite_gate = false
      begin
        window = CrymbleUI::Window.new("CV", 600, 400)
        sibling = PfSwatch.new(400.0, 30.0, PF_B, id: "sib")
        bar = PfSwatch.new(300.0, 30.0, PF_A)
        box = PfOverflowBox.new(id: "box").tap(&.add_child(bar))
        fitted = CrymbleUI::Fitted.new(id: "f").tap(&.add_child(pf_vstack(box, sibling)))
        window.add_child(pf_vstack(PfFrame.new(400.0 * 0.75, 60.0 * 0.75).tap(&.add_child(fitted))))
        app, renderer = pf_run(window)
        fitted.scale.should be_close(0.75, 1e-9) # instrument
        layer = fitted.layer.not_nil!
        CrymbleUI::CacheValidation.clear_failures!
        validated = CrymbleUI::CacheValidation.validated[layer.id]
        # The child's colour into the buffer just right of its parent (where a clipped repaint leaves none), at
        # the box's scaled place in the layer's buffer
        backend = layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
        shown = box.viewport_bounds
        origin = fitted.children.first.viewport_bounds.position # the buffer's origin: the scaled child's
        bx = (shown.right - origin.x + 10.0).to_i
        by = (shown.y - origin.y + 5.0).to_i
        (bx + 10 < backend.width && by + 10 < backend.height).should be_true # instrument: inside the buffer
        backend.set_pixels(bx, by, 10, 10, Array.new(100, PF_A))
        layer.mark_needs_render
        renderer.render_frame(app)
        CrymbleUI::CacheValidation.validated[layer.id].should be > validated
        CrymbleUI::CacheValidation.failures.any? { |fl| fl.layer_id == layer.id }.should be_true
      ensure
        CrymbleUI::CacheValidation.clear_failures!
      end
    end
  {% end %}

  # ---- 5. a drop highlight inside a Fitted ---------------------------------------------------------------------

  # GUARD (green on main, measured: visible_bounds = viewport_bounds = (108,28 100x100)): no widget inside a Fitted
  # clips on main. Once the Fitted layer repaints damage, the hstack's clip_in in CONTENT space ((58,28) 100x50) would
  # cut the zone's shown rect to its left half - CODE 3 is what keeps this green.
  it "lands a drop highlight over a widget inside a Fitted (at 2) where the widget is shown" do
    window = CrymbleUI::Window.new("W", 600, 500)
    fitted = CrymbleUI::Fitted.new(id: "f").tap(&.add_child(pf_hstack(PfSwatch.new(50.0, 50.0, PF_A), pf_zone("z", 50.0, 50.0))))
    window.add_child(pf_vstack(pf_chip, PfFrame.new(200.0, 100.0).tap(&.add_child(fitted))))
    app, renderer = pf_run(window, 600, 500)
    fitted.scale.should be_close(2.0, 1e-9) # instrument
    zone = pf_find(app, "z")
    shown = zone.viewport_bounds
    content = zone.absolute_bounds
    (shown.x - content.x).abs.should be > 20.0 # instrument: shown and content places differ
    pf_drag_start(app, renderer, CrymbleUI::Vec2.new(shown.x + 10.0, shown.y + 10.0))
    app.drag_manager.state.current_target.try(&.id).should eq "z" # instrument: the zone is the target
    far = CrymbleUI::Vec2.new(shown.right - 5.0, shown.bottom - 5.0)
    app.drag_manager.ghost_layer.try(&.bounds.contains_point(far)).should_not be_true
    pf_px(renderer, far.x, far.y).should eq PF_WASH
    pf_px(renderer, shown.x + 80.0, shown.y + 15.0).should eq PF_WASH
    pf_px(renderer, content.x + 10.0, content.y + 40.0).should_not eq PF_WASH # its unscaled place shows the red swatch
    pf_count(renderer.backend, PF_WASH, shown).should be >= (shown.width * shown.height * 0.7).to_i
  end

  # ---- 6. a fractional-extent popup ------------------------------------------------------------------------------

  # GUARD (green on main, measured: 0 px differ from a fresh render, the edge bands included).
  it "keeps a fractional-extent popup's right and bottom edge pixels its own after a content change" do
    make = ->(lit : Bool) do
      window = CrymbleUI::Window.new("Frac", 500, 400)
      popup = CrymbleUI::Popup.new(width: 120.5, height: 60.25, background_color: PF_POP, border_color: PF_EDGE, id: "pop")
      popup.target_x, popup.target_y = 50.25, 40.5
      swatch = PfSwatch.new(120.5, 60.25, PF_A, id: "fill")
      swatch.lit = lit
      popup.add_child(swatch)
      window.add_child(pf_vstack(PfSwatch.new(300.0, 300.0, PF_GREY)))
      window.add_overlay(popup)
      {window, popup, swatch}
    end
    window, popup, swatch = make.call(false)
    app, renderer = pf_run(window, 500, 400)
    shown = popup.viewport_bounds
    (shown.right % 1.0).should_not eq 0.0 # instrument: fractional edges
    (shown.bottom % 1.0).should_not eq 0.0
    pf_count(renderer.backend, PF_A, shown).should be > 0 # instrument: painted before
    swatch.lit = true
    renderer.settle_rendering(app)
    fresh_window, _, _ = make.call(true)
    _, fresh = pf_run(fresh_window, 500, 400)
    x = pf_last_pixel(shown.right)
    y = pf_last_pixel(shown.bottom)
    edges = [CrymbleUI::Rect.new(x - 1.5, shown.y, 3.0, shown.height), CrymbleUI::Rect.new(shown.x, y - 1.5, shown.width, 3.0)]
    pf_count(renderer.backend, PF_A, pf_grow(shown, 2.0)).should eq 0 # nothing of the old content anywhere
    edges.sum { |e| pf_region_differing(renderer, fresh, e) }.should eq 0
    pf_differing(pf_window_pixels(renderer), pf_window_pixels(fresh)).should eq 0
  end

  # ---- 7. guards: the drag ghost and the drop highlight ------------------------------------------------------------

  # GUARD (green on main): the drag ghost leaves no trail - where it was equals a render with no drag.
  it "leaves no trail of the drag ghost across the window and over a panel (guard)" do
    make = -> do
      window = CrymbleUI::Window.new("W", 600, 500)
      window.add_child(pf_vstack(pf_chip, PfSwatch.new(500.0, 30.0, PF_GREY)))
      panel = CrymbleUI::WindowPanel.new("P", 250.0, 150.0, 300.0, 300.0, id: "p")
      panel.add_child(PfSwatch.new(280.0, 250.0, PF_B))
      window.add_child(panel)
      window
    end
    app, renderer = pf_run(make.call, 600, 500)
    _, fresh = pf_run(make.call, 600, 500)
    panel = pf_find(app, "p").viewport_bounds
    path = [CrymbleUI::Vec2.new(150.0, 300.0), CrymbleUI::Vec2.new(320.0, 260.0), CrymbleUI::Vec2.new(450.0, 380.0),
            CrymbleUI::Vec2.new(150.0, 420.0)]
    pf_drag_start(app, renderer, path.first)
    checked = 0
    path.each_cons(2) do |(_, to)|
      was = app.drag_manager.ghost_layer.not_nil!.bounds
      pf_region_differing(renderer, fresh, was).should be > 0 # instrument: the ghost showed there
      pf_drag_move(app, renderer, to)
      now = app.drag_manager.ghost_layer.not_nil!.bounds
      was.intersects(now).should be_false
      pf_region_differing(renderer, fresh, was).should eq 0
      checked += 1 if panel.contains_point(was.center)
    end
    checked.should be >= 1 # instrument: a trail over the panel was checked
  end

  # GUARD (green on main): the drop highlight on over its target, and gone once the pointer leaves it.
  it "shows the drop highlight on and takes it off (guard)" do
    make = -> do
      window = CrymbleUI::Window.new("W", 600, 500)
      panel = CrymbleUI::WindowPanel.new("P", 20.0, 20.0, 400.0, 400.0, id: "p")
      panel.add_child(pf_vstack(pf_chip, pf_zone("z", 300.0, 150.0), PfSwatch.new(300.0, 100.0, PF_NAVY)))
      window.add_child(panel)
      window
    end
    app, renderer = pf_run(make.call, 600, 500)
    _, fresh = pf_run(make.call, 600, 500)
    z = pf_find(app, "z").viewport_bounds
    pf_drag_start(app, renderer, CrymbleUI::Vec2.new(z.x + 30.0, z.center.y))
    pf_count(renderer.backend, PF_WASH, z).should be >= (z.width * z.height * 0.8).to_i
    pf_drag_move(app, renderer, CrymbleUI::Vec2.new(z.x + 30.0, z.bottom + 50.0))
    ghost = app.drag_manager.ghost_layer.not_nil!.bounds
    app.drag_manager.state.current_target.should be_nil # instrument: off the target
    pf_count(renderer.backend, PF_WASH, z).should eq 0
    pf_region_differing(renderer, fresh, z, ghost).should eq 0
  end
end
