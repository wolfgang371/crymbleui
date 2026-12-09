require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/menubar"
require "../../src/widgets/menu"

# Regression guards:
#   1. A click on the MenuBar BACKGROUND (not a button) must CLOSE an open menu — the
#      click is not inside the menu (Widget#within?: its label, its dropdown).
#   2. ESC must NOT tear down a standalone Popup — only menus are dismissable.

private def fresh(width = 800, height = 600)
  renderer = CrymbleUI::Testing::TestRenderer.new(width, height)
  app = TestApp.new
  window = CrymbleUI::Window.new("Test", width, height)
  {renderer, app, window}
end

describe "menu/overlay teardown" do
  it "closes an open menu when the MenuBar BACKGROUND is clicked" do
    renderer, app, window = fresh
    menubar = CrymbleUI::MenuBar.new
    menu = CrymbleUI::Menu.new("File")
    menu.add_child(CrymbleUI::MenuItem.new("New") { }) # a menu opens only with items to show
    menubar.add_child(menu)
    window.add_child(menubar)
    app.root_widget = window
    renderer.render_frame(app)

    menu.trigger_click
    menu.open?.should be_true
    menubar.menu_system_active.should be_true

    # Click the bar background, far to the right of the "File" button (still on the bar,
    # not on the dropdown which hangs below the button on the left).
    app.handle_mouse_down(CrymbleUI::Vec2.new(700.0, 3.0))

    # The discriminating assertion: were the bar inside the menu, the menu - and with it
    # the bar's menu mode, which is derived from it - would stay open.
    menu.open?.should be_false
    menubar.menu_system_active.should be_false
  end

  it "dismisses menus only (a MenuBar has nothing to tear down, a Popup is not a menu)" do
    menu = CrymbleUI::Menu.new("File")
    menubar = CrymbleUI::MenuBar.new
    popup = CrymbleUI::Popup.new(width: 200.0, height: 150.0)

    # Dismissable = the teardown set: an outside-click / ESC closes these. {Menu} - a MenuBar
    # has nothing to tear down (its menu mode is derived from its menus) - NEVER a Popup (so
    # ESC leaves a standalone popup open).
    menu.is_a?(CrymbleUI::Dismissable).should be_true
    menubar.is_a?(CrymbleUI::Dismissable).should be_false
    popup.is_a?(CrymbleUI::Dismissable).should be_false
  end
end
