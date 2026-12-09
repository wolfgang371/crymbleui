require "../spec_helper"

# LINT: what a size query reads is a layout input. The answer memo and the layout channel see an input only through a
# reactive getter (Widget#reactive_property / theme_property, or a getter that reads a tracked revision first, as
# VirtualMatrix#rows does): a read there registers the asking widget, and a write re-lays it out. A plain field a
# query reads is invisible to both - the memo serves the answer it computed before the field changed. So every field
# the size queries read - perform_measure, perform_min_intrinsic_width/height, perform_natural_width and the methods of the same file they
# call - is read through such a getter, or is constant: written only where the widget is made (`initialize`, a
# declaration's default), or only by the queries themselves (their own memo, keyed by what they read), or listed
# below with the structural write that marks its readers. The check runs over the sources: any other field is a
# finding.

private QUERY_HOOKS = {"perform_measure", "perform_min_intrinsic_width", "perform_min_intrinsic_height", "perform_natural_width"}

# Fields a query may read though other code writes them after the widget is made: each one's writer marks the
# layout that reads it. Name => why.
private QUERY_FIELD_EXCEPTIONS = {
  "@children"    => "the child list: add_child / remove_child mark the parent's layout (structural)",
  "@parent"      => "the link to the parent: written by add_child / remove_child (structural)",
  "@header_item" => "ComboBoxPopup's header: written with the child list (remove_child / adopt, structural)",
  "@check_state_fn" => "ComboBoxItem's check pull (a checkable row counts its gutter): set by ComboBoxPopup while it builds the row, before it adopts it (rebuild_items)",
  "@asked_width" => "WindowPanel's asked width: written only with its reactive width (set_geometry), which settle reads",
  "@floor_args"  => "WindowPanel's floor arguments: what the last settle asked, read while a resize gesture owns the size",
}

private record MiMethod, name : String, sig : String, body : Array(String), line : Int32

# Every `def` of a file with its body (by indentation: the body ends at the `end` level with its `def`)
private def mi_methods(lines : Array(String)) : Array(MiMethod)
  found = [] of MiMethod
  lines.each_with_index do |line, i|
    next unless m = line.match(/^(\s*)(?:private |protected )?def (?:self\.)?([a-z_][a-zA-Z0-9_]*[?!=]?)/)
    indent = m[1]
    next if line.includes?(" end") && line.rstrip.ends_with?("end") && line =~ /;\s*end\s*$/
    body = [] of String
    j = i + 1
    while j < lines.size && lines[j] != "#{indent}end"
      body << lines[j]
      j += 1
    end
    found << MiMethod.new(m[2], line, body, i + 1)
  end
  found
end

private def mi_code(line : String) : String
  line.sub(/#(?![{]).*$/, "").gsub(/"(?:[^"\\]|\\.)*"/, "\"\"")
end

# The plain fields the size queries of `path` read that are neither reactive nor constant: "path:line @field"
private def mi_findings(path : String, reactive : Set(String), written_anywhere : Set(String)) : Array(String)
  lines = File.read_lines(path)
  text = lines.map { |l| mi_code(l) }.join("\n")
  local_reactive = Set(String).new
  text.scan(/^\s*(?:reactive_property|theme_property)\s+([a-z_][a-zA-Z0-9_]*)/m) { |c| local_reactive << "@#{c[1]}" }
  local_known = Set(String).new
  text.scan(/(@[a-z_][a-zA-Z0-9_]*)\s*(?::\s|(?:[-+*\/|&]|\|\||&&)?=(?!=|~))/) { |c| local_known << c[1] }
  text.scan(/^\s*(?:getter|property|setter)\??\s+([a-z_][a-zA-Z0-9_]*)/m) { |c| local_known << "@#{c[1]}" }
  methods = mi_methods(lines)
  by_name = methods.group_by(&.name)
  # the query hooks and, transitively, the same file's methods they call
  reached = Set(String).new
  queue = methods.select { |m| QUERY_HOOKS.includes?(m.name) }.map(&.name).uniq
  until queue.empty?
    name = queue.pop
    next unless reached.add?(name)
    (by_name[name]? || [] of MiMethod).each do |m|
      m.body.each do |l|
        mi_code(l).scan(/(?<![@.\w])([a-z_][a-zA-Z0-9_]*[?!]?)/) do |c|
          queue << c[1] if by_name.has_key?(c[1]) && !QUERY_HOOKS.includes?(c[1]) && !reached.includes?(c[1])
        end
      end
    end
  end
  # a field is constant when nothing but `initialize` and the queries themselves (their memo) writes it
  written_later = Set(String).new
  methods.each do |m|
    next if m.name == "initialize" || reached.includes?(m.name)
    m.sig.scan(/[(,]\s*(@[a-z_][a-zA-Z0-9_]*)/) { |c| written_later << c[1] } # `def update(@width ...)`
    m.body.each do |l|
      mi_code(l).scan(/(@[a-z_][a-zA-Z0-9_]*)\s*(?:[-+*\/|&]|\|\||&&)?=(?!=|~)/) { |c| written_later << c[1] }
      mi_code(l).scan(/(@[a-z_][a-zA-Z0-9_]*)\s*(?:<<|\.(?:push|clear|concat|delete|insert|unshift|pop|shift|merge!|reject!|select!|map!|sort!|replace)\b)/) { |c| written_later << c[1] }
    end
  end
  # a `property` / `setter` writes its field from anywhere
  text.scan(/^\s*(?:property|setter)\??\s+([a-z_][a-zA-Z0-9_]*)/m) { |c| written_later << "@#{c[1]}" }
  written_anywhere.concat(written_later)
  # a getter or property that reads a plain field
  plain_accessors = {} of String => String
  lines.each do |l|
    if m = l.match(/^\s*(?:getter|property)\??\s+([a-z_][a-zA-Z0-9_]*)/)
      plain_accessors[m[1]] = "@#{m[1]}"
    end
  end
  # a getter that reads a tracked revision first (a method of the file whose body captures a layout read): its own
  # field is read through it
  capturing = methods.select { |m| m.body.any?(&.includes?("note_read")) }.map(&.name).to_set
  tracked_getter = methods.select { |m| (first = m.body.first?) && capturing.includes?(first.strip) }.map(&.name).to_set
  found = [] of String
  methods.each do |m|
    next unless reached.includes?(m.name)
    m.body.each_with_index do |l, k|
      code = mi_code(l)
      fields = [] of String
      code.scan(/(@[a-z_][a-zA-Z0-9_]*)(?![a-zA-Z0-9_])(?!\s*(?:[-+*\/|&]|\|\||&&)?=(?!=|~))/) { |c| fields << c[1] }
      code.scan(/(?<![@.\w])([a-z_][a-zA-Z0-9_]*)(?![\w(=])/) { |c| fields << plain_accessors[c[1]] if plain_accessors.has_key?(c[1]) && !by_name.has_key?(c[1]) }
      fields.uniq.each do |f|
        next if QUERY_FIELD_EXCEPTIONS.has_key?(f)
        next if tracked_getter.includes?(m.name) && f == "@#{m.name}"
        # this file's field, or one the class inherits
        is_reactive = local_known.includes?(f) || local_reactive.includes?(f) ? local_reactive.includes?(f) : reactive.includes?(f)
        if is_reactive
          # a reactive field read past its getter is not seen either
          found << "#{path}:#{m.line + k + 1} #{f} (reactive, read past its getter)"
        elsif written_later.includes?(f) || (!local_known.includes?(f) && written_anywhere.includes?(f))
          found << "#{path}:#{m.line + k + 1} #{f}"
        end
      end
    end
  end
  found
end

describe "the size queries' inputs" do
  it "are reactive getters or constant fields" do
    files = src_glob("src/**/*.cr")
    reactive = Set(String).new
    files.each do |path|
      File.read(path).scan(/^\s*(?:reactive_property|theme_property)\s+([a-z_][a-zA-Z0-9_]*)/m) { |c| reactive << "@#{c[1]}" }
    end
    reactive.size.should be > 50 # instrument: the scan sees the declarations
    # two rounds: the second sees every file's later writes (an inherited field written in its own class's file)
    written = Set(String).new
    files.each { |path| mi_findings(path, reactive, written) }
    findings = files.flat_map { |path| mi_findings(path, reactive, written) }
    findings.should eq([] of String)
  end
end
