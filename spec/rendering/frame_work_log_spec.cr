require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/configurable_matrix_adapter"
require "../../src/testing/perf_counters"

# Validates the FrameWorkLog INSTRUMENT (not the app): the on-disk log must be self-describing and
# carry every field needed to reconstruct a frame offline — because it is run in --release without a
# live analyst. Feeds known counter values through record() and asserts each column's value round-trips
# through the TSV, named and in order. (The "no per-frame File.open / one buffered line per frame"
# low-overhead property is structural; see FrameWorkLog — this spec guards completeness + parseability.)

# The log's columns, in order: a reader of the TSV finds a column by this header
private WORK_LOG_COLUMNS = %w[
  frame t_ms dt_ms total_ms layout_ms render_ms composite_ms display_ms
  cause_layout cause_rebuilds cause_mousedown
  layers_total layers_rendered composites vpcache recollect
  widgets_rendered
  blit_shift recenter realloc
  panel_walk popup_walk state_sweep drop_target row_cache
  absolute_bounds mark_render measure
]

private class WorkLogApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::Text.new("x")
  end
end

# The log's data rows (the legend and the header dropped), each cell by column name
private def work_log_rows(path : String) : Array(Hash(String, String))
  data = File.read_lines(path).reject(&.starts_with?("#"))
  data.first.split('\t').should eq(WORK_LOG_COLUMNS) # the header names every column, in order
  data[1..].map do |line|
    cells = line.split('\t')
    cells.size.should eq(WORK_LOG_COLUMNS.size) # no ragged rows
    WORK_LOG_COLUMNS.zip(cells).to_h
  end
end

# A frame's this-frame LayerRenderer counters, as the renderer leaves them when the log records it: `base` + 1 ... + 9,
# one value per column, so a column showing another's counter cannot pass
private def set_frame_counters(base : Int32) : Nil
  fc = CrymbleUI::LayerRenderer::FrameCounters
  fc.frame_layers_total = base + 1
  fc.frame_layers_needing_render = base + 2
  fc.frame_composite_count = base + 3
  fc.frame_viewport_cache_count = base + 4
  fc.frame_layer_recollect_count = base + 5
  fc.frame_widget_count = base + 6
  fc.frame_blit_shift_count = base + 7
  fc.frame_full_recenter_count = base + 8
  fc.frame_realloc_count = base + 9
end

# The cumulative counters' bumps of one frame: `base` + 1 ... + 6 for the Widget counters, `base` + 7 for the
# drop-target visits, each bump by one as their walks bump them
private def bump_cumulative(base : Int32) : Nil
  wc = CrymbleUI::Widget::Counters
  (base + 1).times { wc.panel_walk_visits &+= 1 }
  (base + 2).times { wc.popup_walk_visits &+= 1 }
  (base + 3).times { wc.state_sweep_visits &+= 1 }
  (base + 4).times { wc.absolute_bounds_count &+= 1 }
  (base + 5).times { wc.mark_render_count &+= 1 }
  (base + 6).times { wc.measure_count &+= 1 }
  (base + 7).times { CrymbleUI::DragManager::Counters.drop_target_visits &+= 1 }
end

# The row-geometry entries a fresh matrix of `rows` rows rebuilds: its whole row-size cache, as update_visible_cells
# rebuilds it
private def rebuild_row_cache(rows : Int32) : Int32
  CrymbleUI::VirtualMatrix.new(adapter: ConfigurableMatrixAdapter.new(0, 0, 1, 1, rows, 3)).placed_row_sizes.size
end

describe "FrameWorkLog" do
  it "names its columns in their log order" do
    CrymbleUI::FrameWorkLog::COLUMNS.should eq(WORK_LOG_COLUMNS)
  end

  # Every column's value, two frames: the this-frame counters as read, the cumulative ones as this frame's delta from
  # the baselines the log took when it opened and advanced at each row (every one moved before it opened, so a delta
  # against 0 shows; and between the rows, so a baseline left behind shows)
  it "logs every column's value: the frame's own counters as read, the cumulative ones as this frame's delta" do
    path = File.tempname("worklog", ".tsv")
    saved = CrymbleUI::LayerRenderer.instrument_snapshot
    saved_drops = CrymbleUI::DragManager::Counters.drop_target_visits
    log = nil
    begin
      app = WorkLogApp.new
      app.build_tree
      app.rebuild
      bump_cumulative(100) # before the log opens: its baselines must take these in
      rebuild_row_cache(40)
      CrymbleUI::App.rebuild_count.should be > 0
      CrymbleUI::VirtualMatrix::Counters.row_cache_rebuild_rows.should be > 0

      log = CrymbleUI::FrameWorkLog.new(path)
      log.enabled?.should be_true

      set_frame_counters(10)
      bump_cumulative(20)
      2.times { app.rebuild }
      rebuild_row_cache(5).should eq(5)
      log.record(1.0, 2.0, 3.0, 0.5, did_layout: true, mouse_down: false)
      CrymbleUI::LayerRenderer.reset_frame_counters # as the renderer does after the row

      set_frame_counters(50)
      bump_cumulative(30)
      app.rebuild
      (rebuild_row_cache(8) + rebuild_row_cache(2)).should eq(10)
      log.record(0.1, 0.0, 0.2, 0.125, did_layout: false, mouse_down: true)
      log.close
      log = nil

      File.read_lines(path).count(&.starts_with?("#")).should be > 0 # a human/machine legend is present
      rows = work_log_rows(path)
      rows.size.should eq(2)
      r1, r2 = rows[0], rows[1]
      rows.each do |r|
        r["t_ms"].to_f.should be >= 0.0 # wall clock: only its shape is fixed
        r["dt_ms"].to_f.should be >= 0.0
      end
      r1["dt_ms"].should eq(r1["t_ms"]) # the first frame's interval starts where the log does
      r2["t_ms"].to_f.should be >= r1["t_ms"].to_f

      r1.reject("t_ms", "dt_ms").should eq({
        "frame" => "1", "total_ms" => "6.5", "layout_ms" => "1.0", "render_ms" => "2.0", "composite_ms" => "3.0",
        "display_ms" => "0.5", "cause_layout" => "1", "cause_rebuilds" => "2", "cause_mousedown" => "0",
        "layers_total" => "11", "layers_rendered" => "12", "composites" => "13", "vpcache" => "14", "recollect" => "15",
        "widgets_rendered" => "16", "blit_shift" => "17", "recenter" => "18", "realloc" => "19",
        "panel_walk" => "21", "popup_walk" => "22", "state_sweep" => "23", "drop_target" => "27", "row_cache" => "5",
        "absolute_bounds" => "24", "mark_render" => "25", "measure" => "26",
      })
      r2.reject("t_ms", "dt_ms").should eq({
        "frame" => "2", "total_ms" => "0.425", "layout_ms" => "0.1", "render_ms" => "0.0", "composite_ms" => "0.2",
        "display_ms" => "0.125", "cause_layout" => "0", "cause_rebuilds" => "1", "cause_mousedown" => "1",
        "layers_total" => "51", "layers_rendered" => "52", "composites" => "53", "vpcache" => "54", "recollect" => "55",
        "widgets_rendered" => "56", "blit_shift" => "57", "recenter" => "58", "realloc" => "59",
        "panel_walk" => "31", "popup_walk" => "32", "state_sweep" => "33", "drop_target" => "37", "row_cache" => "10",
        "absolute_bounds" => "34", "mark_render" => "35", "measure" => "36",
      })
    ensure
      log.try(&.close)
      CrymbleUI::LayerRenderer.restore_instruments(saved)
      CrymbleUI::DragManager::Counters.drop_target_visits = saved_drops
      File.delete?(path)
    end
  end

  it "is a zero-cost no-op when no path is configured" do
    log = CrymbleUI::FrameWorkLog.new(nil)
    log.enabled?.should be_false
    # record must not raise, allocate or touch disk when disabled
    log.record(9.0, 9.0, 9.0, 9.0, did_layout: true, mouse_down: true)
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open # the bytes this thread asks the GC for, exactly
      begin
        counters.measure { 100.times { log.record(9.0, 9.0, 9.0, 9.0, did_layout: true, mouse_down: true) } }
          .gc_bytes.should eq(0)
      ensure
        counters.close
      end
    end
    log.close
  end

  # Instrumentation never raises: the cumulative counters wrap (`&+=`), so the log differences two readings with
  # `&-`. A checked `-` raised on every logged frame after a wrap, and the log exists for --release runs.
  it "logs the true per-frame delta when a cumulative counter wraps between two frames" do
    path = File.tempname("worklog", ".tsv")
    saved_absb = CrymbleUI::Widget::Counters.absolute_bounds_count
    saved_panel = CrymbleUI::Widget::Counters.panel_walk_visits
    log = nil
    begin
      CrymbleUI::Widget::Counters.absolute_bounds_count = Int32::MAX - 2
      CrymbleUI::Widget::Counters.panel_walk_visits = Int32::MAX - 2
      log = CrymbleUI::FrameWorkLog.new(path) # the baselines are read here, just below MAX

      5.times { CrymbleUI::Widget::Counters.absolute_bounds_count &+= 1 } # wraps on the third
      CrymbleUI::Widget::Counters.panel_walk_visits &+= 4                    # wraps on the third
      CrymbleUI::Widget::Counters.absolute_bounds_count.should be < 0         # both really wrapped
      CrymbleUI::Widget::Counters.panel_walk_visits.should be < 0
      log.record(1.0, 1.0, 1.0, 1.0, did_layout: false, mouse_down: false)
      log.close
      log = nil

      row = work_log_rows(path).first
      row["absolute_bounds"].should eq("5")
      row["panel_walk"].should eq("4")
      # a counter nothing bumped since the log opened logs 0
      {"cause_rebuilds", "drop_target", "row_cache", "measure"}.each { |name| row[name].should eq("0") }
    ensure
      log.try(&.close)
      CrymbleUI::Widget::Counters.absolute_bounds_count = saved_absb
      CrymbleUI::Widget::Counters.panel_walk_visits = saved_panel
      File.delete?(path)
    end
  end
end
