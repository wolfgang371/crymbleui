require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../support/scaled_text_fonts"

# A text below a scale (fitted) is laid out at its natural size - measured at the base size - and drawn at a whole
# size near base * f. A real font's advances are not linear in the size, so the size round(base * f) can be wider
# than the slot layout gave the text times f: the text ran out of its box (tutorial 30's clock was clipped at the
# right edge). The rule: a scaled text is drawn at the largest whole size at which it lies strictly within the slot
# layout gave it, times the scale - round(base * f) also where the font is linear between two different sizes around
# it - and not at all where no whole size does (DrawText#scaled; its definition: stx_rule_size).
#
# Judged without the code under test: the texts the fitted's layer drew are read from the backend
# (TestRenderBackend.text_draws: position and size as the renderer handed them over) and their ink is measured
# with the font itself (stx_ink), against the image (the child's natural size times the factor derived from the
# fitted's box) and against each text's own slot (its primitive's place at the base size, times the factor).

STX_INK  = CrymbleUI::Color.new(250, 230, 0, 255)
STX_BACK = CrymbleUI::Color.new(20, 40, 160, 255)

# Every text widget's slot, scaled: its ink drawn at the scaled size lies within it. A widget's paint span starts at
# its floored device pixel, so a text may start up to a pixel left of / above its exact scaled place (never right).
private def stx_assert_within_slots(fitted : CrymbleUI::Widget, drawn : Array(StxDrawn), font : CrymbleUI::Font) : Nil
  f = stx_factor(fitted)
  child = fitted.children.first
  origin = child.absolute_bounds.position
  checked = 0
  stx_each(child) do |w|
    w.get_primitives(w.bounds).each do |p|
      next unless t = p.as?(CrymbleUI::DrawText)
      d = drawn.find { |e| e.text == t.text } || fail "#{t.text.inspect} was not drawn"
      left, top = font.get_text_offsets(t.text, t.size)
      slot = font.measure_text(t.text, t.size)
      at = CrymbleUI::Vec2.new(w.absolute_bounds.x - origin.x + t.position.x + left,
        w.absolute_bounds.y - origin.y + t.position.y + top)
      ink = stx_ink(font, d)
      ink.right.should be <= at.x * f + slot.width * f + 1e-6
      ink.bottom.should be <= at.y * f + slot.height * f + 1e-6
      ink.x.should be >= at.x * f - 1.0
      ink.y.should be >= at.y * f - 1.0
      checked += 1
    end
  end
  checked.should be > 0
end

STX_LABEL = "Hello world, this is a fairly long label text" # 45 characters

# The text drawn at `base` times f: its extent at the drawn size lies within its extent at `base` times f
private def stx_assert_drawn_within(text : String, base : Float64, f : Float64) : Nil
  font = CrymbleUI::Widget.font.not_nil!
  slot = font.measure_text(text, base)
  size = stx_scaled(text, base, f).size.round
  size.should eq(stx_rule_size(font, text, base, f))
  drawn = font.measure_text(text, size)
  drawn.width.should be <= slot.width * f + 1e-6
  drawn.height.should be <= slot.height * f + 1e-6
end

# The smallest sizes: base * f from 1 to 4 (round(base * f) 1 to 4), where at a small factor no whole size may fit
private def stx_tiny_factors(base : Float64) : Array(Float64)
  (0..300).map { |i| (1.0 + 3.0 * i / 300) / base }
end

# Factors at which round(base * f) is the base size (f in [1 - 0.5 / base, 1)), and factors within a size step of
# 2 x base and 3 x base (where round(base * f) is a multiple of base, whole bases, or next to one)
private def stx_round_to_base_factors(base : Float64) : Array(Float64)
  factors = [] of Float64
  low = 1.0 - 0.5 / base
  (0...200).each { |i| factors << low + (1.0 - low) * i / 200 }
  {2.0, 3.0}.each { |k| (0..400).each { |i| factors << k - 1.0 / base + 2.0 / base * i / 400 } }
  factors
end

private def stx_each(w : CrymbleUI::Widget, &block : CrymbleUI::Widget ->) : Nil
  block.call(w)
  w.children.each { |c| stx_each(c, &block) }
end

private def stx_run(app : CrymbleUI::App, w : Int32, h : Int32) : CrymbleUI::Testing::TestRenderer
  renderer = CrymbleUI::Testing::TestRenderer.new(w, h)
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  renderer
end

private def stx_premise_rounds_down(f : Float64) : Nil
  base = CrymbleUI::FontSizing::BASE_SIZE
  (base * f).round.should be <= base * f # premise: no rounding allowance, the bound is the slot times f exactly
end

# The text drawn at factor `f`, as a fitted's layer scales it (DrawText#scaled), from a primitive at the origin
private def stx_scaled(text : String, size : Float64, f : Float64) : CrymbleUI::DrawText
  CrymbleUI::DrawText.new(text, CrymbleUI::Vec2.new(0.0, 0.0), STX_INK, size).scaled(f).not_nil!.as(CrymbleUI::DrawText)
end

# The whole size it is drawn at, or nil where it is not drawn
private def stx_scaled_size(text : String, size : Float64, f : Float64) : Float64?
  CrymbleUI::DrawText.new(text, CrymbleUI::Vec2.new(0.0, 0.0), STX_INK, size).scaled(f).try(&.as(CrymbleUI::DrawText).size.round)
end

abstract class StxApp < CrymbleUI::App
end

macro stx_app(name, &block)
  class {{name.id}} < StxApp
    def build : CrymbleUI::Widget
      window("Stx", 400, 300) do
        {{block.body}}
      end
    end
  end
end

stx_app StxClockApp do
  fitted(id: "f") do
    text("20:41:16", id: "clock", color: STX_INK)
  end
end

stx_app StxPairApp do
  fitted(id: "f") do
    hstack(spacing: 0.0) do
      text("20:41", id: "a", color: STX_INK)
      text("16:59", id: "b", color: STX_INK)
    end
  end
end

stx_app StxLinesApp do
  fitted(id: "f") do
    text("20:41:16\n12:00", id: "lines", color: STX_INK)
  end
end

stx_app StxButtonApp do
  fitted(id: "f") do
    button("20:41:16", id: "go") { }
  end
end

# Factor 15 / 144 = 0.104: the clock at 14 px has no whole size within its slot times f (at 1 px a glyph advances 1
# against 8 x 0.104 = 0.83), its neighbour at font_scale 7 (27.28 px) fits at 2 px
stx_app StxDroppedApp do
  fitted(id: "f") do
    hstack(spacing: 0.0) do
      text("20:41:16", id: "small", color: STX_INK, background_color: STX_BACK)
      text("12:00", id: "big", font_scale: 7, color: STX_INK)
    end
  end
end

stx_app StxPlainApp do
  text("20:41:16", id: "plain", color: STX_INK)
end

describe "a text drawn below a scale (fitted)" do
  describe "lies within the slot layout gave it, times the scale, under a font whose advances round per size" do
    it "a clock" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxClockApp.new
        r = stx_run(app, 594, 300) # 578 / 64 = 9.03: drawn at 126 (round(126.4))
        fitted = app.find("f").not_nil!
        stx_premise_rounds_down(stx_factor(fitted))
        drawn = stx_repaint(app, r, fitted)
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    it "two texts side by side in an hstack: neither runs into the other" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxPairApp.new
        r = stx_run(app, 594, 300)
        fitted = app.find("f").not_nil!
        stx_premise_rounds_down(stx_factor(fitted))
        drawn = stx_repaint(app, r, fitted)
        a = stx_ink(font, drawn.find!(&.text.==("20:41")))
        b = stx_ink(font, drawn.find!(&.text.==("16:59")))
        a.right.should be <= b.x
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    it "a height-bound fit" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxClockApp.new
        r = stx_run(app, 1200, 110) # 94 / 16 = 5.875 against 1184 / 64: the height binds, drawn at 82 (round(82.25))
        fitted = app.find("f").not_nil!
        f = stx_factor(fitted)
        n = fitted.children.first.bounds.size
        f.should eq(fitted.viewport_bounds.height / n.height) # premise: the height binds
        stx_premise_rounds_down(f)
        drawn = stx_repaint(app, r, fitted)
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    it "a factor below 1" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxClockApp.new
        r = stx_run(app, 60, 60) # 44 / 64 = 0.69: drawn at 10 (round(9.6))
        fitted = app.find("f").not_nil!
        stx_factor(fitted).should be < 1.0 # premise
        drawn = stx_repaint(app, r, fitted)
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    it "a multi-line text" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxLinesApp.new
        r = stx_run(app, 594, 600)
        fitted = app.find("f").not_nil!
        stx_premise_rounds_down(stx_factor(fitted))
        drawn = stx_repaint(app, r, fitted)
        drawn.map(&.text).should eq(["20:41:16\n12:00"]) # premise: one text of two lines
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    it "a button's label" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxButtonApp.new
        r = stx_run(app, 594, 300)
        fitted = app.find("f").not_nil!
        drawn = stx_repaint(app, r, fitted)
        drawn.map(&.text).should eq(["20:41:16"])
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    # Where base * f rounds UP, a text was allowed its slot times round(base * f) / base at EVERY size the search
    # tried - an allowance a linear font needs only at round(base * f) itself. The rounded font overran its slot times
    # f by 1.92 px there, and the layer clips each text to its own span: the ink past it was cut.
    it "a clock at a factor that rounds up" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxClockApp.new
        r = stx_run(app, 558, 300) # 542 / 64 = 8.46875: 14 * f = 118.56 rounds up
        fitted = app.find("f").not_nil!
        f = stx_factor(fitted)
        (14.0 * f).round.should be > 14.0 * f # premise: rounds up
        drawn = stx_repaint(app, r, fitted)
        stx_assert_within_image(fitted, drawn, font)
        stx_assert_within_slots(fitted, drawn, font)
      end
    end

    it "at factors that round up where the rounded size runs past the slot: 8.47, 12.97, 20.47" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        slot = font.measure_text("20:41:16", 14.0)
        {8.47, 12.97, 20.47}.each do |f|
          top = (14.0 * f).round
          top.should be > 14.0 * f                                       # premise: rounds up
          font.measure_text("20:41:16", top).width.should be > slot.width * f # premise: round(14 * f) runs past
          drawn = font.measure_text("20:41:16", stx_scaled("20:41:16", 14.0, f).size.round)
          drawn.width.should be <= slot.width * f + 1e-6
          drawn.height.should be <= slot.height * f + 1e-6
        end
      end
    end

    # This font is linear at no two ADJACENT sizes (base 14), so no factor is exempt: every one is strictly within.
    it "at every factor of a sweep (0.51 to 20.5): the rule's size, strictly within" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        slot = font.measure_text("20:41:16", 14.0)
        (1..2000).each do |i|
          f = 0.5 + i * 0.01
          size = stx_scaled("20:41:16", 14.0, f).size.round
          size.should eq(stx_rule_size(font, "20:41:16", 14.0, f))
          drawn = font.measure_text("20:41:16", size)
          drawn.width.should be <= slot.width * f + 1e-6
          drawn.height.should be <= slot.height * f + 1e-6
        end
      end
    end

    # round(base * f) == base (f in [1 - 0.5 / base, 1): the commonest shrink-to-fit), or a multiple of base: there
    # the extent at round(base * f) IS the slot times round(base * f) / base - by definition at base itself, by the
    # font's rounding at a multiple - while the font is linear nowhere. It was drawn at round(base * f) and ran past.
    describe "where round(base * f) is the base size or a multiple of it, and the font is not linear" do
      it "the clock at base 14, f = 0.965 (was drawn at 14: 64 px against 61.76)" do
        stx_with_font(RoundedAdvanceFont.new) do
          stx_assert_drawn_within("20:41:16", 14.0, 0.965)
        end
      end

      it "a 45-character label at base 11, f = 0.955 (was drawn at 11: 14.2 px past)" do
        stx_with_font(RoundedAdvanceFont.new) do
          stx_assert_drawn_within(STX_LABEL, 11.0, 0.955)
        end
      end

      it "a 45-character label at base 13.5, f = 1.965 (was drawn at 27 = 2 x 13.5: 12.6 px past)" do
        stx_with_font(RoundedAdvanceFont.new) do
          stx_assert_drawn_within(STX_LABEL, 13.5, 1.965)
        end
      end

      it "a 45-character label at base 11, f = 1.955 under the rounded line spacing (was drawn at 22: 13.4 px past)" do
        stx_with_font(RoundedLineFont.new) do
          stx_assert_drawn_within(STX_LABEL, 11.0, 1.955)
        end
      end

      # And at the smallest sizes, where at a small factor no whole size fits: there nothing is drawn (it was drawn at
      # 1 px and ran past). A drawn text lies strictly within its slot times f at every factor - no exception: these
      # fonts are linear at no two sizes the rule compares.
      it "a sweep over f in [1 - 0.5 / base, 1), around 2 x base and 3 x base and at the smallest sizes, six bases, both rounded fonts: none past, none drawn where none fits" do
        overruns = [] of String
        off_rule = 0
        dropped = 0
        {RoundedAdvanceFont.new, RoundedLineFont.new}.each do |font|
          stx_with_font(font) do
            {"20:41:16", STX_LABEL, "20:41:16\n12:00"}.each do |text|
              {14.0, 11.0, 15.4, 13.5, 9.7, 12.3}.each do |base|
                slot = font.measure_text(text, base)
                (stx_round_to_base_factors(base) + stx_tiny_factors(base)).each do |f|
                  size = stx_scaled_size(text, base, f)
                  off_rule += 1 unless size == stx_rule_size(font, text, base, f)
                  unless size
                    dropped += 1 if base * f >= 1.0
                    next
                  end
                  drawn = font.measure_text(text, size)
                  next if drawn.width <= slot.width * f + 1.0 / 256 && drawn.height <= slot.height * f + 1.0 / 256
                  overruns << "#{font.class} #{text.inspect} base #{base} f #{f} at #{size}"
                end
              end
            end
          end
        end
        {overruns.size, off_rule}.should eq({0, 0}) # (overruns, sizes off the rule)
        dropped.should be > 0                        # premise: the sweep reaches texts no whole size fits
      end
    end

    # The height is the line spacing times the lines - what layout reserved, and the only vertical extent a font
    # reports for every text (an ink height it does not give): a line spacing that rounds up can put the text past
    # its slot while the width still fits.
    it "where only the height binds (the line spacing rounds per size, the advances are linear)" do
      font = RoundedLineFont.new
      stx_with_font(font) do
        slot = font.measure_text("20:41:16", 14.0)
        top = font.measure_text("20:41:16", 126.0) # round(14 * 9)
        top.width.should be <= slot.width * 9.0 + 1e-6 # premise: the width fits
        top.height.should be > slot.height * 9.0       # premise: the height does not (147 against 144)
        size = stx_scaled("20:41:16", 14.0, 9.0).size.round
        size.should eq(123.0) # the largest whose line spacing fits: round(1.17 * 123) = 144
        font.measure_text("20:41:16", size).height.should be <= slot.height * 9.0 + 1e-6
      end
    end

    it "an empty text is not shrunk, and asks the font nothing" do
      font = CountingFont.new(RoundedAdvanceFont.new)
      stx_with_font(font) do
        font.reset
        stx_scaled("", 14.0, 9.0).size.should eq(126.0) # its line spacing would round past (147 against 144): no ink
        font.measures.should eq(0)
        font.offsets.should eq(0)
      end
    end
  end

  # Where no whole size lies within the slot times f - not even 1 px - the text is not drawn (decided 2026-12-08), as
  # it is not below one pixel. Drawn at 1 px it ran past its slot and was cut at its span's edge.
  describe "where no whole size fits" do
    it "a 45-character label at base 15.4, f = 0.065 is not drawn (was drawn at 1 px: 18.7 px past)" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        (15.4 * 0.065).should be >= 1.0                                                                       # premise: above one pixel
        font.measure_text(STX_LABEL, 1.0).width.should be > font.measure_text(STX_LABEL, 15.4).width * 0.065 # premise: 45 against 26.3
        stx_rule_size(font, STX_LABEL, 15.4, 0.065).should be_nil
        CrymbleUI::DrawText.new(STX_LABEL, CrymbleUI::Vec2.new(0.0, 0.0), STX_INK, 15.4).scaled(0.065).should be_nil
      end
    end

    it "a text no whole size fits is not drawn; its neighbour and its own background are" do
      font = RoundedAdvanceFont.new
      stx_with_font(font) do
        app = StxDroppedApp.new
        r = stx_run(app, 31, 300)
        fitted = app.find("f").not_nil!
        f = stx_factor(fitted)
        small = app.find("small").not_nil!
        big = app.find("big").not_nil!
        small_prims = small.get_primitives(small.bounds)
        small_size = small_prims.compact_map(&.as?(CrymbleUI::DrawText)).first.size
        big_size = big.get_primitives(big.bounds).compact_map(&.as?(CrymbleUI::DrawText)).first.size
        small_prims.any?(CrymbleUI::FillRect).should be_true              # premise: it paints its background
        (small_size * f).should be >= 1.0                                 # premise: above one pixel
        stx_rule_size(font, "20:41:16", small_size, f).should be_nil      # premise: no whole size fits
        stx_rule_size(font, "12:00", big_size, f).should_not be_nil       # premise: its neighbour's does
        backend = fitted.layer.not_nil!.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
        backend.fill_log = fills = [] of CrymbleUI::Rect
        begin
          drawn = stx_repaint(app, r, fitted)
        ensure
          backend.fill_log = nil
        end
        drawn.map(&.text).should eq(["12:00"])
        stx_assert_within_image(fitted, drawn, font)
        # its background: a fill within its slot times f (a span rounds out to whole pixels)
        x = (small.absolute_bounds.x - fitted.children.first.absolute_bounds.x) * f
        fills.any? { |b| b.width > 0.0 && b.x >= x - 1.0 && b.right <= x + small.bounds.width * f + 1.0 }.should be_true
      end
    end
  end

  describe "the search" do
    # From the estimate round(base * f) * (the slot times f / the extent there), then a step at a time - up while the
    # next size fits, down while it does not. Counted with a cold memo, the slot's measurement included (a repaint
    # finds it in Widget's memo, where layout left it); the size equals the rule's, read off the font directly.
    # The second size the linear check measures (where round(base * f) matches the prediction) is counted too.
    it "measures at most 6 sizes, 4 or fewer at 80 % of the factors or more, and finds the rule's size (sweep to f = 100)" do
      inner = RoundedAdvanceFont.new
      font = CountingFont.new(inner)
      stx_with_font(font) do
        counts = [] of Int32
        {14.0, 15.4, 11.0}.each do |base|
          (1..2700).each do |i|
            f = i * 0.0375
            next if base * f < 1.0
            CrymbleUI::Widget.font = font # a cold memo: every measurement this call makes is counted
            font.reset
            size = stx_scaled_size("20:41:16", base, f)
            counts << font.measures
            size.should eq(stx_rule_size(inner, "20:41:16", base, f))
          end
        end
        counts.max.should be <= 6
        (counts.count(&.<=(4)) * 10).should be >= counts.size * 8
      end
    end
  end

  # A centred label (a button's) drawn a size smaller than its slot times f keeps its ink at the slot's origin times
  # f: the shortfall lies on its right. Pinned so a change is seen: centring it within the slot would move every
  # left-aligned text's ink off its slot's left edge (a column of labels would no longer align).
  it "a button's label drawn smaller than its slot sits at the slot's left, the shortfall on its right" do
    font = RoundedAdvanceFont.new
    stx_with_font(font) do
      app = StxButtonApp.new
      r = stx_run(app, 908, 600) # 892 / 84 = 10.619: 14 * f = 148.67, drawn at 140 (8 * 84 = 672 of 679.6)
      fitted = app.find("f").not_nil!
      f = stx_factor(fitted)
      f.should be_close(892.0 / 84.0, 1e-9) # premise: the width binds
      drawn = stx_repaint(app, r, fitted)
      drawn.map(&.size.round).should eq([140.0])
      ink = stx_ink(font, drawn.first)
      image = stx_image(fitted, f)
      (ink.x - image.x).should be_close(106.190, 0.001)         # the button's padding (10) times f
      (image.right - ink.right).should be_close(113.810, 0.001) # that, plus 64 * f - 8 * 84 = 7.619
    end
  end

  describe "what stays" do
    # The headless font is linear: there the size is today's, round(size * f), for every factor - every golden and
    # pixel-compared port drawn with it stays identical (the primitive itself is today's, bit for bit). Before the
    # fitted rule a scaled text was drawn exactly where size * f >= 1, at size * f and at its position times f; the
    # linear font is drawn there still, and only there - the smallest sizes (size * f from 0.5 to 4) swept for each
    # base, integer, fractional and at most 2 (where 1 and 2 are the two sizes the linear check compares).
    it "the linear font is drawn where it was, at today's size and place, at every factor of a sweep" do
      stx_with_font(CrymbleUI::Testing::TestFont.new) do
        at = CrymbleUI::Vec2.new(3.25, 5.5)
        drawn_count = 0
        dropped = 0
        {11.0, 14.0, 19.6, 30.0, 13.5, 15.4, 9.7, 12.3, 1.0, 1.5, 2.0, 2.5}.each do |size|
          factors = (1..600).map { |i| i * 0.0375 } + (0..700).map { |i| (0.5 + 3.5 * i / 700) / size }
          factors.each do |f|
            drawn = CrymbleUI::DrawText.new("20:41:16", at, STX_INK, size).scaled(f)
            if size * f < 1.0
              drawn.should be_nil
              dropped += 1
              next
            end
            drawn.should_not be_nil
            t = drawn.not_nil!.as(CrymbleUI::DrawText)
            t.size.should eq(size * f)
            t.size.round.should eq((size * f).round)
            t.position.should eq(CrymbleUI::Vec2.new(at.x * f, at.y * f))
            drawn_count += 1
          end
        end
        {drawn_count > 0, dropped > 0}.should eq({true, true}) # premise: both sides of one pixel swept
      end
    end

    it "an unscaled text asks the font nothing when its layer repaints" do
      font = CountingFont.new(RoundedAdvanceFont.new)
      stx_with_font(font) do
        app = StxPlainApp.new
        r = stx_run(app, 300, 120)
        font.reset
        CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
        CrymbleUI::Testing::TestRenderBackend.text_draws = log = [] of CrymbleUI::Testing::TestRenderBackend::TextDraw
        begin
          r.render_frame(app)
        ensure
          CrymbleUI::Testing::TestRenderBackend.text_draws = nil
        end
        log.map(&.[1]).should contain("20:41:16") # premise: it was repainted
        font.measures.should eq(0)
        font.offsets.should eq(0)
      end
    end

    it "a fitted's repaint asks the font only for two offsets (the base size's and the drawn size's); an idle frame asks nothing" do
      font = CountingFont.new(RoundedAdvanceFont.new)
      stx_with_font(font) do
        app = StxClockApp.new
        r = stx_run(app, 594, 300)
        fitted = app.find("f").not_nil!
        font.reset
        stx_repaint(app, r, fitted).size.should eq(1)
        font.measures.should eq(0) # every size it measures is in Widget's measure memo from the first paint
        font.offsets.should eq(2) # the base size's and the drawn size's: not memoised (DrawText#scaled)
        font.reset
        CrymbleUI::Testing::TestRenderBackend.text_draws = log = [] of CrymbleUI::Testing::TestRenderBackend::TextDraw
        begin
          r.render_frame(app)
        ensure
          CrymbleUI::Testing::TestRenderBackend.text_draws = nil
        end
        log.should be_empty
        font.measures.should eq(0)
        font.offsets.should eq(0)
      end
    end
  end
end
