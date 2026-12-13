require "spec"
require "file_utils"

# THE SCORECARD'S BUILD LOG (tools/scorecard.sh, build_failed): a failed build is reported with its log, and the log
# says why it failed even where the compiler wrote nothing to it. On 2026-12-13 the gate's scorecard step reported
# "BUILD FAILED (default): temp/scorecard/build_default.log" with that file empty: the compiler, a snap, was started
# from a process under the snap's AppArmor profile, which replaced the inherited log file with /dev/null, and it ended
# with exit 1 and no word. A log that says nothing hides even that much; the exit status is known, so it is written.
# Run here on a fixture root (tools/scorecard.sh --root) whose `crystal` is a stub: no compile.
{% if flag?(:linux) %}
private SCORECARD_LOG_ROOT    = File.expand_path("../..", __DIR__)
private SCORECARD_LOG_SCRATCH = File.join(SCORECARD_LOG_ROOT, "temp", "scorecard-build-log-spec", Process.pid.to_s)

# A fixture root for tools/scorecard.sh --root whose `crystal` runs `body`; tools/scorecard.sh's exit, its stderr and
# the default build's log
private def scorecard_log_run(body : String) : {Int32, String, String}
  root = File.join(SCORECARD_LOG_SCRATCH, Random.rand(1_000_000_000).to_s)
  FileUtils.mkdir_p(File.join(root, "stubbin"))
  # the libraries' directories setup.sh names (the scorecard refuses without them; no build here reads them)
  File.write(File.join(root, "setup.sh"), "export SFML3=#{root}/none CSFML3=#{root}/none\n")
  stub = File.join(root, "stubbin", "crystal")
  File.write(stub, "#!/usr/bin/env bash\n#{body}\n")
  File.chmod(stub, 0o755)
  error = IO::Memory.new
  env = {"PATH" => "#{root}/stubbin:#{ENV["PATH"]}"}
  status = Process.run("bash", [File.join(SCORECARD_LOG_ROOT, "tools", "scorecard.sh"), "--root", root, "--no-cpu"],
    env: env, output: Process::Redirect::Close, error: error)
  log = File.join(root, "temp", "scorecard", "build_default.log")
  {status.exit_code? || -1, error.to_s, File.exists?(log) ? File.read(log) : "(no log)"}
end

describe "tools/scorecard.sh build log" do
  after_all { FileUtils.rm_rf(SCORECARD_LOG_SCRATCH) }

  it "writes the build's exit status into its log when the compiler failed without a word" do
    code, error, log = scorecard_log_run("exit 1")
    code.should eq(2)
    error.should contain("BUILD FAILED (default)")
    log.should_not eq("")
    log.should contain("exit 1")
    error.should contain("exit 1") # the report's tail of the log says it too
  end

  it "keeps the compiler's own words in the log of a failed build" do
    code, error, log = scorecard_log_run("echo 'Error: the planted failure' >&2; exit 1")
    code.should eq(2)
    log.should contain("Error: the planted failure")
    error.should contain("Error: the planted failure")
  end
end
{% end %}
