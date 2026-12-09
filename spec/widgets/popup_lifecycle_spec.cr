require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"

# THE POPUP LIFECYCLE - one close rule: an anchored popup lives exactly while its anchor is in its window's tree, acts
# (Widget#acts?: enabled and shown along its chain) and is partly in view; whatever closes it - the rule, its host, the
# user, the app, the window leaving - the window removes it (Window#remove_overlay) and tells its anchor first
# (Widget#popup_closing). One keyboard rule: a holder that left with its popup goes back, at the frame's end, to where
# the popup came from if that takes the keyboard (the box, or the grid it is a cell of), else the nearest focus scope
# the leave left, else the front panel. Driven through the App and the Driver; read where the user sees it (the
# window's overlays, who holds the keyboard).

private LC_ITEMS = ["Apple", "Banana", "Cherry"]
private LC_TOLD_IN_LAYOUT = [] of Bool
private LC_LAYING_OUT     = [false]
private LC_CARRIED        = [] of {CrymbleUI::Popup, CrymbleUI::Widget, CrymbleUI::Widget} # popup, from, to

# A window that says when it is being laid out
private class LcWindow < CrymbleUI::Window
  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    LC_LAYING_OUT[0] = true
    super
  ensure
    LC_LAYING_OUT[0] = false
  end
end

# An anchor that hears its popup close - the hook every anchor gets (a combo's box and a menu override it too)
private class LcAnchor < CrymbleUI::Button
  def initialize(@closed : Array(CrymbleUI::Popup))
    super("Anchor", id: "b_anchor")
  end

  def popup_closing(popup : CrymbleUI::Popup) : Nil
    @closed << popup
    LC_TOLD_IN_LAYOUT << LC_LAYING_OUT[0] # told outside every layout (a hook is app code)
  end

  def popup_carried(popup : CrymbleUI::Popup, from old : CrymbleUI::Widget) : Nil
    LC_CARRIED << {popup, old, self.as(CrymbleUI::Widget)}
  end
end

private class LcApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property disabled = false
  property items = LC_ITEMS
  property with_anchor = true
  property colors : Array(CrymbleUI::Color)? = nil
  property close_in_build = false # a build that closes the open popups (a mode switch)
  getter closed = [] of CrymbleUI::Popup # what the anchor heard

  def build : CrymbleUI::Widget
    close_popups if @close_in_build
    window("L", 900, 700) do
      menubar(id: "bar") do
        menu("File", id: "m_file") { menu_item("One", id: "mi_one") { } }
        menu("Empty", id: "m_empty") { }
        menu("Edit", id: "m_edit") { menu_item("Two", id: "mi_two") { } }
      end
      window_panel("P", 20.0, 40.0, 400.0, 400.0, id: "p") do
        vstack(id: "vs") do
          text_input(value: "", id: "f_p") { |_v| }
          widget(CrymbleUI::ComboBox.new(items: @items, selected: 0, width: 100.0, id: "c", text_background_colors: @colors).tap { |c| c.enabled = !@disabled })
          widget(CrymbleUI::MultiComboBox.new(items: @items, selected: Set{0}, width: 100.0, id: "mc") { |_s| })
          widget(LcAnchor.new(@closed)) if @with_anchor
        end
      end
    end
  end
end

private def lc_app : {CrymbleUI::Testing::Driver, LcApp}
  app = LcApp.new
  ui = CrymbleUI::Testing::Driver.new(app, 900, 700)
  {ui, app}
end

private def lc_window(ui) : CrymbleUI::Window
  ui.app.root.not_nil!.as(CrymbleUI::Window)
end

private def lc_popups(ui) : Array(CrymbleUI::Popup)
  lc_window(ui).overlays.compact_map(&.as?(CrymbleUI::Popup))
end

# An overlay the app opens, laid out by the window's pass (as an app's rebuild lays it out)
private def lc_add_overlay(ui, popup : CrymbleUI::Popup) : Nil
  lc_window(ui).add_overlay(popup)
  lc_window(ui).mark_needs_layout
  ui.settle
end

private def lc_press(ui, at : CrymbleUI::Vec2) : Nil
  ui.app.handle_mouse_down(at)
  ui.app.handle_mouse_up(at)
  ui.settle
end

private def lc_open(ui, id : String) : Nil
  lc_press(ui, ui.find(id).viewport_bounds.center)
end

private def lc_holder : CrymbleUI::Widget?
  CrymbleUI::Widget.focus_manager.focused_widget
end

describe "an open list whose box no longer acts" do
  # Mutation: the window's rule reading only shown (a disabled box keeps its list, the field a dead keyboard).
  it "closes when its box is disabled - in place or by a rebuild - and the panel takes the keyboard (control: enabled)" do
    {:none, :in_place, :rebuild}.each do |how|
      ui, app = lc_app
      lc_open(ui, "c")
      lc_popups(ui).size.should eq(1) # the regime: open, its field holds the keyboard
      case how
      when :in_place then ui.find("c").enabled = false
      when :rebuild
        app.disabled = true
        app.request_rebuild
      end
      ui.settle
      lc_popups(ui).empty?.should eq(how != :none)
      lc_holder.not_nil!.takes_keyboard?.should be_true # nobody is left holding a dead keyboard
      ui.focused_id.should eq("f_p") if how != :none   # the panel entered: its first stop
    end
  end
end

describe "an app's own anchored popup" do
  # Mutation: the assert "an app closes its own popup first" (a user's gesture fires it); remove_overlay not telling
  # the anchor (the app is never told).
  it "is closed by the same rule - its panel closed, its anchor removed - and its anchor is told (control: it stays)" do
    {:none, :panel_closed, :anchor_removed}.each do |how|
      ui, app = lc_app
      popup = CrymbleUI::Popup.new(id: "own")
      popup.add_child(CrymbleUI::Text.new("own"))
      popup.anchor = ui.find("b_anchor")
      lc_add_overlay(ui, popup)
      case how
      when :panel_closed then ui.find("p").as(CrymbleUI::WindowPanel).close
      when :anchor_removed
        app.with_anchor = false
        app.request_rebuild
      end
      ui.settle
      lc_popups(ui).any?(&.same?(popup)).should eq(how == :none)
      app.closed.size.should eq(how == :none ? 0 : 1) # told once, through the one hook
    end
  end

  # Mutation: Window#remove_overlay not telling the anchor.
  it "is told when the app removes it itself" do
    ui, app = lc_app
    popup = CrymbleUI::Popup.new(id: "own")
    popup.anchor = ui.find("b_anchor")
    lc_add_overlay(ui, popup)
    lc_window(ui).remove_overlay(popup)
    app.closed.should eq([popup])
  end
end

describe "a window that leaves its tree" do
  # Mutation: Window#release_own without closing its overlays (App#install_root's special case gone, nothing reaches
  # an overlay no host holds).
  it "closes its overlays as any overlay closes - an app's anchored one told, an unanchored one disposed" do
    ui, app = lc_app
    old = lc_window(ui)
    anchored = CrymbleUI::Popup.new(id: "own")
    anchored.anchor = ui.find("b_anchor")
    lc_add_overlay(ui, anchored)
    context = CrymbleUI::Popup.new(id: "ctx") # a context menu's shape: targeted, no anchor
    context.target_x = 300.0
    context.target_y = 300.0
    lc_add_overlay(ui, context)
    app.build_tree # the root replaced: the old window leaves for good
    ui.settle
    old.overlays.empty?.should be_true
    app.closed.should eq([anchored])
    {anchored.dead?, context.dead?}.should eq({true, true})
  end
end

describe "an anchored popup inside the tree" do
  # Mutation: Popup#placed_position without its refusal (an in-tree popup the window's rule never walks).
  it "is refused at layout: an anchor is an overlay's (control: an anchored overlay lays out)" do
    {false, true}.each do |in_tree|
      ui, app = lc_app
      popup = CrymbleUI::Popup.new(id: "own")
      popup.anchor = ui.find("b_anchor")
      in_tree ? ui.find("vs").add_child(popup) : lc_window(ui).add_overlay(popup)
      if in_tree
        expect_raises(CrymbleUI::UndeclaredFrameException, /swallowed CrymbleUI::InvariantViolation: .*an anchored popup lies in a window's overlays/) { ui.settle }
      else
        ui.settle
        anchor = ui.find("b_anchor").viewport_bounds
        popup.viewport_bounds.position.should eq(CrymbleUI::Vec2.new(anchor.x, anchor.bottom)) # placed below its anchor
      end
    end
  end
end

describe "a menu with no items" do
  # Mutation: Menu keeping an open flag set without a dropdown (the bar's hover mode on, with nothing shown).
  it "does not open: no dropdown, and the bar's hover mode stays off (control: a menu with items)" do
    {"m_empty", "m_file"}.each do |id|
      ui, _app = lc_app
      lc_open(ui, id)
      ui.find(id).as(CrymbleUI::Menu).open?.should eq(id == "m_file")
      ui.find("bar").as(CrymbleUI::MenuBar).menu_system_active.should eq(id == "m_file")
    end
  end
end

describe "an open list across a rebuild that changes its box's items" do
  # Mutation: close_if_listing_other (the list closes); a relist that leaves the highlight where the filter put it.
  it "stays open and lists the new items, its highlight on the box's selection, the keyboard on its field (ComboBox)" do
    ui, app = lc_app
    combo = ui.find("c").as(CrymbleUI::ComboBox)
    combo.selected_index = 2 # the box's selection: "Cherry"
    lc_open(ui, "c")
    field = lc_holder.not_nil!
    app.items = ["Zucchini", "Apple", "Banana", "Cherry"]
    app.request_rebuild
    ui.settle
    combo = ui.find("c").as(CrymbleUI::ComboBox)
    popup = combo.current_popup.not_nil!
    lc_popups(ui).should eq([popup])
    popup.filtered_items.should eq(app.items)
    popup.highlighted_index.should eq(2) # the selection is the index the box holds - by contract, now "Banana"
    lc_holder.should be(field)
    # a pick there is the item the user sees
    click_at(ui.app, popup.item_widgets.find!(&.label_text.== "Apple").viewport_bounds.center)
    ui.settle
    combo.selected_value.should eq("Apple")
  end

  it "stays open and lists the new items (MultiComboBox)" do
    ui, app = lc_app
    lc_open(ui, "mc")
    app.items = ["Zucchini", "Apple", "Banana", "Cherry"]
    app.request_rebuild
    ui.settle
    box = ui.find("mc").as(CrymbleUI::MultiComboBox)
    box.current_popup.not_nil!.filtered_items.should eq(app.items)
    box.selected.should eq(Set{0}) # the index set the box holds
  end

  # The contract (index-based): nothing remaps a closed box's selection either - a control, green before and after.
  it "a closed box keeps the index it holds" do
    ui, app = lc_app
    ui.find("c").as(CrymbleUI::ComboBox).selected_index = 1 # "Banana"
    app.items = ["Zucchini", "Apple", "Banana", "Cherry"]
    app.request_rebuild
    ui.settle
    ui.find("c").as(CrymbleUI::ComboBox).selected_index.should eq(1)
  end
end

# A box in a scrolled view: the user scrolls it out of view while its list is open.
private class LcScrollApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("S", 400, 300) do
      scroll_view(id: "sv") do
        vstack(spacing: 0.0) do
          widget(CrymbleUI::ComboBox.new(items: LC_ITEMS, selected: 0, width: 100.0, id: "c"))
          20.times { |i| button("filler #{i}", id: "f#{i}") { } }
        end
      end
    end
  end
end

describe "a box scrolled out of view while its list is open" do
  # Mutation: open_list without its reveal (Enter reopens the list, the next frame closes it again).
  it "keeps the keyboard, and Enter opens the list with the box scrolled back into view" do
    app = LcScrollApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 400, 300)
    lc_open(ui, "c")
    lc_popups(ui).size.should eq(1)
    sv = ui.find("sv").as(CrymbleUI::ScrollView)
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 400.0)
    ui.settle
    box = ui.find("c")
    box.visible_bounds.should be_nil # the regime: out of view
    lc_popups(ui).empty?.should be_true
    lc_holder.should be(box) # the keyboard stays on the box, nothing scrolled back
    sv.scroll_offset.y.should eq(400.0)
    ui.press("Enter")
    ui.settle
    ui.settle
    lc_popups(ui).size.should eq(1)
    box.visible_bounds.should_not be_nil
  end
end

# A combo box inside a popup the app opened (a context menu holding a choice)
private class LcNestedApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("N", 600, 500) { text("body") }
  end
end

describe "a list opened from a box inside another popup" do
  # Mutation: a click outside the outer popup's rect closing it (the click inside the inner list closes both).
  it "takes a click in the list as inside the outer popup: the pick lands, the outer one stays" do
    app = LcNestedApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 600, 500)
    outer = CrymbleUI::Popup.new(id: "ctx")
    outer.target_x = 50.0
    outer.target_y = 50.0
    combo = CrymbleUI::ComboBox.new(items: LC_ITEMS, selected: 0, width: 100.0, id: "c")
    outer.add_child(combo)
    outer.on_click_outside_callback = -> { lc_window(ui).remove_overlay(outer); nil } # as an app's context menu closes
    lc_add_overlay(ui, outer)
    lc_open(ui, "c")
    list = combo.current_popup.not_nil!
    item = list.item_widgets.find!(&.label_text.== "Cherry")
    outer.bounds.contains_point(item.viewport_bounds.center).should be_false # the regime: the list hangs below it
    lc_press(ui, item.viewport_bounds.center)
    combo.selected_value.should eq("Cherry")
    lc_popups(ui).should eq([outer])
  end
end

describe "the close rule's folds" do
  # Mutation: ComboBoxPopup#relist without its header (the "(select all)" tristate drawn for the old items).
  it "a relisted checkable list draws its header for the new items" do
    ui, app = lc_app
    box = ui.find("mc").as(CrymbleUI::MultiComboBox)
    box.selected = Set{0, 1, 2} # all three checked
    lc_open(ui, "mc")
    app.items = ["Zucchini", "Apple", "Banana", "Cherry"]
    app.request_rebuild
    ui.settle
    header = ui.find("mc").as(CrymbleUI::MultiComboBox).current_popup.not_nil!.header_item.not_nil!
    local = CrymbleUI::Rect.new(CrymbleUI::Vec2.zero, header.bounds.size)
    header.get_primitives(local).should eq(header.to_primitives(local)) # what it draws is what it shows now
  end

  # Mutation: relist without re-applying the filter.
  it "a relisted list keeps the filter typed so far" do
    ui, app = lc_app
    lc_open(ui, "c")
    ui.type("B")
    app.items = ["Zucchini", "Blueberry", "Banana"]
    app.request_rebuild
    ui.settle
    ui.find("c").as(CrymbleUI::ComboBox).current_popup.not_nil!.filtered_items.should eq(["Blueberry", "Banana"])
  end

  # Mutation: Window#notify_overlays_of_click hit-testing with no popup open.
  it "a click with no popup open walks no popup" do
    ui, _app = lc_app
    _held = CrymbleUI::Popup.new(id: "held") # a popup the app holds, not open: in the registry
    CrymbleUI::Widget::Counters.popup_walk_visits = 0
    lc_window(ui).notify_overlays_of_click(CrymbleUI::Vec2.new(600.0, 600.0))
    CrymbleUI::Widget::Counters.popup_walk_visits.should eq(0)
  end

  # Mutation: Menu#on_mouse_enter closing its siblings before it knows it opens (an empty menu).
  it "the bar's hover passing over a menu with no items leaves the open one open" do
    ui, _app = lc_app
    lc_open(ui, "m_file")
    ui.find("m_empty").on_mouse_enter
    ui.find("m_file").as(CrymbleUI::Menu).open?.should be_true
    ui.find("bar").as(CrymbleUI::MenuBar).menu_system_active.should be_true
  end

  # Mutation: Window#unlist not dropping an overlay another parent took (one list).
  it "an overlay another window takes leaves the first one's overlays" do
    ui, _app = lc_app
    popup = CrymbleUI::Popup.new(id: "moved")
    lc_add_overlay(ui, popup)
    other = CrymbleUI::Window.new("O", 300, 200)
    other.add_overlay(popup)
    lc_window(ui).overlays.should_not contain(popup)
    other.overlays.should eq([popup])
    other.remove_overlay(popup) # closed: the detached window held it
  end

  # Mutation: the window's rule reading only shown for a menu (its dropdown on a dead menu).
  it "a menu disabled in place while open is closed by the next frame, its bar's mode off" do
    ui, _app = lc_app
    lc_open(ui, "m_file")
    ui.find("m_file").enabled = false
    ui.settle
    ui.find("m_file").as(CrymbleUI::Menu).open?.should be_false
    ui.find("bar").as(CrymbleUI::MenuBar).menu_system_active.should be_false
  end
end

# A box in an inner scroll view, inside an outer one that the user scrolled the inner out of
private class LcNestedScrollApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("S", 400, 300) do
      scroll_view(id: "outer") do
        vstack(spacing: 0.0) do
          scroll_view(id: "inner", max_height: 120.0) do
            vstack(spacing: 0.0) do
              widget(CrymbleUI::ComboBox.new(items: LC_ITEMS, selected: 0, width: 100.0, id: "c"))
              10.times { |i| button("inner #{i}", id: "i#{i}") { } }
            end
          end
          20.times { |i| button("filler #{i}", id: "f#{i}") { } }
        end
      end
    end
  end
end

describe "a box scrolled out by an outer scroll view" do
  # Mutation: Widget#scroll_into_view stopping at the nearest scroll view (the outer one keeps it out of view).
  it "Enter opens its list with the box revealed through every scroll view" do
    ui = CrymbleUI::Testing::Driver.new(LcNestedScrollApp.new, 400, 300)
    lc_open(ui, "c")
    ui.find("outer").as(CrymbleUI::ScrollView).scroll_offset = CrymbleUI::Vec2.new(0.0, 400.0)
    ui.settle
    box = ui.find("c")
    box.visible_bounds.should be_nil # the regime: out of view, the list closed, the keyboard on the box
    lc_popups(ui).empty?.should be_true
    lc_holder.should be(box)
    ui.press("Enter")
    ui.settle
    ui.settle
    lc_popups(ui).size.should eq(1)
    box.visible_bounds.should_not be_nil
  end
end

describe "a close the overlay pass meets" do
  # Mutation: the overlay pass closing a popup whose anchor left (its anchor told inside the root's layout).
  it "tells the anchor outside the layout: the frame's rule closes it" do
    app = TestApp.new
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    window = LcWindow.new("W", 400, 300)
    stack = CrymbleUI::VStack.new
    closed = [] of CrymbleUI::Popup
    anchor = LcAnchor.new(closed)
    stack.add_child(anchor)
    window.add_child(stack)
    app.root_widget = window
    renderer.settle_rendering(app)
    popup = CrymbleUI::Popup.new(id: "own")
    popup.anchor = anchor
    window.add_overlay(popup)
    renderer.settle_rendering(app)
    LC_TOLD_IN_LAYOUT.clear
    stack.remove_child(anchor) # app code: the anchor leaves, the window lays out
    renderer.settle_rendering(app)
    window.overlays.should be_empty
    closed.should eq([popup])
    LC_TOLD_IN_LAYOUT.should eq([false])
  end
end

# The same, the box low in its inner view (the inner one scrolls to reach it) in a short window
private class LcDeepScrollApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("S", 400, 200) do
      scroll_view(id: "outer") do
        vstack(spacing: 0.0) do
          scroll_view(id: "inner", max_height: 120.0) do
            vstack(spacing: 0.0) do
              10.times { |i| button("inner #{i}", id: "i#{i}") { } }
              widget(CrymbleUI::ComboBox.new(items: LC_ITEMS, selected: 0, width: 100.0, id: "c"))
            end
          end
          20.times { |i| button("filler #{i}", id: "f#{i}") { } }
        end
      end
    end
  end
end

describe "a box low in an inner scroll view" do
  # Mutation: ScrollView#bounds_relative_to_content summing laid-out bounds only (an outer view reads the box where
  # the inner view's scroll is not, and scrolls the inner view out).
  it "is revealed by every view where it is drawn: the keyboard on it and its list open, the box in view" do
    ui = CrymbleUI::Testing::Driver.new(LcDeepScrollApp.new, 400, 200)
    ui.find("c").visible_bounds.should be_nil # the regime: below the inner view's viewport
    ui.press("Enter", on: "c")
    ui.settle
    ui.find("c").visible_bounds.should_not be_nil
    lc_popups(ui).size.should eq(1)
    ui.find("outer").as(CrymbleUI::ScrollView).scroll_offset.y.should eq(0.0) # the outer view had nothing to do
  end
end

describe "an app's own anchored popup across a rebuild that makes a new anchor instance" do
  # Mutation: App#carry_popups not re-anchoring (the popup stays on the old instance, and the rule closes it when the
  # old tree goes). The library's hosts take theirs the same way (their carry specs: combo_box_rebuild_rewire_spec,
  # the relists above, live_tree_registration_spec's open menu).
  it "is carried to the anchor's successor: open, anchored to the new instance, which is told" do
    ui, app = lc_app
    old_anchor = ui.find("b_anchor")
    popup = CrymbleUI::Popup.new(id: "own")
    popup.add_child(CrymbleUI::Text.new("own"))
    popup.anchor = old_anchor
    lc_add_overlay(ui, popup)
    LC_CARRIED.clear
    app.request_rebuild
    ui.settle
    new_anchor = ui.find("b_anchor")
    new_anchor.should_not be(old_anchor) # the regime: the build made a new instance
    lc_popups(ui).should eq([popup])
    popup.anchor.should be(new_anchor)
    app.closed.should be_empty
    LC_CARRIED.should eq([{popup, old_anchor, new_anchor}])
  end
end

describe "a click inside a popup that does not drop from the open menu" do
  # Mutation: App#dismiss_menus taking a click inside ANY popup as inside every open menu (a second "inside" rule
  # beside the one a popup closes by: Widget#within?).
  it "closes the menu as any click outside it does (control: a press inside the menu's own dropdown)" do
    {:own_dropdown, :other_popup}.each do |where|
      ui, _app = lc_app
      context = CrymbleUI::Popup.new(id: "ctx") # an app's context menu: targeted, no anchor - not the menu's
      context.target_x = 500.0
      context.target_y = 400.0
      context.add_child(CrymbleUI::Text.new("context"))
      lc_add_overlay(ui, context)
      lc_open(ui, "m_file")
      menu = ui.find("m_file").as(CrymbleUI::Menu)
      menu.open?.should be_true # the regime: the menu open beside the app's popup
      dropdown = lc_popups(ui).find!(&.anchor.same?(menu))
      at = where == :own_dropdown ? dropdown.children.first.viewport_bounds.center : context.viewport_bounds.center
      ui.app.handle_mouse_down(at)
      menu.open?.should eq(where == :own_dropdown)
      lc_popups(ui).should contain(context) # a click inside it: it stays
    end
  end
end

# The names of the instance variables a type stores
private def lc_stored(type : T.class) : Array(String) forall T
  {{ T.instance_vars.map(&.name.stringify) }}
end

describe "a combo's open state" do
  # Guard: one fact, one state - a box is open exactly while it holds its list (PopupHost#popup_open?, derived as
  # Menu#open? is); a stored flag beside it is a second state for the same fact.
  it "is derived from its list: no stored flag, and it reads open exactly while its window shows its list" do
    lc_stored(CrymbleUI::ComboBox).select(&.includes?("popup_open")).should be_empty
    lc_stored(CrymbleUI::MultiComboBox).select(&.includes?("popup_open")).should be_empty
    {"c", "mc"}.each do |id|
      ui, app = lc_app
      box = -> { ui.find(id) }
      open = -> { (b = box.call).is_a?(CrymbleUI::ComboBox) ? b.popup_open? : b.as(CrymbleUI::MultiComboBox).popup_open? }
      shown = -> { lc_popups(ui).any?(&.anchor.same?(box.call)) }
      lc_open(ui, id)
      {open.call, shown.call}.should eq({true, true})
      app.request_rebuild # carried to the new box
      ui.settle
      {open.call, shown.call}.should eq({true, true})
      ui.press("Escape")
      ui.settle
      {open.call, shown.call}.should eq({false, false})
    end
  end
end

# A grid whose cells are combo boxes
private class LcGridAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    3
  end

  def col_count : Int32
    2
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::ComboBox.new(items: LC_ITEMS, selected: 0, id: "cell_#{row}_#{col}")
  end
end

private class LcGridApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("G", 600, 400) do
      window_panel("P", 0.0, 0.0, 580.0, 380.0, id: "p") do
        widget(CrymbleUI::VirtualMatrix.new(LcGridAdapter.new, id: "grid"))
      end
    end
  end
end

describe "the keyboard's way back from a list under a focus scope" do
  # Guard (the assumption the hand-back rests on): FocusManager#popup_return prefers the focus scope above the box,
  # which is right only for a box that is one of the scope's cells (the scope proxies the keyboard to it) - a box the
  # scope held otherwise would hand the keyboard to the scope. Mutation: the assert removed.
  it "is the scope for one of its cells, and a box under it that is no cell is refused" do
    app = LcGridApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 600, 400)
    grid = ui.find("grid").as(CrymbleUI::VirtualMatrix)
    fm = CrymbleUI::Widget.focus_manager
    cell = grid.widget_showing({0, 0}).not_nil!
    fm.popup_return(cell).should be(grid)
    stray = CrymbleUI::ComboBox.new(items: LC_ITEMS, selected: 0, id: "stray")
    grid.add_child(stray)
    expect_raises(CrymbleUI::InvariantViolation, /one of its cells/) { fm.popup_return(stray) }
  end
end

describe "a Window" do
  # Mutation: Window without its refusal (a nested window's overlays: no rule, no click, no hit test reaches them).
  it "is a root: it refuses a parent - an add, or another window's overlay" do
    expect_raises(ArgumentError, /a Window is a root/) { CrymbleUI::VStack.new.add_child(CrymbleUI::Window.new("n", 10, 10)) }
    expect_raises(ArgumentError, /a Window is a root/) do
      CrymbleUI::Window.new("o", 10, 10).add_overlay(CrymbleUI::Window.new("n", 10, 10))
    end
  end
end

describe "the carry's folds" do
  # Mutation: App#carry_popups carrying a popup the build closed (the new box holds a disposed list and reads open;
  # its next close raises).
  it "carries nothing a build closed: the box reads closed and Escape closes nothing (control: no close in the build)" do
    {false, true}.each do |close|
      ui, app = lc_app
      lc_open(ui, "c")
      app.close_in_build = close
      app.request_rebuild
      ui.settle
      box = ui.find("c").as(CrymbleUI::ComboBox)
      {box.popup_open?, lc_popups(ui).size}.should eq(close ? {false, 0} : {true, 1})
      box.on_key_down(SF::Keyboard::Key::Escape, false, false) # a close of what the box holds
      ui.settle
      box.popup_open?.should be_false
    end
  end

  # Mutation: ComboBoxPopup#relist returning when only the colours changed.
  it "an open list a rebuild gives other item colours shows them" do
    ui, app = lc_app
    app.colors = [CrymbleUI::Color.red, CrymbleUI::Color.red, CrymbleUI::Color.red]
    app.request_rebuild
    ui.settle
    lc_open(ui, "c")
    app.colors = [CrymbleUI::Color.blue, CrymbleUI::Color.blue, CrymbleUI::Color.blue]
    app.request_rebuild
    ui.settle
    list = ui.find("c").as(CrymbleUI::ComboBox).current_popup.not_nil!
    list.item_widgets.map(&.text_background_color).should eq([CrymbleUI::Color.blue] * 3)
  end
end

describe "one open menu at a time" do
  # Mutation: Menu#open_dropdown without close_other_menus (the hover and the code click leave the first one open).
  it "a menu that opens closes the open one - by the bar's hover, and by a click from code" do
    {:hover, :code_click}.each do |how|
      ui, _app = lc_app
      lc_open(ui, "m_file")
      file = ui.find("m_file").as(CrymbleUI::Menu)
      edit = ui.find("m_edit").as(CrymbleUI::Menu)
      how == :hover ? edit.on_mouse_enter : edit.trigger_click
      {file.open?, edit.open?}.should eq({false, true})
      lc_popups(ui).size.should eq(1)
    end
  end
end
