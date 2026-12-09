require "../spec_helper"
require "../../src/widgets/window_panel"
require "../../src/widgets/window"
require "../../src/testing/test_renderer"

# crymbleui draws no edge exactly through a pixel centre directly on the WINDOW. On the window a centre lying
# exactly on a shape's edge is decided by the GL implementation (OpenGL leaves that tie to it: this box's NVIDIA driver
# puts it on the other row than the web canvas, which follows PixelSnap.fill_edge); the headless window buffer decides
# it by centre coverage, left-and-top (TestRenderBackend#fill_box: a centre on a left or top edge is in, on a right or
# bottom edge out). So the RULE is asserted - every rect the window is handed lies on whole pixels - and then what the
# window shows, which on whole edges no tie rule can change.
#
# What crymbleui draws on the window itself: layer composites (whole by construction: composite_region), the
# background clear, and a WindowPanel's chrome border - which frames the panel's COMPOSITED layer, so border and layer
# coincide by construction, wherever the panel's float rect lies.

private def wde_window(x : Float64, y : Float64, w : Float64, h : Float64)
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  window = CrymbleUI::Window.new("t", 400, 300)
  panel = CrymbleUI::WindowPanel.new("P", x, y, w, h)
  window.add_child(panel)
  app.root_widget = window
  app.build_tree
  renderer.settle_rendering(app)
  # instrument: the panel kept its float rect (on the layout grid)
  {panel.x, panel.y, panel.width, panel.height}.should eq({x, y, w, h}.map { |v| CrymbleUI::Layout.on_grid(v) })
  {renderer, app, panel}
end

# Every rect a frame hands the window, logged (TestRenderBackend#fill_log)
private def wde_frame_fills(renderer, app) : Array(CrymbleUI::Rect)
  log = [] of CrymbleUI::Rect
  renderer.backend.fill_log = log
  app.root.not_nil!.mark_needs_render
  renderer.render_frame(app)
  renderer.backend.fill_log = nil
  log
end

private def wde_whole?(v : Float64) : Bool
  v == v.floor
end

private def wde_off_grid(rects : Array(CrymbleUI::Rect)) : Array(CrymbleUI::Rect)
  rects.reject { |r| {r.x, r.y, r.x + r.width, r.y + r.height}.all? { |v| wde_whole?(v) } }
end

# Fractional geometries: a y or a height on .5 (an edge exactly through a pixel centre), x and width too, quarters
WDE_GEOMETRIES = [
  {10.0, 20.5, 200.0, 150.0},
  {10.0, 20.0, 200.0, 150.5},
  {10.5, 20.5, 200.5, 150.5},
  {10.25, 20.75, 200.0, 150.25},
]

describe "window-direct edges (no edge exactly through a pixel centre on the window)" do
  WDE_GEOMETRIES.each do |(x, y, w, h)|
    it "hands the window only whole-pixel rects for a panel at #{x}, #{y}, #{w} x #{h} - one border a frame" do
      renderer, app, _ = wde_window(x, y, w, h)
      draw_rects = renderer.backend.draw_rect_count
      fills = wde_frame_fills(renderer, app)
      (renderer.backend.draw_rect_count - draw_rects).should eq 1 # the panel's border, once a frame: no other outline
      fills.size.should eq 4                                       # instrument: the border's four edge rects, logged
      wde_off_grid(fills).should be_empty
    end

    it "draws a panel's border on the first and last rows and columns its layer covers, at #{x}, #{y}, #{w} x #{h}" do
      renderer, _, panel = wde_window(x, y, w, h)
      # where the compositor puts the panel's layer (composite_region: snap the position, cover the extent)
      left = CrymbleUI::PixelSnap.snap(x).to_i
      top = CrymbleUI::PixelSnap.snap(y).to_i
      right = left + CrymbleUI::PixelSnap.cover(w) - 1
      bottom = top + CrymbleUI::PixelSnap.cover(h) - 1
      px = ->(cx : Int32, cy : Int32) { renderer.backend.get_pixel(cx, cy) }
      background = px.call(399, 299) # far from the panel: the window's background
      border = panel.border_color
      border.should_not eq(background)              # instrument: a border pixel can be told from the background
      border.should_not eq(panel.background_color)  # ... and from the panel's body
      mid_x = left + 40
      mid_y = top + 70
      {px.call(mid_x, top - 1), px.call(mid_x, bottom + 1)}.should eq({background, background})
      {px.call(mid_x, top), px.call(mid_x, bottom)}.should eq({border, border})
      px.call(mid_x, top + 1).should_not eq(border)    # 1 px, not 2
      px.call(mid_x, bottom - 1).should_not eq(border)
      px.call(right, mid_y).should eq(border)
      px.call(right + 1, mid_y).should eq(background)
      px.call(right - 1, mid_y).should_not eq(border)
      px.call(left, mid_y).should eq(border)
      px.call(left - 1, mid_y).should eq(background)
      px.call(left + 1, mid_y).should_not eq(border)
    end
  end

  # A panel moved by a fraction: what the window shows, its border included, is the panel at the position its layer
  # snaps to (the interior alone: spec/rendering/composite_snap_spec.cr)
  {
    {20.5, 40.0, 21.0, 40.0},
    {20.0, 40.5, 20.0, 41.0},
    {20.5, 40.5, 21.0, 41.0},
    {20.3, 40.7, 20.0, 41.0},
  }.each do |(x, y, sx, sy)|
    it "shows a panel at #{x}, #{y} exactly as one at #{sx}, #{sy}, border included" do
      at = wde_window(x, y, 200.0, 150.0)[0].backend.capture_region_pixels(0, 0, 400, 300)
      snapped = wde_window(sx, sy, 200.0, 150.0)[0].backend.capture_region_pixels(0, 0, 400, 300)
      differ = (0...at.size).count { |i| at[i] != snapped[i] }
      differ.should eq 0
    end
  end
end
