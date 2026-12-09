require "../core/widget"
require "../core/types"
require "../input/double_click"
require "../core/diagnostics"
require "../core/layer"
require "../core/layer_owner"
require "../dsl/primitive_builder"
require "./virtual_matrix/sticky_math"
require "./virtual_matrix/cursor_overlay"
require "./virtual_matrix/ruler_widget"
require "./virtual_matrix/sticky_reposition"
require "./virtual_matrix/cursor"
require "./virtual_matrix/event_handlers"
require "./virtual_matrix/adapter"

module CrymbleUI
  # VirtualMatrix: A high-performance grid widget.
  #
  # Features:
  # - Virtual rendering (only visible cells exist as widgets)
  # - Adapter-based scroll_order for sticky behavior (headers are data cells styled via cell_paint)
  # - Compound/merged cells
  # - Cross-highlight cursor
  #
  # Architecture: Single content layer + ScrollView for scrollbars
  # - Content layer with viewport_cache for efficient scrolling
  # - ScrollView provides scrollbar chrome
  # - Sticky behavior via adapter's get_scrollorder
  #
  # KEY DESIGN INVARIANT: layout is expensive, render is cheap.
  # After initial layout, VirtualMatrix's size/position is constant. Scrolling and
  # cursor movement only change WHICH cells are visible — they must NEVER trigger
  # mark_needs_layout, nor lay the matrix out. The scroll is the chrome ScrollView's offset (one value) and a
  # COMPOSITING input: no layout reads it. Its viewport serves it (apply_scroll: the composite, the axis Sources,
  # which cells exist) - its own writers at once, a write of the view's (a thumb drag) in pre_render_flush, once a
  # frame - and records what it shows (@shown_scroll), which is what a layout lays the cells out at.
  #
  # Drag data for cell drag-and-drop within VirtualMatrix
  class CellDragData < DragData
    getter row : Int32
    getter col : Int32
    getter display : String
    # The grid this cell was dragged from, as reconcile identifies it: per ancestor its id, else its index
    # and class among its siblings - so the grid a rebuild puts in its place has the same path.
    getter source_path : String
    # The source grid's OWNER, if the host tagged it (drag_owner_key): grids with one key are one owner's,
    # and a drop on another owner's grid goes to that grid's cross_drop_handler. nil: untagged.
    getter owner_key : String?

    def initialize(@row : Int32, @col : Int32, @display : String, *, @source_path : String, @owner_key : String? = nil)
    end

    def data_type : String
      "matrix_cell"
    end

    def display_text : String?
      @display
    end
  end

  class VirtualMatrix < Widget
    include LayerOwner
    include PrimitiveBuilder
    include Draggable
    include DropTarget

    # Cell drag state - the drag overlay's inputs, each a tracked Source (its decals follow them; nothing marks it).
    # Explicit Sources, not reactive_property: the custom setter below (the host's - it also ends the provisional
    # state and the press) must replace the generated one, and Crystal keeps the macro's `value : T?` setter over it
    # wherever the macro call stands (measured, the call placed before the setter too). The grid's own writes go
    # through the Sources' set.
    @drag_source_cell = Source(Tuple(Int32, Int32)?).new(nil)

    def drag_source_cell : Tuple(Int32, Int32)?
      @drag_source_cell.get
    end

    # An EXTERNAL assignment (an app-level cut highlight) is a committed source:
    # it paints its decal immediately. Only the internal mouse-down candidate
    # (set on the ivar directly, then flagged provisional) is withheld until a
    # drag actually starts — see drag_source_provisional? and on_mouse_down.
    # It is also the host's word over a press in progress on THIS instance: whatever the press found no
    # longer comes back when it ends (a host re-arming from on_cell_drop_handler, or on_cell_activate,
    # keeps its value); a drag that press becomes carries this cell - unless a rebuild already took the
    # pressed one as the gesture's payload - and this grid takes the gesture over (on_drag_start). Set by
    # a BUILD, on a grid replacing the pressed one, it is what that gesture's end puts back.
    def drag_source_cell=(value : Tuple(Int32, Int32)?)
      @drag_source_cell.set(value)
      @drag_source_provisional.set(false)
      @press_in_progress = false
    end

    # True while drag_source_cell is only the mouse-down candidate DragManager
    # reads to build the ghost — no drag has crossed the threshold yet, so the
    # source decal must stay hidden (prevents the salmon flash on a plain click). Tracked (the drag overlay reads it).
    @drag_source_provisional = Source(Bool).new(false)

    def drag_source_provisional? : Bool
      @drag_source_provisional.get
    end

    # The committed source a press found (a host's cut, or none), put back by whatever of that press
    # does not end in a drop - see end_press. Plain ivars, never carried by a rebuild: a grid built after
    # the press learns of a drag it becomes the source of through on_drag_start, and takes it over there.
    @source_before_press : Tuple(Int32, Int32)? = nil
    @press_in_progress : Bool = false

    # Callback after cell drop completes (for app-level updates like a data refresh + rebuild)
    property on_cell_drop_handler : Proc(Nil)? = nil

    # The owner this matrix belongs to, if the host says: stamped into the drag data (get_drag_data).
    # Grids with one key are one owner's - a cell moves between them natively; untagged, a grid owns only
    # its own cells (see own_payload?).
    property drag_owner_key : String? = nil

    # Handler for another OWNER's cell (a tagged payload whose key is not this matrix's): such a drop is
    # delegated here with (data, target_row, target_col) instead of a native cell_move. Without it that
    # cell is refused, as is an untagged cell from another grid - it has no owner to route to.
    property cross_drop_handler : Proc(CellDragData, Int32, Int32, Nil)? = nil

    # App-level cell activation callback. Invoked before default handling on:
    #   - double-click (before proxy.on_mouse_up forward)
    #   - Enter/Space key (before proxy.on_key_down forward)
    #   - first typed character (before proxy.on_text_input forward)
    # Return true to indicate the activation was handled — skips the default
    # proxy forwarding. Return false / leave unset to get default behavior.
    # Typical use: drill-down on aggregate cells.
    property on_cell_activate : Proc(Tuple(Int32, Int32), Bool)? = nil

    # The cell a drag over this grid names as its drop target (the target decal), nil outside a drag-over. Tracked
    # (the drag overlay reads it); read-only here, written by the drag-over handlers.
    @drag_target_cell = Source(Tuple(Int32, Int32)?).new(nil)

    def drag_target_cell : Tuple(Int32, Int32)?
      @drag_target_cell.get
    end

    # Grid dimensions: the line counts, as Sources of their value. A size query reading one (a floor reads whether a
    # line exists) is its reader, as a reactive getter's is - so a reload that keeps the counts tells no layout (the
    # axis revision, row_dims_rev / col_dims_rev, moves with every change of an axis's lines: its readers are the
    # ones that draw every line). Read inside the matrix by value (`@rows.get`): a flush that moves its lines lays it
    # out itself (lay_out_moved_lines).
    @rows : Source(Int32)
    @cols : Source(Int32)

    def rows : Int32
      Widget.reading.try(&.note_read(@rows))
      @rows.get
    end

    def cols : Int32
      Widget.reading.try(&.note_read(@cols))
      @cols.get
    end

    # Optional adapter for data binding
    getter adapter : Widgets::VirtualMatrix::MatrixAdapter?

    # Push-based invalidation: pending state (flushed in pre_render_flush)
    @pending_cell_invalidations : Set(Tuple(Int32, Int32)) = Set(Tuple(Int32, Int32)).new
    @pending_invalidate_all : Bool = false

    # Cell sizing (in frame_height multiples)
    GRID_SPACING_BASE = 3.0 # Pixels between grid cells at zoom 1.0 (balances readability vs density)
    # Backward-compat aliases (canonical location: MatrixAdapter)
    DEFAULT_COLUMN_WIDTH = Widgets::VirtualMatrix::MatrixAdapter::DEFAULT_COLUMN_WIDTH
    DEFAULT_ROW_HEIGHT   = Widgets::VirtualMatrix::MatrixAdapter::DEFAULT_ROW_HEIGHT
    OFFSCREEN_PARK       = -1000.0 # Parking position for invisible cells (far off-screen to avoid rendering)

    # The ruler labels' font scale. Named because three places need to agree on it: the two
    # draw_text calls in the ruler widget, and auto-size's column floor — a column that shrinks
    # past its own label leaves the user no signal, since the ruler strip paints no cut marker.
    RULER_LABEL_FONT_SCALE = -2

    # May the user drag column/row borders? A consumer that sizes lines to their content
    # (auto_size) turns this off: a drag there would simply be overwritten by the next
    # re-measure, so offering it is a lie. Gated at `detect_resize_edge`, the single choke point
    # for both the gesture and the resize cursor — the same shape as WindowPanel#resizable.
    # A plain property, deliberately not reconciled: the consumer sets it each build alongside
    # auto_size.
    property interactive_resize : Bool = true

    # Interactive resize constants
    RESIZE_TOLERANCE_BASE = 4.0  # pixels from border to trigger resize (at zoom 1.0)
    MIN_COL_WIDTH    = 0.5  # minimum column width in frame_height units
    MIN_ROW_HEIGHT   = 0.5  # minimum row height in frame_height units

    private def resize_tolerance : Float64
      RESIZE_TOLERANCE_BASE * FontSizing.zoom_factor
    end

    enum ResizeAxis
      None
      Col
      Row
    end

    # Frame height for pixel conversion: one "frame height unit" = 20 physical pixels at zoom 1.0.
    # All cell dimensions (col_width, row_height) are specified in frame_height multiples.
    FRAME_HEIGHT_BASE = 20.0

    # Viewport cache buffer (pixels beyond viewport kept pre-rendered for smooth scrolling)
    CACHE_EXTENT = 100.0
    # Cell creation buffer: cells are created when within this distance of the viewport.
    # Must be >= CACHE_EXTENT so cells cover the entire viewport_cache buffer.
    # = CACHE_EXTENT(100) + safety_margin(50) for sub-pixel rounding headroom.
    CREATION_BUFFER = 150.0
    # Cell destruction buffer: cells are destroyed when outside this distance.
    # Larger than CREATION_BUFFER to provide hysteresis (avoids create/destroy thrashing
    # when scrolling back and forth near the viewport edge).
    DESTRUCTION_BUFFER = 200.0

    # Local z of the matrix's own layers - the order they composite in (Layer.composite_order). What is
    # painted into the content layer (the cells' own layers, then the chrome ScrollView's sticky bands and
    # scrollbars - composite_rank) composites right after it, under the cursor band and the drag decal.
    CONTENT_LAYER_Z  = 1 # Main cell content layer
    CURSOR_OVERLAY_Z = 2 # Cursor highlight layer
    DRAG_OVERLAY_Z   = 3 # Cell drag source/target decals (above the cursor band; Normal blend)
    # See-through for the drag decal. Applied as LAYER opacity over an opaque salmon
    # fill (not fill alpha) so the RT stays opaque — a semi-transparent fill would be
    # premultiplied over the transparent-black RT and composite to an invisible tint.
    DRAG_OVERLAY_OPACITY = 0.5

    # Zoom tracking for change detection in perform_layout
    @last_zoom_factor : Float64 = 1.0

    # One default line's extent - a default row's box height, a default column's box width, placed as cells are
    # (the pitch truncated, less the gutter): the part of a region its content never leaves for the band
    # (PrimitiveBuilder#centred_in's `hold`).
    def line_extent : Float64
      placed_box(DEFAULT_ROW_HEIGHT)
    end

    def column_extent : Float64
      placed_box(DEFAULT_COLUMN_WIDTH)
    end

    private def placed_box(units : Float64) : Float64
      (pitch_pixels(units).to_i32 - grid_spacing).to_f64 # placed as placed_row_sizes places a line
    end

    private def frame_height : Float64
      FRAME_HEIGHT_BASE * FontSizing.zoom_factor
    end

    # Inter-cell gap in device pixels. Public (like the sibling ruler_*/sticky_* geometry
    # helpers) because the cursor overlay must subtract it to size the cell-flash to the
    # cell — cells are laid out at pitch MINUS grid_spacing (update_visible_cells).
    def grid_spacing : Int32
      (GRID_SPACING_BASE * FontSizing.zoom_factor).round.to_i32
    end

    # Layers: carried across DSL rebuilds by the own-layer rule (a Layer ivar this matrix owns goes to its successor)
    property content_layer : Layer?
    property cursor_overlay_layer : Layer?
    property drag_overlay_layer : Layer?
    # The overlay WIDGETS (not layers) are reconciled state - OBJECT REFS, plain ivars (no Source-backing, no read sweep)
    reconcile_property cursor_overlay_widget : CursorOverlayWidget?
    reconcile_property drag_overlay_widget : DragOverlayWidget?

    # Ruler widgets (rendered on sticky layers for column/row labels + resize handles)
    getter col_ruler_widget : ColumnRulerWidget? = nil
    getter row_ruler_widget : RowRulerWidget? = nil
    getter corner_ruler_widget : CornerRulerWidget? = nil
    getter corner_row_strip_widget : CornerRowStripWidget? = nil

    # Ruler visibility (default on)
    reactive_property show_rulers : Bool = true

    # ScrollView for scrollbar chrome (overlays content area)
    @content_scroll_view : ScrollView?

    # The cells detached and not yet released. Filled by detach_cell and emptied by release_detached in the same
    # update; the pairing is asserted.
    @departing = Set(Widget).new
    # Each active cell's pairing key on the content layer (damage_key): its merged region's canonical top-left
    # {row, col}, written where the cell is created and deleted where it is detached (else it pins released cells)
    @damage_keys = Hash(Widget, UInt64).new
    # Instrumentation: highlight digests computed (poll_overlay_inputs, only while the adapter has active highlights);
    # cumulative, wrapping
    class_property highlight_digests : Int64 = 0

    # The matrix's scroll IS its chrome view's offset: one Source, the view's (a rebuild carries it with the view).
    # Read by its writers and its viewport pass, never by a layout (the layout lays out at @shown_scroll).
    def scroll_offset : Vec2
      chrome_scroll_view.scroll_offset
    end

    # A scroll write, served at once (the composite, the cells) - no layout
    def scroll_offset=(value : Vec2) : Nil
      return if scroll_offset == value
      write_scroll(value)
      apply_scroll
    end

    # The scroll the viewport shows: what its cells, its composite and the rulers' axis Sources were last made for
    # (apply_scroll). Served state, not a second owner: nothing writes it but the serve, and the layout lays the cells
    # out at it - so no layout reads the scroll, and a scroll lays nothing out.
    @shown_scroll : Vec2 = Vec2.zero

    # The painted scroll per axis (painted_scroll's components) as two Sources: what the rulers read, each its own
    # axis, so a step on one axis wakes only that axis's ruler - Source#set's equality gate does it (a node derived
    # from scroll_offset would not: a dirty mark spreads without a value compare). NOT reconciled: copy_state_from
    # re-derives them from the scroll it carries; a new matrix starts at 0.0 on both, the painted scroll of its
    # Vec2.zero.
    @scroll_x = Source(Float64).new(0.0)
    @scroll_y = Source(Float64).new(0.0)

    # Monotone versions of each axis's line sizes and counts, as Sources: a ruler captures its axis's (row_dims_rev /
    # col_dims_rev), so a size change re-derives exactly the rulers whose lines moved - every change of an axis's
    # lines reaches invalidate_dimension_caches, which bumps them. Every monotone counter Source of the grid is bumped
    # one way: `set(version &+ 1)` (its value is its version; reading `version` captures nothing).
    @row_dims_rev = Source(UInt64).new(0_u64)
    @col_dims_rev = Source(UInt64).new(0_u64)

    # Tracked: what a ruler or an overlay reads to depend on its axis's lines (the value itself means nothing)
    def row_dims_rev : UInt64
      Widget.reading.try(&.note_read(@row_dims_rev))
      @row_dims_rev.get
    end

    def col_dims_rev : UInt64
      Widget.reading.try(&.note_read(@col_dims_rev))
      @col_dims_rev.get
    end

    # THE matrix's writer of its scroll: the view's offset, written as the view's own gestures write it (its composite
    # and its bar follow, no layout). An equal write is a no-op.
    private def write_scroll(value : Vec2) : Nil
      chrome_scroll_view.scroll_offset = value
    end

    # The painted scroll on one axis - tracked: a reader's node depends on that axis alone (the rulers)
    def ruler_scroll_x : Float64
      @scroll_x.get
    end

    def ruler_scroll_y : Float64
      @scroll_y.get
    end

    # A cell update a detach pass asked for (update_visible_cells), run after the pass by pre_render_flush or
    # App#finish_frame
    @pending_scroll_update : Bool = false
    # A resize move in flight (a grid whose size does not stand on its lines) defers its reflow/geometry work to
    # pre_render_flush, so a fast (~125 Hz) drag coalesces to ONE update per (~60 Hz) frame — mirrors
    # @pending_scroll_update. Set in on_mouse_move, drained in pre_render_flush; the release clears it.
    @pending_resize_update : Bool = false
    # The cursor cell, as written. `cursor_rc=` is the RAW write: no flash, no proxy (the keystroke target stays) - a
    # host or a spec that only names the cell. The placements are place_cursor (every input path) and set_cursor (the
    # host's: the flash and the proxy follow); both end in cursor_placed. No layout reads it: what it moves is served
    # by cursor_placed and painted by the overlay.
    reactive_property cursor_rc : Tuple(Int32, Int32) = {0, 0}, reconcile: true

    # The cursor cell that shows: the written one, clamped where it is read to the grid's lines now - so a host may
    # name a cell the grid gets only with its next rebuild (a field just added): it shows on the last line until then,
    # and on itself after (the rebuild carries it over: copy_state_from). A line count change moves the dimension
    # Sources, which the overlay reads beside it.
    def cursor_rc : Tuple(Int32, Int32)
      row, col = previous_def
      {row.clamp(0, {@rows.get - 1, 0}.max), col.clamp(0, {@cols.get - 1, 0}.max)}
    end

    # Public API: move cursor to a specific cell (e.g., after an external edit moved a row) - the flash restarted and
    # the proxy (the keystroke target) moved with it, as every placement does (cursor_placed).
    def set_cursor(row : Int32, col : Int32)
      old_cursor = cursor_rc
      self.cursor_rc = {row, col}
      cursor_placed(old_cursor)
    end

    # Interactive column/row resize state - the gesture's own, plain: no write of it needs a layout. A move commits the
    # sizes when the grid's size stands on them (sized_by_lines?), else they are in flight (served by the frame's
    # flush, update_visible_cells' reflow); its release commits them (commit_line_sizes), which is what the layout
    # places by.
    reconcile_property resize_axis : ResizeAxis = ResizeAxis::None
    reconcile_property resize_index : Int32 = 0
    reconcile_property resize_start_mouse : Float64 = 0.0
    reconcile_property resize_start_size : Float64 = 0.0

    # The line sizes committed, as a monotone Source: what perform_layout places the cells by (a placement input), and
    # what a shrink_to_content measure is sized by (a layout input). A host's row_height / col_width commits, a resize
    # release, a flush whose lines moved what the layout derives from them (lay_out_moved_lines), a resize move on a
    # grid whose measure reads them (sized_by_lines?); any other grid's moves do not (in flight).
    @committed_line_sizes = Source(UInt64).new(0_u64)

    private def committed_line_sizes : UInt64
      Widget.reading.try(&.note_read(@committed_line_sizes))
      @committed_line_sizes.get
    end


    # The line sizes as they are now are the ones to lay the cells out by: the matrix re-lays itself out (alone - its
    # size moves only for a measure sized to its lines)
    protected def commit_line_sizes : Nil
      @committed_line_sizes.set(@committed_line_sizes.get &+ 1)
    end

    # Whether the grid's size stands on its lines: a query of it (its measure, a min intrinsic size, its natural
    # width) read them through the commit - the read registers it as a layout reader, as any field a measure reads -
    # so committing them re-asks its size. Derived from the read, never from a mode: a grid whose queries fill its
    # place never reads them. Told by a commit, it reads them again at its next query - the layout a resize move
    # serves at once (grow_with_lines); a grid not laid out yet (a rebuild's, before its first layout) has not read
    # them, and its move stays in flight until that layout.
    private def sized_by_lines? : Bool
      @committed_line_sizes.layout_reader?(self)
    end
    # Whole pixels the resized line's leading edge has moved since the content buffer was last
    # composited. The drag setters accumulate it (telescoping per-move integer deltas → exact),
    # and update_visible_cells consumes it once per frame to drive the content layer's resize move.
    @resize_pending_shift_px : Int32 = 0
    # The flush's own pending-work flags beyond the deferred ones (pre_render_flush): the scroll it last ran at, and
    # whether cells were placed since - both move held ink under the band (update_ink_regions)
    @flushed_scroll : Vec2? = nil
    @placed_since_flush : Bool = false
    @flushed_band_marks : UInt64 = 0 # the bands' render_rev sum when it last ran (band_marks)

    # Cursor highlight intensity. Positive = additive/brighten (dark themes),
    # negative = subtractive/darken (light themes). Magnitude = per-channel delta.
    # The explicit value, nil = the live theme's (cursor_highlight_delta); tracked - the cursor overlay reads it.
    @cursor_highlight_delta = Source(Int32?).new(nil)

    # Content layer background color (visible between cells)
    @content_background_color : Color? = nil # nil = follow Theme.current.grid_content_background live

    # Cursor flash state: the timer, and the phase the cursor overlay draws (tracked: a toggle re-derives the overlay)
    @cursor_flash_timer_id : Int32? = nil
    protected reactive_property cursor_flash_on : Bool = true

    # The cursor overlay's inputs with no writer of this grid's, POLLED once per frame (poll_overlay_inputs): whether
    # the cursor cell draws its own editor caret (focus and the proxy's state - the flash yields to it), and a digest
    # of the change highlights as drawn (the adapter's time-based animation)
    @edit_caret_shown = Source(Bool).new(false)
    @highlight_digest = Source(UInt64).new(0_u64)

    # The host's signals (mark_cursor_overlay_dirty / mark_drag_overlay_dirty): monotone counters, each read by its
    # overlay - a bump re-derives it. Each value is its Source's version: every bump is a new value.
    @cursor_signal_rev = Source(UInt64).new(0_u64)
    @decal_signal_rev = Source(UInt64).new(0_u64)

    # Where the cells stand: a monotone counter Source bumped by the one writer of a cell's place (lay_out_cell, and
    # a cell leaving: detach_cell; an ancestor's collapse zeroing them: zero_bounds!) - the overlays read the cells'
    # placed rects (painted_rect), so they read this first
    @placed_cells_rev = Source(UInt64).new(0_u64)

    protected def placed_cells_rev : UInt64
      @placed_cells_rev.get
    end

    # Lay a cell out at `position`: THE writer of where a cell stands - a rect that changed bumps placed_cells_rev
    private def lay_out_cell(widget : Widget, constraints : BoxConstraints, position : Vec2) : Nil
      before = widget.bounds
      widget.layout(constraints, position)
      note_cells_placed unless widget.bounds == before
    end

    private def note_cells_placed : Nil
      @placed_cells_rev.set(@placed_cells_rev.version &+ 1)
    end

    # Tracked reads for the overlays (MatrixOverlayWidget): the value itself means nothing but to the compare
    protected def edit_caret_shown? : Bool
      @edit_caret_shown.get
    end

    protected def highlight_digest : UInt64
      @highlight_digest.get
    end

    protected def cursor_signal_rev : UInt64
      @cursor_signal_rev.get
    end

    protected def decal_signal_rev : UInt64
      @decal_signal_rev.get
    end

    # Double-click detection. `double_click_interval` is carried across rebuilds, so a value set on
    # the live grid survives the next build. Set it on the live grid, not in a build: the carried
    # value overrides whatever a build sets (the trap @auto_size_explicit guards against for
    # auto_size). The first click (its cell) is carried too: a rebuild between the two clicks keeps it.
    DEFAULT_DOUBLE_CLICK_INTERVAL = 300.milliseconds
    reconcile_property double_click_interval : Time::Span = DEFAULT_DOUBLE_CLICK_INTERVAL
    @[Reconcile]
    @first_click = DoubleClick({Int32, Int32}).new({-1, -1})

    # Cell management (sparse - only visible cells exist)
    # NOT reconciled - cells are recreated fresh on rebuild to avoid bounds corruption
    @active_cells : Hash(Tuple(Int32, Int32), Widget) = {} of Tuple(Int32, Int32) => Widget

    # Cached visible indices (updated in perform_layout)
    @visible_rows : Array(Int32) = [] of Int32
    @visible_cols : Array(Int32) = [] of Int32

    # Viewport StickyMath outputs (for reposition_sticky_cells)
    @viewport_col_offset : Int32 = 0
    @viewport_col_positions : Hash(Int32, Int32) = {} of Int32 => Int32
    @viewport_col_shifting_index : Int32 = 0
    @viewport_row_offset : Int32 = 0
    @viewport_row_positions : Hash(Int32, Int32) = {} of Int32 => Int32
    @viewport_row_shifting_index : Int32 = 0

    # Visibility cache key to avoid redundant update_visible_cells work
    # Simplified: just visible indices (no scroll_offset rounding)
    # Dropped (nil) when the cells must be made again whatever shows: the next update then runs its creation pass (it
    # differs from every key). invalidate_dimension_caches drops it with the caches.
    @last_visible_key : Tuple(Array(Int32), Array(Int32), Int32?, Int32?)? = nil
    @layer_widgets_need_sync : Bool = true

    # Instrumentation: count update_visible_cells calls (for performance testing)
    @@update_visible_cells_call_count : Int32 = 0

    def self.update_visible_cells_call_count : Int32
      @@update_visible_cells_call_count
    end

    def self.reset_update_visible_cells_counter
      @@update_visible_cells_call_count = 0
    end

    # VirtualMatrix's counters (CounterSet), cumulative and wrapping (`&+=`)
    module Counters
      # perf-audit: total ROW-GEOMETRY entries rebuilt by the @cached_row_sizes rebuild in
      # update_visible_cells. Bumped by @rows every time that O(total rows) row-sizes array is
      # recomputed from nil — so a COLUMN resize (which invalidates ALL dimension caches, then
      # rebuilds row sizes) shows this scaling with TOTAL rows even though visible cells are constant.
      class_property row_cache_rebuild_rows : Int32 = 0

      include CounterSet
    end

    # Cell sizes (frame_height multiples), one entry per row/col.
    # Initialized from adapter.get_sizes, mutated by drag resize.
    # Protected for copy_state_from reconciliation.
    @row_heights : Array(Float64) = [] of Float64
    @col_widths : Array(Float64) = [] of Float64

    # The line sizes as committed: read through the commit (committed_line_sizes), so a size query reading them reads
    # what its answer stands on - not every change of the lines (the axis revision, which a reload moves whether or
    # not a line did, and a fill grid's drag moves in flight)
    protected def col_widths : Array(Float64)
      committed_line_sizes
      @col_widths
    end

    protected def row_heights : Array(Float64)
      committed_line_sizes
      @row_heights
    end

    # === DIMENSION CACHES (27 variables, all cleared by invalidate_dimension_caches) ===
    # Built once per resize (O(n)), reused per-scroll (O(1) or O(log n)).
    # Adding a new cache variable? Add its nil-assignment to invalidate_dimension_caches too.

    # -- Group 1: Derived totals --
    @cached_total_width : Float64? = nil
    @cached_total_height : Float64? = nil

    # -- Group 2: Size & cumulative arrays (O(n) to build, O(log n) bsearch per scroll) --
    @cached_col_sizes : Array(Int32)? = nil
    @cached_row_sizes : Array(Int32)? = nil
    @cached_col_cumulative : Array(Int32)? = nil     # prefix sums in scroll order
    @cached_row_cumulative : Array(Int32)? = nil
    @cached_col_physical_cum : Array(Int32)? = nil   # prefix sums in physical order
    @cached_row_physical_cum : Array(Int32)? = nil
    @cached_col_scroll_order : Array(Int32)? = nil
    @cached_row_scroll_order : Array(Int32)? = nil
    @cached_sticky_row_count : Int32? = nil
    @cached_sticky_col_count : Int32? = nil

    # Shorthand for the lib's O(1) shifted-membership value (cached inverse permutation).
    alias ShiftedSet = Widgets::VirtualMatrix::StickyMath::ShiftedSet
    # Shorthand for the per-axis compound-disposition context (see StickyMath.compound_axis).
    alias AxisView = Widgets::VirtualMatrix::StickyMath::AxisView

    # -- Group 3: Viewport sticky results (keyed on {num_shifted, index_beyond}) --
    @last_col_sticky_key : Tuple(Int32, Int32?)? = nil
    @last_row_sticky_key : Tuple(Int32, Int32?)? = nil
    @last_col_sticky_result : Tuple(Int32, Hash(Int32, Int32), Int32, Array(Int32), ShiftedSet)? = nil
    @last_row_sticky_result : Tuple(Int32, Hash(Int32, Int32), Int32, Array(Int32), ShiftedSet)? = nil
    @cached_col_shifted : ShiftedSet? = nil
    @cached_row_shifted : ShiftedSet? = nil
    # The shifted rows and columns the keys in @active_cells were made with (widget_key): set by each cell update once
    # its sweep has dropped the keys it does not keep; nil until an update makes keys, and again after
    # destroy_active_cells. Not the size caches' @cached_*_shifted, which an invalidation resets while the keys stay
    # what they were until the next update re-keys them.
    @keyed_shifted : {ShiftedSet, ShiftedSet}? = nil
    # Inverse of scroll_order (scroll_rank[physical] = its scroll-order position), built once
    # per resize so ShiftedSet membership is O(1).
    @cached_col_scroll_rank : Array(Int32)? = nil
    @cached_row_scroll_rank : Array(Int32)? = nil

    # -- Group 4: Creation/destruction region caches --
    @last_creation_col_key : Tuple(Int32, Int32?, Int32?, Int32?)? = nil
    @last_creation_row_key : Tuple(Int32, Int32?, Int32?, Int32?)? = nil
    @last_creation_col_result : Array(Int32)? = nil
    @last_creation_row_result : Array(Int32)? = nil
    @last_destruction_col_key : Tuple(Int32, Int32?, Int32?, Int32?)? = nil
    @last_destruction_row_key : Tuple(Int32, Int32?, Int32?, Int32?)? = nil
    @last_destruction_col_result : Array(Int32)? = nil
    @last_destruction_row_result : Array(Int32)? = nil

    # Scroll wheel sensitivity
    SCROLL_SPEED_BASE = 30.0

    private def scroll_speed : Float64
      SCROLL_SPEED_BASE * FontSizing.zoom_factor
    end

    def initialize(rows : Int32, cols : Int32, id : String? = nil)
      @rows = Source(Int32).new(rows)
      @cols = Source(Int32).new(cols)
      adapter = DefaultAdapter.new(rows, cols)
      @adapter = adapter
      @row_heights, @col_widths = adapter.get_sizes
      super(id: id)
      @focusable = true
      bind_adapter_invalidation(adapter)
    end

    # Constructor with adapter for data binding
    def initialize(
      adapter : Widgets::VirtualMatrix::MatrixAdapter,
      id : String? = nil,
      cursor_highlight_delta : Int32? = nil,
      content_background_color : Color? = nil
    )
      @adapter = adapter
      row_order, col_order = adapter.get_scrollorder
      @rows = Source(Int32).new(row_order.size)
      @cols = Source(Int32).new(col_order.size)
      @row_heights, @col_widths = adapter.get_sizes
      @cursor_highlight_delta = Source(Int32?).new(cursor_highlight_delta)
      @content_background_color = content_background_color
      super(id: id)
      @focusable = true
      bind_adapter_invalidation(adapter)
    end

    # Override base class method (which always returns false)
    def focusable? : Bool
      true
    end

    # Suppress drag tracking when resize is active (resize takes priority over cell drag)
    def suppresses_drag? : Bool
      resize_axis != ResizeAxis::None
    end

    # VirtualMatrix is a focus scope — FocusCycler won't Tab into cell widgets
    def is_focus_scope? : Bool
      true
    end

    # Proxy focus: the cell widget VirtualMatrix forwards keys to (the grid keeps the real focus and grid nav), the
    # coordinate it is keyed by (cursor_cell's handle) and what it showed on taking the keyboard - the grid's COMMIT
    # baseline (commit_proxy_edit), distinct from the editor's own undo point. One record so the three cannot drift
    # (made by update_proxy_focus, ended by clear_proxy_focus, forgotten by forget_proxy_edit); transient, kept plain
    # via reconcile_property (no Source-backing, no sweep).
    record ProxyEdit, widget : Widget, rc : {Int32, Int32}, baseline : String? # baseline nil: not a TextInput
    reconcile_property proxy_edit : ProxyEdit? = nil

    # The cell widget with proxy focus, nil when none
    def proxy_focused_widget : Widget?
      @proxy_edit.try(&.widget)
    end

    # A focused grid hands the keys to its cursor cell's editor: a keystroke there is the grid's
    def keyboard_cell : Widget?
      proxy_listener
    end

    # A keystroke acts at the cursor cell: what of its merged box is painted (painted_rect - a pinned span's slice),
    # in the matrix's own space; nil while none is. The cell holds its editor's caret.
    def keyboard_point : Rect?
      return nil if @rows.get == 0 || @cols.get == 0
      painted_rect(get_bounding_box(cursor_rc), pitch: false)
    end

    def keyboard_mark : KeyboardMark?
      KeyboardMark.new(cursor_rc)
    end

    # The proxy cell while it takes the keyboard - what the grid forwards clicks, keys and text to. A cell instance
    # disabled while it holds the proxy keeps it (update_proxy_focus) and hears nothing, as FocusManager#listener has a
    # disabled holder. A cell its adapter repaints disabled is a new cell: the invalidation ends the open edit as every
    # one does (committed), and the repainted cell takes no proxy.
    private def proxy_listener : Widget?
      proxy_focused_widget.try { |widget| widget if widget.takes_keyboard? }
    end

    # === THEME CONFIGURATION ===

    # Live theme: the explicit value, else Theme.current's - both tracked, so the cursor overlay follows a Theme.set
    # and a new value
    def cursor_highlight_delta : Int32
      @cursor_highlight_delta.get || Theme.current.brightness_cursor_delta
    end

    def cursor_highlight_delta=(value : Int32?)
      @cursor_highlight_delta.set(value)
    end

    # Live theme: nil ivar → follow Theme.current; an explicit value overrides (snapshot-drop).
    def content_background_color : Color
      @content_background_color || Theme.current.grid_content_background
    end

    def content_background_color=(value : Color?)
      @content_background_color = value
    end

    # Pull-based layer background: the content layer clears to the LIVE content background so
    # a Theme.set recolors it without a rebuild. Other VM layers keep their cached color.
    def compute_background_for_layer(layer : Layer) : Color?
      layer == @content_layer ? content_background_color : nil
    end

    # Pull-based layer blend, likewise: the cursor overlay brightens (Additive) for a positive delta and darkens
    # (Subtractive) for a negative one - the LIVE delta's sign, so a Theme.set flips it without a rebuild
    def compute_blend_for_layer(layer : Layer) : BlendMode?
      return nil unless layer.same?(@cursor_overlay_layer)
      cursor_highlight_delta >= 0 ? BlendMode::Additive : BlendMode::Subtractive
    end

    # A content cell the content layer's resize move carries: wholly past the dragged line (its box's top-left beyond
    # it), moved by exactly the move's delta along the drag's axis
    private def moved_by_resize_shift?(bounding : Region, have : Rect, want : Rect, delta : Int32) : Bool
      if resize_axis.col?
        bounding[0][1] > resize_index && want.y == have.y && want.x - have.x == delta
      else
        bounding[0][0] > resize_index && want.x == have.x && want.y - have.y == delta
      end
    end

    # What a content cell is placed by (content_cell_rect's inputs): the line sizes (their revisions: the placed
    # lines are read where placed), the rulers' room, the gap - read once by a cell update, at its start
    private record CellPlacement, row_lines : UInt64, col_lines : UInt64, ruler_w : Float64, ruler_h : Float64,
      gap : Int32

    private def cell_placement : CellPlacement
      CellPlacement.new(@row_dims_rev.version, @col_dims_rev.version, ruler_col_width_pixels, ruler_row_height_pixels,
        grid_spacing)
    end

    # What the live content cells were last placed by; nil before any. A cell update whose placement differs re-places
    # every live content cell.
    @cells_placed_on : CellPlacement? = nil

    # Where a CONTENT cell stands - the one placement of a live content cell, however the lines moved: at its box's
    # top-left's placed start (placed_col_start / placed_row_start: past the rulers, on the placed lines), its box's
    # placed lines less the gap. A sticky cell is the sticky pass's (sticky_cell_rect).
    private def content_cell_rect(bounding : Region, on : CellPlacement) : Rect
      top, left = bounding[0]
      bottom, right = bounding[1]
      col_cum, row_cum = placed_col_cum, placed_row_cum
      Rect.new(on.ruler_w + col_cum[left], on.ruler_h + row_cum[top],
        (col_cum[right + 1] - col_cum[left] - on.gap).to_f64, (row_cum[bottom + 1] - row_cum[top] - on.gap).to_f64)
    end

    # === CONTENT SIZING ===

    # There is no product cap on a content-sized line: a value gets the room it needs, however
    # long it is, and the user scrolls. The only ceiling is the renderer's — past
    # `LayerRenderer::MAX_WIDGET_SPAN` a widget is drawn TRUNCATED, so a cell sized beyond it
    # would lose content while its cut marker, which compares the text against the box it was
    # given, still reported everything as fitting. Stopping there keeps that lie impossible.

    @auto_size : Bool = false
    @auto_size_pending : Bool = false
    # Did THIS instance's consumer set the mode, or is it still the constructor default? A DSL
    # consumer configures the new widget BEFORE reconciliation runs, so the carry below must not
    # overwrite what it just said.
    @auto_size_explicit : Bool = false
    # The sizes the mode measured, captured AT THE MOMENT the mode goes off and held until a
    # frame can hand them to the adapter. Captured rather than read at flush time because the
    # consumer that switches the mode off also announces a structural change, and
    # `flush_invalidate_all` reinstalls `adapter.get_sizes` over @col_widths/@row_heights before
    # this runs — reading then would hand over the adapter's own defaults, and the measured
    # layout would be gone (probe: custom=[5,5,5] where it had measured [1.09, 1.39, 18.61]).
    @auto_size_handover : Tuple(Array(Float64), Array(Float64))? = nil

    # THE TWO WIDEST CELLS IN EACH COLUMN, AND THE TWO TALLEST IN EACH ROW.
    #
    # Knowing only the widest lets a line GROW but never SHRINK: when the widest cell narrows, the
    # line must fall back to whatever the next-widest holds, and with only the leader recorded that
    # means re-measuring the whole column — 273..625ms on a 2561-row table, measured. Keeping the
    # RUNNER-UP as well makes the shrink O(1): the new width is simply max(this cell, runner-up).
    # Wolfgang's suggestion, 2026-09-17, and it is what makes a live shrink affordable at all.
    #
    # `-1.0` means the runner-up is UNKNOWN, which happens when the leader drops below it: the new
    # runner-up is then the third-widest, which nobody recorded. Only that case pays a rescan, and
    # only of the one line. Pass 1 of flush_auto_size fills all of this at no extra cost — it
    # already visits every cell to take the maximum.
    #
    # These hold PASS-1 values (per-cell maxima). Span settling is applied on top, from a copy, so
    # an incremental update re-runs only that arithmetic and never re-measures text.
    @as_col_best = [] of Float64
    @as_col_best_at = [] of Int32
    @as_col_second = [] of Float64
    @as_col_second_at = [] of Int32
    @as_row_best = [] of Float64
    @as_row_best_at = [] of Int32
    @as_row_second = [] of Float64
    @as_row_second_at = [] of Int32
    @as_multiline = [] of Bool
    @as_spans = [] of Tuple(Int32, Int32, Int32, Int32, Float64, Float64, Int32)
    @as_extents_valid = false
    @fit_pending : Bool = false
    # The viewport the ruler labels were last PLACED against; see perform_layout.
    @last_ruler_viewport : Tuple(Float64, Float64)? = nil

    # Size every line to its content instead of to the user's drags. Off by default; the
    # consumer that turns it on is also expected to refuse the resize gesture, since
    # a drag would otherwise be overwritten by the next re-measure.
    def auto_size : Bool
      @auto_size
    end

    def auto_size=(value : Bool) : Bool
      @auto_size_explicit = true
      return value if @auto_size == value
      @auto_size = value
      if value
        @auto_size_pending = true
      else
        # Turning it OFF hands the sizes the mode computed over to the adapter, as the user's
        # own. The measured layout is a good starting point to adjust from, so switching off
        # means "I'll take it from here", not "throw that away": nothing on screen moves, and
        # the sizes are now ordinary custom sizes the resize gesture can drag.
        @auto_size_handover = {@row_heights.dup, @col_widths.dup}
      end
      mark_needs_layout
      value
    end

    # Re-measure every cell and size each line to the content in it.
    #
    # Costs one `cell_natural_size` per cell, so it runs on a STRUCTURAL trigger — the mode being
    # switched on, or an announced change — and never per keystroke.
    #
    # It does NOT go near the drag path: that raises without a gesture, cannot express a change
    # to more than one line, and faking its state would let a later mouse-up persist these
    # computed widths into the adapter, destroying whatever the user had dragged. Instead the
    # cells are torn down and rebuilt at the new sizes, which is what the creation loop does
    # correctly for every line at once.
    # ---- line extents: the two largest cells on each line (see @as_col_best) ----

    UNKNOWN_EXTENT = -1.0

    private def reset_line_extents(cols : Int32, rows : Int32) : Nil
      @as_col_best = Array.new(cols, 0.0)
      @as_col_best_at = Array.new(cols, -1)
      @as_col_second = Array.new(cols, UNKNOWN_EXTENT)
      @as_col_second_at = Array.new(cols, -1)
      @as_row_best = Array.new(rows, 0.0)
      @as_row_best_at = Array.new(rows, -1)
      @as_row_second = Array.new(rows, UNKNOWN_EXTENT)
      @as_row_second_at = Array.new(rows, -1)
    end

    # Pass 1's whole output, moved from the matrix a rebuild replaces to the one replacing it.
    #
    # Its counterpart is the SIZE-CARRY in the reconcile, which takes @col_widths/@row_heights and
    # then cancels the re-measure that would have recomputed them. That cancel is what makes a
    # rebuild cheap, and it is also what makes this necessary: with the sizes carried and the
    # measurement behind them dropped, the new instance knew every line's size and nothing about
    # the runner-up that lets it shrink one, so fit_cell_to_content took its grow-only branch for
    # the instance's whole life. Committing one edit lost the shrink for the session (field report,
    # 2026-09-21: widens, then "BS -> now does _not_ shorten", on both axes and on Escape).
    #
    # Carried under the same guard as the sizes and for the same reason: the arrays are indexed by
    # line, so equal dimensions is exactly the condition that keeps them addressable, and anything
    # that makes the CONTENT stale re-arms @auto_size_pending (flush_invalidate_all, zoom) and
    # re-measures over this. Lists the fields flush_auto_size fills, in the order it fills them,
    # so a new one added there is added here.
    protected def carry_line_extents_from(old : VirtualMatrix) : Nil
      @as_col_best = old.@as_col_best.dup
      @as_col_best_at = old.@as_col_best_at.dup
      @as_col_second = old.@as_col_second.dup
      @as_col_second_at = old.@as_col_second_at.dup
      @as_row_best = old.@as_row_best.dup
      @as_row_best_at = old.@as_row_best_at.dup
      @as_row_second = old.@as_row_second.dup
      @as_row_second_at = old.@as_row_second_at.dup
      @as_multiline = old.@as_multiline.dup
      @as_spans = old.@as_spans.dup
      @as_extents_valid = old.@as_extents_valid
    end

    # Seeding: one cell's measurement offered to a line, keeping the two largest. Only ever called
    # while sweeping every cell, so `second` ends up genuinely the runner-up.
    private def offer_extent(best, best_at, second, second_at, line : Int32, at : Int32, value : Float64) : Nil
      return unless 0 <= line < best.size
      if value > best[line]
        second[line] = best[line]
        second_at[line] = best_at[line]
        best[line] = value
        best_at[line] = at
      elsif at != best_at[line] && (second[line] == UNKNOWN_EXTENT || value > second[line])
        second[line] = value
        second_at[line] = at
      end
    end

    # One cell CHANGED. Returns true if the line's extent moved, :rescan if the answer cannot be
    # known from what is recorded.
    #
    # The shrink cases are the point. If the cell that was largest gets smaller, the line falls to
    # max(its new size, the runner-up) — known, O(1). The one case that cannot be answered is the
    # leader dropping BELOW the runner-up: the new runner-up is the third-largest, which was never
    # recorded, so the runner-up goes UNKNOWN and the NEXT shrink of that line rescans it. Marking
    # it unknown rather than guessing matters: a runner-up that is too small would size the line
    # NARROWER than a cell it still has to hold, which is a cut value rather than a cosmetic gap.
    private def update_extent(best, best_at, second, second_at, line : Int32, at : Int32, value : Float64)
      return false unless 0 <= line < best.size
      if at == best_at[line]
        return false if value == best[line]
        if value > best[line]
          best[line] = value
          return true
        end
        # the leader shrank
        if second[line] == UNKNOWN_EXTENT
          return :rescan
        elsif value >= second[line]
          best[line] = value
          return true
        else
          best[line] = second[line]
          best_at[line] = second_at[line]
          second[line] = UNKNOWN_EXTENT # the third-largest was never recorded
          second_at[line] = -1
          return true
        end
      end

      if value > best[line]
        second[line] = best[line]
        second_at[line] = best_at[line]
        best[line] = value
        best_at[line] = at
        return true
      end

      if at == second_at[line]
        # The runner-up moved. Growing keeps it the runner-up; shrinking may hand the slot to a
        # third cell nobody recorded, so it goes unknown rather than becoming an underestimate.
        if value > second[line]
          second[line] = value
        elsif value < second[line]
          second[line] = UNKNOWN_EXTENT
          second_at[line] = -1
        end
        return false
      end

      if second[line] == UNKNOWN_EXTENT || value > second[line]
        second[line] = value
        second_at[line] = at
      end
      false
    end

    # Rebuild one line's two largest by measuring just that line — O(cells on the line), and only
    # when the runner-up was consumed. This is the whole cost of the fallback: one column, never
    # the table.
    # `live_*` is the value of the cell being EDITED RIGHT NOW, which the adapter does not have.
    #
    # A rescan asks the adapter for every cell on the line, and the adapter answers from the MODEL.
    # The live path runs on every keystroke, long before the edit is committed, so for the edited
    # cell the model still holds the OLD text — rescanning would re-measure the very value the user
    # just changed and conclude nothing had. The caller has the fresh numbers; it passes them in for
    # its own cell and lets the adapter speak for the rest.
    private def rescan_col_extent(col : Int32, live_row : Int32? = nil, live_width : Float64? = nil) : Nil
      adapter = @adapter
      return unless adapter
      row_order, col_order = adapter.get_scrollorder
      return unless 0 <= col < @as_col_best.size
      @as_col_best[col] = 0.0
      @as_col_best_at[col] = -1
      @as_col_second[col] = UNKNOWN_EXTENT
      @as_col_second_at[col] = -1
      row_order.size.times do |r|
        bounding = adapter.cell_get_bounding_box(r, col)
        next if bounding[1][1] != bounding[0][1] # a spanning cell does not vote on one column
        width = (live_width && r == live_row) ? live_width : adapter.cell_natural_size(r, col)[:width]
        offer_extent(@as_col_best, @as_col_best_at, @as_col_second, @as_col_second_at, col, r, width)
      end
    end

    # See rescan_col_extent for why the caller's own cell is passed in rather than read back.
    # This axis is where it MATTERS: a cell losing its last line break always lands here, so the
    # stale read made a row that had grown tall stay tall for good, while columns (which rescan only
    # when the runner-up has been consumed) usually shrank anyway. Wolfgang: "it's not working for
    # row heights".
    private def rescan_row_extent(row : Int32, live_col : Int32? = nil,
                                  live_height : Float64? = nil, live_lines : Int32? = nil) : Nil
      adapter = @adapter
      return unless adapter
      row_order, col_order = adapter.get_scrollorder
      return unless 0 <= row < @as_row_best.size
      @as_row_best[row] = 0.0
      @as_row_best_at[row] = -1
      @as_row_second[row] = UNKNOWN_EXTENT
      @as_row_second_at[row] = -1
      multi = false
      col_order.size.times do |c|
        bounding = adapter.cell_get_bounding_box(row, c)
        next if bounding[1][0] != bounding[0][0]
        if live_lines && c == live_col
          lines = live_lines
          height = live_height || 0.0
        else
          natural = adapter.cell_natural_size(row, c)
          lines = natural[:lines]
          height = natural[:height]
        end
        next unless lines > 1
        multi = true
        offer_extent(@as_row_best, @as_row_best_at, @as_row_second, @as_row_second_at, row, c, height)
      end
      @as_multiline[row] = multi if row < @as_multiline.size
    end

    # Pass 2 + write-back, from the recorded pass-1 extents. No text is measured here, so the
    # incremental path can afford it on every keystroke: it is span arithmetic and one assignment
    # per line. Returns whether any size actually moved.
    private def apply_line_extents(fh : Float64) : Bool
      return false unless @as_extents_valid
      widest = @as_col_best.dup
      tallest = @as_row_best.dup
      multiline = @as_multiline.dup
      per_boundary = grid_spacing + 1.0

      @as_spans.each do |(r0, r1, c0, c1, width, _height, _lines)|
        next unless c1 > c0 && c1 < widest.size
        covered = c1 - c0 + 1
        have = (c0..c1).sum { |c| widest[c] } + (covered - 1) * per_boundary
        deficit = width - have
        next unless deficit > 0.0
        share = deficit / covered
        (c0..c1).each { |c| widest[c] += share }
      end
      @as_spans.each do |(r0, r1, c0, c1, _width, height, lines)|
        next unless r1 > r0 && lines > 1 && r1 < tallest.size
        covered = r1 - r0 + 1
        single = DEFAULT_ROW_HEIGHT * fh - 1.0
        have = (r0..r1).sum { |r| multiline[r] ? tallest[r] : single } + (covered - 1) * per_boundary
        deficit = height - have
        next unless deficit > 0.0
        share = deficit / covered
        (r0..r1).each do |r|
          tallest[r] = (multiline[r] ? tallest[r] : single) + share
          multiline[r] = true
        end
      end

      floor = auto_col_floor_units(fh)
      sticky_cols = sizing_sticky_col_count
      changed = false
      widest.each_index do |c|
        next unless c < @col_widths.size
        wanted = auto_col_units(widest[c], fh)
        wanted = Math.max(wanted, floor) if c < sticky_cols
        if (@col_widths[c] - wanted).abs > 0.0001
          @col_widths[c] = wanted
          changed = true
        end
      end
      tallest.each_index do |r|
        next unless r < @row_heights.size
        wanted = multiline[r] ? auto_row_units(tallest[r], fh) : DEFAULT_ROW_HEIGHT
        if (@row_heights[r] - wanted).abs > 0.0001
          @row_heights[r] = wanted
          changed = true
        end
      end
      changed
    end

    # The lines sized to their content, then the one ending every reload has (refresh_after_size_change) - an empty
    # grid has no cell to size a line by, and its reload still moved what the layout derives from the lines.
    private def flush_auto_size : Nil
      return unless @auto_size
      fit_lines_to_content
      destroy_active_cells
      refresh_after_size_change # the rulers follow through the dimension Sources it bumps; the cells made again
      mark_needs_clear_and_render_all_layers
    end

    # Every cell measured, every line sized to what it holds (flush_auto_size)
    private def fit_lines_to_content : Nil
      return unless adapter = @adapter
      row_order, col_order = adapter.get_scrollorder
      return if row_order.empty? || col_order.empty?

      multiline = Array.new(row_order.size, false)
      fh = frame_height
      # PASS 1 — every cell votes on the lines it does NOT span.
      #
      # A spanning cell still cannot vote on one line: a grouped header across eight columns would
      # dump its whole width into the first, and a row-header across eight records would make all
      # eight that tall. That is why such cells used to be skipped altogether, which left a cluster
      # header simply cut with content sizing having nothing to say about it. They are collected
      # here instead and settled in pass 2, against the lines they actually cover.
      spans = [] of Tuple(Int32, Int32, Int32, Int32, Float64, Float64, Int32)
      # The runner-up is taken here too — see @as_col_best. This is the only place that visits
      # every cell, so it is the only place that can seed it for free.
      reset_line_extents(col_order.size, row_order.size)
      row_order.size.times do |r|
        col_order.size.times do |c|
          bounding = adapter.cell_get_bounding_box(r, c)
          r0, c0 = bounding[0]
          r1, c1 = bounding[1]
          spans_cols = c1 != c0
          spans_rows = r1 != r0
          natural = adapter.cell_natural_size(r, c)
          unless spans_cols
            offer_extent(@as_col_best, @as_col_best_at, @as_col_second, @as_col_second_at,
                         c, r, natural[:width])
          end
          if !spans_rows && natural[:lines] > 1
            offer_extent(@as_row_best, @as_row_best_at, @as_row_second, @as_row_second_at,
                         r, c, natural[:height])
            multiline[r] = true
          end
          # Once per span, at its origin: every covered cell reports the same box.
          if (spans_cols || spans_rows) && r == r0 && c == c0
            spans << {r0, r1, c0, c1, natural[:width], natural[:height], natural[:lines]}
          end
        end
      end

      # Span settling and the write-back are apply_line_extents' — the same arithmetic the
      # per-keystroke path runs, and it must be the same or the two would disagree about what a
      # line is owed. Everything above this point is the part only a full sweep can do: MEASURE.
      @as_spans = spans
      @as_multiline = multiline
      @as_extents_valid = true

      if Diagnostics.autosize_log?
        STDERR.puts "[autosize] cols=#{col_order.size} rows=#{row_order.size} " \
                    "sticky=(#{sticky_row_count},#{sticky_col_count}) fh=#{fh} " \
                    "floor=#{auto_col_floor_units(fh).round(2)}"
        STDERR.puts "[autosize] widest=#{@as_col_best.map(&.round(1))}"
        STDERR.puts "[autosize] tallest=#{@as_row_best.map(&.round(1))} multiline=#{multiline}"
        STDERR.puts "[autosize] widths BEFORE=#{@col_widths.map(&.round(2))}"
      end

      apply_line_extents(fh)
      fit_pinned_cols(fh)
      fit_pinned_rows(fh)

      if Diagnostics.autosize_log?
        STDERR.puts "[autosize] widths AFTER =#{@col_widths.map(&.round(2))}"
      end
    end

    # The sticky chrome is sized FROM the column and row sizes, so it goes stale the moment
    # those change: the corner strip's width is ruler + sticky columns, the row strip's height
    # is the sticky rows, and the ScrollView needs both to place its sticky layers. Invalidating
    # their primitive caches is NOT enough — they keep drawing inside a box measured for the old
    # sizes, which is how the sticky column's header label ended up off its column and the strip
    # overlapping the first data column (measured: 143px wide where 64.8 was required).
    #
    # The drag's alone (flush_resize_update): a fill grid's moves are in flight, so no layout runs per move (the
    # release's does). Every other line writer - a content-sized grid's move too - leaves the sticky chrome to the
    # matrix's layout.
    private def refresh_sticky_geometry : Nil
      ruler_w = ruler_col_width_pixels
      ruler_h = ruler_row_height_pixels
      if crw = @corner_ruler_widget
        crw.layout(BoxConstraints.tight(Size.new(ruler_w + sticky_col_width_pixels, ruler_h)), Vec2.zero)
      end
      if strip = @corner_row_strip_widget
        strip.layout(BoxConstraints.tight(Size.new(ruler_w, sticky_row_height_pixels)), Vec2.new(0.0, ruler_h))
      end
      if sv = @content_scroll_view
        sv.sticky_row_height = sticky_row_height_pixels + ruler_h
        sv.sticky_col_width = sticky_col_width_pixels + ruler_w
      end
    end

    # Is the geometry we would publish right now INTERMEDIATE?
    #
    # A structural change reinstalls the adapter's own sizes and only then re-measures the content
    # (`flush_invalidate_all` sets @auto_size_pending; `flush_auto_size` runs later in the same
    # flush). Between those two the grid is briefly its DEFAULT size — measured at 89px of content
    # against a 402px viewport where the real content is 654px — and every clamp in sight then
    # computes a maximum scroll of ZERO and discards the user's position. Inserting a record while
    # scrolled therefore threw the view back to the top (field report), which is why nothing may
    # clamp against this state.
    #
    # Unreachable before content sizing existed: without it a row could not exceed the viewport, so
    # default-sized and final geometry were both smaller than the view and neither clamped anything.
    private def remeasure_pending? : Bool
      @auto_size && @auto_size_pending
    end

    # Everything derived from @col_widths / @row_heights that cannot see them change: the caches go, and what the
    # layout derives from the lines - the extents and the bars, the sticky bands, the rulers over the cells' area - is
    # the layout's: the matrix lays itself out in place when that moved (lay_out_moved_lines). A size change is not a
    # Source (the arrays are mutated in place), so every writer calls this; `spec/rendering/size_writer_lint_spec.cr`
    # fails when one appears that does not.
    private def refresh_after_size_change : Nil
      invalidate_dimension_caches
      # The lines are not the ones to lay out by while a reload is announced (its flush replaces them and ends here)
      # or a re-measure is queued (the intermediate lines would clamp the scroll offset to a maximum of zero:
      # `flush_auto_size` refreshes with the final lines moments later)
      return if @pending_invalidate_all || remeasure_pending?
      lay_out_moved_lines
    end

    # What the layout derives from the lines, for a matrix of `size` (its measure's): ONE derivation, which
    # perform_layout lays the matrix out by and lay_out_moved_lines compares with what it last laid out by - the size
    # itself (a matrix sized to its content), the cells' area (the box less the bars' room: the layers, the rulers
    # over it), the content's extent its chrome view scrolls (the bars, the scroll range), the sticky lines and their
    # bands' extents (the rulers' room included)
    private def line_geometry(size : Size) : LineGeometry
      cells_w, cells_h = effective_content_size(size.width, size.height)
      LineGeometry.new(size, Size.new(cells_w, cells_h),
        Size.new(horizontal_clip? ? clip_content_width(size.width) : total_content_width, total_content_height),
        sticky_row_count, sticky_col_count,
        sticky_row_height_pixels + ruler_row_height_pixels, sticky_col_width_pixels + ruler_col_width_pixels)
    end

    private record LineGeometry, size : Size, cells_area : Size, content : Size, sticky_rows : Int32,
      sticky_cols : Int32, sticky_height : Float64, sticky_width : Float64

    # What its last layout derived from the lines (perform_layout)
    @laid_out_on : LineGeometry? = nil

    # The lines moved outside the frame's layout (a render-time flush, an input handler's fit): the matrix's own
    # layout again, where it was last laid out, when what it derives from them moved - one path for every line
    # writer, no geometry by hand. A size that moved (a shrink_to_content matrix) reaches who laid it out in the same
    # flush, which lays each level out once (Widget.flush_pending_layouts: an asker whose answer moved is laid out
    # before what it lays out). Moved from inside a layout (a commit its cell update swept out), the flush is that
    # layout's, at its end.
    private def lay_out_moved_lines : Nil
      return unless (laid = @laid_out_on) && (constraints = @last_constraints)
      return if laid == line_geometry(matrix_size(constraints))
      commit_line_sizes                 # tells its layout (and a measure sized to the lines)...
      Widget.flush_pending_layouts(self) # ...served now, outside a layout
    end

    # Grow the column and row a cell sits in so the content now in it fits — WITHOUT tearing the
    # cell down, because the caller is typing into it and destroying the widget would take the
    # editor and the caret with it.
    #
    # Grow-only on purpose: shrinking while typing would either cost a full-column rescan per
    # keystroke or narrow the column below what OTHER rows hold, banding cells the user is not
    # editing. The shrink lands at the next structural re-measure.
    #
    # Deliberately NOT the drag path: `set_col_width_for_drag` accumulates a shift that only the
    # drag branch drains, so a residue left there would blit the next real drag by the wrong
    # offset; and the drag branch skips content columns left of its resize_index, so it cannot
    # express this at all. `resize_axis` is never written, so no later mouse-up can mistake this
    # for a gesture and persist these sizes over the user's dragged ones.
    # Takes the same three numbers `cell_natural_size` reports, and for the same reason it
    # reports them: the caller has already measured the content, and turning a line count back
    # into pixels here would re-derive the widget chrome that content_width exists to keep in
    # one place. `lines` decides only WHETHER the row grows — a single-line cell keeps the
    # default height, whose natural height exceeds the box it already paints in.
    def fit_cell_to_content(row : Int32, col : Int32,
                            content_width : Float64, content_height : Float64, lines : Int32) : Nil
      return unless @auto_size
      fh = frame_height
      changed = false

      # SHRINKS AS WELL AS GROWS, since 2026-09-17. It used to grow only, and the shrink was left
      # to "the next structural re-measure" — which never arrives for an ordinary edit, because
      # embrace announces an in-place write per-cell (core announce_write) precisely so it does not
      # pay for a structural rebuild. So a column widened by a long value stayed wide forever after
      # the value was shortened. Wolfgang: "when I edit a cell, it automatically widens (correct),
      # but if I make it shorter, it doesn't shorten."
      #
      # What makes the shrink affordable is the recorded RUNNER-UP (see @as_col_best): a line never
      # narrows below the next-largest cell it still has to hold, and that is known without
      # measuring anything. The old rationale for growing only — "narrow the column below what
      # OTHER rows hold, banding cells the user is not editing" — is answered by construction, and
      # the other half, "a full-column rescan every time", happens only when the runner-up was
      # consumed.
      if @as_extents_valid
        col_moved = update_extent(@as_col_best, @as_col_best_at, @as_col_second, @as_col_second_at,
                                  col, row, content_width)
        if col_moved == :rescan
          rescan_col_extent(col, row, content_width)
          col_moved = true
        end
        row_moved = false
        if lines > 1
          @as_multiline[row] = true if row < @as_multiline.size
          moved = update_extent(@as_row_best, @as_row_best_at, @as_row_second, @as_row_second_at,
                                row, col, content_height)
          if moved == :rescan
            rescan_row_extent(row, col, content_height, lines)
            row_moved = true
          else
            row_moved = moved
          end
        elsif row < @as_row_best.size && @as_row_best_at[row] == col
          # The cell that made this row tall is no longer multi-line, so the row may fall back to a
          # single line — but only a rescan can say whether another cell still holds it tall.
          rescan_row_extent(row, col, content_height, lines)
          row_moved = true
        end
        if col_moved || row_moved
          changed = apply_line_extents(fh)
          # UNCONDITIONALLY, unlike the grow-only path this replaced. That one adjusted a single
          # line, so re-applying the pinned budget mattered only when THAT line was pinned;
          # apply_line_extents rewrites every line from the recorded extents, which puts a pinned
          # column's unbounded width back. Typing into an ORDINARY column then left the pinned
          # strip over its share of the grid — caught by the sticky typing spec, which asserts
          # exactly that bound.
          fit_pinned_cols(fh)
          fit_pinned_rows(fh)
        end
      else
        # No pass 1 has run yet, so there is nothing to fall back to and growing is all that can be
        # justified — narrowing here could cut a cell this path has never seen.
        # Sticky lines grow here too, under the same budget as flush_auto_size — this is the
        # per-keystroke path and it writes the arrays directly, so leaving it out would re-cut the
        # very column the toggle had just fitted, the moment the user typed into it.
        wanted_col = auto_col_units(content_width, fh)
        if wanted_col > (@col_widths[col]? || 0.0)
          @col_widths[col] = wanted_col
          fit_pinned_cols(fh) if col < sizing_sticky_col_count
          changed = true
        end
        if lines > 1
          wanted_row = auto_row_units(content_height, fh)
          if wanted_row > (@row_heights[row]? || 0.0)
            @row_heights[row] = wanted_row
            fit_pinned_rows(fh) if row < sizing_sticky_row_count
            changed = true
          end
        end
      end
      return unless changed
      @fit_pending = true # in flight until the frame's flush: its cells move there (flush_fit_cells)
      refresh_after_size_change # the sticky chrome and the extents: the layout's, when they moved
      mark_needs_render
    end

    # The LIVE cells at the geometry `fit_cell_to_content` just changed: with the fit no longer in flight, the cell update
    # re-places every live content cell the lines moved (content_cell_rect), the edited one too.
    private def flush_fit_cells : Nil
      return unless refresh_cells # the live cells at the new lines (and any newly-exposed cells made)
      # The resize move (ResizeShift) is single-boundary by construction, so this path forgoes it and repaints:
      # a deliberate cost, and the reason it must not reach for `can_shift`. (The sticky chrome is the layout's:
      # fit_cell_to_content laid the matrix out when the lines moved it.)
      mark_needs_clear_and_render_all_layers

      # AFTER the cells have been re-laid-out at their new sizes — and this is the site that
      # matters most. The key wrappers snap too, but they run while the fit is in flight: the
      # cell is still its OLD size there, so the caret looks safely inside it and nothing
      # scrolls. Then the cell grows here, the caret ends up hundreds of pixels below the
      # viewport, and without this call it stays there (field report: a 865px cell in a 402px
      # matrix, caret at y=845, scroll offset 0).
      snap_to_caret
    end

    # Every ruler re-derives: for what they read that is no Source - the viewport's extent (draw_labels' band_hi).
    # A line size or count is one (row_dims_rev / col_dims_rev), and so is the scroll (ruler_scroll_x / _y).
    private def mark_rulers_dirty : Nil
      each_chrome { |widget, _, role| widget.try &.invalidate_primitive_cache if role <= RULER_ROLES }
    end

    # Content pixels -> frame-height units, rounded UP. The painted box is
    # `trunc(grid_spacing + units * frame_height) - grid_spacing`, so a size that is a residue
    # short of what the content needs brings the cut marker straight back.
    private def auto_col_units(content_px : Float64, fh : Float64) : Float64
      units = (content_px + 1.0) / fh
      units.clamp(auto_col_floor_units(fh), max_span_units(fh))
    end

    # The renderer's ceiling, in the units sizes are expressed in. `grid_spacing` comes off it
    # because the painted box is inset by one spacing from the line's span, and it is the BOX
    # the renderer has to draw.
    private def max_span_units(fh : Float64) : Float64
      (LayerRenderer::MAX_WIDGET_SPAN - grid_spacing) / fh
    end

    # A column never shrinks past its own ruler label. Below that the grid stops being
    # navigable — and a cut LABEL is invisible, because the ruler strip is the one place that
    # paints no cut marker, so the user would get no signal at all. With rulers hidden there is
    # no label to protect and the floor is the ordinary minimum.
    # The most of the visible grid the PINNED strip may occupy. Half: enough for a row-header
    # column to state itself, never enough to leave the scrolling content without room.
    PINNED_MAX_SHARE = 0.5

    # That share expressed in the units sizes are stored in. Each line also costs one grid_spacing
    # of box inset, which is part of the strip on screen and so comes out of the budget.
    private def pinned_budget_units(visible_px : Float64, pinned_count : Int32, fh : Float64) : Float64
      budget_px = Math.max(visible_px, 0.0) * PINNED_MAX_SHARE - pinned_count * grid_spacing
      Math.max(budget_px, 0.0) / fh
    end

    private def fit_pinned_cols(fh : Float64) : Nil
      count = sizing_sticky_col_count
      fit_pinned_strip(@col_widths, count,
        pinned_budget_units(bounds.width - ruler_col_width_pixels, count, fh), auto_col_floor_units(fh))
    end

    private def fit_pinned_rows(fh : Float64) : Nil
      count = sizing_sticky_row_count
      fit_pinned_strip(@row_heights, count,
        pinned_budget_units(bounds.height - ruler_row_height_pixels, count, fh), DEFAULT_ROW_HEIGHT)
    end

    # Scale the pinned lines back into their budget, proportionally, never below `floor`. A pinned
    # line that cannot fit its content then shows its cut marker — which is the honest outcome, and
    # one the user can act on: shrink a neighbour, or turn the mode off and drag.
    private def fit_pinned_strip(sizes : Array(Float64), pinned_count : Int32,
                                 budget_units : Float64, floor : Float64) : Nil
      return if pinned_count <= 0 || budget_units <= 0.0
      total = (0...pinned_count).sum { |i| sizes[i]? || 0.0 }
      return if total <= budget_units
      scale = budget_units / total
      (0...pinned_count).each { |i| sizes[i] = Math.max((sizes[i]? || 0.0) * scale, floor) }
    end

    private def auto_col_floor_units(fh : Float64) : Float64
      return MIN_COL_WIDTH unless show_rulers
      label_px = Widget.measure_text("c99", FontSizing.calculate_size(RULER_LABEL_FONT_SCALE)).width
      {(label_px + 1.0) / fh, MIN_COL_WIDTH}.max
    end

    # A row keeps the default height for single-line content — its natural height is TALLER than
    # the box it already paints in, so sizing every row to it would make an ordinary table ~20%
    # shorter in records while claiming to fit content that already fits. Only genuinely
    # multi-line content grows the row, and it grows as far as the value needs.
    private def auto_row_units(content_px : Float64, fh : Float64) : Float64
      units = (content_px + 1.0) / fh
      units.clamp(DEFAULT_ROW_HEIGHT, max_span_units(fh))
    end

    private def mark_needs_clear_and_render_all_layers : Nil
      {@content_layer, @cursor_overlay_layer, @drag_overlay_layer}.each do |layer|
        layer.try &.mark_needs_clear_and_render
      end
    end

    # === SIZE SETTERS/GETTERS ===

    # Set custom row height (in frame_height multiples)
    def row_height(row : Int32, height : Float64)
      @row_heights[row] = height
      # Caches only: this setter schedules a LAYOUT, and `setup_scroll_view` is what publishes the
      # extents there. Refreshing them here as well would pay for `update_visible_cells` twice per
      # call — O(n) each, so a caller sizing every row would make it quadratic. The full refresh is
      # for the paths that change a size with NO layout behind them.
      invalidate_dimension_caches(cols: false) # the cells made again too (it drops @last_visible_key)
      commit_line_sizes
    end

    # Set custom column width (in frame_height multiples)
    def col_width(col : Int32, width : Float64)
      @col_widths[col] = width
      invalidate_dimension_caches(rows: false) # caches only — see row_height
      commit_line_sizes
    end

    # Lightweight drag setters: update size without mark_needs_layout.
    # Used during interactive resize drag for O(1) per-move instead of O(n) rebuild.
    # Caller must follow with update_visible_cells + mark_needs_render.
    protected def set_col_width_for_drag(col : Int32, width : Float64)
      old_px = col_width_pixels(col).to_i32
      @col_widths[col] = width
      @cached_total_width = nil
      invalidate_dimension_caches(rows: false)
      @resize_pending_shift_px += col_width_pixels(col).to_i32 - old_px
    end

    protected def set_row_height_for_drag(row : Int32, height : Float64)
      old_px = row_height_pixels(row).to_i32
      @row_heights[row] = height
      @cached_total_height = nil
      invalidate_dimension_caches(cols: false)
      @resize_pending_shift_px += row_height_pixels(row).to_i32 - old_px
    end

    # Get row height (in frame_height multiples)
    def get_row_height(row : Int32) : Float64
      @row_heights[row]
    end

    # Get column width (in frame_height multiples)
    def get_col_width(col : Int32) : Float64
      @col_widths[col]
    end

    # === STICKY HELPERS ===

    # The sticky counts as CONTENT SIZING must read them — 0 when EVERY line is sticky.
    #
    # `derive_sticky_count` counts the trailing scroll-order entries that form {0..N-1}, and on a
    # small grid that is all of them: two columns order as [1, 0], so both qualify and the count
    # equals the column count (field report 2026-09-02: `sticky=(1,2)` on a `cols=2 rows=1` grid,
    # every width left untouched — the mode had disabled itself).
    #
    # For stickiness that is a fine answer: it means nothing scrolls. But the exclusion exists
    # because a pinned line cannot be scrolled TO while the rest of the grid moves — and where
    # nothing moves at all, there is no unreachable region to protect. So sizing treats an
    # all-sticky grid as having no sticky lines, and a cell too wide for it is cut and marked like
    # any other. Only a grid that genuinely has both kinds gets the exclusion.
    private def sizing_sticky_col_count : Int32
      count = sticky_col_count
      count < @cols.get ? count : 0
    end

    private def sizing_sticky_row_count : Int32
      count = sticky_row_count
      count < @rows.get ? count : 0
    end

    # Derive sticky count from scroll_order tail.
    # Elements at the end of scroll_order that form a contiguous set {0, 1, ..., N-1}
    # are considered sticky (they scroll out last and render at fixed positions).
    # scroll_order is the sole mechanism for stickiness — there is no separate sticky flag.
    private def derive_sticky_count(scroll_order : Array(Int32)) : Int32
      count = 0
      sticky_set = Set(Int32).new
      scroll_order.reverse_each do |idx|
        test_set = sticky_set.dup
        test_set.add(idx)
        if test_set == (0...test_set.size).to_set
          sticky_set = test_set
          count = test_set.size
        else
          break
        end
      end
      count
    end

    # Derive number of sticky rows from row scroll_order (cached to avoid repeated allocation)
    def sticky_row_count : Int32
      @cached_sticky_row_count ||= if adapter = @adapter
        row_order, _ = adapter.get_scrollorder
        scroll_order = @cached_row_scroll_order || row_order
        derive_sticky_count(scroll_order)
      else
        0
      end
    end

    # Derive number of sticky columns from col scroll_order (cached to avoid repeated allocation)
    def sticky_col_count : Int32
      @cached_sticky_col_count ||= if adapter = @adapter
        _, col_order = adapter.get_scrollorder
        scroll_order = @cached_col_scroll_order || col_order
        derive_sticky_count(scroll_order)
      else
        0
      end
    end

    # Calculate total pixel height of sticky rows
    # The whole-pixel sizes cells are PLACED with (a line's pitch, truncated) - the one quantization of a size:
    # the sticky extents, the cumulative arrays and every cell position are sums of these, so a band edge and the
    # cells beside it agree however fractional a width is (content-fitted widths are).
    def placed_col_sizes : Array(Int32)
      @cached_col_sizes ||= (0...@cols.get).map { |c| col_width_pixels(c).to_i32 }
    end

    def placed_row_sizes : Array(Int32)
      @cached_row_sizes ||= begin
        # perf-audit: this O(total rows) rebuild fires on ANY dimension-cache invalidation, including
        # a COLUMN resize (invalidate_dimension_caches clears row sizes too) — visible cells constant.
        Counters.row_cache_rebuild_rows &+= @rows.get
        (0...@rows.get).map { |r| row_height_pixels(r).to_i32 }
      end
    end

    # Each line's start, as placed: prefix sums of the placed sizes, in physical order.
    def placed_col_cum : Array(Int32)
      @cached_col_physical_cum ||= placed_col_sizes.accumulate(0) { |a, b| a + b }
    end

    def placed_row_cum : Array(Int32)
      @cached_row_physical_cum ||= placed_row_sizes.accumulate(0) { |a, b| a + b }
    end

    # The whole scroll the grid PAINTS with, per axis: the content layer composites at the floor of the scroll
    # (buffer_origin is whole), and the sticky pass moves the headers by the same value - one quantization, which
    # every position derived from the scroll reads. Read from the two axis Sources write_scroll derives (tracked and
    # gated): a node that reads it re-derives on a whole-pixel step only, never on a sub-pixel one.
    def painted_scroll : Vec2
      Vec2.new(@scroll_x.get, @scroll_y.get)
    end

    # Where line `i` is laid out (unscrolled), in the matrix's own space: past the ruler, at its placed start.
    def placed_col_start(col : Int32) : Float64
      ruler_col_width_pixels + placed_col_cum[col]
    end

    def placed_row_start(row : Int32) : Float64
      ruler_row_height_pixels + placed_row_cum[row]
    end

    # Where column `col` is painted, in the matrix's own space: {its left edge, its pitch}. A sticky column holds
    # still; any other moves by painted_scroll. The one LINE rule - the sticky pass, its check
    # and the cursor band all place a line through it (a merged span is placed by StickyMath.compound_axis, and
    # cells are asked through painted_rect).
    def painted_col(col : Int32) : {Float64, Float64}
      start = placed_col_start(col)
      {col < sticky_col_count ? start : start - painted_scroll.x, placed_col_sizes[col].to_f64}
    end

    def painted_row(row : Int32) : {Float64, Float64}
      start = placed_row_start(row)
      {row < sticky_row_count ? start : start - painted_scroll.y, placed_row_sizes[row].to_f64}
    end

    # A region of the grid - a cell box, a merged box, a drag box: its {top-left, bottom-right} cells.
    alias Region = Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))

    # WHAT OF A REGION IS PAINTED, in the matrix's own space - the one answer for anything placed on cells (the
    # drag ghost and decal, the change glow, the cursor-cell flash, the Driver's aim, cell_screen_position). Asked
    # of the placed cells themselves, never re-derived from sizes: every active cell whose box meets the region
    # contributes its painted rect - its bounds (a sticky cell's already hold the scroll, a pinned span's its
    # slice; a content cell's less painted_scroll), grown by the grid gap on the far edges when `pitch` (the line
    # pitch the gap belongs to - what the ghost, decal and glow cover), CLIPPED to the region its layer shows
    # (a content cell: the viewport minus the sticky bands over it). The union of what is left; nil when nothing
    # is. So "painted" is the VISIBLE part - a half-scrolled cell's half, a record box's cells on screen (the
    # active set covers the viewport and more, so that part is complete).
    def painted_rect(region : Region, pitch : Bool = true) : Rect?
      clips = painting_regions
      found = nil.as(Rect?)
      @active_cells.each do |key, cell|
        next unless regions_meet?(get_bounding_box(key), region)
        next unless rect = cell_painted_rect(cell, clips, pitch)
        found = found ? found.union(rect) : rect
      end
      found
    end

    # painted_rect of every painted cell box, in ONE pass (for the painters that mark many boxes a frame).
    def painted_rects(pitch : Bool = true) : Hash(Region, Rect)
      clips = painting_regions
      rects = {} of Region => Rect
      @active_cells.each do |key, cell|
        next unless rect = cell_painted_rect(cell, clips, pitch)
        box = get_bounding_box(key)
        rects[box] = (had = rects[box]?) ? had.union(rect) : rect
      end
      rects
    end

    private def regions_meet?(a : Region, b : Region) : Bool
      a[0][0] <= b[1][0] && b[0][0] <= a[1][0] && a[0][1] <= b[1][1] && b[0][1] <= a[1][1]
    end

    # Each layer's showing region in the matrix's space (the chrome ScrollView's sticky_regions, which the
    # layers' own rects come from), keyed by the layer.
    private def painting_regions : Hash(Layer, Rect)
      regions = {} of Layer => Rect
      return regions unless sv = @content_scroll_view
      at = sv.bounds.position
      shown = sv.sticky_regions
      place = ->(r : Rect) { Rect.new(r.x + at.x, r.y + at.y, r.width, r.height) }
      @content_layer.try { |l| regions[l] = place.call(shown[:content]) }
      sv.sticky_row_layer.try { |l| regions[l] = place.call(shown[:row]) }
      sv.sticky_col_layer.try { |l| regions[l] = place.call(shown[:col]) }
      sv.sticky_corner_layer.try { |l| regions[l] = place.call(shown[:corner]) }
      regions
    end

    private def cell_painted_rect(cell : Widget, clips : Hash(Layer, Rect), pitch : Bool) : Rect?
      b = cell.bounds
      return nil if b.width <= 0 || b.height <= 0 # parked, or wholly behind a band
      return nil unless (layer = cell.render_layer) && (clip = clips[layer]?)
      shift = layer.same?(@content_layer) ? painted_scroll : Vec2.zero
      gap = pitch ? grid_spacing.to_f64 : 0.0
      Rect.new(b.x - shift.x, b.y - shift.y, b.width + gap, b.height + gap).intersection(clip)
    end

    # Height of the sticky rows, as placed
    def sticky_row_height_pixels : Float64
      count = sticky_row_count
      return 0.0 if count <= 0
      placed_row_sizes.first(count).sum.to_f64
    end

    # Width of the sticky columns, as placed
    def sticky_col_width_pixels : Float64
      count = sticky_col_count
      return 0.0 if count <= 0
      placed_col_sizes.first(count).sum.to_f64
    end

    # Ruler dimensions in pixels (0 if rulers hidden)
    # A ruler is a whole number of pixels - every cell sits past it, so a fractional ruler (frame_height carries
    # float noise at some zooms: 22.000000000000004) would place content and sticky cells a fraction apart.
    def ruler_row_height_pixels : Float64
      show_rulers ? PixelSnap.snap(RULER_ROW_HEIGHT * frame_height) : 0.0
    end

    def ruler_col_width_pixels : Float64
      show_rulers ? PixelSnap.snap(RULER_COL_WIDTH * frame_height) : 0.0
    end

    # === COMPOUND/MERGED CELLS ===

    # Get bounding box for a cell
    # Non-merged cells return themselves as the bounding box
    # ONE owner for the ink rule, run once per frame from `pre_render_flush`.
    #
    # Exactly one line straddles the band's leading edge, which is what makes the rule
    # overlap-free and what bounds its cost: only that line's cells carry a band, so only they
    # re-render while it straddles. Everything else keeps `nil` and is untouched — no per-frame
    # scan of the visible set, and no cell that is not moving pays anything.
    #
    # Cells on the CONTENT layer take part too. Their BOX stays in content space (that is the
    # viewport cache's validity condition); only the ink inside it moves, which the layer already
    # decides per widget. Leaving them out would make the rule depend on stickiness — a
    # distinction the user cannot see and did not ask for.
    @ink_bands_changed : Bool = false
    # Instrumentation: flushes whose ink rule (update_ink_regions) found a cell's ink moved - a spec's "no ink moved"
    class_property ink_changes : Int64 = 0
    # The LINE SPAN a COMPOUND cell names, in screen coordinates — nil for a cell that names a
    # single line, whose region is simply its own box. This is the test for WHICH KIND of region a
    # cell gets, not for whether it is held: both kinds are, differently (PrimitiveBuilder#
    # centred_in). Placing a compound's label from the span rather than the box is what keeps it
    # from inheriting the box's threshold — "a" moved 88px for 1px of scroll before this.
    #
    # NOT the same question as "is the box pinned" — that is what `span != box` answers, and it is
    # true for only the 2 currently-shifted compounds out of 325 live cells, so it silently drops
    # every unpinned compound header (measured; it broke I2 for `cell:r2c`).
    private def line_span(key : Tuple(Int32, Int32), w : Widget,
                          box_top : Float64) : Tuple(Float64, Float64)?
      bounding = get_bounding_box(key)
      lo_r, hi_r = bounding[0][0], bounding[1][0]
      cum = @cached_row_physical_cum
      return nil unless cum && lo_r != hi_r && hi_r + 1 < cum.size
      # Minus the gutter, because that is how every BOX in this grid is sized (pitch minus
      # grid_spacing, see the passes). Without it the span is a gutter taller than the box the
      # label is drawn in, so the label can land outside that box and be clipped there — measured
      # on the real pivot at scroll 52: label y=427.4 against a box of 388.4..425.4. Matching the
      # box's own convention keeps the label inside it without clamping to the box, which would
      # reimport the very threshold placing from the span exists to escape.
      {painted_row(lo_r)[0], (cum[hi_r + 1] - cum[lo_r]).to_f64 - grid_spacing}
    end

    # nil only when the rule can do NOTHING to this cell, which is a real condition rather than a
    # perf heuristic: a region wholly inside the band is already visible, and one no taller than a
    # line gives the band nothing (`hold`). Three earlier gates tried to be cleverer than this and
    # each broke placement; this one withdraws exactly where the rule leaves content where it sits.
    #
    # A COMPOUND always carries one wherever it sits: its label is placed from the SPAN it names,
    # so losing the region would switch it to being placed against its box and jump (I1 caught that
    # as `cell:r1a`, 6px for 1px of scroll).
    #
    # The repaint cost this used to carry is NOT paid here — it is skipped below, per cell that can
    # show nothing. Keeping the two separate is what let the gate go back to being honest.
    private def ink_region_for(compound : Bool, span_top : Float64, span_size : Float64,
                               box_top : Float64, lo : Float64, hi : Float64,
                               pinned : Bool, hold : Float64) : Widget::InkRegion?
      return nil unless span_size > 0.0
      # A cell no taller than one line is inert at ANY band: centred_in gives it nothing to move by, so it carries no
      # region at all - the plain path places it, as at rest, and the band's edge cuts it where it sits (UC-5) -
      # with no per-frame repaint.
      inert = (span_top >= lo && span_top + span_size <= hi) || span_size <= hold + 0.0001
      # A COMPOUND keeps its region even when it looks inert. Withdrawing it for one whose box
      # already IS its span was tried on 2026-09-11 — placement is provably identical there, and
      # the specs confirmed it — and it bought 0.10ms of a 15.8ms frame, which is noise, while
      # adding a branch to a per-cell per-frame path. The extra repaints are NOT compounds placing
      # ink where it already was: primitives were 503 either way. They are cells whose ink genuinely
      # moves as the band edge crosses them, which is what the rule is for.
      return nil if inert && !compound
      Widget::InkRegion.new(span_top - box_top, span_size, lo - box_top, hi - box_top, hold, compound, pinned)
    end

    # Tell each visible cell which region it places ink in, once per frame.
    #
    # A region is relative to a moving box, so every carrier changes on a scroll frame. Only the
    # ones that can be SEEN are repainted (see the skip below); the off-screen two-thirds are not.
    # SFML demo, 1400x900 with sticky headers: 18.2ms per scroll frame and 55 widgets, from 31.9ms
    # and 160 — 55 fps against 31. The rest is visible cells whose ink really did move.
    protected def update_ink_regions : Bool
      changed = false
      ruler_h = ruler_row_height_pixels
      lo = ruler_h + sticky_row_height_pixels # the strip's bottom edge IS the content band's top
      hi = bounds.height
      hold = line_extent

      @active_cells.each do |key, w|
        row, col = key
        content_cell = row >= sticky_row_count && col >= sticky_col_count
        box_top = w.bounds.y - (content_cell ? painted_scroll.y : 0.0) # where it is painted (line_span's basis)
        span = line_span(key, w, box_top)
        span_top, span_size = span || {box_top, w.bounds.height}
        # THE BAND IS THE ONE THIS CELL LIVES IN. A pinned row is held in the strip ABOVE the
        # scrolling area, so measuring it against the scrolling band — which by construction
        # starts where the strip ends — said every one of its cells was entirely outside what can
        # be seen, and the hold answered the only way it can: ink pinned to the cell's far edge.
        # A short value in a row made tall by a multi-line neighbour then sat on the row's bottom
        # edge (field report 2026-09-21, which reached it through a one-row grid that derived as
        # all-sticky; a header row pinned on purpose does it with no degenerate order at all).
        # Clipped by the viewport for the same reason the content band is: a strip taller than
        # the matrix can only be seen as far as the matrix goes.
        band_lo, band_hi = row < sticky_row_count ? {ruler_h, {lo, hi}.min} : {lo, hi}
        # THE FACT, from the grid: a compound on a sticky COLUMN that is not in a sticky row has
        # its Y box positioned and clipped by StickyMath.compound_axis (sticky_reposition.cr:110),
        # which is what "pinned" means. Derived here rather than recorded by the sticky pass,
        # because the sticky pass runs both before and after this one in different frames, so a set filled by it
        # would be a frame stale half the time.
        pinned = !span.nil? && col < sticky_col_count && row >= sticky_row_count
        region = ink_region_for(!span.nil?, span_top, span_size, box_top, band_lo, band_hi, pinned, hold)
        next if w.ink_region == region
        w.ink_region = region
        # Repainted when the cell's INK ACTUALLY MOVES A PIXEL -- not when its region changes.
        #
        # A region is restated against a moving box on every frame of a scroll, so it differs for
        # almost every carrier; the placement derived from it usually does not, because it is
        # clamped. Measured on one scroll frame of the 100-row fixture: 126 active cells, 96 with a
        # changed region and unmoved ink, 12 moved and in the band, 6 moved while OUTSIDE it.
        #
        # Those 6 are the defect this replaces. The test was "outside the band, so it shows nothing
        # and a stale cache cannot be observed" -- true of the SCREEN, false of the CACHE. The
        # content layer's buffer is the viewport plus `cache_extent` on each side, and a scroll inside
        # it runs no pass (a recenter MOVES it), preserving pixels without re-rendering the cells they
        # came from. A cell that left the band with its ink moved keeps the old pixels, and they come
        # back into view.
        #
        # Asking the WIDGET is what makes this affordable: only it knows its content height, and
        # the answer is one pixel comparison rather than a repaint, derived from what it last drew (a
        # cell that placed no ink answers false). `nil` means it cannot say (no new region), and then
        # the cell is repainted -- the safe direction.
        moved = w.ink_moves_under?(region)
        next if moved == false
        # The transient signal only: the mark re-derives the primitives and the cell's layer repaints it (its record
        # sees the new output) - so the cache never has to be dropped explicitly, and a dropped cache that nothing
        # repaints is a stranded cell.
        w.mark_needs_render
        changed = true
      end

      log_placement(lo, hi, changed)
      changed
    end

    # CRYMBLE_PLACEMENT_LOG=1 — the fingerprint for a placement report no fixture reproduces.
    # Box top, box height and the ink offset inside it discriminate the three candidates: a
    # changing box height is auto-size re-fitting, a moving box top with a constant offset is the
    # row moving, and a changing offset is the rule. It found the resize jump in four seconds
    # after an hour of guessing.
    private def log_placement(lo : Float64, hi : Float64, changed : Bool) : Nil
      return unless Diagnostics.placement_log?
      banded = @active_cells.count { |_, w| w.ink_region }
      STDERR.puts "[place] cells=#{@active_cells.size} banded=#{banded} changed=#{changed} " \
                  "band=#{lo.round(1)}..#{hi.round(1)} vp_h=#{bounds.height.round(1)} " \
                  "scroll=#{@shown_scroll.y.round(1)}"
      # SCREEN y, so these can be compared with what is on the glass: a content cell's bounds are
      # in the scroll view's content space and a sticky cell's are already the screen.
      @active_cells.each do |key, w|
        # Placed for the log, not drawn: the cell's remembered ink stays what the frame drew
        texts = PrimitiveBuilder.not_drawing { w.to_primitives(w.bounds) }.select(DrawText)
        next if texts.empty?
        t = texts.first
        next unless key[0] < 3 || texts.size > 1 || t.text.includes?('\n')
        content = key[0] >= sticky_row_count && key[1] >= sticky_col_count
        top = w.absolute_bounds.y - (content ? painted_scroll.y : 0.0)
        STDERR.puts "  cell #{key[0]},#{key[1]} screen_ink=#{(top + t.position.y).round(1)} " \
                    "box=(#{top.round(1)},h#{w.bounds.height.round(1)}) ink=+#{t.position.y.round(1)} " \
                    "lines=#{texts.size} region=#{w.ink_region.inspect} " \
                    "text=#{t.text.gsub('\n', "\\n")[0, 12].inspect}"
      end
      # ...and the RULER's own numbers, half of every "these are not on one line" report and
      # missing from this log entirely until #88.
      {row_ruler_widget, col_ruler_widget}.each do |rw|
        next unless rw
        PrimitiveBuilder.not_drawing { rw.to_primitives(rw.bounds) }.each do |p|
          next unless p.is_a?(DrawText)
          next if p.text.empty?
          STDERR.puts "  ruler #{p.text.inspect} screen_ink=#{(rw.absolute_bounds.y + p.position.y).round(1)}"
        end
      end
    end

    def get_bounding_box(cell : Tuple(Int32, Int32)) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
      if adapter = @adapter
        adapter.cell_get_bounding_box(cell[0], cell[1])
      else
        {cell, cell}
      end
    end

    # Get top-left cell of merged region (static, ignores scroll state)
    def get_top_left_cell(cell : Tuple(Int32, Int32)) : Tuple(Int32, Int32)
      get_bounding_box(cell)[0]
    end

    # Dynamic handle cell: first VISIBLE cell of a merged region.
    # When the top-left scrolls out, the first visible row/col takes over.
    # Finds a merged region's first visible constituent via ShiftedSet (O(1) membership).
    # Returns nil if the merged region is entirely invisible.
    def dynamic_handle_cell(cell : Tuple(Int32, Int32),
                            shifted_rows : ShiftedSet,
                            shifted_cols : ShiftedSet) : Tuple(Int32, Int32)?
      bounding = get_bounding_box(cell)
      min_row = bounding[0][0]
      min_col = bounding[0][1]

      # First visible row/col at or after the bounding box start — O(shifted run)
      handle_row = Widgets::VirtualMatrix::StickyMath.first_visible_at_or_after(min_row, shifted_rows, @rows.get)
      handle_col = Widgets::VirtualMatrix::StickyMath.first_visible_at_or_after(min_col, shifted_cols, @cols.get)

      # -1 means no visible element at or after this index
      return nil if handle_row == -1 || handle_col == -1

      # Only valid if the handle is within the bounding box
      max_row = bounding[1][0]
      max_col = bounding[1][1]
      return nil if handle_row > max_row || handle_col > max_col

      {handle_row, handle_col}
    end

    # The key the widget showing `cell` lives under in @active_cells (MATRIX_LAWS, "Cells"): the cell itself; a sticky
    # merge's top-left (its permanent key); a content merge's dynamic handle - its first constituent not scrolled out,
    # by the shifted rows and columns `shifted` (default: those the current keys were made with). Nil when no part of a
    # content merge is visible, or there are no keys. O(the shifted run inside the box), never a scan of the cells.
    private def widget_key(cell : Tuple(Int32, Int32),
                           shifted : {ShiftedSet, ShiftedSet}? = @keyed_shifted) : Tuple(Int32, Int32)?
      bounding = get_bounding_box(cell)
      return cell if bounding[0] == bounding[1]
      return bounding[0] if bounding[0][0] < sticky_row_count || bounding[0][1] < sticky_col_count
      shifted.try { |(rows, cols)| dynamic_handle_cell(cell, rows, cols) }
    end

    # Whether `widget` lies in one of the cells in view (Widget#holds_cell?: the keyboard reaches it through this grid)
    def holds_cell?(widget : Widget) : Bool
      return false unless node = widget.find_ancestor(self_too: true, &.parent.same?(self))
      @active_cells.each_value.any?(&.same?(node))
    end

    # The widget that shows `cell` - any constituent of a merged cell names it. Nil when none is instantiated.
    def widget_showing(cell : Tuple(Int32, Int32)) : Widget?
      widget_key(cell).try { |key| @active_cells[key]? }
    end

    # A cell's rank among this grid's own (Widget#tree_place: tree order) is its place in the grid - row, then column -
    # not its index in the list, which is the order cells came into view (a row scrolled out and back would go last):
    # after the chrome and an unlisted child, as many as the cells in view before it (no row x column product: no
    # overflow). O(cells in view), asked only for a chord two widgets of one context show.
    protected def rank_of(child : Widget) : Int32
      @active_cells.each do |key, cell|
        return @children.size + 1 + @active_cells.count { |other, _| other < key } if cell.same?(child)
      end
      super
    end

    # Check if cell is the dynamic handle of its merged region
    def is_dynamic_handle_cell?(cell : Tuple(Int32, Int32),
                                shifted_rows : ShiftedSet,
                                shifted_cols : ShiftedSet) : Bool
      cell == dynamic_handle_cell(cell, shifted_rows, shifted_cols)
    end

    # === CELL ACCESSORS ===

    # Expose active_cells for testing (read-only)
    # A matrix scrolls its CONTENT cells as a ScrollView does its content: they keep their laid-out bounds and
    # their layer composites shifted - which is why a cell editor's popup opened at the unscrolled place until
    # this existed (Wolfgang, double-click on a horizontally scrolled grid). Its STICKY cells it moves itself:
    # sticky_reposition rewrites their bounds screen-relative on every scroll, and
    # their layers composite unshifted, so they are painted AT their bounds and shift by nothing - the rulers too
    # (fixed bands that draw their numbers shifted inside). Subtracting the scroll there as well placed every
    # header's dropdown and ghost a scroll away. Their bounds lag a scroll until that pass - and
    # so do their pixels, so the two agree in every frame.
    # O(1), off `sync_cells_to_layers`' routing: the layer a child is painted into IS the answer. A child with no
    # render_layer is not painted by this matrix at all (its inner ScrollView, its overlays).
    def paint_shift_for(child : Widget) : Vec2
      return Vec2.zero unless layer = child.render_layer
      layer.same?(@content_layer) ? @shown_scroll : Vec2.zero
    end

    # A cell shows within the layer that paints it (the content viewport, or the sticky band / corner it sits
    # in - a cell not yet placed in one, the content layer); the chrome ScrollView (sticky bands, scrollbars) is
    # not clipped by the matrix
    def clip_for(child : Widget) : Rect?
      return nil if child.same?(@content_scroll_view)
      child.painting_layer.try(&.bounds)
    end

    # An ancestor's collapse (a TreeNode section closing) zeros this grid and its cells DIRECTLY, without its
    # perform_layout, so on re-expand the visible-index key is unchanged and update_visible_cells' early exit would
    # leave the cells at 0×0 - a blank body. The next update re-runs the creation loop, which re-lays-out every
    # zeroed cell. (A cell of zero size is otherwise legal - a 0-height row - so the cells' sizes cannot tell.)
    def zero_bounds!
      super
      note_cells_placed # the cells were zeroed with it
      @last_visible_key = nil
      {% if flag?(:cache_validation) %} @placed_for = nil {% end %} # the cells were moved behind the sticky pass, rightly
    end

    # A cell pairs with its entry of the pass before by what it stands for, on the content layer and on the sticky
    # bands (the chrome ScrollView asks here): the {row, col} of its merged region's top-left (@damage_keys), bit 63
    # set so it never meets an index key; a chrome widget (a ruler on a band, an overlay on its layer) by its role
    # (chrome_role_key, bit 62). O(1); any other widget (none is expected) falls back to its index (that fallback is a
    # contract gap of its own, not counted).
    def damage_key(child : Widget, index : Int32) : UInt64
      @damage_keys[child]? || chrome_role_key(child) || super
    end

    # The key namespace of the matrix's chrome (the rulers and the overlays): never a cell's (bit 63) nor an index
    RULER_KEY_BIT = 1_u64 << 62

    # A chrome widget's key - its role, so a rebuild's new ruler meets the one it replaces - or nil
    private def chrome_role_key(child : Widget) : UInt64?
      each_chrome { |widget, _, role| return RULER_KEY_BIT | role.to_u64 if child.same?(widget) }
      nil
    end

    # The scroll the sticky bands' cells are painted at, per band: its axis of painted_scroll - the row band moves in
    # x, the column band in y, the corner not at all (and nothing else this matrix fills does). The chrome
    # ScrollView, the bands' owner, asks here; a band's pass SLIDES its buffer by the change (LayerRenderer#render_damage).
    def painted_scroll_for(layer : Layer) : {Int32, Int32}
      return super unless sv = @content_scroll_view
      if layer.same?(sv.sticky_row_layer)
        {PixelSnap.whole(painted_scroll.x, "painted_scroll.x"), 0}
      elsif layer.same?(sv.sticky_col_layer)
        {0, PixelSnap.whole(painted_scroll.y, "painted_scroll.y")}
      else
        super
      end
    end

    private def damage_key_for(row : Int32, col : Int32) : UInt64
      (1_u64 << 63) | (row.to_u64 << 32) | col.to_u64
    end

    def active_cells : Hash(Tuple(Int32, Int32), Widget)
      @active_cells
    end

    # === ADAPTER METHODS ===

    # Bind invalidation callbacks so adapter can push changes to this matrix
    private def bind_adapter_invalidation(adapter)
      adapter._bind_invalidation(
        on_cell: ->(row : Int32, col : Int32) {
          @pending_cell_invalidations << {row, col}
          mark_needs_render
          Widget.app?.try &.register_input_flush(self) # applied before the next input, painted or not
          nil
        },
        on_all: ->{
          @pending_invalidate_all = true
          # Clear proxy focus immediately — cell widgets will be destroyed during
          # flush_invalidate_all. Without this, the proxy edit points to a
          # dead widget between invalidation and next render.
          clear_proxy_focus
          # A render, not a layout: the flush lays the matrix out itself when the reload moved its lines
          # (lay_out_moved_lines) - a layout before it would run on the lines the reload replaces
          mark_needs_render
          # Rows, columns and the edit proxy are stale until the flush: input queued behind this
          # announce must wait for that frame (EventBatch), and that frame must apply it even if this
          # grid does not paint (App#finish_frame).
          Widget.app?.try &.request_frame_before_input(self)
          nil
        }
      )
    end

    # === LAYER ACCESSORS ===

    def layer : Layer?
      @content_layer
    end

    # The chrome ScrollView's sticky bands and scrollbars composite over every cell - over the layers a cell
    # owns too (both are painted into the content layer).
    def ranks_children? : Bool
      true
    end

    def composite_rank(owner : Widget) : Int32
      owner.same?(@content_scroll_view) ? 1 : 0
    end

    # Auxiliary layers this matrix owns beyond its primary content layer
    # (@content_layer, returned by #layer): the cursor band + drag decal overlays.
    # Published for Layer.composite_order (the each_owned_layer protocol) so
    # a new matrix overlay can't be silently missed by the render pass. (The
    # scrollbar/sticky layers belong to the inner @content_scroll_view child, not
    # this matrix, and are collected through the child recursion.)
    def each_owned_layer(& : Layer ->)
      @cursor_overlay_layer.try { |l| yield l }
      @drag_overlay_layer.try { |l| yield l }
    end

    # Pull-based layer bounds: the content and the overlays stand on the cells' area - the matrix's box less the bars'
    # room - at the matrix's place. The area is its layout's (perform_layout: effective_content_size), derived once
    # there, never per pull: every change of what it is derived from lays the matrix out - its box, the lines
    # (lay_out_moved_lines; a fill grid's drag moves land at the release, a content-sized grid's at each move's
    # commit), the shrink mode (its measure's input).
    def compute_bounds_for_layer(layer : Layer) : Rect
      Rect.new(absolute_bounds.position, @cells_area)
    end

    # The cells' area of the last layout (compute_bounds_for_layer)
    @cells_area : Size = Size.zero

    # content_layer / cursor_overlay_layer accessors are generated by reconcile_property.

    # Removed: sticky_col_header_layer, sticky_row_header_layer, sticky_corner_layer
    # Headers are now data cells rendered via adapter cell_paint with styling

    # Returns the ScrollView used for scrollbar chrome
    def content_scroll_view : ScrollView?
      @content_scroll_view
    end

    # === LAYOUT ===

    # When true, measure() returns the intrinsic size of all cells + rulers
    # instead of filling the parent's constraint. For embedded VMs in a
    # vstack / tree_node where VM shouldn't take over the whole panel.
    reactive_property shrink_to_content : Bool = false
    # Upper bound on VM height — pairs with shrink_to_content. When the
    # intrinsic content height exceeds this cap, VM sizes to the cap and
    # the vertical scrollbar becomes active.
    reactive_property max_height : Float64? = nil

    # The measure's plan: the size and whether the rulers are shown (their room comes off the cells' area). ONE
    # computation, kept (KeptPlans). A shrink_to_content measure reads the line sizes through their getters, which
    # read the commit: every path writing the sizes in place commits them once they are final (a release, a setter,
    # a flush whose lines moved), which tells the matrix.
    private record MatrixPlan, size : Size, rulers : Bool

    kept_plans plans : MatrixPlan


    def perform_measure(constraints : BoxConstraints) : Size
      @plans.fetch(plan_key(constraints)) { MatrixPlan.new(matrix_size(constraints), show_rulers) }.size
    end

    private def matrix_size(constraints : BoxConstraints) : Size
      if shrink_to_content
        # Intrinsic size: VM's own total_content_{width,height}, the width plus the vertical bar's gutter (so
        # clip_content_width hands the ScrollView exactly total_content_width), the height capped by max_height and
        # the parent. Mirrors col_width_pixels / row_height_pixels which add grid_spacing per cell.
        fh = frame_height
        gs = grid_spacing
        intrinsic_h = ruler_row_height_pixels + row_heights.sum { |h| gs + h * fh }
        intrinsic_w = ruler_col_width_pixels + col_widths.sum { |w| gs + w * fh }
        # Reserve scrollbar-column width so the right-most cell isn't
        # clipped by the internal ScrollView's vertical scrollbar when
        # content overflows vertically. Cheap to always reserve it — the
        # scrollbar layer is inert when not needed.
        intrinsic_w += ScrollView::SCROLLBAR_WIDTH
        # Width: size to content, capped at the available constraint. When the
        # panel is narrower than the content the matrix CLIPS — columns keep
        # their natural, readable width and the right-most ones are cut off
        # (horizontal scrolling/scrollbar is disabled in this mode; see
        # horizontal_clip?). Scaling columns down to fit was tried and rejected:
        # it renders cells as unreadable slivers, and doing it in measure()
        # corrupted the authored @col_widths. @col_widths is never mutated here.
        width = constraints.max_width.finite? ? Math.max(0.0, Math.min(intrinsic_w, constraints.max_width)) : intrinsic_w
        # Height: cap at optional max_height AND the parent's constraint.
        max_h = max_height
        capped_h = max_h ? Math.min(intrinsic_h, max_h) : intrinsic_h
        height = constraints.max_height.finite? ? Math.min(capped_h, constraints.max_height) : capped_h
        Size.new(width, height)
      else
        # Fill available space (legacy default).
        width = constraints.max_width.finite? ? constraints.max_width : 400.0
        height = constraints.max_height.finite? ? constraints.max_height : 300.0
        Size.new(width, height)
      end
    end

    # A virtual grid scrolls, so its content floor is the ruler/header + ONE data row — not the
    # greedy fill its measure returns. (A shrink_to_content VM already sizes to content, so its
    # measure-based default IS its min.) Mirrors row_height_pixels' per-row sizing.
    def perform_min_intrinsic_height(width : Float64) : Float64
      return super if shrink_to_content
      # ONE DEFAULT ROW, never row 0's actual height. The floor exists so a grid cannot collapse to
      # nothing; reading the real size made it follow CONTENT, and a 60-line value in row 0 then
      # drove the floor to 888px — WindowPanel grows a panel to its content floor, so the Shape got
      # taller instead of scrolling and the matrix's own scrollbar went off-screen with it.
      # A row taller than the viewport is exactly the case that must scroll, not the case that must
      # fit.
      first_row = rows > 0 ? grid_spacing + DEFAULT_ROW_HEIGHT * frame_height : 0.0
      ruler_row_height_pixels + first_row
    end

    # The WIDTH dual: a virtual grid scrolls, so its width floor is the ruler/header col + ONE data column
    # — not the greedy fill its measure returns. (A shrink_to_content VM sizes to content → measure IS its
    # min, so defer to super, mirroring the height guard.) No sticky-col reservation (mirrors the height
    # min's no-sticky-row) and no scrollbar reservation, keeping the dual symmetric.
    def perform_min_intrinsic_width(height : Float64) : Float64
      return super if shrink_to_content
      # The dual, same reason: measured 3414px of floor in a 1400px window from one content-sized
      # first column, which laid the ScrollView out wider than the screen and put its scrollbar
      # where nothing could click it (hit_test returned nil at the visible bottom edge).
      first_col = cols > 0 ? grid_spacing + DEFAULT_COLUMN_WIDTH * frame_height : 0.0
      ruler_col_width_pixels + first_col
    end

    def perform_layout(constraints : BoxConstraints, position : Vec2)
      {% if flag?(:verify_bounds) || flag?(:cache_validation) %}
        # One list: an active cell is this matrix's child - another parent taking it (add_child moves it) leaves the
        # matrix showing a cell it no longer holds
        @active_cells.each_value do |cell|
          next if cell.parent.same?(self)
          raise "an active cell (#{cell.class.name}##{cell.id}) of matrix #{id} has another parent: a cell is shown by one matrix at a time"
        end
      {% end %}
      handle_zoom_change
      committed_line_sizes # the cells are placed by these
      measured = measure(constraints)
      plan = @plans.for_layout(plan_key(constraints))
      @bounds = Rect.new(position, measured)

      content_x = absolute_bounds.x
      content_y = absolute_bounds.y
      full_width = @bounds.width
      full_height = @bounds.height
      lines = line_geometry(measured)
      @cells_area = lines.cells_area
      content_width, content_height = @cells_area.width, @cells_area.height
      setup_content_layer(content_x, content_y, content_width, content_height)
      setup_overlay_layers(Rect.new(content_x, content_y, content_width, content_height))
      setup_scroll_view(lines)
      clamp_shown_scroll
      show_scroll

      # No band is marked here: a band repaints what its widgets change (a cell placed or re-derived, a ruler whose
      # axis moved - its record), and a resize of it damages what the resize exposed (LayerRenderer#prepare_layers)
      # - so a layout that moves nothing in a band repaints none.
      place_chrome(plan.rulers)
      if plan.rulers
        # A RULER NUMBER IS PLACED AGAINST THE VIEWPORT'S EXTENT (ruler_widget.cr, draw_labels),
        # so a size change moves it — and marking the sticky layers above does NOT achieve that,
        # whatever its comment says: a layer re-renders from the widgets' CACHED primitives, which
        # still hold the placement computed at the old size. Shrinking the panel therefore left a
        # pinned row's number where it sat when the panel was tall, while the cells beside it
        # re-placed into the band that was left — `update_ink_regions` repaints a cell whose ink
        # moves, and nothing did the same for the rulers. Measured in the field report of
        # 2026-09-21: the strip's last recompute used band 0..366 while the cells had already
        # moved on to 0..46, and the number sat ~37px below its own row's value.
        #
        # Guarded on the size actually changing, because this runs on every layout.
        if @last_ruler_viewport != {full_width, full_height}
          @last_ruler_viewport = {full_width, full_height}
          mark_rulers_dirty
        end
      end

      update_visible_cells
      @laid_out_on = lines
    end

    # Detect zoom change → scale scroll offset proportionally and invalidate all caches.
    private def handle_zoom_change
      current_zoom = FontSizing.zoom_factor
      return if @last_zoom_factor == current_zoom

      zoom_ratio = current_zoom / @last_zoom_factor
      @shown_scroll = Vec2.new(@shown_scroll.x * zoom_ratio, @shown_scroll.y * zoom_ratio)
      write_scroll(@shown_scroll)
      @last_zoom_factor = current_zoom
      # Content sizes do not simply scale: a cell's text scales with zoom but its padding and
      # border do not, so sizes computed at the old zoom no longer fit the content at the new
      # one — cut markers would reappear under a mode that promises to fit. Re-measure.
      @auto_size_pending = true if @auto_size
      invalidate_dimension_caches
      @cached_total_width = nil
      @cached_total_height = nil

      # Detach all active cells (sizes changed, need recreation at new dimensions)
      destroy_active_cells
      @layer_widgets_need_sync = true
      # The old zoom's pixels are not this matrix's to clear: every zoom runs LayerRenderer#invalidate_all_rendering
      # before this layout, which drops every in-tree layer's buffer and record (overlays and sticky bands too), so
      # each repaints whole.
    end

    # Create or update the content layer (viewport-cached, scrollable cell content).
    private def setup_content_layer(x : Float64, y : Float64, w : Float64, h : Float64)
      content_bounds = Rect.new(x, y, w, h)
      @content_layer ||= Layer.new(
        "matrix_content_#{id}",
        content_bounds,
        z_index: CONTENT_LAYER_Z,
        background_color: content_background_color, # getter (live); pull-based layer keeps it fresh
        owner_widget: self
      )
      @content_layer.not_nil!.background_color = content_background_color # cached fallback; pull keeps it live
      @content_layer.not_nil!.viewport_cache = true
      @content_layer.not_nil!.cache_extent = CACHE_EXTENT
      @content_layer.not_nil!.scroll_offset = @shown_scroll
    end

    # The overlay layers, non-scrolling over the cells' area, each the layer of one overlay widget (each_chrome): the
    # cursor's (its highlight bands; its blend is pulled, compute_blend_for_layer) and the drag decals'. The decals are
    # kept apart from the bands because they need Normal blend: the band layer flips to Subtractive in a light theme,
    # which would invert the fixed salmon decal into teal-green. Each layer repaints damage like every other: a grow (a
    # sibling section above collapsed) re-lays its one widget out to the new size (place_chrome), which touches its
    # node - the overlay reaches the new area.
    private def setup_overlay_layers(area : Rect) : Nil
      @cursor_overlay_layer ||= Layer.new("cursor_overlay_#{id}", area, z_index: CURSOR_OVERLAY_Z,
        background_color: Color.new(0, 0, 0, 0), owner_widget: self)
      drag = @drag_overlay_layer ||= Layer.new("drag_overlay_#{id}", area, z_index: DRAG_OVERLAY_Z,
        background_color: Color.new(0, 0, 0, 0), owner_widget: self)
      drag.blend_mode = BlendMode::Normal
      drag.opacity = DRAG_OVERLAY_OPACITY
    end

    # THE MATRIX'S CHROME, one row per widget - {widget, band, role}: the rulers on the chrome view's sticky bands (the
    # column ruler on the row band, the row ruler on the column band, the corner ruler and the corner row strip below
    # it on the corner), then the overlays, each the one widget of its overlay layer. A widget's role is its row: its
    # pairing key (chrome_role_key); the first RULER_ROLES rows are the rulers. Each one's size and position are
    # place_chrome's. Band membership (join_chrome_bands), the role keys and the rulers' dirty marks iterate it.
    private def each_chrome(&) : Nil
      sv = @content_scroll_view
      yield @col_ruler_widget, sv.try(&.sticky_row_layer), 1
      yield @row_ruler_widget, sv.try(&.sticky_col_layer), 2
      yield @corner_ruler_widget, sv.try(&.sticky_corner_layer), 3
      yield @corner_row_strip_widget, sv.try(&.sticky_corner_layer), 4
      yield @cursor_overlay_widget, @cursor_overlay_layer, 5
      yield @drag_overlay_widget, @drag_overlay_layer, 6
    end

    private RULER_ROLES = 4

    # Each chrome widget laid out (made first, once its band is there) to its size at its position - each overlay over
    # the cells' area, the rulers along the bands while the plan shows them - then on its band
    private def place_chrome(rulers : Bool) : Nil
      area = @cells_area
      @cursor_overlay_widget = lay_chrome(@cursor_overlay_widget, @cursor_overlay_layer, area) { CursorOverlayWidget.new(self) }
      @drag_overlay_widget = lay_chrome(@drag_overlay_widget, @drag_overlay_layer, area) { DragOverlayWidget.new(self) }
      if rulers && (sv = @content_scroll_view)
        ruler_h, ruler_w = ruler_row_height_pixels, ruler_col_width_pixels
        @col_ruler_widget = lay_chrome(@col_ruler_widget, sv.sticky_row_layer, Size.new(area.width, ruler_h)) do
          ColumnRulerWidget.new(self)
        end
        @row_ruler_widget = lay_chrome(@row_ruler_widget, sv.sticky_col_layer, Size.new(ruler_w, area.height)) do
          RowRulerWidget.new(self)
        end
        if corner = sv.sticky_corner_layer # the corner ruler covers the ruler corner and the pinned columns' headers
          @corner_ruler_widget = lay_chrome(@corner_ruler_widget, corner,
            Size.new(ruler_w + sticky_col_width_pixels, ruler_h)) { CornerRulerWidget.new(self) }
          @corner_row_strip_widget = lay_chrome(@corner_row_strip_widget, corner,
            Size.new(ruler_w, sticky_row_height_pixels), Vec2.new(0.0, ruler_h)) { CornerRowStripWidget.new(self) }
        end
      end
      # Each on its band and routed to it now - not only when cells sync: a grid with no cell to sync (no columns)
      # still scrolls its row ruler
      join_chrome_bands
    end

    # One chrome widget: made once its band is there (linked; it joins the band in join_chrome_bands), laid out tight
    private def lay_chrome(widget : W?, band : Layer?, size : Size, at : Vec2 = Vec2.zero, & : -> W) : W? forall W
      return widget unless band
      w = widget || yield.tap { |made| link_unlisted(made) }
      w.layout(BoxConstraints.tight(size), at)
      w
    end

    # Each chrome widget on its band (after a cell sync cleared the band lists, or once made), the rulers while shown.
    # Idempotent. render_layer routes a widget's invalidation (its Dynamic node's on_dirty enqueue) to its band: its
    # parent is the matrix, so propagate_to_layer would otherwise mark the wrong layer. Re-set here, not only when
    # made, so it tracks the current band across rebuilds.
    private def join_chrome_bands : Nil
      rulers = show_rulers
      each_chrome do |widget, band, role|
        next unless (w = widget) && (b = band) && (role > RULER_ROLES || rulers)
        b.widgets << w unless b.widgets.includes?(w)
        w.render_layer = b
      end
    end

    # Create/configure ScrollView for scrollbar chrome and sticky layer support.
    # The chrome ScrollView: made in one place (the same id, so a rebuild's child reconcile pairs it with its
    # predecessor), behind the guard (its two callers: copy_state_from - whose auto_copy runs twice - and
    # setup_scroll_view)
    private def chrome_scroll_view : ScrollView
      @content_scroll_view ||= ScrollView.new(ScrollDirection::Both, id: "#{id}_scrollview").tap(&.hands_wheel_on = true)
    end

    # The chrome view laid out over the matrix's box, by what the layout derived from the lines
    private def setup_scroll_view(lines : LineGeometry)
      scroll_view = chrome_scroll_view
      adopt(scroll_view) unless scroll_view.parent.same?(self) # every layout: never reorder its own chrome

      scroll_view.viewport_size = lines.size
      scroll_view.content_size = lines.content

      # Sticky layer config (include ruler space for ruler widgets)
      scroll_view.sticky_row_height = lines.sticky_height
      scroll_view.sticky_col_width = lines.sticky_width
      scroll_view.sticky_background_color = @content_background_color

      scroll_constraints = BoxConstraints.tight(lines.size)
      scroll_view.layout(scroll_constraints, Vec2.new(0.0, 0.0))
    end

    # The shown scroll's range against this geometry (a shrink strands it past the end), written back to the view -
    # not while a re-measure is queued: mid-re-measure the grid is at its default size, and a maximum of zero would
    # throw away where the user was
    private def clamp_shown_scroll : Nil
      return if remeasure_pending?
      clamped = clamped_scroll(@shown_scroll)
      return if clamped == @shown_scroll
      @shown_scroll = clamped
      write_scroll(clamped)
    end

    private def clamped_scroll(offset : Vec2) : Vec2
      Vec2.new(offset.x.clamp(0.0, max_content_scroll_x), offset.y.clamp(0.0, max_content_scroll_y))
    end

    # The shown scroll: the content layer composites at it, and the rulers' axis Sources follow it (each gated: an
    # equal value wakes nothing). Nothing else is marked - the matrix paints nothing, its content layer repaints
    # damage (a scroll inside its buffer is the composite's), and the frame wakes by the layer's scroll_rev. A painted
    # scroll that moved moves the cell under the pointer (point_to_cell reads it): the frame derives the hover again
    # (Widget.scroll_version, App#follow_pointer_hover) - served late (pre_render_flush), the derivation is owed.
    private def show_scroll : Nil
      offset = @shown_scroll
      @content_layer.try &.scroll_offset = offset
      moved_x = @scroll_x.set(PixelSnap.origin(offset.x).to_f64)
      moved_y = @scroll_y.set(PixelSnap.origin(offset.y).to_f64)
      Widget.scroll_version &+= 1 if moved_x || moved_y
    end

    # THE serve of the scroll, outside any layout (a writer, pre_render_flush): the view's offset is shown and the
    # cells at it made
    private def apply_scroll : Nil
      @shown_scroll = scroll_offset
      show_scroll
      refresh_cells
    end

    # Once-per-frame resize work of a fill grid's drag, deferred from on_mouse_move via @pending_resize_update.
    # Geometry first (sticky/corner depend on the new sizes), then reflow the visible
    # cells (the rulers follow the drag setters' dimension Sources). Coalesced so a fast drag does this ONCE per
    # frame.
    private def flush_resize_update
      # The sticky chrome and the reflow, by hand: a move in flight lays nothing out. (The extents are NOT refreshed
      # here: live extents mid-gesture would make a scrollbar appear under the single-line resize move, so they land
      # in the mouse-up layout - the release commits the sizes, commit_line_sizes.)
      refresh_sticky_geometry
      refresh_cells
    end

    # === DEFERRED SCROLL FLUSH ===

    # The structural state the next input depends on - which cells exist, and the proxy editor on the
    # cursor cell - for App#finish_frame, which runs it for a grid whose flush did not run this frame (none of its
    # layers was in the frame: a closed or hidden panel, an empty viewport). A grid whose layers had their turn ran
    # both halves in pre_render_flush already - before its first layer's gate, covered or not - so here they are
    # no-ops. The resize flush, content fitting and the auto-size handover stay with pre_render_flush: they concern
    # geometry nobody sees while the grid is not in the frame.
    def flush_before_input : Bool
      scrolled = flush_scroll
      flush_invalidations || scrolled
    end

    # Work still waiting to be applied - what finish_frame is for.
    def input_flush_pending? : Bool
      @pending_invalidate_all || !@pending_cell_invalidations.empty? || scroll_pending?
    end

    # A scroll not yet served: the view's written by its own gestures (a thumb drag, coalesced to once a frame
    # here), or the cell update a detach pass asked for (update_visible_cells)
    private def scroll_pending? : Bool
      @pending_scroll_update || scroll_offset != @shown_scroll
    end

    # The pending scroll served, once a frame. An empty viewport keeps it for when it has a size. True when it ran a
    # pass.
    private def flush_scroll : Bool
      return false unless scroll_pending? && cells_area?
      @pending_scroll_update = false
      apply_scroll
      true
    end

    # Push-based adapter invalidations. The flag is cleared BEFORE the flush: update_proxy_focus
    # returns early while it is set, and an announce re-entering from the flush (a proxy commit's
    # cell_assign) must set it again, not be swallowed. True when it ran a pass.
    private def flush_invalidations : Bool
      if @pending_invalidate_all
        @pending_invalidate_all = false
        @pending_cell_invalidations.clear
        flush_invalidate_all
        # Recreate cells immediately (layout may not run if only mark_needs_render)
        refresh_cells
        # Refresh proxy focus: old cell widgets were destroyed, new ones created.
        # Without this, the proxy edit points to a dead widget.
        update_proxy_focus if focused?
        true
      elsif !@pending_cell_invalidations.empty?
        flush_cell_invalidations
        # Recreate destroyed cells
        refresh_cells
        update_proxy_focus if focused?
        true
      else
        false
      end
    end

    # The renderer's once-per-frame flush, before the gate of this grid's first layer (LayerRenderer#render_all_layers).
    # Flushes deferred scroll/invalidation updates so cells are created/destroyed once per frame,
    # not on every mouse event during scrollbar thumb drag; its marks reach the gates of its layers and bands.
    #
    # Work is pending when there is a deferred scroll, resize, invalidation, fit or auto-size; a scroll since its last
    # run or cells placed since (held ink moves: the ink rule); a band a cell marked in place since its last run (a mark
    # a covered band keeps is not new work). Without any, it returns at once: an idle grid beside activity
    # elsewhere, or covered, runs no flush - no adapter start_frame, no cell scan.
    #
    # First, before that return, the cursor overlay's two unwritten inputs are polled (poll_overlay_inputs); a poll
    # that changed one counts as work (the overlay's node is stale: its layer is marked), so the flush returns true.
    def pre_render_flush : Bool
      polled = poll_overlay_inputs
      return polled unless scroll_pending? || @pending_resize_update || @pending_invalidate_all ||
                          !@pending_cell_invalidations.empty? || @fit_pending || !@auto_size_handover.nil? ||
                          @auto_size_pending || @placed_since_flush || scroll_offset != @flushed_scroll ||
                          (band_marks != @flushed_band_marks && sticky_band_marked?)
      # The scroll flush must run BEFORE the change-animation scan below, so that it reads the
      # up-to-date @visible_rows/@visible_cols; the invalidation flush after it (today's order).
      repositioned = flush_scroll

      # Deferred resize flush: a resize drag only flagged @pending_resize_update per
      # move; do the expensive geometry + reflow + ruler invalidation here, once per
      # frame. Must run before the change-animation scan below (which reads the
      # up-to-date @visible_rows/@visible_cols this refreshes).
      if @pending_resize_update
        @pending_resize_update = false
        flush_resize_update
      end

      # Change animation: call start_frame + scan visible cells for value changes
      if adapter = @adapter
        adapter.start_frame
        @visible_rows.each do |r|
          @visible_cols.each do |c|
            adapter.cell_read(r, c)
          end
        end
      end

      repositioned = flush_invalidations || repositioned

      # Content sizing runs AFTER the invalidation processing, never before: flush_invalidate_all
      # reinstalls `adapter.get_sizes` over @col_widths/@row_heights, so a re-measure done first
      # would be silently overwritten and the mode would appear to do nothing after any
      # structural change. The write ORDER is the whole point.
      if @fit_pending
        @fit_pending = false # cleared here, the symmetric counterpart of the drag closing itself
        flush_fit_cells
      end

      if handover = @auto_size_handover
        @auto_size_handover = nil
        if adapter = @adapter
          # The same route a finished drag takes (`on_mouse_up`), for the same reason: sizes the
          # user owns live in the adapter, or the next rebuild's `get_sizes` would discard them.
          # The arrays were dup'd at capture, so the adapter gets its own — writing @col_widths
          # in place later must not edit the stored sizes behind its back.
          adapter.custom_row_heights, adapter.custom_col_widths = handover
          # Read straight back rather than assuming: `get_sizes` re-fits the arrays to the
          # current row/column count, and that fit — not what we just wrote — is what the next
          # rebuild will produce. Everything below then reconciles to sizes that are already
          # settled, instead of leaving the surfaces one frame behind a later correction.
          @row_heights, @col_widths = adapter.get_sizes
          destroy_active_cells
          refresh_after_size_change
          mark_needs_clear_and_render_all_layers
          refresh_cells
          repositioned = true
          update_proxy_focus if focused?
        end
      end

      if @auto_size_pending
        @auto_size_pending = false
        flush_auto_size
        # Recreate immediately, for the same reason the invalidation path above does: the cells
        # were torn down, and a frame that only marks needs_render would otherwise leave the
        # matrix with no cells at all until some later layout happened to run.
        refresh_cells
        repositioned = true
        update_proxy_focus if focused?
      end

      # LAST: a sticky cell marked IN PLACE (leaving an editor drops its caret; field report 2026-09-05) - the band
      # repaints it from its record by that mark alone (the bands repaint damage), and the sticky pass below places
      # the band's cells for this frame's scroll before it does. The signal is the LAYER's own flag, not a scan of
      # the cells: `mark_needs_render` propagates to the explicit `render_layer` a sticky cell carries (widget.cr
      # propagate_to_layer), so the mark is O(1) at the source and this is three boolean reads per frame.
      #
      # Skipped when a flush above already ran a pass for this frame: doing it twice is duplicated
      # work on exactly the structural frames that are already the expensive ones.
      # The ink rule, once per frame and HERE rather than inside a pass: a pass only MARKS its
      # layers for repaint, so a cache invalidation raised inside one lands after that frame's
      # paint opportunity and the cell is left waiting — the very defect the block below exists
      # to prevent. Raised here, the mark reaches the layer through the same route, and the
      # answering pass runs before the renderer paints.
      @ink_bands_changed = update_ink_regions
      VirtualMatrix.ink_changes &+= 1 if @ink_bands_changed # Instrumentation
      @flushed_scroll = scroll_offset
      @placed_since_flush = false

      # ...and an ink-only change must answer even when a flush above already ran a pass: that
      # pass ran BEFORE the bands were derived, so it cannot have painted them.
      reposition_sticky_cells if (@ink_bands_changed || !repositioned) && sticky_band_marked?
      @flushed_band_marks = band_marks
      true
    end

    # The cursor overlay reads two things no writer of this grid's sets, so they are polled here, once per frame, into
    # Sources the overlay captures - behind their equality gates, so an unchanged poll touches nothing: whether the
    # cursor cell draws its own editor caret (the focus, the proxy's state: the flash yields to it - focus leaving for
    # another panel's widget changes it with no input here), and a DIGEST of the change highlights as drawn - the
    # visible cells' highlight alphas quantized as the wash paints them (alpha // 2): it changes on every frame a fade
    # changes a drawn alpha and stays equal through a solid hold (a hold repaints nothing). The digest is the
    # Source's only writer and is computed only while the adapter has active highlights (an idle grid pays one
    # call). A collision would skip one fade frame - accepted. True when either Source changed.
    private def poll_overlay_inputs : Bool
      caret, digest = @edit_caret_shown.version, @highlight_digest.version
      @edit_caret_shown.set(cursor_cell_draws_edit_caret?)
      @highlight_digest.set(drawn_highlight_digest)
      @edit_caret_shown.version != caret || @highlight_digest.version != digest
    end

    # FNV-1a over (row, col, drawn alpha) of every visible cell with a highlight; 0 when none is active (non-zero
    # otherwise: an active animation whose alphas are all still 0 differs from none)
    private def drawn_highlight_digest : UInt64
      return 0_u64 unless (adapter = @adapter) && adapter.has_active_highlights?
      VirtualMatrix.highlight_digests &+= 1 # instrumentation
      h = 0xcbf29ce484222325_u64
      @visible_rows.each do |r|
        @visible_cols.each do |c|
          alpha = adapter.cell_highlight_alpha(r, c) // 2
          next if alpha == 0
          {r, c, alpha.to_i32}.each { |v| h = (h ^ v.to_u32!.to_u64) &* 0x100000001b3_u64 }
        end
      end
      h | 1_u64
    end

    private def band_marks : UInt64
      marks = 0_u64
      @content_scroll_view.try { |sv| sv.each_band { |band| marks &+= band.render_rev } }
      marks
    end

    private def sticky_band_marked? : Bool
      @content_scroll_view.try { |sv| sv.each_band { |band| return true if band.needs_render? } }
      false
    end

    # Every active cell leaves: the full invalidation, the auto-size re-measure and a zoom change. Each is
    # detached (detach_cell), and taken off the layers it stood on in ONE pass per layer - a layer's list also
    # holds what is not a cell (rulers, overlays), so it is filtered, never cleared. Every cell leaves whatever the
    # app's commit of an open edit raised (detach_cell): the first failure is raised after the last cell is released.
    private def destroy_active_cells : Nil
      cells = @active_cells.values
      @active_cells.clear
      @keyed_shifted = nil
      layers = Set(Layer).new
      failure = nil.as(Exception?)
      cells.each do |widget|
        widget.render_layer.try { |layer| layers << layer }
        CrymbleUI.attempt { detach_cell(widget, off_layer: false, off_list: false) }.try { |ex| failure ||= ex }
      end
      # (every caller also re-lists the layers - sync_cells_to_layers - but a detached cell must not wait for that
      # on a layer a zero-size viewport keeps from syncing). Off this matrix's list in one pass, too.
      gone = cells.to_set
      unlist_all(gone)
      layers.each { |layer| layer.widgets.reject! { |widget| gone.includes?(widget) } }
      release_detached(gone)
      failure.try { |ex| raise ex }
    end

    # ONE owner of a cell LEAVING the grid. It is DETACHED, never destroyed: an adapter may hand the same
    # widget back (one that keeps its cell widgets does), and it must then come back whole. So an in-progress edit is
    # committed and proxy focus dropped, and the cell leaves the layer it stood on (off_layer: a detach of
    # every cell does that once per layer), its parent and @children. Its GPU is freed by release_detached,
    # once the caller knows the cell did not come straight back. Its pixels in the content layer's buffer are its
    # record entry's: the next pass damages what it showed (it left the record). The commit is the app's (cell_assign)
    # and may raise: the cell is detached whole all the same - never half (unlinked yet listed) - and the failure
    # raised after.
    private def detach_cell(widget : Widget, off_layer : Bool = true, off_list : Bool = true) : Nil
      assert(!@departing.includes?(widget), "cell #{widget.path_id} detached twice without a release_detached")
      note_cells_placed
      @damage_keys.delete(widget)
      @departing << widget
      failure = CrymbleUI.attempt { clear_proxy_focus } if proxy_focused_widget.same?(widget)
      if layer = widget.render_layer
        layer.widgets.delete(widget) if off_layer
        # A band that loses a cell repaints what it showed (its record's entry left); the content layer's passes come
        # with the cell update that detached it
        layer.mark_needs_render unless layer.same?(@content_layer)
      end
      widget.render_layer = nil
      unlist(widget) if off_list
      unlink(widget)
      failure.try { |ex| raise ex }
    end

    # The proxy edit is the new matrix's (copy_state_from committed and cleared it): this one forgets it
    protected def forget_proxy_edit : Nil
      @proxy_edit = nil
    end

    # Leaving for good (a rebuild left this matrix out or replaced it, its popup closed, its root was replaced): its
    # active cells are its adapter's, which may hand them to the next matrix - they leave through the one cell-leave,
    # destroy_active_cells (a cell is detached, never destroyed - MATRIX_LAWS: an open edit committed - once: a
    # reconciled successor that took it had this one forget it -, off the list and the layers, layers retired, pull
    # nodes released). A cell another parent holds is not this matrix's to let go. The next matrix adopts them on its
    # layout, and their layers rejoin there.
    def leaving_for_good : Nil
      @active_cells.reject! { |_, cell| !cell.parent.same?(self) }
      destroy_active_cells
    end

    # The cells of `cells` still detached have LEFT this matrix (Widget#leave_tree, the one leave): every layer of
    # their subtrees is retired (surface disposed, out of the registry - the composite set changed -, kept whole for a
    # return) and every widget lets go of what it held (Widget#release_own: its pull node - its subscription to the
    # global zoom/theme Sources - an open list).
    private def release_detached(cells : Enumerable(Widget)) : Nil
      cells.each do |widget|
        assert(@departing.includes?(widget), "release_detached got cell #{widget.path_id}, which detach_cell never detached")
        @departing.delete(widget)
        widget.leave_tree(from: self) if widget.parent.nil? # else handed straight back: it never left
      end
      assert(@departing.empty?, "#{@departing.size} detached cell(s) never reached release_detached")
    end

    # Full invalidation: re-read dimensions, destroy all active cells
    private def flush_invalidate_all
      if adapter = @adapter
        row_order, col_order = adapter.get_scrollorder
        @rows.set(row_order.size)
        @cols.set(col_order.size)
        @row_heights, @col_widths = adapter.get_sizes
      end

      # The adapter's sizes have just been reinstalled; when content sizing is on, the computed
      # ones must be recomputed on top of them (see the flush order in pre_render_flush).
      @auto_size_pending = true if @auto_size

      destroy_active_cells

      clear_all_vm_layers_for_invalidate

      refresh_after_size_change # the cells made again too (it drops @last_visible_key)
    end

    # Clear every VM-owned layer to erase pixels painted under a superseded adapter
    # state: the one list for flush_invalidate_all (announced structural changes) and
    # the reconcile adapter-swap rule in copy_state_from.
    # The overlays are not on the list: each is derived from what it reads (MatrixOverlayWidget) - a structural
    # change moves the dimension Sources it captured, and its layer repaints the band it painted before as damage.
    private def clear_all_vm_layers_for_invalidate(view : ScrollView? = @content_scroll_view)
      @content_layer.try(&.mark_needs_clear_and_render)
      view.try { |v| v.each_band(&.mark_needs_clear_and_render) }
      @layer_widgets_need_sync = true
    end

    # Cell-level invalidation: destroy only the invalidated cells from @active_cells
    private def flush_cell_invalidations
      cells = @pending_cell_invalidations.dup
      @pending_cell_invalidations.clear

      detached = [] of Widget
      cells.each do |cell| # any constituent of a merged cell names it (MatrixAdapter#invalidate_cell!)
        if (key = widget_key(cell)) && (widget = @active_cells.delete(key))
          detach_cell(widget)
          detached << widget
        end
      end
      release_detached(detached)

      @last_visible_key = nil unless detached.empty?
    end

    # The cells over the cells' area (update_visible_cells) - none while it has no size (before the first layout, or
    # laid out to nothing): true when they were updated
    private def refresh_cells : Bool
      return false unless cells_area?
      update_visible_cells
      true
    end

    private def cells_area? : Bool
      @cells_area.width > 0 && @cells_area.height > 0
    end

    # === CELL MANAGEMENT ===

    # The viewport is the cells' area of the last layout (compute_bounds_for_layer: the content layer's extent), read
    # once: a refit inside this update's detach pass may lay the matrix out again (the next update sees it).
    private def update_visible_cells : Nil
      viewport_width, viewport_height = @cells_area.width, @cells_area.height
      # A DETACH PASS IS CLOSED TO ITS OWN CELL UPDATE (MATRIX_LAWS, "Cells"): while cells are departing, a cell update
      # asked from inside the pass - a detached cell's commit whose adapter refits the grid - waits for the deferred
      # cell update (as a scrollbar drag's does), which runs it after the pass has released what it detached.
      unless @departing.empty?
        @pending_scroll_update = true
        Widget.app?.try &.register_input_flush(self)
        return
      end
      # === VIEWPORT STICKY MATH with incremental cache ===
      # Strategy: cache cumulative array per-resize (O(n) once), bsearch per-scroll (O(log n)),
      # full sticky_fast() recompute only when num_shifted or index_beyond changes (boundary crossing).

      # What the live content cells are placed by, read with the lines it places them by (a refit inside this
      # update's detach pass moves them again: the next update sees it)
      placement = cell_placement
      # Build/use cached sizes arrays (avoid O(n) rebuild per scroll)
      col_sizes = placed_col_sizes
      row_sizes = placed_row_sizes

      # Get scroll order from adapter (or default sequential), cache it
      unless @cached_col_scroll_order && @cached_row_scroll_order
        if adapter = @adapter
          row_order, col_order = adapter.get_scrollorder
          @cached_row_scroll_order ||= row_order
          @cached_col_scroll_order ||= col_order
        else
          @cached_row_scroll_order ||= (0...@rows.get).to_a
          @cached_col_scroll_order ||= (0...@cols.get).to_a
        end
      end
      col_scroll_order = @cached_col_scroll_order.not_nil!
      row_scroll_order = @cached_row_scroll_order.not_nil!

      # Inverse permutation (physical → scroll-order position) for O(1) shifted-membership.
      col_scroll_rank = @cached_col_scroll_rank ||= begin
        inv = Array(Int32).new(col_scroll_order.size, 0)
        col_scroll_order.each_with_index { |phys, i| inv[phys] = i }
        inv
      end
      row_scroll_rank = @cached_row_scroll_rank ||= begin
        inv = Array(Int32).new(row_scroll_order.size, 0)
        row_scroll_order.each_with_index { |phys, i| inv[phys] = i }
        inv
      end

      # Build/use cached cumulative arrays (O(n) once per resize, O(1) thereafter)
      col_cumulative = @cached_col_cumulative ||= col_scroll_order.map { |el| col_sizes[el] }.accumulate { |x, y| x + y }
      row_cumulative = @cached_row_cumulative ||= row_scroll_order.map { |el| row_sizes[el] }.accumulate { |x, y| x + y }
      # Physical cumulative in natural order for filtering creation/destruction regions
      col_physical_cum = placed_col_cum
      row_physical_cum = placed_row_cum

      # Use floor/ceil for correct visibility at sub-pixel offsets.
      # Subtract ruler offsets: StickyMath and col_physical_cum work in column-space
      # (no ruler), but @shown_scroll is in content-space (includes ruler width/height).
      ruler_x = placement.ruler_w.to_i32
      ruler_y = placement.ruler_h.to_i32
      min_x = {(@shown_scroll.x.floor.to_i32 - ruler_x), 0_i32}.max # snap-exempt: content-space visible-range
      max_x = {((@shown_scroll.x + viewport_width).ceil.to_i32 - ruler_x), 0_i32}.max # snap-exempt: content-space visible-range
      min_y = {(@shown_scroll.y.floor.to_i32 - ruler_y), 0_i32}.max # snap-exempt: content-space visible-range
      max_y = {((@shown_scroll.y + viewport_height).ceil.to_i32 - ruler_y), 0_i32}.max # snap-exempt: content-space visible-range

      # O(log n) bsearch to determine boundary key
      col_num_shifted = col_cumulative.bsearch_index { |p| p >= min_x } || col_scroll_order.size
      col_index_beyond = col_cumulative.bsearch_index { |p| p > max_x }
      row_num_shifted = row_cumulative.bsearch_index { |p| p >= min_y } || row_scroll_order.size
      row_index_beyond = row_cumulative.bsearch_index { |p| p > max_y }

      col_sticky_key = {col_num_shifted, col_index_beyond}
      row_sticky_key = {row_num_shifted, row_index_beyond}

      # Full sticky_fast() only when boundary key changes (column/row shifts in or out)
      if @last_col_sticky_key == col_sticky_key && (cached = @last_col_sticky_result)
        col_offset, col_positions, col_shifting_index, visible_cols, col_shifted = cached
      else
        col_offset, col_positions, col_shifting_index, visible_cols, col_shifted = Widgets::VirtualMatrix::StickyMath.sticky_fast(
          col_sizes, col_scroll_order, col_scroll_rank, col_num_shifted, col_cumulative, col_physical_cum,
          min_x, max_x, sticky_col_count)
        @last_col_sticky_key = col_sticky_key
        @last_col_sticky_result = {col_offset, col_positions, col_shifting_index, visible_cols, col_shifted}
        @cached_col_shifted = col_shifted
      end

      if @last_row_sticky_key == row_sticky_key && (cached = @last_row_sticky_result)
        row_offset, row_positions, row_shifting_index, visible_rows, row_shifted = cached
      else
        row_offset, row_positions, row_shifting_index, visible_rows, row_shifted = Widgets::VirtualMatrix::StickyMath.sticky_fast(
          row_sizes, row_scroll_order, row_scroll_rank, row_num_shifted, row_cumulative, row_physical_cum,
          min_y, max_y, sticky_row_count)
        @last_row_sticky_key = row_sticky_key
        @last_row_sticky_result = {row_offset, row_positions, row_shifting_index, visible_rows, row_shifted}
        @cached_row_shifted = row_shifted
      end

      # Public API: only report cols/rows physically within viewport (sticky always included)
      @visible_cols = visible_cols.select { |c| c < sticky_col_count || (col_physical_cum[c] <= max_x && col_physical_cum[c + 1] > min_x) }
      @visible_rows = visible_rows.select { |r| r < sticky_row_count || (row_physical_cum[r] <= max_y && row_physical_cum[r + 1] > min_y) }

      # Store viewport StickyMath outputs for reposition_sticky_cells
      @viewport_col_offset = col_offset
      @viewport_col_positions = col_positions
      @viewport_col_shifting_index = col_shifting_index
      @viewport_row_offset = row_offset
      @viewport_row_positions = row_positions
      @viewport_row_shifting_index = row_shifting_index

      # Early-exit check: use exact visible indices for correctness
      # Placed BEFORE creation/destruction sticky calls to avoid O(n) work per scroll frame.
      # Include physical viewport boundary: last physical column/row whose left edge is
      # within the viewport. This detects when a new physical column enters from the right
      # edge even though the sticky cache key (scroll-order based) hasn't changed.
      # Without this, compound header cells at the right edge aren't created for ~3 scroll steps.
      last_phys_col = col_physical_cum.bsearch_index { |p| p > max_x }
      last_phys_row = row_physical_cum.bsearch_index { |p| p > max_y }
      visible_key = {visible_rows, visible_cols, last_phys_col, last_phys_row}
      # (An ancestor's collapse zeros the cells behind this key's back: zero_bounds! drops the key.)
      # The live content cells stand elsewhere (content_cell_rect) - except while a fit is in flight: its cells move at
      # the frame's flush (flush_fit_cells), never inside the edited cell's own change handler, where a fit whose lines
      # moved the layout lays the matrix out
      lines_moved = @cells_placed_on != placement && !@fit_pending
      exact_indices_changed = @last_visible_key != visible_key

      # Early exit if visible indices haven't changed
      unless exact_indices_changed
        place_live_cells(placement) if lines_moved
        # Update visual states for cursor/highlight (lightweight, O(active_cells))
        reposition_sticky_cells
        # Bug 2 fix: Ensure layer.widgets is synced even on early-exit
        # After rebuild, new layer has empty widgets but active_cells may exist
        ensure_layer_widgets_synced
        return
      end

      # Update cache AFTER check
      @last_visible_key = visible_key
      @placed_since_flush = true # cells are placed (boxes may move under the band): the next flush's ink rule

      sticky_cols_val = sticky_col_count
      sticky_rows_val = sticky_row_count

      # Compute creation/destruction regions with hysteresis buffering.
      # Creation region (CREATION_BUFFER) ⊂ Destruction region (DESTRUCTION_BUFFER),
      # so cells are created before they become visible and only destroyed well past the edge.
      creation_cols = compute_region_cached(CREATION_BUFFER, viewport_width, @shown_scroll.x,
        col_cumulative, col_physical_cum, col_scroll_rank, sticky_cols_val,
        @last_creation_col_key, @last_creation_col_result) { |k, r| @last_creation_col_key = k; @last_creation_col_result = r }
      creation_rows = compute_region_cached(CREATION_BUFFER, viewport_height, @shown_scroll.y,
        row_cumulative, row_physical_cum, row_scroll_rank, sticky_rows_val,
        @last_creation_row_key, @last_creation_row_result) { |k, r| @last_creation_row_key = k; @last_creation_row_result = r }
      destruction_cols = compute_region_cached(DESTRUCTION_BUFFER, viewport_width, @shown_scroll.x,
        col_cumulative, col_physical_cum, col_scroll_rank, sticky_cols_val,
        @last_destruction_col_key, @last_destruction_col_result) { |k, r| @last_destruction_col_key = k; @last_destruction_col_result = r }
      destruction_rows = compute_region_cached(DESTRUCTION_BUFFER, viewport_height, @shown_scroll.y,
        row_cumulative, row_physical_cum, row_scroll_rank, sticky_rows_val,
        @last_destruction_row_key, @last_destruction_row_result) { |k, r| @last_destruction_row_key = k; @last_destruction_row_result = r }

      # Only manage cell widgets if we have an adapter AND indices changed
      # (Skip expensive cell creation/destruction if same cells are visible)
      if @adapter
        # Determine which cells should be created (using creation region)
        creation_cells = Set(Tuple(Int32, Int32)).new
        creation_rows.each do |row|
          creation_cols.each do |col|
            creation_cells << {row, col}
          end
        end

        # Determine which cells should be kept alive (using destruction region)
        keep_alive_cells = Set(Tuple(Int32, Int32)).new
        destruction_rows.each do |row|
          destruction_cols.each do |col|
            keep_alive_cells << {row, col}
          end
        end

        # The handle cells: the key each creation cell's widget lives under (widget_key) - a content merge's dynamic
        # handle (its first visible constituent: when the top-left scrolls out, the next takes over, so a compound
        # stays shown while any part is in the viewport); a sticky merge's top-left (permanent: a migrating key would
        # destroy and recreate it as rows scroll, a visible snap); an unmerged cell itself (Bug 2h: never nil, or a
        # buffered cell outside the viewport is not created - blank rows on cursor-up).
        handle_cells = Set(Tuple(Int32, Int32)).new
        shifted = {row_shifted, col_shifted}
        creation_cells.each { |cell| widget_key(cell, shifted).try { |key| handle_cells << key } }
        keep_alive_handles = Set(Tuple(Int32, Int32)).new
        keep_alive_cells.each do |cell|
          bounding = get_bounding_box(cell)
          if bounding[0] != bounding[1]
            # Merged cell: sticky compounds use top-left, content compounds use dynamic handle
            is_sticky = (bounding[0][0] < sticky_rows_val || bounding[0][1] < sticky_cols_val)
            if is_sticky
              keep_alive_handles << bounding[0]
            elsif is_dynamic_handle_cell?(cell, row_shifted, col_shifted)
              keep_alive_handles << cell
            end
          else
            # Non-merged cell: always its own handle
            keep_alive_handles << cell
          end
        end

        # Destroy cells that are outside the destruction buffer (larger hysteresis region)
        cells_to_remove = @active_cells.keys.reject { |key| keep_alive_handles.includes?(key) }
        cells_destroyed = cells_to_remove.size > 0
        # Detached now, RELEASED after the cells are made: a merged cell's handle migrates as the grid scrolls, so
        # its widget can be detached and handed straight back in this update - it never left, and keeps its GPU.
        detached = Set(Widget).new
        cells_to_remove.each do |key|
          if widget = @active_cells.delete(key)
            detach_cell(widget)
            detached << widget
          end
        end
        @keyed_shifted = shifted # every key left, and every one made below, is this update's (widget_key)

        if Diagnostics.sticky_log?
          STDERR.puts "[sticky] LAYOUT path: handles=#{handle_cells.size} row_shifting=#{row_shifting_index} col_shifting=#{col_shifting_index} scroll=#{@shown_scroll}"
        end
        col_view, row_view = sticky_axis_views # where a created sticky cell goes: sticky_cell_rect

        # Create cells that are newly visible and are handle cells
        # Layout each cell inline when created (fixed content-space position)
        cells_created = false
        new_cells_count = 0
        # Track newly created cells for targeted rendering
        new_cells = [] of Widget
        adapter = @adapter.not_nil!
        live = in_live_tree? # a cell it takes joins the live tree with it (once a pass: O(depth))
        handle_cells.each do |key|
          existing = @active_cells[key]?
          row, col = key
          # Already present AND validly laid out → nothing to do. But a content cell whose bounds were
          # zeroed by an ancestor collapse (TreeNode zeros its children on collapse) survives in
          # @active_cells at 0×0; collect_all_widgets_recursive's zero-size guard then drops it, so
          # it never re-renders → blank rows after collapse → expand → grow (healed only by a zoom,
          # which rebuilds every cell). Re-use the widget and fall through to re-run layout below,
          # restoring its bounds. An existing STICKY cell is the sticky pass's to place, zeroed or not: a
          # merged header scrolled wholly under the band is legitimately 0 wide, and re-laying it here on
          # every cell update would mark its band each time.
          next if existing && ((existing.bounds.width > 0.0 && existing.bounds.height > 0.0) ||
                               row < sticky_rows_val || col < sticky_cols_val)

          # Normalize to canonical top-left, so adapters always receive
          # the correct cell coordinates (not the dynamic handle).
          canonical = get_top_left_cell(key)
          cell = existing || adapter.cell_paint(canonical[0], canonical[1])

          unless existing
            cells_created = true
            new_cells_count += 1
            adopt(cell)
            @active_cells[key] = cell
            @damage_keys[cell] = damage_key_for(canonical[0], canonical[1])
          end
          new_cells << cell  # Track for targeted rendering (new or re-laid-out)

          if row < sticky_rows_val || col < sticky_cols_val
            # A sticky cell: where the sticky pass would put it (the ONE placement rule), so the pass that
            # follows finds it in place - laid out once, at one size
            target = sticky_cell_rect(key, col_view, row_view)
            lay_out_cell(cell, BoxConstraints.tight(target.size), target.position)
          else
            # A content cell, at its FIXED content-space position. Canonical (bounding-box top-left), not the
            # dynamic-handle key: for a merged cell, the dynamic handle migrates as scroll progresses while the
            # cell's content-space rect is anchored to its top-left. Using key.row/col here would slide the cell
            # off its cluster, leaving cached pixels at the wrong content y after the next scroll cycle.
            rect = content_cell_rect(get_bounding_box(key), placement)
            lay_out_cell(cell, BoxConstraints.tight(rect.size), rect.position)
          end
          # A cell an adapter handed back rejoins the tree it left when it was released (Widget#rejoin_tree); one
          # handed straight back never left it. (A layer it makes or
          # brings back joins the composite set: Layer#register.)
          unless existing || detached.includes?(cell)
            cell.rejoin_tree(live)
          end
        end

        release_detached(detached)

        place_live_cells(placement) if lines_moved

        # Place the existing sticky cells for this scroll (the ONE placement rule, sticky_cell_rect - the cells
        # created above were placed by it already)
        reposition_sticky_cells

        # Sync cell widgets to appropriate layers and mark new cells for render
        if cells_created || cells_destroyed || @active_cells.any?
          sync_cells_to_layers(new_cells)

          if new_cells_count > 0
            @@update_visible_cells_call_count &+= 1
          end
          if @proxy_edit.nil? && focused?
            update_proxy_focus
          end
        end
      end
      # Cells enter and leave @children here, not via add_child/remove_child, and this runs from
      # pre_render_flush as well as from perform_layout — so the bottom-up recompute in Widget#layout
      # can miss a cell that appeared after this matrix was laid out. Re-close the dependency over the
      # current cell set: cell_paint is app-supplied, so the library cannot assume a cell never holds a
      # wrapping layout.
      refresh_subtree_layout_dependency
    end

    # The live content cells follow the lines: where what places them moved (a host's col_width / row_height, a drag's
    # move, a fit, the rulers' room), every one is put at its content_cell_rect (one the cell update just made stands
    # there already). O(active cells), only then: a scroll moves none of it. On either path of the cell update - the
    # visible cells need not change for the cells to move.
    private def place_live_cells(on : CellPlacement) : Nil
      @cells_placed_on = on
      @placed_since_flush = true
      sticky_rows, sticky_cols = sticky_row_count, sticky_col_count
      # Whole pixels the dragged line's leading edge moved since the buffer was last composited (accumulated by the
      # drag setters; telescopes to an exact integer), consumed here. Only a drag in progress moves the buffer by it
      # (a move and its release in one frame: the release's update lays the moved cells out).
      shift_delta = resize_axis.none? ? 0 : @resize_pending_shift_px
      @resize_pending_shift_px = 0
      translated = false
      @active_cells.each do |key, widget|
        next if key[0] < sticky_rows || key[1] < sticky_cols # the sticky pass's (reposition_sticky_cells)
        bounding = get_bounding_box(key)
        want = content_cell_rect(bounding, on)
        have = widget.bounds
        next if want == have
        if shift_delta != 0 && want.size == have.size && moved_by_resize_shift?(bounding, have, want, shift_delta)
          # Past the dragged line, only moved: its pixels and record entry move with the content layer's buffer (the
          # resize move below), so it is translated, not re-rendered
          widget.shift_bounds(want.x - have.x, want.y - have.y)
          translated = true
        else
          lay_out_cell(widget, BoxConstraints.tight(want.size), want.position)
          widget.invalidate_primitive_cache unless want.size == have.size
        end
      end
      note_cells_placed if translated
      # The content layer MOVES its buffer past the dragged line (widen or shrink, data OR sticky line: a sticky resize
      # shifts the whole data area, whose sticky region holds no content cells). A frame with no whole-pixel delta
      # moves nothing; the record's diff repaints what changed.
      return unless shift_delta != 0 && (content = @content_layer)
      if resize_axis.col?
        content.mark_needs_resize_shift(ResizeShift.new(ShiftAxis::Horizontal, placed_col_start(resize_index).to_i32,
          placed_col_start(resize_index + 1).to_i32, shift_delta))
      else
        content.mark_needs_resize_shift(ResizeShift.new(ShiftAxis::Vertical, placed_row_start(resize_index).to_i32,
          placed_row_start(resize_index + 1).to_i32, shift_delta))
      end
    end

    # Repopulate all layer widget lists from @active_cells, assigning each cell
    # to content/sticky layers by position, then optionally mark new_cells for render.
    # When render_all is true (deferred sync), marks ALL cells for render.
    private def sync_cells_to_layers(new_cells : Array(Widget)? = nil, render_all : Bool = false)
      content_layer = @content_layer
      return unless content_layer

      sv = @content_scroll_view
      sticky_row_layer = sv.try(&.sticky_row_layer)
      sticky_col_layer = sv.try(&.sticky_col_layer)
      sticky_corner_layer = sv.try(&.sticky_corner_layer)

      content_layer.widgets.clear
      sv.try { |v| v.each_band(&.widgets.clear) }

      sticky_rows = sticky_row_count
      sticky_cols = sticky_col_count

      # Each cell onto its layer - whose layer is marked for a pass when it takes any: all of them (deferred sync) or a new one
      to_mark = new_cells.try { |cells| Set(Widget).new(cells.size).concat(cells) } unless render_all
      @active_cells.each do |key, widget|
        row, col = key
        layer = get_cell_layer(row, col, sticky_rows, sticky_cols,
                               content_layer, sticky_row_layer, sticky_col_layer, sticky_corner_layer)
        layer.try do |l|
          l.widgets << widget
          widget.render_layer = l
          l.mark_needs_render if render_all || to_mark.try(&.includes?(widget))
        end
      end
      join_chrome_bands
      @layer_widgets_need_sync = false
    end

    # Bug 2 fix: Ensure layer.widgets matches @active_cells.
    # Called on early-exit path when no cells created/destroyed but layer may be fresh.
    private def ensure_layer_widgets_synced
      return unless @layer_widgets_need_sync
      return if @active_cells.empty?
      sync_cells_to_layers(render_all: true)
    end

    # Determine which layer a cell should be assigned to based on sticky configuration
    private def get_cell_layer(
      row : Int32,
      col : Int32,
      sticky_rows : Int32,
      sticky_cols : Int32,
      content_layer : Layer?,
      sticky_row_layer : Layer?,
      sticky_col_layer : Layer?,
      sticky_corner_layer : Layer?
    ) : Layer?
      is_sticky_row = row < sticky_rows
      is_sticky_col = col < sticky_cols

      if is_sticky_row && is_sticky_col
        # Corner cell - fixed position
        sticky_corner_layer || content_layer
      elsif is_sticky_row
        # Header row cell - scrolls X only
        sticky_row_layer || content_layer
      elsif is_sticky_col
        # Header column cell - scrolls Y only
        sticky_col_layer || content_layer
      else
        # Normal content cell - scrolls both X and Y
        content_layer
      end
    end

    # Whether a press on `cell` now would be the second click of a double-click: the one test
    # on_mouse_down's branch makes (the test Driver's double_click_cell asks it between its two presses).
    def double_click?(cell : Tuple(Int32, Int32)) : Bool
      @first_click.second?(cell, double_click_interval)
    end

    # Variable size helpers (include grid spacing)
    private def col_width_pixels(col : Int32) : Float64
      pitch_pixels(get_col_width(col))
    end

    # A line's pitch for a size in frame units: the box plus its gutter.
    private def pitch_pixels(units : Float64) : Float64
      grid_spacing + units * frame_height
    end

    # Embedded shrink_to_content tables clip horizontally rather than scrolling
    # or scaling: columns keep their natural width, and when the panel is too
    # narrow the right-most columns are simply cut off (no horizontal scrollbar,
    # no horizontal scroll). The full data grid (shrink_to_content == false)
    # scrolls both ways as usual.
    private def horizontal_clip? : Bool
      shrink_to_content
    end

    # The content width a clipping grid hands its chrome ScrollView: no wider than the viewport less the vertical
    # bar's gutter, so the ScrollView finds no content wider than it can show and has no horizontal axis (no bar,
    # max_scroll_x 0) - for any viewport at least the gutter wide; a narrower one is degenerate (as before). Handing it the full width added a phantom horizontal bar whenever the vertical one was up -
    # over the bottom 16 px of cells, shortening the content region and the vertical limit by the same 16 px.
    # Always the gutter, bar or not: no third copy of the ScrollView's bar decision. (VM#scroll_offset= itself does
    # not clamp x; every scroll path does, and clamp_scroll corrects it at the next layout.)
    private def clip_content_width(viewport_width : Float64) : Float64
      {viewport_width - ScrollView::SCROLLBAR_WIDTH, 0.0}.max
    end

    private def row_height_pixels(row : Int32) : Float64
      pitch_pixels(get_row_height(row))
    end

    # Calculate total width for a merged cell region
    # Compute visible indices in a buffered region around the scroll offset, with caching.
    # The cache key is {num_shifted, index_beyond} from bsearch — only recomputes when
    # a boundary element shifts in or out of the region.
    # Yields (key, result) to store in caller-specific cache instance variables.
    private def compute_region_cached(
        buffer : Float64, viewport_size : Float64, scroll_pos : Float64,
        cumulative : Array(Int32), physical_cum : Array(Int32),
        scroll_rank : Array(Int32), sticky_count : Int32,
        last_key : Tuple(Int32, Int32?, Int32?, Int32?)?, last_result : Array(Int32)?,
        & : Tuple(Int32, Int32?, Int32?, Int32?), Array(Int32) ->
    ) : Array(Int32)
      min_pos = (scroll_pos - buffer).floor.to_i32.clamp(0, Int32::MAX)
      max_pos = (scroll_pos + viewport_size + buffer).ceil.to_i32

      ns = cumulative.bsearch_index { |p| p >= min_pos } || scroll_rank.size
      ib = cumulative.bsearch_index { |p| p > max_pos }
      # The key has to capture everything the RESULT depends on, and the result is decided in two
      # different spaces: `ns`/`ib` index `cumulative`, built in SCROLL order, while the select
      # below compares `physical_cum`, in PHYSICAL order. A sticky line is moved to the tail of the
      # scroll order, so every other line sits one sticky-width earlier in scroll space than it is
      # physically — and in that window the two disagree. With one line wide enough to span a whole
      # viewport move, `ib` then cannot change while the select's answer does: the key stays put and
      # a stale region is returned, so a line that has just come into view never gets cells
      # (a pasted sheet's last column went blank when the window was widened).
      # These two indices close that: they move exactly when the edges cross a PHYSICAL boundary,
      # which is precisely what the select asks. The cache stays as coarse as it was — this is not
      # keyed on the viewport size, which would recompute on every pixel of a scroll drag.
      ip_max = physical_cum.bsearch_index { |p| p >= max_pos }
      ip_min = physical_cum.bsearch_index { |p| p > min_pos }
      key = {ns, ib, ip_min, ip_max}

      if last_key == key && last_result
        return last_result
      end

      result = Widgets::VirtualMatrix::StickyMath.visible_indices_in_range(
        physical_cum, scroll_rank, ns, min_pos, max_pos, sticky_count)
      result = result.select { |i| i < sticky_count || (physical_cum[i] < max_pos && physical_cum[i + 1] > min_pos) }
      yield key, result
      result
    end

    private def calculate_merged_width(bounding : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32)), col_sizes : Array(Int32)) : Float64
      min_col = bounding[0][1]
      max_col = bounding[1][1]
      (min_col..max_col).sum { |c| col_sizes[c]? || col_width_pixels(c).to_i32 }.to_f64
    end

    # Calculate total height for a merged cell region
    private def calculate_merged_height(bounding : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32)), row_sizes : Array(Int32)) : Float64
      min_row = bounding[0][0]
      max_row = bounding[1][0]
      (min_row..max_row).sum { |r| row_sizes[r]? || row_height_pixels(r).to_i32 }.to_f64
    end

    # Total content dimensions (cached for performance)
    # Includes ruler offset since content cells are positioned at ruler_offset + col_cum
    private def total_content_width : Float64
      @cached_total_width ||= ruler_col_width_pixels + (0...@cols.get).sum { |c| col_width_pixels(c) }
    end

    private def total_content_height : Float64
      @cached_total_height ||= ruler_row_height_pixels + (0...@rows.get).sum { |r| row_height_pixels(r) }
    end

    # Compute content dimensions excluding scrollbar space.
    # Two-pass: one scrollbar appearing may trigger the other.
    private def effective_content_size(full_width : Float64, full_height : Float64) : Tuple(Float64, Float64)
      w = full_width
      h = full_height
      needs_vscroll = total_content_height > h
      # A horizontally clipping matrix (shrink_to_content) has no horizontal
      # scrollbar — it clips overflow. Reserving height for a scrollbar that
      # never appears made the matrix lose 16px of height (rows popping in/out)
      # whenever the panel width crossed the content-fits threshold.
      needs_hscroll = horizontal_clip? ? false : (total_content_width > w)
      if needs_vscroll
        w -= ScrollView::SCROLLBAR_WIDTH
        needs_hscroll = total_content_width > w unless needs_hscroll || horizontal_clip?
      end
      if needs_hscroll
        h -= ScrollView::SCROLLBAR_WIDTH
        needs_vscroll = total_content_height > h unless needs_vscroll
      end
      w -= ScrollView::SCROLLBAR_WIDTH if needs_vscroll && w == full_width
      h -= ScrollView::SCROLLBAR_WIDTH if needs_hscroll && h == full_height
      # A derived size floors at 0: a collapsed (0x0) matrix still "needs" both scrollbars, and -16 x -16 layers
      # are BAD geometry to the renderer, where an empty one is merely not painted
      { {w, 0.0}.max, {h, 0.0}.max }
    end

    # Invalidate dimension caches (call when sizes change). Every cache is dropped; the dimension Source of each axis
    # whose line sizes or counts changed (`rows` / `cols`, both by default) moves, which re-derives the rulers that
    # read that axis's lines (row_dims_rev / col_dims_rev).
    private def invalidate_dimension_caches(rows : Bool = true, cols : Bool = true)
      @row_dims_rev.set(@row_dims_rev.version &+ 1) if rows
      @col_dims_rev.set(@col_dims_rev.version &+ 1) if cols
      @cached_total_width = nil
      @cached_total_height = nil
      @cached_col_sizes = nil
      @cached_row_sizes = nil
      @cached_col_cumulative = nil
      @cached_row_cumulative = nil
      @cached_col_physical_cum = nil
      @cached_row_physical_cum = nil
      @cached_col_scroll_order = nil
      @cached_row_scroll_order = nil
      @last_col_sticky_key = nil
      @last_row_sticky_key = nil
      @last_col_sticky_result = nil
      @last_row_sticky_result = nil
      @cached_col_shifted = nil
      @cached_row_shifted = nil
      @cached_col_scroll_rank = nil
      @cached_row_scroll_rank = nil
      @last_creation_col_key = nil
      @last_creation_row_key = nil
      @last_creation_col_result = nil
      @last_creation_row_result = nil
      @last_destruction_col_key = nil
      @last_destruction_row_key = nil
      @last_destruction_col_result = nil
      @last_destruction_row_result = nil
      @cached_sticky_row_count = nil
      @cached_sticky_col_count = nil
      @last_visible_key = nil
    end

    private def max_content_scroll_y : Float64
      {total_content_height - @cells_area.height, 0.0}.max
    end

    private def max_content_scroll_x : Float64
      return 0.0 if horizontal_clip? # clip horizontally — never scroll sideways
      {total_content_width - @cells_area.width, 0.0}.max
    end

    # === LAYER OWNER NOTIFICATION HANDLERS ===

    # on_ancestor_position_changed no longer needed (pull-based bounds)

    # A panel above was raised: repaint the content layer (the chrome ScrollView hears it itself)
    def on_ancestor_raised
      @content_layer.try(&.mark_needs_layout)
    end

    # === RECONCILIATION ===

    # Reconciliation: transfer state from the old widget instance to this new one.
    #
    # Preserved across rebuilds:
    #   - the scroll (its chrome view's, carried with the view), @cursor_rc (via @[Reconcile] properties; read clamped)
    #   - @col_widths, @row_heights (user's drag-resize state, if grid dims match)
    #   - @last_zoom_factor (prevents false zoom transitions)
    #   - Layer ownership (content_layer.owner_widget → self)
    #   - Adapter invalidation callbacks (re-bound to new instance)
    #
    # Invalidated on rebuild:
    #   - All dimension caches (sizes, cumulative arrays, sticky results)
    #   - Active cells (the dropped visible-index key makes them fresh)
    #   - VM layer buffers: cleared on an adapter-instance swap, or via the pending
    #     flush on an announced (or contract-violating) structural change
    def copy_state_from(old_widget : Widget)
      auto_copy_reconcile_properties(old_widget)
      super

      if old = old_widget.as?(VirtualMatrix)
        # The chrome ScrollView is no DSL child, but it pairs like one: listed here - before App's child reconcile
        # runs, with its predecessor's id - it is reconciled with the old one (its layers, bands and bar carry by the
        # own-layer rule; a scrollbar drag in progress keeps its widget) and is in the new tree before the old one is
        # disposed and the layers are swept. adopt, not add_child: copy_state_from never marks.
        if old.@content_scroll_view
          view = chrome_scroll_view
          adopt(view) unless view.parent.same?(self)
        end

        # The content/cursor/drag layers' owner_widget is re-adopted generically by
        # auto_copy_reconcile_properties (a stale owner drops the layer from
        # Layer.active_layers → invisible, and breaks pull-based bounds). Here we only
        # re-bind the overlay WIDGETS' back-reference to this new matrix instance - a tracked write (their `matrix`
        # Source): each node re-derives from this instance's Sources.
        {@cursor_overlay_widget, @drag_overlay_widget}.each do |ow|
          ow.try do |w|
            w.matrix = self
            link_unlisted(w)
          end
        end

        # What the viewport shows: the cells this layout makes are at the scroll the view carries
        @shown_scroll = old.@shown_scroll

        # Fix: Preserve zoom tracking so perform_layout doesn't see false 1.0→1.0
        # transition (new instance defaults @last_zoom_factor = 1.0)
        @last_zoom_factor = old.@last_zoom_factor
        # The layers carry with their bounds' owner: until this instance's first layout they stand where the old one
        # laid them out, as its box does
        @cells_area = old.@cells_area

        # Transfer pending invalidation FIRST (e.g. an announce that fired on the old
        # widget before reconciliation rebound the adapter callbacks) — the contract
        # check below must see it. Without the transfer, flush_invalidate_all never
        # runs → layers keep stale pixels.
        @pending_invalidate_all = true if old.@pending_invalidate_all
        @pending_cell_invalidations.concat(old.@pending_cell_invalidations)
        # The work is this instance's now, and the old one leaves the tree: register it here, or a grid
        # that does not paint would keep it past the barrier (App#finish_frame skips the old one).
        Widget.app?.try &.register_input_flush(self) if input_flush_pending?

        # SIZE-CARRY (UX state, not the clear invariant): user drag-resize survives a
        # rebuild only while the grid dimensions still match — identity-INDEPENDENT, so
        # fresh-adapter-per-build apps keep their resize state too. On a dims drift keep
        # the constructor's fresh get_sizes arrays instead: a carried short array would
        # raise IndexError in the scroll clamp below (see fit_custom_sizes' history note).
        # A pending reload reinstalls the adapter's lines (flush_invalidate_all) - the constructor's are those
        # already, so the matrix's one layout runs on them - unless content sizing fits them anew on top: then the
        # carried fit is what the re-fit ends with but for what the reload changed.
        if old.rows == @rows.get && old.cols == @cols.get && (!@pending_invalidate_all || old.auto_size)
          # DUP, not the array itself: assigning the reference left both matrices sharing ONE
          # buffer (measured — `new.@col_widths.same?(old.@col_widths)`, and a write through the old
          # instance was visible in the new one). Harmless while the old instance is discarded
          # immediately, and a trap the moment anything writes a size through it.
          @col_widths = old.col_widths.dup
          @row_heights = old.row_heights.dup
          # Carry the MODE with the sizes it produced — but never over a value this instance's
          # consumer already set: a DSL builds and configures the new widget first, and
          # reconciliation runs afterwards, so clobbering here would silently undo the
          # assignment that just turned the mode on.
          @auto_size = old.auto_size unless @auto_size_explicit
          # The mode did not change across this rebuild and the sizes came with it, so there is
          # nothing to recompute; without this every rebuild would pay a full re-measure whose
          # result the carry above had already provided. Unless the old instance never measured:
          # a tree rebuilt before its first frame carries DEFAULT sizes, so its pending re-measure
          # travels with them - else a matrix born with the mode on ("Duplicate Shape"), or one
          # switched on and rebuilt in the same event, stays at the default height for good.
          @auto_size_pending = old.@auto_size_pending && @auto_size if old.auto_size == @auto_size
          # ... and with the sizes, the pass-1 measurement they were computed from: the cancel
          # above means nothing will re-derive it, and without it the shrink path has no runner-up
          # to fall back to. See carry_line_extents_from.
          carry_line_extents_from(old)
          # The mode was just switched OFF. A DSL consumer expresses that by building a fresh
          # widget with the property already false, so the setter never runs and cannot schedule
          # the handover — the sizes carried above would stay on screen but stay unowned, and the
          # next rebuild's `get_sizes` would drop them. Detect the drop here instead.
          if old.auto_size && !@auto_size
            @auto_size_handover = {@row_heights.dup, @col_widths.dup}
            # Ask for the frame that will process it: the setter is what normally does this, and
            # it never ran here — the DSL handed us a widget that was already false.
            mark_needs_layout
          end
        end

        # CLEAR (the invariant: no retained buffer pixel outlives its painter).
        if !old.adapter.same?(@adapter)
          # A swapped-in adapter instance has no announce history — deliberate heuristic
          # default: clear everything painted under the old adapter. The sizes carried
          # above survive (no flush runs, so no get_sizes overwrite). The bands are the OLD chrome view's still: they
          # carry to this matrix's view in the child reconcile that follows, so they are marked there.
          clear_all_vm_layers_for_invalidate(old.@content_scroll_view)
        elsif (old.rows != @rows.get || old.cols != @cols.get) && !@pending_invalidate_all
          # Same instance, dims drifted, nothing announced: MatrixAdapter contract
          # violation. Structural changes (dims, sizes, merges, scroll order) must be
          # announced via invalidate_all! at mutation time, before requesting the
          # rebuild that shows them. NOTE: this canary sees DIMS-drifting violations
          # only — a same-dims structural change is invisible at reconcile time.
          msg = "MatrixAdapter contract violation: #{@adapter.class} changed structure " \
                "(#{old.rows}x#{old.cols} -> #{@rows.get}x#{@cols.get}) behind matrix " \
                "'#{id || "unnamed"}' without invalidate_all! — announce structural " \
                "changes before requesting the rebuild; see VIRTUAL_MATRIX_ARCHITECTURE.md " \
                "\"Push-Based Adapter Invalidation\""
          {% if flag?(:verify_bounds) %}
            raise msg
          {% else %}
            # Release: degrade = late announce, routed through the ONE owner — the
            # pending flush clears every VM layer and re-reads dims + sizes. Pair the
            # flag with a mark (as the announce callback, on_all, pairs it with a render mark):
            # the flag makes the flush due (pre_render_flush), but only a frame runs it,
            # and this rebuild has nothing else that reliably wakes one.
            # Gated like every other diagnostic (Widget.enable_warnings): the self-heal below is
            # unconditional, but a spec that provokes the violation on purpose should not print it.
            STDERR.puts "[MATRIX_ADAPTER_CONTRACT] #{msg}" if Widget.enable_warnings
            @pending_invalidate_all = true
            Widget.app?.try &.register_input_flush(self)
            mark_needs_layout
          {% end %}
        end
        @cached_total_width = nil
        @cached_total_height = nil
        invalidate_dimension_caches # and the cells are made again (it drops @last_visible_key)

        # Clamp cursor to new matrix size if needed
        rc = cursor_rc
        row = rc[0].clamp(0, {@rows.get - 1, 0}.max)
        col = rc[1].clamp(0, {@cols.get - 1, 0}.max)
        self.cursor_rc = {row, col}

        # The scroll carries with the chrome view (its reconcile, after this) and is clamped to the new grid by the
        # first layout (clamp_scroll) - not while a re-measure is queued: a reconciled instance starts at the
        # ADAPTER's sizes (measured: 89px of content against a 402px viewport where the real content is 654px), and
        # inserting a record while scrolled threw the view back to the top (field report).

        # Rebind adapter callbacks to this (new) widget instance
        if adapter = @adapter
          bind_adapter_invalidation(adapter)
        end

        # Tear down the migrated proxy edit. auto_copy_reconcile_properties
        # copied @proxy_edit from the old widget, but it points
        # at a cell of the OLD tree — @active_cells is recreated fresh (the key dropped
        # above), so the dead pointer can never match a live cell. Every clear-guard is
        # `if proxy_focused_widget.same?(<live cell>)`, and the re-establish in update_visible_cells
        # is gated `if @proxy_edit.nil?` — so a non-nil dead pointer is never replaced,
        # silently routing forwarded text/keys to the orphan (lost edits). clear_proxy_focus
        # commits the in-flight edit to the (just-rebound) adapter — matching the other proxy
        # teardown paths (flush_invalidate_all, flush_cell_invalidations, zoom) — stops the
        # orphan's blink timer, and drops the record so proxy re-derives onto the live cursor
        # cell on the next update_visible_cells.
        clear_proxy_focus
        # One owner per edit: the old matrix's record goes too - it is told it leaves for good later (its release
        # commits only what nobody reconciled), and must not commit this edit a second time
        old.forget_proxy_edit

        # Transfer cursor flash: cancel old timer, restart on new instance if focused.
        # Without this, invalidate_all! → rebuild orphans the timer on the dead instance.
        old.stop_cursor_flash_for_transfer
        start_cursor_flash if focused?
      end
    end

    # Default adapter for the (rows, cols) constructor.
    # Returns Text cells with "row,col" content.
    private class DefaultAdapter
      include Widgets::VirtualMatrix::HeaderlessMatrixAdapter

      def initialize(@rows : Int32, @cols : Int32)
      end

      def row_count : Int32
        @rows
      end

      def col_count : Int32
        @cols
      end

      def cell_paint(row : Int32, col : Int32) : Widget
        Text.new("#{row},#{col}")
      end
    end

  end
end
