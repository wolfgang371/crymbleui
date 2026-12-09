require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/window"

# DSL app with a closeable panel
class ClosablePanelApp < CrymbleUI::App
    state show_panel : Bool = true

    # The window's clear colour: a fixture colour, so "the panel is gone" is "this colour shows there"
    BACKGROUND = CrymbleUI::Color.new(30, 90, 60, 255)

    def app_background_color : CrymbleUI::Color?
        BACKGROUND
    end

    def build : CrymbleUI::Widget
        window("Test", 400, 300) do
            if @show_panel
                window_panel("My Panel", x: 50.0, y: 50.0, width: 200.0, height: 150.0, id: "panel") do
                    text("Panel content", id: "panel_text")
                end
            end
        end
    end
end

describe "Closed panel ghost rendering" do
    it "closed panel is not visible after close (X button path)" do
        renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
        app = ClosablePanelApp.new
        app.build_tree
        renderer.settle_rendering(app)

        # The window background shows away from the panel; the open panel's title bar and body (the ghost a
        # still-composited closed panel leaves) both differ from it
        background = ClosablePanelApp::BACKGROUND
        renderer.backend.get_pixel(350, 280).should eq(background)
        background.should_not eq(CrymbleUI::Theme.current.panel_background)
        renderer.backend.get_pixel(75, 55).should_not eq(background)
        renderer.backend.get_pixel(150, 150).should_not eq(background)

        # Close it the way a user does: click its X button (the panel stays in the tree, closed)
        panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
        x_button = panel.close_button_rect
        renderer.mouse_down(x_button.x + x_button.width / 2, x_button.y + x_button.height / 2)
        renderer.mouse_up(x_button.x + x_button.width / 2, x_button.y + x_button.height / 2)
        renderer.settle_rendering(app) # the close requests a rebuild

        app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).closed.should be_true

        # Where the panel was, the window shows its plain background: no title bar, no body
        renderer.backend.get_pixel(75, 55).should eq(background)
        renderer.backend.get_pixel(150, 150).should eq(background)
    end
end
