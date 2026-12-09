require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"

# A SHOWN SHORTCUT IS REGISTERED EXACTLY WHILE ITS WIDGET IS IN THE LIVE TREE - derived from the tree at every way in
# and out, whatever order things happened in: a popup anchored into the live tree before it became an overlay, a
# ShortcutManager installed (or replaced) after the tree was built, an open combo or menu moved out of the tree. Each
# way in costs what came in, never what waits elsewhere. Driven through real input (key events, KeyboardDispatch).

private class LiveApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  getter fired = [] of String

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      vstack(spacing: 8.0) do
        menubar(id: "bar") do
          menu("File", id: "m_file") do
            menu_item("Export", "^E", id: "mi_export") { @fired << "export" }
          end
        end
        button("Second", shortcut: "Ctrl+K", id: "b_second") { @fired << "second" }
        combo_box(items: ["a", "b", "c"], id: "combo") { |_| nil }
        vstack(spacing: 0.0, id: "spot") { }
      end
    end
  end
end

# An App of one plain container (no layer, so no other registry holds its tree)
private class BareApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0)
  end
end

# A build that moves a widget it keeps (memoized, registered) into a container it holds outside the tree
private class MovingApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property move_out = false
  getter kept : CrymbleUI::Button
  getter outside = CrymbleUI::VStack.new(spacing: 0.0)

  def initialize(chord : String)
    super()
    @kept = CrymbleUI::Button.new("Kept", shortcut: chord, id: "b_kept") { }
  end

  def build : CrymbleUI::Widget
    window("W", 900, 700) do
      vstack(spacing: 8.0) do
        if @move_out
          @outside.add_child(@kept)
        else
          widget(@kept)
        end
      end
    end
  end
end

private def live_app : {CrymbleUI::Testing::Driver, LiveApp}
  app = LiveApp.new
  ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
  app.request_rebuild
  ui.settle
  {ui, app}
end

private def window_of(ui) : CrymbleUI::Window
  ui.app.root.not_nil!.as(CrymbleUI::Window)
end

private def registered?(chord : String) : Bool
  CrymbleUI::Widget.shortcut_manager.registered.includes?(CrymbleUI::Shortcut.parse(chord))
end

describe "a shown shortcut is registered exactly while its widget is in the live tree" do
  # Mutation: Popup#anchor= without the join (the subtree it brings in waits on).
  it "a popup anchored to a live widget before it becomes an overlay registers what it shows (control: unanchored)" do
    {true, false}.each do |anchored|
      ui, app = live_app
      popup = CrymbleUI::Popup.new(id: "pop")
      popup.add_child(CrymbleUI::Button.new("In popup", shortcut: "Ctrl+Y") { app.fired << "popup" })
      popup.anchor = ui.find("b_second") if anchored
      window_of(ui).add_overlay(popup)
      ui.settle
      ui.press("Ctrl+Y")
      app.fired.should eq(["popup"])
    end
  end

  # Mutation: Widget.shortcut_manager= without the walk of the live roots.
  it "a ShortcutManager installed after the tree was built takes the live tree's shown shortcuts" do
    ui, app = live_app
    previous = CrymbleUI::Widget.shortcut_manager
    begin
      CrymbleUI::Widget.shortcut_manager = CrymbleUI::ShortcutManager.new
      registered?("Ctrl+K").should be_true
      registered?("^E").should be_true # a closed menu's item: in the tree, shown through its menu
      ui.press("Ctrl+K")
      app.fired.should eq(["second"])
    ensure
      CrymbleUI::Widget.shortcut_manager = previous.not_nil!
    end
  end

  # Mutation: PopupHost#leave_live_own without the close.
  it "an open combo moved out of the live tree closes its list" do
    ui, _ = live_app
    center = ui.find("combo").viewport_bounds.center
    ui.app.handle_mouse_down(center)
    ui.app.handle_mouse_up(center)
    ui.settle
    window_of(ui).overlays.any?(CrymbleUI::ComboBoxPopup).should be_true # the regime: open
    CrymbleUI::VStack.new(spacing: 0.0).add_child(ui.find("combo"))
    ui.settle
    window_of(ui).overlays.any?(CrymbleUI::ComboBoxPopup).should be_false
  end

  # Mutation: Menu#leave_live_own without the close (its open items stay registered in their dropdown).
  it "an open menu moved out of the live tree closes, and its items' shortcuts go with it" do
    ui, app = live_app
    ui.click("m_file")
    window_of(ui).overlays.any?(CrymbleUI::Popup).should be_true # the regime: its dropdown open
    CrymbleUI::VStack.new(spacing: 0.0).add_child(ui.find("bar"))
    ui.settle
    window_of(ui).overlays.any?(CrymbleUI::Popup).should be_false
    registered?("^E").should be_false
    ui.press("Ctrl+E")
    app.fired.should be_empty
  end

  # The cost of a way in is what came in: shortcut widgets kept alive outside the live tree are not looked at again by
  # every later add. Mutation: a join that scans every waiting widget (O(waiting * depth) per add).
  it "an add into the live tree looks only at what it brings, not at the shortcut widgets outside the tree" do
    ui, app = live_app
    outside = CrymbleUI::VStack.new(spacing: 0.0)
    50.times { |i| outside.add_child(CrymbleUI::Button.new("Out #{i}", shortcut: "Ctrl+F#{i % 12 + 1}") { }) }
    steps = CrymbleUI::ShortcutManager.join_steps
    ui.find("spot").add_child(CrymbleUI::Button.new("In", shortcut: "Ctrl+Q") { app.fired << "in" })
    (CrymbleUI::ShortcutManager.join_steps &- steps).should eq(1)
    ui.settle
    ui.press("Ctrl+Q")
    app.fired.should eq(["in"])
    outside.children.size.should eq(50) # held to the end: alive, outside the tree
  end

  # Mutation: App#install_root without its walk of the tree (only what a build's adds queued would register).
  it "a tree installed from outside a build registers what it shows" do
    app = TestApp.new
    CrymbleUI::Testing::Driver.new(app, 400, 300).settle
    window = CrymbleUI::Window.new("W", 400, 300)
    window.add_child(CrymbleUI::Button.new("B", shortcut: "Ctrl+Y") { })
    live_app # another App installs its tree in between: nothing the hand-made tree holds is lost by it
    app.root_widget = window
    registered?("Ctrl+Y").should be_true
  end

  # Mutation: LiveApps.join_built dropping a widget outside the live tree from its list without letting it go.
  it "a kept widget a build moves out of the tree lets its shortcut go (control: kept in the tree)" do
    {false, true}.each do |moved|
      chord = moved ? "Ctrl+F9" : "Ctrl+F8" # one per App: the other example's App still holds its tree
      app = MovingApp.new(chord)
      ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
      app.request_rebuild
      ui.settle
      registered?(chord).should be_true # the regime
      app.move_out = moved
      app.request_rebuild
      ui.settle
      app.kept.in_live_tree?.should eq(!moved)
      registered?(chord).should eq(!moved)
    end
  end

  # The reconcile is the build's: a combo list carried across a rebuild to the new box is no way out of the live tree.
  # Mutation: the reconcile outside LiveApps.building (the re-anchor reads the new tree, not yet installed, as not live).
  it "what an open combo list shows stays registered across a rebuild that carries the list" do
    ui, _ = live_app
    center = ui.find("combo").viewport_bounds.center
    ui.app.handle_mouse_down(center)
    ui.app.handle_mouse_up(center)
    ui.settle
    list = window_of(ui).overlays.find(&.is_a?(CrymbleUI::ComboBoxPopup)).not_nil! # the regime: open
    list.add_child(CrymbleUI::Button.new("In list", shortcut: "Ctrl+L") { })
    registered?("Ctrl+L").should be_true
    ui.app.request_rebuild
    ui.settle
    window_of(ui).overlays.any?(CrymbleUI::ComboBoxPopup).should be_true # carried
    registered?("Ctrl+L").should be_true
  end

  # The live tree's registry is weak (WeakKey): an App nothing holds is gone, and so is its root (the shown shortcuts'
  # table likewise: shortcut_manager_spec). Mutation: key LiveApps by the plain object_id - the GC reads the key as a
  # pointer and keeps every App (100 roots stay live).
  it "lets go of an App nothing holds, and of its root" do
    roots = CrymbleUI::LiveApps.roots.size
    gone = Array.new(100) do
      app = BareApp.new
      app.rebuild
      WeakRef(CrymbleUI::App).new(app)
    end
    GC.collect
    gone.count(&.value.nil?).should be > 90
    (CrymbleUI::LiveApps.roots.size - roots).should be < 10
  end

  # A menu open across a rebuild (Menu#copy_state_from reopens the new menu) keeps working: its items' shortcuts and
  # clicks act - the items the reopen adds to the dropdown join inside the build, before its install.
  # Mutation: the reconcile outside LiveApps.building (the reopened items read as leaving: the chord is dead).
  it "a menu that stays open across a rebuild: its items' shortcuts and clicks act" do
    {:chord, :click}.each do |how|
      ui, app = live_app
      ui.click("m_file")
      ui.find("m_file").as(CrymbleUI::Menu).open?.should be_true # the regime: open
      app.request_rebuild
      ui.settle
      menu = ui.find("m_file").as(CrymbleUI::Menu)
      menu.open?.should be_true # still open, on the new menu
      registered?("^E").should be_true
      how == :chord ? ui.press("Ctrl+E") : ui.click("mi_export")
      app.fired.should eq(["export"])
    end
  end
end

