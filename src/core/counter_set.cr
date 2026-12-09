module CrymbleUI
  # ONE MECHANISM FOR EVERY SET OF PROCESS-WIDE COUNTERS (Widget::Counters, LayerRenderer::Counters, GpuWork,
  # GpuWork::Switch, App::Counters, DragManager::Counters, VirtualMatrix::Counters): a module that holds counters and
  # nothing else includes CounterSet, and gets its snapshot, its allocation-free read (the scorecard's and
  # FrameWorkLog's), its names, its restore (the cache validator's, around its own render) and
  # its reset - generated from EVERY class variable it holds, so nothing is selected and a counter added later is
  # covered. A class variable that is no Int is a compile error here.
  #
  # A counter lives in such a module, never on a class with subclasses or a module that is included: Crystal copies a
  # class variable per subclass and per includer, and an instance method is instantiated per receiver type, so a bare
  # `@@x &+= 1` in a Widget instance method bumped the receiver's own copy - Widget's never moved. A module that is only
  # a namespace has one copy, whoever bumps it (`Widget::Counters.layout_count &+= 1`, always `&+=`: an instrument never
  # raises).
  module CounterSet
    macro included
      # The counters' values, in counter_names' order
      def self.counter_snapshot : Array(Int64)
        size = \{{ @type.class_vars.size }}
        Array(Int64).build(size) { |buffer| counter_values(Slice.new(buffer, size)); size }
      end

      # The counters into `values` (counter_names' order, at least that many), allocating nothing
      def self.counter_values(values : Slice(Int64)) : Nil
        \{% for v, i in @type.class_vars %}
          \{% raise "#{@type}: @@#{v.name} is a #{v.type}, not a counter - a CounterSet holds Int counters only" unless v.type <= Int %}
          values[\{{i}}] = @@\{{v.name}}.to_i64!
        \{% end %}
      end

      # The counters' names, in their declaration order
      def self.counter_names : Array(String)
        \{% if @type.class_vars.empty? %} [] of String \{% else %} \{{ @type.class_vars.map(&.name.stringify) }} \{% end %}
      end

      def self.restore_counters(values : Array(Int64)) : Nil
        \{% for v, i in @type.class_vars %}
          @@\{{v.name}} = \{{v.type}}.new!(values[\{{i}}])
        \{% end %}
      end

      def self.reset : Nil
        \{% for v in @type.class_vars %}
          @@\{{v.name}} = \{{v.type}}.zero
        \{% end %}
      end
    end
  end
end
