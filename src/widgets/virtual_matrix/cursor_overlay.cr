module CrymbleUI
  class VirtualMatrix < Widget
    # === MATRIX OVERLAY WIDGETS ===

    # Shared base for the matrix's non-scrolling overlay widgets (cursor band,
    # drag decals). Each fills its overlay layer, the layer's one widget (render_layer), and is DERIVED from what it
    # reads (CachePolicy::Dynamic): its primitives node captures every input as a Source - the matrix's dimension and
    # scroll Sources, Theme.current, the cursor, flash, drag and delta Sources, the polled caret and highlight digest
    # (VirtualMatrix#poll_overlay_inputs) and the host's signal counters (mark_cursor_overlay_dirty /
    # mark_drag_overlay_dirty) - so nothing marks it: a change re-derives it, the layer repaints that damage, and the
    # frame wakes by the node's enqueue. The back-reference to its matrix is a Source too: the reconcile re-bind
    # (VirtualMatrix#copy_state_from) is a tracked write, and the node re-reads the NEW grid's Sources. Its own size
    # (a tight re-layout to a new layer size) touches its node (Widget#layout). Subclasses only supply to_primitives,
    # which reads `matrix` once and the dimension Sources FIRST (before any early return: a compute that returns
    # while the size caches are empty must still have captured what refills them).
    private abstract class MatrixOverlayWidget < Widget
      include PrimitiveBuilder

      reactive_property matrix : VirtualMatrix

      def initialize(matrix : VirtualMatrix, id : String)
        @matrix = Source(VirtualMatrix).new(matrix)
        super(id: id)
      end

      def cache_policy : CachePolicy
        CachePolicy::Dynamic
      end

      def perform_measure(constraints : BoxConstraints) : Size
        width = constraints.max_width.finite? ? constraints.max_width : 100.0
        height = constraints.max_height.finite? ? constraints.max_height : 100.0
        Size.new(width, height)
      end

      include LeafLayout
    end

    # === CURSOR OVERLAY WIDGET ===

    # Renders cursor row/col highlight bands, the cell flash and the change highlights on the overlay layer.
    # Reads cursor_rc and where the lines are painted (painted_row / painted_col) from the parent matrix
    # at render time - each a Source its node captures (MatrixOverlayWidget).
    private class CursorOverlayWidget < MatrixOverlayWidget
      def initialize(matrix : VirtualMatrix)
        super(matrix, "#{matrix.id}_cursor_overlay")
      end

      def to_primitives(bounds : Rect) : Array(DrawPrimitive)
        m = matrix
        # Every input is read before the early returns, the lines FIRST (sizes, counts, merges, sticky counts, an
        # adapter swap - each reaches invalidate_dimension_caches): a compute that returns early must still have
        # captured what changes it next. Then where the cells stand, the scroll, the cursor, the flash and the caret,
        # the delta and the theme, the host's "the highlights changed" signal and the drawn highlights' digest.
        m.row_dims_rev
        m.col_dims_rev
        m.placed_cells_rev # the flash stands where the cursor cell is painted (painted_rect)
        whole_scroll = m.painted_scroll # the axis Sources: whole-pixel steps only
        cursor_row, cursor_col = m.cursor_rc
        flash_on = m.cursor_flash_on && !m.edit_caret_shown? # the flash yields to the cell's own editor caret
        delta = m.cursor_highlight_delta.abs.clamp(0, 255) # the explicit delta, else the live theme's
        theme = Theme.current
        m.cursor_signal_rev
        m.highlight_digest
        return [] of DrawPrimitive unless m.@cached_col_sizes && m.@cached_row_sizes
        # the cursor is clamped to the line counts where it is read; the placed sizes can briefly lag a shrunk grid
        return [] of DrawPrimitive unless cursor_row < m.placed_row_sizes.size && cursor_col < m.placed_col_sizes.size

        is_sticky_row = cursor_row < m.sticky_row_count
        is_sticky_col = cursor_col < m.sticky_col_count

        # The cursor's row and column, where they are painted (the line rule: a sticky line holds still,
        # any other moves by the whole scroll the grid paints with).
        band_y, row_h = m.painted_row(cursor_row)
        band_x, col_w = m.painted_col(cursor_col)

        band_delta = (delta * 1.5).to_i.clamp(0, 255)
        flash_delta = (delta * 2.5).to_i.clamp(0, 255)
        band_base = theme.grid_cursor_band
        flash_base = theme.grid_cursor_flash
        band_color = Color.new(band_base.r, band_base.g, band_base.b, band_delta.to_u8)
        cell_flash_color = Color.new(flash_base.r, flash_base.g, flash_base.b, flash_delta.to_u8)

        # Sticky region dimensions for clipping (includes ruler space)
        sticky_h = m.sticky_row_height_pixels + m.ruler_row_height_pixels
        sticky_w = m.sticky_col_width_pixels + m.ruler_col_width_pixels

        # Check visibility of each band independently (don't kill both when one is off-screen)
        row_visible = is_sticky_row || (band_y + row_h > sticky_h && band_y < bounds.height)
        col_visible = is_sticky_col || (band_x + col_w > sticky_w && band_x < bounds.width)

        return [] of DrawPrimitive unless row_visible || col_visible

        # Clamp band positions to sticky boundary (don't draw behind sticky area)
        effective_band_y = is_sticky_row ? band_y : {band_y, sticky_h}.max
        effective_band_x = is_sticky_col ? band_x : {band_x, sticky_w}.max
        effective_row_h = row_h - (effective_band_y - band_y)
        effective_col_w = col_w - (effective_band_x - band_x)

        # Clamp bands to actual data extent (prevents visible darkening beyond last row/col
        # since subtractive blending on the content background creates gray stripes).
        # Use actual layer bounds (not widget bounds) for robustness during resize transitions.
        overlay_h = m.cursor_overlay_layer.try(&.bounds.height) || bounds.height
        overlay_w = m.cursor_overlay_layer.try(&.bounds.width) || bounds.width
        total_data_h = m.placed_row_start(m.placed_row_sizes.size) - whole_scroll.y
        total_data_w = m.placed_col_start(m.placed_col_sizes.size) - whole_scroll.x
        data_bottom = {total_data_h, overlay_h}.min
        data_right = {total_data_w, overlay_w}.min

        # Col band: extends into sticky row area to highlight column header,
        # UNLESS cursor is on a sticky col (avoid header-highlighting-header).
        col_band_y = is_sticky_col ? sticky_h : 0.0
        col_band_h = {data_bottom - col_band_y, 0.0}.max

        # Row band: extends into sticky col area to highlight row label,
        # UNLESS cursor is on a sticky row (avoid header-highlighting-header).
        row_band_x = is_sticky_row ? sticky_w : 0.0
        row_band_w = {data_right - row_band_x, 0.0}.max

        # NOTE: cell drag source/target highlights are NOT painted here. They ride
        # their own DragOverlayWidget on a Normal-blend layer (drag_overlay_layer),
        # because this layer's blend mode flips to Subtractive in a light theme —
        # which would invert the fixed salmon decal into its teal-green complement.

        primitives do
          if row_visible
            fill_rect(Rect.new(row_band_x, effective_band_y, row_band_w, effective_row_h), band_color)
          end
          if col_visible
            fill_rect(Rect.new(effective_band_x, col_band_y, effective_col_w, col_band_h), band_color)
          end
          # Skip the whole-cell flash when the cursor cell draws its own caret
          # (a focused TextInput) — the two would compete and read as jitter.
          if row_visible && col_visible && flash_on
            # Size the flash to the CELL, not the row/col pitch: cells are laid out at
            # pitch MINUS grid_spacing (update_visible_cells), so a pitch-sized flash
            # overhangs the inter-row gap below the cell — and as the flash blinks that
            # asymmetric overhang reads as the cell's text jittering ~1px. The row/col
            # bands above deliberately keep the full pitch (a contiguous strip); only the
            # blinking whole-cell flash must match its cell - where it is painted.
            if flash = m.painted_rect(m.get_bounding_box(m.cursor_rc), pitch: false)
              fill_rect(flash, cell_flash_color)
            end
          end

          # Change animation: a white wash on each highlighted cell box, once per box (at the strongest
          # alpha of its cells), where the box is painted. Skipped when idle.
          if (adapter = m.adapter) && adapter.has_active_highlights?
            strongest = {} of Region => UInt8
            m.@visible_rows.each do |r|
              m.@visible_cols.each do |c|
                alpha = adapter.cell_highlight_alpha(r, c)
                next if alpha == 0
                box = m.get_bounding_box({r, c})
                strongest[box] = {strongest[box]? || 0_u8, alpha}.max
              end
            end
            unless strongest.empty?
              painted = m.painted_rects
              strongest.each do |box, alpha|
                next unless rect = painted[box]?
                fill_rect(rect, Color.new(255_u8, 255_u8, 255_u8, (alpha // 2).to_u8))
              end
            end
          end
        end
      end
    end

    # === DRAG OVERLAY WIDGET ===

    # Renders the cell drag source/target highlights (the "salmon" decals that
    # mark the cell being moved and the drop target). Lives on its OWN layer
    # (drag_overlay_layer, Normal blend) rather than the cursor band overlay:
    # the band layer flips to Subtractive blend in a light theme, which would
    # invert this fixed-identity color into its complement (teal-green). Normal
    # alpha compositing keeps the decal salmon over any background, in any theme.
    # OPAQUE salmon. Theme-independent by design: this is an identity marker
    # ("this cell is armed to move"), not a background-adaptive tint. The
    # see-through comes from the LAYER's opacity, NOT the fill alpha: a
    # semi-transparent fill drawn into a transparent-cleared RT is premultiplied
    # over black by the GPU (salmon → muddy grey), which composites to a nearly
    # invisible tint on a light background. layer.opacity attenuates an opaque RT
    # once at composite time instead — the same pattern the drag ghost uses.
    #
    # PUBLIC because it is the app's drop-target signal, not just this widget's: a
    # host that paints its own drop feedback (embrace's field list, through a
    # DropZoneBox) must be able to say the same thing in the same colour rather
    # than copy the value and drift.
    DRAG_HIGHLIGHT_COLOR = Color.new(204_u8, 102_u8, 102_u8, 255_u8)

    private class DragOverlayWidget < MatrixOverlayWidget

      def initialize(matrix : VirtualMatrix)
        super(matrix, "#{matrix.id}_drag_overlay")
      end

      def to_primitives(bounds : Rect) : Array(DrawPrimitive)
        m = matrix
        # Every input is read before the early return, the lines FIRST (MatrixOverlayWidget); then where the cells stand
        # and the scroll (a decal stands where its cells are painted - painted_rect; a pinned cell moves with the scroll
        # on its other axis), and the host's "the decal changed" signal (its cut is adapter state the decal box reads)
        m.row_dims_rev
        m.col_dims_rev
        m.placed_cells_rev
        m.painted_scroll
        m.decal_signal_rev
        adapter = m.adapter
        return [] of DrawPrimitive unless adapter

        cells = [] of Tuple(Int32, Int32)
        # Source: painted only once the source is COMMITTED — a real drag has begun
        # (on_drag_start) or an app-level cut set it. The provisional mouse-down
        # candidate is skipped: DragManager needs the source set eagerly to build
        # the ghost, but a plain click must not flash the decal before a drag starts.
        if (src = m.drag_source_cell) && !m.drag_source_provisional?
          cells << src
        end
        # Target: only ever set during an active drag-over, so no gating needed.
        if tgt = m.drag_target_cell
          cells << tgt
        end

        primitives do
          cells.each do |drag_cell|
            # the drag box where it is painted (its visible part) - nothing when none of it is
            box = adapter.cell_get_drag_bounding_box(drag_cell[0], drag_cell[1])
            m.painted_rect(box).try { |rect| fill_rect(rect, DRAG_HIGHLIGHT_COLOR) }
          end
        end
      end
    end
  end
end
