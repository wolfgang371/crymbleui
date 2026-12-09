require "spec"
require "file_utils"
require "../../tools/spec_clock"

# THE SPEC CLOCK TRIPWIRE (tools/spec_clock.cr): no file `crystal spec` compiles reads the real clock where a verdict
# could depend on it, and what the check cannot judge it refuses. The fixtures plant one read per kind beside the twin
# a rule passes, and one refusal per shape it cannot read.

private def sc_findings(text : String) : Array(String)
  SpecClock.findings({"spec/planted_spec.cr" => text}).map(&.to_s)
end

# A macro tag built here, so this file's own text holds none
private def sc_tag(body : String) : String
  "{" + "{ #{body} }}"
end

private def sc_block(head : String, body : String) : String
  "{" + "% #{head} %}\n#{body}{" + "% end %}\n"
end

describe SpecClock do
  describe "a planted read" do
    {
      "an elapsed-time budget"    => %(it "is quick" do\n  t = Time.instant\n  work\n  (Time.instant - t).should be < 1.second\nend\n),
      "a sleep before a check"    => %(it "waits" do\n  sleep 0.1.seconds\n  done.should be_true\nend\n),
      "a deadline"                => %(it "is due" do\n  deadline = Time.monotonic + 1.second\n  x.should be_true\nend\n),
      "a wall-clock date"         => %(it "is today" do\n  Time.utc.year.should eq 2026\nend\n),
      "a local now"               => %(it "is now" do\n  Time.local.hour.should be >= 0\nend\n),
      "a wait with a timeout"     => %(it "ends" do\n  select\n  when done.receive\n  when timeout(5.seconds)\n    fail "slow"\n  end\nend\n),
      "an elapsed instant"        => %(it "took" do\n  start.elapsed.should be < 1.second\nend\n),
      "a measure"                 => %(it "measures" do\n  Time.measure { work }.should be < 1.second\nend\n),
      "the runtime's clock"       => %(it "reads" do\n  Crystal::System::Time.instant\nend\n),
      "an IO timeout"             => %(it "reads" do\n  io.read_timeout = 1.second\nend\n),
      "a read in a hook"          => "Spec" + %(.before_each { DEADLINE = Time.instant }\n), # built: no hook in this file's text
      "a recording hook"          => "Spec" + %(.around_each do |e|\n  t = Time.instant\n  e.run\n  STDERR.puts(Time.instant - t)\nend\n),
      "a thread's sleep"          => %(Thread.sleep(1.second)\n),
      "a touch that stamps now"   => %(File.touch(path)\n),
      "a timeout argument"        => %(Process.run("x", connect_timeout: 1.second)\n),
      "a select's timeout action" => %(Channel.select(done.receive_select_action, timeout_select_action(1.second))\n),
      "a proc pointer"            => %(now = ->Time.instant\n),
      "a pointer to sleep"        => %(nap = ->sleep(Time::Span)\n),
      "a call through a reader"   => %(t = Time.itself.instant\n),
      "a sleep defining a clock"  => %(def Time.instant : Time::Instant\n  sleep 1.second\n  Crystal::System::Time.instant\nend\n),
      "a spec setting the clock"  => %(CrymbleUI::Clock.set(t)\n),
      "a spec releasing it"       => %(CrymbleUI::Clock.reset\n),
      "the process's CPU times"   => %(Process.times.utime.should be < 1.0\n),
      "a benchmark"               => %(Benchmark.realtime { work }\n),
      "a touch through FileUtils" => %(FileUtils.touch(path)\n),
      "a bare clock released"     => %(class Foo\n  include CrymbleUI\n  def go\n    Clock.reset\n  end\nend\n),
      "the hook releasing the clock" => %(module CrymbleUI::Clock\n  Spec) + %(.after_each { CrymbleUI::Clock.reset }\nend\n),
    }.each do |what, text|
      it "is a violation: #{what}" do
        found = sc_findings(text)
        found.empty?.should be_false, found.inspect
      end
    end
  end

  describe "what a rule passes" do
    it "passes the library's clock and the time types" do
      sc_findings(%(it "is held" do\n  CrymbleUI::Clock.advance(1.second)\n  CrymbleUI::Clock.now.should eq(t)\nend\n) +
                  %(x : Time::Span = Time::Span.zero\ny = [] of Time::Instant\n)).should be_empty
    end

    it "passes a fixed date (a number literal first)" do
      sc_findings(%(File.touch(f, Time.utc(2001, 1, 1))\nx = Time.local(2026, 10, 10, 12, 0, 0)\n)).should be_empty
    end

    it "passes the real clock's own definition: its read of the clock beneath" do
      sc_findings(%(def Time.instant : Time::Instant\n  Crystal::System::Time.instant + STALL\nend\n)).should be_empty
    end

    it "passes a read of the library clock under any name: a namespace, an alias, an include, its epoch" do
      sc_findings(%(alias UI = CrymbleUI\nUI::Clock.now\nmodule Foo\n  include CrymbleUI\n  def go\n    Clock.advance(1.second)\n  end\nend\n) +
                  %(Foo::Clock.now\nx = CrymbleUI::Clock::SPEC_EPOCH + 1.second\n)).should be_empty
    end

    it "passes the words in comments and strings" do
      sc_findings(%(# sleep, Time.instant, timeout\nputs "elapsed: sleep"\n)).should be_empty
    end

    it "passes a C function that reads no clock" do
      sc_findings(%(LibC.close(fd)\nLibC.getuid\n)).should be_empty
    end

    it "passes a macro value it can read: a loop's literal, a flag, a literal word" do
      sc_findings(sc_block("for k in [:one, :two]", %(it "x" do\n  f(#{sc_tag("k")})\n  g.#{sc_tag("k.id")}\nend\n)) +
                  %(LINUX = #{sc_tag("flag?(:linux)")}\nx = #{sc_tag(%("rows".id))}\n)).should be_empty
    end
  end

  describe "what it cannot judge" do
    it "refuses a time word in a macro body the reader passes over" do
      found = sc_findings(sc_block("begin", "  x = Time.instant\n"))
      found.any?(&.includes?("cannot judge")).should be_true, found.inspect
    end

    {
      "a macro definition"                          => %(macro now\n  Time.instant\nend\n),
      "a macro-named call"                          => "x = Time.#{sc_tag(":instant.id")}\n",
      "a call on a macro value"                     => "x = #{sc_tag(%("Time".id))}.instant\n",
      "a name the macro builds"                     => "#{sc_tag(%(("sl" + "eep").id))}(1.second)\n",
      "a callee the macro names"                    => "x.#{sc_tag("NAME.id")}\n",
      "an alias of a clock"                         => %(alias T = Time\nT.instant\n),
      "a name bound to a clock"                     => %(T = Time\n),
      "a clock in parentheses"                      => %(x = (Time).instant\n),
      "a clock as an argument"                      => %(f(Time)\n),
      "a clock assigned if unset"                   => %(t ||= Time\n),
      "a clock in a multi-assign"                   => %(a, b = Time, 1\n),
      "a clock in a literal"                        => %([Time].first.instant\n),
      "a def returning a clock"                     => %(def clock\n  Time\nend\n),
      "a clock as a type"                           => %(def f(t : Time) : Nil\nend\n),
      "the library clock as a value"                => %(c = CrymbleUI::Clock\nc.set(t)\n),
      "another call on the library clock"           => %(CrymbleUI::Clock.wall\n),
      "a definition added to the library clock"     => %(module CrymbleUI\n  module Clock\n    def self.wall : Time::Instant\n      Time.instant\n    end\n  end\nend\n),
      "the library clock's now redefined"           => %(module CrymbleUI::Clock\n  def self.now : Time::Instant\n    Crystal::System::Time.instant\n  end\nend\n),
      "the library clock's state written"           => %(module CrymbleUI::Clock\n  @@fixed = nil\nend\n),
      "the library clock's state written in place"  => %(module CrymbleUI::Clock\n  @@fixed ||= x\nend\n),
      "a read in the library clock not its epoch"   => %(module CrymbleUI::Clock\n  puts Time.instant\nend\n),
      "the library clock held at a read"            => %(module CrymbleUI::Clock\n  set(Time.instant)\nend\n),
      "a C clock (POSIX)"                           => %(LibC.clock_gettime(LibC::CLOCK_MONOTONIC, out ts)\n),
      "a C clock (Windows)"                         => %(LibC.QueryPerformanceCounter(out ticks)\n),
      "a C sleep (Windows)"                         => %(LibC.Sleep(10)\n),
      "a C library of its own"                      => %(lib LibTick\n  fun clock_gettime(id : Int32, ts : Void*) : Int32\nend\nLibTick.clock_gettime(1, nil)\n),
      "a require in a block the reader passes over" => sc_block("begin", %(  require "./clocked"\n)),
    }.each do |what, text|
      it "refuses #{what}" do
        found = sc_findings(text)
        found.empty?.should be_false, found.inspect
      end
    end

    # THE OWNER RULE: the library clock is any Path whose last name is Clock; only its own definition (src/core/clock.cr,
    # which the walk does not read) changes it - spec code reads it (now) and moves it (advance), nothing else
    hook = "Spec" + ".after_each" # built: no hook in this file's text
    {
      "a reopen of the library clock"           => %(module CrymbleUI\n  module Clock\n  end\nend\n),
      "the spec clock defined in a reopen"      => %(module CrymbleUI::Clock\n  EPOCH = Time.instant\n  set(EPOCH)\n  #{hook} { CrymbleUI::Clock.set(EPOCH) }\nend\n),
      "a release through self"                  => %(module CrymbleUI::Clock\n  self.reset\nend\n),
      "a release through self in a hook"        => %(module CrymbleUI::Clock\n  #{hook} { self.reset }\nend\n),
      "its state written by a multi-assign"     => %(module CrymbleUI::Clock\n  @@fixed, x = nil, 1\nend\n),
      "its state written by a class setter"     => %(module CrymbleUI::Clock\n  class_setter fixed : Time::Instant?\n  self.fixed = nil\nend\n),
      "a second epoch held"                     => %(module CrymbleUI::Clock\n  MINE = Time.instant\n  set(MINE)\nend\n),
      "an epoch read as a value"                => %(module CrymbleUI::Clock\n  LATER = Time.instant\n  x = LATER - SPEC_EPOCH\nend\n),
      "a hold at another constant"              => %(module CrymbleUI::Clock\n  set(Foo::BAR)\nend\n),
      "a release through an aliased namespace"  => %(alias UI = CrymbleUI\nUI::Clock.reset\n),
      "a release through an including module"   => %(module Foo\n  include CrymbleUI\nend\nFoo::Clock.reset\n),
      "a hold through an including module"      => %(module Foo\n  include CrymbleUI\n  def go\n    Clock.set(T)\n  end\nend\n),
      "a release by proc pointer"               => %(f = ->UI::Clock.reset\n),
    }.each do |what, text|
      it "refuses or flags #{what}" do
        found = sc_findings(text)
        found.empty?.should be_false, found.inspect
      end
    end

    it "refuses a require it cannot resolve, and expands a glob" do
      dir = File.tempname("spec_clock")
      Dir.mkdir_p("#{dir}/spec/support")
      File.write("#{dir}/spec/a_spec.cr", %(require "./support/*"\nrequire "./gone"\n))
      File.write("#{dir}/spec/support/clocked.cr", %(sleep 1.second\n))
      found = SpecClock.findings_in(dir).map(&.to_s)
      found.should contain(%(spec/a_spec.cr:2: cannot judge: require "./gone" names no file))
      found.any?(&.starts_with?("spec/support/clocked.cr:1: ")).should be_true, found.inspect
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "refuses a file it cannot read" do
      sc_findings(%(it "x" do\n  {) + "% if flag?(:a) %}\n").any?(&.includes?("cannot judge")).should be_true
    end
  end

  describe "which files it reads" do
    # spec code: every spec, the testing library (src/testing - other suites' specs compile it too, so all of it), and
    # every other file a spec requires that is not production code; the library and its apps read their clocks behind
    # one a spec holds or hands in
    it "reads the testing library whole and the tools a spec requires, not the library or an app" do
      dir = File.tempname("spec_clock")
      {"spec/a_spec.cr"            => %(require "../tools/helper"\nrequire "../src/widget"\nrequire "../examples/app"\n),
       "tools/helper.cr"           => %(sleep 1.second\n),
       "tools/runner.cr"           => %(sleep 1.second\n), # a program of its own: no spec requires it
       "src/testing/harness.cr"    => %(T0 = Time.instant\n),
       "src/testing/deep/probe.cr" => %(require "../../core/clocked"\nx = Time.monotonic\n),
       "src/core/clocked.cr"       => %(x = Time.instant\n),
       "src/widget.cr"             => %(x = Time.instant\n),
       "examples/app.cr"           => %(x = Time.local\n)}.each do |path, text|
        Dir.mkdir_p(File.dirname("#{dir}/#{path}"))
        File.write("#{dir}/#{path}", text)
      end
      found = SpecClock.findings_in(dir).map(&.file).uniq.sort
      found.should eq(["src/testing/deep/probe.cr", "src/testing/harness.cr", "tools/helper.cr"])
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end

  describe "what a program compiles of a repository" do
    # an app tells its spec-only files by it: reached from its specs, not from its targets
    it "follows relative requires through the repository, globs too, and leaves the shards' own out" do
      dir = File.tempname("spec_clock")
      {"spec/a_spec.cr"     => %(require "../src/x"\nrequire "../lib/dep/src/dep"\n),
       "src/x.cr"           => %(require "./parts/*"\nrequire "dep"\n),
       "src/parts/y.cr"     => %(x = 1\n),
       "src/unrequired.cr"  => %(x = 2\n),
       "lib/dep/src/dep.cr" => %(require "./more"\n),
       "lib/dep/src/more.cr" => %(x = 3\n)}.each do |path, text|
        Dir.mkdir_p(File.dirname("#{dir}/#{path}"))
        File.write("#{dir}/#{path}", text)
      end
      SpecClock.reached(dir, ["#{dir}/spec/a_spec.cr"]).to_a.sort.should eq(["spec/a_spec.cr", "src/parts/y.cr", "src/x.cr"])
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end

  describe "this repository" do
    it "reads every file crystal spec compiles that is spec code, the testing library whole" do
      root = File.expand_path("../..", __DIR__)
      compiled, unresolved = SpecClock.compiled(root)
      unresolved.should be_empty
      compiled.has_key?("spec/tools/spec_clock_spec.cr").should be_true
      compiled.has_key?("spec/spec_helper.cr").should be_true
      compiled.has_key?("src/testing/stalled_clock.cr").should be_true
      compiled.has_key?("src/testing/scorecard.cr").should be_true
      compiled.has_key?("src/testing/scorecard_monitor_off.cr").should be_true # no spec requires it: read all the same
      compiled.has_key?("tools/scorecard/scenarios.cr").should be_true         # a tool a spec requires
      compiled.has_key?("tools/scorecard/scorecard.cr").should be_false        # the runner: a program of its own
      compiled.keys.none?(&.starts_with?("spec/autotest/")).should be_true     # programs of their own
      compiled.keys.none? { |f| f.starts_with?("src/") && !f.starts_with?("src/testing/") }.should be_true
    end

    it "has no spec code that reads the real clock for its verdict" do
      SpecClock.findings_in(File.expand_path("../..", __DIR__)).map(&.to_s).should eq([] of String)
    end
  end
end
