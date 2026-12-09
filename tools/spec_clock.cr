require "./ci_coverage"

# NO SPEC READS THE REAL CLOCK. A spec's verdict must be the same on any machine at any load, so spec code reads time
# only from the library's clock, which a spec build holds (src/core/clock.cr, its one owner) and a spec moves with
# Clock.advance. This reads all spec code with the one reader of spec files (CiCoverage.read): every
# spec/**/*_spec.cr, the testing library whole (src/testing - other suites' specs compile it too), and every file of
# the repository's spec code (SPEC_CODE) they require, transitively. The rest is production code - the library (src/)
# and its apps (examples/, tutorials/) - which reads its clock behind one a spec holds or hands in; a program no spec
# requires (an autotest, the scorecard runner) is a program of its own.
#
# THE CLOCK TOKENS. A clock is a name that reads or waits on the real clock: Time, Crystal::System::Time, Benchmark,
# Process (its times), File and FileUtils (their touch), the library clock (any path whose last name is Clock - any
# namespace, an aliased or included one: a wrong match refuses), and every C library (LibC, or a `lib` spec code
# declares). Each may stand only as the receiver of a call, and that call is judged by its clock (`verdict`);
# anywhere else - a value, an argument, a type, an alias, a definition's receiver - it refuses: what it would read
# cannot be followed. A call, a definition or a proc pointer named sleep or elapsed, or any name holding `timeout` (a
# select's wait, an IO's, an argument's), reads the clock whatever its receiver. THE OWNER RULE: the library clock's
# own file (src/core/clock.cr, production code, not read here) is the only one that changes it; spec code reads it
# (now) and moves it (advance) - a hold or a release (set, reset) is a violation, any other call on it and a reopen
# of a type named Clock refuse. Two rules pass a token, and only these:
#   - the real clock's definition: inside `def Time.instant` (as the stalled clock redefines it), its read of the clock
#     beneath (Crystal::System::Time.instant); a wait is still a wait;
#   - a fixed date: Time.utc / Time.local whose first argument is a number literal constructs a time, it reads none.
# A call into C passes only when its function is one known to read and wait on no clock (C_PLAIN).
# What it cannot read it refuses: a file the reader cannot read; a token word (TOKEN_WORD) in a file's text where the
# parsed source does not hold it (a block the reader passes over, a macro tag's text), or in a `macro` definition (its
# body is text to the parser); a macro value (a `{{ }}` tag) unless it provably makes no token - a literal, a Bool or a
# String, or words from its own text or its loops' literal lists that hold none; a relative require it cannot resolve.
#
# Out of its reach, by its nature: what a child process reads (its own program), what production code reads, and
# timestamps the filesystem writes (an mtime a fresh write leaves is now).
module SpecClock
  # The trees of spec code a spec's requires are followed into; src/testing is read whole
  SPEC_CODE = %w(spec src/testing tools)

  # Calls (and definitions, proc pointers, named arguments) that read or wait on the clock on any receiver
  CLOCK_CALL = /\A(?:sleep|elapsed)\z|timeout/

  # The C functions spec code calls that read and wait on no clock (syscall: perf_event_open's, the counters')
  C_PLAIN = %w(access close dl_iterate_phdr dup2 environ fcntl getauxval getrlimit getuid gnu_get_libc_version mkfifo
    open personality read syscall)

  # A token's word, for text the parser does not read (a time type, Time::Span, is none; a require is one: it may
  # name a file the walk would not read)
  TOKEN_WORD = /\b(?:Time\b(?!::)|Benchmark|Process|touch|Clock|Lib\w*|sleep|elapsed|\w*timeout\w*|require)\b/

  # A macro value's comparisons: each makes a Bool
  COMPARISONS = %w(== != < > <= >= =~)

  # The clocks a call is judged by (THE CLOCK TOKENS above)
  enum Holder
    RealClock     # Time
    RuntimeClock  # Crystal::System::Time
    Benchmark     #
    Process       # Process.times
    File          # File.touch / FileUtils.touch with no time
    LibraryClock  # CrymbleUI::Clock: held in a spec build, moved by advance
    CLibrary      # LibC, or a `lib` spec code declares
  end

  record Finding, file : String, line : Int32, text : String do
    def to_s(io : IO) : Nil
      io << file << ':' << line << ": " << text
    end
  end

  # The findings in `specs` (path => text): every clock token no rule passes, and what it cannot judge
  def self.findings(specs : Hash(String, String)) : Array(Finding)
    found = [] of Finding
    parsed = {} of String => CiCoverage::Read
    specs.keys.sort.each do |file|
      parsed[file] = CiCoverage.read(file, specs[file])
    rescue e : CiCoverage::Unreadable
      found << Finding.new(file, 0, "cannot judge: #{e.message}")
    end
    libs = parsed.values.each_with_object(Set(String).new) { |read, set| read.ast.accept(LibCollector.new(set)) }
    parsed.each do |file, read|
      hidden(file, specs[file], read.source, specs).each do |line|
        found << Finding.new(file, line, "cannot judge: a token word the reader does not read here")
      end
      walker = Walker.new(file, read.values, libs)
      read.ast.accept(walker)
      found.concat(walker.found)
    end
    found.sort_by { |f| {f.file, f.line} }
  end

  # The same for a repository: its spec code, and a refusal for each relative require there it cannot resolve
  def self.findings_in(root : String) : Array(Finding)
    specs, unresolved = compiled(root)
    (findings(specs) + unresolved).sort_by { |f| {f.file, f.line} }
  end

  # path => text of each spec/**/*_spec.cr, each src/testing file and every file of SPEC_CODE they require,
  # transitively (a glob as Crystal expands it); and a finding per relative require that names no file
  def self.compiled(root : String) : {Hash(String, String), Array(Finding)}
    root = Path[root].to_posix.to_s
    starts = Dir.glob("#{root}/spec/**/*_spec.cr") + Dir.glob("#{root}/src/testing/**/*.cr")
    walk(root, starts) { |t| SPEC_CODE.any? { |tree| t.starts_with?("#{root}/#{tree}/") } }
  end

  # The repository files (paths relative to `root`) that `starts` are and require by relative path, transitively -
  # the shards' own (lib/) left out: what a program built from them compiles of the repository. An app whose spec
  # code is not all in SPEC_CODE's trees tells its spec-only files by it (reached from its specs, not from its
  # targets) and holds the walk to them.
  def self.reached(root : String, starts : Array(String)) : Set(String)
    root = Path[root].to_posix.to_s
    walk(root, starts) { |t| t.starts_with?("#{root}/") && !t.starts_with?("#{root}/lib/") }[0].keys.to_set
  end

  # path => text of `starts` and every file they require that `follow` takes, transitively (a glob as Crystal expands
  # it); and a finding per relative require that names no file
  private def self.walk(root : String, starts : Array(String), & : String -> Bool) : {Hash(String, String), Array(Finding)}
    todo = starts.map { |f| Path[f].to_posix.to_s }
    seen = {} of String => String
    unresolved = [] of Finding
    while file = todo.pop?
      next if seen.has_key?(file)
      seen[file] = text = File.read(file)
      relative = file.lchop("#{root}/")
      requires(file, text).each do |(req, line)|
        target = required(file, req)
        targets = (target.includes?('*') ? Dir.glob(target).map { |t| Path[t].to_posix.to_s } : [target]).select { |t| File.file?(t) }
        unresolved << Finding.new(relative, line, "cannot judge: require #{req.inspect} names no file") if targets.empty?
        targets.each { |t| todo << t if yield t }
      end
    end
    {seen.to_h { |f, t| {f.lchop("#{root}/"), t} }, unresolved}
  end

  # The relative paths a file requires ("./x", "../y") and their lines; a file it cannot read requires nothing more
  # (its own finding says why)
  private def self.requires(file : String, text : String) : Array({String, Int32})
    collector = RequireCollector.new
    CiCoverage.read(file, text).ast.accept(collector)
    collector.paths
  rescue CiCoverage::Unreadable
    [] of {String, Int32}
  end

  # The lines of `file` where the text holds a token word the parsed source does not (the rewrite keeps the lines, not
  # columns) - but a line that only requires a file the walk reads anyway (`specs`) hides nothing from it
  private def self.hidden(file : String, text : String, source : String, specs : Hash(String, String)) : Array(Int32)
    kept = source.lines
    text.lines.each_with_index.compact_map do |line, i|
      words = line.scan(TOKEN_WORD).map(&.[0])
      next if words.empty? || (kept[i]? || "").scan(TOKEN_WORD).map(&.[0]) == words
      next if (req = line.match(/\A\s*require\s+"(\.[^"]*)"\s*\z/)) && specs.has_key?(required(file, req[1]))
      i + 1
    end.to_a
  end

  # The repository path a relative require in `file` names
  private def self.required(file : String, path : String) : String
    target = Path[file].parent.join(path).normalize.to_posix.to_s
    target.ends_with?(".cr") ? target : "#{target}.cr"
  end

  private class RequireCollector < Crystal::Visitor
    getter paths = [] of {String, Int32}

    def visit(node : Crystal::Require) : Bool
      paths << {node.string, node.location.try(&.line_number) || 0} if node.string.starts_with?('.')
      false
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end
  end

  # The C libraries spec code declares (`lib X`)
  private class LibCollector < Crystal::Visitor
    def initialize(@libs : Set(String))
    end

    def visit(node : Crystal::LibDef) : Bool
      @libs << node.name.names.last
      false
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end
  end

  private class Walker < Crystal::Visitor
    getter found = [] of Finding
    @real_clock_definition = 0 # inside def Time.instant

    def initialize(@file : String, @values : Array(CiCoverage::MacroValue), @libs : Set(String))
    end

    def visit(node : Crystal::Call) : Bool
      obj = node.obj
      holder = obj.as?(Crystal::Path).try { |path| holder(path) }
      if index = macro_index(node.name)
        macro_value(node, index)
        refuse(node, "a call on a clock that a macro value names") if holder
      elsif node.name =~ CLOCK_CALL
        add(node, "reads the real clock")
      elsif holder
        verdict(node, holder, node.name, node.args, node.named_args)
      end
      node.named_args.try &.each { |arg| add(arg, "reads the real clock") if arg.name =~ CLOCK_CALL }
      obj.accept(self) if obj && !holder
      node.args.each &.accept(self)
      node.named_args.try &.each &.accept(self)
      node.block_arg.try &.accept(self)
      node.block.try &.accept(self)
      false
    end

    def visit(node : Crystal::ProcPointer) : Bool
      obj = node.obj
      holder = obj.as?(Crystal::Path).try { |path| holder(path) }
      if index = macro_index(node.name)
        macro_value(node, index)
        refuse(node, "a pointer at a clock that a macro value names") if holder
      elsif node.name =~ CLOCK_CALL
        add(node, "points at the real clock")
      elsif holder
        verdict(node, holder, node.name, node.args, nil)
      end
      obj.accept(self) if obj && !holder
      node.args.each &.accept(self)
      false
    end

    # A clock anywhere but as a call's receiver (those are consumed above), or a macro value standing in a path
    def visit(node : Crystal::Path) : Bool
      if index = node.names.compact_map { |name| macro_index(name) }.first?
        macro_value(node, index)
      elsif holder(node)
        refuse(node, "a clock as a value (only a call on it is judged)")
      end
      false
    end

    def visit(node : Crystal::Def) : Bool
      if index = macro_index(node.name)
        macro_value(node, index)
      elsif node.name =~ CLOCK_CALL
        add(node, "defines a clock call")
      end
      definition = (r = node.receiver).is_a?(Crystal::Path) && r.names == ["Time"] && node.name == "instant"
      node.receiver.try &.accept(self) unless definition # a definition on a clock is a value of it
      @real_clock_definition += 1 if definition
      node.args.each &.accept(self)
      node.double_splat.try &.accept(self)
      node.block_arg.try &.accept(self)
      node.return_type.try &.accept(self)
      node.body.accept(self)
      @real_clock_definition -= 1 if definition
      false
    end

    # A reopen of the library clock: only its own file changes it (THE OWNER RULE)
    def visit(node : Crystal::ModuleDef) : Bool
      reopen(node.name)
      true
    end

    def visit(node : Crystal::ClassDef) : Bool
      reopen(node.name)
      true
    end

    def visit(node : Crystal::Macro) : Bool
      refuse(node, "a macro definition names a token (its body is text to the reader)") if node.to_s =~ TOKEN_WORD
      false
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end

    # A call on `holder`, by the clock's rule (THE CLOCK TOKENS)
    private def verdict(node : Crystal::ASTNode, holder : Holder, name : String, args : Array(Crystal::ASTNode),
                        named : Array(Crystal::NamedArgument)?) : Nil
      case holder
      in .real_clock?
        add(node, "reads the real clock") unless fixed_date?(name, args)
      in .runtime_clock?
        add(node, "reads the real clock") unless @real_clock_definition > 0 && name == "instant"
      in .benchmark?
        add(node, "reads the real clock")
      in .process?
        add(node, "reads the real clock") if name == "times"
      in .file?
        add(node, "stamps the real clock") if name == "touch" && args.size < 2 && !named.try(&.any? { |a| a.name == "time" })
      in .library_clock?
        if name.in?("set", "reset")
          add(node, "sets the spec clock (src/core/clock.cr is its one owner; a spec moves it with Clock.advance)")
        elsif !name.in?("now", "advance")
          refuse(node, "a call on the library clock that is neither its read nor its advance")
        end
      in .c_library?
        refuse(node, "a C function not known to read no clock") unless C_PLAIN.includes?(name)
      end
    end

    # The fixed-date rule: Time.utc / Time.local with a number literal first
    private def fixed_date?(name : String, args : Array(Crystal::ASTNode)) : Bool
      name.in?("utc", "local") && args.first?.is_a?(Crystal::NumberLiteral)
    end

    private def holder(path : Crystal::Path) : Holder?
      names = path.names
      return Holder::RealClock if names == ["Time"]
      return Holder::RuntimeClock if names[0, 3] == ["Crystal", "System", "Time"]
      return Holder::Benchmark if names.first == "Benchmark"
      return Holder::Process if names == ["Process"]
      return Holder::File if names == ["File"] || names == ["FileUtils"]
      return Holder::LibraryClock if names.last == "Clock"
      return Holder::CLibrary if names.size == 1 && (names[0] == "LibC" || @libs.includes?(names[0]))
      nil
    end

    private def reopen(name : Crystal::Path) : Nil
      refuse(name, "a reopen of the library clock (src/core/clock.cr is its one owner)") if name.names.last == "Clock"
    end

    # The index of the macro value a name stands for (macro_value__N / Macro_value__N), or nil
    private def macro_index(name : String) : Int32?
      (name.lchop?(CiCoverage::MACRO_VALUE) || name.lchop?(CiCoverage::MACRO_VALUE_CONST)).try(&.to_i?)
    end

    # A macro value refuses unless it provably makes no token
    private def macro_value(node : Crystal::ASTNode, index : Int32) : Nil
      value = @values[index]
      expression = Crystal::Parser.parse(value.text) rescue nil
      refuse(node, "a macro value it cannot read: `#{value.text}`") unless expression && tokenless?(expression, value.loops)
    end

    # What a macro value makes holds no token: a literal (a string or a symbol is no call), a Bool or a String (a
    # comparison, a predicate, a stringify), either branch of a ternary, a map whose block makes none, or words
    private def tokenless?(node : Crystal::ASTNode, loops : Array(CiCoverage::Loop)) : Bool
      case node
      when Crystal::NumberLiteral, Crystal::BoolLiteral, Crystal::NilLiteral, Crystal::StringLiteral,
           Crystal::SymbolLiteral, Crystal::CharLiteral, Crystal::Nop
        true
      when Crystal::Expressions then node.expressions.all? { |e| tokenless?(e, loops) }
      when Crystal::If          then tokenless?(node.then, loops) && tokenless?(node.else, loops)
      when Crystal::Call
        obj = node.obj
        if node.name == "stringify" || node.name.ends_with?('?') || COMPARISONS.includes?(node.name)
          true
        elsif node.name == "map" && obj && (block = node.block)
          tokenless?(block.body, loops)
        else
          words?(node, loops)
        end
      else words?(node, loops)
      end
    end

    # Words (code a macro makes) that hold no token: a literal's (`"x".id`), or a loop variable's - each value of its
    # literal list (its `[n]`, its `.id`)
    private def words?(node : Crystal::ASTNode, loops : Array(CiCoverage::Loop)) : Bool
      case node
      when Crystal::StringLiteral, Crystal::SymbolLiteral then node.value !~ TOKEN_WORD
      when Crystal::Expressions                           then node.expressions.size == 1 && words?(node.expressions[0], loops)
      when Crystal::If                                    then words?(node.then, loops) && words?(node.else, loops)
      when Crystal::Var                                   then loop_words?(node.name, loops)
      when Crystal::Call
        obj, args = node.obj, node.args
        if obj && node.name == "id" && args.empty?
          words?(obj, loops)
        elsif obj && node.name == "[]" && args.size == 1 && args[0].is_a?(Crystal::NumberLiteral)
          words?(obj, loops)
        else
          obj.nil? && args.empty? && node.block.nil? && node.named_args.nil? && loop_words?(node.name, loops)
        end
      else false
      end
    end

    # A variable of the innermost loop around that binds it, whose list is a literal holding no token word
    private def loop_words?(name : String, loops : Array(CiCoverage::Loop)) : Bool
      return false unless bound = loops.reverse.find(&.vars.includes?(name))
      rows = bound.rows || return false
      rows.all? &.all? { |value| value.to_s !~ TOKEN_WORD }
    end

    private def add(node : Crystal::ASTNode, what : String) : Nil
      found << Finding.new(@file, node.location.try(&.line_number) || 0, "#{what}: #{node.to_s.lines.first? || ""}")
    end

    private def refuse(node : Crystal::ASTNode, what : String) : Nil
      found << Finding.new(@file, node.location.try(&.line_number) || 0, "cannot judge: #{what}: #{node.to_s.lines.first? || ""}")
    end
  end
end
