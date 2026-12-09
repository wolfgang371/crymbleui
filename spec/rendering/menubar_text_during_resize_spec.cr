require "../spec_helper"
require "../../src/testing/test_renderer"

# Menu text (labels like "File", "Edit") must stay visible during a panel resize, not only after it stops (a bug
# once).
#
# The resize repaints the menubar's damage; every widget the damage meets repaints in it, parent first, so the
# Menu's label is painted over the strip in the same pass.

describe "MenuBar text during resize" do
  it "Menu text should be rendered during panel resize (not just after)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("Test", 800, 600)

    # Panel with menubar containing a menu
    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 300.0, 200.0)
    menubar = CrymbleUI::MenuBar.new
    menu = CrymbleUI::Menu.new("File")
    menubar.add_child(menu)

    panel.add_child(menubar)
    window.add_child(panel)
    app.root_widget = window

    # Initial render
    renderer.render_frame(app)

    # Verify Menu was rendered initially (check BEFORE settle_rendering)
    initial_primitive_count = renderer.primitive_count
    initial_primitive_count.should be > 0

    # Let rendering settle (additional frames until stable)
    renderer.settle_rendering(app)

    # Start resize on right edge
    panel_right_edge = 100.0 + 300.0 - 1.0 # the panel's last column: it paints 100 .. 100 + width - 1
    renderer.mouse_down(panel_right_edge, 150.0)
    renderer.render_frame(app)

    # Drag to resize panel by 50px (DURING resize, before mouse_up)
    renderer.mouse_move(panel_right_edge + 50.0, 150.0)
    renderer.render_frame(app)

    # Panel bounds should be updated
    panel.width.should eq(350.0)

    # The menu text must be VISIBLE during the resize — the original bug blanked it until mouse-up.
    # Behaviour check: sample the menu's composited region for glyph pixels.
    # The strip's own colour, read at the menu's corner (no glyph there): a text pixel is one that differs from it.
    mb = menu.absolute_bounds
    strip = renderer.backend.get_pixel(mb.x.to_i + 1, mb.y.to_i + 1)
    text_px = 0
    ((mb.x.to_i + 2)...(mb.x + mb.width).to_i - 2).each do |px|
      ((mb.y.to_i + 2)...(mb.y + mb.height).to_i - 2).each do |py|
        c = renderer.backend.get_pixel(px, py)
        text_px += 1 if c && c != strip
      end
    end
    text_px.should be > 0
  end
end
