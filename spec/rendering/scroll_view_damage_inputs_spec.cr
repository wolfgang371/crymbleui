require "../spec_helper"
require "../support/scroll_damage_support"
require "../../src/widgets/combo_box"

# A SCROLLVIEW'S CONTENT RECENTRED BY EVERY INPUT, not only the wheel: a thumb drag, an arrow click, a track click,
# a focus that scrolls a widget into view, and the scroll_offset setter. Each moves the buffer through the same
# recenter (one GpuWork move once the content layer repaints damage), checked against a fresh render's pixels - the
# layout_count examples elsewhere check no pixels. Then the frame wake, and the two census cases arc 2a T1 left to
# re-check here.
#
# Was RED on main where marked: the recenter did not move the buffer (moves 0, the blit-shift of the texture path,
# since removed). The pixels are checked first and were green on main.

# Runs `input`, then frames until the content buffer recentres (at most `frames`); the ledger of the frame that did
private def svi_recenter(fx : Svd::Fixture, frames : Int32 = 1, &input : ->) : Hash(String, Int64)
  was = fx.layer.buffer_origin
  offset = fx.sv.scroll_offset
  ledger = Svd.frame(fx) { input.call }
  fx.sv.scroll_offset.should_not eq(offset) # instrument: the input scrolled
  (frames - 1).times do
    break unless fx.layer.buffer_origin == was
    ledger = Svd.frame(fx) { }
  end
  fx.layer.buffer_origin.should_not eq(was) # instrument: it recentred (buffer_origin moved)
  ledger
end

# The vertical scrollbar's column, in window space
private def svi_bar_x(fx : Svd::Fixture) : Float64
  fx.sv.absolute_bounds.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0
end

describe "a ScrollView's content layer: a recenter driven by each non-wheel input" do
  # RED on main: no move
  it "a thumb drag: pixels = a fresh render, one move" do
    fx = Svd.build
    x = svi_bar_x(fx)
    y = fx.sv.absolute_bounds.y + CrymbleUI::ScrollView::ARROW_SIZE + 10.0 # on the thumb, at the top
    ledger = svi_recenter(fx) do
      fx.renderer.mouse_down(x, y)
      fx.renderer.mouse_move(x, y + 20.0)
      fx.renderer.mouse_up(x, y + 20.0)
    end
    ledger["swallowed"].should eq 0
    Svd.fresh_diff(fx).should eq 0 # green on main
    ledger["moves"].should eq 1
  end

  # RED on main: no move. One click scrolls a line (20 px); the clicks go on until the buffer recentres.
  it "arrow clicks: pixels = a fresh render at every click, one move on the recentring one" do
    fx = Svd.build
    x = svi_bar_x(fx)
    y = fx.sv.absolute_bounds.bottom - CrymbleUI::ScrollView::ARROW_SIZE / 2.0 # the down arrow
    ledger = nil
    12.times do
      was = fx.layer.buffer_origin
      step = Svd.frame(fx) { click_at(fx.app, x, y) }
      Svd.fresh_diff(fx).should eq 0 # green on main
      unless fx.layer.buffer_origin == was
        ledger = step
        break
      end
    end
    ledger = ledger.not_nil! # instrument: an arrow click recentred
    fx.sv.scroll_offset.y.should be > 0.0
    ledger["moves"].should eq 1
  end

  # RED on main: no move. A page (the viewport's height) is less than the buffer: the overlap is kept.
  it "a track click below the thumb: pixels = a fresh render, one move" do
    fx = Svd.build
    x = svi_bar_x(fx)
    y = fx.sv.absolute_bounds.y + 200.0 # the track, below the thumb
    ledger = svi_recenter(fx) { click_at(fx.app, x, y) }
    fx.sv.scroll_offset.y.should be < fx.backend.height.to_f # instrument: less than the buffer
    Svd.fresh_diff(fx).should eq 0 # green on main
    ledger["moves"].should eq 1
  end

  # RED on main: no move. Focus scrolls the button at the top of the column into view from 300 px down.
  it "a focus that scrolls its widget into view: pixels = a fresh render, one move" do
    extra = Svd::Extra.new { |_| CrymbleUI::Button.new("focus me", id: "target") { } }
    fx = Svd.build(offset: CrymbleUI::Vec2.new(0.0, 300.0), extra: extra)
    fx.sv.scroll_offset.y.should eq 300.0 # instrument: the button is above the viewport
    button = fx.app.find("target").not_nil!
    fm = CrymbleUI::Widget.focus_manager?.not_nil!
    ledger = svi_recenter(fx) { fm.focus(button) }
    fx.sv.scroll_offset.y.should eq 0.0 # instrument: scrolled to it
    fresh = fx.fresh
    fm.focus(fresh.app.find("target").not_nil!, reveal: false) # the same focus ring
    fresh.renderer.settle_rendering(fresh.app)
    Svd.window_diff(fx.renderer, fresh.renderer).should eq 0 # green on main
    ledger["moves"].should eq 1
  end

  # The public setter on a plain view: a scroll write like the user's - the same recenter as the wheel's
  it "scroll_offset= on a plain ScrollView: pixels = a fresh render, one move" do
    fx = Svd.build
    fx.sv.hands_wheel_on?.should be_false # instrument: not a grid's chrome view
    ledger = svi_recenter(fx) { fx.sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 300.0) }
    Svd.fresh_diff(fx).should eq 0
    ledger["moves"].should eq 1
  end
end

describe "a ScrollView's content layer: the frame wake" do
  # GUARD (green on main, must stay green once the wheel step runs no pass): the scroll still moves the frame trigger
  # (scroll_rev is summed into frame_aggregate_rev), so the loop renders and the composite resamples; an idle frame
  # does not
  it "a wheel step moves Layer.frame_aggregate_rev, a frame with no input does not (guard)" do
    fx = Svd.build
    root = fx.app.root.not_nil!
    idle = CrymbleUI::Layer.frame_aggregate_rev(root)
    fx.renderer.render_frame_if_needed(fx.app).should be_false # instrument: settled
    CrymbleUI::Layer.frame_aggregate_rev(root).should eq idle
    fx.wheel(0.0, -1.0)
    CrymbleUI::Layer.frame_aggregate_rev(root).should_not eq idle
    fx.renderer.render_frame_if_needed(fx.app).should be_true
    Svd.fresh_diff(fx).should eq 0 # the frame showed the scroll
    fx.renderer.render_frame_if_needed(fx.app).should be_false
  end
end

# The census of arc 2a T1 (backlog, "Arc 2a - T1 overflow census"): two overflows to re-check once the clip reaches
# ScrollView content
describe "a ScrollView's content layer: the census re-checks" do
  # GUARD (green on main): layer_owning_cell's cells hold a narrow ScrollView of an HStack [Button, TextInput]; the
  # field (default width) overflows the HStack by ~130 px. A vertical view lays its content out at the viewport's
  # width, so the HStack ends where the viewport does: the cut at the HStack hides nothing the viewport showed - the
  # cell looks the same once clipped. Only the field's caret changes: it is kept in the part that shows.
  it "layer_owning_cell's field in a narrow cell: its HStack ends at the viewport's edge, so the clip hides nothing (guard)" do
    sv = CrymbleUI::ScrollView.new(max_height: 14.0, max_width: 60.0, id: "cell_sv")
    hstack = CrymbleUI::HStack.new(spacing: 2.0, id: "cell_row")
    hstack.add_child(CrymbleUI::Button.new("b", id: "cell_b", padding: 2.0) { })
    field = CrymbleUI::TextInput.new(value: "t", id: "cell_t")
    hstack.add_child(field)
    sv.set_content(hstack)
    window = CrymbleUI::Window.new("Cell", 200, 100)
    window.add_child(CrymbleUI::VStack.new.tap(&.add_child(sv)))
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(200, 100)
    renderer.settle_rendering(app)
    viewport = sv.content_layer.not_nil!.bounds
    (field.viewport_bounds.right - hstack.viewport_bounds.right).should be > 20.0 # instrument: the census overflow
    hstack.viewport_bounds.right.should be >= viewport.right
  end

  # GUARD (green on main): combo_box_rebuild_rewire's open list, rebuilt. The census saw, during the rebuild frame's
  # pass, a ComboBoxItem at x 0 under its list at x 12 (y 90: the second row). Measured: it is an item that LEAVES in
  # that frame - after it, item_widgets still names it but it has no parent (a detached entry the list keeps); the
  # three listed items lie inside the list, and the rebuild frame's pixels are the settled frame's. Once the clip
  # reaches ScrollView content its left 12 px would be cut for that one pass - nothing a user sees either way: no
  # pixel defect, so a guard (the detached entry in item_widgets is reported, not tested here).
  it "combo_box_rebuild_rewire's item: the rebuild frame shows the settled list, every listed item inside it (guard)" do
    app = Svd::RebuildComboApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.render_frame(app)
    combo = app.find("combo").as(CrymbleUI::ComboBox)
    combo.on_key_down(SF::Keyboard::Key::Enter, false, false)
    renderer.render_frame(app)
    open = renderer.backend.capture_region_pixels(0, 0, 400, 300)
    app.rebuild
    renderer.render_frame(app)
    rebuilt = renderer.backend.capture_region_pixels(0, 0, 400, 300)
    popup = app.find("combo").as(CrymbleUI::ComboBox).current_popup.not_nil! # instrument: the list moved to the rebuilt box
    renderer.settle_rendering(app)
    settled = renderer.backend.capture_region_pixels(0, 0, 400, 300)
    rebuilt.zip(settled).count { |(x, y)| x != y }.should eq 0
    open.zip(settled).count { |(x, y)| x != y }.should eq 0
    listed = popup.item_widgets.select(&.parent)
    listed.size.should eq 4 # instrument: the three items and the (custom...) row are in the list
    listed.each do |item|
      list = item.parent.not_nil!.absolute_bounds
      b = item.absolute_bounds
      (b.x >= list.x - 0.5 && b.right <= list.right + 0.5).should be_true, "item #{item.path_id} #{b} outside its list #{list}"
    end
  end
end
