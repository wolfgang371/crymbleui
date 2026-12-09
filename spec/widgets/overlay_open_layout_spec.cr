require "../spec_helper"
require "../../src/testing/test_renderer"

# An overlay opened or closed lays out the overlay (and what lays overlays out), never the window: the window's
# layout uses no overlay's size, so neither the window nor a widget beside the overlay re-lays out (each widget's
# layout serial is the instrument: a full layout issues a new one). Nor does the menu that opened it: the open places
# its dropdown (the overlay host lays it out there) and gives its items the label column its plan measured.

private class OoMenuApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("menu", 1200, 800) do
      menubar(id: "bar") do
        menu("File", id: "file") { 12.times { |i| menu_item("Item #{i}") { } } }
      end
      vstack(spacing: 2.0) { 30.times { |i| text("line #{i} under the menu") } }
    end
  end
end

private def oo_click(app, r, at) : Nil
  CrymbleUI::Clock.advance(1.second)
  r.mouse_down(at.x, at.y)
  r.mouse_up(at.x, at.y)
  r.render_frame(app)
end

private def oo_serials(app) : Array(UInt64)
  [app.root.not_nil!, app.find("bar").not_nil!, app.find("file").not_nil!].map(&.@layout_serial)
end

describe "an overlay opened and closed" do
  it "lays out neither the window nor the menu bar nor the menu that opened it" do
    r = CrymbleUI::Testing::TestRenderer.new(1200, 800)
    app = OoMenuApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    r.settle_rendering(app)
    b = app.find("file").not_nil!.absolute_bounds
    at = CrymbleUI::Vec2.new(b.x + b.width / 2.0, b.y + b.height / 2.0)
    oo_click(app, r, at) # the first open (its items' first layout)
    oo_click(app, r, at)
    2.times do
      ["open", "close"].each do |what|
        before = oo_serials(app)
        roots = CrymbleUI::Widget::Counters.layout_count
        oo_click(app, r, at)
        app.root.not_nil!.find_all_popups.size.should eq(what == "open" ? 1 : 0) # the instrument: it opened / closed
        (CrymbleUI::Widget::Counters.layout_count - roots).should eq(0), "#{what}: a root layout"
        oo_serials(app).should eq(before), "#{what}: the window, the bar or the menu re-laid out"
      end
    end
  end
end
