require "./ci_coverage"
# the step's seconds: the library's clock (spec code - the specs require this file - reads no other: tools/spec_clock.cr)
require "../src/core/clock"

# THE GATE TOOL (`tools/gate-plan.sh`; docs/plans/gate_plan.md, phase 1): every gate step's command comes from
# .github/workflows/ci.yml and from nowhere else. The gate of v1.13.1 took the cache-coherency file list from a second
# place, found none and ran the whole suite under the cache-coherency flags for 70 minutes; a tool that reads each
# command where CI reads it cannot make that mistake. It reads the steps through CiCoverage's step view (the one reader
# of ci.yml), lists them, prints the exact command lines (dry run) and runs them (run mode), and hands
# tools/cv-coherency.sh and tools/export-spec.sh their commands, so neither holds a copy.
#
# Which steps run here: every GATE step (CiCoverage::StepKind) of a job that runs on every push (no `if:`) on a runner
# of this platform; then the whole suite once more on the release tree (tools/export-spec.sh, the owner's rule: the
# private tree has files the release lacks; export-ignored, so on the release tree itself that row is PRIVATE-TREE,
# listed and not run). Listed, never run: SETUP steps (CI's machine), the jobs CI runs by hand (a job `if:` that holds
# `github.event_name == 'workflow_dispatch'` as a term of a plain conjunction), and those of another platform (the
# Windows job). Refused (exit 3): a step of an unknown shape in a job that runs here, any other job condition, a
# matrix. Every step that runs here always runs: nothing is derived away (the plan's phase 2 is on hold).
#
# A step runs as GitHub's Linux runner runs it, as far as a local run can: its `run:` text with GitHub's flags for its
# shell - `bash -e -c TEXT` for a step with no `shell:` (GitHub: `bash -e {0}`), `bash --noprofile --norc -eo pipefail
# -c TEXT` for `shell: bash` (GitHub: the same flags on {0}) - in the repository root, with the workflow's, the job's
# and the step's `env:`, one step after another (one compile at a time; a second run of the tool in the same tree at
# once is refused, exit 75), behind the memory wrapper of its class. Not as on GitHub: the text runs with -c, not
# from a script file; in this machine's environment (no GITHUB_* variables, no CI=true; `crystal` as found on PATH,
# named by `crystal --version` in the output).
#
# THE TIME LIMIT is ci.yml's own `timeout-minutes` (one owner, no list of the tool's): the step's, else its job's, else
# GitHub's default for a job (GITHUB_MINUTES, 360); the release-tree run takes its whole-suite step's. A job's limit
# bounds each of its steps alone here (on GitHub it bounds their sum). `--timeout-factor F` scales every limit for a
# slower machine (default 1). The meter ends a step at its limit with its whole process tree; the step is red, "timed
# out after N s" in the summary and the cost record, and the rest still run. The limit counts from the step's start:
# a wrapper's wait for memory before it is not in it. A hung step held the gate of 2026-12-13 for 3.5 hours.
#
# THE TOOL RUNS AS A BUILT PROGRAM (tools/gate-plan.sh builds it into temp/gate-plan/), never under `crystal run`:
# the snap's compiler runs a program under the snap's AppArmor profile, and every step would inherit it - a snap
# command a step starts (shards, the stock crystal) then finds each file the step opened for it (a log it writes to)
# replaced by /dev/null. On 2026-12-13 that hung the release-tree run's `shards install` for 3.5 hours and emptied
# the scorecard's build log. The run mode refuses under such a profile (tools/gate_plan/cli.cr, `refusal` below).
# A failed build of the tool exits 4 there (gate-plan.sh), never 1: that is "a step was red".
#
# The memory class is a step's measured cost, never its syntax: a step runs behind `--heavy-wrapper` (whole-suite)
# unless the cost record holds a GREEN latest run of the same command (its text, shell and env, and the same `crystal
# --version`) whose measured peak is at or under `--small-cap-mb N`; then behind `--light-wrapper`. N is the largest
# MEASURED peak a small step may have, chosen by the caller (none given: no step is small). The record does not know
# whether a run found the compiler's cache warm or cold, and a cold compile peaks higher than a warm one, and the
# recorded peak is the largest single process while a step that nests a compiler holds more at once: N must leave the
# light wrapper's budget headroom for both (docs/TESTING.md gives the factors measured here). A fresh clone has no record,
# so every step runs whole-suite the first time; a changed command, a red run or another compiler is unmeasured
# again; a record line that cannot be read (cut short, two run together) makes the whole record untrusted for that
# run (one line on stderr), so no older record decides. The wrappers are whatever the caller hands in: the tool does
# not know what they do, and whether one contains the step's memory (a cap that kills it) or only reserves a share
# of the machine's is the wrapper's property, not the tool's.
# Each step runs through the meter (tools/gate_plan/meter.cr, built into temp/gate-plan/): its peak is the step's own -
# the largest resident set of any single process of its tree (exact; where two large processes live at once, the
# step's total exceeds it). Each run appends a line to temp/gate-plan/costs.tsv (git-ignored): the time, the commit,
# the step, its exit, its seconds (wall clock under the machine's load, not a measurement), the peak in MiB, `crystal
# --version` and the command it ran.
#
# Exit: 0 listed / printed / every run step green; 1 a step failed or was not run; 2 usage (an unknown step, a
# missing wrapper); 3 ci.yml (or the cost record) cannot be read as the gate needs it (then nothing runs); 75 another
# run of the tool holds this tree's lock (temp/gate-plan/lock).
module GatePlan
  # DECLARED (plan, 5 item 5): the by-hand job whose one gate step, of the shape REPLACED_SHAPES, runs here in place of
  # the one credited step of that shape. ci.yml's `scorecard-parity` runs tools/scorecard.sh under callgrind - the
  # budgets' gated instruction count needs it - where the Linux job runs `--no-cpu` (a hosted runner has no
  # perf_event). Any other gate step in that job, or not exactly one step to replace, refuses (exit 3).
  LOCAL_JOB       = "scorecard-parity"
  REPLACED_SHAPES = Set{["tools/scorecard.sh"]}

  # The term of a job's `if:` that means "CI runs this job by hand"
  BY_HAND = "github.event_name == 'workflow_dispatch'"

  # The release tree's run of the whole-suite step (tools/export-spec.sh reads its arguments with --whole-suite-args)
  RELEASE_TREE = "release-tree"
  EXPORT_SPEC  = "tools/export-spec.sh"

  # GitHub's Linux runner: a step with no `shell:`, and one with `shell: bash` (its workflow syntax, steps[*].shell)
  DEFAULT_SHELL = %w(bash -e -c)
  # GitHub's limit of a job (and so of each of its steps) without `timeout-minutes`, in minutes
  GITHUB_MINUTES = 360

  # A GitHub expression's brackets (spelled so that no reader of macro tags takes them for one)
  EXPRESSION_OPEN  = "$" + "{" * 2
  EXPRESSION_CLOSE = "}" * 2

  # A cost record's exit field for a step the meter ended at its limit
  TIMED_OUT = /\Atimed out after \d+ s\z/

  # A cost record's time field: the step's end as the meter wrote it, RFC 3339 in UTC; "-" where the meter wrote none
  # (it did not end: its wrapper ended first), as the peak field is then
  RECORD_TIME = /\A\d\d\d\d-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z\z/
  BASH_SHELL    = %w(bash --noprofile --norc -eo pipefail -c)

  LEDGER        = File.join("temp", "gate-plan", "costs.tsv")
  LEDGER_HEADER = %w(time commit step exit seconds peak_rss_mb compiler command)
  LOCK          = File.join("temp", "gate-plan", "lock")
  PEAK          = File.join("temp", "gate-plan", "peak")
  LOCKED        = 75

  # The meter, built from the tool's own source into the tool's tree
  METER_SOURCE = File.join(__DIR__, "gate_plan", "meter.cr")
  METER        = File.expand_path(File.join("..", "temp", "gate-plan", "meter"), __DIR__)
  # the source the meter at METER was built from, kept beside it: a meter whose source differs is built again
  METER_BUILT_FROM = "#{METER}.source.cr"

  enum State
    Gate
    Setup
    Replaced
    ByHand
    OtherPlatform
    PrivateTree

    def label : String
      {"GATE", "SETUP", "REPLACED", "BY-HAND", "OTHER-PLATFORM", "PRIVATE-TREE"}[value]
    end
  end

  # One row of the gate: a ci.yml step (or the release-tree run), what the gate does with it, and for a GATE row what
  # it runs: `text` in `shell` with `env`; `whole_suite` a `crystal spec` of the whole suite (the release-tree pairing)
  # `minutes` its time limit as ci.yml names it (timeout-minutes); nil where ci.yml names none (GitHub's default)
  record Row, state : State, id : String, text : String, env : Array({String, String}), shell : Array(String),
    whole_suite : Bool, note : String, step : CiCoverage::Step?, minutes : Int32? = nil do
    def command : String
      step.try(&.lines.join(" ; ")) || text
    end

    # What runs after the wrapper (and the meter)
    def invocation : Array(String)
      vars = env.empty? ? [] of String : ["env"] + env.map { |(k, v)| "#{k}=#{v}" }
      vars + shell + [text]
    end

    # The cost record's key: the command as it runs, on one line
    def key : String
      invocation.inspect
    end

    # Its limit in seconds, scaled by `factor` (at least 1 s)
    def limit(factor : Float64) : Int32
      Math.max(1, ((minutes || GITHUB_MINUTES) * 60 * factor).ceil.to_i)
    end

    # Its limit as --list, --dry-run and --run show it: marked where it is only GitHub's default (six hours, no hang
    # guard of the gate's: whether ci.yml gains one is the owner's)
    def limit_text(factor : Float64) : String
      "limit #{limit(factor)} s#{minutes ? "" : " (GitHub's default: ci.yml names none)"}"
    end
  end

  # Raised when ci.yml cannot be read as the gate needs it (exit 3), or for a usage error (exit 2)
  class Refused < Exception
    getter code : Int32

    def initialize(message : String, @code = 3)
      super(message)
    end
  end

  # Every step of `ci` as a row, in ci.yml's order; `release_tree` whether tools/export-spec.sh is in the tree
  def self.rows(ci : String, release_tree : Bool = true) : Array(Row)
    steps = CiCoverage.steps(ci)
    here = CiCoverage.built_flags
    steps.each do |step|
      raise Refused.new("ci.yml: job #{step.job} has a matrix: it runs once a combination, which the gate cannot") if step.job_node["strategy"]?.try(&.["matrix"]?)
    end
    local = steps.select { |s| s.job == LOCAL_JOB && s.kind.gate? }
    unless local.size == 1 && local[0].shapes == REPLACED_SHAPES
      raise Refused.new("ci.yml: the gate steps of job #{LOCAL_JOB} are #{local.map(&.id).join(", ").presence || "none"}: exactly " \
                        "one, of shape #{REPLACED_SHAPES.map(&.join(" ")).join(", ")}, runs here in place of the credited " \
                        "step of that shape (DECLARED: GatePlan::LOCAL_JOB, the plan's 5 item 5)")
    end
    instead = local[0]
    replaced = 0
    rows = steps.flat_map do |step|
      platform = step.platform
      if !step.job_credited
        unless by_hand?(step.job_node)
          raise Refused.new("ci.yml: job #{step.job} runs under a condition (`if:` #{step.job_node["if"]?.try(&.raw).inspect}, " \
                            "continue-on-error or a need of such a job) other than by hand (#{BY_HAND}): whether CI " \
                            "runs it cannot be read")
        end
        next [] of Row if step.id == instead.id
        next [Row.new(State::ByHand, step.id, step.run || "", step.env, [] of String, false, "CI runs this job by hand (#{BY_HAND})", step)]
      end
      raise Refused.new("ci.yml: job #{step.job} runs on #{step.job_node["runs-on"]?}, whose platform is not known") unless platform
      unless platform.subset_of?(here)
        next [Row.new(State::OtherPlatform, step.id, step.run || "", step.env, [] of String, false, "runs on #{step.job_node["runs-on"]}: not on this platform", step)]
      end
      case step.kind
      in .setup? then [Row.new(State::Setup, step.id, step.run || "", step.env, [] of String, false, "CI's machine: not run here", step)]
      in .other? then raise Refused.new("ci.yml: step #{step.id} is neither a gate command (#{shapes(CiCoverage::GATE_SHAPES)}) nor set-up (#{shapes(CiCoverage::SETUP_SHAPES)}); add its shape to tools/ci_coverage.cr")
      in .gate?
        if step.shapes == REPLACED_SHAPES
          replaced += 1
          [Row.new(State::Replaced, step.id, step.run.not_nil!, step.env, [] of String, false, "runs as #{instead.id}", step), gate_row(instead, here)]
        else
          row = gate_row(step, here)
          next [row] unless row.whole_suite
          release = if release_tree
                      Row.new(State::Gate, "#{RELEASE_TREE}/#{step.id}", EXPORT_SPEC, Array({String, String}).new, DEFAULT_SHELL, false,
                        "the whole suite on the release tree (git archive HEAD)", nil, row.minutes)
                    else
                      Row.new(State::PrivateTree, "#{RELEASE_TREE}/#{step.id}", EXPORT_SPEC, Array({String, String}).new, [] of String, false,
                        "#{EXPORT_SPEC} is export-ignored (.gitattributes): the release-tree run is the private tree's only", nil)
                    end
          [row, release]
        end
      end
    end
    unless replaced == 1
      raise Refused.new("ci.yml: #{replaced} credited steps of shape #{REPLACED_SHAPES.map(&.join(" ")).join(", ")} for " \
                        "#{instead.id} to replace; it replaces exactly one (DECLARED: GatePlan::LOCAL_JOB)")
    end
    rows.group_by(&.id).each { |id, same| raise Refused.new("ci.yml: two steps are #{id}") if same.size > 1 }
    whole = rows.select { |r| r.state.gate? && r.whole_suite }.map(&.id)
    unless whole.size == 1
      raise Refused.new("ci.yml: #{whole.size} steps run a whole-suite `crystal spec` here (#{whole.join(", ")}); the " \
                        "release-tree run takes exactly one, and a step meant to run a file list names none")
    end
    rows
  end

  # A job CI runs by hand: its `if:` a plain conjunction (no `||`, no parentheses) with the term BY_HAND
  private def self.by_hand?(job : YAML::Any) : Bool
    cond = job["if"]?.try(&.as_s?).try(&.strip.lchop(EXPRESSION_OPEN).rchop(EXPRESSION_CLOSE)) || return false
    return false if cond.includes?("||") || cond.includes?('(')
    cond.split("&&").map(&.strip).includes?(BY_HAND)
  end

  private def self.shapes(list : Array(Array(String))) : String
    list.map(&.join(" ")).join(", ")
  end

  # A step the gate runs: refused when it cannot run here as CI runs it
  private def self.gate_row(step : CiCoverage::Step, here : Set(String)) : Row
    shell = step.node["shell"]?
    problem = if step.node["if"]? || step.node["continue-on-error"]?
                "has a condition (`if:` or continue-on-error)"
              elsif !step.platform.try(&.subset_of?(here))
                "runs on #{step.job_node["runs-on"]?}, not on this platform"
              elsif step.job_node["defaults"]? || step.job_node["container"]? || step.node["working-directory"]?
                "sets defaults, a container or a working directory"
              elsif shell && shell.as_s? != "bash"
                "runs in shell #{shell}"
              elsif (step.run || "").includes?(EXPRESSION_OPEN) || step.env.any? { |(_, v)| v.includes?(EXPRESSION_OPEN) }
                "holds a GitHub expression (#{EXPRESSION_OPEN} ... #{EXPRESSION_CLOSE}), which only CI can expand"
              end
    raise Refused.new("ci.yml: gate step #{step.id} #{problem}") if problem
    Row.new(State::Gate, step.id, step.run.not_nil!, step.env, shell ? BASH_SHELL : DEFAULT_SHELL, step.whole_suite?, "",
      step, minutes(step))
  end

  # A step's limit in minutes: its `timeout-minutes`, else its job's; nil when neither names one (GitHub's default)
  private def self.minutes(step : CiCoverage::Step) : Int32?
    {step.node, step.job_node}.each do |node|
      next unless value = node["timeout-minutes"]?
      return value.as_i?.try { |n| n.to_i32 if n > 0 } ||
        raise Refused.new("ci.yml: #{step.id}: timeout-minutes #{value.raw.inspect} is no whole number of minutes > 0")
    end
    nil
  end

  # Why run mode refuses under the AppArmor label `label` (/proc/self/attr/current's text), nil when it does not: under
  # a snap's profile (snap.*) every step would inherit it, and a snap command a step starts finds each file the step
  # opened for it replaced by /dev/null. `built`: tools/gate-plan.sh started this process (the program it builds; the
  # script says so in GATE_PLAN_FROM_SCRIPT, since tool code names its own executable nowhere); when
  # it did not (a `crystal run` of the snap's compiler puts its program under the profile), the script is the way.
  def self.refusal(label : String, built : Bool) : String?
    label = label.strip
    return nil unless label.starts_with?("snap.")
    "gate-plan: this process runs under the AppArmor profile #{label}: steps started from it would lose their files (a " \
    "snap command a step starts finds each file the step opened for it replaced by /dev/null) - start it from a shell " \
    "outside the snap#{built ? "" : ", through tools/gate-plan.sh (not with `crystal run`)"}"
  end

  # What the cost record says for this call's compiler: `peaks` the measured peak (MiB) of each command key - its latest
  # record's with this compiler, nil when that one did not run green (red, killed, timed out, no peak); `others` the
  # compiler of the latest record of a key that has none with this one (the note names both); `untrusted` when a line
  # of the record cannot be read (then both are empty).
  record Measured, compiler : String, peaks : Hash(String, Int64?), others : Hash(String, String), untrusted : Bool do
    def self.none(compiler : String) : Measured
      new(compiler, {} of String => Int64?, {} of String => String, false)
    end
  end

  # The record read for `compiler`. Untrusted, with one line on `error`, when a line of it cannot be read: a line cut
  # short (the file does not end with a line end) or two run together hides which record is latest.
  def self.measured(root : String, compiler : String, error : IO) : Measured
    file = File.join(root, LEDGER)
    peaks = {} of String => Int64?
    others = {} of String => String
    return Measured.none(compiler) unless File.exists?(file)
    text = File.read(file)
    lines = text.lines
    header = lines.shift?.try(&.split('\t'))
    unless header == LEDGER_HEADER
      raise Refused.new("#{LEDGER}: written by another version of the tool (its header is not #{LEDGER_HEADER.join(" ")}): move it away")
    end
    col = ->(name : String) { LEDGER_HEADER.index!(name) }
    lines.each_with_index do |line, i|
      f = line.split('\t')
      unless (i < lines.size - 1 || text.ends_with?('\n')) && readable?(f)
        error.puts "gate-plan: #{LEDGER}: line #{i + 2} cannot be read (cut short, or two records run together): no record " \
                   "is trusted, every step runs whole-suite; mend or remove the line"
        return Measured.new(compiler, peaks.clear, others.clear, true)
      end
      key = f[col.call("command")]
      unless f[col.call("compiler")] == compiler
        others[key] = f[col.call("compiler")]
        next
      end
      peak = f[col.call("peak_rss_mb")].to_i64?
      peaks[key] = f[col.call("exit")] == "0" ? peak : nil
    end
    Measured.new(compiler, peaks, others, false)
  end

  # A record line as `run` writes it: every field, numbers where numbers go, the command a whole inspected array
  private def self.readable?(f : Array(String)) : Bool
    return false unless f.size == LEDGER_HEADER.size
    get = ->(name : String) { f[LEDGER_HEADER.index!(name)] }
    peak = get.call("peak_rss_mb")
    command = get.call("command")
    outcome = get.call("exit")
    (get.call("time") == "-" || get.call("time").matches?(RECORD_TIME)) && (outcome.to_i? != nil || outcome.matches?(TIMED_OUT)) &&
      get.call("seconds").to_f? != nil && (peak == "-" || peak.to_i64? != nil) &&
      command.starts_with?("[\"") && command.ends_with?("\"]")
  end

  # Whether a GATE row runs whole-suite: no cap handed in, or no green measured peak of its own at or under it
  private def self.heavy?(row : Row, measured : Measured, cap : Int64?) : Bool
    return true unless cap
    peak = measured.peaks[row.key]?
    peak.nil? || peak > cap
  end

  private def self.class_note(row : Row, measured : Measured, cap : Int64?) : String
    return "no cap handed in (--small-cap-mb)" unless cap
    return "the record is untrusted for this run (a line of it cannot be read)" if measured.untrusted
    unless measured.peaks.has_key?(row.key)
      other = measured.others[row.key]?
      return "no record of this command" unless other
      # the class is keyed by the compiler: a caller whose PATH finds another one has no record of its own
      return "recorded with #{other}, this call uses #{measured.compiler}: unmeasured with this compiler"
    end
    peak = measured.peaks[row.key]
    peak ? "measured #{peak} MiB" : "its latest record is red or has no peak"
  end

  USAGE = <<-TEXT
    Usage: tools/gate-plan.sh [--root DIR] MODE   (docs/TESTING.md; the header of tools/gate_plan.cr)
      --list [--small-cap-mb N] [--timeout-factor F]
                                   every step of ci.yml: state, memory class, id, command, note (its class and its
                                   time limit); a footer says what the class is made of and what is not as on GitHub
      --dry-run --heavy-wrapper W --light-wrapper W [--small-cap-mb N] [--timeout-factor F] [STEP...]
                                   the exact command line of each gate step (all, or the named ones)
      --run --heavy-wrapper W --light-wrapper W [--small-cap-mb N] [--timeout-factor F] [--stop-on-failure] [STEP...]
                                   run them, in ci.yml's order; a red step is reported and the rest still run; a step
                                   still running at its time limit is killed with its whole process tree (red: "timed
                                   out after N s")
      --command STEP               the step's run text as ci.yml writes it
      --spec-files STEP            its `crystal spec` command's arguments, one a line; refused when it names no file
      --whole-suite-args           the arguments of the one whole-suite `crystal spec` command this platform runs
    STEP is JOB/NAME as --list prints it. A wrapper is words put in front of a step (may be empty: ""); whether it caps
    the step's memory is the wrapper's property, not the tool's. N is the largest MEASURED peak (MiB) a small step may
    have: a step runs behind the light wrapper only when its own green record peaked at or under N. The record does
    not know whether the compiler's cache was warm, so choose N with headroom for a cold compile under the light
    wrapper's budget. A step's time limit is ci.yml's timeout-minutes (the step's, else its job's, else GitHub's 360,
    marked so) times F (default 1: a slower machine hands in more).
    Exit: 0 every step run green; 1 a step red or not run; 2 a usage error; 3 refused (ci.yml unreadable for the gate,
    run mode under a snap's profile); 4 the tool does not build (tools/gate-plan.sh); 75 another run in this tree.
    TEXT

  def self.main(args : Array(String), root : String, output : IO, error : IO) : Int32
    mode = nil.as(String?)
    target = nil.as(String?)
    heavy = light = nil.as(Array(String)?)
    cap = nil.as(Int64?)
    factor = 1.0
    stop = false
    named = [] of String
    i = 0
    while i < args.size
      case a = args[i]
      when "--list", "--dry-run", "--run", "--whole-suite-args"
        raise Refused.new("one mode at a time", 2) if mode
        mode = a
      when "--command", "--spec-files"
        raise Refused.new("one mode at a time", 2) if mode
        mode, target = a, (args[i += 1]? || raise Refused.new("#{a} needs a step", 2))
      when "--root"            then root = args[i += 1]? || raise Refused.new("--root needs a directory", 2)
      when "--heavy-wrapper"   then heavy = (args[i += 1]? || raise Refused.new("#{a} needs words", 2)).split
      when "--light-wrapper"   then light = (args[i += 1]? || raise Refused.new("#{a} needs words", 2)).split
      when "--small-cap-mb"
        cap = args[i += 1]?.try(&.to_i64?).try { |n| n if n > 0 } || raise Refused.new("--small-cap-mb needs a number of MiB > 0", 2)
      when "--timeout-factor"
        factor = args[i += 1]?.try(&.to_f?).try { |f| f if f > 0 && f.finite? } || raise Refused.new("--timeout-factor needs a number > 0", 2)
      when "--stop-on-failure" then stop = true
      when "-h", "--help"
        output.puts USAGE
        return 0
      else
        raise Refused.new("unknown option #{a}", 2) if a.starts_with?("--")
        named << a
      end
      i += 1
    end
    raise Refused.new("no mode given", 2) unless mode
    root = File.expand_path(root) # the step runs in it, the meter's peak file is named from it
    raise Refused.new("step names are for --dry-run and --run", 2) unless named.empty? || {"--dry-run", "--run"}.includes?(mode)
    raise Refused.new("--small-cap-mb is for --list, --dry-run and --run", 2) if cap && !{"--list", "--dry-run", "--run"}.includes?(mode)
    raise Refused.new("--timeout-factor is for --list, --dry-run and --run", 2) if factor != 1.0 && !{"--list", "--dry-run", "--run"}.includes?(mode)
    ci = File.join(root, ".github", "workflows", "ci.yml")
    rows = rows(File.read(ci), File.exists?(File.join(root, EXPORT_SPEC)))
    case mode
    when "--list"
      compiler = first_line("crystal", ["--version"], root)
      peaks = cap ? measured(root, compiler, error) : Measured.none(compiler)
      rows.each do |r|
        klass = r.state.gate? ? (heavy?(r, peaks, cap) ? "whole-suite" : "small") : "-"
        note = r.state.gate? ? [r.note.presence, class_note(r, peaks, cap), r.limit_text(factor)].compact.join("; ") : r.note
        output.puts [r.state.label, klass, r.id, r.command, note].join('\t')
      end
      output.puts <<-TEXT
        # class: whole-suite (--heavy-wrapper) unless the latest record of the step's own command in #{LEDGER} (keyed by
        #   its text, shell and env, and `crystal --version`: a changed command is unmeasured again) ran green and peaked
        #   at or under --small-cap-mb N, the largest measured peak a small step may have (#{cap ? "here #{cap} MiB" : "none given: no step is small"});
        #   then small (--light-wrapper). A fresh clone has no record: every step runs whole-suite the first time. The
        #   peak: the step's largest single process (its total exceeds it where two large ones live at once); the
        #   record does not know a warm compiler cache from a cold one: N needs headroom for both. An N as large as
        #   the light wrapper's budget lets a small step exceed it (killed where the wrapper caps, overdrawn where not).
        # limit: ci.yml's timeout-minutes (the step's, else its job's, else GitHub's #{GITHUB_MINUTES}) x --timeout-factor
        #   (here #{factor}); a step still running at it is killed with its whole process tree.
        # not as on GitHub: a job's timeout-minutes bounds each of its steps alone (on GitHub their sum); a step runs
        #   in this machine's environment (no GITHUB_* variables, no CI=true, `crystal` as found on PATH) as `bash -e
        #   -c TEXT` (no shell:) or `bash --noprofile --norc -eo pipefail -c TEXT` (shell: bash), where GitHub runs
        #   the same flags on a script file.
        TEXT
      0
    when "--command"
      row = rows.find { |r| r.id == target } || raise Refused.new("no step #{target} in #{ci}", 2)
      output.print row.text
      output.puts unless row.text.ends_with?('\n')
      0
    when "--spec-files", "--whole-suite-args"
      words = spec_words(rows, mode, target, ci)
      words.each { |w| output.puts w }
      0
    else
      raise Refused.new("#{mode} needs --heavy-wrapper and --light-wrapper (\"\" for none)", 2) unless heavy && light
      named.each do |id|
        row = rows.find { |r| r.id == id } || raise Refused.new("no step #{id} in #{ci}", 2)
        raise Refused.new("#{id} is no step the gate runs here (#{row.state.label})", 2) unless row.state.gate?
      end
      gate = rows.select { |r| r.state.gate? && (named.empty? || named.includes?(r.id)) }
      if mode == "--dry-run"
        compiler = first_line("crystal", ["--version"], root)
        peaks = cap ? measured(root, compiler, error) : Measured.none(compiler)
        output.puts "# run mode puts the meter (tools/gate_plan/meter.cr, built into temp/gate-plan/) between the wrapper " \
                    "and each command; it ends a step at its limit"
        gate.each do |r|
          whole = heavy?(r, peaks, cap)
          output.puts "# #{r.id} (#{whole ? "whole-suite" : "small"}: #{class_note(r, peaks, cap)}; #{r.limit_text(factor)})"
          output.puts Process.quote((whole ? heavy : light) + r.invocation)
        end
        0
      else
        run(rows, gate, root, heavy, light, cap, factor, stop, output, error)
      end
    end
  rescue e : Refused
    error.puts "gate-plan: #{e.message}"
    error.puts USAGE if e.code == 2
    e.code
  rescue e : CiCoverage::Unreadable | YAML::ParseException | File::Error
    error.puts "gate-plan: #{e.message}"
    3
  end

  # The arguments of a step's one `crystal spec` command
  private def self.spec_words(rows : Array(Row), mode : String, target : String?, ci : String) : Array(String)
    row = if mode == "--whole-suite-args"
            rows.find! { |r| r.state.gate? && r.whole_suite }
          else
            rows.find { |r| r.id == target } || raise Refused.new("no step #{target} in #{ci}", 2)
          end
    step = row.step || raise Refused.new("#{row.id} runs no `crystal spec` of ci.yml")
    commands = step.spec_commands
    raise Refused.new("#{row.id} holds #{commands.size} `crystal spec` commands, not one") unless commands.size == 1
    words = commands[0]
    if mode == "--spec-files" && step.whole_suite?
      raise Refused.new("#{row.id} names no spec file: a run of it is the whole suite, never a file list")
    end
    words
  end

  # Runs the `gate` rows one after another, holding this tree's lock; 1 when one failed or was not run. The summary
  # names every row of `rows` it did not run, with the reason.
  private def self.run(rows : Array(Row), gate : Array(Row), root : String, heavy : Array(String), light : Array(String),
                       cap : Int64?, factor : Float64, stop : Bool, output : IO, error : IO) : Int32
    Dir.mkdir_p(File.join(root, "temp", "gate-plan"))
    File.open(File.join(root, LOCK), "a") do |lock|
      begin
        lock.flock_exclusive(blocking: false)
      rescue IO::Error
        raise Refused.new("another run of the tool holds #{LOCK}: one run at a time", LOCKED)
      end
      compiler = first_line("crystal", ["--version"], root)
      peaks = measured(root, compiler, error) # refuses a record of another version before anything runs
      peaks = Measured.none(compiler) unless cap
      meter = meter(output)
      commit = first_line("git", ["rev-parse", "--short", "HEAD"], root)
      commit += "+uncommitted" unless first_line("git", ["status", "--porcelain"], root) == "-"
      output.puts "gate-plan: #{gate.size} steps, #{compiler}, commit #{commit}"
      ledger = File.join(root, LEDGER)
      File.write(ledger, LEDGER_HEADER.join('\t') + "\n") unless File.exists?(ledger)
      peak_file = File.join(root, PEAK)
      results = {} of String => String
      gate.each do |r|
        if stop && results.values.any? { |v| v != "ok" }
          results[r.id] = "not run (stopped at a red step)"
          next
        end
        whole = heavy?(r, peaks, cap)
        limit = r.limit(factor)
        argv = (whole ? heavy : light) + [meter, peak_file, limit.to_s] + r.invocation
        output.puts "== #{r.id} (#{whole ? "whole-suite" : "small"}: #{class_note(r, peaks, cap)}; #{r.limit_text(factor)}): #{Process.quote(argv)}"
        File.delete?(peak_file)
        started = CrymbleUI::Clock.now
        code = begin
          status = Process.run(argv[0], argv[1..], chdir: root, output: output, error: error)
          status.exit_code? || 128 + (status.exit_signal?.try(&.value) || 0)
        rescue e : IO::Error | File::Error
          error.puts "gate-plan: #{r.id}: #{e.message}"
          127
        end
        seconds = (CrymbleUI::Clock.now - started).total_seconds.round(1)
        # the meter's lines (tools/gate_plan/meter.cr): the largest single process, KiB; "timeout" when it ended the step
        # at its limit, else "ended"; the step's end, RFC 3339 in UTC - read by the meter, a program of its own (this
        # file reads no clock but the library's). No file, or no time in it: the meter did not end (its wrapper ended
        # first), and the record says "-" for both; a meter of another format is never run (`meter`).
        meter_lines = (File.read_lines(peak_file) rescue [] of String)
        largest = meter_lines[0]?.try(&.strip.to_i64?)
        mb = largest ? (largest // 1024).to_s : "-"
        timed_out = meter_lines[1]?.try(&.strip) == "timeout"
        now = meter_lines[2]?.try(&.strip).try { |t| t if t.matches?(RECORD_TIME) } || "-"
        outcome = timed_out ? "timed out after #{limit} s" : code.to_s
        File.open(ledger, "a") do |f|
          f.puts [now, commit, r.id, outcome, seconds, mb, compiler, r.key].join('\t')
        end
        results[r.id] = if timed_out
                          outcome
                        else
                          code == 0 ? "ok" : "exit #{code}"
                        end
        output.puts "== #{r.id}: #{results[r.id]}, #{seconds} s, peak #{mb} MiB (its largest single process)"
      end
      File.delete?(peak_file)
      output.puts "gate-plan: results (cost record: #{LEDGER})"
      gate.each { |r| output.puts "  #{r.id}: #{results[r.id]}" }
      rows.each do |r|
        next if gate.includes?(r)
        output.puts "  #{r.id}: not run here (#{r.state.gate? ? "not named" : "#{r.state.label}: #{r.note}"})"
      end
      results.values.all?("ok") ? 0 : 1
    end
  end

  # The meter's executable (tools/gate_plan/meter.cr), built when it is missing or older than its source
  private def self.meter(output : IO) : String
    # built again unless the meter at METER was built from this very source (its copy beside it): a meter of another
    # format (an older binary, a file time that lies) never pairs with this tool. Not at every call: a build is ~2 s.
    source = File.read(METER_SOURCE)
    unless File.exists?(METER) && (File.read(METER_BUILT_FROM) rescue nil) == source
      Dir.mkdir_p(File.dirname(METER))
      built = "#{METER}.#{Process.pid}"
      output.puts "gate-plan: building the meter (#{METER_SOURCE})"
      File.write("#{built}.cr", source) # the very text compiled is the one recorded
      status = Process.run("crystal", ["build", "#{built}.cr", "-o", built], output: output, error: output)
      unless status.success?
        File.delete?("#{built}.cr")
        raise Refused.new("the meter (#{METER_SOURCE}) does not build: crystal build exit #{status.exit_code?}")
      end
      File.delete?(METER_BUILT_FROM) # no copy names a meter it was not built from, even for a moment
      File.rename(built, METER)
      File.rename("#{built}.cr", METER_BUILT_FROM)
    end
    METER
  end

  # The first line a command prints, "-" when it prints none or cannot run
  private def self.first_line(command : String, args : Array(String), root : String) : String
    io = IO::Memory.new
    Process.run(command, args, chdir: root, output: io, error: Process::Redirect::Close)
    io.to_s.lines.first? || "-"
  rescue IO::Error | File::Error
    "-"
  end
end
