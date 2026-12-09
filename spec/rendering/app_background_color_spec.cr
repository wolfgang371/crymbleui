require "../spec_helper"
require "../../src/testing/test_renderer"
require "../support/window_renderer_double"

include CrymbleUI

# App that overrides background color (simulates license-based coloring)
class CustomBgApp < CrymbleUI::App
  property custom_bg : CrymbleUI::Color? = nil

  def build : CrymbleUI::Widget
    Window.new("Test", 400, 300)
  end

  def app_background_color : CrymbleUI::Color?
    @custom_bg
  end
end

describe "App background color" do
  it "returns nil by default (use theme)" do
    app = TestApp.new
    app.app_background_color.should be_nil
  end

  it "renderer uses custom app background color when overridden" do
    # The window renderer itself (WindowRenderer#render_frame syncs the clear colour each frame), not the
    # headless TestRenderer's copy of that line.
    with_spec_window_renderer(400, 300) do |renderer|
      app = CustomBgApp.new
      dark_green = CrymbleUI::Color.new(0, 51, 0, 255)
      app.custom_bg = dark_green
      # The override must differ from what the window shows without it: the theme's app background.
      dark_green.should_not eq CrymbleUI::Theme.current.app_background

      renderer.start(app)
      60.times { break unless renderer.tick }

      # A corner no widget covers shows the window's clear colour.
      renderer.window.get_pixel(0, 0).should eq dark_green
    end
  end

  it "renderer falls back to default when app_background_color is nil" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = CustomBgApp.new
    # custom_bg is nil by default

    app.build_tree
    renderer.settle_rendering(app)

    # Should use default white (TestRenderer default)
    window_backend = renderer.backend
    pixel = window_backend.get_pixel(0, 0)
    pixel.should_not be_nil
    pixel = pixel.not_nil!
    pixel.r.should eq 255_u8
    pixel.g.should eq 255_u8
    pixel.b.should eq 255_u8
  end
end
