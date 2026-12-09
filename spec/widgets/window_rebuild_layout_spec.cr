require "../spec_helper"

# A rebuild makes a new Window; what lays its overlays out goes on from the old one - as the overlays do (the window's
# copy_state_from) - so a rebuild that changes nothing lays out only what the build made new: the window and its
# children, not a new overlay host. Without overlays and with them.
class WindowRebuildApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Rebuild", 400, 300)
    window.add_child(CrymbleUI::Text.new("one"))
    window
  end
end

private def wr_rebuild_layouts(app : WindowRebuildApp, renderer : CrymbleUI::Testing::TestRenderer) : Int32
  before = CrymbleUI::Widget::Counters.full_layouts
  app.request_rebuild
  renderer.settle_rendering(app)
  CrymbleUI::Widget::Counters.full_layouts - before
end

describe "a rebuilt Window" do
  it "lays out the window and its child, nothing more" do
    app = WindowRebuildApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)
    wr_rebuild_layouts(app, renderer).should eq(2)
  end

  it "lays out an overlay opened on it after the rebuild, and keeps one opened before" do
    app = WindowRebuildApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)
    before = CrymbleUI::Popup.new(width: 80.0, height: 40.0)
    app.root.as(CrymbleUI::Window).add_overlay(before)
    renderer.settle_rendering(app)
    wr_rebuild_layouts(app, renderer).should eq(2) # the open popup is laid out where it was: nothing to do
    window = app.root.as(CrymbleUI::Window)
    window.overlays.should eq([before])
    before.bounds.size.should eq(CrymbleUI::Size.new(80.0, 40.0))
    after = CrymbleUI::Popup.new(width: 60.0, height: 30.0)
    window.add_overlay(after)
    renderer.settle_rendering(app)
    after.bounds.size.should eq(CrymbleUI::Size.new(60.0, 30.0)) # the host that went on lays it out
  end

  it "shares nothing with the window it replaced: the old one's list changes tell the new one nothing" do
    app = WindowRebuildApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)
    old = app.root.as(CrymbleUI::Window)
    app.request_rebuild
    renderer.settle_rendering(app)
    window = app.root.as(CrymbleUI::Window)
    window.should_not be(old) # the instrument: the rebuild made a new window
    version = window.overlay_version
    old.@overlay_host.should be_nil
    old.add_overlay(CrymbleUI::Popup.new(width: 50.0, height: 20.0))
    window.overlay_version.should eq(version)
  end
end
