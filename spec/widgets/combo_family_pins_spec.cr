require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/testing/gui_test_helpers"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"
require "../../src/widgets/button"
require "../../src/widgets/window"
require "../../src/layout/vstack"

# THE TWO COMBO WIDGETS AS ONE MECHANISM (PopupHost holds the closed box and its list for ComboBox and MultiComboBox):
# what each does, pinned from before the two were folded into one - every call shape an app writes, the closed box's
# keys and clicks, the collapsed paint, the summary's fitting, the checkable list's edges.

private PIN_ITEMS = ["Apple", "Banana", "Cherry"]

private def pin_press(key : SF::Keyboard::Key)
  CrymbleUI::Widget.focus_manager.handle_key_down(key, false, false)
end

# Every DSL call shape of the five combo_box builders: named and positional at full arity, a block of two, one and no
# parameters, and none
class PinShapesApp < CrymbleUI::App
  getter picks = [] of String
  getter cell = CrymbleUI::Source(Int32).new(0)

  def build : CrymbleUI::Widget
    window("Shapes", 600, 700) do
      vstack(spacing: 2.0) do
        combo_box(PIN_ITEMS, 1, 120.0, "d1", nil, nil) { |i, v| @picks << "d1 #{i} #{v}" }
        combo_box(items: PIN_ITEMS, id: "d2") { |i| @picks << "d2 #{i}" }
        combo_box(items: PIN_ITEMS, id: "d3") do |index|
          @picks << "d3 #{index}"
        end
        combo_box(items: PIN_ITEMS, id: "d4") { @picks << "d4" }
        combo_box(PIN_ITEMS, 0, 120.0, "d5", nil, nil)
        combo_box(items: PIN_ITEMS, id: "d6")
        combo_box(PIN_ITEMS, @cell, 120.0, "d7", nil, nil, ->(i : Int32, _v : String) { @picks << "d7 #{i}"; nil })
        combo_box(items: PIN_ITEMS, bind: @cell, id: "d8")
        combo_box(PIN_ITEMS, Set{0}, 120.0, "m1", nil, nil) { |s| @picks << "m1 #{s.to_a.sort}" }
        combo_box(items: PIN_ITEMS, selected: Set{1}, id: "m2") { @picks << "m2" }
        combo_box(PIN_ITEMS, Set{0}, 120.0, "m3", nil, nil)
        combo_box(items: PIN_ITEMS, selected: Set{2}, id: "m4")
      end
    end
  end
end

# One MultiComboBox (its items and selection given) above a button, in a window
class PinMultiApp < CrymbleUI::App
  property items : Array(String) = PIN_ITEMS
  property selected : Set(Int32) = Set{1}
  property box_width : Float64? = 200.0

  def build : CrymbleUI::Widget
    window("Multi", 400, 400) do
      vstack(spacing: 2.0) do
        combo_box(items: @items, selected: @selected, width: @box_width, id: "mc") { |s| self.selected = s }
        button("Other", id: "other") { }
      end
    end
  end
end

private def pin_multi(app : PinMultiApp = PinMultiApp.new) : {PinMultiApp, CrymbleUI::Testing::TestRenderer}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 400)
  app.build_tree
  renderer.settle_rendering(app)
  {app, renderer}
end

private def pin_mc(app) : CrymbleUI::MultiComboBox
  app.find("mc").not_nil!.as(CrymbleUI::MultiComboBox)
end

private def pin_click(app, renderer, widget, button = CrymbleUI::MouseButton::Left)
  b = widget.absolute_bounds
  at = CrymbleUI::Vec2.new(b.x + 30.0, b.y + b.height / 2.0)
  app.handle_mouse_down(at, button)
  app.handle_mouse_up(at, button)
  renderer.render_frame(app)
end

# The text a collapsed box draws, and the cut band it draws (a fill in the marker colour derived from its background)
private def pin_drawn_text(prims) : CrymbleUI::DrawText
  texts = prims.compact_map(&.as?(CrymbleUI::DrawText))
  texts.size.should eq(1) # instrument: the collapsed box draws one string
  texts.first
end

private def pin_cut_bands(prims, background : CrymbleUI::Color) : Int32
  marker = background.contrasting_neutral(CrymbleUI::PrimitiveBuilder::CLIPPED_MARKER_MIN_RATIO)
  prims.count { |p| p.is_a?(CrymbleUI::FillRect) && p.color == marker }
end

private def pin_font : Float64
  CrymbleUI::FontSizing.calculate_size(CrymbleUI::MultiComboBox::FONT_SCALE)
end

describe "the combo widgets' call shapes" do
  it "compiles every DSL shape, and each block hears a pick in its own shape" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 700)
    app = PinShapesApp.new
    app.build_tree
    renderer.settle_rendering(app)
    %w(d1 d2 d3 d4 d5 d6 d7 d8).each { |id| app.find(id).should be_a(CrymbleUI::ComboBox) }
    %w(m1 m2 m3 m4).each { |id| app.find(id).should be_a(CrymbleUI::MultiComboBox) }
    %w(d1 d2 d3 d4 d7).each { |id| app.find(id).as(CrymbleUI::ComboBox).select_and_close(2, "Cherry") }
    app.picks.should eq(["d1 2 Cherry", "d2 2", "d3 2", "d4", "d7 2"])
    app.cell.get.should eq(2) # bind: the pick wrote the caller's cell
    app.find("m4").as(CrymbleUI::MultiComboBox).selected.should eq(Set{2})
  end

  it "compiles every constructor shape" do
    provider = -> : CrymbleUI::ComboBox::LazyItems { {items: PIN_ITEMS, colors: nil, selected: 0, payloads: [7, 8, 9]} }
    tint = CrymbleUI::Color.new(10, 20, 30, 255)
    boxes = [
      CrymbleUI::ComboBox.new(PIN_ITEMS, 1, 100.0, "c1", nil, nil, tint, false, nil) { |i, v| },
      CrymbleUI::ComboBox.new(items: PIN_ITEMS) { |i| },
      CrymbleUI::ComboBox.new(items: PIN_ITEMS) { },
      CrymbleUI::ComboBox.new(PIN_ITEMS, 1, 100.0, "c4", nil, nil, tint, false, ->(i : Int32, v : String) { }, nil),
      CrymbleUI::ComboBox.new(items: PIN_ITEMS),
      CrymbleUI::ComboBox.new("Apple", provider, tint, "c6", false) { |payload, v| },
      CrymbleUI::ComboBox.new(selected_text: "Apple", items_provider: provider) do |payload|
      end,
    ] of CrymbleUI::Widget
    multis = [
      CrymbleUI::MultiComboBox.new(PIN_ITEMS, Set{0}, 100.0, "n1", nil, nil) { |s| },
      CrymbleUI::MultiComboBox.new(items: PIN_ITEMS, selected: Set{1}) { },
      CrymbleUI::MultiComboBox.new(PIN_ITEMS, Set{0}, 100.0, "n3", nil, nil),
      CrymbleUI::MultiComboBox.new(items: PIN_ITEMS, selected: Set{2}, summary: ->(s : Set(Int32)) { "#{s.size}" }),
    ] of CrymbleUI::Widget
    boxes.map(&.as(CrymbleUI::ComboBox).selected_value).should eq(["Banana", "Apple", "Apple", "Banana", "Apple", "Apple", "Apple"])
    multis.map(&.as(CrymbleUI::MultiComboBox).selected).should eq([Set{0}, Set{1}, Set{0}, Set{2}])
  end
end

describe "MultiComboBox's closed box" do
  it "opens on Enter and closes on Escape" do
    app, renderer = pin_multi
    CrymbleUI::Widget.focus_manager.focus(pin_mc(app))
    pin_press(SF::Keyboard::Key::Enter)
    renderer.render_frame(app)
    pin_mc(app).popup_open?.should be_true
    pin_press(SF::Keyboard::Key::Escape)
    renderer.render_frame(app)
    pin_mc(app).popup_open?.should be_false
    app.selected.should eq(Set{1})
  end

  it "opens nothing on a right click" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app), CrymbleUI::MouseButton::Right)
    pin_mc(app).popup_open?.should be_false
    pin_click(app, renderer, pin_mc(app))
    pin_mc(app).popup_open?.should be_true # instrument: a left click there opens it
  end

  it "closes its list when the keyboard goes elsewhere" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app))
    pin_mc(app).popup_open?.should be_true
    CrymbleUI::Widget.focus_manager.focus(app.find("other").not_nil!)
    renderer.render_frame(app)
    pin_mc(app).popup_open?.should be_false
  end

  it "closes its list when a grid's cursor leaves it (deactivate_proxy_focus)" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app))
    pin_mc(app).popup_open?.should be_true
    pin_mc(app).deactivate_proxy_focus
    renderer.render_frame(app)
    pin_mc(app).popup_open?.should be_false
  end
end

describe "MultiComboBox's collapsed paint" do
  it "draws its one name where a ComboBox draws the same value, on the theme's background in a border" do
    app, renderer = pin_multi
    mc = pin_mc(app)
    b = mc.bounds
    b.height.should eq(pin_font + (CrymbleUI::MultiComboBox::PADDING + CrymbleUI::MultiComboBox::BORDER_WIDTH) * 2)
    prims = mc.to_primitives(b)
    cb = CrymbleUI::ComboBox.new(items: ["Banana"], width: b.width)
    cb.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(b.width, 400.0)), CrymbleUI::Vec2.zero)
    cb.bounds.size.should eq(b.size) # instrument: the same box
    mine = pin_drawn_text(prims)
    theirs = pin_drawn_text(cb.to_primitives(cb.bounds))
    mine.text.should eq("»Banana")
    mine.position.should eq(theirs.position)
    mine.position.x.should eq(CrymbleUI::MultiComboBox::PADDING)
    fill = prims.compact_map(&.as?(CrymbleUI::FillRect)).first
    fill.color.should eq(CrymbleUI::Theme.current.combo_background)
    prims.compact_map(&.as?(CrymbleUI::DrawRect)).map(&.color).should eq([CrymbleUI::Theme.current.combo_border])
  end

  it "draws no cut band under a summary that fits" do
    app, renderer = pin_multi
    mc = pin_mc(app)
    prims = mc.to_primitives(mc.bounds)
    pin_drawn_text(prims).text.should eq("»Banana") # instrument: the summary, whole
    pin_cut_bands(prims, CrymbleUI::Theme.current.combo_background).should eq(0)
  end

  # The default summary fits itself with "…" (its budget the text box less the "»" measured alone); the cut marker
  # measures the whole drawn string. Over a sweep of widths, a summary already fitted is never also marked cut.
  it "marks no fitted default summary as cut, over a sweep of widths" do
    long = ["Supercalifragilistic", "Expialidocious", "Antidisestablishmentarian", "Floccinaucinihilipilification"]
    checked = 0
    [Set{2}, Set{0, 1, 3}].each do |selection|
      app, renderer = pin_multi(PinMultiApp.new.tap { |a| a.items = long; a.selected = selection; a.box_width = 400.0 })
      mc = pin_mc(app)
      (60..380).step(4) do |w|
        bounds = CrymbleUI::Rect.new(0.0, 0.0, w.to_f64, mc.bounds.height)
        prims = mc.to_primitives(bounds)
        drawn = pin_drawn_text(prims).text
        next unless drawn.ends_with?("…")
        next if drawn[-2]? == '»' || drawn[-2]? == '(' # nothing of the names left: the ellipsis alone may be cut
        checked += 1
        CrymbleUI::Widget.measure_text(drawn, pin_font).width.should be <= w - CrymbleUI::MultiComboBox::PADDING * 2
        pin_cut_bands(prims, CrymbleUI::Theme.current.combo_background).should eq(0)
      end
    end
    checked.should be > 40 # instrument: the sweep reached many fitted summaries of both forms
  end
end

private def pin_scroll(popup) : CrymbleUI::ScrollView
  popup.children.compact_map(&.as?(CrymbleUI::ScrollView)).first
end

private def pin_flash_periods(app, renderer, n = 2)
  n.times do
    CrymbleUI::Clock.advance(CrymbleUI::ComboBoxPopup::FLASH_INTERVAL_MS.milliseconds)
    CrymbleUI::Widget.scheduler.run_expired_timers
    renderer.render_frame(app)
    yield
  end
end

describe "the checkable list's edges" do
  it "keeps the header highlighted under a filter that matches nothing, on Up and on Down" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app))
    CrymbleUI::Widget.focus_manager.handle_text_input('z')
    renderer.render_frame(app)
    popup = pin_mc(app).current_popup.not_nil!
    popup.item_widgets.should be_empty # instrument: nothing matches
    pin_press(SF::Keyboard::Key::Down)
    popup.header_highlighted?.should be_false
    pin_press(SF::Keyboard::Key::Up)
    popup.header_highlighted?.should be_true
    pin_press(SF::Keyboard::Key::Down)
    popup.header_highlighted?.should be_true
    pin_mc(app).popup_open?.should be_true
  end

  # One highlight index: the "(select all)" header above the rows is row -1
  it "reads the highlighted header as row -1, and Down from it as row 0" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app))
    2.times { pin_press(SF::Keyboard::Key::Up) }
    popup = pin_mc(app).current_popup.not_nil!
    popup.header_highlighted?.should be_true # instrument
    popup.highlighted_index.should eq(-1)
    pin_press(SF::Keyboard::Key::Down)
    popup.highlighted_index.should eq(0)
    popup.header_highlighted?.should be_false
  end

  it "re-homes a keystroke from the header to the first match" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app))
    2.times { pin_press(SF::Keyboard::Key::Up) } # from the selected row 1, past row 0
    popup = pin_mc(app).current_popup.not_nil!
    popup.header_highlighted?.should be_true # instrument
    CrymbleUI::Widget.focus_manager.handle_text_input('c')
    renderer.render_frame(app)
    popup.header_highlighted?.should be_false
    popup.highlighted_index.should eq(0)
    popup.item_widgets.map(&.label_text).should eq(["Cherry"])
    popup.item_widgets.first.highlighted?.should be_true
  end

  it "toggles all with Space on the header, the last row with them" do
    app, renderer = pin_multi
    pin_click(app, renderer, pin_mc(app))
    2.times { pin_press(SF::Keyboard::Key::Up) }
    pin_mc(app).current_popup.not_nil!.header_highlighted?.should be_true # instrument
    pin_mc(app).current_popup.not_nil!.text_input.on_text_input(' ')
    renderer.render_frame(app)
    app.selected.should eq(Set{0, 1, 2})
    pin_mc(app).popup_open?.should be_true
  end

  it "flashes no row and scrolls nothing while the header is highlighted" do
    items = (1..20).map { |i| "Item #{i}" }
    app, renderer = pin_multi(PinMultiApp.new.tap { |a| a.items = items; a.selected = Set(Int32).new })
    pin_click(app, renderer, pin_mc(app))
    popup = pin_mc(app).current_popup.not_nil!
    scroll = pin_scroll(popup)
    scroll.content_size.height.should be > scroll.bounds.height # instrument: the list scrolls
    pin_press(SF::Keyboard::Key::Up)
    renderer.render_frame(app)
    popup.header_highlighted?.should be_true # instrument
    flashed = false
    pin_flash_periods(app, renderer, 3) { flashed ||= popup.header_item.not_nil!.focus_highlighted? }
    flashed.should be_true # instrument: the header carries the flash
    pin_flash_periods(app, renderer, 2) { popup.item_widgets.none?(&.focus_highlighted?).should be_true }
    popup.item_widgets.none?(&.highlighted?).should be_true
    scroll.scroll_offset.y.should eq(0.0)
  end
end
