require "../spec_helper"
require "file_utils"
require "../../src/testing/scorecard_cli"

# THE FRAME-TIME CEILINGS (perf/budgets.yml `ceilings`; docs/perf/README.md "Ceilings"): beside each scenario's exact
# budget, an absolute target in milliseconds - an interactive frame, a keystroke, a wheel step, a rebuild - turned into
# an instruction ceiling by one calibrated factor (instructions a millisecond). The check: a scenario whose
# instructions per frame / step / cycle (as its ceiling says) exceed the target's ceiling FAILS, naming the target in
# ms, whatever its exact budget says. Ceilings are decisions, not measurements: a rebase carries them over unchanged.

private CEIL_ENVIRONMENT = "5ca1ab1e0ddba11c"
private CEIL_COUNTER     = "callgrind 3.22.0, cpuid 0123abcd"
private CEIL_LIBRARIES   = "0ddba11c5ca1ab1e"

private CEIL_SIG = CrymbleUI::Scorecard::Signature.new(compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39",
  seed: "fixed", markers: "single", monitor: "off", environment: CEIL_ENVIRONMENT, clock: "fixed", counter: CEIL_COUNTER,
  libraries: CEIL_LIBRARIES)

# Budgets for three scenarios - wheel (per step, 2 ms), drag (per frame, 2 ms), edit (per cycle, 60 ms) - and one
# without a decided target (spawn), at 1000 instructions a millisecond: the wheel's ceiling 2000 a step, the drag's
# 2000 a frame, the edit's 60000 a cycle
private def ceiling_budgets(ceilings : String? = nil, library : String = "") : CrymbleUI::Scorecard::Budgets
  CrymbleUI::Scorecard::Budgets.parse(<<-YAML)
    signature:
      compiler: "#{CEIL_SIG.compiler}"
      release: #{CEIL_SIG.release}
      cpu: "#{CEIL_SIG.cpu}"
      glibc: "#{CEIL_SIG.glibc}"
      library: "#{library}"
      seed: "fixed"
      markers: "single"
      monitor: "off"
      environment: "#{CEIL_ENVIRONMENT}"
      clock: "fixed"
      counter: "#{CEIL_COUNTER}"
      libraries: "#{CEIL_LIBRARIES}"
    #{ceilings || DEFAULT_CEILINGS}
    scenarios:
      wheel:
        cpu.instructions: {budget: 30000, tolerance: 0, from: "spec"}
      drag:
        cpu.instructions: {budget: 30000, tolerance: 0, from: "spec"}
      edit:
        cpu.instructions: {budget: 30000, tolerance: 0, from: "spec"}
      spawn:
        cpu.instructions: {budget: 500, tolerance: 0, from: "spec"}
    YAML
end

private DEFAULT_CEILINGS = <<-YAML
  ceilings:
    instructions_per_ms: 1000
    from: "spec: the calibration"
    scenarios:
      wheel: {target: "wheel step", ms: 2, per: "step", source: "spec: decided"}
      drag: {target: "interactive frame", ms: 2, per: "frame", source: "spec: decided"}
      edit: {target: "cell edit", ms: 60, per: "cycle", source: "spec: decided"}
      spawn: {target: "none", source: "spec: no target decided"}
  YAML

# A result per scenario: `wheel` 20 steps, `drag` 21 frames, each at its budget unless given
private def ceiling_results(wheel = 30000_i64, drag = 30000_i64, edit = 30000_i64, spawn = 500_i64) : Array(CrymbleUI::Scorecard::Result)
  [CrymbleUI::Scorecard::Result.new("wheel", {"cpu.instructions" => wheel, "renderer.layer.frames" => 20_i64}, steps: 20),
   CrymbleUI::Scorecard::Result.new("drag", {"cpu.instructions" => drag, "renderer.layer.frames" => 21_i64}, steps: 20),
   CrymbleUI::Scorecard::Result.new("edit", {"cpu.instructions" => edit}, steps: 2),
   CrymbleUI::Scorecard::Result.new("spawn", {"cpu.instructions" => spawn})]
end

private def ceiling_of(verdicts : Array(CrymbleUI::Scorecard::Verdict), scenario : String) : CrymbleUI::Scorecard::Verdict
  verdicts.find! { |v| v.scenario == scenario && v.counter == CrymbleUI::Scorecard::CEILING_COUNTER }
end

describe "CrymbleUI::Scorecard ceilings" do
  it "reads each scenario's target, its milliseconds and what it is per, and the factor: the ceiling in instructions" do
    ceilings = ceiling_budgets.ceilings.not_nil!
    ceilings.instructions_per_ms.should eq(1000)
    wheel = ceilings.scenarios["wheel"]
    {wheel.target, wheel.ms, wheel.per, wheel.source}.should eq({"wheel step", 2.0, "step", "spec: decided"})
    ceilings.instructions("wheel").should eq(2000)  # a step
    ceilings.instructions("drag").should eq(2000)   # a frame
    ceilings.instructions("edit").should eq(60_000) # a cycle
    ceilings.instructions("spawn").should be_nil    # no target decided
    ceilings.scenarios["spawn"].target.should eq("none")
  end

  it "refuses a ceiling it cannot read, or could not write back as it was - another unit, no milliseconds, no factor, a key it does not know" do
    bad = [%(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 2, per: "block", source: "s"}}}),
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", per: "step", source: "s"}}}),
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 0, per: "step", source: "s"}}}),
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 2, per: "step"}}}),
           %(ceilings: {from: "s", scenarios: {wheel: {target: "t", ms: 2, per: "step", source: "s"}}}),
           # what a rebase could not write back as it was: a "none" with a target's parts, a key it does not know
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "none", ms: 2, per: "step", source: "s"}}}),
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 2, per: "step", source: "s", note: "x"}}}),
           %(ceilings: {instructions_per_ms: 1000, from: "s", extra: 1, scenarios: {wheel: {target: "t", ms: 2, per: "step", source: "s"}}}),
           # a value of another kind, no section body
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: 7, ms: 2, per: "step", source: "s"}}}),
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 2, per: ["step"], source: "s"}}}),
           %(ceilings: ~),
           # a ceiling under one instruction (every value would read over it)
           %(ceilings: {instructions_per_ms: 1, from: "s", scenarios: {wheel: {target: "t", ms: 0.1, per: "step", source: "s"}}}),
           # a `|` would split the scorecard's row
           %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 2, per: "step", source: "a | b"}}})]
    bad.each do |text|
      expect_raises(YAML::ParseException) { ceiling_budgets(text) }
    end
  end

  it "refuses milliseconds no ceiling can be made of - not finite, or a ceiling of 10^12 instructions or more - and a line break in a string, each said, never a trace" do
    {".inf", "-.inf", ".nan", "1e300", "1000000000"}.each do |ms| # 10^9 ms x 1000 Ir a ms = 10^12 Ir: one too many
      text = %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: #{ms}, per: "step", source: "s"}}})
      expect_raises(YAML::ParseException, /wheel: .*ms/) { ceiling_budgets(text) }
    end
    ok = %(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {target: "t", ms: 999999999, per: "step", source: "s"}}})
    ceiling_budgets(ok).ceilings.not_nil!.instructions("wheel").should eq(999_999_999_000)
    # a line break would split the scorecard's row as a `|` would
    [%(target: "a\\nb", ms: 2, per: "step", source: "s"), %(target: "t", ms: 2, per: "step", source: "a\\rb")].each do |entry|
      expect_raises(YAML::ParseException, /line break/) { ceiling_budgets(%(ceilings: {instructions_per_ms: 1000, from: "s", scenarios: {wheel: {#{entry}}}})) }
    end
    expect_raises(YAML::ParseException, /line break/) { ceiling_budgets(%(ceilings: {instructions_per_ms: 1000, from: "a\\nb", scenarios: {}})) }
  end

  it "passes a scenario under its ceiling, names its target and headroom; per frame by the frames, per step by the steps" do
    verdicts = ceiling_budgets.check_ceilings(ceiling_results, CEIL_SIG)
    wheel = ceiling_of(verdicts, "wheel") # 30000 over 20 steps: 1500 a step of 2000
    wheel.state.should eq(CrymbleUI::Scorecard::State::Ok)
    wheel.value.should eq(30000)
    wheel.budget.should eq(40000) # the ceiling per cycle: 2000 a step x 20 steps
    wheel.reason.not_nil!.should contain("wheel step <= 2 ms a step")
    wheel.reason.not_nil!.should contain("25 % headroom")
    drag = ceiling_of(verdicts, "drag") # 30000 over 21 frames of 2000 each: 42000
    drag.budget.should eq(42000)
    drag.state.should eq(CrymbleUI::Scorecard::State::Ok)
    ceiling_of(verdicts, "edit").budget.should eq(60_000)
    CrymbleUI::Scorecard.failed?(verdicts).should be_false
  end

  it "fails a scenario over its ceiling, naming the target in ms - however its exact budget reads" do
    # the drag at its exact budget, but the budget was rebased over the ceiling: 43000 > 21 x 2000
    budgets = ceiling_budgets
    results = ceiling_results(drag: 43000_i64)
    verdicts = budgets.check_ceilings(results, CEIL_SIG)
    drag = ceiling_of(verdicts, "drag")
    drag.state.should eq(CrymbleUI::Scorecard::State::Over)
    drag.reason.not_nil!.should contain("interactive frame <= 2 ms a frame")
    CrymbleUI::Scorecard.failed?(verdicts).should be_true
    # exactly at the ceiling: within it
    ceiling_of(budgets.check_ceilings(ceiling_results(drag: 42000_i64), CEIL_SIG), "drag").state.should eq(CrymbleUI::Scorecard::State::Ok)
    ceiling_of(budgets.check_ceilings(ceiling_results(wheel: 40001_i64), CEIL_SIG), "wheel").state.should eq(CrymbleUI::Scorecard::State::Over)
    ceiling_of(budgets.check_ceilings(ceiling_results(edit: 60001_i64), CEIL_SIG), "edit").reason.not_nil!.should contain("cell edit <= 60 ms a cycle")
  end

  it "judges no ceiling where no target is decided - said, never failed" do
    spawn = ceiling_of(ceiling_budgets.check_ceilings(ceiling_results(spawn: 10_000_000_i64), CEIL_SIG), "spawn")
    spawn.state.should eq(CrymbleUI::Scorecard::State::Unbudgeted)
    spawn.reason.not_nil!.should contain("spec: no target decided")
  end

  it "holds every scenario to one: a scenario without a ceiling entry, or budgets without ceilings, MISSING; so is a ceiling without a result" do
    partial = DEFAULT_CEILINGS.lines.reject(&.includes?("edit:")).join("\n")
    verdicts = ceiling_budgets(partial).check_ceilings(ceiling_results, CEIL_SIG)
    ceiling_of(verdicts, "edit").state.should eq(CrymbleUI::Scorecard::State::Missing)
    CrymbleUI::Scorecard.failed?(verdicts).should be_true
    none = ceiling_budgets(%(# no ceilings)).check_ceilings(ceiling_results, CEIL_SIG)
    none.select(&.state.missing?).map(&.scenario).sort.should eq(%w(drag edit spawn wheel))
    stale = ceiling_budgets.check_ceilings(ceiling_results.reject { |r| r.scenario == "wheel" }, CEIL_SIG)
    ceiling_of(stale, "wheel").state.should eq(CrymbleUI::Scorecard::State::Missing)
  end

  it "cannot judge a ceiling per frame for a scenario that drew no frame, nor per step for one without steps: MISSING, said" do
    results = ceiling_results.map { |r| r.scenario == "drag" ? r.copy_with(per_cycle: {"cpu.instructions" => 30000_i64}) : r }
    drag = ceiling_of(ceiling_budgets.check_ceilings(results, CEIL_SIG), "drag")
    drag.state.should eq(CrymbleUI::Scorecard::State::Missing)
    drag.reason.not_nil!.should contain("frame")
    # per step, and no step: the reason says per step
    stepless = ceiling_results.map { |r| r.scenario == "wheel" ? r.copy_with(steps: 0) : r }
    wheel = ceiling_of(ceiling_budgets.check_ceilings(stepless, CEIL_SIG), "wheel")
    wheel.state.should eq(CrymbleUI::Scorecard::State::Missing)
    wheel.reason.not_nil!.should contain("per step, but the scenario ran no step")
    wheel.reason.not_nil!.should_not contain("per frame")
  end

  it "judges the gated count of the budgets' build only: another build, or no count read, ungated" do
    other = CEIL_SIG.copy_with(compiler: "9.9.9")
    drag = ceiling_of(ceiling_budgets.check_ceilings(ceiling_results(drag: 99_999_i64), other), "drag")
    drag.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    unread = ceiling_results.map { |r| r.copy_with(per_cycle: r.per_cycle.reject("cpu.instructions")) }
    ceiling_of(ceiling_budgets.check_ceilings(unread, CEIL_SIG), "wheel").state.should eq(CrymbleUI::Scorecard::State::Ungated)
    # an INVALID scenario is the budgets' verdict: no ceiling row
    invalid = ceiling_results.map { |r| r.scenario == "wheel" ? r.copy_with(invalid: "did not act") : r }
    ceiling_budgets.check_ceilings(invalid, CEIL_SIG).none? { |v| v.scenario == "wheel" }.should be_true
  end

  it "holds a ceiling against another crymble-ui too: the target does not follow the library the budgets were taken with" do
    budgets = ceiling_budgets(library: "0123456789abcdef0123456789abcdef01234567")
    sig = CEIL_SIG.copy_with(library: "fedcba9876543210fedcba9876543210fedcba98")
    ceiling_of(budgets.check_ceilings(ceiling_results(drag: 43000_i64), sig), "drag").state.should eq(CrymbleUI::Scorecard::State::Over)
  end

  it "never moves a ceiling at a rebase: the old file's ceilings carried over as they were, whatever the runs read" do
    old = ceiling_budgets
    run = ->(i : Int32) do
      [CrymbleUI::Scorecard::Result.new("wheel", {"cpu.instructions" => 900_000_i64, "renderer.layer.frames" => 20_i64}, steps: 20),
       CrymbleUI::Scorecard::Result.new("drag", {"cpu.instructions" => 900_000_i64, "renderer.layer.frames" => 21_i64}, steps: 20)]
    end
    yaml = CrymbleUI::Scorecard.rebase([run.call(0), run.call(1)], CEIL_SIG, from: "2 runs, spec", ceilings: old.ceilings)
    fresh = CrymbleUI::Scorecard::Budgets.parse(yaml)
    fresh.ceilings.not_nil!.should eq(old.ceilings.not_nil!)
    fresh.ceilings.not_nil!.instructions("wheel").should eq(2000) # not raised to what the runs read
    # and a rebase without ceilings before writes none: it never derives one
    CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase([run.call(0), run.call(1)], CEIL_SIG, from: "spec")).ceilings.should be_nil
  end

  it "checks the ceilings in the CLI's check, beside the budgets: 1 over a ceiling with every budget exact, the target named" do
    dir = File.tempname("scorecard_ceilings_spec").tap { |d| Dir.mkdir_p(d) }
    sig = CrymbleUI::Scorecard::Signature.current
    line = ->(instructions : Int64) do
      %({"scenario":"drag","invalid":null,"steps":20,"seed":"fixed","markers":"single","monitor":"off",) +
      %("environment":"#{CEIL_ENVIRONMENT}","clock":"fixed","counter":"#{CEIL_COUNTER}","libraries":"libc.so.6 aa",) +
      %("per_cycle":{"cpu.instructions":#{instructions},"renderer.layer.frames":21}})
    end
    libraries = CrymbleUI::Scorecard.libraries_of([CrymbleUI::Scorecard::Result.new("drag", {} of String => Int64, libraries: "libc.so.6 aa")])
    budgets = ->(budget : Int64) do
      <<-YAML
        signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: "", seed: "fixed", markers: "single", monitor: "off", environment: "#{CEIL_ENVIRONMENT}", clock: "fixed", counter: "#{CEIL_COUNTER}", libraries: "#{libraries}"}
        ceilings:
          instructions_per_ms: 1000
          from: "spec"
          scenarios:
            drag: {target: "interactive frame", ms: 2, per: "frame", source: "spec"}
        scenarios:
          drag:
            cpu.instructions: {budget: #{budget}, tolerance: 0, from: "spec"}
        YAML
    end
    {30000_i64 => 0, 43000_i64 => 1}.each do |instructions, expected|
      File.write(File.join(dir, "budgets.yml"), budgets.call(instructions)) # the exact budget always met
      File.write(File.join(dir, "results.jsonl"), line.call(instructions))
      io = IO::Memory.new
      code = CrymbleUI::Scorecard::CLI.run(["check", File.join(dir, "budgets.yml"), File.join(dir, "results.jsonl")], io,
        {} of String => CrymbleUI::Scorecard::CLI::Factory, {300, 200})
      code.should eq(expected)
      io.to_s.should contain("interactive frame <= 2 ms a frame")
      io.to_s.should contain("OVER") if expected == 1
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "keeps the ceilings through the CLI's rebase: the old budgets' ceilings in the new file" do
    dir = File.tempname("scorecard_ceilings_spec").tap { |d| Dir.mkdir_p(d) }
    old = File.join(dir, "budgets.yml")
    File.write(old, <<-YAML)
      signature: {compiler: "c", release: true, cpu: "x", glibc: "g", library: ""}
      ceilings:
        instructions_per_ms: 1000
        from: "spec"
        scenarios:
          drag: {target: "interactive frame", ms: 2, per: "frame", source: "spec"}
      scenarios:
        drag:
          cpu.instructions: {budget: 1, tolerance: 0, from: "spec"}
      YAML
    run = File.join(dir, "run.jsonl")
    File.write(run, %({"scenario":"drag","invalid":null,"steps":20,"seed":"fixed","markers":"single","monitor":"off",) +
                    %("environment":"#{CEIL_ENVIRONMENT}","clock":"fixed","counter":"#{CEIL_COUNTER}","libraries":"libc.so.6 aa",) +
                    %("per_cycle":{"cpu.instructions":999999,"renderer.layer.frames":21}}))
    io = IO::Memory.new
    CrymbleUI::Scorecard::CLI.run(["rebase", old, "spec", run, run], io, {} of String => CrymbleUI::Scorecard::CLI::Factory, {300, 200}).should eq(0)
    fresh = CrymbleUI::Scorecard::Budgets.parse(io.to_s.lines.reject(&.starts_with?("# ")).join("\n"))
    fresh.ceilings.not_nil!.instructions("drag").should eq(2000)
    fresh.budget("drag", "cpu.instructions").should eq({999_999_i64, 0_i64})
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
