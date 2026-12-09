module CrymbleUI
  class VirtualMatrix < Widget
    # Why the CURSOR cell looks the way it does on a given frame, on demand: CRYMBLE_CARET_LOG=1
    # (Diagnostics.caret_log?, read once: this sits inside the per-cell loop of every frame). One line per
    # frame, cursor cell only, recording the caret state ALONGSIDE the scroll and the cell's box — the pair a
    # "caret still visible after leaving" report needs.

    private def log_caret_frame(key, widget : Widget) : Nil
      return unless Diagnostics.caret_log?
      return unless key == cursor_rc
      STDERR.puts "[caret] #{key} caret=#{cursor_cell_draws_edit_caret?} " \
                  "needs_render=#{widget.needs_render?} cache=#{widget.has_valid_primitive_cache?} " \
                  "scroll_y=#{@shown_scroll.y.round(1)} y=#{widget.bounds.y.round(1)} " \
                  "h=#{widget.bounds.height.round(1)}"
    end

    # Place the sticky cells for the scroll offset.
    # Sticky layers (row/col/corner) are non-viewport_cache, so they don't apply
    # scroll_offset during compositing. Cells must be positioned at screen-space
    # coordinates for correct alignment with the viewport_cache content layer.
    #
    # Uses TRUE content-space positions (linear sum of sizes) rather than StickyMath
    # offset+positions, because StickyMath output includes a scroll-dependent offset
    # that only works correctly with viewport_cache layers.
    #
    # - sticky_row cells: x = true_x - painted_scroll.x, y = true_y (fixed vertically)
    # - sticky_col cells: x = true_x (fixed horizontally), y = true_y - painted_scroll.y
    # - sticky_corner cells: x = true_x, y = true_y (fixed both ways)
    # - content cells: not touched (viewport_cache handles scroll)
    #
    # So a sticky cell is painted AT its bounds: VirtualMatrix#paint_shift_for shifts it by nothing, and
    # painted_rect reads its bounds as they are. Where a sticky cell belongs is ONE method, sticky_cell_rect,
    # which this pass applies to the existing cells and update_visible_cells to the ones it creates.
    #
    # It marks no band itself: a cell it moves marks its own band (Widget#note_position_change), one it resizes
    # re-derives its primitives (which marks it), a created one is marked where it is put on its band
    # (sync_cells_to_layers) and a detached one marks the band it leaves (detach_cell) - so a band nothing changed on
    # runs no pass.
    private def reposition_sticky_cells
      sticky_rows = sticky_row_count
      sticky_cols = sticky_col_count
      return if sticky_rows == 0 && sticky_cols == 0
      return if @active_cells.empty?

      return unless @cached_col_sizes && @cached_row_sizes
      {% if flag?(:cache_validation) %} validate_sticky_bounds(sticky_rows, sticky_cols) {% end %}
      col_view, row_view = sticky_axis_views

      @active_cells.each do |key, widget|
        row, col = key
        next unless row < sticky_rows || col < sticky_cols

        log_caret_frame(key, widget)
        target = sticky_cell_rect(key, col_view, row_view)
        new_x, new_y, new_w, new_h = target.x, target.y, target.width, target.height

        # Only reposition/resize if changed (avoids unnecessary layout calls)
        if widget.bounds.x != new_x || widget.bounds.y != new_y || widget.bounds.width != new_w || widget.bounds.height != new_h
          # A position-only move keeps the cell's primitives (they are local-space): its layout marks the band,
          # whose record repaints both places (Widget#note_position_change). A size change re-derives them.
          size_changed = widget.bounds.width != new_w || widget.bounds.height != new_h
          cell_constraints = BoxConstraints.tight(Size.new(new_w, new_h))
          lay_out_cell(widget, cell_constraints, Vec2.new(new_x, new_y))
          widget.invalidate_primitive_cache if size_changed
        end
      end
      {% if flag?(:cache_validation) %} @placed_for = sticky_placement_inputs {% end %}
      {% if flag?(:verify_bounds) %} verify_sticky_positions! {% end %}
    end

    # The per-axis context StickyMath.compound_axis places a merged span with - built once per pass (this one, and
    # update_visible_cells' creation). Y passes shifted: nil (physical-only) - pending its own arc.
    private def sticky_axis_views : {AxisView, AxisView}
      scroll = painted_scroll
      {AxisView.new(
        sizes: placed_col_sizes, cum: placed_col_cum, ruler_offset: ruler_col_width_pixels,
        sticky_extent: sticky_col_width_pixels + ruler_col_width_pixels,
        viewport_extent: bounds.width, scroll_q: scroll.x,
        shifted: @cached_col_shifted, park: OFFSCREEN_PARK),
       AxisView.new(
        sizes: placed_row_sizes, cum: placed_row_cum, ruler_offset: ruler_row_height_pixels,
        sticky_extent: sticky_row_height_pixels + ruler_row_height_pixels,
        viewport_extent: bounds.height, scroll_q: scroll.y,
        shifted: nil, park: OFFSCREEN_PARK)}
    end

    # Where a sticky cell belongs this frame, in the matrix's own space - the ONE placement rule of a sticky cell,
    # for the cells the sticky pass moves and the ones update_visible_cells creates. A plain cell is its line on each
    # axis (painted_col / painted_row: pinned on its sticky axis, moved by painted_scroll on the other), inset by the
    # grid gap. A merged span on a SCROLLING axis is placed by StickyMath.compound_axis (it pins at the band edge and
    # shrinks as its constituents scroll under it - zero when wholly out); on its PINNED axis it is its span, from
    # the placed sizes (a merged cell in pinned lines - Embrace's record-label spans - follows a resize of its
    # lines). Both axes are computed, none read back from the widget's bounds.
    #
    # X KEEPS the box-level pin. The ink rule that replaces it on Y has no horizontal counterpart: `ink_region`
    # is consumed by the `vcentered_*` family, and cell text is hard left-aligned at padding (text.cr) with no
    # `hcentered_*` owner anywhere. Take this away without a replacement and a column header scrolls out with its
    # span - measured in the demo, field report 2026-09-06 image #49 ("1a"/"2a" scrolling out immediately).
    # A SPAN keeps compound_axis on Y too, and the reason is not the pin: `compound_axis` also computes the span's
    # extent under SHIFTED-OUT constituents (AxisView#shifted, the sticky-tail work), so a span's height is NOT
    # `cum[hi+1] - cum[lo]` once the grid compacts; giving Y the natural span was tried twice and backed out twice
    # (compound_shifted_visibility_spec's equivalence lock). KNOWN COST, unfixed: the clipping sits a group label
    # at the MIDDLE of the visible slice, and once the slice gets short the label can fall outside it (field
    # report 2026-09-06, image #45); the box pin engages at a threshold and shifts the label 1-3px while the ruler
    # beside it moves smoothly (field report 2026-09-06 (a)).
    private def sticky_cell_rect(key : Tuple(Int32, Int32), col_view : AxisView, row_view : AxisView) : Rect
      row, col = key
      bounding = get_bounding_box(key)
      compound = bounding[0] != bounding[1]
      x, w = if !compound
               pos, pitch = painted_col(col)
               {pos, pitch - grid_spacing}
             elsif col < sticky_col_count
               {placed_col_start(col), calculate_merged_width(bounding, placed_col_sizes) - grid_spacing}
             else
               pos, extent = Widgets::VirtualMatrix::StickyMath.compound_axis(col_view, bounding[0][1], bounding[1][1], placed_col_start(col))
               {pos, extent == 0.0 ? 0.0 : {extent - grid_spacing, 1.0}.max}
             end
      y, h = if !compound
               pos, pitch = painted_row(row)
               {pos, pitch - grid_spacing}
             elsif row < sticky_row_count
               {placed_row_start(row), calculate_merged_height(bounding, placed_row_sizes) - grid_spacing}
             else
               pos, extent = Widgets::VirtualMatrix::StickyMath.compound_axis(row_view, bounding[0][0], bounding[1][0], placed_row_start(row))
               {pos, extent == 0.0 ? 0.0 : {extent - grid_spacing, 1.0}.max}
             end
      Rect.new(x, y, w, h)
    end

    {% if flag?(:cache_validation) %}
      # What the sticky pass placed the cells for: the painted scroll, the lines (the dimension Sources' counts) and the
      # rulers' extents. While these hold, nothing but the pass may move a sticky cell.
      @placed_for : {Vec2, UInt64, UInt64, Float64, Float64}? = nil

      private def sticky_placement_inputs : {Vec2, UInt64, UInt64, Float64, Float64}
        {painted_scroll, @row_dims_rev.version, @col_dims_rev.version, ruler_col_width_pixels, ruler_row_height_pixels}
      end

      # The cache validator's sticky-bounds invariant, at the start of a pass: where the inputs the cells were placed
      # for still hold, a sticky cell off its line was moved behind the pass (a stale writer) - a LayoutCache failure.
      # cv's pixel check cannot see this class: the fresh render and the bands both read widget.bounds.
      private def validate_sticky_bounds(sticky_rows : Int32, sticky_cols : Int32) : Nil
        return unless @placed_for == sticky_placement_inputs
        stale = stale_sticky_cells(sticky_rows, sticky_cols)
        return if stale.empty?
        CacheValidation.record_failure(CacheValidation::CacheLevel::LayoutCache, "virtual_matrix:#{@id || "?"}",
          stale.size, @active_cells.size, {0, 0, 0_u32, 0_u32})
      end
    {% end %}

    # Every non-compound sticky cell whose bounds differ from its line (painted_col / painted_row, asked NOW):
    # pinned on its sticky axis, moved by painted_scroll on the other. That is the "sticky cell positioned from a
    # stale cache" bug (the column-widen ruler/data desync, 2026-05-30) - bounds set from an old position, or not
    # refreshed this frame. The rule is the one the pass places cells with, so this catches a pass that did not
    # run or skipped a cell, not a wrong rule (the pixel specs do that). A few comparisons over the header cells.
    {% if flag?(:verify_bounds) || flag?(:cache_validation) %}
    private def stale_sticky_cells(sticky_rows : Int32, sticky_cols : Int32) : Array(String)
      found = [] of String
      @active_cells.each do |key, widget|
        row, col = key
        next unless row < sticky_rows || col < sticky_cols
        bb = get_bounding_box(key)
        next if bb[0] != bb[1] # compound cells size themselves; checked elsewhere
        exp_x = painted_col(col)[0]
        exp_y = painted_row(row)[0]
        next unless (widget.bounds.x - exp_x).abs > 1.0 || (widget.bounds.y - exp_y).abs > 1.0
        found << "key=(#{row},#{col}) expected=(#{exp_x.round(1)},#{exp_y.round(1)}) actual=(#{widget.bounds.x.round(1)},#{widget.bounds.y.round(1)})"
      end
      found
    end
    {% end %}

    # Dev assertion (build with -Dverify_bounds, e.g. in CI): the frame the bounds go wrong.
    {% if flag?(:verify_bounds) %}
      private def verify_sticky_positions!
        return if sticky_row_count == 0 && sticky_col_count == 0
        stale_sticky_cells(sticky_row_count, sticky_col_count).each do |v|
          STDERR.puts "[VERIFY_BOUNDS] matrix##{@id}: sticky cell #{v} scroll=(#{@shown_scroll.x.round(1)},#{@shown_scroll.y.round(1)})"
        end
      end
    {% end %}
  end
end
