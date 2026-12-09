require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"
require "../../src/testing/configurable_matrix_adapter"

# A DISABLED WIDGET DOES NOT ACT, AND A SHORTCUT IS A CLICK. Every way a user activates a widget - the mouse, Enter or
# Space on the widget holding the keyboard, the shortcut it shows - goes through the widget's trigger_click, which acts
# only when the widget is enabled. A disabled widget never takes the keyboard (a click on it leaves the keyboard where
# it was); one disabled while it holds the keyboard keeps it and hears nothing, and Tab moves on from where it is. A
# greyed button's or menu item's shortcut does nothing and leaves the chord to the next handler; an enabled one's does
# what a click does (a checkable item's check cycles, a plain item closes its open menu). A press a shortcut or a
# built-in took is that press's whole effect: its text does nothing. Driven through real input (the App's mouse path,
# key events through KeyboardDispatch) on DSL apps that build new instances every time; every refusal beside its
# enabled control.

private class ActivationApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  getter disabled = Set(String).new
  getter fired = [] of String
  getter values = {"f" => "", "ti" => "abc", "after" => ""}
  property box_value = false

  private def gate(widget : CrymbleUI::Widget) : CrymbleUI::Widget
    widget.enabled = !@disabled.includes?(widget.id)
    widget
  end

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      register_shortcut("Alt+X") { @fired << "alt_x" }
      register_shortcut("F2") { @fired << "f2" }
      menubar do
        gate(menu("File", id: "m_file") do
          gate(menu_item("Save", "Ctrl+S", id: "mi_save") { @fired << "save" })
          gate(menu_item("Wrap", "Ctrl+W", checkable: true, id: "mi_wrap") { @fired << "wrap" })
          gate(menu_item("Note", "Ctrl+N", id: "mi_note") { @fired << "note" })
          bare = gate(menu_item("Bare", "Ctrl+B", id: "mi_bare")).as(CrymbleUI::MenuItem)
          bare.on_click_action = -> { @fired << "bare"; nil }
          zoom = gate(menu_item("Zoom in", "^+", id: "mi_zoom")).as(CrymbleUI::MenuItem)
          zoom.on_click_action = -> { CrymbleUI::FontSizing.zoom_in; @fired << "zoom"; nil }
        end)
      end
      vstack(spacing: 8.0) do
        text_input(value: @values["f"], id: "f") { |v| @values["f"] = v }
        gate(button("Export", shortcut: "Ctrl+E", id: "b_export") { @fired << "export" })
        button("To field", id: "b_to_f") { @fired << "to_f"; find("f").try(&.request_focus) }
        gate(checkbox("Box", checked: @box_value, id: "cb") { @box_value = !@box_value; @fired << "box" })
        gate(text_input(value: @values["ti"], id: "ti") { |v| @values["ti"] = v })
        text_input(value: @values["after"], id: "after") { |v| @values["after"] = v }
        mc = CrymbleUI::MultiComboBox.new(items: ["x", "y"], selected: Set(Int32).new, id: "mc") { |_s| @fired << "mc" }
        gate(mc)
        widget(mc)
        cbx = CrymbleUI::ComboBox.new(items: ["p", "q"], selected: 0, id: "cbx")
        cbx.on_filter = ->(_f : String) { @fired << "filter"; nil }
        gate(cbx)
        widget(cbx)
        recursive_grid(id: "grid") do
          gb = gate(button("Grid", shortcut: "Ctrl+G", id: "b_grid") { @fired << "grid" })
          [[gb, vstack { gate(button("Cell", shortcut: "Ctrl+K", id: "b_cell") { @fired << "cell" }) }]]
        end
      end
    end
  end
end

# The same shapes in a panel (panel context), beside a window-wide handler of the panel button's chord
private class PanelApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property enabled = false
  getter fired = [] of String

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      register_shortcut("Ctrl+P") { @fired << "global" }
      register_shortcut("Ctrl+Q") { @fired << "global_q" }
      window_panel("P", 50.0, 50.0, 400.0, 300.0, id: "panel") do
        register_shortcut("Enter") { @fired << "ok" }
        menubar do
          pm = menu("PFile", id: "pm") { menu_item("Quit", "Ctrl+Q", id: "pmi_quit") { @fired << "quit" } }
          pm.enabled = @enabled
        end
        vstack(spacing: 8.0) do
          b = button("Print", shortcut: "Ctrl+P", id: "b_print") { @fired << "print" }
          b.enabled = @enabled
          go = button("Go", id: "b_go") { @fired << "go" }
          go.enabled = @enabled
          recursive_grid(id: "pgrid") do
            gb = button("PGrid", shortcut: "Ctrl+J", id: "b_pgrid") { @fired << "pgrid" }
            gb.enabled = @enabled
            [[gb, vstack do
              cell = button("PCell", shortcut: "Ctrl+L", id: "b_pcell") { @fired << "pcell" }
              cell.enabled = @enabled
              cell
            end]]
          end
        end
      end
    end
  end
end

private def activation_app(disabled : Enumerable(String) = [] of String) : {CrymbleUI::Testing::Driver, ActivationApp}
  app = ActivationApp.new
  app.disabled.concat(disabled)
  ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
  app.request_rebuild # the app's actions register on the first rebuild after the renderer is up (a shown shortcut at its install)
  ui.settle
  {ui, app}
end

private def panel_app(enabled : Bool) : {CrymbleUI::Testing::Driver, PanelApp}
  app = PanelApp.new
  app.enabled = enabled
  ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
  app.request_rebuild
  ui.settle
  {ui, app}
end

# Disable (or enable) widgets by a rebuild, as an app does
private def rebuild_with(ui : CrymbleUI::Testing::Driver, app : ActivationApp, disabled : Enumerable(String)) : Nil
  app.disabled.clear
  app.disabled.concat(disabled)
  app.request_rebuild
  ui.settle
end

# Disabled in place by app code, as a handler does. The next frame closes an open list or dropdown whose box or menu
# no longer acts (the window's close rule); input that comes before it meets the list's own gate (its picks are its
# box's acts)
private def disable_now(ui : CrymbleUI::Testing::Driver, ids : Enumerable(String)) : Nil
  ids.each { |id| ui.find(id).enabled = false }
end

# The App's own mouse path: press and release on the widget's centre (what a user's click is)
private def mouse_click(ui : CrymbleUI::Testing::Driver, id : String) : Nil
  center = ui.find(id).viewport_bounds.center
  ui.app.handle_mouse_down(center)
  ui.app.handle_mouse_up(center)
  ui.settle
end

private def window_of(ui : CrymbleUI::Testing::Driver) : CrymbleUI::Window
  ui.app.root.not_nil!.as(CrymbleUI::Window)
end

private def combo_list(ui : CrymbleUI::Testing::Driver) : CrymbleUI::ComboBoxPopup?
  window_of(ui).overlays.find(&.is_a?(CrymbleUI::ComboBoxPopup)).try(&.as(CrymbleUI::ComboBoxPopup))
end

private def menu_dropdown(ui : CrymbleUI::Testing::Driver) : CrymbleUI::Popup?
  window_of(ui).overlays.find { |o| o.is_a?(CrymbleUI::Popup) && !o.is_a?(CrymbleUI::ComboBoxPopup) }.try(&.as(CrymbleUI::Popup))
end

private def zoom_steps(& : -> Nil) : Int32
  before = CrymbleUI::FontSizing.zoom_index
  yield
  CrymbleUI::FontSizing.zoom_index - before
ensure
  CrymbleUI::FontSizing.reset_zoom
end

private def texts(widget : CrymbleUI::Widget, bounds : CrymbleUI::Rect = widget.bounds) : Array(CrymbleUI::Color)
  widget.get_primitives(bounds).compact_map(&.as?(CrymbleUI::DrawText)).map(&.color)
end

private def non_texts(widget : CrymbleUI::Widget) : Array(String)
  widget.get_primitives(widget.bounds).reject(CrymbleUI::DrawText).map(&.inspect)
end

describe "a disabled widget does not act" do
  it "a disabled Checkbox clicked keeps its state and leaves the keyboard where it was (control: an enabled one toggles)" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["cb"])
      ui.click("f")
      ui.focused_id.should eq("f") # the regime: the field holds the keyboard
      mouse_click(ui, "cb")
      ui.checked?("cb").should eq(enabled)
      app.fired.count("box").should eq(enabled ? 1 : 0)
      ui.focused_id.should eq(enabled ? "cb" : "f")
    end
  end

  it "a Checkbox pressed, then disabled by a rebuild before the release, does not toggle (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      center = ui.find("cb").viewport_bounds.center
      ui.app.handle_mouse_down(center)
      rebuild_with(ui, app, enabled ? [] of String : ["cb"])
      ui.enabled?("cb").should eq(enabled) # the regime: the replacement is disabled
      ui.app.handle_mouse_up(center)
      ui.settle
      ui.checked?("cb").should eq(enabled)
      app.fired.count("box").should eq(enabled ? 1 : 0)
    end
  end

  it "a Checkbox holding the keyboard, disabled by a rebuild, ignores Space and Tab moves on from it (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      ui.press("Tab", on: "cb")
      ui.focused_id.should eq("ti") # the instrument: Tab from cb reaches ti, the next stop
      CrymbleUI::Widget.focus_manager.focus(ui.find("cb"))
      rebuild_with(ui, app, enabled ? [] of String : ["cb"])
      ui.focused_id.should eq("cb") # the regime: the disabled box still holds the keyboard
      ui.enabled?("cb").should eq(enabled)
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Space))
      ui.checked?("cb").should eq(enabled)
      ui.focused_id.should eq("cb") # nothing jumped elsewhere
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Tab))
      ui.focused_id.should eq("ti") # the next stop after it, not the first
    end
  end

  it "a TextInput holding the keyboard, disabled by a rebuild, takes no text and no edit key (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      ui.click("ti")
      ui.press("End")
      rebuild_with(ui, app, enabled ? [] of String : ["ti"])
      ui.focused_id.should eq("ti") # the regime
      ui.enabled?("ti").should eq(enabled)
      ui.keys(CrymbleUI::Testing::Keys.typed("x"))
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Backspace))
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Backspace))
      ui.text("ti").should eq(enabled ? "ab" : "abc")
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Tab))
      ui.focused_id.should eq("after") # Tab moves on from where it is
    end
  end

  it "a TextInput holding the keyboard, disabled by a rebuild, consumes no Escape - it hears none (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      ui.click("ti")
      ui.find("ti").consumes_escape?.should be_true # the instrument: an editing field uses its Escape
      rebuild_with(ui, app, enabled ? [] of String : ["ti"])
      ui.focused_id.should eq("ti") # the regime
      ui.find("ti").consumes_escape?.should eq(enabled)
    end
  end

  it "a disabled TextInput clicked leaves the keyboard on the field that held it, and typing reaches that field" do
    {false, true}.each do |enabled|
      ui, _app = activation_app(enabled ? [] of String : ["ti"])
      ui.click("f")
      mouse_click(ui, "ti")
      ui.focused_id.should eq(enabled ? "ti" : "f")
      ui.type("z")
      ui.text("f").should eq(enabled ? "" : "z")
      ui.text("ti").should eq(enabled ? "abcz" : "abc")
    end
  end

  it "a disabled ComboBox or MultiComboBox opens no list on a click, nor on Enter while it holds the keyboard (control: enabled)" do
    {"cbx", "mc"}.each do |id|
      {false, true}.each do |enabled|
        ui, app = activation_app(enabled ? [] of String : [id])
        mouse_click(ui, id)
        if enabled
          assert_rendered(combo_list(ui).not_nil!, "the enabled combo's list")
          ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Escape))
        end
        combo_list(ui).should be_nil
        rebuild_with(ui, app, [] of String)
        CrymbleUI::Widget.focus_manager.focus(ui.find(id))
        rebuild_with(ui, app, enabled ? [] of String : [id])
        ui.focused_id.should eq(id) # the regime
        ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Enter))
        (!combo_list(ui).nil?).should eq(enabled)
      end
    end
  end

  it "a disabled TextInput cell of a VirtualMatrix takes no text, clicked or typed at (control: an enabled cell)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(enabled ? nil : {2, 1}), 600, 400)
      before = ui.cell_text("grid", 2, 1)
      ui.click_cell("grid", 2, 1)
      ui.type("x")
      ui.press("Enter")
      ui.cell_text("grid", 2, 1).should eq(enabled ? "x" : before) # QuickEntry: the typed text replaces the value
    end
  end

  it "a VirtualMatrix cell disabled while it holds the grid's proxy hears nothing (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
      before = ui.cell_text("grid", 2, 1)
      ui.click_cell("grid", 2, 1)
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      cell = vm.proxy_focused_widget.not_nil! # the regime: the cell holds the proxy
      cell.enabled = enabled                  # the app greys the cell instance it shows
      ui.type("x")
      ui.press("Enter")
      ui.cell_text("grid", 2, 1).should eq(enabled ? "x" : before) # QuickEntry: the typed text replaces the value
    end
  end

  # The adapter's way: it paints the cell greyed and announces it. The invalidation ends the open edit as every
  # invalidation does (what was typed is the cell's value), and the repainted, disabled cell takes no more.
  it "a VirtualMatrix cell its adapter repaints disabled mid-edit takes no more text (control: repainted enabled)" do
    {false, true}.each do |enabled|
      adapter = DisablingAdapter.new(nil)
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(adapter), 600, 400)
      ui.click_cell("grid", 2, 1)
      ui.type("x")
      adapter.disabled = {2, 1} unless enabled
      adapter.invalidate_cell!(2, 1)
      ui.settle
      ui.cell_text("grid", 2, 1).should eq("x") # the regime: the edit so far is the cell's value
      ui.type("y")
      ui.press("Enter")
      ui.cell_text("grid", 2, 1).should eq(enabled ? "y" : "x") # re-armed in QuickEntry: "y" replaces
    end
  end
end

describe "a disabled widget does not act, by any gesture" do
  it "a disabled VirtualMatrix double-clicked activates no cell (control: an enabled one activates it, once)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      activated = [] of {Int32, Int32}
      vm.on_cell_activate = ->(cell : {Int32, Int32}) { activated << cell; true }
      vm.enabled = enabled
      at = vm.active_cells[{2, 1}].viewport_bounds.center
      2.times do # the App's mouse path: the Driver refuses a disabled grid
        ui.app.handle_mouse_down(at)
        ui.app.handle_mouse_up(at)
      end
      ui.settle
      activated.should eq(enabled ? [{2, 1}] : [] of {Int32, Int32})
    end
  end

  it "a disabled Menu does not open by hover while its bar's menus are active (control: an enabled one does)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(MenusApp.new, 800, 600)
      edit = ui.find("m_edit").as(CrymbleUI::Menu)
      edit.enabled = enabled
      mouse_click(ui, "m_file")
      ui.find("m_file").as(CrymbleUI::Menu).open?.should be_true # the regime: the bar's menus are active
      ui.app.handle_mouse_move(edit.viewport_bounds.center)
      ui.settle
      edit.open?.should eq(enabled)
    end
  end

  it "a VirtualMatrix disabled while it holds the keyboard, a cell mid-edit, consumes no Escape (control: enabled)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
      ui.click_cell("grid", 2, 1)
      ui.type("x")
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      ui.focused_id.should eq("grid") # the regime: the grid holds the keyboard
      vm.consumes_escape?.should be_true # the instrument: a cell mid-edit uses its Escape
      vm.enabled = enabled
      vm.consumes_escape?.should eq(enabled)
    end
  end
end

private class MenusApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      menubar do
        menu("File", id: "m_file") { menu_item("Save", id: "mi_save") { } }
        menu("Edit", id: "m_edit") { menu_item("Cut", id: "mi_cut") { } }
      end
    end
  end
end

# A grid of the adapter's TextInput cells; `disabled` names the cell painted greyed
private class DisablingAdapter < ConfigurableMatrixAdapter
  property disabled : {Int32, Int32}?

  def initialize(@disabled : {Int32, Int32}?)
    super(0, 0, 1, 1, 6, 3)
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    cell = super
    cell.enabled = {row, col} != @disabled
    cell
  end
end

private class GridApp < CrymbleUI::App
  def initialize(@adapter : DisablingAdapter)
    super()
  end

  def self.new(disabled : {Int32, Int32}?)
    new(DisablingAdapter.new(disabled))
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Grid", 600, 400)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "grid"))
    window
  end
end

# THE RAW GESTURES. A raw mouse handler hears a disabled widget's press too (a panel is still raised, a right-click
# still reaches its handler), but what the press would make the widget DO goes through the gate: a disabled panel does
# not maximize, move nor resize; a disabled grid moves no cursor and resizes no line; a disabled split moves no bar; a
# disabled source starts no drag and a disabled target takes no drop; a disabled cell activates nothing; the picks of
# a list are its box's acts, and a disabled box's open list picks nothing (as a disabled item in it).
private class RawApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  getter disabled = Set(String).new
  getter dropped = [] of String

  private def gate(widget : CrymbleUI::Widget) : CrymbleUI::Widget
    widget.enabled = !@disabled.includes?(widget.id)
    widget
  end

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      vstack(spacing: 8.0) do
        gate(split(ratios: [0.5, 0.5], id: "split") do
          text("Left")
          text("Right")
        end)
        hstack(spacing: 40.0) do
          source = CrymbleUI::DraggableBox.new(CrymbleUI::TextDragData.new("t"), id: "source")
          source.add_child(CrymbleUI::Text.new("Drag me"))
          gate(widget(source))
          zone = CrymbleUI::DropZoneBox.new(accept_types: ["text"], on_drop_handler: ->(_d : CrymbleUI::DragData, _p : CrymbleUI::Vec2) { @dropped << "zone"; nil }, id: "zone")
          zone.add_child(CrymbleUI::Text.new("Drop here"))
          gate(widget(zone))
        end
      end
      gate(window_panel("P", 300.0, 250.0, 300.0, 200.0, id: "panel") { text("In the panel") })
    end
  end
end

private def raw_app(disabled : Enumerable(String) = [] of String) : {CrymbleUI::Testing::Driver, RawApp}
  app = RawApp.new
  app.disabled.concat(disabled)
  ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
  {ui, app}
end

# The App's own mouse path: a press, a move to `to`, a release there
private def mouse_drag(ui : CrymbleUI::Testing::Driver, from : CrymbleUI::Vec2, to : CrymbleUI::Vec2) : Nil
  ui.app.handle_mouse_down(from)
  ui.app.handle_mouse_move(CrymbleUI::Vec2.new((from.x + to.x) / 2.0, (from.y + to.y) / 2.0))
  ui.app.handle_mouse_move(to)
  ui.app.handle_mouse_up(to)
  ui.settle
end

private def title_spot(panel : CrymbleUI::WindowPanel) : CrymbleUI::Vec2
  CrymbleUI::Vec2.new(panel.x + 60.0, panel.y + panel.title_bar_height / 2.0)
end

describe "a disabled widget does not act, by any raw gesture" do
  it "a disabled panel's title bar double-clicked does not maximize it (control: an enabled one maximizes)" do
    {false, true}.each do |enabled|
      ui, _app = raw_app(enabled ? [] of String : ["panel"])
      panel = ui.find("panel").as(CrymbleUI::WindowPanel)
      at = title_spot(panel)
      2.times do
        ui.app.handle_mouse_down(at)
        ui.app.handle_mouse_up(at)
      end
      ui.settle
      ui.find("panel").as(CrymbleUI::WindowPanel).maximized.should eq(enabled)
    end
  end

  it "a disabled panel dragged by its title bar or its edge neither moves nor resizes (control: enabled, it does)" do
    {false, true}.each do |enabled|
      ui, _app = raw_app(enabled ? [] of String : ["panel"])
      panel = ui.find("panel").as(CrymbleUI::WindowPanel)
      x, width = panel.x, panel.width
      at = title_spot(panel)
      mouse_drag(ui, at, CrymbleUI::Vec2.new(at.x - 50.0, at.y))
      edge = CrymbleUI::Vec2.new(panel.x + panel.width - 2.0, panel.y + panel.height / 2.0)
      mouse_drag(ui, edge, CrymbleUI::Vec2.new(edge.x + 40.0, edge.y))
      panel = ui.find("panel").as(CrymbleUI::WindowPanel)
      (panel.x != x).should eq(enabled)
      (panel.width != width).should eq(enabled)
    end
  end

  it "a disabled split's bar dragged moves nothing (control: enabled, the panes' share moves)" do
    {false, true}.each do |enabled|
      ui, _app = raw_app(enabled ? [] of String : ["split"])
      split = ui.find("split").as(CrymbleUI::SplitView)
      bar = split.children.find(&.is_a?(CrymbleUI::SplitBar)).not_nil!.viewport_bounds.center
      mouse_drag(ui, bar, CrymbleUI::Vec2.new(bar.x + 60.0, bar.y))
      (ui.find("split").as(CrymbleUI::SplitView).ratios != [0.5, 0.5]).should eq(enabled)
    end
  end

  it "a disabled source starts no drag, and a disabled target takes no drop (control: both enabled, it lands)" do
    [["source"], ["zone"], [] of String].each do |disabled|
      ui, app = raw_app(disabled)
      from = ui.find("source").viewport_bounds.center
      to = ui.find("zone").viewport_bounds.center
      ui.app.handle_mouse_down(from)
      ui.app.handle_mouse_move(CrymbleUI::Vec2.new(from.x + 30.0, from.y))
      ui.app.drag_manager.dragging?.should eq(!disabled.includes?("source"))
      ui.app.handle_mouse_move(to)
      ui.app.handle_mouse_up(to)
      ui.settle
      app.dropped.should eq(disabled.empty? ? ["zone"] : [] of String)
    end
  end

  it "a disabled grid pressed moves no cursor - a right-press still reaches its handler (control: enabled, it moves)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      menus = 0
      vm.on_right_click_handler = ->(_at : CrymbleUI::Vec2) { menus += 1; nil }
      vm.enabled = enabled
      start = vm.cursor_rc
      {CrymbleUI::MouseButton::Left, CrymbleUI::MouseButton::Right}.each_with_index do |button, i|
        at = vm.active_cells[{2 + i, 1}].viewport_bounds.center
        ui.app.handle_mouse_down(at, button)
        ui.app.handle_mouse_up(at, button)
        ui.settle
        ui.cursor("grid").should eq(enabled ? {2 + i, 1} : start)
      end
      menus.should eq(1)
    end
  end

  it "a disabled grid's column edge dragged resizes nothing (control: enabled, the column widens)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      vm.enabled = enabled
      width = vm.get_col_width(0)
      grip = CrymbleUI::Vec2.new(vm.viewport_bounds.x + vm.placed_col_start(1), vm.viewport_bounds.y + 5.0)
      mouse_drag(ui, grip, CrymbleUI::Vec2.new(grip.x + 40.0, grip.y))
      (vm.get_col_width(0) != width).should eq(enabled)
    end
  end

  it "a disabled cell in an enabled grid activates nothing, double-clicked or typed at (control: an enabled cell)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(enabled ? nil : {2, 1}), 600, 400)
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      activated = [] of {Int32, Int32}
      vm.on_cell_activate = ->(cell : {Int32, Int32}) { activated << cell; true }
      ui.double_click_cell("grid", 2, 1)
      ui.type("x")
      activated.should eq(enabled ? [{2, 1}, {2, 1}] : [] of {Int32, Int32})
    end
  end

  it "a checkable item of an open list picks nothing while it is disabled - a gutter click (control: an enabled one toggles)" do
    {false, true}.each do |enabled|
      ui, _app = activation_app
      mouse_click(ui, "mc")
      item = combo_list(ui).not_nil!.item_widgets[0]
      item.enabled = enabled
      gutter = CrymbleUI::Vec2.new(item.viewport_bounds.x + CrymbleUI::ComboBoxItem::GUTTER_WIDTH / 2.0, item.viewport_bounds.center.y)
      ui.app.handle_mouse_down(gutter)
      ui.app.handle_mouse_up(gutter)
      ui.settle
      ui.find("mc").as(CrymbleUI::MultiComboBox).selected.should eq(enabled ? Set{0} : Set(Int32).new)
    end
  end

  it "a MultiComboBox disabled while its list is open: the list picks nothing - a click, a gutter, Space (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      mouse_click(ui, "mc")
      disable_now(ui, enabled ? [] of String : ["mc"])
      list = combo_list(ui).not_nil! # the regime: the list is still open (no frame since)
      items = list.item_widgets
      gutter = CrymbleUI::Vec2.new(items[0].viewport_bounds.x + CrymbleUI::ComboBoxItem::GUTTER_WIDTH / 2.0, items[0].viewport_bounds.center.y)
      ui.app.handle_mouse_down(gutter)
      ui.app.handle_mouse_up(gutter)
      # the highlight to the second row, and Space toggles it (the list's field takes the keyboard: it is enabled) -
      # one batch, no frame before it
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Down) + [CrymbleUI::Testing::Keys.text(' ')])
      ui.find("mc").as(CrymbleUI::MultiComboBox).selected.size.should eq(enabled ? 2 : 0)
      ui.find("mc").as(CrymbleUI::MultiComboBox).popup_open?.should eq(enabled) # and a frame closed the disabled box's
    end
  end

  it "a ComboBox disabled while its list is open: the list picks nothing - a click on an item, Enter (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      mouse_click(ui, "cbx")
      disable_now(ui, enabled ? [] of String : ["cbx"])
      list = combo_list(ui).not_nil! # the regime: the list is still open (no frame since)
      ui.app.handle_mouse_down(list.item_widgets[1].viewport_bounds.center)
      ui.app.handle_mouse_up(list.item_widgets[1].viewport_bounds.center)
      ui.find("cbx").as(CrymbleUI::ComboBox).selected_index.should eq(enabled ? 1 : 0)
      next if enabled
      ui.keys(CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Down) + CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Enter))
      ui.find("cbx").as(CrymbleUI::ComboBox).selected_index.should eq(0)
      combo_list(ui).should be_nil # and the frame closed the disabled box's list
    end
  end
end

describe "the Driver refuses an act on a disabled widget, as click does" do
  it "a double-click on a disabled panel's title, a press of its close button, a drag from a disabled source" do
    ui, _app = raw_app(["panel", "source"])
    expect_raises(ArgumentError, "is disabled") { ui.double_click_title("panel") }
    expect_raises(ArgumentError, "is disabled") { ui.close_panel("panel") }
    expect_raises(ArgumentError, "is disabled") { ui.drag("source", onto: "zone") }
  end

  it "a drag of a disabled grid's cell" do
    ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
    ui.find("grid").enabled = false
    expect_raises(ArgumentError, "is disabled") { ui.drag_cell("grid", 2, 1, onto: {"grid", 3, 1}) }
  end
end

describe "a disabled widget does not act - the second sweep's paths" do
  it "a disabled Menu's items act on nothing: their shortcuts fire nothing (control: an enabled menu's fire)" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["m_file"])
      ui.press("Ctrl+S")
      app.fired.should eq(enabled ? ["save"] : [] of String)
    end
  end

  it "a Menu disabled while its dropdown is open: a click on its item fires nothing (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      mouse_click(ui, "m_file")
      disable_now(ui, enabled ? [] of String : ["m_file"])
      menu_dropdown(ui).should_not be_nil # the regime: the dropdown is still open (no frame since)
      mouse_click(ui, "mi_note")
      app.fired.should eq(enabled ? ["note"] : [] of String)
    end
  end

  it "a combo disabled while its list is open tells its app of no typing - on_filter (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      mouse_click(ui, "cbx")
      disable_now(ui, enabled ? [] of String : ["cbx"])
      combo_list(ui).should_not be_nil # the regime: still open (no frame since)
      ui.keys([CrymbleUI::Testing::Keys.text('q')]) # as typed: the list's field is its box's, it hears nothing then
      app.fired.includes?("filter").should eq(enabled)
    end
  end

  it "a panel disabled mid-drag of its title bar moves no further (control: kept enabled, it follows the mouse)" do
    {false, true}.each do |enabled|
      ui, app = raw_app
      panel = ui.find("panel").as(CrymbleUI::WindowPanel)
      x = panel.x
      at = title_spot(panel)
      ui.app.handle_mouse_down(at)
      app.disabled.concat(["panel"]) unless enabled
      app.request_rebuild
      ui.settle
      to = CrymbleUI::Vec2.new(at.x - 50.0, at.y)
      ui.app.handle_mouse_move(to)
      ui.app.handle_mouse_up(to)
      ui.settle
      (ui.find("panel").as(CrymbleUI::WindowPanel).x != x).should eq(enabled)
    end
  end

  it "a split disabled mid-drag of its bar moves it no further (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = raw_app
      bar = ui.find("split").children.find(&.is_a?(CrymbleUI::SplitBar)).not_nil!.viewport_bounds.center
      ui.app.handle_mouse_down(bar)
      app.disabled.concat(["split"]) unless enabled
      app.request_rebuild
      ui.settle
      to = CrymbleUI::Vec2.new(bar.x + 60.0, bar.y)
      ui.app.handle_mouse_move(to)
      ui.app.handle_mouse_up(to)
      ui.settle
      (ui.find("split").as(CrymbleUI::SplitView).ratios != [0.5, 0.5]).should eq(enabled)
    end
  end

  it "a grid disabled mid-resize of a column resizes it no further (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
      vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
      width = vm.get_col_width(0)
      grip = CrymbleUI::Vec2.new(vm.viewport_bounds.x + vm.placed_col_start(1), vm.viewport_bounds.y + 5.0)
      ui.app.handle_mouse_down(grip)
      vm.enabled = enabled
      to = CrymbleUI::Vec2.new(grip.x + 40.0, grip.y)
      ui.app.handle_mouse_move(to)
      ui.app.handle_mouse_up(to)
      ui.settle
      (vm.get_col_width(0) != width).should eq(enabled)
    end
  end

  it "Space on a grid's cell is one activation: its typed ' ' activates nothing more" do
    ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
    vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
    activated = [] of {Int32, Int32}
    vm.on_cell_activate = ->(cell : {Int32, Int32}) { activated << cell; true }
    ui.click_cell("grid", 2, 1)
    ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::Space), CrymbleUI::Testing::Keys.text(' ')])
    activated.should eq([{2, 1}])
  end

  it "the Driver moves no cursor of a disabled grid - a read, a right-click - as real input moves none" do
    ui = CrymbleUI::Testing::Driver.new(GridApp.new(nil), 600, 400)
    vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
    vm.enabled = false
    start = vm.cursor_rc
    ui.cell_text("grid", 2, 1)
    ui.cursor("grid").should eq(start)
    ui.right_click_cell("grid", 3, 1)
    ui.cursor("grid").should eq(start)
  end
end

# A menu item's act is its menu's too (one gate chain: the menu's, then the item's), whether the menu is open, closed
# or was opened and closed; closing is no act; a drag lasts only while its source acts
describe "a disabled widget does not act - an act's owner, a close, a drag in progress" do
  it "a Menu disabled while open, then closed by Escape: its item's shortcut fires nothing (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      mouse_click(ui, "m_file")
      disable_now(ui, enabled ? [] of String : ["m_file"])
      menu_dropdown(ui).should_not be_nil # the regime: still open (no frame since)
      ui.press("Escape")
      menu_dropdown(ui).should be_nil # the regime: closed
      ui.press("Ctrl+S")
      app.fired.should eq(enabled ? ["save"] : [] of String)
    end
  end

  it "an enabled item of a disabled menu is not clicked: trigger_click says so (control: an enabled menu's item is)" do
    {false, true}.each do |enabled|
      ui, _app = activation_app(enabled ? [] of String : ["m_file"])
      ui.find("mi_save").enabled?.should be_true # the regime: the item itself is enabled
      ui.find("mi_save").trigger_click.should eq(enabled)
    end
  end

  it "an enabled item of a disabled panel menu leaves its chord to the window's handler (control: enabled, it takes it)" do
    {false, true}.each do |enabled|
      ui, app = panel_app(enabled)
      ui.find("pmi_quit").enabled?.should be_true # the regime
      ui.press("Ctrl+Q")
      app.fired.should eq(enabled ? ["quit"] : ["global_q"])
    end
  end

  it "an enabled \"^+\" item of a disabled menu: its chord's typed '=' zooms, the built-in once (control: the item's action)" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["m_file"])
      steps = zoom_steps { ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::Equal, control: true), CrymbleUI::Testing::Keys.text('=')]) }
      steps.should eq(1)
      app.fired.should eq(enabled ? ["zoom"] : [] of String)
    end
  end

  it "the Driver refuses a click on an enabled item of a disabled menu, as on a disabled one" do
    ui, _app = activation_app(["m_file"])
    expect_raises(ArgumentError, "is disabled") { ui.click("mi_save") }
  end

  it "a Menu disabled while open closes by a click on its label - closing is no act (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = activation_app
      mouse_click(ui, "m_file")
      disable_now(ui, enabled ? [] of String : ["m_file"])
      menu_dropdown(ui).should_not be_nil # the regime: still open (no frame since)
      mouse_click(ui, "m_file")
      menu_dropdown(ui).should be_nil
    end
  end

  it "a drag whose source a rebuild disables ends, cancelled: no drop on release over a target (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = raw_app
      from = ui.find("source").viewport_bounds.center
      to = ui.find("zone").viewport_bounds.center
      ui.app.handle_mouse_down(from)
      ui.app.handle_mouse_move(CrymbleUI::Vec2.new(from.x + 30.0, from.y))
      ui.app.drag_manager.dragging?.should be_true # the regime: the drag is under way
      app.disabled.concat(["source"]) unless enabled
      app.request_rebuild
      ui.settle
      ui.app.drag_manager.dragging?.should eq(enabled)
      ui.app.handle_mouse_move(to)
      ui.app.handle_mouse_up(to)
      ui.settle
      app.dropped.should eq(enabled ? ["zone"] : [] of String)
    end
  end

  it "a drag whose source is disabled in place ends at the next move: no drop (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = raw_app
      from = ui.find("source").viewport_bounds.center
      to = ui.find("zone").viewport_bounds.center
      ui.app.handle_mouse_down(from)
      ui.app.handle_mouse_move(CrymbleUI::Vec2.new(from.x + 30.0, from.y))
      ui.app.drag_manager.dragging?.should be_true # the regime
      ui.find("source").enabled = enabled
      ui.app.handle_mouse_move(to)
      ui.app.drag_manager.dragging?.should eq(enabled)
      ui.app.handle_mouse_up(to)
      ui.settle
      app.dropped.should eq(enabled ? ["zone"] : [] of String)
    end
  end
end

private class PartsApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property enabled = true

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      vstack(spacing: 8.0) do
        t = tabs(id: "tabs") do
          tab("One") { text("first") }
          tab("Two") { text("second") }
        end
        t.enabled = @enabled
        n = tree_node("Node", id: "tn") { text("leaf") }
        n.enabled = @enabled
      end
    end
  end
end

# A widget's own parts act for it: a header's click is its Tabs' or its TreeNode's act; a built-in's act is its panel's
describe "a disabled widget does not act - through its parts, or a built-in" do
  it "a disabled Tabs does not switch by a click on its header (control: enabled)" do
    {false, true}.each do |enabled|
      app = PartsApp.new
      app.enabled = enabled
      ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
      header = ui.find("tabs").find_all(&.is_a?(CrymbleUI::TabHeader)).last
      ui.app.handle_mouse_down(header.viewport_bounds.center)
      ui.app.handle_mouse_up(header.viewport_bounds.center)
      ui.settle
      ui.find("tabs").as(CrymbleUI::Tabs).active.should eq(enabled ? 1 : 0)
    end
  end

  it "a disabled TreeNode does not toggle by a click on its header (control: enabled)" do
    {false, true}.each do |enabled|
      app = PartsApp.new
      app.enabled = enabled
      ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
      node_header = ui.find("tn").children.find(&.is_a?(CrymbleUI::TreeNodeHeader)).not_nil!
      ui.app.handle_mouse_down(node_header.viewport_bounds.center)
      ui.app.handle_mouse_up(node_header.viewport_bounds.center)
      ui.settle
      ui.find("tn").as(CrymbleUI::TreeNode).expanded.should eq(enabled)
    end
  end

  it "Ctrl+M does not maximize a disabled panel in front (control: an enabled one maximizes)" do
    {false, true}.each do |enabled|
      ui, _app = raw_app(enabled ? [] of String : ["panel"])
      panel = ui.find("panel").as(CrymbleUI::WindowPanel)
      ui.app.handle_mouse_down(title_spot(panel)) # the raise (no act): the panel is in front
      ui.app.handle_mouse_up(title_spot(panel))
      ui.settle
      ui.app.root.not_nil!.find_topmost_panel.should be(ui.find("panel")) # the regime
      ui.press("Ctrl+M")
      ui.find("panel").as(CrymbleUI::WindowPanel).maximized.should eq(enabled)
    end
  end
end

describe "a shortcut is a click" do
  it "a greyed button's and menu item's shortcut does nothing (control: an enabled one fires once)" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["mi_save", "b_export"])
      ui.press("Ctrl+S")
      ui.press("Ctrl+E")
      app.fired.should eq(enabled ? ["save", "export"] : [] of String)
    end
  end

  it "a greyed panel button's shortcut leaves the chord to the window's handler (control: enabled, it takes it)" do
    {false, true}.each do |enabled|
      ui, app = panel_app(enabled)
      CrymbleUI::Widget.focus_manager.keyboard_panel(ui.app.root.not_nil!).should be(ui.find("panel")) # the regime
      ui.press("Ctrl+P")
      app.fired.should eq(enabled ? ["print"] : ["global"])
    end
  end

  it "Enter on a button disabled while it holds the keyboard does nothing - no dialog Ok either (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = panel_app(true)
      CrymbleUI::Widget.focus_manager.focus(ui.find("b_go"))
      app.enabled = enabled
      app.request_rebuild
      ui.settle
      ui.focused_id.should eq("b_go") # the regime
      ui.press("Enter")
      app.fired.should eq(enabled ? ["go"] : [] of String)
    end
  end

  it "a recursive_grid button's shortcut - and a grid cell's vstack button's - is live, and not when disabled" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["b_grid", "b_cell"])
      ui.press("Ctrl+G")
      ui.press("Ctrl+K")
      app.fired.should eq(enabled ? ["grid", "cell"] : [] of String)
    end
  end

  it "a recursive_grid in a panel registers its buttons' shortcuts with the panel, and not when disabled" do
    {false, true}.each do |enabled|
      ui, app = panel_app(enabled)
      ui.press("Ctrl+J")
      ui.press("Ctrl+L")
      app.fired.should eq(enabled ? ["pgrid", "pcell"] : [] of String)
    end
  end

  it "a checkable item's shortcut cycles its check as a click does, its menu closed and open (it stays open)" do
    ui, app = activation_app
    ui.checked?("mi_wrap").should be_false
    ui.press("Ctrl+W")
    app.fired.should eq(["wrap"])
    ui.checked?("mi_wrap").should be_true
    ui.click("m_file")
    assert_rendered(ui.find("mi_wrap"), "the open menu's item") # the regime: the menu is open
    ui.press("Ctrl+W")
    app.fired.should eq(["wrap", "wrap"])
    ui.checked?("mi_wrap").should be_false
    menu_dropdown(ui).should_not be_nil
  end

  it "a plain item's shortcut on its open menu fires once and closes the menu, as a click on it does" do
    ui, app = activation_app
    ui.click("m_file")
    menu_dropdown(ui).should_not be_nil # the regime
    ui.press("Ctrl+N")
    app.fired.should eq(["note"])
    menu_dropdown(ui).should be_nil
  end

  it "a block-less item with an action answers its shortcut" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["mi_bare"])
      ui.press("Ctrl+B")
      app.fired.should eq(enabled ? ["bare"] : [] of String)
    end
  end

  it "a \"^+\" item whose action zooms: its chord (Ctrl+Equal, then the typed '=') zooms once (disabled: the built-in once)" do
    {false, true}.each do |enabled|
      ui, app = activation_app(enabled ? [] of String : ["mi_zoom"])
      steps = zoom_steps { ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::Equal, control: true), CrymbleUI::Testing::Keys.text('=')]) }
      steps.should eq(1)
      app.fired.should eq(enabled ? ["zoom"] : [] of String)
    end
  end

  it "a key built-in's press takes its text too: Ctrl+Num+ (then the typed '+') zooms once" do
    ui, _app = activation_app
    steps = zoom_steps { ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::Add, control: true), CrymbleUI::Testing::Keys.text('+')]) }
    steps.should eq(1)
  end

  it "a press Space activates types nothing: a button whose action puts the keyboard on a field leaves no ' ' there" do
    ui, app = activation_app
    CrymbleUI::Widget.focus_manager.focus(ui.find("b_to_f"))
    ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::Space), CrymbleUI::Testing::Keys.text(' ')])
    app.fired.should eq(["to_f"])
    ui.focused_id.should eq("f") # the regime: the action moved the keyboard
    ui.text("f").should eq("")
  end

  it "a taken press takes only its own text: a character that arrives after it on its own (a tool's, an IME's) types" do
    ui, app = activation_app
    ui.click("f")
    ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::X, alt: true), CrymbleUI::Testing::Keys.text('x'),
             CrymbleUI::Testing::Keys.text('q')])
    app.fired.should eq(["alt_x"])
    ui.text("f").should eq("q")
  end

  it "a taken press that makes no text takes none: after F2 (a shortcut) and its release, a lone character types" do
    ui, app = activation_app
    ui.click("f")
    ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::F2), CrymbleUI::Testing::Keys.released(SF::Keyboard::Key::F2),
             CrymbleUI::Testing::Keys.text('q')])
    app.fired.should eq(["f2"])
    ui.text("f").should eq("q")
  end

  it "a shortcut's press types nothing: Alt+X fires its handler and no 'x' reaches the field (control: unregistered Alt+Y types)" do
    ui, app = activation_app
    ui.click("f")
    ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::X, alt: true), CrymbleUI::Testing::Keys.text('x')])
    app.fired.should eq(["alt_x"])
    ui.text("f").should eq("")
    ui.keys([CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Key::Y, alt: true), CrymbleUI::Testing::Keys.text('y')])
    ui.text("f").should eq("y")
  end
end

describe "a disabled control's text is dimmed" do
  it "a disabled Checkbox dims its label as a disabled Button dims its text; its box and mark keep theirs" do
    ui, app = activation_app
    enabled_texts = texts(ui.find("cb"))
    enabled_rest = non_texts(ui.find("cb"))
    rebuild_with(ui, app, ["cb", "b_export"])
    cb = ui.find("cb")
    texts(cb).size.should eq(1)
    texts(cb).first.a.should be < enabled_texts.first.a
    button_text = texts(ui.find("b_export")).first # a disabled Button's text, same theme text colour
    texts(cb).first.should eq(cb.as(CrymbleUI::Checkbox).text_color.with_alpha(button_text.a))
    non_texts(cb).should eq(enabled_rest)
  end

  it "a disabled MultiComboBox dims its text as a disabled ComboBox does" do
    ui, app = activation_app
    enabled_text = texts(ui.find("mc")).first
    rebuild_with(ui, app, ["mc"])
    combo = CrymbleUI::ComboBox.new(items: ["x"], id: "c")
    combo.enabled = false
    texts(ui.find("mc")).should eq([texts(combo, ui.find("mc").bounds).first])
    texts(ui.find("mc")).first.a.should be < enabled_text.a
  end
end

# In a def, so the macro runs once every class of the binary is declared (top-level code expands in file order)
# Per method the base class owns, the widgets (and the modules they include) that define it again
private def base_rule_definers : Hash(String, Array(String))
  {% begin %}
    {% found = {"trigger_click" => [] of StringLiteral, "act" => [] of StringLiteral, "acts?" => [] of StringLiteral, "consumes_escape?" => [] of StringLiteral} %}
    {% for c in CrymbleUI::Widget.all_subclasses %}
      {% for t in [c] + c.ancestors.select(&.module?) %}
        {% for name, list in found %}
          {% if t.methods.any? { |m| m.name == name } && !list.includes?(t.stringify) %}
            {% list << t.stringify %}
          {% end %}
        {% end %}
      {% end %}
    {% end %}
    {
      {% for name, list in found %}
        {{name}} => [{{ list.splat }}] of String,
      {% end %}
    }
  {% end %}
end

describe "the enabled gate is the base class's" do
  it "Widget#act is the one gate and Widget#trigger_click a click through it: no widget, nor a module one includes, defines either (a widget's action is its on_click, an act chains up its acts_within)" do
    base_rule_definers["trigger_click"].should eq([] of String)
    base_rule_definers["act"].should eq([] of String)
    base_rule_definers["acts?"].should eq([] of String)
  end

  it "Widget#consumes_escape? holds the keyboard rule: no widget defines it (an editor answers uses_escape?)" do
    base_rule_definers["consumes_escape?"].should eq([] of String)
  end
end
