require "compiler/crystal/syntax"
require "yaml"

# Which CI job runs a spec example is said in three places: its slow tag, the `crystal spec` commands of
# .github/workflows/ci.yml (their -D flags, paths and tag filters), and the flag?() branches around it. Nothing joins
# them, so a combination no job takes - a slow example in a file only the fast run names, a cv-only branch in a file
# off the cv list, a flag no job sets - runs nowhere and stays green. This reads all three, the jobs from ci.yml
# itself, and names every example and flag arm no job compiles and selects. spec/tools/ci_coverage_spec.cr runs it.
#
# A spec file is read by Crystal's own parser, after its macro tags are rewritten line for line. One rule decides what
# is read: a macro block - a chain, a `for` or a `begin` block - or a `macro` definition is passed over only when
# its text names no example (the word it, describe or context) and no flag?() at all, so it provably holds nothing to
# judge; every other one is read whole, or the check refuses. A word that only looks like an example (in a comment, a
# string) is read all the same: a false match fails toward refusal, never toward credit. In a block that is read, a
# chain becomes `if __mcK; ... elsif __mcK; ... end` (an `else` is an `elsif` on `true`, an `unless` an `if` on its
# negation), so its arms are AST nodes with their conditions beside them, and a loop becomes `if __mlK; ... end`, so
# every unit in it carries its iterations; `{{ ... }}` becomes MACRO_VALUE numbered (Read#values: its text and the loops
# around it), a name standing for what the macro makes at expansion: whatever the reader takes from the source - a
# frame's tags or any argument but its description, the name of a call with a block - refuses it (Walker#read), so a
# macro's value is never read as the literal its text shows; a description holding one is fine, nothing reads it. A
# `macro` definition runs where it is expanded, which is not read: one the rule does not pass over refuses. Every arm is
# judged by its condition's value: flag?() by a build's flags, a {% for %} variable by each value its literal list gives
# (all the arms around a unit in one iteration), and literals, `==`, `!=`, `[]` on them; a unit no build and no
# iteration compiles is compiled nowhere - also one in a loop over an empty list, which has no iteration.
# Macro tags inside strings and comments are read as tags too, so a tag opened in a string may close at a closer that
# belongs to something else and swallow the code between. The rule above closes it: a tag is taken only when what it
# could swallow holds nothing to judge - each opener opens a tag of its own (none unclosed, none inside another tag,
# so no flag arm is swallowed) and no tag's text names an example; any other refuses, and so does a chain left open.
#
# A CI command is read only when every word of its line, quotes removed, is plain literal text (LITERAL_WORD): what the
# shell or GitHub would substitute or act on - `$`, a backtick, an operator, a redirection, a glob - refuses; so does a
# runs-on that is not plain literal text. A file a crediting step sources is read too: only comments and plain
# assignments of variables that change no run (see `sourced`).
#
# Anything it cannot read - a file that does not parse, a CI command of another shape, a runner it has no flags for, a
# condition term it cannot evaluate - raises Unreadable: the check goes red, never green.
module CiCoverage
  class Unreadable < Exception
  end

  # The flags Crystal sets from a target triple (its architecture, OS and environment); the rest of a condition's
  # flags are -D flags, which a job chooses, and `debug`, which every `crystal spec` build sets
  TARGET_FLAGS = %w(linux unix gnu musl win32 windows msvc darwin macos bsd freebsd openbsd netbsd dragonfly android
    wasm32 wasi x86_64 i386 aarch64 arm bits32 bits64)

  # The triple's vendor is a flag too, but it is the compiler build's (x86_64-pc-linux-gnu or x86_64-unknown-linux-gnu
  # alike on one runner): a condition on it cannot be judged
  VENDOR_FLAGS = %w(unknown pc apple)

  # The target flags of each runner image ci.yml uses, by the start of its `runs-on` (what the compiler sets for
  # x86_64-linux-gnu and x86_64-pc-windows-msvc; the spec checks the row of the runner it runs on)
  RUNNER_FLAGS = {"ubuntu" => Set{"linux", "unix", "gnu", "x86_64", "bits64"},
                  "windows" => Set{"win32", "windows", "msvc", "x86_64", "bits64"}}

  # One `crystal spec` command of a job: its flags (the runner's and its -D ones), its paths (nil: all of spec/), and
  # its runner's `--tag` filters
  record Job, name : String, flags : Set(String), paths : Array(String)?, tags : Array(String) do
    def covers?(file : String) : Bool
      return file.starts_with?("spec/") if (paths = @paths).nil?
      paths.any? { |p| p.ends_with?(".cr") ? file == p : file.starts_with?(p.rstrip('/') + "/") }
    end

    # Crystal's runner: any positive tag, and none of the excluded ones
    def selects?(unit_tags : Set(String)) : Bool
      positive, excluded = @tags.partition { |t| !t.starts_with?('~') }
      (positive.empty? || positive.any? { |t| unit_tags.includes?(t) }) && excluded.none? { |t| unit_tags.includes?(t[1..]) }
    end
  end

  # A macro `for` block (or a `begin` block: no variables, one pass) around a unit: its variables, its list's text, and the
  # values each iteration binds (nil: its list is no literal, so a condition reading its variables cannot be judged)
  record Loop, vars : Array(String), list : String, rows : Array(Array(Crystal::ASTNode))?

  # What a variable is bound to in one iteration: a literal, or the loop whose list cannot be read
  alias Binding = Hash(String, Crystal::ASTNode | Loop)

  # A condition of a chain: its parsed macro expression
  record Cond, node : Crystal::ASTNode

  # An example (`it` with a block) or an arm of a chain: the arms it stands in, each with the polarity it takes,
  # the tags of its frames, and the loops around it (outermost first)
  record Unit, file : String, line : Int32, kind : String, arms : Array({Cond, Bool}), tags : Set(String),
    loops : Array(Loop)

  # The environment variables the compiler or Crystal's spec runner reads that change what a job builds or runs:
  # CRYSTAL_OPTS joins every compile's flags, CRYSTAL_PATH moves what a require reads, SPEC_SPLIT runs a fraction of
  # the examples. A job's or step's `env:` or a write to $GITHUB_ENV may set one, so any mention in ci.yml refuses.
  RUN_CHANGING_ENV = %w(CRYSTAL_OPTS CRYSTAL_PATH SPEC_SPLIT)

  # The flags this binary was built for (the spec's check of RUNNER_FLAGS)
  def self.built_flags : Set(String)
    flags = Set(String).new
    {% for f in TARGET_FLAGS %}
      flags << {{ f.id.stringify }} if {{ flag?(f) }}
    {% end %}
    flags
  end

  # --- the jobs ------------------------------------------------------------------------------------------------------

  # Every `crystal spec` command of a job that runs on every push and fails red, in ci.yml's order; `read` gives the
  # text of a file a step sources (nil: not given, so not read)
  def self.jobs(ci : String, read : String -> String?) : Array(Job)
    doc = YAML.parse(ci)
    # `on` reads as a YAML 1.1 boolean: the key is `true`
    doc.as_h.find { |key, _| key.raw == "on" || key.raw == true }.try &.[1].as_h?.try &.each do |event, filter|
      filter.as_h?.try &.each_key do |key|
        raise Unreadable.new("ci.yml: `on.#{event}.#{key}` filters which pushes run CI") if key.as_s.starts_with?("paths")
      end
    end
    raise Unreadable.new("ci.yml: workflow `defaults` change how every step runs") if doc["defaults"]?
    RUN_CHANGING_ENV.each do |var|
      raise Unreadable.new("ci.yml: #{var} changes what a job builds or runs, wherever its environment sets it") if ci.includes?(var)
    end
    defs = doc["jobs"].as_h.to_h { |k, v| {k.as_s, v} }
    defs.flat_map do |name, job|
      next [] of Job unless credited?(name, defs)
      runs_on = job["runs-on"]?.try(&.as_s?) ||
                raise Unreadable.new("ci.yml: job #{name} names no runner image in runs-on (#{job["runs-on"]? || "a reusable workflow"})")
      raise Unreadable.new("ci.yml: job #{name} runs on #{runs_on.inspect}, no plain literal") unless runs_on =~ LITERAL_WORD
      platform = RUNNER_FLAGS.find { |image, _| runs_on.starts_with?(image) }.try(&.[1]) ||
                 raise Unreadable.new("ci.yml: job #{name} runs on #{runs_on}, whose target flags are not known")
      job["steps"].as_a.flat_map do |step|
        next [] of Job if step["if"]? || continue_on_error?(step)
        script = step["run"]?.try(&.as_s) || next [] of Job
        commands(script).tap do |found|
          next if found.empty?
          raise Unreadable.new("ci.yml: job #{name} sets `defaults`") if job["defaults"]?
          raise Unreadable.new("ci.yml: job #{name} runs in a container, whose target flags its runs-on does not give") if job["container"]?
          raise Unreadable.new("ci.yml: a step of job #{name} sets a working-directory") if step["working-directory"]?
          # bash with -e fails the step at a failing command: GitHub's default on Linux, and `shell: bash` anywhere
          shell = step["shell"]?.try(&.as_s) || (platform.includes?("linux") ? "bash" : "the runner's default")
          raise Unreadable.new("ci.yml: a step of job #{name} runs crystal spec in shell #{shell}") unless shell == "bash"
          spec_step_lines(script, name) do |path|
            sourced(path, read.call(path) || raise Unreadable.new("ci.yml: a step of job #{name} sources #{path}, which is not read"))
          end
        end.map { |(flags, paths, tags)| Job.new(name, platform | flags | Set{"debug"}, paths, tags) }
      end
    end
  end

  # A step that runs crystal spec holds nothing but what is read: its `crystal spec` commands, comments, blank lines
  # and `source FILE` (yielded). Any other line (control flow, a shell setting, a trap, an export) may change what the
  # commands build or hide their exit code - and a list line left over by a missing continuation is one, too.
  private def self.spec_step_lines(script : String, job : String, & : String ->) : Nil
    script.gsub(/\\\r?\n/, " ").each_line do |line|
      next if line.blank? || line.lstrip.starts_with?('#') || line.lstrip.starts_with?("crystal spec")
      if (words = line.split).size == 2 && words[0] == "source" && (path = words[1]) =~ LITERAL_WORD
        yield path
        next
      end
      raise Unreadable.new("ci.yml: a step of job #{job} runs crystal spec beside #{line.strip.inspect}, a line it " \
                           "does not read (control flow, a shell setting, an export, a list line whose continuation " \
                           "is missing)")
    end
  end

  # A job runs on every push and fails red: no `if:`, no continue-on-error (an expression may be true), and every
  # job it needs is such a job
  private def self.credited?(name : String, defs : Hash(String, YAML::Any)) : Bool
    job = defs[name]
    return false if job["if"]? || continue_on_error?(job)
    needs = job["needs"]?
    (needs.nil? ? [] of YAML::Any : needs.as_a? || [needs]).all? { |n| credited?(n.as_s, defs) }
  end

  private def self.continue_on_error?(node : YAML::Any) : Bool
    !{nil, false}.includes?(node["continue-on-error"]?.try(&.raw))
  end

  # What a word of a crediting `crystal spec` line may be after quote removal: plain literal text - a -D flag, a path,
  # a tag. Whatever else the shell (or GitHub, before it) would substitute or act on - `$`, a backtick, an operator,
  # a redirection, a glob, a space inside quotes - is not what the line says.
  LITERAL_WORD = /\A[A-Za-z0-9_~.\/-]+\z/

  # A file a crediting step sources runs in the step's shell. It is read only when each line is a comment or a plain
  # assignment - `[export ]NAME=VALUE`, VALUE one shell word (a command substitution in it runs in a subshell) - and
  # it names no variable on RUN_CHANGING_ENV: whatever else it may do (a shell setting, a trap, an alias, a function,
  # a command) may change the run or hide an exit code
  private def self.sourced(path : String, text : String) : Nil
    RUN_CHANGING_ENV.each do |var|
      raise Unreadable.new("#{path}: #{var} changes what a job builds or runs, and the steps source this file") if text.includes?(var)
    end
    text.gsub(/\\\r?\n/, " ").each_line do |line|
      next if line.blank? || line.lstrip.starts_with?('#')
      next if line.strip =~ /\A(?:export\s+)?[A-Za-z_][A-Za-z0-9_]*=(.*)\z/ && one_word?($1)
      raise Unreadable.new("#{path}: #{line.strip.inspect} is no plain assignment, and the steps source this file")
    end
  end

  # Whether `value` is one shell word: its quotes, `$( )` and `${ }` closed, no blank, operator, redirection or
  # backtick outside them (inside a `$( )`, a subshell's, anything)
  private def self.one_word?(value : String) : Bool
    open = [] of Char # what closes each open quote or substitution
    i = 0
    while i < value.size
      c = value[i]
      if open.last? == '\''
        open.pop if c == '\''
      elsif c == '\\'
        i += 1
      elsif c == '$' && {'(', '{'}.includes?(value[i + 1]?)
        open << (value[i + 1] == '(' ? ')' : '}')
        i += 1
      elsif open.last? == '"'
        open.pop if c == '"'
      elsif c == open.last?
        open.pop
      elsif c == '"' || c == '\''
        open << c
      elsif open.empty? && (c.whitespace? || ";&|<>`(){}".includes?(c))
        return false
      end
      i += 1
    end
    open.empty?
  end

  # A -D flag's name
  FLAG_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/

  # {-D flags, paths (nil: none named), tag filters} of each `crystal spec` line of a step's script
  private def self.commands(script : String) : Array({Set(String), Array(String)?, Array(String)})
    script.gsub(/\\\r?\n/, " ").lines.compact_map do |line|
      next unless line.includes?("crystal spec")
      next if line.lstrip.starts_with?('#')
      words = shell_words(line)
      if word = words.find { |w| w !~ LITERAL_WORD }
        raise Unreadable.new("ci.yml: #{word.inspect} in #{line.strip.inspect} is no plain literal (an expansion, an " \
                             "operator, a redirection or a glob)")
      end
      raise Unreadable.new("ci.yml: cannot read the command #{line.strip.inspect}") unless words[0, 2] == ["crystal", "spec"]
      flags, paths, tags = Set(String).new, [] of String, [] of String
      args = words[2..]
      runner = args.index("--").try { |i| args[(i + 1)..] } || [] of String
      args = args.index("--").try { |i| args[0, i] } || args
      i = 0
      while i < args.size
        case a = args[i]
        when .starts_with?("-D")
          flag = a == "-D" ? args[i += 1]? : a[2..]
          raise Unreadable.new("ci.yml: -D #{flag.inspect} in #{line.strip.inspect} is no plain literal flag name") unless flag =~ FLAG_NAME
          flags << flag.not_nil!
        when .starts_with?("spec") then paths << a
        else raise Unreadable.new("ci.yml: crystal spec argument #{a.inspect} in #{line.strip.inspect}")
        end
        i += 1
      end
      runner.each_slice(2) do |pair|
        raise Unreadable.new("ci.yml: runner argument #{pair[0].inspect} in #{line.strip.inspect}") unless pair[0] == "--tag" && pair.size == 2
        tags << pair[1]
      end
      {flags, paths.empty? ? nil : paths, tags}
    end
  end

  # A shell line's words, quotes removed (no expansion: a `$` stays text, for LITERAL_WORD to refuse)
  private def self.shell_words(line : String) : Array(String)
    words, word, quote, started = [] of String, String::Builder.new, nil.as(Char?), false
    line.strip.each_char do |c|
      if quote
        c == quote ? (quote = nil) : (word << c)
      elsif c == '\'' || c == '"'
        quote, started = c, true
      elsif c.whitespace?
        words << word.to_s if started
        word, started = String::Builder.new, false
      else
        word << c
        started = true
      end
    end
    raise Unreadable.new("ci.yml: an unclosed quote in #{line.strip.inspect} is no plain literal") if quote
    words << word.to_s if started
    words
  end

  # --- the step view (the gate tool's, tools/gate_plan.cr) ----------------------------------------------------------

  # What a step is to the gate: a GATE step holds a command of a gate shape (it builds or tests what CI checks); a
  # SETUP step prepares CI's machine (`uses:`, or every command of a set-up shape); any other is OTHER, which the gate
  # refuses where it would have to run it (a new gate step must never be taken for set-up and left out)
  enum StepKind
    Gate
    Setup
    Other
  end

  # The first words of a gate command, and of a set-up command (docs/plans/gate_plan.md, 3.1: closed lists)
  GATE_SHAPES  = [%w(crystal spec), %w(crystal build), %w(shards build), %w(tools/scorecard.sh), %w(bin/crymble-x87-scan)]
  SETUP_SHAPES = [%w(sudo apt-get), %w(sudo snap), %w(shards install), %w(crystal --version)]

  # One step of a job as ci.yml writes it: `run` its text (nil: a `uses:` step), `env` the workflow's, the job's and the
  # step's `env:` in that order (a later one wins at run time), `job_node` and `node` the YAML read, `spec_commands`
  # the words after `crystal spec` of each such command line, quotes removed (read as the coverage check reads them)
  record Step, job : String, name : String, run : String?, env : Array({String, String}), job_credited : Bool,
    job_node : YAML::Any, node : YAML::Any, spec_commands : Array(Array(String)) do
    def id : String
      "#{job}/#{name}"
    end

    # Its command lines: continuations joined, one blank between words, comments and blank lines left out
    def lines : Array(String)
      (run || "").gsub(/\\\r?\n/, " ").lines.map(&.split.join(" ")).reject { |l| l.empty? || l.starts_with?('#') }
    end

    # The gate shapes its lines hold
    def shapes : Set(Array(String))
      lines.compact_map { |l| words = l.split; GATE_SHAPES.find { |s| words[0, s.size] == s } }.to_set
    end

    def kind : StepKind
      return StepKind::Setup if node["uses"]? && run.nil?
      return StepKind::Other if run.nil?
      return StepKind::Gate unless shapes.empty?
      setup = lines.all? { |l| words = l.split; SETUP_SHAPES.any? { |s| words[0, s.size] == s } }
      setup && !lines.empty? ? StepKind::Setup : StepKind::Other
    end

    # A `crystal spec` command naming no path, or the spec directory itself, compiles the whole suite
    def whole_suite? : Bool
      spec_commands.any? do |words|
        paths = (words.index("--").try { |i| words[0, i] } || words).select(&.starts_with?("spec"))
        paths.empty? || paths.any? { |p| p.rstrip('/') == "spec" }
      end
    end

    # The target flags of its runner (nil: an image whose flags are not known)
    def platform : Set(String)?
      runs_on = job_node["runs-on"]?.try(&.as_s?) || return nil
      RUNNER_FLAGS.find { |image, _| runs_on.starts_with?(image) }.try(&.[1])
    end
  end

  # Every step of every job of `ci`, in ci.yml's order
  def self.steps(ci : String) : Array(Step)
    doc = YAML.parse(ci)
    raise Unreadable.new("ci.yml: workflow `defaults` change how every step runs") if doc["defaults"]?
    workflow_env = env_of(doc)
    defs = doc["jobs"].as_h.to_h { |k, v| {k.as_s, v} }
    defs.flat_map do |job, node|
      credited = credited?(job, defs)
      job_env = workflow_env + env_of(node)
      (node["steps"]?.try(&.as_a?) || [] of YAML::Any).map_with_index do |step, i|
        run = step["run"]?.try(&.as_s)
        name = step["name"]?.try(&.as_s) || step["uses"]?.try(&.as_s) || "step #{i + 1}"
        spec = run.try do |text|
          next [] of Array(String) if commands(text).empty? # refuses what the coverage check cannot read
          spec_step_lines(text, job) { }                     # and a line beside a crystal spec it cannot read
          text.gsub(/\\\r?\n/, " ").lines.select { |l| l.includes?("crystal spec") && !l.lstrip.starts_with?('#') }
            .map { |l| shell_words(l)[2..] }
        end
        Step.new(job, name, run, job_env + env_of(step), credited, node, step, spec || [] of Array(String))
      end
    end
  end

  private def self.env_of(node : YAML::Any) : Array({String, String})
    node["env"]?.try(&.as_h?).try(&.map { |k, v| {k.as_s, v.raw.to_s} }) || [] of {String, String}
  end

  # --- the units -----------------------------------------------------------------------------------------------------

  # What a `{{ ... }}` becomes (after `::`, the constant spelling), numbered - macro_value__N is Read#values[N]: a name
  # standing for what the macro makes at expansion, never a value the reader takes (see Walker#read)
  MACRO_VALUE       = "macro_value__"
  MACRO_VALUE_CONST = "Macro_value__"

  # A `{{ ... }}`: its expression's text and the macro for / begin blocks open around it (outermost first)
  record MacroValue, text : String, loops : Array(Loop)

  # A macro tag: `{% body %}` or `{{ expression }}`, either escaped with `\`, up to its first closer
  MACRO_TAG = /\\?\x7B%-?\s*(.*?)\s*-?%\}|\\?\x7B\x7B.*?\}\}/m

  # Where a macro tag opens
  TAG_OPENER = /\x7B\x7B|\x7B%/

  # What names an example: no macro tag may (see the header)
  EXAMPLE_WORD = /\b(it|describe|context)\b/

  # What a macro block or a `macro` definition must not name to be passed over (see the header)
  JUDGED_TEXT = /#{EXAMPLE_WORD}|flag\?/

  private record Tag, from : Int32, to : Int32, body : String? # body nil: a {{ ... }}

  # A spec file as the check reads it - its macro tags rewritten (see the header), parsed: the one reader of spec files
  # (tools/spec_clock.cr reads them with it too). `source` is the rewritten text the tree was parsed from, line for line.
  record Read, ast : Crystal::ASTNode, source : String, conds : Array({Cond, Int32}), loops : Array(Loop),
    values : Array(MacroValue)

  def self.read(file : String, text : String) : Read
    source, conds, loops, values = rewrite(file, text)
    parser = Crystal::Parser.new(source)
    parser.filename = file
    Read.new(parser.parse, source, conds, loops, values)
  rescue e : Crystal::SyntaxException
    raise Unreadable.new("#{file}:#{e.line_number}: #{e.message}")
  end

  # Every unit of a spec file
  def self.units(file : String, text : String) : Array(Unit)
    parsed = read(file, text)
    walker = Walker.new(file, text.lines, parsed.conds, parsed.loops)
    parsed.ast.accept(walker)
    walker.units
  end

  # The file with its macro tags rewritten (see the header), the condition of each __mcK, the loop of each __mlK and the
  # tag of each MACRO_VALUE
  private def self.rewrite(file : String, text : String) : {String, Array({Cond, Int32}), Array(Loop), Array(MacroValue)}
    tags = [] of Tag
    loops = [] of Loop # the open macro for / begin blocks
    read_loops = [] of Loop
    open = [] of {String, Array(Tag)}
    replace = {} of Int32 => String # tag start => its text
    blank = {} of Int32 => Int32    # spans to blank, start => end
    conds = [] of {Cond, Int32}      # condition, its tag's line
    values = [] of MacroValue
    line_starts = [0] + text.each_char.with_index.select { |(c, _)| c == '\n' }.map { |(_, i)| i + 1 }.to_a
    line_of = ->(at : Int32) { line_starts.bsearch_index { |start| start > at } || line_starts.size }
    matches = text.scan(MACRO_TAG)
    # each opener opens a tag of its own, and no tag names an example: none can have swallowed one (see the header)
    openers = matches.map { |m| m[0].starts_with?('\\') ? m.begin(0) + 1 : m.begin(0) }.to_set
    text.scan(TAG_OPENER) do |m|
      next if openers.includes?(m.begin(0))
      raise Unreadable.new("#{file}:#{line_of.call(m.begin(0))}: a macro tag opens here and does not close, or inside another")
    end
    matches.each do |m|
      from, to = m.begin(0), m.end(0)
      body = m[1]? # nil: a value tag
      tag = Tag.new(from, to, body)
      line = line_of.call(from)
      raise Unreadable.new("#{file}:#{line}: macro tag `#{m[0]}` names an example: it may hold code up to a closer not its own") if m[0] =~ EXAMPLE_WORD
      if body.nil?
        name = text[line_starts[line - 1]...from].rstrip.ends_with?("::") ? MACRO_VALUE_CONST : MACRO_VALUE
        replace[from] = "#{name}#{values.size}"
        values << MacroValue.new(m[0].lchop('\\')[2...-2].strip, loops.dup)
      elsif body =~ /\A(if|unless)\s/
        open << {"chain", [tag]}
      elsif body =~ /\Aelsif\s/ || body == "else"
        raise Unreadable.new("#{file}: `{% #{body} %}` outside a chain") unless open.last?.try(&.[0]) == "chain"
        open.last[1] << tag
      elsif body =~ /\Afor\s+(.*?)\s+in\s+(.*)\z/m
        vars = $1.split(',').map(&.strip)
        loops << Loop.new(vars, $2, rows(vars, $2))
        open << {"loop", [tag]}
      elsif body == "begin" || body.starts_with?("verbatim")
        loops << Loop.new([] of String, body, [[] of Crystal::ASTNode])
        open << {"loop", [tag]}
      elsif body == "end"
        kind, chain = open.pop? || raise Unreadable.new("#{file}: an `end` tag with nothing open")
        chain << tag
        loop = loops.pop if kind == "loop"
        if text[chain[0].from...to] !~ JUDGED_TEXT
          blank[chain[0].from] = to # names neither an example nor a flag: nothing in it to judge
        elsif loop
          read_loops << loop
          replace[chain[0].from] = " if __ml#{read_loops.size - 1}; "
          replace[tag.from] = " end "
        else
          chain.each do |t|
            line = line_of.call(t.from)
            replace[t.from] = case b = t.body.not_nil!
                              when /\A(if|unless|elsif)\s+(.*)\z/m
                                node = parse_condition(file, line, $2)
                                conds << {Cond.new($1 == "unless" ? Crystal::Not.new(node) : node), line}
                                " #{$1 == "elsif" ? "elsif" : "if"} __mc#{conds.size - 1}; "
                              when "else"
                                conds << {Cond.new(Crystal::BoolLiteral.new(true)), line}
                                " elsif __mc#{conds.size - 1}; "
                              else " end "
                              end
          end
        end
      elsif body.includes?("flag?") || body.starts_with?("skip_file")
        raise Unreadable.new("#{file}:#{line}: `{% #{body} %}` decides a build's code outside a chain")
      else
        replace[from] = "" # a macro statement: an assignment, a `<<`
      end
      tags << tag
    end
    raise Unreadable.new("#{file}: unclosed `{% #{open.last[1][0].body} %}`") unless open.empty?
    source = String.build do |io|
      at = 0
      tags.each do |t|
        next if t.from < at
        io << text[at...t.from]
        if stop = blank[t.from]?
          io << text[t.from...stop].gsub(/[^\n]/, " ")
          at = stop
        else
          io << replace[t.from] << "\n" * text[t.from...t.to].count('\n')
          at = t.to
        end
      end
      io << text[at..]
    end
    {source, conds, read_loops, values}
  end

  private def self.parse_condition(file : String, line : Int32, text : String) : Crystal::ASTNode
    Crystal::Parser.parse(text)
  rescue e : Crystal::SyntaxException
    raise Unreadable.new("#{file}:#{line}: cannot read the condition #{text.inspect}: #{e.message}")
  end

  # The describe / context / it frames and the flag arms of a rewritten file, as units
  private class Walker < Crystal::Visitor
    getter units = [] of Unit
    @arms = [] of {Cond, Bool}
    @tags = [] of Set(String)
    @loops = [] of Loop
    @in_def = 0

    def initialize(@file : String, @lines : Array(String), @conds : Array({Cond, Int32}), @read_loops : Array(Loop))
    end

    def visit(node : Crystal::If) : Bool
      cond = node.cond
      return true unless cond.is_a?(Crystal::Call) && cond.obj.nil? && cond.name =~ /\A__m(c|l)(\d+)\z/
      if $1 == "l"
        @loops << @read_loops[$2.to_i]
        node.then.accept(self)
        @loops.pop
        return false
      end
      arm, line = @conds[$2.to_i]
      CiCoverage.bindings(@loops).each do |env| # an unreadable term raises here, in any iteration
        CiCoverage.value(arm, env, Set(String).new, ->(_flag : String) { true }, @file, line)
      end
      @arms << {arm, true}
      @units << Unit.new(@file, line, "arm", @arms.dup, frame_tags, @loops.dup)
      node.then.accept(self)
      @arms[-1] = {arm, false}
      node.else.accept(self)
      @arms.pop
      false
    end

    def visit(node : Crystal::Call) : Bool
      return true unless block = node.block
      line = node.location.not_nil!.line_number
      read(node.name, line) # a call with a block may be an example: its name is read
      return true unless {"describe", "context", "it"}.includes?(node.name)
      raise Unreadable.new("#{@file}:#{line}: `#{node.obj}.#{node.name}` has a receiver: not the spec DSL this reads") if node.obj
      raise Unreadable.new("#{@file}:#{line}: an example inside a def runs where the def is called") if @in_def > 0
      # every argument but the description is read, whether this reader uses it or not
      node.args.skip(1).each { |arg| read(arg.to_s, line) }
      node.block_arg.try { |arg| read(arg.to_s, line) }
      tags = Set(String).new
      node.named_args.try &.each do |arg|
        read("#{arg.name}: #{arg.value}", line)
        raise Unreadable.new("#{@file}:#{line}: `focus:` narrows the whole binary") if arg.name == "focus"
        next unless arg.name == "tags"
        case v = arg.value
        when Crystal::StringLiteral then tags << v.value
        when Crystal::ArrayLiteral  then v.elements.each { |e| tags << (e.as?(Crystal::StringLiteral) || raise Unreadable.new("#{@file}:#{line}: tags #{v}")).value }
        else                             raise Unreadable.new("#{@file}:#{line}: tags #{v}")
        end
      end
      @tags << tags
      @units << Unit.new(@file, line, "example", @arms.dup, frame_tags, @loops.dup) if node.name == "it"
      block.accept(self)
      @tags.pop
      false
    end

    def visit(node : Crystal::Def) : Bool
      @in_def += 1
      true
    end

    def end_visit(node : Crystal::Def)
      @in_def -= 1
    end

    # Its text as written (the rewrite moved no line): one naming an example or a flag runs them where it is expanded
    def visit(node : Crystal::Macro) : Bool
      from = node.location.try(&.line_number) || 1
      to = node.end_location.try(&.line_number) || @lines.size
      if @lines[(from - 1)...to].join('\n') =~ JUDGED_TEXT
        raise Unreadable.new("#{@file}:#{from}: macro #{node.name} names an example or a flag; it runs where it is expanded, " \
                             "which is not read")
      end
      false
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end

    # Every value the reader takes from the rewritten source passes here: one holding MACRO_VALUE is what a macro
    # makes at expansion, not what the text says, so it refuses wherever it is read
    private def read(value : String, line : Int32) : String
      return value unless value.includes?(MACRO_VALUE) || value.includes?(MACRO_VALUE_CONST)
      raise Unreadable.new("#{@file}:#{line}: `#{value}` holds a macro's value ({{ ... }}), which is made at expansion, not read")
    end

    private def frame_tags : Set(String)
      @tags.reduce(Set(String).new) { |a, b| a | b }
    end
  end

  # --- the judgement -------------------------------------------------------------------------------------------------

  # A condition's value under `flags` in one iteration (`env`): true, false, or nil when it depends on a flag `free`
  # says a build may set or not. A term it cannot evaluate raises.
  def self.value(cond : Cond, env : Binding, flags : Set(String), free : String -> Bool, file : String, line : Int32) : Bool?
    eval(cond.node, env, flags, free, file, line)
  end

  private def self.eval(node : Crystal::ASTNode, env, flags, free, file, line) : Bool?
    case node
    when Crystal::Not
      v = eval(node.exp, env, flags, free, file, line)
      v.nil? ? nil : !v
    when Crystal::And
      a, b = eval(node.left, env, flags, free, file, line), eval(node.right, env, flags, free, file, line)
      a == false || b == false ? false : (a && b ? true : nil)
    when Crystal::Or
      a, b = eval(node.left, env, flags, free, file, line), eval(node.right, env, flags, free, file, line)
      a || b ? true : (a == false && b == false ? false : nil)
    when Crystal::Expressions
      node.expressions.size == 1 ? eval(node.expressions[0], env, flags, free, file, line) : unreadable(node, file, line)
    else
      if node.is_a?(Crystal::Call) && node.name == "flag?" && node.obj.nil? && node.args.size == 1
        flag = case arg = literal(node.args[0], env, file, line)
               when Crystal::SymbolLiteral, Crystal::StringLiteral then arg.value
               else                                                     unreadable(node, file, line)
               end
        unreadable(node, file, line) if VENDOR_FLAGS.includes?(flag)
        free.call(flag) ? nil : flags.includes?(flag)
      else
        v = literal(node, env, file, line)
        !v.is_a?(Crystal::NilLiteral) && !(v.is_a?(Crystal::BoolLiteral) && !v.value)
      end
    end
  end

  # A term's literal value in one iteration: a literal, a {% for %} variable, `[]` on a tuple or array, `==` / `!=`
  private def self.literal(node : Crystal::ASTNode, env : Binding, file : String, line : Int32) : Crystal::ASTNode
    case node
    when Crystal::BoolLiteral, Crystal::NilLiteral, Crystal::NumberLiteral, Crystal::StringLiteral,
         Crystal::SymbolLiteral, Crystal::CharLiteral, Crystal::TupleLiteral, Crystal::ArrayLiteral
      node
    when Crystal::Expressions
      node.expressions.size == 1 ? literal(node.expressions[0], env, file, line) : unreadable(node, file, line)
    when Crystal::Var
      bound(node.name, node, env, file, line)
    when Crystal::Call
      obj, args = node.obj, node.args
      if obj.nil? && args.empty? && node.block.nil? && node.named_args.nil?
        bound(node.name, node, env, file, line)
      elsif obj && args.size == 1 && {"==", "!="}.includes?(node.name)
        Crystal::BoolLiteral.new(same?(literal(obj, env, file, line), literal(args[0], env, file, line), node, file, line) == (node.name == "=="))
      elsif obj && args.size == 1 && node.name == "[]"
        list, at = literal(obj, env, file, line), literal(args[0], env, file, line)
        elements = list.as?(Crystal::TupleLiteral).try(&.elements) || list.as?(Crystal::ArrayLiteral).try(&.elements)
        index = at.as?(Crystal::NumberLiteral).try(&.value.to_i?)
        element = index.try { |i| elements.try(&.[i]?) } || unreadable(node, file, line)
        literal(element, env, file, line)
      else
        unreadable(node, file, line)
      end
    else
      unreadable(node, file, line)
    end
  end

  # A variable's value in one iteration; a variable no enclosing {% for %} binds, or one whose list is no literal,
  # cannot be judged
  private def self.bound(name : String, node : Crystal::ASTNode, env : Binding, file : String, line : Int32) : Crystal::ASTNode
    case v = env[name]?
    when Loop
      raise Unreadable.new("#{file}:#{line}: `#{name}` takes the values of `#{v.list}`, which is no literal list")
    when Crystal::ASTNode then literal(v, Binding.new, file, line)
    else                       unreadable(node, file, line)
    end
  end

  # Two scalar literals' equality, as the macro language compares them
  private def self.same?(a : Crystal::ASTNode, b : Crystal::ASTNode, node, file, line) : Bool
    scalar = ->(v : Crystal::ASTNode) do
      case v
      when Crystal::NumberLiteral then v.value.delete('_').to_f64? || unreadable(node, file, line)
      when Crystal::BoolLiteral   then v.value
      when Crystal::NilLiteral    then nil
      when Crystal::StringLiteral then {"string", v.value}
      when Crystal::SymbolLiteral then {"symbol", v.value}
      when Crystal::CharLiteral   then v.value
      else                             unreadable(node, file, line)
      end
    end
    scalar.call(a) == scalar.call(b)
  end

  private def self.unreadable(node : Crystal::ASTNode, file : String, line : Int32) : NoReturn
    raise Unreadable.new("#{file}:#{line}: cannot judge the condition term `#{node}`")
  end

  # The values of a {% for %}'s variables in each iteration, when its list is a literal: an array, a tuple, a range of
  # integers (the second variable is the index), or a hash (its key and value)
  private def self.rows(vars : Array(String), list : String) : Array(Array(Crystal::ASTNode))?
    node = Crystal::Parser.parse(list) rescue return nil
    rows = case node
           when Crystal::ArrayLiteral, Crystal::TupleLiteral
             node.elements.map_with_index { |e, i| [e, Crystal::NumberLiteral.new(i).as(Crystal::ASTNode)] }
           when Crystal::HashLiteral
             node.entries.map { |e| [e.key, e.value] }
           when Crystal::RangeLiteral
             from, to = node.from.as?(Crystal::NumberLiteral).try(&.value.to_i?), node.to.as?(Crystal::NumberLiteral).try(&.value.to_i?)
             return nil unless from && to
             (node.exclusive? ? (from...to) : (from..to)).to_a.map_with_index do |v, i|
               [Crystal::NumberLiteral.new(v).as(Crystal::ASTNode), Crystal::NumberLiteral.new(i).as(Crystal::ASTNode)]
             end
           else return nil
           end
    vars.size <= 2 ? rows.map(&.[0, vars.size]) : nil
  end

  # Every iteration of `loops` (outermost first): each variable bound to its value, or to its loop when the list
  # cannot be read
  def self.bindings(loops : Array(Loop)) : Array(Binding)
    loops.reduce([Binding.new]) do |envs, l|
      if rows = l.rows
        envs.flat_map { |env| rows.map { |row| env.merge(l.vars.zip(row).to_h { |(v, x)| {v, x.as(Crystal::ASTNode | Loop)} }) } }
      else
        envs.map { |env| env.merge(l.vars.to_h { |v| {v, l.as(Crystal::ASTNode | Loop)} }) }
      end
    end
  end

  # A unit is compiled under `flags` when, in some iteration of the loops around it, every arm around it takes its
  # polarity; a loop over an empty list has no iteration
  private def self.compiled?(unit : Unit, flags : Set(String)) : Bool
    bindings(unit.loops).any? do |env|
      unit.arms.all? { |(cond, polarity)| value(cond, env, flags, ->(_flag : String) { false }, unit.file, unit.line) == polarity }
    end
  end

  # A unit runs when a job takes its file, selects its tags and compiles it. An arm for a platform no runner builds
  # runs nowhere, as one no build compiles at all: both are holes.
  private def self.run?(unit : Unit, jobs : Array(Job)) : Bool
    jobs.any? { |j| j.covers?(unit.file) && j.selects?(unit.tags) && compiled?(unit, j.flags) }
  end

  # What the check finds in `specs` (path => text): the units no job of `ci` compiles and selects, whose steps source
  # what `read` gives
  def self.not_run(ci : String, specs : Hash(String, String), read : String -> String?) : Array(Unit)
    jobs = jobs(ci, read)
    all_units(specs).reject { |u| run?(u, jobs) }
  end

  # What the check finds in a repository: its ci.yml against every file `crystal spec` takes (spec/**/*_spec.cr)
  def self.not_run_in(root : String) : Array(Unit)
    ci = File.read(File.join(root, ".github", "workflows", "ci.yml"))
    specs = Dir.glob(Path[root, "spec", "**", "*_spec.cr"].to_posix.to_s).to_h do |f|
      {Path[f].relative_to(root).to_posix.to_s, File.read(f)}
    end
    not_run(ci, specs, ->(path : String) { f = File.join(root, path); File.read(f) if File.file?(f) })
  end

  private def self.all_units(specs : Hash(String, String)) : Array(Unit)
    specs.keys.sort.flat_map { |f| units(f, specs[f]) }
  end
end
