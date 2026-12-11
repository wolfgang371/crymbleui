require "../spec_helper"
require "../support/window_renderer_double"
require "../../src/rendering/sfml_renderer"

# `window(title, width, height, resizable: false)`: the OS window opens without the Resize style - no resize border,
# no maximize button (SFML drops both: Windows WS_THICKFRAME | WS_MAXIMIZEBOX, X11 min = max size hints and no
# resize / maximize in the Motif hints). Asserted at the style the desktop renderer creates its window with, reached
# the way CrymbleUI.run reaches it (SFMLRenderer.for the built root): building the renderer opens no window
# (ensure_window, at start), so this runs headless.

private class ResizableSpecApp < CrymbleUI::App
  state resizable : Bool = true
  getter flag_given : Bool

  def initialize(@flag_given : Bool, resizable : Bool = true)
    super()
    @resizable = resizable
  end

  def build : CrymbleUI::Widget
    if flag_given
      window("Fixed", 320, 200, resizable: resizable) { text("hello") }
    else
      window("Plain", 320, 200) { text("hello") }
    end
  end
end

# The style the desktop renderer for `app` creates its OS window with; puts back the globals a renderer installs
private def wr_style(app : CrymbleUI::App) : UInt32
  saved = CrymbleUI::Widget.spec_renderer_globals
  begin
    app.build_tree
    CrymbleUI::SFMLRenderer.for(app.root.as(CrymbleUI::Window)).window_style
  ensure
    CrymbleUI::Widget.spec_restore_renderer_globals(saved)
  end
end

describe "window(..., resizable:)" do
  it "opens a window without the resize style, with a title bar and a close button, for resizable: false" do
    style = wr_style(ResizableSpecApp.new(flag_given: true, resizable: false))
    (style & SF::Style::Resize).should eq 0
    style.should eq(SF::Style::Titlebar | SF::Style::Close)
  end

  it "opens a resizable window by default, as before the option existed" do
    wr_style(ResizableSpecApp.new(flag_given: false)).should eq SF::Style::Default
  end

  it "opens a resizable window for resizable: true" do
    wr_style(ResizableSpecApp.new(flag_given: true, resizable: true)).should eq SF::Style::Default
  end

  it "keeps the style the window opened with when a rebuild changes resizable (the style is fixed at creation)" do
    saved = CrymbleUI::Widget.spec_renderer_globals
    begin
      app = ResizableSpecApp.new(flag_given: true, resizable: false)
      app.build_tree
      renderer = CrymbleUI::SFMLRenderer.for(app.root.as(CrymbleUI::Window))
      app.resizable = true
      app.rebuild
      app.root.as(CrymbleUI::Window).resizable.should be_true
      renderer.window_style.should eq(SF::Style::Titlebar | SF::Style::Close)
    ensure
      CrymbleUI::Widget.spec_restore_renderer_globals(saved)
    end
  end

  it "lays out at the size a resize brings even when not resizable (a window manager may resize it anyway)" do
    app = ResizableSpecApp.new(flag_given: true, resizable: false)
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(320, 200)
    renderer.settle_rendering(app)
    root = app.root.not_nil!
    root.bounds.width.should eq 320.0
    renderer.resize(400, 260)
    renderer.settle_rendering(app)
    root.bounds.width.should eq 400.0
    root.bounds.height.should eq 260.0
  end
end
