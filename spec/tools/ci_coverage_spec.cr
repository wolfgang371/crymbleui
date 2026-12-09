require "spec"
require "../../tools/ci_coverage"

# THE CI COVERAGE CHECK (tools/ci_coverage.cr): every spec example, and every arm of a flag?() branch, is compiled
# and selected by some job of .github/workflows/ci.yml. Which job runs one is said in three places - its slow tag, the
# CI commands (their -D flags, paths and tag filters) and the flag branches around it - and a combination no job takes
# runs nowhere, green and unseen. The check reads all three, the jobs from ci.yml itself; the fixtures below plant one
# such hole per route, each beside the twin a job does run, and one refusal per shape it cannot read.
# Its reach: compiled and selected, not executed - an example that calls pending! at run time on every runner, or
# that a runtime condition (an `if {{ flag?(...) }}` around it) keeps out of a build, is beyond it; and it reads
# spec/**/*_spec.cr, the files `crystal spec` takes (an example in a support file - spec_helper.cr, spec/support/ - is
# not seen). Macro tags inside strings and comments are read as tags: each opener must open a tag of its own, and no
# tag may name an example (else it refuses).
# A macro block or a `macro` definition is passed over only when its text names no example (the word it, describe or
# context) and no flag?() at all; any other is read whole - parsed and judged - or refused.

# The repository's holes, read once
private CI_COVERAGE_HOLES = CiCoverage.not_run_in(File.expand_path("../..", __DIR__))

# A ci.yml of the real one's shape: a Linux job (the fast run plus one slow file whole), a cache-validation job
# with its list, a Windows fast run, and a job that runs only on request.
private CI_FIXTURE = <<-YAML
  jobs:
    linux:
      runs-on: ubuntu-26.04
      steps:
        - uses: actions/checkout@v4
        - name: Specs
          run: |
            source setup.sh
            crystal spec -- --tag '~slow'
        - name: one slow file whole
          run: crystal spec spec/whole_spec.cr
    cv:
      runs-on: ubuntu-26.04
      steps:
        - name: cv
          run: |
            crystal spec -Dcache_validation -Dverify_bounds \\
              spec/listed_spec.cr \\
              spec/dir/
    windows:
      runs-on: windows-latest
      steps:
        - name: Specs
          shell: bash
          run: crystal spec -- --tag '~slow'
    by_hand:
      if: github.event_name == 'workflow_dispatch'
      runs-on: ubuntu-26.04
      steps:
        - run: crystal spec -Dhand_flag spec/off_spec.cr
  YAML

# The setup.sh the fixture's steps source, of the real one's shape: comments and plain assignments
private SETUP_FIXTURE = <<-SH
  # source this file
  GUI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SFML3=$GUI_DIR/locallib/sfml3
  export LD_LIBRARY_PATH=$SFML3/lib/linux:${LD_LIBRARY_PATH:-}
  export CSFML_INCLUDE_DIR=$SFML3/include
  SH

# The jobs of a ci.yml whose steps may source the files of `sources`
private def ci_jobs(ci : String, sources = {"setup.sh" => SETUP_FIXTURE}) : Array(CiCoverage::Job)
  CiCoverage.jobs(ci, ->(path : String) { sources[path]? })
end

# A fixture whose macro tags this file's own scan must not read (it reads tags inside strings too): written `{ %` and
# `{ {`
private def macro_tags(text : String) : String
  text.gsub("{ %", "{" + "%").gsub("{ {", "{" + "{")
end

# "path:line" of every unit no fixture job runs
private def ci_holes(specs : Hash(String, String), ci = CI_FIXTURE) : Array(String)
  CiCoverage.not_run(ci, specs, ->(path : String) { {"setup.sh" => SETUP_FIXTURE}[path]? }).map { |u| "#{u.file}:#{u.line}" }
end

describe CiCoverage do
  describe "reading the jobs from ci.yml" do
    it "reads each crystal spec command: its job's platform, its -D flags, its paths, its tag filter" do
      jobs = ci_jobs(CI_FIXTURE)
      jobs.map(&.name).should eq(["linux", "linux", "cv", "windows"]) # the `if:` job may not run: not a job here
      jobs[0].flags.should contain("linux")
      jobs[0].paths.should be_nil # no path: the whole spec/ directory
      jobs[0].tags.should eq(["~slow"])
      jobs[1].paths.should eq(["spec/whole_spec.cr"])
      jobs[1].tags.should be_empty
      jobs[2].flags.should contain("cache_validation")
      jobs[2].flags.should contain("verify_bounds")
      jobs[2].paths.should eq(["spec/listed_spec.cr", "spec/dir/"])
      jobs[3].flags.should contain("win32")
      jobs[3].flags.should_not contain("linux")
    end

    it "refuses what it cannot read rather than credit or drop it" do
      expect_raises(CiCoverage::Unreadable, /--example/) do
        ci_jobs(CI_FIXTURE.sub("crystal spec spec/whole_spec.cr", "crystal spec spec/whole_spec.cr -- --example x"))
      end
      expect_raises(CiCoverage::Unreadable, /macos-latest/) { ci_jobs(CI_FIXTURE.sub("windows-latest", "macos-latest")) }
      {"cd sub && crystal spec spec/whole_spec.cr", "X=1 crystal spec spec/whole_spec.cr",
       "crystal spec spec/whole_spec.cr || true", "crystal spec spec/whole_spec.cr | tee log",
       "if true; then crystal spec spec/whole_spec.cr; fi"}.each do |line|
        expect_raises(CiCoverage::Unreadable) { ci_jobs(CI_FIXTURE.sub("crystal spec spec/whole_spec.cr", line)) }
      end
      shell_if = CI_FIXTURE.sub("      - name: one slow file whole\n        run: crystal spec spec/whole_spec.cr",
        "      - name: one slow file whole\n        run: |\n          if [ -n \"$X\" ]; then\n            crystal spec spec/whole_spec.cr\n          fi")
      shell_if.should_not eq(CI_FIXTURE)
      expect_raises(CiCoverage::Unreadable, /control flow/) { ci_jobs(shell_if) }
      expect_raises(CiCoverage::Unreadable, /working-directory/) do
        ci_jobs(CI_FIXTURE.sub("      - name: cv\n", "      - name: cv\n        working-directory: sub\n"))
      end
      expect_raises(CiCoverage::Unreadable, /paths/) { ci_jobs("on:\n  push:\n    paths: [src/**]\n" + CI_FIXTURE) }
      # a job ci.yml does not describe here: a reusable workflow's (no runner), a runner given by labels
      expect_raises(CiCoverage::Unreadable, /runs-on/) do
        ci_jobs(CI_FIXTURE.sub("    runs-on: windows-latest\n", "    uses: ./.github/workflows/other.yml\n"))
      end
      expect_raises(CiCoverage::Unreadable, /runs-on/) do
        ci_jobs(CI_FIXTURE.sub("    runs-on: windows-latest\n", "    runs-on: [self-hosted, linux]\n"))
      end
      # a runner image GitHub substitutes is not the one the line names; a container changes the target the image gives
      expect_raises(CiCoverage::Unreadable, /plain literal/) do
        ci_jobs(CI_FIXTURE.sub("  cv:\n    runs-on: ubuntu-26.04\n", "  cv:\n    runs-on: ubuntu-${{ matrix.arch }}\n"))
      end
      expect_raises(CiCoverage::Unreadable, /container/) do
        ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    container: alpine:3.20\n"))
      end
    end

    it "credits a crystal spec line only when every word is a plain literal: no expansion, operator or glob" do
      # what the shell (or GitHub, before it) substitutes is not what the line says: quoted or not, it refuses
      {"crystal spec -D${{matrix.flag}} spec/whole_spec.cr", %(crystal spec -D"$FLAG" spec/whole_spec.cr),
       "crystal spec spec/whole_spec.cr -- --tag '~${{ matrix.t }}'", %(crystal spec spec/whole_spec.cr -- --tag "~$EXCL"),
       "crystal spec -Dx||true spec/whole_spec.cr", "crystal spec spec/*_spec.cr", "crystal spec spec/whole_spec.cr>log",
       "crystal spec `echo spec/whole_spec.cr`", %(crystal spec "spec/whole spec.cr")}.each do |line|
        expect_raises(CiCoverage::Unreadable, /plain literal/) { ci_jobs(CI_FIXTURE.sub("crystal spec spec/whole_spec.cr", line)) }
      end
      # its plain twin, quoted as the real ci.yml quotes it, is read
      job = ci_jobs(CI_FIXTURE.sub("crystal spec spec/whole_spec.cr", "crystal spec -Dlit_flag spec/whole_spec.cr -- --tag '~slow'"))[1]
      job.flags.should contain("lit_flag")
      job.paths.should eq(["spec/whole_spec.cr"])
      job.tags.should eq(["~slow"])
    end

    it "credits a step only when a failing crystal spec fails it: bash with -e, nothing that hides an exit code" do
      expect_raises(CiCoverage::Unreadable, /shell/) { ci_jobs(CI_FIXTURE.sub("        shell: bash\n", "")) } # pwsh on Windows
      expect_raises(CiCoverage::Unreadable, /shell/) { ci_jobs(CI_FIXTURE.sub("        shell: bash\n", "        shell: bash {0}\n")) }
      # a step that runs crystal spec holds nothing but what is read: any other line may hide its exit code
      {"set +e", "set +o errexit", "trap 'exit 0' EXIT", "export SPEC_X=1"}.each do |line|
        expect_raises(CiCoverage::Unreadable, /#{Regex.escape(line)}/) do
          ci_jobs(CI_FIXTURE.sub("          source setup.sh\n", "          source setup.sh\n          #{line}\n"))
        end
      end
      # a variable the compiler or the spec runner reads changes what a job builds or runs, wherever the job's
      # environment got it: CRYSTAL_OPTS joins every compile's flags, CRYSTAL_PATH moves what a require reads,
      # SPEC_SPLIT runs a fraction of the examples
      expect_raises(CiCoverage::Unreadable, /CRYSTAL_OPTS/) do
        ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    env:\n      CRYSTAL_OPTS: -Dcache_validation\n"))
      end
      expect_raises(CiCoverage::Unreadable, /SPEC_SPLIT/) do # a job's env
        ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    env:\n      SPEC_SPLIT: 0%2\n"))
      end
      expect_raises(CiCoverage::Unreadable, /SPEC_SPLIT/) do # a step's env
        ci_jobs(CI_FIXTURE.sub("      - name: cv\n", "      - name: cv\n        env:\n          SPEC_SPLIT: 1%2\n"))
      end
      expect_raises(CiCoverage::Unreadable, /SPEC_SPLIT/) do # an earlier step's $GITHUB_ENV
        ci_jobs(CI_FIXTURE.sub("      - uses: actions/checkout@v4\n",
          "      - uses: actions/checkout@v4\n      - run: echo \"SPEC_SPLIT=0%2\" >> \"$GITHUB_ENV\"\n"))
      end
      expect_raises(CiCoverage::Unreadable, /CRYSTAL_PATH/) do
        ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    env:\n      CRYSTAL_PATH: lib:vendor\n"))
      end
      # any other variable is the job's own (the Windows job writes LIB and INCLUDE to $GITHUB_ENV)
      ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    env:\n      LIB: x\n")).map(&.name).should contain("cv")
      expect_raises(CiCoverage::Unreadable, /defaults/) do
        ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    defaults:\n      run:\n        working-directory: sub\n"))
      end
      expect_raises(CiCoverage::Unreadable, /defaults/) { ci_jobs("defaults:\n  run:\n    shell: pwsh\n" + CI_FIXTURE) }
    end

    it "reads a file a crediting step sources: nothing but plain assignments, none of a variable that changes a run" do
      ci_jobs(CI_FIXTURE).map(&.name).should contain("linux") # the plain setup.sh is read and credited
      # a sourced file runs in the step's shell: whatever it may change of the run or hide of an exit code refuses
      {"set +e", "trap 'exit 0' EXIT", "alias crystal=true", "crystal() { :; }", "X=1; set +e", "X=1 true",
       "export CRYSTAL_OPTS=-Dcache_validation", "SPEC_SPLIT=0%2", "export LIB", "cd sub", "X=`echo y`",
       %(X="unclosed)}.each do |line|
        expect_raises(CiCoverage::Unreadable, /setup\.sh/) { ci_jobs(CI_FIXTURE, {"setup.sh" => SETUP_FIXTURE + line + "\n"}) }
      end
      # a variable that changes the run, wherever the file names it
      expect_raises(CiCoverage::Unreadable, /CRYSTAL_PATH/) do
        ci_jobs(CI_FIXTURE, {"setup.sh" => SETUP_FIXTURE + "X=\"$CRYSTAL_PATH\"\n"})
      end
      # a file it was not given to read
      expect_raises(CiCoverage::Unreadable, /other\.sh/) do
        ci_jobs(CI_FIXTURE.sub("          source setup.sh\n", "          source other.sh\n"))
      end
    end

    it "credits no job that may fail green or may not run: continue-on-error, a need of an uncredited job" do
      ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    continue-on-error: true\n")).map(&.name).should_not contain("cv")
      ci_jobs(CI_FIXTURE.sub("      - name: cv\n", "      - name: cv\n        continue-on-error: true\n"))
        .map(&.name).should_not contain("cv")
      ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    needs: [by_hand]\n")).map(&.name).should_not contain("cv")
      ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    continue-on-error: ${{ matrix.x }}\n")).map(&.name).should_not contain("cv")
      ci_jobs(CI_FIXTURE.sub("  cv:\n", "  cv:\n    needs: linux\n")).map(&.name).should contain("cv")
    end

    it "selects by Crystal's runner rule: any positive tag, and no excluded one" do
      ci = CI_FIXTURE.sub("crystal spec spec/whole_spec.cr", "crystal spec spec/whole_spec.cr -- --tag a --tag b --tag '~slow'")
      text = %(it "a", tags: "a" do\nend\nit "b", tags: "b" do\nend\nit "a slow", tags: ["a", "slow"] do\nend\nit "c", tags: "c" do\nend\n)
      ci_holes({"spec/whole_spec.cr" => text}, ci).should eq(["spec/whole_spec.cr:5"]) # a and b by tag, c by the fast run
      ci_holes({"spec/whole_spec.cr" => text.gsub(%("c"), %(["c", "slow"]))}, ci).should eq(["spec/whole_spec.cr:5", "spec/whole_spec.cr:7"])
    end
  end

  describe "the holes, one per route" do
    it "judges a one-line chain's later arms too: a flag chain or an example there is under its condition" do
      flag = macro_tags(%({ % for v in [1] %}{ % if v == 1 %} x { % else %}{ % if flag?(:linux) %} y { % end %}{ % end %}{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => flag}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:1"]) # the else, its flag arm
      example = macro_tags(%({ % for v in [1] %}{ % if v == 1 %} x { % else %} it "y" do end { % end %}{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => example}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:1"]) # the else, its example
    end

    it "a slow example in a file no unfiltered job names runs nowhere; the slow file a job runs whole is credited" do
      slow = %(describe "x" do\n  it "slow", tags: "slow" do\n  end\n  it "fast" do\n  end\nend\n)
      ci_holes({"spec/a_spec.cr" => slow}).should eq(["spec/a_spec.cr:2"])
      ci_holes({"spec/whole_spec.cr" => slow}).should be_empty
      ci_holes({"spec/listed_spec.cr" => slow}).should be_empty # the cv job has no tag filter
    end

    it "a slow tag on an enclosing describe, as a list, is the example's" do
      text = %(describe "x", tags: ["slow", "other"] do\n  context "y" do\n    it "z" do\n    end\n  end\nend\n)
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:3"])
    end

    it "a cv-only example in a file off the cv list runs nowhere; a directory on the list credits its files" do
      text = %({% if flag?(:cache_validation) %}\n  it "cv only" do\n  end\n{% end %}\n)
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:2"]) # the arm and its example
      ci_holes({"spec/listed_spec.cr" => text}).should be_empty
      ci_holes({"spec/dir/sub/b_spec.cr" => text}).should be_empty
      ci_holes({"spec/dirt/b_spec.cr" => text}).should eq(["spec/dirt/b_spec.cr:1", "spec/dirt/b_spec.cr:2"])
    end

    it "reads || and && and ! in a condition" do
      either = %({% if flag?(:verify_bounds) || flag?(:cache_validation) %}\n  it "checked" do\n  end\n{% end %}\n)
      ci_holes({"spec/a_spec.cr" => either}).size.should eq(2)
      ci_holes({"spec/listed_spec.cr" => either}).should be_empty
      neither = %({% if !flag?(:verify_bounds) && !flag?(:cache_validation) %}\n  it "plain" do\n  end\n{% end %}\n)
      ci_holes({"spec/listed_spec.cr" => neither}).should be_empty # the fast run builds it
    end

    it "an in-example arm the slow example's only job compiles out runs nowhere; its other arm is credited" do
      text = <<-CR
        it "oracle", tags: "slow" do
          {% unless flag?(:cache_validation) %}
            poison
          {% else %}
            checked
          {% end %}
        end
        CR
      ci_holes({"spec/listed_spec.cr" => text}).should eq(["spec/listed_spec.cr:2"])
      ci_holes({"spec/whole_spec.cr" => text}).should eq(["spec/whole_spec.cr:4"])
    end

    it "an elsif arm is the else of every arm before it" do
      text = %(it "x", tags: "slow" do\n  {% if flag?(:linux) %}\n    a\n  {% elsif flag?(:cache_validation) %}\n    b\n  {% else %}\n    c\n  {% end %}\nend\n)
      ci_holes({"spec/listed_spec.cr" => text}).should eq(["spec/listed_spec.cr:4", "spec/listed_spec.cr:6"])
    end

    it "a Windows-only example runs only where Windows runs it: not when slow" do
      text = %({% if flag?(:win32) %}\n  it "fast" do\n  end\n  it "slow", tags: "slow" do\n  end\n{% end %}\n)
      ci_holes({"spec/whole_spec.cr" => text}).should eq(["spec/whole_spec.cr:4"])
    end

    it "a flag only a job that may not run sets runs nowhere" do
      text = %({% if flag?(:hand_flag) %}\n  it "by hand" do\n  end\n{% end %}\n)
      ci_holes({"spec/off_spec.cr" => text}).should eq(["spec/off_spec.cr:1", "spec/off_spec.cr:2"])
    end

    it "an arm whose conditions contradict is compiled by no build" do
      text = %({% unless flag?(:cache_validation) %}\n  it "x" do\n    {% if flag?(:cache_validation) %} dead {% end %}\n  end\n{% end %}\n)
      ci_holes({"spec/listed_spec.cr" => text}).should eq(["spec/listed_spec.cr:3"])
    end

    it "knows the flags the compiler sets itself: debug in a spec build; the vendor's, which no runner fixes, refuses" do
      text = %(it "x" do\n  {% unless flag?(:debug) %} a {% end %}\nend\n)
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:2"])
      vendor = %(it "x" do\n  {% unless flag?(:unknown) || flag?(:pc) %} b {% end %}\nend\n)
      expect_raises(CiCoverage::Unreadable, /unknown/) { ci_holes({"spec/a_spec.cr" => vendor}) }
    end

    it "finds an arm for a platform no runner builds, as any other no job runs" do
      text = %(it "x" do\n  {% if flag?(:darwin) %}\n    mac\n  {% else %}\n    others\n  {% end %}\nend\n)
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:2"])
    end

    it "reads examples a {% for %} makes, and a condition on its loop variable as either" do
      text = <<-CR
        describe "x" do
          {% for v in [:a, :b] %}
            it "is {{ v.id }}", tags: "slow" do
              call(X::{{ v.id.capitalize }}.new{% if v == :a %}, extra: 1{% end %})
              {% if v == :a && flag?(:cache_validation) %} checked {% end %}
            end
          {% end %}
        end
        CR
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:3", "spec/a_spec.cr:5"])
      ci_holes({"spec/listed_spec.cr" => text}).should be_empty
    end

    it "judges a chain naming no flag like any other: an arm whose condition is never true is compiled by no build" do
      dead = macro_tags(%({ % if false %} it "dead" do end { % end %}\n))
      ci_holes({"spec/a_spec.cr" => dead}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:1"]) # the arm and its example
      ci_holes({"spec/a_spec.cr" => dead.sub("false", "true")}).should be_empty
      ci_holes({"spec/a_spec.cr" => macro_tags(%({ % if false %}\n  it "dead" do\n  end\n{ % else %}\n  it "live" do\n  end\n{ % end %}\n))})
        .should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:2"])
    end

    it "takes a {% for %} variable as each value its literal list gives, together across the arms around a unit" do
      never = macro_tags(%({ % for v in [:a] %}{ % if v == :b %}\n  it "never" do\n  end\n{ % end %}{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => never}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:2"])
      ci_holes({"spec/a_spec.cr" => never.sub("[:a]", "[:a, :b]")}).should be_empty
      # each arm is true in some iteration, both in none
      both = macro_tags(%({ % for v in [:a, :b] %}\n  { % if v == :a %}\n    { % if v == :b %}\n      it "never" do\n      end\n    { % end %}\n  { % end %}\n{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => both}).should eq(["spec/a_spec.cr:3", "spec/a_spec.cr:4"])
      # a tuple's element, a %w() list, an unless, an index pair
      rows = macro_tags(%({ % for row, i in [{"x", 0}, {"y", 1}] %}{ % for s in %w(p q) %}{ % unless row[1] == i && s != "r" %}\n  it "never" do\n  end\n{ % end %}{ % end %}{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => rows}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:2"])
      # a list it cannot read leaves its variable unknown: a condition reading it refuses
      expect_raises(CiCoverage::Unreadable, /X\.constants/) do
        ci_holes({"spec/a_spec.cr" => macro_tags(%({ % for v in X.constants %}{ % if v == :a %}\n  it "x" do\n  end\n{ % end %}{ % end %}\n))})
      end
    end

    it "compiles a {% for %} over an empty literal list zero times: every example and arm in it is a hole" do
      plain = macro_tags(%({ % for v in [] of Symbol %}\n  it "never" do\n  end\n{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => plain}).should eq(["spec/a_spec.cr:2"])
      ci_holes({"spec/a_spec.cr" => plain.sub("[] of Symbol", "[:a]")}).should be_empty
      nested = macro_tags(<<-CR)
        describe "x" do
          { % for v in [] of Symbol %}
            it "never" do
              { % if flag?(:linux) %} a { % end %}
            end
          { % end %}
        end
        CR
      ci_holes({"spec/a_spec.cr" => nested}).should eq(["spec/a_spec.cr:3", "spec/a_spec.cr:4"])
      ci_holes({"spec/a_spec.cr" => nested.sub("[] of Symbol", "[:a]")}).should be_empty
    end

    it "reads every macro block that names an example, whatever follows the word" do
      looped = macro_tags(%({ % for v in [:a, :b] %}\n  it {{ v.stringify }}, tags: "slow" do\n  end\n{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => looped}).should eq(["spec/a_spec.cr:2"])
      ci_holes({"spec/whole_spec.cr" => looped}).should be_empty
      begun = macro_tags(%({ % begin %}\n  it tags: "slow" do\n  end\n  it NAME, tags: "slow" do\n  end\n{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => begun}).should eq(["spec/a_spec.cr:2", "spec/a_spec.cr:4"])
      ci_holes({"spec/whole_spec.cr" => begun}).should be_empty
      # the slow tag on the describe around the loop
      outer = macro_tags(%(describe "x", tags: "slow" do\n  { % for v in [:a, :b] %}\n    it {{ v.stringify }} do\n    end\n  { % end %}\nend\n))
      ci_holes({"spec/a_spec.cr" => outer}).should eq(["spec/a_spec.cr:3"])
      # a tag glued to the code around it
      glued = macro_tags(%({ % for v in [1] %}{ % if v == 1 %}it "a" do end{ % else %}it "b" do end{ % end %}{ % end %}\n))
      ci_holes({"spec/a_spec.cr" => glued}).should eq(["spec/a_spec.cr:1", "spec/a_spec.cr:1"]) # the else, its example
    end

    it "takes no value a macro makes as a literal: a {{ }} in a tag, an argument but the description, a call's name refuses" do
      # the slow iteration's tag read as a literal would credit it to the fast run, which runs it nowhere
      [macro_tags(%({ % for t in ["slow", "fast"] %}\n  it "a { { t.id }}", tags: "{ { t.id }}" do\n  end\n{ % end %}\n)),
       macro_tags(%({ % for t in ["slow", "fast"] %}\n  it "a", tags: ["{ { t.id }}"] do\n  end\n{ % end %}\n)),
       macro_tags(%(describe "x", tags: "{ { "slow".id }}" do\n  it "y" do\n  end\nend\n)),
       # any other argument of a frame, and the name of a call with a block (it may be an example)
       macro_tags(%(it "x", { { "fo" + "cus" }}: true do\nend\n)),
       macro_tags(%(it "x", "file.cr", { { 1 }} do\nend\n)),
       macro_tags(%({ { EXAMPLE_METHOD.id }} "x", tags: "slow" do\nend\n))].each do |text|
        expect_raises(CiCoverage::Unreadable, /macro/) { ci_holes({"spec/a_spec.cr" => text}) }
      end
      # a {{ }} in the description only (the reader never uses it), the tag a literal: read and credited as written
      text = macro_tags(%(describe "{ { "d".id }}" do\n  { % for t in ["p", "q"] %}\n    it "a { { t.id }}", tags: "slow" do\n    end\n  { % end %}\nend\n))
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:3"])
      ci_holes({"spec/whole_spec.cr" => text}).should be_empty
    end

    it "passes over a macro block that names neither an example nor a flag: nothing in it to judge" do
      text = macro_tags(<<-CR)
        { % for n in %w(a b) %}
          def helper_{{ n.id }}
            {{ n }}
          end
        { % end %}
        { % for n in X.constants %}{ % if n == :a %}
          private def odd; end
        { % end %}{ % end %}
        it "x", tags: "slow" do
        end
        CR
      CiCoverage.units("spec/a_spec.cr", text).map(&.line).should eq([9])
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:9"])
      ci_holes({"spec/whole_spec.cr" => text}).should be_empty
    end

    it "takes a pending example (no block) as no example, and a CRLF file as its lines" do
      text = %(describe "x" do\r\n  it "later"\r\n  it "now", tags: "slow" do\r\n  end\r\nend\r\n)
      ci_holes({"spec/a_spec.cr" => text}).should eq(["spec/a_spec.cr:3"])
    end

    it "refuses a spec file it cannot parse, or a form it cannot judge" do
      expect_raises(CiCoverage::Unreadable, /spec\/a_spec.cr/) { ci_holes({"spec/a_spec.cr" => %(describe "x" do\n)}) }
      expect_raises(CiCoverage::Unreadable, /focus/) { ci_holes({"spec/a_spec.cr" => %(it "x", focus: true do\nend\n)}) }
      expect_raises(CiCoverage::Unreadable, /def/) { ci_holes({"spec/a_spec.cr" => %(def examples\n  it "x" do\n  end\nend\n)}) }
      # a macro definition runs where it is expanded: one naming an example or a flag is not read, so it refuses
      expect_raises(CiCoverage::Unreadable, /macro/) do
        ci_holes({"spec/a_spec.cr" => macro_tags(%(macro cv_arms\n  { % if flag?(:cache_validation) %}\n    x\n  { % end %}\nend\n))})
      end
      expect_raises(CiCoverage::Unreadable, /macro/) do
        ci_holes({"spec/a_spec.cr" => %(macro example(name)\n  it {{ name }} do\n  end\nend\n)})
      end
      expect_raises(CiCoverage::Unreadable, /receiver/) do # not the spec DSL this reads
        ci_holes({"spec/a_spec.cr" => %(Spec.describe "x" do\n  it "y" do\n  end\nend\n)})
      end
      expect_raises(CiCoverage::Unreadable, /env/) do
        ci_holes({"spec/a_spec.cr" => %({% if flag?(:cache_validation) && env("X") %}\n  it "x" do\n  end\n{% end %}\n)})
      end
      expect_raises(CiCoverage::Unreadable, /name/) do # a variable no enclosing {% for %} binds
        ci_holes({"spec/a_spec.cr" => %({% if flag?(name) %}\n  it "x" do\n  end\n{% end %}\n)})
      end
      expect_raises(CiCoverage::Unreadable, /skip_file/) do # a file only one build compiles
        ci_holes({"spec/a_spec.cr" => macro_tags(%({ % skip_file unless flag?(:cache_validation) %}\nit "x" do\nend\n))})
      end
      expect_raises(CiCoverage::Unreadable, /flag/) do
        ci_holes({"spec/a_spec.cr" => macro_tags(%({ % cv = flag?(:cache_validation) %}\n{ % if cv %}\n  it "x" do\n  end\n{ % end %}\n))})
      end
      expect_raises(CiCoverage::Unreadable, /has_constant/) do # a chain naming no flag: judged all the same
        ci_holes({"spec/a_spec.cr" => macro_tags(%({ % if CrymbleUI.has_constant?(:CacheValidation) %}\n  it "x" do\n  end\n{ % end %}\n))})
      end
      expect_raises(CiCoverage::Unreadable, /unclosed/) { ci_holes({"spec/a_spec.cr" => macro_tags(%(x = "{ % if flag?(:linux) %}"\n))}) }
      # a tag opener in a string is a tag; closed at a closer not its own it would swallow the code between: a slow
      # example in a fast-only file would disappear
      slow = %(it "slow", tags: "slow" do\nend\n)
      [%(X = "{ {"\n#{slow}Y = "}}"\n), %(X = "{ %"\n#{slow}Y = "%}"\n), %(X = "{ {"; #{slow.gsub('\n', "; ")}Y = "}}"\n),
       %(X = "{ %"; #{slow.gsub('\n', "; ")}Y = "%}"\n),
       %(X = "{ {"\n{ % if flag?(:cache_validation) %}\n  x\n{ % end %}\nY = "}}"\n)].each do |text| # a cv-only arm
        expect_raises(CiCoverage::Unreadable, /macro tag/) { ci_holes({"spec/a_spec.cr" => macro_tags(text)}) }
      end
    end
  end

  describe "this repository" do
    it "every spec example and flag arm runs in some job of its ci.yml" do
      holes = CI_COVERAGE_HOLES
      holes.map { |u| "#{u.file}:#{u.line} (#{u.kind})" }.should eq([] of String)
    end

    # The runner table is the reader's one fact it cannot take from ci.yml: each runner's fast run checks its own row
    # against the flags its compiler set for this binary.
    it "knows the target flags of the runner it runs on" do
      built = CiCoverage.built_flags
      CiCoverage::RUNNER_FLAGS.values.select { |row| (row & built).any? { |f| {"linux", "win32"}.includes?(f) } }
        .should eq([built])
    end
  end
end
