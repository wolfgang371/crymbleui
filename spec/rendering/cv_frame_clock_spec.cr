require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# ONE MOMENT PER FRAME FOR THE VALIDATOR. Under -Dcache_validation a frame is painted and then rendered again from
# scratch to compare against. A widget whose paint reads the clock (a fade, an animation: a host's change highlight)
# must see the same moment in both, or the validator reports its own time gap as a stale cache. A spec's clock is held
# (src/core/clock.cr) and moves only between the frames, by Clock.advance; a frame that read two moments is reported.
{% if flag?(:cache_validation) %}
  private CFC_EPOCH = CrymbleUI::Clock::SPEC_EPOCH

  # Paints a colour that moves with the clock (a new one every nanosecond); counts its computes
  private class CfcTimeDriven < CrymbleUI::Widget
    getter computes = 0
    property drift = false

    def cache_policy : CrymbleUI::CachePolicy
      CrymbleUI::CachePolicy::Never
    end

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(60.0, 30.0)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(60.0, 30.0))
    end

    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      @computes += 1
      shade = ((CrymbleUI::Clock.now - CFC_EPOCH).total_nanoseconds.to_i64 % 256).to_u8
      CrymbleUI::Clock.advance(128.nanoseconds) if @drift # the oracle's render reads a later moment: another shade
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height),
        CrymbleUI::Color.new(shade, 80_u8, 160_u8, 255_u8))] of CrymbleUI::DrawPrimitive
    end
  end

  private def cfc_app : {TestApp, CfcTimeDriven, CrymbleUI::Window}
    app = TestApp.new
    window = CrymbleUI::Window.new("Clock", 300, 200)
    widget = CfcTimeDriven.new
    window.add_child(widget)
    app.root_widget = window
    {app, widget, window}
  end

  describe "the cache validator and a paint that reads the clock" do
    it "sees the frame's own moment: a time-driven paint validates on every frame" do
      CrymbleUI::CacheValidation.suite_gate.should be_true # instrument: a divergence raises at its frame
      renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
      app, widget, window = cfc_app
      renderer.render_frame(app)
      layer_id = window.layer.not_nil!.id
      validated = CrymbleUI::CacheValidation.validated[layer_id]
      failures = CrymbleUI::CacheValidation.failures.size
      computes = widget.computes
      8.times do
        CrymbleUI::Clock.advance(128.nanoseconds) # time moves between frames: each frame paints another shade
        widget.mark_needs_render
        window.layer.not_nil!.needs_render?.should be_true # instrument: the frame has a pass to validate
        renderer.render_frame(app)
      end
      CrymbleUI::CacheValidation.failures.size.should eq(failures)
      (CrymbleUI::CacheValidation.validated[layer_id] - validated).should eq(8) # coverage: every frame was checked
      (widget.computes - computes).should be >= 16                               # the paint and the oracle, each frame
    end

    it "reports a frame whose paint and oracle read two moments (the control)" do
      CrymbleUI::CacheValidation.suite_gate = false # the failure is the point (spec_helper restores it per example)
      renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
      app, widget, window = cfc_app
      renderer.render_frame(app)
      failures = CrymbleUI::CacheValidation.failures.size
      widget.drift = true
      widget.mark_needs_render
      window.layer.not_nil!.needs_render?.should be_true # instrument: the frame has a pass to validate
      renderer.render_frame(app)
      (CrymbleUI::CacheValidation.failures.size - failures).should be > 0
    end
  end
{% end %}
