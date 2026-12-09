require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/driver"

# A REBUILD RECONCILES EVERY OLD WIDGET INTO AT MOST ONE NEW ONE. The rule, among one parent's children:
# a widget kept across builds (the same instance) stays itself; ids match ids, the k-th new sibling with an id
# taking the k-th old one with it; id-less widgets match the id-less old ones in their order among themselves,
# if the class matches; an old widget with an id is never matched by position. Paired twice, two new widgets
# share one Source (two ScrollViews scroll together), one Layer (the frame raises), one open popup, one focus.
# Everything here acts and reads as a user would: the mouse wheel, clicks and typing through the app, and
# what a click at a point hits or what the window shows.

private class PairOnceApp < CrymbleUI::App
  property parts : Array(-> CrymbleUI::Widget)
  property root_id : String? = nil

  def initialize(@parts)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 800, 600, id: @root_id)
    column = CrymbleUI::VStack.new(spacing: 4.0, id: "t243_col")
    @parts.each { |make| column.add_child(make.call) }
    window.add_child(column)
    window
  end
end

private class PairOnceSwatch < CrymbleUI::Widget
  def initialize(@color : CrymbleUI::Color)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(120.0, 50.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(120.0, 50.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @color).as(CrymbleUI::DrawPrimitive)]
  end
end

# A scrollable list of 30 buttons labelled "<tag>:<i>", 80 px tall.
private def po_list(tag : String, id : String? = nil) : CrymbleUI::ScrollView
  view = CrymbleUI::ScrollView.new(max_height: 80.0, id: id)
  rows = CrymbleUI::VStack.new
  30.times { |i| rows.add_child(CrymbleUI::Button.new("#{tag}:#{i}") { }) }
  view.set_content(rows)
  view
end

private def po_make(tag : String, id : String? = nil) : -> CrymbleUI::Widget
  -> { po_list(tag, id).as(CrymbleUI::Widget) }
end

private def po_column(driver) : Array(CrymbleUI::Widget)
  driver.app.root.not_nil!.children.first.children
end

# The label of the button a click just inside the view's top-left corner would hit: what the view shows first.
private def po_top(driver, view : CrymbleUI::Widget) : String
  at = view.viewport_bounds.position + CrymbleUI::Vec2.new(10.0, 6.0)
  hit = driver.app.root.not_nil!.hit_test(at)
  hit.as?(CrymbleUI::Button).try(&.text) || "(#{hit.class.name.split("::").last})"
end

# Scroll the view down by mouse wheel through the app, at its centre.
private def po_wheel(driver, view : CrymbleUI::Widget, notches : Float64 = -4.0) : Nil
  driver.app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, notches), view.viewport_bounds.center, false)
  driver.settle
end

private def po_rebuild(driver, parts : Array(-> CrymbleUI::Widget)) : Nil
  driver.app.as(PairOnceApp).parts = parts
  driver.app.request_rebuild
  driver.settle
end

# Pick an item as a user does: click the combo, then the item in its list.
private def po_choose(driver, combo : CrymbleUI::ComboBox, index : Int32) : Nil
  click_on(driver.app, combo)
  driver.settle
  click_on(driver.app, combo.current_popup.not_nil!.item_widgets[index])
  driver.settle
end

private def po_driver(parts) : CrymbleUI::Testing::Driver
  CrymbleUI::Testing::Driver.new(PairOnceApp.new(parts), 800, 600)
end

describe "a rebuild reconciles every old widget into at most one new one" do
  it "(a) gives an id-less view inserted before an id'd one its own scroll, not the id'd one's" do
    driver = po_driver([po_make("main", "t243_main")])
    po_wheel(driver, po_column(driver)[0])
    scrolled = po_top(driver, po_column(driver)[0])
    scrolled.should_not eq("main:0") # instrument: the wheel scrolled it

    po_rebuild(driver, [po_make("new"), po_make("main", "t243_main")])
    inserted, main = po_column(driver)
    po_top(driver, inserted).should eq("new:0") # it starts at its top
    po_top(driver, main).should eq(scrolled)    # main kept its scroll
    po_wheel(driver, main)
    po_top(driver, inserted).should eq("new:0") # and does not scroll with main
  end

  it "(b) matches duplicate ids in order, so the first of them keeps its own scroll across rebuilds" do
    # Ids no other spec uses: the duplicate warning is de-duplicated for the whole binary. Its count is asserted
    # (Widget::Counters.duplicate_id_warnings, kept apart from the printing), so the text is silenced for this example only.
    parts = [po_make("m1", "t243_m"), po_make("m2", "t243_m"), po_make("m3", "t243_m")]
    warned = CrymbleUI::Widget::Counters.duplicate_id_warnings
    CrymbleUI::Widget.enable_warnings = false
    driver = po_driver(parts)
    po_wheel(driver, po_column(driver)[0])
    scrolled = po_top(driver, po_column(driver)[0])

    2.times { po_rebuild(driver, parts) }
    first, second, third = po_column(driver)
    po_top(driver, first).should eq(scrolled)
    po_top(driver, second).should eq("m2:0")
    po_top(driver, third).should eq("m3:0")
    (CrymbleUI::Widget::Counters.duplicate_id_warnings - warned).should eq(1) # the pair is reported once, not per build
  ensure
    CrymbleUI::Widget.enable_warnings = true
  end

  it "(c) gives an id-less LayerBox inserted before an id'd one its own layer" do
    # A LayerBox sits at its own x, y (not where the column would put it): the inserted one goes where nothing
    # painted before, so a pixel the test backend kept from an earlier frame cannot pass for it.
    box = ->(id : String?, x : Float64, color : CrymbleUI::Color) {
      -> { CrymbleUI::LayerBox.new(x, 0.0, 120.0, 50.0, id: id).tap(&.add_child(PairOnceSwatch.new(color))).as(CrymbleUI::Widget) }
    }
    red = CrymbleUI::Color.new(200_u8, 30_u8, 30_u8)
    blue = CrymbleUI::Color.new(30_u8, 30_u8, 200_u8)
    driver = po_driver([box.call("t243_box", 0.0, red)])
    po_rebuild(driver, [box.call(nil, 300.0, blue), box.call("t243_box", 0.0, red)]) # raised CompositeOrderError before
    inserted, kept = po_column(driver)
    pixel = ->(w : CrymbleUI::Widget) { at = w.viewport_bounds.center; driver.renderer.backend.get_pixel(at.x.to_i, at.y.to_i).not_nil! }
    pixel.call(inserted).should eq(blue)
    pixel.call(kept).should eq(red)
    order = driver.app.root.not_nil!.as(CrymbleUI::Window).collect_all_layers
    order.uniq(&.object_id).size.should eq(order.size) # every layer composited once
    inserted.as(CrymbleUI::LayerBox).layer.should_not be(kept.as(CrymbleUI::LayerBox).layer)
  end

  it "(d) gives an id-less ComboBox inserted before an open id'd one its own list: a pick there is its own" do
    combo = ->(id : String?) { -> { CrymbleUI::ComboBox.new(["one", "two", "three"], id: id).as(CrymbleUI::Widget) } }
    driver = po_driver([combo.call("t243_combo")])
    click_on(driver.app, po_column(driver)[0]) # the id'd combo is open across the rebuild
    driver.settle

    po_rebuild(driver, [combo.call(nil), combo.call("t243_combo")])
    inserted, kept = po_column(driver).map(&.as(CrymbleUI::ComboBox))
    po_choose(driver, inserted, 2)
    inserted.selected_value.should eq("three") # the pick lands in the combo whose list it was
    kept.selected_value.should eq("one")
  end

  it "(e) keeps the keyboard and the caret in an id'd field when an id-less one is inserted before it" do
    # The app owns the field's value (bind:), as a DSL app does; the fresh inserted field owns its own.
    value = CrymbleUI::Source(String).new("")
    field = ->(id : String?) {
      -> { (id ? CrymbleUI::TextInput.new(bind: value, id: id, width: 200.0) : CrymbleUI::TextInput.new(width: 200.0)).as(CrymbleUI::Widget) }
    }
    driver = po_driver([field.call("t243_t")])
    click_on(driver.app, driver.find("t243_t"))
    driver.type("abcdef")
    3.times { driver.press("Left") }

    po_rebuild(driver, [field.call(nil), field.call("t243_t")])
    driver.type("X")
    driver.text("t243_t").should eq("abcXdef")
  end

  it "(f) holds one level down: views inside an id-less copy of a container do not share its views' scroll" do
    holder = ->(id : String?) { -> { CrymbleUI::VStack.new(id: id).tap(&.add_child(po_list("main", "t243_inner"))).as(CrymbleUI::Widget) } }
    driver = po_driver([holder.call("t243_x")])
    po_wheel(driver, po_column(driver)[0].children[0])
    scrolled = po_top(driver, po_column(driver)[0].children[0])

    po_rebuild(driver, [holder.call(nil), holder.call("t243_x")])
    copy, original = po_column(driver)
    po_top(driver, copy.children[0]).should eq("main:0")
    po_top(driver, original.children[0]).should eq(scrolled)
  end

  describe "(g) id-less widgets keep their order among themselves" do
    it "(g1) keeps an id-less view's scroll when an id'd banner is inserted before it" do
      driver = po_driver([po_make("x")])
      po_wheel(driver, po_column(driver)[0])
      scrolled = po_top(driver, po_column(driver)[0])

      po_rebuild(driver, [-> { CrymbleUI::Text.new("banner", id: "t243_banner").as(CrymbleUI::Widget) }, po_make("x")])
      po_top(driver, po_column(driver)[1]).should eq(scrolled)
    end

    it "(g2) keeps both scrolls when an id-less view and an id'd one swap places" do
      driver = po_driver([po_make("x"), po_make("a", "t243_a")])
      po_wheel(driver, po_column(driver)[0], -2.0)
      po_wheel(driver, po_column(driver)[1], -6.0)
      x_top, a_top = po_column(driver).map { |w| po_top(driver, w) }
      x_top.should_not eq(a_top) # instrument: two different scrolls

      po_rebuild(driver, [po_make("a", "t243_a"), po_make("x")])
      a, x = po_column(driver)
      po_top(driver, a).should eq(a_top)
      po_top(driver, x).should eq(x_top)
      po_wheel(driver, x)
      po_top(driver, a).should eq(a_top) # x scrolls alone
    end

    it "(g3) keeps each id'd view's scroll when they swap places (control)" do
      driver = po_driver([po_make("a", "t243_ga"), po_make("b", "t243_gb")])
      po_wheel(driver, po_column(driver)[0], -2.0)
      po_wheel(driver, po_column(driver)[1], -6.0)
      a_top, b_top = po_column(driver).map { |w| po_top(driver, w) }

      po_rebuild(driver, [po_make("b", "t243_gb"), po_make("a", "t243_ga")])
      po_column(driver).map { |w| po_top(driver, w) }.should eq([b_top, a_top])
    end

    it "(g4) DECISION: a widget whose id the app drops starts fresh (an id is identity, both ways)" do
      driver = po_driver([po_make("m", "t243_drop")])
      po_wheel(driver, po_column(driver)[0])

      po_rebuild(driver, [po_make("m")])
      po_top(driver, po_column(driver)[0]).should eq("m:0")
    end
  end

  # A kept ScrollView is not used here: placed again, it lays out with height 0 (a defect of its own, on main too).
  # A ComboBox's selection is carried by reconcile (when the build passes the same value), so a twin shows as a
  # pick in one combo appearing in the other.
  describe "(h) a widget kept across builds stays itself" do
    items = %w(zero one two three)
    pick = ->(selected : Int32) { CrymbleUI::ComboBox.new(items, selected: selected) }

    it "(h1) is not shared with a fresh combo that takes its old place" do
      kept = pick.call(1)
      driver = po_driver([-> { kept.as(CrymbleUI::Widget) }])
      po_rebuild(driver, [-> { pick.call(1).as(CrymbleUI::Widget) }, -> { kept.as(CrymbleUI::Widget) }])
      fresh = po_column(driver)[0].as(CrymbleUI::ComboBox)
      po_choose(driver, kept, 3)
      kept.selected_value.should eq("three")
      fresh.selected_value.should eq("one") # the pick in the kept combo is not the fresh one's
    end

    # K moves from container A into container B, first there; a fresh combo takes its slot in A. K must neither
    # be paired (it would take B's old combo's selection, losing the user's pick) nor be a candidate in A. Every
    # combo is built with the same value, so reconcile carries a selection wherever it pairs.
    {"(h2) when the build moves it with add_child"    => false,
     "(h3) when the build moves it with remove_child" => true}.each do |label, detach|
      it "#{label}, it keeps its selection and shares it with no fresh combo" do
        kept = pick.call(1)
        a_old = -> { CrymbleUI::VStack.new.tap(&.add_child(kept)).as(CrymbleUI::Widget) }
        b_old = -> { CrymbleUI::VStack.new.tap(&.add_child(pick.call(1))).as(CrymbleUI::Widget) }
        driver = po_driver([a_old, b_old])
        po_choose(driver, kept, 3)
        b_combo = po_column(driver)[1].children[0].as(CrymbleUI::ComboBox)
        po_choose(driver, b_combo, 2)

        a_new = -> { CrymbleUI::VStack.new.tap(&.add_child(pick.call(1))).as(CrymbleUI::Widget) }
        b_new = -> {
          kept.parent.try(&.remove_child(kept)) if detach
          CrymbleUI::VStack.new.tap { |b| b.add_child(kept); b.add_child(pick.call(1)) }.as(CrymbleUI::Widget)
        }
        po_rebuild(driver, [a_new, b_new])
        a, b = po_column(driver)
        b.children[0].should be(kept)
        kept.selected_value.should eq("three")                                  # the user's pick in K stays
        b.children[1].as(CrymbleUI::ComboBox).selected_value.should eq("two")  # B's combo keeps its own pick
        a.children[0].as(CrymbleUI::ComboBox).selected_value.should eq("one")  # the fresh one is fresh
      end
    end
  end

  it "(i) reconciles the children of an id match whose class changed (control)" do
    holder = ->(id : String, horizontal : Bool) {
      -> {
        box = horizontal ? CrymbleUI::HStack.new(id: id).as(CrymbleUI::Widget) : CrymbleUI::VStack.new(id: id).as(CrymbleUI::Widget)
        box.tap(&.add_child(po_list("main", "t243_imain")))
      }
    }
    driver = po_driver([holder.call("t243_i", false)])
    po_wheel(driver, po_column(driver)[0].children[0])
    scrolled = po_top(driver, po_column(driver)[0].children[0])

    po_rebuild(driver, [holder.call("t243_i", true)])
    po_top(driver, po_column(driver)[0].children[0]).should eq(scrolled)
  end

  it "(j) DECISION: a root window that gains an id starts fresh, like any widget" do
    driver = po_driver([po_make("m")])
    po_wheel(driver, po_column(driver)[0])

    driver.app.as(PairOnceApp).root_id = "t243_root"
    po_rebuild(driver, [po_make("m")])
    po_top(driver, po_column(driver)[0]).should eq("m:0")
  end
end
