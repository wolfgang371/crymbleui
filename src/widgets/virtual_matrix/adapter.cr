module CrymbleUI::Widgets::VirtualMatrix
  # Abstract interface for matrix data binding.
  # Implement this module to connect VirtualMatrix to your data source.
  #
  # CONTRACT: an adapter that changes its STRUCTURE (dimensions, sizes, merge spans,
  # scroll order) while bound to a VirtualMatrix must announce it via `invalidate_all!`
  # at mutation time, before requesting the rebuild/render that shows the change.
  # Adapters must be classes (reference types) — reconciliation compares instances by
  # identity: a swapped-in instance needs no announcement (it is treated as a new world
  # and the matrix clears its cached layers), and announces before the adapter is bound
  # are silent no-ops. See `invalidate_all!` and VIRTUAL_MATRIX_ARCHITECTURE.md
  # "Push-Based Adapter Invalidation".
  #
  # Example:
  # ```
  # class MyDataAdapter
  #   include MatrixAdapter
  #
  #   def get_scrollorder : {Array(Int32), Array(Int32)}
  #     {(0...@data.size).to_a, (0...@headers.size).to_a}
  #   end
  #
  #   def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
  #     CrymbleUI::TextInput.new(value: @data[row][col])
  #   end
  #
  #   # ... implement other methods
  # end
  # ```
  module MatrixAdapter
    DEFAULT_ROW_HEIGHT   = 1.0_f64  # In multiples of frame_height
    DEFAULT_COLUMN_WIDTH = 5.0_f64  # In multiples of frame_height

    # Scroll order for rows and columns.
    # Returns {row_order, col_order} arrays.
    # Array sizes implicitly define row_count and col_count.
    # Controls both visibility lifetime AND sticky behavior:
    # - Elements early in the array scroll out first
    # - The tail is scanned BACKWARDS and stays sticky only while the accumulated set is
    #   {0,1,...,k-1} at EVERY step; the scan stops at the first element that breaks it
    #   (sticky lines render on fixed-position layers)
    #
    # So the sticky tail must be DESCENDING — `[.., 1, 0]`. Appending a header block in its
    # natural order ends `[.., 0, 1]`: the first element read is {1}, not {0}, the scan stops
    # immediately, and NOTHING is sticky — with no error anywhere, the headers just become
    # ordinary scrolling content. Two adapters shipped that bug before it was found through a
    # user-visible symptom (a small-table adapter since retired, and embrace's pivot; see
    # VIRTUAL_MATRIX_ARCHITECTURE.md "Sticky Derivation from scroll_order"), so an adapter that
    # knows its header count wants exactly:
    #
    #     (sticky_count...total).to_a + (0...sticky_count).to_a.reverse
    #
    # Default: must be implemented by subclass
    abstract def get_scrollorder : {Array(Int32), Array(Int32)}

    # The widget for the given cell position - a new one, or one the adapter kept from an earlier call (it
    # comes back whole: a cell that leaves is detached, never destroyed; MATRIX_LAWS § Cells).
    # Called by VirtualMatrix when a cell enters the visible region.
    #
    # An adapter that KEEPS its cells (returns the same instance again):
    # - at most one live matrix shows a kept cell at a time (a checked build raises in the matrix's layout);
    # - handing the adapter to the next build's matrix is fine: the cells come back whole;
    # - a matrix that leaves for good (a rebuild left it out or replaced it, its popup closed, its root was replaced)
    #   releases its cells - layers retired, pull nodes released, an open edit committed - and the adapter may hand
    #   them to a later matrix.
    # An adapter that makes fresh cells has nothing to do.
    abstract def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget

    # Called at the start of each render frame the content layer RENDERS (for change-animation buffer
    # swap). A position-only frame — a pure panel drag — skips the viewport_cache body and thus this
    # call (see LAYER_RENDERING_ARCHITECTURE.md "Layer-level gate"). A change that moves a cell version
    # (reactive/push) still wakes the layer, so it is caught; a change detected ONLY by the cell_read
    # poll below (a derived/background-recomputed value with no version bump) is deferred until the next
    # content-rendering frame (e.g. drag release). Bump a version if a change must animate mid-drag.
    def start_frame : Nil
    end

    # Read cell value (for change detection). Default: no-op, returns empty string.
    # NB: polled in start_frame, so a value change surfaced ONLY here (not via a version bump) is not
    # observed on a position-only drag frame — see the start_frame note.
    def cell_read(row : Int32, col : Int32) : String
      ""
    end

    # Custom sizes persisted by VirtualMatrix after drag resize.
    # When set, get_sizes returns these instead of defaults.
    property custom_row_heights : Array(Float64)? = nil
    property custom_col_widths : Array(Float64)? = nil

    # Initial row/col sizes (frame_height multiples). Called at init + invalidate_all!.
    # VirtualMatrix owns the mutable copy (drag resize modifies it directly).
    # Override to set custom sizes (e.g. wider header columns, taller header rows).
    def get_sizes : {Array(Float64), Array(Float64)}
      row_order, col_order = get_scrollorder
      rows = fit_custom_sizes(custom_row_heights, row_order.size, DEFAULT_ROW_HEIGHT)
      cols = fit_custom_sizes(custom_col_widths, col_order.size, DEFAULT_COLUMN_WIDTH)
      {rows, cols}
    end

    # Normalize a persisted custom-size array to EXACTLY `count` entries. The row/column structure
    # can change (rows/columns added or removed) AFTER custom_row_heights/custom_col_widths
    # were persisted on a drag-resize, leaving them the wrong length. Returning a mismatched array
    # desyncs VirtualMatrix's @col_widths from @cols: the ruler iterates 0...@cols while the data
    # extent uses @col_widths, so they disagree (only the ruler scrolls), and get_col_width(col)
    # raises IndexError past the array end (seen in copy_state_from → max_content_scroll_x). Preserve
    # the existing prefix (per-column resize survives), pad new columns with the default, drop removed.
    private def fit_custom_sizes(custom : Array(Float64)?, count : Int32, default : Float64) : Array(Float64)
      return Array.new(count, default) unless custom
      # DUP, never the stored array itself: VirtualMatrix owns the copy it gets back and mutates
      # it in place (drag resize, content sizing), so handing over the adapter's own array makes
      # every such write reach through and rewrite the user's persisted sizes. The drag path hid
      # this by re-persisting identical values immediately; content sizing does not, and the
      # dragged widths were being destroyed the moment it switched on.
      return custom.dup if custom.size == count
      Array.new(count) { |i| custom[i]? || default }
    end

    # The size a cell's content wants, for VirtualMatrix#auto_size. Returns the width the
    # content needs, its natural height, and its line count — the line count separately because
    # the row policy is expressed in lines, and deriving lines from a pixel height would mean
    # re-deriving a widget's chrome arithmetic out here.
    #
    # CONTRACT: this default calls `cell_paint` OUTSIDE the render pass. An adapter whose
    # `cell_paint` carries frame-scoped side effects — recording per-frame state, arming
    # animations — MUST override this method rather than let the default call it.
    #
    # Widgets that cannot report a content width (they have no text of their own) contribute 0,
    # i.e. they never widen a column; a Checkbox is the case that matters.
    #
    # Measured LOOSE, outside any tree: a widget never laid out registers on nothing it reads (the layout input
    # channel), so a throwaway cell is kept by no Source - a bound one included.
    def cell_natural_size(row : Int32, col : Int32) : NamedTuple(width: Float64, height: Float64, lines: Int32)
      widget = cell_paint(row, col)
      loose = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, Float64::INFINITY))
      width = widget.responds_to?(:content_width) ? widget.content_width : 0.0
      lines = widget.responds_to?(:content_line_count) ? widget.content_line_count : 1
      {width: width, height: widget.measure(loose).height, lines: lines}
    end

    # Assign a new string value to a cell (commit edit).
    # Returns the (possibly adjusted) cursor position after assignment.
    # Default: no-op, returns same position.
    def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
      {row, col}
    end

    # Check if cell has content (for cut/paste validation)
    def cell_has_content?(row : Int32, col : Int32) : Bool
      true
    end

    # Optional: Get bounding box for merged cells (used during painting)
    # Default: cell spans only itself
    def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
      { {row, col}, {row, col} }
    end

    # Bounding box for drag/cut operations (may span more cells than painting bounds)
    # Default: same as cell_get_bounding_box. Override for real multi-cell bounds (e.g. a whole row).
    def cell_get_drag_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
      cell_get_bounding_box(row, col)
    end

    # Optional: Get header info for a cell
    # Returns nil for non-header cells
    # Returns {is_header_row, header_level} for header cells
    def cell_get_header_info(row : Int32, col : Int32) : Tuple(Bool, Int32)?
      nil
    end

    # Optional: Get cell name for tooltips/status bar
    def cell_get_name(row : Int32, col : Int32) : String
      "#{row},#{col}"
    end

    # Optional: Get highlight alpha for change animation (0 = no highlight, 1-255 = a white wash at half of it)
    # Override in adapters that track cell changes across frames.
    #
    # THE CONTRACT of a time-based highlight (one whose alpha changes with no write of the grid's): the host signals
    # the grid - VirtualMatrix#mark_cursor_overlay_dirty - whenever the DRAWN highlight changes: on every frame of a
    # fade, on the tick a fade-in reaches full (a stage boundary - the first tick too, when it comes after the fade-in
    # ended), and once when the last highlight ends; never needed
    # through a solid hold. The grid wakes no frame of its own for it: the signal wakes the loop, and the grid then
    # polls a digest of the drawn alphas (VirtualMatrix#poll_overlay_inputs), so a signal on a frame that changes
    # nothing repaints nothing. A frame some other change brings is enough too - but a background grid may get none.
    def cell_highlight_alpha(row : Int32, col : Int32) : UInt8
      0_u8
    end

    # Whether any cells currently have active change highlights - the grid computes its highlight digest, and the
    # cursor overlay scans the visible cells, only while this is true (an idle grid pays one call per frame). A host
    # answers false once nothing is drawn (no highlight with an alpha left to show), not when it next tidies up. See
    # cell_highlight_alpha for the signal contract.
    def has_active_highlights? : Bool
      false
    end

    # Optional: Move cell content from one location to another
    # Returns the new cursor position after move
    def cell_move(from_row : Int32, from_col : Int32, to_row : Int32, to_col : Int32) : Tuple(Int32, Int32)
      {to_row, to_col}
    end

    # === Push-Based Invalidation ===
    # Callbacks set by VirtualMatrix during binding. Adapter authors call
    # invalidate_cell! / invalidate_all! to notify the matrix of changes.
    # Safe when unbound (nil procs = no-ops).

    @_on_invalidate_cell : Proc(Int32, Int32, Nil)?
    @_on_invalidate_all : Proc(Nil)?

    # Framework-internal: called by VirtualMatrix to wire up callbacks
    def _bind_invalidation(on_cell : Proc(Int32, Int32, Nil), on_all : Proc(Nil))
      @_on_invalidate_cell = on_cell
      @_on_invalidate_all = on_all
    end

    # Public API for adapter authors: signal that a single cell changed. Any constituent of a merged cell names it:
    # the grid refreshes the cell that shows (row, col).
    def invalidate_cell!(row : Int32, col : Int32)
      @_on_invalidate_cell.try &.call(row, col)
    end

    # Public API for adapter authors: signal that structure changed (dimensions, sizes,
    # merges, scroll order). This is a CONTRACT, not a courtesy: a bound adapter that
    # changes structure without calling this before the next rebuild/render leaves the
    # matrix's cached layers stale. Enforcement: an unannounced dimension drift detected
    # at reconcile raises under `-Dverify_bounds`; release builds log one
    # `[MATRIX_ADAPTER_CONTRACT]` STDERR warning and self-heal (full clear + re-read).
    # A same-dims structural change cannot be detected there — it MUST be announced.
    # No-op while unbound; a swapped-in instance needs no announcement (identity rule).
    def invalidate_all!
      @_on_invalidate_all.try &.call
    end
  end

  # Convenience module for adapters without sticky headers.
  # The MatrixAdapter invalidation CONTRACT applies here too: announce structural
  # changes — e.g. a changed row_count/col_count — via `invalidate_all!`.
  # Provides a default sequential get_scrollorder derived from
  # row_count and col_count, so implementors only need:
  #
  # ```
  # class MySimpleAdapter
  #   include HeaderlessMatrixAdapter
  #
  #   def row_count : Int32
  #     @data.size
  #   end
  #
  #   def col_count : Int32
  #     @headers.size
  #   end
  #
  #   def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
  #     CrymbleUI::TextInput.new(value: @data[row][col])
  #   end
  # end
  # ```
  module HeaderlessMatrixAdapter
    include MatrixAdapter

    abstract def row_count : Int32
    abstract def col_count : Int32

    def get_scrollorder : {Array(Int32), Array(Int32)}
      {(0...row_count).to_a, (0...col_count).to_a}
    end
  end
end
