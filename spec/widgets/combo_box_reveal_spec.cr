require "../spec_helper"
require "../support/band_damage_support"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"

# An open dropdown's scroll changes only by the user's scroll or a new reveal request (the open, typing, Up / Down) -
# never by a layout. A layout reaches the open popup whenever the window lays out (a layer owner never skips, and the
# Window lays its overlays out on every layout), so an unrelated rebuild, a resize, a zoom or a theme switch must keep
# what the user scrolled to. With no user scroll since the last request, the request stands: those keep the highlight
# in view. What is asserted is what the user sees - where the rows sit in the window, the list's pixels; internals
# appear only as `instrument:` lines.

# A DSL app (new instances on every build): a combo of 40 rows sharing the prefix "Item", and a status text beside it,
# outside the list's rect
class ComboRevealApp < CrymbleUI::App
  property status = "idle"
  property selected = 0
  property? allow_custom = false
  property? multi = false

  ITEMS = (0...40).map { |i| "Item #{i}" }

  def build : CrymbleUI::Widget
    w = CrymbleUI::Window.new("Reveal", 400, 300, id: "window")
    row = CrymbleUI::HStack.new(id: "row")
    combo = if multi?
              CrymbleUI::MultiComboBox.new(items: ITEMS, selected: Set{0}, width: 160.0, id: "combo") { |_s| }
            else
              CrymbleUI::ComboBox.new(items: ITEMS, selected: @selected, width: 160.0, id: "combo", allow_custom: allow_custom?) { |_i, _v| }
            end
    row.add_child(combo)
    row.add_child(CrymbleUI::Text.new(@status, id: "status"))
    w.add_child(row)
    w
  end
end

private def cr_popup(app : ComboRevealApp) : CrymbleUI::ComboBoxPopup
  case combo = app.find("combo")
  when CrymbleUI::ComboBox      then combo.current_popup.not_nil!
  when CrymbleUI::MultiComboBox then combo.current_popup.not_nil!
  else                               raise "no combo"
  end
end

private def cr_open?(app : ComboRevealApp) : Bool
  case combo = app.find("combo")
  when CrymbleUI::ComboBox      then combo.popup_open?
  when CrymbleUI::MultiComboBox then combo.popup_open?
  else                               false
  end
end

# The app built, settled, its combo opened by a click and settled. The clock is held, so the highlight's flash keeps
# its first phase in every app of the example; the app is the widgets' app, as in production (the latest one opened).
private def cr_open(selected = 0, allow_custom = false, multi = false) : {ComboRevealApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::ComboBoxPopup, CrymbleUI::ScrollView}
  app = ComboRevealApp.new
  app.selected = selected
  app.allow_custom = allow_custom
  app.multi = multi
  CrymbleUI::Widget.app = app # as WindowRenderer#start does: the widgets reach their app through it
  r = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app.build_tree
  r.settle_rendering(app)
  click_on(app, app.find("combo").not_nil!)
  r.settle_rendering(app)
  cr_open?(app).should be_true # instrument: the click opened it
  popup = cr_popup(app)
  sv = popup.children.compact_map(&.as?(CrymbleUI::ScrollView)).first
  {app, r, popup, sv}
end

# A point over the list's rows (left of its scrollbar), the pointer moved there
private def cr_rest(app : ComboRevealApp, sv : CrymbleUI::ScrollView) : CrymbleUI::Vec2
  vb = sv.viewport_bounds
  at = CrymbleUI::Vec2.new(vb.x + 40.0, vb.y + 70.0)
  app.handle_mouse_move(at)
  at
end

private def cr_wheel(app : ComboRevealApp, r : CrymbleUI::Testing::TestRenderer, at : CrymbleUI::Vec2, notches : Int32, down = true)
  notches.times do
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, down ? -1.0 : 1.0), at)
    r.render_frame(app)
  end
  r.settle_rendering(app)
end

# The scroll the list SHOWS: how far its first row sits above the list's top edge, in the window
private def cr_shown(popup : CrymbleUI::ComboBoxPopup, sv : CrymbleUI::ScrollView) : Float64
  sv.viewport_bounds.y - popup.item_widgets.first.viewport_bounds.y
end

# Whether the row lies wholly inside the list's rect, in the window
private def cr_shows?(sv : CrymbleUI::ScrollView, item : CrymbleUI::Widget) : Bool
  list = sv.viewport_bounds
  ib = item.viewport_bounds
  ib.y >= list.y && ib.bottom <= list.bottom
end

# The list's pixels in the window (the popup's ScrollView: rows and scrollbar)
private def cr_pixels(r : CrymbleUI::Testing::TestRenderer, sv : CrymbleUI::ScrollView) : Array(UInt32)
  vb = sv.viewport_bounds
  r.backend.capture_region_pixels(vb.x.to_i, vb.y.to_i, vb.width.to_i, vb.height.to_i)
end

# One pixel of a row's background, right of its label
private def cr_row_pixel(r : CrymbleUI::Testing::TestRenderer, item : CrymbleUI::Widget) : UInt32
  ib = item.viewport_bounds
  r.backend.capture_region_pixels((ib.right - 4.0).to_i, ib.center.y.to_i, 1, 1).first
end

private def cr_rebuild(app : ComboRevealApp, r : CrymbleUI::Testing::TestRenderer, status = "a longer status line")
  app.status = status
  app.request_rebuild
  r.settle_rendering(app)
end

private def cr_zoom(app : ComboRevealApp, r : CrymbleUI::Testing::TestRenderer)
  CrymbleUI::FontSizing.zoom_in
  app.root.try(&.mark_needs_layout) # as the SFML renderer does after a zoom
  app.rebuild
  r.settle_rendering(app)
end

# The popup is still open and the same one: the rebuild kept it, and what follows is about its scroll
private def cr_same_open!(app : ComboRevealApp, popup : CrymbleUI::ComboBoxPopup)
  (cr_open?(app) && cr_popup(app).same?(popup)).should be_true # instrument: same popup, open
end

# A rebuild after a user's scroll: the list shows what it showed, pixel for pixel
private def cr_keeps_through_rebuild!(app, r, popup, sv)
  shown = cr_shown(popup, sv)
  before = cr_pixels(r, sv)
  cr_rebuild(app, r)
  cr_same_open!(app, popup)
  cr_shown(popup, sv).should eq shown
  cr_pixels(r, sv).should eq before
end

private def cr_thumb(sv : CrymbleUI::ScrollView) : CrymbleUI::Vec2
  vb = sv.viewport_bounds
  CrymbleUI::Vec2.new(vb.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, vb.y + sv.vbd_vertical_thumb_center_y)
end

describe "an open dropdown keeps the user's scroll" do
  it "an open dropdown wheeled keeps its scroll through an unrelated rebuild" do
    app, r, popup, sv = cr_open
    at = cr_rest(app, sv)
    cr_wheel(app, r, at, 3)
    cr_shown(popup, sv).should eq 60.0 # instrument: three notches
    top = popup.item_widgets.find! { |i| i.viewport_bounds.bottom > sv.viewport_bounds.y }
    top_y = top.viewport_bounds.y
    before = cr_pixels(r, sv)
    flash = popup.item_widgets[popup.highlighted_index].focus_highlighted?

    cr_rebuild(app, r)

    cr_same_open!(app, popup)
    popup.@last_constraints.should eq CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(400.0, 300.0)) # instrument: the window's overlay pass laid the popup out
    top.viewport_bounds.y.should eq top_y
    cr_shown(popup, sv).should eq 60.0
    cr_pixels(r, sv).should eq before

    # a fresh dropdown, wheeled to the same offset under the same pointer, shows the same list
    fresh_app, fresh, fresh_popup, fresh_sv = cr_open
    fresh_at = cr_rest(fresh_app, fresh_sv)
    fresh_at.should eq at # instrument: the same pointer
    fresh_app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -60.0 / CrymbleUI::ScrollView::SCROLL_WHEEL_SPEED), fresh_at)
    fresh.settle_rendering(fresh_app)
    fresh_sv.scroll_offset.y.should eq 60.0 # instrument: the fresh list is wheeled to 60
    fresh_popup.item_widgets[fresh_popup.highlighted_index].focus_highlighted?.should eq flash # instrument: one flash phase
    cr_pixels(fresh, fresh_sv).should eq before
  end

  describe "each gesture, then an unrelated rebuild" do
    it "the wheel over the scrollbar" do
      app, r, popup, sv = cr_open
      cr_rest(app, sv)
      bar = CrymbleUI::Vec2.new(sv.viewport_bounds.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, sv.viewport_bounds.center.y)
      cr_wheel(app, r, bar, 3)
      cr_shown(popup, sv).should eq 60.0 # instrument: the bar took the wheel
      cr_keeps_through_rebuild!(app, r, popup, sv)
    end

    it "the thumb pressed, dragged and released" do
      app, r, popup, sv = cr_open
      press = cr_thumb(sv)
      app.handle_mouse_down(press)
      r.render_frame(app)
      app.handle_mouse_move(CrymbleUI::Vec2.new(press.x, press.y + 30.0))
      r.render_frame(app)
      app.handle_mouse_up(CrymbleUI::Vec2.new(press.x, press.y + 30.0))
      r.settle_rendering(app)
      cr_shown(popup, sv).should be > 0.0 # instrument: the drag scrolled
      cr_keeps_through_rebuild!(app, r, popup, sv)
    end

    it "an arrow button clicked" do
      app, r, popup, sv = cr_open
      vb = sv.viewport_bounds
      click_at(app, CrymbleUI::Vec2.new(vb.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, vb.bottom - CrymbleUI::ScrollView::ARROW_SIZE / 2.0))
      r.settle_rendering(app)
      cr_shown(popup, sv).should eq CrymbleUI::ScrollView::LINE_SCROLL_AMOUNT # instrument: one line down
      cr_keeps_through_rebuild!(app, r, popup, sv)
    end

    it "the track clicked below the thumb" do
      app, r, popup, sv = cr_open
      vb = sv.viewport_bounds
      thumb = cr_thumb(sv)
      below = CrymbleUI::Vec2.new(thumb.x, (thumb.y + vb.bottom - CrymbleUI::ScrollView::ARROW_SIZE) / 2.0 + 20.0)
      click_at(app, below)
      r.settle_rendering(app)
      cr_shown(popup, sv).should be > CrymbleUI::ScrollView::LINE_SCROLL_AMOUNT # instrument: a page down
      cr_keeps_through_rebuild!(app, r, popup, sv)
    end

    # GUARD (the move writes the press's offset plus the drag, so a serve between press and move is overwritten):
    # a rebuild between the press and the first move - the list follows the thumb from where it was pressed
    it "the thumb pressed, a rebuild, then dragged" do
      app, r, popup, sv = cr_open
      press = cr_thumb(sv)
      to = CrymbleUI::Vec2.new(press.x, press.y + 30.0)
      app.handle_mouse_down(press)
      r.render_frame(app)
      cr_rebuild(app, r)
      app.handle_mouse_move(to)
      r.render_frame(app)
      app.handle_mouse_up(to)
      r.settle_rendering(app)
      shown = cr_shown(popup, sv)
      # the same drag with no rebuild (read after the list above: an app opened later takes over the open popup)
      ref_app, ref, ref_popup, ref_sv = cr_open
      ref_app.handle_mouse_down(press)
      ref.render_frame(ref_app)
      ref_app.handle_mouse_move(to)
      ref.render_frame(ref_app)
      ref_app.handle_mouse_up(to)
      ref.settle_rendering(ref_app)
      cr_shown(ref_popup, ref_sv).should be > 0.0 # instrument: the reference drag scrolled
      shown.should eq cr_shown(ref_popup, ref_sv)
    end
  end

  describe "after a wheel, the user's offset survives" do
    it "a window resize" do
      app, r, popup, sv = cr_open
      cr_wheel(app, r, cr_rest(app, sv), 3)
      r.resize(420, 320)
      r.settle_rendering(app)
      cr_same_open!(app, popup)
      cr_shown(popup, sv).should eq 60.0
    end

    it "a zoom" do
      app, r, popup, sv = cr_open
      cr_wheel(app, r, cr_rest(app, sv), 3)
      height = popup.item_widgets.first.bounds.height
      cr_zoom(app, r)
      cr_same_open!(app, popup)
      popup.item_widgets.first.bounds.height.should be > height # instrument: the rows grew
      cr_shown(popup, sv).should eq 60.0
      cr_shows?(sv, popup.item_widgets.first).should be_false # not thrown back to the highlight
    end

    it "a theme switch" do
      app, r, popup, sv = cr_open
      cr_wheel(app, r, cr_rest(app, sv), 3)
      CrymbleUI::Theme.set(:dark)
      app.request_rebuild
      r.settle_rendering(app)
      cr_same_open!(app, popup)
      cr_shown(popup, sv).should eq 60.0
    end
  end

  it "a wheel that moves nothing is the user's too: a later zoom keeps the offset" do
    app, r, popup, sv = cr_open(selected: 39)
    at = cr_rest(app, sv)
    shown = cr_shown(popup, sv)
    cr_shows?(sv, popup.item_widgets[39]).should be_true # instrument: the open showed the last row (the list's end)
    cr_wheel(app, r, at, 1)
    cr_shown(popup, sv).should eq shown # instrument: at its end, the wheel moved nothing
    cr_zoom(app, r)
    cr_same_open!(app, popup)
    cr_shown(popup, sv).should eq shown
  end

  it "a letter typed and a wheel in one batch: the wheel wins" do
    app, r, popup, sv = cr_open
    at = cr_rest(app, sv)
    type_text("I") # every row matches: the list keeps its length
    3.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), at) }
    r.settle_rendering(app)
    popup.item_widgets.size.should eq 40 # instrument: the filter kept every row
    cr_shown(popup, sv).should eq 60.0
  end

  it "the public setter's offset holds against a standing reveal" do
    app, r, popup, sv = cr_open(selected: 30)
    cr_shows?(sv, popup.item_widgets[30]).should be_true # instrument: the open revealed row 30
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 100.0)
    r.settle_rendering(app)
    cr_shown(popup, sv).should eq 100.0
  end

  describe "guards: a request reveals the highlight" do
    it "the open shows the selected row" do
      _, _, popup, sv = cr_open(selected: 30)
      cr_shows?(sv, popup.item_widgets[30]).should be_true
      cr_shown(popup, sv).should be > 0.0 # instrument: it scrolled to get there
    end

    it "with no user scroll, a zoom and a resize keep the highlight in view" do
      app, r, popup, sv = cr_open(selected: 30)
      cr_zoom(app, r)
      cr_same_open!(app, popup)
      cr_shows?(sv, popup.item_widgets[30]).should be_true
      r.resize(420, 320)
      r.settle_rendering(app)
      cr_shows?(sv, popup.item_widgets[30]).should be_true
    end

    # A sideways wheel over a list that scrolls only vertically is no scroll of this list (it goes on, untaken): the
    # request stands, and a later zoom keeps the highlight in view
    it "a sideways wheel over the vertical list, then a zoom: the highlight stays in view" do
      app, r, popup, sv = cr_open(selected: 30)
      shown = cr_shown(popup, sv)
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(-1.0, 0.0), cr_rest(app, sv))
      r.settle_rendering(app)
      cr_shown(popup, sv).should eq shown # instrument: the list did not move
      cr_zoom(app, r)
      cr_same_open!(app, popup)
      cr_shows?(sv, popup.item_widgets[30]).should be_true
    end

    it "with no user scroll, a rebuild keeps the highlight shown" do
      app, r, popup, sv = cr_open(selected: 30)
      cr_rebuild(app, r)
      cr_same_open!(app, popup)
      cr_shows?(sv, popup.item_widgets[30]).should be_true
    end

    it "the highlight wheeled off screen, Down shows the new one" do
      app, r, popup, sv = cr_open
      cr_wheel(app, r, cr_rest(app, sv), 20)
      cr_shows?(sv, popup.item_widgets[1]).should be_false # instrument: wheeled past it
      press_key(SF::Keyboard::Key::Down)
      r.settle_rendering(app)
      popup.highlighted_index.should eq 1 # instrument: Down moved the highlight
      cr_shows?(sv, popup.item_widgets[1]).should be_true
    end

    it "Up from the first row onto a checkable popup's header does not scroll" do
      app, r, popup, sv = cr_open(multi: true)
      cr_wheel(app, r, cr_rest(app, sv), 3)
      press_key(SF::Keyboard::Key::Up)
      r.settle_rendering(app)
      popup.header_highlighted?.should be_true # instrument: the header took the highlight
      cr_shown(popup, sv).should eq 60.0
    end

    it "a filter that empties the list shows no scroll, and cleared shows the first row at the top" do
      app, r, popup, sv = cr_open
      cr_wheel(app, r, cr_rest(app, sv), 3)
      type_text("Z")
      r.settle_rendering(app)
      popup.item_widgets.should be_empty # instrument: nothing matches
      sv.scroll_offset.y.should eq 0.0 # instrument: nothing to scroll
      press_key(SF::Keyboard::Key::Backspace)
      r.settle_rendering(app)
      popup.item_widgets.size.should eq 40 # instrument: the filter is cleared
      cr_shown(popup, sv).should eq 0.0
    end

    it "a filter that leaves only (custom...) shows it at the top" do
      app, r, popup, sv = cr_open(allow_custom: true)
      cr_wheel(app, r, cr_rest(app, sv), 3)
      type_text("Z")
      r.settle_rendering(app)
      popup.item_widgets.size.should eq 1 # instrument: only the custom row
      cr_shown(popup, sv).should eq 0.0
    end

    it "two keystrokes in one frame: the latest filter's first match is at the top" do
      app, r, popup, sv = cr_open
      cr_wheel(app, r, cr_rest(app, sv), 3)
      type_text("It")
      r.settle_rendering(app)
      popup.text_input.value.should eq "It" # instrument: both keystrokes landed
      cr_shown(popup, sv).should eq 0.0
    end

    # The visibility dedup (a scroll to the offset the view last updated hover at skips the update) must see the
    # offset a layout's serve wrote: wheel down to S, a filter every row matches (the serve takes the list to 0), then
    # ONE wheel event back to S - its write lands on S at once. A serve that forgot the offset would skip that update:
    # the row under the pointer at 0 would keep the hover, the row under it at S would show none. (Notch by notch the
    # intermediate offsets refresh the field and hide the defect - measured with the serve's field write removed.)
    it "a served reveal, then wheeled back in one event: the row under the pointer shows its hover" do
      app, r, popup, sv = cr_open
      at = cr_rest(app, sv)
      cr_wheel(app, r, at, 3)
      type_text("I")
      r.settle_rendering(app)
      cr_shown(popup, sv).should eq 0.0 # instrument: the request took the list to its first row
      was = popup.item_widgets.find! { |i| i.viewport_bounds.contains_point(at) }
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at)
      r.settle_rendering(app)
      cr_shown(popup, sv).should eq 60.0 # instrument: back at S
      under = popup.item_widgets.find! { |i| i.viewport_bounds.contains_point(at) }
      plain = popup.item_widgets[popup.item_widgets.index!(under) + 2] # a row neither hovered nor highlighted
      cr_row_pixel(r, under).should_not eq cr_row_pixel(r, plain)
      cr_row_pixel(r, was).should eq cr_row_pixel(r, plain)
    end
  end
end
