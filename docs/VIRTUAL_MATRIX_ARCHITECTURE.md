# VirtualMatrix Architecture

> **The contract is `MATRIX_LAWS.md`** — read that before changing the matrix. This file is
> the REFERENCE behind it: the data model, the five layers, the algorithms in full.

**Status**: IMPLEMENTED
**Last Updated**: 2026-06-19
**Related**: See `REACTIVITY.md` for the reactive model (property macros, Source-backed `scroll_offset`), `LAYER_RENDERING_ARCHITECTURE.md` for the layer rendering pipeline, `RENDERING_PIPELINES.md` for rendering pipelines and cache validation

## Overview

VirtualMatrix is a high-performance virtual grid widget that renders only the cells visible within the viewport, dynamically creating and detaching cell widgets as the user scrolls (a cell that leaves is detached and its GPU freed, never destroyed - an adapter may hand the same widget back; MATRIX_LAWS § Cells). It supports sticky rows/columns (header pinning via scroll_order), merged/compound cells spanning multiple rows and columns, interactive column/row resize, cursor navigation with proxy focus delegation to cell widgets, and bi-directional ScrollView integration for scrollbar chrome. The grid operates across five rendering layers and three coordinate systems, with aggressive dimension caching to maintain O(log n) scroll performance on grids of arbitrary size.

## File Structure

```
src/widgets/virtual_matrix.cr              (3752 lines) Core class, layout, cell management
src/widgets/virtual_matrix/adapter.cr      (264 lines)  MatrixAdapter interface for data binding
src/widgets/virtual_matrix/cursor.cr       (434 lines)  Cursor navigation, snap_to_cursor, proxy focus
src/widgets/virtual_matrix/cursor_overlay.cr (232 lines) CursorOverlayWidget, DragOverlayWidget (derived overlays)
src/widgets/virtual_matrix/event_handlers.cr (723 lines) Mouse/keyboard/text event dispatch
src/widgets/virtual_matrix/ruler_widget.cr (236 lines)  4 ruler widgets (col/row/corner/corner_row_strip)
src/widgets/virtual_matrix/sticky_reposition.cr (190 lines) Sticky cell screen-space repositioning
src/widgets/virtual_matrix/sticky_math.cr  (392 lines)  Pure geometry: visibility ranges, sticky offsets, compound_axis
                                           ─────────
                                           6223 lines total
```

## Class Structure

```
VirtualMatrix < Widget
  includes: LayerOwner, PrimitiveBuilder
  focus: focusable? = true, is_focus_scope? = true

  Inner Classes:
    DefaultAdapter          (fallback adapter for (rows, cols) constructor)
    ColumnRulerWidget       (column labels on sticky_row_layer)
    RowRulerWidget          (row labels on sticky_col_layer)
    CornerRulerWidget       (corner + sticky col labels on sticky_corner_layer)
    CornerRowStripWidget    (sticky row labels on sticky_corner_layer)
    CursorOverlayWidget     (row/col highlight bands, cell flash, change highlights on cursor_overlay_layer)
    DragOverlayWidget       (cell drag decals on drag_overlay_layer)
```

## Data Model

### Sparse Cell Storage

```
@active_cells : Hash(Tuple(Int32, Int32), Widget)
```

Only cells within the creation buffer exist as widget instances. The key is `{row, col}` -- for merged cells, the key is the **handle cell** (see Merged Cells section). This keeps memory proportional to visible cells, not total grid size.

### Cell Sizing

Sizes are stored in **frame_height multiples** (like ImGui), converted to pixels via `@frame_height` (default 20.0):

```
@row_heights : Hash(Int32, Float64)    # Sparse: missing = DEFAULT_ROW_HEIGHT (1.0)
@col_widths  : Hash(Int32, Float64)    # Sparse: missing = DEFAULT_COLUMN_WIDTH (5.0)

pixel_size = grid_spacing + size_in_multiples * @frame_height
```

Constants:
- `GRID_SPACING_BASE = 3.0` pixels between cells at zoom 1.0 (`grid_spacing` scales it)
- `DEFAULT_COLUMN_WIDTH = 5.0` (100px at default frame_height)
- `DEFAULT_ROW_HEIGHT = 1.0` (20px + 3px spacing = 23px)
- `MIN_COL_WIDTH = 0.5`, `MIN_ROW_HEIGHT = 0.5`
- `RESIZE_TOLERANCE = 4.0` pixels from border to trigger resize

### Content sizing (`auto_size`), and how a line can SHRINK

`flush_auto_size` is the full sweep: it measures every cell (`cell_natural_size`), settles grouped
headers across the lines they span, and writes the sizes. It is the only pass that can measure, and
it is expensive — **273–625 ms** on a 2561 x 7 table, measured in the field.

That cost is why a line used to grow and never shrink. `fit_cell_to_content` runs on every
keystroke, and one cell's measurement can prove a column must get *wider*, never that it may get
*narrower* — another row may still hold the widest value. The shrink was deferred to "the next
structural re-measure", which for an ordinary edit never arrives: embrace announces an in-place
write with `invalidate_cell!`, and only `flush_invalidate_all` and a zoom change arm
`@auto_size_pending`. So a column widened by a long value stayed wide after the value was shortened.

**The two largest cells per line** close that (`@as_col_best` and friends). Pass 1 already visits
every cell to take the maximum, so recording the runner-up is free, and it makes the shrink O(1):

| edit | cost |
|---|---|
| a cell that is not the largest | O(1), nothing moves |
| the largest, growing | O(1) |
| the largest, shrinking but still above the runner-up | O(1) |
| the largest, dropping BELOW the runner-up | O(1) now; the runner-up goes *unknown* |
| the largest again, while the runner-up is unknown | one line rescanned — never the table |

The runner-up goes unknown rather than being replaced by a guess because the new runner-up is the
*third* largest, which nobody recorded. An underestimate there would size a line **narrower than a
cell it still has to hold** — a cut value, not a cosmetic gap.

**The extents have to outlive the widget.** A commit rebuilds the tree, and reconciliation builds a
fresh `VirtualMatrix` that adopts the old one's sizes — then cancels the re-measure precisely
because the sizes came with it. Carrying the RESULT without the measurement it came from left the
new instance with every line's size and no runner-up to justify narrowing one, so
`fit_cell_to_content` fell back to its grow-only branch for the rest of that instance's life: one
committed edit disabled the shrink for the session, on both axes and on the Escape revert (field
report, 2026-09-21). `carry_line_extents_from` moves the whole of pass 1's output with the sizes,
under the same dims gate; anything that makes the content itself stale still re-arms
`@auto_size_pending` and re-measures over it.

Invariants worth keeping:
- a line never narrows below what its other cells hold. That was the original reason for growing
  only; it is now enforced directly instead of by refusing to shrink.
- `apply_line_extents` is the ONE write-back, shared by the sweep and the per-keystroke path — if
  they were separate they would drift on what a span is owed.
- it rewrites **every** line, so both callers must re-apply the pinned budget (`fit_pinned_cols` /
  `fit_pinned_rows`) afterwards, not only when the edited line was itself pinned.

## Five-Layer Architecture

VirtualMatrix uses five rendering layers, each with different scroll behavior:

```
Layer Stack (composite order, back to front - Layer.composite_order)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
content_layer          (VM z 1)  viewport_cache, scrolls X+Y
  layers owned inside cells      painted into the content layer (rank 0)
  chrome ScrollView layers       painted into the content layer, ranked 1 (composite_rank): over every cell -
                                 content (SV z 1), sticky_row 2, sticky_col 3, sticky_corner 4, scrollbar 5
cursor_overlay_layer   (VM z 2)  non-scrolling, additive/subtractive blend - over the sticky headers too
drag_overlay_layer     (VM z 3)  cell drag decals

ScrollView's 3 sticky sub-layers:
  sticky_row_layer       scrolls X only, fixed Y   (column headers + ColumnRulerWidget)
  sticky_col_layer       scrolls Y only, fixed X   (row headers + RowRulerWidget)
  sticky_corner_layer    no scroll, fixed both      (corner cells + CornerRulerWidget + CornerRowStripWidget)
A sticky header cell is painted into its band (render_layer); a layer owner inside it composites over the band.
```

### Layer Ownership and Scroll Behavior

```
                          ┌─────────────────────────────────────────┐
                          │  VirtualMatrix.bounds                   │
                          │                                         │
  ┌──────────┬────────────┤                                         │
  │  Corner   │  Col Ruler │  <- sticky_corner_layer (no scroll)   │
  │  Ruler    │  (sticky   │                                        │
  │  +Labels  │   col hdr) │  <- sticky_row_layer (scrolls X)      │
  ├──────────┼────────────┤                                         │
  │  Row      │            │                                        │
  │  Ruler    │  Content   │  <- content_layer (viewport_cache,     │
  │  (sticky  │  Cells     │    scrolls X+Y)                        │
  │   labels) │            │                                        │
  │           │            │  <- cursor_overlay_layer (non-scroll,  │
  │           │            │    additive/subtractive blend)         │
  │           │            │                                        │
  │           │            ├──┐                                     │
  │           │            │SB│ <- ScrollView scrollbar chrome       │
  ├──────────┴────────────┴──┤                                     │
  │         HScrollbar        │                                     │
  └───────────────────────────┘                                     │
                          └─────────────────────────────────────────┘
```

**content_layer**: Owned directly by VirtualMatrix (via LayerOwner). Uses `viewport_cache = true` with `cache_extent = 100.0` for smooth scrolling. Cell widgets are registered to `layer.widgets` and rendered at fixed content-space positions; the compositor handles the viewport shift via `layer.scroll_offset`. The layer **repaints damage** (see "Content-Layer Render Model" below): its cells hold no surface, and a pass repaints only what its damage record says changed. Its chrome ScrollView's own content layer holds no widget and repaints damage too.

**Sticky layers** (the bands): Owned by the child ScrollView; they do NOT use viewport_cache and hold no scroll_offset.
Their cells are placed at screen-space coordinates by the ONE placement rule, `sticky_cell_rect` (the sticky pass
`reposition_sticky_cells` for the existing cells, `update_visible_cells` for the ones it creates). The bands **repaint
damage** (RENDERING_LAWS, "A sticky band"): a band's record keeps the scroll its cells were painted at, and a scroll
step SLIDES the band's pixels by the change of the painted scroll on its axis - the row band in x, the column band in
y, the corner never - and repaints only what changed (cells that entered, left or resized, the strips the slide
uncovered, a ruler whose axis moved). A position-only move of a cell marks its band, not its primitives (they are
local: RENDERING_LAWS, "Primitives are local"). The grid pairs band widgets by its canonical cell key and the rulers
by their role (`VirtualMatrix#damage_key`, asked through the chrome ScrollView).

**Who paints the grid lines.** `row_height_pixels` is `grid_spacing + content`, while a cell is laid out at
`row_sizes[row] - grid_spacing` (`sticky_reposition.cr`). So between every pair of rows — and every pair of columns —
there is a `grid_spacing` strip that **no cell ever paints**: the band's background. A damage pass repaints it with
whatever it damages - a cell that left damages what it showed, its strip included - so a band needs no clear when its
cells change. Only a band something changed on is marked, by what changed: a moved cell marks its band
(`note_position_change`), a resized one re-derives its primitives, a created one is marked where it is put on the band,
a detached one marks the band it leaves (`detach_cell`) - on a jump every sticky cell is destroyed and recreated at
its final place, and nothing moves (field report 2026-09-16, "remnants of other numbers"). A band nothing changed on
runs no pass (a vertical step leaves the row band and the corner alone).

**cursor_overlay_layer**: Owned directly by VirtualMatrix. Renders cross-hair highlight bands via CursorOverlayWidget, its one widget (`render_layer`), using additive blend (dark themes, `cursor_highlight_delta` >= 0) or subtractive blend (light themes, negative delta) - pulled from the grid (`compute_blend_for_layer`), so it follows the live delta. Transparent background color `(0,0,0,0)`. Like every layer it repaints damage; its widget is derived (see Cursor Overlay).

**drag_overlay_layer**: Owned directly by VirtualMatrix. Renders the cell drag decals via DragOverlayWidget, its one widget, at Normal blend and `DRAG_OVERLAY_OPACITY`; repaints damage, its widget derived like the cursor overlay's.

### Buffer-origin contract — one reader, one writer

A `viewport_cache` layer's `buffer_origin` (the content coordinate at buffer pixel `(0,0)`) obeys one
invariant: it is **always whole-valued** and positioned so the viewport **fits** the buffer at it — per
axis `(scroll − origin).to_i ∈ [0, buffer − ceil(viewport)]`, degenerating to `floor(scroll)` only at zero
margin. Whole-valued is load-bearing: the render path subtracts `buffer_origin.to_i` (truncate-first) while
the composite truncates `(scroll − buffer_origin)` (subtract-first) — they agree only for an integer origin,
else a 1px seam.

The invariant is kept correct-by-construction by collapsing the math to **one reader and one writer**:

- **One reader** — `Layer#viewport_sample_origin(bw, bh, vw, vh)`: THE composite authority for "where in the
  buffer does the viewport start". Every composite path routes through it — `SFMLRenderer`, the
  `TestRenderer`, and the `-Dcache_validation` instrument (`validate_immediate_mode`) — so no hand-mirrored copy can drift (the 2026-06-05 "content offset" hunt
  ended with a correct compositor and a drifted capture mirror; that class is now structurally impossible).
  The `.clamp` inside it is a **defensive memory-safety bound** on the texture read (prevents an OOB
  read), **provably identity** under the invariant — not a behavioral fallback.
- **One writer** — `Layer#compute_buffer_origin(bw, bh)` computes the always-whole, always-fitting origin
  (preserving the `cache_extent` quantization grid away from capacity); `recenter_origin!` is the only
  public mutator and all first-render / needs_clear / recenter sites funnel through it.
- **Derived predicate** — the recenter gate `Layer#viewport_fits_buffer?` is *derived from the reader*
  (clamped == unclamped), so "gate says fits" ⟺ "composite won't clamp"; they cannot diverge.

Enforcement: under `-Dverify_bounds` the writer asserts the fit at the source and both composite seams
`raise` if a `viewport_cache` composite ever clamps (the invariant broke). CI runs the ScrollView/VMatrix
cache-validation job with this flag on.

## Three Coordinate Systems

```
1. CONTENT-SPACE                    2. SCROLL-SPACE                   3. SCREEN-SPACE
(Linear sum of cell sizes)          (Content - scroll_offset)         (For sticky layers)

  Cell positions are computed        viewport_cache layers use         Sticky layers are non-
  as cumulative sums:                this automatically via            viewport_cache. Cells
                                     layer.scroll_offset during        must be manually placed
  x = ruler_offset +                 compositing. Cell widgets         at screen positions:
      col_physical_cum[col]          stay at content-space
                                     positions.                        sticky_row: x = content_x - scroll.x
  y = ruler_offset +                                                              y = content_y (fixed)
      row_physical_cum[row]          No widget repositioning           sticky_col: x = content_x (fixed)
                                     needed for scrolling!                         y = content_y - scroll.y
                                                                       corner:     x = content_x (fixed)
                                                                                   y = content_y (fixed)
```

### Coordinate Translation During Scroll

```
Content cell (row=5, col=3):
  content_x = ruler_col_w + col_physical_cum[3]   = 40 + 309 = 349
  content_y = ruler_row_h + row_physical_cum[5]    = 20 + 115 = 135

  Scroll offset = (100, 50)

  In viewport_cache layer:
    Widget stays at (349, 135) in content-space
    Compositor shifts by -scroll_offset -> appears at (249, 85) on screen

  Sticky row cell (row=0, col=3):
    screen_x = 349 - 100 = 249   (scrolls with content horizontally)
    screen_y = 20                 (fixed vertically - ruler offset only)
```

## Cell Lifecycle and Virtualization

### Creation and Destruction Buffers

```
                    destruction buffer (200px)
                ┌───────────────────────────────────┐
                │   creation buffer (150px)          │
                │ ┌─────────────────────────────┐   │
                │ │   viewport_cache (100px)     │   │
                │ │ ┌─────────────────────────┐ │   │
                │ │ │                         │ │   │
                │ │ │   VIEWPORT              │ │   │
                │ │ │   (visible to user)     │ │   │
                │ │ │                         │ │   │
                │ │ └─────────────────────────┘ │   │
                │ └─────────────────────────────┘   │
                └───────────────────────────────────┘

  creation_buffer  = 150px  (cache_extent 100 + safety 50)
  destruction_buffer = 200px (creation 150 + hysteresis 50)
```

**Hysteresis**: Cells are created at 150px but destroyed at 200px. This prevents rapid create/destroy cycles when scrolling near the edge. A cell entering the creation zone is kept alive until it passes the destruction boundary.

### Cell Lifecycle Flow

```
1. update_visible_cells   (the viewport: the cells' area of the last layout, @cells_area)
   │
   ├── Compute visible indices via StickyMath.sticky_fast()  [O(log n) bsearch + cached O(n)]
   │
   ├── Early-exit if visible_key unchanged              [O(1) cell-set gate]
   │   └── reposition_sticky_cells
   │       (only gates cell create/destroy — content repaint is
   │        decided by the damage record at render time, see below)
   │
   ├── Compute creation/destruction regions (with buffers)
   │
   ├── For merged cells: resolve handle cells
   │   ├── Sticky compounds: permanent key = top-left
   │   └── Content compounds: dynamic_handle = first visible cell
   │
   ├── DETACH cells outside destruction buffer (detach_cell)
   │   └── Clears proxy_focus, removes from children/active_cells; after the
   │       new cells are made, what did not come straight back is released
   │       (release_detached: layers retired, surfaces freed)
   │
   ├── CREATE new cells via adapter.cell_paint()
   │   └── Layout at content-space position, mark needs_fresh_background
   │
   ├── Compute visible compound sizes (sticky compounds only)
   │
   ├── Re-place the live content cells when what places them moved (content_cell_rect;
   │   a drag's cells past the line shifted with the content layer's resize move)
   │
   ├── Reposition sticky cells (screen-space)
   │
   └── Register cell widgets to appropriate layers
       └── get_cell_layer() routes to content/sticky_row/sticky_col/sticky_corner
```

### Content-Layer Render Model (damage)

The content layer repaints DAMAGE (as every layer does; RENDERING_LAWS.md, "A layer repaints
damage", and `LAYER_RENDERING_ARCHITECTURE.md` for the generic mechanics). A pass walks every content cell once,
records its span, the part it shows and its output, and repaints only where that record differs from the last one:

- **Pairing by what a cell stands for.** Cells come and go in no stable order, so the layer's owner keys each one
  (`Widget#damage_key`): the matrix answers the `{row, col}` of the cell's merged region's canonical top-left (high
  bit set), kept in `@damage_keys` (by identity, written where the cell is created, deleted in `detach_cell`). A
  scroll step repaints only the cells that entered or left, plus the strips a recenter uncovered. A widget with no key
  falls back to its index. A new adapter instance is whole damage.
- **The scroll-only gate.** A wheel step inside the buffer that creates no cell and moves no ink runs NO pass: the
  composite resamples the buffer. `apply_scroll` does not mark the matrix (it paints nothing;
  the frame wakes by the layer's `scroll_rev`); entering cells mark themselves. A viewport that leaves the buffer
  recentres it by a move (`copy_within`) and repaints the uncovered strips.
- **Held ink.** `update_ink_regions` marks a cell whose ink a region change actually moves (`ink_moves_under?`; nil
  = can't tell = mark). The answer is derived from the cell's last draw: every draw starts from no remembered ink
  (`Widget#begin_draw`), so a widget that placed none - the containers, a solid fill - answers false and is
  not repainted on every scroll, with nothing declared.
- **Resize moves.** See "Resize" below: a drag frame moves the buffer past the line and repaints the line and strip.

**`@last_visible_key` is no longer the scroll optimization.** It tracks
`{visible_rows, visible_cols}` and now serves only as a **cell create/destroy
gate** in `update_visible_cells`: when the visible index *set* is unchanged
(common during smooth scroll), `update_visible_cells` skips the create/destroy
work and only repositions sticky cells. Whether content
cells repaint is decided by the damage record at render time, not by this key.
A change that must make the cells again whatever shows - the lines resized, a zoom, a reload, a rebuild, a cell
invalidated, an ancestor's collapse - DROPS the key (nil, which differs from every key): `invalidate_dimension_caches`
drops it with the caches, `zero_bounds!` and the cell invalidation flush drop it alone. There is no separate
"force" flag.

> **Soundness guard — the early-exit's premise can be externally falsified.** The gate assumes the
> active cells are validly laid out when the index set is unchanged. An **ancestor collapse** breaks
> that: a `TreeNode` section closing zeros its descendants' bounds *directly* — the matrix's cells go
> to `0×0` without the matrix's own `perform_layout` ever seeing a zero size (it always measures its
> natural full size; the collapse clips at the ancestor). On a *plain* re-expand (no intervening
> resize) the visible key is unchanged, so a naive early-exit leaves the cells at `0×0`, the zero-size
> collect guard drops the whole body, and only the sticky Rank column survives — a blank matrix. So
> the collapse itself (`VirtualMatrix#zero_bounds!`) drops the key: the next update re-runs the create/destroy
> loop, which re-lays-out every zeroed cell. (A cell of zero size is otherwise legal - a 0-height row - so the
> cells' sizes cannot tell.) Guarded by `spec/rendering/matrix_viewport_stale_after_reexpand_spec.cr`
> (both the resize-grow scenario and the plain collapse→expand one).

## Scroll and Viewport Integration

### One scroll: the chrome view's

The matrix's scroll IS its chrome ScrollView's `scroll_offset` (one Source; a rebuild carries it with the view).
`VirtualMatrix#scroll_offset` reads it, and every writer of the matrix writes it through `write_scroll` ->
`ScrollView#scroll_offset=` (a write like the view's own gestures': its composite and its bar follow, no layout; the
view clamps nothing - it has no content of its own - so the grid's range holds). The scroll is a
COMPOSITING input: no layout reads it. The viewport serves it - `apply_scroll` shows it (the content layer's offset,
the rulers' axis Sources) and makes the cells at it - and records what it shows in `@shown_scroll`, served state
that nothing else writes. `perform_layout` lays the cells out at `@shown_scroll` (clamped to its new range on a
shrink, written back to the view), so a scroll lays nothing out and registers no layout reader.

### Scroll Updates (coalesced to once-per-frame)

The matrix's own writers (the wheel, a cursor or caret reveal, a size change in `pre_render_flush`) serve at once
(`apply_scroll`). The view's own gestures (thumb drag, arrows, track) write its offset on **every** mouse event
(~125Hz); running `update_visible_cells` on each backs the event loop up into a multi-second freeze at large grids,
so they are served once a frame: `pre_render_flush` finds the view's offset differing from `@shown_scroll`
(`scroll_pending?`) and serves it, for the only scroll position the user actually sees. A press serves a pending one
first (its hit test reads the shown scroll), and `App#finish_frame` serves it for a grid whose layers were not in the
frame (`input_flush_pending?`).

> Coalescing is the architecture, not an optimization: it was once removed as "unnecessary complexity" and the
> freeze came straight back. Each coalesced update is itself O(visible) (see StickyMath above).

```
pre_render_flush():                  <- once per frame, at its first layer's turn, BEFORE that layer's gate
                                        (LayerRenderer#render_all_layers); false at once with no work pending
  0. poll_overlay_inputs (the caret, the highlight digest) - a changed poll returns true even with no work
  1. if scroll_pending? -> apply_scroll ONCE   (the coalesced update: a view gesture's scroll, a detach pass's cells)
  2. process pending adapter invalidations + change-animation
```

**Work pending** (checked by `VirtualMatrix#pre_render_flush` itself): a deferred scroll, resize, invalidation, fit or auto-size; a
scroll since its last flush, or cells placed since (held ink may move: the ink rule); a sticky band a cell marked
in place since its last flush (a mark a covered band keeps is not new work). An idle grid beside activity
elsewhere, or a covered one, runs no flush - no adapter `start_frame`, no cell scan. A covered grid with work
pending flushes at its turn too, so the layers its new cells own are collected that frame.

**Why the deferral lives in VirtualMatrix, not the event loop.** Render-coalescing is already
general: the SFML loop drains the queued events and renders once per batch (`sfml_renderer.cr`
— *"poll all pending events, don't render per event"*; a batch ends early only at an event that
leaves a rebuild pending, see `EventBatch`). But it still *dispatches* every mouse
event to widgets — deliberately, since dropping events would break anything that needs each one
(drag precision, gestures). `pre_render_flush` is likewise a general hook (`widget.cr`, invoked
on every layer owner, which returns at once when it has nothing to do). So the only VirtualMatrix-specific part is the *decision* to defer its
scroll work into that hook — and it's the only widget that needs to, because it's the only one
whose per-mouse-move work (cell create/destroy, sticky math) is heavy enough to back
the event loop up. Cheap per-event widgets (hover, labels) ride the existing render-coalescing.

### effective_content_size Two-Pass Algorithm

When scrollbars appear, they reduce viewport space, which may trigger the other scrollbar:

```
Pass 1: Check if vertical scrollbar needed -> reduce width by SCROLLBAR_WIDTH (16px)
Pass 2: Check if horizontal scrollbar now needed -> reduce height
         Check if vertical scrollbar now needed (in case pass 1 didn't trigger it)
```

## StickyMath Algorithm

The sticky visibility algorithm (`StickyMath.sticky_fast`; its linear reference `sticky` lives in sticky_math_spec as the ground truth) was ported from an ImGui implementation.

### Inputs and Outputs

```
Input:
  sizes_pixel    : Array(Int32)   Size per element in pixels (includes spacing)
  scroll_order   : Array(Int32)   Indices in order they scroll out (first = first to leave)
  min_pos_pixel  : Int32          Left/top viewport boundary
  max_pos_pixel  : Int32          Right/bottom viewport boundary

Output tuple:
  offset         : Int32                Total pixel offset of shifted-out elements
  positions      : Hash(Int32, Int32)   Visible index -> accumulated pixel position
  shifting_index : Int32                Currently-shifting element (partially visible)
  indices        : Array(Int32)         Visible row/col indices (paint order)
  indices_with_beyond : Set(Int32)      Visible + just-beyond indices (for culling buffer)
```

### Sticky Derivation from scroll_order

Sticky elements are **derived** from the scroll_order tail, not declared separately:

```
scroll_order = [2, 3, 4, 5, 6, 7, 1, 0]
                |-- scroll out first --| |- tail -|

Read from the END: {0} == {0} ok -> {0,1} == {0,1} ok -> {0,1,7} != {0,1,2} stop
Rows 0 and 1 are sticky (scroll out last, rendered at fixed positions)
```

The `derive_sticky_count` method walks the tail backwards, checking at EVERY step that the
accumulated set equals `{0, 1, ..., size-1}`, and stops at the first element that breaks it.
When the walk consumes the WHOLE order — a one-row grid's `[0]`, or `[1, 0]` at n = 2 — every
line is sticky and nothing scrolls. That is a legal state, not an error; what it must not do is
leak into rules written for scrolling cells (it did twice: the auto-size sticky-line exclusion in
2026-09-02, and the ink band in 2026-09-21).

**The tail must therefore be DESCENDING** — `[.., 1, 0]`. An adapter that appends its header
block in natural order ends `[.., 0, 1]`, the first element read is `{1}`, which is not `{0}`,
and the derived count is **zero**: no error, no warning, the headers simply stop being sticky
and their spanning cells become ordinary content. This example itself was written ascending
until 2026-09-05, and both the library's small-table adapter of that time (any request for >= 2
sticky lines silently yielded none) and embrace's pivot (same-level row headers) had the bug
that reading it produces. `ConfigurableMatrixAdapter#get_scrollorder` is the reference.

An adapter that knows its header count wants exactly:

```crystal
(sticky_count...total).to_a + (0...sticky_count).to_a.reverse
```

### Incremental Caching Strategy

A full linear `sticky()` recomputation would be O(n). To avoid this per-scroll:

```
Per-resize (O(n) once):
  @cached_col_sizes        Array of pixel sizes
  @cached_col_cumulative   Running sums in scroll_order
  @cached_col_physical_cum Running sums in natural order

Per-scroll (O(log n)):
  bsearch on cumulative array -> {num_shifted, index_beyond}
  This is the "sticky cache key"

Full sticky_fast() only when cache key changes:
  @last_col_sticky_key -> @last_col_sticky_result
  A boundary crossing (column shifts in/out) invalidates the cache
```

This means smooth scrolling within the same column boundaries is O(log n) per frame. When a column actually enters or leaves the viewport, the recompute (`sticky_fast`) is **O(visible), not O(n)**: shifted-out membership is answered in O(1) via a per-resize cached inverse permutation (`scroll_rank` → `StickyMath::ShiftedSet`), and positions are computed by walking only the visible window. This rests on the weak **seam invariant** — nothing scrolled out lives physically past the viewport bottom (top-down scroll cannot have passed a cell below it), asserted under `-Dverify_bounds`. No assumption is made that shifted cells form a contiguous physical prefix, so grouped / pivot layouts (a header pinned while its data scrolls out from under it) are handled directly.

## Merged/Compound Cells

### Bounding Box Model

```
cell_get_bounding_box(row, col) returns:
  { {min_row, min_col}, {max_row, max_col} }

Non-merged: { {row, col}, {row, col} }     (self)
Merged:     { {0, 0}, {0, 2} }             (3-column header spanning cols 0-2)
```

### Handle Cell Strategies

**Static handle (top-left)**: Used for sticky compound cells. The widget key is always `{min_row, min_col}`. Sticky cells don't need handle shifting because they are always visible (not subject to viewport_cache buffer limits).

**Dynamic handle (first visible cell)**: Used for content compound cells. When the top-left scrolls out, the first visible cell of the merged region takes over as the widget key. This uses `StickyMath.first_visible_at_or_after` over the shifted set (O(1) membership) to find the first visible row/col within the bounding box. Prevents destroy+create cycles as the merged region scrolls.

```
Example: Merged region (rows 3-5, cols 2-4)

Fully visible:    handle = {3, 2}   (top-left)
Row 3 scrolled:   handle = {4, 2}   (first visible row)
Row 3+4 scrolled: handle = {5, 2}   (last row)
All scrolled:     handle = nil       (entirely invisible, destroyed)
```

### Visible Portion Computation (Sticky Compounds)

For sticky compound cells that are partially scrolled, the visible portion is computed:

```
Sticky-row compound cell spanning cols 2-5:
  Col 2: behind sticky header -> excluded
  Col 3: partially visible (shifting_index) -> clipped
  Col 4-5: fully visible -> included

  compound_visible_size = size(col3_clipped) + size(col4) + size(col5)
  compound_clipped_pos  = position of first visible column (clamped to sticky boundary)
```

Content compound cells use FIXED sizes in content-space (the viewport_cache handles clipping), so this visible-portion computation only applies to sticky compounds.

## Cursor and Proxy Focus

### Cursor Navigation

The cursor is stored as `@cursor_rc : Tuple(Int32, Int32)` and supports:
- Arrow keys (with Ctrl for jump-to-edge)
- Home/End (with Ctrl for top-left / bottom-right)
- Tab/Shift+Tab (wrapping navigation across rows)

### snap_to_cursor

Auto-scrolls to keep the cursor cell visible. Follows the render-only pattern (no layout):

```
1. Compute cursor cell position in data-space (sum of sizes)
2. Account for sticky header dimensions
3. If for_edit=true, use full bounding box of merged region
4. Compare cell screen position against viewport boundaries
5. Adjust scroll_offset if cell is behind sticky header or off-screen
6. Clamp scroll values
7. If scroll changed: apply_scroll (update layer.scroll_offset, sync to ScrollView,
   update_visible_cells; the overlays follow the scroll Sources, unmarked)
```

Key detail: `viewport_width/height` is the cells' area (`@cells_area`, which the content layer's bounds pull), which already accounts for scrollbar space: its layout derived it by `effective_content_size()`.

### Proxy Focus Model

VirtualMatrix is a `focus_scope` -- it retains real FocusManager focus while delegating keyboard events to child cells:

```
VirtualMatrix (real focus, is_focus_scope?)
  └── @proxy_edit (ProxyEdit: widget, rc, commit baseline) -> TextInput cell
        @proxy_focused = true
        effectively_focused? = true -> renders cursor, handles text

Event dispatch (on_key_down):
  1. For non-nav keys: snap_to_cursor(for_edit: true) first
  2. If proxy exists:
     - Arrow keys -> forward only if proxy.wants_arrow_keys? (FullEdit mode)
     - Tab -> don't forward; fall through to grid nav below
     - Everything else -> forward to proxy
  3. Grid navigation (if proxy didn't consume):
     - Arrow keys -> move_cursor + snap_to_cursor
     - Tab/Shift+Tab -> move_cursor(:tab) round-robin + snap_to_cursor;
       matrix consumes Tab and stays focused (never cycles focus out)

Text input (on_text_input):
  1. snap_to_cursor(for_edit: true)
  2. on_cell_activate (an app-level drill-down) if it takes the character - the cell's act: not at a disabled cell
  3. Forward to proxy if exists
  4. A cell at the cursor that takes no keyboard (read-only, or disabled - one disabled while it holds the proxy too)
     takes no text: ignored
  5. Anything else with cells instantiated is a broken precondition (asserted)
```

### QuickEntry vs FullEdit Modes (TextInput)

A grid text cell has two edit states. Enter TOGGLES between them (F2-style) and
never moves the cursor; the arrow keys are what accept-and-move in QuickEntry.

```
QuickEntry (cell-nav, default):
  wants_arrow_keys? = false
  Arrow keys -> grid navigation (move between cells; commits the current edit)
  Typing     -> replaces the cell's value (pending_replace on a fresh cell); the caret
                appears, but the mode STAYS QuickEntry so arrows still accept-and-move
  Backspace  -> takes the parked value's LAST character (a parked caret is its end)
  Enter      -> ENTER full-edit, the caret at the end
  Escape     -> cancel any typed-but-uncommitted edit (value restored, and a Change saying
                so before the Cancel); back to the fresh type-to-replace state (NO caret).
                A parked cell has nothing to abort: its value stays, whoever wrote it.
  A fresh cell (not yet typed) shows the cursor cell-flash and NO caret. A parked cell's
  caret is its END, whatever an earlier edit left (TextInput#unpark).

FullEdit (character editing):
  wants_arrow_keys? = true
  Arrow keys -> move the text caret within the cell; Up/Down move by LINE (which for a
                single-line value is start/end, i.e. unchanged)
  Home/End   -> start/end of the LINE; Ctrl+Home / Ctrl+End the whole value
  Typing     -> inserts at the caret
  Enter      -> commit + LEAVE full-edit (back to QuickEntry, SAME cell): the editor
                accepts and declines the key, the grid commits and re-arms the cell
  Escape     -> cancel (restore the value from before the edit, with its Change) + back
                to QuickEntry (clean, no caret)

The grid commits a cell whose value moved from what it showed when it took the keyboard
(ProxyEdit's commit baseline, the grid's own); the editor's undo point is a separate
fact, moved by its Enter and Escape.
```

Two further keys, in either state:

```
  Alt+Enter / Ctrl+Enter -> insert a hard line break, in a proxy that opted into `multiline`.
      Taken BEFORE the owner's on_cell_activate, which bare Enter still gets first. Gated on
      Enter alone (so Ctrl+Space on a checkbox cell still activates), on the proxy being a
      TextInput (a ComboBox returns true for Enter and would expand its dropdown instead),
      and on that editor being multi-line (so a numeric or drill-down cell is untouched).
      From the parked state the chord opens full edit first (the caret at the end) —
      inserting without that destroys the cell, because the next typed character replaces.
      Over a selection (Ctrl+A) the break replaces it. The grid sizes the cell's lines;
      the editor does not lay itself out for them.
  Home/End while PARKED -> DECLINED, so the grid's own Home (column 0) and Ctrl+Home (cell
      {0,0}) reach the matrix. They were previously consumed by the editor with no visible
      effect, which left both dead on every text cell.
```

The caret appears the moment you start typing or enter full-edit; a fresh cell
shows no caret (just the cell-flash), and the two never run at once (see Cursor
Overlay below).

## Cursor Overlay

The CursorOverlayWidget renders on a separate layer with additive or subtractive blending, pulled from the grid
(`compute_blend_for_layer`) and following the LIVE delta (the explicit `cursor_highlight_delta`, nil = the theme's):

```
cursor_highlight_delta >= 0: Additive blend (brighten, for dark themes)
cursor_highlight_delta < 0:  Subtractive blend (darken, for light themes)

Primitives:
  1. Horizontal band  (row highlight, full row PITCH thick — a contiguous strip)
  2. Vertical band    (col highlight, full col PITCH thick — a contiguous strip)
  3. Cell flash rect  (the cursor CELL, brighter/darker intensity; only in the flash's on phase)
  4. Change highlights (a white wash on each highlighted cell box, while the adapter has active highlights)

Bands extend into sticky areas to highlight headers, but NOT when
the cursor itself is on a sticky row/col (avoids header-highlighting-header).
```

The cell flash (primitive 3) is sized to the **cell** — the pitch MINUS `grid_spacing`,
matching how cells are laid out (`update_visible_cells`) — not the full row/col pitch the
bands use. A pitch-sized flash would overhang the inter-row gap below the cell, and since
the flash blinks (400ms) that asymmetric overhang reads as the cell's text jittering ~1px;
sizing it to the cell keeps the blink aligned. Guarded by
`spec/widgets/virtual_matrix/cursor_flash_cell_align_spec.cr`.

Cursor flash uses a repeating timer (`CURSOR_FLASH_MS = 400ms`) toggling the grid's `cursor_flash_on` (a Source, the one copy of the phase). Moving the cursor restarts the flash cycle with `cursor_flash_on = true` for immediate visual feedback (every placement ends in `cursor_placed`: the flash restarted, the proxy - the keystroke target - moved with it; no layout reads the cursor: `cursor_rc` is clamped where it is read to the grid's line counts, so a host may name a cell the grid gets only with its next rebuild - it shows on the last line until then). The whole-cell flash (primitive 3) is suppressed for the cursor cell while it draws its own caret (an actively-edited TextInput — see `cursor_cell_draws_edit_caret?`), so the flash and the caret never compete; a fresh (not-yet-typed) cursor cell shows the flash.

### The overlay is derived

The CursorOverlayWidget (like the DragOverlayWidget) is `CachePolicy::Dynamic`: its primitives node captures every
input as a Source - the line Sources `row_dims_rev` / `col_dims_rev` (read FIRST, before any early return, so a compute
that returns while the size caches are empty still captured what refills them), the scroll, `cursor_rc`,
`cursor_flash_on`, `cursor_highlight_delta`, `Theme.current`, two POLLED inputs and the host's signal counter. Its
back-reference `matrix` is a `reactive_property`, so `copy_state_from`'s re-bind is a tracked write and the node
re-reads the new grid's Sources. Nothing marks it: a change re-derives the node, the node's enqueue wakes the frame
(`Layer#mark_needs_render` bumps `render_rev`), and the layer, which repaints damage like every other, repaints the
band the overlay left and the one it drew. A flash toggle is such a change.

The two inputs no writer of the grid's sets are polled once per frame at the head of `pre_render_flush`
(`poll_overlay_inputs`, behind the Sources' equality gates; a changed poll makes the flush return true): whether the
cursor cell draws its own editor caret (focus leaving for another panel changes it with no input here), and a digest
of the change highlights as drawn (alpha // 2 per visible cell, computed only while `adapter.has_active_highlights?`),
so a solid hold repaints nothing.

The public `mark_cursor_overlay_dirty` / `mark_drag_overlay_dirty` remain only as the HOST's signal that adapter state
an overlay draws changed (the highlights; the decal): each bumps its counter Source (`cursor_signal_rev` /
`decal_signal_rev`). The grid itself never calls them. The contract for a time-based highlight
(`MatrixAdapter#cell_highlight_alpha`): the host signals whenever the DRAWN highlight changes - every fade frame, the
tick a fade-in reaches full, once at the end; the grid wakes no frame of its own for it. The drag overlay reads the
drag state (`drag_source_cell`, `drag_source_provisional?`, `drag_target_cell` - tracked Sources) the same way.

A grown overlay layer (a sibling section above collapsed, the matrix gained height) needs no clear: its widget's
tight re-layout to the new size touches its node, and the band reaches the new area.

## Interactive Resize

### Detection and Drag

```
detect_resize_edge(point):
  - Column borders: in top ruler strip (sy < ruler_h), within RESIZE_TOLERANCE (4px)
  - Row borders: in left ruler strip (sx < ruler_w), within RESIZE_TOLERANCE

On mouse_down:
  Store: resize_axis, resize_index, resize_start_mouse, resize_start_size (plain gesture state: no layout)

The pointer (resize_pointer) is in the RESIZED LINE's space: the coordinate less the line's basis (resize_basis: the
grid's origin past the ruler, less the painted scroll on that axis when the line scrolls, index >= sticky count) -
decided by the line, never by where the pointer is (a sticky line's drag changes the band it would be compared with).
So a wheel step while the resize is held, or another widget re-laying the grid out mid-drag, moves the line under
the pointer, and the next move puts the edge under it again. Only the drag's own layout is taken out: a move of a
grid sized by its lines is laid out inside the move (grow_with_lines) - first whatever else is due (another widget's
re-layout, which moves the line under the pointer), then the pointer read, the sizes committed, and the grid with
what its size moves laid out (Widget.flush_pending_layouts) - so that last layout is the drag's alone, and
resize_start_mouse moves by what it moved the line's space for the pointer where it rests on the window (to_window
before, to_content after): the origin under the grid's own growth (right-aligned, centred, a centred column holding
it), a scroll its shrink clamped (its own, capped and scrolled to its end; an ancestor view's). Counted as travel, the
column ran away from a pointer at rest and the row collapsed at twice its pace. A wheel step's scroll is shown by the
frame's flush, after the move. A fill grid's moves are laid out by nothing; any layout of it mid-drag is someone
else's.

On mouse_move (during drag):
  delta_pixels = resize_pointer(point) - resize_start_mouse
  new_size = resize_start_size + delta_pixels / frame_height
  set_col_width_for_drag(index, max(new_size, MIN))
  sized_by_lines? -> grow_with_lines     <- commit_line_sizes, laid out at once: the grid grows live (below)
  else            -> @pending_resize_update, served by pre_render_flush (in flight)

On mouse_up:
  commit_line_sizes  <- the layout's placement input (@committed_line_sizes): the matrix re-lays itself out once
                        (the extents, the scrollbars, the cells at the final sizes)
  Clear resize_axis -> ResizeAxis::None

A host's row_height / col_width commits too (no mark_needs_layout walk); a fill grid's moves are in flight - served by
pre_render_flush - until the release commits them.
```

### A content-sized grid grows live

A grid whose size stands on its lines - its measure read them: a `shrink_to_content` grid, whose measure, min
intrinsic sizes and natural width sum them - follows the pointer: every move commits the sizes, as the release does, and is laid out
at once (grow_with_lines: Widget.flush_pending_layouts, as lay_out_moved_lines does for a line writer outside the
frame's layout) - its size asked again, what its size moves laid out (the row beside it, the column under it), and
its own perform_layout does the reflow, the sticky chrome and the extents at the sizes of that move. The frame's
layout then has nothing of the drag's left to do. Nothing moves at the release: the grid already stands at its sizes. A grid capped by
`max_height` or by the width it is given stands at the cap, its extents live (the scrollbar follows the moves; scrolled
to its end, a shrink clamps the scroll, and the lines above the dragged one slide down by it). The
fact is derived from the read, never from the mode (`sized_by_lines?`: the grid is a layout reader of
`@committed_line_sizes` - registered by the measure's read through the `col_widths` / `row_heights` getters); a grid
whose measure fills its place never reads them, so its moves stay in flight exactly as before. Told by a commit, the
grid registers again at its next query - the move's own layout - so every move commits; a grid not laid out yet (a
rebuild's new instance before its first layout) has not read them, and its move stays in flight until that layout. A FocusLost mid-drag ends the gesture as its release (App#end_gesture):
the sizes stay. Spec: `spec/widgets/virtual_matrix/live_grow_resize_spec.cr`; scorecard: shrink_drag_moves,
shrink_drag_release.

### O(1) Resize Drag

The `set_col_width_for_drag` / `set_row_height_for_drag` methods update the size hash and invalidate dimension caches but **do not call mark_needs_layout**. For a grid whose size does not stand on its lines (a fill grid) a move is then:

```
set_col_width_for_drag:
  @col_widths[col] = width
  invalidate_dimension_caches(rows: false)   <- bumps col_dims_rev: the column and corner rulers re-derive; drops
                                                the visible-index key, so the next update makes the cells again
  (No mark_needs_layout!)

on_mouse_move (resize), served once a frame by pre_render_flush (flush_resize_update):
  set_col_width_for_drag(...)
  refresh_sticky_geometry      <- the corner ruler and strip laid out, the chrome view's sticky extents set (its
                                  bands pull their rects: ScrollView#sticky_regions)
  update_visible_cells         <- Re-layouts affected cells
  mark_needs_render            <- Render only, no full layout (a content-sized grid: its layout, above)
```

A live content cell stands at its box's top-left placement (`content_cell_rect`), whatever moved the lines: `update_visible_cells` remembers what it last placed the cells by (`@cells_placed_on`: the dims revisions, the rulers' room, the gap - read at the update's start), and when that moved - a host's `col_width` / `row_height`, a drag's move, a fit (at the frame's flush, not in the edited cell's change handler), a `show_rulers` toggle - puts every live content cell not made in that update at its rect: an unchanged one is left alone, a size-changed one is laid out and gets `invalidate_primitive_cache`. During a drag, a cell wholly past the dragged line that only moved by the drag's whole-pixel delta is translated (`shift_bounds`, no mark; `note_cells_placed`), and the content layer is asked for a resize MOVE (`Layer#mark_needs_resize_shift`, a `ResizeShift` of the line's leading edge, the first shifted line's new edge and the whole-pixel delta). The next damage pass (`LayerRenderer#damage_buffer`) consumes it on every exit: on a trusted record with neither a reset nor a recenter it moves the buffer past the line's old trailing edge (`copy_within`) with the record's entries there, and repaints the line (one rect across the buffer) and the strip the move uncovered; otherwise it drops the shift and the record's diff repaints the moved cells.

**Rulers follow their own axis.** The four ruler widgets are `CachePolicy::Dynamic`, so their primitives
nodes auto-capture what they read - each its OWN axis: the painted scroll per axis (`ruler_scroll_x` / `ruler_scroll_y`,
two Sources written by the one scroll setter `write_scroll` and re-derived in `copy_state_from`; a node derived from
`scroll_offset` would not do, a dirty mark spreads without a value compare) and the line sizes and counts per axis
(`row_dims_rev` / `col_dims_rev`, bumped by `invalidate_dimension_caches(rows:, cols:)` - every path that changes an
axis's lines reaches it: the API setters, the drag setters, a re-install of the adapter's sizes, auto-size and fit,
the handover, zoom). The column ruler reads x and the column lines, the row ruler y and the row lines, the corner
ruler the column lines, the corner row strip the row lines: a step or a resize re-derives exactly the rulers it
moves, nothing marks them by hand. The viewport's extent (draw_labels' far edge) is no Source: `perform_layout`
marks the rulers when it changes (`mark_rulers_dirty`). The overlays are `CachePolicy::Dynamic` too and capture the
scroll and line Sources they read (see Cursor Overlay): nothing marks them on a scroll.

## Sticky Cell Placement: One Rule

`sticky_cell_rect` places every sticky cell in the matrix's own space; `update_visible_cells` lays a created cell out
there and `reposition_sticky_cells` moves the existing ones (`widget.layout`, tight, at the rect) when it changed:

```
For each sticky cell (key = its merged region's top-left):
  1. A plain cell: its line on each axis (painted_col / painted_row), less the grid gap
  2. A merged span:
     - on its PINNED axis: its span from the placed sizes (calculate_merged_width / _height)
     - on a SCROLLING axis: StickyMath.compound_axis - pinned at the band edge, shrinking as its
       constituents scroll under it, zero when wholly out
  3. If the rect changed: widget.layout(tight(rect.size), rect.position) - a position-only move marks
     the band (primitives are local), a size change re-derives the primitives
  4. The pass marks no band itself: each change marks its own band (step 3, creation, detach_cell)
  Under -Dcache_validation the pass first checks the sticky-bounds invariant: where the painted scroll, the lines and
  the rulers are what the cells were placed for, a sticky cell off its line was moved behind the pass - a LayoutCache
  failure (validate_sticky_bounds).
```

Cost: O(sticky_cells) position math; the bands' passes repaint what their records say changed, after a slide.

## Push-Based Adapter Invalidation

**The invalidation CONTRACT**: an adapter that changes its STRUCTURE (dimensions,
sizes, merge spans, scroll order) while bound to a VirtualMatrix MUST announce it via
`invalidate_all!` at mutation time, before requesting the rebuild/render that shows
the change. Announces count once bound — a call on a not-yet-bound adapter is a
silent no-op — and a swapped-in adapter INSTANCE needs no announcement (reconcile
treats it as a new world and clears every VM layer; see Reconciliation below).
Adapters must be classes (reference types): reconcile compares instances by identity.

Enforcement: an UNANNOUNCED same-instance dimension drift detected at reconcile
raises under `-Dverify_bounds`; release builds emit one `[MATRIX_ADAPTER_CONTRACT]`
STDERR warning and self-heal by injecting the pending invalidation (full clear +
dims/sizes re-read through the flush below). This canary sees dims-DRIFTING
violations only — a same-dims structural change (e.g. merged spans splitting at
constant grid size) is invisible at reconcile time and reaches the screen as stale
pixels; the only protection there is announcing. Guarded by
`spec/widgets/virtual_matrix_reconcile_adapter_contract_spec.cr`. When reconcile runs inside
a frame, as a rebuild's does, a TestRenderer swallows the raise like any frame exception: a
suite sees it through `TestRenderer.frame_exceptions_swallowed` (docs/GRACEFUL_DEGRADATION.md).

The MatrixAdapter supports push-based change notification:

```
Adapter -> VirtualMatrix:
  invalidate_cell!(row, col)   -> @pending_cell_invalidations << {row, col}
  invalidate_all!              -> @pending_invalidate_all = true

pre_render_flush() (called before rendering):
  If invalidate_all:
    Re-read dimensions, detach all cells, clear EVERY VM layer's pixels,
    refresh_cells (update_visible_cells over the cells' area, when it has a size)
  If cell invalidations:
    Detach specific cells, refresh_cells
```

An `invalidate_all!` also raises the app's input barrier (`App#request_frame_before_input`): until
the flush, rows, columns and the edit proxy are stale, so input queued behind the announce waits for
that frame instead of reading them (`EventBatch`; guarded by
`spec/widgets/virtual_matrix_batch_text_spec.cr`).

Cell-level invalidation detaches only the affected cell from `@active_cells`. The next `update_visible_cells` call will recreate it via `adapter.cell_paint()`, picking up the new data.

**Full-invalidate pixel-clear invariant**: `flush_invalidate_all` MUST call
`mark_needs_clear_and_render` on every VM-owned layer that holds cells — content, sticky_row,
sticky_col (`clear_all_vm_layers_for_invalidate`). The overlays are not on the list: each is derived
from what it reads, a structural change moves the dimension Sources it captured, and its layer
repaints the band it painted before as damage - a band wider than the post-invalidate one leaves
no ghost past the last data row.

## Reconciliation

VirtualMatrix supports DSL-style apps where `build()` creates new widget instances on every rebuild:

```crystal
# Reconciled properties (auto-copied to new instance).
# reactive_property is Source-backed (see REACTIVITY.md); reconcile: true adds
# the @[Reconcile] annotation so the value carries to the new instance.
reactive_property scroll_offset : Vec2 = Vec2.zero, reconcile: true
reactive_property cursor_rc : Tuple(Int32, Int32) = {0, 0}, reconcile: true
reactive_property resize_axis : ResizeAxis = ResizeAxis::None, reconcile: true
# ... and other resize/drag state

# Its own layers are carried by their type (the own-layer rule) - plain properties:
property content_layer : Layer?
# Other object refs (the overlay widgets) are carried via reconcile_property (no Source, no read-sweep):
reconcile_property cursor_overlay_widget : CursorOverlayWidget?

# Active cells are NOT reconciled:
# Cells are recreated fresh on rebuild to avoid bounds corruption
@active_cells : Hash(Tuple(Int32, Int32), Widget) = {} of ...
```

> The property macros are `reactive_property` (Source-backed; takes `layout:` and
> `reconcile:` flags), `reconcile_property` (non-reactive object-ref carry-over),
> and `theme_property`. The former `render_property` / `layout_property` macros are
> gone — see `REACTIVITY.md` for the reactive model.

The `copy_state_from` override handles:
1. `auto_copy_reconcile_properties(old_widget)` -- copies all `@[Reconcile]` annotated properties
2. Transfers pending adapter invalidations (an announce that fired on the old widget
   before the callbacks were rebound must not be lost)
3. Preserves user-resized col/row widths while the grid dimensions still match —
   identity-INDEPENDENT (fresh-adapter-per-build apps keep their resize state) and
   dims-GATED (a drifted grid keeps the constructor's fresh `get_sizes` arrays; a
   carried short array would raise IndexError in the scroll clamp). The arrays are
   `dup`ped, not assigned: assigning left both matrices writing through ONE buffer
   (measured), harmless only while the old instance is discarded immediately.
   The pass-1 EXTENTS travel with those sizes, under the same gate
   (`carry_line_extents_from`): content sizing cancels its own re-measure here when the
   mode did not change and the old instance had measured (`@auto_size_pending = false`
   unless the old one was still pending - a matrix rebuilt before its first frame carries
   default sizes and must still measure them), so nothing downstream will
   re-derive them — and a matrix holding sizes it cannot explain is grow-only for life
   (see *Content sizing* above).
4. Applies the CLEAR rule: a swapped-in adapter instance (identity compare) clears
   every VM cell layer via the same helper `flush_invalidate_all` uses (the overlays
   re-derive instead) — deliberate heuristic default, since a fresh instance has no
   announce history; a same-instance unannounced dims drift is a contract violation (see Push-Based Adapter
   Invalidation above). Fresh-adapter-per-build apps (dialog-local
   adapters) are legal: they pay a full clear per rebuild — felt cost
   ~nil, the body repaints on a rebuild anyway — and keep their resize state via
   rule 3. (The sticky bands are new layers after every rebuild anyway - below.)
5. Invalidates dimension caches (drops the visible-index key: the next update makes the cells again)
6. (The cursor needs no clamp: it is read clamped to the new matrix dimensions; the scroll is clamped by the first layout, `clamp_shown_scroll`)
7. Rebinds adapter invalidation callbacks to the new widget instance

The scroll carries with the chrome ScrollView (its own reconcile), and `@shown_scroll` with the matrix: the new instance's first layout makes the cells at the scroll the old one showed.

### Which layers a rebuild carries, and what clears each

A rebuild constructs a new VirtualMatrix; every layer goes over to it with its retained buffer and record - the
own-layer rule (a Layer ivar the old widget owns carries to its successor), the internal ScrollView paired with its
predecessor by the child reconcile (the new matrix lists it in `copy_state_from`).

| Layer | Across a rebuild | Cleared by |
|---|---|---|
| content | CARRIED (the own-layer rule) | an announce (it marks the matrix for render; its flush runs `clear_all_vm_layers_for_invalidate`, a full-render clear of the carried layer); an adapter swap (rule 4); a full render whenever something actually re-lays the layer out - a plain rebuild does NOT (contract spec (d)) |
| cursor overlay + widget | CARRIED | never cleared: it repaints damage, and its widget is derived - an announce, an adapter swap (the dimension Sources), a cursor move, a flash tick or a re-bound `matrix` re-derives it and the diff repaints the band it left; a rebuild requests a pass like every damage layer's (`mark_active_layers`), the diff its assessment |
| drag overlay + widget | CARRIED | the same as the cursor overlay: never cleared, re-derived from the drag Sources, the dimension Sources and `decal_signal_rev` |
| sticky row / column / corner | CARRIED (the internal ScrollView's, which pairs with its predecessor) | an announce and an adapter swap (`clear_all_vm_layers_for_invalidate`; on a swap the OLD view's bands, the ones that carry); no layout marks them: their records repaint what their widgets changed, a resize damages what it exposed; a band whose stickiness and rulers go off is released |
| the ScrollView's own layer, scrollbar layer | CARRIED (the same) | their records repaint what changed (a rebuild with nothing changed: nothing) |

On a zoom the matrix clears none of them: the zoom runs `LayerRenderer#invalidate_all_rendering` before the next
layout, which drops every in-tree layer's buffer and record (overlays and sticky bands too), so each repaints whole.

So the retained content buffer is protected by the announce: a same-instance structural change that keeps
the row and column count and is NOT announced (merged spans splitting, say) keeps the old cells' pixels in
whatever it vacates - measured with contract spec (g)'s fixture, 75 of 75 gutter-band pixels stale; announced,
none (in either ordering). The reconcile cannot see such a change (it compares counts), which is why the
contract says announce.

## Dimension Caching

### Cache Hierarchy

```
Per-resize (invalidated by invalidate_dimension_caches):
  @cached_total_width/height         Float64  Total content size
  @cached_col_sizes/row_sizes        Array(Int32)  Pixel sizes per element
  @cached_col_cumulative/row_cum     Array(Int32)  Running sums in scroll_order
  @cached_col_physical_cum/row_phys  Array(Int32)  Running sums in natural order
  @cached_col_scroll_order/row_so    Array(Int32)  Scroll order from adapter
  @cached_sticky_row_count/col_count Int32  Derived sticky counts

Per-scroll (keyed on bsearch boundary):
  @last_col_sticky_key -> @last_col_sticky_result    sticky_fast() output (5th element: ShiftedSet, not Set(Int32))
  @last_row_sticky_key -> @last_row_sticky_result

Per-scroll (creation/destruction regions):
  @last_creation_col_key -> @last_creation_col_result
  @last_destruction_col_key -> @last_destruction_col_result
  (and corresponding row versions)
```

### Invalidation

`invalidate_dimension_caches()` clears ALL caches. Called when:
- Column/row size changes (col_width, row_height setters)
- Interactive resize drag (set_col_width_for_drag)
- Full adapter invalidation (flush_invalidate_all)
- Reconciliation (copy_state_from)

### A size change is not a Source

`@col_widths` / `@row_heights` are mutated in place, so nothing marks the things derived from them.
Every writer calls `refresh_after_size_change`, which is two steps:

1. `invalidate_dimension_caches` — **first**: the totals memoise, so anything computed before the
   clear is one change stale (and the axis revisions move: the rulers and overlays re-derive);
2. `lay_out_moved_lines` — what the LAYOUT derives from the lines (a content-sized matrix's size, the
   extents and the bars, the scroll range, the cells' area the rulers span, the sticky lines and their
   bands) is the layout's, and only the layout's: ONE derivation (`line_geometry`), which perform_layout
   lays the matrix out by. When it moved from what the last layout derived, the lines are
   committed (`commit_line_sizes`: the layout's placement input, a shrink_to_content measure's layout
   input) and the told layout is served at once, through the layout flush (`Widget.flush_pending_layouts`
   - the writers run outside the frame's layout: a render-time flush, an input handler's keystroke).
   A write that moves nothing lays nothing out; a size that moved reaches who laid the matrix out in
   that same flush, which lays each level out once.

Every reload ends there, whatever its row count: content sizing measures no line of an empty grid,
and its flush still ends in `refresh_after_size_change`. The reload's announce marks a render, not a
layout - a layout before the flush would run on the lines the reload replaces.

Not while a re-measure is queued (`remeasure_pending?`): between a reload's reinstall and
`flush_auto_size` the grid is its default size, and a layout there would clamp the scroll to zero;
`flush_auto_size` refreshes with the final lines. A rebuild with a reload pending carries no line
sizes the flush would replace (unless content sizing re-fits them), so the new matrix's one layout
runs on the reload's lines and the flush lays nothing out again.

The content layer and the overlays stand on the cells' area of the last layout
(`compute_bounds_for_layer` returns `@cells_area`, derived once per layout by
`effective_content_size`, never per pull).

Three paths are deliberately NOT full callers, and `spec/rendering/size_writer_lint_spec.cr` holds
the reviewed list so a new writer cannot join them silently:
- a host's **row_height / col_width** setters commit the sizes (`commit_line_sizes`) and lay nothing
  out themselves: the commit tells the layout, the frame's layout serves it;
- the two **drag** setters do step 1 only. For a fill grid the move stays in flight - live extents
  mid-gesture would make a scrollbar appear under the single-line resize move, and per-move sticky
  geometry is the 99%-CPU resize bug the gesture's deferral exists to prevent - and mouse-up commits
  the sizes: its layout is where the extents land. A grid whose size stands on its lines (a
  content-sized one: its measure reads the committed sizes) has every move commit them, so it grows
  and shrinks under the moves, laid out at each move ("A content-sized grid grows live");
- the **constructors** and the `copy_state_from` carry do nothing: there is no ScrollView or layer
  yet, and a reconciled instance starts `NeedsLayout`, so a layout follows anyway.

## Key Invariants

1. **Layout is expensive, render is cheap**: After initial layout, scrolling and cursor movement NEVER call `mark_needs_layout`. `scroll_offset` is a Source-backed `reactive_property`; scroll-changing paths write it via `@scroll_offset.set` (or the `scroll_offset=` setter) and route through `apply_scroll`, which composites (updates `layer.scroll_offset`), optionally syncs the ScrollView, and recenters (`update_visible_cells`); it marks nothing (the matrix paints nothing, the overlays capture the scroll). The setter does NOT call `mark_needs_layout` — scroll never re-layouts.

2. **Cells have fixed content-space positions**: Content cells are positioned at `ruler_offset + physical_cumulative[index]` and never move. The viewport_cache compositor handles viewport shifting. Only sticky cells need repositioning per frame.

3. **Scroll cell-management is coalesced to once-per-frame**: The view's own gestures (the thumb) only write the view's offset; `pre_render_flush` serves it once per frame (`scroll_pending?` -> `apply_scroll`), for the scroll position the user actually sees. The wheel/snap path (`apply_scroll`) calls `update_visible_cells` synchronously because wheel events are discrete. Within `update_visible_cells` the `@last_visible_key` cell-set gate skips create/destroy work entirely when the visible index set is unchanged. Per-cell content repaint is decided separately at render time by the content layer's damage diff (a cell whose
output and span are unchanged is not repainted; `damage_key` pairs it across passes).

4. **Sticky cells use screen-space coordinates**: Sticky layers are non-viewport_cache. Cells on these layers must be manually positioned using true content positions minus scroll_offset (for the non-fixed dimension).

5. **Dynamic handle for content compounds, static for sticky**: Content merged cells shift their widget key as parts scroll out. Sticky merged cells always use top-left to avoid destroy/create visual snapping.

6. **Hysteresis prevents thrashing**: Creation buffer (150px) < destruction buffer (200px). A cell entering the creation zone persists until it passes the larger destruction boundary.

## Performance Characteristics

| Operation | Cost | Notes |
|-----------|------|-------|
| Initial layout | O(n) | Builds all caches, creates initial cells |
| Smooth scroll (same indices) | O(log n) + O(sticky) | bsearch + cell-set gate + sticky reposition; inside the buffer the content layer runs no pass (the composite resamples it), a recenter moves it and repaints the uncovered strips |
| Scroll across boundary | O(log n) + O(visible) | bsearch + StickyMath + cell create/destroy |
| Scrollbar thumb drag | O(visible) per **frame** | N queued mouse events coalesce to one `update_visible_cells` at `pre_render_flush` — not per event (else multi-second freeze) |
| Cursor move | O(1) render-only | `cursor_rc` re-derives the cursor overlay, no layout |
| snap_to_cursor | O(visible) | May trigger update_visible_cells if scroll changed |
| Resize drag (per move) | O(affected_cells) | Re-layout cells at/after resized dimension |
| Resize drag, content-sized grid (per move) | O(n) | the move's layout: measure (the line sums), extents, reflow, what its size moves |
| Resize end | O(n) | `on_mouse_up` runs a full `perform_layout` — this is where a fill grid's drag's ScrollView extents land (see "A size change is not a Source") |
| Adapter cell invalidation | O(1) per cell | Deferred to pre_render_flush |
| Adapter full invalidation | O(n) | Destroy all, rebuild dimension caches |
| Size cache lookup | O(1) | Via cumulative arrays after O(n) build |
| StickyMath.sticky_fast() | O(visible) | Per-boundary-key recompute; O(1) shifted-membership via cached inverse permutation (`scroll_rank`). `sticky()` (O(n)) is the reference impl, in sticky_math_spec (the ground truth) |

### Memory Model

```
Per content cell:   1 Widget instance (no texture: the content layer repaints damage into its one buffer)
Per sticky cell:    1 Widget instance (no texture: its band repaints damage into its one buffer),
                    plus screen-space reposition per frame
Per ruler widget:   1 Widget, CachePolicy::Dynamic (re-derived when its axis's scroll or lines change)
Cursor overlay:     1 Widget, CachePolicy::Dynamic (derived from the grid's Sources), separate layer
Drag overlay:       1 Widget, CachePolicy::Dynamic, separate layer

Dimension caches:   O(rows + cols) arrays (sizes, cumulative, scroll_order)
Sticky caches:      O(visible) per cache key (positions hash, indices array)
```
