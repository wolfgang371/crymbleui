require "./scorecard"
require "./perf_counters"
require "../rendering/gpu_work"

module CrymbleUI
  module Scorecard
    # The counters a scorecard reads, live: the GPU ledger (ledger.*, its shown fields), the renderer's own counters
    # (renderer.layer.* / renderer.widget.*, LayerRenderer's and Widget's generated snapshots), the bytes this thread
    # asked the GC for (cpu.gc_bytes) and its instructions - under callgrind its Ir (cpu.instructions, the gated count:
    # src/testing/callgrind.cr, the dumps at `callgrind_out`), natively the hardware's (cpu.hw_instructions: instructions
    # minus far transfers, and cpu.cycles - a local signal, never gated: PerfCounters). Open it on the pinned fiber that
    # runs the frames (the runner's: the measuring process's main one; in a spec, CrymbleUI.on_gui_thread) - its
    # counters refuse any other (Testing::Pin). A count this process cannot read is absent.
    class LiveSource
      include CounterSource

      getter names : Array(String)
      # each CPU counter's slot in `names`, -1 where this process cannot read it
      @hw_slot : Int32
      @cycles_slot : Int32
      @ir_slot : Int32
      @gc_slot : Int32

      def initialize(callgrind_out : String? = nil)
        @callgrind = Testing::Callgrind::Counter.open(callgrind_out)
        @cpu = Testing::PerfCounters.open
        @not_counted = false
        # THE TABLE, fixed here: every name and slot made once, outside every measured window. The deterministic
        # counters first (each CounterSet's whole snapshot, read into a scratch table; the ledger's switch state,
        # GpuWork::Switch, is no counter and not shown), then the CPU counters this process can read.
        @ledger = Slice(Int64).new(GpuWork.counter_names.size, 0_i64)
        @frame = Slice(Int64).new(LayerRenderer::FrameCounters.counter_names.size, 0_i64)
        @layer = Slice(Int64).new(LayerRenderer::Counters.counter_names.size, 0_i64)
        @widget = Slice(Int64).new(Widget::Counters.counter_names.size, 0_i64)
        @names = GpuWork.counter_names.map { |n| "ledger.#{n}" } +
                 LayerRenderer::FrameCounters.counter_names.map { |n| "renderer.layer.#{n}" } +
                 LayerRenderer::Counters.counter_names.map { |n| "renderer.layer.#{n}" } +
                 Widget::Counters.counter_names.map { |n| "renderer.widget.#{n}" }
        hardware = @cpu.open? # a group with no counters still has its slots: its reads say "not counted"
        @hw_slot = hardware && @cpu.far_transfers? ? slot("cpu.hw_instructions") : -1
        @cycles_slot = hardware ? slot("cpu.cycles") : -1
        @ir_slot = @callgrind ? slot("cpu.instructions") : -1
        @gc_slot = slot("cpu.gc_bytes")
      end

      private def slot(name : String) : Int32
        @names << name
        @names.size - 1
      end

      # The gated count this process read, as its dumps name it: "callgrind <version>" (the creator; the CLI signs it
      # with the CPU it sees: Scorecard.counter_probe), "failed" when a dump could not be read back, "none" outside
      # callgrind
      def counter : String
        if c = @callgrind
          c.failed? ? "failed" : c.creator
        else
          "none"
        end
      end

      # The hardware count this process read: "counted" (instructions and far transfers in one pinned group, the
      # whole time), "not counted" (a read of a group that got no counters - pinned events before it leave it too few: no
      # hardware count holds), "no far-transfer event" (this vendor's is unknown or did not open: no exact count),
      # "none" (no perf_event, or under valgrind)
      def hardware : String
        return "none" unless @cpu.open?
        return "not counted" if @not_counted
        @cpu.far_transfers? ? "counted" : "no far-transfer event"
      end

      # The callgrind counter (its dumps: Scorecard.window_libraries reads their objects), nil outside callgrind
      def callgrind : Testing::Callgrind::Counter?
        @callgrind
      end

      # The window's own counts are sampled at its very edge: at the opening after the deterministic counters, at the
      # closing before them. In between lies only the scenario's work and the samples' own tails and heads: the
      # hardware read's (PerfCounters#read), callgrind's around its dump (its collection off while it reads).
      def read(values : Slice(Int64), edge : Edge) : Nil
        if edge.opens?
          read_deterministic(values)
          read_cpu(values, edge)
        else
          read_cpu(values, edge)
          read_deterministic(values)
        end
      end

      # The ledger's and the renderer's counters into their slots
      private def read_deterministic(values : Slice(Int64)) : Nil
        at = read_set(GpuWork, @ledger, values, 0)
        at = read_set(LayerRenderer::FrameCounters, @frame, values, at)
        at = read_set(LayerRenderer::Counters, @layer, values, at)
        read_set(Widget::Counters, @widget, values, at)
      end

      # One CounterSet's values into `values` from slot `at` (through its scratch table); the next free slot
      private def read_set(set, table : Slice(Int64), values : Slice(Int64), at : Int32) : Int32
        set.counter_values(table)
        table.each { |v| values[at] = v; at += 1 }
        at
      end

      # The CPU counters into their slots. Callgrind's Ir counts from the end of one read (its collection back on) to
      # the start of the next, so it is read last at the opening and first at the closing; the hardware's and the GC
      # bytes are one sample (under valgrind no hardware counter is open, natively no callgrind: never both)
      private def read_cpu(values : Slice(Int64), edge : Edge) : Nil
        c = @callgrind
        values[@ir_slot] = c.read if c && edge.closes?
        sample = @cpu.read
        if @hw_slot >= 0 || @cycles_slot >= 0
          @not_counted = true unless sample.counted
          # every read alike, so each delta has both ends; a read not counted voids the count at the end (hardware)
          values[@hw_slot] = sample.instructions &- sample.far_transfers if @hw_slot >= 0
          values[@cycles_slot] = sample.cycles if @cycles_slot >= 0
        end
        values[@gc_slot] = sample.gc_bytes
        values[@ir_slot] = c.read if c && edge.opens?
      end

      def close : Nil
        @cpu.close
      end
    end
  end
end
