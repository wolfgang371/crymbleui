require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"
require "../../src/layout/vstack"

# What the user picked is what the combo shows. A rebuild while the list is open hands the open popup to the rebuilt
# box; when that build gave the box OTHER items, the popup still lists the old ones, and a pick there named an index
# into the old list - applied to the new one, the box showed another item (["A","B","C"] -> ["X","A","B","C"]: a
# pick of "B" showed "A"). The list a pick is made from is the box's list.
private class ItemsApp < CrymbleUI::App
  property items = ["A", "B", "C"]
  getter picks = [] of {Int32, String}

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Test", 400, 300, id: "window")
    box = CrymbleUI::VStack.new
    box.add_child(CrymbleUI::ComboBox.new(items: @items, width: 200.0, id: "combo") { |i, v| @picks << {i, v} })
    window.add_child(box)
    window
  end
end

# The same with a multi-select box: a body click on a row selects that one item.
private class MultiApp < CrymbleUI::App
  property items = ["A", "B", "C"]

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Test", 400, 400, id: "window")
    box = CrymbleUI::VStack.new
    box.add_child(CrymbleUI::MultiComboBox.new(items: @items, selected: Set(Int32).new, width: 200.0, id: "mc") { })
    window.add_child(box)
    window
  end
end

private def multi(app) : CrymbleUI::MultiComboBox
  app.find("mc").as(CrymbleUI::MultiComboBox)
end

private def press(app, renderer, at : CrymbleUI::Vec2) : Nil
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
  renderer.settle_rendering(app)
end

private def combo(app) : CrymbleUI::ComboBox
  app.find("combo").as(CrymbleUI::ComboBox)
end

# Opens the list, rebuilds the app with `items`, and picks "B" from what is listed (opening it again if it closed).
private def pick_b_after_rebuild(items : Array(String)) : {ItemsApp, Bool}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = ItemsApp.new
  app.build_tree
  renderer.settle_rendering(app)
  combo(app).on_key_down(SF::Keyboard::Key::Enter, false, false) # open
  renderer.settle_rendering(app)
  app.items = items
  app.rebuild
  renderer.settle_rendering(app)
  stayed_open = combo(app).popup_open?
  # no list left in the window but one of the box's current items (a box closed, its old popup still showing, fails);
  # nothing is typed, so the filtered items are all the listed ones
  overlays = app.find("window").as(CrymbleUI::Window).overlays.select(CrymbleUI::ComboBoxPopup)
  overlays.map(&.as(CrymbleUI::ComboBoxPopup).filtered_items).should eq(stayed_open ? [items] : [] of Array(String))
  unless stayed_open
    combo(app).on_key_down(SF::Keyboard::Key::Enter, false, false)
    renderer.settle_rendering(app)
  end
  popup = combo(app).current_popup.not_nil!
  item = popup.item_widgets.find(&.label_text.== "B").not_nil!
  click_on(app, item)
  renderer.settle_rendering(app)
  {app, stayed_open}
end

describe "ComboBox: the items change while the list is open" do
  it "shows what the user picked from the list" do
    app, _ = pick_b_after_rebuild(["X", "A", "B", "C"])
    combo(app).selected_value.should eq "B"
    app.picks.should eq [{2, "B"}]
  end

  it "keeps the list open over a rebuild that leaves the items as they were (the control)" do
    app, stayed_open = pick_b_after_rebuild(["A", "B", "C"])
    stayed_open.should be_true
    combo(app).selected_value.should eq "B"
    app.picks.should eq [{1, "B"}]
  end

  it "selects in a multi-select box what the user clicked in the list" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 400)
    app = MultiApp.new
    app.build_tree
    renderer.settle_rendering(app)
    open_at = multi(app).absolute_bounds.position + CrymbleUI::Vec2.new(10.0, 10.0)
    press(app, renderer, open_at)
    app.items = ["X", "A", "B", "C"]
    app.rebuild
    renderer.settle_rendering(app)
    press(app, renderer, open_at) unless multi(app).popup_open?
    item = multi(app).current_popup.not_nil!.item_widgets.find(&.label_text.== "B").not_nil!
    b = item.absolute_bounds
    press(app, renderer, CrymbleUI::Vec2.new(b.x + 60.0, b.y + b.height / 2)) # the body, right of the check gutter
    multi(app).selected.should eq Set{2}
  end
end
