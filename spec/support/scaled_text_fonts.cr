require "../../src/core/font"
require "../../src/core/font_sizing"
require "../../src/testing/test_font"

# Fonts for the specs of text drawn below a scale (a fitted), and the one way they judge it.
#
# The default headless font (Testing::TestFont) is LINEAR in the size: a text measured at 14 px and drawn at
# round(14 * f) is exactly f times as wide, give or take the whole-size rounding. A real font is not: each glyph's
# advance is rounded to whole pixels at every size (FreeType's hinting), so the ratio of the drawn to the measured
# extent wanders with the size (measured on the embedded Cousine, "20:41:16": 63.0 wide at 14 px, 132 at 28,
# 583 at 125, 785 at 168 - 4.8 %, 4.0 %, 3.8 % wider than linear). These fonts are injected per example and the
# linear one put back after (`stx_with_font`): it stays the default everywhere else.

# A font whose advances, line spacing and offsets are ROUNDED PER SIZE, as a hinted real font's are: at 14 px a
# glyph advances round(8.4) = 8 (narrow, as Cousine is at small sizes), at 131 px round(78.6) = 79 - the shape of
# the defect, a text measured at the base size and drawn wider than its slot times the factor.
class RoundedAdvanceFont < CrymbleUI::Font
  ADVANCE = 0.6
  LINE    = 1.17
  LEFT    = 0.05
  TOP     = 0.1

  # As SFMLFont: the size is rasterised whole (`size.round`)
  def self.whole(size : Float64) : Float64
    size.round
  end

  def self.advance(size : Float64) : Float64
    (whole(size) * ADVANCE).round
  end

  def self.line_spacing(size : Float64) : Float64
    (whole(size) * LINE).round
  end

  # The widest line times its advance; the line spacing times the line count (SFMLFont's structure)
  def measure_text(text : String, size : Float64) : CrymbleUI::Size
    widest = text.split('\n').max_of(&.size)
    CrymbleUI::Size.new(widest * RoundedAdvanceFont.advance(size), RoundedAdvanceFont.line_spacing(size) * (text.count('\n') + 1))
  end

  def get_kerning(first : Char, second : Char, size : UInt32) : Float64
    0.0
  end

  # The ink starts this far right and down of where a text is drawn (SFML's local_bounds left / top)
  def get_text_offsets(text : String, size : Float64) : Tuple(Float64, Float64)
    {(RoundedAdvanceFont.whole(size) * LEFT).round, (RoundedAdvanceFont.whole(size) * TOP).round}
  end

  # A line's visual extent is its slot here, so a single line is anchored at the top of its box
  def reference_height(size : Float64) : Float64
    RoundedAdvanceFont.line_spacing(size)
  end
end

# A font whose advances are LINEAR in the size but whose line spacing is ROUNDED per size (round(1.17 * size)): at
# 14 px a line is 16 (1.143 x the size), at 126 px 147 (1.167 x) - a text can fit its slot times the scale in width
# and not in height, so only the height check keeps it within (the width never binds where base * f rounds down).
class RoundedLineFont < CrymbleUI::Font
  ADVANCE = 0.6

  def measure_text(text : String, size : Float64) : CrymbleUI::Size
    widest = text.split('\n').max_of(&.size)
    CrymbleUI::Size.new(widest * size.round * ADVANCE, RoundedAdvanceFont.line_spacing(size) * (text.count('\n') + 1))
  end

  def get_kerning(first : Char, second : Char, size : UInt32) : Float64
    0.0
  end

  def get_text_offsets(text : String, size : Float64) : Tuple(Float64, Float64)
    {0.0, 0.0}
  end

  def reference_height(size : Float64) : Float64
    RoundedAdvanceFont.line_spacing(size)
  end
end

# Any font, its calls counted: what a path asks of the font (beneath Widget's measure memo).
class CountingFont < CrymbleUI::Font
  getter measures = 0
  getter offsets = 0

  def initialize(@inner : CrymbleUI::Font)
  end

  def reset : Nil
    @measures = 0
    @offsets = 0
  end

  def measure_text(text : String, size : Float64) : CrymbleUI::Size
    @measures += 1
    @inner.measure_text(text, size)
  end

  def get_kerning(first : Char, second : Char, size : UInt32) : Float64
    @inner.get_kerning(first, second, size)
  end

  def get_text_offsets(text : String, size : Float64) : Tuple(Float64, Float64)
    @offsets += 1
    @inner.get_text_offsets(text, size)
  end

  def reference_height(size : Float64) : Float64
    @inner.reference_height(size)
  end
end

# `font` installed for the block, the font found put back after (Widget.font= also drops the measure memo).
def stx_with_font(font : CrymbleUI::Font, &)
  saved = CrymbleUI::Widget.font
  CrymbleUI::Widget.font = font
  begin
    yield
  ensure
    CrymbleUI::Widget.font = saved
  end
end

# One text a layer drew: what, where in the layer's buffer (before the backend snaps it) and at which size.
record StxDrawn, text : String, position : CrymbleUI::Vec2, size : Float64

# The texts the fitted's layer draws in one WHOLE repaint (the layer marked for a clear and render, one frame):
# as the backend received them (TestRenderBackend.text_draws), the validator's scratch render left out.
def stx_repaint(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer, fitted : CrymbleUI::Widget) : Array(StxDrawn)
  layer = fitted.layer.not_nil!
  log = [] of CrymbleUI::Testing::TestRenderBackend::TextDraw
  CrymbleUI::Testing::TestRenderBackend.text_draws = log
  begin
    layer.mark_needs_clear_and_render
    renderer.render_frame(app)
  ensure
    CrymbleUI::Testing::TestRenderBackend.text_draws = nil
  end
  backend = layer.backend.not_nil!
  log.select(&.[0].same?(backend)).map { |e| StxDrawn.new(e[1], e[2], e[3]) }
end

# Where a drawn text's ink lies, measured with `font` itself at the size the backend rasterises (the whole size),
# from the position the primitive carries: its ink box (the offsets right and down, the measured extent).
def stx_ink(font : CrymbleUI::Font, d : StxDrawn) : CrymbleUI::Rect
  size = d.size.round
  left, top = font.get_text_offsets(d.text, size)
  m = font.measure_text(d.text, size)
  CrymbleUI::Rect.new(d.position.x + left, d.position.y + top, m.width, m.height)
end

# The rule - its DEFINITION, read off the font directly (no memo, no search):
# - nothing (nil) below one pixel (base * f < 1: no glyph to draw);
# - the largest whole size at or below round(base * f) whose extent - width and height - lies strictly within the
#   extent at `base` times f; nothing (nil) when none does - the text is not drawn (decided 2026-12-08);
# - except that round(base * f) itself is taken where the font is LINEAR between two different sizes around it: its
#   extent there is the extent at `base` times round(base * f) / base, and so is its extent at a second size that is
#   neither round(base * f) nor `base` (one below; one above where that is below 1 or is `base`). One size alone is
#   no evidence: at round(base * f) == base it is the slot compared with itself, and at a multiple of `base` a
#   per-size rounding can land on the prediction.
# What the code's search must find, size for size.
def stx_rule_size(font : CrymbleUI::Font, text : String, base : Float64, f : Float64) : Float64?
  return nil if base * f < 1.0
  top = (base * f).round
  return top if text.empty? # an empty text has no ink to keep within anything
  slot = font.measure_text(text, base)
  within = ->(candidate : Float64) do
    e = font.measure_text(text, candidate)
    e.width <= slot.width * f + 1.0 / 256 && e.height <= slot.height * f + 1.0 / 256
  end
  predicted = ->(candidate : Float64) do
    e = font.measure_text(text, candidate)
    (e.width - slot.width * candidate / base).abs <= 1.0 / 256 && (e.height - slot.height * candidate / base).abs <= 1.0 / 256
  end
  second = top - 1.0 < 1.0 || top - 1.0 == base ? top + 1.0 : top - 1.0
  return top if within.call(top) || (predicted.call(top) && predicted.call(second))
  (1..top.to_i - 1).reverse_each do |candidate|
    return candidate.to_f if within.call(candidate.to_f)
  end
  nil
end

# The fitted's factor, derived from what it was given (a tight slot) and its child's natural size
def stx_factor(fitted : CrymbleUI::Widget) : Float64
  box = fitted.viewport_bounds
  n = fitted.children.first.bounds.size
  {box.width / n.width, box.height / n.height}.min
end

# The image in the layer's buffer: the child's natural size times the factor, from the buffer's origin
def stx_image(fitted : CrymbleUI::Widget, f : Float64) : CrymbleUI::Rect
  n = fitted.children.first.bounds.size
  CrymbleUI::Rect.new(0.0, 0.0, n.width * f, n.height * f)
end

# Every text drawn lies within the image - strictly, no allowance: the fonts these specs judge with are never
# linear at the sizes they draw. Returns the ink boxes for further claims.
def stx_assert_within_image(fitted : CrymbleUI::Widget, drawn : Array(StxDrawn), font : CrymbleUI::Font) : Array(CrymbleUI::Rect)
  f = stx_factor(fitted)
  image = stx_image(fitted, f)
  drawn.should_not be_empty
  drawn.map do |d|
    ink = stx_ink(font, d)
    ink.right.should be <= image.right + 1e-6
    ink.bottom.should be <= image.bottom + 1e-6
    ink.x.should be >= image.x - 1e-6
    ink.y.should be >= image.y - 1e-6
    ink
  end
end
