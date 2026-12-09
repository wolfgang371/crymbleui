require "../spec_helper"
require "../support/scroll_damage_support"

# A SCROLLVIEW'S CONTENT LAYER REPAINTS DAMAGE (arc 2a; RENDERING_LAWS "A layer repaints damage"), as every
# non-scrolling layer does since arc 1b: its widgets hold no textures; a wheel step inside the buffer runs NO pass
# (the composite samples the buffer at the new offset); a recenter MOVES the buffer's pixels (RenderBackend#
# copy_within, one GpuWork move) and repaints only the strips the move uncovered; anything the buffer cannot carry
# (a jump past it, a realloc) is whole damage. Asserted by the window's pixels against a fresh render of the same
# scroll, and by the counters of the frame.
#
# Written red against the texture path (since removed), each for the stated reason (a wheel step marked the layer and
# ran a pass; a recenter blit-shifted through widget textures and made surfaces): what each example states is the
# counters of the damage path and the pixels a fresh render shows.

# The window's pixels over a layer's rect
private def svd_layer_window_pixels(fx : Svd::Fixture, layer : CrymbleUI::Layer) : Array(UInt32)
  b = layer.bounds
  b.width.should be > 0 # instrument
  fx.renderer.backend.capture_region_pixels(b.x.to_i, b.y.to_i, b.width.to_i, b.height.to_i)
end

describe "a ScrollView's content layer: the scroll-only gate" do
  # RED on main: the wheel step marks the content layer (Layer#scroll_offset= marks its owner) - state NeedsRender,
  # render_rev moved - and the frame runs a pass. Instruments (it scrolled inside the buffer, a card entered) and
  # pixels are green on main.
  it "a wheel step inside the buffer leaves the layer Clean, its render_rev unchanged, and runs no pass" do
    fx = Svd.build
    layer = fx.layer
    before = Svd.shown(fx)
    origin = layer.buffer_origin
    rev = layer.render_rev
    marked = nil
    ledger = Svd.frame(fx) do
      fx.wheel(0.0, -1.0, fx.on_bar) # on the bar: the wheel's pointer moves no hover in the content
      marked = layer.marked?
    end
    layer.buffer_origin.should eq origin # instrument: inside the buffer (no recenter)
    entered = Svd.shown(fx) - before
    entered.should_not be_empty # instrument: a card ENTERED the viewport
    ledger["swallowed"].should eq 0
    Svd.fresh_diff(fx).should eq 0 # green on main
    {marked, layer.render_rev - rev}.should eq({false, 0})
    ledger["content_pass"].should eq 0
    ledger["fitting_scroll_passes"].should eq 0
    ledger["content_draws"].should eq 0
    ledger["content_paints"].should eq 0
  end

  # The gate's second mark: the ScrollView marks ITSELF for its scrollbar (its thumb moves). Red before that mark
  # went to the scrollbar layer: it landed on the content layer and the step ran a content pass. Stated as the
  # frame's passes - the scrollbar layer's runs, the content layer's does not (its render_rev unchanged, nothing
  # painted into it) - and the window = a fresh render.
  it "a wheel step repaints the scrollbar on its scrollbar layer and runs no content pass" do
    fx = Svd.build
    layer = fx.layer
    bar = fx.sv.scrollbar_layer.not_nil!
    rev = layer.render_rev
    thumb_before = svd_layer_window_pixels(fx, bar)
    ledger = Svd.frame(fx) { fx.wheel(0.0, -1.0, fx.on_bar) } # on the bar: the wheel's pointer moves no content hover
    fx.sv.scroll_offset.y.should be > 0.0 # instrument: it scrolled
    svd_layer_window_pixels(fx, bar).should_not eq(thumb_before) # instrument: the thumb moved on screen
    ledger["swallowed"].should eq 0
    CrymbleUI::LayerRenderer.rendered_layer_ids.should contain(bar.id)
    {ledger["content_pass"], layer.render_rev - rev, ledger["content_paints"]}.should eq({0, 0, 0})
    Svd.fresh_diff(fx).should eq 0
  end

  # The second mark alone (no scroll_offset write): the ScrollView's own render enqueue - its primitives node going
  # stale, what mark_scrollbar_needs_render touches. Red while propagate_to_layer targeted self.layer (the content
  # layer): a scrollbar repaint marked the content too. Stated as the next frame's passes and the window's pixels.
  it "the ScrollView's own render enqueue repaints its scrollbar layer, not its content layer" do
    fx = Svd.build
    layer = fx.layer
    bar = fx.sv.scrollbar_layer.not_nil!
    rev = layer.render_rev
    bar_rev = bar.render_rev
    ledger = Svd.frame(fx) do
      fx.sv.mark_needs_render # the ScrollView's own enqueue, as its scrollbar chrome changes
      (bar.render_rev - bar_rev).should be > 0 # instrument: the enqueue reached a layer - the scrollbar's
      (layer.render_rev - rev).should eq 0
    end
    ledger["swallowed"].should eq 0
    CrymbleUI::LayerRenderer.rendered_layer_ids.should contain(bar.id)
    {ledger["content_pass"], ledger["content_paints"]}.should eq({0, 0})
    Svd.fresh_diff(fx).should eq 0
  end
end

describe "a ScrollView's content layer: a recenter moves the buffer and repaints the uncovered strips" do
  {
    {"vertical", Svd::Shape::Column, 0.0, -1.0},
    {"horizontal", Svd::Shape::Grid, -1.0, 0.0},
    {"diagonal", Svd::Shape::Grid, -1.0, -1.0},
  }.each do |(name, shape, dx, dy)|
    # Was red on the texture path (since removed): no move (GpuWork.moves 0) - it blit-shifted through widget textures
    it "a #{name} recenter: one move, no surface, the strips cleared and repainted by the damage pass, pixels = a fresh render" do
      fx = Svd.build(shape)
      # On the bar, so the wheel's pointer moves no hover in the content: the strips are the recenter's alone
      fx.wheel(dx, dy, fx.on_bar) # one step inside the buffer first: the recenter comes from a moved, not a fresh, buffer
      fx.renderer.render_frame(fx.app)
      ledger, moved = Svd.until_recenter(fx, dx, dy, at: fx.on_bar)
      (dx != 0.0 ? moved.x != 0.0 : moved.x == 0.0).should be_true # instrument: buffer_origin moved on the axes
      (dy != 0.0 ? moved.y != 0.0 : moved.y == 0.0).should be_true #   that scrolled, and only those
      ledger["swallowed"].should eq 0
      Svd.fresh_diff(fx).should eq 0 # green on main
      b = fx.backend
      strips = Svd.strip_pixels(b.width, b.height, moved)
      strips.should be < b.width.to_i64 * b.height # instrument: an overlap was kept (not a jump past the buffer)
      ledger["moves"].should eq 1
      ledger["surfaces_created"].should eq 0
      ledger["clear_region_pixels"].should be_close(strips, b.width + b.height)
      # Was "no texture-path fix-up visits" (frame_recenter_fixup_visits, deleted with that fix-up): stated as what
      # repainted the strips instead - this layer's damage pass, which painted widgets into them (drawn into THIS
      # layer's buffer: another layer's damage pass in the same frame - the scrollbar's - counts nothing here)
      ledger["content_pass"].should eq 1
      ledger["content_paints"].should be > 0
      ledger["layer_clears"].should eq 0
      end
  end

  it "a jump past the buffer is whole damage: no move, no surface, the whole buffer repainted" do
    fx = Svd.build
    b0 = fx.backend
    was = fx.layer.buffer_origin
    ledger = Svd.frame(fx) { fx.wheel(0.0, -40.0) } # 800 px: past the buffer
    moved = (fx.layer.buffer_origin.y - was.y).abs
    moved.should be >= b0.height # instrument: the origin moved by more than the buffer holds
    ledger["swallowed"].should eq 0
    Svd.fresh_diff(fx).should eq 0 # green on main
    ledger["moves"].should eq 0
    ledger["surfaces_created"].should eq 0
    b = fx.backend
    (ledger["clear_region_pixels"] >= b.width.to_i64 * b.height - (b.width + b.height) || ledger["layer_clears"] == 1).should be_true,
      "not whole damage: clear_region px #{ledger["clear_region_pixels"]} of #{b.width * b.height}, layer clears #{ledger["layer_clears"]}"
  end
end

# Scroll content cut by its parents: the box is 100 wide, the bar inside it 300
private def svd_overflow_extra : Svd::Extra
  Svd::Extra.new do |_|
    Svd::OverflowBox.new(100.0, 16.0, id: "obox").tap(&.add_child(Svd::Card.new(300.0, 99, id: "obar", height: 16.0)))
  end
end

private def svd_window_pixel(fx : Svd::Fixture, x : Float64, y : Float64) : CrymbleUI::Color?
  fx.renderer.backend.get_pixel(x.to_i, y.to_i)
end

describe "a ScrollView's content layer: input and clips in scrolled content" do
  # The frame after a wheel derives the hover at the pointer (App#follow_pointer_hover) and the card at the pointer lights
  it "a hover after a scroll lands on the card the viewport shows at the pointer, and shows as a fresh render" do
    fx = Svd.build
    3.times { fx.wheel(0.0, -1.0); fx.renderer.render_frame(fx.app) }
    fx.sv.scroll_offset.y.should eq 60.0 # instrument: scrolled
    card = fx.cards[4]
    vb = card.viewport_bounds
    (vb.y - card.absolute_bounds.y).should eq -60.0 # instrument: where it shows is not where it is laid out
    fx.renderer.mouse_move(vb.x + 20.0, vb.y + vb.height / 2)
    fx.renderer.render_frame(fx.app)
    fx.app.hovered_widget.should be card
    card.hot.should be_true
    fresh = fx.fresh
    fresh.renderer.mouse_move(vb.x + 20.0, vb.y + vb.height / 2)
    fresh.renderer.settle_rendering(fresh.app)
    fresh.cards[4].hot.should be_true # instrument: the fresh render hovers the same card
    Svd.window_diff(fx.renderer, fresh.renderer).should eq 0
  end

  # GUARD (green on main, as hit testing clips a child to its parent already): a click on the part of an overflowing
  # child its parent cuts lands on what lies there - the parent's parent - never on the child
  it "a click on the cut part of an overflowing child does not land on it (guard)" do
    fx = Svd.build(extra: svd_overflow_extra)
    fx.wheel(0.0, -1.0)
    fx.renderer.render_frame(fx.app)
    fx.wheel(0.0, 1.0) # back to the top: the box shows, after a scroll
    fx.renderer.render_frame(fx.app)
    box = fx.app.find("obox").not_nil!
    bar = fx.app.find("obar").not_nil!
    vb = box.viewport_bounds
    bar.viewport_bounds.right.should be > vb.right + 100.0 # instrument: the bar overflows the box
    inside = fx.app.root.not_nil!.hit_test(CrymbleUI::Vec2.new(vb.x + 50.0, vb.y + 8.0))
    inside.should be bar # instrument: the shown part of the bar is the bar's
    cut = fx.app.root.not_nil!.hit_test(CrymbleUI::Vec2.new(vb.right + 50.0, vb.y + 8.0))
    cut.should be box.parent
  end

  # RED on main: a ScrollView's content does not clip a child to its parent - the bar's ink shows 50 px past its box,
  # its visible_bounds is its whole rect, and the box's clip_for it is nil (the drop highlight over it, which reads
  # visible_bounds, covers the cut part too)
  it "an overflowing child is cut at its parent's edge: no ink past it, visible_bounds and clip_for cut by it" do
    fx = Svd.build(extra: svd_overflow_extra)
    box = fx.app.find("obox").not_nil!
    bar = fx.app.find("obar").not_nil!
    vb = box.viewport_bounds
    svd_window_pixel(fx, vb.x + 50.0, vb.y + 8.0).should eq Svd.shade(99) # instrument: the bar painted where it shows
    svd_window_pixel(fx, vb.right + 50.0, vb.y + 8.0).should_not eq Svd.shade(99)
    bar.visible_bounds.should eq vb
    box.clip_for(bar).should eq vb
  end

  # RED on main: the field's layer_clip is nil on ScrollView content (no clip), so it scrolls its caret against its
  # full width - the caret ends past the box that cuts it
  it "a text field its parent cuts on the right keeps its caret in the part that shows, in scrolled content" do
    extra = Svd::Extra.new do |_|
      Svd::OverflowBox.new(100.0, 30.0, id: "fbox").tap(&.add_child(CrymbleUI::TextInput.new(value: "", id: "field")))
    end
    fx = Svd.build(extra: extra)
    fx.wheel(0.0, -1.0) # scrolled content, and back: the field shows whole for the click
    fx.renderer.render_frame(fx.app)
    fx.wheel(0.0, 1.0)
    fx.renderer.render_frame(fx.app)
    field = fx.app.find("field").not_nil!.as(CrymbleUI::TextInput)
    box = fx.app.find("fbox").not_nil!
    field.bounds.width.should be > box.bounds.width # instrument: the box cuts the field
    click_at(fx.app, box.viewport_bounds.x + 20.0, box.viewport_bounds.y + 15.0) # on the part that shows
    type_text("the quick brown fox jumps over")
    fx.renderer.settle_rendering(fx.app)
    caret = field.caret_rect.not_nil!
    (field.absolute_bounds.x + caret.x).should be > box.absolute_bounds.x # instrument: a caret drawn in the field
    (field.absolute_bounds.x + caret.x).should be <= box.absolute_bounds.right
  end

  # GUARD (a viewport's clip is its owner's, not the field's): a field the VIEWPORT cuts does not scroll its text into
  # the viewport - its own scroll stays 0 while all the text fits its width. Keeping the caret in view is the host's:
  # the keystroke reveals the caret in the view (FocusManager#reveal_keyboard_point), so the view scrolls and the field
  # does not. The field is more than twice the viewport's width and the caret lands in its middle.
  it "a text field the viewport cuts does not keep its caret inside the viewport - the view does (guard)" do
    extra = Svd::Extra.new { |_| CrymbleUI::TextInput.new(value: "", width: 1200.0, id: "wide") }
    fx = Svd.build(Svd::Shape::Grid, extra: extra)
    field = fx.app.find("wide").not_nil!.as(CrymbleUI::TextInput)
    viewport = fx.layer.bounds
    field.viewport_bounds.right.should be > viewport.right # instrument: the viewport cuts the field
    click_at(fx.app, field.viewport_bounds.x + 10.0, field.viewport_bounds.y + 5.0)
    type_text("x" * 60)
    fx.renderer.settle_rendering(fx.app)
    caret = field.caret_rect.not_nil!
    (caret.x > viewport.width && caret.x < field.bounds.width - viewport.width).should be_true # instrument: mid-field
    at = field.viewport_bounds.x + caret.x
    (at >= viewport.x && at < viewport.right).should be_true # the view shows the caret
    caret.right.should be < field.bounds.width                # instrument: ...which lies inside the field's width
    field.layer_clip.not_nil!.contains?(field.absolute_bounds).should be_true # no parent cuts it (the viewport's clip is its owner's)
    field.effective_scroll_offset.x.should eq 0.0
  end
end

describe "a ScrollView's content layer: content and geometry changes" do
  it "a card growing above the viewport moves what follows it, with no scroll: pixels = a fresh render" do
    fx = Svd.build
    3.times { fx.wheel(0.0, -1.0); fx.renderer.render_frame(fx.app) }
    offset = fx.sv.scroll_offset
    fx.cards[0].viewport_bounds.bottom.should be < fx.layer.bounds.y # instrument: card 0 is above the viewport
    ledger = Svd.frame(fx) { fx.cards[0].h = 84.0 }
    fx.sv.scroll_offset.should eq offset # instrument: no scroll
    ledger["swallowed"].should eq 0
    Svd.fresh_diff(fx, Svd::Tweak.new { |c| c[0].h = 84.0 }).should eq 0
  end

  it "zoom: pixels = a fresh render at the new zoom" do
    begin
      fx = Svd.build(extra: Svd::Extra.new { |_| CrymbleUI::Text.new("zoomed label", id: "label") })
      2.times { fx.wheel(0.0, -1.0); fx.renderer.render_frame(fx.app) }
      CrymbleUI::FontSizing.zoom_in
      ledger = Svd.frame(fx) { }
      ledger["swallowed"].should eq 0
      fx.renderer.settle_rendering(fx.app)
      Svd.fresh_diff(fx).should eq 0
      ensure
      CrymbleUI::FontSizing.reset_zoom
    end
  end

  # The buffer is reallocated (the viewport outgrew it): whole damage
  it "a resize past the buffer reallocates it: whole damage, pixels = a fresh render at the new size" do
    fx = Svd.build
    2.times { fx.wheel(0.0, -1.0); fx.renderer.render_frame(fx.app) }
    was = fx.backend
    ledger = Svd.frame(fx) { fx.renderer.resize(800, 700) }
    fx.renderer.settle_rendering(fx.app)
    fx.backend.should_not be was # instrument: a new buffer
    (fx.backend.height > was.height).should be_true
    ledger["swallowed"].should eq 0
    Svd.fresh_diff(fx).should eq 0
    ledger["moves"].should eq 0
  end

  it "a wheel step and a rebuild in one frame: pixels = a fresh render" do
    app, renderer = Svd.dsl
    2.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(60.0, 60.0)); renderer.render_frame(app) }
    old_sv = app.sv
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(60.0, 60.0))
    app.lit = 9
    app.request_rebuild
    renderer.render_frame(app)
    renderer.settle_rendering(app)
    app.sv.should_not be old_sv # instrument: rebuilt (new instances)
    app.sv.scroll_offset.y.should eq 60.0 # instrument: the scroll survived the rebuild
    _, fresh = Svd.dsl(app.sv.scroll_offset, lit: 9, pointer: CrymbleUI::Vec2.new(60.0, 60.0)) # the wheels' point: hovered
    Svd.window_diff(renderer, fresh).should eq 0
  end

  # A change in the buffer's margin (painted while it does not show), a recenter that keeps it, and the in-buffer steps that bring it into view.
  it "an off-viewport change inside the buffer, then a recenter, then in-buffer steps onto it" do
    fx = Svd.build
    lit = Svd::Tweak.new { |c| c[7].lit = true }
    card = fx.cards[7]
    viewport = fx.layer.bounds
    card.viewport_bounds.y.should be > viewport.bottom # instrument: below the viewport...
    (card.viewport_bounds.y - viewport.y).should be < fx.backend.height + fx.layer.buffer_origin.y # ...in the buffer
    Svd.frame(fx) { card.lit = true }
    Svd.fresh_diff(fx, lit).should eq 0
    # Up and down: the recenter going down carries the margin
    _, moved = Svd.until_recenter(fx, 0.0, -1.0)
    moved.y.should_not eq 0.0 # instrument: recentred
    Svd.fresh_diff(fx, lit).should eq 0
    shown = false
    20.times do
      origin = fx.layer.buffer_origin
      fx.wheel(0.0, 1.0)
      fx.renderer.render_frame(fx.app)
      Svd.fresh_diff(fx, lit).should eq 0
      if fx.layer.buffer_origin == origin && Svd.shown(fx).includes?(card)
        shown = true
        break
      end
    end
    shown.should be_true # instrument: an in-buffer step brought the lit card into view
  end
end

describe "a ScrollView's content layer: hosts" do
  # Was red on the texture path (since removed): no move
  it "a ScrollView in a WindowPanel: an in-buffer step and a recenter, pixels = a fresh render" do
    fx = Svd.build(host: Svd::Host::Panel)
    fx.layer.owner_widget.should be fx.sv # instrument
    fx.wheel(0.0, -1.0)
    fx.renderer.render_frame(fx.app)
    Svd.fresh_diff(fx).should eq 0
    ledger, moved = Svd.until_recenter(fx, 0.0, -1.0)
    moved.y.should_not eq 0.0
    Svd.fresh_diff(fx).should eq 0
    ledger["moves"].should eq 1
  end

  it "a ScrollView holding a LayerBox: the box's layer follows the scroll, pixels = a fresh render" do
    extra = Svd::Extra.new do |_|
      CrymbleUI::LayerBox.new(10.0, 10.0, 200.0, 40.0, id: "lbox").tap(&.add_child(Svd::Card.new(180.0, 77, id: "boxed", height: 30.0)))
    end
    fx = Svd.build(extra: extra)
    boxed = fx.app.find("boxed").not_nil!
    boxed.painting_layer.should be fx.app.find("lbox").not_nil!.layer # instrument: its own layer
    fx.wheel(0.0, -1.0)
    fx.renderer.render_frame(fx.app)
    Svd.fresh_diff(fx).should eq 0
    _, moved = Svd.until_recenter(fx, 0.0, -1.0)
    moved.y.should_not eq 0.0
    Svd.fresh_diff(fx).should eq 0
    3.times { fx.wheel(0.0, 1.0); fx.renderer.render_frame(fx.app) } # back up: the box shows again
    Svd.fresh_diff(fx).should eq 0
  end

  # The combo dropdown's ScrollView is a plain one (not a VirtualMatrix's chrome view): its content layer is in arc 2a.
  it "the combo dropdown's ScrollView, wheeled: pixels = a fresh render" do
    app, renderer, popup, sv = Svd.dropdown
    sv.hands_wheel_on?.should be_false # instrument: a plain ScrollView
    layer = sv.content_layer.not_nil!
    at = layer.bounds
    point = CrymbleUI::Vec2.new(at.x + 20.0, at.y + 20.0)
    moved = false
    12.times do
      origin = layer.buffer_origin
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), point)
      renderer.render_frame(app)
      moved ||= layer.buffer_origin != origin
    end
    sv.scroll_offset.y.should be > 0.0 # instrument: wheeled
    moved.should be_true # instrument: it recentred on the way
    # the fresh dropdown: settled at the top, then wheeled to the offset in ONE step - the user's scroll, as the list
    # under test was scrolled
    fresh_app, fresh, _, fresh_sv = Svd.dropdown
    fresh_app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -sv.scroll_offset.y / CrymbleUI::ScrollView::SCROLL_WHEEL_SPEED), point)
    fresh.settle_rendering(fresh_app)
    fresh_sv.scroll_offset.should eq sv.scroll_offset
    Svd.window_diff(renderer, fresh).should eq 0
  end
end
