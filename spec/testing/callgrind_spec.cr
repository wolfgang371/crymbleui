require "../spec_helper"
require "../../src/testing/own_executable"
require "file_utils"
require "../../src/testing/callgrind"
require "../support/thread_move"

# THE GATED INSTRUCTION COUNT (CrymbleUI::Testing::Callgrind): callgrind's Ir, read by the measured process itself from
# its own dumps (a client request writes one, the process reads its `summary:` line). Natively the client requests are
# no-ops and there is no count; under callgrind the count is exact - the same work reads the same number every time,
# and a read never counts itself.

private def callgrind_dump(summary : Int64, objects : Array(String) = [] of String) : String
  String.build do |io|
    io << "# callgrind format\nversion: 1\ncreator: callgrind-3.22.0\npid: 42\ncmd:  /proc/self/fd/3/scorecard measure -\n"
    io << "part: 3\n\n\ndesc: I1 cache: \ndesc: Timerange: Basic block 1 - 2\ntrigger: Client Request\n\npositions: line\n"
    io << "events: Ir\nsummary: " << summary << "\n\n\n"
    objects.each_with_index { |o, i| io << "ob=(" << i + 1 << ") " << o << "\nfl=(1) ???\nfn=(1) f\n0 5\n" }
    io << "ob=(" << objects.size + 1 << ")\ncob=(9) ???\n\ntotals: " << summary << "\n"
  end
end

# The child of the example under callgrind: one loop five times, twice as long once, a read of nothing
private def callgrind_spec_child(dumps : String) : Nil
  counter = CrymbleUI::Testing::Callgrind::Counter.open(dumps) || raise "no callgrind counter in the child"
  work = ->(n : Int32) { s = 0_u64; n.times { |i| s = s &+ (i.to_u64 ^ (s >> 3)) }; s }
  work.call(10_000)
  # no collection inside (another thread's would run its suspend handler on this one), as in the runner's cycles
  GC.disable
  ones = (0...5).map { a = counter.read; work.call(10_000); counter.read - a }
  a = counter.read
  work.call(20_000)
  two = counter.read - a
  a = counter.read
  empty = counter.read - a
  GC.enable
  failure = counter.failure
  STDOUT.puts "COUNTED #{ones.join(",")} #{two} #{empty} #{counter.creator}#{" " + failure unless failure.empty?}"
end

# This spec binary run as the child of example `name` under callgrind as tools/scorecard.sh runs it (one dump per
# thread): its COUNTED line, its exit status and the dumps it left (file names, sorted)
private def callgrind_spec_run(valgrind : String, name : String) : {String, Process::Status, Array(String)}
  dir = File.tempname("callgrind_spec").tap { |d| Dir.mkdir_p(d) }
  begin
    captured = IO::Memory.new
    dumps = File.join(dir, "callgrind.out")
    env = {"CALLGRIND_SPEC_CHILD" => dumps, "SPEC_SPLIT" => nil} of String => String?
    status = Process.run(valgrind, ["-q", "--tool=callgrind", "--separate-threads=yes", "--callgrind-out-file=#{dumps}", CrymbleUI::Testing.own_executable,
                                    "-e", name], env: env, output: captured, error: captured)
    line = captured.to_s.lines.find(&.starts_with?("COUNTED ")) || fail "the child counted nothing:\n#{captured}"
    {line, status, Dir.children(dir).sort}
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe CrymbleUI::Testing::Callgrind do
  it "reads a dump's summary, its creator and the objects it names" do
    dump = callgrind_dump(153119, ["/usr/lib/x86_64-linux-gnu/libc.so.6", "/home/x/m/fixed_clock.so"])
    CrymbleUI::Testing::Callgrind.summary_of(dump.to_slice).should eq(153119)
    CrymbleUI::Testing::Callgrind.summary_of("events: Ir\ntotals: 5\n".to_slice).should be_nil
    # instrumentation never raises: a number too long for Int64 is no summary, not an overflow
    CrymbleUI::Testing::Callgrind.summary_of("events: Ir\nsummary: 99999999999999999999999\n".to_slice).should be_nil
    CrymbleUI::Testing::Callgrind.creator_of(dump).should eq("callgrind 3.22.0")
    CrymbleUI::Testing::Callgrind.creator_of("events: Ir\n").should be_nil
    CrymbleUI::Testing::Callgrind.objects_of(dump).should eq(Set{"libc.so.6", "fixed_clock.so"}) # "???" is no object
  end

  it "is a no-op natively: not running under valgrind, a request answers its default, no counter opens" do
    next if CrymbleUI::Testing::Callgrind.running? # this spec process itself under valgrind: nothing native to show
    CrymbleUI::Testing::Callgrind.request(CrymbleUI::Testing::Callgrind::DUMP_STATS, default: 7_u64).should eq(7_u64)
    CrymbleUI::Testing::Callgrind::Counter.open(File.tempname("callgrind_spec")).should be_nil
  end

  # (the counter reads its dumps by POSIX calls; off Unix it never counts)
  {% if flag?(:unix) %}
  # The counter's bookkeeping, natively (its requests are no-ops there): it reads dumps written beforehand - <out>.<n>
  # or, per thread, <out>.<n>-<thread> (valgrind's thread number, %02d) - adds their summaries to 2^62, reads the
  # creator once, and fails for good on a dump it cannot read or on an ambiguous first one, saying which and why.
  it "adds up its dumps by number, either naming, and fails for good on a missing or an ambiguous dump" do
    CrymbleUI.on_gui_thread do
      dir = File.tempname("callgrind_spec").tap { |d| Dir.mkdir_p(d) }
      begin
        base = File.join(dir, "cg")
        offset = CrymbleUI::Testing::Callgrind::OFFSET
        # 12 dumps, unthreaded: n >= 10 named right
        (1..12).each { |n| File.write("#{base}.#{n}", callgrind_dump(n.to_i64 * 10)) }
        counter = CrymbleUI::Testing::Callgrind::Counter.new(base)
        totals = (1..12).map { counter.read }
        totals.last.should eq(offset + 780) # 10 + 20 + ... + 120
        totals.first.should eq(offset + 10)
        counter.creator.should eq("callgrind 3.22.0")
        counter.failed?.should be_false
        counter.read.should eq(-1) # dump 13 is not there: failed, and for good
        counter.failed?.should be_true
        counter.failure.should eq("dump 13 (#{base}.13) did not open: No such file or directory")
        File.write("#{base}.13", callgrind_dump(5))
        counter.read.should eq(-1)
        # per thread: <out>.<n>-<thread>, the thread that requested the dump (callgrind dumps the requesting one only) -
        # whichever it is: valgrind's first (the scorecard runner's main thread), another, one past 99
        {"01", "07", "100"}.each do |thread|
          threaded = File.join(dir, "th#{thread}")
          (1..2).each { |n| File.write("#{threaded}.#{n}-#{thread}", callgrind_dump(7)) }
          t = CrymbleUI::Testing::Callgrind::Counter.new(threaded)
          {t.read, t.read}.should eq({offset + 7, offset + 14})
          t.dump_file(2).should eq("#{threaded}.2-#{thread}")
        end
        # a later dump by another thread than the first's only: the counted thread's is missing - failed (no partial
        # count; the counter opens only on a fiber that cannot move, so no move of its own wrote it)
        moved = File.join(dir, "moved")
        File.write("#{moved}.1-01", callgrind_dump(7))
        File.write("#{moved}.2-03", callgrind_dump(7))
        m = CrymbleUI::Testing::Callgrind::Counter.new(moved)
        {m.read, m.read}.should eq({offset + 7, -1_i64})
        m.failure.should eq("dump 2 (#{moved}.2-01) did not open: No such file or directory")
        # dump 1 under both namings, or by two threads: which is this run's? failed
        both = File.join(dir, "both")
        File.write("#{both}.1", callgrind_dump(1))
        File.write("#{both}.1-01", callgrind_dump(1))
        b = CrymbleUI::Testing::Callgrind::Counter.new(both)
        b.read.should eq(-1)
        b.failure.should start_with("dump 1 is there under more than one name")
        two = File.join(dir, "two")
        File.write("#{two}.1-01", callgrind_dump(1))
        File.write("#{two}.1-02", callgrind_dump(1))
        CrymbleUI::Testing::Callgrind::Counter.new(two).read.should eq(-1)
        # under valgrind with dumps that cannot be read: a failed counter (it signs "failed"), never none
        opened = CrymbleUI::Testing::Callgrind::Counter.open(File.join(dir, "absent"), running: true).not_nil!
        opened.failed?.should be_true
      ensure
        FileUtils.rm_rf(dir)
      end
    end
  end

  # The counter reads the thread that opened it (the one its dump 1 names); a fiber the runtime may move to another
  # thread would end a window there - or leave and come back within one, the other thread's part reaching no dump this
  # process reads. So it refuses to open on such a fiber (a spec process's default context), saying why.
  it "refuses to open on a fiber the runtime may move to another thread, and a read by any fiber but its opener's" do
    in_a_context_of_its_own do
      expect_raises(Exception, /may move this fiber to another thread/) do
        CrymbleUI::Testing::Callgrind::Counter.open(File.tempname("callgrind_spec"), running: true)
      end
    end
    counter = nil
    CrymbleUI.on_gui_thread { counter = CrymbleUI::Testing::Callgrind::Counter.open(File.tempname("callgrind_spec"), running: true) }
    expect_raises(Exception, /read by another fiber or on another thread/) { counter.not_nil!.read }
  end
  {% end %}

  # A child of this spec binary, run under callgrind, opens the counter and measures one loop five times and the loop
  # twice as long once: the five read ONE value, the long one about twice it, and a read in between that does nothing
  # reads (almost) nothing - the reads do not count themselves.
  # The spec process has other threads (the runtime's monitor, waking on wall time): with --separate-threads=yes, as
  # tools/scorecard.sh runs callgrind, the counter reads the dumps of the thread that opened it - theirs never count.
  {% if flag?(:linux) && flag?(:x86_64) %}
    it "counts exactly under callgrind: the same work the same count, twice the work about twice, a read not itself" do
      if dumps = ENV["CALLGRIND_SPEC_CHILD"]?
        # on an Isolated context: pinned to its thread - the default context's monitor moves a fiber blocked in a
        # File open to another thread, and callgrind dumps the requesting thread only - which is not valgrind's first.
        # Unpinned, the counter refuses to open, every run
        named = dumps
        Fiber::ExecutionContext::Isolated.new("count") { callgrind_spec_child(named) }.wait
        next
      end
      valgrind = Process.find_executable("valgrind")
      pending!("no valgrind here") unless valgrind
      line, status, files = callgrind_spec_run(valgrind, "counts exactly under callgrind")
      # the counter's failure, said
      line.should_not contain("dump"), "#{line} - the dumps: #{files.join(" ")}"
      status.success?.should be_true
      ones, two, empty, creator = line.lchop("COUNTED ").split(' ', 4)
      values = ones.split(',').map(&.to_i64)
      values.uniq.size.should eq(1), "the same work, five counts: #{values}"
      values.first.should be > 10_000
      (1.8 * values.first < two.to_i64 < 2.2 * values.first).should be_true, "twice the work: #{values.first} -> #{two}"
      empty.to_i64.should be < 1000 # a read counts its return and its call only (178 in a debug build), never its dump or its parse
      creator.should start_with("callgrind ")
    end
  {% end %}
end
