# crymble-x87-scan: the build-time scan for x87 tail-jump leaks. Run it through bin/crymble-x87-scan, which builds
# this file once into a cache; usage there, and in the README's build note.
#
# The defect: on x86_64, LLVM's backend turns a `tail call` into a jump when the caller returns only part of the
# callee's result. A callee returning three or more FP scalars returns the surplus on the x87 stack, which the
# caller's caller never pops: every call leaks a slot, and a few calls later an unrelated x87 load reads NaN.
#
# The scan reads the LLVM IR of the SHIPPING build (`--emit llvm-ir` on the same `--release` call: any --emit makes
# the build a single module, so the IR describes exactly that binary). Crystal prints the .ll after
# compile_to_object has run the codegen pipeline on the same module, so the IR is post-CodeGenPrepare: a ret that
# CodeGenPrepare duplicated into a predecessor to enable a tail call is already there. The rule also follows the
# shapes CodeGenPrepare starts from, so it does not rest on that alone. It flags every `tail call` (direct or
# indirect: the call site carries the type) whose result reaches `ret` only through extractvalue, insertvalue,
# bitcast or a phi on the way, when the callee's return type differs from the caller's and flattens to 3 or more FP
# scalars. Tail position is judged by the result's use chain and the call's block: it ends in that ret, or in an
# unconditional branch leading - through forwarding blocks that hold only phi and br - to a ret block. Not by line
# adjacency; over-flagging is the safe direction. Types are counted, not spelled out (see Shape).
#
# Exit codes: 0 clean, or not applicable (a target with no x87 stack); 1 hits, each listed; 2 blind: the .ll is
# missing or not from the build that made the binary, the module is below the sanity floor, a tail call's callee or
# type cannot be read or sized, the target is 32-bit x86, or the scan itself failed. A hit is reported even then:
# the floor and the unreadable calls only stand in the way of a clean verdict.
#
# No project requires: it compiles with the standard library alone, in an app's tree as well as in crymble-ui's.

module CrymbleX87Scan
  FP_SCALARS = {"half", "bfloat", "float", "double", "x86_fp80", "fp128", "ppc_fp128"}
  # Measured (llc-18): the C convention returns 2 doubles in xmm and the 3rd on x87; fastcc returns 3 in xmm and the
  # 4th on x87. One threshold for both is the C one: 3+ over-flags a fastcc callee returning exactly 3.
  FP_THRESHOLD  = 3
  STALE_LIMIT   = 10.minutes
  DEFAULT_FLOOR = 1000

  EXIT_CLEAN = 0
  EXIT_HIT   = 1
  EXIT_BLIND = 2

  # A tail call whose result reaches the caller's ret: judged once every named type is known.
  record Candidate, caller : String, caller_type : String, callee_type : String, line : Int32

  record Hit, caller : String, caller_type : String, callee_type : String, fp_scalars : Int64, line : Int32

  class Result
    property triple : String? = nil
    property functions = 0
    property tail_calls = 0
    getter hits = [] of Hit
    # Tail calls the scan could not judge (a callee or a type it cannot read or size), one line each.
    getter unreadable = [] of String

    def applicable? : Bool
      triple.try(&.starts_with?("x86_64")) || false
    end

    # 32-bit x86 returns every FP scalar on the x87 stack: the 3+ rule does not hold there.
    def x86_32? : Bool
      triple.try { |t| t.matches?(/^i[3-6]86-/) || t.starts_with?("x86-") } || false
    end
  end

  # Splits `s` into its top-level space-separated tokens: brackets, braces, parens, angle brackets and quoted names
  # stay inside one token. Yields each; the block returns true to stop.
  def self.each_token(s : String, & : String -> Bool) : Nil
    depth = 0
    quoted = false
    start = -1
    s.each_char_with_index do |ch, i|
      if quoted
        quoted = false if ch == '"'
        next
      end
      case ch
      when '"'
        quoted = true
        start = i if start < 0
      when '{', '[', '(', '<'
        depth += 1
        start = i if start < 0
      when '}', ']', ')', '>'
        depth -= 1 if depth > 0
      when ' ', '\t'
        if depth == 0 && start >= 0
          return if yield s[start...i]
          start = -1
        end
      else
        start = i if start < 0
      end
    end
    yield s[start..] if start >= 0
  end

  # Splits a struct body's elements at top-level commas.
  def self.split_elements(body : String) : Array(String)
    out = [] of String
    depth = 0
    quoted = false
    start = 0
    body.each_char_with_index do |ch, i|
      if quoted
        quoted = false if ch == '"'
        next
      end
      case ch
      when '"'                then quoted = true
      when '{', '[', '(', '<' then depth += 1
      when '}', ']', ')', '>' then depth -= 1
      when ','
        if depth == 0
          out << body[start...i].strip
          start = i + 1
        end
      end
    end
    rest = body[start..].strip
    out << rest unless rest.empty?
    out
  end

  # A type flattened into its scalar leaves, counted rather than listed: how many leaves, how many of them are FP
  # scalars, and two polynomial hashes of the leaf sequence (mod two primes below 2^31, so every product fits a
  # UInt64), so that two shapes compare without either being spelled out. `[200000000 x i8]` costs a few
  # multiplications, not 200 million entries.
  record Shape, leaves : Int64, fp : Int64, h1 : UInt64, h2 : UInt64

  # More leaves than this and the type is not sized at all: the scan cannot judge it (blind).
  MAX_LEAVES = Int32::MAX.to_i64
  MOD1       = 2147483647_u64
  MOD2       = 2147483629_u64
  BASE       =    1000003_u64

  def self.powmod(base : UInt64, exp : Int64, mod : UInt64) : UInt64
    result = 1_u64
    b = base % mod
    e = exp
    while e > 0
      result = result * b % mod if e.odd?
      b = b * b % mod
      e >>= 1
    end
    result
  end

  # 1 + x + x^2 + ... + x^(n-1), mod `mod`, in O(log n) steps.
  def self.geometric(x : UInt64, n : Int64, mod : UInt64) : UInt64
    return 0_u64 if n == 0
    if n.odd?
      (1_u64 + x * geometric(x, n - 1, mod)) % mod
    else
      half = geometric(x, n // 2, mod)
      half * ((1_u64 + powmod(x, n // 2, mod)) % mod) % mod
    end
  end

  EMPTY_SHAPE = Shape.new(0, 0, 0, 0)

  # The shape of `a` followed by `b`; nil past MAX_LEAVES.
  def self.concat(a : Shape, b : Shape) : Shape?
    return nil if a.leaves + b.leaves > MAX_LEAVES
    Shape.new(a.leaves + b.leaves, a.fp + b.fp,
      (a.h1 * powmod(BASE, b.leaves, MOD1) + b.h1) % MOD1,
      (a.h2 * powmod(BASE, b.leaves, MOD2) + b.h2) % MOD2)
  end

  # The shape of `s` repeated `n` times; nil past MAX_LEAVES.
  def self.repeat(s : Shape, n : Int64) : Shape?
    return EMPTY_SHAPE if n == 0 || s.leaves == 0
    return nil if n > MAX_LEAVES // s.leaves
    Shape.new(s.leaves * n, s.fp * n,
      s.h1 * geometric(powmod(BASE, s.leaves, MOD1), n, MOD1) % MOD1,
      s.h2 * geometric(powmod(BASE, s.leaves, MOD2), n, MOD2) % MOD2)
  end

  # The named struct types, and every type's shape. A type that cannot be sized (too many leaves, nested past any
  # real program) has no shape: nil.
  class Types
    @named = {} of String => String
    @shapes = {} of String => Shape?
    @leaf_ids = {} of String => UInt64

    def define(name : String, body : String) : Nil
      @named[name] = body
    end

    def shape(type : String, depth = 0) : Shape?
      type = type.strip
      return @shapes[type] if @shapes.has_key?(type)
      result = shape_uncached(type, depth)
      @shapes[type] = result
      result
    end

    private def shape_uncached(type : String, depth : Int32) : Shape?
      return nil if depth > 64
      if type.ends_with?('*') # a typed pointer (pre-opaque-pointer IR)
        leaf("ptr")
      elsif body = @named[type]?
        body == "opaque" ? EMPTY_SHAPE : shape(body, depth + 1)
      elsif type.starts_with?("<{") && type.ends_with?("}>")
        struct_shape(type[2...-2], depth)
      elsif type.starts_with?('{') && type.ends_with?('}')
        struct_shape(type[1...-1], depth)
      elsif m = type.match(/\A\[(\d+) x (.+)\]\z/)
        count = m[1].to_i64?
        element = shape(m[2], depth + 1)
        return nil unless count && element
        CrymbleX87Scan.repeat(element, count)
      elsif type.starts_with?('<') # a vector: returned in vector registers, never on the x87 stack
        leaf("vector")
      else
        leaf(type)
      end
    end

    private def leaf(name : String) : Shape
      id = @leaf_ids[name] ||= (@leaf_ids.size + 1).to_u64
      Shape.new(1, FP_SCALARS.includes?(name) ? 1_i64 : 0_i64, id % MOD1, id % MOD2)
    end

    private def struct_shape(body : String, depth : Int32) : Shape?
      result = EMPTY_SHAPE
      CrymbleX87Scan.split_elements(body).each do |element|
        part = shape(element, depth + 1)
        return nil unless part
        result = CrymbleX87Scan.concat(result, part)
        return nil unless result
      end
      result
    end
  end

  # One instruction of a function body.
  record Instruction, block : Int32, lhs : String?, opcode : String, text : String, line : Int32

  VALUE_REF = /%(?:"[^"]*"|[-\w.$]+)/

  # Streams a module's IR: the triple, the named types, and every function, one at a time.
  class Scanner
    getter result = Result.new
    @types = Types.new
    @candidates = [] of Candidate

    # Function state
    @fn_name = ""
    @fn_type = ""
    @instructions = [] of Instruction
    @terminators = [] of String     # per block: the opcode of its last instruction
    @branch_targets = [] of String? # per block: the label of an unconditional `br`, if that ends it
    @forwarding = [] of Bool        # per block: it holds only phi and br (a block CodeGenPrepare folds away)
    @labels = {} of String => Int32 # `%name` of a block label => its block
    @in_function = false

    # Scans `io` to the end. With `stop_unless_applicable`, stops at the triple when the target is not x86_64.
    def scan(io : IO, stop_unless_applicable = true) : Result
      lineno = 0
      io.each_line(chomp: true) do |line|
        lineno += 1
        if @in_function
          if line == "}"
            finish_function
          else
            body_line(line, lineno)
          end
        elsif line.starts_with?("define ")
          start_function(line)
        elsif line.starts_with?("target triple = \"")
          @result.triple = line[17..].rchop('"')
          break if stop_unless_applicable && !@result.applicable?
        elsif line.starts_with?('%') && (m = line.match(/\A(%(?:"[^"]*"|[-\w.$]+)) = type (.*)\z/))
          @types.define(m[1], m[2].strip)
        end
      end
      judge
      @result
    end

    private def start_function(line : String) : Nil
      @result.functions += 1
      @in_function = true
      @instructions.clear
      @terminators.clear
      @branch_targets.clear
      @forwarding.clear
      @labels.clear
      new_block
      @fn_name, @fn_type = header(line[7..])
    end

    # The name and return type of a `define` line.
    private def header(rest : String) : {String, String}
      tokens = [] of String
      name = "?"
      CrymbleX87Scan.each_token(rest) do |token|
        if token.starts_with?('@')
          # a quoted name may hold parens of its own (`@"*Array(Int32)#push<...>"`): the list starts after it
          from = token.starts_with?("@\"") ? (token.index('"', 2) || 1) : 0
          name = token[0...(token.index('(', from) || token.size)]
          true
        else
          tokens << token
          false
        end
      end
      {name, return_type(tokens)}
    end

    # The type before a callee or function name: the last token, `ptr addrspace(N)` joined.
    private def return_type(tokens : Array(String)) : String
      return "?" if tokens.empty?
      last = tokens.last
      if last.starts_with?("addrspace(") && tokens.size >= 2
        "#{tokens[-2]} #{last}"
      else
        last
      end
    end

    private def body_line(line : String, lineno : Int32) : Nil
      return if line.empty?
      first = line[0]
      if first == ' ' || first == '\t'
        text = line.lstrip
        return if text.starts_with?(';')
        instruction(text, lineno)
      elsif first != ';' # a block label: `name:`, `"quoted name":` or `42:`
        close = first == '"' ? (line.index('"', 1) || 0) : 0
        colon = line.index(':', close) || line.size
        @labels["%#{line[0...colon]}"] = @terminators.size
        new_block
      end
    end

    private def new_block : Nil
      @terminators << ""
      @branch_targets << nil
      @forwarding << true
    end

    private def instruction(text : String, lineno : Int32) : Nil
      lhs = nil
      rhs = text
      if text.starts_with?('%') && (m = text.match(/\A(%(?:"[^"]*"|[-\w.$]+)) = /))
        lhs = m[1]
        rhs = text[m[0].size..]
      end
      opcode = rhs[0...(rhs.index(' ') || rhs.size)]
      tail = false
      if opcode == "tail" || opcode == "musttail"
        tail = rhs[opcode.size..].starts_with?(" call ")
        opcode = "call" if tail
      end
      block = @terminators.size - 1
      @terminators[block] = opcode
      @forwarding[block] = false unless opcode == "phi" || opcode == "br"
      @branch_targets[block] = opcode == "br" && rhs.starts_with?("br label %") ? rhs[9..][VALUE_REF]? : nil
      @instructions << Instruction.new(block, lhs, opcode, rhs, lineno)
      @result.tail_calls += 1 if tail
    end

    private def finish_function : Nil
      @in_function = false
      return if @instructions.empty?
      users = Hash(String, Array(Int32)).new { |h, k| h[k] = [] of Int32 }
      @instructions.each_with_index do |ins, i|
        ins.text.scan(VALUE_REF) { |m| users[m[0]] << i }
      end
      @instructions.each do |ins|
        next unless ins.opcode == "call"
        next unless ins.text.starts_with?("tail call ") || ins.text.starts_with?("musttail call ")
        callee_type = call_type(ins.text)
        if callee_type.nil?
          @result.unreadable << "#{@fn_name}: a tail call whose callee or return type cannot be read, .ll line #{ins.line}"
          next
        end
        next if callee_type == "void"
        next unless (lhs = ins.lhs) && reaches_ret?(lhs, ins.block, users)
        @candidates << Candidate.new(@fn_name, @fn_type, callee_type, ins.line)
      end
    end

    # The return type of a call: the token before the callee (skipping a function type `(...)`), or before `asm`
    # for inline assembly. Nil when neither is found: a callee the scan cannot read (a constant expression).
    private def call_type(text : String) : String?
      rest = text[(text.index(" call ").not_nil! + 6)..]
      tokens = [] of String
      found = false
      CrymbleX87Scan.each_token(rest) do |token|
        if token == "asm" || token.matches?(/\A[@%](?:"[^"]*"|[-\w.$]+)\(/)
          found = true
        else
          tokens << token
          false
        end
      end
      return nil unless found
      tokens.pop if tokens.last?.try(&.starts_with?('('))
      return nil if tokens.empty?
      return_type(tokens)
    end

    # Whether the result `start` of a call in `block` reaches a ret only through extractvalue, insertvalue, bitcast,
    # or a phi on the way to the ret. Tail position for the backend: the call's block ends in that ret, or ends in an
    # unconditional branch that leads - through forwarding blocks holding only phi and br, which CodeGenPrepare
    # folds away - to a ret block, whose ret CodeGenPrepare duplicates into the call's block. A path through any
    # other block - a conditional branch, a loop, a block that computes - is no tail call, so it is not followed.
    private def reaches_ret?(start : String, block : Int32, users : Hash(String, Array(Int32))) : Bool
      path = Set{block}
      unless @terminators[block] == "ret"
        current = block
        loop do
          target = @branch_targets[current].try { |label| @labels[label]? }
          return false unless target && path.add?(target)
          break if @terminators[target] == "ret"
          return false unless @forwarding[target]
          current = target
        end
      end
      seen = Set{start}
      queue = [start]
      while value = queue.shift?
        users.fetch(value, nil).try &.each do |i|
          ins = @instructions[i]
          next unless path.includes?(ins.block)
          case ins.opcode
          when "ret"
            return true
          when "extractvalue", "insertvalue", "bitcast"
          when "phi"
            next if ins.block == block
          else
            next
          end
          if (lhs = ins.lhs) && seen.add?(lhs)
            queue << lhs
          end
        end
      end
      false
    end

    private def judge : Nil
      @candidates.each do |c|
        callee = @types.shape(c.callee_type)
        caller = @types.shape(c.caller_type)
        unless callee && caller
          @result.unreadable << "#{c.caller}: a tail call returning #{c.callee_type} into a caller returning " \
                                "#{c.caller_type} - a type the scan cannot size, .ll line #{c.line}"
          next
        end
        next if callee.fp < FP_THRESHOLD
        next if callee == caller # the same leaves in the same order: every register is handed on
        @result.hits << Hit.new(c.caller, c.caller_type, c.callee_type, callee.fp, c.line)
      end
    end
  end

  def self.scan_file(path : String, stop_unless_applicable = true) : Result
    File.open(path) { |io| Scanner.new.scan(io, stop_unless_applicable) }
  end

  # The .ll belongs to the binary: written during codegen, before the link.
  def self.pair_problem(binary : String, ll : String) : String?
    return "no binary #{binary}" unless File.file?(binary)
    return "no #{ll}: build the binary with --emit llvm-ir in the same call" unless File.file?(ll)
    bin_time = File.info(binary).modification_time
    ll_time = File.info(ll).modification_time
    if ll_time > bin_time
      return "#{ll} is newer than #{binary}: it is from a later build, not from the one that made the binary"
    end
    if bin_time - ll_time > STALE_LIMIT
      return "#{ll} is #{(bin_time - ll_time).total_minutes.round(1)} minutes older than #{binary} (more than " \
             "#{STALE_LIMIT.total_minutes.to_i}): it is from an earlier build, not from the one that made the binary"
    end
    nil
  end

  def self.blind(message : String) : Int32
    STDERR.puts "crymble-x87-scan: BLIND - #{message}"
    EXIT_BLIND
  end

  def self.report_hits(result : Result, io : IO) : Nil
    io.puts "crymble-x87-scan: #{result.hits.size} tail call(s) into a function returning part of its result on " \
            "the x87 stack - the binary leaks the x87 stack and must not ship:"
    result.hits.each do |hit|
      io.puts "  #{hit.caller} (returns #{hit.caller_type}) tail-calls a function returning #{hit.callee_type} " \
              "(#{hit.fp_scalars} FP scalars), .ll line #{hit.line}"
    end
    io.puts "Remedy: break the tail call (return the whole struct, or keep the field in a local and use it before " \
            "returning), or build with another compiler; see the README's build note."
  end

  # A pair as a build leaves it: the checks every scan of a binary runs before reading the IR.
  def self.scan_pair(binary : String, ll : String, floor : Int32) : Int32
    if problem = pair_problem(binary, ll)
      return blind(problem)
    end
    result = scan_file(ll)
    triple = result.triple
    return blind("#{ll} names no target triple") unless triple
    if result.x86_32?
      return blind("#{triple}: 32-bit x86 returns every FP scalar on the x87 stack; the scan's rule is for x86_64")
    end
    unless result.applicable?
      puts "crymble-x87-scan: not applicable for #{triple} (no x87 stack in its return convention)"
      return EXIT_CLEAN
    end
    unless result.hits.empty?
      report_hits(result, STDOUT)
      return EXIT_HIT
    end
    unless result.unreadable.empty?
      result.unreadable.first(20).each { |line| STDERR.puts "  #{line}" }
      STDERR.puts "  (and #{result.unreadable.size - 20} more)" if result.unreadable.size > 20
      return blind("#{result.unreadable.size} tail call(s) the scan cannot judge (listed above): no clean verdict")
    end
    if result.functions <= floor || result.tail_calls <= floor
      return blind("only #{result.functions} functions and #{result.tail_calls} tail calls parsed; both must " \
                   "exceed #{floor} for a clean verdict (--min N lowers the floor for a small program)")
    end
    puts "crymble-x87-scan: clean - #{result.functions} functions, #{result.tail_calls} tail calls, 0 hits"
    EXIT_CLEAN
  end

  # The positive control: the scan must find the repro's hit, or it is blind. No floor: the repro is small.
  def self.control(binary : String, ll : String) : Int32
    if problem = pair_problem(binary, ll)
      return blind(problem)
    end
    result = scan_file(ll)
    unless result.applicable?
      return blind("control: #{result.triple || "no target triple"} is not a target the scan applies to")
    end
    if result.hits.empty?
      return blind("control: no hit in #{ll} (#{result.functions} functions, #{result.tail_calls} tail calls) - " \
                   "the scan cannot see the miscompile this compiler makes, so its clean verdicts mean nothing")
    end
    puts "crymble-x87-scan: control OK - #{result.hits.size} hit(s) found, the scan sees the miscompile"
    EXIT_CLEAN
  end

  # The checked-in fixtures: hit_* must hit and name no clean_* caller; clean_* must not hit; not_applicable_* must
  # not apply.
  def self.self_test(dir : String) : Int32
    fixtures = Dir.children(dir).select(&.ends_with?(".ll")).sort
    return blind("no fixtures in #{dir}") if fixtures.empty?
    failures = 0
    fixtures.each do |file|
      name = file.rchop(".ll")
      result = scan_file(File.join(dir, file), stop_unless_applicable: false)
      callers = result.hits.map(&.caller)
      problem =
        if !result.unreadable.empty?
          "cannot judge: #{result.unreadable.first}"
        elsif name.starts_with?("hit_")
          if !result.applicable?
            "not scanned (#{result.triple})"
          elsif callers.empty?
            "no hit"
          elsif bad = callers.find(&.includes?("clean_"))
            "named #{bad}"
          end
        elsif name.starts_with?("clean_")
          if !result.applicable?
            "not scanned (#{result.triple})"
          elsif !callers.empty?
            "hit #{callers.join(", ")}"
          end
        elsif name.starts_with?("not_applicable_")
          "scanned as applicable (#{result.triple})" if result.applicable?
        else
          "the name says no outcome (hit_*, clean_*, not_applicable_*)"
        end
      if problem
        failures += 1
        puts "FAIL #{name}: #{problem}"
      else
        puts "ok   #{name}"
      end
    end
    puts "crymble-x87-scan --self-test: #{fixtures.size - failures} of #{fixtures.size} fixtures hold"
    failures == 0 ? EXIT_CLEAN : EXIT_HIT
  end

  USAGE = <<-TEXT
    usage: crymble-x87-scan [--min N] <binary> <its .ll>   0 clean or not applicable, 1 hits, 2 blind
           crymble-x87-scan --control <binary> <its .ll>   0 when the scan finds a hit, else 2
           crymble-x87-scan --self-test <fixture dir>      0 when every fixture gives its expected outcome
    TEXT

  def self.main(args : Array(String)) : Int32
    case args.first?
    when "-h", "--help"
      puts USAGE
      EXIT_CLEAN
    when "--self-test"
      return usage_error unless args.size == 2
      self_test(args[1])
    when "--control"
      return usage_error unless args.size == 3
      control(args[1], args[2])
    else
      floor = DEFAULT_FLOOR
      rest = args
      if rest.first? == "--min"
        return usage_error unless rest.size >= 2 && (n = rest[1].to_i?) && n >= 0
        floor = n
        rest = rest[2..]
      end
      return usage_error unless rest.size == 2 && rest.none?(&.starts_with?("-"))
      scan_pair(rest[0], rest[1], floor)
    end
  end

  def self.usage_error : Int32
    STDERR.puts USAGE
    EXIT_BLIND
  end
end

# Whatever goes wrong inside the scan, it is no verdict: blind (2), never the 1 of an unhandled exception, which
# would read as a hit.
code = begin
  CrymbleX87Scan.main(ARGV)
rescue ex
  CrymbleX87Scan.blind("the scan failed: #{ex.class}: #{ex.message}")
end
exit code
