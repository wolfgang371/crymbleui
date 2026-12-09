require "../spec_helper"

# LINT: the size queries and the layout are templates. `Widget#measure`, `#min_intrinsic_width`,
# `#min_intrinsic_height`, `#natural_width` and `#layout` are the one entry every question and every layout passes
# (src/core/widget.cr); a widget answers in its hook - perform_measure, perform_min_intrinsic_width/height,
# perform_natural_width - and lays out in perform_layout. Crystal has no `final`, and a module's def is invisible to
# `method_added`, so the rule is checked over the sources: a widget redefining an entry would answer (or lay out) past
# the template - its memo, its held answers, who laid it out.
private def query_entry_definitions : Array(String)
  entry = Regex.new("^\\s*(?:private |protected )?def (?:(?:measure|layout)\\(\\w+ ?: ?(?:::)?(?:CrymbleUI::)?BoxConstraints|min_intrinsic_(?:width|height)\\(|natural_width\\s*(?::|$))")
  found = [] of String
  {"src", "spec", "examples", "tutorials", "tools"}.each do |dir|
    src_glob("#{dir}/**/*.cr").each do |path|
      next if path == "src/core/widget.cr"
      File.read_lines(path).each_with_index do |line, i|
        found << "#{path}:#{i + 1}" if line.matches?(entry)
      end
    end
  end
  found
end

describe "the size queries" do
  it "are defined once, in Widget: every widget answers in its perform_ hook" do
    widget = File.read("src/core/widget.cr") # the instrument: the entries the regex names are there
    widget.should contain("def measure(constraints : BoxConstraints) : Size")
    widget.should contain("def natural_width : Float64")
    widget.should contain("def layout(constraints : BoxConstraints, position : Vec2")
    query_entry_definitions.should eq([] of String)
  end
end
