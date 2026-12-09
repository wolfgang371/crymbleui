require "../spec_helper"

# THE GPU LEDGER'S SUBMISSION FIELDS (GpuWork): what a GPU is handed, counted by ONE definition - SFML's own
# decomposition - whichever backend draws. draw_calls and vertices as SFML submits them (a Shape is a triangle fan of
# its points + 2: a rect 6, a triangle 5, a line 6, a 30-point circle 32; draw_rect is four rect shapes; text is 6
# vertices per glyph quad, one quad per non-whitespace character), fill_px (each draw's bounding box within the clip
# and the surface), clear_px (every cleared pixel), and the state switches between consecutive draws - target (the
# surface drawn into), texture (what a draw samples), blend, clip (an effective scissor change). The older fields keep
# their meaning ("real objects of this backend") and are not asserted here.

private def ledger : Hash(String, Int64)
  CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
end

private def delta(&) : Hash(String, Int64)
  before = ledger
  yield
  after = ledger
  after.to_h { |k, v| {k, v - before[k]} }
end

private BLACK = CrymbleUI::Color.new(0, 0, 0, 255)

{true, false}.each do |pixels|
  describe "the GPU ledger's submissions on a TestRenderBackend (pixels: #{pixels})" do
    it "counts each shape as SFML submits it: draw calls, vertices, its box's pixels" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: pixels)
      d = delta { b.fill_rect(CrymbleUI::Rect.new(10.0, 10.0, 10.0, 20.0), BLACK) }
      {d["draw_calls"], d["vertices"], d["fill_px"]}.should eq({1, 6, 200})
      d = delta { b.draw_rect(CrymbleUI::Rect.new(10.0, 10.0, 10.0, 20.0), BLACK, 1.0) }
      {d["draw_calls"], d["vertices"], d["fill_px"]}.should eq({4, 24, 60}) # four edge rects: 10 + 10 + 20 + 20
      d = delta { b.draw_line(0.0, 50.0, 10.0, 50.0, BLACK, 2.0) }
      {d["draw_calls"], d["vertices"], d["fill_px"]}.should eq({1, 6, 20})
      d = delta { b.draw_circle(50.0, 50.0, 5.0, BLACK) }
      {d["draw_calls"], d["vertices"], d["fill_px"]}.should eq({1, 32, 100})
      d = delta { b.fill_triangle(CrymbleUI::Vec2.new(0.0, 0.0), CrymbleUI::Vec2.new(10.0, 0.0), CrymbleUI::Vec2.new(0.0, 10.0), BLACK) }
      {d["draw_calls"], d["vertices"], d["fill_px"]}.should eq({1, 5, 100})
    end

    it "counts an outlined circle as SFML does - two draws, the fan and its outline strip" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: pixels)
      d = delta { b.draw_circle(50.0, 50.0, 5.0, BLACK, fill: false) }
      {d["draw_calls"], d["vertices"]}.should eq({2, 32 + 62})
    end

    it "counts an image as one sprite of its box" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: pixels)
      d = delta { b.draw_image(embed_image("tutorials/crystal_logo.png"), CrymbleUI::Rect.new(0.0, 0.0, 10.0, 8.0), BLACK) }
      {d["draw_calls"], d["vertices"], d["fill_px"]}.should eq({1, 4, 80})
    end

    it "counts the clear a new surface starts with" do
      d = delta { CrymbleUI::Testing::TestRenderBackend.fixture(30, 20, pixels: pixels) }
      {d["draw_calls"], d["clear_px"]}.should eq({1, 600})
    end

    it "counts a text's glyph quads - one per non-whitespace character, 6 vertices each" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(200, 50, pixels: pixels)
      d = delta { b.draw_text("ab c", CrymbleUI::Vec2.new(2.0, 2.0), BLACK, 12.0) }
      {d["draw_calls"], d["glyph_quads"], d["vertices"]}.should eq({1, 3, 18})
    end

    it "clips the box: only the part inside the clip and the surface is filled" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: pixels)
      d = delta { b.fill_rect(CrymbleUI::Rect.new(90.0, 90.0, 20.0, 20.0), BLACK) }
      d["fill_px"].should eq(100) # 10 x 10 inside the surface
      b.push_clip(CrymbleUI::Rect.new(0.0, 0.0, 15.0, 15.0))
      d = delta { b.fill_rect(CrymbleUI::Rect.new(10.0, 10.0, 20.0, 20.0), BLACK) }
      d["fill_px"].should eq(25) # 5 x 5 inside the clip
      b.pop_clip
    end

    it "counts every cleared pixel: a whole clear and a region" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(40, 30, pixels: pixels)
      d = delta { b.clear(BLACK) }
      {d["draw_calls"], d["clear_px"]}.should eq({1, 1200})
      d = delta { b.clear_region(CrymbleUI::Rect.new(0.0, 0.0, 10.0, 10.0), BLACK) }
      {d["draw_calls"], d["clear_px"]}.should eq({1, 100})
    end

    it "counts an effective scissor change - not a push of the clip already in force" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: pixels)
      clip = CrymbleUI::Rect.new(0.0, 0.0, 50.0, 50.0)
      d = delta do
        b.push_clip(clip)
        b.push_clip(clip) # the same box: no change
        b.pop_clip        # still the same box
        b.pop_clip        # back to none: a change
      end
      d["clip_changes"].should eq(2)
    end

    it "counts a move as SFML makes it: two full-texture draws through the scratch target" do
      b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 50, pixels: pixels)
      d = delta { b.copy_within(CrymbleUI::Rect.new(0.0, 10.0, 100.0, 40.0), 0, -10) }
      d["draw_calls"].should eq(2)
      d["fill_px"].should eq(100 * 50 + 100 * 30) # the whole buffer into the scratch, the moved box back
    end
  end
end

describe "the GPU ledger's state switches" do
  it "counts a draw into another surface than the last draw, and not the same one twice" do
    a = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    b = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    r = CrymbleUI::Rect.new(0.0, 0.0, 5.0, 5.0)
    a.fill_rect(r, BLACK)
    d = delta do
      a.fill_rect(r, BLACK) # the same target
      b.fill_rect(r, BLACK) # a switch
      b.fill_rect(r, BLACK)
      a.fill_rect(r, BLACK) # a switch
    end
    d["target_switches"].should eq(2)
  end

  it "keeps telling surfaces apart across a ledger reset (serials are never reused)" do
    a = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    CrymbleUI::GpuWork.reset
    b = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    r = CrymbleUI::Rect.new(0.0, 0.0, 5.0, 5.0)
    a.fill_rect(r, BLACK)
    d = delta { b.fill_rect(r, BLACK) }
    d["target_switches"].should eq(1)
  end

  it "counts a texture switch when a draw samples another texture, not the same atlas twice" do
    a = CrymbleUI::Testing::TestRenderBackend.fixture(50, 50, pixels: false)
    src = CrymbleUI::Testing::TestRenderBackend.fixture(10, 10, pixels: false)
    a.draw_text("x", CrymbleUI::Vec2.new(1.0, 1.0), BLACK, 12.0)
    d = delta do
      a.draw_text("y", CrymbleUI::Vec2.new(1.0, 1.0), BLACK, 12.0) # the same atlas
      a.blit(src, 0, 0)                                            # another texture
      a.draw_text("z", CrymbleUI::Vec2.new(1.0, 1.0), BLACK, 12.0) # back to the atlas
    end
    d["texture_switches"].should eq(2)
  end

  it "counts a blend switch between a replacing blit and alpha draws" do
    a = CrymbleUI::Testing::TestRenderBackend.fixture(50, 50, pixels: false)
    src = CrymbleUI::Testing::TestRenderBackend.fixture(10, 10, pixels: false)
    r = CrymbleUI::Rect.new(0.0, 0.0, 5.0, 5.0)
    a.fill_rect(r, BLACK)
    d = delta do
      a.fill_rect(r, BLACK)
      a.blit(src, 0, 0) # BlendNone
      a.blit(src, 0, 0)
      a.fill_rect(r, BLACK) # alpha again
    end
    d["blend_switches"].should eq(2)
  end

  it "keeps the object fields first, in their order (the snapshot is read by position), and its state out of the names a scorecard shows" do
    names = CrymbleUI::GpuWork.counter_names
    names.first(7).should eq(%w(surfaces_created surfaces_released readbacks readback_pixels displays moves move_pixels))
    names.none?(&.starts_with?("last_")).should be_true # the switch state is GpuWork::Switch's
    names.should contain("draw_calls")
  end
end

describe "the switches' state across the cache validator's snapshot / restore" do
  it "is carried: a render between snapshot and restore leaves no phantom switch" do
    a = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    b = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    r = CrymbleUI::Rect.new(0.0, 0.0, 5.0, 5.0)
    a.fill_rect(r, BLACK)
    saved = CrymbleUI::LayerRenderer.instrument_snapshot
    b.fill_rect(r, BLACK) # the validator's own render
    CrymbleUI::LayerRenderer.restore_instruments(saved)
    d = delta { a.fill_rect(r, BLACK) }
    d["target_switches"].should eq(0)
  end
end

describe "window-direct primitives (App#overlay_primitives)" do
  it "count by one definition - the window backend's ops, SFML's as the headless window's" do
    renderer = CrymbleUI::Testing::TestRenderer.new(200, 100, pixels: false)
    prims = [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, 10.0, 10.0), BLACK).as(CrymbleUI::DrawPrimitive),
             CrymbleUI::DrawRect.new(CrymbleUI::Rect.new(0.0, 0.0, 10.0, 10.0), BLACK).as(CrymbleUI::DrawPrimitive),
             CrymbleUI::DrawText.new("ab", CrymbleUI::Vec2.new(1.0, 1.0), BLACK, 12.0).as(CrymbleUI::DrawPrimitive),
             CrymbleUI::DrawCircle.new(CrymbleUI::Vec2.new(50.0, 50.0), 5.0, BLACK, fill: false).as(CrymbleUI::DrawPrimitive)]
    d = delta { renderer.render_primitives(prims) }
    # a rect 1 / 6; an outline four edge rects 4 / 24; a text 1 / 6 a glyph; an outlined circle 2 / 32 + 62
    {d["draw_calls"], d["vertices"], d["glyph_quads"]}.should eq({8, 6 + 24 + 12 + 94, 2})
  end
end

describe "a TestRenderBackend without pixels" do
  it "refuses a readback - a scenario that reads pixels fails loudly" do
    b = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    expect_raises(Exception, /no pixels/) { b.get_pixel(1, 1) }
    expect_raises(Exception, /no pixels/) { b.capture_region_pixels(0, 0, 2, 2) }
  end

  it "counts the same ledger as one with pixels for the same calls" do
    runs = {true, false}.map do |pixels|
      CrymbleUI::GpuWork.reset # the same starting state (the switches compare against the last draw)
      b = CrymbleUI::Testing::TestRenderBackend.fixture(80, 60, pixels: pixels)
      src = CrymbleUI::Testing::TestRenderBackend.fixture(10, 10, pixels: pixels)
      delta do
        b.clear(BLACK)
        b.push_clip(CrymbleUI::Rect.new(5.0, 5.0, 50.0, 40.0))
        b.fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 30.0, 30.0), BLACK)
        b.draw_text("hello world", CrymbleUI::Vec2.new(4.0, 4.0), BLACK, 12.0)
        b.pop_clip
        b.blit(src, 3, 3)
        b.copy_within(CrymbleUI::Rect.new(0.0, 0.0, 80.0, 50.0), 0, 10)
      end.reject { |k, _| k.in?("surfaces_created", "surfaces_released") }
    end
    runs[0].should eq(runs[1])
  end
end

# The measuring renderer (TestRenderer, pixels: false - the scorecard's) does in a frame what the library does and
# what the GPU is handed, nothing a spec reads back: the paint dispositions (record_widget_disposition, a no-op in
# SFMLRenderer) are a spec's readback of the painting, so a renderer without pixels keeps none - and asking for one
# fails loudly, as a pixel readback does.
private class NoPixelsApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("P", 200, 100) { vstack { button("b", id: "b") { } } }
  end
end

describe "a TestRenderer without pixels" do
  it "keeps no paint dispositions while its frames paint - asking for one raises, as a pixel readback does" do
    renderer = CrymbleUI::Testing::TestRenderer.new(200, 100, pixels: false)
    app = NoPixelsApp.new
    app.build_tree
    delta { renderer.render_frame(app) }["draw_calls"].should be > 0 # it painted
    renderer.@frame_dispositions.should be_empty                     # and recorded nothing: the frame paid for none
    button = app.find("b").not_nil!
    expect_raises(Exception, /no pixels/) { renderer.widget_disposition(button) }
    expect_raises(Exception, /no pixels/) { renderer.frame_dispositions }
    # the same frame with pixels reaches the hook: the empty store above is the renderer's choice, not a frame that
    # painted nothing
    with_pixels = CrymbleUI::Testing::TestRenderer.new(200, 100)
    other = NoPixelsApp.new
    other.build_tree
    with_pixels.render_frame(other)
    with_pixels.widget_disposition(other.find("b").not_nil!).should eq(:rendered)
  end
end

describe "a TestRenderer's composite into the window" do
  it "is counted: the window is a target, its clear and every layer composited into it" do
    window = CrymbleUI::Window.new("L", 200, 100)
    label = CrymbleUI::Text.new("composited")
    window.add_child(label)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(200, 100, pixels: false)
    renderer.settle_rendering(app)
    label.text = "composited again" # a repaint on its layer, then the composite into the window
    d = delta { renderer.render_frame(app) }
    d["clear_px"].should be >= 200 * 100 # the window's background
    d["draw_calls"].should be >= 2       # its clear and at least one layer composited
    d["target_switches"].should be >= 2  # into the layer, back into the window
  end
end
