require "../spec_helper"
require "file_utils"

# THE SIZEOF-FOLD GUARD (src/platform/sizeof_fold_guard.cr): a compile error for every instance variable of ours that
# holds, by value, a module with a value includer or an abstract struct with a subclass - the types whose size the
# compiler may fix before the program is complete (crystal-lang/crystal PR #17609; Reference#dup then copied short).
# Two fixture programs, each built --no-codegen with the guard: the planted one must fail and name every reach; the
# controls must build.

private def sfg_build(fixture : String) : {Bool, String}
  crystal = Process.find_executable("crystal") || fail "no crystal compiler on PATH"
  guard = File.expand_path("../../src/platform/sizeof_fold_guard.cr", __DIR__)
  output = IO::Memory.new
  status = Process.run(crystal, ["build", "--no-codegen", guard, File.expand_path("../fixtures/#{fixture}", __DIR__)],
    output: output, error: output)
  {status.success?, output.to_s}
end

describe "the sizeof-fold guard" do
  it "fails the build of a program holding the pattern, naming every reach" do
    ok, output = sfg_build("sizeof_fold_planted.cr")
    ok.should be_false, "the planted program built: #{output}"
    output.should contain("SizeofFoldGuard")
    {"SfgGenericModule(T)#c", "SfgGenericModule(String)#c", "SfgUnion#u", "SfgTuples#t", "SfgTuples#nt", "SfgRange#r",
     "SfgStatic#sa", "SfgThroughModule#m", "SfgOfT(SfgPlain)#v", "SfgMethodless#x", "SfgPlain#m"}.each do |reach|
      output.should contain(reach)
    end
  end

  it "builds a program without it: a hazard behind a pointer or a slice, class includers, a reopened stdlib type" do
    ok, output = sfg_build("sizeof_fold_controls.cr")
    ok.should be_true, output
  end
end
