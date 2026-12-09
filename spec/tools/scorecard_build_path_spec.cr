require "spec"
require "file_utils"

# THE SCORECARD'S BUILD IS THE SAME FROM ANY CHECKOUT (tools/scorecard/build.sh). The compiler writes every source
# file's path into the binary - a checked cast's failure message names file:line:col, the debug info every file - and
# it expands each one, a relative main file and CRYSTAL_PATH's relative `lib` alike. A checkout at another path
# then built other bytes (.rodata of another length), and the gated instruction count followed them: a worktree read
# 13 cpu.instructions OVER/UNDER at the same commit (2026-11-07). Here one program - a checked cast in a required
# file and a library under lib/ - is built from two directories whose paths differ in length: the binaries must be
# byte-identical and name neither directory.

private BUILD_PATH_ROOT = File.expand_path("../..", __DIR__)

private def build_path_program(dir : String) : Nil
  Dir.mkdir_p(File.join(dir, "src"))
  Dir.mkdir_p(File.join(dir, "lib", "dep"))
  File.write(File.join(dir, "lib", "dep", "dep.cr"), "def dep_cast(x : String | Int32) : String\n  x.as(String)\nend\n")
  File.write(File.join(dir, "src", "own.cr"), "def own_cast(x : String | Int32) : String\n  x.as(String)\nend\n")
  File.write(File.join(dir, "main.cr"), %(require "./src/own"\nrequire "dep/dep"\nputs own_cast(ARGV.size > 9 ? 1 : "a") + dep_cast(ARGV.size > 9 ? 2 : "b")\n))
end

describe "tools/scorecard/build.sh", tags: "slow" do
  it "builds the same bytes from checkouts at two paths, naming neither" do
    base = File.join(Dir.tempdir, "scorecard-build-path-#{Process.pid}")
    short = File.join(base, "a")
    long = File.join(base, "a-checkout-at-a-much-longer-path")
    begin
      [short, long].each do |dir|
        build_path_program(dir)
        status = Process.run(File.join(BUILD_PATH_ROOT, "tools/scorecard/build.sh"), ["main.cr", "bin"],
          chdir: dir, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit)
        status.success?.should be_true
      end
      a = File.read(File.join(short, "bin"))
      b = File.read(File.join(long, "bin"))
      a.includes?(base).should be_false
      b.includes?(base).should be_false
      (a == b).should be_true
    ensure
      FileUtils.rm_rf(base)
    end
  end
end
