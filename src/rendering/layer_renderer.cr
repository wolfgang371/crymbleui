require "../core/types"
require "../core/layer"
require "../core/composite_order"
require "../core/widget"
require "../core/assert"
require "./draw_primitive"
require "./render_backend"
require "./cache_validation"
require "../platform/x87_guard"

module CrymbleUI
  # Layer rendering engine - shared logic for SFML and headless rendering
  # Works with any RenderBackend (SFML or test)
  # Contains ALL layer handling: collection, rendering, compositing
  # Renderers just implement backend creation and compositing specifics
  module LayerRenderer
    # A window-direct draw has no clip stack: checked over the whole list BEFORE anything is drawn, so
    # a rejected list leaves no partial frame. Shared, so the headless renderer refuses what SFML does.
    protected def reject_window_direct_clips(primitives : Array(DrawPrimitive)) : Nil
      if clip = primitives.find { |p| p.is_a?(PushClip | PopClip) }
        raise WindowDirectClipError.new(clip)
      end
    end

    # LAYER RENDERING INSTRUMENTATION - LayerRenderer's counters, ONE copy each (CounterSet: namespace modules, never
    # included, so every renderer's bump reaches them - a module's class variable read from an includer's instance
    # method is that includer's own copy). Wrapping (`&+=`). FrameCounters: this frame's work, reset at each frame's
    # end by WindowRenderer (reset_frame_counters; TestRenderer leaves them to the spec that reads them). Counters:
    # cumulative, never reset by a frame.
    module FrameCounters
      class_property frame_widget_count : Int32 = 0
      class_property frame_layer_count : Int32 = 0
      class_property frame_composite_count : Int32 = 0               # composite_layer_to_window calls
      class_property frame_viewport_cache_count : Int32 = 0          # viewport_cache layers composited
      class_property frame_layers_total : Int32 = 0                  # total layers collected
      class_property frame_layers_occluded : Int32 = 0               # layers skipped as fully covered
      class_property frame_layers_needing_render : Int32 = 0         # layers where needs_render?=true
      class_property frame_damage_paint_visits : Int32 = 0          # recorded widgets a damage rect met (and drew, primitives or foreground)
      class_property frame_damage_diff_visits : Int32 = 0           # widgets the damage record's diff walk visited
      class_property frame_layer_recollect_count : Int32 = 0       # times the composite order was walked (an O(widgets) tree walk)
      class_property frame_in_loop_recollect_count : Int32 = 0     # of those, re-collects after an owner's flush changed the composite set
      # viewport-cache recenter instrumentation (comparative perf gate — measure the delta, not an absolute):
      class_property frame_full_recenter_count : Int32 = 0          # viewport_cache recenters with NO overlap (clear + full re-render)
      class_property frame_blit_shift_count : Int32 = 0             # viewport_cache recenters by a move (copy_within: overlap kept, strips repainted)
      class_property frame_realloc_count : Int32 = 0               # layer backends reallocated (buffer grow — the storm we killed)
      class_property frame_realloc_kept_count : Int32 = 0          # of those, reallocs that carried an old surface's pixels over
      # passes of a viewport_cache layer that scrolled since its last pass while its viewport still fits its buffer (no
      # recenter due): what a frame whose only input is a scroll inside the buffer should not run. A content change in the
      # same frame counts too - read it on scroll-only frames.
      class_property frame_fitting_scroll_passes : Int32 = 0

      include CounterSet
    end

    module Counters
      # The layer-turn pair, counted only in a measuring build (Measuring.only: production reads neither; 0 there):
      class_property whole_damage_passes : Int64 = 0                # damage passes that repainted their whole buffer; cumulative, wrapping
      # a layer's turn in a frame that left some of its buffer as it was: nothing due (no pass), or a damage pass that
      # repainted less than the whole buffer - what a whole repaint would add to (a covered or unshown layer with nothing
      # due counts too, though a repaint mark would still skip it); cumulative, wrapping
      class_property layer_turns_not_whole : Int64 = 0
      class_property shown_rect_calls : Int32 = 0                  # shown_rect calls (occlusion, the render loop's skip path); cumulative, wrapping
      # Every frame begun (start_frame_checks) - the scorecard's per-frame normalisation
      class_property frames : Int64 = 0
      # Run starts of an unpaintable subject (note_unpaintable_subject): a subject's first BAD skip in a run, not every
      # skip - cumulative and wrapping
      class_property frame_unpaintable_skips : Int32 = 0
      # Every frame exception a renderer swallowed and recovered from (note_swallowed) - cumulative and wrapping; the
      # scorecard gates it (0 in every scenario: a scenario that starts raising fails the gate)
      class_property frame_failures_noted : Int32 = 0
      {% if flag?(:cache_validation) %}
        # widgets whose parent painted over them in this pass (they render again, as the repaint rule says)
        class_property cv_repaint_exposures : Int32 = 0
      {% end %}

      include CounterSet
    end

    # Instrumentation: told, on every damage pass, the pairing key each top-level widget of the layer got
    # (record_damage_entries) - nil records nothing
    class_property damage_key_probe : Proc(Layer, Widget, UInt64, Nil)? = nil
    # The widgets painted this frame, in paint order: a pass stores the widget it has (read through LayerRenderer, the
    # one copy - a subclass's @@ is its own)
    class_getter painted_widgets = [] of Widget

    # The widgets painted this frame, in paint order, each as "Class#path_id" - built here, when read: a reader reads
    # the names the widgets have at that moment
    def self.rendered_widgets : Array(String)
      LayerRenderer.painted_widgets.map { |widget| "#{widget.class.name.split("::").last}##{widget.path_id}" }
    end

    class_property rendered_layer_ids : Array(String) = [] of String # Layer IDs rendered this frame

    # Per-phase timing (in milliseconds)
    class_property phase_layout_ms : Float64 = 0.0
    class_property phase_render_ms : Float64 = 0.0
    class_property phase_composite_ms : Float64 = 0.0
    class_property phase_display_ms : Float64 = 0.0


    def self.reset_frame_counters
      FrameCounters.reset
      @@painted_widgets.clear
      @@rendered_layer_ids.clear
      @@phase_layout_ms = 0.0
      @@phase_render_ms = 0.0
      @@phase_composite_ms = 0.0
      @@phase_display_ms = 0.0
    end

    # Every instrument's counters (and the ledger's switch state), as the cache validator saves them around its own
    # render and puts them back after it: the perf counters show what the app did, not what checking it cost
    INSTRUMENTS = {FrameCounters, Counters, Widget::Counters, GpuWork, GpuWork::Switch}

    def self.instrument_snapshot : Array(Array(Int64))
      INSTRUMENTS.map(&.counter_snapshot).to_a
    end

    def self.restore_instruments(saved : Array(Array(Int64))) : Nil
      INSTRUMENTS.each_with_index { |set, i| set.restore_counters(saved[i]) }
    end

    # --- OCCLUSION CULLING -----------------------------------------------------------------------
    # A layer lying entirely behind an OPAQUE layer that composites above it cannot be seen, so
    # rendering it is invisible work. With ten cascaded panels open, nine of them are covered and the
    # frame spends most of its time drawing pixels nobody will ever look at: measured 171 -> 71 ms
    # per interaction on a ten-Shape demo, with 9 of 93 layers rendering instead of 81.
    #
    # It skips PAINTING only. State the next input reads - a grid's rebuilt cells and editor - is not
    # postponed with it: App#finish_frame applies that for every widget that announced it, painted or
    # not (a covered grid once kept it pending past the input barrier, and lost the next keystroke).
    #
    # Safe by construction, and unlike a "defer the non-topmost panels" scheme it never postpones
    # anything VISIBLE:
    #   * the composite pass draws every collected layer from its retained buffer, so a skipped
    #     layer still appears — with pixels that are, by definition, behind something opaque;
    #   * skipping never clears a layer's dirty state (only render_layer's clear_render_state does),
    #     and a viewport_cache layer's gate is a level-triggered pull, so the frame in which the
    #     occluder moves or closes finds the layer still stale and renders it BEFORE that frame's
    #     composite. No reveal flash.
    #
    # It matters for a cascade specifically: with a 20 px offset no PANEL is ever fully covered (each
    # keeps an L-shaped sliver), but the expensive INTERIOR layers — matrix_content, sticky_col — sit
    # well inside that margin and are fully covered by the next panel alone.
    #
    # The behaviour is unconditional. It shipped for a while behind CRYMBLE_OCCLUSION=1 while it was
    # being measured; the switch is gone because a permanently optional rendering path is a second
    # pipeline nobody tests. spec/rendering/occlusion_cull_spec.cr pins the five properties that make
    # the saving invisible, and the full rendering+widgets suite (1715 examples) is green with it on.

    # The occluder is inset before testing containment, so a border, a rounded corner or an
    # anti-aliased edge can never expose a sliver of what is behind it.
    OCCLUDER_INSET = 3.0

    # The render limits live in core beside Rect#paintable? (a layer sizes its backend by them too); read here
    # under their old names
    MAX_WIDGET_SPAN  = CrymbleUI::MAX_WIDGET_SPAN
    MAX_TEXTURE_SPAN = CrymbleUI::MAX_TEXTURE_SPAN

    private def covers?(occluder : Rect, target : Rect) : Bool
      ox = occluder.x + OCCLUDER_INSET
      oy = occluder.y + OCCLUDER_INSET
      ow = occluder.width - 2 * OCCLUDER_INSET
      oh = occluder.height - 2 * OCCLUDER_INSET
      return false if ow <= 0 || oh <= 0
      target.x >= ox && target.y >= oy &&
        (target.x + target.width) <= (ox + ow) && (target.y + target.height) <= (oy + oh)
    end

    # `layers` arrives in composite order (Layer.composite_order), so a HIGHER index draws on
    # top of a lower one. O(layers^2) rectangle tests — a few thousand at ten Shapes, microseconds
    # against a frame measured in tens of milliseconds. Each layer counts as what it SHOWS (shown_rect: its
    # bounds cut by its clip) - a rect credited with covering what its clip cut away would freeze the layer
    # behind it; a layer that shows nothing is hidden too (the one skip path).
    private def occluded_layers(layers : Array(Layer)) : Set(Layer)
      memo = Hash(Widget, Rect?).new
      ancestry = Hash(Widget, Bool).new
      shown = layers.map { |layer| shown_rect(layer, memo, ancestry) }
      hidden = Set(Layer).new
      layers.each_with_index do |layer, i|
        # showing nothing is not being covered: the render loop asks that at the layer's turn, after the flushes
        # before it may have revealed it
        next unless rect = shown[i]
        ((i + 1)...layers.size).each do |j|
          above = layers[j]
          # Only a fully opaque background hides what is behind it; anything translucent composites
          # the lower layer through itself.
          next unless above.background_color.a == 255_u8
          next unless above_rect = shown[j]
          if covers?(above_rect, rect)
            hidden << layer
            break
          end
        end
      end
      hidden
    end

    # Whether a layer above the one at `index` in `layers` covers it NOW (the rects after the flushes so far).
    private def covered?(layers : Array(Layer), index : Int32) : Bool
      memo = Hash(Widget, Rect?).new
      ancestry = Hash(Widget, Bool).new
      return false unless rect = shown_rect(layers[index], memo, ancestry)
      ((index + 1)...layers.size).any? do |j|
        above = layers[j]
        above.background_color.a == 255_u8 && (above_rect = shown_rect(above, memo, ancestry)) && covers?(above_rect, rect)
      end
    end

    # The frame's layer list, collected: the composite order, the drag ghost above everything, and the drop
    # highlight in its target's place. Cached for the frames that follow; the generation lets the highlight's
    # painting-layer set know it is stale.
    private def collect_frame_layers(root : Widget, ghost : Layer?, highlight : Layer?) : Array(Layer)
      LayerRenderer::FrameCounters.frame_layer_recollect_count &+= 1
      @collect_generation &+= 1
      collected = Layer.composite_order(root)
      ghost.try { |layer| collected << layer }
      @cached_layers = collected
      @layers_need_recollect = false
      @last_order_version = Layer.order_version
      with_drop_highlight(collected, highlight)
    end

    # Gives each of `layers` a backend if it has none, and acts on its size changes from the pull-based bounds. A
    # BAD layer (layer_paintable?) is passed over in both: its extent would size a backend (a non-finite one raises,
    # one over the span is refused by the GPU). An empty one is prepared as ever - it is not shown either way.
    private def prepare_layers(layers : Array(Layer)) : Nil
      layers.each do |layer|
        if layer.backend.nil?
          next if bad_layer?(layer)
          # Viewport_cache layers need larger buffer (viewport + cache extent)
          width, height = if layer.viewport_cache
                            layer.calculate_buffer_size_with_cache
                          else
                            layer.calculate_backend_size(layer.size.width, layer.size.height)
                          end
          ensure_layer_backend(layer, width, height)
        end
      end

      # Auto-detect size changes from pull-based bounds
      layers.each do |layer|
        if layer.size_changed?
          next if bad_layer?(layer)
          if layer.viewport_cache
            # A viewport_cache buffer is over-allocated to viewport + 2×cache_extent. A grow that still
            # fits the buffer keeps its backend: the margin cells are already rendered, and the damage pass's
            # recenter (damage_buffer, which re-positions buffer_origin so the viewport fits) repaints only what
            # it uncovers. Nil-ing on EVERY size change (the
            # old behaviour) re-allocated the buffer and re-blit every visible cell each grow-frame — the
            # ScrollView resize storm. Only a viewport too BIG for the buffer needs a new one; mere
            # repositioning is the recenter's job.
            unless layer.backend_fits_bounds?
              layer.backend = nil # viewport outgrew the buffer → a bigger backend is genuinely needed
              layer.mark_needs_clear_and_render
            end
          else
            # Its pass damages what the change exposed or moved, in the buffer it keeps: a realloc carries the
            # pixels over (render_layer), and with them the record
            layer.mark_needs_render
          end
        end
      end
    end

    private def bad_layer?(layer : Layer) : Bool
      bounds = layer.bounds
      !layer_paintable?(layer, bounds, "prepare_layers") && !bounds.size.empty_extent?
    end

    # What of `layer` shows, in window space: its bounds cut by its owner's ancestor_clip - or nil when
    # nothing does (empty, unpaintable, under an unpaintable ancestor, clipped away). In that order: the layer
    # predicate and the ancestry first (valid_layer_dimensions?), so occlusion, the render loop's one skip path
    # and the late retry all follow it, and no NaN reaches the clip
    # arithmetic. A clip that cannot be painted shows nothing: empty when its scrollers do not overlap (a
    # BAD one needs a BAD ancestor, which the ancestry has already reported).
    protected def shown_rect(layer : Layer, memo : Hash(Widget, Rect?)? = nil, ancestry : Hash(Widget, Bool)? = nil) : Rect?
      LayerRenderer::Counters.shown_rect_calls &+= 1 # instrumentation
      bounds = layer.bounds
      return nil unless valid_layer_dimensions?(layer, bounds, ancestry, "shown_rect")
      return bounds unless clip = layer.owner_widget.try(&.ancestor_clip(memo))
      return nil unless clip.paintable?
      bounds.intersection(clip)
    end

    # A layer's frame on the window before any clip, in whole device pixels: its position snapped, its extent covered
    # ({x, y, width, height}). Where composite_region puts the layer, and what a chrome border frames.
    protected def composite_frame(bounds : Rect) : {Int32, Int32, Int32, Int32}
      {PixelSnap.snap(bounds.x).to_i, PixelSnap.snap(bounds.y).to_i, PixelSnap.cover(bounds.width),
       PixelSnap.cover(bounds.height)}
    end

    # A layer owner's chrome border (a WindowPanel's): 1 px, drawn on the window after the layer, fresh each frame
    # (never cached, so a resize leaves no ghost border), around the layer's composite frame. Whole pixels, so border
    # and layer coincide by construction and no edge of the border lies exactly through a pixel centre - on the window
    # the GL implementation decides such a tie, and drivers (and the web canvas) disagree. Asked polymorphically
    # (responds_to? :chrome_border_color); a layer's owner_widget is the widget that owns it, so it answers for the
    # panel's own layer and never for its children's. (Popup borders are drawn by Popup#foreground_primitives.)
    # `bounds`: the layer's bounds, read once by the caller for the composite and its border (a read walks the
    # owner's ancestry).
    protected def chrome_border_of(layer : Layer, bounds : Rect) : {Rect, Color}?
      owner = layer.owner_widget
      if owner && owner.responds_to?(:chrome_border_color)
        x, y, w, h = composite_frame(bounds)
        {Rect.new(x.to_f64, y.to_f64, w.to_f64, h.to_f64), owner.chrome_border_color}
      end
    end

    # Where a layer is composited, in whole device pixels: `width` x `height` from (`src_x`, `src_y`) in its
    # buffer to (`dest_x`, `dest_y`) on the window - or nil when its clip leaves nothing. An edge its clip does
    # not reach keeps the unclipped arithmetic (dest = snap(bounds), size = cover(extent)); a clipped left/top
    # edge moves both the destination and the sample; a clipped right/bottom edge shortens the extent. The one
    # rule for the SFML composite, the headless composite and capture_composited_frame. The viewport-cache
    # sample is asserted unclipped, before any offset. `bounds`: the layer's bounds (Layer#bounds), as for
    # chrome_border_of.
    record CompositeRegion, dest_x : Int32, dest_y : Int32, src_x : Int32, src_y : Int32, width : Int32, height : Int32

    protected def composite_region(layer : Layer, bounds : Rect, clip : Rect?, buffer_width : Int32,
                                   buffer_height : Int32) : CompositeRegion?
      x0, y0, w0, h0 = composite_frame(bounds)
      src_x, src_y = layer.viewport_cache ? layer.viewport_sample_origin(buffer_width, buffer_height, w0, h0) : {0, 0}
      layer.assert_composite_fits!(src_x, src_y) if layer.viewport_cache
      left, top, right, bottom = x0, y0, x0 + w0, y0 + h0
      if c = clip
        return nil if c.width <= 0 || c.height <= 0 # an empty clip shows nothing (its corner may lie inside)
        left = {left, PixelSnap.snap(c.x).to_i}.max
        top = {top, PixelSnap.snap(c.y).to_i}.max
        right = {right, x0 + Math.max(0, PixelSnap.cover(c.right - bounds.x))}.min if bounds.x + w0 > c.right
        bottom = {bottom, y0 + Math.max(0, PixelSnap.cover(c.bottom - bounds.y))}.min if bounds.y + h0 > c.bottom
      end
      return nil if right <= left || bottom <= top
      CompositeRegion.new(left, top, src_x + left - x0, src_y + top - y0, right - left, bottom - top)
    end

    # THE FAILURE RUN - consecutive frames that raised and were recovered from, counted the same way by both
    # renderers. The user is told at its first frame and once more at its FRAME_FAILURES_TO_REPEAT-th (never every
    # frame), and the window title says so while it lasts; a frame that completes ends it. A failing frame does not
    # trigger the next one - it recurs only at input or timer rate - so nothing here throttles.
    FRAME_FAILURES_TO_REPEAT = 10
    DISPLAY_ERROR_TITLE      = " - display error"

    @frame_failures = 0
    # The run's report, without its "Display error" (report_frame_failure adds it once): a qualifier ("" or "keeps
    # recurring") and the text.
    @failure_to_report : {String, String}? = nil
    @frame_swallowed : Exception? = nil # this frame's recovered exception, for check_frame_swallow at its end

    # A frame raised `ex` and was recovered from.
    private def note_frame_failure(ex : Exception) : Nil
      @frame_swallowed = ex
      LayerRenderer.note_swallowed(ex)
      @frame_failures += 1 if @frame_failures < Int32::MAX # run-length state, not a counter: saturates, never wraps
      @failure_to_report = case @frame_failures
                           when 1                        then {"", ex.message.to_s}
                           when FRAME_FAILURES_TO_REPEAT then {"keeps recurring", "#{ex.message} - please save your work"}
                           end
    end

    private def note_frame_completed : Nil
      @frame_failures = 0
    end

    # At the frame's tail, after its stamp: what the run has to tell goes to the app now, so the marks its handler
    # makes (embrace: the status bar text) trigger the frame that paints them. The frame's new unpaintable runs join
    # it - at most one report a frame (the window title is not marked: a frame that skips completes).
    #
    # The report is "Display error" once, then its parts in order of strength - a defect of the build, a frame
    # failure, unpaintable geometry (the cause outranks its symptom) - and carries the strongest one's kind and, for
    # a defect, its details. The run's qualifier ("keeps recurring") joins the heading when the failure leads.
    private def report_frame_failure(app : App) : Nil
      end_unpaintable_runs(app.root)
      failure = @failure_to_report
      @failure_to_report = nil
      fault = @x87_fault_pending
      @x87_fault_pending = nil
      fault = nil if @x87_fault_reported
      heading = "Display error"
      parts = [] of String
      parts << X87_DEFECT_MESSAGE if fault
      if failure
        qualifier, text = failure
        if parts.empty? && !qualifier.empty?
          heading = "#{heading} #{qualifier}"
          parts << text
        else
          parts << (qualifier.empty? ? text : "#{qualifier}: #{text}")
        end
      end
      unpaintable_report.try { |skipped| parts << skipped }
      return if parts.empty?
      kind = fault ? DisplayErrorKind::Defect : failure ? DisplayErrorKind::Frame : DisplayErrorKind::Unpaintable
      details = fault.try { |f| x87_fault_details(f) }
      @x87_fault_reported = true if fault
      app.report_display_error("#{heading}: #{parts.join("; ")}", kind, details)
    end

    # THE x87 TRIPWIRE (src/platform/x87_guard.cr): on the GUI thread every frame starts with an empty x87 stack, an
    # ABI fact that only a miscompile breaks. start_frame_checks looks; a fault is reset at once (the stack emptied,
    # the control word kept), written to STDERR, recovered from in the same frame (every cache reset and a full
    # re-layout, as after a frame exception: values computed after the leak are not trusted) and reported to the
    # app ONCE PER RENDERER - the defect is in the binary, so it does not go away and repeating it adds nothing. The
    # report waits in @x87_fault_pending until a frame's tail reaches report_frame_failure, so a frame that returns
    # early (a WindowRenderer without a window) does not lose it. In a spec run every fault also fails its frame.
    # Scope: the GUI thread only, and blamed on the next frame start - x87 state is per OS thread and is not saved
    # by a fiber switch.
    X87_DEFECT_MESSAGE = "this build has a known defect - please report it"

    # Found at this frame's start; in specs this frame's finish_x87_check raises for it. Per frame: a frame that
    # never reaches that check (WindowRenderer's early returns: no window, no root) does not raise for it, and the
    # next frame's start overwrites it - its report survives in @x87_fault_pending, its raise does not.
    @x87_frame_fault : X87Guard::Fault? = nil
    @x87_fault_pending : X87Guard::Fault? = nil # found and not yet at a frame's tail: the app is told there
    @x87_fault_reported = false                 # the app was told (once per renderer)
    # Found and not yet recovered from. Consumed by the next frame that reaches recover_from_x87_fault: in
    # TestRenderer every frame (before its rebuild, a root or not), in WindowRenderer a frame with a window and a root.
    @x87_needs_recovery = false

    # What a defect report's details say, for whoever fixes it: the fault (its hex, the slot count or "overflowed")
    # and the build that made it.
    private def x87_fault_details(fault : X87Guard::Fault) : String
      mode = {% if flag?(:release) %} "--release" {% else %} "not --release (debug or -O1..-O3)" {% end %}
      "#{fault} at a frame start; Crystal #{Crystal::VERSION}, LLVM #{Crystal::LLVM_VERSION}, " \
      "#{Crystal::TARGET_TRIPLE}, build #{mode}"
    end

    # At start_frame_checks: the stack is checked after the frame's clears, and a fault is reset on the spot.
    private def check_x87_stack : Nil
      @x87_frame_fault = fault = X87Guard.check
      return unless fault
      X87Guard.repair
      @x87_fault_pending ||= fault
      @x87_needs_recovery = true
      STDERR.puts "[X87_FAULT] #{x87_fault_details(fault)} - reset; a miscompile left values on the " \
                  "x87 FPU stack (see docs/BUGFIXING.md)"
    end

    # The detecting frame recovers before its layout, in both renderers: what handle_frame_exception does, without
    # counting a frame failure. Every fault recovers - one that recurs every frame costs a full reset per frame.
    private def recover_from_x87_fault(app : App) : Nil
      return unless @x87_needs_recovery
      @x87_needs_recovery = false
      reset_and_relayout(app)
    end

    # The recovery both renderers share, after a frame exception and after an x87 fault: every cache reset (nothing
    # is known to be sound) and a full re-layout.
    private def reset_and_relayout(app : App) : Nil
      app.reset_all_caches
      app.root.try(&.mark_needs_layout)
    end

    # In specs, this frame's x87 fault raises (LayerRenderer.raise_x87_fault) - before anything else the frame's end
    # raises for: finish_frame_checks calls it first, and TestRenderer before its cache-validation raise too, since a
    # divergence the leak's NaN caused is a symptom. Consumed once, so the second call does nothing.
    private def finish_x87_check : Nil
      fault = @x87_frame_fault || return
      @x87_frame_fault = nil
      LayerRenderer.raise_x87_fault(fault)
    end

    # SWALLOWED FRAME EXCEPTIONS - every frame failure either renderer recovered from, counted across the process and
    # never reset per frame (Counters.frame_failures_noted). A spec run opts in (fail_undeclared_swallows), and a frame
    # that swallowed one then raises at its end unless the act that caused it was declared with expect_swallowed;
    # production leaves it off, so recovery is all a frame failure does there. Class methods throughout: a module's
    # class variable read from an instance method is a different storage (see the counter sets above).
    class_property fail_undeclared_swallows : Bool = false
    @@declared : Int32? = nil # the open expect_swallowed's n
    @@declared_messages = [] of String

    def self.note_swallowed(ex : Exception) : Nil
      Counters.frame_failures_noted &+= 1 # wrapping: an instrument must never raise inside the recovery it counts
      @@declared_messages << "#{ex.class}: #{ex.message}" if @@declared
    end

    # The act in the block swallows exactly `n` frame exceptions - each matching `pattern` when one is given - and
    # its value is returned. The count is checked only when the block completes, so a failure inside it keeps its
    # own message; one swallow more than `n` raises at its frame.
    def self.expect_swallowed(n : Int32, pattern : Regex? = nil, & : -> T) : T forall T
      raise ArgumentError.new("expect_swallowed(#{n}): an act that swallows nothing is not declared") if n < 1
      raise ArgumentError.new("expect_swallowed blocks do not nest") if @@declared
      @@declared = n
      @@declared_messages.clear # note_swallowed appends only while a declaration is open
      begin
        value = yield
      ensure
        @@declared = nil
      end
      seen = @@declared_messages
      unless seen.size == n && (pattern.nil? || seen.all?(&.matches?(pattern)))
        what = n == 1 ? "1 swallowed frame exception" : "#{n} swallowed frame exceptions"
        what += " matching #{pattern.inspect}" if pattern
        raise UndeclaredFrameException.new("expected #{what}, saw #{seen.empty? ? "none" : "#{seen.size}: #{seen.join("; ")}"}")
      end
      value
    end

    def self.raise_if_undeclared(ex : Exception) : Nil
      return unless @@fail_undeclared_swallows
      if n = @@declared
        return if @@declared_messages.size <= n
        raise UndeclaredFrameException.new("a frame swallowed #{ex.class}: #{ex.message} - one more than the #{n} " \
                                           "its expect_swallowed declared", cause: ex)
      end
      raise UndeclaredFrameException.new("a frame swallowed #{ex.class}: #{ex.message}. If that is deliberate, wrap " \
                                         "the act in LayerRenderer.expect_swallowed(n) { } - see " \
                                         "docs/GRACEFUL_DEGRADATION.md, Testing", cause: ex)
    end

    # A frame whose start found an x87 fault fails at its end where the run opted in (fail_undeclared_swallows): every
    # fault, never declared - a spec that makes one on purpose answers it with expect_raises. The raise answers it
    # (X87Guard.note_answered), so the spec hooks (src/testing/x87_spec_hooks.cr) do not count it again.
    def self.raise_x87_fault(fault : X87Guard::Fault) : Nil
      return unless @@fail_undeclared_swallows
      X87Guard.note_answered
      raise X87FaultException.new("the frame started with a non-empty x87 FPU stack: #{fault}. A miscompile left " \
                                  "values there; the frame was reset and recovered, and float values computed " \
                                  "before it are not trusted - see docs/BUGFIXING.md")
    end

    # UNPAINTABLE SUBJECTS - widgets and layers a gate skipped for BAD geometry (non-finite, out of range, a pixel
    # or more below zero, over the texture span; a size in (-1, 0] is empty, not bad), counted across the process
    # like the swallows above. A gate reports a subject's first skip in a run through note_unpaintable_subject; a
    # spec declares the act that causes it with expect_unpaintable. Class methods throughout, as above.
    @@declared_unpaintable : Int32? = nil # the open expect_unpaintable's n
    @@declared_unpaintable_subjects = {} of String => String # path_id => its message, first report inside the block

    def self.note_unpaintable_subject(path_id : String, message : String) : Nil
      Counters.frame_unpaintable_skips &+= 1 # wrapping: an instrument must never raise inside the frame it counts
      if @@declared_unpaintable && !@@declared_unpaintable_subjects.has_key?(path_id)
        @@declared_unpaintable_subjects[path_id] = message
      end
    end

    # The act in the block makes exactly `n` distinct subjects (path_ids) be first reported unpaintable - each
    # report matching `pattern` when one is given - and its value is returned. Visits and frames do not count, only
    # subjects. Checked only when the block completes, so a failure inside it keeps its own message.
    def self.expect_unpaintable(n : Int32, pattern : Regex? = nil, & : -> T) : T forall T
      raise ArgumentError.new("expect_unpaintable(#{n}): an act that skips nothing is not declared") if n < 1
      raise ArgumentError.new("expect_unpaintable blocks do not nest") if @@declared_unpaintable
      @@declared_unpaintable = n
      @@declared_unpaintable_subjects.clear # note_unpaintable_subject records only while a declaration is open
      begin
        value = yield
      ensure
        @@declared_unpaintable = nil
      end
      seen = @@declared_unpaintable_subjects.map { |path_id, message| "#{path_id}: #{message}" }
      unless seen.size == n && (pattern.nil? || seen.all?(&.matches?(pattern)))
        what = n == 1 ? "1 unpaintable subject" : "#{n} unpaintable subjects"
        what += " matching #{pattern.inspect}" if pattern
        raise UndeclaredFrameException.new("expected #{what}, saw #{seen.empty? ? "none" : "#{seen.size}: #{seen.join("; ")}"}")
      end
      value
    end

    # A subject's new run, in a declared act: one beyond `n` raises at its frame. Undeclared, any raises there -
    # where the run opted in (fail_undeclared_swallows), like a swallow.
    def self.raise_if_unpaintable_undeclared(path_id : String, message : String, others : Int32) : Nil
      return unless @@fail_undeclared_swallows
      if n = @@declared_unpaintable
        return if @@declared_unpaintable_subjects.size <= n
        raise UndeclaredFrameException.new("a frame skipped unpaintable #{path_id} (#{message}) - more than the #{n} " \
                                           "subjects its expect_unpaintable declared")
      end
      more = others > 0 ? " (and #{others} more)" : ""
      raise UndeclaredFrameException.new("a frame skipped unpaintable #{path_id}: #{message}#{more}. If that is " \
                                         "deliberate, wrap the act in LayerRenderer.expect_unpaintable(n) { } - see " \
                                         "docs/GRACEFUL_DEGRADATION.md, Testing")
    end

    # THE UNPAINTABLE RUN, per renderer like the failure run: consecutive frames in which a subject - a widget, or
    # a layer under its owner's path_id - is skipped as BAD. Only a run's first skip reports it (the app once, merged
    # with the frame's others, and one STDERR line); its old pixels go with that pass, whose record damages the rect
    # the subject last painted. A run ends only when a gate that judges
    # ABSOLUTE geometry sees the subject paintable in a frame where none skipped it, or the subject has left the
    # tree; a frame that merely does not visit it (an idle layer) ends nothing.
    # Keyed by path_id, so a rebuilt instance continues its predecessor's run.
    @unpaintable_runs = {} of String => Widget? # path_id => the instance last skipped (nil: an ownerless layer)
    @unpaintable_run_paths = Hash(Widget, String).new # the inverse: the gates' O(1) pass check
    @unpaintable_skipped = Set(String).new # path_ids skipped as BAD this frame
    @unpaintable_passed = Set(String).new  # path_ids in a run that a gate saw paintable this frame
    @frame_unpaintable = [] of {String, String} # this frame's new runs: path_id, its geometry - reported, then raised

    # A gate passed `widget` on its absolute geometry: a run it is in may end this frame (end_unpaintable_runs).
    private def note_paintable(widget : Widget) : Nil
      return if @unpaintable_run_paths.empty?
      if path_id = @unpaintable_run_paths[widget]?
        @unpaintable_passed << path_id
      end
    end

    # A gate skipped `subject` (`path_id`) as BAD at `rect`, the geometry it judged. Its run goes on, or starts:
    # then it is queued for the frame's report and its frame-end check, and the declaration hears of it. `detail`,
    # when given, says why (a layout fault). Its old pixels need nothing here: the damage record has its old rect,
    # and the pass that skips it repaints that rect without it.
    private def note_unpaintable(site : String, subject : Widget?, path_id : String, rect : Rect, detail : String? = nil) : Nil
      @unpaintable_skipped << path_id
      if @unpaintable_runs.has_key?(path_id)
        old = @unpaintable_runs[path_id]
        unless old.same?(subject) # a rebuilt instance takes its predecessor's place in the run
          old.try { |widget| @unpaintable_run_paths.delete(widget) }
          @unpaintable_runs[path_id] = subject
          subject.try { |widget| @unpaintable_run_paths[widget] = path_id }
        end
        return
      end
      @unpaintable_runs[path_id] = subject
      subject.try { |widget| @unpaintable_run_paths[widget] = path_id }
      geometry = "geometry #{rect}"
      # A layout fault names the bad input; geometry the layout grid cannot hold (non-finite, beyond
      # MAX_PAINT_COORD) gets the remedy too
      if detail
        geometry = "#{geometry}: #{detail}"
      elsif !{rect.x, rect.y, rect.width, rect.height}.all? { |v| Fixed.convertible?(v) }
        geometry = "#{geometry}; #{Fixed::REMEDY}"
      end
      @frame_unpaintable << {path_id, geometry}
      LayerRenderer.note_unpaintable_subject(path_id, "not painted (#{geometry})")
      STDERR.puts "[UNPAINTABLE] #{path_id} not painted (#{geometry}), skipped at #{site}"
    end

    # THE WIDGET GATE (the damage walk): may `widget` be painted at `rect`, its absolute
    # geometry? An empty size is skipped silently. Anything else unpaintable is BAD: noted (note_unpaintable). A pass
    # ends a run.
    private def widget_paintable?(widget : Widget, rect : Rect, site : String) : Bool
      # A layout fault (Widget#layout_fault: an own layout input the layout grid cannot hold) is BAD whatever the
      # geometry - the widget was laid out at zero size - and the report names the input
      fault = widget.layout_fault
      unless fault
        if rect.paintable?
          note_paintable(widget)
          return true
        end
        return false if rect.size.empty_extent?
      end
      note_unpaintable(site, widget, widget.path_id, rect, fault)
      false
    end

    # THE LAYER PREDICATE: may `layer` be painted and composited - its window rect paintable and its extent within
    # the texture span (the GPU refuses a larger texture; the backend's margin is clamped to it, the layer is not)?
    # BAD is noted under the owner's path_id - the same subject as the owner widget - and has no ink to clear: a
    # layer that is not composited shows nothing, and the window is composited afresh every frame.
    # `bounds` is the layer's, read once by the decision that asks.
    private def layer_paintable?(layer : Layer, bounds : Rect, site : String) : Bool
      return true if bounds.paintable? && bounds.width <= MAX_TEXTURE_SPAN && bounds.height <= MAX_TEXTURE_SPAN
      note_unpaintable_layer(layer, site, bounds) unless bounds.size.empty_extent?
      false
    end

    private def note_unpaintable_layer(layer : Layer, site : String, rect : Rect) : Nil
      owner = layer.owner_widget
      note_unpaintable(site, owner, owner.try(&.path_id) || "layer #{layer.id}", rect)
    end

    # The frame's start, in both renderers: nothing a pre-empted frame left behind is answered for by this one.
    # Then the x87 stack is checked (check_x87_stack), after the clears: a fault it finds is this frame's.
    private def start_frame_checks : Nil
      LayerRenderer::Counters.frames &+= 1
      @frame_swallowed = nil
      @frame_unpaintable.clear
      @unpaintable_skipped.clear
      @unpaintable_passed.clear
      check_x87_stack
    end

    # At the frame's tail (report_frame_failure): a run whose subject no gate skipped this frame ends if one saw it
    # paintable, or if it has left the tree (its instance no longer reaches `root`).
    private def end_unpaintable_runs(root : Widget?) : Nil
      return if @unpaintable_runs.empty?
      @unpaintable_runs.reject! do |path_id, subject|
        next false if @unpaintable_skipped.includes?(path_id)
        ended = subject.nil? || @unpaintable_passed.includes?(path_id) || !(root && subject.widget_in_tree?(root))
        subject.try { |widget| @unpaintable_run_paths.delete(widget) } if ended
        ended
      end
    end

    # The frame's new runs as ONE line for the app (embrace: the status bar), or nil.
    private def unpaintable_report : String?
      path_id, geometry = @frame_unpaintable.first? || return nil
      return "#{path_id} not painted (#{geometry})" if @frame_unpaintable.size == 1
      "#{@frame_unpaintable.size} widgets not painted, e.g. #{path_id} (#{geometry})"
    end

    # The frame's last step, in both renderers: a frame that recovered from an exception answers for it here, after
    # its tail ran (and, headless, after its cache-validation raise) - and then for a subject whose BAD run started
    # in it, so a swallow raises before a skip. Cleared at each frame's start too (start_frame_checks), so a frame
    # whose tail was pre-empted by another raise cannot hand either on to the next.
    # An x87 fault found at the frame's start raises first (finish_x87_check), before either - and, headless, already
    # before the cache-validation raise: the cause before its symptom (a swallow it pre-empts is dropped; the next
    # frame's start clears it).
    private def finish_frame_checks : Nil
      finish_x87_check
      if ex = @frame_swallowed
        @frame_swallowed = nil
        LayerRenderer.raise_if_undeclared(ex)
      end
      path_id, geometry = @frame_unpaintable.first? || return
      others = @frame_unpaintable.size - 1
      @frame_unpaintable.clear
      LayerRenderer.raise_if_unpaintable_undeclared(path_id, "not painted (#{geometry})", others)
    end

    # The title the window shows: the root window's, marked while a failure run lasts - the title is drawn outside
    # the frame, so it shows when the frame that fails is the one that would paint the status bar.
    private def title_to_apply(app : App) : String?
      title = app.root.as?(Window).try(&.title) || return nil
      @frame_failures > 0 ? title + DISPLAY_ERROR_TITLE : title
    end

    # Abstract methods that renderers must implement
    # A fresh surface for a layer (the renderer's own kind); assigning it is the caller's.
    abstract def create_layer_backend(width : Int32, height : Int32) : RenderBackend

    # Give `layer` a fresh surface (releasing any it had) and render it in full next.
    def ensure_layer_backend(layer : Layer, width : Int32, height : Int32) : Nil
      layer.backend = create_layer_backend(width, height)
      layer.reset_first_render
    end
    # `clip`: the window rect the layer shows within (its owner's ancestor_clip), nil for none - see composite_region
    abstract def composite_layer_to_window(layer : Layer, clip : Rect?)
    # The one offscreen factory: a surface no layer owns. The cache validator's fresh render draws into these, so a
    # renderer that counts its backends' work (TestRenderer) does not count the check.
    abstract def create_scratch_backend(width : Int32, height : Int32) : RenderBackend

    # Instrumentation hooks (optional - TestRenderer implements these)
    def increment_compositor_call_count
      # Default: no-op (only TestRenderer tracks this)
    end

    # === Validation Helpers (Option C: Graceful Degradation) ===

    # Can `layer` be rendered and composited: the layer predicate (layer_paintable?), then its owner's ancestry -
    # when a parent (e.g. TreeNode) collapses and zeros children bounds, or an ancestor goes BAD, the layer's own
    # bounds may still look fine, and an overlay (a popup, a LayerBox) would composite while what holds it is
    # skipped. A hidden ancestor (a closed panel - skip_render?) or one of zero size hides it silently; a BAD one is reported as this layer's
    # skip. `bounds` is the layer's, read once by the decision; `ancestry` memoizes the walk across one pass over
    # the layers.
    private def valid_layer_dimensions?(layer : Layer, bounds : Rect, ancestry : Hash(Widget, Bool)? = nil,
                                        site : String = "layer") : Bool
      return false unless layer_paintable?(layer, bounds, site)
      if owner = layer.owner_widget
        unless owner.ancestry_bounds_valid?(ancestry)
          note_unpaintable_ancestry(layer, owner, site)
          return false
        end
        note_paintable(owner)
      end
      true
    end

    # Which ancestor hid the layer: the first on the chain that is not paintable or has a layout fault. Asked only
    # when one is not.
    private def note_unpaintable_ancestry(layer : Layer, owner : Widget, site : String) : Nil
      return unless culprit = owner.find_ancestor(self_too: true) { |w| !w.bounds.paintable? || !w.layout_fault.nil? }
      rect = culprit.bounds
      if fault = culprit.layout_fault # a faulted ancestor hides its subtree: name it and its input
        note_unpaintable("#{site} (ancestry)", owner, owner.path_id, rect, "under #{culprit.path_id}: #{fault}")
        return
      end
      return if rect.size.empty_extent?
      note_unpaintable("#{site} (ancestry)", owner, owner.path_id, rect)
    end

    # Convert absolute coordinates to layer-local pixels with proper rounding
    # Convert the FINAL layer-local position (not intermediate absolute positions) —
    # one conversion at the end ensures consistent pixel placement regardless of
    # layer offset (the "round at the end" strategy, now floor via PixelSnap.origin).
    # Public like device_pixel_span.
    def round_to_layer_pixels(
      absolute_x : Float64,
      absolute_y : Float64,
      layer_offset_x : Float64,
      layer_offset_y : Float64,
    ) : Tuple(Int32, Int32)
      # Calculate layer-local position in float, THEN convert once — DIFFERENCE-FIRST
      # (floor(a - b) != floor(a) - floor(b)); PixelSnap.origin floors, which equals
      # the old truncation for non-negative coords and is translation-invariant at
      # negative-fractional ones (top/left-clipped content at fractional zoom).
      layer_local_x = PixelSnap.origin(absolute_x - layer_offset_x)
      layer_local_y = PixelSnap.origin(absolute_y - layer_offset_y)
      {layer_local_x, layer_local_y}
    end

    # Layer collection cache: avoids O(widget_tree) traversal on every frame.
    # Invalidated when layout runs (which may add/remove layers).
    # Exposed for the layer-discovery invariant guard (spec/rendering/layer_discovery_spec):
    # the post-collect/post-sort list the render + composite loops iterate - with, during a drag,
    # the drop highlight inserted into a per-frame copy (with_drop_highlight).
    getter cached_layers : Array(Layer)? = nil
    @layers_need_recollect : Bool = true
    @cached_ghost_layer : Layer? = nil
    @last_overlay_version : Int32 = 0
    @last_order_version : Int32 = 0
    @collect_generation : Int32 = 0 # bumped per re-collect: the layer set may have changed
    # The layers painting the drop highlight's anchor, for {anchor, collect generation}
    @painting_anchor : Widget? = nil
    @painting_generation : Int32? = nil # nil: never painted (a -1 would be a value the wrapping @collect_generation reaches)
    @painting_layers = Set(Layer).new

    # Invalidate the collected-layers cache. Call after layout or when the
    # layer set may have changed (zoom, panel add/remove, etc.).
    def invalidate_layer_cache
      @layers_need_recollect = true
    end

    # Renderer-agnostic response to a zoom change. measure/layout is NOT a reactive
    # node, so bounds don't auto-update when the zoom Source changes — every layer
    # buffer must be dropped and every in-tree layer forced to re-LAYOUT so widths
    # and heights re-measure at the new zoom. BOTH the SFML loop (via
    # FontSizing.on_zoom_change) and the headless TestRenderer (via a per-frame
    # zoom-epoch check) funnel here, so headless zoom faithfully mirrors SFML zoom
    # instead of silently doing nothing. Font reload is the only backend-specific
    # step (reload_font_for_zoom); headless measures from FontSizing directly.
    def apply_zoom_change(root : Widget?) : Nil
      return unless root
      reload_font_for_zoom
      invalidate_all_rendering(root)
    end

    # Drop every layer buffer of the tree and re-render and re-lay-out all of it - zoom's response without the
    # font reload. Also what a platform runs when its cached pixels became invalid behind the tree's back (the
    # web flavour: an image decoded after it was first drawn, a lost and restored canvas context).
    def invalidate_all_rendering(root : Widget?)
      return unless root
      # For every in-tree layer, in ONE registry pass: drop its buffer (and with it its record) and
      # force it to re-render ALL its widgets at the new size: a fresh buffer is whole damage, so even
      # unchanged-bounds widgets repaint scaled glyphs.
      Layer.active_layers(root).each do |layer|
        layer.backend = nil
        layer.reset_first_render
        layer.mark_needs_layout
      end
      # Force the WIDGET tree to re-LAYOUT so bounds re-measure at the new zoom.
      # App#prepare_layout only re-lays-out when root.needs_layout?, and a layer's
      # mark_needs_layout marks LAYERS, not the root widget — so without this the tree
      # keeps its old bounds and an open dropdown paints bigger glyphs inside a
      # frozen-width box (labels clip). This is the single, complete, renderer-agnostic
      # zoom response (the SFML keyboard handlers used to patch this per-path, missing
      # API/wheel/headless zoom).
      root.mark_needs_layout
    end

    # Backend-specific font reload on zoom. Default no-op (headless has no font to
    # reload); SFMLRenderer overrides it to rebuild its SF::Font wrapper.
    protected def reload_font_for_zoom
    end

    # Render all layers for a widget tree (called by render_frame)
    # ghost_layer: optional drag ghost layer, composited above everything
    # highlight_layer: optional drop zone highlight layer, composited in its anchor's place or not at all
    #   (with_drop_highlight)
    def render_all_layers(root_widget : Widget, ghost_layer : Layer? = nil, highlight_layer : Layer? = nil)
      {% if flag?(:cache_validation) %}
        CacheValidation.increment_frame!
      {% end %}

      # Invalidate cache if ghost layer presence changed
      if ghost_layer != @cached_ghost_layer
        @layers_need_recollect = true
        @cached_ghost_layer = ghost_layer
      end

      # Invalidate cache if overlay set changed (popup added/removed)
      if root_widget.responds_to?(:overlay_version)
        ov = root_widget.overlay_version
        if ov != @last_overlay_version
          @layers_need_recollect = true
          @last_overlay_version = ov
        end
      end

      # A boundary re-z'd (a panel raised) re-orders without a layout
      @layers_need_recollect = true if Layer.order_version != @last_order_version # collect_frame_layers notes it

      # Collect layers (cached unless invalidated), in composite order; the drag ghost above everything
      layers = if @layers_need_recollect
                 collect_frame_layers(root_widget, ghost_layer, highlight_layer)
               else
                 # The frame's list - every loop below iterates it, so the highlight gets a backend, is
                 # size-checked, rendered (its clear-and-render mark consumed) and composited like any layer
                 with_drop_highlight(@cached_layers.not_nil!, highlight_layer)
               end
      LayerRenderer::FrameCounters.frame_layers_total = layers.size

      {% if flag?(:DEBUG_RENDER) %}
        puts "\n========== RENDER_ALL_LAYERS =========="
        puts "Collected #{layers.size} layers:"
        layers.each_with_index do |layer, i|
          puts "  #{i}: #{layer.id} (z=#{layer.z_index}, widgets=#{layer.widgets.size}, needs_render=#{layer.needs_render?})"
          layer.widgets.each_with_index do |w, wi|
            puts "    [#{wi}] #{w.class.name.split("::").last}##{w.path_id} (state=#{w.state})"
          end
        end
      {% end %}


      # Ensure all collected layers have backends (even if they don't need rendering yet) - tests expect to
      # access layer.backend after render_frame - and act on size changes from the pull-based bounds
      prepare_layers(layers)

      # Render each layer that needs it - each layer is TURNED once, in composite order. An owner flushes its deferred
      # work (Widget#pre_render_flush) once per frame, at the turn of its FIRST layer and BEFORE that layer's gate; an
      # owner with nothing pending returns at once, and true says it ran work. The flush's marks (a grid's held ink,
      # deferred thumb scroll, sticky pass and fit; a WindowPanel's coalesced resize relayout) then make its layers
      # stale before the gate is asked - no pass flushes. A flush may change the composite set: a grid attaching cells
      # whose subtrees own layers, a relayout adding a ScrollView, bump Layer.order_version. Sampled before the flush
      # and compared at the TAIL of every turn, whichever branch the turn took (pass, gate skip, hidden skip) - the last
      # turn's too - a moved order re-collects the list, and the walk goes on over every layer not yet visited, WHEREVER
      # it sorts, with the new layers prepared and occlusion re-decided. Work a LATER owner's flush queues for an owner that already flushed
      # waits for the next frame (its marks wake it): an owner's flush moves only what comes after it.
      rendered_count = 0
      hidden_layers = occluded_layers(layers)
      LayerRenderer::FrameCounters.frame_layers_occluded = hidden_layers.size
      # -Dverify_bounds: where each rendered layer showed after its turn - a later flush moving it would composite
      # it where its render did not look (the order argument: an owner's flush moves only what comes after it, and it
      # runs before its own layers' turns)
      {% if flag?(:verify_bounds) %} turn_regions = Hash(Layer, Rect?).new {% end %}
      visited = Set(Layer).new
      flushed = Set(Widget).new # the owners whose first layer has had its turn this frame
      skipped = [] of Layer # hidden at their turn while needing a render: re-asked once the flushes are done
      retried = Set(Layer).new
      # An owner flushed after a layer was skipped as covered: only a flush moves a layer, so only then can a skip be stale
      flushed_after_skip = false

      loop do
        index = 0
        while index < layers.size
          layer = layers[index]
          index += 1
          next if visited.includes?(layer)
          visited << layer
          version = Layer.order_version
          if (owner = layer.owner_widget) && flushed.add?(owner) && owner.pre_render_flush
            flushed_after_skip = true unless skipped.empty?
          end
          # A viewport_cache layer is version-keyed: it re-renders its O(visible) body only when its
          # CONTENT changed (scroll / cell content / reflow / resize) — NOT when only its composite
          # POSITION moved. A WindowPanel drag bumps position_rev alone, and the unconditional composite
          # below re-blits the cached buffer at the pulled bounds, so re-running the body on a move is
          # pure waste (it was the maximized-drag CPU spike). viewport_body_stale? KEEPS the push gate
          # (needs_render?/needs_clear/size/resize_shift), and a scroll inside its buffer is a composite-only
          # reposition. Non-viewport_cache layers keep the plain push gate (their pull migration is a later stage).
          should_render = layer.viewport_cache ? layer.viewport_body_stale? : layer.needs_render?
          # Hidden: covered (decided before the loop, and RE-ASKED here, after the flushes of the layers before
          # it), or showing nothing NOW - so a layer a flush reveals is painted in the frame it appears
          if should_render && ((hidden_layers.includes?(layer) && covered?(layers, index - 1)) || shown_rect(layer).nil?)
            # The mark survives for whenever this layer is revealed: its pass then diffs the record against
            # every widget, so nothing marked meanwhile is lost - and a layer keeps no per-widget set that a
            # long hide could grow (it once pinned whole discarded generations: 28 -> 90 MB of heap).
            skipped << layer
          elsif !should_render
            Measuring.only { LayerRenderer::Counters.layer_turns_not_whole &+= 1 } # the scorecard's damage plant's
            {% if flag?(:cache_validation) %} validate_skipped_body(layer) {% end %}
          else
            LayerRenderer::FrameCounters.frame_layers_needing_render &+= 1 # Instrumentation
            LayerRenderer.rendered_layer_ids << layer.id
            LayerRenderer::FrameCounters.frame_fitting_scroll_passes &+= 1 if fitting_scroll_pass?(layer) # Instrumentation
            render_layer(layer)
            {% if flag?(:verify_bounds) %} turn_regions[layer] = shown_rect(layer) {% end %}
            rendered_count += 1
          end
          # The turn's tail
          next if Layer.order_version == version
          LayerRenderer::FrameCounters.frame_in_loop_recollect_count &+= 1
          before = layers.to_set
          layers = collect_frame_layers(root_widget, ghost_layer, highlight_layer)
          prepare_layers(layers.reject { |collected| before.includes?(collected) })
          hidden_layers = occluded_layers(layers)
          index = 0 # every layer not yet visited gets its turn, wherever it sorts
        end
        # A layer skipped as covered may have been uncovered by a flush that ran AFTER its turn (an occluder
        # sorts after what it covers): re-asked against the final rects, it gets a turn now - once.
        break unless flushed_after_skip
        flushed_after_skip = false
        late = skipped.select do |layer|
          layers.includes?(layer) && !retried.includes?(layer) && shown_rect(layer) && !covered?(layers, layers.index!(layer))
        end
        break if late.empty?
        late.each do |layer|
          retried << layer
          visited.delete(layer)
        end
        skipped.clear
      end

      {% if flag?(:DEBUG_RENDER) %}
        puts "[RENDERED: #{rendered_count}/#{layers.size} layers needed rendering]"
      {% end %}

      # Composite layers to window (renderer-specific, timed)
      # NOTE: Must run even if rendered_count == 0 because layer.bounds might have changed (drag)
      composite_start = Time.instant
      increment_compositor_call_count # Instrumentation
      clear_window_background
      clips = Hash(Widget, Rect?).new # the composite phase's clip walk, shared
      ancestry = Hash(Widget, Bool).new # and its ancestry walk
      layers.each do |layer|
        # in shown_rect's order: the layer, its ancestry (a hidden widget - a closed WindowPanel - hides every layer
        # under it), then its clip
        next unless valid_layer_dimensions?(layer, layer.bounds, ancestry, "composite")
        clip = layer.owner_widget.try(&.ancestor_clip(clips))
        next if clip && !clip.paintable?
        {% if flag?(:verify_bounds) %}
          if turn_regions.has_key?(layer) && (now = shown_rect(layer, clips)) != (then = turn_regions[layer])
            raise LayerSpaceError.new("layer #{layer.id} moved after its turn: rendered showing #{then}, composited showing #{now}")
          end
        {% end %}
        composite_layer_to_window(layer, clip)
      end
      LayerRenderer.phase_composite_ms = (Time.instant - composite_start).total_milliseconds
    end

    # Clear window to background color (renderer-specific)
    abstract def clear_window_background

    # `layers` with the drop highlight in its target's place: directly after the LAST layer that paints the
    # target (Layer#composite_anchor), so whatever is composited over the target - a panel in front, a
    # sticky band, a popup - is over the wash too, and the target's own layers are under it. A copy, per
    # frame: the cached list never holds the highlight, so a new target re-collects and re-sorts nothing.
    # While no layer of the frame paints the target (it left the tree, or was not collected) the highlight
    # is composited nowhere - appended on top, it would wash over what covers the target.
    private def with_drop_highlight(layers : Array(Layer), highlight : Layer?) : Array(Layer)
      unless highlight && (anchor = highlight.composite_anchor)
        forget_painting_layers if @painting_anchor # let go of the last target's widgets and layers
        return layers
      end
      painting = painting_layers(anchor)
      last = layers.rindex { |layer| painting.includes?(layer) } || return layers
      layers.dup.insert(last + 1, highlight)
    end

    # The layers that paint `anchor`: the one it is painted into (Widget#painting_layer - a sticky band for an
    # anchor in a header cell) and every layer its subtree owns, primary and auxiliary. Walked once per anchor
    # and layer set (a re-collect), not per frame. Window overlays are not part of a subtree: a target in a
    # popup is painted into the popup's layer.
    private def painting_layers(anchor : Widget) : Set(Layer)
      unless anchor.same?(@painting_anchor) && @painting_generation == @collect_generation
        forget_painting_layers
        anchor.painting_layer.try { |layer| @painting_layers << layer }
        anchor.each_layer_in_subtree { |layer| @painting_layers << layer }
        @painting_anchor = anchor
        @painting_generation = @collect_generation
      end
      @painting_layers
    end

    private def forget_painting_layers : Nil
      @painting_anchor = nil
      @painting_layers.clear
    end

    # Instrumentation (frame_fitting_scroll_passes): this viewport_cache layer scrolled since its last pass, and the
    # viewport still fits the buffer it has
    private def fitting_scroll_pass?(layer : Layer) : Bool
      return false unless layer.viewport_cache && layer.scroll_rev != layer.rendered_scroll_rev
      (backend = layer.backend) ? layer.viewport_fits_buffer?(backend.width, backend.height) : false
    end

    # Render a layer to its backend buffer
    private def render_layer(layer : Layer)
      LayerRenderer::FrameCounters.frame_layer_count &+= 1 # Instrumentation
      # Reachable only if a fitted's refusal of a layer owner inside it failed: the viewport_cache paths
      # (buffer origin, recenter, slot keys, sampling) have no scaled form.
      assert(!(layer.viewport_cache && layer.render_scale != 1.0),
        "viewport_cache layer #{layer.id} is scaled - a layer owner got inside a fitted past its refusal")
      # None exists (the census): an ownerless layer repaints damage, and a viewport_cache one would have no owner to
      # scroll it
      assert(layer.owner_widget || !layer.viewport_cache, "ownerless layer #{layer.id} is viewport_cache")

      # Validation (Option C): Skip layers with invalid dimensions
      return unless valid_layer_dimensions?(layer, layer.bounds, site: "render_layer")
      size = layer.size

      # Ensure layer has backend of correct size
      # Viewport_cache layers need larger buffer (viewport + cache extent)
      width, height = if layer.viewport_cache
                        layer.calculate_buffer_size_with_cache
                      else
                        layer.calculate_backend_size(size.width, size.height)
                      end

      if layer.backend_needs_resize?(size.width, size.height)
        LayerRenderer::FrameCounters.frame_realloc_count &+= 1 # buffer realloc (kept-buffer resize should keep this ~0)
        # Create, carry the old pixels over (GPU→GPU blit), THEN assign - which releases the old surface, so it
        # is read before it is gone. first_render is reset as for any new surface; the record comes along with the
        # pixels it describes, so the next pass repaints only what changed.
        new_backend = create_layer_backend(width, height)
        kept = nil
        if old_backend = layer.backend
          new_backend.blit(old_backend, 0, 0)
          LayerRenderer::FrameCounters.frame_realloc_kept_count &+= 1
          kept = layer.damage_record.try(&.copy_with(backend: new_backend)) # the pixels it describes came along
        end
        layer.backend = new_backend
        layer.damage_record = kept
        layer.reset_first_render
      end

      return unless backend = layer.backend # Skip if no backend assigned
      render_damage(layer, backend)
    end

    {% if flag?(:cache_validation) %}
      # Immediate-mode validation: re-render every visible widget from scratch
      # using to_primitives() (painter's algorithm, bypasses ALL caches), then
      # compare the result pixel-by-pixel against the cached buffer viewport
      # region.  This catches primitive cache bugs, compositing bugs, AND
      # content-positioning bugs in a single pass.
      private def validate_immediate_mode(layer : Layer, backend : RenderBackend,
                                           layer_offset_x : Float64, layer_offset_y : Float64)
        # The check must not show up in what the perf counters say the app did: every counter is put back after it
        counters = LayerRenderer.instrument_snapshot
        # 1. Capture cached viewport region from the buffer — via the one reader (aligns the cv sampler
        #    with what SFML actually composites; no hand-mirrored copy in the gating instrument).
        viewport_w = PixelSnap.cover(layer.size.width)
        viewport_h = PixelSnap.cover(layer.size.height)
        viewport_x, viewport_y = layer.viewport_sample_origin(backend.width, backend.height, viewport_w, viewport_h)

        return if viewport_w <= 0 || viewport_h <= 0

        cached_pixels = backend.capture_region_pixels(viewport_x, viewport_y, viewport_w, viewport_h)
        CacheValidation.note_validated(layer.id)
        layer.cv_sample_origin = {viewport_x, viewport_y}

        # 2. Re-render from scratch via to_primitives, on a scratch surface released however the render ends
        fresh_backend = create_scratch_backend(viewport_w, viewport_h)
        fresh_pixels = begin
          render_layer_immediate(layer, fresh_backend, layer_offset_x, layer_offset_y, viewport_w, viewport_h)
          fresh_backend.capture_region_pixels(0, 0, viewport_w, viewport_h)
        ensure
          fresh_backend.dispose
        end

        # 3. Compare
        mismatch_count, total, first_mismatch = CacheValidation.compare_pixels(
          cached_pixels, fresh_pixels, viewport_w, viewport_h
        )

        if mismatch_count > 0 && first_mismatch
          frame = CacheValidation.frame_counter
          # Save diff image for first 5 failures only (PPM writing is slow)
          if CacheValidation.failures.size < 5
            CacheValidation.save_diff_ppm(cached_pixels, fresh_pixels, viewport_w, viewport_h,
              "/tmp/cv_diff_#{layer.id}_f#{frame}.ppm")
          end

          CacheValidation.record_failure(
            CacheValidation::CacheLevel::ImmediateMode,
            layer.id,
            mismatch_count,
            total,
            first_mismatch
          )

          # === CV DIAGNOSTIC: dump widget info near first mismatch ===
          fm_vx, fm_vy = first_mismatch[0], first_mismatch[1]
          fm_buffer_x = fm_vx + viewport_x
          fm_buffer_y = fm_vy + viewport_y
          # Correct absolute Y: buffer_y + buffer_origin_y + layer_offset_y
          fm_abs_y = fm_buffer_y + layer.buffer_origin.y.to_i + layer_offset_y.to_i # snap-exempt: diagnostic dump
          layer_off_y = layer_offset_y.to_i # snap-exempt: diagnostic dump
          File.open("/tmp/cv_diag_#{layer.id}_f#{frame}.log", "w") do |f|
            f.puts "=== CV DIAGNOSTIC: #{layer.id} frame=#{frame} ==="
            f.puts "  mismatch_count=#{mismatch_count}/#{total}"
            f.puts "  first_mismatch: viewport=(#{fm_vx},#{fm_vy}) buffer=(#{fm_buffer_x},#{fm_buffer_y}) abs_y=#{fm_abs_y}"
            f.puts "  scroll_offset=#{layer.scroll_offset} buffer_origin=#{layer.buffer_origin} layer_offset=(#{layer_offset_x.to_i},#{layer_off_y})"
            f.puts "  viewport_in_buffer=(#{viewport_x},#{viewport_y}) #{viewport_w}x#{viewport_h}"
            f.puts "  layer.marked=#{layer.marked?}"
            f.puts "  layer.widgets.size=#{layer.widgets.size}"
            f.puts ""
            # Search for widgets that STRADDLE buffer_y=fm_buffer_y (the overlap boundary)
            f.puts "--- Widgets straddling buffer_y=#{fm_buffer_y} (buf_y in [#{fm_buffer_y-25}..#{fm_buffer_y+5}]) ---"
            layer.widgets.each do |root_w|
              all_w = [root_w]
              root_w.children.each { |c| all_w << c }
              all_w.each do |w|
                ab = w.absolute_bounds
                buf_y = (ab.y - layer_off_y).to_i - layer.buffer_origin.y.to_i # snap-exempt: diagnostic dump
                # Show widgets whose buffer_y range includes or is near fm_buffer_y
                next unless buf_y <= fm_buffer_y + 5 && buf_y + ab.height.to_i >= fm_buffer_y - 25
                f.puts "  #{w.class.name.split("::").last}##{w.id || "?"} bounds=#{w.bounds} abs=#{ab}"
                f.puts "    buf_y=#{buf_y} span=[#{buf_y}..#{buf_y + ab.height.to_i}] dirty=#{w.needs_render?}"
                f.puts "    prim_cache=#{w.has_valid_primitive_cache?}"
              end
            end
            f.puts ""
            f.puts "--- Pixel data: cached.size=#{cached_pixels.size} fresh.size=#{fresh_pixels.size} viewport=#{viewport_w}x#{viewport_h} ---"
            f.puts "--- Buffer pixel dump at mismatch Y (buffer_y=#{fm_buffer_y}, ±5 rows) ---"
            dump_pixel_rows(f, "cached", cached_pixels, fm_vx, fm_vy, viewport_w, viewport_h) do |vy|
              "  cached y=#{vy} (buf_y=#{vy + viewport_y}): "
            end
            f.puts ""
            f.puts "--- Fresh (immediate) pixel dump at same position ---"
            dump_pixel_rows(f, "fresh", fresh_pixels, fm_vx, fm_vy, viewport_w, viewport_h) { |vy| "  fresh  y=#{vy}: " }
          end
        end
      ensure
        if saved = counters
          LayerRenderer.restore_instruments(saved)
        end
      end

      # A damage layer's body the gate skipped (Layer#viewport_body_stale?) - a scroll inside its buffer runs no pass -
      # is still validated, read-only: the viewport, when the composite samples it at another origin than it was last
      # validated at; and, on every skip, what the gate does NOT compute - each recorded widget's primitives against
      # its fresh to_primitives, BY VALUE (a version that repeats while the content changed passes any version
      # compare). Not a recompute of the gate's own terms, which could never disagree with it.
      private def validate_skipped_body(layer : Layer) : Nil
        return unless layer.viewport_cache && CacheValidation.enabled?(:immediate_mode)
        return unless backend = layer.backend
        if record = layer.damage_record
          counters = LayerRenderer.instrument_snapshot
          # Placed, not drawn: the widgets' remembered ink stays what the frame drew (PrimitiveBuilder.not_drawing)
          stale = PrimitiveBuilder.not_drawing do
            record.entries.reject { |entry| entry.primitives == entry.widget.to_primitives(entry.widget.bounds) }
          end
          LayerRenderer.restore_instruments(counters)
          if first = stale.first?
            CacheValidation.record_failure(CacheValidation::CacheLevel::PrimitiveCache, layer.id, stale.size,
              record.entries.size, {first.span.x.to_i, first.span.y.to_i, 0_u32, 0_u32}) # snap-exempt: a report's position
          end
        end
        w = PixelSnap.cover(layer.size.width)
        h = PixelSnap.cover(layer.size.height)
        return if layer.viewport_sample_origin(backend.width, backend.height, w, h) == layer.cv_sample_origin
        origin = layer.content_rect
        validate_immediate_mode(layer, backend, origin.x, origin.y)
      end

      # Where a widget of `layer` shows, in the fresh render's viewport-relative pixels (its layer's pixels less
      # `scroll`, as the render places it), nil: no clip on this layer
      # What of the widget's `span` (layer-local) the oracle paints: the span, cut by what its ancestors show
      # (layer_clip) - nil when nothing of it shows
      private def oracle_clip(widget : Widget, layer : Layer, offset_x : Float64, offset_y : Float64,
                              scroll : {Int32, Int32}, span : Rect) : Rect?
        return span unless shown = widget.layer_clip
        overlap(damage_span(shown, Rect.new(offset_x, offset_y, 0.0, 0.0), scroll, layer) || return, span)
      end

      # The cv mismatch dump's rows: 11 rows around the first mismatch, 5 pixels 50 apart, each (r,g,b) of a pixel
      # packed (R<<24|G<<16|B<<8|A); `prefix` names the row.
      private def dump_pixel_rows(f : IO, label : String, pixels : Array(UInt32), fm_vx : Int32, fm_vy : Int32,
                                  viewport_w : Int32, viewport_h : Int32, & : Int32 -> String) : Nil
        ((fm_vy - 5)..(fm_vy + 5)).each do |vy|
          next if vy < 0 || vy >= viewport_h
          line_parts = [] of String
          5.times do |i|
            vx = fm_vx + i * 50
            if vx < 0 || vx >= viewport_w
              line_parts << "?"
              next
            end
            idx = vy * viewport_w + vx
            if idx < pixels.size
              rgba = pixels[idx]
              line_parts << "(#{(rgba >> 24) & 0xFF},#{(rgba >> 16) & 0xFF},#{(rgba >> 8) & 0xFF})"
            else
              line_parts << "OOB"
            end
          end
          f.puts "#{yield vy}#{line_parts.join(" ")}"
        end
      rescue ex
        f.puts "  ERROR in #{label} dump: #{ex.message}"
      end

      # True immediate-mode reference renderer: painter's algorithm using to_primitives() (bypasses ALL caches) - the
      # viewport, as the composite shows it, rendered fresh. Each widget, parent-first, paints its fresh primitives
      # DIRECT into the one fresh buffer within its span (paint_span, production's geometry) - cut, on a damage
      # layer, by where its parents show it (Widget#layer_clip, walked up the chain); a parent's pixels are under its
      # children by order alone. Independent of production in its walk, its primitives and its clip; it shares
      # production's primitive dispatcher (RenderBackend#execute_primitive) and ClipMath, so not the draw call. Into
      # `fresh_backend`, the caller's scratch (it releases it).
      private def render_layer_immediate(layer : Layer, fresh_backend : RenderBackend,
                                          layer_offset_x : Float64, layer_offset_y : Float64,
                                          viewport_w : Int32, viewport_h : Int32) : Nil
        fresh_backend.clear(layer.background_color)
        # Viewport-relative: paint_span's origin of the DIFFERENCE (production's owner), less the scroll - content-space
        # quantization, kept raw (clamped >= 0, floor == trunc). Only a viewport_cache layer is scrolled by its
        # composite; any other holds the scroll in its widgets' bounds (a grid's sticky bands) and shows them as placed.
        scroll = layer.viewport_cache ? {layer.scroll_offset.x.to_i, layer.scroll_offset.y.to_i} : {0, 0} # snap-exempt: content-space scroll quantization (as production)

        # Collect ALL widgets on this layer in parent-first order (no viewport
        # culling — we need the ground-truth set).
        all_widgets = [] of Widget
        # SILENT (collect_all_widgets_recursive): the instrument judges geometry as the frame does but must not start a
        # run, report or raise - or what it validates would differ from production
        layer.widgets.each do |root_widget|
          collect_all_widgets_recursive(root_widget, all_widgets, layer)
        end

        viewport_clip = Rect.new(0.0, 0.0, viewport_w.to_f64, viewport_h.to_f64)
        fresh_backend.push_clip(viewport_clip)

        # Pass 1: background + content primitives (painter's algorithm)
        all_widgets.each do |widget|
          next if widget.skip_render?
          widget_abs = widget.absolute_bounds
          next unless widget_abs.paintable? # judged as the live path judges it, never noted (see the collect above)
          # The span EXACTLY as production paints it (paint_span: device_pixel_span floors both edges from the
          # widget's layer-local position, so adjacent siblings tile without overlap) - not ceil(width), which painted
          # one extra fractional-edge column the cache never has: a FALSE ~1px "stale cache" seam at every
          # fractional-width widget edge. The instrument, not the cache, was the bug.
          local_x, widget_width = paint_span(layer, layer_offset_x, widget_abs.x, widget_abs.width)
          local_y, widget_height = paint_span(layer, layer_offset_y, widget_abs.y, widget_abs.height)
          next if widget_width <= 0 || widget_height <= 0
          local_x -= scroll[0]
          local_y -= scroll[1]

          # Skip widgets completely outside viewport
          next if local_x + widget_width <= 0 || local_y + widget_height <= 0
          next if local_x >= viewport_w || local_y >= viewport_h

          # FRESH primitives — bypasses primitive cache entirely; placed, not drawn into the app, so the widget's
          # remembered ink stays what the frame drew (PrimitiveBuilder.not_drawing)
          fresh = PrimitiveBuilder.not_drawing { widget.to_primitives(widget.bounds) }
          primitives = DrawPrimitive.scaled_primitives(fresh, layer.render_scale, widget_width, widget_height)
          check_fill_coverage(widget, primitives, widget_width, widget_height)

          # Skip pure containers (empty primitives + has children)
          next if !widget.children.empty? && primitives.empty?
          clip = oracle_clip(widget, layer, layer_offset_x, layer_offset_y, scroll,
            Rect.new(local_x.to_f64, local_y.to_f64, widget_width.to_f64, widget_height.to_f64)) || next
          fresh_backend.push_clip(clip)
          fresh_backend.execute_primitives(primitives, local_x.to_f64, local_y.to_f64)
          fresh_backend.pop_clip
        end

        # Pass 2: foreground primitives for DecoratedContainers (borders/overlays)
        all_widgets.each do |widget|
          if widget.has_foreground?
            widget_abs = widget.absolute_bounds
            next unless widget_abs.paintable? # as the live pass, silently
            local_x, span_w = paint_span(layer, layer_offset_x, widget_abs.x, widget_abs.width)
            local_y, span_h = paint_span(layer, layer_offset_y, widget_abs.y, widget_abs.height)
            local_x -= scroll[0]
            local_y -= scroll[1]

            foreground = DrawPrimitive.scaled_primitives(widget.foreground_primitives, layer.render_scale, span_w, span_h)
            check_fill_coverage(widget, foreground, span_w, span_h)
            # within its span and what its ancestors show, as pass 1 clips its primitives and the live pass paints both
            clip = oracle_clip(widget, layer, layer_offset_x, layer_offset_y, scroll,
              Rect.new(local_x.to_f64, local_y.to_f64, span_w.to_f64, span_h.to_f64)) || next
            fresh_backend.push_clip(clip)
            fresh_backend.execute_primitives(foreground, local_x.to_f64, local_y.to_f64)
            fresh_backend.pop_clip
          end
        end

        fresh_backend.pop_clip
        fresh_backend.display
      end
    {% end %}

    # SINGLE SOURCE OF TRUTH for a widget's DEVICE-PIXEL extent along one axis: the integer pixel
    # span the float range [start, start+length) occupies, snapped (floor of each edge) so adjacent
    # siblings tile with NO gap or overlap (one widget's right pixel == the next's left pixel). This
    # snap is INTENTIONALLY position-dependent and can be 1px wider than ceil(length) at a fractional
    # start. INVARIANT: a widget's full-area background fill MUST cover this span — use
    # fill_background (it ceils; ceil(length) >= device_pixel_span(_, length) always), NEVER a
    # logical-width fill_rect, or a 1px transparent edge strip appears at fractional positions.
    def device_pixel_span(start : Float64, length : Float64) : Int32
      PixelSnap.span(start, length)
    end

    # THE geometry owner for painting into a layer, per AXIS: where the content range [start, start + len) lands
    # in `layer`'s buffer - its layer-local device origin and device span - relative to the layer's content
    # origin `c_axis` (content_rect.position). The caller passes its already-adjusted start and length (the
    # MAX_WIDGET_SPAN clamp) and keeps its own extra terms (a scroll, a buffer origin).
    #
    # Two formulas, deliberately. Unscaled, it DELEGATES to the contract-pinned owners (round_to_layer_pixels,
    # device_pixel_span), so that path stays bit-identical at every call site. Scaled (Layer#render_scale !=
    # 1), it snaps both scaled EDGES - siblings sharing an edge share its pixel by construction; the start +
    # length form does not tile there, and the edge form is not bit-identical at 1 ((a + w - c) and (a - c) + w
    # differ in the last ulp).
    def paint_span(layer : Layer, c_axis : Float64, start : Float64, len : Float64) : {Int32, Int32}
      f = layer.render_scale
      if f == 1.0
        {round_to_layer_pixels(start, 0.0, c_axis, 0.0)[0], device_pixel_span(start - c_axis, len)}
      else
        left = PixelSnap.origin((start - c_axis) * f)
        {left, PixelSnap.origin((start + len - c_axis) * f) - left}
      end
    end

    # -Ddebug_fill_coverage: a full-area fill must cover the device span the widget is painted into, or a
    # transparent edge strip shows. A reactive pull-cache faithfully re-serves a geometrically wrong primitive
    # forever, so only a check at the render boundary sees this class. Checked: a covering fill (FillRect#covers,
    # from fill_background - it covers by construction, so a report there is a defect in the scaling) and a
    # hand-written fill from the widget's origin (the fill_rect(bounds.width, bounds.height) this exists to find).
    # Only the 1-2px ROUNDING signature is reported (covered = the pixels a centre-sampled fill spans from 0), never
    # a deliberately partial fill (a progress bar - far shorter).
    private def check_fill_coverage(widget : Widget, primitives : Array(DrawPrimitive), span_w : Int32, span_h : Int32) : Nil
      {% if flag?(:debug_fill_coverage) %}
        primitives.each do |prim|
          next unless prim.is_a?(FillRect) && (prim.covers || (prim.bounds.x == 0.0 && prim.bounds.y == 0.0))
          cov_w = (prim.bounds.x + prim.bounds.width - 0.5).ceil.to_i # snap-exempt: center-coverage rasterizer model
          cov_h = (prim.bounds.y + prim.bounds.height - 0.5).ceil.to_i # snap-exempt: center-coverage rasterizer model
          if (cov_w < span_w && cov_w >= span_w - 2) || (cov_h < span_h && cov_h >= span_h - 2)
            advice = prim.covers ? "a covering fill (fill_background) falls short of its span - a defect in its scaling" : "use fill_background, not fill_rect(bounds.width, bounds.height)"
            STDERR.puts "[FILL-COVERAGE] #{widget.class.name.split("::").last}##{widget.path_id}: bg fill covers #{cov_w}x#{cov_h}px but device span is #{span_w}x#{span_h}px → transparent edge strip: #{advice}."
          end
        end
      {% end %}
    end

    # Test instrumentation hook: record that a widget was painted this frame — :rendered, by a damage rect that met
    # it (paint_damage). The base is a no-op (zero cost in the SFML renderer); TestRenderer records it so specs can
    # assert "this cell was painted" WITHOUT sampling pixels. A culled/dropped widget never reaches a paint point →
    # no entry → absent, which is exactly the grow-ghost signature.
    protected def record_widget_disposition(widget : Widget, disposition : Symbol) : Nil
    end

    # Marks every active layer of `root` for a pass - after a rebuild + layout (layer.widgets freshly repopulated):
    # each pass compares every widget with its record, so an unchanged layer repaints nothing. Once per rebuild,
    # never on a plain frame (the renderer gates the call on the one-shot rebuild flag + did_layout).
    def mark_active_layers(root : Widget) : Nil
      Layer.active_layers(root).each(&.mark_needs_render)
    end

    # The cache validator's walk (render_layer_immediate): every widget of `target_layer` below `widget`, parent-first.
    # IMPORTANT: Stop recursion at layer boundaries - children of widgets with their own layer
    # should be rendered by that layer, not the parent layer
    # target_layer: the layer we're collecting widgets for (to detect layer boundaries)
    # SILENT: it judges geometry as the frame does but notes nothing, or what it validates would differ from production.
    private def collect_all_widgets_recursive(widget : Widget, result : Array(Widget), target_layer : Layer)
      # Skip widgets whose bounds cannot be painted - an empty size (a collapsed parent leaves grandchildren with
      # stale bounds: "ghost" content), or BAD geometry: a NaN or infinite size or origin, or one beyond
      # MAX_PAINT_COORD - and all their descendants. Judged on the RELATIVE rect: a widget valid here can still lie
      # out of range absolutely, which the paint path judges.
      return unless widget.bounds.paintable?
      return if stands_on_foreign_layer?(widget, target_layer)

      result << widget

      # Painted here on a layer it owns besides its own (a ScrollView's scrollbars): its children belong to
      # its own layer, not this one
      if widget_layer = widget.layer
        if widget_layer != target_layer
          return # Widget has its own layer, children belong there
        end
      end

      widget.children.each do |child|
        # Stop at layer boundary: if child has its own layer, don't recurse into its children
        # Layer-owning widgets handle their own rendering - don't add to parent's collection
        if child.layer
          # Don't add layer-owning widget to parent layer
          # Don't recurse into children - they belong to the child's layer
        else
          collect_all_widgets_recursive(child, result, target_layer)
        end
      end
    end

    # A widget that owns layers is painted in THOSE - never into a layer it merely stands on: a grid cell that
    # is a ScrollView stands on the grid's content layer, and its own layers composite it (and its scrollbars, on
    # the scrollbar layer it owns). Painting it there too put its scrollbar track into the grid's buffer as well,
    # where the cache-validation ground truth found it 1680px a frame.
    private def stands_on_foreign_layer?(widget : Widget, target : Layer) : Bool
      return false unless own = widget.layer
      return false if own.same?(target)
      if widget.responds_to?(:each_owned_layer)
        widget.each_owned_layer { |owned| return false if owned.same?(target) }
      end
      true
    end

    # ===== Damage repaint (RENDERING_LAWS, "A layer repaints damage") =====
    # Every layer repaints damage. A pass walks the layer once, recording each painting widget with the part of it its
    # ancestors show; it damages where that record and the last one differ (or the whole layer when the buffer cannot
    # be trusted), clears each damage rect and repaints the recorded widgets meeting it, parent-first, from their
    # cached primitives, each within what it shows - a child never paints outside its parent. A scrolling content
    # layer (a ScrollView's, a VirtualMatrix's) does this in its buffer (damage_buffer); a sticky band, whose widgets
    # hold the scroll in their bounds, slides its pixels with the scroll they are painted at (slide).
    DAMAGE_RECTS_MAX = 16 # past this (or half the layer), the damage is their bounding rect: one pass, not dozens

    private def render_damage(layer : Layer, backend : RenderBackend) : Nil
      whole, shift, record, strips = damage_buffer(layer, backend, layer.damage_record)
      extent = whole.size
      origin = layer.content_rect # once: it walks the owner's chain
      scroll = layer.owner_widget.try(&.painted_scroll_for(layer)) || {0, 0}
      entries = layer.spare_damage_entries.clear
      places = layer.spare_damage_places.clear
      # The sibling no-overlap check: raised on a layer's first render (no record yet), and under -Dverify_bounds warned
      # on every pass after it in which a widget the walk visits - painting or not - stands elsewhere, is resized or
      # is new against the pass before (laid_out_anew?): what a re-layout does. An overlap is a layout defect whatever
      # the render model (this repaint draws one right - parent-first, siblings in order). Over every widget the walk
      # visits.
      visited = record.nil? || {{ flag?(:verify_bounds) }} ? [] of Widget : nil
      record_damage_entries(layer, origin, shift, whole, entries, places, visited)
      if seen = visited
        {% if flag?(:verify_bounds) %}
          moved = laid_out_anew?(layer, seen)
          record ? (warn_sibling_overlaps(seen) if moved) : validate_sibling_bounds(seen)
        {% else %}
          validate_sibling_bounds(seen)
        {% end %}
      end
      if record && record.scroll != scroll && record_trusted?(record, layer, backend)
        record, strips = slide(record, layer, backend, scroll)
      end
      damage = if record.nil? || !record_trusted?(record, layer, backend)
                 [whole]
               else
                 damage_between(record, entries, extent).concat(strips)
               end
      layer.needs_clear = false # whole-layer damage is what a requested clear means here
      merged = merge_damage(damage, whole)
      Measuring.only do # what only a measuring build reads: the scorecard's damage plant, a spec's whole repaints
        if merged.size == 1 && merged[0] == whole
          LayerRenderer::Counters.whole_damage_passes &+= 1
        else
          LayerRenderer::Counters.layer_turns_not_whole &+= 1
        end
      end
      merged.each do |rect|
        backend.clear_region(rect, layer.background_color)
        paint_damage(entries, rect, layer, backend)
      end
      layer.damage_record = Layer::DamageRecord.new(backend, layer.background_color, extent, entries, places, scroll)
      if record # its containers are free now: the next pass fills them
        layer.spare_damage_entries = record.entries
        layer.spare_damage_places = record.places
      else
        layer.spare_damage_entries = [] of Layer::DamageEntry
        layer.spare_damage_places = {} of UInt64 => Int32
      end
      backend.display
      {% if flag?(:cache_validation) %}
        if CacheValidation.enabled?(:immediate_mode)
          validate_immediate_mode(layer, backend, origin.x, origin.y)
        end
      {% end %}
      layer.clear_render_state
    end

    {% if flag?(:verify_bounds) %}
      # Whether a widget of `seen` stands elsewhere, is resized or is new against the walk before on `layer`; the walk
      # is remembered for the next pass (by identity: bounds only, no widget is kept)
      private def laid_out_anew?(layer : Layer, seen : Array(Widget)) : Bool
        before = layer.walked_bounds
        now = Hash(UInt64, Rect).new(initial_capacity: seen.size)
        seen.each { |widget| now[widget.object_id] = widget.bounds }
        layer.walked_bounds = now
        now.any? { |id, bounds| before[id]? != bounds }
      end
    {% end %}

    # Whether the buffer is what `record` describes: the same surface and background, and no clear requested
    private def record_trusted?(record : Layer::DamageRecord, layer : Layer, backend : RenderBackend) : Bool
      record.backend.same?(backend) && record.background == layer.background_color && !layer.needs_clear
    end

    # What a pass paints into, and the record it diffs against: {whole, shift, record, strips}. On most layers the
    # buffer is the layer (whole), its pixels the layer's (shift 0), the record as it is, no strips. A viewport_cache
    # layer's buffer is bigger than its viewport and holds content space from buffer_origin on: whole is the buffer,
    # and shift is buffer_origin as whole pixels, subtracted from each span AFTER paint_span (as the foreground pass
    # and the validator do - folded into the float origin it would round differently). Its origin is settled here,
    # before the walk: a buffer the record does not describe gets a fresh origin and is whole damage;
    # a viewport that left the buffer RECENTERS it - by a move of at least the buffer nothing survives (no record:
    # whole damage), else the buffer's pixels MOVE (copy_within) by the origin's change, the record moves with them,
    # and the strips the move uncovered are damage. A line resize's shift (Layer#resize_shift, a grid's) is consumed
    # here on every exit: on a trusted record with neither a reset nor a recenter this frame it MOVES the buffer past
    # the line (resize_move); otherwise it is dropped and the diff repaints the cells that moved.
    private def damage_buffer(layer : Layer, backend : RenderBackend,
                              record : Layer::DamageRecord?) : {Rect, {Int32, Int32}, Layer::DamageRecord?, Array(Rect)}
      resize = layer.resize_shift
      layer.resize_shift = nil
      unless layer.viewport_cache
        extent = layer.size
        return {Rect.new(0.0, 0.0, extent.width, extent.height), {0, 0}, record, NO_RECTS}
      end
      width, height = backend.width, backend.height
      whole = Rect.new(0.0, 0.0, width.to_f64, height.to_f64)
      strips = NO_RECTS
      if record.nil? || !record_trusted?(record, layer, backend)
        layer.recenter_origin!(width, height)
      elsif !layer.viewport_fits_buffer?(width, height)
        was = layer.buffer_origin
        now = layer.recenter_origin!(width, height)
        dx = PixelSnap.whole(was.x - now.x, "recenter dx") # buffer origins are whole (recenter_origin!)
        dy = PixelSnap.whole(was.y - now.y, "recenter dy")
        if dx.abs >= width || dy.abs >= height
          LayerRenderer::FrameCounters.frame_full_recenter_count &+= 1
          record = nil
        else
          LayerRenderer::FrameCounters.frame_blit_shift_count &+= 1
          backend.copy_within(whole, dx, dy)
          record = translate_record(record, dx, dy, whole) { true }
          strips = cut_away(whole, Rect.new(dx.to_f64, dy.to_f64, whole.width, whole.height))
        end
      elsif resize
        strips = resize_move(record, backend, resize, PixelSnap.whole(layer.buffer_origin.x, "buffer_origin.x"),
          PixelSnap.whole(layer.buffer_origin.y, "buffer_origin.y"), whole)
      end
      origin = layer.buffer_origin
      {whole, {PixelSnap.whole(origin.x, "buffer_origin.x"), PixelSnap.whole(origin.y, "buffer_origin.y")}, record, strips}
    end

    # A line resize on a trusted buffer: the part of the buffer past the line's OLD trailing edge moves by the delta
    # (copy_within), the record's entries that start there move with it (translate_record, restricted to them), and
    # the line (across the buffer, to the farther of its two trailing edges) and the strip the move uncovered are
    # damage - one rect each, which the line's per-cell diff rects merge into. Returns them; none when nothing past
    # the line is in the buffer (the diff repaints the line).
    private def resize_move(record : Layer::DamageRecord, backend : RenderBackend, shift : ResizeShift,
                            ox : Int32, oy : Int32, whole : Rect) : Array(Rect)
      horizontal = shift.axis.horizontal?
      delta = shift.delta_px
      extent = horizontal ? backend.width : backend.height
      origin = horizontal ? ox : oy
      line = shift.boundary_local_px - origin - delta # the old trailing edge, in the buffer
      return NO_RECTS if delta == 0 || line >= extent
      from = Math.max(line, 0) # what the buffer holds past the line (an entry past it may start left of the buffer)
      lead = shift.line_px - origin
      reach = Math.max(line, line + delta) - lead # the line, to the farther trailing edge
      block = horizontal ? Rect.new(from.to_f64, 0.0, (extent - from).to_f64, whole.height) : Rect.new(0.0, from.to_f64, whole.width, (extent - from).to_f64)
      dx, dy = horizontal ? {delta, 0} : {0, delta}
      backend.copy_within(block, dx, dy)
      translate_record(record, dx, dy, whole) { |entry| (horizontal ? entry.span.x : entry.span.y) >= line }
      moved = Rect.new(block.x + dx, block.y + dy, block.width, block.height)
      resized = horizontal ? Rect.new(lead.to_f64, 0.0, reach.to_f64, whole.height) : Rect.new(0.0, lead.to_f64, whole.width, reach.to_f64)
      cut_away(block, moved).push(resized).compact_map { |rect| overlap(rect, whole) }
    end

    NO_RECTS = [] of Rect # no strips: shared, never mutated

    # The SLIDE of a layer whose widgets are painted at a scroll (a grid's sticky band - Widget#painted_scroll_for):
    # on a trusted record painted at another scroll, the buffer's pixels move by the change - the difference of the
    # two painted scrolls, whole pixels like every span placed at them, so a widget that only rode the scroll lands
    # on its entry - over ONE rect, the layer covered to whole pixels (a fractional band's partial far column moves,
    # and its strip is repainted, like the rest). The record moves with the pixels (translate_record); the strips the
    # move uncovered are damage, and the diff finds whatever did more than ride (entered, left, resized, clamped). A
    # slide of at least the layer keeps nothing: no record, whole damage. Never on a viewport_cache layer (its
    # recenter moves its buffer, damage_buffer), so the two moves cannot stack. {record, strips}
    private def slide(record : Layer::DamageRecord, layer : Layer, backend : RenderBackend,
                      scroll : {Int32, Int32}) : {Layer::DamageRecord?, Array(Rect)}
      assert(!layer.viewport_cache, "viewport_cache layer #{layer.id} slides - its recenter moves its buffer")
      dx = record.scroll[0] - scroll[0] # the widgets move against the scroll
      dy = record.scroll[1] - scroll[1]
      band = Rect.new(0.0, 0.0, PixelSnap.cover(layer.size.width).to_f64, PixelSnap.cover(layer.size.height).to_f64)
      return {nil, NO_RECTS} if dx.abs >= band.width || dy.abs >= band.height
      backend.copy_within(band, dx, dy)
      {translate_record(record, dx, dy, band) { true }, cut_away(band, Rect.new(dx.to_f64, dy.to_f64, band.width, band.height))}
    end

    # `record` after its buffer's pixels moved by (dx, dy): every span and shown rect moved with them, each shown cut
    # to the buffer (what moved past its edge is gone) - of the entries the block picks: all of them on a recenter,
    # those past the line on a resize. In place - the record's containers are the next pass's spare ones, which so
    # take the moved entries.
    private def translate_record(record : Layer::DamageRecord, dx : Int32, dy : Int32, whole : Rect,
                                 & : Layer::DamageEntry -> Bool) : Layer::DamageRecord
      record.entries.map! do |entry|
        next entry unless yield entry
        shown = Rect.new(entry.shown.x + dx, entry.shown.y + dy, entry.shown.width, entry.shown.height)
        entry.copy_with(span: Rect.new(entry.span.x + dx, entry.span.y + dy, entry.span.width, entry.span.height),
          shown: overlap(shown, whole) || Rect.new(shown.x, shown.y, 0.0, 0.0))
      end
      record
    end

    # Every painting widget the layer holds now (own primitives, or a foreground) that shows, parent-first, each with its
    # place in the layer's tree, so a rebuild's new instance meets the one it replaced. One walk with the render walk's
    # gate and stops; below the top-level widgets, each window rect and the clip its ancestors give (Widget#clip_in)
    # are carried down, not walked up for.
    private def record_damage_entries(layer : Layer, origin : Rect, shift : {Int32, Int32}, whole : Rect,
                                      entries : Array(Layer::DamageEntry), places : Hash(UInt64, Int32),
                                      visited : Array(Widget)?) : Nil
      layer.widgets.each_with_index do |top, i|
        up = top.parent
        up_abs = up.try(&.absolute_bounds) || Rect.zero
        # the owner's own clip is the compositor's (Widget#layer_clip): under it, a widget may use the whole buffer -
        # and so may the owner itself where it paints on its own layer (a Popup, MenuBar, StatusBar lists itself)
        owner = layer.owner_widget
        given = up && !up.same?(owner) && !top.same?(owner) ? up.clip_in(top, up_abs) : nil
        key = owner ? owner.damage_key(top, i) : (i + 1).to_u64 # the pairing key: the owner's (Widget#damage_key)
        LayerRenderer.damage_key_probe.try(&.call(layer, top, key)) # instrumentation: which key each top-level widget got
        collect_damage_entries(top, key, given, up_abs.position, whole, origin, shift, layer, entries, places,
          visited)
      end
    end

    # `given`: the rect its parent shows it within (the parent's clip_in - nil: no limit, or the parent is the owner);
    # `around`: where the parent is shown
    private def collect_damage_entries(widget : Widget, place : UInt64, given : Rect?, parent_abs : Vec2, around : Rect,
                                       origin : Rect, shift : {Int32, Int32}, layer : Layer,
                                       entries : Array(Layer::DamageEntry), places : Hash(UInt64, Int32),
                                       visited : Array(Widget)?) : Nil
      LayerRenderer::FrameCounters.frame_damage_diff_visits &+= 1
      return if stands_on_foreign_layer?(widget, layer) || widget.skip_render?
      abs = Rect.new(widget.bounds.position + parent_abs, widget.bounds.size)
      # The ABSOLUTE gate (GRACEFUL_DEGRADATION), per widget: one that cannot be
      # painted is skipped and reported, and its descendants each judged in turn; a run ends where a widget is
      # paintable again. A skipped widget is no sibling the overlap check compares (a rect it cannot paint
      # overlaps nothing).
      unless widget_paintable?(widget, abs, "damage walk")
        judge_damage_subtree(widget, abs, layer)
        return
      end
      visited.try(&.<< widget)
      clip = around
      if given
        clip = overlap(damage_span(given, origin, shift, layer), around) || return # nothing of it, or below it, shows
      end
      at = nil
      if (span = damage_span(abs, origin, shift, layer)) && (shown = overlap(span, clip))
        primitives = widget.get_primitives(widget.bounds)
        # asked once (has_foreground? builds it too); none shares Widget::NO_PRIMITIVES, never mutated
        foreground = widget.foreground_primitives
        unless primitives.empty? && foreground.empty?
          at = entries.size
          places[place] = at
          entries << Layer::DamageEntry.new(widget, span, shown, widget.primitives_version, primitives, foreground, at, place)
        end
      end
      unless (own = widget.layer) && !own.same?(layer) # painted here, its children on a layer of its own
        widget.children.each_with_index do |child, i|
          next if child.layer
          collect_damage_entries(child, place &* 0x100000001b3_u64 &+ (i + 1), widget.clip_in(child, abs), abs.position,
            clip, origin, shift, layer, entries, places, visited)
        end
      end
      entries[at] = entries[at].copy_with(last: entries.size - 1) if at
    end

    # The descendants of a widget that cannot be painted, each judged (and reported) by the same gate - none of them
    # paints: they show inside it
    private def judge_damage_subtree(widget : Widget, abs : Rect, layer : Layer) : Nil
      return if (own = widget.layer) && !own.same?(layer)
      widget.children.each do |child|
        next if child.layer || stands_on_foreign_layer?(child, layer) || child.skip_render?
        child_abs = Rect.new(child.bounds.position + abs.position, child.bounds.size)
        widget_paintable?(child, child_abs, "damage walk")
        judge_damage_subtree(child, child_abs, layer)
      end
    end

    # A widget's span in its buffer's pixels (paint_span, the render's own geometry, minus the buffer's whole-pixel
    # `shift` - damage_buffer's), nil where it paints nothing
    private def damage_span(abs : Rect, origin : Rect, shift : {Int32, Int32}, layer : Layer) : Rect?
      return nil unless abs.paintable?
      x, w = paint_span(layer, origin.x, abs.x, abs.width.clamp(0.0, MAX_WIDGET_SPAN))
      y, h = paint_span(layer, origin.y, abs.y, abs.height.clamp(0.0, MAX_WIDGET_SPAN))
      return nil if w <= 0 || h <= 0
      Rect.new((x - shift[0]).to_f64, (y - shift[1]).to_f64, w.to_f64, h.to_f64)
    end

    # Where what the buffer holds (the record) and what the widgets draw now differ: a widget that moved or resized
    # (both shown rects), shows another part of itself (the parts the two shown rects do not share - unless its output
    # changed too: both), appeared (what it shows) or left (what it showed), one whose
    # output changed - another foreground (draw_foreground is not cached, so no version follows it), other primitives
    # (output_changed?: judged by what it draws, the same instance and a rebuild's new one alike), or a CachePolicy::Never
    # widget, whose output no version follows - and the strips a grow exposed. A pairing by place is only a pairing: an entry that
    # meets no equal one damages its rect, and each old entry pairs once or counts as left, so a place hash that
    # collides, or a mismatched pair, costs a repaint, never a stale pixel.
    private def damage_between(record : Layer::DamageRecord, entries : Array(Layer::DamageEntry),
                               extent : Size) : Array(Rect)
      damage = [] of Rect
      paired = Array(Bool).new(record.entries.size, false)
      entries.each do |entry|
        b = record.places[entry.place]?
        if b.nil? || paired[b]
          damage << entry.shown
          next
        end
        paired[b] = true
        before = record.entries[b]
        if before.span != entry.span
          damage << before.shown << entry.shown
        elsif entry.widget.cache_policy == CachePolicy::Never || output_changed?(before, entry)
          damage << entry.shown
          damage << before.shown unless before.shown == entry.shown
        elsif before.shown != entry.shown
          # the same output on the same span, shown in another part: what both show is right already - only the
          # parts that differ are damage (a recenter's moved widget at the buffer's edge: the part the move uncovered)
          damage.concat(cut_away(entry.shown, before.shown)).concat(cut_away(before.shown, entry.shown))
        end
      end
      record.entries.each_with_index { |before, b| damage << before.shown unless paired[b] }
      if extent.width > record.extent.width
        damage << Rect.new(record.extent.width, 0.0, extent.width - record.extent.width, extent.height)
      end
      if extent.height > record.extent.height
        damage << Rect.new(0.0, record.extent.height, extent.width, extent.height - record.extent.height)
      end
      damage
    end

    # Whether a paired widget draws something else now, judged by WHAT IT DRAWS (its primitives and foreground, by
    # value): the same instance or a rebuild's new one alike - a version that moved says only that it may (a carried
    # widget re-bound to a new owner re-derives the same primitives). The same instance at the same version drew
    # nothing new: no compare. A moved version over the very same array (mutated in place) counts as changed - it
    # costs a repaint, never a stale pixel. Sound because a primitive's pixels are a function of its value and the
    # backend (RENDERING_LAWS): a backend-state change drops the record instead.
    private def output_changed?(before : Layer::DamageEntry, entry : Layer::DamageEntry) : Bool
      return true if before.foreground != entry.foreground
      same = before.widget.same?(entry.widget)
      return false if same && before.version == entry.version
      return true if before.primitives.same?(entry.primitives)
      before.primitives != entry.primitives
    end

    # Disjoint rects covering the damage: two merged where their bounding rect is no larger than both, the rest cut
    # free of each other (an L of strips stays two pieces, and a widget under both is painted once in each);
    # past DAMAGE_RECTS_MAX, or once they cover half the layer, their bounding rect
    private def merge_damage(damage : Array(Rect), whole : Rect) : Array(Rect)
      merged = cut_damage(damage, whole)
      merged = [merged.reduce { |a, b| a.union(b) }] if damage_collapses?(merged, whole)
      merged
    end

    # past DAMAGE_RECTS_MAX pieces, or once they cover half the layer
    private def damage_collapses?(merged : Array(Rect), whole : Rect) : Bool
      merged.size > DAMAGE_RECTS_MAX || merged.sum { |r| area(r) } * 2 > area(whole)
    end

    private def cut_damage(damage : Array(Rect), whole : Rect) : Array(Rect)
      joined = [] of Rect
      damage.each do |rect|
        next unless r = overlap(rect, whole)
        while (i = joined.index { |m| area(m.union(r)) <= area(m) + area(r) })
          r = r.union(joined.delete_at(i))
        end
        joined << r
      end
      merged = [] of Rect
      joined.each do |r|
        pieces = [r]
        merged.each { |m| pieces = pieces.flat_map { |piece| cut_away(piece, m) } }
        merged.concat(pieces)
      end
      merged
    end

    # Repaint `rect` from the record, parent-first: each entry meeting it draws its primitives within the part it
    # shows, and its foreground once its descendants' entries (up to `last`) have drawn. A rect test per entry; only
    # what meets the rect is drawn (frame_damage_paint_visits).
    private def paint_damage(entries : Array(Layer::DamageEntry), rect : Rect, layer : Layer,
                             backend : RenderBackend) : Nil
      open = [] of {Int32, Bool} # entries whose foreground is still to come, innermost last; whether each drew here
      entries.each_with_index do |entry, i|
        while (top = open.last?) && entries[top[0]].last < i
          close_damage_entry(entries[top[0]], rect, layer, backend)
          open.pop
        end
        drew = false
        if part = overlap(entry.shown, rect)
          LayerRenderer::FrameCounters.frame_damage_paint_visits &+= 1
          unless entry.primitives.empty?
            draw_damage_primitives(entry.primitives, entry, part, layer, backend)
            LayerRenderer::FrameCounters.frame_widget_count &+= 1
            LayerRenderer.painted_widgets << entry.widget
            record_widget_disposition(entry.widget, :rendered)
            {% if flag?(:cache_validation) %} LayerRenderer::Counters.cv_repaint_exposures &+= 1 if open.any?(&.[1]) {% end %}
            drew = true
          end
        end
        open << {i, drew}
      end
      open.reverse_each { |(i, _)| close_damage_entry(entries[i], rect, layer, backend) }
    end

    private def close_damage_entry(entry : Layer::DamageEntry, rect : Rect, layer : Layer, backend : RenderBackend) : Nil
      return if entry.foreground.empty?
      part = overlap(entry.shown, rect) || return
      draw_damage_primitives(entry.foreground, entry, part, layer, backend)
    end

    private def draw_damage_primitives(primitives : Array(DrawPrimitive), entry : Layer::DamageEntry, part : Rect,
                                       layer : Layer, backend : RenderBackend) : Nil
      span = entry.span
      scaled = DrawPrimitive.scaled_primitives(primitives, layer.render_scale, span.width.to_i, span.height.to_i)
      backend.push_clip(part)
      backend.execute_primitives(scaled, span.x, span.y)
      backend.pop_clip
    end

    # What of `a` lies outside `b`: up to four bands (above, below, then left and right of b within a's rows)
    private def cut_away(a : Rect, b : Rect) : Array(Rect)
      return [a] unless o = overlap(a, b)
      [Rect.new(a.x, a.y, a.width, o.y - a.y),
       Rect.new(a.x, o.bottom, a.width, a.bottom - o.bottom),
       Rect.new(a.x, o.y, o.x - a.x, o.height),
       Rect.new(o.right, o.y, a.right - o.right, o.height)].select { |r| r.width > 0 && r.height > 0 }
    end

    private def area(r : Rect) : Float64
      r.width * r.height
    end

    # The part two rects share, nil when it has no area
    private def overlap(a : Rect?, b : Rect) : Rect?
      return nil unless a && (r = a.intersection(b))
      r if r.width > 0 && r.height > 0
    end

    # Validate sibling bounds don't overlap (invariant check)
    # INVARIANT (siblings no-overlap): Sibling widgets (same parent) must not have overlapping bounds - a layout
    # defect whatever the render model: siblings paint in order, so an overlap shows whichever painted last
    #
    # IMPORTANT: Touching is allowed! Graphics use half-open intervals [left, right):
    #   Widget A at x=100, width=51 fills pixels [100, 151) = {100, 101, ..., 150}
    #   Widget B at x=151, width=51 fills pixels [151, 202) = {151, 152, ..., 201}
    #   No shared pixels! (see fill_rect implementation: uses (x1...x2) exclusive range)
    #
    # OPTIMIZATION: VStack/HStack are ordered containers - only adjacent siblings can overlap.
    # For these, we use O(n) instead of O(n²).
    private def validate_sibling_bounds(widgets : Array(Widget))
      each_overlapping_sibling_pair(widgets) do |message|
        assert(false, message)
      end
    end

    # The same walk, reported instead of raised — see the -Dverify_bounds call site in render_layer.
    # A retro-fitted invariant gets a triage period before it is allowed to abort a run.
    # The counter is the assertion mechanism; the printing is capped so one bad layout in a big
    # non-stack parent cannot bury the run in O(n²) lines.
    WARN_OVERLAP_PRINT_CAP = 20

    private def warn_sibling_overlaps(widgets : Array(Widget))
      printed = 0
      each_overlapping_sibling_pair(widgets) do |message|
        Widget::Counters.sibling_overlap_warnings &+= 1
        printed += 1
        if printed <= WARN_OVERLAP_PRINT_CAP
          STDERR.puts "WARNING #{message}"
        elsif printed == WARN_OVERLAP_PRINT_CAP + 1
          STDERR.puts "WARNING (siblings no-overlap): …further overlaps this render suppressed " \
                      "(see Widget::Counters.sibling_overlap_warnings for the total)"
        end
      end
    end

    # Yield a describing message for each overlapping sibling pair among `widgets`.
    # OPTIMIZATION: VStack/HStack are ordered containers - only adjacent siblings can overlap.
    # For these, we use O(n) instead of O(n²).
    private def each_overlapping_sibling_pair(widgets : Array(Widget), &block : String ->)
      # Group widgets by parent
      widgets_by_parent = {} of Widget? => Array(Widget)
      widgets.each do |widget|
        parent = widget.parent
        widgets_by_parent[parent] ||= [] of Widget
        widgets_by_parent[parent] << widget
      end

      # Check each group of siblings for overlaps
      widgets_by_parent.each do |parent, siblings|
        next if siblings.size < 2 # Need at least 2 siblings to overlap

        # absolute_bounds is an UNCACHED walk up the parent chain, so resolve it ONCE per widget:
        # the general branch below is O(n²) in pairs, and every VirtualMatrix cell shares one
        # (non-stack) parent — paying the walk per pair would be n² chain walks per checked render.
        abs = {} of Widget => Rect
        siblings.each { |w| abs[w] = w.absolute_bounds }

        if parent.is_a?(VStack) || parent.is_a?(HStack)
          # O(n): Ordered containers - only check adjacent siblings
          siblings.each_cons(2) do |(widget_a, widget_b)|
            report_sibling_overlap(widget_a, abs[widget_a], widget_b, abs[widget_b], parent, &block)
          end
        else
          # O(n²): General case - check all pairs
          siblings.each_with_index do |widget_a, i|
            siblings[(i + 1)..-1].each do |widget_b|
              report_sibling_overlap(widget_a, abs[widget_a], widget_b, abs[widget_b], parent, &block)
            end
          end
        end
      end
    end

    # Yield a message iff two sibling widgets share interior pixels.
    private def report_sibling_overlap(widget_a : Widget, bounds_a : Rect, widget_b : Widget, bounds_b : Rect,
                                       parent : Widget?, &block : String ->)
      # Check for overlap (sharing interior pixels, not just touching)
      # Touching at boundaries is OK - we only fail if they share interior pixels
      # Use epsilon tolerance for floating point comparisons (scrollbar drag can cause tiny FP errors)
      epsilon = 0.01
      overlaps = bounds_a.right - bounds_b.left > epsilon &&
                 bounds_b.right - bounds_a.left > epsilon &&
                 bounds_a.bottom - bounds_b.top > epsilon &&
                 bounds_b.bottom - bounds_a.top > epsilon
      return unless overlaps

      block.call(
        "(siblings no-overlap): #{widget_a.class.name.split("::").last}##{widget_a.path_id} at #{bounds_a} overlaps " +
        "#{widget_b.class.name.split("::").last}##{widget_b.path_id} at #{bounds_b} " +
        "(parent: #{parent ? parent.class.name.split("::").last + "#" + parent.path_id : "nil"})")
    end

    # Origin computation moved to `Layer#compute_buffer_origin` — the sole writer, always-whole +
    # always-fitting, with the quantization grid preserved. See src/core/layer.cr.
  end
end
