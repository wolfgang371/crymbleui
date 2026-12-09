# VirtualMatrix laws

Governs: src/widgets/virtual_matrix

What a change to `src/widgets/virtual_matrix/` must hold. `VIRTUAL_MATRIX_ARCHITECTURE.md` is the
reference that explains why; this file is the contract. See also `RENDERING_LAWS.md` — the matrix
is a scroller, so every coordinate law there applies to it.

## The matrix is a scroller that is not a ScrollView

- **Cells keep CONTENT positions; the matrix paints them shifted.** A cell's `absolute_bounds`
  does not change when the matrix scrolls (measured: a cell stays at x=143 while the scroll goes
  46 -> 60). The compositor applies `-scroll_offset` for the content layer.
- **Sticky layers are non-viewport_cache and hold one axis still**: a sticky ROW scrolls X and is
  fixed in Y; a sticky COLUMN is fixed in X and scrolls Y; the corner is fixed in both.
- **Sticky cells are MOVED, not shifted.** The sticky pass (`reposition_sticky_cells`, applying
  `sticky_cell_rect`) rewrites a sticky cell's bounds screen-relative on every scroll, and the sticky
  layers composite unshifted - so a sticky cell (and a ruler, a fixed band that draws its numbers
  shifted inside) is painted AT its bounds. A band repaints damage and SLIDES its pixels by the change
  of the painted scroll on its axis (RENDERING_LAWS, "A sticky band"); a position-only move re-derives
  no primitives ("Primitives are local").
- **The framework asks via `paint_shift_for(child)`** (see RENDERING_LAWS § Coordinate spaces), so
  anything anchored to a cell — a cell editor's dropdown, a drop highlight, a delivered click — lands
  where the cell is PAINTED. Answer it from `child.render_layer`, which `sync_cells_to_layers`
  already set: the content layer -> `scroll_offset`; every sticky layer, and anything else ->
  nothing (their bounds already hold the scroll - subtracting it again put every header's dropdown
  and click a scroll away). **O(1); never scan `active_cells`** — `viewport_bounds` is called per
  drop-target candidate on every mouse-move of a drag.
- **One quantization, one line rule, one region answer.** `painted_scroll` is the whole scroll the
  grid paints with (the floor - what the content layer composites at; the sticky pass moves headers
  by it too). Sizes are the PLACED ones (`placed_col_sizes`: whole pixels), and the sticky extents
  are their sums, so a band edge and the cells beside it agree however fractional a width is. A line
  is placed by `painted_col` / `painted_row` (laid out at `placed_col_start` / `placed_row_start`);
  anything on CELLS - the drag ghost and decal, the change glow, the cursor-cell flash, the Driver's
  aim, `cell_screen_position` - asks `painted_rect(region)`: the placed cells' painted rects (pitch,
  or the cell rect), clipped to the region their layer shows (a content cell: the viewport minus the
  bands), unioned - the VISIBLE part of the region; nil when nothing of it is painted. Only the
  active cells are asked (they cover the viewport and more). `spec/widgets/virtual_matrix/
  placement_quantization_lint_spec.cr` keeps a hand-quantized scroll or a hand-placed line out.
- **Its clip is declared the same way, `clip_for(child)`**: a cell is clipped to the layer painting
  it (`child.painting_layer.bounds` - the content viewport, or the sticky band or corner it sits in);
  its chrome ScrollView to nothing of the matrix's, so its scrollbars are never cut by its content
  layer (which excludes the gutter). Its layers answer `compute_bounds_for_layer` in CONTENT space
  (`absolute_bounds`), like every owner.
- **A clipping grid (`shrink_to_content`) has no horizontal axis.** It hands its chrome ScrollView a content
  width no wider than the viewport less the vertical bar's gutter (`clip_content_width`), so the ScrollView adds no
  horizontal bar and its content region and vertical limit match the grid's own (a viewport at least the gutter
  wide). Handed the full width, it added a phantom bar whenever the vertical one was up, and the bottom 16 px of
  cells were cut from the painted region (`painted_rect`, above): cursor flash, drag decal, Driver aim.
  Regression: `spec/widgets/virtual_matrix/clip_grid_scrollbars_spec.cr`.
- **Do NOT convert a received point.** `App` hands every widget coordinates in its own space (and
  `DragManager` a drop target, in `on_drop` / `on_drag_over`); the
  matrix's old `ancestor_scroll_offset` converted a second time and put the cursor on the wrong
  cell. `drag_ghost_bounds` places a drag box that spans several cells: `painted_rect(drag box)` -
  where the box is painted in the matrix - moved to where the matrix itself is painted
  (`viewport_bounds`).

## Stickiness is derived, not declared

- `sticky_row_count` / `sticky_col_count` come from `derive_sticky_count(scroll_order)`, which
  reads the order BACKWARDS and counts the trailing indices that form `{0..n-1}`. So a fixture
  must contain EVERY index, with the sticky ones LAST (`(1...n).to_a + [0]` ⇒ index 0 sticky).
  An order that merely omits an index is malformed and raises deep in `update_visible_cells`.
- **A whole-axis order means every line is sticky, and that is legal** — nothing scrolls, which
  is inert, not broken (embrace's [Commits] view is one pinned row over an empty content layer,
  and a one-row grid's `[0]` derives the same way). Note that `(1...n).to_a + [0]` pins ONE index
  only for n > 2; at n = 2 the whole order qualifies and both lines are sticky.

## Ink bands

- **A region gives the band no more than it exceeds one line** (`hold` = `line_extent`, one default
  line's placed box; `column_extent` on X). A one-line row is cut where it sits by either edge, text
  and ruler number alike, and carries no ink region at all (a compound always keeps one); a taller
  row or a span gives the band its excess and no more. Continuous: no "is this row ordinary?" test (one jumps a label at one line).
- **The band a cell places ink in is the one it LIVES in.** `update_ink_regions` hands every cell
  the band its ink must stay inside and `place_ink` holds the ink at that band's edge, which is
  how a half-scrolled cell taller than one line keeps its value readable. A pinned row is held in the strip ABOVE the
  scrolling area, so measuring it against the scrolling band declared it entirely invisible and
  the hold pinned its ink to the cell's far edge: short values sat on the bottom edge of a row
  made tall by a multi-line neighbour (2026-09-21). Any new cell class needs its own band, not
  the content one.
- **A ruler's band is in the RULER's space.** `draw_labels` takes the viewport's extent and must
  subtract the widget's own origin: every ruler sits at the matrix's origin except the corner row
  strip, which sits at `(0, ruler_h)` and drew a pinned row's number a ruler-height too low.
- **Whatever a placement READS, the cache must depend on.** A ruler places its labels against the
  viewport extent, which it reads straight off the matrix — not through a Source — so its
  primitive cache has no dependency on it. Marking the sticky LAYERS on resize does not help: a
  layer re-renders from the widgets' cached primitives. Shrinking the panel therefore left a
  pinned row's number where it sat when the panel was tall while the cells beside it re-placed
  (measured in the field: the strip's last recompute used band 0..366 while the cells had moved
  on to 0..46). `perform_layout` now invalidates the ruler caches on a size change — and the
  general rule stands: a new non-reactive input to a placement needs its own invalidation, or it
  needs to be read through a Source.

## The overlays are derived

- **Nothing marks an overlay.** The cursor and drag overlays (`CursorOverlayWidget`, `DragOverlayWidget`) are
  `CachePolicy::Dynamic`, each the one widget of its layer; its node captures every input as a Source - the line
  Sources (`row_dims_rev` / `col_dims_rev`, read FIRST, before any early return), where the cells stand
  (`placed_cells_rev`), the painted scroll (`painted_scroll` reads the two gated axis Sources: a sub-pixel step moves
  nothing), `cursor_rc`, the flash phase (`cursor_flash_on`, one copy on the grid), the drag state,
  `cursor_highlight_delta`, `Theme.current`, the two polled inputs and the host's signal counters. A new input of an
  overlay is read through a Source, or polled.
- **Where the cells stand is a Source.** `painted_rect` / `painted_rects` read the active cells' placed rects, so a
  cell's place has one writer, `lay_out_cell` (a rect that changed bumps `placed_cells_rev`), and a cell leaving
  (`detach_cell`), a resize move (`shift_bounds`) and an ancestor's collapse (`zero_bounds!`) bump it too. A new way
  of moving a live cell goes through `lay_out_cell` or bumps it.
- **Monotone counter Sources** (`row_dims_rev`, `col_dims_rev`, `placed_cells_rev`, `cursor_signal_rev`,
  `decal_signal_rev`) are bumped one way: `set(version &+ 1)`.
- **What no Source holds is polled once per frame**, at the head of `pre_render_flush` (`poll_overlay_inputs`,
  behind equality gates): whether the cursor cell draws its own editor caret, and a digest of the change highlights
  as drawn (only while `adapter.has_active_highlights?`). A changed poll makes the flush return true.
- **The host signals adapter state the overlays draw**: `mark_cursor_overlay_dirty` (the highlights) and
  `mark_drag_overlay_dirty` (the decal) each bump a counter Source the overlay reads. A time-based highlight signals
  whenever the DRAWN highlight changes - every fade frame, the tick a fade-in reaches full, once at the end
  (`MatrixAdapter#cell_highlight_alpha`); the grid wakes no frame of its own for it.
- **The cursor overlay's blend follows the live delta** (`compute_blend_for_layer`: Additive for >= 0, Subtractive
  below), so a `Theme.set` flips it without a rebuild.

## Cells

- `active_cells : Hash({row, col}, Widget)` is the live set; cells come and go with virtualization.
- **A live content cell stands where its box's top-left is placed, whatever moved the lines**
  (`VirtualMatrix#content_cell_rect`, the one placement of a content cell - its creation and every move): a cell
  update whose placement inputs moved since its cells were placed (`@cells_placed_on`: the row / col dims
  revisions, the rulers' room, the gap) re-places every live content cell - a host's `col_width` / `row_height`, a
  drag, a fit, a `show_rulers` toggle alike; a merge keyed at its dynamic handle stands at its top-left. A fit's
  cells move at the frame's flush (`flush_fit_cells`), never inside the edited cell's own change handler (while
  `@fit_pending`, the placement waits). A scroll moves none of it and walks nothing. Spec: `spec/widgets/virtual_matrix/live_line_sizes_spec.cr`.
- **A cell's widget is keyed at its handle, by one rule** (`VirtualMatrix#widget_key`): an unmerged cell at itself,
  a sticky merge at its top-left, a content merge at its dynamic handle - its first constituent not scrolled out, by
  the shifted rows and columns the keys were made with (`@keyed_shifted`: nil until a cell update makes keys, and
  again after `destroy_active_cells`). Every
  lookup of "the widget showing (r, c)" goes through it (`#widget_showing`): an adapter's `invalidate_cell!` names
  any constituent, as do the cursor and the Driver. Never a raw coordinate, never a probe of the box.
- **A cell that leaves is DETACHED, never destroyed** (`detach_cell`, the one body every teardown
  uses - the scroll sweep, the auto-size re-measure, a zoom change, a cell invalidation, an
  invalidate-all): an adapter may hand the SAME widget back (one that keeps its cell widgets), and
  it must come back whole - also when the matrix itself leaves for good (VirtualMatrix#leaving_for_good, told
  by Widget#notify_leaving_for_good before anything disposes its tree: a rebuild, a closed popup, a replaced
  root): its active cells leave the same way. Its proxy focus is dropped (an edit in progress committed once - a
  reconciled successor that took the edit has the old matrix forget it); it has
  `render_layer = nil` and no parent. Once the update is done, what did not come straight back (a
  merged cell's migrating handle does, with a reusing adapter) is released (`release_detached`):
  every layer of its subtree retired (`Layer#retire`), every widget letting go of what it held
  (`release_own`: its pull node - its subscription to the global zoom and theme Sources, which
  otherwise kept every cell ever shown reachable - and its own surfaces; a widget shown again re-creates its
  node; a box's open list closes with it - PopupHost#leave_live_own -, and the keyboard on its field goes back to the
  grid at the end of the frame, App#finish_frame -> FocusManager#reconcile_focus: the nearest focus scope still in the
  tree that the cell left). The App holds nothing else inside a cell to let go of: the grid takes the
  hover, the press, a drag and the focus (below). A cell attached again rejoins the registry
  (`Layer#register`). What a user sees: a reused cell comes back with its inner scroll position and
  edit state, a fresh adapter's comes back reset; a popup opened from a cell closes when the cell
  leaves (it is anchored to the cell's widget, and lives while its anchor is in its window).
- **A detach pass is closed to its own cell update**: the commit of a detached cell's edit is adapter code run inside
  the pass, and an adapter that refits on its write (`fit_cell_to_content`) asks for a cell update from there. While
  cells are departing (`@departing` not empty), `update_visible_cells` defers to the deferred cell update (as a
  scrollbar drag does: pre_render_flush / finish_frame), which runs after the pass has released what it detached; run
  inside, it would release the pass's other cells early. The passes that can meet an open edit: a matrix leaving for
  good, a cell invalidation of the edited cell, the scroll sweep, the auto-size re-measure, the size handover (an
  invalidate-all commits before its pass: on_all clears the proxy focus; a zoom queues a re-measure, so the refit's
  refresh waits for it). Spec: `spec/widgets/virtual_matrix/pass_closed_to_cell_update_spec.cr`.
- **A cell that owns layers is composited the frame it appears**: a layer joining or leaving the registry
  (`Layer#register` / `#unregister`: made, retired with its cell, back) bumps `Layer.order_version` (only then - a
  plain grid never does), and the renderer re-collects the frame's layers at the start of a frame and after any
  owner's flush that moved it - so a cell's open list that closes in the grid's flush is not painted again.
- **One input model: the grid takes every press**, wherever it sits (a view's direct content too: a hit test asks
  only its own children - RENDERING_LAWS "A click lands where it is drawn"). `hit_test` returns the grid (its scrollbar area,
  the chrome ScrollView): a cell widget is never hit, hovered, pressed, a drag source or a drop target, and the
  grid takes the wheel - a widget nested in a cell gets none of it (a cell's ScrollView is not
  wheel-scrolled; the grid is). `point_to_cell` maps the point; the grid's release clicks the
  cursor cell (`trigger_click` forwarded to the proxy), a double-click hands the cell
  `on_mouse_up` (a ComboBox opens) unless `on_cell_activate` takes it, and proxy focus forwards keys to the cell that owns the cursor.
  What a press makes the grid do (its cursor, a resize, a cell drag, an activation) is its act: a disabled grid does
  none of it (`Widget#act`); a cell's activation is the cell's act - a disabled cell activates nothing.
  A grid that cannot move the way the wheel goes passes it on to the scroller around it
  (RENDERING_LAWS § The wheel).
- **A host never focuses a cell widget.** The focus stays on the grid; a cell is reached through the
  cursor (`set_cursor_from_cell`, the Driver's `focus_cell`). A cell widget holding the focus would
  take keys past the grid and keep the focus after its cell left.
- A cell's `bounds` are relative to the matrix, and its `absolute_bounds` is content space.

## Sticky placement — one rule

`sticky_cell_rect` places every sticky cell, the ones the sticky pass (`reposition_sticky_cells`) moves and the ones
`update_visible_cells` creates - laid out once, at one size. Both axes are computed, none read back from the cell: a
plain cell is its line (`painted_col` / `painted_row`); a merged span on its PINNED axis is its span from the placed
sizes (a record-label span follows a resize of its lines), on a SCROLLING axis the pure
`StickyMath.compound_axis(view, bb_lo, bb_hi, true_pos)`. History: until 2026-10 two passes placed sticky cells (a
layout pass and a blit-plan fast path, either/or per frame) and were born divergent - a compound header jumped a column
pitch whenever the frame type flipped - and a compound re-layout block laid sticky compounds out twice per step at two
sizes. **Any new geometry goes into
StickyMath or sticky_cell_rect, not beside them.**

## Compound (merged) cells

- A compound is held only by as much as its span EXCEEDS the visible band; a group you can see all
  of is not held at all. Identify a compound by a FACT about the model (its span), never by an
  implementation signal the rule may withdraw (e.g. `ink_region.compound`).

## A resize drag

- **A grid whose size stands on its lines follows the pointer.** A content-sized grid (`shrink_to_content`) grows
  and shrinks live under a column / row resize drag: every move commits the sizes as the release does and is laid out
  at once (the grid and what is laid out beside and below it), and the release moves nothing. The fact is derived
  from the read (`VirtualMatrix#sized_by_lines?`: its measure is a layout reader of `@committed_line_sizes`), never
  from the mode or a per-grid flag; a grid whose measure fills its place keeps its moves in flight (served once a
  frame by `pre_render_flush`, the extents at the release). One rule decides every move, whatever the grid: it
  commits when an answer of the grid stands on the lines, else it stays in flight; the release always commits. A
  gesture ended by FocusLost ends as its release (sizes kept). Spec: `spec/widgets/virtual_matrix/live_grow_resize_spec.cr`.
- **The edge stays under the pointer; the drag's own layout does not count.** The pointer is in the resized line's
  space (`resize_pointer`: the coordinate less `resize_basis` - the grid's origin past the ruler, less the painted
  scroll when the line scrolls), so whatever else moves the line - a wheel step while the resize is held, another
  widget re-laying the grid out mid-drag - moves the size with it, for every grid. What the drag's OWN layout moves
  of that space, for the pointer where it rests on the window - a content-sized grid's origin under its own growth
  (right-aligned, centred, a centred column holding it), a scroll its shrink clamps (its own, capped and scrolled to
  its end, or an ancestor view's) - shifts the gesture's anchor by exactly as much, so it never feeds back as travel:
  that layout runs inside the move (`grow_with_lines`), after whatever else was due to be laid out, so it is the
  drag's alone. A fill grid's moves are laid out by nothing: it resizes as it always did.

## Content sizing (`auto_size`)

- **A line shrinks only against a recorded runner-up.** One cell's measurement can prove a column
  must be wider, never that it may be narrower; `@as_col_best`/`@as_col_second` (pass 1 of
  `flush_auto_size`) are what make the narrowing safe and O(1). Without them the only honest move
  is to grow — which is what the `@as_extents_valid == false` branch of `fit_cell_to_content` does.
- **Carry the measurement with the sizes, or don't cancel the re-measure.** Reconciliation adopts
  the old matrix's `@col_widths`/`@row_heights` and cancels `@auto_size_pending` on the strength of
  it. Any state the incremental path needs to keep working must travel with them
  (`carry_line_extents_from`) — a widget that holds sizes it cannot explain is permanently
  grow-only, and it looks perfectly correct until someone shortens a value. And cancel it only
  when the old matrix HAD measured: one rebuilt before its first frame carries default sizes, so
  its pending re-measure travels too (else a matrix born with the mode on never applies it).

## Perf

- The content layer repaints damage so a scroll does not re-render every cell: a wheel step inside the buffer
  runs no pass, a recenter moves the buffer and repaints the strips, cells pair by `{row, col}` (`damage_key`).
  A change that makes cells re-render on scroll is a regression even if it looks correct.
- Price any render-adjacent change in the REAL SFML demo that contains a matrix
  (`virtual_matrix_demo`), never headlessly — see memory `laws_perf_debug`.
