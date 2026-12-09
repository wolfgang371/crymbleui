require "../spec_helper"
require "../support/scroll_damage_support"

# GUARDS for the scroll-only gate (arc 2a CODE 4): green on main, and they must stay green once a wheel step inside the
# buffer runs no pass - a skip that is wrong turns them red. Each puts ONE frame holding an in-buffer wheel step AND a
# change, and checks the window's pixels against a fresh render of the end state.

# One in-buffer wheel step at `at` plus `change`, in one frame; asserts the step stayed inside the buffer
private def svg_step_with(fx : Svd::Fixture, at : CrymbleUI::Vec2 = fx.inside, &change) : Nil
  origin = fx.layer.buffer_origin
  offset = fx.sv.scroll_offset
  fx.wheel(0.0, -1.0, at)
  yield
  fx.renderer.render_frame(fx.app)
  fx.sv.scroll_offset.should_not eq offset # instrument: it scrolled...
  fx.layer.buffer_origin.should eq origin  # ...inside the buffer
end

describe "a ScrollView's content layer: a wheel step and a change in one frame (guards)" do
  # GUARD. The frame after a wheel step derives the hover at the pointer (App#follow_pointer_hover: the layer shows
  # another scroll), so this is a gate guard: the card under the resting pointer changes with the scroll and must show
  # its hover.
  it "the pointer resting over the cards: the hover follows the wheel" do
    fx = Svd.build
    CrymbleUI::Widget.app = fx.app # as WindowRenderer#start does
    card = fx.cards[3]
    vb = card.viewport_bounds
    at = CrymbleUI::Vec2.new(vb.x + 20.0, vb.bottom - 5.0) # near its bottom: a 20 px step moves the next card under it
    fx.renderer.mouse_move(at.x, at.y)
    fx.renderer.render_frame(fx.app)
    before = fx.app.hovered_widget
    before.should be card # instrument: the pointer rests on card 3
    svg_step_with(fx, at) { } # the wheel turns where the pointer rests
    after = fx.app.hovered_widget.not_nil!
    after.id.should_not eq before.not_nil!.id # instrument: the hovered card's id differs before and after
    after.as(Svd::Card).hot.should be_true
    card.hot.should be_false
    fx.renderer.backend.get_pixel(at.x.to_i, at.y.to_i).should eq Svd::HOT # the new one shows its hover colour
    fresh = fx.fresh
    CrymbleUI::Widget.app = fresh.app
    fresh.renderer.mouse_move(at.x, at.y)
    fresh.renderer.settle_rendering(fresh.app)
    fresh.app.hovered_widget.not_nil!.id.should eq after.id # instrument: the same card hovered in the fresh render
    Svd.window_diff(fx.renderer, fresh.renderer).should eq 0
  end

  it "a card lit in the frame of the step" do
    fx = Svd.build
    svg_step_with(fx) { fx.cards[2].lit = true }
    Svd.shown(fx).includes?(fx.cards[2]).should be_true # instrument: it shows
    Svd.fresh_diff(fx, Svd::Tweak.new { |c| c[2].lit = true }).should eq 0
  end

  it "a caret flash in the frame of the step" do
    extra = Svd::Extra.new do |_|
      CrymbleUI::VStack.new.tap do |v|
        v.add_child(Svd::Card.new(300.0, 98, id: "spacer", height: 60.0))
        v.add_child(CrymbleUI::TextInput.new(value: "hello", id: "field"))
      end
    end
    fx = Svd.build(extra: extra)
    field = fx.app.find("field").not_nil!.as(CrymbleUI::TextInput)
    field.request_focus
    fx.renderer.settle_rendering(fx.app)
    field.effectively_focused?.should be_true # instrument: the caret blinks
    shown = field.cursor_visible
    svg_step_with(fx) { CrymbleUI::Clock.advance(CrymbleUI::TextInput::CURSOR_BLINK_INTERVAL); CrymbleUI::Widget.scheduler.run_expired_timers }
    field.cursor_visible.should_not eq shown # instrument: the caret toggled in that frame
    field.viewport_bounds.intersects(fx.layer.bounds).should be_true # instrument: the field shows
    fresh = fx.fresh
    fresh_field = fresh.app.find("field").not_nil!.as(CrymbleUI::TextInput)
    fresh_field.request_focus
    fresh.renderer.settle_rendering(fresh.app)
    fresh_field.cursor_visible = field.cursor_visible
    fresh.renderer.settle_rendering(fresh.app)
    Svd.window_diff(fx.renderer, fresh.renderer).should eq 0
  end

  it "a LayerBox's child inside the content, changed in the frame of the step" do
    extra = Svd::Extra.new do |_|
      CrymbleUI::LayerBox.new(10.0, 10.0, 200.0, 70.0, id: "lbox").tap(&.add_child(Svd::Card.new(180.0, 77, id: "boxed", height: 60.0)))
    end
    fx = Svd.build(extra: extra)
    boxed = fx.app.find("boxed").not_nil!.as(Svd::Card)
    boxed.painting_layer.should be fx.app.find("lbox").not_nil!.layer # instrument: on the box's own layer
    svg_step_with(fx) { boxed.lit = true }
    fresh = fx.fresh
    fresh.app.find("boxed").not_nil!.as(Svd::Card).lit = true
    fresh.renderer.settle_rendering(fresh.app)
    Svd.window_diff(fx.renderer, fresh.renderer).should eq 0
  end

  it "a rebuild in the frame of the step (new instances, the scroll carried)" do
    app, renderer = Svd.dsl
    point = CrymbleUI::Vec2.new(60.0, 60.0)
    old_sv = app.sv
    origin = app.sv.content_layer.not_nil!.buffer_origin
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), point)
    app.lit = 3
    app.request_rebuild
    renderer.render_frame(app)
    app.sv.should_not be old_sv # instrument: rebuilt
    app.sv.scroll_offset.y.should eq 20.0 # instrument: the step survived the rebuild...
    app.sv.content_layer.not_nil!.buffer_origin.should eq origin # ...inside the buffer
    _, fresh = Svd.dsl(app.sv.scroll_offset, lit: 3, pointer: point) # the wheel reported its point: the card there is hovered
    Svd.window_diff(renderer, fresh).should eq 0
  end

  # GUARD. The dropdown re-hit-tests after the wheel as any ScrollView does: the item under the resting pointer
  # changes, and the new one shows its hover highlight
  it "a combo item's highlight following the wheel" do
    app, renderer, popup, sv = Svd.dropdown
    CrymbleUI::Widget.app = app # as WindowRenderer#start does
    layer = sv.content_layer.not_nil!
    item = popup.item_widgets[3]
    vb = item.viewport_bounds
    at = CrymbleUI::Vec2.new(vb.x + 20.0, vb.bottom - 3.0)
    renderer.mouse_move(at.x, at.y)
    renderer.render_frame(app)
    before = app.hovered_widget
    before.should be item # instrument: the pointer rests on item 3
    origin = layer.buffer_origin
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), at)
    renderer.render_frame(app)
    layer.buffer_origin.should eq origin # instrument: inside the buffer
    after = app.hovered_widget.not_nil!
    after.should_not be item # instrument: the hover followed the wheel
    after.as(CrymbleUI::ComboBoxItem).hovered.should be_true
    item.hovered.should be_false
    fresh_app, fresh, _, _ = Svd.dropdown
    CrymbleUI::Widget.app = fresh_app
    fresh_app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), at)
    fresh.settle_rendering(fresh_app)
    fresh.mouse_move(at.x, at.y)
    fresh.settle_rendering(fresh_app)
    fresh_app.hovered_widget.as(CrymbleUI::ComboBoxItem).hovered.should be_true # instrument: hovered in the fresh render
    Svd.window_diff(renderer, fresh).should eq 0
  end
end
