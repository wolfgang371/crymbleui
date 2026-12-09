require "../spec_helper"
require "../../src/layout/split_view"

# Setters nothing outside their own class writes (audited 2026-12-06: crymbleui's src, spec, examples, tutorials and
# the app embrace core's src and spec): a gesture's state and a few layout bookkeeping fields. Their setters are
# private, so a write from outside does not compile; their getters stay public (specs and the app read them).
# Read from the compiled classes themselves (the macro's view of each def's visibility).
describe "setters only their own class writes" do
  it "are private, and their getters public" do
    # {class, field, every setter def's visibility (an overload is a setter too), the getter's}, read by the macro; the
    # expectations stand outside it
    found = [] of {String, String, Array(Symbol), Symbol}
    {% begin %}
      {% for pair in [
                       {CrymbleUI::ScrollView, ["drag_start_offset", "drag_start_point", "interaction_mode"]},
                       {CrymbleUI::TextInput, ["selection_anchor", "value_before_edit", "goal_column", "pending_replace"]},
                       {CrymbleUI::SplitView, ["drag_bar", "drag_from", "drag_sizes"]},
                       {CrymbleUI::WindowPanel, ["drag_offset", "resize_edge", "resize_start_pos", "press_start_bounds",
                                                 "interaction_mode", "pre_maximize_bounds", "user_moved_y", "user_sized"]},
                       {CrymbleUI::Window, ["overlay_version"]},
                     ] %}
        {% type = pair[0].resolve %}
        {% for name in pair[1] %}
          {% setters = type.methods.select { |d| d.name.stringify == name + "=" } %}
          {% getter = type.methods.find { |d| d.name.stringify == name } %}
          found << { {{type.stringify}}, {{name}}, [{{setters.map(&.visibility).splat}}] of Symbol, {{getter ? getter.visibility : :missing}} }
        {% end %}
      {% end %}
    {% end %}
    found.size.should eq(19)
    found.reject { |(_, _, setters, getter)| !setters.empty? && setters.all?(:private) && getter == :public }
      .should eq([] of {String, String, Array(Symbol), Symbol})
  end
end
