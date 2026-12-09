require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"
require "../../src/layout/vstack"

# THE ARROWS AFTER A TYPED OPEN are derived from where the box sits: a box that is a grid's cell hands them back (it
# commits the highlight and the grid's cursor moves: spec/bugs/combobox_arrow_focus_escape_spec.cr); a standalone box
# keeps them in its list - Up / Down move the highlight, Left / Right the caret in its filter, nothing is picked and
# the list stays open. One rule for both combo widgets.

private TA_ITEMS = ["Apple", "Banana", "Blueberry", "Cherry"]

class TypeAheadComboApp < CrymbleUI::App
  getter picks = [] of Int32

  def build : CrymbleUI::Widget
    window("TypeAhead", 400, 300) do
      vstack do
        combo_box(items: TA_ITEMS, selected: 0, width: 200.0, id: "box") { |i, _v| @picks << i }
      end
    end
  end
end

private def ta_press(key : SF::Keyboard::Key)
  CrymbleUI::Widget.focus_manager.handle_key_down(key, false, false)
end

private def ta_open(app_class)
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = app_class.new
  app.build_tree
  renderer.settle_rendering(app)
  CrymbleUI::Widget.focus_manager.focus(app.find("box").not_nil!)
  CrymbleUI::Widget.focus_manager.handle_text_input('b')
  renderer.render_frame(app)
  {app, renderer}
end

private def ta_list(app) : CrymbleUI::ComboBoxPopup?
  app.find("box").not_nil!.as(CrymbleUI::PopupHost).current_popup
end

describe "a standalone ComboBox opened by a typed character" do
  it "moves its highlight on Down and Up, picks nothing and stays open" do
    app, renderer = ta_open(TypeAheadComboApp)
    list = ta_list(app).not_nil!
    list.filtered_items.should eq(["Banana", "Blueberry"]) # instrument: the typed open filtered the list
    ta_press(SF::Keyboard::Key::Down)
    renderer.render_frame(app)
    ta_list(app).should_not be_nil
    list.highlighted_index.should eq(1)
    list.item_widgets[1].highlighted?.should be_true
    ta_press(SF::Keyboard::Key::Up)
    renderer.render_frame(app)
    list.highlighted_index.should eq(0)
    app.picks.should be_empty
  end

  it "moves the caret in its filter on Left and Right and stays open" do
    app, renderer = ta_open(TypeAheadComboApp)
    list = ta_list(app).not_nil!
    list.text_input.cursor_pos.should eq(1) # instrument: after the typed "b"
    ta_press(SF::Keyboard::Key::Left)
    renderer.render_frame(app)
    ta_list(app).should_not be_nil
    list.text_input.cursor_pos.should eq(0)
    ta_press(SF::Keyboard::Key::Right)
    renderer.render_frame(app)
    list.text_input.cursor_pos.should eq(1)
    ta_list(app).should_not be_nil
    app.picks.should be_empty
  end
end

# The same box with several picks: a typed character opens it filtered (as it opens a ComboBox), and its filter's
# every change is told (on_filter)
class TypeAheadMultiApp < CrymbleUI::App
  getter picks = [] of Set(Int32)
  getter filters = [] of String

  def build : CrymbleUI::Widget
    window("TypeAheadMulti", 400, 300) do
      vstack do
        box = combo_box(items: TA_ITEMS, selected: Set{0}, width: 200.0, id: "box") { |s| @picks << s }
        if (b = box).responds_to?(:on_filter=)
          b.on_filter = ->(f : String) { @filters << f; nil }
        end
      end
    end
  end
end

describe "a standalone MultiComboBox opened by a typed character" do
  it "opens filtered to it, and tells the filter" do
    app, renderer = ta_open(TypeAheadMultiApp)
    list = ta_list(app)
    list.should_not be_nil
    list.not_nil!.filtered_items.should eq(["Banana", "Blueberry"])
    list.not_nil!.text_input.value.should eq("b")
    app.filters.should eq(["b"])
  end

  it "moves its highlight on Down and Up, the caret on Left and Right, picks nothing and stays open" do
    app, renderer = ta_open(TypeAheadMultiApp)
    ta_list(app).should_not be_nil # the typed character opened it
    list = ta_list(app).not_nil!
    ta_press(SF::Keyboard::Key::Down)
    renderer.render_frame(app)
    list.highlighted_index.should eq(1)
    ta_press(SF::Keyboard::Key::Left)
    renderer.render_frame(app)
    list.text_input.cursor_pos.should eq(0)
    ta_press(SF::Keyboard::Key::Up)
    renderer.render_frame(app)
    list.highlighted_index.should eq(0)
    ta_list(app).should_not be_nil
    app.picks.should be_empty
    app.find("box").as(CrymbleUI::MultiComboBox).selected.should eq(Set{0})
  end
end
