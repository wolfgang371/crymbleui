require "../spec_helper"

# ONE PRIMITIVE DISPATCHER (RenderBackend#execute_primitive): a DrawPrimitive is executed as the backend op it names,
# with every field it carries, on every backend - a layer's widget, a window-direct overlay, the headless window. There
# were four dispatchers, two of them divergent: the headless one dropped DrawCircle and DrawImage, painted no DrawText
# and lost DrawRect's and DrawLine's width, and SFML's window path drew a DrawRect as an outline shape of its own (and
# counted it so) - so a headless overlay was neither painted nor counted as SFML's window paints and counts it.

private alias C = CrymbleUI::Color
private alias R = CrymbleUI::Rect
private alias V = CrymbleUI::Vec2

private INK = C.new(20, 90, 200, 255)
private PD_LOGO = embed_image("tutorials/crystal_logo.png")

private def pd_ledger : Hash(String, Int64)
  CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
end

# What `draw` paints into a fresh 40 x 30 backend (white, as a window buffer starts) and what the GPU ledger counts
# for it, from the same starting state (the switches compare against the last draw)
private def pd_outcome(draw : CrymbleUI::Testing::TestRenderBackend ->) : {Hash(String, Int64), Array(UInt32)}
  b = CrymbleUI::Testing::TestRenderBackend.fixture(40, 30)
  CrymbleUI::GpuWork.reset
  draw.call(b)
  {pd_ledger, b.capture_region_pixels(0, 0, 40, 30)}
end

private PD_CASES = [
  {CrymbleUI::FillRect.new(R.new(3.0, 4.0, 10.0, 6.0), INK),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.fill_rect(R.new(3.0, 4.0, 10.0, 6.0), INK) }},
  {CrymbleUI::DrawRect.new(R.new(3.0, 4.0, 20.0, 12.0), INK, 3.0),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_rect(R.new(3.0, 4.0, 20.0, 12.0), INK, 3.0) }},
  {CrymbleUI::DrawLine.new(V.new(2.0, 3.0), V.new(30.0, 20.0), INK, 3.0),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_line(2.0, 3.0, 30.0, 20.0, INK, 3.0) }},
  {CrymbleUI::DrawText.new("Hello", V.new(2.0, 3.0), INK, 12.0),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_text("Hello", V.new(2.0, 3.0), INK, 12.0) }},
  {CrymbleUI::DrawCircle.new(V.new(20.0, 15.0), 8.0, INK, false),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_circle(20.0, 15.0, 8.0, INK, false) }},
  {CrymbleUI::FillTriangle.new(V.new(2.0, 2.0), V.new(30.0, 5.0), V.new(10.0, 25.0), INK),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.fill_triangle(V.new(2.0, 2.0), V.new(30.0, 5.0), V.new(10.0, 25.0), INK) }},
  {CrymbleUI::DrawImage.new(PD_LOGO, R.new(4.0, 4.0, 16.0, 16.0), INK),
   ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_image(PD_LOGO, R.new(4.0, 4.0, 16.0, 16.0), INK) }},
]

describe "the one primitive dispatcher" do
  PD_CASES.each do |(primitive, op)|
    it "executes a #{primitive.class.name.split("::").last} as the op it names, every field honoured" do
      pd_outcome(->(b : CrymbleUI::Testing::TestRenderBackend) { b.execute_primitive(primitive) }).should eq(pd_outcome(op))
    end
  end

  # The headless window paints and counts a window-direct overlay as its window backend's ops - the ops SFML's window
  # backend runs for it: an outline as four edge rects, a circle, a text and an image drawn and counted, none dropped.
  it "draws a window-direct overlay on the headless window as the window's own ops" do
    overlay = PD_CASES.map(&.[0])
    renderer = CrymbleUI::Testing::TestRenderer.new(40, 30)
    CrymbleUI::GpuWork.reset
    renderer.render_primitives(overlay)
    window = {pd_ledger, renderer.backend.capture_region_pixels(0, 0, 40, 30)}
    window.should eq(pd_outcome(->(b : CrymbleUI::Testing::TestRenderBackend) { PD_CASES.each(&.[1].call(b)) }))
  end

  it "is the only place a primitive is dispatched on: no backend or renderer switches over primitive types" do
    sites = src_glob("src/**/*.cr").flat_map do |path|
      File.read_lines(path).each_with_index.compact_map do |line, i|
        "#{path}:#{i + 1}: #{line.strip}" if line.sub(/#.*/, "").matches?(/\bwhen DrawImage\b/)
      end.to_a
    end
    sites.reject(&.starts_with?("src/rendering/render_backend.cr:")).should be_empty,
      "a primitive is dispatched on by RenderBackend#execute_primitive only - a second dispatcher at:\n  " + sites.join("\n  ")
  end
end

# The overlay an app draws over its frame (App#overlay_primitives - a splash), drawn by the headless frame as
# WindowRenderer#render_frame draws it: after the layers, onto the window, through the window backend's ops
private class PdOverlayApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("overlay", 60, 40)
  end

  def overlay_primitives(window_width : Float64, window_height : Float64) : Array(CrymbleUI::DrawPrimitive)?
    [CrymbleUI::FillRect.new(R.new(window_width - 20.0, 4.0, 12.0, 10.0), INK)] of CrymbleUI::DrawPrimitive
  end
end

describe "the headless frame's overlay" do
  it "is drawn onto the window after the layers, as WindowRenderer#render_frame draws it" do
    app = PdOverlayApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(60, 40)
    renderer.render_frame(app)
    renderer.backend.get_pixel(45, 8).should eq(INK) # over the window's own composite
    renderer.backend.get_pixel(30, 8).should_not eq(INK)
  end
end
