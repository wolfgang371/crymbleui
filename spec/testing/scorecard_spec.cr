require "../spec_helper"
require "../../src/testing/own_executable"
require "../../src/testing/scorecard"
require "../../src/testing/scorecard_counters"
require "../support/perf_competitors"
require "file_utils"

# THE SCORECARD'S RULES (CrymbleUI::Scorecard), with an injected counter source so every number is exact. A
# scenario's measured block is ONE CLOSED CYCLE of its steps; the warm-up is one cycle; the result is the median over
# the blocks, per cycle. A scenario is INVALID - never a number - when its post-condition fails in a block, its
# ledger differs between blocks, a counter it expects reads 0, or two cycles do not cost about twice one. The gate is
# two-sided (|value - budget| > tolerance); the ledger and the renderer's counters are gated everywhere, the CPU
# columns (instructions, GC bytes) only where the build signature matches; cycles are never gated.

# Counts what the toy scenario's steps tell it to: `per_step` ledger draws, ~1000 instructions a step
private class FakeSource
  include CrymbleUI::Scorecard::CounterSource
  property draws = 0_i64
  property instructions = 0_i64
  property bytes = 0_i64
  property noise = 0_i64

  getter names : Array(String) = ["ledger.draw_calls", "cpu.instructions", "cpu.gc_bytes", "cpu.cycles"]

  def read(values : Slice(Int64), edge : CrymbleUI::Scorecard::Edge) : Nil
    {@draws, @instructions + @noise, @bytes, @instructions * 3}.each_with_index { |v, i| values[i] = v }
  end
end

# `skip`: the cycle (counted from 1: the warm-up) whose draws are not counted - with blocks: 3, cycle 6 is the second
# cycle of the double block, which runs after the K blocks
private def toy(source : FakeSource, steps = 4, per_step = 10_i64, valid = true, skip = 0) : CrymbleUI::Scorecard::Scenario
  cycles = 0
  CrymbleUI::Scorecard::Scenario.new("toy", steps: steps).tap do |s|
    s.forth do
      cycles += 1
      steps.times do
        source.draws += per_step unless cycles == skip
        source.instructions += 1000
        source.bytes += 64
      end
    end
    s.back { }
    s.acted? { valid }
    s.state { "toy at rest" }
    s.expects "ledger.draw_calls", "cpu.instructions"
  end
end

# A source without the CPU counters (perf_event unavailable)
private class NoCpuSource
  include CrymbleUI::Scorecard::CounterSource

  getter names : Array(String)
  @kept : Array(Int32)

  def initialize(@inner : FakeSource)
    @kept = @inner.names.each_index.reject { |i| @inner.names[i].starts_with?("cpu.") && @inner.names[i] != "cpu.gc_bytes" }.to_a
    @names = @kept.map { |i| @inner.names[i] }
    @all = Slice(Int64).new(@inner.names.size, 0_i64)
  end

  def read(values : Slice(Int64), edge : CrymbleUI::Scorecard::Edge) : Nil
    @inner.read(@all, edge)
    @kept.each_with_index { |from, at| values[at] = @all[from] }
  end
end

# A process environment as a measuring process probes it (Scorecard.process_environment): 16 hex digits
private ENVIRONMENT = "5ca1ab1e0ddba11c"

# The gated count as a callgrind measuring process probes it (Scorecard.counter_probe), and its window's libraries
private COUNTER   = "callgrind 3.22.0, cpuid 0123abcd"
private LIBRARIES = "0ddba11c5ca1ab1e"

private SIG = CrymbleUI::Scorecard::Signature.new(compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed",
  markers: "single", monitor: "off", environment: ENVIRONMENT, clock: "fixed", counter: COUNTER, libraries: LIBRARIES)

private def budgets(draws = 40, instructions = 4000, tolerance = 40, sig = SIG) : CrymbleUI::Scorecard::Budgets
  CrymbleUI::Scorecard::Budgets.parse(<<-YAML)
    signature:
      compiler: "#{sig.compiler}"
      release: #{sig.release}
      cpu: "#{sig.cpu}"
      glibc: "#{sig.glibc}"
      library: "#{sig.library}"
      seed: "#{sig.seed}"
      markers: "#{sig.markers}"
      monitor: "#{sig.monitor}"
      environment: "#{sig.environment}"
      clock: "#{sig.clock}"
      counter: "#{sig.counter}"
      libraries: "#{sig.libraries}"
    scenarios:
      toy:
        ledger.draw_calls: {budget: #{draws}, tolerance: 0, from: "spec"}
        cpu.instructions: {budget: #{instructions}, tolerance: #{tolerance}, from: "spec"}
    YAML
end

# A copy of the executable `from` at `to` whose image reaches further: its PT_NOTE turned into a read-only PT_LOAD of
# one page, a page past the image's end - another build's image (one page longer), the program otherwise the same
private def grown_image(from : String, to : String) : Nil
  bytes = Bytes.new(File.size(from))
  File.open(from) { |f| f.read_fully(bytes) }
  le = IO::ByteFormat::LittleEndian
  phoff = le.decode(UInt64, bytes[0x20, 8])
  phentsize = le.decode(UInt16, bytes[0x36, 2]).to_u64
  phnum = le.decode(UInt16, bytes[0x38, 2]).to_u64
  image_end = 0_u64
  note = nil
  last_load = -1
  phnum.times do |i|
    at = (phoff + i * phentsize).to_i
    type = le.decode(UInt32, bytes[at, 4])
    image_end = {image_end, le.decode(UInt64, bytes[at + 16, 8]) + le.decode(UInt64, bytes[at + 40, 8])}.max if type == 1
    last_load = i if type == 1
    note ||= {at, i} if type == 4
  end
  at, index = note || raise "#{from}: no PT_NOTE to turn into a segment"
  # the kernel maps an ET_DYN image over its first to its last PT_LOAD: the new one must come after every other
  raise "#{from}: its PT_NOTE precedes a PT_LOAD - the new segment would lie outside the mapped span" if index < last_load
  start = ((image_end + 0xfff) & ~0xfff_u64) + 0x1000
  le.encode(1_u32, bytes[at, 4])     # PT_LOAD
  le.encode(4_u32, bytes[at + 4, 4]) # PF_R
  # its file offset one page in - not 0: the kernel takes the program headers' address from the segment that holds them
  {0x1000_u64, start, start, 0x1000_u64, 0x1000_u64, 0x1000_u64}.each_with_index do |value, k| # offset, vaddr, paddr, filesz, memsz, align
    le.encode(value, bytes[at + 8 + 8 * k, 8])
  end
  File.write(to, bytes)
end

# A widget whose render raises while armed: the frame swallows it (graceful degradation) and counts it
private class ScorecardBomb < CrymbleUI::Widget
  property armed = false

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(60.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    raise "the scorecard bomb" if armed
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(90, 90, 200, 255)).as(CrymbleUI::DrawPrimitive)]
  end
end

private class ScorecardSwallowApp < CrymbleUI::App
  getter bomb = ScorecardBomb.new

  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("swallow", 200, 100).tap(&.add_child(@bomb))
  end
end

describe CrymbleUI::Scorecard do
  it "measures a closed cycle per block, after one warm-up cycle: the median per cycle" do
    source = FakeSource.new
    result = CrymbleUI::Scorecard.measure(toy(source), source, blocks: 3)
    result.invalid.should be_nil
    result.per_cycle["ledger.draw_calls"].should eq(40)
    result.per_cycle["cpu.instructions"].should eq(4000)
    result.per_cycle["cpu.gc_bytes"].should eq(256)
  end

  it "is INVALID when a block's ledger differs from the others (the cycle did not return to its start)" do
    source = FakeSource.new
    CrymbleUI::Scorecard.measure(toy(source, skip: 3), source, blocks: 3).invalid.not_nil!.should contain("ledger")
  end

  it "is INVALID when the step did not act" do
    source = FakeSource.new
    CrymbleUI::Scorecard.measure(toy(source, valid: false), source, blocks: 3).invalid.not_nil!.should contain("did not act")
  end

  it "is INVALID when a block does not return the app to its start (the state after setup)" do
    source = FakeSource.new
    position = 0
    open = CrymbleUI::Scorecard::Scenario.new("open", steps: 1).tap do |s|
      s.forth { position += 1; source.draws += 10 }
      s.back { } # forgets to come back
      s.acted? { true }
      s.state { "at #{position}" }
    end
    CrymbleUI::Scorecard.measure(open, source, blocks: 3).invalid.not_nil!.should contain("state")
  end

  it "turns INVALID under each sabotage: the forth half skipped (did not act), the back half skipped (state)" do
    source = FakeSource.new
    position = 0
    closed = -> do
      CrymbleUI::Scorecard::Scenario.new("closed", steps: 1).tap do |s|
        s.forth { position += 1; source.draws += 10 }
        s.back { position -= 1 }
        s.acted? { position == 1 }
        s.state { "at #{position}" }
      end
    end
    CrymbleUI::Scorecard.measure(closed.call, source, blocks: 3).invalid.should be_nil
    CrymbleUI::Scorecard.measure(closed.call, source, blocks: 3, skip: :forth).invalid.not_nil!.should contain("did not act")
    position = 0
    CrymbleUI::Scorecard.measure(closed.call, source, blocks: 3, skip: :back).invalid.not_nil!.should contain("state")
  end

  it "runs the halves with the collector off - no collection's marking lands in the window - and on again after" do
    source = FakeSource.new
    collected = [] of Bool
    held = [] of Bytes
    scenario = CrymbleUI::Scorecard::Scenario.new("alloc", steps: 1).tap do |s|
      s.forth do
        before = GC.stats.bytes_since_gc
        16.times { held << Bytes.new(4 << 20) } # 64 MB, held through the half
        collected << (GC.stats.bytes_since_gc < before + (64_u64 << 20))
        source.draws += 10
      end
      s.back { held.clear }
      s.acted? { true }
      s.state { "rest" }
    end
    CrymbleUI::Scorecard.measure(scenario, source, blocks: 3).invalid.should be_nil
    collected.size.should be > 3
    collected.none?.should be_true  # no collection inside a half
    bytes = GC.stats.bytes_since_gc # after: a collection comes as an unheld 1 GB is allocated
    reset = (0...256).any? { Bytes.new(4 << 20); GC.stats.bytes_since_gc < bytes }
    reset.should be_true
  end

  it "is INVALID when two cycles do not cost about twice one (the step is outside the window)" do
    source = FakeSource.new
    CrymbleUI::Scorecard.measure(toy(source, skip: 6), source, blocks: 3).invalid.not_nil!.should contain("scale")
  end

  it "does not call a GC collection in the double block a scaling failure: the ledger proves the step is inside" do
    source = FakeSource.new
    cycles = 0
    noisy = CrymbleUI::Scorecard::Scenario.new("toy", steps: 4).tap do |s|
      s.forth do
        cycles += 1
        4.times { source.draws += 10; source.instructions += 1000 }
        source.instructions += 1500 if cycles == 6 # a collection's marking in the second cycle of the double block
      end
      s.back { }
      s.acted? { true }
      s.state { "at rest" }
      s.expects "ledger.draw_calls", "cpu.instructions"
    end
    CrymbleUI::Scorecard.measure(noisy, source, blocks: 3).invalid.should be_nil
  end

  it "is INVALID when a counter it expects reads 0" do
    source = FakeSource.new
    CrymbleUI::Scorecard.measure(toy(source, per_step: 0_i64), source, blocks: 3).invalid.not_nil!.should contain("ledger.draw_calls")
  end

  it "gates both ways: over, under, within the tolerance, a counter without budget reported only" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 4030_i64,
                                                      "cpu.gc_bytes" => 256_i64, "cpu.cycles" => 12000_i64})
    verdicts = budgets.check([result], SIG)
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    verdicts.find! { |v| v.counter == "cpu.instructions" }.state.should eq(CrymbleUI::Scorecard::State::Ok)
    verdicts.find! { |v| v.counter == "cpu.gc_bytes" }.state.should eq(CrymbleUI::Scorecard::State::Unbudgeted)
    verdicts.find! { |v| v.counter == "cpu.cycles" }.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    CrymbleUI::Scorecard.failed?(verdicts).should be_true
    under = budgets.check([CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 39_i64, "cpu.instructions" => 3950_i64})], SIG)
    under.map(&.state).should eq([CrymbleUI::Scorecard::State::Under, CrymbleUI::Scorecard::State::Under])
  end

  it "keeps the ledger gated under another build: a ledger OVER still fails (what CI's job rests on)" do
    other = CrymbleUI::Scorecard::Signature.new(compiler: "9.9.9", release: true, cpu: "a CI runner", glibc: "2.40")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], other)
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    verdicts.find! { |v| v.counter == "cpu.instructions" }.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    CrymbleUI::Scorecard.failed?(verdicts).should be_true
  end

  it "reads a library other than the budgets' as 'rebase core against the published crymble-ui': nothing gated" do
    built = CrymbleUI::Scorecard::Signature.new(compiler: SIG.compiler, release: SIG.release, cpu: SIG.cpu, glibc: SIG.glibc,
      library: "abc1234")
    held = budgets(sig: CrymbleUI::Scorecard::Signature.new(compiler: SIG.compiler, release: SIG.release, cpu: SIG.cpu,
      glibc: SIG.glibc, library: "def5678"))
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 9999_i64})
    verdicts = held.check([result], built)
    {"cpu.instructions", "ledger.draw_calls"}.each do |counter|
      v = verdicts.find! { |x| x.counter == counter }
      v.state.should eq(CrymbleUI::Scorecard::State::Ungated)
      v.reason.not_nil!.should contain("rebase core against the published crymble-ui")
    end
    CrymbleUI::Scorecard.failed?(verdicts).should be_false
  end

  it "never matches an unknown library, whatever the budgets hold" do
    unknown = CrymbleUI::Scorecard::Signature.new(compiler: SIG.compiler, release: SIG.release, cpu: SIG.cpu, glibc: SIG.glibc,
      library: "unknown")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets(sig: unknown).check([result], unknown)
    verdicts.all? { |v| v.state.ungated? }.should be_true
  end

  it "counts only the cycle's halves: its own checks (acted?, state) stay outside the measured window" do
    source = FakeSource.new
    checked = CrymbleUI::Scorecard::Scenario.new("checked", steps: 1).tap do |s|
      s.forth { source.draws += 10 }
      s.back { }
      s.acted? { source.draws += 1000; true } # a check that would cost, were it measured
      s.state { source.draws += 1000; "at rest" }
    end
    CrymbleUI::Scorecard.measure(checked, source, blocks: 3).per_cycle["ledger.draw_calls"].should eq(10)
  end

  it "shows a counter per frame too, by the renderer's frame count" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "renderer.layer.frames" => 20_i64}, steps: 4)
    md = CrymbleUI::Scorecard.markdown(budgets.check([result], SIG), SIG, [result])
    md.should contain("| per frame |")
    md.should contain("| toy | ledger.draw_calls | 40 | 10 | 2 |")
  end

  it "reports, but does not gate, the CPU columns of another build" do
    other = CrymbleUI::Scorecard::Signature.new(compiler: "1.23.0", release: true, cpu: "test cpu", glibc: "2.39")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], other)
    verdicts.find! { |v| v.counter == "cpu.instructions" }.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    verdicts.find! { |v| v.counter == "cpu.instructions" }.reason.not_nil!.should contain("compiler")
    CrymbleUI::Scorecard.failed?(verdicts).should be_false
  end

  it "pads the heap for the layout-noise probe only as asked: no spec nothing, COUNT,SIZE buffers, a bad spec refused" do
    CrymbleUI::Scorecard.heap_pad(nil).should eq([] of Bytes)
    CrymbleUI::Scorecard.heap_pad("0000,00000").should eq([] of Bytes)
    CrymbleUI::Scorecard.heap_pad("0003,00160").not_nil!.map(&.size).should eq([160, 160, 160])
    CrymbleUI::Scorecard.heap_pad("3").should be_nil
    CrymbleUI::Scorecard.heap_pad("-1,8").should be_nil
    CrymbleUI::Scorecard.heap_pad("2,x").should be_nil
  end

  it "gates no CPU column where the hash seed is not fixed - the ledger still gated" do
    random = SIG.copy_with(seed: "random")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], random)
    cpu = verdicts.find! { |v| v.counter == "cpu.instructions" }
    cpu.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    cpu.reason.not_nil!.should contain("hash seed not fixed")
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    # budgets taken with a random seed never gate the CPU columns either
    budgets(sig: random).check([result], random).find! { |v| v.counter == "cpu.instructions" }.state.ungated?.should be_true
  end

  it "gates no CPU column where the clock was not fixed - the ledger still gated" do
    real = SIG.copy_with(clock: "real")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], real)
    cpu = verdicts.find! { |v| v.counter == "cpu.instructions" }
    cpu.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    cpu.reason.not_nil!.should contain("clock not fixed")
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    budgets(sig: real).check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.ungated?.should be_true
    budgets.check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.over?.should be_true
  end

  # The real clock moves the instructions: a read through the vDSO retires a varying number of them, and what is read
  # decides what code runs - single blocks of a cycle +20 .. +400 in ~1 of 30 processes. tools/scorecard.sh preloads a
  # clock that advances 1 us a read (tools/scorecard/fixed_clock.c); the measuring process says whether it had it, from
  # two reads of the clock its runner hands in - here a clock the spec steps, so no verdict reads the real one
  it "derives the clock from two reads of the clock the runner hands in; the results' clock signs the run" do
    CrymbleUI::Scorecard.clock_for(1_000_000_000_i64, 1_000_001_000_i64).should eq("fixed") # two reads exactly 1 us apart
    CrymbleUI::Scorecard.clock_for(1_000_000_000_i64, 1_000_000_917_i64).should eq("real")
    CrymbleUI::Scorecard.clock_for(1_000_000_000_i64, 1_000_002_000_i64).should eq("real")
    stepped = ->(step : Time::Span) { -> { CrymbleUI::Clock.advance(step); CrymbleUI::Clock.now } }
    CrymbleUI::Scorecard.fixed_clock(stepped.call(1.microsecond)).should eq("fixed") # the shim's step
    CrymbleUI::Scorecard.fixed_clock(stepped.call(917.nanoseconds)).should eq("real")
    CrymbleUI::Scorecard.fixed_clock(stepped.call(Time::Span.zero)).should eq("real")
    CrymbleUI::Scorecard::Signature.current.clock.should eq("real")                                  # the checking process never declares it
    CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}).clock.should eq("real") # unprobed
    fixed = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}, clock: "fixed")
    CrymbleUI::Scorecard.clock_of([fixed, fixed]).should eq("fixed")
    CrymbleUI::Scorecard.clock_of([fixed, fixed.copy_with(clock: "real")]).should eq("real")
    CrymbleUI::Scorecard.clock_of([] of CrymbleUI::Scorecard::Result).should eq("real")
    SIG.to_s.should contain("clock fixed")
    runs = [[CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4000_i64})]] * 10
    CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase(runs, SIG, from: "spec")).signature.clock.should eq("fixed")
    # budgets written before the clock was signed parse as real: they gate no CPU column
    CrymbleUI::Scorecard::Budgets.parse(<<-YAML).signature.clock.should eq("real")
      signature: {compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed"}
      scenarios: {}
      YAML
  end

  it "derives the hash seed in the measuring process - random here, no shim - and the results' seed signs the run" do
    CrymbleUI::Scorecard.hash_seed.should eq("random")               # a spec process: getrandom is the real one
    CrymbleUI::Scorecard::Signature.current.seed.should eq("random") # the checking process never declares it
    fixed = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}, seed: "fixed")
    random = fixed.copy_with(seed: "random")
    CrymbleUI::Scorecard.seed_of([fixed, fixed]).should eq("fixed")
    CrymbleUI::Scorecard.seed_of([fixed, random]).should eq("random") # one process not fixed: the run is not
    CrymbleUI::Scorecard.seed_of([] of CrymbleUI::Scorecard::Result).should eq("random")
    sig = SIG.copy_with(seed: CrymbleUI::Scorecard.seed_of([fixed]))
    sig.to_s.should contain("hash seed fixed")
    runs = [[CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4000_i64})]] * 10
    CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase(runs, sig, from: "spec")).signature.seed.should eq("fixed")
    # budgets written before the seed was signed parse as random: they gate no CPU column
    CrymbleUI::Scorecard::Budgets.parse(<<-YAML).signature.seed.should eq("random")
      signature: {compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39"}
      scenarios: {}
      YAML
  end

  it "gates no CPU column where the GC marked in parallel - the ledger still gated" do
    parallel = SIG.copy_with(markers: "parallel")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], parallel)
    cpu = verdicts.find! { |v| v.counter == "cpu.instructions" }
    cpu.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    cpu.reason.not_nil!.should contain("GC markers not single")
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    # budgets taken with parallel markers never gate the CPU columns either, whatever the run's
    budgets(sig: parallel).check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.ungated?.should be_true
    # the same run with a single marker on both sides: gated (9999 is OVER 4000 +- 40)
    budgets.check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.over?.should be_true
  end

  it "derives the GC markers in the measuring process from libgc's own count - and the results' markers sign the run" do
    CrymbleUI::Scorecard.markers_for(0_u64).should eq("single") # no helper marker: the frame thread marks alone
    CrymbleUI::Scorecard.markers_for(15_u64).should eq("parallel")
    CrymbleUI::Scorecard.gc_markers.should eq(CrymbleUI::Scorecard.markers_for(GC.prof_stats.markers_m1))
    CrymbleUI::Scorecard.gc_markers.should eq("single") if ENV["GC_MARKERS"]? == "1"                       # what tools/scorecard.sh sets
    CrymbleUI::Scorecard::Signature.current.markers.should eq("parallel")                                  # the checking process never declares it
    CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}).markers.should eq("parallel") # unprobed
    single = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}, seed: "fixed", markers: "single")
    parallel = single.copy_with(markers: "parallel")
    CrymbleUI::Scorecard.markers_of([single, single]).should eq("single")
    CrymbleUI::Scorecard.markers_of([single, parallel]).should eq("parallel") # one process in parallel: the run is
    CrymbleUI::Scorecard.markers_of([] of CrymbleUI::Scorecard::Result).should eq("parallel")
    sig = SIG.copy_with(markers: CrymbleUI::Scorecard.markers_of([single]))
    sig.to_s.should contain("GC markers single")
    runs = [[CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4000_i64})]] * 10
    CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase(runs, sig, from: "spec")).signature.markers.should eq("single")
    # budgets written before the markers were signed parse as parallel: they gate no CPU column
    CrymbleUI::Scorecard::Budgets.parse(<<-YAML).signature.markers.should eq("parallel")
      signature: {compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed"}
      scenarios: {}
      YAML
  end

  it "gates no CPU column where the runtime's monitor thread ran - the ledger still gated" do
    on = SIG.copy_with(monitor: "on")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], on)
    cpu = verdicts.find! { |v| v.counter == "cpu.instructions" }
    cpu.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    cpu.reason.not_nil!.should contain("runtime monitor not off")
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    # budgets taken with the monitor running never gate the CPU columns either, whatever the run's
    budgets(sig: on).check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.ungated?.should be_true
    # the same run with the monitor off on both sides: gated (9999 is OVER 4000 +- 40)
    budgets.check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.over?.should be_true
  end

  # The runtime's monitor thread (SYSMON: Crystal's execution-context Monitor, a 10 ms tick) allocates on every tick,
  # so another thread's allocations, in step with wall time, reshape the free lists the frame thread refills from. The
  # measuring process says whether it ran: "off" only when none of its threads is named SYSMON
  it "derives the runtime monitor in the measuring process from its own threads - and the results' monitor signs the run" do
    dir = File.tempname("scorecard_monitor_spec")
    {"1" => "scorecard\n", "2" => "SYSMON\n", "3" => "crymbleui-gui\n"}.each do |task, comm|
      Dir.mkdir_p(File.join(dir, task))
      File.write(File.join(dir, task, "comm"), comm)
    end
    CrymbleUI::Scorecard.runtime_monitor(dir).should eq("on")
    File.delete(File.join(dir, "2", "comm"))
    Dir.delete(File.join(dir, "2"))
    CrymbleUI::Scorecard.runtime_monitor(dir).should eq("off")                   # no thread named SYSMON
    CrymbleUI::Scorecard.runtime_monitor(File.join(dir, "none")).should eq("on") # threads not readable: never off
    {% if flag?(:linux) %}
      CrymbleUI::Scorecard.runtime_monitor.should eq("on") # a spec process: its runtime started the monitor
    {% end %}
    CrymbleUI::Scorecard::Signature.current.monitor.should eq("on")                                  # the checking process never declares it
    CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}).monitor.should eq("on") # unprobed
    off = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}, seed: "fixed", markers: "single",
      monitor: "off")
    on = off.copy_with(monitor: "on")
    CrymbleUI::Scorecard.monitor_of([off, off]).should eq("off")
    CrymbleUI::Scorecard.monitor_of([off, on]).should eq("on") # one process with the monitor: the run has it
    CrymbleUI::Scorecard.monitor_of([] of CrymbleUI::Scorecard::Result).should eq("on")
    sig = SIG.copy_with(monitor: CrymbleUI::Scorecard.monitor_of([off]))
    sig.to_s.should contain("runtime monitor off")
    runs = [[CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4000_i64})]] * 10
    CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase(runs, sig, from: "spec")).signature.monitor.should eq("off")
    # budgets written before the monitor was signed parse as on: they gate no CPU column
    CrymbleUI::Scorecard::Budgets.parse(<<-YAML).signature.monitor.should eq("on")
      signature: {compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed", markers: "single"}
      scenarios: {}
      YAML

  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "gates no CPU column where the measuring processes ran in another process environment - the ledger still gated" do
    other = SIG.copy_with(environment: "0123456789abcdef")
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 9999_i64})
    verdicts = budgets.check([result], other)
    cpu = verdicts.find! { |v| v.counter == "cpu.instructions" }
    cpu.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    cpu.reason.not_nil!.should contain("process environment differs")
    verdicts.find! { |v| v.counter == "ledger.draw_calls" }.state.should eq(CrymbleUI::Scorecard::State::Over)
    budgets(sig: other).check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.ungated?.should be_true
    # a run whose processes differed ("varied"), one never probed (""), one where the probe cannot read ("unknown"):
    # none gates, even against budgets that say the same
    ["varied", "", "unknown"].each do |e|
      same = SIG.copy_with(environment: e)
      budgets(sig: same).check([result], same).find! { |v| v.counter == "cpu.instructions" }.state.ungated?.should be_true
    end
    # the same environment on both sides: gated (9999 is OVER 4000 +- 40)
    budgets.check([result], SIG).find! { |v| v.counter == "cpu.instructions" }.state.over?.should be_true
  end

  # What the kernel and the loader hand a process moves its instructions: every getenv scans the whole environment (the
  # library reads diagnostic flags on its paths), the working directory is read at start (its length moved column_drag
  # +35 K), the stack's soft limit places every mapping (ASLR off), the stdio kinds and the open descriptors pick the
  # runtime's paths. So the measuring process hashes all of it; any difference is another environment.
  it "hashes a process environment from argv, envp, the executed path, the working directory, the stdio kinds, the open descriptors and the layout: any difference differs" do
    argv = ["temp/scorecard/m/scorecard", "measure", "-"]
    envp = ["GC_MARKERS=1", "LD_PRELOAD=temp/scorecard/m/fixed_seed.so"]
    execfn = "temp/scorecard/m/scorecard"
    stdio = ["File", "Pipe", "File"]
    layout = [0x7fffffffe2a8_u64, 0x40000_u64, 8388608_u64] # the stack position, the personality, the stack limit
    cwd = "/"
    fds = [0, 1, 2, 3, 8, 9]
    hash = ->(a : Array(String), e : Array(String), x : String, s : Array(String), l : Array(UInt64)) do
      CrymbleUI::Scorecard.environment_hash(a, e, x, cwd, s, fds, l)
    end
    base = hash.call(argv, envp, execfn, stdio, layout)
    base.should match(/\A[0-9a-f]{16}\z/)
    hash.call(argv.dup, envp.dup, execfn, stdio.dup, layout.dup).should eq(base)                                  # the same inputs: the same environment
    CrymbleUI::Scorecard.environment_hash(argv, envp, execfn, "/home/ki", stdio, fds, layout).should_not eq(base) # another cwd
    CrymbleUI::Scorecard.environment_hash(argv, envp, execfn, cwd, stdio, fds + [10], layout).should_not eq(base) # one fd more
    others = [
      hash.call(argv, envp + ["JUNK=x"], execfn, stdio, layout),                                             # one variable more
      hash.call(argv, envp.reverse, execfn, stdio, layout),                                                  # another order
      hash.call(argv, ["GC_MARKERS=1L", "D_PRELOAD=temp/scorecard/m/fixed_seed.so"], execfn, stdio, layout), # a boundary moved
      hash.call(["temp/scorecard/m/scorecardX"] + argv[1..], envp, execfn, stdio, layout),                   # another argv[0]
      hash.call(argv, envp, "/abs/temp/scorecard/m/scorecard", stdio, layout),                               # another executed path
      hash.call(argv, envp, execfn, ["CharacterDevice", "Pipe", "File"], layout),                            # stdin a terminal
      hash.call(argv, envp, execfn, stdio, [layout[0] + 16] + layout[1..]),                                  # the stack moved
      hash.call(argv, envp, execfn, stdio, layout[0..1] + [16777216_u64]),                                   # another stack limit
    ]
    others.each { |o| o.should_not eq(base) }
    others.uniq.size.should eq(others.size)
  end

  it "probes the process environment in the measuring process - and the results' environment signs the run" do
    probed = CrymbleUI::Scorecard.process_environment
    {% if flag?(:linux) %}
      probed.should match(/\A[0-9a-f]{16}\z/)
      CrymbleUI::Scorecard.process_environment.should eq(probed) # stable within a process
    {% else %}
      probed.should eq("unknown")
    {% end %}
    CrymbleUI::Scorecard::Signature.current.environment.should eq("")                                  # the checking process never declares it
    CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}).environment.should eq("") # unprobed
    a = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64}, environment: ENVIRONMENT)
    b = a.copy_with(environment: "0123456789abcdef")
    CrymbleUI::Scorecard.environment_of([a, a]).should eq(ENVIRONMENT)
    CrymbleUI::Scorecard.environment_of([a, b]).should eq("varied") # processes in different environments: no one run
    CrymbleUI::Scorecard.environment_of([a, a.copy_with(environment: "")]).should eq("varied")
    CrymbleUI::Scorecard.environment_of([] of CrymbleUI::Scorecard::Result).should eq("varied")
    SIG.to_s.should contain("process environment #{ENVIRONMENT}")
    runs = [[CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4000_i64})]] * 10
    CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase(runs, SIG, from: "spec")).signature.environment.should eq(ENVIRONMENT)
    # budgets written before the environment was signed parse as "": they gate no CPU column
    CrymbleUI::Scorecard::Budgets.parse(<<-YAML).signature.environment.should eq("")
      signature: {compiler: "1.22.1", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed", markers: "single", monitor: "off"}
      scenarios: {}
      YAML
  end

  # THE ENVIRONMENT, NEVER THE BINARY: the probe hashes what the kernel and the loader hand the process, and nothing
  # that follows the executable itself - else every changed build would read "another process environment" and gate
  # no CPU column and no ceiling until its rebase. Under valgrind the loader's base (AT_BASE) lies right after the
  # executable's image (valgrind places the interpreter in the first hole after it): a build one page longer moved it,
  # and with it the hash. Measured (2026-11-05, the scorecard's fixed environment, all 14 scenarios under callgrind):
  # one runner with a read-only page added to its image, once right past its end and once 300 pages further - the
  # loader a page apart (in the gap, the far one) - counted every counter the same; against the unchanged runner, the
  # loader at the same address, its instructions differed - the image's contents move the count, the loader's position
  # does not. So two builds in one environment probe one environment, and the changed one is judged: its exact budgets
  # and its ceilings.
  {% if flag?(:linux) && flag?(:x86_64) %}
    it "probes one environment for two different builds in the same environment - natively and under callgrind - so a changed build is gated, its ceilings too" do
      if ENV["SCORECARD_ENVIRONMENT_CHILD"]?
        STDOUT.puts "ENVIRONMENT #{CrymbleUI::Scorecard.process_environment}"
        next
      end
      valgrind = Process.find_executable("valgrind")
      pending!("no valgrind here") unless valgrind
      dir = File.tempname("scorecard_environment_spec").tap { |d| Dir.mkdir_p(d) }
      begin
        built = CrymbleUI::Testing.own_executable
        longer = File.join(dir, "longer")
        grown_image(built, longer)
        bin = File.join(dir, "bin") # one path for both builds: argv and the executed path the same
        setarch = Process.find_executable("setarch")
        pending!("no setarch here") unless setarch # ASLR on would move the stack, and the hash, between the two runs
        probe = ->(image : String, callgrind : Bool) do
          FileUtils.cp(image, "#{bin}.new") # renamed into place: a file a process still maps cannot be written
          File.chmod("#{bin}.new", 0o755)
          File.rename("#{bin}.new", bin)
          args = [bin, "-e", "probes one environment for two different builds"]
          args = [valgrind, "-q", "--tool=callgrind", "--aspace-minaddr=0x200000000", "--callgrind-out-file=/dev/null"] + args if callgrind
          args = [setarch, "-R"] + args # ASLR off, as the scorecard measures
          captured = IO::Memory.new
          status = Process.run(args.first, args[1..], env: {"SCORECARD_ENVIRONMENT_CHILD" => "1", "SPEC_SPLIT" => nil} of String => String?,
            chdir: dir, output: captured, error: captured)
          captured.to_s.lines.find(&.starts_with?("ENVIRONMENT ")).try(&.lchop("ENVIRONMENT ").strip) ||
          fail "the child probed nothing (#{args.join(' ')}: #{status}):\n#{captured}"
        end
        before = after = ""
        {false, true}.each do |callgrind|
          before, after = probe.call(built, callgrind), probe.call(longer, callgrind)
          before.should match(/\A[0-9a-f]{16}\z/)
          after.should eq(before), "callgrind #{callgrind}: the build one page longer probed another environment"
        end
        # so the longer build's run (under callgrind, the last pair) is judged against the budgets of the first: its
        # exact budget and its ceiling
        sig = SIG.copy_with(environment: before)
        budgets = CrymbleUI::Scorecard::Budgets.parse(<<-YAML)
          signature: {compiler: "#{sig.compiler}", release: #{sig.release}, cpu: "#{sig.cpu}", glibc: "#{sig.glibc}", library: "", seed: "fixed", markers: "single", monitor: "off", environment: "#{before}", clock: "fixed", counter: "#{COUNTER}", libraries: "#{LIBRARIES}"}
          ceilings:
            instructions_per_ms: 1000
            from: "spec"
            scenarios:
              toy: {target: "interactive frame", ms: 2, per: "frame", source: "spec"}
          scenarios:
            toy:
              cpu.instructions: {budget: 4000, tolerance: 0, from: "spec"}
          YAML
        changed = CrymbleUI::Scorecard::Result.new("toy", {"cpu.instructions" => 9999_i64, "renderer.layer.frames" => 2_i64}, environment: after)
        run = sig.copy_with(environment: CrymbleUI::Scorecard.environment_of([changed]))
        budgets.check([changed], run).find! { |v| v.counter == "cpu.instructions" }.state.should eq(CrymbleUI::Scorecard::State::Over)
        budgets.check_ceilings([changed], run).find! { |v| v.counter == CrymbleUI::Scorecard::CEILING_COUNTER }.state.should eq(CrymbleUI::Scorecard::State::Over)
      ensure
        FileUtils.rm_rf(dir)
      end
    end
  {% end %}

  it "derives each scenario's cross-binary noise from default vs no-op builds: 2 x the largest no-op deviation" do
    run = ->(instructions : Int32, bytes : Int32) do
      [CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => instructions.to_i64,
                                                "cpu.gc_bytes" => bytes.to_i64}, seed: "fixed")]
    end
    defaults = [run.call(4000, 256), run.call(4011, 256), run.call(4001, 256)] # median 4001 (mean 4004), 256
    noops = [run.call(4011, 300), run.call(3989, 250)]                         # deviations +10 / -12, +44 / -6
    noise = CrymbleUI::Scorecard.cross_binary(defaults, noops)
    noise[{"toy", "cpu.instructions"}].should eq(24) # the largest deviation is a negative one: its size counts
    noise[{"toy", "cpu.gc_bytes"}].should eq(88)
    noise[{"toy", "ledger.draw_calls"}].should eq(0) # the ledger does not move with the binary
  end

  it "counts a non-target as moved only beyond its budget's tolerance plus its cross-binary noise, either way" do
    noise = { {"toy", "cpu.instructions"} => 20_i64, {"toy", "ledger.draw_calls"} => 0_i64 }
    toy = ->(draws : Int32, instructions : Int32) do
      CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => draws.to_i64, "cpu.instructions" => instructions.to_i64})
    end
    family = ["ledger.draw_calls", "cpu.instructions"] # a plant whose family holds both counters
    moved = ->(result : CrymbleUI::Scorecard::Result) do
      CrymbleUI::Scorecard.moved(budgets.check([result], SIG), noise, family).map(&.counter)
    end
    # budgets: 4000 +- 40; noise 20 -> moved only past 4060 / below 3940
    moved.call(toy.call(40, 4055)).should be_empty
    moved.call(toy.call(40, 4060)).should be_empty # exactly tolerance plus noise: not moved
    moved.call(toy.call(40, 4061)).should eq(["cpu.instructions"])
    moved.call(toy.call(40, 3941)).should be_empty # UNDER within the noise
    moved.call(toy.call(40, 3940)).should be_empty
    moved.call(toy.call(40, 3939)).should eq(["cpu.instructions"]) # UNDER beyond it
    moved.call(toy.call(41, 4000)).should eq(["ledger.draw_calls"])
    invalid = CrymbleUI::Scorecard::Result.new("toy", {} of String => Int64, invalid: "did not act")
    CrymbleUI::Scorecard.moved(budgets.check([invalid], SIG), noise, family).size.should eq(1) # INVALID always moved
    missing = CrymbleUI::Scorecard.moved(budgets.check(([] of CrymbleUI::Scorecard::Result), SIG), noise, family)
    missing.map(&.state).should eq([CrymbleUI::Scorecard::State::Missing]) # MISSING always moved
  end

  # A plant's non-targets are judged by the plant's own family: what the plant's code costs in another column of a
  # scenario it does not target (the damage plant's walk of the tree: instructions) is that code, not the scenario's
  it "judges a non-target only by the plant's family counters: a move in another counter is the plant's own cost" do
    noise = { {"toy", "cpu.instructions"} => 20_i64, {"toy", "ledger.draw_calls"} => 0_i64 }
    toy = ->(draws : Int32, instructions : Int32) do
      CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => draws.to_i64, "cpu.instructions" => instructions.to_i64})
    end
    moved = ->(result : CrymbleUI::Scorecard::Result, family : Array(String)) do
      CrymbleUI::Scorecard.moved(budgets.check([result], SIG), noise, family).map(&.counter)
    end
    draws_only = ["ledger.draw_calls"]
    moved.call(toy.call(40, 9000), draws_only).should be_empty                  # instructions far OVER, not the family's: not judged
    moved.call(toy.call(40, 1000), draws_only).should be_empty                  # nor far UNDER
    moved.call(toy.call(41, 9000), draws_only).should eq(["ledger.draw_calls"]) # the family's counter still is
    moved.call(toy.call(39, 4000), draws_only).should eq(["ledger.draw_calls"])
    moved.call(toy.call(41, 9000), ["cpu.instructions"]).should eq(["cpu.instructions"])
    moved.call(toy.call(41, 9000), [] of String).should be_empty # a family of none judges no counter
    # INVALID and MISSING are a scenario's own, whatever the family
    invalid = CrymbleUI::Scorecard::Result.new("toy", {} of String => Int64, invalid: "did not act")
    CrymbleUI::Scorecard.moved(budgets.check([invalid], SIG), noise, draws_only).size.should eq(1)
    missing = CrymbleUI::Scorecard.moved(budgets.check(([] of CrymbleUI::Scorecard::Result), SIG), noise, draws_only)
    missing.map(&.state).should eq([CrymbleUI::Scorecard::State::Missing])
    # a budgeted counter outside the family not read at all: MISSING, whatever the family
    no_draws = CrymbleUI::Scorecard::Result.new("toy", {"cpu.instructions" => 4000_i64})
    CrymbleUI::Scorecard.moved(budgets.check([no_draws], SIG), noise, ["cpu.instructions"]).map(&.state)
      .should eq([CrymbleUI::Scorecard::State::Missing])
  end

  it "fails on an INVALID scenario, whatever its numbers" do
    result = CrymbleUI::Scorecard::Result.new("toy", {} of String => Int64, invalid: "post-condition failed in block 2")
    verdicts = budgets.check([result], SIG)
    verdicts.any?(&.state.invalid?).should be_true
    CrymbleUI::Scorecard.failed?(verdicts).should be_true
  end

  it "writes a markdown row per counter: value, budget, delta, state" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64, "cpu.instructions" => 4000_i64}, steps: 4)
    md = CrymbleUI::Scorecard.markdown(budgets.check([result], SIG), SIG, [result])
    md.should contain("| toy | ledger.draw_calls | 41 | 10.25 | - | 40 | +1 | OVER |") # per cycle, step (4), frame (none)
    md.should contain("| toy | cpu.instructions | 4000 | 1000 | - | 4000 | 0 | ok |")
    md.should contain("1.22.1")
  end

  it "shows an arm's values per cycle beside the default's, never gated" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4000_i64}, steps: 4)
    arm = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 90_i64, "cpu.instructions" => 7000_i64}, steps: 4)
    md = CrymbleUI::Scorecard.markdown(budgets.check([result], SIG), SIG, [result], {"full" => [arm]})
    md.should contain("| full |")
    md.should contain("| toy | ledger.draw_calls | 40 | 10 | - | 40 | 0 | ok | 90 |")
  end

  it "fails when a budgeted scenario or counter has no result - nothing missing passes silently" do
    missing_scenario = budgets.check(Array(CrymbleUI::Scorecard::Result).new, SIG)
    missing_scenario.any?(&.state.missing?).should be_true
    CrymbleUI::Scorecard.failed?(missing_scenario).should be_true
    missing_counter = budgets.check([CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64})], SIG)
    missing_counter.find! { |v| v.counter == "cpu.instructions" }.state.should eq(CrymbleUI::Scorecard::State::Missing)
  end

  it "does not call a scenario INVALID for a CPU counter the source cannot read (no perf_event: --no-cpu)" do
    source = FakeSource.new
    no_cpu = NoCpuSource.new(source)
    result = CrymbleUI::Scorecard.measure(toy(source), no_cpu, blocks: 3)
    result.invalid.should be_nil
    result.per_cycle.has_key?("cpu.instructions").should be_false
  end

  # a group that got no counters (pinned events before it leave it too few) is "not counted": no hardware count holds
  it "says the hardware is not counted when its group got no counters" do
    pending!("no perf_event here (perf_event_paranoid > 2)") unless CrymbleUI::Testing::PerfCounters.available?
    hardware = ""
    CrymbleUI.on_gui_thread do
      with_competitors(16, pinned: true) do # more than any PMU has
        live = CrymbleUI::Scorecard::LiveSource.new
        live.read(Slice(Int64).new(live.names.size, 0_i64), CrymbleUI::Scorecard::Edge::Opens)
        hardware = live.hardware
        live.close
      end
    end
    hardware.should eq("not counted")
  end

  it "reads the live counters: the ledger, the renderer's counters by name, the GC's bytes" do
    CrymbleUI.on_gui_thread do
      live = CrymbleUI::Scorecard::LiveSource.new
      table = Slice(Int64).new(live.names.size, 0_i64)
      live.read(table, CrymbleUI::Scorecard::Edge::Opens)
      values = live.names.each_with_index.to_h { |name, i| {name, table[i]} }
      values.size.should eq(live.names.size) # every name once
      hardware = live.hardware
      live.close
      values.has_key?("ledger.draw_calls").should be_true
      values.keys.any?(&.starts_with?("renderer.widget.")).should be_true
      values.keys.any?(&.starts_with?("renderer.layer.")).should be_true
      values["cpu.gc_bytes"].should be > 0
      values.keys.none?(&.includes?("last_")).should be_true
      values.has_key?("renderer.layer.frames").should be_true
      values.has_key?("renderer.layer.frame_failures_noted").should be_true # gated at 0 in every scenario
      # natively: no callgrind, so no gated instruction count; the hardware's beside where perf_event and this vendor's
      # far-transfer event are here
      values.has_key?("cpu.instructions").should be_false unless CrymbleUI::Testing::Callgrind.running?
      live.counter.should eq("none") unless CrymbleUI::Testing::Callgrind.running?
      # (by what opened here: a VM's PMU may refuse the raw far-transfer event)
      values.has_key?("cpu.hw_instructions").should eq(hardware.in?({"counted", "not counted"}))
      values.has_key?("cpu.cycles").should eq(hardware != "none")
    end
  end

  # A FRAME THAT SWALLOWS AN EXCEPTION IS SEEN: every budget holds renderer.layer.frame_failures_noted at 0, so a
  # scenario whose frames start raising - and recover, as production does - fails the gate instead of passing on.
  it "reads a frame's swallowed exception (renderer.layer.frame_failures_noted)" do
    app = ScorecardSwallowApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(200, 100)
    renderer.settle_rendering(app)
    moved = nil.as(Int64?)
    CrymbleUI.on_gui_thread do
      live = CrymbleUI::Scorecard::LiveSource.new
      at = live.names.index("renderer.layer.frame_failures_noted")
      table = Slice(Int64).new(live.names.size, 0_i64)
      live.read(table, CrymbleUI::Scorecard::Edge::Opens)
      before = at.try { |i| table[i] }
      app.bomb.armed = true
      app.bomb.mark_needs_render
      CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /scorecard bomb/) { renderer.render_frame(app) }
      live.read(table, CrymbleUI::Scorecard::Edge::Closes)
      moved = at.try { |i| before.try { |b| table[i] - b } }
      live.close
    end
    moved.should eq(1)
  end

  # THE MEASURED WINDOW HOLDS ONLY THE SCENARIO'S WORK: the reader's own - its counter names, its table, the values of
  # the deterministic counters - stays outside it. So a scenario that does nothing allocates nothing in its windows,
  # and costs no more instructions than the counter reads that bound them: a cycle has two windows (forth, back),
  # each the tail of one hardware read and the head of the next around a call into the step - what PerfCounters#measure
  # counts around an empty Proc's call. Each window may take at most twice that (the reader's stores of its few CPU
  # counters, the scenario's own dispatch), never the thousands a name or a Hash costs.
  it "measures a scenario that does nothing as nothing: 0 GC bytes, no instructions but the counter reads' own" do
    CrymbleUI.on_gui_thread do
      empty = CrymbleUI::Scorecard::Scenario.new("empty", steps: 1).tap do |s|
        s.forth { }
        s.back { }
        s.acted? { true }
        s.state { "at rest" }
      end
      live = CrymbleUI::Scorecard::LiveSource.new
      begin
        result = CrymbleUI::Scorecard.measure(empty, live, blocks: 3)
        hardware = live.hardware
      ensure
        live.close
      end
      result.invalid.should be_nil
      result.per_cycle["cpu.gc_bytes"].should eq(0)
      # the deterministic counters: nothing happened
      result.per_cycle.each { |counter, value| value.should eq(0), counter if CrymbleUI::Scorecard.exact?(counter) }
      next unless hardware == "counted" # no exact hardware count here (no perf_event, a VM's PMU): the bytes alone
      counters = CrymbleUI::Testing::PerfCounters.open
      step = -> { nil }
      reads = (1..5).min_of { counters.measure { step.call }.exact_instructions }
      counters.close
      reads.should be > 0
      instructions = result.per_cycle["cpu.hw_instructions"]
      (instructions <= 2 * 2 * reads).should be_true,
        "an empty cycle took #{instructions} instructions, its two windows' counter reads #{2 * reads}"
    end
  end

  # EXACT COUNTERS, TOLERANCE 0: the measuring process is closed and every budgeted counter exact (the ledger, the
  # renderer's, the GC bytes, callgrind's instructions), so one run determines each budget and the runs after it
  # confirm it - a counter that differs between them is refused (not closed, or not exact), never widened into a
  # tolerance. The hardware's counts are never budgeted.
  it "rebases from one run and the runs that confirm it: every budgeted counter as it read, tolerance 0; the hardware's counts never budgeted" do
    run = ->(i : Int32) do
      [CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4004_i64,
                                                "cpu.gc_bytes" => 256_i64, "cpu.cycles" => 12000_i64 + i,
                                                "cpu.hw_instructions" => 4010_i64 + i}),
       CrymbleUI::Scorecard::Result.new("big", {"cpu.instructions" => 900_000_i64, "cpu.gc_bytes" => 1024_i64})]
    end
    fresh = CrymbleUI::Scorecard::Budgets.parse(CrymbleUI::Scorecard.rebase([run.call(0), run.call(1)], SIG, from: "2 runs, spec"))
    fresh.budget("toy", "ledger.draw_calls").should eq({40_i64, 0_i64})
    fresh.budget("toy", "cpu.instructions").should eq({4004_i64, 0_i64})
    fresh.budget("big", "cpu.instructions").should eq({900_000_i64, 0_i64})
    fresh.budget("toy", "cpu.gc_bytes").should eq({256_i64, 0_i64})
    fresh.budget("big", "cpu.gc_bytes").should eq({1024_i64, 0_i64})
    fresh.budget("toy", "cpu.cycles").should be_nil          # never gated, never budgeted
    fresh.budget("toy", "cpu.hw_instructions").should be_nil # the hardware's: a local signal
    fresh.signature.counter.should eq(COUNTER)
    fresh.signature.libraries.should eq(LIBRARIES)
    CrymbleUI::Scorecard.rebase_diff(budgets, fresh).should contain("toy cpu.instructions 4000 -> 4004")
    # one run alone is no rebase: nothing confirms it
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /confirm/) { CrymbleUI::Scorecard.rebase([run.call(0)], SIG, from: "spec") }
    # a counter that differs between the runs is refused, named - the instructions, the GC bytes alike
    {"cpu.instructions" => 4005_i64, "cpu.gc_bytes" => 257_i64}.each do |counter, other|
      second = [run.call(1)[0].copy_with(per_cycle: run.call(1)[0].per_cycle.merge({counter => other})), run.call(1)[1]]
      expect_raises(CrymbleUI::Scorecard::RebaseRefused, /toy #{counter}: differs between runs/) do
        CrymbleUI::Scorecard.rebase([run.call(0), second], SIG, from: "spec")
      end
    end
    # a counter or a scenario missing from any run is unconfirmed there: refused - one of two, one of three alike
    gap = [CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64})]
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /toy cpu.instructions: read in 1 of 2 runs/) do
      CrymbleUI::Scorecard.rebase([gap, [run.call(0)[0]]], SIG, from: "spec")
    end
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /toy cpu.instructions: read in 2 of 3 runs/) do
      CrymbleUI::Scorecard.rebase([gap, [run.call(0)[0]], [run.call(1)[0]]], SIG, from: "spec")
    end
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /big: read in 2 of 3 runs/) do
      CrymbleUI::Scorecard.rebase([run.call(0), run.call(1), [run.call(1)[0]]], SIG, from: "spec")
    end
    # a rebase budgets the gated count: without a probed callgrind counter (a run without valgrind) it is refused -
    # budgets that could never gate a CPU column would leave every check green without one
    {SIG.copy_with(counter: "none"), SIG.copy_with(counter: "failed"), SIG.copy_with(libraries: "")}.each do |unprobed|
      expect_raises(CrymbleUI::Scorecard::RebaseRefused, /no probed callgrind/) do
        CrymbleUI::Scorecard.rebase([run.call(0), run.call(1)], unprobed, from: "spec")
      end
    end
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /big: read in 1 of 2 runs/) do
      CrymbleUI::Scorecard.rebase([run.call(0), [run.call(1)[0]]], SIG, from: "spec")
    end
    # runs that read different window libraries (or counters) from each other do not confirm each other
    listed = ->(libs : String) { [CrymbleUI::Scorecard::Result.new("toy", {"cpu.instructions" => 4004_i64}, counter: COUNTER, libraries: libs)] }
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /window libraries differ between runs/) do
      CrymbleUI::Scorecard.rebase([listed.call("libc.so.6 aa"), listed.call("libc.so.6 bb")], SIG, from: "spec")
    end
    # a run whose processes read different counters or ran different window libraries is no build to budget
    {SIG.copy_with(counter: "varied"), SIG.copy_with(libraries: "varied")}.each do |varied|
      expect_raises(CrymbleUI::Scorecard::RebaseRefused, /varied/) do
        CrymbleUI::Scorecard.rebase([run.call(0), run.call(1)], varied, from: "spec")
      end
    end
  end

  it "gates the instructions on any host CPU, but only on the budgets' callgrind, emulated CPU and window libraries" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4100_i64,
                                                      "cpu.gc_bytes" => 256_i64})
    held = CrymbleUI::Scorecard::Budgets.parse(<<-YAML)
      signature: {compiler: "#{SIG.compiler}", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed", markers: "single", monitor: "off", environment: "#{ENVIRONMENT}", clock: "fixed", counter: "#{COUNTER}", libraries: "#{LIBRARIES}"}
      scenarios:
        toy:
          cpu.instructions: {budget: 4000, tolerance: 0, from: "spec"}
          cpu.gc_bytes: {budget: 200, tolerance: 0, from: "spec"}
      YAML
    state = ->(sig : CrymbleUI::Scorecard::Signature, counter : String) do
      held.check([result], sig).find! { |v| v.counter == counter }.state
    end
    # another host CPU (a CI runner): still gated - callgrind's count does not depend on it
    state.call(SIG.copy_with(cpu: "AMD EPYC 7763 64-Core Processor"), "cpu.instructions").should eq(CrymbleUI::Scorecard::State::Over)
    # another valgrind, another emulated CPU, no callgrind: neither CPU column gated - the GC bytes are the callgrind
    # process's, its heap laid out by valgrind (Scorecard.merge)
    [SIG.copy_with(counter: "callgrind 3.23.0, cpuid 0123abcd"), SIG.copy_with(counter: "callgrind 3.22.0, cpuid 89abcdef"),
     SIG.copy_with(counter: "none"), SIG.copy_with(counter: "varied")].each do |other|
      state.call(other, "cpu.instructions").should eq(CrymbleUI::Scorecard::State::Ungated)
      state.call(other, "cpu.gc_bytes").should eq(CrymbleUI::Scorecard::State::Ungated)
    end
    # other window libraries: the instructions ungated, the GC bytes (the sizes asked of the GC) still gated
    [SIG.copy_with(libraries: "fedcba9876543210"), SIG.copy_with(libraries: "varied")].each do |other|
      state.call(other, "cpu.instructions").should eq(CrymbleUI::Scorecard::State::Ungated)
      state.call(other, "cpu.gc_bytes").should eq(CrymbleUI::Scorecard::State::Over)
    end
    # budgets taken without callgrind gate no instructions either
    held_none = CrymbleUI::Scorecard::Budgets.new(held.signature.copy_with(counter: "none"), held.entries)
    held_none.check([result], SIG.copy_with(counter: "none")).find! { |v| v.counter == "cpu.instructions" }.state
      .should eq(CrymbleUI::Scorecard::State::Ungated)
  end

  it "reports the hardware's instructions beside, never gated, budgeted or not" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.hw_instructions" => 9_i64})
    held = CrymbleUI::Scorecard::Budgets.parse(<<-YAML)
      signature: {compiler: "#{SIG.compiler}", release: true, cpu: "test cpu", glibc: "2.39", seed: "fixed", markers: "single", monitor: "off", environment: "#{ENVIRONMENT}", clock: "fixed", counter: "#{COUNTER}", libraries: "#{LIBRARIES}"}
      scenarios:
        toy:
          cpu.hw_instructions: {budget: 4000, tolerance: 0, from: "an old file"}
      YAML
    v = held.check([result], SIG).find! { |x| x.counter == "cpu.hw_instructions" }
    v.state.should eq(CrymbleUI::Scorecard::State::Ungated)
    v.reason.not_nil!.should contain("never gated")
  end

  # THE TWO MEASURING PROCESSES of a scenario: callgrind's (the gated counts) and the native one (the hardware's).
  # Both ran the same scenario in the same binary: the ledger and the renderer's counters must agree. The GC bytes need
  # not: the two heaps lie at other addresses (valgrind's from 8 GiB, natively above 2^46), and code that formats an
  # address (embrace's "shape_#{object_id}") asks for other sizes - each process's bytes are exact, the callgrind one's
  # are gated.
  it "merges a scenario's callgrind and native processes: the gated counts the callgrind one's, the hardware's beside; a ledger or renderer counter that differs INVALID" do
    gated = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4004_i64,
                                                     "cpu.gc_bytes" => 256_i64}, counter: COUNTER, libraries: LIBRARIES)
    native = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.hw_instructions" => 4010_i64,
                                                      "cpu.cycles" => 9000_i64, "cpu.gc_bytes" => 256_i64}, hardware: "counted")
    merged = CrymbleUI::Scorecard.merge([gated], [native]).first
    merged.invalid.should be_nil
    merged.per_cycle.should eq({"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4004_i64, "cpu.gc_bytes" => 256_i64,
                                "cpu.hw_instructions" => 4010_i64, "cpu.cycles" => 9000_i64})
    {merged.counter, merged.libraries, merged.hardware}.should eq({COUNTER, LIBRARIES, "counted"})
    # the ledger or a renderer counter differs: not one scenario twice
    {"ledger.draw_calls" => 41_i64, "renderer.layer.frames" => 3_i64}.each do |counter, other|
      off = native.copy_with(per_cycle: native.per_cycle.merge({counter => other}))
      CrymbleUI::Scorecard.merge([gated], [off]).first.invalid.not_nil!.should contain(counter)
    end
    # the GC bytes differ (addresses formatted): the callgrind process's kept
    bytes = CrymbleUI::Scorecard.merge([gated], [native.copy_with(per_cycle: native.per_cycle.merge({"cpu.gc_bytes" => 264_i64}))]).first
    {bytes.invalid, bytes.per_cycle["cpu.gc_bytes"]}.should eq({nil, 256_i64})
    # one INVALID: the scenario INVALID; no native process: the callgrind one's alone
    CrymbleUI::Scorecard.merge([gated], [native.copy_with(invalid: "the step did not act")]).first.invalid.not_nil!
      .should contain("the step did not act")
    CrymbleUI::Scorecard.merge([gated], [] of CrymbleUI::Scorecard::Result).first.should eq(gated)
  end

  it "probes its gated counter: a callgrind creator signs its version and the CPU this process sees, anything else none" do
    probe = CrymbleUI::Scorecard.counter_probe("callgrind 3.22.0")
    probe.should match(/\Acallgrind 3\.22\.0, cpuid [0-9a-f]{8}\z/)
    probe.should eq(CrymbleUI::Scorecard.counter_probe("callgrind 3.22.0")) # the same CPU, the same hash
    CrymbleUI::Scorecard.counter_probe("callgrind unknown").should_not eq(probe)
    CrymbleUI::Scorecard.counter_probe("").should eq("none")
    CrymbleUI::Scorecard.counter_probe("cachegrind 3.22.0").should eq("none")
  end

  {% if flag?(:linux) %}
    it "probes the libraries a window ran by name and build id: loaded ones only, the executable never" do
      ids = CrymbleUI::Scorecard.loaded_build_ids
      libc = ids.keys.find(&.starts_with?("libc.so")) || fail "no libc loaded: #{ids.keys}"
      ids[libc].should match(/\A([0-9a-f]+|none)\z/)
      one = CrymbleUI::Scorecard.window_libraries(Set{libc})
      one.should eq("#{libc} #{ids[libc]}") # the process's own list: name and build id
      CrymbleUI::Scorecard.window_libraries(Set{libc}).should eq(one)
      # the executable (as callgrind names the runner) is the measured code, no library; an object this process cannot
      # find is signed "unknown", never dropped
      CrymbleUI::Scorecard.window_libraries(Set{libc, "scorecard"}).should eq(one)
      CrymbleUI::Scorecard.window_libraries(Set{libc, "not-loaded.so"}).should eq("#{libc} #{ids[libc]};not-loaded.so unknown")
      # callgrind names an object by its real file (libsfml-graphics.so.3.0.0), the loader by the name it opened (the
      # soname link, libsfml-graphics.so.3.0): both find its build id
      # (any such pair this binary maps: libpcre2-8.so.0 -> .so.0.11.2 links every Crystal binary here)
      mapped = File.read("/proc/self/maps").lines.compact_map(&.split.last?).select(&.includes?(".so")).uniq
      pair = mapped.compact_map do |path|
        real = File.basename(path)
        stem = real.split(".so").first + ".so"
        soname = ids.keys.find { |k| k.starts_with?(stem) && k != real }
        soname ? {real, soname} : nil
      end.first?
      pending!("no library mapped through a soname link here") unless pair
      ids[pair[0]]?.should eq(ids[pair[1]])
      # a window that ran no library is probed all the same: "-", never "" (not probed)
      CrymbleUI::Scorecard.window_libraries(Set{"scorecard"}).should eq("-")
      if other = ids.keys.find { |k| k != libc }
        CrymbleUI::Scorecard.window_libraries(Set{libc, other}).should_not eq(one)
      end
    end
  {% end %}

  # The libraries differ by scenario (one window calls libm, another not): a process lists its own, the run is signed
  # by the hash of all of them together
  it "signs a run's window libraries by the union of its processes' lists: any scenario's library counts, the order not" do
    r = ->(name : String, libs : String) { CrymbleUI::Scorecard::Result.new(name, {} of String => Int64, libraries: libs) }
    run = [r.call("a", "libc.so.6 aa;libm.so.6 bb"), r.call("b", "libc.so.6 aa")]
    sig = CrymbleUI::Scorecard.libraries_of(run)
    sig.should match(/\A[0-9a-f]{16}\z/)
    CrymbleUI::Scorecard.libraries_of(run.reverse).should eq(sig)
    CrymbleUI::Scorecard.libraries_of([r.call("a", "libm.so.6 bb;libc.so.6 aa")]).should eq(sig)
    CrymbleUI::Scorecard.libraries_of([r.call("a", "libc.so.6 aa;libm.so.6 cc"), r.call("b", "libc.so.6 aa")]).should_not eq(sig)
    CrymbleUI::Scorecard.libraries_of([r.call("a", ""), r.call("b", "")]).should eq("")
    CrymbleUI::Scorecard.libraries_of([r.call("a", "libc.so.6 aa"), r.call("b", "")]).should eq("varied") # one not probed
    # a process whose window ran no library ("-") was probed: it adds nothing to the union
    CrymbleUI::Scorecard.libraries_of([r.call("a", "-"), r.call("b", "libc.so.6 aa")])
      .should eq(CrymbleUI::Scorecard.libraries_of([r.call("b", "libc.so.6 aa")]))
    CrymbleUI::Scorecard.libraries_of([r.call("a", "-")]).should match(/\A[0-9a-f]{16}\z/)
  end

  # A callgrind count that failed (a dump not read back) is no count: the scenario INVALID, never a partial number
  # ungated; a counter that is not a probed callgrind one reads no instructions
  it "signs a result with its counter: a failed callgrind count INVALID, no callgrind no instructions" do
    result = CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64, "cpu.instructions" => 4004_i64})
    ok = CrymbleUI::Scorecard.with_counter(result, COUNTER)
    {ok.counter, ok.invalid, ok.per_cycle["cpu.instructions"]?}.should eq({COUNTER, nil, 4004_i64})
    failed = CrymbleUI::Scorecard.with_counter(result, "failed")
    failed.invalid.not_nil!.should contain("callgrind")
    failed.counter.should eq("failed")
    # the cause before its symptom: a count failed from the start reads 0 in every window, so measure already called
    # the scenario INVALID for an expected counter reading 0 - the signature names the failed count first
    zero = result.copy_with(invalid: "the expected counter cpu.instructions reads 0 - the scenario measured nothing")
    CrymbleUI::Scorecard.with_counter(zero, "failed").invalid.not_nil!.should start_with("the callgrind count failed")
    CrymbleUI::Scorecard.with_counter(zero, "failed").invalid.not_nil!.should contain("reads 0")
    none = CrymbleUI::Scorecard.with_counter(result, "none")
    {none.invalid, none.per_cycle.has_key?("cpu.instructions")}.should eq({nil, false})
    # only a probed counter is one: "failed", "callgrind unknown", "varied" never gate, even against themselves
    CrymbleUI::Scorecard.counter?(COUNTER).should be_true
    {"failed", "none", "varied", "callgrind unknown", "callgrind 3.22.0", "callgrind 3.22.0, cpuid xyz"}.each do |c|
      CrymbleUI::Scorecard.counter?(c).should be_false
      SIG.copy_with(counter: c).mismatch(SIG.copy_with(counter: c), "cpu.instructions").should_not be_nil
    end
  end

  it "refuses to rebase while a scenario is INVALID or its ledger differs between runs" do
    invalid = [[CrymbleUI::Scorecard::Result.new("toy", {} of String => Int64, invalid: "post-condition")]]
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /INVALID/) { CrymbleUI::Scorecard.rebase(invalid, SIG, from: "spec") }
    drifting = [[CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 40_i64})],
                [CrymbleUI::Scorecard::Result.new("toy", {"ledger.draw_calls" => 41_i64})]]
    expect_raises(CrymbleUI::Scorecard::RebaseRefused, /ledger/) { CrymbleUI::Scorecard.rebase(drifting, SIG, from: "spec") }
  end
end
