require "./spec_clock"

# EVERY EXAMPLE ASSERTS. An example that holds no assertion passes whatever the code does. This reads the code the spec
# binaries compile of the repository (SpecClock.compiled: every spec, the testing library, the spec code they
# require), each file with the one reader of spec files (CiCoverage.read), and names every example (`it` with a
# block) that holds no call that asserts anywhere in its block - a branch, a block and a proc included. A call asserts
# when it is
#   - an expectation or a check by its name, on any receiver: `should`, `should_not`, `assert_*`, `expect_*`
#     (expect_raises; a production check such as CacheValidation.assert_no_failures!, whose code is not read; a
#     spec-side def so named is credited by its name too);
#   - without a receiver: `fail`; a `raise` in the example itself (in a helper, a raise refuses bad input); or a call
#     of a spec-side helper that holds one - a def, or a proc literal bound to a variable (called by `.call`) - derived
#     by one fixpoint over all spec code, so a helper through another counts.
# Helpers are known by name only (the reader sees no types), so three rules keep a name from crediting what it does
# not call: a name is a helper only when every spec-side body of that name asserts (a fake's `build` does not make the
# helper `build` one); a call on a receiver counts by its check name alone (`r.settle_rendering` may be a production
# method sharing a helper's name); and a bare call counts as a helper's only with arguments, parentheses or a block (a
# variable read looks like a bare call with none, and the reader passes over the assignment in a macro block it does
# not read). What these rules leave to the name: a method of a spec-side class called bare inside it is a helper of
# its name like any other; `v.call` is credited when `v` names an asserting helper, whatever `v` holds (a parameter of
# that name too - today only unpaintable_geometry_spec's local procs are called so); and a def in a macro block the
# reader passes over is not among a name's bodies.
# Its reach is "holds", not "reaches": an assertion that a path may skip (a branch, a `next`, a `pending!`) is credited
# - the environment gates (a child-process arm, a hardware `pending!`) are such paths by design. Nor does it see an
# example a `macro` definition makes or one whose block is passed on (`it(name, &block)`): the tree has neither, and
# spec/tools/ci_coverage_spec.cr refuses a spec file's macro that names an example.
# What it cannot read it refuses: a file the reader cannot read, a require that names no file. An assertion that only
# a macro makes, or that a macro block the reader passes over holds, is not seen: that fails toward a finding.
module SpecAssertions
  # Calls that assert on any receiver (`raise` only in the example's own block)
  CHECK = /\A(?:should(?:_not)?\z|assert_|expect_)/

  # The findings in `specs` (path => text): every example that holds no assertion, and every file it cannot read
  def self.findings(specs : Hash(String, String)) : Array(SpecClock::Finding)
    found = [] of SpecClock::Finding
    collector = Collector.new
    specs.keys.sort.each do |file|
      collector.file = file
      CiCoverage.read(file, specs[file]).ast.accept(collector)
    rescue e : CiCoverage::Unreadable
      found << SpecClock::Finding.new(file, 0, "cannot judge: #{e.message}")
    end
    helpers = Set(String).new
    loop do
      more = collector.bodies.compact_map do |name, bodies|
        name if !helpers.includes?(name) && bodies.all? { |body| asserts?(body, helpers, false) }
      end
      break if more.empty?
      helpers.concat(more)
    end
    collector.examples.each do |(file, example)|
      next if asserts?(example.block.not_nil!, helpers, true)
      line = example.location.not_nil!.line_number
      found << SpecClock::Finding.new(file, line, "asserts nothing: #{example.args.first?}")
    end
    found
  end

  # The same for a repository's spec code, and a refusal for each require there that names no file
  def self.findings_in(root : String) : Array(SpecClock::Finding)
    specs, unresolved = SpecClock.compiled(root)
    unresolved + findings(specs)
  end

  private def self.asserts?(node : Crystal::ASTNode, helpers : Set(String), example : Bool) : Bool
    finder = Finder.new(helpers, example)
    node.accept(finder)
    finder.found
  end

  # The examples, and by name the bodies of the defs and of the proc literals bound to a variable
  private class Collector < Crystal::Visitor
    property file = ""
    getter examples = [] of {String, Crystal::Call}
    getter bodies = Hash(String, Array(Crystal::ASTNode)).new { |hash, name| hash[name] = [] of Crystal::ASTNode }

    def visit(node : Crystal::Call) : Bool
      examples << {file, node} if node.name == "it" && node.obj.nil? && node.block
      true
    end

    def visit(node : Crystal::Def) : Bool
      bodies[node.name] << node.body
      true
    end

    # A proc literal's body is read as code, not as a def named `->`
    def visit(node : Crystal::ProcLiteral) : Bool
      node.def.body.accept(self)
      false
    end

    def visit(node : Crystal::Assign) : Bool
      target, value = node.target, node.value
      bodies[target.name] << value.def.body if target.is_a?(Crystal::Var) && value.is_a?(Crystal::ProcLiteral)
      true
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end
  end

  # Whether a tree holds a call that asserts (the header), given the helpers derived so far
  private class Finder < Crystal::Visitor
    getter found = false

    def initialize(@helpers : Set(String), @example : Bool)
    end

    def visit(node : Crystal::Call) : Bool
      obj, name = node.obj, node.name
      if name == "call" && obj.is_a?(Crystal::Var) # a local proc's call: a call of its variable's name
        @found ||= @helpers.includes?(obj.name)
      elsif obj
        @found ||= name.matches?(CHECK)
      else
        called = !node.args.empty? || node.has_parentheses? || !!(node.block || node.block_arg || node.named_args)
        @found ||= name.matches?(CHECK) || name == "fail" || (@example && name == "raise") ||
                   (called && @helpers.includes?(name))
      end
      !@found
    end

    def visit(node : Crystal::ASTNode) : Bool
      !@found
    end
  end
end
