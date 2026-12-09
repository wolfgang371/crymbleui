require "../spec_helper"
require "../support/frame_ledger"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# EVERY LAYER NOT OWNED BY A SCROLLING WIDGET REPAINTS DAMAGE (RENDERING_LAWS "A layer repaints damage"): window
# content, the Window's StatusBar and MenuBar, a LayerBox - as a WindowPanel's layer does already. Its widgets hold
# no textures; a change damages the spans it touches, each damage rect is cleared and repainted parent-first from
# cached primitives, and a child is clipped to its parent. A ScrollView's layers stayed on the texture path (since
# removed) at first - the clip's boundary then. Asserted by the GPU ledger (GpuWork) of one frame and by the layer's
# pixels against a fresh render of the end state, never by internals.

private LD_YELLOW = CrymbleUI::Color.new(240, 200, 60, 255)
private LD_BLUE   = CrymbleUI::Color.new(120, 200, 250, 255)
private LD_GREEN  = CrymbleUI::Color.new(40, 160, 70, 255)
private LD_RED    = CrymbleUI::Color.new(220, 30, 30, 255)

# A fixed-size card (whole-pixel geometry) painting a synthetic colour from a reactive property; its height is
# reactive with layout, to move what follows it
private class LdCard < CrymbleUI::Widget
  reactive_property lit : Bool = false
  reactive_property h : Float64 = 40.0

  def initialize(@w : Float64 = 100.0, @color : CrymbleUI::Color = LD_YELLOW, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, h))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), lit ? LD_BLUE : @color)] of CrymbleUI::DrawPrimitive
  end
end

# Fills the width it is given (a resize changes what it paints)
private class LdFill < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), LD_GREEN)] of CrymbleUI::DrawPrimitive
  end
end

# A box of a fixed 100 x 16 whose one child is laid out at its own (wider) size: the child overflows its parent
private class LdOverflowBox < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 16.0)
  end

  def perform_min_intrinsic_width(height : Float64? = nil) : Float64
    100.0
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(100.0, 16.0))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(1000.0, 16.0)), CrymbleUI::Vec2.zero) }
  end
end

private class LdBar < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 16.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(300.0, 16.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), LD_RED)] of CrymbleUI::DrawPrimitive
  end
end

private def ld_overflow : LdOverflowBox
  LdOverflowBox.new(id: "box").tap(&.add_child(LdBar.new))
end

# A StatusBar that lays its children out too (the shipped one has none): the child sits inside the bar, so its
# overflow lands in the bar's own layer, not outside the buffer
# Not private: the reconcile macros name the class from outside the file
class LdStatusBar < CrymbleUI::StatusBar
  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    super
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(bounds.width, 16.0)), CrymbleUI::Vec2.new(200.0, 4.0)) }
  end
end

private def ld_run(root : CrymbleUI::Window, w : Int32 = 500, h : Int32 = 300) : {TestApp, CrymbleUI::Testing::TestRenderer}
  app = TestApp.new
  app.root_widget = root
  renderer = CrymbleUI::Testing::TestRenderer.new(w, h)
  renderer.settle_rendering(app)
  {app, renderer}
end


private def ld_buffer(layer : CrymbleUI::Layer) : CrymbleUI::Testing::TestRenderBackend
  layer.backend.as?(CrymbleUI::Testing::TestRenderBackend) || raise "layer #{layer.id} has no buffer"
end

# A window point's pixel in the layer's buffer
private def ld_pixel(layer : CrymbleUI::Layer, x : Float64, y : Float64) : CrymbleUI::Color?
  origin = layer.content_rect
  ld_buffer(layer).get_pixel((x - origin.x - layer.buffer_origin.x).to_i, (y - origin.y - layer.buffer_origin.y).to_i)
end

private def ld_pixels(layer : CrymbleUI::Layer) : Array(UInt32)
  b = ld_buffer(layer)
  b.capture_region_pixels(0, 0, b.width, b.height)
end

# How many pixels differ (-1: the buffers differ in size)
private def ld_differing(a : CrymbleUI::Layer, b : CrymbleUI::Layer) : Int32
  pa, pb = ld_pixels(a), ld_pixels(b)
  pa.size == pb.size ? pa.zip(pb).count { |(x, y)| x != y } : -1
end

# How many pixels of the top-left w x h differ (a buffer may be allocated larger than its layer)
private def ld_differing(a : CrymbleUI::Layer, b : CrymbleUI::Layer, w : Int32, h : Int32) : Int32
  pa = ld_buffer(a).capture_region_pixels(0, 0, w, h)
  pb = ld_buffer(b).capture_region_pixels(0, 0, w, h)
  pa.zip(pb).count { |(x, y)| x != y }
end

private def ld_content(window : CrymbleUI::Window) : CrymbleUI::Layer
  window.root_layer.not_nil!
end

# The damage shape of one content change: no surface, no copy, no readback, one damage clear about `span`, no
# whole-layer clear
private def ld_damage_shape(ledger : Hash(String, Int64), layer_clears : Int32, span : CrymbleUI::Rect) : Nil
  {ledger["surfaces_created"], ledger["layer_blits"], ledger["readbacks"]}.should eq({0, 0, 0})
  ledger["layer_clear_regions"].should eq 1
  ledger["layer_clear_region_pixels"].should be_close(span.width * span.height, span.width + span.height + 1)
  layer_clears.should eq 0
end

# A card whose foreground (not its primitives) follows a plain property: changing it moves no version
private class LdFgCard < LdCard
  property marked = false

  def foreground_primitives : Array(CrymbleUI::DrawPrimitive)
    return [] of CrymbleUI::DrawPrimitive unless @marked
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(2.0, 2.0, 10.0, 10.0), LD_RED)] of CrymbleUI::DrawPrimitive
  end
end

# A card that re-uses ONE primitives array, mutated in place on each compute (what no library widget does; the
# record must still see the change)
private class LdMutatingCard < LdCard
  @arr = [] of CrymbleUI::DrawPrimitive

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    fill = CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), lit ? LD_BLUE : LD_YELLOW)
    @arr.empty? ? (@arr << fill) : (@arr[0] = fill)
    @arr
  end
end

# Window content: three cards in a column, and a full-width fill under them
private def ld_cards_window(lit : Int32? = nil, grown : Bool = false, fill : Bool = true) : {CrymbleUI::Window, Array(LdCard)}
  window = CrymbleUI::Window.new("Content", 500, 300)
  cards = (0...3).map { |i| LdCard.new(id: "card#{i}") }
  cards[lit].lit = true if lit
  cards[0].h = 80.0 if grown
  column = CrymbleUI::VStack.new(spacing: 4.0)
  cards.each { |c| column.add_child(c) }
  column.add_child(LdFill.new(id: "fill")) if fill
  window.add_child(column)
  {window, cards}
end

private def ld_status_window(text : String) : {CrymbleUI::Window, CrymbleUI::StatusBar}
  window = CrymbleUI::Window.new("Status", 500, 300)
  window.add_child(CrymbleUI::VStack.new.tap(&.add_child(LdCard.new)))
  bar = CrymbleUI::StatusBar.new(text, id: "status")
  window.add_child(bar)
  {window, bar}
end

private def ld_menu_window(extra : CrymbleUI::Widget? = nil) : {CrymbleUI::Window, CrymbleUI::MenuBar, CrymbleUI::Menu}
  window = CrymbleUI::Window.new("Menu", 500, 300)
  bar = CrymbleUI::MenuBar.new(id: "bar")
  file = CrymbleUI::Menu.new("File", id: "file")
  file.add_child(CrymbleUI::MenuItem.new("Open"))
  bar.add_child(file)
  bar.add_child(CrymbleUI::Menu.new("Edit", id: "edit").tap(&.add_child(CrymbleUI::MenuItem.new("Copy"))))
  extra.try { |e| bar.add_child(e) }
  window.add_child(bar)
  window.add_child(CrymbleUI::VStack.new.tap(&.add_child(LdCard.new)))
  {window, bar, file}
end

private def ld_layer_box_window(child : CrymbleUI::Widget) : {CrymbleUI::Window, CrymbleUI::LayerBox}
  window = CrymbleUI::Window.new("Box", 500, 300)
  window.add_child(CrymbleUI::VStack.new.tap(&.add_child(LdCard.new)))
  box = CrymbleUI::LayerBox.new(200.0, 100.0, 200.0, 120.0, id: "lbox")
  box.add_child(child)
  window.add_child(box)
  {window, box}
end

describe "a non-scrolling layer's damage repaint" do
  # Was RED on main: the texture path (since removed) re-rendered the card into its own texture and blitted it (measured: surfaces 0, blits 2, clear_regions 0); pixels already equalled a fresh render
  it "repaints a hovered card on window content: no surface, no copy, one damage clear the card's span, no layer clear" do
    window, cards = ld_cards_window
    app, renderer = ld_run(window)
    ledger, layer_clears = frame_ledger(renderer, app) { cards[1].lit = true }
    ld_pixel(ld_content(window), cards[1].absolute_bounds.x + 2.0, cards[1].absolute_bounds.y + 2.0).should eq LD_BLUE # instrument
    fresh, _ = ld_cards_window(lit: 1)
    ld_run(fresh)
    ld_damage_shape(ledger, layer_clears, cards[1].absolute_bounds)
    ld_differing(ld_content(window), ld_content(fresh)).should eq 0
  end

  # A widget's version moving says it MAY draw something else; what it draws decides. The same instance re-derived to
  # the same primitives (a carried overlay re-bound to a rebuild's new grid, a mark with nothing changed) repaints
  # nothing - as a rebuild's fresh instance drawing the same is compared by what it draws. The card above is the
  # other half: the same instance drawing something else repaints exactly its span.
  it "repaints nothing for a widget whose version moved but which draws the same" do
    window, cards = ld_cards_window
    app, renderer = ld_run(window)
    v0 = cards[1].primitives_version
    ledger, layer_clears = frame_ledger(renderer, app) { cards[1].mark_needs_render }
    (cards[1].primitives_version != v0).should be_true # instrument: its version moved
    {ledger["layer_clear_regions"], ledger["layer_clear_region_pixels"], layer_clears}.should eq({0, 0, 0})
    ld_differing(ld_content(window), ld_content(ld_cards_window[0].tap { |w| ld_run(w) })).should eq 0
  end

  it "repaints a foreground that changed though the widget's version did not" do
    window = CrymbleUI::Window.new("Fg", 500, 300)
    card = LdFgCard.new(id: "fg")
    window.add_child(CrymbleUI::VStack.new.tap(&.add_child(card)))
    app, renderer = ld_run(window)
    card.marked = true
    ledger, _ = frame_ledger(renderer, app) { ld_content(window).mark_needs_render } # the layer has a pass; the card no version
    ledger["layer_clear_regions"].should be > 0
    ld_pixel(ld_content(window), card.absolute_bounds.x + 5.0, card.absolute_bounds.y + 5.0).should eq LD_RED
  end

  it "repaints a widget that mutates its one primitives array in place" do
    window = CrymbleUI::Window.new("Mut", 500, 300)
    card = LdMutatingCard.new(id: "mut")
    window.add_child(CrymbleUI::VStack.new.tap(&.add_child(card)))
    app, renderer = ld_run(window)
    frame_ledger(renderer, app) { card.lit = true }
    ld_pixel(ld_content(window), card.absolute_bounds.x + 5.0, card.absolute_bounds.y + 5.0).should eq LD_BLUE
  end

  # RED on main: texture restore + blit (measured, shorter and longer alike: surfaces 0, blits 2, clear_regions 0); the tail is gone already (differing 0)
  it "repaints a StatusBar's text, shorter and longer, with the same shape: its span, the old tail gone" do
    window, bar = ld_status_window("Ready to load a rather long file name")
    app, renderer = ld_run(window)
    layer = bar.layer.not_nil!
    runs = {"Ready", "Loading every file of the folder, one by one, please wait"}.map do |text|
      ledger, layer_clears = frame_ledger(renderer, app) { bar.text = text }
      fresh, fresh_bar = ld_status_window(text)
      ld_run(fresh)
      {ledger, layer_clears, ld_differing(layer, fresh_bar.layer.not_nil!)}
    end
    runs.map(&.[2]).should eq({0, 0}) # the old tail is gone, shorter and longer
    runs.each { |(ledger, layer_clears, _)| ld_damage_shape(ledger, layer_clears, bar.absolute_bounds) }
  end

  # RED on main: the label's texture is blitted (measured: surfaces 0, blits 2, clear_regions 0); pixels equal a fresh render already
  it "repaints a hovered label of the Window's MenuBar with the same shape: the label's span" do
    window, bar, file = ld_menu_window
    app, renderer = ld_run(window)
    fb = file.absolute_bounds
    ledger, layer_clears = frame_ledger(renderer, app) { renderer.mouse_move(fb.x + fb.width / 2, fb.y + fb.height / 2) }
    file.hovered.should be_true # instrument: the move hovered the label
    fresh, _, fresh_file = ld_menu_window
    ld_run(fresh)
    fresh_file.hovered = true
    ld_run(fresh)
    ld_differing(bar.layer.not_nil!, fresh.children.first.as(CrymbleUI::MenuBar).layer.not_nil!).should eq 0
    ld_damage_shape(ledger, layer_clears, fb)
  end

  # RED on main: new textures and two whole-layer clears (measured: surfaces 3, blits 6, layer clears 2, clear_regions 0); no leaver and fresh-equal already
  it "repaints a LayerBox whose content is swapped with the same shape, and leaves nothing of the removed child" do
    old_card = LdCard.new(w: 150.0, id: "old")
    window, box = ld_layer_box_window(old_card)
    app, renderer = ld_run(window)
    layer = box.layer.not_nil!
    gone = old_card.absolute_bounds
    ld_pixel(layer, gone.right - 4.0, gone.y + 4.0).should eq LD_YELLOW # instrument: the old child painted
    new_card = LdCard.new(w: 60.0, color: LD_GREEN, id: "new")
    ledger, layer_clears = frame_ledger(renderer, app) do
      box.remove_child(old_card)
      box.add_child(new_card)
      box.mark_needs_layout
    end
    renderer.settle_rendering(app)
    ld_pixel(layer, new_card.absolute_bounds.x + 2.0, new_card.absolute_bounds.y + 2.0).should eq LD_GREEN # instrument
    ld_pixel(layer, gone.right - 4.0, gone.y + 4.0).should_not eq LD_YELLOW # no leaver
    fresh, fresh_box = ld_layer_box_window(LdCard.new(w: 60.0, color: LD_GREEN, id: "new"))
    ld_run(fresh)
    ld_differing(layer, fresh_box.layer.not_nil!).should eq 0
    ld_damage_shape(ledger, layer_clears, gone)
  end
end

describe "a non-scrolling layer's child clip" do
  # Was RED on main: overflow painted on the texture path, since removed (measured: the pixel 50 px past the box was the child's red)
  it "shows nothing of an overflowing child outside its parent on window content" do
    window = CrymbleUI::Window.new("Clip", 600, 200)
    box = ld_overflow
    window.add_child(CrymbleUI::VStack.new.tap(&.add_child(box)))
    ld_run(window, 600, 200)
    b = box.absolute_bounds
    ld_pixel(ld_content(window), b.x + 50.0, b.y + 8.0).should eq LD_RED # instrument: the child painted
    ld_pixel(ld_content(window), b.right + 50.0, b.y + 8.0).should_not eq LD_RED
  end

  # RED on main: overflow paints (measured: red 50 px past the box, inside the bar)
  it "shows nothing of an overflowing child outside its parent on the Window's StatusBar" do
    window = CrymbleUI::Window.new("Clip", 600, 200)
    window.add_child(CrymbleUI::VStack.new.tap(&.add_child(LdCard.new)))
    bar = LdStatusBar.new("Ready", id: "status")
    box = ld_overflow
    bar.add_child(box)
    window.add_child(bar)
    ld_run(window, 600, 200)
    layer = bar.layer.not_nil!
    b = box.absolute_bounds
    (b.right + 50.0).should be < bar.absolute_bounds.right # instrument: the overflow lies inside the bar's buffer
    ld_pixel(layer, b.x + 50.0, b.y + 8.0).should eq LD_RED # instrument: the child painted
    ld_pixel(layer, b.right + 50.0, b.y + 8.0).should_not eq LD_RED
  end

  # RED on main: overflow paints (measured: red 50 px past the box, inside the bar)
  it "shows nothing of an overflowing child outside its parent on the Window's MenuBar" do
    box = ld_overflow
    window, bar, _ = ld_menu_window(box)
    ld_run(window)
    layer = bar.layer.not_nil!
    b = box.absolute_bounds
    (b.right + 50.0).should be < bar.absolute_bounds.right # instrument: the overflow lies inside the bar's buffer
    ld_pixel(layer, b.x + 50.0, b.y + 8.0).should eq LD_RED # instrument: the child painted
    ld_pixel(layer, b.right + 50.0, b.y + 8.0).should_not eq LD_RED
  end

  # RED on main: overflow paints (measured: red 50 px past the box, inside the LayerBox)
  it "shows nothing of an overflowing child outside its parent in a LayerBox" do
    box = ld_overflow
    window, lbox = ld_layer_box_window(box)
    ld_run(window)
    layer = lbox.layer.not_nil!
    b = box.absolute_bounds
    (b.right + 50.0).should be < lbox.absolute_bounds.right # instrument: the overflow lies inside the box's buffer
    ld_pixel(layer, b.x + 50.0, b.y + 8.0).should eq LD_RED # instrument: the child painted
    ld_pixel(layer, b.right + 50.0, b.y + 8.0).should_not eq LD_RED
  end

  # RED on main (measured: painting layer layer_lbox, red 50 px past the box): the rule follows the layer's OWNER, not
  # where the layer sits - a LayerBox does not scroll, so its own layer clips its child even inside a ScrollView's
  # content (the clip rule asks the layer's owner: Widget#layer_clip).
  it "clips a child in a LayerBox's own layer even inside a ScrollView's content: the owner decides" do
    window = CrymbleUI::Window.new("Nested", 600, 300)
    box = ld_overflow
    lbox = CrymbleUI::LayerBox.new(10.0, 10.0, 400.0, 60.0, id: "lbox")
    lbox.add_child(box)
    scroll = CrymbleUI::ScrollView.new(id: "scroll")
    scroll.set_content(CrymbleUI::VStack.new.tap { |s| s.add_child(LdCard.new); s.add_child(lbox) })
    window.add_child(scroll)
    ld_run(window, 600, 300)
    layer = box.painting_layer.not_nil!
    layer.should be lbox.layer # instrument: the box paints into the LayerBox's own layer, not the scroll content's
    b = box.absolute_bounds
    (b.right + 50.0).should be < lbox.absolute_bounds.right # instrument: the overflow lies inside the box's buffer
    ld_pixel(layer, b.x + 50.0, b.y + 8.0).should eq LD_RED # instrument: the child painted
    ld_pixel(layer, b.right + 50.0, b.y + 8.0).should_not eq LD_RED
  end
end

describe "window content's damage repaint across geometry" do
  # Was RED on main (the texture path, since removed): 4 widget textures held (measured: surfaces 6 / 5, blits 11 / 10, layer clears 2 / 1 for grow / shrink); pixels were fresh-equal already
  it "repaints the window resized by the OS, grown then shrunk, as a fresh render at each size, making only layer buffers" do
    window, _ = ld_cards_window
    app, renderer = ld_run(window)
    runs = { {640, 360}, {420, 260} }.map do |(w, h)|
      ledger, layer_clears = frame_ledger(renderer, app) { renderer.resize(w, h) }
      renderer.settle_rendering(app)
      ld_buffer(ld_content(window)).width.should be >= w # instrument: the content layer covers the window
      app.find("fill").not_nil!.bounds.width.should eq w - 16.0 # instrument: the content laid out at the new size
      fresh, _ = ld_cards_window
      ld_run(fresh, w, h)
      {ledger, ld_differing(ld_content(window), ld_content(fresh), w, h)}
    end
    runs.map(&.[1]).should eq({0, 0}) # grown and shrunk
    runs.each { |(ledger, _)| ledger["surfaces_created"].should be <= 2 } # the layers' buffers at the new size: no other surface
  end

  # RED on main through textures (measured: surfaces 4, blits 7, layer clears 2, clear_regions 0); pixels fresh-equal already
  it "damages the old and new rect of what moved, not the whole layer" do
    window, cards = ld_cards_window(fill: false)
    app, renderer = ld_run(window)
    before = cards[2].absolute_bounds
    ledger, layer_clears = frame_ledger(renderer, app) { cards[0].h = 80.0 }
    cards[2].absolute_bounds.y.should eq before.y + 40.0 # instrument: the sibling moved
    fresh, _ = ld_cards_window(grown: true, fill: false)
    ld_run(fresh)
    area = 500 * 300 # the window content layer
    ld_differing(ld_content(window), ld_content(fresh)).should eq 0
    {ledger["surfaces_created"], ledger["layer_blits"], ledger["readbacks"]}.should eq({0, 0, 0})
    layer_clears.should eq 0
    ledger["layer_clear_regions"].should be >= 1
    ledger["layer_clear_region_pixels"].should be <= area // 4
  end
end

