# THE LIBRARY'S x87 SCAN PROBE: a program that keeps every widget scalar getter a function of its own, so a release
# build of it, scanned by bin/crymble-x87-scan, sees each getter's body as some program will compile it.
#
# Why a probe and not an app: whether a getter makes the tail jump depends on the program that compiles it. An app
# that reads a getter from one place gets it inlined there, and its scan is clean; a program that reads it from two
# places keeps it standalone, and there the jump shows. crymbleui-rs's static library is such a program (its
# property reader reads every getter): its release build hit `DropZoneBox#hover_color` (whose theme arm tail-called
# `Theme.current`, then a ThemeData returned by value with three doubles of it on the x87 stack) while the showcase
# and drag_drop_demo scanned clean. Here every zero-argument public method of every widget class, its own and those
# of the modules it includes, that declares a scalar or Color return type (X87_SCAN_PROBE_RETURNS) is taken as a
# proc, so its address escapes and its body stays a function. A getter ending in a call that returns a struct
# (`absolute_bounds.x`) is the shape of the jump; a getter returning a struct is the callee, not the caller.
#
# Not covered: methods with arguments, class methods, private and generic classes, classes that are not widgets.
#
# spec/tools/x87_scan_spec.cr builds it --release, requires a clean scan, and requires the named sample's body in the
# build's IR. The getters taken are checked at compile time: none, or the sample not among them, fails the build
# (X87_SCAN_PROBE_LIST=1 prints their number and names while compiling). Never run; it only has to build.
require "../../src/crymble-ui"

X87_SCAN_PROBE_RETURNS = {"Color", "Float64", "Int32", "Bool"}
X87_SCAN_PROBE_SAMPLE  = "CrymbleUI::DropZoneBox#hover_color"

X87_SCAN_PROBE = [] of Void*

{% begin %}
  {% taken = [] of StringLiteral %}
  {% for klass in [CrymbleUI::Widget] + CrymbleUI::Widget.all_subclasses %}
    {% if klass.type_vars.empty? && !klass.private? %}
      {% inherited = klass.superclass.ancestors %}
      {% for source in [klass] + klass.ancestors.select { |a| a.module? && !inherited.includes?(a) } %}
        {% for m in source.methods %}
          {% if m.args.empty? && !m.accepts_block? && m.double_splat.nil? && m.visibility == :public &&
                  X87_SCAN_PROBE_RETURNS.includes?(m.return_type.stringify.gsub(/^(::)?(CrymbleUI::)?/, "")) &&
                  !taken.includes?("#{klass}##{m.name}") %}
            {% taken << "#{klass}##{m.name}" %}
            X87_SCAN_PROBE << ->(w : {{klass}}) { w.{{m.name}} }.pointer
          {% end %}
        {% end %}
      {% end %}
    {% end %}
  {% end %}
  {% raise "x87 scan probe: no getter taken" if taken.empty? %}
  {% raise "x87 scan probe: #{X87_SCAN_PROBE_SAMPLE.id} not taken" unless taken.includes?(X87_SCAN_PROBE_SAMPLE) %}
  {% if env("X87_SCAN_PROBE_LIST") %}{% puts taken.size %}{% puts taken.join("\n") %}{% end %}
{% end %}

puts X87_SCAN_PROBE.size
