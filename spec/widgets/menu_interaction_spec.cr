require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/testing/driver"

# A menubar with one File menu, built anew by every rebuild
private class MiFileApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("W", 400, 300) do
      menubar(id: "bar") { menu("File", id: "file") { menu_item("New", id: "new") { } } }
    end
  end
end

# Tests for menu interaction behaviors
# Issue (b): Hover-to-open between neighboring menus after clicking one
# Issue (c): MenuItem hover highlighting clearing on mouse exit

# A window with a menubar, one menu and one item, rendered once (menu closed)
private def menu_exit_app
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = TestApp.new
  window = CrymbleUI::Window.new("Test", 800, 600)
  menubar = CrymbleUI::MenuBar.new
  menu = CrymbleUI::Menu.new("File")
  item = CrymbleUI::MenuItem.new("New")
  menu.add_child(item)
  menubar.add_child(menu)
  window.add_child(menubar)
  app.root_widget = window
  renderer.settle_rendering(app)
  {renderer, app, menu, item}
end

private def menu_exit_popup_layer(app) : CrymbleUI::Layer
  popups = app.root.not_nil!.as(CrymbleUI::Window).find_all_popups
  popups.size.should eq(1) # instrument: the menu is open
  popups.first.layer.not_nil!
end

# The window's pixels over the popup layer's rect
private def menu_exit_popup_pixels(renderer, layer : CrymbleUI::Layer) : Array(UInt32)
  b = layer.bounds
  b.width.should be > 0 # instrument
  renderer.backend.capture_region_pixels(b.x.to_i, b.y.to_i, b.width.to_i, b.height.to_i)
end

describe "Menu Interaction" do
  describe "Issue (b): Hover-to-open between neighboring menus" do
    it "MenuBar's menu mode follows its open menu across a rebuild (derived from its menus, no flag to carry)" do
      ui = CrymbleUI::Testing::Driver.new(MiFileApp.new, 400, 300)
      ui.find("file").as(CrymbleUI::Menu).trigger_click
      old_menubar = ui.find("bar").as(CrymbleUI::MenuBar)
      old_menubar.menu_system_active.should be_true

      ui.app.request_rebuild # a new bar and menu: the open dropdown goes on from the new menu
      ui.settle

      new_menubar = ui.find("bar").as(CrymbleUI::MenuBar)
      new_menubar.should_not be(old_menubar)
      new_menubar.menu_system_active.should be_true # the menu is open on the new bar: its mode is on
    end

    it "does not auto-open menus on hover if menu system is not active" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      menubar = CrymbleUI::MenuBar.new

      menu1 = CrymbleUI::Menu.new("File")
      menu2 = CrymbleUI::Menu.new("Edit")

      menubar.add_child(menu1)
      menubar.add_child(menu2)
      window.add_child(menubar)
      app.root_widget = window

      # Initial render
      renderer.render_frame(app)

      # Hover over menu without clicking first
      menu1.on_mouse_enter

      # Menu should NOT open (menu system not active)
      menu1.open?.should be_false
      menubar.menu_system_active.should be_false
    end

    it "deactivates menu system when all menus are closed" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      menubar = CrymbleUI::MenuBar.new

      menu1 = CrymbleUI::Menu.new("File")
      menu1.add_child(CrymbleUI::MenuItem.new("New") { }) # a menu opens only with items to show
      menubar.add_child(menu1)
      window.add_child(menubar)
      app.root_widget = window

      # Initial render
      renderer.render_frame(app)

      # Click to open menu (activates system)
      menu1.trigger_click
      menubar.menu_system_active.should be_true

      # Click again to close menu (should deactivate system)
      menu1.trigger_click
      menu1.open?.should be_false
      menubar.menu_system_active.should be_false
    end
  end

  describe "Menu closing behavior" do
    it "closes menu when non-checkable item is clicked" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      menubar = CrymbleUI::MenuBar.new
      menu = CrymbleUI::Menu.new("File")

      # Regular non-checkable item
      item = CrymbleUI::MenuItem.new("Save")
      menu.add_child(item)

      menubar.add_child(menu)
      window.add_child(menubar)
      app.root_widget = window

      # Layout
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      # Open menu
      menu.trigger_click
      menu.open?.should be_true

      # Click the menu item (non-checkable)
      item.trigger_click

      # Menu should close
      menu.open?.should be_false
    end

    it "keeps menu open when checkable item is clicked" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      menubar = CrymbleUI::MenuBar.new
      menu = CrymbleUI::Menu.new("View")

      # Checkable item
      item = CrymbleUI::MenuItem.new("Show Toolbar", checkable: true)
      menu.add_child(item)

      menubar.add_child(menu)
      window.add_child(menubar)
      app.root_widget = window

      # Layout
      constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
      window.layout(constraints, CrymbleUI::Vec2.zero)

      # Open menu
      menu.trigger_click
      menu.open?.should be_true

      # Click the checkable menu item
      item.trigger_click

      # Menu should stay open
      menu.open?.should be_true
    end
  end

  describe "Issue (c): MenuItem hover highlighting clearing" do
    it "clears MenuItem highlighting when mouse exits (pixel test)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      menubar = CrymbleUI::MenuBar.new

      # Create menu with item using specific colors
      # MenuItem doesn't have background_color - it's transparent when not hovered
      # The "background" is the Popup's background_color
      popup_bg = CrymbleUI::Color.new(255, 255, 255, 255)
      item_hover = CrymbleUI::Color.new(100, 150, 250, 255)

      menu = CrymbleUI::Menu.new("File")
      item = CrymbleUI::MenuItem.new("New",
        hover_color: item_hover
      )
      menu.add_child(item)
      menubar.add_child(menu)
      window.add_child(menubar)
      app.root_widget = window

      # Initial render
      renderer.render_frame(app)

      # Open the menu
      menu.trigger_click
      renderer.render_frame(app)

      # Get popup layer for pixel testing
      popups = window.find_all_popups
      popups.size.should eq(1)
      popup = popups.first
      popup_layer = popup.layer.not_nil!
      backend = popup_layer.backend.as(CrymbleUI::Testing::TestRenderBackend)

      # Get pixel in center of menu item
      item_center_x = (item.bounds.x + item.bounds.width / 2).to_i
      item_center_y = (item.bounds.y + item.bounds.height / 2).to_i

      # Before hover - should be popup background color (item is transparent)
      pixel_before = backend.get_pixel(item_center_x, item_center_y)
      pixel_before.should eq(popup_bg)

      # Simulate hover
      item.on_mouse_enter
      renderer.render_frame(app)

      # During hover - should be hover color
      pixel_hover = backend.get_pixel(item_center_x, item_center_y)
      pixel_hover.should eq(item_hover)

      # Simulate mouse exit
      item.on_mouse_exit
      renderer.render_frame(app)

      # After exit - should return to popup background color (item is transparent again)
      pixel_after = backend.get_pixel(item_center_x, item_center_y)
      pixel_after.should eq(popup_bg)
    end

    it "repaints the MenuItem on mouse exit (popup pixels = a fresh un-hovered render)" do
      renderer, app, menu, item = menu_exit_app
      menu.trigger_click
      renderer.settle_rendering(app)
      popup_layer = menu_exit_popup_layer(app)
      unhovered = menu_exit_popup_pixels(renderer, popup_layer)

      item.on_mouse_enter
      renderer.settle_rendering(app)
      hovered = menu_exit_popup_pixels(renderer, popup_layer)
      hovered.should_not eq(unhovered) # instrument: the hover showed on screen

      item.on_mouse_exit
      renderer.settle_rendering(app)
      after = menu_exit_popup_pixels(renderer, popup_layer)

      fresh_renderer, fresh_app, fresh_menu, _ = menu_exit_app
      fresh_menu.trigger_click
      fresh_renderer.settle_rendering(fresh_app)
      fresh_layer = menu_exit_popup_layer(fresh_app)
      fresh_layer.bounds.should eq(popup_layer.bounds) # instrument: the same popup rect
      diff = after.zip(menu_exit_popup_pixels(fresh_renderer, fresh_layer)).count { |(a, b)| a != b }
      diff.should eq(0), "popup after the exit: #{diff} px differ from a fresh un-hovered render"
    end
  end
end
