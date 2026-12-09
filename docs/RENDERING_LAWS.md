# Rendering laws

Governs: src/rendering/, src/core/fixed.cr, src/core/layer.cr, src/core/layer_owner.cr, src/core/widget.cr, src/core/app.cr, src/core/drag_manager.cr, src/widgets/scroll_view.cr, src/widgets/fitted.cr, src/widgets/popup, src/widgets/menu.cr, src/layout/

The invariants a change to the render path must hold, each with the symbol that enforces it and
the section of `LAYER_RENDERING_ARCHITECTURE.md` that explains WHY. Read this file before touching
`src/rendering/`, `src/core/layer*.cr`, `src/widgets/scroll_view.cr` or `src/widgets/virtual_matrix/`.
The long doc is reference; this file is the contract.

## Coordinate spaces — three, and they are not interchangeable

| space | what it is | ask for it with |
|---|---|---|
| CONTENT | the laid-out position, summed up the parent chain | `absolute_bounds` |
| WINDOW | where the widget is actually PAINTED | `viewport_bounds`, `to_window(point)` |
| BUFFER | position inside a layer's texture | `LayerRenderer#paint_span(layer, c, start, len)` per axis; in a viewport_cache buffer less `buffer_origin` as whole pixels (`LayerRenderer#damage_buffer`'s shift) |
| below a SCALE | a fitted's subtree: content space drawn at a factor about the scaled child's origin - an `absolute_bounds` there means nothing to any ancestor | `viewport_bounds`, `to_window`, `to_content` - nothing else crosses |

- **A widget whose parent scrolls keeps its laid-out bounds; the pixels move instead.** A
  ScrollView composites its layer shifted; a VirtualMatrix paints its cells shifted. The parent
  declares how much it shifts each child by overriding `Widget#paint_shift_for(child)` (default
  zero; per CHILD, because a ScrollView's scrollbars stay put and a matrix's sticky cells are moved
  by the matrix itself - their bounds already hold the scroll).
- **Anything that meets the CURSOR or leaves the widget tree uses WINDOW space** — drag ghost,
  drop highlight, drop-target hit test, popup/menu anchors, a layer's composite position
  (`Layer#bounds`), Tab order and arrow navigation.
- **A layer is painted in its owner's CONTENT space, at its owner's factor, about its content-rect
  origin, and composited in WINDOW space.** The owner states the content rect
  (`compute_bounds_for_layer` → `absolute_bounds`, never `viewport_bounds`; Widget's default, for an owner that is
  no LayerOwner, is the rect set on the layer: `Layer#content_rect`, its
  position `C` the render origin) and the factor (`compute_scale_for_layer` → `Layer#render_scale`
  `f`: 1.0 for every owner but a fitted, PULLED like the rect - a fitted answers a carried property,
  so a reconciled layer and a fresh instance agree before the next layout). A content edge `e` lies at
  buffer coordinate `(e - C) * f` and at window coordinate `(C - owner.enclosing_scroll) + (e - C) * f`.
  The layer derives both: `Layer#size`, its extent in BUFFER and WINDOW pixels, is
  `content_rect.size * f`; `Layer#bounds` is `(C - owner.enclosing_scroll, size)`. So an ancestor's
  scroll moves the composite and leaves the buffer alone, and a repaint paints the content where it
  is laid out. Render sites read `content_rect`, composite sites `bounds`, readers of the layer's
  pixel extent `Layer#size` - never `content_rect.size`, which is unscaled. Enforced by
  `spec/rendering/layer_content_space_lint_spec.cr` (textual: no `viewport_bounds` in a
  `compute_bounds_for_layer`), `spec/rendering/scrolled_layer_space_spec.cr` and
  `spec/widgets/fitted_spec.cr`.
- **Below a scale, only `viewport_bounds` / `to_window` / `to_content` cross the boundary.** A parent
  that draws a child scaled declares it per child (`Widget#scale_for`, default 1.0 - a fitted), like
  the shift and the clip, and those three walks apply it (`Widget.scale_about` / `unscale_about`; at
  f == 0 every point maps to the origin, so no NaN reaches a handler). `enclosing_scroll` is only the
  ADDITIVE part of the crossing, and asserts it is never asked below a scale: the backstop behind a
  fitted's refusal of any layer owner inside it, whose `Layer#bounds` would ask and must fail loud,
  never composite silently in the wrong place. At most one factor on a chain: no layer owner inside a
  fitted (a fitted is one), so no fitted in a fitted. A factor change clears the fitted's layer and
  releases every surface of its subtree, so each widget re-captures over the cleared, parent-first
  buffer - never the flat fill a mere size change gives (a transparent child's parent showed through
  as a hole). Known limits, stated: popups and dropdowns opened from inside open at natural size; a
  DrawCircle outline stays 1px; text bearing offsets are computed at natural size.
- **A layer composites clipped by every scroller around it**: `owner.ancestor_clip`, the
  intersection of each ancestor's `Widget#clip_for(child)` - declared per child, like the shift (a
  ScrollView clips its content, not its scrollbars; a VirtualMatrix a cell to the layer painting
  it, not its chrome; a WindowPanel to its interior). All four sides, every depth; one rule for
  every composite (`LayerRenderer#composite_region`). The shift and clip walks stop after an
  overlay: a popup is placed and clipped in window space. Occlusion counts what a layer SHOWS; a
  layer showing nothing is skipped at its own turn in the render loop, after the flushes before
  it, so what a flush reveals is painted in that frame (`-Dverify_bounds`: `LayerSpaceError` if a
  later flush moves it). A hidden widget (`skip_render?`: a WindowPanel closed without an `on_closed`
  stays in the tree) shows nothing, nor do the layers under it - one source, the ancestry walk
  (`Widget#ancestry_bounds_valid?`), read by occlusion, the render loop, the composite and the capture:
  a hidden panel covered what was below it, and its ScrollView stayed on screen, while only its own
  layer was skipped.
- **A layer composites within the layer it is painted into** (`Layer.composite_order`): directly above it,
  below that layer's later siblings, at any depth - what covers a widget covers the layers inside it. The layer a
  widget is painted into is `Widget#painting_layer` (its own render_layer first). z orders only an owner's own
  layers; owners painted into one layer order by the rank that layer's owner declares, then boundaries by z,
  then tree order; boundaries are local; overlays come after the tree. Never order by a flat or inherited z: a
  scroll view's scrollbar once passed its grid's sticky header that way.
- **A click lands where it is drawn**: hit testing walks the composite order backwards
  (`Widget#children_in_hit_order`). The two agree because siblings do not overlap; a container whose children
  overlap would need an "owns a layer" tier in the key. A hit test asks its OWN children only, and each child's
  `hit_test` answers for its subtree - a ScrollView too, which asks its content at the point in content space
  (`ScrollView#hit_test`), so a grid as a view's direct content takes every press (MATRIX_LAWS) and a Fitted there
  hands the point through its scale, as anywhere. Nothing outside a widget is drawn (`Widget#clip_in`), so a
  child's overflow is nothing to hit. Enforced by `spec/input/press_lands_where_drawn_spec.cr` (every nesting).
- **A drop highlight shows what the user sees of its target.** Its bounds are `visible_bounds` (the part
  no scroll view, popup or panel clips away), and it composites directly after the last layer painting
  the target, so a panel, sticky band or popup in front covers it as it covers the target. Never give an
  overlay that stands for a widget a fixed z: z 1000 put it over every panel's content and every sticky band.
- **A drop lands where a click would.** `DragManager#find_drop_target` starts from the hit test
  and walks up to the first DropTarget that takes the payload, so z order, popups, scrollbars and
  click-through hold for a drop exactly as for a click. Never search the tree for drop targets on
  its own: a second walk kept "in step" is how a drop once passed through the panel in front.
- **Culling skips painting, never the state the next input reads.** The frame that lowers the input
  barrier applies, before the next input, the structural work of every widget that announced it -
  painted or not (`App#finish_frame`; a VirtualMatrix's rebuilt cells and its proxy editor). A
  covered grid used to keep an announced rebuild pending while the barrier came down, and the next
  keystroke found no cell editor. Both renderers end `render_frame` with the render-trigger stamp,
  then `finish_frame`, and do not idle when it applied work.
- **Anything a widget is HANDED is already in the widget's own space** — `App` converts once, at
  its four dispatch sites plus `preferred_cursor`, and `DragManager` at the two drop-target hooks
  (`on_drop`, `on_drag_over`), via `Widget#to_content`. So `point -
  absolute_bounds` is correct in a handler without anyone thinking about scrolling. Never convert
  again inside a widget (VirtualMatrix used to, and converted twice).
- **Painting uses BUFFER space and `scroll_offset` does NOT appear in it** — the buffer stores
  content, shifted by `buffer_origin`; the COMPOSITE applies `scroll_offset - buffer_origin`. One
  geometry owner per axis, `LayerRenderer#paint_span` (origin and device span of a content range,
  for every paint path: the damage walk and both passes of the cv oracle's fresh render, primitives and
  foreground); do not re-derive it (a foreground pass once did, and painted every decoration 100px off).
- Enforced by `spec/rendering/window_space_containment_spec.cr` (cursor-facing files must not
  touch `absolute_bounds`) and `spec/rendering/scroll_space_sweep_spec.cr` (the invariant across
  vertical / horizontal / both / unscrolled, for nine consumers).
- Why: LAYER_RENDERING_ARCHITECTURE.md § "Coordinate Systems".

## The wheel

- **A scroller takes what it can and passes the rest on.** `App#handle_mouse_wheel` hands the delta to
  the widget under the point and then up the ancestors that handle the wheel (`on_mouse_wheel`), each
  returning what it did NOT take, until nothing is left. Per axis: an axis a scroller moved on is
  taken whole - a partial move too (the rest is dropped, as in a browser) - and an axis it cannot move
  on (no overflow there, or already at its end) goes on. No latching: each event is judged on its
  own, so a fling that empties an inner list goes on to its container (SFML reports no gesture
  phases to latch by).
- **The leftover travels in the INPUT frame.** A handler applies shift to what it READS and swaps the
  leftover back, so the next handler swaps it once (a VirtualMatrix under shift reads only delta.y,
  as x, and hands on delta.x untouched).
- **A grid's chrome ScrollView takes nothing** (`hands_wheel_on?`): the wheel over a grid's
  scrollbar does what it does over the grid - one scroll, the grid's clamp.

## A reveal is a request; a scroll is the user's

A view's offset is a COMPOSITING input: no layout of the view reads it (its content is laid out at the origin, the
content layer composites the offset), and what shows is read - `ScrollView#scroll_offset`: the standing reveal
request served, the written offset otherwise, clamped where it is read to the range its laid-out content has now
(a view without one - not laid out yet, a grid's chrome view - shows what is written; the grid holds its range). A
layout moves the range or the target; what it moved shows once a frame (`pre_render_flush`: the content layer's
offset, the visibility), and a scroll write shows at once from there, laying nothing out. Serving a satisfied request
changes nothing; nothing re-applies an event's effect. So a user's scroll survives every later layout: an open
dropdown wheeled down stays there through an unrelated rebuild, a zoom, a theme switch or a resize (shown clamped to
the new range).

- **A reveal is filed by the event** that moves what must show (`ScrollView#reveal`: the dropdown's open, a
  keystroke's filter, Up / Down). A laid-out view shows it at once; otherwise its next frame does.
- **The focus a pointer gesture gives files no reveal** (`App#focus_on_press`, the Driver's act too; a grid taking
  the keyboard back from its clicked cell; TextInput's click): what is pressed is shown under the pointer, and a
  reveal could only move it away - before the press is delivered (a grid's border press once landed on the line
  before, its cell click's release jumped the view). Tab and a programmatic focus reveal; an act the click triggers
  files its own (a list's open, `PopupHost#mount_popup`). Enforced by `spec/input/press_lands_where_drawn_spec.cr`.
- **A keystroke reveals the keyboard point - once**, as a browser does: a key that moved or edited where the keyboard
  acts (its `Widget#keyboard_mark` - and that of the cell a focus scope hands the keys to, `Widget#keyboard_cell` -
  differs after the key: an edit, a caret or cursor move, a selection; not a copy, a submit, a modifier, a toggle
  Space) brings that point (`Widget#keyboard_point`: a field's caret, not the field; a grid's cursor cell) into view
  of every view above it, innermost first, by `scroll_to_visible` as Tab's focus does - a view that shows it keeps
  its offset. The point lies inside its holder (`keyboard_point`'s contract), so it is computed only for a view that
  does not show the holder whole (`Widget#scroll_into_view { point }`): a key typed where it shows costs what it did
  before keys revealed. It is served after the key's
  frame is laid out (`FocusManager#reveal_keyboard_point`, from `App#prepare_layout`), on the holder of then: a
  rebuild the key asked for, a line break that grows the field are served at the point's new place. No request
  stands, so what any view is scrolled to after it - the user's wheel, an inner view's scroll - stays until the next
  such keystroke; a pointer gesture after it in the same input batch (a press, a drag's move, the wheel:
  `App#drop_keyboard_reveal`) is the user's newer act, and the reveal is not served. Tab a focus scope takes (a
  grid's cursor round-robin) is such a keystroke. A grid's point is what of its cursor cell it paints
  (`painted_rect`: a pinned span's slice). A point that shows already moves nothing, and writes nothing but the drop
  of a standing request. The key's before/after compare is O(1) and allocates nothing (`KeyboardMark` holds the text
  by identity; the allocation is what the spec enforces). Enforced by `spec/input/keystroke_reveals_caret_spec.cr`.
- **Where a target is**, in a view's content (`bounds_relative_to_content`): its bounds walked up to the content,
  each level's paint shift taken off (an inner view shows it scrolled); the content itself sits at the content's
  origin. A reveal walk (`Widget#scroll_into_view`) stops at an overlay, as `to_window` does: a popup places itself
  in window space, and no view above it moves it.
- **It stands** while nothing scrolls: every read of the offset serves it, against the target's layout of now. With
  no user scroll since the request, a zoom, a theme switch or a resize keeps the target in view.
- **It ends** by a newer request (latest wins), by any scroll write - the wheel (also one that moves nothing at an
  end), a thumb press, an arrow or a track click, `scroll_offset=`, `scroll_to_visible` - and by its target leaving
  the content (let go at the serve, the view staying where it shows: `serve_reveal` writes what the request shows).
- **One writer**: every event's scroll goes through `take_scroll`, which drops the request; only the serve writes the
  offset otherwise (instrument_tripwires (l)). Nothing writes a range correction: the read clamps.
- **One reveal rule**, idempotent (`reveal_offset`, shared by the serve and `scroll_to_visible`): a target inside the
  viewport, no change; bigger than the viewport, its start edge - always, also when it covers the viewport (unlike
  CSS `scrollIntoView` 'nearest'); starting before the viewport, its start; ending past it, its end; then clamped.
- **A wheel on an axis the view does not scroll** is no scroll of it: the delta goes on whole and a request stands. A
  wheel on its own axis that moves nothing (at an end) is the user's scroll and drops it.
- Enforced by `spec/widgets/combo_box_reveal_spec.cr` (each gesture, then a rebuild / resize / zoom / theme switch;
  the guards of a standing request) and instrument_tripwires (l).

## A layer repaints damage (every layer)

Every layer repaints damage - it is the one render path (an ownerless layer too; none is viewport_cache, `render_layer`
asserts it). No widget holds a surface or a captured background; every surface is held by a live holder - a
registered layer, a renderer's window, the copy_within scratch - or released (the surface census,
`src/rendering/surface_census.cr`, pulls each holder's slot; armed around every spec example, `tools/parallel-spec.sh`
fails a run on a stray). The layers: window content, WindowPanels, popups and menus' dropdowns, the Window's MenuBar
and StatusBar, LayerBox, Fitted, the drag ghost, the drop highlight - a ScrollView's CONTENT layer (a combo dropdown's
list among them), every STICKY layer of a ScrollView (a VirtualMatrix's sticky bands) and its SCROLLBAR layer (the
view itself its one widget, paired by index - `ScrollView#damage_key`) - and a VirtualMatrix's CONTENT layer, with its
chrome ScrollView's content layer, which holds no widget (its passes only recenter an empty buffer; asserted under
`-Dverify_bounds` in `ScrollView#painted_scroll_for`), and its two OVERLAY layers (cursor, drag; each widget paired by
its role key, 5 and 6 - `VirtualMatrix#damage_key`). `LayerRenderer#render_damage`:

- **One record, one mode.** `Layer#damage_record` holds each painting widget (own primitives, or a foreground) that
  shows, parent-first, paired across passes by its place in the layer's tree (child indices: id-less siblings share
  a path_id): its span in layer pixels, the part of it its ancestors show, its primitives version, and its
  primitives and foreground by value. A pass damages where the record and the widgets now differ: a span that changed
  (both shown parts), a shown part that changed (only the parts the two do not share - the pixels both show are the
  same output on the same span; with an output change too, both shown parts), a widget that appeared (what it shows)
  or left (what it showed), an output
  that changed - judged by what it draws: other primitives or another foreground (draw_foreground is not cached, so
  no version follows it), the same instance and a rebuild's new one alike; a version is only a hint that skips the
  compare (an unmoved version on the same instance is trusted to mean equal primitives - a version that fails to
  move when it should is a stale-pixel bug, as ever; a moved one over equal primitives repaints nothing) -, a
  `CachePolicy::Never` widget (its part, on every pass that runs), and the strips a grow exposed. That is sound
  because a primitive's pixels are a function of its value and the backend: a backend-state change (a font, a
  texture swapped behind the same primitive) must drop the record (needs_clear, or a new backend). A pairing is only a pairing: an entry meeting no
  equal one damages its rect, so a mismatch costs a repaint, never a stale pixel. The WHOLE layer is damaged when
  the buffer is not what the record describes: no record, another surface, another background, or a requested
  clear (`LayerRenderer#record_trusted?`; `needs_clear` keeps its meaning). A widget's `mark_needs_render` names
  it to its layer but keeps no set: the pass diffs the record against every widget - and repaints only what draws
  differently; the forced repaint is `mark_needs_clear_and_render`. Guards: the cv whole-layer check
  on every pass, `spec/rendering/theme_switch_background_spec.cr` (after a theme switch + rebuild, a background-only pixel shows the new colour).
- **The record belongs to its buffer.** `Layer#backend=` drops it with the surface it described; a realloc that blits
  the old pixels into the new surface carries it over (`render_layer`). A rebuild, a size change and a covered turn
  only request a pass: the diff is the assessment (`mark_active_layers`, `prepare_layers`).
- **Painting.** The damage rects are made disjoint (two merged where their bounding rect is no larger than both, the
  rest cut free of each other; past `DAMAGE_RECTS_MAX` or half the layer, one bounding rect). Each is cleared
  (`RenderBackend#clear_region`: one clear scissored by the rect, never a layer clear) and repainted from the
  record, parent-first, each widget within the part it shows; the walk that built it skips foreign layers and
  `skip_render?`, and judges each widget's ABSOLUTE rect by `widget_paintable?` - one that cannot be painted is
  reported, its descendants judged in turn, and a run ends where a widget is paintable again (GRACEFUL_DEGRADATION).
  THE SIBLING NO-OVERLAP LAW is checked over every widget the walk visits: asserted on a layer's first pass (no
  record, `validate_sibling_bounds`), and under `-Dverify_bounds` warned on every re-layout (`warn_sibling_overlaps`;
  spec `sibling_overlap_guard_spec`). An overlap is a layout defect; this repaint itself draws one right
  (parent-first, siblings in order).
- **A scrolling content layer** (a ScrollView's, viewport_cache) repaints its BUFFER: viewport + 2 x cache_extent,
  holding content space from `buffer_origin` on. Its whole is the buffer; every span is `paint_span` less
  `buffer_origin` as whole pixels, subtracted AFTER paint_span (as the validator does - folded
  into the float origin it rounds differently); the walk's root clip is the buffer, and its carried-clip check is the
  only prune (`LayerRenderer#damage_buffer`, called once per pass, returns {whole, shift, record, strips}). A buffer the record does not describe gets a fresh origin and is whole damage. A
  viewport that left the buffer RECENTERS it: the origin's change MOVES the buffer's pixels (`RenderBackend#copy_within`,
  one `GpuWork.moves`), the record is translated with them (span and shown moved, shown cut to the buffer), and the
  strips the move uncovered are damage; a change of at least the buffer is whole damage. A realloc carries the record
  with the pixels, as on any damage layer.
- **A VirtualMatrix's content layer** is such a layer. Its cells come and go in no stable order, so a cell is paired
  with its entry of the pass before by what it stands for (`Widget#damage_key`): the {row, col} of its merged region's
  canonical top-left, high bit set (`@damage_keys`, by identity, written where the cell is created and dropped where it
  is detached; a widget without a key falls back to its index). A wheel
  step inside the buffer that creates no cell and moves no ink runs no pass; one that does - or recenters -
  repaints the cells that entered or left plus the recenter strips. A LINE RESIZE moves the pixels past the line (`Layer#mark_needs_resize_shift`, a
  `ResizeShift`): the pass's `damage_buffer` consumes the shift on every exit - on a trusted record with neither a reset
  nor a recenter this frame it moves the buffer past the line's old trailing edge by the delta (`copy_within`), the
  record's entries past it with it, and damages the line (one rect across the buffer, to the farther trailing edge)
  and the strip the move uncovered; otherwise it drops the shift and the diff repaints the moved cells. Pixels and
  record move together, so a mismatch costs a repaint, never a stale pixel. A new adapter instance (the reconcile's
  adapter swap) is whole damage. A moved widget clears no damage layer (`note_position_change`): the record knows
  where it was.
- **A sticky band** (a ScrollView's sticky row, column or corner layer - a VirtualMatrix's header bands) is no
  viewport_cache layer and has no scroll_offset of its own (never written; `Layer#scroll_offset=` asserts under
  `-Dverify_bounds` that its layer is viewport_cache, and the validator subtracts a scroll only there): its widgets
  hold the scroll in their bounds, placed by the grid's sticky pass (`sticky_cell_rect`, the one placement rule of a
  sticky cell, both axes computed: a merged span's pinned axis from its span, its scrolling axis by
  `StickyMath.compound_axis`). THE SLIDE: the record keeps the scroll its widgets were painted at (`DamageRecord#scroll`,
  the owner's `Widget#painted_scroll_for` - a grid's band answers its axis of `painted_scroll`: the row band x, the
  column band y, the corner and every other layer {0, 0}); a pass on a trusted record painted at another scroll moves
  the buffer by the difference of the two painted scrolls (whole pixels, as every span placed at them) over ONE rect,
  the band covered to whole pixels (a fractional band's partial far column moves and is cut alike), translates the
  record with it and damages the strips the move uncovered; the diff then finds what did more than ride the scroll
  (entered, left, resized, a clamped compound header). A slide of at least the band is whole damage. A band never
  recenters and has no resize move, so the two moves cannot stack (asserted). The grid pairs its band widgets
  (`ScrollView#damage_key` asks the grid of a `hands_wheel_on?` view): a cell by its canonical key, as on the content
  layer; a chrome widget (column ruler, row ruler, corner ruler, corner row strip, and on their own layers the cursor
  and drag overlays) by its ROLE, `(1 << 62) | role` (1 to 6), a namespace of its own. Each ruler reads only its own
  axis: the painted scroll per axis and the line sizes per axis
  are Sources on the grid (`ruler_scroll_x` / `_y`, written by the one scroll setter `write_scroll`; `row_dims_rev` /
  `col_dims_rev`, bumped by `invalidate_dimension_caches` for the axis whose lines changed), so a step or a resize
  re-derives exactly the rulers it moves; the viewport's extent is no Source and is marked where it changes. A layout of
  the grid (a rebuild's among them) is a render mark on the bands; a rebuild keeps the band layers (the chrome
  ScrollView pairs with its successor and its layers carry, record and all), so a rebuild with nothing changed
  repaints nothing there.
- **A VirtualMatrix's overlays are DERIVED.** The cursor and drag overlay layers each hold one widget
  (`CursorOverlayWidget` / `DragOverlayWidget`, `CachePolicy::Dynamic`, `render_layer` that layer), and its primitives
  node captures every input as a Source: the line Sources (`row_dims_rev` / `col_dims_rev`, read first, before any
  early return), where the cells stand (`placed_cells_rev`), the painted scroll (whole pixels: a sub-pixel step re-derives
  nothing), `cursor_rc`, the flash phase (`cursor_flash_on`), the drag state, the highlight delta,
  `Theme.current`, two POLLED inputs (whether the cursor cell draws its own editor caret, a digest of the change
  highlights as drawn - written at the head of `VirtualMatrix#pre_render_flush`, `poll_overlay_inputs`, behind
  equality gates; a changed poll makes the flush return true) and the host's signal counters. Nothing marks an
  overlay: a change re-derives it, the node's enqueue wakes the frame, the diff repaints the band it left and the one
  it drew. The public `mark_cursor_overlay_dirty` / `mark_drag_overlay_dirty` are only the host's signal that
  adapter state it draws changed (a bump of `cursor_signal_rev` / `decal_signal_rev`). A grown overlay re-lays its
  widget out tight to the new size, which touches its node. The cursor overlay's blend is pulled from the grid
  (`compute_blend_for_layer`: Additive for a delta >= 0, Subtractive below, the LIVE delta - a `Theme.set` flips it).
- **Primitives are local - unless their node captured a position read.** A widget's primitives depend on its local
  size and the Sources it reads - not on where it sits. So a POSITION-ONLY move on a damage layer marks the layer
  (`Widget#note_position_change` -> `propagate_to_layer`), never the widget's primitives node: the record repaints
  both places from the same primitives, and no version moves with value-equal output. Where output does read the
  position, the read is CAPTURED as a dependency is: `absolute_bounds` and `layer_clip`, read inside a node's compute
  (or inside a node it reads), mark that node `CacheNode#reads_position?`, re-captured by each recompute. A move
  re-derives the capturing nodes - the moved widget's, and those of its descendants on the same layer, which moved
  with it while their own bounds stayed (O(subtree), on a move only): `TextInput` (its `shown_width` reads
  `layer_clip` and `absolute_bounds`) is one, by what it reads, not by a declaration. THE LIMIT: a position read
  OUTSIDE a node compute is not captured - in `measure`, or kept in an ivar and drawn later - and such output is
  stale after a move; the validator, which compares a fresh `to_primitives` with what the pass painted, flags it.
  No value compare stands in for this: it would hide the producer, and an image changed under its key.
- **An owner flushes before its layer's gate.** `render_all_layers` runs an owner's `pre_render_flush` once per frame,
  at the turn of its FIRST layer and before that layer's gate - covered or not. ONE method: the flush checks its own
  state and returns false at once when nothing changed (an idle owner costs nothing: no adapter `start_frame`, no cell
  scan), and true when it ran work that may mark or move - the Bool the re-ask of covered layers reads. The flush's
  marks (a grid's held ink, deferred thumb scroll, sticky pass, fit; a panel's coalesced resize relayout) so reach the
  gate; no pass flushes. `Layer.order_version` is sampled before the
  flush and compared at the TAIL of every turn, whichever branch it took (pass, gate skip, hidden skip): a flush that
  created layers (layer-owning cells, a ScrollView a relayout adds) has the list re-collected before the next turn,
  the last turn's included. Work a LATER owner's flush queues for an owner that already flushed waits for the next
  frame (its marks wake it): an owner's flush moves only what comes after it.
- **The scroll-only gate.** A wheel step inside the buffer runs NO pass: the composite resamples the buffer at the live
  `scroll_offset - buffer_origin` (scroll_rev stays in `frame_aggregate_rev`, so the frame wakes; `assert_composite_fits!`
  is the backstop). `Layer#scroll_offset=` marks nothing, and a VirtualMatrix's scroll (`apply_scroll`) does not mark
  the matrix (it paints nothing; entering cells mark themselves) nor its overlays
  (they capture the scroll); the body gate
  (`Layer#viewport_body_stale?`, asked of
  every viewport_cache layer every frame, marked or not) is stale on a push signal, a size change, a moved
  scroll-free content version (content_rev less scroll_rev, against the stamp `clear_render_state` stores), or a
  viewport that no longer fits the buffer at its origin - which is how a thumb drag, an arrow or the wheel still
  recenters. A ScrollView's own render enqueue (its scrollbar chrome) goes to its scrollbar layer, never its content
  layer, nor - as a grid cell - the band or content layer it stands on (neither paints it: a layer owner stands on its
  own, `stands_on_foreign_layer?`). A layout still marks the content layer. A scroll does
  not mark the widgets entering the viewport (`ScrollView#update_visibility_on_scroll`): the buffer holds them. A
  scroll and a content change in one frame are a plain diff (the record is in buffer space), plus the recenter if the
  viewport no longer fits.
- **A scaled layer** (a Fitted's - the only one: a Fitted refuses every layer owner inside it) repaints
  damage in scaled pixels: spans through `paint_span`'s scaled edges, primitives and foregrounds through
  `scaled_primitives`. A viewport_cache layer has no scaled form and asserts it is unscaled (`render_layer`).
- **A child shows only inside its parent** on these layers. The rule is `Widget#clip_in(child, own)`, by default the
  parent's own window rect; the walk calls it with the rect it carries, and `clip_for` (hit testing's
  `visible_bounds`, the composite's `ancestor_clip`) and `layer_clip` read it too - `clip_for` passing the widget's
  WINDOW rect (`viewport_bounds`), as window space is its contract (a Fitted scales content space). ONE SEED:
  `layer_clip` is the clip the walk gives - it stops at the painting layer's TOP-LEVEL widget, seeded with what that
  widget's parent shows it within (found by its `render_layer`, set where a layer's top-level widgets are not its
  owner's descendants: a grid's band cells and rulers, whose parent is the grid); a band-cell caret inside a scrolled
  outer ScrollView is cut by its band, not by the outer view. Only the clips
  of ancestors BELOW the layer's owner apply in the buffer: the owner's clip for its layer and those above are the
  compositor's. An owner that paints itself on a layer of its own (Popup, MenuBar, StatusBar list themselves in their
  `layer.widgets`; a ScrollView paints its scrollbars on its scrollbar layer) is clipped by nothing there
  (`paints_on_own_layer?`, shared by the walk, the validator and `TextInput#shown_width`), and clips its children like
  any widget. A LayerBox nested in a
  ScrollView's content follows its own layer's rule: the owner decides, not where the layer sits. An exception
  overrides `clip_in`: a panel's menu bar spans the panel edge to edge (`WindowPanel::Content#clip_in`). A layer
  owner inside the panel (a ScrollView, a matrix) clips its own layer by its `clip_for`, as before, and the walk
  stops at it (a ScrollView makes its layer in every layout). Scroll content is cut the same way: inside a
  ScrollView a child shows only inside its parent, as on any damage layer. A text field scrolls
  its caret into the part it shows (`TextInput#shown_width`; read during its paint, which no clip change
  invalidates - a parent that resizes without relaying it out leaves the caret where it was until the next edit;
  and only a clip on its right is seen: one cut on its left scrolls against the field's full width).
  Overflow is cut, not hidden: `-Dverify_bounds` still reports it.
- **One walk, then the record.** A pass walks every widget of the layer once (`frame_damage_diff_visits`), carrying
  each window rect and clip down - no `absolute_bounds` chain per widget - and records each painting widget's span
  and the part it shows (span cut by the clips above it), parent-first, with the index of its last descendant. A
  container that paints nothing has no entry, but its clip is in its children's shown rects, so a container that
  shrinks or moves damages what its children no longer show. Painting reads the record, not the tree: one rect test
  per entry and damage rect, drawing only what meets it (`frame_damage_paint_visits`); a foreground after its
  descendants' entries. A hover costs no surface, blit or readback.
- **Validated by construction of the oracle.** Under `-Dcache_validation` every such layer is validated each pass;
  the fresh render paints each widget DIRECT into one fresh buffer, within its span cut by `Widget#layer_clip`,
  walked up the chain, not by the repaint's walk - independent in walk, primitives and clip; it shares production's
  primitive dispatcher and ClipMath. A scrolling content layer's body the gate SKIPS is still validated, read-only:
  the viewport whenever the composite samples it at another origin than it was last validated at, and on every
  skip each recorded widget's primitives against its fresh `to_primitives`, by value
  (`LayerRenderer#validate_skipped_body`). Specs: `panel_damage_repaint_spec`, `panel_content_change_spec`,
  `panel_damage_guards_spec`, `panel_damage_cv_spec`, `layer_damage_repaint_spec` (window content, StatusBar,
  MenuBar, LayerBox, the boundary), `popup_fitted_damage_spec` (popups, menus, Fitted at four scales, the validator
  on a scaled layer, drag and drop), `scroll_view_damage_spec`, `scroll_view_damage_inputs_spec`,
  `scroll_view_damage_guards_spec`, `scroll_view_damage_cv_spec` (ScrollView content), `copy_within_spec` (the move),
  `spec/widgets/virtual_matrix/matrix_damage{,_flush,_resize,_edges,_guards,_cv}_spec.cr` (a matrix's content layer:
  the switch, the gate, the pairing bound, the flush before the gate, the resize move, edges, wrong-skip guards, the
  validator's self-tests); `spec/widgets/virtual_matrix/band_damage{,_rulers,_scenarios,_widgets,_cv,_guards}_spec.cr`
  (the sticky bands: the switch, the source rule, the slide, the per-shape bound, keys, rulers, pinned spans, the seed,
  the validator).

## Input follows paint

- **A point belongs to a widget iff it lies in the widget's half-open rect** [left, right) x [top, bottom)
  (`Rect#contains_point`, which every hit test, the cursor walk, wheel routing and click-outside read). What that
  guarantees: an empty rect holds no point (a hidden 0x0 tab page is never clicked), and an edge two siblings share
  belongs to exactly one, the right/lower one, whose pixels start there. At whole-pixel edges this is the paint's own
  coverage (a pixel is painted iff its centre lies inside); at a fractional edge (Fitted's scaled rects, half-grid
  placements) the two differ by under half a pixel - by design, not a violation.
- **Points only.** `Rect#intersects` and `#contains?` stay closed: a damage rect that only touches a widget repaints
  it, which costs a repaint, never a stale pixel.
- **The resize handle is the 8 columns (rows) inside each edge** (`WindowPanel#get_resize_edge`, `RESIZE_HANDLE_SIZE`),
  the same width on every side: [x, x+8) and [x+w-8, x+w) - at whole-pixel edges the columns x .. x+7 and
  x+w-8 .. x+w-1. Spec: `spec/ui/input_follows_paint_spec.cr`.
- **The hover follows the pointer and what lies under it.** Outside a gesture the hovered widget (and what the app's
  hover callback reads under the pointer, a grid's cell) is a function of the pointer - the App's
  `@last_mouse_position`, which a move outside a gesture and the wheel report (the wheel reports its point as a move
  does) - and of the hit geometry. A move derives it at once (`App#update_hover`). A frame derives it once, before it
  paints, in `App#prepare_layout` after the drag's own follow (`App#follow_pointer_hover`), whenever what lies under the
  resting pointer may have changed since the last derivation: the root laid out, the front panel changed, a widget laid
  out again in place (`Widget.relayout_version` - also a layout that only places: a panel moved by app code, a popup
  opened or closed), a scroll that a hit test reads moved (`Widget.scroll_version`, bumped where that scroll is written
  and not by an equal write: a ScrollView's offset as it reads it - its content's hit test and paint shift read it -
  in `ScrollView#show_scroll`, when the view has a content; a grid's painted scroll - `point_to_cell` reads it - in
  `VirtualMatrix#show_scroll`), or the pointer reported elsewhere. A layer's composited offset is no input: a
  ScrollView's serve after a layout (`show_layout`) echoes the offset the layout moved, which `relayout_version`
  counted. What moves after the frame's derivation is owed - in the code that is a grid's scroll served late, in
  `pre_render_flush` or `finish_frame`'s input flush (a write to its chrome view: its scrollbar's thumb, track or
  arrows): `App#finish_frame` asks for one more frame, which derives on the scroll it paints, and the app then idles.
  No widget declares anything and no renderer re-detects: the one rule is in `prepare_layout`. The versions are
  process-wide: another App's layout or scroll costs an App a derivation with nothing changed (parked in the backlog).
- **While a button is held nothing derives the hover**: the pressed widget owns the pointer. A derivation that fell due
  during the hold is owed and runs once at the first frame after the gesture's end - the release, also in place with no
  move, or `App#end_gesture` (the window lost the focus: that event asks the loop for the frame) - on the tree that
  lives then. Accepted consequences: after a press that rebuilds the tree, the rebuilt widget under the pointer has no
  hover until the release; a view scrolled under a held button (a thumb drag, the keyboard) and a wheel step with a
  button held run no hover callback until the release. A move with a button held reports no pointer, so after a drag
  the owed derivation runs at the pointer last reported (the release point does not count yet). Specs:
  `spec/input/hover_follows_pointer_spec.cr`, `spec/input/hover_held_button_spec.cr`, and through a real wheel event in
  `WindowRenderer#tick`, `spec/rendering/window_renderer_hover_spec.cr`.

## The rules the repaint rests on

Each stated above, with where it is asserted:

- **Record trust** - a record is diffed only against the buffer it describes (same surface, same background, no
  requested clear: `LayerRenderer#record_trusted?`), else the whole layer is damage. The cv whole-layer check on
  every pass (`-Dcache_validation`, `tools/cv-coherency.sh`); `theme_switch_background_spec`.
- **Clip, one seed** - a child never shows outside its parent (`Widget#clip_in`, walked up by `Widget#layer_clip`);
  the walk seeds once, at the layer's top-level widget (`LayerRenderer#record_damage_entries`). The cv oracle's
  independent clip (`oracle_clip`); `layer_damage_repaint_spec` ("shows nothing of an overflowing child outside its
  parent ...").
- **Primitives are local, or their position reads are captured** (`CacheNode#reads_position?`,
  `Widget#note_position_change`). `band_damage_widgets_spec` (the "moved position-only" TextInput examples) and cv.
- **A `CachePolicy::Never` widget repaints its part on every pass** (`damage_between`). `panel_damage_repaint_spec`
  ("repaints a Never widget on a pass, over its own span only").
- **Every chain ends** - no link closes a cycle, listed or not (a Window's overlays, a closed Menu's items, a
  matrix's chrome are linked with no list membership): `adopt` and `link_unlisted` refuse a child that is the widget
  itself, one of its ancestors, or one whose next act link after the add (the adopter; a popup child keeps its anchor)
  acts within it (`Widget#refuse_cycle`), so the parent walks
  (`each_ancestor`, `layer_clip`, `mark_needs_layout`, `path_id`) reach the root. The act chain (a popup's next link
  is its anchor) ends too: `Popup#anchor=` refuses an anchor inside the popup, and clearing the anchor while the popup's parent acts within it
  (the parent would become its next link), so `acts?`, `within?` and
  `Window#follow_anchors` reach the top. `add_child_cycle_spec`.
- **(siblings) No overlap** - sibling widgets must not overlap (`validate_sibling_bounds` on a layer's first pass;
  `warn_sibling_overlaps` under `-Dverify_bounds` on every re-layout). `sibling_overlap_guard_spec`.

## Buffers and caches

- **The layer background is a PULLED input to the gate, compared by value.** `Layer#background_color` asks its owner
  live (`compute_background_for_layer`: a matrix's content, a ScrollView's sticky bands, a panel, a popup follow the
  theme) and is read outside any capture, so a `Theme.set` - or a plain setter - marks nothing. Every pixel no widget
  paints (the gaps between cells, a gutter, a popup's padding) shows it. ONE predicate, `Layer#background_stale?`: the
  layer's record holds the background its pixels were painted on, and it differs from the pulled one (no record:
  false). It is the first term of `Layer#needs_render?` (so of `viewport_body_stale?` too); the pass finds it through
  `record_trusted?` and repaints the whole layer. The trigger sees it through a monotone per-layer `@background_rev` in `content_rev`,
  bumped when the colour differs from the last one seen (a colour hash in the sum would not be monotone);
  `content_rev` asserts under `-Dverify_bounds` that no node is capturing. Guard:
  `spec/rendering/theme_recolor_cached_cell_spec.cr` (whole regions after a bare swap, on the cv list).
- **The layer blend is PULLED from its owner too** (`Layer#blend_mode` asks `compute_blend_for_layer`, nil = the value
  set on the layer): a grid's cursor overlay is Additive for a highlight delta >= 0 and Subtractive below, following
  the live delta, so a `Theme.set` flips it without a rebuild.
- **`buffer_origin` has ONE production writer**, `Layer#recenter_origin!`; it is whole by
  construction and every reader may assume that. It is `Vec2.zero` off the viewport_cache path.
- **A viewport_cache layer is never scaled** (asserted at `render_layer`'s entry): its origin,
  recenter and sampling have no scaled form. Only reachable if a fitted's refusal failed.
- **A viewport_cache layer's buffer is viewport + 2x cache_extent.** A grow that still fits keeps
  its backend; only a viewport too big for the buffer needs a new one.
- **A parent that repaints takes its children with it**, on every layer. All widgets of a layer paint into its one
  buffer, so a widget that paints over its span replaces what its children had there. The repaint holds this by
  construction: in every damage rect it paints each recorded widget meeting the rect, parent-first, so a child is
  painted after its parent wherever both meet the rect (counted as `LayerRenderer::Counters.cv_repaint_exposures` under
  `-Dcache_validation`). A culled widget paints nothing and passes nothing on.
  - Premise: siblings do not overlap, so ancestors are the only widgets whose paint covers a widget (checked on a
    layer's first pass, and under `-Dverify_bounds` on every re-layout).
  - Guard: `spec/rendering/repaint_under_parent_cv_spec.cr` under `-Dcache_validation`.
- What invalidates what: LAYER_RENDERING_ARCHITECTURE.md § "Cache-Coherency Contract".

## Pixels

- **`PixelSnap` owns every float-to-device-pixel conversion.** `origin` = floor and
  DIFFERENCE-FIRST, `span = origin(start+len) - origin(start)`, `cover` = ceil for culling and
  clip extents. Sizes, vector fills and content-space values stay raw BY POLICY. Ad-hoc
  `.round/.to_i/.floor/.ceil` on coordinates fails `spec/rendering/pixel_snap_lint_spec.cr`, whose
  file table a new render-path file must join.
- **The window draws no tie.** On the window a pixel centre exactly on an edge is decided by the GL
  implementation (drivers disagree, and the web canvas takes `PixelSnap.fill_edge`), so crymbleui draws no
  edge through a pixel centre there: a composite lands on whole pixels (`composite_region`), and a chrome
  border frames its layer's composite frame (`LayerRenderer#chrome_border_of`), so border and layer coincide
  by construction. An app's overlay primitives are drawn as handed: the app places their edges on whole
  pixels. Asserted: `spec/rendering/window_direct_edges_spec.cr`; the conformance draws the window off ties.
- **A predictor of a draw compares, exactly, the inputs the draw consumes** - never a re-derivation of the
  draw's output rounding, which drifts from the draw it copies (a repaint skip judged "same pixel" by
  `Float#round`, ties to even, where the draw snaps ties up: `PrimitiveBuilder#ink_moves_under?`). What it
  compares against is what was DRAWN: a caller that places without drawing runs in `PrimitiveBuilder.not_drawing`,
  and every draw - whatever the cache policy - starts from no remembered ink (`Widget#begin_draw`), so a widget whose
  last draw placed no held ink answers "nothing moves" with no declaration.
- **A scaled layer snaps EDGES.** `paint_span` keeps two formulas on purpose: unscaled it delegates
  to the contract-pinned `round_to_layer_pixels` / `device_pixel_span` (bit-identical); scaled it
  floors both scaled edges, so siblings sharing an edge share its pixel (the start + length form
  leaves a background column at a fractional factor). A covering fill (`FillRect#covers`, set by
  `fill_background`) becomes the device span itself (`DrawPrimitive.scaled_primitives`), covering by
  construction, and `-Ddebug_fill_coverage` checks covering fills and hand-written fills from the widget
  origin on every paint path. A text scaled
  below one pixel is dropped (`DrawText#scaled`).
- **A scaled text is drawn at the largest whole size at which it lies strictly within the slot layout gave it,
  times the scale, except where the font is linear around the rounded size** (`DrawText#scaled`, the one place a
  scaled size is decided). Layout measured the text at its base size; a font's advances are not linear in the
  size, so at round(size * f) it can be wider than that slot times f (the embedded Cousine: 4-5 % wider at 28 to
  168 px) and run out of its box - the layer clips each text to its own span, so what runs past is cut. The
  bound is the slot times f, width (widest line) and height (line spacing times lines: what layout reserved,
  and the one vertical extent a font gives for every text - it reports no ink height), for every candidate.
  round(size * f) alone may also be taken where the font is linear between two different sizes around it: its
  extent there IS the linear prediction, the slot times round(size * f) / size, and so is its extent at a second
  size that is neither round(size * f) nor the base size (one below; one above where that is below 1 or is the base
  size) - one size alone is no evidence: at round(size * f) == size it compares the slot with itself (every font
  was drawn at the base size for f in [1 - 0.5 / size, 1) and ran past), and at a multiple of the base size a
  per-size rounding can land on the prediction. The second size is measured only where round(size * f) does not
  fit and matches the prediction. A linear font (the headless one) keeps round(size * f) and its primitive is bit
  for bit what it was; no lower size gets that allowance. An empty text has no ink: it keeps its size and asks the
  font nothing. The search measures round(size * f), then the estimate round(size * f) times (slot * f / its
  extent) rounded down, then steps up while the next size fits and down while it does not - the largest fitting
  size for a font whose extent grows with the size; with the test font whose advances round per size, at most 6
  measurements over a sweep to f = 100 (other growing fonts took up to 8 in the gate's sweeps; the slot's
  included, which a repaint finds in `Widget.measure_text`'s memo, and the linear check's second size), 4 or fewer
  at 80 % of the factors or more (pinned). For any other font the search still ends (at most `whole` steps) at a
  size that fits or at none. Where no whole size fits - not even 1 px - the text is not drawn, as below one pixel
  (decided 2026-12-08: at 1 px it ran past its slot and was cut at its span's edge); a text that fits at no size
  takes at most round(size * f) + 2 measurements. The linear exception still holds there, so the linear font is drawn
  exactly where it always was (size * f >= 1; pinned over the smallest factors). At a base size of 2 or less a
  rounding font can be exactly linear at sizes 1 and 2 and is then taken as linear: no more than the linear font's
  half size step. Its ink
  sits at the slot's origin times f (the offsets draw_text subtracted at the base size swapped for the drawn
  size's), not centred: a label drawn a size smaller has the shortfall on its right (pinned for a button), and
  centring would move a left-aligned text off its slot's left edge. Each repaint asks the font for the two
  offsets, uncached (no memo holds offsets); unscaled text never comes here (`scaled_primitives` returns at
  factor 1). Layout does not change: neighbouring texts may be drawn a size step apart, and a text input's
  caret, selection and click-to-column inside a fitted still follow the base-size metrics (backlog). Pinned by
  `spec/widgets/fitted_text_size_spec.cr` and `spec/tutorials/tutorial_30_spec.cr`, under fonts whose advances
  or line spacing round per size (`spec/support/scaled_text_fonts.cr`).
- **Clipping**: the layer pushes its own clip; a widget that needs one pushes and pops within its
  own paint. Never leave a clip on the backend across widgets.

## Layout laws that reach the render path

- **An unbounded constraint must survive the trip down.** Unbounded is `Float64::INFINITY` only.
  Derive a child constraint with `{x - padding * 2, 0.0}.max`, never `.clamp(0.0, Float64::MAX)`:
  `INFINITY.clamp(0, MAX)` is MAX, a FINITE number, which defeats every `finite?` guard below it — a
  nested scroller then took all 1.79e308 of it and its parent rendered nothing. A resize floor is
  `{x, min}.max`. Float64::MAX is also a number the layout grid cannot hold (below): a widget handed it
  as a bound is skipped and reported. Regression: `spec/layout/unbounded_constraint_spec.cr`; lint (i)
  in `spec/layout/fixed_layout_spec.cr` fails on any `Float64::MAX` in src outside its reviewed
  min/max-search sentinels (`sticky_math.cr`).
- **An unbounded constraint never comes back as a size.** A widget whose measure falls back on
  `constraints.max_*` must not hand back INFINITY on an unbounded axis (a stack's main axis): an `Image`
  with one dimension is square there, a `LayerBox` without a size wraps its content. The few measures
  that could still return a max (TabEdge, SplitView's divider, the drag ghost) are only ever laid out
  tight. Regression: `spec/widgets/image_aspect_spec.cr`, `spec/widgets/layer_box_content_spec.cr`.
- **A self-positioning child is laid out ONCE, in the area it is offered, and places itself there.** Window
  lays every layered child (WindowPanel, LayerBox, Popup) out through `Widget#layout_layered(area)`: loose in its
  panel area (between the bars), at the area's origin - a WindowPanel SETTLES there in its own layout (its measure
  plans its size: its floor, the width settle, the height floor or the maximized fill; its layout places it in the
  area and writes the settled geometry back); the child resolves its
  size AND its place (a panel: its settle; an aligned LayerBox: its natural size
  within the area less its margin, then its corner - on an unbounded axis its start; a Popup: its own size,
  not limited by the area, at its target clamped into its parent's drawn rect, or without a target at the
  area's origin) and lays its content out at that geometry. Nothing fits it afterwards - a fit after layout laid the content out twice and needed a re-layout mark every pass.
  A layer owner never takes the skip path (`LayerOwner#can_skip_layout?`), so the place is derived again on
  every window pass; its content, offered the same constraints, skips. Regression: `spec/widgets/layered_child_layout_spec.cr` (exact layout counts),
  `spec/widgets/window_panel_window_fit_spec.cr`, `spec/widgets/layer_box_alignment_spec.cr`.
- **`measure(c)` is exactly the size the widget is laid out at under `c`.** A caller that wants the NATURAL size
  asks with the axis unbounded (INFINITY); one that wants the laid-out size passes the real constraint. A child
  measured at c is laid out at c, or at tight(measure(c)) - which the contract makes the same - never at another
  box, its cross bound included. A stack (HStack, VStack, DecoratedContainer: ONE `FlexLayout`,
  `src/layout/flex.cr`) plans measure and layout by one `flex_plan` and re-plans at whatever bound its parent lays
  it out at (measure(tight(measure(c))) == measure(c)); its measure keeps its last two plans under its layout
  revision and the zoom and font epochs (the layout takes its plan from them), so nested Expanded children cost a constant
  number of plans per level
  (`spec/layout/flex_measure_depth_spec.cr`). Along the main axis a fixed child is
  measured and laid out unbounded (its natural extent), at most the inner cross bound across; an Expanded child
  gets its share (`Fixed::Split` by flex) of the rest - the main extent less the padding, the fixed naturals and
  the spacing - TIGHT, so a child whose height follows its width (a flow) is as tall measured as laid out, and a
  stack holding one fills a bounded main axis. On an UNBOUNDED main axis the rest is max_i ceil(n_i x T / f_i)
  over the Expanded children (natural n_i, flex f_i, flex sum T; Flutter's RenderFlex rule, exact on the grid by
  `Fixed#scale_ceil`): each gets at least its natural size, and is measured twice (natural, share). A min extent
  above the natural one goes to the Expanded children too. `Expanded` refuses `flex <= 0` and a second child; its
  own size: fill_area fills a bounded axis, a tight axis takes the bound, else its child's size - measured at c
  (fit :tight; laid out at tight(its size)) or at c loosened (fit :loose; laid out at c loosened), the box
  layout gives it. An empty stack is its padding, constrained. Across, a column keeps every child at its start
  edge; a row centres every child, Expanded ones too, in the band of its tallest child, `pad + (band - h) // 2`
  (the one owner: `FlexLayout.center_offsets`, which each FlowLayout row calls too); the band is the tallest child,
  not the row's cross extent, so a row stretched taller keeps its band at the top. A min_intrinsic query composes the
  same way - an Expanded child's floor at its share - and never faults (`Fixed.query_bound`: no bound for
  INFINITY, MAX, NaN, 1e300). The same contract outside the stacks: Tabs resolves its width first, then measures
  its strip tight at that width within its own height bound, as it lays it out, and its page in the page box it
  lays it out in (2 BORDER narrower, the border below); TreeNode walks ONE height budget for measure and layout
  (each child at the height the header and the children above it leave); Popup stacks its children at the width it
  lays them out at (the explicit width less the padding, else the widest natural) and at their full height (no
  cap); the combo list is measured at its ScrollView's content width (the scrollbar reserved), its natural width
  includes the scrollbar; Separator and ComboBoxItem take a bounded width whole (a Separator is 0 wide unbounded;
  a ComboBoxItem's natural width is its label and padding, past the check gutter on a checkable row);
  RecursiveGrid measures its row heights with each cell at the width it lays it out at (its scaled span) and lays
  out by the plan its measure kept (measure is side-effect-free); each of its two passes (natural widths - a query,
  `natural_width`; row heights at a width) is kept under its layout revision and the zoom (an answer below it that
  moved bumps the revision), so a nested grid asked again - by its parent's other pass, by its own layout - answers from it,
  and a layout measures each cell twice however deep the grids nest
  (`spec/layout/recursive_grid_measure_count_spec.cr`). The relaxation skip (`Widget#can_skip_layout?`: a
  laid-out size that fits the new constraints and did not fill the old bound is kept) is sound only while this law
  holds. Regression:
  `spec/layout/flex_measure_spec.cr` (real clicks, exact measure counts), `spec/layout/fixed_layout_spec.cr`
  (`scale_ceil`, `query_bound`, the refusal), `spec/layout/row_rule_spec.cr` (the row rule, a flow's rows).
- **THE LAYOUT GRID: bounds set through `Widget#layout` lie on the 1/256 px grid.** The library's own
  layout sums (the slice: `src/core/fixed.cr`; `src/layout/{flex,vstack,hstack,flow,decorated_container}.cr`;
  `src/widgets/{scroll_view,combo_box_popup}.cr`) compute in `Fixed`, exactly, so measure and layout
  agree, a sum subtracted back is exact, and flex parts tile their parent (`Fixed::Split`). A foreign
  float gets one checked half-up conversion. `Widget#layout` snaps the incoming position at ENTRY (so
  the skip path compares snapped with snapped - no churn under an off-grid parent) and, after
  `perform_layout`, the position again and the extent each on its own (x/w: snapping the far edge made
  the width depend on x). The public types are unchanged; their values are quantised (20.3 reads
  20.30078125). Enforced by (h) in `spec/layout/fixed_layout_spec.cr` over three real trees at 100 % and
  125 %, at the end of each layout and at frame end.
  - **Covered:** bounds set through `Widget#layout`, AND the library's writers outside layout, which
    snap what they write (R2): `PopupPlacement` (every popup's place); WindowPanel's constructor, `x=`/`y=`/
    `width=`/`height=`, drag, resize (by edges), maximize, restore and its layout's settle and place, all
    through its one `set_geometry`; the drag ghost's position.
  - **Not covered:** the raw `Widget#bounds=` property; the drag ghost's size, the drop highlight and
    `shift_bounds`; bounds writers in consumer code that do not follow R2; `absolute_bounds` under a
    fractional scroll offset; fitted (scale) space.
  - **Residual:** under a parent OUTSIDE the slice that places its children by float sums,
    `r(x) + r(w)` can exceed `r(x + w)` by one grid unit, so siblings can overlap by at most 1/256 px.
    In the real trees of the suites that is one pair (MenuBar's Menus), sharing 0 device pixels under
    all three span conventions. It CAN share one: a placer that puts children at half-grid fractions
    on purpose (the adversarial parent in spec/layout/fixed_layout_spec.cr) makes blitted siblings share
    a pixel column in about half its events. The sibling tripwire's 0.01 px tolerance accepts it, and
    the `-Dverify_bounds` recorder (`Testing::SiblingOverlapRecorder`) counts it in grid units and device
    pixels. It goes when those placers join the grid.
  - **A value the grid cannot hold** (NaN, ±INFINITY as an extent, Float64::MAX or beyond
    MAX_PAINT_COORD): never raised mid-layout. A child extent counts as zero for its parent
    (`Fixed.extent`) and the child's own bounds are skipped and reported; a widget whose OWN input
    cannot be converted (`BoxConstraints#input_fault`) faults (`Widget#fault_layout!`: zero size,
    `layout_fault`), and the unpaintable gates skip it and report it once with its path and
    `Fixed::REMEDY` (GRACEFUL_DEGRADATION.md).
  - **Rules for code outside the slice** (widget authors need not use Fixed):
    (R1) compare a float measurement against laid-out bounds ON THE GRID - `Layout.on_grid` on both
    sides (library internals spell it `Fixed.snap_f`, the same function): `clipped_text_bands`,
    `Widget#can_skip_layout?`, Fitted's child placement;
    (R2) a bounds writer outside layout writes `Layout.on_grid(v)` - expected of consumers too; one that
    does not is merely outside the law, and pays churn under layout;
    (R3) unbounded is `Float64::INFINITY` only; derive child constraints with `{x, 0.0}.max`.
  - **Double rounding** (LAYER_RENDERING_ARCHITECTURE.md, the role table's first row): grid-snapped,
    then PixelSnap'd per role - a value within 1/512 px of a device rounding point can move by 1 px.
    No new blur.
  - **A ScrollView scrolls when the ROUNDED content exceeds the ROUNDED viewport** - one grid unit
    of real overflow still scrolls; an exact fit that differs by float noise does not. At a half-grid
    straddle a nanometre of overflow can cross a rounding point and scroll (pinned by (k)).

## A layout input change

- **The input is what `measure` reads; every `perform_layout` takes its size from `measure`.** A `reactive_property`
  getter called while a size query runs (`measure`, `min_intrinsic_*`, `natural_width` - final templates over the
  `perform_*` hooks) registers the widget answering as that Source's layout reader; a changed write tells it
  (`Widget#layout_input_changed`). A container's `perform_layout` takes its size from `measure(constraints)` and its
  children's boxes from the plan that SAME measure computed and kept (`KeptPlans`: a memo keyed by everything it
  reads - the constraints, the widget's layout revision, the zoom and font epochs - `Widget.measure_epoch`, the one
  epoch every held answer is stamped with too), so what its plan reads is read in measure,
  also when no parent asks its measure (Window's single content child, a layered child). Nothing is named per field
  or per container, and no setter marks a layout: what a plan reads is a reactive field (a grid's handed
  `parent_sizes`, a LayerBox's alignment); sizes written in place by many paths are read through a Source their writers move when the sizes are the ones
  to lay out by (a VirtualMatrix's committed line sizes: a setter, a flush, a resize release - and every move of a
  resize drag on a grid whose measure reads them, which follows the pointer), a layout input like any field - but a query reads what
  its answer stands on, not a coarser revision: a VirtualMatrix's floor reads its line counts (`rows` / `cols`,
  Sources of their value), so a reload that keeps them tells no layout (its flush lays the matrix out in place when
  the lines it brought moved what the layout derives from them).
  Regression: `spec/layout/layout_input_containers_spec.cr`, `spec/widgets/virtual_matrix/reload_layout_spec.cr`,
  `spec/widgets/virtual_matrix/reload_geometry_spec.cr`.
- **Placement is what `perform_layout` reads.** A reactive read while a widget's `perform_layout` runs (outside the
  measure it calls) registers it as that Source's PLACEMENT reader: a panel's geometry, a LayerBox's x/y. A changed write re-lays out that widget alone at its last constraints - its kept plans stand (no revision
  moves), no answer is asked again, nothing above it is marked, no layer is marked (a tell wakes the frame through
  `LayoutContext.tells` in `Layer.frame_aggregate_rev`): one self re-layout, once a frame however many writes came. A
  gesture writes plainly - a panel's drag, resize and maximize write its geometry, and the panel lays itself out
  once a frame: a move at the same size takes its children's skip path and moves its layer's composite
  (`WindowPanel#note_position_change`), a resize lays its content out at the new size. A write its own
  perform_layout makes - to what its measure read or to what it places by - tells it as any write does (a panel
  writing back the geometry it settled, which it keeps: the flush lays it out once more, at what it wrote, and the
  settle answers the same); no writer is exempt.
  A perform_layout that writes another widget's field is more than its size, as one laying another widget out is
  (`Widget.note_layout_write`). A scroll
  offset is a compositing input, read by no size query: a ScrollView lays its content out at the origin and shows its
  offset once a frame (a layout that places itself in window space - a popup dropped from its anchor, through the
  anchor's `viewport_bounds` - reads an enclosing view's offset as a placement input, derived like any read); a
  VirtualMatrix lays its cells out at the scroll its viewport shows (served state), so its
  scroll - its chrome view's offset, one Source - lays nothing out. Regression:
  `spec/widgets/scroll_view_compositing_input_spec.cr`. A skipped layout
  moves a widget by what its given position moved, so a widget that places itself (a panel in its area, its
  content below the title bar) keeps its place in what it is given. Regression:
  `spec/layout/relayout_boundary_spec.cr` ("placement").
- **A held answer is the memo.** An answer held at the widget's current layout revision and zoom and font epochs
  answers the same question again without computing it (`Widget#answer_query`, the stamp `answer_stamp`): every
  input of a measure is reactive or moves the revision - the premise KeptPlans rests on - so it cannot have moved. A
  question asked outside any computation (an app's own `measure`) first lets the unflushed writes reach their askers
  (`Widget.reach_askers`: the flush's re-ask phase, their layouts left for the flush), so the revisions it keys on
  have moved.
  Enforced by lint over the sources (`spec/layout/measure_inputs_lint_spec.cr`: a field a size query reads is read
  through a reactive getter, or is constant, the query's own memo, or listed with the structural write that marks
  its readers).
  The answer a new asker takes shares the held one's token, so what its computation asked backs both. So a re-plan,
  a re-ask after a rejoin, a widget's own layout measuring what its parent just asked cost no measure, and a
  panel's resize frames ask its content's floor without walking it.
- **The answers are held by who asked, with what they back.** Each query's answer is kept on the asked widget with
  its asker (the widget computing then - a parent, a panel asking its content's floor, a grid asking its
  grandchildren, a popup its items) and the token of what it backs: the asker's kept plan slot, its held
  answer, its layout or a panel's settle. One that backs nothing kept is dropped unasked; one that does is asked
  again, however long ago (a stack's kept natural of an Expanded on an unbounded axis). A new answer takes the place
  of one that backs nothing (deep: `backs?`; a plan or an answer being computed backs what it asked already -
  `Widget.computing_under`): a new answer is held only when none is free, answers that came to back nothing go at
  the next re-ask or are renewed by the next answer - no cap, no overflow.
- **The flush: re-ask up the askers, then lay out once from the top.** A told widget needs layout (no skip passes
  it), its revision moves (its kept plans miss), its layer is marked (the frame runs) - nothing above it is marked.
  At the end of every outermost layout (`App#prepare_layout`'s root layout too, or its flush alone), the told widgets re-ask
  their held questions, deepest first; an asker whose answer moved is marked (`mark_own_layout`) and asks its own.
  Then the marked widgets settle shallowest first, each at the constraints and the place it was last laid out at,
  as the one who laid it out (a panel: settled in its area again) - those below are laid out by it. A widget whose
  last layout laid out nobody and whose size there did not move is not laid out: its layout is its size. A size
  that moved tells who laid it out, when that call uses its size (`parent_uses_size`, below); a caller outside any
  computation walks. So a same-size label write lays out nothing above the label, and a longer one
  re-lays out up to the first asker whose answer stayed. Regression: `spec/layout/relayout_boundary_spec.cr`.
- **Who laid it out uses its size, unless the call says not (per call, Flutter's parentUsesSize).** `layout(c, at,
  parent_uses_size: false)` - Window's layered children (`Widget#layout_layered`) and overlays, each placing itself in
  what it is given: a size that moved there re-lays out nothing above it. No type is named.
- **Invariants changed.** A NeedsLayout widget may sit below clean ancestors (the flush reaches it); a widget out of
  its tree keeps its registrations and its held answers, and what it asked others (`answers_live?`: only a
  dead widget lets them go; a Source lets go of a reader out of its tree at its next registration -
  `layout_reader_gone?`, telling it, so a Source read by generations of rebuilt widgets pins none of them) - a write while it is out (or a Source letting go of it, or an answer it holds
  moving) tells it, and its rejoin hands it to the flush; told of nothing, its rejoin keeps its kept plans and its
  layout. Regression: `spec/layout/held_answer_liveness_spec.cr`. A
  widget that answered outside any laid-out tree (an adapter's throwaway cell) registers nothing, and joining one moves
  its revision, so it is measured - registered - again. A
  hidden widget (zero_bounds!: no constraints) told of a write is left for whoever shows it - no walk; its held
  answers stand (a kept plan of its parent may still stand on them). A flush that does not settle is a broken
  invariant (`Widget.flush_pending_layouts` asserts), as is a layout without the plan its measure kept
  (`KeptPlans#for_layout` asserts). The layout record keeps who laid a widget out and who asked it (`@layout_asker`,
  each held answer's asker): a widget kept out of every tree after its asker died keeps that asker's dead chain
  reachable - one chain per kept-out widget, until it is laid out again (its record then names the new askers) or
  disposed (a dead widget lets its record go). Bounded, never a correctness issue (a dead asker is never asked);
  no weak handle (an allocation per asking widget on every layout). Regression:
  `spec/layout/held_answer_retention_spec.cr`. A memo inside a container that outlives its
  kept plans (RecursiveGrid's natural widths and row heights) is itself what its cells' answers back. A structural change (a child added or removed, a zoom, an
  explicit mark) walks up (`mark_needs_layout`) to the first RELAYOUT BOUNDARY - a widget its caller laid out using
  no size of it (`parent_uses_size: false`: a layered child, an overlay; a root - the App uses none) - which the flush lays out again where it
  was last given, its held answers asked again first; with none on the way it reaches the root. A window's overlays
  are laid out by its `OverlayHost` (tight to the window; its layout reads the overlay list), so an overlay opened or
  closed lays out the host and the overlay, never the window. An overlay places itself - from its anchor
  (`Popup#placed_position`, `PopupPlacement`) or at its target (window space) - and follows its anchor between
  layouts (`Popup#follow_anchor`); nothing writes an overlay's bounds.
  Regressions: `spec/widgets/combo_popup_follows_anchor_spec.cr`, `spec/widgets/overlay_open_layout_spec.cr`.

## Derive, don't declare

A fact the renderer needs about a widget or an owner - does its output read its position, does a region move its ink,
has it work pending - is DERIVED from what it does: captured while it computes (a position read), remembered from its
last draw (its placed ink), checked by the method that does the work (`pre_render_flush`). Never a per-class flag or a
second method its author must remember to keep in agreement: a forgotten declaration fails silently, as stale pixels.

## When a rule appears twice

Give it one named owner in the same arc. Every defect in this file's history was a rule written
in two places where one copy was wrong: the placement arithmetic (fixed by `centred_in`), the
compound axis (`StickyMath.compound_axis`), the paint position (`paint_span`), the screen-to-content
conversion (`to_content`).
