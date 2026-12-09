require "../core/widget"
require "../core/types"
require "../core/recursive_grid_data"
require "../dsl/primitive_builder"
require "./vstack"

module CrymbleUI
  # RecursiveGrid layout widget
  # Arranges children in a 2D grid with automatic cell spanning
  #
  # Cells can contain widgets OR nested RecursiveGrids.
  # Nested grids automatically cause sibling cells to span multiple rows/columns.
  #
  # ## Example
  #
  # ```crystal
  # recursive_grid([
  #   [button("A") { }, button("B") { }],
  #   [button("C") { }, recursive_grid([
  #     [button("D1") { }],
  #     [button("D2") { }]
  #   ])]
  # ])
  # # Result: A and C span 2 rows because nested grid has 2 rows
  # # [A, B ]
  # # [A, D1]
  # # [C, D2]
  # ```
  # A cell moved away (add_child of it elsewhere) is still placed by the grid's own structure: unsupported for now.
  class RecursiveGrid < Widget
    include PrimitiveBuilder

    # Spacing between cells
    reactive_property spacing : Float64 = 0.0

    # Border width in pixels
    BORDER_WIDTH = 2.0

    # The underlying grid data structure
    @grid : RecursiveGridData::Grid(Widget)

    # Border color (nil = no border)
    # Source-backed: its measure reads it (the border padding), so a write re-lays the grid out
    reactive_property border_color : Color?

    # Cell background color (nil = no auto-wrap)
    # When set, non-RecursiveGrid cells are wrapped in VStack with this background
    # Source-backed: getter auto-captures, setter only re-renders (no layout)
    reactive_property cell_background_color : Color?

    # The row heights and column widths the last layout laid the cells out by: its kept plan's, or the ones its
    # parent handed it. Layout state - written by perform_layout only (measure is side-effect-free: it keeps a plan)
    @row_heights : Array(Float64) = [] of Float64
    @col_widths : Array(Float64) = [] of Float64

    # A measure's plan: the size, the column widths and row heights scaled to it, the border padding and the
    # spacing read. ONE computation: measure keeps it (KeptPlans), perform_layout lays the cells out by it.
    private record GridPlan, size : Size, cols : Array(Float64), rows : Array(Float64), padding : Float64,
      spacing : Float64

    kept_plans plans : GridPlan

    # ...and its two pass memos back what their questions asked
    protected def kept_plan_backs?(token : UInt64) : Bool
      previous_def || token == @natural_widths_serial || token == @heights_serial
    end

    # What measure's two passes found, each with the key it holds for (`measure_key`; the row heights also with the
    # width they were measured at): the natural column widths (pass 1) and the row heights before scaling (pass 2)
    @natural_widths : Array(Float64) = [] of Float64
    @natural_widths_key : {UInt64, UInt64}? = nil
    @heights : Array(Float64) = [] of Float64
    @heights_key : {UInt64, UInt64, Float64}? = nil

    # Track nested RecursiveGrid widgets (maps inner_grid -> widget)
    @nested_widgets : Hash(RecursiveGridData::Grid(Widget), RecursiveGrid)

    # Structural flags (computed once in initialize, never change)
    @has_direct_leaves : Bool = false
    @level1_grids_with_leaves : Set(RecursiveGridData::Grid(Widget)) = Set(RecursiveGridData::Grid(Widget)).new

    # The column widths and row heights a parent hands this grid so its cells line up with the other rows / columns
    # (the all-nested case; whether a grid is handed them is fixed by its parent's structure, and a grid keeps its
    # parent - moving a cell is unsupported, see the class doc). An INPUT of this grid's layout, kept: a layout with
    # other sizes cannot be skipped, one with the same may be.
    # A change is compared by value: a float that differs by a hair costs one more layout, never a wrong skip. A plan
    # input its measure reads, so a write tells the grid (the layout input channel): a kept plan of the old sizes
    # never answers, and a layout with other sizes is not skipped.
    reactive_property parent_sizes : {Array(Float64), Array(Float64)}? = nil

    # Border padding (border line + visual padding inside)
    # Extra padding creates visible gap between border and content
    # Protected so parent grids can account for it in column size calculations
    protected def border_padding : Float64
      border_color ? BORDER_WIDTH + 4.0 : 0.0
    end

    def initialize(
      content : Array(Array(Widget)) = [] of Array(Widget),
      id : String? = nil,
      spacing : Float64 = 0.0,
      cell_background_color : Color? = nil
    )
      @spacing = Source(Float64).new(spacing)
      @cell_background_color = Source(Color?).new(cell_background_color)
      super(id: id)
      @border_color = Source(Color?).new(nil)
      @nested_widgets = {} of RecursiveGridData::Grid(Widget) => RecursiveGrid

      # Convert content, extracting inner grids from nested RecursiveGrid widgets
      # This allows proper spanning when RecursiveGrids are nested
      # We also track the widget so we can preserve it for rendering (borders, etc.)
      # If cell_background_color is set, wrap non-RecursiveGrid cells in VStack
      converted_content = content.map do |row|
        row.map do |cell|
          if cell.is_a?(RecursiveGrid)
            # Extract the inner grid for proper nesting/spanning
            inner = cell.inner_grid
            @nested_widgets[inner] = cell  # Remember the widget!
            inner.as(Widget | RecursiveGridData::Grid(Widget))
          elsif bg = cell_background_color
            # Wrap in VStack with background color for proper span visualization.
            # VStack is used here, but HStack would work equally well for a single-child
            # wrapper - both position the child at (0,0) and fill bounds with background.
            wrapper = VStack.new(background_color: bg)
            wrapper.add_child(cell)
            wrapper.as(Widget | RecursiveGridData::Grid(Widget))
          else
            cell.as(Widget | RecursiveGridData::Grid(Widget))
          end
        end
      end
      @grid = RecursiveGridData::Grid(Widget).new(converted_content)

      # Recursively collect nested widgets from child RecursiveGrids so that
      # level-2+ grids are available for all-nested measurement. Without this,
      # the outer grid can't see sub-grids within level-1 grids.
      collect_queue = @nested_widgets.values.dup
      while child_rg = collect_queue.pop?
        child_rg.nested_widgets_map.each do |inner_grid, rg_widget|
          unless @nested_widgets.has_key?(inner_grid)
            @nested_widgets[inner_grid] = rg_widget
            collect_queue << rg_widget
          end
        end
      end

      # Register direct leaf widgets as children (not those inside nested grids)
      @grid.elements do |widget, _bmin, _bmax, local_grid, _local_index|
        add_child(widget) if local_grid == @grid
      end

      # Register nested RecursiveGrid widgets as children (level 1 = direct children)
      @grid.grids do |level, grid, _bmin, _bmax|
        if level == 1 && @nested_widgets.has_key?(grid)
          add_child(@nested_widgets[grid])
        end
      end

      # Cache structural properties for measure/layout
      @grid.elements do |_w, _bmin, _bmax, local_grid, _li|
        if local_grid == @grid
          @has_direct_leaves = true
          break
        end
      end
      unless @has_direct_leaves
        @grid.grids do |level, grid, _bmin, _bmax|
          next unless level == 1 && @nested_widgets.has_key?(grid)
          @grid.elements do |_w, _bmin2, _bmax2, lg, _li|
            if lg == grid
              @level1_grids_with_leaves.add(grid)
              break
            end
          end
        end
      end
    end

    # Access to inner grid (for nesting extraction)
    protected def inner_grid : RecursiveGridData::Grid(Widget)
      @grid
    end

    # Access to nested widgets map (for recursive collection in parent grids)
    protected def nested_widgets_map : Hash(RecursiveGridData::Grid(Widget), RecursiveGrid)
      @nested_widgets
    end

    # Override label for path_id generation
    def label : String?
      "recursive_grid"
    end

    # Measure total size needed for grid: the column widths and row heights perform_layout lays the cells out by,
    # kept as its plan. Pass 1: every cell's natural width (`natural_width`), for the column widths, which are then
    # scaled to the width the grid gets (up or down: a nested grid's accumulated border padding can exceed its
    # cell). Pass 2: every cell at the width it is LAID OUT at - its scaled span, by the same mapping layout uses -
    # for the row heights (`heights_at`), scaled likewise to the height. A cell whose height follows its width (a
    # flow in a scaled-down column) is then as tall as its row. Side-effect-free: fresh arrays (or the passes' own,
    # never written into) in the plan, nothing a layout at other constraints reads.
    def perform_measure(constraints : BoxConstraints) : Size
      @plans.fetch(plan_key(constraints)) { sizes_at(constraints) }.size
    end

    private def sizes_at(constraints : BoxConstraints) : GridPlan
      rows, cols = @grid.size
      padding = border_padding
      gap = spacing
      if rows == 0 || cols == 0
        return GridPlan.new(Size.new(padding * 2, padding * 2), [] of Float64, [] of Float64, padding, gap)
      end
      # Handed its sizes, it is laid out TIGHT: its plan is those sizes at the tight size - its cells are the
      # parent's to measure (it did, for the sizes)
      if (handed = parent_sizes) && constraints.is_tight?
        return GridPlan.new(Size.new(constraints.max_width, constraints.max_height), handed[0], handed[1], padding, gap)
      end

      width = constraints.constrain(Size.new(natural_width, 0.0)).width
      col_widths = scaled(@natural_widths, width, padding)
      heights = heights_at(width, col_widths)
      height = constraints.constrain(Size.new(0.0, total(heights, padding))).height
      GridPlan.new(Size.new(width, height), col_widths, scaled(heights, height, padding), padding, gap)
    end

    # The key both passes' results hold for: what they read - every cell below, this grid's own properties, the zoom and the font.
    # A write to a property it reads, or an answer it asked for that moved, bumps this grid's layout revision (the
    # layout input channel: the grid is the reader of its fields, the asker of its cells' answers); a zoom (or a font)
    # marks the root only, so it is keyed by its epoch (Widget.measure_epoch) - the facts the layout skip trusts. So a nested grid asked again - by its parent's other pass,
    # by its own layout, by the next layout - answers from what it found, and a grid's measure costs one walk of its
    # cells per change, not one per question an ancestor asks (which doubled per nesting level).
    private def measure_key : {UInt64, UInt64}
      {@layout_rev, Widget.measure_epoch}
    end

    # Pass 1: the natural column widths (@natural_widths) and the grid's natural width - what measure(unbounded)
    # answers. A nested grid among the cells answers its pass 1 alone (asked through measure, it would run its
    # pass 2 at its natural width as well).
    def perform_natural_width : Float64
      rows, cols = @grid.size
      padding = border_padding
      return padding * 2 if rows == 0 || cols == 0

      key = measure_key
      unless @natural_widths_key == key
        widths = Array.new(cols, 0.0)
        @natural_widths_serial = backed_by_new_token do
          measured_cells do |widget, bmin, bmax, extra, _owner, _obmin, _obmax|
            natural = widget.natural_width # a query: held with this grid as its asker
            w = natural + extra * 2
            span = bmax[1] - bmin[1] + 1
            (bmin[1]..bmax[1]).each { |c| widths[c] = Math.max(widths[c], w / span) }
          end
        end
        @natural_widths = widths
        @natural_widths_key = key
      end
      total(@natural_widths, padding)
    end

    # Pass 2: the row heights (not yet scaled) with every cell at the width it is laid out at when the grid is
    # `width` wide - by `col_widths`, the natural ones scaled to that width (so the width keys them).
    private def heights_at(width : Float64, col_widths : Array(Float64)) : Array(Float64)
      key = {*measure_key, width}
      return @heights if @heights_key == key

      rows = @grid.size[0]
      col_offsets = compute_offsets(col_widths)
      heights = Array.new(rows, 0.0)
      # a level-1 grid's cells come in a run: its content-column offsets once per run
      run_owner = nil
      run_offsets = col_offsets
      @heights_serial = backed_by_new_token do
      measured_cells do |widget, bmin, bmax, extra, owner, obmin, obmax|
        if owner && !owner.same?(run_owner)
          run_owner = owner
          run_offsets = @nested_widgets[owner].compute_offsets(compute_inner_col_widths(owner, obmin, obmax, col_widths))
        end
        w = if owner
              span_width(run_offsets, @nested_widgets[owner].spacing, obmin[1], bmin, bmax)
            else
              span_width(col_offsets, spacing, 0, bmin, bmax)
            end
        c = BoxConstraints.new(min_width: w, max_width: w, min_height: 0.0, max_height: Float64::INFINITY)
        h = widget.measure(c).height + extra * 2
        span = bmax[0] - bmin[0] + 1
        (bmin[0]..bmax[0]).each { |r| heights[r] = Math.max(heights[r], h / span) }
      end
      end
      @heights = heights
      @heights_key = key
      heights
    end

    # The two passes' memos outlive a kept plan (each plan of the same revision reads them, asking no cell again): the
    # cells' answers they hold back the memo itself, kept while it is
    @natural_widths_serial : UInt64 = 0_u64
    @heights_serial : UInt64 = 0_u64

    private def backed_by_new_token(& : ->) : UInt64
      serial = Widget.next_serial
      outer = Widget.frame
      Widget.frame = outer.copy_with(backing: serial)
      begin
        Widget.computing_under(serial) { yield }
      ensure
        Widget.frame = outer
      end
      serial
    end

    # The cells the grid measures, each with the border padding its size carries and the level-1 grid whose
    # layout places it (nil: this grid's own). A direct leaf and a nested grid as a whole; in the all-nested case
    # (no direct leaves) each level-1 grid's own leaves, and its sub-grids, individually, with that grid's border
    # padding added - so this grid's columns account for the full cell (content + border both sides), and the
    # level-1 grid is handed them back (`parent_sizes`, the content widths) for its cells to line up.
    private def measured_cells(&)
      if @has_direct_leaves
        @grid.elements do |widget, bmin, bmax, local_grid, _local_index|
          next unless local_grid == @grid
          yield widget, bmin, bmax, 0.0, nil, bmin, bmax
        end
        @grid.grids do |level, grid, bmin, bmax|
          next unless level == 1 && @nested_widgets.has_key?(grid)
          yield @nested_widgets[grid].as(Widget), bmin, bmax, 0.0, nil, bmin, bmax
        end
      else
        @grid.grids do |level, l1, l1_bmin, l1_bmax|
          next unless level == 1 && @level1_grids_with_leaves.includes?(l1)
          bp = @nested_widgets[l1]?.try(&.border_padding) || 0.0
          @grid.elements do |widget, bmin, bmax, local_grid, _local_index|
            next unless local_grid == l1
            yield widget, bmin, bmax, bp, l1, l1_bmin, l1_bmax
          end
          # its sub-grids (level 2+), invisible to the leaf walk: without them its columns are under-allocated
          @grid.grids do |sub_level, sub, bmin, bmax|
            next unless sub_level >= 2 && @nested_widgets.has_key?(sub)
            next unless bmin[0] >= l1_bmin[0] && bmax[0] <= l1_bmax[0] && bmin[1] >= l1_bmin[1] && bmax[1] <= l1_bmax[1]
            next unless first_level1_holding(bmin, bmax).same?(l1)
            yield @nested_widgets[sub].as(Widget), bmin, bmax, bp, l1, l1_bmin, l1_bmax
          end
        end
        @grid.grids do |level, grid, bmin, bmax|
          next unless level == 1 && @nested_widgets.has_key?(grid)
          next if @level1_grids_with_leaves.includes?(grid)
          yield @nested_widgets[grid].as(Widget), bmin, bmax, 0.0, nil, bmin, bmax
        end
      end
    end

    # The first level-1 grid with leaves (in the grid's order) that contains the span: a sub-grid is measured once,
    # for the first one that holds it
    private def first_level1_holding(bmin : RecursiveGridData::Index, bmax : RecursiveGridData::Index) : RecursiveGridData::Grid(Widget)?
      @grid.grids do |level, l1, l1_bmin, l1_bmax|
        next unless level == 1 && @level1_grids_with_leaves.includes?(l1)
        if bmin[0] >= l1_bmin[0] && bmax[0] <= l1_bmax[0] && bmin[1] >= l1_bmin[1] && bmax[1] <= l1_bmax[1]
          return l1
        end
      end
      nil
    end

    # The width layout gives a cell spanning columns bmin..bmax, from the column offsets of the grid that places it
    # (this one's, or a level-1 grid's content columns, whose first column here is `first`) and that grid's spacing
    private def span_width(offsets : Array(Float64), gap : Float64, first : Int32,
                           bmin : RecursiveGridData::Index, bmax : RecursiveGridData::Index) : Float64
      n = offsets.size - 1
      k1 = bmin[1] - first
      k2 = {bmax[1] - first, n - 1}.min
      offsets[k2 + 1] - offsets[k1] - (k2 < n - 1 ? gap : 0.0)
    end

    # The grid's extent along an axis from its cells' sizes: their sum, the spacing between, the border padding
    private def total(sizes : Array(Float64), padding : Float64) : Float64
      sizes.sum + spacing * (sizes.size - 1).clamp(0, Int32::MAX) + padding * 2
    end

    # `sizes` scaled to fill `extent`, up or down, in a fresh array (`sizes` itself when it already fits, or there
    # is nothing to scale)
    private def scaled(sizes : Array(Float64), extent : Float64, padding : Float64) : Array(Float64)
      natural = total(sizes, padding)
      sum = sizes.sum
      return sizes if extent == natural || natural <= padding * 2 || sum <= 0
      available = {extent - padding * 2 - spacing * (sizes.size - 1).clamp(0, Int32::MAX), 0.0}.max
      sizes.map { |v| v * available / sum }
    end

    # Layout children in grid positions
    def perform_layout(constraints : BoxConstraints, position : Vec2)
      # Its size from measure (laid out TIGHT by a parent handing it sizes, measure(tight) is the tight size), the
      # cells by the plan measure kept - or by the column widths and row heights its parent handed it, for alignment
      @bounds = Rect.new(position, measure(constraints))
      plan = @plans.for_layout(plan_key(constraints))
      @col_widths, @row_heights = plan.cols, plan.rows

      rows, cols = @grid.size
      return if rows == 0 || cols == 0

      padding = plan.padding
      row_offsets = compute_offsets(@row_heights, plan.spacing)
      col_offsets = compute_offsets(@col_widths, plan.spacing)

      # Layout direct leaf widgets
      @grid.elements do |widget, bmin, bmax, local_grid, _local_index|
        next unless local_grid == @grid
        layout_child_with_span(widget, bmin, bmax, row_offsets, col_offsets, rows, cols, padding, plan.spacing)
      end

      # Layout nested RecursiveGrid widgets
      @grid.grids do |level, grid, bmin, bmax|
        next unless level == 1 && @nested_widgets.has_key?(grid)
        widget = @nested_widgets[grid]

        # All-nested case: pass the column widths and row heights for alignment
        if !@has_direct_leaves && @level1_grids_with_leaves.includes?(grid)
          widget.parent_sizes = {compute_inner_col_widths(grid, bmin, bmax, @col_widths),
                                 compute_inner_row_heights(grid, bmin, bmax)}
        end

        layout_child_with_span(widget, bmin, bmax, row_offsets, col_offsets, rows, cols, padding, plan.spacing)
      end
    end

    # Map outer virtual columns to inner grid columns.
    # Returns content widths (without the sub-grid's border_padding) so that
    # when used as parent_sizes, the inner @col_widths represent exactly
    # the column sizes within the sub-grid's content area.
    private def compute_inner_col_widths(grid : RecursiveGridData::Grid(Widget),
                                          bmin : RecursiveGridData::Index,
                                          bmax : RecursiveGridData::Index,
                                          col_widths : Array(Float64)) : Array(Float64)
      bp = @nested_widgets[grid]?.try(&.border_padding) || 0.0
      c1 = bmin[1]; c2 = bmax[1]
      inner_cols = grid.size[1]
      (0...inner_cols).map do |k|
        if k < inner_cols - 1
          col_widths[c1 + k]
        else
          # Last col absorbs remaining outer cols + spacings, minus sub-grid border
          start = c1 + k
          (start..c2).sum { |c| col_widths[c] } + spacing * (c2 - start) - 2.0 * bp
        end
      end
    end

    # Map outer virtual rows to inner grid rows.
    # Returns content heights (without the sub-grid's border_padding).
    private def compute_inner_row_heights(grid : RecursiveGridData::Grid(Widget),
                                           bmin : RecursiveGridData::Index,
                                           bmax : RecursiveGridData::Index) : Array(Float64)
      bp = @nested_widgets[grid]?.try(&.border_padding) || 0.0
      r1 = bmin[0]; r2 = bmax[0]
      inner_rows = grid.size[0]
      (0...inner_rows).map do |k|
        if k < inner_rows - 1
          @row_heights[r1 + k]
        else
          # Last row absorbs remaining outer rows + spacings, minus sub-grid border
          start = r1 + k
          (start..r2).sum { |r| @row_heights[r] } + spacing * (r2 - start) - 2.0 * bp
        end
      end
    end

    # Helper to layout a child at its spanned position
    private def layout_child_with_span(widget : Widget, bmin : RecursiveGridData::Index, bmax : RecursiveGridData::Index,
                                       row_offsets : Array(Float64), col_offsets : Array(Float64),
                                       rows : Int32, cols : Int32, padding : Float64, gap : Float64)
      r1, c1 = bmin
      r2, c2 = bmax

      # Calculate position from offsets (add border padding)
      x = col_offsets[c1] + padding
      y = row_offsets[r1] + padding

      # Calculate size from span (including spacing within span)
      width = col_offsets[c2 + 1] - col_offsets[c1] - (c2 < cols - 1 ? gap : 0.0)
      height = row_offsets[r2 + 1] - row_offsets[r1] - (r2 < rows - 1 ? gap : 0.0)

      # Layout widget with tight constraints at calculated position
      child_constraints = BoxConstraints.tight(Size.new(width, height))
      widget.layout(child_constraints, Vec2.new(x, y))
    end

    # Draw border as 4 filled rectangles (avoids clipping issues with draw_rect outline)
    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      if color = border_color
        primitives do
          w = BORDER_WIDTH
          # Top edge
          fill_rect(Rect.new(0.0, 0.0, bounds.width, w), color)
          # Bottom edge
          fill_rect(Rect.new(0.0, bounds.height - w, bounds.width, w), color)
          # Left edge (between top and bottom)
          fill_rect(Rect.new(0.0, w, w, bounds.height - 2*w), color)
          # Right edge (between top and bottom)
          fill_rect(Rect.new(bounds.width - w, w, w, bounds.height - 2*w), color)
        end
      else
        [] of DrawPrimitive
      end
    end

    # Compute cumulative offsets from sizes (prefix sum with spacing)
    # Spacing is only added between cells, not after the last cell
    protected def compute_offsets(sizes : Array(Float64), gap : Float64 = spacing) : Array(Float64)
      offsets = [0.0]
      sizes.each_with_index do |size, i|
        spacing_after = (i < sizes.size - 1) ? gap : 0.0
        offsets << offsets.last + size + spacing_after
      end
      offsets
    end

  end
end
