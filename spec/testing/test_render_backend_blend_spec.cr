require "../spec_helper"
require "../../src/testing/test_render_backend"

# THE HEADLESS BACKEND WRITES PIXELS AS SFML DOES. CrSFMLBackend draws every shape and text with SFML's default
# render states, BlendAlpha - colour = src * a + dst * (1 - a), alpha = srcA + dstA * (1 - a), a = srcA / 255 - and
# the GPU converts each channel back to 8 bits by rounding to nearest. It REPLACES only in clear / clear_region (a
# scissored clear), blit and copy_within (BlendNone). The compositor (CrSFMLBackend#paint_composite) modulates a
# layer whose opacity is below 1 by a sprite alpha of `(opacity * 255).to_u8` and blends it with BlendAlpha onto the
# window. Every expected value here is worked out from those rules in integers (255 and 65 025 are odd, so a channel
# never lands on an exact half), not by the code under test.

private alias C = CrymbleUI::Color

private RED   = C.new(255_u8, 0_u8, 0_u8, 255_u8)
private BLACK = C.new(0_u8, 0_u8, 0_u8, 255_u8)
private CLEAR = C.new(0_u8, 0_u8, 0_u8, 0_u8)

# BlendAlpha of src over dst, rounded to nearest
private def over(src : C, dst : C) : C
  a = src.a.to_i
  ch = ->(s : UInt8, d : UInt8) { ((s.to_i * a + d.to_i * (255 - a) + 127) // 255).to_u8 }
  C.new(ch.call(src.r, dst.r), ch.call(src.g, dst.g), ch.call(src.b, dst.b), ((a * 255 + dst.a.to_i * (255 - a) + 127) // 255).to_u8)
end

private def backend(bg : C = RED, w = 40, h = 40) : CrymbleUI::Testing::TestRenderBackend
  CrymbleUI::Testing::TestRenderBackend.fixture(w, h, bg)
end

# Every pixel the primitive changed, and the count (a primitive that wrote nothing would pass any "each" check)
private def changed(b, bg : C) : Array(C)
  (0...b.height).flat_map { |y| (0...b.width).compact_map { |x| (p = b.get_pixel(x, y).not_nil!) == bg ? nil : p } }
end

describe "TestRenderBackend writes pixels as SFML does" do
  translucent = C.new(0_u8, 0_u8, 255_u8, 128_u8)
  inexact = C.new(200_u8, 0_u8, 0_u8, 200_u8)

  it "an alpha-0 fill leaves what is under it" do
    b = backend
    b.fill_rect(CrymbleUI::Rect.new(5.0, 5.0, 10.0, 10.0), CLEAR)
    b.get_pixel(8, 8).should eq(RED)
  end

  it "a translucent fill blends: (0,0,255,128) over red is (127,0,128,255)" do
    b = backend
    b.fill_rect(CrymbleUI::Rect.new(5.0, 5.0, 10.0, 10.0), translucent)
    b.get_pixel(8, 8).should eq(C.new(127_u8, 0_u8, 128_u8, 255_u8))
    b.get_pixel(8, 8).should eq(over(translucent, RED))
  end

  it "rounds each channel to nearest: (200,0,0,200) over black is 157 (truncation would give 156)" do
    b = backend(BLACK)
    b.fill_rect(CrymbleUI::Rect.new(5.0, 5.0, 10.0, 10.0), inexact)
    b.get_pixel(8, 8).should eq(C.new(157_u8, 0_u8, 0_u8, 255_u8))
  end

  it "a translucent fill on a transparent layer keeps its own alpha (production's (c*a, a))" do
    b = backend(CLEAR)
    b.fill_rect(CrymbleUI::Rect.new(5.0, 5.0, 10.0, 10.0), inexact)
    b.get_pixel(8, 8).should eq(C.new(157_u8, 0_u8, 0_u8, 200_u8))
  end

  it "a translucent line, triangle and text stripe blend each pixel they cover once" do
    single = over(inexact, RED)
    {
      "line"     => ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_line(2.0, 3.0, 30.0, 17.0, inexact) },
      "triangle" => ->(b : CrymbleUI::Testing::TestRenderBackend) { b.fill_triangle(CrymbleUI::Vec2.new(3.0, 3.0), CrymbleUI::Vec2.new(30.0, 8.0), CrymbleUI::Vec2.new(10.0, 30.0), inexact) },
      "text"     => ->(b : CrymbleUI::Testing::TestRenderBackend) { b.draw_text("Wg", CrymbleUI::Vec2.new(4.0, 4.0), inexact, 14.0) },
    }.each do |what, draw|
      b = backend
      draw.call(b)
      px = changed(b, RED)
      px.size.should be > 4, "#{what} covers pixels"
      px.uniq.should eq([single]), what
    end
  end

  it "a translucent circle, filled or outlined, blends each pixel once" do
    single = over(inexact, RED)
    {true, false}.each do |fill|
      b = backend
      b.draw_circle(20.0, 20.0, 9.0, inexact, fill: fill)
      px = changed(b, RED)
      px.size.should be > 20, "fill=#{fill} covers pixels"
      px.uniq.should eq([single]), "fill=#{fill}"
    end
  end

  it "a translucent rect outline blends its edges once and its corners twice, as SFML's four overlapping edge rects do" do
    b = backend
    b.draw_rect(CrymbleUI::Rect.new(5.0, 5.0, 20.0, 12.0), inexact)
    b.get_pixel(15, 5).should eq(over(inexact, RED))
    b.get_pixel(5, 10).should eq(over(inexact, RED))
    {b.get_pixel(5, 5), b.get_pixel(24, 5), b.get_pixel(5, 16), b.get_pixel(24, 16)}.each do |corner|
      corner.should eq(over(inexact, over(inexact, RED)))
    end
  end

  it "an opaque fill, a clear, a clear_region and set_pixel replace (control)" do
    b = backend
    b.fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 4.0, 4.0), BLACK)
    b.get_pixel(1, 1).should eq(BLACK)
    b.clear_region(CrymbleUI::Rect.new(10.0, 10.0, 4.0, 4.0), CLEAR)
    b.get_pixel(11, 11).should eq(CLEAR)
    b.set_pixel(20, 20, translucent)
    b.get_pixel(20, 20).should eq(translucent)
    b.clear(CLEAR)
    b.get_pixel(30, 30).should eq(CLEAR)
  end
end

describe "TestRenderBackend composites as SFMLRenderer does" do
  white = C.new(255_u8, 255_u8, 255_u8, 255_u8)

  it "quantizes a layer's opacity as the sprite alpha does: white at 0.701 over black is 178 (unquantized: 179)" do
    layer = backend(white, 4, 4)
    window = backend(BLACK, 4, 4)
    layer.blit_to(window, 0, 0, opacity: 0.701)
    window.get_pixel(1, 1).should eq(C.new(178_u8, 178_u8, 178_u8, 255_u8))
  end

  it "rounds a translucent layer pixel at full opacity: (200,0,0,200) over black is 157" do
    layer = backend(C.new(200_u8, 0_u8, 0_u8, 200_u8), 4, 4)
    window = backend(BLACK, 4, 4)
    layer.blit_to(window, 0, 0)
    window.get_pixel(1, 1).should eq(C.new(157_u8, 0_u8, 0_u8, 255_u8))
  end

  it "composites an opacity of 1 or more, and NaN, unmodulated (production sets no sprite alpha there)" do
    {1.5, 255.0, Float64::NAN}.each do |opacity|
      layer = backend(C.new(200_u8, 0_u8, 0_u8, 200_u8), 4, 4)
      window = backend(BLACK, 4, 4)
      layer.blit_to(window, 0, 0, opacity: opacity, blend_mode: CrymbleUI::BlendMode::Additive)
      window.get_pixel(1, 1).should eq(C.new(157_u8, 0_u8, 0_u8, 255_u8)), "opacity #{opacity}"
    end
  end

  it "refuses an opacity production cannot quantize (Float#to_u8 raises for any negative but -0.0, measured)" do
    layer = backend(white, 4, 4)
    window = backend(BLACK, 4, 4)
    {-0.5, -0.001}.each { |o| expect_raises(ArgumentError, /opacity/) { layer.blit_to(window, 0, 0, opacity: o) } }
    layer.blit_to(window, 0, 0, opacity: -0.0) # quantizes to 0: nothing composites, as in production
    window.get_pixel(1, 1).should eq(BLACK)
  end
end
