require "../widgets/virtual_matrix" # VirtualMatrix::Counters: one of the SETS the ledger reads

module CrymbleUI
  # Per-frame work ledger — a low-overhead, self-describing profiler that attributes every unit of
  # frame work to (timing bucket, cause, volume) so double/wasted work is visible OFFLINE from the log
  # alone. Written to disk only when ENV["CRYMBLE_WORKLOG"] is set (a path); otherwise every call is a
  # single nil-check (zero cost). Enable in a release build with no recompile:
  #
  #     CRYMBLE_WORKLOG=/tmp/work.tsv ./your_app
  #
  # Design for "not a bottleneck":
  #  - Reads counters that are ALREADY incremented on the hot path (the CounterSets in SETS); it adds no
  #    per-widget work of its own, and reads each set allocation-free (counter_values).
  #  - One TSV line per RENDERED frame (idle frames the pull-trigger skips leave a gap in t_ms — that
  #    gap IS the reactive win, visible in the log). No per-work-item logging, no per-frame File.open.
  #  - The output File is IO::Buffered (Crystal), so a per-frame `puts` is a memcpy into an 8 KB buffer;
  #    an explicit flush every FLUSH_EVERY frames caps loss-on-crash to that window at ~1 syscall/256
  #    frames.
  #
  # Every column is PER-FRAME, and every counter column is a CounterSet's counter: LayerRenderer's FrameCounters
  # are this frame's (WindowRenderer zeroes them after the row) and are logged as read; every other set's are
  # cumulative and logged as this frame's delta. Column legend is written at the top of the file.
  class FrameWorkLog
    FLUSH_EVERY = 256

    # Every column, in log order, and the counter it shows (its name in one of SETS) - nil for a value `record` is
    # handed or measures
    SOURCES = {
      "frame" => nil, "t_ms" => nil, "dt_ms" => nil, "total_ms" => nil, "layout_ms" => nil, "render_ms" => nil,
      "composite_ms" => nil, "display_ms" => nil,
      "cause_layout" => nil, "cause_rebuilds" => "rebuild_count", "cause_mousedown" => nil,
      "layers_total" => "frame_layers_total", "layers_rendered" => "frame_layers_needing_render",
      "composites" => "frame_composite_count", "vpcache" => "frame_viewport_cache_count",
      "recollect" => "frame_layer_recollect_count", "widgets_rendered" => "frame_widget_count",
      "blit_shift" => "frame_blit_shift_count", "recenter" => "frame_full_recenter_count",
      "realloc" => "frame_realloc_count", "panel_walk" => "panel_walk_visits", "popup_walk" => "popup_walk_visits",
      "state_sweep" => "state_sweep_visits", "drop_target" => "drop_target_visits",
      "row_cache" => "row_cache_rebuild_rows", "absolute_bounds" => "absolute_bounds_count",
      "mark_render" => "mark_render_count", "measure" => "measure_count",
    }
    COLUMNS = SOURCES.keys

    # The sets the counter columns read - the per-frame one FIRST: every set after it is cumulative
    SETS = {LayerRenderer::FrameCounters,
            Widget::Counters, App::Counters, DragManager::Counters, VirtualMatrix::Counters}

    @io : IO::FileDescriptor?
    @frame : Int32 = 0
    @start = Time.instant
    @last_t = Time.instant
    @offsets = [] of Int32     # each set's first slot in @now
    @slots = [] of Int32       # each column's counter slot in @now, -1 for a value `record` is handed or measures
    @now = Slice(Int64).empty  # every set's counters, read at a row
    @base = Slice(Int64).empty # each cumulative counter's value at the last row; the per-frame ones' stay 0

    def initialize(path : String? = ENV["CRYMBLE_WORKLOG"]?)
      return unless path && !path.empty?
      io = File.new(path, "w")
      io.puts "# crymbleui frame work-ledger v1"
      io.puts "# one row per RENDERED frame; gaps in t_ms = idle frames the pull-trigger skipped (zero cost)."
      io.puts "# timing buckets: layout=framework recompute, render=widget painting, composite=layer-blit/texture, display=GPU present."
      io.puts "# cause_*: layout=structural relayout ran, rebuilds=App.rebuild() calls this frame, mousedown=pointer held."
      io.puts "# walks (panel/popup/state_sweep/drop_target/absolute_bounds) = per-frame FLOOR; should not scale with content."
      io.puts "# all columns are PER-FRAME values (frame_* raw; monotonic counters as this-frame deltas)."
      io.puts COLUMNS.join('\t')
      names = [] of String
      SETS.each { |set| @offsets << names.size; names.concat(set.counter_names) }
      @slots = SOURCES.values.map do |source|
        next -1 unless source
        raise "FrameWorkLog: #{names.count(source)} counters named #{source}, not one" unless names.count(source) == 1
        names.index!(source)
      end
      @now = Slice(Int64).new(names.size)
      @base = Slice(Int64).new(names.size)
      @io = io
      @start = @last_t = Time.instant
      read_counters
      advance_baselines # the first row's deltas leave out what startup and the first build counted
    end

    def enabled? : Bool
      !@io.nil?
    end

    # Called once per rendered frame, BEFORE LayerRenderer.reset_frame_counters. The four phase_ms and
    # the two cause booleans are already computed by the caller; every counter is read here from its set.
    def record(layout_ms : Float64, render_ms : Float64, composite_ms : Float64, display_ms : Float64,
               did_layout : Bool, mouse_down : Bool) : Nil
      io = @io
      return unless io

      now = Time.instant
      @frame &+= 1
      given = {frame: @frame, t_ms: (now - @start).total_milliseconds.round(2),
               dt_ms: (now - @last_t).total_milliseconds.round(2),
               total_ms: (layout_ms + render_ms + composite_ms + display_ms).round(3), layout_ms: layout_ms.round(3),
               render_ms: render_ms.round(3), composite_ms: composite_ms.round(3), display_ms: display_ms.round(3),
               cause_layout: did_layout ? 1 : 0, cause_mousedown: mouse_down ? 1 : 0}
      @last_t = now
      read_counters
      io.puts String.build { |s|
        COLUMNS.each_with_index do |name, i|
          s << '\t' if i > 0
          # a counter: this frame's delta (0 is the per-frame ones' base). The counters wrap (`&+=`), so the
          # difference is `&-`, taken back to Int32: right for every per-frame delta below 2^31, whatever the width
          (slot = @slots[i]) < 0 ? (s << given[name]) : (s << (@now[slot] &- @base[slot]).to_i32!)
        end
      }
      advance_baselines

      io.flush if @frame % FLUSH_EVERY == 0
    end

    def close : Nil
      if io = @io
        io.flush
        io.close
        @io = nil
      end
    end

    private def read_counters : Nil
      SETS.each_with_index { |set, i| set.counter_values(@now + @offsets[i]) }
    end

    # The cumulative counters' baselines move to this row's values; the per-frame set's (the first) stay 0
    private def advance_baselines : Nil
      (@now + @offsets[1]).copy_to(@base + @offsets[1])
    end
  end
end
