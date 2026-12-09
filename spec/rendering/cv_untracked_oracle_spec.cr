require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# THE VALIDATOR LEAVES NO TRACE. Under -Dcache_validation every validated frame also renders the layer from scratch to
# compare against; that render must not show up in what the perf specs count (render counters, backends, walks) or in
# the cached state (the widgets' primitive caches, the layer's buffer) - a validator that warms a cache can hide a
# cold-cache bug. Two apps reach the same frame by the same history; one renders it with the validator off, the other
# with it on: every counter reads the same after it, and every widget's cached state ends the same.
#
# The counter set is DERIVED (every counter of LayerRenderer's, Widget's and the GPU ledger's CounterSet, every
# argument-less *_count reader of TestRenderer), so a counter added later is covered without editing this file. All are zeroed before the
# compared frame: the twin apps share these globals and run one after the other. Timing readouts
# (phase_*_ms, profile data) are Float64 and not compared: they measure the run, not the work.
{% if flag?(:cache_validation) %}
  private class OracleTraceApp < CrymbleUI::App
    getter buttons = [] of CrymbleUI::Button

    def build : CrymbleUI::Widget
      @buttons.clear
      window("Trace", 500, 400) do
        window_panel("P", 10.0, 10.0, 460.0, 360.0, id: "panel") do
          vstack(spacing: 4.0) do
            6.times do |i|
              b = CrymbleUI::Button.new("button #{i}") { }
              @buttons << b
              widget(b)
            end
            text("a line of text")
          end
        end
      end
    end
  end

  private def oracle_counters(renderer : CrymbleUI::Testing::TestRenderer) : Hash(String, Int64)
    counts = {} of String => Int64
    {CrymbleUI::LayerRenderer::FrameCounters, CrymbleUI::LayerRenderer::Counters, CrymbleUI::Widget::Counters,
     CrymbleUI::GpuWork}.each do |set|
      set.counter_names.zip(set.counter_snapshot) { |name, value| counts["#{set}.#{name}"] = value }
    end
    # Not the ledger's switch STATE (GpuWork::Switch: surface serials - the validator's scratch surface draws a serial,
    # so the twin's later surfaces carry other numbers, the same switches told apart by different ids)
    {% for m in CrymbleUI::Testing::TestRenderer.methods %}
      {% if m.name.ends_with?("_count") && !m.name.starts_with?("increment_") && m.args.empty? && m.visibility == :public %}
        counts["TestRenderer.{{m.name}}"] = renderer.{{m.name}}.to_i64
      {% end %}
    {% end %}
    counts
  end

  # What each widget of the panel's subtree holds after a frame, keyed by its place in the tree
  private def oracle_state(app : OracleTraceApp) : Hash(String, String)
    state = {} of String => String
    walk = [app.find("panel").not_nil!]
    while w = walk.shift?
      state[w.path_id] = "prims=#{w.has_valid_primitive_cache?}"
      walk.concat(w.children)
    end
    # The layer's buffer itself: a validator that painted into it, or left the scratch render there, shows here
    panel_layer = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
    backend = panel_layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
    state["layer pixels"] = backend.capture_region_pixels(0, 0, backend.width, backend.height).hash.to_s
    state
  end

  # Build, settle, hover a button: then render one frame with the validator on or off, and return every counter and
  # the cached state after it
  private def oracle_frame(validate : Bool) : {Hash(String, Int64), Hash(String, String)}
    CrymbleUI::WindowPanel.clear_registry # the other twin's panel would count in panel_walk_visits
    renderer = CrymbleUI::Testing::TestRenderer.new(500, 400)
    app = OracleTraceApp.new
    app.build_tree
    renderer.settle_rendering(app)
    panel_layer_id = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!.id
    app.buttons[2].hovered = true
    if validate
      CrymbleUI::CacheValidation.enable(:immediate_mode)
    else
      CrymbleUI::CacheValidation.disable(:immediate_mode)
    end
    renderer.reset_counters
    CrymbleUI::LayerRenderer::FrameCounters.reset
    CrymbleUI::LayerRenderer::Counters.reset
    CrymbleUI::Widget::Counters.reset
    CrymbleUI::GpuWork.reset
    validated = CrymbleUI::CacheValidation.validated[panel_layer_id]
    renderer.render_frame(app)
    # instrument: the validator ran on the panel's layer in the compared frame exactly when it was on
    (CrymbleUI::CacheValidation.validated[panel_layer_id] > validated).should eq validate
    {oracle_counters(renderer), oracle_state(app)}
  ensure
    CrymbleUI::CacheValidation.enable(:immediate_mode)
  end

  describe "the cache validator's own render" do
    it "moves no counter" do
      off, _ = oracle_frame(validate: false)
      on, _ = oracle_frame(validate: true)
      off.size.should be > 20 # instrument: the counters were found
      off["CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count"].should be > 0 # instrument: the frame rendered (the hovered button)
      on.reject { |k, v| off[k] == v }.should eq({} of String => Int64)
    end

    it "leaves every widget's cached state as it found it" do
      _, off = oracle_frame(validate: false)
      _, on = oracle_frame(validate: true)
      on.should eq off
    end
  end
{% end %}
