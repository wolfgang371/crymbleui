require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"

# A WIDGET THAT IS NOT SHOWN DOES NOT ACT (as in Qt): a hidden Tabs page, a collapsed TreeNode's children, a closed
# panel's widgets - acts? is "enabled along the chain AND shown along the chain", read by the keyboard, the Driver and
# the shortcuts. Among the widgets of one context that act, TREE ORDER decides a chord several show (the active panel
# first, then the window), whatever order they entered in. A PRESS GOES TO THE PANEL HOLDING THE KEYBOARD (else the
# front one), then the window: another panel's shortcuts never get it - and a popup's panel is its anchor's, so a
# combo list's field holding the keyboard keeps its panel's shortcuts live. A SHOWN SHORTCUT IS REGISTERED ONLY WHILE
# ITS WIDGET IS IN THE LIVE TREE (under the root an App holds): a detached subtree registers nothing, and a trigger
# without a panel is the live root's window's. Driven through real input (key events through KeyboardDispatch).

private class ShownApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property active_tab = 0
  property node_expanded = false
  getter fired = [] of String

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      vstack(spacing: 8.0) do
        button("First", id: "b_first") { @fired << "first" }
        button("Second", shortcut: "Ctrl+K", id: "b_second") { @fired << "second" }
        tabs(id: "tabs", active: @active_tab) do
          tab("One") do
            button("On one", shortcut: "Ctrl+G", id: "b_one") { @fired << "one" }
            button("Only one", shortcut: "Ctrl+H", id: "b_only_one") { @fired << "only_one" }
          end
          tab("Two") { button("On two", shortcut: "Ctrl+G", id: "b_two") { @fired << "two" } }
        end
        tree_node("Node", expanded: @node_expanded, id: "node") do
          button("In node", shortcut: "Ctrl+J", id: "b_node") { @fired << "node" }
        end
      end
    end
  end
end

private def shown_app(& : ShownApp ->) : {CrymbleUI::Testing::Driver, ShownApp}
  app = ShownApp.new
  yield app
  ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
  app.request_rebuild # the app's actions register on the first rebuild after the renderer is up (a shown shortcut at its install)
  ui.settle
  {ui, app}
end

describe "a widget that is not shown does not act" do
  it "a chord two Tabs pages show goes to the page in view (control: the other page in view, its own)" do
    {0, 1}.each do |active|
      ui, app = shown_app { |a| a.active_tab = active }
      ui.find("tabs").as(CrymbleUI::Tabs).active.should eq(active) # the regime
      ui.press("Ctrl+G")
      app.fired.should eq([active == 0 ? "one" : "two"])
    end
  end

  it "a hidden page's widget does not act: its shortcut fires nothing, the Driver says so (control: in view, it acts)" do
    {0, 1}.each do |active|
      ui, app = shown_app { |a| a.active_tab = active }
      ui.find("b_only_one").enabled?.should be_true # the regime: the widget itself is enabled
      ui.press("Ctrl+H")
      app.fired.should eq(active == 0 ? ["only_one"] : [] of String)
      ui.enabled?("b_only_one").should eq(active == 0)
    end
  end

  it "a collapsed TreeNode's child does not act (control: expanded, it acts)" do
    {false, true}.each do |expanded|
      ui, app = shown_app { |a| a.node_expanded = expanded }
      ui.press("Ctrl+J")
      app.fired.should eq(expanded ? ["node"] : [] of String)
      ui.enabled?("b_node").should eq(expanded)
    end
  end

  it "a hidden widget takes no keyboard: a hidden page's button is no Tab stop (control: in view, it is one)" do
    {0, 1}.each do |active|
      ui, _app = shown_app { |a| a.active_tab = active }
      ui.find("b_only_one").takes_keyboard?.should eq(active == 0)
    end
  end

  it "a hidden page keeps its dim state: a page shown again is drawn as it was (a guard: not shown is not dimmed)" do
    ui, _app = shown_app { |a| a.active_tab = 1 }
    widget = ui.find("b_only_one")
    hidden = widget.get_primitives(widget.bounds).compact_map(&.as?(CrymbleUI::DrawText)).map(&.color.a)
    ui.find("tabs").as(CrymbleUI::Tabs).active = 0
    ui.settle
    shown = widget.get_primitives(widget.bounds).compact_map(&.as?(CrymbleUI::DrawText)).map(&.color.a)
    hidden.should eq(shown)
    shown.first.should eq(255) # the instrument: an enabled button's text is not dimmed
  end
end

describe "a chord several widgets show goes to the first in tree order" do
  it "a widget earlier in the tree whose shortcut was set later takes the chord (entry order would say the later)" do
    ui, app = shown_app { }
    ui.press("Ctrl+K")
    app.fired.should eq(["second"]) # the regime: only the second shows it
    ui.find("b_first").as(CrymbleUI::Button).shortcut = "Ctrl+K"
    ui.press("Ctrl+K")
    app.fired.should eq(["second", "first"])
  end
end

private class TwoPanelsApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  getter fired = [] of String

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      window_panel("Shapes A", 20.0, 20.0, 300.0, 200.0, id: "pa") do
        button("Delete A", shortcut: "Ctrl+D", id: "b_a") { @fired << "a" }
      end
      window_panel("Shapes B", 400.0, 20.0, 300.0, 200.0, id: "pb") do
        button("Delete B", shortcut: "Ctrl+D", id: "b_b") { @fired << "b" }
      end
    end
  end
end

describe "a press goes to the keyboard's panel, then the window - never another panel's" do
  # a guard: green before this rule was written down, pinned so it stays
  it "two panels show one chord: only the front (keyboard) panel's fires; the other raised, the other's" do
    app = TwoPanelsApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
    app.request_rebuild
    ui.settle
    root = ui.app.root.not_nil!
    front = CrymbleUI::Widget.focus_manager.keyboard_panel(root).not_nil!
    other = front.same?(ui.find("pa")) ? ui.find("pb").as(CrymbleUI::WindowPanel) : ui.find("pa").as(CrymbleUI::WindowPanel)
    ui.press("Ctrl+D")
    app.fired.should eq([front.id == "pa" ? "a" : "b"])
    ui.press_title(other.id.not_nil!)
    ui.settle
    CrymbleUI::Widget.focus_manager.keyboard_panel(root).should be(other) # the regime: the other in front now
    ui.press("Ctrl+D")
    app.fired.should eq([front.id == "pa" ? "a" : "b", other.id == "pa" ? "a" : "b"])
  end
end

private class DialogComboApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  getter fired = [] of String
  getter picked = [] of String

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      window_panel("Dialog", 50.0, 50.0, 400.0, 300.0, id: "dialog") do
        register_shortcut("Ctrl+U") { @fired << "dialog_u" }
        register_shortcut("Escape") { @fired << "dialog_escape" }
        register_shortcut("Enter") { @fired << "dialog_enter" }
        combo_box(["Apple", "Banana", "Cherry"], id: "combo") { |_, item| @picked << item }
      end
    end
  end
end

private def dialog_with_list_open : {CrymbleUI::Testing::Driver, DialogComboApp}
  app = DialogComboApp.new
  ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
  app.request_rebuild
  ui.settle
  dc_open(ui)
  {ui, app}
end

# The combo opens on its press and release (App's mouse path), and its list's field takes the keyboard
private def dc_open(ui : CrymbleUI::Testing::Driver) : Nil
  center = ui.find("combo").viewport_bounds.center
  ui.app.handle_mouse_down(center)
  ui.app.handle_mouse_up(center)
  ui.settle
  list = ui.app.root.not_nil!.as(CrymbleUI::Window).overlays.find(&.is_a?(CrymbleUI::ComboBoxPopup)).not_nil! # the regime
  CrymbleUI::Widget.focus_manager.focused_widget.not_nil!.widget_in_tree?(list).should be_true # its field holds it
end

describe "a popup's panel is its anchor's" do
  it "while a combo list's field holds the keyboard, its panel's shortcuts take their chords" do
    ui, app = dialog_with_list_open
    ui.press("Ctrl+U")
    app.fired.should eq(["dialog_u"])
  end

  it "Escape closes the list, not the dialog; Enter picks in the list, not the dialog's Enter (guards)" do
    ui, app = dialog_with_list_open
    ui.press("Escape")
    ui.app.root.not_nil!.as(CrymbleUI::Window).overlays.any?(CrymbleUI::ComboBoxPopup).should be_false
    app.fired.should eq([] of String)
    ui.find("dialog").as(CrymbleUI::WindowPanel).closed.should be_false
    dc_open(ui)
    ui.press("Down")
    ui.press("Enter")
    app.fired.should eq([] of String)
    app.picked.size.should eq(1)
  end
end

describe "a shown shortcut is registered only while its widget is in the live tree" do
  it "a button added to a detached container registers nothing; attached to the live tree, it answers" do
    ui, app = shown_app { }
    steps = CrymbleUI::ShortcutManager.registration_steps
    box = CrymbleUI::VStack.new(spacing: 0.0)
    box.add_child(CrymbleUI::Button.new("Detached", shortcut: "Ctrl+Q") { app.fired << "detached" })
    (CrymbleUI::ShortcutManager.registration_steps &- steps).should eq(0)
    CrymbleUI::Widget.shortcut_manager.registered.includes?(CrymbleUI::Shortcut.parse("Ctrl+Q")).should be_false
    ui.find("node").parent.not_nil!.add_child(box)
    ui.settle
    ui.press("Ctrl+Q")
    app.fired.should eq(["detached"])
  end

  it "a widget moved from the live tree into a detached container lets its shortcut go (control: moved within the tree)" do
    {false, true}.each do |within|
      ui, app = shown_app { }
      target = within ? ui.find("node").parent.not_nil! : CrymbleUI::VStack.new(spacing: 0.0)
      target.add_child(ui.find("b_second"))
      ui.settle
      ui.press("Ctrl+K")
      app.fired.should eq(within ? ["second"] : [] of String)
      CrymbleUI::Widget.shortcut_manager.registered.includes?(CrymbleUI::Shortcut.parse("Ctrl+K")).should eq(within)
    end
  end

  it "a trigger without a panel is the live root's window's: a detached widget's chord fires nothing" do
    ui, app = shown_app { }
    box = CrymbleUI::VStack.new(spacing: 0.0)
    box.add_child(CrymbleUI::Button.new("Detached", shortcut: "Ctrl+Q") { app.fired << "detached" })
    CrymbleUI::Widget.shortcut_manager.trigger("Ctrl+Q").should be_false
    CrymbleUI::Widget.shortcut_manager.trigger("Ctrl+K").should be_true # control: the live tree's
    app.fired.should eq(["second"])
  end
end

# The keyboard's "nobody holds it" reads the one notion of shown (Widget#chain_shown?, acts?'s shown half): a holder a
# hidden page or a collapsed section took out of view is let go as a holder in a closed panel is - the panel in front
# enters the keyboard (its first shown stop). A disabled holder keeps it (it hears nothing) - another rule.
private class HiddenHolderApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property active = 0
  property expanded = true

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      window_panel("P", 20.0, 20.0, 500.0, 500.0, id: "p") do
        vstack do
          tabs(id: "tabs", active: @active) do
            tab("One") { text_input(value: "", id: "f_page") { |_v| } }
            tab("Two") { text("two") }
          end
          tree_node("Node", expanded: @expanded, id: "node") { text_input(value: "", id: "f_node") { |_v| } }
          text_input(value: "", id: "f_stay") { |_v| }
        end
      end
    end
  end
end

describe "a keyboard whose holder is no longer shown" do
  # Mutation: FocusManager's in_closed_panel? (only a closed panel counts as not shown) - the holder keeps the keyboard.
  {"f_page" => :page, "f_node" => :node}.each do |holder, how|
    it "a holder the rebuild hides (#{how}) is let go: the panel enters the keyboard (control: still shown, it stays)" do
      {true, false}.each do |hide|
        app = HiddenHolderApp.new
        ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
        ui.click(holder)
        ui.focused_id.should eq(holder) # the regime
        if hide
          how == :page ? (app.active = 1) : (app.expanded = false)
        end
        app.request_rebuild
        ui.settle
        ui.focused_id.should eq(hide ? "tabs_tab_0" : holder) # entered: the panel's first shown stop, its tab strip
      end
    end
  end
end
