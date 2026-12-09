require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"
require "../../src/testing/configurable_matrix_adapter"

# A WIDGET ACTS ONLY IF IT AND ITS WHOLE CHAIN ACT: its parent, a popup's anchor - a disabled container disables its
# subtree (as Qt and GTK do). Whether it takes the keyboard (a Tab stop, focus), whether it is dimmed, and what the
# Driver says it is, all read that one answer. And A SHOWN SHORTCUT FOLLOWS THE TREE: a widget showing a shortcut
# registers it as it enters the tree and lets it go as it leaves, however it was made or when its shortcut was set; a
# chord several widgets show goes to the first of them that acts; a key built-in applies only when no shown shortcut
# takes its chord. Driven through real input (the App's mouse path, key events through KeyboardDispatch), every
# refusal beside its enabled control.

private class StructureApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property box_enabled = true
  property tabs_enabled = true
  property later_save_enabled = true
  property show_extra_menu = true
  getter fired = [] of String

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      menubar do
        menu("File", id: "m_file") do
          menu_item("Save", "Ctrl+S", id: "mi_save") { @fired << "save" }
          menu_item("Note", "Ctrl+N", id: "mi_note") { @fired << "note" }
          menu_item("Big", "^M", id: "mi_big") { @fired << "big" }
        end
        if @show_extra_menu
          menu("Extra", id: "m_extra") { menu_item("Extra", "Ctrl+X", id: "mi_extra") { @fired << "extra" } }
        end
      end
      vstack(spacing: 8.0) do
        box = vstack(id: "box") do
          button("Inner", shortcut: "Ctrl+I", id: "b_inner") { @fired << "inner" }
          checkbox("Inner box", checked: false, id: "cb_inner") { @fired << "cb_inner" }
        end
        box.enabled = @box_enabled
        widget(CrymbleUI::Button.new("Raw", shortcut: "Ctrl+R", id: "b_raw") { @fired << "raw" })
        button("Late", id: "b_late") { @fired << "late" }
        later = button("Save too", shortcut: "Ctrl+S", id: "b_save_too") { @fired << "save_too" }
        later.enabled = @later_save_enabled
        t = tabs(id: "tabs") do
          tab("One") { text("first") }
          tab("Two") { text("second") }
        end
        t.enabled = @tabs_enabled
      end
      window_panel("P", 400.0, 300.0, 300.0, 200.0, id: "panel") { text("In the panel") }
    end
  end
end

private def structure_app(& : StructureApp ->) : {CrymbleUI::Testing::Driver, StructureApp}
  app = StructureApp.new
  yield app
  ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
  app.request_rebuild # the app's actions register on the first rebuild after the renderer is up (a shown shortcut at its install)
  ui.settle
  {ui, app}
end

private def structure_app : {CrymbleUI::Testing::Driver, StructureApp}
  structure_app { }
end

private def press_and_release(ui : CrymbleUI::Testing::Driver, widget : CrymbleUI::Widget) : Nil
  center = widget.viewport_bounds.center
  ui.app.handle_mouse_down(center)
  ui.app.handle_mouse_up(center)
  ui.settle
end

private def dropdown(ui : CrymbleUI::Testing::Driver) : CrymbleUI::Popup?
  ui.app.root.not_nil!.as(CrymbleUI::Window).overlays.find(&.is_a?(CrymbleUI::Popup)).try(&.as(CrymbleUI::Popup))
end

private def text_alphas(widget : CrymbleUI::Widget) : Array(UInt8)
  widget.get_primitives(widget.bounds).compact_map(&.as?(CrymbleUI::DrawText)).map(&.color.a)
end

describe "a widget acts only if its whole chain acts" do
  it "a button and a checkbox in a disabled container do not act - click, shortcut, Driver - and are dimmed (control: enabled)" do
    {false, true}.each do |enabled|
      ui, app = structure_app { |a| a.box_enabled = enabled }
      ui.find("b_inner").enabled?.should be_true # the regime: the widgets themselves are enabled
      press_and_release(ui, ui.find("b_inner"))
      press_and_release(ui, ui.find("cb_inner"))
      ui.press("Ctrl+I")
      app.fired.should eq(enabled ? ["inner", "cb_inner", "inner"] : [] of String)
      ui.enabled?("b_inner").should eq(enabled)
      (text_alphas(ui.find("b_inner")).first < 255).should eq(!enabled)
    end
  end

  it "a container disabled in place dims what it holds at once (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, _app = structure_app
      before = text_alphas(ui.find("b_inner")).first
      ui.find("box").enabled = enabled
      (text_alphas(ui.find("b_inner")).first < before).should eq(!enabled)
    end
  end

  it "a disabled Tabs' header is no Tab stop (control: enabled, it is one)" do
    {false, true}.each do |enabled|
      ui, _app = structure_app { |a| a.tabs_enabled = enabled }
      stops = CrymbleUI::FocusCycler.new.collect_focusable_widgets(ui.app.root.not_nil!)
      stops.any?(CrymbleUI::TabHeader).should eq(enabled)
      stops.any? { |w| w.id == "b_late" }.should be_true # the regime: the body's stops are collected
    end
  end

  it "an item of a menu disabled while open is dimmed and refuses; the Driver says it is disabled (control: kept enabled)" do
    {false, true}.each do |enabled|
      ui, app = structure_app
      ui.click("m_file")
      dropdown(ui).should_not be_nil # the regime: open
      item = ui.find("mi_note")
      before = text_alphas(item).first
      ui.find("m_file").enabled = enabled
      (text_alphas(item).first < before).should eq(!enabled)
      ui.enabled?("mi_note").should eq(enabled)
      press_and_release(ui, item)
      app.fired.should eq(enabled ? ["note"] : [] of String)
    end
  end

  it "a menu closes by a press on its label, acting or not, and that press opens nothing (control: a closed one opens)" do
    {false, true}.each do |enabled|
      ui, _app = structure_app
      press_and_release(ui, ui.find("m_file"))
      dropdown(ui).should_not be_nil # a press on a closed menu's label opens it (its click)
      ui.find("m_file").enabled = enabled
      press_and_release(ui, ui.find("m_file"))
      dropdown(ui).should be_nil
    end
  end
end

# A ComboBox cell: the grid's own child, its open list anchored to it
private class ComboCellAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  getter picked = [] of String

  def row_count : Int32
    3
  end

  def col_count : Int32
    2
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    return CrymbleUI::Text.new("#{row},#{col}") unless col == 1
    picked = @picked
    CrymbleUI::ComboBox.new(items: ["Apple", "Banana", "Cherry"], selected: 0, id: "combo_#{row}") do |_index, value|
      picked << value
      nil
    end
  end
end

private class ComboGridApp < CrymbleUI::App
  getter adapter = ComboCellAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Grid", 600, 400)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "grid"))
    window
  end
end

describe "a grid cell's open list is the grid's act too" do
  it "a ComboBox cell's open list in a grid disabled in place picks nothing (control: kept enabled)" do
    {false, true}.each do |enabled|
      app = ComboGridApp.new
      ui = CrymbleUI::Testing::Driver.new(app, 600, 400)
      ui.double_click_cell("grid", 1, 1)
      list = ui.app.root.not_nil!.as(CrymbleUI::Window).overlays.find(&.is_a?(CrymbleUI::ComboBoxPopup))
      list = list.not_nil!.as(CrymbleUI::ComboBoxPopup) # the regime: the cell's list is open
      ui.find("grid").enabled = enabled
      press_and_release(ui, list.item_widgets[2])
      app.adapter.picked.should eq(enabled ? ["Cherry"] : [] of String)
    end
  end
end

describe "a shown shortcut follows the tree" do
  it "a Button made by hand and added (widget(Button.new(shortcut: ...))) answers its shortcut" do
    ui, app = structure_app
    ui.press("Ctrl+R")
    app.fired.should eq(["raw"])
  end

  it "a shortcut set after the build answers, and the one it replaced no longer does" do
    ui, app = structure_app
    late = ui.find("b_late").as(CrymbleUI::Button)
    late.shortcut = "Ctrl+T"
    ui.press("Ctrl+T")
    late.shortcut = "Ctrl+Y"
    ui.press("Ctrl+T")
    ui.press("Ctrl+Y")
    app.fired.should eq(["late", "late"])
  end

  it "a chord two widgets show goes to the first that acts: the later disabled, the earlier fires; both acting, the earlier" do
    {false, true}.each do |later_enabled|
      ui, app = structure_app { |a| a.later_save_enabled = later_enabled }
      ui.press("Ctrl+S")
      app.fired.should eq(["save"])
    end
  end

  it "the first that acts: the earlier in a disabled menu, the later fires" do
    ui, app = structure_app
    ui.find("m_file").enabled = false
    ui.press("Ctrl+S")
    app.fired.should eq(["save_too"])
  end

  it "an item showing Ctrl+M runs its own action, and no panel maximizes (control: unshown, the built-in maximizes)" do
    ui, app = structure_app
    panel = ui.find("panel").as(CrymbleUI::WindowPanel)
    ui.app.root.not_nil!.find_topmost_panel.should be(panel) # the regime: a panel in front
    ui.press("Ctrl+M")
    app.fired.should eq(["big"])
    panel.maximized.should be_false
    ui.find("mi_big").as(CrymbleUI::MenuItem).shortcut = nil
    ui.press("Ctrl+M")
    panel.maximized.should be_true
    app.fired.should eq(["big"])
  end

  it "an item's shortcut answers after its menu was opened and closed (its chain is its menu again)" do
    ui, app = structure_app
    ui.click("m_file")
    ui.click("m_file")
    dropdown(ui).should be_nil # the regime: opened and closed
    ui.find("mi_note").parent.should be(ui.find("m_file"))
    ui.press("Ctrl+N")
    app.fired.should eq(["note"])
  end

  it "a widget moved under a disabled container is dimmed at once (its link is part of what its render read)" do
    ui, _app = structure_app
    raw = ui.find("b_raw")
    before = text_alphas(raw).first
    box = ui.find("box")
    box.enabled = false
    box.add_child(raw)
    (text_alphas(raw).first < before).should be_true
  end

  it "a popup cannot drop from a widget inside it (its chain would be a cycle)" do
    popup = CrymbleUI::Popup.new
    inner = CrymbleUI::Button.new("in")
    popup.add_child(inner)
    expect_raises(ArgumentError, "a cycle") { popup.anchor = inner }
  end

  # The cycle check starts at the anchor itself. Mutation: start above it (a popup anchored to itself is taken).
  it "a popup cannot drop from itself (its chain would be a cycle)" do
    popup = CrymbleUI::Popup.new
    expect_raises(ArgumentError, "a cycle") { popup.anchor = popup }
    popup.anchor.should be_nil
  end

  it "a menu the rebuild leaves out takes its closed items' shortcuts with it (control: kept, they answer)" do
    {false, true}.each do |kept|
      ui, app = structure_app
      ui.press("Ctrl+X")
      app.show_extra_menu = kept
      app.request_rebuild
      ui.settle
      ui.press("Ctrl+X")
      app.fired.should eq(kept ? ["extra", "extra"] : ["extra"])
    end
  end

  it "registration costs one step per shortcut widget per tree entry: none for a frame or a menu reopen" do
    ui, app = structure_app
    shown = 7 # mi_save, mi_note, mi_big, mi_extra, b_inner, b_raw, b_save_too
    steps = CrymbleUI::ShortcutManager.registration_steps
    5.times { app.root.not_nil!.mark_needs_render; ui.settle }
    ui.click("m_file")
    ui.click("m_file")
    dropdown(ui).should be_nil # the regime: opened and closed
    (CrymbleUI::ShortcutManager.registration_steps &- steps).should eq(0)
    app.request_rebuild
    ui.settle
    (CrymbleUI::ShortcutManager.registration_steps &- steps).should eq(2 * shown) # the old ones leave, the new enter
  end
end

private class PanelActionApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property panel_enabled = true
  getter fired = [] of String

  def build : CrymbleUI::Widget
    window("W", 800, 600) do
      register_shortcut("Ctrl+P") { @fired << "window" }
      p = window_panel("P", 50.0, 50.0, 300.0, 200.0, id: "panel") do
        register_shortcut("Ctrl+P") { @fired << "panel" }
        text("In the panel")
      end
      p.enabled = @panel_enabled
    end
  end
end

describe "an app's action is its context's act" do
  it "a disabled panel's registered action does nothing: the chord goes on to the window's (control: enabled)" do
    {false, true}.each do |enabled|
      app = PanelActionApp.new
      app.panel_enabled = enabled
      ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
      app.request_rebuild
      ui.settle
      CrymbleUI::Widget.focus_manager.keyboard_panel(ui.app.root.not_nil!).should be(ui.find("panel")) # the regime
      ui.press("Ctrl+P")
      app.fired.should eq([enabled ? "panel" : "window"])
    end
  end

  it "a disabled window's registered action does nothing either (control: the enabled window's runs)" do
    {false, true}.each do |enabled|
      app = PanelActionApp.new
      ui = CrymbleUI::Testing::Driver.new(app, 800, 600)
      app.request_rebuild
      ui.settle
      ui.find("panel").as(CrymbleUI::WindowPanel).close # the regime: no panel takes the chord - the window's turn
      ui.settle
      ui.app.root.not_nil!.enabled = enabled
      ui.press("Ctrl+P")
      app.fired.should eq(enabled ? ["window"] : [] of String)
    end
  end
end

# A grid's cells stand in its tree order by their place in the grid (row, then column) - not by when they came into
# view: a cell scrolled out and back keeps its rank, so a chord two cells show stays the upper one's.
# Mutation: VirtualMatrix without its rank_of (the order cells were materialized: the re-adopted row 0 goes last).
private class ChordCellsAdapter < ConfigurableMatrixAdapter
  getter fired = [] of Int32

  def initialize(rows = 40, cols = 2)
    super(0, 0, 1, 1, rows, cols)
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    return super unless col == 1
    CrymbleUI::Button.new("b#{row}", shortcut: "Ctrl+B") { @fired << row }
  end
end

private class ChordCellsApp < CrymbleUI::App
  getter adapter : ChordCellsAdapter

  def initialize(rows = 40, cols = 2)
    super()
    @adapter = ChordCellsAdapter.new(rows, cols)
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Grid", 600, 200)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "grid"))
    window
  end
end

describe "a chord several grid cells show" do
  it "goes to the upper cell, also after the upper one scrolled out and back" do
    app = ChordCellsApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 600, 200)
    vm = ui.find("grid").as(CrymbleUI::VirtualMatrix)
    ui.press("Ctrl+B")
    app.adapter.fired.should eq([0])
    vm.scroll_offset = CrymbleUI::Vec2.new(0.0, 300.0)
    ui.settle
    vm.widget_showing({0, 1}).should be_nil # the regime: row 0 out of view
    vm.scroll_offset = CrymbleUI::Vec2.new(0.0, 0.0)
    ui.settle
    ui.press("Ctrl+B")
    app.adapter.fired.should eq([0, 0])
  end

  # Mutation: rank a cell by row * cols + col (an Int32 product: a 50_000 x 50_000 grid overflows it at the press).
  it "ranks the cells of a grid larger than a row x column product holds" do
    app = ChordCellsApp.new(50_000, 50_000)
    ui = CrymbleUI::Testing::Driver.new(app, 600, 200)
    ui.focus_cell("grid", 49_990, 0)
    ui.press("Ctrl+B")
    app.adapter.fired.size.should eq(1)
    app.adapter.fired.first.should be > 49_000 # the upper cell in view
  end
end

# An app's action and a shown shortcut claiming one chord in one context are a DUPLICATE: tree order decides (the
# action stands where its context stands, before what it holds), and the one diagnostic for duplicates reports it -
# once per build, in a panel and in the window alike; none for another chord, none once the button is gone.
# Mutations: the diagnostic only between two actions (no report); the reported set not cleared with the actions (the
# second build reports nothing); the check during the build (the old tree's button: the gone-button build reports one).
private class DupApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property button_chord = "Ctrl+D"
  property button = true
  property second_action = false

  def initialize(@in_panel : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window("W", 600, 400) do
      if @in_panel
        window_panel("P", 10.0, 10.0, 300.0, 200.0, id: "p") { content }
      else
        content
      end
    end
  end

  private def content : Nil
    register_shortcut("Ctrl+D") { }
    register_shortcut("Ctrl+D") { } if @second_action
    button("Shown", shortcut: @button_chord, id: "b_shown") { } if @button
  end
end

describe "an app's action and a shown shortcut of one chord in one context" do
  {true, false}.each do |in_panel|
    it "are reported as a duplicate once per build (#{in_panel ? "a panel" : "the window"}; controls: another chord, no button)" do
      app = DupApp.new(in_panel)
      ui = CrymbleUI::Testing::Driver.new(app, 600, 400) # its renderer installs the manager
      manager = CrymbleUI::Widget.shortcut_manager
      found = -> {
        before = manager.duplicates_found
        app.request_rebuild # the actions register on a rebuild after the renderer is up
        ui.settle
        manager.duplicates_found - before
      }
      found.call.should eq(1)
      found.call.should eq(1) # each build once, not twice
      app.button_chord = "Ctrl+E"
      found.call.should eq(0)
      app.button_chord = "Ctrl+D"
      app.button = false
      found.call.should eq(0)
      app.second_action = true # two actions of one chord and context: the same report
      found.call.should eq(1)
    end
  end

  # The other two ways the two meet. Mutations: install_root without its check; register outside a build without it.
  it "are reported when a tree is installed as it is (build_tree), and when an action is registered outside a build" do
    app = DupApp.new(false)
    ui = CrymbleUI::Testing::Driver.new(app, 600, 400)
    manager = CrymbleUI::Widget.shortcut_manager
    before = manager.duplicates_found
    app.build_tree # the manager is up: the build registers its action, the install meets the button
    ui.settle
    (manager.duplicates_found - before).should eq(1)
    app.button = false
    app.request_rebuild
    ui.settle # the button gone, its action alone
    before = manager.duplicates_found
    manager.register("Ctrl+D", CrymbleUI::ShortcutContext::Global, nil) { } # beside the build's own: a duplicate
    (manager.duplicates_found - before).should eq(1)
    manager.register("Ctrl+F", CrymbleUI::ShortcutContext::Global, nil) { } # another chord: nothing more
    (manager.duplicates_found - before).should eq(1)
  end
end
