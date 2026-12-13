require "spec"
require "yaml"
require "file_utils"

# THE GATE TOOL (tools/gate_plan.cr, `tools/gate-plan.sh`; docs/plans/gate_plan.md, phase 1): every gate step's
# command comes from .github/workflows/ci.yml and from nowhere else. The tool reads the steps through CiCoverage's step
# view (the one reader of ci.yml), lists them, prints the exact command lines (dry run) and runs them one after another
# behind the memory wrapper of their class, recording what each cost. tools/cv-coherency.sh and tools/export-spec.sh
# read their command through it. The controls (the plan's 3.6, R1-R3):
# - R1 the step view of ci.yml lists every Linux gate step with its command words; a step of an unknown shape refuses
#   (exit 3). Without: a new gate step taken for set-up and never run.
# - R2 run mode, on a fixture whose commands are stubs: ci.yml's order, the wrapper of each step's class, a red step's
#   exit code reported and the remaining steps still run, exit 1, the cost record. Without: a red step reported green,
#   or a whole-suite compile under the small wrapper.
# - R3 the cache-coherency list the tool hands to tools/cv-coherency.sh is ci.yml's, in its order and complete, and an
#   empty or missing list fails loudly instead of naming no file (= the whole suite: the gate of v1.13.1 ran it for
#   70 minutes); the two scripts hold no copy of a command or a list. Without: the v1.13.1 mistake class itself.
# - R4 the memory class is a step's measured cost, not its syntax: a step with no measured peak of its own runs
#   whole-suite, it moves to small only by a green record under the cap handed in, and the peak recorded is that
#   step's alone; a record line that cannot be read distrusts the whole record; a record of another compiler says so;
#   a second run at once is refused.
#   Without: the 158-file cache-coherency compile under the small cap, and a record that cannot correct it.
# - R6 the time limit: a step runs at most its ci.yml `timeout-minutes` (the step's, else its job's, else GitHub's
#   360), times the factor handed in; one that exceeds it is killed with its whole process tree, recorded as timed out
#   and the rest still run; a limit ci.yml does not name says it is GitHub's default. Without: a hung `shards install`
#   held the gate (and the machine's memory slot) 3.5 hours, and a step with no limit of its own goes unnoticed.
# - R7 the tool runs as a built program: tools/gate-plan.sh builds it and runs the program, and no script starts it
#   with `crystal run`; a failed build has an exit code of its own; run mode refuses exactly under a snap's AppArmor
#   profile and says what is the case. Without: every step under the snap's profile, its files replaced by /dev/null
#   (the 3.5-hour hang), and a build failure read as a red step.
# - R5 the local stand-ins and refusals: the scorecard step that replaces the Linux job's is red when the scorecard
#   fails; exactly the one declared replacement; job conditions and matrices refused. Without: a gate green on a
#   crashed scorecard, CI's showcase build never run locally.
# The tool runs steps with bash, as GitHub's Linux runner does: Linux only.
{% if flag?(:linux) %}
require "../../tools/gate_plan"

private GATE_PLAN_ROOT = File.expand_path("../..", __DIR__)
private GATE_PLAN_CI   = File.join(GATE_PLAN_ROOT, ".github", "workflows", "ci.yml")

# The cache-coherency step's id in the real ci.yml (job/step name), as tools/cv-coherency.sh names it
private GATE_PLAN_CV_STEP = "cache-validation/Cache-coherency gate (dual renderer)"

# A ci.yml of the real one's shape: set-up steps, a build, the whole suite, the scorecard (replaced locally by the
# by-hand job's callgrind run), a red and a green single file, the cache-coherency list in a job of its own, and a
# Windows job. Workflow, job and step `env:` each set a variable the stub compiler prints; one step names `shell: bash`.
private GATE_PLAN_FIXTURE_CI = <<-YAML
  env:
    WORKFLOW_VAR: w
  jobs:
    linux:
      runs-on: ubuntu-26.04
      env:
        JOB_VAR: j
      steps:
        - uses: actions/checkout@v4
        - name: Install libraries
          run: |
            sudo apt-get update
            sudo apt-get install -y --no-install-recommends lld \\
              libyaml-dev
        - name: shards install
          run: shards install
        - name: Build a demo
          run: |
            source setup.sh
            shards build demo
        - name: Specs
          run: |
            source setup.sh
            crystal spec -- --tag '~slow'
        - name: Scorecard
          run: tools/scorecard.sh --no-cpu
        - name: Red file
          env:
            STEP_VAR: s
          run: |
            source setup.sh
            crystal spec spec/red_spec.cr
        - name: Green file
          shell: bash
          run: crystal spec spec/green_spec.cr
    cv:
      runs-on: ubuntu-26.04
      steps:
        - uses: actions/checkout@v4
        - name: cv gate
          run: |
            source setup.sh
            crystal spec -Dcache_validation -Dverify_bounds \\
              spec/b_spec.cr \\
              spec/a_spec.cr
    scorecard-parity:
      if: github.event_name == 'workflow_dispatch'
      runs-on: ubuntu-26.04
      steps:
        - name: What this runner is
          run: nproc
        - name: Scorecard under callgrind
          run: |
            source setup.sh
            tools/scorecard.sh
    windows:
      runs-on: windows-latest
      steps:
        - name: Specs
          shell: bash
          run: crystal spec -- --tag '~slow'
  YAML

# This process's fixtures, removed after this file's examples (the describe's own after_all)
private GATE_PLAN_SCRATCH = File.join(GATE_PLAN_ROOT, "temp", "gate-plan-spec", Process.pid.to_s)

# A fixture repository under temp/ (git-ignored): `ci` as its workflow, stub programs that append what they were
# called with to log.txt (the stub compiler fails on spec/red_spec.cr with exit 3), and the wrapper `wrap CLASS`,
# which logs its class and runs the rest with the stubs first on PATH
private def gate_plan_fixture(ci : String = GATE_PLAN_FIXTURE_CI) : String
  root = File.join(GATE_PLAN_SCRATCH, Random.rand(1_000_000_000).to_s)
  FileUtils.mkdir_p(File.join(root, ".github", "workflows"))
  File.write(File.join(root, ".github", "workflows", "ci.yml"), ci)
  File.write(File.join(root, "setup.sh"), "export FROM_SETUP=1\n")
  log = File.join(root, "log.txt")
  scripts = {
    "wrap"                 => %(echo "wrap $1" >> #{log}; shift; PATH=#{root}/stubbin:$PATH exec "$@"),
    # a wrapper that ends before the meter does (as one that kills the step): the meter writes nothing
    "nometer"              => %(exit 9),
    # the stub compiler's start, as its own clock reads it (clock.txt), then its call (the spec reads no clock)
    "stubbin/crystal"      => %(date -u +%Y-%m-%dT%H:%M:%SZ >> #{root}/clock.txt\n) +
                              %(echo "crystal $* W=${WORKFLOW_VAR:-} J=${JOB_VAR:-} S=${STEP_VAR:-} setup=${FROM_SETUP:-}" >> #{log}\n) +
                              %[case "$*" in *red_spec*) exit 3 ;; *big_spec*) x=$(head -c 100000000 /dev/zero | tr '\\0' a) ;; ] +
                              # a hung step: a grandchild in a process group of its own (job control), the step waiting
                              %[*hang_spec*) set -m; sleep 300 & echo $! > #{root}/grandchild.pid; sleep 301 ;; esac],
    "stubbin/shards"       => %(echo "shards $*" >> #{log}),
    "tools/scorecard.sh"   => %(echo "scorecard $*" >> #{log}),
    "tools/export-spec.sh" => %(echo "export-spec $*" >> #{log}),
  }
  scripts.each do |path, body|
    file = File.join(root, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, "#!/usr/bin/env bash\n#{body}\n")
    File.chmod(file, 0o755)
  end
  root
end

private record GatePlanRun, code : Int32, output : String, error : String

private def gate_plan(root : String, args : Array(String)) : GatePlanRun
  output, error = IO::Memory.new, IO::Memory.new
  code = GatePlan.main(args, root, output, error)
  GatePlanRun.new(code, output.to_s, error.to_s)
end

private def gate_plan(root : String, *args : String) : GatePlanRun
  gate_plan(root, args.to_a)
end

# The fixture's log, line by line
private def gate_plan_log(root : String) : Array(String)
  file = File.join(root, "log.txt")
  File.exists?(file) ? File.read_lines(file) : [] of String
end

# The steps of a ci.yml job as YAML reads them (the oracle: no line of the tool's)
private def gate_plan_yaml_steps(ci : String, job : String) : Array(YAML::Any)
  YAML.parse(ci)["jobs"][job]["steps"].as_a
end

# A run text's words, comment lines and continuation backslashes left out (the oracle: a plain word split)
private def gate_plan_words(run : String) : Array(String)
  run.lines.reject(&.lstrip.starts_with?('#')).flat_map(&.split).reject("\\")
end

# The dry run printed `argv` as one shell command line of its own (quoted as the shell reads it back; a multi-line
# run text stays multi-line inside its quotes)
private def gate_plan_line(output : String, argv : Array(String)) : Nil
  "\n#{output}".should contain("\n#{Process.quote(argv)}\n")
end

# The command shapes of a gate step (the plan's 3.1)
private GATE_PLAN_SHAPES = [/\Acrystal spec\b/, /\Acrystal build\b/, /\Ashards build\b/, /\Atools\/scorecard\.sh\b/,
                            /\Abin\/crymble-x87-scan\b/]

# The rows of `--list`: state, class, id, command (tab-separated); its footer lines begin with '#'
private def gate_plan_rows(output : String) : Array(Array(String))
  output.lines.reject { |l| l.empty? || l.starts_with?('#') }.map(&.split('\t'))
end

# The fixture's cost record: its header and its lines, split at tabs
private def gate_plan_ledger(root : String) : {Array(String), Array(Array(String))}
  lines = File.read_lines(File.join(root, "temp", "gate-plan", "costs.tsv")).map(&.split('\t'))
  {lines.shift, lines}
end

describe "tools/gate-plan.sh" do
  after_all { FileUtils.rm_rf(GATE_PLAN_SCRATCH) }

  describe "R1: the step view" do
    it "lists every gate step of ci.yml's Linux jobs with its exact command words" do
      ci = File.read(GATE_PLAN_CI)
      run = gate_plan(GATE_PLAN_ROOT, "--list")
      run.error.should eq("")
      run.code.should eq(0)
      rows = gate_plan_rows(run.output)
      %w(linux cache-validation).each do |job|
        gate_plan_yaml_steps(ci, job).each do |step|
          next unless text = step["run"]?.try(&.as_s)
          next unless text.lines.map(&.strip).any? { |l| GATE_PLAN_SHAPES.any? { |shape| l =~ shape } }
          row = rows.find { |r| r[2]? == "#{job}/#{step["name"]}" }
          row.should_not be_nil
          row = row.not_nil!
          # every gate step runs here; the Linux job's scorecard runs as the by-hand callgrind job writes it (plan, 5.5)
          {"GATE", "REPLACED"}.should contain(row[0])
          # the command column holds the run text's words, in order, each line once (" ; " between lines)
          row[3].split.reject(";").should eq(gate_plan_words(text))
        end
      end
      # the whole suite once more on the release tree (the owner's rule) where tools/export-spec.sh is - in the private
      # tree; on the release tree (git archive HEAD), which lacks it, that row is listed and never run - the callgrind
      # scorecard, and nothing of the Windows job runs here
      exported = File.exists?(File.join(GATE_PLAN_ROOT, "tools", "export-spec.sh"))
      rows.select { |r| r[3] == "tools/export-spec.sh" }.map(&.[0]).should eq([exported ? "GATE" : "PRIVATE-TREE"])
      rows.count { |r| r[0] == "GATE" && r[2].starts_with?("scorecard-parity/") }.should eq(1)
      rows.select { |r| r[2].starts_with?("windows/") }.map(&.[0]).uniq.should eq(["OTHER-PLATFORM"])
      # on a fresh state (no cap handed in, no record) every step the gate runs is whole-suite
      rows.select { |r| r[0] == "GATE" }.map(&.[1]).uniq.should eq(["whole-suite"])
      # the footer says what the class is made of and what is not applied here
      run.output.should contain("timeout-minutes")
      run.output.should contain("temp/gate-plan/costs.tsv")
    end

    # tools/export-spec.sh is export-ignored (.gitattributes): the release tree runs this file without it. Both trees,
    # here in either tree: a copy of the real ci.yml with the script and one without it.
    it "lists the real ci.yml's release-tree run as GATE where tools/export-spec.sh is, PRIVATE-TREE where it is missing" do
      {true => "GATE", false => "PRIVATE-TREE"}.each do |script, state|
        root = gate_plan_fixture(File.read(GATE_PLAN_CI))
        File.delete(File.join(root, "tools", "export-spec.sh")) unless script
        run = gate_plan(root, "--list")
        run.error.should eq("")
        run.code.should eq(0)
        rows = gate_plan_rows(run.output).select { |r| r[2].starts_with?("release-tree/") }
        rows.map { |r| {r[0], r[2], r[3]} }.should eq([{state, "release-tree/linux/Specs (headless, excl. slow)", "tools/export-spec.sh"}])
      end
    end

    it "lists each step of the fixture with its state, memory class and command" do
      root = gate_plan_fixture
      run = gate_plan(root, "--list")
      run.code.should eq(0)
      rows = gate_plan_rows(run.output)
      rows.map { |r| r[0, 3] }.should eq([
        ["SETUP", "-", "linux/actions/checkout@v4"],
        ["SETUP", "-", "linux/Install libraries"],
        ["SETUP", "-", "linux/shards install"],
        ["GATE", "whole-suite", "linux/Build a demo"], # no measured peak of its own: whole-suite
        ["GATE", "whole-suite", "linux/Specs"],
        ["GATE", "whole-suite", "release-tree/linux/Specs"],
        ["REPLACED", "-", "linux/Scorecard"],
        ["GATE", "whole-suite", "scorecard-parity/Scorecard under callgrind"], # where it runs: in the replaced step's place
        ["GATE", "whole-suite", "linux/Red file"],
        ["GATE", "whole-suite", "linux/Green file"],
        ["SETUP", "-", "cv/actions/checkout@v4"],
        ["GATE", "whole-suite", "cv/cv gate"],
        ["BY-HAND", "-", "scorecard-parity/What this runner is"],
        ["OTHER-PLATFORM", "-", "windows/Specs"],
      ])
      # the command column, written out (no line of the tool's)
      rows.select { |r| r[0] == "GATE" }.to_h { |r| {r[2], r[3]} }.should eq({
        "linux/Build a demo"                         => "source setup.sh ; shards build demo",
        "linux/Specs"                                => "source setup.sh ; crystal spec -- --tag '~slow'",
        "release-tree/linux/Specs"                   => "tools/export-spec.sh",
        "scorecard-parity/Scorecard under callgrind" => "source setup.sh ; tools/scorecard.sh",
        "linux/Red file"                             => "source setup.sh ; crystal spec spec/red_spec.cr",
        "linux/Green file"                           => "crystal spec spec/green_spec.cr",
        "cv/cv gate"                                 => "source setup.sh ; crystal spec -Dcache_validation -Dverify_bounds spec/b_spec.cr spec/a_spec.cr",
      })
    end

    it "refuses (exit 3) a step of a Linux job whose shape is neither a gate command nor set-up" do
      ci = GATE_PLAN_FIXTURE_CI.sub("\n  cv:\n", "\n      - name: Something new\n        run: make check\n  cv:\n")
      ci.should contain("make check") # the plant is in
      run = gate_plan(gate_plan_fixture(ci), "--list")
      run.code.should eq(3)
      run.output.should eq("")
      run.error.should contain("linux/Something new")
    end

    it "refuses (exit 3) a job condition other than \"by hand\", and a matrix: neither runs here as CI runs it" do
      {"  cv:\n    if: github.ref == 'refs/heads/main'\n"         => "cv",
       "  cv:\n    strategy:\n      matrix:\n        n: [1, 2]\n" => "matrix"}.each do |plant, named|
        ci = GATE_PLAN_FIXTURE_CI.sub("  cv:\n", plant)
        ci.should contain(plant) # the plant is in
        run = gate_plan(gate_plan_fixture(ci), "--list")
        run.code.should eq(3)
        run.output.should eq("")
        run.error.should contain(named)
      end
    end
  end

  describe "R2: run mode" do
    it "runs every gate step in ci.yml's order behind its class's wrapper, reports a red one and runs the rest" do
      root = gate_plan_fixture
      run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light")
      run.code.should eq(1)
      # a fresh state: no step has a measured peak of its own, so every one runs whole-suite
      gate_plan_log(root).should eq([
        "wrap heavy", "shards build demo",
        "wrap heavy", "crystal spec -- --tag ~slow W=w J=j S= setup=1",
        "wrap heavy", "export-spec ",
        "wrap heavy", "scorecard ",
        "wrap heavy", "crystal spec spec/red_spec.cr W=w J=j S=s setup=1",
        "wrap heavy", "crystal spec spec/green_spec.cr W=w J=j S= setup=",
        "wrap heavy", "crystal spec -Dcache_validation -Dverify_bounds spec/b_spec.cr spec/a_spec.cr W=w J= S= setup=1",
      ])
      run.output.should match(/linux\/Red file.*exit 3/)
      # the summary names every step it listed and did not run, with the reason
      gate_plan_rows(gate_plan(root, "--list").output).reject { |r| r[0] == "GATE" }.each do |r|
        run.output.should contain("  #{r[2]}: not run here (#{r[0]}")
      end
      # the cost record: one line a step, with its exit, its seconds and the compiler
      header, ledger = gate_plan_ledger(root)
      header.should eq(%w(time commit step exit seconds peak_rss_mb compiler command))
      ledger.map { |l| {l[header.index!("step")], l[header.index!("exit")]} }.should eq([
        {"linux/Build a demo", "0"}, {"linux/Specs", "0"}, {"release-tree/linux/Specs", "0"},
        {"scorecard-parity/Scorecard under callgrind", "0"}, {"linux/Red file", "3"}, {"linux/Green file", "0"},
        {"cv/cv gate", "0"},
      ])
      ledger.each { |l| l[header.index!("compiler")].should start_with("Crystal ") }
      ledger.each { |l| l[header.index!("seconds")].to_f.should be >= 0.0 }
    end

    it "runs only the named steps, and exits 0 when they are green" do
      root = gate_plan_fixture
      run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light",
        "cv/cv gate", "linux/Green file")
      run.code.should eq(0)
      gate_plan_log(root).select(&.starts_with?("crystal")).map(&.split(" W=")[0]).should eq([
        "crystal spec spec/green_spec.cr", "crystal spec -Dcache_validation -Dverify_bounds spec/b_spec.cr spec/a_spec.cr",
      ])
    end

    it "stops at the first red step when told to, and counts the rest as not run" do
      root = gate_plan_fixture
      run = gate_plan(root, "--run", "--stop-on-failure", "--heavy-wrapper", "#{root}/wrap heavy",
        "--light-wrapper", "#{root}/wrap light")
      run.code.should eq(1)
      gate_plan_log(root).last.should start_with("crystal spec spec/red_spec.cr")
      run.output.should match(/cv\/cv gate.*not run/)
    end

    it "refuses a step it does not run here, or a run without both wrappers (exit 2), before running anything" do
      root = gate_plan_fixture
      gate_plan(root, "--run", "--heavy-wrapper", "", "--light-wrapper", "", "windows/Specs").code.should eq(2)
      gate_plan(root, "--run", "--heavy-wrapper", "", "--light-wrapper", "", "linux/No such step").code.should eq(2)
      gate_plan(root, "--run", "--light-wrapper", "#{root}/wrap light").code.should eq(2)
      gate_plan(root, "--run", "--heavy-wrapper", "", "--light-wrapper", "", "--small-cap-mb", "6G").code.should eq(2)
      gate_plan_log(root).should eq([] of String)
    end

    # GitHub runs a step with no `shell:` as `bash -e {0}` and one with `shell: bash` as
    # `bash --noprofile --norc -eo pipefail {0}` (its workflow syntax, `jobs.<id>.steps[*].shell`)
    it "prints, as a dry run, exactly ci.yml's command in its step's shell with the wrapper of its class in front" do
      root = gate_plan_fixture
      run = gate_plan(root, "--dry-run", "--heavy-wrapper", "ram-heavy memcap 18", "--light-wrapper", "memcap 6")
      run.code.should eq(0)
      gate_plan_log(root).should eq([] of String) # nothing ran
      plain, bash = %w(bash -e -c), %w(bash --noprofile --norc -eo pipefail -c)
      steps = gate_plan_yaml_steps(GATE_PLAN_FIXTURE_CI, "linux")
      specs = steps.find! { |s| s["name"]? == "Specs" }["run"].as_s
      red = steps.find! { |s| s["name"]? == "Red file" }["run"].as_s
      green = steps.find! { |s| s["name"]? == "Green file" }["run"].as_s
      cv = gate_plan_yaml_steps(GATE_PLAN_FIXTURE_CI, "cv").find! { |s| s["name"]? == "cv gate" }["run"].as_s
      gate_plan_line(run.output, %w(ram-heavy memcap 18 env WORKFLOW_VAR=w JOB_VAR=j) + plain + [specs])
      gate_plan_line(run.output, %w(ram-heavy memcap 18 env WORKFLOW_VAR=w JOB_VAR=j STEP_VAR=s) + plain + [red])
      gate_plan_line(run.output, %w(ram-heavy memcap 18 env WORKFLOW_VAR=w JOB_VAR=j) + bash + [green])
      gate_plan_line(run.output, %w(ram-heavy memcap 18 env WORKFLOW_VAR=w) + plain + [cv])
    end

    it "prints the real ci.yml's commands, on a fresh state each behind the heavy wrapper" do
      run = gate_plan(GATE_PLAN_ROOT, "--dry-run", "--heavy-wrapper", "ram-heavy memcap 18", "--light-wrapper", "memcap 6")
      run.code.should eq(0)
      plain = %w(bash -e -c)
      ci = File.read(GATE_PLAN_CI)
      specs = gate_plan_yaml_steps(ci, "linux").find! { |s| s["name"]? == "Specs (headless, excl. slow)" }["run"].as_s
      cv = gate_plan_yaml_steps(ci, "cache-validation").find! { |s| s["name"]?.try(&.as_s.starts_with?("Cache-coherency")) }["run"].as_s
      gate_plan_line(run.output, %w(ram-heavy memcap 18) + plain + [specs])
      gate_plan_line(run.output, %w(ram-heavy memcap 18) + plain + [cv])
    end
  end

  describe "R3: the scripts read their command through the tool" do
    it "hands tools/cv-coherency.sh ci.yml's cache-coherency flags and files, in ci.yml's order, all of them" do
      cv = gate_plan_yaml_steps(File.read(GATE_PLAN_CI), "cache-validation").find! do |s|
        "cache-validation/#{s["name"]?}" == GATE_PLAN_CV_STEP
      end
      words = cv["run"].as_s.gsub(/\\\n/, " ").split
      files = words.select(&.starts_with?("spec/"))
      files.size.should be > 100 # the oracle read the list (158 on 2026-12-12)
      run = gate_plan(GATE_PLAN_ROOT, "--spec-files", GATE_PLAN_CV_STEP)
      run.error.should eq("")
      run.code.should eq(0)
      run.output.lines.should eq(words.select(&.starts_with?("-D")) + files)
    end

    it "fails loudly when the cache-coherency step names no file, or is missing - never an empty list" do
      # the fixture's only whole-suite step is then the emptied cv step (the fast suite's is left out), so the plan
      # reads and the refusal is spec_words' own
      empty = GATE_PLAN_FIXTURE_CI.sub(/-Dverify_bounds \\\n.*spec\/a_spec\.cr\n/m, "-Dverify_bounds\n")
        .sub("      - name: Specs\n        run: |\n          source setup.sh\n          crystal spec -- --tag '~slow'\n", "")
      empty.should_not contain("spec/a_spec.cr") # the plant is in
      empty.should_not contain("- name: Specs\n        run: |")
      run = gate_plan(gate_plan_fixture(empty), "--spec-files", "cv/cv gate")
      run.code.should eq(3)
      run.output.should eq("")
      run.error.should contain("cv/cv gate names no spec file")
      missing = gate_plan(gate_plan_fixture, "--spec-files", "cv/no such gate")
      missing.code.should eq(2)
      missing.output.should eq("")
      missing.error.should contain("cv/no such gate")
    end

    it "refuses a step line it cannot read: a continuation missing mid-list never hands on part of the list" do
      ci = File.read(GATE_PLAN_CI)
      broken = ci.sub("spec/widgets/popup_spec.cr \\\n", "spec/widgets/popup_spec.cr\n")
      broken.should_not eq(ci) # the plant is in
      run = gate_plan(gate_plan_fixture(broken), "--spec-files", GATE_PLAN_CV_STEP)
      run.code.should eq(3)
      run.output.should eq("")
      run.error.should contain("spec/widgets/popup_dsl_close_spec.cr")
    end

    it "hands tools/export-spec.sh the arguments of the one whole-suite command this platform runs" do
      gate_plan(GATE_PLAN_ROOT, "--whole-suite-args").output.lines.should eq(["--", "--tag", "~slow"])
    end

    it "prints a step's command as ci.yml writes it" do
      run = gate_plan(gate_plan_fixture, "--command", "linux/Red file")
      run.code.should eq(0)
      run.output.should eq("source setup.sh\ncrystal spec spec/red_spec.cr\n")
    end

    # The guard: neither script holds a spec path, a flag, a tag filter or a reader of ci.yml of its own. Both are
    # export-ignored (private, like CLAUDE.md): read when they are there.
    {"tools/cv-coherency.sh" => "--spec-files", "tools/export-spec.sh" => "--whole-suite-args"}.each do |script, mode|
      it "#{script} holds no command or list of its own and reads it with `gate-plan.sh #{mode}`" do
        file = File.join(GATE_PLAN_ROOT, script)
        File.exists?(file).should eq(File.exists?(File.join(GATE_PLAN_ROOT, "CLAUDE.md")))
        next unless File.exists?(file)
        code = File.read_lines(file).reject(&.lstrip.starts_with?('#')).join('\n')
        code.should contain("gate-plan.sh #{mode}")
        {"spec/", "-D", "cache_validation", "verify_bounds", "--tag", "~slow", "ci.yml", ".github", "awk"}.each do |copy|
          code.should_not contain(copy)
        end
      end
    end
  end

  describe "R4: the memory class is a step's measured cost" do
    it "records each step's own peak, and moves a step to small only by a green record under the cap handed in" do
      ci = GATE_PLAN_FIXTURE_CI.sub("      - name: Green file\n", "      - name: Big file\n        run: crystal spec spec/big_spec.cr\n      - name: Green file\n")
      ci.should contain("Big file") # the plant is in
      root = gate_plan_fixture(ci)
      args = ["--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light", "--small-cap-mb", "50"]
      classes = ->(cap : String?) do
        list = cap ? gate_plan(root, "--list", "--small-cap-mb", cap) : gate_plan(root, "--list")
        list.code.should eq(0)
        gate_plan_rows(list.output).select { |r| r[0] == "GATE" }.to_h { |r| {r[2], r[1]} }
      end
      run = gate_plan(root, ["--run"] + args + ["linux/Big file", "linux/Green file"])
      run.code.should eq(0)
      gate_plan_log(root).select(&.starts_with?("wrap")).should eq(["wrap heavy", "wrap heavy"]) # no record yet
      # each step's peak is its own: the big step's string (100 MB) in it, not in the small step run after it
      header, ledger = gate_plan_ledger(root)
      ledger.map(&.[header.index!("step")]).should eq(["linux/Big file", "linux/Green file"])
      big, green = ledger
      big[header.index!("peak_rss_mb")].to_i.should be >= 90
      green[header.index!("peak_rss_mb")].to_i.should be < 50
      # the next run: the green step measured under the cap runs small, the big one stays whole-suite
      File.delete(File.join(root, "log.txt"))
      run = gate_plan(root, ["--run"] + args + ["linux/Big file", "linux/Green file"])
      run.code.should eq(0)
      gate_plan_log(root).select(&.starts_with?("wrap")).should eq(["wrap heavy", "wrap light"])
      listed = classes.call("50")
      {listed["linux/Big file"], listed["linux/Green file"], listed["linux/Red file"]}.should eq({"whole-suite", "small", "whole-suite"})
      classes.call(nil)["linux/Green file"].should eq("whole-suite") # no cap handed in: nothing is small
      # a step whose latest record is red runs whole-suite (so is one its wrapper killed, where the wrapper caps)
      gate_plan(root, ["--run"] + args + ["linux/Red file"]).code.should eq(1)
      classes.call("1000")["linux/Red file"].should eq("whole-suite")
      # a changed command is unmeasured again
      File.write(File.join(root, ".github", "workflows", "ci.yml"), ci.sub("crystal spec spec/green_spec.cr", "crystal spec spec/green_spec.cr spec/a_spec.cr"))
      classes.call("50")["linux/Green file"].should eq("whole-suite")
    end

    it "classes the whole suite named by its directory whole-suite, and never hands it on as a file list" do
      ci = GATE_PLAN_FIXTURE_CI.sub("crystal spec -- --tag '~slow'", "crystal spec spec -- --tag '~slow'")
      ci.should contain("crystal spec spec -- --tag") # the plant is in
      root = gate_plan_fixture(ci)
      run = gate_plan(root, "--list", "--small-cap-mb", "6000")
      run.code.should eq(0)
      rows = gate_plan_rows(run.output)
      rows.find! { |r| r[2] == "linux/Specs" }[1].should eq("whole-suite")
      rows.find! { |r| r[2] == "release-tree/linux/Specs" }[0].should eq("GATE") # the release tree's run pairs with it
      spec_files = gate_plan(root, "--spec-files", "linux/Specs")
      spec_files.code.should eq(3)
      spec_files.output.should eq("")
    end

    it "distrusts the whole record when a line of it cannot be read: an older green record never decides the class" do
      root = gate_plan_fixture
      args = ["--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light", "--small-cap-mb", "50"]
      gate_plan(root, ["--run"] + args + ["linux/Green file"]).code.should eq(0)
      small = gate_plan(root, "--list", "--small-cap-mb", "50")
      gate_plan_rows(small.output).find! { |r| r[2] == "linux/Green file" }[1].should eq("small") # the green record
      ledger = File.join(root, "temp", "gate-plan", "costs.tsv")
      line = File.read_lines(ledger).last
      # a later record of the same command cut short (a write that did not end: no line end) inside its command, or
      # after a few fields; then one cut short and the next record appended to it (two lines run together)
      [line[0, line.size - 5], line[0, 30], line[0, 30] + line + "\n"].each do |broken|
        File.write(ledger, File.read(ledger) + broken)
        list = gate_plan(root, "--list", "--small-cap-mb", "50")
        list.code.should eq(0)
        gate_plan_rows(list.output).find! { |r| r[2] == "linux/Green file" }[1].should eq("whole-suite")
        list.error.lines.size.should eq(1)
        list.error.should contain("temp/gate-plan/costs.tsv")
        list.output.should contain("the record is untrusted for this run") # the note names the reason, not "no record"
        File.write(ledger, File.read_lines(ledger)[0..-2].join("\n") + "\n") # the broken line out again
      end
      File.delete(File.join(root, "log.txt"))
      gate_plan(root, ["--run"] + args + ["linux/Green file"]).code.should eq(0)
      gate_plan_log(root).select(&.starts_with?("wrap")).should eq(["wrap light"]) # the record trusted again
    end

    # the class is keyed by `crystal --version`: a caller whose PATH finds another compiler than the run's sees no green
    # record of its own - and the note names both compilers (on 2026-12-13 a --list without the run's compiler said
    # "no record of this command" for 12 steps recorded an hour before)
    it "names the compiler of the record and of this call when the record is of another compiler" do
      root = gate_plan_fixture
      args = ["--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light", "--small-cap-mb", "50"]
      gate_plan(root, ["--run"] + args + ["linux/Green file"]).code.should eq(0)
      ledger = File.join(root, "temp", "gate-plan", "costs.tsv")
      header, lines = gate_plan_ledger(root)
      here = lines[0][header.index!("compiler")]
      here.should start_with("Crystal ")
      File.write(ledger, File.read(ledger).sub(here, "Crystal 0.0.1 [elsewhere]"))
      list = gate_plan(root, "--list", "--small-cap-mb", "50")
      list.code.should eq(0)
      row = gate_plan_rows(list.output).find! { |r| r[2] == "linux/Green file" }
      row[1].should eq("whole-suite") # another compiler's peak never decides
      row[4].should contain("recorded with Crystal 0.0.1 [elsewhere], this call uses #{here}")
      row[4].should_not contain("no record")
      dry = gate_plan(root, ["--dry-run"] + args + ["linux/Green file"])
      dry.output.should contain("recorded with Crystal 0.0.1 [elsewhere], this call uses #{here}")
    end

    it "runs and measures a step with a relative --root as with an absolute one" do
      root = gate_plan_fixture
      relative = Path[root].relative_to(Dir.current).to_s
      relative.should_not start_with("/") # the plant is in
      run = gate_plan("/nonexistent", "--root", relative, "--run", "--heavy-wrapper", "#{root}/wrap heavy",
        "--light-wrapper", "#{root}/wrap light", "linux/Green file")
      run.error.should eq("")
      run.code.should eq(0)
      run.output.should contain("linux/Green file: ok")
      header, ledger = gate_plan_ledger(root)
      ledger.size.should eq(1)
      ledger[0][header.index!("exit")].should eq("0")
      ledger[0][header.index!("peak_rss_mb")].to_i?.should_not be_nil # the meter's peak, read back
    end

    # The record's time is the step's end as the meter (a program of its own) wrote it: this tool reads no clock
    it "records each step's end time as the meter wrote it: after the step's start, before the next step's" do
      root = gate_plan_fixture
      run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light",
        "linux/Red file", "linux/Green file")
      run.code.should eq(1)
      starts = File.read_lines(File.join(root, "clock.txt"))
      starts.size.should eq(2) # each step's stub compiler stamped its start
      header, ledger = gate_plan_ledger(root)
      times = ledger.map(&.[header.index!("time")])
      times.each(&.should(match(/\A\d\d\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/))) # the rows' format (RFC 3339, UTC, seconds)
      # one format, so the text orders as the time: start <= end of the first step <= start of the second <= its end
      (starts[0] <= times[0] && times[0] <= starts[1] && starts[1] <= times[1]).should be_true
    end

    it "records no time, as no peak, for a step whose meter wrote nothing (its wrapper ended first), and still reads the record" do
      root = gate_plan_fixture
      run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/nometer", "--light-wrapper", "#{root}/wrap light",
        "linux/Green file")
      run.code.should eq(1)
      run.output.should contain("linux/Green file: exit 9")
      header, ledger = gate_plan_ledger(root)
      {ledger[0][header.index!("time")], ledger[0][header.index!("exit")], ledger[0][header.index!("peak_rss_mb")]}
        .should eq({"-", "9", "-"})
      list = gate_plan(root, "--list", "--small-cap-mb", "1000")
      list.error.should eq("") # the record reads
      list.code.should eq(0)
    end

    it "refuses a second run at the same time (exit 75), before running anything" do
      root = gate_plan_fixture
      FileUtils.mkdir_p(File.join(root, "temp", "gate-plan"))
      File.open(File.join(root, "temp", "gate-plan", "lock"), "a") do |lock|
        lock.flock_exclusive
        run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light")
        run.code.should eq(75)
        run.error.should contain("another run")
      end
      gate_plan_log(root).should eq([] of String)
    end
  end

  describe "R5: the stand-ins and the refusals" do
    # ci.yml's parity step, run here in the Linux job's scorecard's place (plan, 5 item 5), must be at least as strict
    # as the step it replaces: red when tools/scorecard.sh fails, also when it leaves the committed perf/scorecard.md
    it "runs ci.yml's parity scorecard step red when the scorecard fails, green when it writes a green card" do
      real = gate_plan_yaml_steps(File.read(GATE_PLAN_CI), "scorecard-parity").find! do |s|
        s["name"]?.try(&.as_s.starts_with?("Scorecard under callgrind"))
      end["run"].as_s
      ci = GATE_PLAN_FIXTURE_CI.sub("          source setup.sh\n          tools/scorecard.sh\n",
        real.lines.map { |l| "          #{l}".rstrip }.join("\n") + "\n")
      ci.should contain(real.lines.last.strip) # the plant is in
      root = gate_plan_fixture(ci)
      FileUtils.mkdir_p(File.join(root, "perf"))
      File.copy(File.join(GATE_PLAN_ROOT, "perf", "scorecard.md"), File.join(root, "perf", "scorecard.md")) # the committed card
      File.copy(File.join(GATE_PLAN_ROOT, "perf", "scorecard.md"), File.join(root, "perf", "green.md"))
      stub = File.join(root, "tools", "scorecard.sh")
      step = "scorecard-parity/Scorecard under callgrind"
      File.write(stub, "#!/usr/bin/env bash\necho crashed >&2\nexit 1\n")
      run = gate_plan(root, "--run", "--heavy-wrapper", "", "--light-wrapper", "", step)
      run.code.should eq(1)
      run.output.should match(/#{Regex.escape(step)}: exit [1-9]/)
      File.write(stub, "#!/usr/bin/env bash\ncat perf/green.md > perf/scorecard.md\n")
      gate_plan(root, "--run", "--heavy-wrapper", "", "--light-wrapper", "", step).code.should eq(0)
    end

    it "replaces exactly the one declared step: any other gate step of the parity job, or none to replace, refuses" do
      plant = GATE_PLAN_FIXTURE_CI.sub("          tools/scorecard.sh\n  windows:\n",
        "          tools/scorecard.sh\n      - name: Probe\n        run: shards build scorecard_probe --release\n  windows:\n")
      plant.should contain("scorecard_probe") # the plant is in
      run = gate_plan(gate_plan_fixture(plant), "--list")
      run.code.should eq(3)
      run.output.should eq("")
      run.error.should contain("scorecard-parity/Probe")
      gone = GATE_PLAN_FIXTURE_CI.sub("      - name: Scorecard\n        run: tools/scorecard.sh --no-cpu\n", "")
      gone.should_not contain("--no-cpu") # the plant is in
      run = gate_plan(gate_plan_fixture(gone), "--list")
      run.code.should eq(3)
      run.error.should contain("scorecard-parity/Scorecard under callgrind")
    end

    # tools/export-spec.sh is export-ignored (.gitattributes): the release tree has no run of itself
    it "lists the release-tree run as private-tree only where tools/export-spec.sh is missing, and never runs it there" do
      root = gate_plan_fixture
      File.delete(File.join(root, "tools", "export-spec.sh"))
      rows = gate_plan_rows(gate_plan(root, "--list").output)
      rows.find! { |r| r[2] == "release-tree/linux/Specs" }[0].should eq("PRIVATE-TREE")
      run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light")
      run.output.should contain("  release-tree/linux/Specs: not run here (PRIVATE-TREE")
      gate_plan_log(root).none?(&.starts_with?("export-spec")).should be_true
    end
  end

  describe "R6: the time limit" do
    # The limit is ci.yml's own `timeout-minutes` (one owner): the step's, else its job's, else GitHub's default (360
    # minutes); the release-tree run takes its whole-suite step's. A factor handed in scales it for a slower machine.
    it "takes each step's limit from ci.yml: the step's timeout-minutes, else the job's, else 360 minutes" do
      ci = GATE_PLAN_FIXTURE_CI.sub("      - name: Red file\n", "      - name: Red file\n        timeout-minutes: 3\n")
        .sub("  cv:\n    runs-on: ubuntu-26.04\n", "  cv:\n    runs-on: ubuntu-26.04\n    timeout-minutes: 7\n")
        .sub("      - name: Specs\n        run: |\n", "      - name: Specs\n        timeout-minutes: 60\n        run: |\n")
      ci.scan(/timeout-minutes/).size.should eq(3) # the plants are in
      root = gate_plan_fixture(ci)
      limits = ->(factor : String?) do
        extra = factor ? ["--timeout-factor", factor] : [] of String
        run = gate_plan(root, ["--dry-run", "--heavy-wrapper", "", "--light-wrapper", ""] + extra)
        run.code.should eq(0)
        run.output.lines.select(&.starts_with?("# ")).compact_map do |l|
          l.match(/\A# (.*?) \(.*limit (\d+) s/).try { |m| {m[1], m[2].to_i} }
        end.to_h
      end
      limits.call(nil).should eq({
        "linux/Build a demo"                         => 360 * 60, # no timeout-minutes in step or job: GitHub's default
        "linux/Specs"                                => 60 * 60,
        "release-tree/linux/Specs"                   => 60 * 60, # its whole-suite step's
        "scorecard-parity/Scorecard under callgrind" => 360 * 60,
        "linux/Red file"                             => 3 * 60,
        "linux/Green file"                           => 360 * 60,
        "cv/cv gate"                                 => 7 * 60, # the job's
      })
      limits.call("1.5")["linux/Red file"].should eq(270)
      # a limit ci.yml does not name is marked: GitHub's default (six hours) is no hang guard of the gate's
      default = "(GitHub's default: ci.yml names none)"
      named = {"linux/Specs", "release-tree/linux/Specs", "linux/Red file", "cv/cv gate"}
      dry = gate_plan(root, "--dry-run", "--heavy-wrapper", "", "--light-wrapper", "").output.lines.select(&.starts_with?("# "))
      list = gate_plan_rows(gate_plan(root, "--list").output).select { |r| r[0] == "GATE" }
      list.size.should eq(7)
      list.each do |r|
        line = dry.find! { |l| l.starts_with?("# #{r[2]} (") }
        if named.includes?(r[2])
          r[4].should_not contain(default)
          line.should_not contain(default)
        else
          r[4].should contain("limit 21600 s #{default}")
          line.should contain("limit 21600 s #{default}")
        end
      end
      %w(0 -1 x).each do |bad|
        gate_plan(root, "--dry-run", "--heavy-wrapper", "", "--light-wrapper", "", "--timeout-factor", bad).code.should eq(2)
      end
    end

    it "kills a step that exceeds its limit with its whole process tree, records it as timed out and runs the rest" do
      ci = GATE_PLAN_FIXTURE_CI.sub("      - name: Green file\n",
        "      - name: Hang\n        timeout-minutes: 1\n        run: crystal spec spec/hang_spec.cr\n      - name: Green file\n")
      ci.should contain("hang_spec") # the plant is in
      root = gate_plan_fixture(ci)
      run = gate_plan(root, "--run", "--heavy-wrapper", "#{root}/wrap heavy", "--light-wrapper", "#{root}/wrap light",
        "--timeout-factor", "0.02", "linux/Hang", "linux/Green file")
      run.code.should eq(1)
      run.output.should contain("linux/Hang: timed out after 2 s")
      gate_plan_log(root).last.should start_with("crystal spec spec/green_spec.cr") # the rest still ran
      run.output.should contain("linux/Green file: ok")
      # the grandchild, in a process group of its own, is gone too: the step's tree is dead when the run goes on (a
      # zombie, killed and not yet reaped, runs nothing)
      pid = File.read(File.join(root, "grandchild.pid")).strip.to_i
      stat = File.read("/proc/#{pid}/stat") rescue nil
      (stat.nil? || stat[(stat.rindex(')').not_nil! + 2)..].split(' ')[0] == "Z").should be_true
      # the cost record says why (the run came back at all: the stub sleeps 300 s); a timed-out run is no green record
      header, ledger = gate_plan_ledger(root)
      ledger.map { |l| {l[header.index!("step")], l[header.index!("exit")]} }.should eq([
        {"linux/Hang", "timed out after 2 s"}, {"linux/Green file", "0"},
      ])
      list = gate_plan(root, "--list", "--small-cap-mb", "1000")
      list.error.should eq("") # the record reads
      gate_plan_rows(list.output).find! { |r| r[2] == "linux/Hang" }[1].should eq("whole-suite")
    end
  end

  describe "R7: the tool runs as a built program" do
    # The script's lines that run something (comments left out)
    code = ->(file : String) { File.read_lines(file).reject(&.lstrip.starts_with?('#')) }

    it "is built and run as a program by tools/gate-plan.sh; no script starts it with `crystal run`" do
      script = code.call(File.join(GATE_PLAN_ROOT, "tools", "gate-plan.sh"))
      script.any? { |l| l.includes?("crystal build") && l.includes?("gate_plan/cli.cr") }.should be_true
      # it says so to the program (the refusal's wording depends on it): tool code names its own executable nowhere
      script.any?(&.strip.==(%(GATE_PLAN_FROM_SCRIPT=1 exec "$bin" "$@"))).should be_true
      # every script that names the tool's source starts it; the oracle: a plain walk of the scripts' directories and
      # the root's files, by Dir.children (this spec is Linux-only: no Windows path to normalise)
      files = [] of String
      todo = ["tools", "scripts", "bin", ".github"].map { |d| File.join(GATE_PLAN_ROOT, d) }.select { |d| Dir.exists?(d) }
      while dir = todo.pop?
        Dir.children(dir).each do |name|
          path = File.join(dir, name)
          File.directory?(path) && !File.symlink?(path) ? (todo << path) : (files << path)
        end
      end
      files += Dir.children(GATE_PLAN_ROOT).map { |name| File.join(GATE_PLAN_ROOT, name) }
      starters = files.select do |file|
        next false unless File.file?(file) && !file.ends_with?(".cr") && !file.ends_with?(".md")
        text = File.read(file) rescue next false
        next false if !text.valid_encoding? || text.includes?('\0')
        code.call(file).any? { |l| l.includes?("gate_plan/cli.cr") || l.includes?("gate_plan.cr") }
      end
      starters.map { |f| Path[f].relative_to(GATE_PLAN_ROOT).to_s }.should eq(["tools/gate-plan.sh"])
      starters.each { |f| code.call(f).none?(&.includes?("crystal run")).should be_true }
    end

    it "exits 4 with one line after the compiler's message when the tool does not build (a scratch copy)" do
      copy = File.join(GATE_PLAN_SCRATCH, Random.rand(1_000_000_000).to_s)
      FileUtils.mkdir_p(File.join(copy, "tools", "gate_plan"))
      FileUtils.cp(File.join(GATE_PLAN_ROOT, "tools", "gate-plan.sh"), File.join(copy, "tools", "gate-plan.sh"))
      File.write(File.join(copy, "tools", "gate_plan", "cli.cr"), "def broken(\n") # the plant: a syntax error
      output, error = IO::Memory.new, IO::Memory.new
      status = Process.run("bash", [File.join(copy, "tools", "gate-plan.sh"), "--list"], output: output, error: error)
      status.exit_code.should eq(4) # neither 1 (a red step), 2, 3 nor 75
      lines = error.to_s.lines.reject(&.blank?)
      lines.last.should eq("gate-plan: the tool does not build")
      lines.size.should be > 1 # the compiler's message before it
      output.to_s.should eq("")
      Dir.children(File.join(copy, "temp", "gate-plan")).should eq([] of String) # no program, no half-built file
    end

    it "refuses run mode exactly under a snap's AppArmor profile: the label as /proc/self/attr/current gives it" do
      {
        "unconfined"                                            => false,
        "snap.crystal.crystal (complain)"                       => true, # `crystal run` of the snap's compiler
        "snap.code.code (enforce)"                              => true, # a snap IDE's terminal
        "docker-default (enforce)"                              => false,
        "unconfined_u:unconfined_r:unconfined_t:s0-s0:c0.c1023" => false, # SELinux's form
        ""                                                      => false,
        "snap.crystal.crystal (complain)\n"                     => true, # with its line end
        "unconfined\n"                                          => false,
      }.each do |label, refused|
        {true, false}.each do |built|
          {label, built, !GatePlan.refusal(label, built).nil?}.should eq({label, built, refused})
        end
      end
    end

    it "says in the refusal what is the case: the profile, the lost files, where to start it from" do
      built = GatePlan.refusal("snap.code.code (enforce)\n", true).not_nil!
      built.should start_with("gate-plan: this process runs under the AppArmor profile snap.code.code (enforce): ")
      built.should contain("steps started from it would lose their files")
      built.should contain("start it from a shell outside the snap")
      built.should_not contain("tools/gate-plan.sh") # it was: a shell under the profile refuses the script alike
      built.lines.size.should eq(1)
      # started otherwise than as the program the script builds (`crystal run` puts it under the snap's profile)
      run = GatePlan.refusal("snap.crystal.crystal (complain)", false).not_nil!
      run.should contain("start it from a shell outside the snap, through tools/gate-plan.sh")
    end
  end
end
{% end %}
