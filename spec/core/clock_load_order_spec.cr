require "../spec_helper"

# A SPEC BUILD'S CLOCK IS HELD FROM ITS FIRST READ, whatever loads first. The fixture program reads the library clock
# before its spec_helper (and Spec, and every spec hook) loads - as a spec file that requires the library before its
# helper does; a suite file the compiler loads first is one. Its own process: in this binary another file loaded the
# helper long before this one.
describe "the library clock in a spec build" do
  it "is held at the spec epoch for a read before the spec_helper loads" do
    crystal = Process.find_executable("crystal") || fail "no crystal compiler on PATH"
    output = IO::Memory.new
    status = Process.run(crystal, ["run", File.expand_path("../fixtures/clock_load_order.cr", __DIR__)],
      output: output, error: output)
    status.success?.should be_true, output.to_s
  end
end
