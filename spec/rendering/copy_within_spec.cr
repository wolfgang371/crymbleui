require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# RenderBackend#copy_within(rect, dx, dy): the pixels of `rect` move by (dx, dy) WITHIN one buffer, overlap allowed -
# every destination pixel holds the source pixel as it was BEFORE the call. The source is `rect` cut to the buffer,
# the destination that shifted by (dx, dy) and cut to the buffer (it may leave `rect`); every other pixel keeps what
# it held (the caller damages the strips the move uncovered). The clip stack does not apply to the move, and stays
# in force after it. GpuWork counts each move that moves a pixel (moves) and the pixels it wrote (move_pixels).
#
# The expected image is computed HERE, per destination pixel, from a copy of the pixels taken before the call - not
# from any clamp of the backend's. The controls show the oracle tells a right move from the classic wrong ones.
#
# RED on main: no backend implements copy_within yet - the base class's default raises "not implemented" (the
# seam). The controls are green on main: they test the oracle, not the backend.
private CW_W = 40
private CW_H = 30

private def cw_color(x : Int32, y : Int32) : CrymbleUI::Color
  CrymbleUI::Color.new((x * 6).to_u8, (y * 8).to_u8, ((x * 7 + y * 13) % 256).to_u8, 255_u8)
end

# A buffer of unique colours
private def cw_backend : CrymbleUI::Testing::TestRenderBackend
  b = CrymbleUI::Testing::TestRenderBackend.fixture(CW_W, CW_H)
  CW_H.times { |y| CW_W.times { |x| b.set_pixel(x, y, cw_color(x, y)) } }
  b
end

private def cw_snapshot(b : CrymbleUI::Testing::TestRenderBackend) : Array(Array(CrymbleUI::Color))
  (0...CW_H).map { |y| (0...CW_W).map { |x| b.get_pixel(x, y).not_nil! } }
end

# The oracle: destination q holds before[q - d] iff q - d lies in `rect` and in the buffer (q in the buffer by the
# loop); every other pixel keeps before[q]. Returns the image and how many pixels the move writes.
private def cw_expected(before : Array(Array(CrymbleUI::Color)), rect : CrymbleUI::Rect, dx : Int32, dy : Int32) : {Array(Array(CrymbleUI::Color)), Int32}
  written = 0
  image = (0...CW_H).map do |y|
    (0...CW_W).map do |x|
      sx, sy = x - dx, y - dy
      inside = sx >= 0 && sy >= 0 && sx < CW_W && sy < CW_H &&
               sx >= rect.x && sx < rect.right && sy >= rect.y && sy < rect.bottom
      written += 1 if inside
      inside ? before[sy][sx] : before[y][x]
    end
  end
  {image, written}
end

# Pixels that differ from the oracle, and the first few as "x,y got/want"
private def cw_diff(b : CrymbleUI::Testing::TestRenderBackend, want : Array(Array(CrymbleUI::Color))) : {Int32, Array(String)}
  bad = 0
  shown = [] of String
  CW_H.times do |y|
    CW_W.times do |x|
      got = b.get_pixel(x, y).not_nil!
      next if got == want[y][x]
      bad += 1
      shown << "#{x},#{y} got #{got} want #{want[y][x]}" if shown.size < 4
    end
  end
  {bad, shown}
end

# A DEFECTIVE in-place copy, spec-local: the naive loop with get/set_pixel, rows top-down and columns left to right -
# for a move down or right it reads pixels it already overwrote
private def cw_naive_copy(b : CrymbleUI::Testing::TestRenderBackend, rect : CrymbleUI::Rect, dx : Int32, dy : Int32) : Nil
  (rect.y.to_i...rect.bottom.to_i).each do |y|
    (rect.x.to_i...rect.right.to_i).each do |x|
      tx, ty = x + dx, y + dy
      next unless tx >= 0 && ty >= 0 && tx < CW_W && ty < CW_H
      b.set_pixel(tx, ty, b.get_pixel(x, y).not_nil!)
    end
  end
end

private CW_FULL = CrymbleUI::Rect.new(0.0, 0.0, CW_W.to_f, CW_H.to_f)

# {name, rect, dx, dy}
private CW_CASES = [
  {"the whole buffer right", CW_FULL, 7, 0},
  {"the whole buffer left", CW_FULL, -7, 0},
  {"the whole buffer down", CW_FULL, 0, 5},
  {"the whole buffer up", CW_FULL, 0, -5},
  {"the whole buffer diagonally (down-left)", CW_FULL, -3, 4},
  {"a sub-rect up-right, leaving the rect", CrymbleUI::Rect.new(5.0, 6.0, 20.0, 15.0), 2, -3},
  {"the whole buffer 1 px down", CW_FULL, 0, 1},
  {"the whole buffer 1 px right", CW_FULL, 1, 0},
  {"a rect reaching past the buffer's edge, right", CrymbleUI::Rect.new(30.0, 0.0, 20.0, 30.0), 4, 0},
]

describe "RenderBackend#copy_within" do
  CW_CASES.each do |(name, rect, dx, dy)|
    # RED on main: the default raises "copy_within not implemented on CrymbleUI::Testing::TestRenderBackend"
    it "moves #{name} (#{dx}, #{dy}): every destination pixel holds its source as it was before" do
      b = cw_backend
      before = cw_snapshot(b)
      want, written = cw_expected(before, rect, dx, dy)
      written.should be > 0 # instrument: the case moves pixels
      CrymbleUI::GpuWork.reset
      b.copy_within(rect, dx, dy)
      bad, shown = cw_diff(b, want)
      bad.should eq(0), "#{bad} px wrong: #{shown.join("; ")}"
      {CrymbleUI::GpuWork.moves, CrymbleUI::GpuWork.move_pixels}.should eq({1, written})
    end
  end

  # RED on main: not implemented
  it "moves nothing when the move goes past the buffer's edge (dy >= the height): every pixel kept, no move counted" do
    b = cw_backend
    before = cw_snapshot(b)
    CrymbleUI::GpuWork.reset
    b.copy_within(CW_FULL, 0, CW_H + 5)
    cw_diff(b, before)[0].should eq 0
    CrymbleUI::GpuWork.moves.should eq 0
  end

  # RED on main: not implemented
  it "moves the whole rect under an active push_clip (the clip does not apply), and the clip stays in force after it" do
    b = cw_backend
    before = cw_snapshot(b)
    clip = CrymbleUI::Rect.new(10.0, 10.0, 8.0, 8.0)
    b.push_clip(clip)
    depth = b.clip_depth
    b.copy_within(CW_FULL, 0, 5)
    b.clip_depth.should eq depth # the move leaves the clip stack as it found it
    want, _ = cw_expected(before, CW_FULL, 0, 5)
    bad, shown = cw_diff(b, want)
    bad.should eq(0), "#{bad} px wrong under the clip: #{shown.join("; ")}"
    # the clip still cuts what is drawn next
    marker = CrymbleUI::Color.new(1, 2, 3, 255)
    b.fill_rect(CW_FULL, marker)
    b.pop_clip
    b.get_pixel(12, 12).should eq marker
    b.get_pixel(2, 2).should eq want[2][2]
  end

  # RED on main: the default raises NotImplementedError, not the disposed-backend error
  it "refuses a disposed backend with DisposedBackendError" do
    b = cw_backend
    b.dispose
    expect_raises(CrymbleUI::DisposedBackendError) { b.copy_within(CW_FULL, 0, 5) }
  end

  describe "the oracle's controls (green on main: they test the oracle, not a backend)" do
    it "accepts a right move: a copy made from the snapshot taken before" do
      b = cw_backend
      before = cw_snapshot(b)
      want, _ = cw_expected(before, CW_FULL, -3, 4)
      CW_H.times { |y| CW_W.times { |x| b.set_pixel(x, y, want[y][x]) } }
      cw_diff(b, want)[0].should eq 0
    end

    it "rejects a defective move down: rows copied top-down read rows already overwritten" do
      b = cw_backend
      before = cw_snapshot(b)
      cw_naive_copy(b, CW_FULL, 0, 5)
      cw_diff(b, cw_expected(before, CW_FULL, 0, 5)[0])[0].should be > 0
    end

    it "rejects a defective move right: columns copied left to right read columns already overwritten" do
      b = cw_backend
      before = cw_snapshot(b)
      cw_naive_copy(b, CW_FULL, 7, 0)
      cw_diff(b, cw_expected(before, CW_FULL, 7, 0)[0])[0].should be > 0
    end

    it "would accept the same naive loop for a move up or left (it reads ahead of what it writes): the defect is direction-bound" do
      {({0, -5}), ({-7, 0})}.each do |(dx, dy)|
        b = cw_backend
        before = cw_snapshot(b)
        cw_naive_copy(b, CW_FULL, dx, dy)
        cw_diff(b, cw_expected(before, CW_FULL, dx, dy)[0])[0].should eq 0
      end
    end
  end
end
