require "../../src/crymble-ui"
require "../../src/testing/configurable_matrix_adapter"
require "../../src/testing/layer_capture"
require "../../src/testing/composite_order_scene"
require "../../src/testing/scrolled_layer_space_scene"

# SFML PARITY SWEEP — the ONE durable cross-backend instrument that replaces the retired one-off
# autotest fleet. It drives REAL SFML rendering (Y-flip FBOs, real GPU sampling, real font/GC cost —
# the things headless TestRenderBackend is unfaithful to) through three structural configurations and
# the scroll magnitudes that historically produced SFML-only bugs, and asserts on:
#   (1) cv  — the -Dcache_validation immediate-mode validator runs on every viewport_cache content
#             layer (cached buffer vs a fresh to_primitives() re-render): the stale-cache / blit-shift
#             corruption class (row39, vthumb).
#   (2) GAP — black-pixel counting via LayerCapture on the sticky-inclusive WINDOW COMPOSITE (the only
#             sticky-inclusive "what the user sees" view any instrument has): window bg leaking where a
#             cell should be.
#   (2') GARBLE — a content-color probe: the composite over the SCROLL-INVARIANT region (sticky bands
#             for a matrix; the full frame for a returned round-trip) must equal the baseline. Catches
#             wrong-content-right-place (row39's actual symptom) that black-pixels alone cannot see.
#   (3) NON-VACUITY — via the REAL per-frame counters
#       (LayerRenderer::FrameCounters.frame_full_recenter_count / frame_blit_shift_count / frame_realloc_count) plus a
#       non-empty rendered-layer sample set and a proof the cv validator actually ran this phase. A phase
#       that renders nothing / recenters nothing where it should is a FAILURE, not a silent green.
#
# Config is the OUTERMOST axis: ONE SFMLRenderer.run session, ONE window; the adapter/root is swapped
# via rebuild between config groups (App#build branches on @config).
#   CONFIG A: default compound+sticky VM (ConfigurableMatrixAdapter(2,2,3,3,10,10))
#             — diagonal, pure-V multi-recenter round-trip (10 down + 10 up), pure-V deep scroll into the
#             row-39 band.
#   CONFIG B: TaskBoard-style merged-cell adapter with custom col/row sizes (ported from
#             sticky_scroll_autotest) — pure-H hops (shift+wheel) + a Ctrl+0 reset phase.
#   CONFIG C: plain ScrollView (StatusIndicator + Text, ported from buffer_recenter_autotest) — a small
#             sub-recenter scroll down+up (must NOT recenter — that is its point).
#   CONFIG A also runs two zoom cycles back to 100% (zoom_cycles): the composite must equal the baseline. cv cannot
#             see this class - a stale glyph atlas or a reconciled layer keeping a stale owner - because its fresh
#             re-render reads the same atlas and the same layer; the baseline taken at 100% before any zoom is its
#             only oracle.
#   CONFIG D: the window composite, read where SFML composites it - the frame composited again into the window's
#             back buffer and read back, and (where the scene's content is all tree layers) the renderer's
#             capture_composited_frame too. Scenes, rebuilt in turn: composite_order (a sticky header over nested
#             scroll views and their bars, a scroll view in a header cell, the statusbar over a panel reaching it);
#             drop_highlight (the drag's wash clipped by a scroll view, to its edge row, and under a panel in front;
#             window only: the ghost and highlight are the drag's ownerless layers, which the capture leaves out);
#             scrolled_layer_space (a scroll view in a scroll view half scrolled out, then scrolled and repainted, a
#             grid with a sticky header in a scroll view). A scene passes when every probe holds and cv flagged
#             nothing new. composite_order and scrolled_layer_space are shared scenes (src/testing/parity_scene.cr:
#             their steps' acts, the premises read from the widgets, the probes from the laid-out tree): their
#             headless twins (spec/rendering/composite_order_spec.cr, scrolled_layer_space_spec.cr) run the same
#             steps at the sweep's geometry and pace, and skip each act in turn to show none of them is vacuous.
# Around the run, on the same GUI thread: copy_within on the real backend (CrSFMLBackend#copy_within, through one
# process-wide grow-only scratch) - before the window opens: the scratch grows, two sizes move in one frame, a move
# after a dispose makes no surface; after the sweep's window closed: a second window's layer moves (the scratch
# belongs to the process, not to the first window's context). Every pixel against an oracle computed from the
# image before the move, and the GPU ledger.
#
# Build (shards has no autotest targets):
#   crystal build --release -Dcache_validation spec/autotest/sfml_parity_autotest.cr -o /tmp/sfml_parity_bin
#   DISPLAY=:0 timeout 180 /tmp/sfml_parity_bin
#   cat /tmp/sfml_parity/summary.txt
# Exit code 0 = all phases green, 1 = at least one phase failed (or a hard error). See tools/sfml-parity.sh.

{% unless flag?(:cache_validation) %}
  {{ raise "sfml_parity_autotest requires -Dcache_validation (the cv validator must actually run)" }}
{% end %}

# ── Session-accumulating counter hook ────────────────────────────────────────────────────────────
# The frame_* counters are RESET at the tail of every SFMLRenderer#render_frame, so a scheduled phase
# callback (which fires between frames) can never read a meaningful per-frame value. We reopen the one
# reset seam to accumulate SESSION totals + a per-phase rendered-layer set BEFORE the zero, then delegate
# to the original via previous_def. This is a pure test-instrument hook: it touches no production storage
# and adds no production behaviour (the sweep binary is the only thing that requires this file).
module CrymbleUI
  module LayerRenderer
    class_property session_full_recenter : Int32 = 0
    class_property session_blit_shift : Int32 = 0
    class_property session_realloc : Int32 = 0
    class_property phase_rendered_layers : Set(String) = Set(String).new

    def self.reset_frame_counters
      @@session_full_recenter &+= FrameCounters.frame_full_recenter_count
      @@session_blit_shift &+= FrameCounters.frame_blit_shift_count
      @@session_realloc &+= FrameCounters.frame_realloc_count
      @@rendered_layer_ids.each { |id| @@phase_rendered_layers.add(id) }
      previous_def
    end
  end
end

# ── Fixtures ─────────────────────────────────────────────────────────────────────────────────────

# CONFIG B: minimal visible merged-cell for pixel scanning (ported from sticky_scroll_autotest).
class ParityCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@fill : CrymbleUI::Color, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    w = constraints.max_width.finite? ? constraints.max_width : 100.0
    h = constraints.max_height.finite? ? constraints.max_height : 20.0
    CrymbleUI::Size.new(w, h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @fill)
    end
  end
end

# CONFIG B: TaskBoard merged-cell adapter (ported from sticky_scroll_autotest). Distinctive per-band
# solid colors so the GARBLE probe can see wrong-content-right-place in the sticky bands.
class ParityTaskBoardAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  CORNER = CrymbleUI::Color.new(150, 150, 150, 255)
  RHDR   = CrymbleUI::Color.new(120, 180, 240, 255) # blue-ish (row headers, sticky col band)
  CHDR   = CrymbleUI::Color.new(240, 190, 120, 255) # orange-ish (col headers, sticky row band)
  BODY   = CrymbleUI::Color.new(230, 230, 230, 255)

  @merges = [] of Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))

  def initialize
    define_merge({0, 1}, {0, 4})
    define_merge({0, 5}, {0, 8})
    define_merge({0, 9}, {0, 12})
    define_merge({1, 0}, {2, 0})
    define_merge({2, 1}, {2, 4})
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    fill = if row < 1 && col < 1
             CORNER
           elsif row < 1
             CHDR
           elsif col < 1
             RHDR
           else
             BODY
           end
    ParityCell.new(fill)
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {[1, 2, 0], [2, 3, 4, 1, 6, 7, 8, 5, 10, 11, 12, 9, 0]}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    @merges.each do |tl, br|
      if row >= tl[0] && row <= br[0] && col >= tl[1] && col <= br[1]
        return {tl, br}
      end
    end
    { {row, col}, {row, col} }
  end

  private def define_merge(top_left : Tuple(Int32, Int32), bottom_right : Tuple(Int32, Int32))
    @merges << {top_left, bottom_right}
  end
end

# CONFIG C: status indicator circle (ported from buffer_recenter_autotest).
class ParityStatusIndicator < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@active = false, @dia = 12.0)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@dia, @dia)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = @active ? CrymbleUI::Color.new(100, 255, 100, 255) : CrymbleUI::Color.new(255, 100, 100, 255)
    primitives do
      draw_circle(CrymbleUI::Vec2.new(bounds.width / 2, bounds.height / 2), @dia / 2, color, fill: true)
    end
  end
end

# CONFIG D (drop_highlight): a solid block, its width given or its constraint's.
class ParitySwatch < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@height : Float64, @fill : CrymbleUI::Color, @width : Float64? = nil, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@width || (constraints.max_width.finite? ? constraints.max_width : 200.0), @height)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @fill) }
  end
end

# ── The sweep's one report ───────────────────────────────────────────────────────────────────────
# Every phase's line, the witnessed config x pattern coverage and the verdict - from the app's phases and from the
# copy_within checks around the run; written once, at the end (tools/sfml-parity.sh reads its '*** SWEEP' line).
class SweepReport
  getter? failed = false
  @lines = [] of String
  @coverage = [] of Tuple(String, String, Bool)

  def initialize(@dir : String)
    Dir.mkdir_p(@dir)
    File.write(File.join(@dir, "trace.log"), "")
  end

  def log(msg : String) : Nil
    File.open(File.join(@dir, "trace.log"), "a") { |f| f.puts msg }
    puts msg
  end

  # One phase's verdict: its line, then (failed) the lines that quantify the fault
  def record(config : String, pattern : String, ok : Bool, line : String, details : Array(String)) : Nil
    @failed = true unless ok
    ([line] + (ok ? [] of String : details)).each { |l| @lines << l; log(l) }
    @coverage << {config, pattern, ok}
  end

  def write_summary(header : String) : Nil
    File.open(File.join(@dir, "summary.txt"), "w") do |f|
      f.puts "=== SFML PARITY SWEEP ==="
      f.puts "Timestamp: #{Time.local}"
      f.puts header
      f.puts ""
      f.puts "PER-PHASE RESULTS (config x pattern x layer):"
      @lines.each { |r| f.puts "  #{r}" }
      f.puts ""
      f.puts "WITNESSED COVERAGE MATRIX (config x pattern):"
      @coverage.each { |cfg, pat, ok| f.puts "  [#{ok ? "PASS" : "FAIL"}] #{cfg.ljust(11)} #{pat}" }
      f.puts ""
      f.puts "SUMMARY: #{@coverage.count { |_, _, ok| ok }}/#{@coverage.size} phases green"
      f.puts(@failed ? "*** SWEEP FAILED ***" : "*** SWEEP GREEN ***")
    end
    puts "\n=== SFML PARITY SWEEP SUMMARY ==="
    @coverage.each { |cfg, pat, ok| puts "  [#{ok ? "PASS" : "FAIL"}] #{cfg.ljust(11)} #{pat}" }
    puts(@failed ? "*** SWEEP FAILED — see #{@dir}/summary.txt ***" : "*** SWEEP GREEN ***")
  end
end

lib LibCSFML
  fun sfTexture_updateFromRenderWindow(texture : Texture, render_window : RenderWindow, offset : Vector2u)
end

# ── The sweep app ────────────────────────────────────────────────────────────────────────────────
class SFMLParityAutoTest < CrymbleUI::App
  WINDOW_W = 1400
  WINDOW_H =  900
  REPORT   = "/tmp/sfml_parity"

  STEP        =    4 # composite sampling stride (px)
  STEP_MS     =   55 # ms between scroll steps
  SETTLE_MS   =  300 # ms to let the last render land before capture
  SWAP_MS     =  600 # ms after a config swap before baseline

  TOL             =   8 # per-channel pixel tolerance (above AA jitter)
  # GARBLE tolerance = max(floor, fraction): the floor absorbs the ~240px AA-text re-rasterization
  # noise that every re-render produces (measured identical across diagonal/multiV/deepV); the fraction
  # scales with the compared-region size. A real fault (RED-1 blit-shift ≈ 48%, a buffer drift ≈ a whole
  # band) is 10-50x this and trips regardless. Both must be exceeded to fail.
  GARBLE_FLOOR    = 500  # absolute AA-noise tolerance (px)
  GARBLE_FRACTION = 0.05 # + 5% of the compared region
  GAP_ABS_TOL     =  60 # a round-trip fails GAP if black-pixel delta exceeds this AND 25% of baseline

  # Distinctive window bg so a GAP shows as black (avg<43): (30,30,30) leaks through as "black".
  BG      = CrymbleUI::Color.new(30, 30, 30, 255)
  BG_RGBA = (30_u32 << 24) | (30_u32 << 16) | (30_u32 << 8) | 255_u32

  enum Config
    A
    B
    C
    D
  end

  SCENES = ["composite_order", "drop_highlight", "scrolled_layer_space"] # CONFIG D, rebuilt in turn

  enum Phase
    A_Settle
    A_Baseline
    A_Diagonal
    A_MultiV
    A_ZoomCycles
    A_DeepV
    B_Swap
    B_Settle
    B_Baseline
    B_HopsH
    B_Ctrl0
    C_Swap
    C_Settle
    C_Baseline
    C_SubRecenter
    D_Swap
    D_Scene
    D_Acts
    Finish
  end

  @config = Config::A
  @phase = Phase::A_Settle
  @sub_step = 0

  @adapter_a = ConfigurableMatrixAdapter.new(2, 2, 3, 3, 10, 10)
  @adapter_b = ParityTaskBoardAdapter.new

  # Baseline composite for the CURRENT config (scroll 0), as {x,y}=>rgba + its black count.
  @baseline_composite = Hash(Tuple(Int32, Int32), UInt32).new
  @baseline_black = 0

  # Per-phase non-vacuity snapshots.
  @rec_full_before = 0
  @rec_shift_before = 0
  @realloc_before = 0
  @cv_failures_before = 0
  @cv_validated_before = 0

  # The active phase's acts (one per step: a wheel move, a zoom step, a scene's act).
  @acts = [] of Proc(Nil)

  # CONFIG D: the scene shown, its probes so far ({what, ok, detail}).
  @scene = 0
  @probes = [] of Tuple(String, Bool, String)

  property renderer : CrymbleUI::SFMLRenderer? = nil

  # Force a known dark window background so GAP detection is meaningful.
  def app_background_color : CrymbleUI::Color?
    BG
  end

  # The first phase, once the window is up.
  def on_start
    CrymbleUI::CacheValidation.enable(:immediate_mode)
    CrymbleUI::CacheValidation.clear_failures!
    after(800.milliseconds) { run_phase }
  end

  def build : CrymbleUI::Widget
    window("SFML Parity Sweep", WINDOW_W, WINDOW_H) do
      case @config
      when Config::A
        expanded do
          widget(CrymbleUI::VirtualMatrix.new(
            adapter: @adapter_a,
            id: "cfgA_matrix",
            cursor_highlight_delta: -30,
            content_background_color: CrymbleUI::Color.new(230, 230, 230, 255),
          ))
        end
      when Config::B
        # Fixed narrow viewport (720px) so the 13 columns OVERFLOW → shift+wheel actually
        # horizontal-scrolls (in the full 1400px window they would all fit → nothing to scroll).
        window_panel(title: "TaskBoard", x: 10.0, y: 10.0, width: 720.0, height: 860.0,
                     resizable: false, id: "cfgB_panel") do
          m = CrymbleUI::VirtualMatrix.new(adapter: @adapter_b, id: "cfgB_matrix")
          m.col_width(0, 4.0)
          m.row_height(0, 1.5)
          widget(m)
        end
      when Config::C
        window_panel(title: "Preview (ScrollView)", x: 20.0, y: 20.0, width: 400.0, height: 400.0,
                     resizable: true, id: "cfgC_panel") do
          vstack(spacing: 10.0, padding: 10.0) do
            text("Scroll test items:", font_scale: -1)
            expanded do
              scroll_view(direction: CrymbleUI::ScrollDirection::Vertical, id: "cfgC_sv") do
                vstack(spacing: 5.0) do
                  30.times do |i|
                    hstack(spacing: 8.0) do
                      widget ParityStatusIndicator.new(active: i.even?, dia: 10.0)
                      text("Item #{i + 1}", font_scale: -1)
                    end
                  end
                end
              end
            end
          end
        end
      when Config::D
        scene_widgets.each { |w| widget(w) }
      end
    end
  end

  # ── layer / widget access (config-aware) ───────────────────────────────────────────────────────
  private def current_matrix : CrymbleUI::VirtualMatrix?
    id = @config == Config::A ? "cfgA_matrix" : "cfgB_matrix"
    find(id).as?(CrymbleUI::VirtualMatrix)
  end

  # (CONFIG D has none: its scenes probe the window)
  private def current_sv : CrymbleUI::ScrollView?
    case @config
    when Config::A, Config::B then current_matrix.try(&.content_scroll_view)
    when Config::C            then find("cfgC_sv").as?(CrymbleUI::ScrollView)
    end
  end

  private def content_layer : CrymbleUI::Layer?
    case @config
    when Config::A, Config::B then current_matrix.try(&.content_layer)
    when Config::C            then find("cfgC_sv").as?(CrymbleUI::ScrollView).try(&.content_layer)
    end
  end

  private def content_layer_id : String?
    case @config
    when Config::A then "matrix_content_cfgA_matrix"
    when Config::B then "matrix_content_cfgB_matrix"
    when Config::C then "scrollview_cfgC_sv"
    end
  end

  private def config_tag : String
    "CONFIG #{@config}"
  end

  # ── capture / diff primitives (LayerCapture is the ONE toolkit) ─────────────────────────────────
  private def capture_composite : Array(Tuple(Int32, Int32, UInt32))
    sv = current_sv
    CrymbleUI::Testing::LayerCapture.capture_window_composite(
      content_layer,
      sv.try(&.sticky_col_layer),
      sv.try(&.sticky_row_layer),
      sv.try(&.sticky_corner_layer),
      WINDOW_W, WINDOW_H, BG_RGBA, step: STEP
    )
  end

  private def to_hash(px : Array(Tuple(Int32, Int32, UInt32))) : Hash(Tuple(Int32, Int32), UInt32)
    h = Hash(Tuple(Int32, Int32), UInt32).new
    px.each { |x, y, rgba| h[{x, y}] = rgba }
    h
  end

  # Positions covered by the given sticky layers, on the STEP grid.
  private def region_of(layers : Array(CrymbleUI::Layer?)) : Set(Tuple(Int32, Int32))
    s = Set(Tuple(Int32, Int32)).new
    layers.each do |l|
      next unless l
      b = l.bounds
      y = (b.y.to_i // STEP) * STEP
      while y < (b.y + b.height).to_i
        x = (b.x.to_i // STEP) * STEP
        while x < (b.x + b.width).to_i
          s << {x, y}
          x += STEP
        end
        y += STEP
      end
    end
    s
  end

  # The sticky band that is INVARIANT under scroll on the given axis (its pixels must equal baseline
  # no matter how far content scrolled — the GARBLE region for a one-way directional scroll):
  #   vertical scroll   → the col-header band (sticky_row, top) + corner stay put; the row-header band
  #                       (sticky_col, left) legitimately scrolls WITH the rows, so it is excluded.
  #   horizontal scroll → the row-header band (sticky_col, left) + corner stay put; sticky_row excluded.
  private def invariant_sticky_region(axis : Symbol) : Set(Tuple(Int32, Int32))
    sv = current_sv
    return Set(Tuple(Int32, Int32)).new unless sv
    case axis
    when :vertical   then region_of([sv.sticky_row_layer, sv.sticky_corner_layer])
    when :horizontal then region_of([sv.sticky_col_layer, sv.sticky_corner_layer])
    else                  Set(Tuple(Int32, Int32)).new
    end
  end

  # {mismatches, compared, first_mismatch_coord} of a capture vs the config baseline.
  private def diff_vs_baseline(now : Hash(Tuple(Int32, Int32), UInt32),
                               restrict : Set(Tuple(Int32, Int32))? = nil) : Tuple(Int32, Int32, Tuple(Int32, Int32)?)
    compared = 0
    mism = 0
    first : Tuple(Int32, Int32)? = nil
    @baseline_composite.each do |pos, brgba|
      next if restrict && !restrict.includes?(pos)
      nrgba = now[pos]?
      next unless nrgba
      compared += 1
      if CrymbleUI::Testing::LayerCapture.pixels_different?(brgba, nrgba, TOL)
        mism += 1
        first ||= pos
      end
    end
    {mism, compared, first}
  end

  # ── scroll drivers ─────────────────────────────────────────────────────────────────────────────
  private def apply_move(mv : Tuple(CrymbleUI::Vec2, Bool))
    delta, shift = mv
    case @config
    when Config::A, Config::B
      if m = current_matrix
        abs = m.absolute_bounds
        c = CrymbleUI::Vec2.new(abs.x + abs.width / 2, abs.y + abs.height / 2)
        m.on_mouse_wheel(delta, c, shift: shift)
      end
    when Config::C
      if sv = find("cfgC_sv").as?(CrymbleUI::ScrollView)
        abs = sv.absolute_bounds
        c = CrymbleUI::Vec2.new(abs.x + abs.width / 2, abs.y + abs.height / 2)
        sv.on_mouse_wheel(delta, c, shift: shift)
      end
    end
    rebuild if root.try(&.needs_layout?)
  end

  private def moves(list : Array(Tuple(CrymbleUI::Vec2, Bool))) : Array(Proc(Nil))
    list.map { |mv| -> { apply_move(mv); nil } }
  end

  # `cycles` zoom-in/zoom-out pairs, back at the zoom they started from
  private def zoom_cycles(cycles : Int32) : Array(Proc(Nil))
    step = ->(zoom_in : Bool) do
      zoom_in ? CrymbleUI::FontSizing.zoom_in : CrymbleUI::FontSizing.zoom_out
      root.try(&.mark_needs_layout)
      rebuild if root.try(&.needs_layout?)
      log("  zoom #{CrymbleUI::FontSizing.zoom_percentage}")
      nil
    end
    Array.new(cycles * 2) { |i| -> { step.call(i.even?) } }
  end

  private def v_moves(down : Int32, up : Int32) : Array(Tuple(CrymbleUI::Vec2, Bool))
    Array.new(down) { {CrymbleUI::Vec2.new(0.0, -1.0), false} } +
      Array.new(up) { {CrymbleUI::Vec2.new(0.0, 1.0), false} }
  end

  private def diagonal_moves(out_steps : Int32, back_steps : Int32) : Array(Tuple(CrymbleUI::Vec2, Bool))
    moves = [] of Tuple(CrymbleUI::Vec2, Bool)
    out_steps.times do
      moves << {CrymbleUI::Vec2.new(-1.0, 0.0), false}
      moves << {CrymbleUI::Vec2.new(0.0, -1.0), false}
    end
    back_steps.times do
      moves << {CrymbleUI::Vec2.new(1.0, 0.0), false}
      moves << {CrymbleUI::Vec2.new(0.0, 1.0), false}
    end
    moves
  end

  # Shift+wheel horizontal hops right then (over-)back to 0 (clamp absorbs the overshoot).
  private def h_moves(right : Int32, left : Int32) : Array(Tuple(CrymbleUI::Vec2, Bool))
    Array.new(right) { {CrymbleUI::Vec2.new(0.0, -10.0), true} } +
      Array.new(left) { {CrymbleUI::Vec2.new(0.0, 10.0), true} }
  end

  # ── pattern phase runner ───────────────────────────────────────────────────────────────────────
  # Enter `phase` with `acts`: the non-vacuity snapshots taken, the acts run from the phase's turn on (run_acts)
  private def begin_pattern(phase : Phase, acts : Array(Proc(Nil))) : Nil
    CrymbleUI::LayerRenderer.phase_rendered_layers.clear
    @rec_full_before = CrymbleUI::LayerRenderer.session_full_recenter
    @rec_shift_before = CrymbleUI::LayerRenderer.session_blit_shift
    @realloc_before = CrymbleUI::LayerRenderer.session_realloc
    @cv_failures_before = CrymbleUI::CacheValidation.failures.size
    @cv_validated_before = content_layer_id.try { |id| CrymbleUI::CacheValidation.validated[id] } || 0
    @sub_step = 0
    @acts = acts
    goto(phase)
  end

  # The phase's acts, one per `pace` ms, then `done` once the last render landed. An act that raises fails the
  # phase (its other acts skipped) and the sweep goes on: one broken probe never costs the other phases' verdicts
  private def run_acts(pace : Int32 = STEP_MS, &done : ->) : Nil
    if @sub_step < @acts.size
      begin
        @acts[@sub_step].call
        @sub_step += 1
      rescue ex
        SWEEP.record(config_tag, "#{@phase} act #{@sub_step}", false, "FAIL #{config_tag} / #{@phase} act #{@sub_step} raised: #{ex.message}",
          ex.backtrace.first(5).map { |l| "     #{l}" })
        @sub_step = @acts.size
      end
      after(pace.milliseconds) { run_acts(pace, &done) }
    else
      after(SETTLE_MS.milliseconds) { done.call }
    end
  end

  private def goto(phase : Phase) : Nil
    @phase = phase
    after(STEP_MS.milliseconds) { run_phase }
  end

  # ── the check, shared by every pattern phase ────────────────────────────────────────────────────
  # round_trip:     content returned to the baseline scroll (compare the WHOLE composite).
  # recenter:       :require | :forbid | :ignore
  # realloc:        :forbid (a scroll keeps every buffer) | :ignore (a zoom resizes what its text sizes)
  # invariant_axis: for a one-way (non-round-trip) scroll, which axis's sticky band stays put
  #                 (:vertical | :horizontal) — the GARBLE region. Ignored when round_trip.
  private def finalize_phase(pattern : String, round_trip : Bool, recenter : Symbol, invariant_axis : Symbol = :none,
                             realloc : Symbol = :forbid)
    now_px = capture_composite
    now = to_hash(now_px)

    # non-vacuity: something rendered + the cv validator actually checked the content layer this phase - after a pass,
    # or on a frame that only scrolled it (a damage layer runs no pass for an in-buffer scroll; cv still validates the
    # frame whose sample origin moved), so "validated", not "rendered"
    sample = CrymbleUI::LayerRenderer.phase_rendered_layers
    sample_ok = !sample.empty?
    cv_ran = CrymbleUI::CacheValidation.validated[content_layer_id.not_nil!] > @cv_validated_before

    # (1) cv
    new_fails = CrymbleUI::CacheValidation.failures.size - @cv_failures_before
    cv_ok = new_fails == 0

    # (3) counters
    d_full = CrymbleUI::LayerRenderer.session_full_recenter - @rec_full_before
    d_shift = CrymbleUI::LayerRenderer.session_blit_shift - @rec_shift_before
    d_realloc = CrymbleUI::LayerRenderer.session_realloc - @realloc_before
    recenters = d_full + d_shift
    recenter_ok = case recenter
                  when :require then recenters > 0
                  when :forbid  then recenters == 0
                  else               true
                  end
    realloc_ok = realloc == :ignore || d_realloc == 0

    # (2) GAP
    black = CrymbleUI::Testing::LayerCapture.count_black_pixels(now_px)
    d_black = black - @baseline_black
    gap_ok = if round_trip
               d_black <= GAP_ABS_TOL && d_black <= (@baseline_black // 4 + GAP_ABS_TOL)
             else
               true # a scrolled frame legitimately has different content; GARBLE(sticky) carries it
             end

    # (2') GARBLE
    restrict = round_trip ? nil : invariant_sticky_region(invariant_axis)
    mism, compared, first = diff_vs_baseline(now, restrict)
    garble_tol = {GARBLE_FLOOR, (compared * GARBLE_FRACTION).to_i}.max
    garble_ok = compared > 0 && mism <= garble_tol
    garble_nonvacuous = compared > 0

    ok = cv_ok && gap_ok && garble_ok && sample_ok && cv_ran && recenter_ok && realloc_ok && garble_nonvacuous

    first_s = first ? "(#{first[0]},#{first[1]})" : "none"
    line = String.build do |s|
      s << (ok ? "PASS " : "FAIL ")
      s << config_tag << " / " << pattern << " / " << content_layer_id << " : "
      s << "cv=" << (cv_ok ? "OK" : "FAIL") << "(#{new_fails} new) "
      s << "garble=" << (garble_ok ? "OK" : "FAIL") << "(#{mism}/#{compared}#{round_trip ? "" : " sticky"} tol=#{garble_tol} first=#{first_s}) "
      s << "gap=" << (gap_ok ? "OK" : "FAIL") << "(Δblack=#{d_black >= 0 ? "+" : ""}#{d_black}, base=#{@baseline_black}) "
      s << "recenter=" << (recenter_ok ? "OK" : "FAIL") << "(full=#{d_full} shift=#{d_shift} want=#{recenter}) "
      s << "realloc=" << (realloc_ok ? "OK" : "FAIL") << "(#{d_realloc} want=#{realloc}) "
      s << "sample=" << (sample_ok && cv_ran ? "OK" : "FAIL") << "(#{sample.size} layers, cv_ran=#{cv_ran})"
    end
    details = ["     fault: garble_mismatch=#{mism}/#{compared} first=#{first_s}; " \
               "black_delta=#{d_black}; new_cv_failures=#{new_fails}; recenters(full/shift)=#{d_full}/#{d_shift}"]
    details.concat(cv_failure_lines(new_fails))
    unless ok
      save_layer_pngs("#{@config}_#{pattern}_FAIL")
      details << "     artifacts: #{REPORT}/#{@config}_#{pattern}_FAIL_*.png"
    end
    SWEEP.record(config_tag, pattern, ok, line, details)
  end

  # The last `count` cv failures, one line each
  private def cv_failure_lines(count : Int32) : Array(String)
    return [] of String unless count > 0
    CrymbleUI::CacheValidation.failures.last(count).map do |f|
      fx, fy, cached, uncached = f.first_mismatch
      "     cv: #{f.cache_level} layer=#{f.layer_id} frame=#{f.frame} mismatches=#{f.mismatch_count}/#{f.total_pixels} first=(#{fx},#{fy}) cached=0x#{cached.to_s(16)} fresh=0x#{uncached.to_s(16)}"
    end
  end

  private def save_layer_pngs(label : String)
    CrymbleUI::Testing::LayerCapture.save_layer_image(content_layer, "#{REPORT}/#{label}_content.png")
    if sv = current_sv
      CrymbleUI::Testing::LayerCapture.save_layer_image(sv.sticky_col_layer, "#{REPORT}/#{label}_sticky_col.png")
      CrymbleUI::Testing::LayerCapture.save_layer_image(sv.sticky_row_layer, "#{REPORT}/#{label}_sticky_row.png")
      CrymbleUI::Testing::LayerCapture.save_layer_image(sv.sticky_corner_layer, "#{REPORT}/#{label}_sticky_corner.png")
    end
  end

  private def capture_baseline(label : String)
    @baseline_composite = to_hash(capture_composite)
    @baseline_black = CrymbleUI::Testing::LayerCapture.count_black_pixels(@baseline_composite.map { |(p, r)| {p[0], p[1], r} })
    v_inv = invariant_sticky_region(:vertical).size
    h_inv = invariant_sticky_region(:horizontal).size
    log("--- #{config_tag} BASELINE: composite=#{@baseline_composite.size} sampled, black=#{@baseline_black}, invariant(v=#{v_inv} h=#{h_inv}) ---")
  end

  private def do_swap(to : Config, next_phase : Phase)
    @config = to
    root.try(&.mark_needs_layout)
    rebuild
    @phase = next_phase
    after(SWAP_MS.milliseconds) { run_phase }
  end

  private def settle_and(next_phase : Phase)
    root.try(&.mark_needs_layout)
    rebuild if root.try(&.needs_layout?)
    content_layer.try(&.mark_needs_clear_and_render)
    @phase = next_phase
    after(SETTLE_MS.milliseconds) { run_phase }
  end

  # ── the state machine ──────────────────────────────────────────────────────────────────────────
  private def run_phase
    case @phase
    when Phase::A_Settle
      log("=== #{config_tag} SETTLE ===")
      settle_and(Phase::A_Baseline)
    when Phase::A_Baseline
      capture_baseline("A")
      begin_pattern(Phase::A_Diagonal, moves(diagonal_moves(20, 20)))
    when Phase::A_Diagonal
      run_acts do
        finalize_phase("diagonal", round_trip: true, recenter: :ignore)
        begin_pattern(Phase::A_MultiV, moves(v_moves(10, 10)))
      end
    when Phase::A_MultiV
      run_acts do
        finalize_phase("pure_V_multi_recenter", round_trip: true, recenter: :require)
        begin_pattern(Phase::A_ZoomCycles, zoom_cycles(2)) # back at the baseline's scroll: the zoom round trip
      end
    when Phase::A_ZoomCycles
      run_acts(SETTLE_MS) do
        finalize_phase("zoom_cycles", round_trip: true, recenter: :ignore, realloc: :ignore)
        begin_pattern(Phase::A_DeepV, moves(v_moves(24, 0))) # deep, one-way: reach the row-39 band
      end
    when Phase::A_DeepV
      run_acts do
        finalize_phase("pure_V_deep_row39", round_trip: false, recenter: :require, invariant_axis: :vertical)
        goto(Phase::B_Swap)
      end
    when Phase::B_Swap
      log("=== SWAP → #{Config::B} (TaskBoard merged-cell) ===")
      do_swap(Config::B, Phase::B_Settle)
    when Phase::B_Settle
      log("=== #{config_tag} SETTLE ===")
      settle_and(Phase::B_Baseline)
    when Phase::B_Baseline
      capture_baseline("B")
      begin_pattern(Phase::B_HopsH, moves(h_moves(3, 6)))
    when Phase::B_HopsH
      run_acts do
        finalize_phase("pure_H_hops", round_trip: true, recenter: :require)
        log("=== #{config_tag} CTRL+0 RESET ===")
        begin_pattern(Phase::B_Ctrl0, [-> {
          CrymbleUI::FontSizing.reset_zoom
          root.try(&.mark_needs_layout)
          content_layer.try(&.mark_needs_clear_and_render)
          rebuild if root.try(&.needs_layout?)
          nil
        }])
      end
    when Phase::B_Ctrl0
      run_acts(SETTLE_MS * 2) do
        finalize_phase("ctrl0_reset", round_trip: true, recenter: :ignore)
        goto(Phase::C_Swap)
      end
    when Phase::C_Swap
      log("=== SWAP → #{Config::C} (plain ScrollView) ===")
      do_swap(Config::C, Phase::C_Settle)
    when Phase::C_Settle
      log("=== #{config_tag} SETTLE ===")
      settle_and(Phase::C_Baseline)
    when Phase::C_Baseline
      capture_baseline("C")
      begin_pattern(Phase::C_SubRecenter, moves(v_moves(5, 5)))
    when Phase::C_SubRecenter
      run_acts do
        finalize_phase("sub_recenter", round_trip: true, recenter: :forbid)
        goto(Phase::D_Swap)
      end
    when Phase::D_Swap
      @scene = 0
      log("=== SWAP → #{Config::D} (window composite: #{SCENES[@scene]}) ===")
      do_swap(Config::D, Phase::D_Scene)
    when Phase::D_Scene
      @probes.clear
      begin_pattern(Phase::D_Acts, scene_acts)
    when Phase::D_Acts
      run_acts(CrymbleUI::Testing::ParityScene::PACE.total_milliseconds.to_i) do # the twins' pace
        finalize_scene(SCENES[@scene])
        @scene += 1
        if @scene < SCENES.size
          log("=== #{config_tag} SCENE #{SCENES[@scene]} ===")
          do_swap(Config::D, Phase::D_Scene)
        else
          goto(Phase::Finish)
        end
      end
    when Phase::Finish
      quit
    end
  end

  # ── CONFIG D: the window composite ─────────────────────────────────────────────────────────────
  # The scene shown, when it is a shared one (src/testing/: its headless twin builds and reads the same)
  private def shared_scene : CrymbleUI::Testing::ParityScene::Scene?
    case SCENES[@scene]
    when "composite_order"      then CrymbleUI::Testing::CompositeOrderScene.scene
    when "scrolled_layer_space" then CrymbleUI::Testing::ScrolledLayerSpaceScene.scene
    end
  end

  private def scene_widgets : Array(CrymbleUI::Widget)
    if scene = shared_scene
      scene.widgets.call(WINDOW_H.to_f)
    else # drop_highlight
      chip = CrymbleUI::DraggableBox.new(CrymbleUI::TextDragData.new("x"), id: "chip")
      chip.add_child(ParitySwatch.new(20.0, CrymbleUI::Color.new(0, 0, 200, 255), 20.0))
      clip = CrymbleUI::WindowPanel.new("clip", 20.0, 60.0, 260.0, 280.0, id: "clip")
      sv = CrymbleUI::ScrollView.new(max_height: 120.0, id: "sv")
      sv.set_content(CrymbleUI::VStack.new(spacing: 0.0).tap { |s| s.add_child(drop_zone("a")); s.add_child(ParitySwatch.new(400.0, NAVY)) })
      clip.add_child(CrymbleUI::VStack.new(spacing: 0.0).tap { |s| s.add_child(ParitySwatch.new(60.0, CrymbleUI::Color.new(0, 150, 0, 255))); s.add_child(sv) })
      back = CrymbleUI::WindowPanel.new("back", 320.0, 60.0, 260.0, 280.0, id: "back")
      back.add_child(drop_zone("b"))
      front = CrymbleUI::WindowPanel.new("front", 460.0, 100.0, 180.0, 180.0, id: "front")
      front.add_child(ParitySwatch.new(160.0, NAVY))
      [CrymbleUI::VStack.new.tap(&.add_child(chip)), clip, back, front] of CrymbleUI::Widget
    end
  end

  NAVY = CrymbleUI::Color.new(0, 0, 120, 255)
  WASH = CrymbleUI::Color.new(255, 0, 0, 255)
  GREY = CrymbleUI::Color.new(200, 200, 200, 255)

  private def drop_zone(id : String) : CrymbleUI::DropZoneBox
    CrymbleUI::DropZoneBox.new(accept_types: ["text"], hover_color: WASH, highlight_opacity: 1.0, id: id)
      .tap(&.add_child(ParitySwatch.new(200.0, GREY)))
  end

  private def find!(id : String) : CrymbleUI::Widget
    find(id) || raise "no widget #{id}"
  end

  private def scroll(id : String, x : Float64, y : Float64) : Nil
    find!(id).as(CrymbleUI::ScrollView).scroll_offset = CrymbleUI::Vec2.new(x, y)
  end

  # The scene's acts, one per SETTLE_MS: what it does, and the probes reading what that showed
  private def scene_acts : Array(Proc(Nil))
    if scene = shared_scene
      scene.steps.call.flat_map do |step|
        step.acts.map { |act| -> { act.call(self) } } + [-> {
          shots = window_shots(capture: scene.capture)
          step.premises.call(self).each { |what, held| @probes << {what, held, held ? "" : "(the probes below read no premise)"} }
          step.probes.call(self).each { |p| probe(p.what, shots, p.at.x, p.at.y, p.expected, equal: p.equal) }
          nil
        }]
      end
    else # drop_highlight
      [-> {
        scroll("sv", 0.0, 50.0)
        find!("front").as(CrymbleUI::WindowPanel).bring_to_front
        nil
      }] +
        drag_acts("scroll clip", -> {
          a, view = find!("a").viewport_bounds, find!("sv").viewport_bounds
          CrymbleUI::Vec2.new(a.center.x - 60.0, view.y + 30.0)
        }, "a") { |shots|
          a, view = find!("a").viewport_bounds, find!("sv").viewport_bounds
          x = a.center.x + 60.0
          probe("inside the view: the wash", shots, x, view.y + 10.0, WASH)
          probe("the view's first row: the wash", shots, x, view.y.ceil, WASH)
          probe("the row above the view: no wash (edge bleed)", shots, x, view.y.floor - 1.0, WASH, equal: false)
          probe("above the view: no wash", shots, x, view.y - 10.0, WASH, equal: false)
        } +
        drag_acts("covered", -> {
          b = find!("b").viewport_bounds
          CrymbleUI::Vec2.new(b.x + 30.0, b.y + 150.0)
        }, "b") { |shots|
          b, front = find!("b").viewport_bounds, find!("front").viewport_bounds
          probe("the uncovered part: the wash", shots, b.x + 30.0, b.y + 90.0, WASH)
          probe("under the panel in front: no wash", shots, front.x + 20.0, front.y + 60.0, WASH, equal: false)
        }
    end
  end

  # A drag from the chip onto `at`, held there; then `checks` on the window once it settled, the target and the
  # control (the ghost over the wash: the read sees the drag's own layers), and the drop
  private def drag_acts(name : String, at : Proc(CrymbleUI::Vec2), target : String,
                        &checks : Tuple(SF::Image, SF::Image?) -> Nil) : Array(Proc(Nil))
    point = CrymbleUI::Vec2.zero
    [-> {
      from = find!("chip").viewport_bounds.center
      point = at.call
      handle_mouse_down(from)
      handle_mouse_move(from + CrymbleUI::Vec2.new(0.0, 12.0))
      handle_mouse_move(point)
      handle_mouse_move(point)
      nil
    },
     -> {
       current = drag_manager.state.current_target
       @probes << {"#{name}: the drag is over its target", !!current.try(&.same?(find!(target))), "target #{current.try(&.id).inspect}"}
       shots = window_shots(capture: false) # the wash and the ghost are the drag's ownerless layers: not in the capture
       checks.call(shots)
       px = shots[0].get_pixel(point.x.to_i, point.y.to_i)
       plain = {WASH, GREY}.any? { |c| px.r == c.r && px.g == c.g && px.b == c.b }
       @probes << {"#{name}: control - under the ghost neither wash nor bare target", !plain, "rgb #{px.r},#{px.g},#{px.b}"}
       handle_mouse_up(point)
       nil
     }]
  end

  # The window's pixels as composited now - the frame composited again into the back buffer (the one displayed is
  # gone with the swap) and read there - and, with `capture`, the renderer's capture of the same state
  private def window_shots(capture : Bool) : Tuple(SF::Image, SF::Image?)
    renderer = @renderer.not_nil!
    window = renderer.window.not_nil!
    renderer.render_all_layers(root.not_nil!, drag_manager.ghost_layer, drag_manager.highlight_layer)
    size = window.size
    texture = SF::Texture.new(size.x, size.y)
    LibCSFML.sfTexture_updateFromRenderWindow(texture, window, LibCSFML::Vector2u.new(x: 0_u32, y: 0_u32))
    {texture.copy_to_image, capture ? renderer.capture_composited_frame(self) : nil}
  end

  # One probe per read: the pixel at (x, y) is `expected` (or, `equal: false`, is not)
  private def probe(what : String, shots : Tuple(SF::Image, SF::Image?), x : Float64, y : Float64,
                    expected : CrymbleUI::Color, equal : Bool = true) : Nil
    {"window" => shots[0], "capture" => shots[1]}.each do |source, image|
      next unless image
      px = image.get_pixel(x.to_i, y.to_i)
      same = px.r == expected.r && px.g == expected.g && px.b == expected.b
      @probes << {"#{what} (#{source})", same == equal,
                  "at (#{x.to_i},#{y.to_i}) rgb #{px.r},#{px.g},#{px.b} #{equal ? "==" : "!="} #{expected.r},#{expected.g},#{expected.b}"}
    end
  end

  # A scene's verdict: every probe held (and there were probes), cv flagged nothing new, something rendered
  private def finalize_scene(scene : String) : Nil
    new_fails = CrymbleUI::CacheValidation.failures.size - @cv_failures_before
    rendered = CrymbleUI::LayerRenderer.phase_rendered_layers.size
    held = @probes.count { |_, ok, _| ok }
    ok = !@probes.empty? && held == @probes.size && new_fails == 0 && rendered > 0
    line = "#{ok ? "PASS" : "FAIL"} #{config_tag} / #{scene} : probes=#{held}/#{@probes.size} " \
           "cv=#{new_fails == 0 ? "OK" : "FAIL"}(#{new_fails} new) sample=#{rendered > 0 ? "OK" : "FAIL"}(#{rendered} layers)"
    details = @probes.reject { |_, held_, _| held_ }.map { |what, _, detail| "     probe FAIL: #{what} #{detail}" }
    details.concat(cv_failure_lines(new_fails))
    unless ok
      path = "#{REPORT}/D_#{scene}_FAIL_window.png"
      window_shots(capture: false)[0].save_to_file(path)
      details << "     artifacts: #{path}"
    end
    SWEEP.record(config_tag, scene, ok, line, details)
  end

  private def log(msg : String)
    SWEEP.log(msg)
  end
end

SWEEP = SweepReport.new(SFMLParityAutoTest::REPORT)

# ── copy_within on the real backend ──────────────────────────────────────────────────────────────
# CrSFMLBackend#copy_within - the in-place move a ScrollView's recenter makes - through ONE process-wide, grow-only
# scratch render texture. Each move is checked pixel for pixel against an oracle computed here from the image before
# it (as spec/rendering/copy_within_spec.cr does headless), and against the GPU ledger.
module ParityCopyWithin
  CONFIG = "COPY_WITHIN"

  def self.color(x : Int32, y : Int32) : CrymbleUI::Color
    CrymbleUI::Color.new(((x * 6) % 256).to_u8, ((y * 8) % 256).to_u8, ((x * 7 + y * 13) % 256).to_u8, 255_u8)
  end

  def self.before(w : Int32, h : Int32) : Array(CrymbleUI::Color)
    Array(CrymbleUI::Color).new(w * h) { |i| color(i % w, i // w) }
  end

  def self.fill(b : CrymbleUI::CrSFMLBackend) : Nil
    before(b.width, b.height).each_with_index do |c, i|
      b.fill_rect(CrymbleUI::Rect.new((i % b.width).to_f, (i // b.width).to_f, 1.0, 1.0), c)
    end
    b.display
  end

  # The whole buffer moved by (dx, dy): pixel q holds before[q - d] where q - d lies in the buffer, else before[q]
  def self.expected(w : Int32, h : Int32, dx : Int32, dy : Int32) : Array(CrymbleUI::Color)
    src = before(w, h)
    Array(CrymbleUI::Color).new(w * h) do |i|
      sx, sy = i % w - dx, i // w - dy
      sx >= 0 && sy >= 0 && sx < w && sy < h ? src[sy * w + sx] : src[i]
    end
  end

  def self.wrong(b : CrymbleUI::CrSFMLBackend, want : Array(CrymbleUI::Color)) : Int32
    got = b.get_pixels(0, 0, b.width, b.height)
    (0...want.size).count { |i| g = got[i]; e = want[i]; !(g.r == e.r && g.g == e.g && g.b == e.b && g.a == e.a) }
  end

  def self.full(b : CrymbleUI::CrSFMLBackend) : CrymbleUI::Rect
    CrymbleUI::Rect.new(0.0, 0.0, b.width.to_f, b.height.to_f)
  end

  # A move of the whole of `b` by (dx, dy), displayed: {wrong pixels, surfaces made, moves counted}
  def self.move(b : CrymbleUI::CrSFMLBackend, dx : Int32, dy : Int32) : {Int32, Int64, Int64}
    surfaces = CrymbleUI::GpuWork.surfaces_created
    moves = CrymbleUI::GpuWork.moves
    b.copy_within(full(b), dx, dy)
    b.display
    {wrong(b, expected(b.width, b.height, dx, dy)), CrymbleUI::GpuWork.surfaces_created - surfaces, CrymbleUI::GpuWork.moves - moves}
  end

  def self.check(name : String, ok : Bool, detail : String) : Nil
    SWEEP.record(CONFIG, name, ok, "#{ok ? "PASS" : "FAIL"} #{CONFIG} / #{name} : #{detail}", [] of String)
  end

  def self.font : SF::Font
    SF::Font.from_memory(CrymbleUI::EmbeddedFont::BYTES.to_slice)
  end

  # Before any window: the scratch grows (at most one surface per move that needs it larger, none after), two layers
  # of two sizes move in one frame, a move after a dispose makes no surface (a dispose does not release the scratch)
  def self.scratch_lifecycle : Nil
    small = CrymbleUI::CrSFMLBackend.new(40, 30, font)
    fill(small)
    bad = wrong(small, before(40, 30))
    check("control: the fill reads back", bad == 0, "#{bad} px wrong")
    bad, made, moved = move(small, 0, 5)
    check("1a small buffer down 5", bad == 0 && made <= 1 && moved == 1, "#{bad} px wrong, #{made} surfaces, #{moved} moves")
    large = CrymbleUI::CrSFMLBackend.new(120, 90, font)
    fill(large)
    bad, made, moved = move(large, 7, 0)
    check("1b larger buffer right 7 (the scratch grows)", bad == 0 && made <= 1 && moved == 1, "#{bad} px wrong, #{made} surfaces, #{moved} moves")
    fill(small)
    bad, made, _ = move(small, -3, -4)
    check("1c small buffer again (the grown scratch serves it)", bad == 0 && made == 0, "#{bad} px wrong, #{made} surfaces")

    fill(small)
    fill(large)
    surfaces = CrymbleUI::GpuWork.surfaces_created
    small.copy_within(full(small), 0, -5)
    large.copy_within(full(large), -7, 6)
    small.display
    large.display
    bad_small = wrong(small, expected(40, 30, 0, -5))
    bad_large = wrong(large, expected(120, 90, -7, 6))
    made = CrymbleUI::GpuWork.surfaces_created - surfaces
    check("2 two sizes in one frame", bad_small == 0 && bad_large == 0 && made == 0, "#{bad_small} + #{bad_large} px wrong, #{made} surfaces")

    large.dispose
    CrymbleUI::CrSFMLBackend.drain_reaper
    fill(small)
    bad, made, _ = move(small, 4, 4)
    check("3 a move after a dispose", bad == 0 && made == 0, "#{bad} px wrong, #{made} surfaces")
    small.dispose
    CrymbleUI::CrSFMLBackend.drain_reaper
  end

  # After the sweep's window closed: a second window's layer moves (the scratch is the process's, not that context's)
  def self.second_window : Nil
    window = SF::RenderWindow.new(SF::VideoMode.new(200, 150), "copy_within, a second window")
    layer = CrymbleUI::CrSFMLBackend.new(60, 40, font)
    fill(layer)
    bad, _, moved = move(layer, 0, 9)
    check("4 a second window's layer after the first closed", bad == 0 && moved == 1, "#{bad} px wrong, #{moved} moves")
    layer.dispose
    CrymbleUI::CrSFMLBackend.drain_reaper
    window.close
  end
end

# Everything on the GUI thread (CrymbleUI.on_gui_thread): the scratch is made, the window opened and every frame run on
# one OS thread, as the library runs them (SFMLRenderer#run finds itself there and runs inline)
# A copy_within case set that raises fails as one entry, and the rest still runs and reports
def parity_guarded(name : String, &) : Nil
  yield
rescue ex
  SWEEP.record(ParityCopyWithin::CONFIG, name, false, "FAIL #{ParityCopyWithin::CONFIG} / #{name} raised: #{ex.message}",
    ex.backtrace.first(5).map { |l| "     #{l}" })
end

CrymbleUI.on_gui_thread do
  parity_guarded("scratch lifecycle") { ParityCopyWithin.scratch_lifecycle }
  app = SFMLParityAutoTest.new
  app.build_tree
  root = app.root
  raise "App.build() must return a Window widget" unless root.is_a?(CrymbleUI::Window)
  window_widget = root.as(CrymbleUI::Window)
  renderer = CrymbleUI::SFMLRenderer.new(width: window_widget.width, height: window_widget.height, title: window_widget.title)
  app.renderer = renderer
  renderer.run(app)
  parity_guarded("second window") { ParityCopyWithin.second_window }
end

SWEEP.write_summary("Build: -Dcache_validation --release   Window: #{SFMLParityAutoTest::WINDOW_W}x#{SFMLParityAutoTest::WINDOW_H}   " \
                    "step=#{SFMLParityAutoTest::STEP}px tol=#{SFMLParityAutoTest::TOL}")
exit(SWEEP.failed? ? 1 : 0)
