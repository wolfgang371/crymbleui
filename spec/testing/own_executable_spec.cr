require "../spec_helper"
require "file_utils"
require "../../src/testing/own_executable"

# A SPEC CHILD RUNS THIS VERY PROCESS AGAIN, whatever became of the file it was started from. `crystal spec` on the snap
# writes every spec binary to one path and deletes it when its run ends, so another session's run deletes or replaces
# the file under a running spec; a child started by that path then does not start, or runs the other binary.
# The fixture (spec/fixtures/own_executable.cr), started from a copy of its own, changes that copy and then runs
# itself through CrymbleUI::Testing.own_executable: it must run its own code, every way a spec child is started.

private OWN_EXE_ON_LINUX = {{ flag?(:linux) }}
private OWN_EXE_DIR      = File.expand_path("../../temp/own_executable_spec_#{Process.pid}", __DIR__)

# The fixture, built once per spec process (the compiler on PATH, as the clock and x87 fixtures are)
private def own_exe_fixture : String
  built = File.join(OWN_EXE_DIR, "fixture")
  return built if File.exists?(built)
  crystal = Process.find_executable("crystal") || fail "no crystal compiler on PATH"
  Dir.mkdir_p(OWN_EXE_DIR)
  captured = IO::Memory.new
  status = Process.run(crystal, ["build", File.expand_path("../fixtures/own_executable.cr", __DIR__), "-o", built],
    output: captured, error: captured)
  fail "the fixture did not build (#{status}):\n#{captured}" unless status.success?
  built
end

# What a copy of the fixture printed: started from a path of its own (`under`: a wrapper the copy itself runs in),
# it `change`s that file `order` (before / between, see the fixture) and runs itself under `wrapper`
private def own_exe_run(change : String, order : String, wrapper = [] of String, under = [] of String) : String
  copy = File.join(OWN_EXE_DIR, "run_#{change}_#{order}_#{Random.rand(1 << 30)}")
  FileUtils.cp(own_exe_fixture, copy)
  File.chmod(copy, 0o755)
  begin
    argv = under + [copy, copy, change, order] + wrapper
    captured = IO::Memory.new
    Process.run(argv.first, argv[1..], output: captured, error: captured)
    captured.to_s
  ensure
    File.delete?(copy)
  end
end

private def own_exe_ran_itself(output : String) : Nil
  output.should contain("OWN IMAGE"), "the child did not run the fixture's own code:\n#{output}"
  output.should_not contain("REPLACED")
  output.should contain("EXIT 0")
end

private def own_exe_tool(name : String) : String
  Process.find_executable(name) || pending!("no #{name} here")
end

describe "CrymbleUI::Testing.own_executable" do
  before_each { pending!("Linux only: a running Windows exe cannot be deleted or replaced") unless OWN_EXE_ON_LINUX }
  after_all { FileUtils.rm_rf(OWN_EXE_DIR) }

  {"delete", "replace"}.each do |change|
    {"before", "between"}.each do |order|
      it "runs the process's own image after its file was #{change}d #{order} asking and running it" do
        own_exe_ran_itself(own_exe_run(change, order))
      end
    end
  end

  it "runs the process's own image under setarch -R (the scorecard's environment probe)" do
    setarch = own_exe_tool("setarch")
    {"delete", "replace"}.each { |change| own_exe_ran_itself(own_exe_run(change, "between", [setarch, "-R"])) }
  end

  it "runs the process's own image under valgrind's callgrind (the callgrind children)" do
    valgrind = own_exe_tool("valgrind")
    cg = [valgrind, "-q", "--tool=callgrind", "--callgrind-out-file=/dev/null"]
    {"delete", "replace"}.each { |change| own_exe_ran_itself(own_exe_run(change, "between", cg)) }
  end

  # a spec process that itself runs under valgrind: there /proc/<pid>/exe is valgrind's tool, not the program, and
  # valgrind opens /proc/self/exe by the program's name - gone once its file is
  it "runs the process's own image when the process itself runs under valgrind" do
    valgrind = own_exe_tool("valgrind")
    {"delete", "replace"}.each do |change|
      {"before", "between"}.each do |order|
        own_exe_ran_itself(own_exe_run(change, order, under: [valgrind, "-q", "--tool=none"]))
      end
    end
  end

  # every spawn of the own binary goes through the helper: spec code names its executable nowhere else (comment lines
  # aside). Spec code: spec/, src/testing/, tools/
  it "is the only place spec code names its own executable" do
    root = File.expand_path("../..", __DIR__)
    needles = {"executable" + "_path", "PROGRAM" + "_NAME", "/proc/self" + "/exe"}
    scanned = 0
    found = %w(spec src/testing tools).flat_map do |dir|
      src_glob(File.join(root, dir, "**", "*.{cr,sh}")).flat_map do |file|
        scanned += 1
        relative = tree_relative(Path[file], Path[root]) # "src/...", on Windows too
        next [] of String if relative == "src/testing/own_executable.cr"
        File.read_lines(file).each_with_index.compact_map do |line, i|
          "#{relative}:#{i + 1}" if !line.lstrip.starts_with?('#') && needles.any? { |n| line.includes?(n) }
        end.to_a
      end
    end
    scanned.should be > 500 # instrument: it read the tree (a pattern that matches nothing finds nothing)
    found.should be_empty
  end
end
