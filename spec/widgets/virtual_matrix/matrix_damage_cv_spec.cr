require "../../spec_helper"
require "../../support/matrix_damage_support"
require "../../../src/rendering/cache_validation"

# THE VALIDATOR ON A VIRTUALMATRIX'S DAMAGE LAYER (self-tests, the cache-coherency gate: -Dcache_validation
# -Dverify_bounds). Once the content layer repaints damage (arc 2b), what the validator must still see on a wheel step
# that runs NO pass: a wrong margin pixel the composite brings into view, and a margin cell whose output changed
# unannounced (its recorded primitives against a fresh to_primitives - LayerRenderer#validate_skipped_body). The real
# backend and an honest cell flag nothing. Plus, under -Dverify_bounds, the chrome ScrollView's internal layer's
# emptiness assert (arc 2b CODE 1), and a destroy-only step validated clean.
#
# The self-tests: a 30-px step that brings a wrong margin pixel into view (on the damage path it enters a row into
# the creation margin, so it runs a pass, whose validation flags the pixel); the same with a 1-px step that creates
# no cell and so runs NO pass - only the skipped body's read-only check can flag it there; a stale margin cell scrolled
# into view (the skipped body's primitives check). Red on main: the destroy-only step (the switch) and the emptiness
# assert; the self-tests are green on main (its per-step texture pass validates every step).

private CV_RED = CrymbleUI::Color.new(230, 20, 20, 255)

{% if flag?(:cache_validation) %}
  # A solid cell whose colour can change WITHOUT announcing it: a stale cell, for the validator to find
  class CvPokeCell < SolidColorCell
    def poke(color : CrymbleUI::Color) : Nil
      @color = color # no invalidation: the cell's output changed behind the render's back
    end
  end

  private def cv_flagged(fx : Vmd::Fixture) : Int32
    CrymbleUI::CacheValidation.failures.count { |f| f.layer_id == fx.layer.id }
  end

  # The content cell (key, content-space rect) whose top lies within `within` px below the viewport
  private def cv_margin_cell(fx : Vmd::Fixture, within : Float64) : {Tuple(Int32, Int32), CrymbleUI::Rect}
    vp_bottom = fx.matrix.scroll_offset.y + fx.layer.bounds.height
    cells = Vmd.cells(fx).select { |_, r| r.y >= vp_bottom && r.y < vp_bottom + within && r.x < 300.0 }
    cells.empty?.should be_false # instrument: a cell in the margin, just below the viewport
    k, r = cells.min_by { |_, rr| {rr.y, rr.x} }
    {k, r}
  end

  private def cv_shown?(fx : Vmd::Fixture, r : CrymbleUI::Rect) : Bool
    s = fx.matrix.scroll_offset
    r.y < s.y + fx.layer.bounds.height && r.bottom > s.y
  end

  describe "the cache validator on a VirtualMatrix's content layer (self-tests)" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # self-tests: the failures are the point

    # GUARD: the step's pass (a row enters the creation margin) validates the viewport and flags the pixel
    it "flags a wrong margin pixel on the in-buffer step that scrolls onto it" do
      fx = Vmd.build
      CrymbleUI::CacheValidation.clear_failures!
      origin = fx.layer.buffer_origin
      _, r = cv_margin_cell(fx, 10.0)
      x = (r.x - origin.x).to_i + 20
      y = (r.y - origin.y).to_i + 4
      fx.backend.set_pixels(x, y, 6, 6, Array.new(36, CV_RED))
      ledger = Vmd.frame(fx) { fx.wheel(0.0, -1.0) }
      fx.layer.buffer_origin.should eq origin # instrument: in-buffer
      cv_shown?(fx, r).should be_true          # instrument: the step brought the seeded cell into view
      cv_flagged(fx).should be > 0, "the validator flagged nothing on the step that scrolled onto the wrong pixel"
    end

    # A NO-PASS step: 1 px down, no cell entered, the gate skips the body - a wrong pixel seeded in the row the step
    # brings into view is flagged by the skipped body's read-only check (LayerRenderer#validate_skipped_body), on that
    # very frame
    it "flags a wrong margin pixel on a no-pass step (no cell entered) that scrolls onto it" do
      fx = Vmd.build
      judged = false
      12.times do
        break if judged
        CrymbleUI::CacheValidation.clear_failures!
        origin = fx.layer.buffer_origin
        s = fx.matrix.scroll_offset
        y = (s.y + fx.layer.bounds.height - origin.y).to_i # the buffer row just below the viewport
        x = (s.x - origin.x).to_i + 40
        fx.backend.set_pixels(x, y, 6, 1, Array.new(6, CV_RED))
        ledger = Vmd.frame(fx) { fx.wheel(0.0, -1.0 / 30.0) }
        fx.layer.buffer_origin.should eq origin # instrument: in-buffer
        next unless ledger["entered"] == 0 && ledger["left"] == 0 && ledger["content_pass"] == 0
        judged = true
        cv_flagged(fx).should be > 0, "the validator flagged nothing on the no-pass step that scrolled onto the wrong pixel"
      end
      judged.should be_true # instrument: a step entered no cell and ran no pass
    end

    # GUARD (green on main, as above); on the damage path the skipped body's primitives check finds the stale cell
    it "flags a margin cell whose output changed unannounced, scrolled into view" do
      cell = ->(row : Int32, col : Int32) { CvPokeCell.new(Vmd.color(row, col)).as(CrymbleUI::Widget?) }
      fx = Vmd.build(cell: cell)
      CrymbleUI::CacheValidation.clear_failures!
      key, _ = cv_margin_cell(fx, 40.0)
      fx.matrix.active_cells[key].as(CvPokeCell).poke(CV_RED) # stale: in the margin, its output changed unannounced
      origin = fx.layer.buffer_origin
      steps = 0
      until cv_shown?(fx, Vmd.cells(fx)[key]) || steps > 8
        Vmd.frame(fx) { fx.wheel(0.0, -0.5) }
        steps += 1
      end
      cv_shown?(fx, Vmd.cells(fx)[key]).should be_true, "cell #{key} not scrolled into view in #{steps} steps" # instrument
      fx.layer.buffer_origin.should eq origin # instrument: in-buffer
      cv_flagged(fx).should be > 0, "the validator flagged nothing on the steps that scrolled a stale cell into view"
    end

    # GUARD (green on main): honest cells, the real backend - nothing flagged over steps that enter cells, steps that
    # do not, and a recenter
    it "flags nothing on in-buffer steps and a recenter with the real backend (guard)" do
      fx = Vmd.build(Vmd.compound)
      CrymbleUI::CacheValidation.clear_failures!
      validated = CrymbleUI::CacheValidation.validated[fx.layer.id]
      steps = (0...16).map { |i| Vmd.frame(fx) { fx.wheel(i % 3 == 0 ? -0.5 : 0.0, i.even? ? -0.1 : -1.0) } }
      steps.sum { |s| s["recentered"] }.should be > 0 # instrument: a recenter
      CrymbleUI::CacheValidation.validated[fx.layer.id].should be > validated # instrument: validated
      cv_flagged(fx).should eq 0
    end

    # RED on main: the switch (the destroy-only steps' pixels and validation are green on main). A destroy-only step
    # (cells left, none entered) still runs a pass - the widget-rev sum moves - and leaves no released cell behind.
    it "a destroy-only step validates clean" do
      fx = Vmd.build(Vmd.plain(300))
      fx.wheel(0.0, -10.0)
      fx.renderer.settle_rendering(fx.app)
      CrymbleUI::CacheValidation.clear_failures!
      destroy_only = 0
      40.times do
        s = Vmd.frame(fx) { fx.wheel(0.0, -0.1) }
        next unless s["left"] > 0 && s["entered"] == 0
        destroy_only += 1
        s["content_pass"].should eq 1
        (fx.layer.damage_record.try(&.entries.count { |e| e.widget.parent.nil? }) || 0).should eq 0
      end
      destroy_only.should be > 0 # instrument: destroy-only steps happened
      cv_flagged(fx).should eq 0
      Vmd.fresh_diff(fx)[0].should eq 0
    end
  end
{% end %}

{% if flag?(:verify_bounds) %}
  describe "the chrome ScrollView's internal layer holds no widget (verify_bounds)" do
    # Was RED on main: nothing asserted it - a widget put on the chrome view's internal layer rendered on the texture
    # path (since removed)
    it "a widget on it trips the emptiness assert" do
      fx = Vmd.build
      fx.chrome_layer.widgets.should be_empty # instrument: empty as built
      sv = fx.matrix.content_scroll_view.not_nil!
      intruder = SolidColorCell.new(CV_RED)
      sv.set_content(intruder)
      fx.matrix.mark_needs_layout
      raised = nil.as(CrymbleUI::UndeclaredFrameException?)
      begin
        fx.renderer.settle_rendering(fx.app)
      rescue e : CrymbleUI::UndeclaredFrameException
        raised = e
      end
      fx.chrome_layer.widgets.includes?(intruder).should be_true # instrument: the widget is on that layer
      raised.should_not be_nil, "no invariant violation: a widget on the chrome view's internal layer rendered"
      raised.not_nil!.cause.should be_a(CrymbleUI::InvariantViolation)
    end
  end
{% end %}
