require "../../spec_helper"
require "../../support/band_damage_support"
require "../../../src/widgets/window_panel"
require "../../../src/layout/hstack"
require "../../../src/rendering/cache_validation"

# THE VALIDATOR ON THE STICKY BANDS, AND WHAT KEEPS THE BANDS HONEST (arc 2c). Under -Dcache_validation -Dverify_bounds
# (the cache-coherency gate): the validator sees the bands with no band special case - it validates them every frame
# a pass runs, it flags a seeded defect (a band buffer whose copy_within moves nothing; a wrong band pixel the step's
# slide carries along), and the real backend flags nothing. The source rule: a widget whose primitives read
# absolute_bounds, moved position-only on a damage layer, declaring nothing, repaints as a fresh build shows it (and,
# under -Dcache_validation, is not flagged). A band's scroll_offset is never written (a band's cells hold the scroll in
# their bounds): 0 after scrolls on every build, and under -Dverify_bounds Layer#scroll_offset= asserts its layer is
# viewport_cache.
#
# RED before arc 2c: the bands were not validated (the texture path, since removed; CacheValidation.validated stayed
# put), so no seeded defect was flagged; it never slid, so a dropped move changed nothing; the band layers'
# scroll_offset was written (scroll_view.cr's update_sticky_layer_bounds), and nothing asserted it. The source rule's
# example is red after it (see there).

private CVB_RED = CrymbleUI::Color.new(230, 20, 20, 255)

# A spacer whose width moves its right neighbour position-only
private class CvbSpacer < CrymbleUI::Widget
  reactive_property w : Float64 = 40.0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(w, 30.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(w, 30.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(30, 30, 200, 255))] of CrymbleUI::DrawPrimitive
  end
end

# Paints a bar whose length is its absolute x (mod 50): its output depends on where it sits, and it declares nothing
private class CvbPosReader < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(80.0, 30.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(80.0, 30.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    len = (absolute_bounds.x % 50.0) + 10.0
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, len, bounds.height), CrymbleUI::Color.new(200, 30, 30, 255))] of CrymbleUI::DrawPrimitive
  end
end

# Under -Dcache_validation: each of `names` validated again since `before` (Vbd.validated then)
private def cvb_validated_since!(fx : Vmd::Fixture, before : Hash(String, Int32), names) : Nil
  now = Vbd.validated(fx)
  stale = names.reject { |n| (now[n]? || 0) > (before[n]? || 0) }
  stale.should eq([] of String), "the validator did not validate the bands #{stale} (frames: #{before} -> #{now})"
end

private def cvb_band_flags(fx : Vmd::Fixture) : Int32
  {% if flag?(:cache_validation) %}
    ids = Vbd.bands(fx).values.map(&.id)
    CrymbleUI::CacheValidation.failures.count { |f| ids.includes?(f.layer_id) }
  {% else %}
    0
  {% end %}
end

describe "the sticky bands: never a scroll_offset of their own (arc 2c)" do
  after_each { CrymbleUI::FontSizing.reset_zoom }

  # RED on main: setup_sticky_layers (each layout of the chrome ScrollView) writes the row band's x and the column
  # band's y scroll - a layout after a scroll (here a zoom) leaves them nonzero
  it "keeps every band's scroll_offset at 0 while the matrix scrolls on both axes and lays out again" do
    fx = Vmd.build(Vmd.sticky)
    4.times { fx.wheel(-1.0, -1.0); fx.frame }
    CrymbleUI::FontSizing.zoom_in
    fx.renderer.settle_rendering(fx.app)
    2.times { fx.wheel(-1.0, -1.0); fx.frame }
    fx.matrix.scroll_offset.x.should be > 0.0 # instrument
    Vmd.fresh_diff(fx)[0].should eq 0
    written = Vbd.bands(fx).reject { |_, l| l.scroll_offset == CrymbleUI::Vec2.zero }.map { |n, l| "#{n}=#{l.scroll_offset}" }
    written.should eq([] of String), "band layers hold a scroll_offset: #{written.join(" ")}"
  end
end

{% if flag?(:verify_bounds) %}
  describe "the sticky bands: a scroll_offset written to a band asserts (arc 2c, -Dverify_bounds)" do
    # RED on main: nothing asserts. A band (not viewport_cache) given a scroll_offset is a writer the composite would
    # not honour
    it "raises when a fixture writes a band layer's scroll_offset" do
      fx = Vmd.build(Vmd.sticky)
      band = Vbd.band(fx, "col")
      band.viewport_cache.should be_false # instrument: a band is no viewport_cache layer
      raised = begin
        band.scroll_offset = CrymbleUI::Vec2.new(0.0, 7.0)
        false
      rescue CrymbleUI::InvariantViolation
        true
      end
      raised.should be_true, "writing a band layer's scroll_offset raised no invariant violation"
    end
  end
{% end %}

{% if flag?(:cache_validation) %}
  describe "the cache validator on the sticky bands (self-tests, arc 2c)" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # self-tests: the failures are the point

    # Was RED on main: no band was validated (the texture path, since removed), nor flagged. The real backend over steps
    # on each axis, compound bands, zoom: every band that ran a pass validated, nothing flagged. A band is validated by
    # its pass -
    # the corner, which no wheel step changes, runs none (and has nothing new to check); the zoom repaints it.
    it "validates every band with the real backend over steps and flags nothing" do
      fx = Vmd.build(Vmd.compound)
      CrymbleUI::CacheValidation.clear_failures!
      cv0 = Vbd.validated(fx)
      12.times { |i| fx.wheel(i % 3 == 0 ? -0.5 : 0.0, i.even? ? -0.1 : -1.0); fx.frame }
      cvb_band_flags(fx).should eq 0
      cvb_validated_since!(fx, cv0, {"row", "col"})
      CrymbleUI::FontSizing.zoom_in
      fx.renderer.settle_rendering(fx.app)
      cvb_validated_since!(fx, cv0, {"row", "col", "corner"})
      cv1 = Vbd.validated(fx)
      4.times { fx.wheel(-0.3, -0.4); fx.frame }
      CrymbleUI::FontSizing.reset_zoom
      cvb_band_flags(fx).should eq 0
      cvb_validated_since!(fx, cv1, {"row", "col"})
    end

    # RED on main: a band buffer whose copy_within moves nothing (TestRenderBackend#drop_moves, the seeded defect) keeps
    # its old pixels where the slide should have moved them - the validator flags it on that step
    it "flags a band buffer whose copy_within moves nothing" do
      fx = Vmd.build(Vmd.sticky)
      CrymbleUI::CacheValidation.clear_failures!
      Vbd.backend(Vbd.band(fx, "col")).drop_moves = true
      Vbd.backend(Vbd.band(fx, "row")).drop_moves = true
      flagged_at = nil
      6.times do |i|
        fx.wheel(-1.0, -1.0)
        fx.frame
        if cvb_band_flags(fx) > 0
          flagged_at = i + 1
          break
        end
      end
      flagged_at.should_not be_nil, "the validator flagged no band over 6 steps with a band buffer that moves nothing (#{Vbd.validated(fx)} validated)"
    end

    # RED on main: a wrong pixel in the column band, below the strip a vertical step repaints: the slide carries it
    # along (it is no damage), and the validator flags it on that step
    it "flags a wrong band pixel on the step that slides onto it" do
      fx = Vmd.build(Vmd.sticky)
      CrymbleUI::CacheValidation.clear_failures!
      b = Vbd.backend(Vbd.band(fx, "col"))
      cell = Vbd.cells(fx).select { |k, _| k[1] == 0 && k[0] > 8 }.min_by { |k, _| k[0] }
      r = Vbd.local_rect(fx, cell[1])
      b.set_pixels((r.x + 10.0).to_i, (r.y + 4.0).to_i, 6, 6, Array.new(36, CVB_RED))
      fx.wheel(0.0, -0.3)
      fx.frame
      cvb_band_flags(fx).should be > 0, "the validator flagged nothing on the step that slid onto the wrong band pixel"
    end
  end
{% end %}

# A window > a WindowPanel > an HStack of a spacer `w` wide and the reader after it
private def cvb_reader_window(w : Float64) : {TestApp, CrymbleUI::Testing::TestRenderer, CvbSpacer, CvbPosReader, CrymbleUI::WindowPanel}
  window = CrymbleUI::Window.new("W", 500, 300)
  panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 400.0, 200.0, id: "p")
  row = CrymbleUI::HStack.new(spacing: 0.0)
  spacer = CvbSpacer.new
  spacer.w = w
  reader = CvbPosReader.new
  row.add_child(spacer)
  row.add_child(reader)
  panel.add_child(row)
  window.add_child(panel)
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(500, 300)
  renderer.settle_rendering(app)
  CrymbleUI::Widget.focus_manager.clear_focus # a fresh build focuses nothing either
  renderer.settle_rendering(app)
  {app, renderer, spacer, reader, panel}
end

describe "the source rule: a widget whose primitives read its position, moved position-only" do
  {% if flag?(:cache_validation) %} before_each { CrymbleUI::CacheValidation.suite_gate = false } {% end %}

  # RED on main: nothing tells the undeclared reader's node of a position-only move on a damage layer - it keeps the
  # bar of its old x, against a fresh build at the new spacer width; under -Dcache_validation the validator's fresh
  # primitives differ from the recorded ones, flagged on every move
  it "repaints an undeclared absolute_bounds reader moved position-only on a panel correctly" do
    app, renderer, spacer, reader, panel = cvb_reader_window(40.0)
    {% if flag?(:cache_validation) %} CrymbleUI::CacheValidation.clear_failures! {% end %}
    x0 = reader.absolute_bounds.x
    size0 = reader.bounds.size
    wrong = 0
    3.times do |i|
      spacer.w = 40.0 + 13.0 * (i + 1) # the reader moves right, its size unchanged
      renderer.settle_rendering(app)
      _, fresh, _, _, _ = cvb_reader_window(spacer.w)
      pa = renderer.backend.capture_region_pixels(0, 0, 500, 300)
      pb = fresh.backend.capture_region_pixels(0, 0, 500, 300)
      wrong += pa.zip(pb).count { |(a, b)| a != b }
    end
    reader.absolute_bounds.x.should be > x0              # instrument: it moved
    reader.bounds.size.should eq size0                   # instrument: position-only
    wrong.should eq(0), "#{wrong} px differ from a fresh build over 3 position-only moves of an undeclared absolute_bounds reader"
    {% if flag?(:cache_validation) %} CrymbleUI::CacheValidation.failures.size.should eq 0 {% end %}
  end
end
