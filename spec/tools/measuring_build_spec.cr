require "spec"
require "file_utils"

# WHAT ONLY A MEASURING BUILD READS IS COMPILED ONLY INTO ONE (CrymbleUI::Measuring): the GPU ledger's bookkeeping and
# the scorecard's layer-turn counts cost a production draw nothing - a production build has none of it, by
# construction. A measuring build is one that compiles the measuring backend (Testing::TestRenderBackend: every spec
# build, the scorecard runner, the parity programs); nothing else - a -Dverify_bounds debug build of an app included -
# is one. Three programs are built and run: each reports whether a Measuring.only block ran in it.

private MEASURING_ROOT = File.expand_path("../..", __DIR__)

private def measuring_report(requires : String, flags : Array(String)) : String
  dir = File.join(MEASURING_ROOT, "temp", "measuring-build-#{Process.pid}")
  Dir.mkdir_p(dir)
  main = File.join(dir, "main.cr")
  File.write(main, <<-CR)
    require "../../src/crymble-ui"
    #{requires}

    def measured? : Bool
      CrymbleUI::Measuring.only { return true }
      false
    end

    puts measured? ? "measuring" : "production"
    CR
  output = IO::Memory.new
  status = Process.run("crystal", ["build", *flags, main, "-o", File.join(dir, "bin")], chdir: MEASURING_ROOT,
    output: output, error: output)
  raise "build failed: #{output}" unless status.success?
  run = IO::Memory.new
  Process.run(File.join(dir, "bin"), output: run, error: Process::Redirect::Inherit)
  run.to_s.strip
ensure
  dir.try { |d| FileUtils.rm_rf(d) }
end

describe "CrymbleUI::Measuring", tags: "slow" do
  it "compiles its blocks into no production build, a -Dverify_bounds one included" do
    measuring_report("", [] of String).should eq("production")
    measuring_report("", ["-Dverify_bounds"]).should eq("production")
  end

  it "compiles them into a build with the measuring backend" do
    measuring_report(%(require "../../src/testing/test_render_backend"), [] of String).should eq("measuring")
  end
end
