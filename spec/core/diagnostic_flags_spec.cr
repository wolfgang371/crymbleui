require "../spec_helper"
require "../../src/testing/env_reads"
require "../../src/testing/scorecard_counters"
require "../../src/testing/scorecard_cli"
require "../../src/testing/driver"
require "../../src/testing/keys"
require "../../src/testing/configurable_matrix_adapter"
require "../../tools/scorecard/scenarios"
require "../support/window_renderer_double"

# THE LIBRARY'S DIAGNOSTIC FLAGS (CRYMBLE_AUTOSIZE_LOG, CRYMBLE_PLACEMENT_LOG,
# CRYMBLE_STICKY_LOG, CRYMBLE_CARET_LOG) are read ONCE, never on a frame's path: every getenv scans the whole
# environment, so a read per frame (or per layer pass, per matrix layout) costs every frame in proportion to the
# environment's size - one variable more, panel_drag +121 instructions a cycle (measured 2026-11-02).

# The live counters plus how many environment reads the process made
private class EnvReadsSource
  include CrymbleUI::Scorecard::CounterSource

  getter names : Array(String)

  def initialize
    @live = CrymbleUI::Scorecard::LiveSource.new
    @names = @live.names + ["env.reads"]
  end

  # the live counters' edge kept: the reads' count is not the window's own work, so it stays outside the live sample
  def read(values : Slice(Int64), edge : CrymbleUI::Scorecard::Edge) : Nil
    values[@names.size - 1] = CrymbleUI::Testing::EnvReads.count.to_i64 if edge.opens?
    @live.read(values[0, @names.size - 1], edge)
    values[@names.size - 1] = CrymbleUI::Testing::EnvReads.count.to_i64 if edge.closes?
  end

  def close : Nil
    @live.close
  end
end

describe "The library's diagnostic flags" do
  # Every scorecard scenario's cycles (a wheel, drags, typing with auto-size, popups, rebuilds), as the runner measures
  # them: one block, its frames' environment reads beside the ledger
  ScorecardScenarios::FACTORIES.each_key do |name|
    it "reads no environment variable while the frames of #{name} run" do
      CrymbleUI.on_gui_thread do
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800, pixels: false)
        source = EnvReadsSource.new
        begin
          result = CrymbleUI::Scorecard.measure(ScorecardScenarios::FACTORIES[name].call(renderer), source, blocks: 1)
        ensure
          source.close
        end
        result.invalid.should be_nil
        (result.per_cycle["renderer.layer.frames"]? || 0).should be > 0
        result.per_cycle["env.reads"].should eq(0)
      end
    end
  end

  it "reads no environment variable while the window renderer renders and composites frames" do
    with_spec_window_renderer(1200, 800) do |renderer|
      app = ScGridApp.new
      renderer.start(app)
      60.times { break unless renderer.tick }
      at = CrymbleUI::Vec2.new(600.0, 400.0)
      rendered = 0
      reads = CrymbleUI::Testing::EnvReads.during do
        10.times do |i|
          app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, i < 5 ? -3.0 : 3.0), at)
          rendered += 1 if renderer.tick
        end
      end
      rendered.should be > 0
      reads.should eq(0)
    end
  end

  # Read once, at load: each says what the environment said then; a spec (or a debugger) sets one for the process
  # through its setter, never through ENV - the paths do not look at ENV again
  it "says what the environment said at load, and a setter switches a flag for the process" do
    flags = {
      "CRYMBLE_AUTOSIZE_LOG"  => -> { CrymbleUI::Diagnostics.autosize_log? },
      "CRYMBLE_PLACEMENT_LOG" => -> { CrymbleUI::Diagnostics.placement_log? },
      "CRYMBLE_STICKY_LOG"    => -> { CrymbleUI::Diagnostics.sticky_log? },
      "CRYMBLE_CARET_LOG"     => -> { CrymbleUI::Diagnostics.caret_log? },
    }
    flags.each do |name, flag|
      flag.call.should eq(ENV.has_key?(name))
    end
    CrymbleUI::Testing::EnvReads.during { flags.each_value(&.call) }.should eq(0)

    before = CrymbleUI::Diagnostics.placement_log?
    begin
      CrymbleUI::Diagnostics.placement_log = !before
      CrymbleUI::Diagnostics.placement_log?.should eq(!before)
    ensure
      CrymbleUI::Diagnostics.placement_log = before
    end
  end
end
