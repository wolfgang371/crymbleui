require "../spec_helper"
require "../../src/widgets/combo_box"
require "../../src/widgets/combo_box_popup"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/window"
require "../../src/testing/test_renderer"

# A LIST ROW IS ITS POSITION, NOT ITS LABEL. Two people called Smith, two branches with one display name: the row the
# user picks must deliver ITS index, payload, colour and checkbox. The popup used to map a shown row back to the item
# list by its label, so every duplicate resolved to the first occurrence.

private ITEMS = ["Smith", "Jones", "Smith"]

private def dup_window(combo : CrymbleUI::Widget) : {CrymbleUI::App, CrymbleUI::Testing::TestRenderer}
  window = CrymbleUI::Window.new("Duplicates", 400, 300)
  column = CrymbleUI::VStack.new # the combo at its own height, so its popup opens below it, on screen
  column.add_child(combo)
  window.add_child(column)
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  renderer.settle_rendering(app)
  {app, renderer}
end

private def dup_click(app, renderer, point : CrymbleUI::Vec2)
  app.handle_mouse_down(point)
  app.handle_mouse_up(point)
  renderer.settle_rendering(app)
end

private def dup_open(app, renderer, combo : CrymbleUI::Widget)
  b = combo.absolute_bounds
  dup_click(app, renderer, CrymbleUI::Vec2.new(b.x + b.width / 2, b.y + b.height / 2))
end

# The middle of a popup row (right of a checkable row's gutter)
private def dup_row(item : CrymbleUI::Widget) : CrymbleUI::Vec2
  b = item.absolute_bounds
  CrymbleUI::Vec2.new(b.x + b.width / 2, b.y + b.height / 2)
end

describe "a combo box with duplicate labels" do
  it "delivers the clicked row's own index" do
    picked = [] of {Int32, String}
    combo = CrymbleUI::ComboBox.new(items: ITEMS, width: 200.0, id: "dup") { |i, v| picked << {i, v} }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    dup_click(app, renderer, dup_row(combo.current_popup.not_nil!.item_widgets[2]))
    picked.should eq [{2, "Smith"}]
  end

  it "delivers the row picked from a filter by keyboard" do
    picked = [] of {Int32, String}
    combo = CrymbleUI::ComboBox.new(items: ITEMS, width: 200.0, id: "dup") { |i, v| picked << {i, v} }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    type_text("Sm") # two rows left: the first and the second Smith
    renderer.settle_rendering(app)
    combo.current_popup.not_nil!.filtered_items.should eq ["Smith", "Smith"] # instrument: the filter ran
    press_key(SF::Keyboard::Key::Down)
    press_key(SF::Keyboard::Key::Enter)
    renderer.settle_rendering(app)
    picked.should eq [{2, "Smith"}]
  end

  it "delivers the row clicked in a filtered list" do
    picked = [] of {Int32, String}
    combo = CrymbleUI::ComboBox.new(items: ITEMS, width: 200.0, id: "dup") { |i, v| picked << {i, v} }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    type_text("Sm")
    renderer.settle_rendering(app)
    rows = combo.current_popup.not_nil!.item_widgets
    rows.size.should eq 2 # instrument: the filter ran
    dup_click(app, renderer, dup_row(rows[1]))
    picked.should eq [{2, "Smith"}]
  end

  it "delivers the clicked row's own payload in lazy mode" do
    picked = [] of Int32
    combo = CrymbleUI::ComboBox.new(
      selected_text: "pick",
      items_provider: -> { {items: ITEMS, colors: nil.as(Array(CrymbleUI::Color)?), selected: 0, payloads: [10, 20, 30]} },
      id: "dup",
    ) { |payload, _value| picked << payload }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    dup_click(app, renderer, dup_row(combo.current_popup.not_nil!.item_widgets[2]))
    picked.should eq [30]
  end

  # Embrace's reference cell: a lazy list of display values, coloured by kind, each carrying its reference's rank
  it "gives a lazy row its own colour and payload" do
    colors = [CrymbleUI::Color.new(0, 160, 0, 255), CrymbleUI::Color.new(0, 160, 0, 255), CrymbleUI::Color.new(200, 0, 0, 255)]
    picked = [] of Int32
    combo = CrymbleUI::ComboBox.new(
      selected_text: "pick",
      items_provider: -> { {items: ITEMS, colors: colors.as(Array(CrymbleUI::Color)?), selected: 0, payloads: [7, 8, 9]} },
      id: "dup",
    ) { |payload, _value| picked << payload }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    rows = combo.current_popup.not_nil!.item_widgets
    rows.map(&.text_background_color).should eq colors
    dup_click(app, renderer, dup_row(rows[2]))
    picked.should eq [9]
  end

  it "gives each row its own colour" do
    colors = [CrymbleUI::Color.new(255, 0, 0, 255), CrymbleUI::Color.new(0, 255, 0, 255), CrymbleUI::Color.new(0, 0, 255, 255)]
    combo = CrymbleUI::ComboBox.new(items: ITEMS, width: 200.0, text_background_colors: colors, id: "dup") { |_i, _v| }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    combo.current_popup.not_nil!.item_widgets.map(&.text_background_color).should eq colors
  end

  it "checks the row whose gutter was clicked, and only that one" do
    picked = [] of Set(Int32)
    combo = CrymbleUI::MultiComboBox.new(items: ITEMS, selected: Set(Int32).new, width: 200.0, id: "dup") { |s| picked << s }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    gutter = combo.current_popup.not_nil!.item_widgets[2].absolute_bounds
    dup_click(app, renderer, CrymbleUI::Vec2.new(gutter.x + 6.0, gutter.y + gutter.height / 2))
    combo.selected.should eq Set{2}
    rows = combo.current_popup.not_nil!.item_widgets
    rows.map(&.check_state_fn.not_nil!.call).should eq [CrymbleUI::CheckState::Unchecked, CrymbleUI::CheckState::Unchecked, CrymbleUI::CheckState::Checked]
  end

  it "delivers a unique label's index as before (control)" do
    picked = [] of {Int32, String}
    combo = CrymbleUI::ComboBox.new(items: ITEMS, width: 200.0, id: "dup") { |i, v| picked << {i, v} }
    app, renderer = dup_window(combo)
    dup_open(app, renderer, combo)
    dup_click(app, renderer, dup_row(combo.current_popup.not_nil!.item_widgets[1]))
    picked.should eq [{1, "Jones"}]
  end
end
