require "../spec_helper"
require "../../src/testing/own_executable"
require "json"
require "file_utils"
require "../../src/testing/scorecard_cli"
require "../support/thread_move"

# THE SCORECARD'S SHARED RUNNER (CrymbleUI::Scorecard::CLI): every repo's tools/scorecard/scorecard.cr is its scenario
# factories plus `exit Scorecard::CLI.run(ARGV, STDOUT, factories, size)`. Driven here in-process: each subcommand
# RETURNS its exit code and writes to the IO it is handed; `measure` builds only the scenario it measures, on a
# measuring renderer (pixels: false) of the runner's size.

private class CliApp < CrymbleUI::App
  getter label = CrymbleUI::Text.new("rest")

  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("cli", 300, 200).tap { |w| w.add_child(@label) }
  end
end

private def cli_factories(seen_size : Array({Int32, Int32})? = nil) : Hash(String, Proc(CrymbleUI::Testing::TestRenderer, CrymbleUI::Scorecard::Scenario))
  {
    "relabel" => ->(renderer : CrymbleUI::Testing::TestRenderer) do
      seen_size.try { |sizes| sizes << {renderer.backend.width, renderer.backend.height} }
      app = CliApp.new
      CrymbleUI::Scorecard::Scenario.new("relabel", steps: 2).tap do |s|
        s.setup do
          CrymbleUI::Widget.app = app
          app.build_tree
          renderer.settle_rendering(app)
        end
        s.forth { app.label.text = "moved"; renderer.render_frame(app) }
        s.back { app.label.text = "rest"; renderer.render_frame(app) }
        s.acted? { app.label.text == "moved" }
        s.state { app.label.text }
        s.expects "ledger.draw_calls"
      end
    end,
  }
end

# The CLI run on a fiber that stays on its thread, as a measuring process's main fiber does (no runtime monitor): its
# counters refuse one the runtime may move - a spec process's default context (spec/support/thread_move.cr)
private def cli(*args : String, factories = cli_factories, size = {300, 200},
                probes = CrymbleUI::Scorecard::CLI::Probes.new, input : IO = IO::Memory.new) : {Int32, String}
  io = IO::Memory.new
  code = 0
  CrymbleUI.on_gui_thread { code = CrymbleUI::Scorecard::CLI.run(args.to_a, io, factories, size, probes: probes, input: input) }
  {code, io.to_s}
end

# A process environment as a measuring process probes it (Scorecard.process_environment): 16 hex digits
private CLI_ENVIRONMENT = "5ca1ab1e0ddba11c"

# The gated count and the window's libraries as a callgrind measuring process probes them
private CLI_COUNTER   = "callgrind 3.22.0, cpuid 0123abcd"
private CLI_LIBRARIES = "libc.so.6 0ddba11c5ca1ab1e" # a process's list: name and build id
# ...and a run of such processes signed (Scorecard.libraries_of: the hash of the union)
private def cli_libraries_signed : String
  CrymbleUI::Scorecard.libraries_of([CrymbleUI::Scorecard::Result.new("relabel", {} of String => Int64, libraries: CLI_LIBRARIES)])
end

# A result line as a measuring process writes it: one scenario, its seed, markers, runtime monitor, process
# environment, clock, counter and window libraries, its counters
private def cli_line(seed : String, markers : String, counters : String, monitor : String = "off",
                     environment : String = CLI_ENVIRONMENT, clock : String = "fixed") : String
  %({"scenario":"relabel","invalid":null,"steps":2,"seed":"#{seed}","markers":"#{markers}","monitor":"#{monitor}",) +
    %("environment":"#{environment}","clock":"#{clock}","counter":"#{CLI_COUNTER}","libraries":"#{CLI_LIBRARIES}",) +
    %("per_cycle":{#{counters}}})
end

private def scratch_dir : String
  File.tempname("scorecard_cli_spec").tap { |d| Dir.mkdir_p(d) }
end

describe CrymbleUI::Scorecard::CLI do
  it "lists its scenarios" do
    code, output = cli("list")
    code.should eq(0)
    output.lines.should eq(["relabel"])
  end

  it "measures one scenario on a measuring renderer of the runner's size, as one JSON line" do
    sizes = [] of {Int32, Int32}
    code, output = cli("measure", "relabel", "3", factories: cli_factories(sizes), size: {320, 240})
    code.should eq(0)
    sizes.should eq([{320, 240}])
    doc = JSON.parse(output)
    doc["scenario"].as_s.should eq("relabel")
    doc["invalid"].raw.should be_nil
    doc["steps"].as_i.should eq(2)
    doc["per_cycle"]["ledger.draw_calls"].as_i64.should be > 0
    doc["per_cycle"]["renderer.layer.frames"].as_i64.should eq(2)       # forth's frame and back's, per cycle
    doc["seed"].as_s.should eq("random")                                # derived in the measuring process: no fixed-seed shim in a spec
    doc["clock"].as_s.should eq("real")                                 # and its clock: no fixed-clock shim in a spec
    doc["markers"].as_s.should eq(CrymbleUI::Scorecard.gc_markers)      # derived there too: libgc's marker count
    doc["monitor"].as_s.should eq(CrymbleUI::Scorecard.runtime_monitor) # and its threads: a spec process has SYSMON
    # and what it was started with (its open descriptors as the probe finds them - the counters' still open)
    doc["environment"].as_s.should match({% if flag?(:linux) %} /\A[0-9a-f]{16}\z/ {% else %} /\Aunknown\z/ {% end %})
  end

  # A second thread in the measuring process moves the frame thread's instructions: with the frames on an Isolated
  # context's thread (the main thread waiting for it) a scenario's instructions spread up to ~1100 over 30 processes,
  # with them on the main thread <= 40 (the same binary otherwise, 2026-11-02). So the runner measures on the fiber
  # that calls it - no thread or context of its own: in the measuring process (no runtime monitor) that fiber never
  # leaves the main thread. In a spec process it runs pinned (`cli`): unpinned, its counters refuse to open.
  {% if flag?(:unix) %}
    it "measures on the fiber that calls it - no thread or context of its own" do
      fibers = [] of Fiber
      caller = nil
      factories = {
        "relabel" => ->(renderer : CrymbleUI::Testing::TestRenderer) do
          fibers << Fiber.current
          app = CliApp.new
          CrymbleUI::Scorecard::Scenario.new("relabel", steps: 2).tap do |s|
            s.setup { fibers << Fiber.current; CrymbleUI::Widget.app = app; app.build_tree; renderer.settle_rendering(app) }
            s.forth { fibers << Fiber.current; app.label.text = "moved"; renderer.render_frame(app) }
            s.back { fibers << Fiber.current; app.label.text = "rest"; renderer.render_frame(app) }
            s.acted? { app.label.text == "moved" }
            s.state { app.label.text }
            s.expects "ledger.draw_calls"
          end
        end,
      } of String => CrymbleUI::Scorecard::CLI::Factory
      CrymbleUI.on_gui_thread do
        caller = Fiber.current
        cli("measure", "relabel", "1", factories: factories)[0].should eq(0)
      end
      fibers.size.should be > 3 # instrument: the factory, the setup and the frames recorded
      fibers.uniq.should eq([caller])
    end
  {% end %}

  # The layout-noise probe's pad (tools/scorecard.sh --layout-noise) is laid only when SCORECARD_PAD asks for one - a
  # gated run sets none, so it measures with none; the line says the pad it measured under (made, not asked for)
  it "lays no heap pad unless SCORECARD_PAD asks for one, and its line says the pad it laid" do
    asked = ENV["SCORECARD_PAD"]?
    ENV.delete("SCORECARD_PAD")
    JSON.parse(cli("measure", "relabel", "1")[1])["pad"].as_s.should eq("none")
    ENV["SCORECARD_PAD"] = "0002,00096"
    JSON.parse(cli("measure", "relabel", "1")[1])["pad"].as_s.should eq("2 x 96 bytes")
    ENV["SCORECARD_PAD"] = "0000,00000"
    JSON.parse(cli("measure", "relabel", "1")[1])["pad"].as_s.should eq("none")
  ensure
    asked ? (ENV["SCORECARD_PAD"] = asked) : ENV.delete("SCORECARD_PAD")
  end

  # tools/scorecard.sh starts every measuring process with the same argv, whatever the scenario (argv is part of the
  # process environment): the scenario's name comes on stdin
  it "measures the scenario named on its input when the name is -" do
    code, output = cli("measure", "-", "3", input: IO::Memory.new("relabel\n"))
    code.should eq(0)
    JSON.parse(output)["scenario"].as_s.should eq("relabel")
    code, output = cli("measure", "-", input: IO::Memory.new(""))
    code.should eq(2) # no name on the input: a usage error
    output.should contain("no scenario name on the input")
  end

  # In a spec process the probes read random, on a multi-core box parallel, and on (no seed shim; GC_MARKERS unset; the
  # runtime started its monitor) - the very values a line without them falls back to. So the runner is handed probes that read otherwise: the line must
  # carry what they say, in any environment.
  it "signs its result line with what the measuring process probed: its hash seed, its GC markers, its runtime monitor" do
    probes = CrymbleUI::Scorecard::CLI::Probes.new(seed: -> { "fixed" }, markers: -> { "single" }, monitor: -> { "off" },
      environment: -> { CLI_ENVIRONMENT }, clock: -> { "fixed" })
    _, output = cli("measure", "relabel", "1", probes: probes)
    doc = JSON.parse(output)
    {doc["seed"].as_s, doc["markers"].as_s, doc["monitor"].as_s, doc["environment"].as_s, doc["clock"].as_s}
      .should eq({"fixed", "single", "off", CLI_ENVIRONMENT, "fixed"})
    # the runner's own probes are the measuring process's
    live = CrymbleUI::Scorecard::CLI::Probes.new
    live.seed.call.should eq(CrymbleUI::Scorecard.hash_seed)
    live.markers.call.should eq(CrymbleUI::Scorecard.markers_for(GC.prof_stats.markers_m1))
    live.monitor.call.should eq(CrymbleUI::Scorecard.runtime_monitor("/proc/self/task"))
    live.environment.call.should eq(CrymbleUI::Scorecard.process_environment)
    live.clock.call.should eq("real") # unprobed: only the runner's main hands its process's clock in
  end

  # The runner's environment probe reads ITS process: children of this spec binary, measuring with the runner's default
  # probes, started with ASLR off (setarch -R) and one environment agree; one more variable, or ASLR on, is another
  {% if flag?(:linux) %}
    it "probes the process environment of the measuring process itself: the same start the same, any other start another" do
      if ENV["SCORECARD_PROBE_CHILD"]?
        _, output = cli("measure", "relabel", "1")
        STDOUT.puts "PROBED #{output.strip}"
        next
      end
      setarch = Process.find_executable("setarch") || fail "no setarch (util-linux) on this Linux"
      exe = CrymbleUI::Testing.own_executable
      example = ["-e", "probes the process environment of the measuring process itself"]
      base = {"SCORECARD_PROBE_CHILD" => "1", "LD_LIBRARY_PATH" => ENV["LD_LIBRARY_PATH"]? || ""}
      probe = ->(command : String, args : Array(String), env : Hash(String, String)) do
        captured = IO::Memory.new
        status = Process.run(command, args, env: env, clear_env: true, output: captured, error: captured)
        status.success?.should be_true
        captured.to_s.should contain("1 examples") # instrument: the child ran this example alone
        line = captured.to_s.lines.find(&.starts_with?("PROBED ")) || fail "the child measured nothing:\n#{captured}"
        JSON.parse(line.lchop("PROBED "))["environment"].as_s
      end
      first = probe.call(setarch, ["-R", exe] + example, base)
      first.should match(/\A[0-9a-f]{16}\z/)
      probe.call(setarch, ["-R", exe] + example, base).should eq(first)                            # the same start: the same
      probe.call(setarch, ["-R", exe] + example, base.merge({"JUNK" => "x"})).should_not eq(first) # one variable more
      probe.call(exe, example, base).should_not eq(first)                                          # ASLR on
    end
  {% end %}

  # The runner's own markers probe reads libgc's count in ITS process, whatever this spec's environment: a child of this
  # spec binary, started with GC_MARKERS=1 (libgc reads it once, at GC_init), measures with the runner's default probes.
  it "probes the GC markers of the measuring process itself: single in a process started with GC_MARKERS=1" do
    if ENV["SCORECARD_PROBE_CHILD"]?
      _, output = cli("measure", "relabel", "1") # the runner's default probes
      STDOUT.puts "PROBED #{output.strip}"
      next
    end
    captured = IO::Memory.new
    env = {"SCORECARD_PROBE_CHILD" => "1", "GC_MARKERS" => "1", "SPEC_SPLIT" => nil} of String => String?
    status = Process.run(CrymbleUI::Testing.own_executable, ["-e", "probes the GC markers of the measuring process itself"],
      env: env, output: captured, error: captured)
    line = captured.to_s.lines.find(&.starts_with?("PROBED ")) || fail "the child measured nothing:\n#{captured}"
    JSON.parse(line.lchop("PROBED "))["markers"].as_s.should eq("single")
    status.success?.should be_true
    captured.to_s.should contain("1 examples") # instrument: the child ran this example alone
  end

  # The runner is a process of its own: no spec_helper sets a font there. Without one every text measures 0 x 0 and lays
  # out to nothing - a layout no app has. It measures text as the headless backend draws it (TestFont), as specs do.
  it "measures text in its scenarios as the headless backend draws it, in a process that set no font" do
    held = CrymbleUI::Widget.font
    widths = [] of Float64
    factories = {
      "text" => ->(renderer : CrymbleUI::Testing::TestRenderer) do
        app = CliApp.new
        CrymbleUI::Scorecard::Scenario.new("text", steps: 2).tap do |s|
          s.setup { CrymbleUI::Widget.app = app; app.build_tree; renderer.settle_rendering(app) }
          s.forth { app.label.text = "moved"; renderer.render_frame(app) }
          s.back { app.label.text = "rest"; renderer.render_frame(app) }
          s.acted? { widths << app.label.measure(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(300.0, 200.0))).width; true }
          s.state { app.label.text }
        end
      end,
    } of String => CrymbleUI::Scorecard::CLI::Factory
    begin
      CrymbleUI::Widget.font = nil # what the runner's process starts with
      code, _ = cli("measure", "text", "1", factories: factories)
      code.should eq(0)
      widths.should_not be_empty
      expected = CrymbleUI::Testing::TestFont.new.measure_text("moved", CrymbleUI::Text.new("moved").font_size).width
      widths.uniq.should eq([expected]) # instrument: expected > 0
      expected.should be > 0.0
    ensure
      CrymbleUI::Widget.font = held
    end
  end

  it "returns 2 - and writes why - for a scenario it does not have, never exiting" do
    code, output = cli("measure", "nothing")
    code.should eq(2)
    output.should contain("no scenario nothing")
  end

  it "returns 2 for bad input - a block count that is no number, a file that is not there - never raising" do
    cli("measure", "relabel", "abc")[0].should eq(2)
    cli("check", "/nonexistent/budgets.yml", "/nonexistent/results.jsonl")[0].should eq(2)
  end

  it "returns 2 for budgets that lack a part - naming it - never raising" do
    dir = scratch_dir
    File.write(File.join(dir, "results.jsonl"), cli("measure", "relabel", "3")[1])
    File.write(File.join(dir, "no_scenarios.yml"), %(signature: {compiler: "c", release: true, cpu: "x", glibc: "g"}\n))
    code, output = cli("check", File.join(dir, "no_scenarios.yml"), File.join(dir, "results.jsonl"))
    code.should eq(2)
    output.should contain("scenarios")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "checks results against budgets: 0 within, 1 over" do
    dir = scratch_dir
    _, line = cli("measure", "relabel", "3")
    File.write(File.join(dir, "results.jsonl"), line)
    draws = JSON.parse(line)["per_cycle"]["ledger.draw_calls"].as_i64
    sig = CrymbleUI::Scorecard::Signature.current
    yaml = ->(budget : Int64) do
      <<-YAML
        signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: ""}
        ceilings: {instructions_per_ms: 1, from: "spec", scenarios: {relabel: {target: "none", source: "spec: no target"}}}
        scenarios:
          relabel:
            ledger.draw_calls: {budget: #{budget}, tolerance: 0, from: "spec"}
        YAML
    end
    File.write(File.join(dir, "ok.yml"), yaml.call(draws))
    File.write(File.join(dir, "over.yml"), yaml.call(draws - 1))
    cli("check", File.join(dir, "ok.yml"), File.join(dir, "results.jsonl"))[0].should eq(0)
    code, output = cli("check", File.join(dir, "over.yml"), File.join(dir, "results.jsonl"))
    code.should eq(1)
    output.should contain("OVER")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "gates the CPU columns only when every result says it ran with one GC marker - a line without it gates none" do
    dir = scratch_dir
    sig = CrymbleUI::Scorecard::Signature.current
    File.write(File.join(dir, "budgets.yml"), <<-YAML)
      signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: "", seed: "fixed", markers: "single", monitor: "off", environment: "#{CLI_ENVIRONMENT}", clock: "fixed", counter: "#{CLI_COUNTER}"}
      ceilings: {instructions_per_ms: 1, from: "spec", scenarios: {relabel: {target: "none", source: "spec: no target"}}}
      scenarios:
        relabel:
          cpu.gc_bytes: {budget: 100, tolerance: 0, from: "spec"}
      YAML
    line = ->(markers : String?) do
      %({"scenario":"relabel","invalid":null,"steps":2,"counter":"#{CLI_COUNTER}","seed":"fixed","monitor":"off","environment":"#{CLI_ENVIRONMENT}","clock":"fixed",) +
      %(#{markers ? %("markers":"#{markers}",) : ""}"per_cycle":{"cpu.gc_bytes":200}})
    end
    File.write(File.join(dir, "single.jsonl"), line.call("single") + "\n" + line.call("single"))
    File.write(File.join(dir, "unprobed.jsonl"), line.call("single") + "\n" + line.call(nil))
    File.write(File.join(dir, "parallel.jsonl"), line.call("single") + "\n" + line.call("parallel"))
    code, output = cli("check", File.join(dir, "budgets.yml"), File.join(dir, "single.jsonl"))
    code.should eq(1) # gated: 200 is OVER 100
    output.should contain("OVER")
    %w(unprobed parallel).each do |name|
      code, output = cli("check", File.join(dir, "budgets.yml"), File.join(dir, "#{name}.jsonl"))
      code.should eq(0) # reported, never gated
      output.should_not contain("OVER")
      output.should contain("GC markers not single")
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "gates the CPU columns only when every result says its runtime monitor was off - a line without it gates none" do
    dir = scratch_dir
    sig = CrymbleUI::Scorecard::Signature.current
    File.write(File.join(dir, "budgets.yml"), <<-YAML)
      signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: "", seed: "fixed", markers: "single", monitor: "off", environment: "#{CLI_ENVIRONMENT}", clock: "fixed", counter: "#{CLI_COUNTER}"}
      ceilings: {instructions_per_ms: 1, from: "spec", scenarios: {relabel: {target: "none", source: "spec: no target"}}}
      scenarios:
        relabel:
          cpu.gc_bytes: {budget: 100, tolerance: 0, from: "spec"}
      YAML
    line = ->(monitor : String?) do
      %({"scenario":"relabel","invalid":null,"steps":2,"counter":"#{CLI_COUNTER}","seed":"fixed","markers":"single","environment":"#{CLI_ENVIRONMENT}","clock":"fixed",) +
      %(#{monitor ? %("monitor":"#{monitor}",) : ""}"per_cycle":{"cpu.gc_bytes":200}})
    end
    File.write(File.join(dir, "off.jsonl"), line.call("off") + "\n" + line.call("off"))
    File.write(File.join(dir, "unprobed.jsonl"), line.call("off") + "\n" + line.call(nil))
    File.write(File.join(dir, "on.jsonl"), line.call("off") + "\n" + line.call("on"))
    code, output = cli("check", File.join(dir, "budgets.yml"), File.join(dir, "off.jsonl"))
    code.should eq(1) # gated: 200 is OVER 100
    output.should contain("OVER")
    %w(unprobed on).each do |name|
      code, output = cli("check", File.join(dir, "budgets.yml"), File.join(dir, "#{name}.jsonl"))
      code.should eq(0) # reported, never gated
      output.should_not contain("OVER")
      output.should contain("runtime monitor not off")
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "gates the CPU columns only when every result says the one process environment of the budgets - a line without it gates none" do
    dir = scratch_dir
    sig = CrymbleUI::Scorecard::Signature.current
    File.write(File.join(dir, "budgets.yml"), <<-YAML)
      signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: "", seed: "fixed", markers: "single", monitor: "off", environment: "#{CLI_ENVIRONMENT}", clock: "fixed", counter: "#{CLI_COUNTER}"}
      ceilings: {instructions_per_ms: 1, from: "spec", scenarios: {relabel: {target: "none", source: "spec: no target"}}}
      scenarios:
        relabel:
          cpu.gc_bytes: {budget: 100, tolerance: 0, from: "spec"}
      YAML
    line = ->(environment : String?) do
      %({"scenario":"relabel","invalid":null,"steps":2,"counter":"#{CLI_COUNTER}","seed":"fixed","markers":"single","monitor":"off","clock":"fixed",) +
      %(#{environment ? %("environment":"#{environment}",) : ""}"per_cycle":{"cpu.gc_bytes":200}})
    end
    File.write(File.join(dir, "same.jsonl"), line.call(CLI_ENVIRONMENT) + "\n" + line.call(CLI_ENVIRONMENT))
    File.write(File.join(dir, "unprobed.jsonl"), line.call(CLI_ENVIRONMENT) + "\n" + line.call(nil))
    File.write(File.join(dir, "other.jsonl"), line.call("0123456789abcdef") + "\n" + line.call("0123456789abcdef"))
    File.write(File.join(dir, "varied.jsonl"), line.call(CLI_ENVIRONMENT) + "\n" + line.call("0123456789abcdef"))
    code, output = cli("check", File.join(dir, "budgets.yml"), File.join(dir, "same.jsonl"))
    code.should eq(1) # gated: 200 is OVER 100
    output.should contain("OVER")
    %w(unprobed other varied).each do |name|
      code, output = cli("check", File.join(dir, "budgets.yml"), File.join(dir, "#{name}.jsonl"))
      code.should eq(0) # reported, never gated
      output.should_not contain("OVER")
      output.should contain("process environment differs")
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "signs rebased budgets with the runs' seed, markers, monitor and environment: fixed / single / off / one only when every result line is" do
    dir = scratch_dir
    draws = %("ledger.draw_calls":5)
    signed = ->(lines : Array(String)) do
      run = File.join(dir, "run.jsonl")
      File.write(run, lines.join("\n"))
      code, output = cli("rebase", File.join(dir, "none.yml"), "spec", run, run)
      code.should eq(0)
      sig = CrymbleUI::Scorecard::Budgets.parse(output.lines.reject(&.starts_with?("# ")).join("\n")).signature
      {sig.seed, sig.markers, sig.monitor, sig.environment}
    end
    e = CLI_ENVIRONMENT
    signed.call([cli_line("fixed", "single", draws)]).should eq({"fixed", "single", "off", e})
    signed.call([cli_line("fixed", "single", draws), cli_line("random", "single", draws)]).should eq({"random", "single", "off", e})
    signed.call([cli_line("fixed", "single", draws), cli_line("fixed", "parallel", draws)]).should eq({"fixed", "parallel", "off", e})
    signed.call([cli_line("fixed", "single", draws), cli_line("fixed", "single", draws, "on")]).should eq({"fixed", "single", "on", e})
    signed.call([cli_line("fixed", "single", draws), cli_line("fixed", "single", draws, "off", "0123456789abcdef")])
      .should eq({"fixed", "single", "off", "varied"})
    clocked = ->(lines : Array(String)) do
      run = File.join(dir, "run.jsonl")
      File.write(run, lines.join("\n"))
      _, output = cli("rebase", File.join(dir, "none.yml"), "spec", run, run)
      CrymbleUI::Scorecard::Budgets.parse(output.lines.reject(&.starts_with?("# ")).join("\n")).signature.clock
    end
    clocked.call([cli_line("fixed", "single", draws)]).should eq("fixed")
    clocked.call([cli_line("fixed", "single", draws), cli_line("fixed", "single", draws, "off", e, "real")]).should eq("real")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "judges a plant's CPU columns (moved) only when every result line says seed fixed, one GC marker, monitor off, one environment" do
    dir = scratch_dir
    sig = CrymbleUI::Scorecard::Signature.current
    File.write(File.join(dir, "budgets.yml"), <<-YAML)
      signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: "", seed: "fixed", markers: "single", monitor: "off", environment: "#{CLI_ENVIRONMENT}", clock: "fixed", counter: "#{CLI_COUNTER}", libraries: "#{cli_libraries_signed}"}
      scenarios:
        relabel:
          cpu.instructions: {budget: 100, tolerance: 0, from: "spec"}
      YAML
    base = File.join(dir, "base.jsonl")
    File.write(base, cli_line("fixed", "single", %("cpu.instructions":100))) # default and no-op alike: noise 0
    moved = ->(lines : Array(String)) do
      plant = File.join(dir, "plant.jsonl")
      File.write(plant, lines.join("\n"))
      cli("moved", File.join(dir, "budgets.yml"), "layout", plant, "--defaults", base, "--noops", base) # family: instructions
    end
    over = cli_line("fixed", "single", %("cpu.instructions":200))
    code, output = moved.call([over])
    code.should eq(1) # gated: 200 is beyond 100 +- 0
    output.lines.last.should eq("# moved 1")
    [cli_line("random", "single", %("cpu.instructions":200)), cli_line("fixed", "parallel", %("cpu.instructions":200)),
     cli_line("fixed", "single", %("cpu.instructions":200), "on"),
     cli_line("fixed", "single", %("cpu.instructions":200), "off", "0123456789abcdef"),
     cli_line("fixed", "single", %("cpu.instructions":200), "off", CLI_ENVIRONMENT, "real")].each do |other|
      code, output = moved.call([over, other])
      code.should eq(0) # another build: the CPU columns ungated, so nothing moved
      output.lines.last.should eq("# moved 0")
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "rebases only from a run and one that confirms it: tolerance 0, said; a counter that differs between them refused, 1" do
    dir = scratch_dir
    run = ->(i : Int32, n : Int32) { File.join(dir, "run_#{i}.jsonl").tap { |p| File.write(p, cli_line("fixed", "single", %("cpu.instructions":#{n}))) } }
    io = IO::Memory.new
    code = CrymbleUI::Scorecard::CLI.run(["rebase", File.join(dir, "none.yml"), "spec", run.call(0, 100), run.call(1, 100)], io, cli_factories, {300, 200})
    code.should eq(0)
    io.to_s.lines.should contain("# every budgeted counter identical in all 2 runs: tolerance 0")
    CrymbleUI::Scorecard::Budgets.parse(io.to_s.lines.reject(&.starts_with?("# ")).join("\n")).budget("relabel", "cpu.instructions")
      .should eq({100_i64, 0_i64})
    code, output = cli("rebase", File.join(dir, "none.yml"), "spec", run.call(0, 100))
    code.should eq(1)
    output.should contain("confirm")
    code, output = cli("rebase", File.join(dir, "none.yml"), "spec", run.call(0, 100), run.call(1, 101))
    code.should eq(1)
    output.should contain("relabel cpu.instructions: differs between runs")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "merges a scenario's callgrind and native lines into one: the callgrind one's counts and probes, the hardware's beside" do
    dir = scratch_dir
    gated = File.join(dir, "gated.jsonl")
    native = File.join(dir, "native.jsonl")
    File.write(gated, cli_line("fixed", "single", %("ledger.draw_calls":5,"cpu.instructions":100,"cpu.gc_bytes":64)))
    File.write(native, cli_line("fixed", "single", %("ledger.draw_calls":5,"cpu.hw_instructions":104,"cpu.cycles":300,"cpu.gc_bytes":64))
      .sub(%("clock":"fixed"), %("clock":"fixed","hardware":"counted")))
    code, output = cli("merge", gated, native)
    code.should eq(0)
    doc = JSON.parse(output.lines.first)
    doc["per_cycle"].as_h.transform_values(&.as_i64).should eq({"ledger.draw_calls" => 5_i64, "cpu.instructions" => 100_i64,
                                                                "cpu.gc_bytes" => 64_i64, "cpu.hw_instructions" => 104_i64, "cpu.cycles" => 300_i64})
    {doc["counter"].as_s, doc["libraries"].as_s, doc["hardware"].as_s}.should eq({CLI_COUNTER, CLI_LIBRARIES, "counted"})
    doc["invalid"].raw.should be_nil
    cli("merge", gated)[0].should eq(2)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # The CLI's callgrind branch, driven whole: a child of this spec binary measures a scenario under callgrind as
  # tools/scorecard.sh runs it (SCORECARD_CALLGRIND names the dumps, one dump per thread) and signs its line. The child
  # is a spec process: its runtime's monitor may move the measuring fiber to another thread at any File open
  # (spec/support/thread_move.cr), and callgrind dumps the requesting thread only. So it measures pinned (`cli`: an
  # Isolated context, whose syscalls never detach), on a thread that is not valgrind's first one: unpinned, the
  # counters refuse to open, every run
  {% if flag?(:linux) && flag?(:x86_64) %}
    it "measures under callgrind: the gated count read, its counter and its window's libraries signed" do
      if ENV["SCORECARD_CALLGRIND"]?
        output = cli("measure", "relabel", "2")[1]
        STDOUT.puts "MEASURED #{output.strip}"
        next
      end
      valgrind = Process.find_executable("valgrind")
      pending!("no valgrind here") unless valgrind
      dir = scratch_dir
      begin
        dumps = File.join(dir, "callgrind.out")
        captured = IO::Memory.new
        env = {"SCORECARD_CALLGRIND" => dumps, "SPEC_SPLIT" => nil} of String => String?
        status = Process.run(valgrind, ["-q", "--tool=callgrind", "--separate-threads=yes", "--callgrind-out-file=#{dumps}",
                                        CrymbleUI::Testing.own_executable, "-e", "measures under callgrind: the gated count"],
          env: env, output: captured, error: captured)
        line = captured.to_s.lines.find(&.starts_with?("MEASURED ")) || fail "the child measured nothing:\n#{captured}"
        status.success?.should be_true
        doc = JSON.parse(line.lchop("MEASURED "))
        doc["invalid"].raw.should be_nil, "#{doc["invalid"]} - the dumps: #{Dir.children(dir).sort.join(" ")}"
        CrymbleUI::Scorecard.counter?(doc["counter"].as_s).should be_true
        doc["per_cycle"]["cpu.instructions"].as_i64.should be > 0
        doc["libraries"].as_s.split(';').any?(&.starts_with?("libc.so.6 ")).should be_true # its window called libc
      ensure
        FileUtils.rm_rf(dir)
      end
    end
  {% end %}

  it "signs its result line with its counters' probes: natively no gated count - counter none, no window libraries - and the hardware's state" do
    _, output = cli("measure", "relabel", "1")
    doc = JSON.parse(output)
    next if CrymbleUI::Testing::Callgrind.running?
    doc["counter"].as_s.should eq("none")
    doc["libraries"].as_s.should eq("")
    doc["per_cycle"].as_h.has_key?("cpu.instructions").should be_false
    {"counted", "not counted", "no far-transfer event", "none"}.should contain(doc["hardware"].as_s)
    doc["per_cycle"].as_h.has_key?("cpu.hw_instructions").should eq(doc["hardware"].as_s == "counted")
  end

  it "refuses to rebase an INVALID scenario: 1, and why" do
    dir = scratch_dir
    File.write(File.join(dir, "run.jsonl"), %({"scenario":"relabel","invalid":"state differs","steps":2,"per_cycle":{}}))
    code, output = cli("rebase", File.join(dir, "none.yml"), "spec", File.join(dir, "run.jsonl"))
    code.should eq(1)
    output.should contain("INVALID")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "lists the scenarios a plant moved beyond the cross-binary noise of default and no-op runs (moved): 0 none, 1 some" do
    dir = scratch_dir
    _, line = cli("measure", "relabel", "3")
    draws = JSON.parse(line)["per_cycle"]["ledger.draw_calls"].as_i64
    with_draws = ->(name : String, n : Int64) do
      File.join(dir, name).tap { |path| File.write(path, line.sub(%("ledger.draw_calls":#{draws}), %("ledger.draw_calls":#{n}))) }
    end
    default = with_draws.call("default.jsonl", draws)
    noop = with_draws.call("noop.jsonl", draws + 1) # the no-op build differs by 1: noise 2
    sig = CrymbleUI::Scorecard::Signature.current
    File.write(File.join(dir, "budgets.yml"), <<-YAML)
      signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: ""}
      scenarios:
        relabel:
          ledger.draw_calls: {budget: #{draws}, tolerance: 0, from: "spec"}
      YAML
    budgets = File.join(dir, "budgets.yml")
    files = {"--defaults", default, "--noops", noop}
    code, output = cli("moved", budgets, "draw", default, *files) # the draw plant: its family the draw calls
    code.should eq(0)
    output.should contain("# cross-binary relabel ledger.draw_calls 2")
    output.lines.last.should eq("# moved 0")                                                          # the last line says it ran to the end: a crash cannot read as "none moved"
    cli("moved", budgets, "draw", with_draws.call("within.jsonl", draws + 2), *files)[0].should eq(0) # inside the noise
    over = with_draws.call("plant.jsonl", draws + 3)
    code, output = cli("moved", budgets, "draw", over, *files)
    code.should eq(1)
    output.should contain("relabel ledger.draw_calls")
    output.lines.last.should eq("# moved 1")
    # the same move under a plant whose family it is not (alloc: the GC bytes) - the plant's own cost, not judged
    code, output = cli("moved", budgets, "alloc", over, *files)
    code.should eq(0)
    output.lines.last.should eq("# moved 0")
    # malformed: PLANT or RESULTS missing, a plant the runner does not list, no file after --defaults or --noops,
    # --noops first - a usage error, no "# moved" line
    [["moved", budgets] + files.to_a, ["moved", budgets, default] + files.to_a, ["moved", budgets, "draw"] + files.to_a,
     ["moved", budgets, "no_such_plant", default] + files.to_a,
     ["moved", budgets, "draw", default, "--defaults", "--noops", noop],
     ["moved", budgets, "draw", default, "--defaults", default, "--noops"],
     ["moved", budgets, "draw", default, "--noops", noop, "--defaults", default]].each do |argv|
      io = IO::Memory.new
      CrymbleUI::Scorecard::CLI.run(argv, io, cli_factories, {300, 200}).should eq(2)
      io.to_s.should_not contain("# moved")
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "lists the planted regressions it knows: name, family, target" do
    code, output = cli("plants")
    code.should eq(0)
    {"draw ledger.draw_calls", "layout cpu.instructions,renderer.widget.layout_count", "alloc cpu.gc_bytes",
     "damage ledger.clear_px"}.each { |line| output.should contain(line) }
  end

  # The damage plant repaints every layer whole every frame: a regression wherever a layer's turn left part of its
  # buffer as it was - nothing due, or a partial pass. A frame of fresh layers (a new root) is whole damage whatever the
  # plant does, so its targets are the scenarios with such a turn - derived from the default run, as every target is
  it "targets the damage plant at scenarios whose default run has a layer turn that did not repaint it whole" do
    CrymbleUI::Scorecard::PLANTS.find! { |p| p.name == "damage" }.target.should eq("renderer.layer.layer_turns_not_whole")
    _, output = cli("measure", "relabel", "1") # a label changed in a settled layer: a partial pass a frame
    JSON.parse(output)["per_cycle"]["renderer.layer.layer_turns_not_whole"].as_i64.should eq(2)
    toy = ->(name : String, forth : CliApp, CrymbleUI::Testing::TestRenderer -> Nil, back : CliApp, CrymbleUI::Testing::TestRenderer -> Nil) do
      {name => ->(renderer : CrymbleUI::Testing::TestRenderer) do
        app = CliApp.new
        CrymbleUI::Scorecard::Scenario.new(name, steps: 2).tap do |s|
          s.setup { CrymbleUI::Widget.app = app; app.build_tree; renderer.settle_rendering(app) }
          s.forth { forth.call(app, renderer) }
          s.back { back.call(app, renderer) }
          s.acted? { true }
          s.state { app.label.text }
        end
      end} of String => CrymbleUI::Scorecard::CLI::Factory
    end
    # a new root each half: fresh layers, every turn a whole pass
    fresh = toy.call("fresh", ->(app : CliApp, r : CrymbleUI::Testing::TestRenderer) { app.label.text = "moved"; app.build_tree; r.render_frame(app); nil },
      ->(app : CliApp, r : CrymbleUI::Testing::TestRenderer) { app.label.text = "rest"; app.build_tree; r.render_frame(app); nil })
    _, output = cli("measure", "fresh", "1", factories: fresh)
    doc = JSON.parse(output)["per_cycle"]
    doc["renderer.layer.layer_turns_not_whole"].as_i64.should eq(0)
    doc["renderer.layer.whole_damage_passes"].as_i64.should be > 0 # instrument: it rendered
    # a frame with nothing due: its one layer's turn leaves the buffer as it was
    still = toy.call("still", ->(app : CliApp, r : CrymbleUI::Testing::TestRenderer) { r.render_frame(app); nil },
      ->(app : CliApp, r : CrymbleUI::Testing::TestRenderer) { r.render_frame(app); nil })
    _, output = cli("measure", "still", "1", factories: still)
    doc = JSON.parse(output)["per_cycle"]
    doc["renderer.layer.layer_turns_not_whole"].as_i64.should eq(2)
    doc["renderer.layer.frames"].as_i64.should eq(2) # instrument
  end
end

# Only the scorecard's runners start without the runtime's monitor thread: the reopen is required by a runner's main
# file (tools/scorecard/scorecard.cr) and by nothing an app or a spec compiles - the library, its specs, its testing
# support (scorecard_cli.cr included) never pull it in
describe "the runtime monitor's reopen" do
  it "is required by the scorecard runner's main file, and by no source of the library or its specs" do
    File.read("tools/scorecard/scorecard.cr").should contain(%(require "../../src/testing/scorecard_monitor_off"))
    File.exists?("src/testing/scorecard_monitor_off.cr").should be_true
    sources = src_glob("src/**/*.cr") + src_glob("spec/**/*.cr")
    sources.size.should be > 100 # instrument: the globs matched
    sources.select { |f| File.read(f).matches?(/^\s*require\s+"[^"]*scorecard_monitor_off"/m) }.should be_empty
  end
end

describe "the planted regressions in a normal build" do
  it "plant nothing: one rect is one draw call" do
    backend = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20, pixels: false)
    before = CrymbleUI::GpuWork.draw_calls
    backend.fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 5.0, 5.0), CrymbleUI::Color.new(0, 0, 0, 255))
    (CrymbleUI::GpuWork.draw_calls - before).should eq(1)
  end
end
