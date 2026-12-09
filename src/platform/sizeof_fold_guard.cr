# A guard against one compiler defect: types whose size the compiler fixes before the program is complete.
#
# The semantic pass folds `sizeof` / `instance_sizeof` to a number when it first types the call (Reference#dup is
# `copy_from(self, instance_sizeof(self))`). A module whose includers are structs, or an abstract struct, has the size
# of its largest includer / subclass - which can grow while the program is still being typed (a generic struct
# instantiated later). A type holding one BY VALUE then gets a short folded size: its `dup` copies short and loses its
# tail, silently (core's reference cells lost their constrainer's column). Upstream: crystal-lang/crystal PR #17609
# ("Don't precompute sizeof and offsetof of types holding a module or an abstract struct"; cf. #13688).
#
# THE RULE, checked over the whole program at compile time (an empty method at run time): no instance variable of
# OUR code may reach, by value, a module with a value includer or an abstract struct with a subclass. "By value": the
# ivar's type, then through union members, Tuple / NamedTuple elements, StaticArray's buffer and the instance
# variables of any other struct - never through a Pointer, a Slice or a reference. A module's includers count through
# its generic and through included modules. (A module whose includers are all classes - or metaclasses, a module that
# `extend`s it: a type id - is a pointer at any typing order: not a hit. A non-generic value includer cannot grow, but
# is flagged too.) A hit fails the build, naming the type, the ivar, what it reaches and one includer; the remedy is
# class includers / an abstract class (core's ReferenceModifier /
# ReferenceConstrainer are classes for this). "Ours": a type with no method, or with one outside the stdlib's
# directory (shards in lib/ are ours - crymble-ui is one in core's build). Remove once #17609 ships in every compiler
# shard.yml allows.
module CrymbleUI
  module SizeofFoldGuard
    def self.check : Nil
      {% begin %}
        {% f0 = Object.methods.first.filename %}
        {% sep = f0.includes?("\\") ? "\\" : "/" %}
        {% marker = sep + "src" + sep %}
        {% stdlib = f0.split(marker)[0..-2].join(marker) + marker %}
        {% if __FILE__.starts_with?(stdlib) || !f0.starts_with?(stdlib) %}
          {% raise "SizeofFoldGuard cannot tell the stdlib (#{stdlib.id}) from our code (#{__FILE__.id})" %}
        {% end %}
        {% hits = [] of StringLiteral %}
        {% for t in Object.all_subclasses %}
          {% ms = t.methods %}
          {% unless !ms.empty? && ms.all? { |d| (d.filename || "").starts_with?(stdlib) } %}
            {% for iv in t.instance_vars %}
              {% work = [iv.type] %}
              {% seen = [] of StringLiteral %}
              {% for i in 0..100 %}
                {% if i < work.size %}
                  {% m = work[i] %}
                  {% key = m.stringify %}
                  {% unless seen.includes?(key) %}
                    {% seen << key %}
                    {% if m.union? %}
                      {% work = work + m.union_types.reject { |x| seen.includes?(x.stringify) } %}
                    {% elsif m.module? %}
                      {% mods = [m, parse_type(m.name(generic_args: false).stringify).resolve] %}
                      {% values = [] of TypeNode %}
                      {% for j in 0..50 %}
                        {% if j < mods.size %}
                          {% for x in mods[j].includers %}
                            {% if x.module? %}
                              {% mods << x unless mods.includes?(x) %}
                            {% elsif !(x < Reference) && !x.stringify.ends_with?(":Module") && !x.stringify.ends_with?(".class") %}
                              {% values << x %}
                            {% end %}
                          {% end %}
                        {% end %}
                      {% end %}
                      {% raise "SizeofFoldGuard: #{m} has more than 51 modules to close over - raise the bound" if mods.size > 51 %}
                      {% unless values.empty? %}
                        {% hits << "#{t}##{iv.name} reaches #{m} (through #{iv.type}), a module with the value includer #{values.first}" %}
                      {% end %}
                    {% elsif m.abstract? && m < Struct %}
                      {% unless m.all_subclasses.empty? %}
                        {% hits << "#{t}##{iv.name} reaches #{m} (through #{iv.type}), an abstract struct (subclass #{m.all_subclasses.first})" %}
                      {% end %}
                    {% elsif key.starts_with?("Tuple(") %}
                      {% work = work + m.type_vars.reject { |x| seen.includes?(x.stringify) } %}
                    {% elsif key.starts_with?("NamedTuple(") %}
                      {% work = work + m.keys.map { |k| m[k] }.reject { |x| seen.includes?(x.stringify) } %}
                    {% elsif m < Struct || key.starts_with?("StaticArray(") %}
                      {% work = work + m.instance_vars.map(&.type).reject { |x| seen.includes?(x.stringify) } %}
                    {% end %}
                  {% end %}
                {% end %}
              {% end %}
              {% raise "SizeofFoldGuard: #{t}##{iv.name} reaches more than 101 types by value - raise the bound" if work.size > 101 %}
            {% end %}
          {% end %}
        {% end %}
        {% unless hits.empty? %}
          {% raise "SizeofFoldGuard (crystal-lang/crystal PR #17609): #{hits.size} instance variable(s) hold by value a type " +
                   "whose size the compiler may fix before the program is complete - a dup copies short. Make the " +
                   "includers / subclasses classes (see src/platform/sizeof_fold_guard.cr):\n  " + hits.join("\n  ") %}
        {% end %}
      {% end %}
    end
  end
end

# Typed at the end of the program, when every type and the program's generic instances exist - except instances only
# code from a LATER `macro finished` hook creates (typed after this one; none of today's hooks creates a type).
macro finished
  CrymbleUI::SizeofFoldGuard.check
end
