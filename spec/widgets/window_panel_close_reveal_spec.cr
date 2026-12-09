require "../spec_helper"
require "../support/matrix_damage_support"
require "../../src/widgets/layer_box"
require "../../src/widgets/popup"

# A WindowPanel closed by its close button with no on_closed callback is HIDDEN (closed -> skip_render?): it stays in
# the tree, and so do its layers. What it covered must show after the close, and what it holds must not: the window,
# frame by frame from the close, equals a fresh build of the same window without that panel (Vmd.window_diff - every
# composited pixel). The close goes through the App's events at the close button, as a user's click does.
#
# Guards (green before the fix, by nature): a cover that goes by REMOVAL (on_closed + rebuild, a LayerBox the build
# drops, a Popup closed by a click outside), a cover dragged away, a maximized cover restored, and a reopened cover
# covering again.

private CR_COVER = CrymbleUI::Color.new(40, 40, 40, 255)
private CR_OTHER = CrymbleUI::Color.new(200, 60, 60, 255)
private CR_FULL  = CrymbleUI::Rect.new(0.0, 0.0, Vmd::W.to_f64, Vmd::H.to_f64)

enum CloseRevealCover
  None
  Panel         # an opaque panel, hidden by close()
  PanelCallback # an opaque panel whose on_closed drops it from the model and rebuilds
  PanelScroll   # a panel holding a ScrollView, hidden by close()
  PanelMatrix   # a panel holding a VirtualMatrix, hidden by close()
  LayerBox      # an opaque LayerBox, dropped by the build
end

# A window: a panel holding a matrix, a second panel beside it, and a cover above both (where `cover_rect` puts it).
# DSL-style: a new tree each build; the closed flag and the panel geometry carried by reconciliation.
class CloseRevealApp < CrymbleUI::App
  property show_cover : Bool = true
  getter adapter : Vmd::Adapter

  def initialize(@kind : CloseRevealCover, @cover_rect : CrymbleUI::Rect, seed : Int32 = 0)
    super()
    @adapter = Vmd::Adapter.new(200, 12)
    @adapter.seed = seed
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Close reveal", Vmd::W, Vmd::H)
    grid = CrymbleUI::WindowPanel.new("Grid", 10.0, 10.0, 420.0, 380.0, id: "grid")
    grid.add_child(Vmd::Matrix.new(@adapter, id: "m"))
    window.add_child(grid)
    other = CrymbleUI::WindowPanel.new("Other", 440.0, 10.0, 250.0, 380.0, z_index: 1, id: "other")
    other.add_child(SolidColorCell.new(CR_OTHER))
    window.add_child(other)
    add_cover(window) if @show_cover
    window
  end

  private def add_cover(window : CrymbleUI::Window) : Nil
    r = @cover_rect
    case @kind
    when .layer_box?
      box = CrymbleUI::LayerBox.new(r.x, r.y, r.width, r.height, z_index: 5, id: "cover")
      box.background_color = CR_COVER
      box.add_child(SolidColorCell.new(CR_COVER))
      window.add_child(box)
    when .none?
    else
      panel = CrymbleUI::WindowPanel.new("Cover", r.x, r.y, r.width, r.height, z_index: 5, id: "cover")
      case @kind
      when .panel_scroll?
        sv = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Vertical, id: "cover_sv")
        sv.set_content(SolidColorCell.new(CR_COVER))
        panel.add_child(sv)
      when .panel_matrix?
        panel.add_child(CrymbleUI::VirtualMatrix.new(Vmd::Adapter.new(50, 6, sticky: 1), id: "cover_m"))
      else
        panel.add_child(SolidColorCell.new(CR_COVER))
      end
      panel.on_closed { @show_cover = false; request_rebuild } if @kind.panel_callback?
      window.add_child(panel)
    end
  end

  def cover_panel : CrymbleUI::WindowPanel
    find("cover").not_nil!.as(CrymbleUI::WindowPanel)
  end
end

private def cr_start(app : CloseRevealApp) : CrymbleUI::Testing::TestRenderer
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  renderer.settle_rendering(app)
  renderer
end

# A fresh build of the window: the same cover kind at `rect` (shown or not), the model at `seed`. Built and settled
# whole; Widget.app is handed back to `app`, the window under test.
private def cr_fresh(app : CloseRevealApp, kind : CloseRevealCover, rect : CrymbleUI::Rect, seed : Int32, show : Bool) : CrymbleUI::Testing::TestRenderer
  fresh = CloseRevealApp.new(kind, rect, seed)
  fresh.show_cover = show
  renderer = cr_start(fresh)
  CrymbleUI::Widget.app = app
  renderer
end

private def cr_pixel(renderer : CrymbleUI::Testing::TestRenderer, x : Int32, y : Int32) : UInt32
  renderer.backend.capture_region_pixels(x, y, 1, 1)[0].to_u32
end

# A press and release at `at`, through the App
private def cr_click(app : CrymbleUI::App, at : CrymbleUI::Vec2) : Nil
  app.handle_mouse_move(at)
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
end

# The model changes while the cover is up (a write the user cannot see yet)
private def cr_change_model(app : CloseRevealApp, renderer : CrymbleUI::Testing::TestRenderer) : Nil
  app.adapter.seed = 3
  app.adapter.invalidate_all!
  renderer.settle_rendering(app)
end

private record CrFrame, diff : {Int32, String}, rendered : Array(String), occluded : Int32

# One frame, with its own counters
private def cr_frame(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer,
                     fresh : CrymbleUI::Testing::TestRenderer) : CrFrame
  CrymbleUI::LayerRenderer.reset_frame_counters
  renderer.render_frame(app)
  CrFrame.new(Vmd.window_diff(renderer, fresh), CrymbleUI::LayerRenderer.rendered_layer_ids.dup,
    CrymbleUI::LayerRenderer::FrameCounters.frame_layers_occluded)
end

# Frames 1-3 after an act, and the window settled: every one equal to `fresh`
private def cr_frames_match!(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer,
                             fresh : CrymbleUI::Testing::TestRenderer) : Array(CrFrame)
  frames = (1..3).map { cr_frame(app, renderer, fresh) }
  frames.each_with_index { |f, i| f.diff[0].should eq(0), "frame #{i + 1} after the act: #{f.diff[1]}" }
  renderer.settle_rendering(app)
  d = Vmd.window_diff(renderer, fresh)
  d[0].should eq(0), "settled after the act: #{d[1]}"
  frames
end

# The cover's close button pressed through the App. Instruments first: the cover is composited before the close
# (the window differs from the fresh build at the grid), the fresh build is no blank window (it shows the grid and
# the other panel), and the click closed the cover.
private def cr_close!(app : CloseRevealApp, renderer : CrymbleUI::Testing::TestRenderer,
                      fresh : CrymbleUI::Testing::TestRenderer, probe : {Int32, Int32} = {300, 200}) : Array(String)
  cover = app.cover_panel
  x, y = probe
  cr_pixel(renderer, x, y).should_not eq cr_pixel(fresh, x, y) # instrument: the cover is composited
  Vmd.window_diff(renderer, fresh)[0].should be > 0             # instrument: the cover shows
  cr_pixel(fresh, 560, 200).should eq 0xC83C3CFF_u32            # instrument: the fresh build shows the other panel
  hidden = [] of String
  cover.each_layer_in_subtree { |l| hidden << l.id }
  hidden.empty?.should be_false # instrument: the cover owns layers
  cr_click(app, cover.close_button_rect.center)
  app.find("cover").try(&.as(CrymbleUI::WindowPanel).closed.should(be_true)) # instrument: the click closed it
  hidden
end

describe "a WindowPanel hidden by its close button" do
  # RED before the fix: the hidden cover's opaque layer still counts as covering - the grid panel, its matrix and the
  # other panel are never rendered after the close (they were covered from the first frame)
  it "shows what it covered, from the close frame on: a matrix panel and another panel" do
    app = CloseRevealApp.new(CloseRevealCover::Panel, CR_FULL)
    renderer = cr_start(app)
    fresh = cr_fresh(app, CloseRevealCover::Panel, CR_FULL, 0, false)
    hidden = cr_close!(app, renderer, fresh)
    frames = cr_frames_match!(app, renderer, fresh)
    # the close frame: nothing counts as covered, and no layer of the hidden subtree is painted, then or after
    frames[0].occluded.should eq 0
    frames.each_with_index do |f, i|
      (f.rendered & hidden).should eq([] of String), "frame #{i + 1} painted the hidden panel's layers"
    end
  end

  # RED before the fix: the grid keeps the cells it showed before the model changed under the cover
  it "shows what changed under it while it was up" do
    app = CloseRevealApp.new(CloseRevealCover::Panel, CR_FULL)
    app.show_cover = false
    renderer = cr_start(app)
    Vmd.window_diff(renderer, cr_fresh(app, CloseRevealCover::Panel, CR_FULL, 0, false))[0].should eq 0 # instrument
    app.show_cover = true
    app.request_rebuild
    renderer.settle_rendering(app)
    cr_change_model(app, renderer)
    fresh = cr_fresh(app, CloseRevealCover::Panel, CR_FULL, 3, false)
    cr_close!(app, renderer, fresh)
    cr_frames_match!(app, renderer, fresh)
  end

  # RED before the fix: the composite skips only a hidden OWNER - the ScrollView inside the hidden panel stays on
  # screen (no occlusion involved: the panel covers nothing)
  it "takes its ScrollView with it" do
    small = CrymbleUI::Rect.new(450.0, 250.0, 230.0, 140.0)
    app = CloseRevealApp.new(CloseRevealCover::PanelScroll, small)
    renderer = cr_start(app)
    fresh = cr_fresh(app, CloseRevealCover::PanelScroll, small, 0, false)
    hidden = cr_close!(app, renderer, fresh, {560, 300})
    frames = cr_frames_match!(app, renderer, fresh)
    frames.each_with_index do |f, i|
      (f.rendered & hidden).should eq([] of String), "frame #{i + 1} painted the hidden panel's layers"
    end
  end

  # RED before the fix: both causes - its matrix's layers stay composited, and it keeps covering what is below
  it "takes its VirtualMatrix with it and shows what it covered" do
    app = CloseRevealApp.new(CloseRevealCover::PanelMatrix, CR_FULL)
    renderer = cr_start(app)
    fresh = cr_fresh(app, CloseRevealCover::PanelMatrix, CR_FULL, 0, false)
    hidden = cr_close!(app, renderer, fresh)
    frames = cr_frames_match!(app, renderer, fresh)
    frames[0].occluded.should eq 0
    frames.each_with_index do |f, i|
      (f.rendered & hidden).should eq([] of String), "frame #{i + 1} painted the hidden panel's layers"
    end
  end
end

describe "a cover that goes away (guards)" do
  it "a panel whose on_closed removes it: what it covered shows, the model change under it included" do
    app = CloseRevealApp.new(CloseRevealCover::PanelCallback, CR_FULL)
    renderer = cr_start(app)
    cr_change_model(app, renderer)
    fresh = cr_fresh(app, CloseRevealCover::PanelCallback, CR_FULL, 3, false)
    cr_close!(app, renderer, fresh)
    app.find("cover").should be_nil # instrument: removed, not hidden
    cr_frames_match!(app, renderer, fresh)
  end

  it "a panel dragged off by its title bar: the window equals a fresh one with the panel where it was dropped" do
    start = CrymbleUI::Rect.new(0.0, 0.0, 450.0, 420.0)
    app = CloseRevealApp.new(CloseRevealCover::Panel, start)
    renderer = cr_start(app)
    cover = app.cover_panel
    at = CrymbleUI::Vec2.new(100.0, cover.title_bar_height / 2.0)
    app.handle_mouse_move(at)
    app.handle_mouse_down(at)
    x = at.x
    10.times do
      x += 24.0
      app.handle_mouse_move(CrymbleUI::Vec2.new(x, at.y))
      renderer.render_frame(app)
    end
    app.handle_mouse_up(CrymbleUI::Vec2.new(x, at.y))
    moved = app.cover_panel
    moved.x.should eq 240.0 # instrument: the drag moved it off the grid panel
    fresh = cr_fresh(app, CloseRevealCover::Panel, CrymbleUI::Rect.new(moved.x, moved.y, moved.width, moved.height), 0, true)
    cr_frames_match!(app, renderer, fresh)
  end

  it "a maximized panel restored: what it covered shows, the model change under it included" do
    small = CrymbleUI::Rect.new(450.0, 300.0, 230.0, 100.0)
    app = CloseRevealApp.new(CloseRevealCover::Panel, small)
    renderer = cr_start(app)
    cr_click(app, app.cover_panel.maximize_button_rect.center)
    renderer.settle_rendering(app)
    app.cover_panel.maximized.should be_true # instrument
    cr_pixel(renderer, 300, 200).should eq 0x282828FF_u32 # instrument: it covers the grid
    cr_change_model(app, renderer)
    cr_click(app, app.cover_panel.maximize_button_rect.center)
    fresh = cr_fresh(app, CloseRevealCover::Panel, small, 3, true)
    cr_frames_match!(app, renderer, fresh)
    app.cover_panel.maximized.should be_false # instrument
  end

  it "a LayerBox the build drops: what it covered shows, the model change under it included" do
    app = CloseRevealApp.new(CloseRevealCover::LayerBox, CR_FULL)
    renderer = cr_start(app)
    cr_pixel(renderer, 300, 200).should eq 0x282828FF_u32 # instrument: it covers the grid
    cr_change_model(app, renderer)
    fresh = cr_fresh(app, CloseRevealCover::LayerBox, CR_FULL, 3, false)
    app.show_cover = false
    app.request_rebuild
    cr_frames_match!(app, renderer, fresh)
  end

  it "a Popup closed by a click outside it: what it covered shows, the model change under it included" do
    app = CloseRevealApp.new(CloseRevealCover::None, CR_FULL)
    renderer = cr_start(app)
    window = app.root.not_nil!.as(CrymbleUI::Window)
    popup = CrymbleUI::Popup.new(width: 680.0, height: 395.0, background_color: CR_COVER, id: "pop")
    popup.target_x = 5.0
    popup.target_y = 5.0
    popup.on_click_outside_callback = -> { window.remove_overlay(popup); nil }
    window.add_overlay(popup)
    window.mark_needs_layout
    renderer.settle_rendering(app)
    cr_pixel(renderer, 300, 200).should eq 0x282828FF_u32 # instrument: it covers the grid
    cr_change_model(app, renderer)
    fresh = cr_fresh(app, CloseRevealCover::None, CR_FULL, 3, false)
    cr_click(app, CrymbleUI::Vec2.new(698.0, 418.0))
    window.overlays.includes?(popup).should be_false # instrument: the click outside closed it
    cr_frames_match!(app, renderer, fresh)
  end

  it "a hidden panel reopened covers again" do
    app = CloseRevealApp.new(CloseRevealCover::Panel, CR_FULL)
    renderer = cr_start(app)
    fresh = cr_fresh(app, CloseRevealCover::Panel, CR_FULL, 0, false)
    cr_close!(app, renderer, fresh)
    renderer.settle_rendering(app)
    app.cover_panel.open
    covered = cr_fresh(app, CloseRevealCover::Panel, CR_FULL, 0, true)
    cr_frames_match!(app, renderer, covered)
  end
end
