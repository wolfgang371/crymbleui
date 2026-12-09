module CrymbleUI
  class VirtualMatrix < Widget
    # === CURSOR AND NAVIGATION ===

    # Set cursor from cell coordinates.
    # Stores the exact clicked cell, not the top-left of merged region.
    # This allows cursor to be at any cell within a compound region.
    def set_cursor_from_cell(cell : Tuple(Int32, Int32))
      place_cursor(cell)
    end

    # Every cursor placement ends here, and ends with the cursor cell holding the proxy. An arrow
    # commits and drops the proxy before moving, so re-arming only on a MOVE left a cursor that hit
    # the grid's edge with no editor, and the next character with nowhere to go.
    private def place_cursor(cell : Tuple(Int32, Int32)) : Nil
      old_cursor = cursor_rc
      self.cursor_rc = cell
      cursor_placed(old_cursor)
    end

    # What follows every placement: the flash restarts on a move, and the cursor cell takes the proxy (the keystroke
    # target) - none when no cell is instantiated there yet
    private def cursor_placed(old_cursor : Tuple(Int32, Int32)) : Nil
      start_cursor_flash if cursor_rc != old_cursor
      update_proxy_focus if cursor_rc != old_cursor || @proxy_edit.nil?
    end

    # Move the cell cursor: an arrow steps its index (up/down the row, left/right the column) one line towards its
    # end, clamped to the grid, and with Ctrl goes to that end; Home and End take the column to its first or last line,
    # with Ctrl the row too. Tab steps the cells in row order, wrapping round (Shift+Tab back). A cell index moves -
    # not focus geometry (FocusNavigator's Direction).
    def move_cursor(direction : Symbol, ctrl : Bool = false, shift : Bool = false)
      row, col = cursor_rc

      case direction
      when :up    then row = cursor_step(row, -1, @rows.get, ctrl)
      when :down  then row = cursor_step(row, 1, @rows.get, ctrl)
      when :left  then col = cursor_step(col, -1, @cols.get, ctrl)
      when :right then col = cursor_step(col, 1, @cols.get, ctrl)
      when :home, :end
        sign = direction == :home ? -1 : 1
        col = cursor_step(col, sign, @cols.get, true)
        row = cursor_step(row, sign, @rows.get, true) if ctrl
      when :tab
        # Tab wraps to next row, Shift+Tab wraps to previous row
        total_cells = @rows.get * @cols.get
        return if total_cells == 0 # degenerate grid: nothing to move to (avoid % 0)
        flat_index = row * @cols.get + col
        if shift
          flat_index -= 1
        else
          flat_index += 1
        end
        # Wrap around
        flat_index = flat_index % total_cells
        flat_index = total_cells + flat_index if flat_index < 0
        row = flat_index // @cols.get
        col = flat_index % @cols.get
      end

      place_cursor({row, col})
    end

    # `index` one line towards `sign` (-1 the first line, +1 the last of `count`), clamped; with `to_end`, that end
    private def cursor_step(index : Int32, sign : Int32, count : Int32, to_end : Bool) : Int32
      if sign < 0
        to_end ? 0 : {index - 1, 0}.max
      else
        to_end ? count - 1 : {index + 1, count - 1}.min
      end
    end

    # === PROXY FOCUS ===

    # Commit an ended proxy edit: a TextInput whose value moved from what it showed when it took the keyboard (the
    # record's commit baseline - whatever its own Enter or Escape did since, and whoever wrote the value) is
    # persisted by adapter.cell_assign.
    private def commit_proxy_edit(edit : ProxyEdit) : Nil
      return unless (editor = edit.widget.as?(TextInput)) && editor.value != edit.baseline
      row, col = edit.rc
      if new_rc = @adapter.try &.cell_assign(row, col, editor.value)
        # Preserve any cursor delta already applied (e.g., arrow key moved before commit)
        delta_row = cursor_rc[0] - row
        delta_col = cursor_rc[1] - col
        self.cursor_rc ={new_rc[0] + delta_row, new_rc[1] + delta_col}
      end
    end

    # Update proxy focus to match the current cursor cell.
    # Called when cursor moves, when VirtualMatrix gains focus, or when cursor cell is created.
    private def update_proxy_focus
      # Don't establish proxy on cells that are about to be destroyed
      return if @pending_invalidate_all
      # No change needed: the cursor cell holds the proxy - kept while it is the cursor cell, even disabled since (it
      # then hears nothing: proxy_listener), as FocusManager keeps a disabled holder - or no cell holds it and none
      # takes it
      held = proxy_focused_widget
      return if held ? held.same?(cursor_cell[0]) : cursor_target[0].nil?

      # Commit edit and deactivate old. Its cell_assign may move the cursor (the record went elsewhere), invalidate
      # the grid or re-enter here, so what to activate is read after it.
      clear_proxy_focus
      return if @pending_invalidate_all || @proxy_edit

      # Activate new, its commit baseline what it shows now
      target, handle_rc = cursor_target
      return unless target
      @proxy_edit = ProxyEdit.new(target, handle_rc, target.as?(TextInput).try(&.value))
      target.activate_proxy_focus
    end

    # The widget that takes the keyboard at the cursor (a cursor_cell that takes_keyboard? - a disabled cell gets no
    # proxy, so no key and no typed char), and its coordinate
    private def cursor_target : {Widget?, {Int32, Int32}}
      cell_widget, handle_rc = cursor_cell
      {cell_widget.try { |widget| widget if widget.takes_keyboard? }, handle_rc}
    end

    # The widget at the cursor, and the coordinate it is keyed by: the cursor cell's own, or, for a cursor on a
    # merged region's other cells, the region's widget and its top-left. Nil when no cell is instantiated there.
    private def cursor_cell : {Widget?, {Int32, Int32}}
      key = widget_key(cursor_rc)
      cell_widget = key.try { |k| @active_cells[k]? }

      # The coordinate to store as the proxy edit's rc. For a cursor on a NON-handle sub-cell of
      # a merged region, normalize to the region's STATIC top-left so
      # commit_proxy_edit persists to the same coordinate the cell is PAINTED at (paint
      # normalizes identically, vm:1720-1723) and the stored rc stays consistent with the
      # handle widget the proxy edit points at — otherwise commit's delta math mixes a
      # raw-rc delta with the canonical new_rc and mislands the cursor. A directly-keyed cell
      # (non-merged, or the cursor on a region's dynamic handle) keeps cursor_rc; in the rare
      # scrolled-off case where the dynamic handle isn't the static top-left the adapter
      # re-normalizes it (embrace map_index) and a for_edit snap re-canonicalizes on next
      # establish.
      handle_rc = key == cursor_rc ? cursor_rc : get_top_left_cell(cursor_rc)

      {cell_widget, handle_rc}
    end

    # The grid swallows every Escape and hands it to the cursor cell's editor, so it USES one exactly when
    # that editor would (an edit to abort). An open list is not asked here: opening it moves the focus to
    # the list's own filter field, which answers for itself.
    private def uses_escape? : Bool
      proxy_listener.try(&.consumes_escape?) || false
    end

    # True when the cursor cell is in character-edit mode (draws its own caret) —
    # the whole-cell cursor flash is then suppressed (the caret is the indicator).
    # In cell-nav mode this is false, so the flash marks the cell (consistent across
    # cell types). Order-independent guard consulted by the overlay paint.
    def cursor_cell_draws_edit_caret? : Bool
      !!proxy_focused_widget.try(&.draws_edit_caret?)
    end

    # End the proxy edit (on blur, a cursor move, cell destruction): commit it, then its widget lets go. Taken off
    # first: a commit's cell_assign can invalidate the grid (invalidate_all! → clear_proxy_focus), which then finds
    # nothing left to end.
    private def clear_proxy_focus : Nil
      return unless edit = @proxy_edit
      @proxy_edit = nil
      commit_proxy_edit(edit)
      edit.widget.deactivate_proxy_focus
    end

    # === END PROXY FOCUS ===

    # The host's signal that what the cursor overlay draws from ADAPTER state changed - its change highlights
    # (Embrace's change-highlight timer). Only a signal: it bumps cursor_signal_rev, which the overlay's node reads,
    # so the overlay re-derives and its node's enqueue wakes the loop (a background grid too). Nothing of the grid's
    # own needs it: the overlay reads every input of its own as a Source (MatrixOverlayWidget).
    def mark_cursor_overlay_dirty
      @cursor_signal_rev.set(@cursor_signal_rev.version &+ 1)
    end

    # The host's signal that what the drag overlay draws from ADAPTER state changed (Embrace's cut marker): a bump of
    # decal_signal_rev, which the drag overlay's node reads - as mark_cursor_overlay_dirty.
    def mark_drag_overlay_dirty
      @decal_signal_rev.set(@decal_signal_rev.version &+ 1)
    end

    CURSOR_FLASH_MS = 400

    # Start or restart cursor flash cycle on the overlay layer.
    private def start_cursor_flash
      # Cancel existing timer
      if timer_id = @cursor_flash_timer_id
        Widget.scheduler.cancel(timer_id)
      end

      # Start highlighted immediately (visual feedback on keypress)
      self.cursor_flash_on = true

      # Schedule repeating toggle - the overlay reads the phase (a Source): each toggle re-derives it and wakes the loop
      @cursor_flash_timer_id = Widget.scheduler.schedule(CURSOR_FLASH_MS.milliseconds, repeating: true) do
        self.cursor_flash_on = !cursor_flash_on
      end
    end

    # Stop cursor flash
    private def stop_cursor_flash
      if timer_id = @cursor_flash_timer_id
        Widget.scheduler.cancel(timer_id)
        @cursor_flash_timer_id = nil
      end
      self.cursor_flash_on = false
    end

    # Cancel cursor flash timer without visual side-effects.
    # Used during reconciliation to prevent orphaned timers on old instances.
    def stop_cursor_flash_for_transfer
      if timer_id = @cursor_flash_timer_id
        Widget.scheduler.cancel(timer_id)
        @cursor_flash_timer_id = nil
      end
    end

    # Scroll the CARET into view, not just its cell.
    #
    # `snap_to_cursor` works at cell granularity, which was enough while a cell always fitted: put
    # the cell on screen and the caret was on screen with it. A content-sized cell can now be larger
    # than the viewport, so the caret walks inside a cell that is already "visible" and
    # leaves the screen with nothing following it — you type blind.
    #
    # The caret's geometry belongs to the editor, so it is ASKED for rather than re-derived; a
    # widget that draws no caret answers nothing and this is a no-op. Sticky lines are skipped for
    # the same reason `snap_to_cursor` skips them: they do not scroll, and what carries the caret
    # there is the editor's own two-axis offset — measured, not assumed (a 63-character label in a
    # 100px header cell scrolls its editor 440px), and guarded in `auto_size_spec`.
    #
    # Driven from the two KEY entry points only. A mouse click needs no counterpart: it puts the
    # caret where the user clicked, which is on screen by construction.
    #
    # O(1): the caret's cell position is read from the per-resize cumulative arrays, so no prefix
    # sums are walked on the keystroke path. (It used to read `@active_cells[...].bounds` instead,
    # which is only content-space for a cell on the CONTENT layer — see the note at the arithmetic.)
    def snap_to_caret : Nil
      widget = proxy_focused_widget
      return unless widget && widget.responds_to?(:caret_rect)
      caret = widget.caret_rect
      return unless caret
      row, col = cursor_rc
      # PER AXIS. A sticky column is pinned horizontally and says nothing about whether the view
      # must scroll DOWN to the caret; the old `||` read "either axis pinned -> nothing to do" and
      # so swallowed every snap in a grid where all columns are sticky — which a 3-column pivot is,
      # since [2,1,0]'s trailing run is the whole set (field report 2026-09-05: Enter on a tall
      # multi-line cell scrolled nothing and showed no caret). Only a cell pinned on BOTH axes is
      # genuinely unscrollable.
      return if row < sticky_row_count && col < sticky_col_count
      return unless cells_area?
      vp_w, vp_h = @cells_area.width, @cells_area.height

      # The caret in CONTENT space, taken from the RULERS rather than from `cell.bounds`: a cell on
      # a sticky layer carries SCREEN coordinates on its scrolling axis (reposition_sticky_cells
      # writes `content - scroll` there), so reading bounds would have been content-space for a
      # content cell and screen-space for a sticky one — the same double-count that once let the
      # view scroll only downwards, reintroduced through the axis this method just started serving.
      # Cumulative arrays keep it O(1), which is what makes this affordable per keystroke.
      content_x = placed_col_start(col)
      content_y = placed_row_start(row)
      caret_left = content_x + caret.x
      caret_top = content_y + caret.y
      caret_right = caret_left + caret.width
      caret_bottom = caret_top + caret.height

      sticky_w = sticky_col_width_pixels + ruler_col_width_pixels
      sticky_h = sticky_row_height_pixels + ruler_row_height_pixels
      new_x = scroll_offset.x
      new_y = scroll_offset.y
      unless row < sticky_row_count # a pinned ROW does not move vertically, so nothing to follow
        new_y = caret_top - sticky_h if caret_top - new_y < sticky_h
        new_y = caret_bottom - vp_h if caret_bottom - new_y > vp_h
      end
      unless col < sticky_col_count # ...and the horizontal dual
        new_x = caret_left - sticky_w if caret_left - new_x < sticky_w
        new_x = caret_right - vp_w if caret_right - new_x > vp_w
      end

      clamped = Vec2.new(new_x.clamp(0.0, max_content_scroll_x), new_y.clamp(0.0, max_content_scroll_y))
      return if clamped == scroll_offset
      write_scroll(clamped)
      apply_scroll
    end

    # Auto-scroll to keep cursor visible: a scroll write, served by the layout it causes (as the wheel's).
    # When for_edit is true, snaps to show the full merged region (for typing/editing).
    # When for_edit is false (default), snaps to the single cursor cell (for navigation).
    def snap_to_cursor(for_edit : Bool = false)
      return unless @content_layer
      return if @rows.get == 0 || @cols.get == 0 # degenerate grid: no cell to scroll into view

      row, col = cursor_rc
      viewport_width, viewport_height = @cells_area.width, @cells_area.height

      # Build sizes and scroll_order (same as update_visible_cells)
      col_sizes = placed_col_sizes
      row_sizes = placed_row_sizes

      # For editing, use full bounding box so the entire merged region is visible.
      # For navigation, just ensure the single cursor cell is visible.
      if for_edit
        bounding = get_bounding_box(cursor_rc)
        min_row, min_col = bounding[0]
        max_row, max_col = bounding[1]
      else
        min_row, min_col = cursor_rc
        max_row, max_col = cursor_rc
      end

      # Geometric snap: use data positions relative to sticky header sizes.
      # In CrymbleUI, content scrolls uniformly in content_layer and sticky headers
      # are painted on separate layers on top. scroll_order does NOT affect visual
      # clipping of content cells, so visibility depends purely on geometry.
      new_scroll_x = scroll_offset.x
      new_scroll_y = scroll_offset.y

      # Horizontal: snap only for non-sticky columns
      unless min_col < sticky_col_count
        data_pos_x = (0...min_col).sum { |c| col_sizes[c] }
        merged_width = (min_col..max_col).sum { |c| col_sizes[c] }
        sticky_w = (sticky_col_width_pixels + ruler_col_width_pixels).to_i32
        ruler_col_w_i = ruler_col_width_pixels.to_i32
        scroll_x_i = scroll_offset.x.to_i32 # snap-exempt: content-space scroll-into-view
        vp_w = viewport_width.to_i32

        # Cell content-space position includes ruler offset: ruler_col_w + data_pos_x
        screen_left = ruler_col_w_i + data_pos_x - scroll_x_i
        screen_right = ruler_col_w_i + data_pos_x + merged_width - scroll_x_i

        # A cell WIDER than the room it has satisfies both tests at once, and each branch's snap
        # re-arms the other: consecutive calls then alternate (measured 552/206 before this guard),
        # and the same cell showed its head or its tail depending on which side you arrived from.
        # Such a cell aligns its LEADING edge — you read a value from its start, and the cut marker
        # says the rest is there. (The vertical twin below is the same rule.)
        if screen_left < sticky_w || merged_width > vp_w - sticky_w
          # Left edge hidden behind sticky header + ruler → snap left
          new_scroll_x = (ruler_col_w_i + data_pos_x - sticky_w).to_f64
        elsif screen_right > vp_w
          # Right edge off-screen → snap right
          new_scroll_x = (ruler_col_w_i + data_pos_x + merged_width - vp_w).to_f64
        end
      end

      # Vertical: snap only for non-sticky rows
      unless min_row < sticky_row_count
        data_pos_y = (0...min_row).sum { |r| row_sizes[r] }
        merged_height = (min_row..max_row).sum { |r| row_sizes[r] }
        sticky_h = (sticky_row_height_pixels + ruler_row_height_pixels).to_i32
        ruler_row_h_i = ruler_row_height_pixels.to_i32
        scroll_y_i = scroll_offset.y.to_i32 # snap-exempt: content-space scroll-into-view
        vp_h = viewport_height.to_i32

        # Cell content-space position includes ruler offset: ruler_row_h + data_pos_y
        screen_top = ruler_row_h_i + data_pos_y - scroll_y_i
        screen_bottom = ruler_row_h_i + data_pos_y + merged_height - scroll_y_i

        # Taller than the room it has: leading edge, as on X above.
        if screen_top < sticky_h || merged_height > vp_h - sticky_h
          # Top edge hidden behind sticky header + ruler → snap up
          new_scroll_y = (ruler_row_h_i + data_pos_y - sticky_h).to_f64
        elsif screen_bottom > vp_h
          # Bottom edge off-screen → snap down
          new_scroll_y = (ruler_row_h_i + data_pos_y + merged_height - vp_h).to_f64
        end
      end

      # Clamp scroll values
      new_scroll_y = new_scroll_y.clamp(0.0, max_content_scroll_y)
      new_scroll_x = new_scroll_x.clamp(0.0, max_content_scroll_x)

      if new_scroll_y != scroll_offset.y || new_scroll_x != scroll_offset.x
        self.scroll_offset = Vec2.new(new_scroll_x, new_scroll_y)
      end
    end
  end
end
