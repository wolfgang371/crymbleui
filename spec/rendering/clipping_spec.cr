require "../spec_helper"
require "../../src/testing/test_renderer"

# Tests for layer/widget clipping
# Issue: Widgets can draw outside their boundaries, causing visual artifacts
# This tests that rendering respects widget bounds and doesn't draw outside

# The light theme with a gray popup background (the light popup is white, like the window behind it). The
# popup layer clears its over-allocated buffer to that colour, so a composite that draws past the popup's
# bounds shows a gray slab, told apart from the window. Each example sets :light again in its `ensure`, so the
# gray theme is never CURRENT past its example. Its registration does outlive the example (Theme has no
# unregister): harmless, because nothing else selects :clipping_gray_popup by name, a later call re-registers
# the same data under it, and the one reader of the theme list (theme_spec, Theme.available) only checks that
# :light and :dark are in it.
private def use_gray_popup_theme : CrymbleUI::Color
  data = JSON.parse(CrymbleUI::Theme::LIGHT_JSON).as_h
  colors = data["colors"].as_h
  colors["popup.background"] = JSON::Any.new("#808080")
  data["colors"] = JSON::Any.new(colors)
  CrymbleUI::Theme.register(:clipping_gray_popup, CrymbleUI::ThemeData.from_json_string(data.to_json))
  CrymbleUI::Theme.set(:clipping_gray_popup)
  CrymbleUI::Theme.current.popup_background
end

# The window clears to a fixture colour, so "nothing drawn here" is "this colour shows here".
private class ClippingApp < TestApp
  BACKGROUND = CrymbleUI::Color.new(30, 60, 90, 255)

  def app_background_color : CrymbleUI::Color?
    BACKGROUND
  end
end

# A File menu with `count` items, opened (and its first item hovered) through the mouse.
private def open_menu_popup(renderer, app, window, count : Int32, hover_color : CrymbleUI::Color)
  menubar = CrymbleUI::MenuBar.new
  menu = CrymbleUI::Menu.new("File")
  items = Array.new(count) { |i| CrymbleUI::MenuItem.new("Item #{i}", hover_color: hover_color) }
  items.each { |item| menu.add_child(item) }
  menubar.add_child(menu)
  window.add_child(menubar)
  app.root_widget = window
  renderer.settle_rendering(app)

  m = menu.absolute_bounds
  renderer.mouse_down(m.x + m.width / 2, m.y + m.height / 2)
  renderer.mouse_up(m.x + m.width / 2, m.y + m.height / 2)
  renderer.settle_rendering(app)

  popup = window.find_all_popups.first
  i = items.first.absolute_bounds
  renderer.mouse_move(i.x + i.width / 2, i.y + i.height / 2)
  renderer.settle_rendering(app)
  popup
end

describe "Clipping (Layer Bounds)" do
  describe "MenuItem in Popup" do
    it "does not draw outside popup bounds (pixel test)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = ClippingApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      hover = CrymbleUI::Color.new(100, 150, 250, 255)
      gray = use_gray_popup_theme
      popup = open_menu_popup(renderer, app, window, 1, hover)
      window_backend = renderer.backend

      b = popup.absolute_bounds
      center_y = (b.y + b.height / 2).to_i
      # Precondition: the popup is open and painted where it is (its item, full width, hovered). The items
      # cover the popup; its gray is only the layer clear, which shows wherever the buffer is composited.
      window_backend.get_pixel((b.x + 2).to_i, center_y).should eq hover # left of its label

      # Just past its right edge the window shows its own background, as it does far from the popup at that
      # height; that colour differs from the popup's gray and the item's hover colour, so a leak of either
      # cannot pass.
      background = ClippingApp::BACKGROUND
      background.should_not eq gray
      background.should_not eq hover
      window_backend.get_pixel(780, center_y).should eq background
      window_backend.get_pixel((b.x + b.width + 5).to_i, center_y).should eq background
    ensure
      CrymbleUI::Theme.set(:light) # the gray-popup theme is not current past its example
    end

    it "does not draw outside popup bounds on bottom edge (pixel test)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      app = ClippingApp.new
      window = CrymbleUI::Window.new("Test", 800, 600)
      hover = CrymbleUI::Color.new(100, 150, 250, 255)
      gray = use_gray_popup_theme
      popup = open_menu_popup(renderer, app, window, 5, hover)
      window_backend = renderer.backend

      b = popup.absolute_bounds
      center_x = (b.x + b.width / 2).to_i
      # Precondition: the popup is open and painted where it is (its first item hovered)
      first = popup.children.first.absolute_bounds
      window_backend.get_pixel((first.x + 2).to_i, (first.y + first.height / 2).to_i).should eq hover # left of its label

      # Below the popup's bottom edge the window shows its own background (as far below), not the popup's gray
      background = ClippingApp::BACKGROUND
      background.should_not eq gray
      background.should_not eq hover
      window_backend.get_pixel(center_x, 590).should eq background
      window_backend.get_pixel(center_x, (b.y + b.height + 5).to_i).should eq background
    ensure
      CrymbleUI::Theme.set(:light) # the gray-popup theme is not current past its example
    end
  end

end
