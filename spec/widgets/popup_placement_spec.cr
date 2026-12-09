require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"

# A POPUP LIES INSIDE ITS WINDOW WHENEVER IT FITS. Every popup - a combo's list (ComboBox, MultiComboBox), a menu's
# dropdown, a targeted popup (a context menu, the DSL's `popup(x:, y:)`) - is placed in window space: an anchored one
# below its anchor if that fits, else above it if that fits, else on the side with more room, clamped; a targeted one
# at its target, clamped. The popup places itself from its anchor on every layout (open, rebuild, a window resize),
# and an open popup leaves with the widget it hangs from. Read where the user sees it (viewport_bounds), driven
# through the App, the Driver and the renderer - never a host's perform_layout.

# One widget at a fixed spot of the window's content (a test layout: the spot is the point to make)
private class PpPlace < CrymbleUI::Widget
  def initialize(@at : CrymbleUI::Vec2, child : CrymbleUI::Widget)
    super()
    add_child(child)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(constraints.max_width, constraints.max_height))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.first.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(@bounds.width, @bounds.height)), @at)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# The last item is long: a list wider than its box
private PP_ITEMS = ["Apple", "Banana", "Cherry", "Date", "Elderberry, a rather long item name"]

# A window of `size` with one widget made by `make` at `at` (new instances every build, as a DSL app makes)
private class PpPlaceApp < CrymbleUI::App
  property at : CrymbleUI::Vec2
  property shown = true

  def initialize(@width : Int32, @height : Int32, @at : CrymbleUI::Vec2, &@make : -> CrymbleUI::Widget)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", @width, @height)
    window.add_child(PpPlace.new(@at, @shown ? @make.call : CrymbleUI::Text.new("gone")))
    window
  end
end

private def pp_combo : CrymbleUI::Widget
  CrymbleUI::ComboBox.new(items: PP_ITEMS, selected: 0, width: 100.0, id: "c")
end

private def pp_multi : CrymbleUI::Widget
  CrymbleUI::MultiComboBox.new(items: PP_ITEMS, selected: Set(Int32).new, width: 100.0, id: "c") { |_s| }
end

# A bar with one menu, its items wide
private def pp_menubar : CrymbleUI::Widget
  bar = CrymbleUI::MenuBar.new(id: "bar")
  menu = CrymbleUI::Menu.new("M", id: "m")
  4.times { |i| menu.add_child(CrymbleUI::MenuItem.new("A rather long menu item #{i}", id: "mi_#{i}") { }) }
  bar.add_child(menu)
  bar
end

private def pp_place(width : Int32, height : Int32, at : {Float64, Float64}, &make : -> CrymbleUI::Widget) : {CrymbleUI::Testing::Driver, PpPlaceApp}
  app = PpPlaceApp.new(width, height, CrymbleUI::Vec2.new(*at), &make)
  ui = CrymbleUI::Testing::Driver.new(app, width, height)
  {ui, app}
end

private def pp_window(ui : CrymbleUI::Testing::Driver) : CrymbleUI::Window
  ui.app.root.not_nil!.as(CrymbleUI::Window)
end

private def pp_popups(ui : CrymbleUI::Testing::Driver) : Array(CrymbleUI::Popup)
  pp_window(ui).overlays.compact_map(&.as?(CrymbleUI::Popup))
end

private def pp_the_popup(ui : CrymbleUI::Testing::Driver) : CrymbleUI::Popup
  popups = pp_popups(ui)
  popups.size.should eq(1)
  popups.first
end

# The window's rect, where popups are placed (window space)
private def pp_area(ui : CrymbleUI::Testing::Driver) : CrymbleUI::Rect
  CrymbleUI::Rect.new(CrymbleUI::Vec2.zero, pp_window(ui).bounds.size)
end

private def pp_inside?(rect : CrymbleUI::Rect, area : CrymbleUI::Rect) : Bool
  rect.x >= area.x && rect.y >= area.y && rect.right <= area.right && rect.bottom <= area.bottom
end

# Open the widget's popup the way a user does - a click on it, through the App - and settle
private def pp_open(ui : CrymbleUI::Testing::Driver, id : String) : CrymbleUI::Popup
  click_at(ui.app, pp_center(ui.find(id).viewport_bounds))
  ui.settle
  popup = pp_the_popup(ui)
  # its first child: the popup itself paints nothing but its border, and into a layer of its own
  assert_rendered(popup.children.first, "the open popup")
  popup
end

# A new frame laid out from the root (what any re-layout of the window does), settled
private def pp_relayout(ui : CrymbleUI::Testing::Driver) : Nil
  ui.app.root.not_nil!.mark_needs_layout
  ui.settle
end

private def pp_center(rect : CrymbleUI::Rect) : CrymbleUI::Vec2
  CrymbleUI::Vec2.new(rect.x + rect.width / 2, rect.y + rect.height / 2)
end

describe "a combo's list lies inside the window" do
  {"ComboBox" => ->{ pp_combo }, "MultiComboBox" => ->{ pp_multi }}.each do |kind, make|
    it "#{kind} near the right edge: its list ends at the window's edge, below its box, and its last item is clickable there" do
      ui, _app = pp_place(600, 400, {450.0, 50.0}) { make.call }
      box = ui.find("c").viewport_bounds
      list = pp_open(ui, "c").viewport_bounds
      (box.x + list.width).should be > 600.0 # the regime: at its box's x, the list would run past the edge
      pp_inside?(list, pp_area(ui)).should be_true
      list.right.should eq(600.0)  # pulled in just as far as needed
      list.y.should eq(box.bottom) # still below its box
      last = pp_the_popup(ui).as(CrymbleUI::ComboBoxPopup).item_widgets.last.viewport_bounds
      pp_inside?(last, pp_area(ui)).should be_true
      click_at(ui.app, pp_center(last))
      ui.settle
      pp_popups(ui).should be_empty
      picked = ui.find("c")
      case picked
      when CrymbleUI::ComboBox      then picked.selected_value.should eq(PP_ITEMS.last)
      when CrymbleUI::MultiComboBox then picked.selected.should eq(Set{PP_ITEMS.size - 1})
      end
    end

    it "#{kind} low in a window: its list opens above its box when only above fits" do
      ui, _app = pp_place(600, 300, {50.0, 240.0}) { make.call }
      box = ui.find("c").viewport_bounds
      list = pp_open(ui, "c").viewport_bounds
      (box.bottom + list.height).should be > 300.0 # the regime: below does not fit
      list.bottom.should eq(box.y)
      list.x.should eq(box.x)
      pp_inside?(list, pp_area(ui)).should be_true
    end

    it "#{kind} in a window too short for either side: on the side with more room, clamped inside" do
      # above has more room: the list is pulled down to the window's top
      ui, _app = pp_place(600, 200, {50.0, 100.0}) { make.call }
      box = ui.find("c").viewport_bounds
      list = pp_open(ui, "c").viewport_bounds
      (box.y - list.height).should be < 0.0         # the regime: above does not fit
      (box.bottom + list.height).should be > 200.0  # nor below
      (box.y).should be > (200.0 - box.bottom)      # above has more room
      pp_inside?(list, pp_area(ui)).should be_true
      list.y.should eq(0.0)
      # below has more room: the list is pulled up to the window's bottom
      ui, _app = pp_place(600, 200, {50.0, 30.0}) { make.call }
      box = ui.find("c").viewport_bounds
      list = pp_open(ui, "c").viewport_bounds
      (box.y - list.height).should be < 0.0
      (box.bottom + list.height).should be > 200.0
      (200.0 - box.bottom).should be > box.y
      pp_inside?(list, pp_area(ui)).should be_true
      list.bottom.should eq(200.0)
    end
  end

  it "a list taller than the window starts at its top, capped to it" do
    ui, _app = pp_place(600, 90, {50.0, 30.0}) { pp_combo }
    list = pp_open(ui, "c").viewport_bounds
    list.y.should eq(0.0)
    list.height.should be <= 90.0
  end

  it "control: a list that fits opens exactly below its box, at its x, and stays there over rebuilds" do
    ui, app = pp_place(600, 400, {50.0, 50.0}) { pp_combo }
    box = ui.find("c").viewport_bounds
    list = pp_open(ui, "c").viewport_bounds
    list.y.should eq(box.bottom)
    list.x.should eq(box.x)
    3.times do
      app.request_rebuild
      ui.settle
      pp_the_popup(ui).viewport_bounds.should eq(list)
    end
  end

  it "control: a list flipped above stays flipped over rebuilds (no jump)" do
    ui, app = pp_place(600, 300, {50.0, 240.0}) { pp_multi }
    list = pp_open(ui, "c").viewport_bounds
    list.bottom.should eq(ui.find("c").viewport_bounds.y) # the regime: flipped
    3.times do
      app.request_rebuild
      ui.settle
      pp_the_popup(ui).viewport_bounds.should eq(list)
    end
  end

  it "control: a box a rebuild moves takes its open list with it" do
    ui, app = pp_place(600, 400, {50.0, 50.0}) { pp_combo }
    pp_open(ui, "c")
    app.at = CrymbleUI::Vec2.new(200.0, 80.0)
    app.request_rebuild
    ui.settle
    box = ui.find("c").viewport_bounds
    list = pp_the_popup(ui).viewport_bounds
    {list.x, list.y}.should eq({box.x, box.bottom})
  end

  it "the window shrinking under an open list keeps it inside, and it then rests there" do
    ui, _app = pp_place(600, 400, {300.0, 50.0}) { pp_combo }
    list = pp_open(ui, "c").viewport_bounds
    (list.right).should be > 380.0 # the regime: the shrink cuts through the open list
    ui.renderer.resize(380, 140)
    ui.settle
    list = pp_the_popup(ui).viewport_bounds
    pp_inside?(list, pp_area(ui)).should be_true
    3.times do
      pp_relayout(ui)
      pp_the_popup(ui).viewport_bounds.should eq(list)
    end
  end

  it "an open list leaves with the box it hangs from (a rebuild drops the box), the keyboard with it" do
    ui, app = pp_place(600, 400, {50.0, 50.0}) { pp_combo }
    pp_open(ui, "c")
    field = pp_the_popup(ui).as(CrymbleUI::ComboBoxPopup).text_input
    CrymbleUI::Widget.focus_manager.focused_widget.should be(field) # the regime: the keyboard is in the list
    app.shown = false
    app.request_rebuild
    ui.settle
    pp_popups(ui).should be_empty
    CrymbleUI::Widget.focus_manager.focused_widget.should be_nil # no focus scope above the box: nobody holds it
  end

  it "an open list leaves with the box its app removes from the tree; no focus scope above it, so nobody holds the keyboard" do
    ui, _app = pp_place(600, 400, {50.0, 50.0}) { CrymbleUI::VStack.new.tap(&.add_child(pp_combo)) }
    pp_open(ui, "c")
    field = pp_the_popup(ui).as(CrymbleUI::ComboBoxPopup).text_input
    CrymbleUI::Widget.focus_manager.focused_widget.should be(field) # the regime: the keyboard is in the list
    box = ui.find("c")
    box.parent.not_nil!.remove_child(box)
    ui.settle
    pp_popups(ui).should be_empty
    CrymbleUI::Widget.focus_manager.focused_widget.should be_nil
  end
end

# A grid of combo cells, long enough to wheel a cell out of it
private class PpComboCells
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    200
  end

  def col_count : Int32
    2
  end

  # column 0 MultiComboBoxes, column 1 ComboBoxes
  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    return CrymbleUI::ComboBox.new(items: PP_ITEMS, selected: 0, id: "combo_#{row}_#{col}") if col == 1
    CrymbleUI::MultiComboBox.new(items: PP_ITEMS, selected: Set(Int32).new, id: "multi_#{row}_#{col}") { |_s| }
  end
end

# The grid in the window's body, or in a panel
private class PpComboGridApp < CrymbleUI::App
  def initialize(@in_panel : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("G", 600, 400)
    grid = CrymbleUI::VirtualMatrix.new(PpComboCells.new, id: "grid")
    if @in_panel
      panel = CrymbleUI::WindowPanel.new("P", 0.0, 0.0, 600.0, 400.0, id: "p")
      panel.add_child(grid)
      window.add_child(panel)
    else
      window.add_child(grid)
    end
    window
  end
end

# Open cell (1, col)'s list from the keyboard, as a user does in a grid (col 1: a ComboBox, col 0: a MultiComboBox)
private def pp_open_cell(in_panel : Bool, col : Int32 = 1) : {CrymbleUI::Testing::Driver, CrymbleUI::Widget, CrymbleUI::TextInput}
  ui = CrymbleUI::Testing::Driver.new(PpComboGridApp.new(in_panel), 600, 400)
  ui.focus_cell("grid", 1, col)
  ui.press("Enter")
  ui.settle
  field = pp_the_popup(ui).as(CrymbleUI::ComboBoxPopup).text_input # the regime: the cell's list is open
  CrymbleUI::Widget.focus_manager.focused_widget.should be(field)  # the keyboard in its filter field
  {ui, ui.find(col == 1 ? "combo_1_1" : "multi_1_0"), field}
end

# Three wheel notches down, below the list: the grid scrolls the open cell out. The list closes in the frame its cell
# leaves - inside the grid's flush, in the middle of the frame's layer walk - and its layers are not painted again:
# a layer painted after it closed would show the closed list one more frame, on a surface nothing holds
private def pp_wheel_out(ui : CrymbleUI::Testing::Driver, combo : CrymbleUI::Widget) : Nil
  layers = [] of CrymbleUI::Layer
  pp_the_popup(ui).each_layer_in_subtree { |layer| layers << layer }
  layers.should_not be_empty
  layers.each { |layer| layer.backend.should_not be_nil } # painted while open
  closing_frames = 0
  3.times do
    was_open = !pp_popups(ui).empty?
    ui.app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -10.0), CrymbleUI::Vec2.new(300.0, 390.0))
    ui.renderer.render_frame(ui.app)
    if was_open && pp_popups(ui).empty? # the frame that closed it
      closing_frames += 1
      layers.each { |layer| layer.backend.should be_nil }
    end
    ui.settle
  end
  closing_frames.should eq(1) # the regime: one frame closed the list
  combo.widget_in_tree?(pp_window(ui)).should be_false # the cell left the grid
  layers.each { |layer| layer.backend.should be_nil }
end

describe "a combo's list in a grid cell" do
  # The keyboard was on the closed list's field, which left with the box: it goes to the nearest focus scope the box
  # was in that is still in the window - the grid - at the end of that frame, never to the box, which left too
  it "collapses when the wheel scrolls its cell out of the grid; in a panel the keyboard goes back to the grid" do
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    ui, combo, field = pp_open_cell(in_panel: true)
    pp_wheel_out(ui, combo)
    pp_popups(ui).should be_empty
    ui.focused_id.should eq("grid")
    CrymbleUI::Widget.focus_manager.type_char('x', ui.app) # typed after the scroll: never into the closed list's field
    field.value.should eq("")
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq(swallowed)
  end

  it "collapses when the wheel scrolls its cell out of the grid; in the window's body the keyboard goes back to the grid" do
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    ui, combo, _field = pp_open_cell(in_panel: false)
    pp_wheel_out(ui, combo)
    pp_popups(ui).should be_empty
    ui.focused_id.should eq("grid")
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq(swallowed)
  end

  it "a MultiComboBox cell's list collapses the same way" do
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    ui, multi, _field = pp_open_cell(in_panel: false, col: 0)
    pp_wheel_out(ui, multi)
    pp_popups(ui).should be_empty
    ui.focused_id.should eq("grid")
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq(swallowed)
  end

  # The cell leaves inside the grid's flush (an adapter announces it), in the middle of the frame's layer walk: the
  # closed list's layers are not painted again - a layer painted after it closed would composite the closed list one
  # more frame, on a surface nothing holds
  it "collapses when its adapter invalidates the open cell, and the frame that closes it paints none of its layers" do
    ui, combo, _field = pp_open_cell(in_panel: false)
    layers = [] of CrymbleUI::Layer
    pp_the_popup(ui).each_layer_in_subtree { |layer| layers << layer }
    layers.should_not be_empty
    ui.find("grid").as(CrymbleUI::VirtualMatrix).adapter.not_nil!.invalidate_cell!(1, 1)
    pp_popups(ui).should_not be_empty # the regime: the close is the frame's (the grid's flush), not the announcement's
    ui.renderer.render_frame(ui.app)
    pp_popups(ui).should be_empty
    combo.widget_in_tree?(pp_window(ui)).should be_false
    layers.each { |layer| layer.backend.should be_nil }
    CrymbleUI::SurfaceCensus.strays.should be_empty
    ui.focused_id.should eq("grid")
  end

  it "a wheel that keeps the cell in the grid keeps its list open, and the list follows the cell" do
    ui, combo, field = pp_open_cell(in_panel: false)
    cell_before = combo.viewport_bounds.position
    layer_before = pp_the_popup(ui).layer.not_nil!.bounds.position
    ui.app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(300.0, 390.0))
    ui.settle
    combo.widget_in_tree?(pp_window(ui)).should be_true
    popup = pp_the_popup(ui)
    list = popup.viewport_bounds
    {list.x, list.y}.should eq({combo.viewport_bounds.x, combo.viewport_bounds.bottom})
    # composited there too: its layer moved as far as the cell did
    moved = combo.viewport_bounds.y - cell_before.y
    moved.should be < 0.0 # the regime: the cell moved up
    popup.layer.not_nil!.bounds.position.should eq(CrymbleUI::Vec2.new(layer_before.x, layer_before.y + moved))
    CrymbleUI::Widget.focus_manager.focused_widget.should be(field)
  end

  # A column widened under an open list cannot happen: the press on a column grip is a press outside the list,
  # and that closes it before any drag
  it "closes on the press that starts a column resize" do
    ui, _combo, _field = pp_open_cell(in_panel: false)
    grid = ui.find("grid").as(CrymbleUI::VirtualMatrix)
    list = pp_the_popup(ui).viewport_bounds
    grip = CrymbleUI::Vec2.new(grid.viewport_bounds.x + grid.placed_col_start(1), grid.viewport_bounds.y + 5.0)
    list.contains_point(grip).should be_false # outside the list
    ui.app.handle_mouse_down(grip)
    pp_popups(ui).should be_empty
    ui.app.handle_mouse_up(grip)
  end
end

describe "a menu's dropdown lies inside the window" do
  it "near the right edge: the dropdown ends at the window's edge, below its menu" do
    ui, _app = pp_place(400, 300, {330.0, 40.0}) { pp_menubar }
    menu = ui.find("m").viewport_bounds
    dropdown = pp_open(ui, "m").viewport_bounds
    (menu.x + dropdown.width).should be > 400.0 # the regime
    pp_inside?(dropdown, pp_area(ui)).should be_true
    dropdown.right.should eq(400.0)
    dropdown.y.should eq(menu.bottom)
  end

  it "low in the window: the dropdown opens above its menu when only above fits" do
    ui, _app = pp_place(400, 240, {20.0, 190.0}) { pp_menubar }
    menu = ui.find("m").viewport_bounds
    dropdown = pp_open(ui, "m").viewport_bounds
    (menu.bottom + dropdown.height).should be > 240.0 # the regime
    dropdown.bottom.should eq(menu.y)
    dropdown.x.should eq(menu.x)
  end

  it "control: a dropdown that fits opens below its menu, at its x" do
    ui, _app = pp_place(600, 400, {20.0, 40.0}) { pp_menubar }
    menu = ui.find("m").viewport_bounds
    dropdown = pp_open(ui, "m").viewport_bounds
    {dropdown.x, dropdown.y}.should eq({menu.x, menu.bottom})
  end

  it "the window shrinking under an open dropdown keeps it inside" do
    ui, _app = pp_place(600, 400, {300.0, 40.0}) { pp_menubar }
    dropdown = pp_open(ui, "m").viewport_bounds
    dropdown.right.should be > 420.0 # the regime
    ui.renderer.resize(420, 300)
    ui.settle
    pp_inside?(pp_the_popup(ui).viewport_bounds, pp_area(ui)).should be_true
  end

  it "a rebuild that drops an open menu removes its dropdown" do
    ui, app = pp_place(600, 400, {50.0, 40.0}) { pp_menubar }
    pp_open(ui, "m")
    app.shown = false
    app.request_rebuild
    ui.settle
    pp_popups(ui).should be_empty
  end

  it "a menu its app removes from the tree takes its dropdown with it" do
    ui, _app = pp_place(600, 400, {50.0, 40.0}) { pp_menubar }
    pp_open(ui, "m")
    ui.find("bar").remove_child(ui.find("m"))
    ui.settle
    pp_popups(ui).should be_empty
  end

  it "control: a rebuild that keeps an open menu keeps one dropdown, below it" do
    ui, app = pp_place(600, 400, {50.0, 40.0}) { pp_menubar }
    pp_open(ui, "m")
    app.request_rebuild
    ui.settle
    menu = ui.find("m").viewport_bounds
    dropdown = pp_the_popup(ui).viewport_bounds
    {dropdown.x, dropdown.y}.should eq({menu.x, menu.bottom})
  end
end

# A popup asked for at a point: core's context menu (a targeted Popup on the window's overlays) and the DSL's
# popup(x:, y:) in a container spanning the window's right part
private class PpTargetApp < CrymbleUI::App
  def initialize(@at : {Float64, Float64}, @dsl : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window("T", 400, 300) do
      if @dsl
        hstack do
          vstack(id: "left") { text("a left column wide enough to leave the right one narrow") }
          expanded do
            vstack(id: "right") do
              popup(x: @at[0], y: @at[1], width: 220.0, id: "p") { text("a wide popup") }
            end
          end
        end
      end
    end
  end
end

describe "a targeted popup lies inside the window" do
  it "control: a context menu (an overlay asked for near the bottom-right corner) is clamped inside, also after a shrink" do
    ui = CrymbleUI::Testing::Driver.new(PpTargetApp.new({0.0, 0.0}, dsl: false), 400, 300)
    popup = CrymbleUI::Popup.new(padding: 4.0, id: "context_menu")
    popup.target_x = 390.0
    popup.target_y = 290.0
    popup.add_child(CrymbleUI::MenuItem.new("Copy") { })
    pp_window(ui).add_overlay(popup)
    pp_relayout(ui) # as core's build adds it: the rebuild lays it out
    (390.0 + popup.viewport_bounds.width).should be > 400.0 # the regime
    pp_inside?(popup.viewport_bounds, pp_area(ui)).should be_true
    ui.renderer.resize(300, 200)
    ui.settle
    pp_inside?(popup.viewport_bounds, pp_area(ui)).should be_true
  end

  it "an overlay laid out where it is (no anchor, no target), past the corner, is clamped inside" do
    ui = CrymbleUI::Testing::Driver.new(PpTargetApp.new({0.0, 0.0}, dsl: false), 400, 300)
    popup = CrymbleUI::Popup.new(width: 120.0, height: 80.0, id: "laid_out")
    popup.bounds = CrymbleUI::Rect.new(350.0, 260.0, 0.0, 0.0)
    pp_window(ui).add_overlay(popup)
    pp_relayout(ui)
    (350.0 + 120.0).should be > 400.0 # the regime
    pp_inside?(popup.viewport_bounds, pp_area(ui)).should be_true
    popup.viewport_bounds.position.should eq(CrymbleUI::Vec2.new(280.0, 220.0))
  end

  it "a DSL popup wider than the container it is in, asked for past the corner, is still inside the window" do
    ui = CrymbleUI::Testing::Driver.new(PpTargetApp.new({390.0, 290.0}, dsl: true), 400, 300)
    right = ui.find("right").viewport_bounds
    popup = ui.find("p").viewport_bounds
    popup.width.should be > right.width # the regime: wider than its container
    pp_inside?(popup, pp_area(ui)).should be_true
  end
end

describe "an open popup's layout" do
  it "reads its anchor's place a bounded number of steps per layout" do
    ui, _app = pp_place(600, 400, {300.0, 50.0}) { pp_combo }
    pp_open(ui, "c")
    CrymbleUI::Widget::Counters.absolute_bounds_count = 0
    pp_relayout(ui)
    # Measured 104 (92 before popups placed themselves: the anchor's rect is read in the popup's layout and by the
    # frame's follow, which also walks the anchor's clips once - visible_bounds, 4). A second anchor read per placement
    # makes it 110.
    CrymbleUI::Widget::Counters.absolute_bounds_count.should be <= 104
  end

  it "costs a bounded number of steps on a frame where nothing changed (its anchor followed every frame)" do
    ui, _app = pp_place(600, 400, {300.0, 50.0}) { pp_combo }
    pp_open(ui, "c")
    CrymbleUI::Widget::Counters.absolute_bounds_count = 0
    ui.renderer.render_frame(ui.app)
    # Measured 61 (the follow's anchor read, its clip walk - visible_bounds, 4 - and the anchor-in-window check, besides
    # the frame's own walks)
    CrymbleUI::Widget::Counters.absolute_bounds_count.should be <= 61
  end
end

# Its child at a size the app sets (tight)
private class PpSized < CrymbleUI::Widget
  property size : CrymbleUI::Size

  def initialize(@size : CrymbleUI::Size, child : CrymbleUI::Widget)
    super()
    add_child(child)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @size
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, @size)
    @children.first.layout(CrymbleUI::BoxConstraints.tight(@size), CrymbleUI::Vec2.zero)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A grid of combo cells in a targeted popup (an overlay of the window), at a size the app sets
private def pp_open_cell_in_popup : {CrymbleUI::Testing::Driver, CrymbleUI::Popup, PpSized}
  ui = CrymbleUI::Testing::Driver.new(PpTargetApp.new({0.0, 0.0}, dsl: false), 600, 400)
  outer = CrymbleUI::Popup.new(id: "outer")
  outer.target_x = 10.0
  outer.target_y = 10.0
  sized = PpSized.new(CrymbleUI::Size.new(400.0, 300.0), CrymbleUI::VirtualMatrix.new(PpComboCells.new, id: "grid"))
  outer.add_child(sized)
  pp_window(ui).add_overlay(outer)
  pp_relayout(ui)
  ui.focus_cell("grid", 14, 1)
  ui.press("Enter")
  ui.settle
  pp_popups(ui).size.should eq(2) # the regime: the cell's list is open, over the popup holding the grid
  {ui, outer, sized}
end

describe "popups inside popups" do
  it "a popup whose layout lets go of an open list's cell: the list closes, and is not laid out after it closed" do
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    ui, outer, sized = pp_open_cell_in_popup
    sized.size = CrymbleUI::Size.new(400.0, 40.0) # the grid shows its first rows only: cell (14, 1) leaves it
    sized.mark_needs_layout
    ui.settle
    pp_popups(ui).should eq([outer])
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq(swallowed)
  end
end
describe "a popup's window" do
  it "a popup laid out in no window raises: every popup lies in a window" do
    popup = CrymbleUI::Popup.new(width: 50.0, height: 20.0, id: "alone")
    popup.target_x = 10.0
    popup.target_y = 10.0
    expect_raises(Exception, /window/) do
      popup.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(200.0, 200.0)), CrymbleUI::Vec2.zero)
    end
  end

  it "a menu whose dropdown its app removed from the window is closed: told as its window tells every anchor" do
    ui, _app = pp_place(600, 400, {50.0, 40.0}) { pp_menubar }
    popup = pp_open(ui, "m")
    menu = ui.find("m").as(CrymbleUI::Menu)
    pp_window(ui).remove_overlay(popup)
    menu.open?.should be_false
    menu.items.all?(&.parent.same?(menu)).should be_true # its items are back, whole, for the next open
    menu.close                                           # nothing left to close
  end
end

# Two panels, the back one's field holding the keyboard
private class PpPanelsApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("P", 600, 400) do
      window_panel("Front", 0.0, 0.0, 300.0, 200.0, id: "front") { text_input(value: "", id: "f_front") { |_v| } }
      window_panel("Back", 300.0, 0.0, 300.0, 200.0, id: "back") { text_input(value: "", id: "f_back") { |_v| } }
    end
  end
end

describe "a keyboard whose holder left its tree" do
  it "is handed to the panel in front when the holder's panel left with it, as after a rebuild that closes it" do
    ui = CrymbleUI::Testing::Driver.new(PpPanelsApp.new, 600, 400)
    ui.click("f_back")
    ui.focused_id.should eq("f_back") # the regime
    back = ui.find("back")
    back.parent.not_nil!.remove_child(back)
    ui.settle
    ui.focused_id.should eq("f_front")
  end

  it "a list that closes and hands the keyboard back to its box gives the frame's end nothing to reconcile" do
    ui, _app = pp_place(600, 400, {50.0, 50.0}) { pp_combo }
    pp_open(ui, "c")
    ui.find("c").as(CrymbleUI::ComboBox).collapse # what Escape or a pick does
    pp_popups(ui).should be_empty # the regime: the list closed, its field left, the keyboard back on its box
    ui.focused_id.should eq("c")
    ui.app.finish_frame.should be_false # the keyboard is where it should be: no work, no frame
  end
end

# The back panel holds a field that stays and a stack whose field holds the keyboard
private class PpCutApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property cut_shown = true

  def build : CrymbleUI::Widget
    window("C", 600, 400) do
      window_panel("Front", 0.0, 0.0, 300.0, 200.0, id: "front") { text_input(value: "", id: "f_front") { |_v| } }
      window_panel("Back", 300.0, 0.0, 300.0, 200.0, id: "back") do
        vstack do
          text_input(value: "", id: "f_stay") { |_v| }
          vstack(id: "cut") { text_input(value: "", id: "f_cut") { |_v| } } if @cut_shown
        end
      end
    end
  end
end

# WHO GETS THE KEYBOARD WHEN ITS HOLDER'S CHAIN IS CUT: the nearest focus scope above the cut that is still in the
# tree; else, when the holder was in a panel, the panel in front (the holder's own while it stays: the keyboard's panel
# is the front one); else nobody. Where the cut is - the panel, or a stack inside it; by app code or by a rebuild - is
# not part of the rule.
describe "a keyboard whose holder's chain is cut" do
  it "a stack inside the keyboard's panel removed by its app: the panel, still in front, takes the keyboard" do
    ui = CrymbleUI::Testing::Driver.new(PpCutApp.new, 600, 400)
    ui.click("f_cut")
    ui.focused_id.should eq("f_cut") # the regime
    cut = ui.find("cut")
    cut.parent.not_nil!.remove_child(cut)
    ui.settle
    ui.focused_id.should eq("f_stay")
  end

  it "control: the same stack left out by a rebuild - the panel takes the keyboard the same way" do
    app = PpCutApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 600, 400)
    ui.click("f_cut")
    ui.focused_id.should eq("f_cut") # the regime
    app.cut_shown = false
    app.request_rebuild
    ui.settle
    ui.focused_id.should eq("f_stay")
  end

  it "control: a holder that leaves and comes back within the frame gives its end nothing to reconcile" do
    ui = CrymbleUI::Testing::Driver.new(PpCutApp.new, 600, 400)
    ui.click("f_cut")
    field = ui.find("f_cut")
    stack = field.parent.not_nil!
    stack.remove_child(field)
    stack.add_child(field)
    CrymbleUI::Widget.focus_manager.focused_widget.should be(field)
    ui.app.finish_frame.should be_false
  end
end

describe "a combo with no window above it" do
  it "raises when it opens, as a popup laid out in no window does: its list has nowhere to lie" do
    {pp_combo, pp_multi}.each do |box|
      root = CrymbleUI::VStack.new
      root.add_child(box)
      app = TestApp.new
      app.root_widget = root
      root.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(400.0, 300.0)), CrymbleUI::Vec2.zero)
      at = box.viewport_bounds.center
      app.handle_mouse_down(at)
      expect_raises(Exception, /window/) { app.handle_mouse_up(at) }
    end
  end
end

# The back panel holds a field that stays and a stack with a combo; the window's body a combo in a scroll view
private class PpCutComboApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property cut_shown = true

  def build : CrymbleUI::Widget
    window("C", 600, 400) do
      window_panel("Back", 300.0, 160.0, 300.0, 230.0, id: "back") do
        vstack do
          text_input(value: "", id: "f_stay") { |_v| }
          vstack(id: "cut") { widget(CrymbleUI::ComboBox.new(items: PP_ITEMS, selected: 0, width: 100.0, id: "c")) } if @cut_shown
        end
      end
      scroll_view(id: "sv", max_height: 120.0) do
        vstack(spacing: 4.0) do
          widget(CrymbleUI::ComboBox.new(items: PP_ITEMS, selected: 0, width: 100.0, id: "c_sv"))
          30.times { |i| text("tail #{i}") }
        end
      end
    end
  end
end

describe "a keyboard whose holder's chain is cut - through an open list" do
  it "a rebuild leaving out the box whose list holds the keyboard, in a panel: the panel takes it, as app code's removal" do
    {true, false}.each do |by_rebuild|
      app = PpCutComboApp.new
      ui = CrymbleUI::Testing::Driver.new(app, 600, 400)
      pp_open(ui, "c")
      CrymbleUI::Widget.focus_manager.focused_widget.should be_a(CrymbleUI::TextInput) # the regime: the list's field
      if by_rebuild
        app.cut_shown = false
        app.request_rebuild
      else
        cut = ui.find("cut")
        cut.parent.not_nil!.remove_child(cut)
      end
      ui.settle
      pp_popups(ui).should be_empty
      ui.focused_id.should eq("f_stay")
    end
  end
end

describe "an open list whose anchor is no longer shown" do
  it "closes when the box's panel is closed while the list is open (control: the list of a shown box stays)" do
    {true, false}.each do |close|
      ui = CrymbleUI::Testing::Driver.new(PpCutComboApp.new, 600, 400)
      pp_open(ui, "c")
      ui.find("back").as(CrymbleUI::WindowPanel).close if close
      ui.settle
      pp_popups(ui).empty?.should eq(close)
    end
  end

  it "closes when a scroll takes its box out of the scroll view's view (control: one that keeps it in view keeps it)" do
    {3.0, 0.2}.each do |notches|
      ui = CrymbleUI::Testing::Driver.new(PpCutComboApp.new, 600, 400)
      pp_open(ui, "c_sv")
      view = ui.find("sv").viewport_bounds # wheeled at its right end: the list hangs over its left
      ui.app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -notches), CrymbleUI::Vec2.new(view.right - 10.0, view.y + view.height / 2))
      ui.settle
      shown = !ui.find("c_sv").visible_bounds.nil?
      pp_popups(ui).empty?.should eq(!shown)
      shown.should eq(notches < 1.0) # the regime: three notches take the box out of view, a fifth of one does not
    end
  end
end

describe "a menu bar's hover-to-open mode" do
  it "ends when its open menu leaves the tree: hovering a sibling opens nothing unasked" do
    ui = CrymbleUI::Testing::Driver.new(MenusTwoApp.new, 800, 600)
    click_at(ui.app, pp_center(ui.find("m_a").viewport_bounds))
    ui.settle
    ui.find("m_a").as(CrymbleUI::Menu).open?.should be_true # the regime
    a = ui.find("m_a")
    a.parent.not_nil!.remove_child(a)
    ui.settle
    ui.app.handle_mouse_move(ui.find("m_b").viewport_bounds.center)
    ui.settle
    ui.find("m_b").as(CrymbleUI::Menu).open?.should be_false
  end
end

private class MenusTwoApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      menubar do
        menu("A", id: "m_a") { menu_item("One", id: "mi_one") { } }
        menu("B", id: "m_b") { menu_item("Two", id: "mi_two") { } }
      end
    end
  end
end
