require "../spec_helper"
require "../../src/testing/test_render_backend"

# The headless backend's bulk writers - a new buffer, clear, fill_rect, and blit_to/blit_region_to in every
# blend mode - must write exactly what a plain per-pixel loop writes. The loops are restated here as the
# reference, through public get_pixel/set_pixel only (never the kernels under test), and compared on seeded
# random cases: zero-size buffers, rects running out of the buffer, destinations off the target, a live or a
# disjoint clip, a nested clip, a clip popped off again, every BlendMode with and without alpha, opacities outside [0, 1] and down
# to the smallest subnormal, and a backend blended onto itself.
#
# Opacity as production composites it (CrSFMLBackend#paint_composite): below 1 a layer is modulated by a sprite
# alpha of `(opacity * 255).to_u8` (truncated; an opacity that cannot be quantized raises), at 1 or more - and NaN -
# not at all. The blend is SFML's BlendAlpha (Additive: dst + src * a, Subtractive: dst - src * a), each channel
# clamped, then rounded to nearest, as the GPU converts it; the effective alpha is (pixel alpha / 255) * (o8 / 255),
# so a value is a fraction over 65 025, which is odd - never an exact half, and the integer rounding below is exact.

private OPACITIES = [0.0, -0.0, 0.5, 1.0, 1.5, 255.0, -0.5, 5e-324]

# The sprite alpha production composites a layer of this opacity with: 255 is none; nil: production raises
private def sprite_alpha(opacity : Float64) : Int32?
  return 255 unless opacity < 1.0
  (opacity * 255).to_u8.to_i
rescue OverflowError
  nil
end

# A channel of numerator / 65 025, clamped to 0..255 and rounded to nearest
private def unorm65025(numerator : Int64) : UInt8
  return 0_u8 if numerator <= 0
  ((numerator + 32_512) // 65_025).clamp(0, 255).to_u8
end

# The per-pixel loop the kernels must equal, restated from production's rules (not from the kernels): Multiply takes
# the Normal branches (a known divergence: production's is BlendMultiply).
private def reference_blit(src, target, sx, sy, w, h, dx, dy, alpha : Bool, opacity = 1.0,
                           mode = CrymbleUI::BlendMode::Normal)
  o8 = sprite_alpha(opacity).not_nil! if alpha
  h.times do |oy|
    w.times do |ox|
      c = src.get_pixel(sx + ox, sy + oy)
      next unless c
      tx, ty = dx + ox, dy + oy
      unless alpha
        target.set_pixel(tx, ty, c)
        next
      end
      ea = c.a.to_i64 * o8.not_nil! # effective alpha, over 65 025
      next if ea == 0
      next unless bg = target.get_pixel(tx, ty)
      ch = if mode.additive?
             ->(s : UInt8, d : UInt8) { unorm65025(d.to_i64 * 65_025 + s.to_i64 * ea) }
           elsif mode.subtractive?
             ->(s : UInt8, d : UInt8) { unorm65025(d.to_i64 * 65_025 - s.to_i64 * ea) }
           else
             ->(s : UInt8, d : UInt8) { unorm65025(s.to_i64 * ea + d.to_i64 * (65_025 - ea)) }
           end
      target.set_pixel(tx, ty, CrymbleUI::Color.new(ch.call(c.r, bg.r), ch.call(c.g, bg.g), ch.call(c.b, bg.b), 255_u8))
    end
  end
end

# fill_rect covers a pixel iff its centre lies inside the rect, and blends it as SFML's BlendAlpha does (an opaque
# colour replaces, an alpha-0 one writes nothing) - set_pixel here is the reference's own write, a replace.
private def reference_fill(target, r : CrymbleUI::Rect, color)
  x0, x1 = (r.x - 0.5).ceil.to_i, (r.x + r.width - 0.5).ceil.to_i
  y0, y1 = (r.y - 0.5).ceil.to_i, (r.y + r.height - 0.5).ceil.to_i
  a = color.a.to_i
  (y0...y1).each do |y|
    (x0...x1).each do |x|
      next unless d = target.get_pixel(x, y)
      ch = ->(s : UInt8, b : UInt8) { ((s.to_i * a + b.to_i * (255 - a) + 127) // 255).to_u8 }
      target.set_pixel(x, y, CrymbleUI::Color.new(ch.call(color.r, d.r), ch.call(color.g, d.g), ch.call(color.b, d.b),
        ((a * 255 + d.a.to_i * (255 - a) + 127) // 255).to_u8))
    end
  end
end

private def channel(rng) : UInt8
  [0, 255, rng.rand(256)].sample(rng).to_u8 # weighted to the ends, where the clamps bite
end

private def color(rng) : CrymbleUI::Color
  CrymbleUI::Color.new(channel(rng), channel(rng), channel(rng), [0, 255, 255, rng.rand(1..254)].sample(rng).to_u8)
end

private def painted(rng, w, h) : CrymbleUI::Testing::TestRenderBackend
  b = CrymbleUI::Testing::TestRenderBackend.fixture(w, h)
  h.times { |y| w.times { |x| b.set_pixel(x, y, color(rng)) } }
  b
end

private def pixels(b) : Array(CrymbleUI::Color?)
  (0...b.height).flat_map { |y| (0...b.width).map { |x| b.get_pixel(x, y) } }
end

private def copy_of(b) : CrymbleUI::Testing::TestRenderBackend
  c = CrymbleUI::Testing::TestRenderBackend.fixture(b.width, b.height)
  b.height.times { |y| b.width.times { |x| c.set_pixel(x, y, b.get_pixel(x, y).not_nil!) } }
  c
end

private def dim(rng) : Int32
  rng.rand(8) == 0 ? 0 : rng.rand(1..24)
end

# The same clip state on both backends: none, a live clip (sometimes disjoint from the buffer), a clip pushed
# and popped again (the stack empty, the buffer whole), or a second clip nested in the first (their intersection).
private def clip_both(rng, a, b) : String
  case rng.rand(4)
  when 0 then return "no clip"
  end
  r = CrymbleUI::Rect.new(rng.rand(-30..40).to_f + rng.rand.round(1), rng.rand(-30..40).to_f + rng.rand.round(1),
    rng.rand(0..30).to_f, rng.rand(0..30).to_f)
  {a, b}.each(&.push_clip(r))
  case rng.rand(3)
  when 0
    {a, b}.each(&.pop_clip)
    "popped #{r}"
  when 1
    inner = CrymbleUI::Rect.new(r.x + rng.rand(0..10), r.y + rng.rand(0..10), rng.rand(0..30).to_f, rng.rand(0..30).to_f)
    {a, b}.each(&.push_clip(inner))
    "nested #{inner} in #{r}"
  else
    "clip #{r}"
  end
end

# The row kernels' copy path: no blend, or a Normal blend unmodulated (an opacity of 1 or more composites as 1)
private def fast_path?(alpha, opacity, mode) : Bool
  !alpha || (sprite_alpha(opacity) == 255 && mode.normal?)
end

describe "TestRenderBackend's bulk writers" do
  it "builds a buffer of the background colour at every size, zero included" do
    bg = CrymbleUI::Color.new(10_u8, 20_u8, 30_u8, 255_u8)
    [0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 63, 64, 65, 1023, 1024, 1025].each do |n|
      {CrymbleUI::Testing::TestRenderBackend.fixture(n, 1, bg), CrymbleUI::Testing::TestRenderBackend.fixture(1, n, bg),
       CrymbleUI::Testing::TestRenderBackend.fixture(n, 0, bg), CrymbleUI::Testing::TestRenderBackend.fixture(0, n, bg)}.each do |b|
        pixels(b).size.should eq(b.width * b.height)
        pixels(b).all?(&.==(bg)).should be_true, "#{b.width}x#{b.height}"
      end
    end
  end

  it "fills and clears exactly the pixels a per-pixel loop writes" do
    rng = Random.new(20261021)
    400.times do |i|
      fast = painted(rng, dim(rng), dim(rng))
      ref = copy_of(fast)
      state = clip_both(rng, fast, ref)
      c = color(rng)
      if rng.rand(4) == 0
        fast.clear(c)
        ref.height.times { |y| ref.width.times { |x| ref.set_pixel(x, y, c) } }
        what = "clear"
      else
        # negative sizes, fractional edges, rects wholly beyond the buffer or the clip, single rows and columns
        r = CrymbleUI::Rect.new(rng.rand(-30..40) + rng.rand.round(2), rng.rand(-30..40) + rng.rand.round(2),
          [rng.rand(-8..30), 1, 0].sample(rng) + rng.rand.round(2), [rng.rand(-8..30), 1, 0].sample(rng) + rng.rand.round(2))
        fast.fill_rect(r, c)
        reference_fill(ref, r, c)
        what = "fill_rect #{r}"
      end
      pixels(fast).should eq(pixels(ref)), "case #{i}: #{fast.width}x#{fast.height} #{state} #{what}"
    end
  end

  it "blits exactly what the per-pixel loop wrote, in every blend mode and opacity" do
    rng = Random.new(20260927)
    3000.times do |i|
      src = painted(rng, dim(rng), dim(rng))
      fast = painted(rng, dim(rng), dim(rng))
      ref = copy_of(fast)
      state = clip_both(rng, fast, ref)
      alpha = rng.rand(4) != 0
      mode = CrymbleUI::BlendMode.values.sample(rng)
      opacity = rng.rand(3) == 0 ? 1.0 : OPACITIES.sample(rng)
      if alpha && sprite_alpha(opacity).nil?
        expect_raises(ArgumentError, /opacity/) { src.blit_to(fast, 0, 0, use_alpha_blend: true, opacity: opacity, blend_mode: mode) }
        next
      end
      if rng.rand(2) == 0
        sx, sy = rng.rand(-6..src.width + 2), rng.rand(-6..src.height + 2)
        w, h = rng.rand(-3..30), rng.rand(-3..30)
        dx, dy = rng.rand(-30..fast.width + 4), rng.rand(-30..fast.height + 4)
        src.blit_region_to(fast, sx, sy, w, h, dx, dy, use_alpha_blend: alpha, opacity: opacity, blend_mode: mode)
        what = "blit_region_to #{sx},#{sy} #{w}x#{h}"
      else
        sx = sy = 0
        w, h = [rng.rand(-3..30), src.width].sample(rng), [rng.rand(-3..30), src.height].sample(rng)
        dx, dy = rng.rand(-30..fast.width + 4), rng.rand(-30..fast.height + 4)
        src.blit_to(fast, dx, dy, w, h, use_alpha_blend: alpha, opacity: opacity, blend_mode: mode)
        what = "blit_to #{w}x#{h}"
      end
      reference_blit(src, ref, sx, sy, w, h, dx, dy, alpha, opacity, mode)
      pixels(fast).should eq(pixels(ref)),
        "case #{i}: src #{src.width}x#{src.height} #{what} -> #{dx},#{dy} onto #{fast.width}x#{fast.height} " \
        "#{state} alpha=#{alpha} opacity=#{opacity} #{mode}"
    end
  end

  it "blends a backend onto itself in the per-pixel loop's order" do
    rng = Random.new(20261022)
    500.times do |i|
      fast = painted(rng, rng.rand(1..24), rng.rand(1..24))
      ref = copy_of(fast)
      mode = CrymbleUI::BlendMode.values.sample(rng)
      opacity = OPACITIES.sample(rng)
      next if fast_path?(true, opacity, mode) # the row kernel refuses a self-blit (below)
      next unless sprite_alpha(opacity) # refused (the blit example asserts it)
      sx, sy = rng.rand(-4..fast.width), rng.rand(-4..fast.height)
      w, h = rng.rand(0..30), rng.rand(0..30)
      dx, dy = rng.rand(-6..fast.width), rng.rand(-6..fast.height)
      fast.blit_region_to(fast, sx, sy, w, h, dx, dy, use_alpha_blend: true, opacity: opacity, blend_mode: mode)
      reference_blit(ref, ref, sx, sy, w, h, dx, dy, true, opacity, mode)
      pixels(fast).should eq(pixels(ref)), "case #{i}: #{sx},#{sy} #{w}x#{h} -> #{dx},#{dy} opacity=#{opacity} #{mode}"
    end
  end

  it "refuses to copy a backend onto itself" do
    b = CrymbleUI::Testing::TestRenderBackend.fixture(8, 8)
    expect_raises(ArgumentError) { b.blit_region_to(b, 0, 0, 4, 4, 2, 2, use_alpha_blend: false) }
    expect_raises(ArgumentError) { b.blit_region_to(b, 0, 0, 4, 4, 2, 2) }
  end
end
