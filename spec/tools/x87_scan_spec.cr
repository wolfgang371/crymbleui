require "spec"
require "file_utils"

# THE x87 TAIL-JUMP SCAN, driven the way its users run it: through the command-line wrapper.
#
# The defect it blocks: LLVM's x86 backend turns `tail call` into a jump when the caller returns only part of a
# large aggregate. The callee returns the rest of it on the x87 stack, which the caller never pops - every call
# leaks a slot, and a few calls later an unrelated x87 load reads NaN (spec/fixtures/x87_tailcall_repro.cr has the
# shape; spec/platform/x87_guard_spec.cr is the runtime net). The scan reads the post-optimisation LLVM IR of the
# SHIPPING build and flags every such tail call, so a binary with one cannot be published.
#
# The invocation contract (run from the project root, as `shards build` is):
#   bin/crymble-x87-scan [--min N] <binary> <its .ll>
#       0  clean, or not applicable (a target with no x87 stack: prints "not applicable for <triple>")
#       1  hits: each caller with such a tail call is named
#       2  blind: the .ll is missing, or not from the build that made the binary (newer than it, or older by more
#          than 10 minutes), or the module is below the sanity floor (functions and tail calls parsed must each
#          exceed 1000; `--min N` lowers it for small modules). The .ll checks come before the triple check.
#   bin/crymble-x87-scan --control <binary> <its .ll>
#       the positive control: 0 when the scan finds at least 1 hit, else 2 (it is blind). It needs no `--min`:
#       the repro it runs on is far below the floor.
#   bin/crymble-x87-scan --self-test
#       runs the checked-in fixtures under spec/fixtures/x87_scan/ against their expected outcomes: 0 when all hold.
#
# Each fixture is a small hand-reduced module, commented with what it is; its name says its outcome (hit_*,
# clean_*, not_applicable_*). Inside one, every caller the scan must name is called hit_* (or is the origin
# function of the real case) and every wrapper it must not name is called clean_*. Every hit fixture was checked
# against llc-18 -O1: it emits a tail jump into a callee that loads the x87 stack.

private X87_SCAN_ROOT       = File.expand_path("../..", __DIR__)
private X87_SCAN            = File.join(X87_SCAN_ROOT, "bin", "crymble-x87-scan")
private X87_SCAN_FIXTURES   = File.expand_path("../fixtures/x87_scan", __DIR__)
private X87_SCAN_ON_LINUX   = {{ flag?(:linux) }}
private X87_SCAN_ON_WINDOWS = {{ flag?(:win32) }}

private record X87ScanRun, code : Int32, output : String

# The Git Bash that runs the wrapper on Windows, or nil. A bare `bash` there may find the WSL launcher (System32's
# bash.exe, or the app alias under Microsoft\WindowsApps: "Windows Subsystem for Linux has no installed
# distributions"). Derived, not configured: the bash of the git on PATH - `git --exec-path` (`git_exec_path`) names
# <Git>/mingw64/libexec/git-core, and the nearest directory above it with bin\bash.exe is <Git>, whose bin\bash.exe is
# the one a GitHub runner's `shell: bash` runs; else the first bash.exe in `path_entries` outside `system_root` (the
# Windows directory) and outside a WindowsApps directory. `exists` answers whether a file is there.
private def x87_git_bash(path_entries : Array(String), git_exec_path : String?, system_root : String?,
                         exists : String -> Bool) : String?
  if exec_path = git_exec_path.try(&.strip).presence
    Path.windows(exec_path).parents.reverse_each do |dir|
      bash = dir.join("bin", "bash.exe").to_s.gsub('/', '\\')
      return bash if exists.call(bash)
    end
  end
  windows = system_root.try(&.strip.presence).try { |root| "#{Path.windows(root).to_posix.to_s.downcase.rstrip('/')}/" }
  path_entries.each do |entry|
    next unless entry = entry.strip.presence
    dir = Path.windows(entry)
    posix = "#{dir.to_posix.to_s.downcase.rstrip('/')}/"
    next if windows.try { |w| posix.starts_with?(w) } || posix.includes?("/windowsapps/")
    bash = dir.join("bash.exe").to_s.gsub('/', '\\')
    return bash if exists.call(bash)
  end
  nil
end

# The Git Bash of this machine (Windows), or a failure that says none was found - never a skip
private def x87_bash : String
  exec_path = begin
    printed = IO::Memory.new
    Process.run("git", ["--exec-path"], output: printed, error: Process::Redirect::Close).success? ? printed.to_s : nil
  rescue IO::Error # no git on PATH
    nil
  end
  path = ENV["PATH"]?.try(&.split(Process::PATH_DELIMITER)) || [] of String
  x87_git_bash(path, exec_path, ENV["SystemRoot"]?, ->(file : String) { File.file?(file) }) ||
    fail "no Git Bash to run #{X87_SCAN} under: no bin\\bash.exe above `git --exec-path` (#{exec_path.inspect}), and " \
         "no bash.exe on PATH outside the Windows directory (#{ENV["SystemRoot"]?.inspect}) and WindowsApps, whose " \
         "bash.exe is the WSL launcher. Install Git for Windows (its git on PATH)."
end

# Runs the wrapper with `args` from the project root: its exit code and its output (stdout and stderr together).
# Waited for to its end: no verdict on how long a run took (load moves that). On Windows the wrapper runs
# through Git Bash (x87_git_bash): CreateProcess cannot execute a `#!` script. `memory_kib` caps the address space of the run (Linux
# only, `ulimit -v`), so a scan that blows up fails fast instead of pressing the machine; the scanner must already
# be in the cache then, since the compiler does not build under such a cap.
private def x87_scan(args : Array(String), memory_kib : Int32? = nil) : X87ScanRun
  File.exists?(X87_SCAN) || fail "#{X87_SCAN} does not exist: the scanner's command-line wrapper is missing"
  captured = IO::Memory.new
  command, command_args =
    if memory_kib && X87_SCAN_ON_LINUX
      {"bash", ["-c", %(ulimit -v #{memory_kib} && exec "$0" "$@"), X87_SCAN, *args]}
    elsif X87_SCAN_ON_WINDOWS
      {x87_bash, [X87_SCAN, *args]}
    else
      {X87_SCAN, args}
    end
  status = Process.run(command, command_args, chdir: X87_SCAN_ROOT, output: captured, error: captured)
  X87ScanRun.new(status.exit_code? || -1, captured.to_s)
end

private def x87_scan_should_exit(run : X87ScanRun, code : Int32, args : Array(String))
  run.code.should eq(code), "crymble-x87-scan #{args.join(' ')}: exit #{run.code}, expected #{code}:\n#{run.output}"
end

# A temp dir for one example, removed after it.
private def x87_scan_dir(&)
  dir = File.join(Dir.tempdir, "crymble_x87_scan_#{Process.pid}_#{Random.rand(1_000_000)}")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

# A binary and its .ll, as a build leaves them: a dummy executable `<dir>/<fixture>` and a copy of the fixture as
# `<dir>/<fixture>.ll`, the .ll `ll_age` older than the binary (negative: newer). `ll: false` leaves the .ll out.
private def x87_scan_pair(dir : String, fixture : String, ll_age : Time::Span = 2.seconds, ll : Bool = true) : {String, String}
  binary = File.join(dir, fixture)
  ll_path = "#{binary}.ll"
  File.write(binary, "#!/bin/sh\nexit 0\n")
  File.chmod(binary, 0o755)
  built = Time.utc(2001, 1, 1) # well in the past, so no later write in the example can look newer
  File.touch(binary, built)
  if ll
    FileUtils.cp(File.join(X87_SCAN_FIXTURES, "#{fixture}.ll"), ll_path)
    File.touch(ll_path, built - ll_age)
  end
  {binary, ll_path}
end

# Scans IR given as text (an input the fixture dir cannot hold: its names carry only hit/clean/not-applicable
# outcomes for --self-test) as a freshly built pair `<dir>/<name>` + `<name>.ll`, with `options` before the paths.
private def x87_scan_text(name : String, ir : String, options : Array(String) = ["--min", "0"],
                          memory_kib : Int32? = nil) : X87ScanRun
  x87_scan_dir do |dir|
    binary = File.join(dir, name)
    ll = "#{binary}.ll"
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.write(ll, ir)
    built = Time.utc(2001, 1, 1)
    File.touch(binary, built)
    File.touch(ll, built - 2.seconds)
    x87_scan(options + [binary, ll], memory_kib)
  end
end

# Scans a fixture as a freshly built pair, with `options` before the paths.
private def x87_scan_fixture(fixture : String, options : Array(String) = ["--min", "0"]) : X87ScanRun
  x87_scan_dir do |dir|
    binary, ll = x87_scan_pair(dir, fixture)
    x87_scan(options + [binary, ll])
  end
end

# The callers each hit fixture must name. Every other caller in it is clean_* (or the callee itself).
private X87_SCAN_HITS = {
  "hit_direct"        => ["hit_direct"],
  "hit_conditional"   => ["hit_conditional"],
  "hit_indirect"      => ["hit_indirect"],
  "hit_viapass"       => ["hit_viapass"],
  "hit_half"          => ["hit_half"],
  "hit_dead_argument" => ["X87TailcallRepro::origin"],
  "hit_phi_ret"       => ["hit_phi_ret"],
  # reaches ret through a forwarding block (`br label %mid`, `mid:` only `br label %done`); llc-18 -O1: TAILCALL
  "hit_forwarding_block" => ["hit_forwarding_block"],
}

private X87_SCAN_CLEAN = %w[clean_same_type clean_scalar clean_two_doubles]

describe "crymble-x87-scan: a tail jump into an x87-returning function blocks the build" do
  describe "hits: exit 1, naming the caller" do
    X87_SCAN_HITS.each do |fixture, callers|
      it "#{fixture}: exit 1, names #{callers.join(", ")}" do
        args = ["--min", "0", "#{fixture} pair"]
        run = x87_scan_fixture(fixture)
        x87_scan_should_exit(run, 1, args)
        callers.each { |caller| run.output.should contain(caller) }
        run.output.should_not contain("clean_") # the same-type pass-through in hit_viapass is not a hit
      end
    end
  end

  describe "clean: exit 0" do
    X87_SCAN_CLEAN.each do |fixture|
      it "#{fixture}: exit 0, names nothing" do
        run = x87_scan_fixture(fixture)
        x87_scan_should_exit(run, 0, ["--min", "0", "#{fixture} pair"])
        run.output.should_not contain("clean_")
      end
    end

    it "an aarch64 module: not applicable, exit 0, though it has the hit shape" do
      run = x87_scan_fixture("not_applicable_aarch64")
      x87_scan_should_exit(run, 0, ["--min", "0", "not_applicable_aarch64 pair"])
      run.output.should contain("not applicable for aarch64-unknown-linux-gnu")
      run.output.should_not contain("hit_direct")
    end
  end

  describe "blind: exit 2" do
    it "a module below the sanity floor, without --min" do
      run = x87_scan_fixture("clean_same_type", [] of String)
      x87_scan_should_exit(run, 2, ["clean_same_type pair"])
    end

    it "--min sets the floor rather than switching it off: 3 functions are below --min 50" do
      run = x87_scan_fixture("clean_same_type", ["--min", "50"])
      x87_scan_should_exit(run, 2, ["--min", "50", "clean_same_type pair"])
    end

    it "a missing .ll" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "hit_direct", ll: false)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 2, args)
      end
    end

    it "a missing .ll is blind even when the binary's target would not apply" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "not_applicable_aarch64", ll: false)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 2, args)
      end
    end

    it "an .ll newer than its binary (a later build's)" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "hit_direct", ll_age: -1.second)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 2, args)
      end
    end

    it "an .ll older than its binary by more than 10 minutes (an earlier build's)" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "hit_direct", ll_age: 11.minutes)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 2, args)
      end
    end

    it "a stale .ll is blind before the triple is read (aarch64)" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "not_applicable_aarch64", ll_age: 11.minutes)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 2, args)
      end
    end
  end

  # What the scanner cannot read, it must not vouch for: an input it cannot judge is blind (exit 2), never clean
  # and never a crash (an unhandled exception exits 1, which reads as a hit). These inputs live here as text, not
  # in spec/fixtures/x87_scan/: --self-test reads a fixture's outcome from its name, and its names have no blind_*.
  describe "inputs the scanner cannot judge: exit 2, bounded" do
    # The callee is a typed-pointer `bitcast (...)` constant expression, as IR before opaque pointers wrote it:
    # the scanner finds no `@name(` callee token in it. A tail call it cannot parse must be counted and make the
    # verdict blind, even with --min 0 (the floor is not what is at stake).
    it "an unparsable tail call (a typed-pointer bitcast callee): exit 2, not clean" do
      ir = <<-IR
        target triple = "x86_64-unknown-linux-gnu"

        define internal fastcc { double, double, double, double } @callee4(double* %p) noinline {
          %a = load double, double* %p
          %r0 = insertvalue { double, double, double, double } undef, double %a, 0
          ret { double, double, double, double } %r0
        }

        define internal fastcc double @blind_bitcast(i8* %p) noinline {
          %r = tail call fastcc { double, double, double, double } bitcast ({ double, double, double, double } (double*)* @callee4 to { double, double, double, double } (i8*)*)(i8* %p)
          %x = extractvalue { double, double, double, double } %r, 0
          ret double %x
        }
        IR
      run = x87_scan_text("blind_bitcast", ir)
      x87_scan_should_exit(run, 2, ["--min", "0", "blind_bitcast pair"])
    end

    # An element count past Int32: the scanner must not crash on it (exit 1, read as a hit) nor count its leaves
    # one by one. A type it cannot size is blind.
    it "a struct holding [99999999999 x double]: exit 2, no exception, within 1 GiB" do
      x87_scan_fixture("clean_scalar") # builds the scanner into the cache first: the compiler needs more than the cap
      ir = <<-IR
        target triple = "x86_64-unknown-linux-gnu"

        %Huge = type { double, [99999999999 x double] }

        declare fastcc %Huge @callee(ptr)

        define internal fastcc double @blind_overflow(ptr %p) noinline {
          %r = tail call fastcc %Huge @callee(ptr %p)
          %x = extractvalue %Huge %r, 0
          ret double %x
        }
        IR
      run = x87_scan_text("blind_overflow", ir, memory_kib: 1 << 20)
      x87_scan_should_exit(run, 2, ["--min", "0", "blind_overflow pair"])
      run.output.should_not contain("Unhandled exception")
    end

    # 200 million bytes: no FP leaf at all, and an aggregate that large is returned through sret, so it is never a
    # hit. The FP leaves are counted arithmetically, not one array element per leaf (that took 6.4 GB and 25 s).
    # Pinned: exit 0 (clean: no FP scalar) or 2 (blind, should the scanner refuse types this large), never 1 and
    # never an out-of-memory death; within a 1 GiB address space.
    it "a candidate type with [200000000 x i8]: exit 0 or 2, within 1 GiB" do
      x87_scan_fixture("clean_scalar") # builds the scanner into the cache first: the compiler needs more than the cap
      ir = <<-IR
        target triple = "x86_64-unknown-linux-gnu"

        declare fastcc { i64, [200000000 x i8] } @callee(ptr)

        define internal fastcc i64 @clean_huge_bytes(ptr %p) noinline {
          %r = tail call fastcc { i64, [200000000 x i8] } @callee(ptr %p)
          %x = extractvalue { i64, [200000000 x i8] } %r, 0
          ret i64 %x
        }
        IR
      run = x87_scan_text("clean_huge_bytes", ir, memory_kib: 1 << 20)
      [0, 2].should contain(run.code), "crymble-x87-scan --min 0 clean_huge_bytes pair: exit #{run.code}, " \
                                       "expected 0 or 2:\n#{run.output}"
      run.output.should_not contain("Out of memory")
      run.output.should_not contain("Unhandled exception")
    end
  end

  describe "a pair from one build is scanned" do
    it "an .ll as old as its binary" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "hit_direct", ll_age: 0.seconds)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 1, args)
      end
    end

    it "an .ll 9 minutes older than its binary (a slow link)" do
      x87_scan_dir do |dir|
        binary, ll = x87_scan_pair(dir, "hit_direct", ll_age: 9.minutes)
        args = ["--min", "0", binary, ll]
        x87_scan_should_exit(x87_scan(args), 1, args)
      end
    end
  end

  describe "--control: the positive control" do
    it "a module with a hit: exit 0" do
      run = x87_scan_fixture("hit_direct", ["--control"])
      x87_scan_should_exit(run, 0, ["--control", "hit_direct pair"])
    end

    it "a clean module: exit 2 (the scan would be blind)" do
      run = x87_scan_fixture("clean_same_type", ["--control"])
      x87_scan_should_exit(run, 2, ["--control", "clean_same_type pair"])
    end
  end

  it "--self-test: the checked-in fixtures give their expected outcomes" do
    run = x87_scan(["--self-test"])
    x87_scan_should_exit(run, 0, ["--self-test"])
  end

  describe "the real compiler" do
    before_each { pending!("Linux only (the CI job is Linux)") unless X87_SCAN_ON_LINUX }

    it "the repro built --release is a hit; its debug build fails the control", tags: "slow" do
      crystal = Process.find_executable("crystal") || fail "no crystal compiler on PATH"
      source = x87_scan(["--control-source"]) # the repro, as a user of the wrapper finds it
      x87_scan_should_exit(source, 0, ["--control-source"])
      fixture = source.output.strip
      x87_scan_dir do |dir|
        {"release" => ["--release"], "debug" => [] of String}.each do |name, mode|
          build = ["build", *mode, "--no-debug", "--emit", "llvm-ir", fixture, "-o", name]
          captured = IO::Memory.new
          status = Process.run(crystal, build, chdir: dir, output: captured, error: captured)
          fail "crystal #{build.join(' ')} failed (#{status}):\n#{captured}" unless status.success?
        end
        release = {File.join(dir, "release"), File.join(dir, "release.ll")}
        debug = {File.join(dir, "debug"), File.join(dir, "debug.ll")}

        args = ["--min", "0", *release] # the repro is a small program: far below the floor
        run = x87_scan(args)
        x87_scan_should_exit(run, 1, args)
        run.output.should contain("X87TailcallRepro::origin")

        args = ["--control", *release]
        x87_scan_should_exit(x87_scan(args), 0, args)

        args = ["--control", *debug]
        x87_scan_should_exit(x87_scan(args), 2, args)
      end
    end

    # The library's own getters, each kept a function of its own (spec/fixtures/x87_scan_probe.cr says why an app's
    # scan cannot see them): a release build of the probe scans clean. The probe fails its own build when it takes no
    # getter or misses its named sample, and the sample's body must be in the IR, so an empty probe cannot pass.
    it "the library's scalar getters built --release, each standalone, scan clean", tags: "slow" do
      crystal = Process.find_executable("crystal") || fail "no crystal compiler on PATH"
      probe = File.expand_path("../fixtures/x87_scan_probe.cr", __DIR__)
      x87_scan_dir do |dir|
        build = ["build", "--release", "--no-debug", "--emit", "llvm-ir", probe, "-o", "probe"]
        captured = IO::Memory.new
        status = Process.run(crystal, build, chdir: dir, output: captured, error: captured)
        fail "crystal #{build.join(' ')} failed (#{status}):\n#{captured}" unless status.success?

        sample = File.read_lines(probe).find!(&.starts_with?("X87_SCAN_PROBE_SAMPLE")).split('"')[1]
        File.read(File.join(dir, "probe.ll")).should contain("\"*#{sample}:")

        # a small program (about 1600 functions): the floor is lowered, not off, so a shrunken probe still scans
        args = ["--min", "100", File.join(dir, "probe"), File.join(dir, "probe.ll")]
        x87_scan_should_exit(x87_scan(args), 0, args)
      end
    end
  end
end

# Windows-shaped inputs, so Linux runs the choice the Windows job makes
describe "the Git Bash the wrapper runs under on Windows" do
  runner_path = ["C:\\Windows\\system32", "C:\\Windows", "C:\\Program Files\\Git\\usr\\bin", "C:\\Program Files\\Git\\bin"]
  exists_in = ->(files : Array(String)) { ->(file : String) { files.includes?(file) } }

  it "is the bin\\bash.exe above the git on PATH (a GitHub runner: System32's bash.exe comes first on PATH)" do
    files = ["C:\\Windows\\system32\\bash.exe", "C:\\Program Files\\Git\\usr\\bin\\bash.exe", "C:\\Program Files\\Git\\bin\\bash.exe"]
    x87_git_bash(runner_path, "C:/Program Files/Git/mingw64/libexec/git-core\n", "C:\\Windows", exists_in.call(files))
      .should eq("C:\\Program Files\\Git\\bin\\bash.exe")
  end

  it "without a git, is the first bash.exe on PATH outside the Windows directory (any case) and WindowsApps" do
    path = ["C:\\WINDOWS\\System32", "C:\\Users\\u\\AppData\\Local\\Microsoft\\WindowsApps", "D:\\msys64\\usr\\bin\\"]
    files = ["C:\\WINDOWS\\System32\\bash.exe", "C:\\Users\\u\\AppData\\Local\\Microsoft\\WindowsApps\\bash.exe",
             "D:\\msys64\\usr\\bin\\bash.exe"]
    x87_git_bash(path, nil, "C:\\Windows", exists_in.call(files)).should eq("D:\\msys64\\usr\\bin\\bash.exe")
  end

  it "with a git that has no bash beside it, is the bash.exe on PATH" do
    path = ["C:\\Windows\\system32", "C:\\tools\\git\\cmd", "C:\\msys64\\usr\\bin"]
    files = ["C:\\Windows\\system32\\bash.exe", "C:\\msys64\\usr\\bin\\bash.exe"]
    x87_git_bash(path, "C:/tools/git/libexec/git-core", "C:\\Windows", exists_in.call(files)).should eq("C:\\msys64\\usr\\bin\\bash.exe")
  end

  it "is none when only the WSL launchers are there: the run fails, saying so" do
    path = ["C:\\Windows\\system32", "C:\\Users\\u\\AppData\\Local\\Microsoft\\WindowsApps"]
    files = ["C:\\Windows\\system32\\bash.exe", "C:\\Users\\u\\AppData\\Local\\Microsoft\\WindowsApps\\bash.exe"]
    x87_git_bash(path, nil, "C:\\Windows", exists_in.call(files)).should be_nil
    x87_git_bash([] of String, "", nil, exists_in.call([] of String)).should be_nil
  end
end
