# Graceful Degradation

This document describes CrymbleUI's three-layer defense strategy for handling render-time failures.

## Problem

In a retained-mode UI framework, rendering exceptions can leave the system in an inconsistent state:
- Cached primitives may be stale or partially computed
- Layer backends may have incomplete content
- Interaction state (hover, mouse_down) may reference invalid widgets
- Next frame may crash due to corrupted state

## Solution: Three-Layer Defense

CrymbleUI uses three complementary strategies:

### Layer 1: Validation-Before-Render (Option C)

**Prevent invalid operations** by judging geometry before it reaches a pixel conversion or a backend.

**One predicate** (`src/core/types.cr`), written as what geometry must be, so NaN fails every term and an
infinity fails the bound:

```crystal
MAX_PAINT_COORD = 536_870_912.0 # 2^29

struct Size
  def paintable? : Bool
    @width > 0.0 && @width <= MAX_PAINT_COORD && @height > 0.0 && @height <= MAX_PAINT_COORD
  end
end

struct Rect
  def paintable? : Bool
    x.abs <= MAX_PAINT_COORD && y.abs <= MAX_PAINT_COORD && @size.paintable?
  end
end
```

`paintable?` is the gate, not `!is_empty?`: `is_empty?` is `<= 0`, which NaN and infinity pass.

A LAYER additionally must not extend past the texture span, `MAX_TEXTURE_SPAN` (16384, beside
`MAX_PAINT_COORD`): the GPU refuses a larger texture. Its backend's over-allocation margin is clamped to the span
(`Layer#calculate_backend_size`), so a 14000 px layer is painted in a 16384 backend; a layer itself over the span is
not painted.

**The limits.** Every paint expression converts to Int32 (2^31), and the worst sums three such terms (the
measured to overflow at 7.158e8 = 2^31 / 3), so 3 x 2^29 < 2^31. It bounds content too: a scroll view's content
taller than 2^29 - about 18M rows of 30 px - cannot be painted. The texture span bounds a layer, not a widget: a
widget larger than `MAX_WIDGET_SPAN` is drawn truncated.

**Empty vs bad.** A predicate failure is classified:
- EMPTY: a width or height in (-1, 0] (`Size#empty_extent?`): zero (a collapsed section, a closed panel), or less
  than a pixel below it - a layout's subtraction leaves rounding noise under zero (measured: 3.55e-15). Skipped
  silently - not an error;
- BAD: everything else - a pixel or more below zero, NaN, infinite, beyond 2^29, a layer over the span. Skipped and
  REPORTED.

**The gates** (`src/rendering/layer_renderer.cr`), each a decision of its own, so none paints what another skips:
- the damage walk (`widget_paintable?` in `collect_damage_entries`), per widget on its ABSOLUTE rect (each relative
  rect can be in range while their sum is not): one that cannot be painted is skipped and reported, its descendants
  each judged in turn (`judge_damage_subtree`), and a run ends where a widget is paintable again. Every layer's pass
  goes through it, and what it skips has no record entry - its primitives and its foreground are not painted;
- a layer (`layer_paintable?`, the layer predicate), at three decisions: `shown_rect` (so occlusion, the render
  loop's one skip path and its late retry all follow), `prepare_layers` (both loops: backend creation, and the
  size-change checks), and `valid_layer_dimensions?` (the composite, `render_layer`, SFML's
  `capture_composited_frame`). The order is the layer, then its owner's ancestry, then its clip;
- an overlay's ancestry (`Widget#ancestry_bounds_valid?`, on each ancestor's `bounds.paintable?`): a popup or
  LayerBox under a collapsed, closed or BAD ancestor is hidden with it. It is not cached on the widget (a cache was
  never invalidated downward); a memo shares the walk across one pass over the layers.

The cache validator's fresh render (`render_layer_immediate`: its collect walk, `collect_all_widgets_recursive`, on
RELATIVE bounds, and both passes on absolute ones) judges geometry as the live walk does, but SILENTLY: it starts no
run, reports nothing and raises nothing, so the
instrument does not differ from production. A layer at -2^29 is within the predicate; that term is reasoned, not
measured. A fixture for it needs nested offsets, so that every relative rect stays in range while the absolute one
reaches the bound (as the five-level fixture does for x); it is a follow-up.

**The report.** A subject - a widget, or a layer under its owner's `path_id` - skipped as BAD starts a RUN, kept per
renderer: consecutive frames in which it is skipped. Only its first skip
- reports it: at most one report per frame, merged, through the frame failure's seam (`report_frame_failure`, after
  the frame's stamp): `App#report_display_error` with "Display error: <path_id> not painted (geometry <rect>)", or
  "Display error: N widgets not painted, e.g. <path_id> (geometry <rect>)", kind `Unpaintable` (it reaches
  `App#on_display_error` with its kind; without one, `on_event_exception` gets the message - embrace: the status
  bar). A frame that also failed sends ONE merged message, kind `Frame`: "<failure message>; <skips>", e.g.
  "Display error: Arithmetic overflow; <path_id> not painted (geometry <rect>)";
- writes one STDERR line, `[UNPAINTABLE] <path_id> not painted (geometry <rect>), skipped at <gate>`.

Its old ink needs nothing more: the skipped subject (and its subtree) leaves the layer's damage record, so the pass
that skips it damages its old rect and repaints it without it - in the same pass, no ghost. The cache validator
checks this in `unpaintable_geometry_spec`.

`LayerRenderer::Counters.frame_unpaintable_skips` counts runs started (cumulative, wrapping), not every skip.

A run ends only when a gate judging ABSOLUTE geometry sees the subject paintable in a frame in which none skipped
it, or when the subject has left the tree. A frame that merely does not visit it (an idle layer, a covered one)
ends nothing, so a stuck widget is reported once, not on every click. A run is keyed by `path_id`, so a
rebuilt instance carries its predecessor's run on. The window title is NOT marked: a frame that skips completes.

Known limit, stated: a widget flapping between bad and good reports every other frame (there is no debounce).

**A layout input the layout grid cannot hold.** The library's layout code (the stacks, FlowLayout, DecoratedContainer,
ScrollView, ComboBoxPopup) sums on the 1/256 px grid (`Fixed`, RENDERING_LAWS.md "The layout grid"), which holds
finite values within MAX_PAINT_COORD. A value outside it - NaN, an INFINITY extent (a widget that measures INFINITY),
`Float64::MAX` as "unbounded" from a consumer's widget - is never raised mid-layout:
- a CHILD's extent counts as zero for its parent (`Fixed.extent`), so its siblings are laid out and painted where
  they belong and stay clickable; the child keeps its own bad bounds, which the gates above skip and report, with
  `Fixed::REMEDY` ("use Float64::INFINITY for unbounded; derive child constraints with {x, 0.0}.max") appended to
  the geometry;
- a widget's OWN input (a constraint bound, its padding or spacing; `BoxConstraints#input_fault`) FAULTS it
  (`Widget#fault_layout!`): laid out at zero size where it was placed, its subtree zeroed, `Widget#layout_fault`
  set until its next full layout. The widget gate and the overlay ancestry treat a faulted widget as BAD whatever
  its geometry, and report "<Class> layout input max_width 1.797e+308 cannot be converted to the layout grid;
  <REMEDY>" once, by path, like any skip (`spec/layout/fixed_layout_spec.cr` (d)).

**Content that overflows its parent.** On every layer that repaints damage - every layer, so a matrix's content cells
and sticky band cells too - a child is shown only inside its parent (RENDERING_LAWS.md, "A layer repaints damage"): what overflows is cut at the parent's edge, where it was
already unclickable (hit testing rejects a point outside a widget before it asks the children). A parent's cut
carries no "clipped" marker - Text's and ComboBox's marker shows only the cut of their OWN width. A text field
keeps its caret, and the character just typed, in the part that shows - a field its parent cuts on the right inside
scrolled content too (one the viewport cuts does not: the viewport's clip is its owner's). `-Dverify_bounds` reports the
overflow, so it is found, not hidden. A widget whose ABSOLUTE rect cannot be painted is skipped and reported by the
damage walk too (`LayerRenderer#collect_damage_entries`), each descendant judged in turn.

**Out of scope** (tracked in the backlog) - unchecked geometry that can still reach a conversion or a backend:
- a non-finite or unclamped scroll offset (the layer's buffer-origin and scroll math, VirtualMatrix's scroll);
- the resize-shift slot walk, which can still raise on bad geometry;
- Fitted's scale-up beyond the bound (a factor above 1 is unbounded);
- the flex `remaining` in RecursiveGrid (the stacks' now runs on the layout grid, above);
- the viewport_cache buffer (viewport + 2 x cache_extent) is not clamped to the span;
- the span is the 16384 constant, not the GPU's own maximum (some GPUs and WebGL contexts allow less);
- the 16384^2 headless allocation (about 1.5 GB);
- clip rects from primitives raise in `clip_math` by design.

### Layer 2: Frame-Boundary Exception Handling (Option A)

**Catch and recover** from exceptions that slip past validation.

**Location**: `window_renderer.cr` (WindowRenderer#render_frame, which SFMLRenderer runs) and `test_renderer.cr`

```crystal
def render_frame(app : App)
  begin
    # ... layout and render ...
  rescue exception
    raise exception if exception.is_a?(RenderDefect)
    handle_frame_exception(exception, app) # counts the failure run, recovers, presents (present_after_failure)
  else
    note_frame_completed                           # a frame that completes ends the run
  end
  end_frame(app)                                   # stamps the render trigger
  report_frame_failure(app)                        # AFTER the stamp: the handler's marks paint next
  apply_title(app)
end
```

**Recovery actions**:
1. Log exception to STDERR (visible but doesn't pollute stdout)
2. Reset all caches (can't know what's corrupted)
3. Force re-layout (safest recovery path)
4. Always call `window.display` — a stale frame is better than a blank/black display; after a display that
   succeeded, drain the texture reaper (what the reset released is freed now, in the success path's GL state)
5. Next frame renders from clean state

**What the user sees** (LayerRenderer, the same rule in both renderers): consecutive failing frames form a RUN.
Its first frame and its 10th are reported to the app - `App#report_display_error`, kind `Frame` (through
`App#on_display_error`, else `on_event_exception` with the message alone): "Display error: <message>",
then "Display error keeps recurring: <message> - please save your work" (embrace: the status bar) - never every
frame; while the run lasts the window title ends in " - display error" (the title is drawn outside the frame, so
it shows even when the failing frame is the one that would paint the status bar). A frame that completes ends the
run and clears the title. A failing frame does not trigger the next one by itself (a frame that reports triggers
one more, through the app's handler) - it recurs only at input or timer rate - so nothing throttles it.
(TestRenderer applies a pending rebuild inside its frame, so a rebuild that raises counts there; under SFML the
loop rebuilds outside the frame. And a TestRenderer frame with no root completes, ending a run; under SFML it
neither counts nor ends one.)

**Instrumentation never raises.** The library's cumulative counters (instrument tallies, warning tallies, versions,
epochs, ids) are never reset in production, so a checked Int32 `+=` would raise OverflowError after 2^31 bumps and
from then on fail every hover and every frame for good. The rule: a cumulative counter, version or id bumps with
`&+=` (the per-frame `LayerRenderer.frame_*` counters too, though each frame resets them); a difference of two
readings is taken with `&-` (FrameWorkLog's per-frame deltas). Run-length state saturates instead: the failure run
above (`@frame_failures`) stops at Int32::MAX, because it picks the report and marks the title. A wrapped version is
compared with `!=` only, and a "never computed" mark is `nil`, not a number a wrap can reach.
instrument_tripwires_spec (k) holds every class-level bump and the named instance counters; a NEW instance-level
counter and a difference of two readings are review items (CREDO).

### Layer 3: Input-Path Exception Handling

**Catch exceptions during event processing** to prevent a bad input handler from breaking the event loop.

**Location**: `window_renderer.cr` (WindowRenderer#handle_event, the window loop's dispatch)

`handle_event` wraps `handle_event_impl` in a rescue. If `app.on_event_exception` is set (a `Proc(String, Nil)?`), the error message is forwarded there (e.g. for a status-bar warning); otherwise the full backtrace goes to STDERR. The method returns `false` (no redraw) and the frame loop continues normally. This path resets no caches — a bad event handler does not leave the render state partially modified.

### The x87 tripwire: a defect in the build itself

**On the GUI thread every frame starts with an empty x87 stack.** Crystal's float maths runs on SSE, so on x86_64
only a function returning a value through the x87 stack touches it, and the ABI promises it empty between calls. A
known LLVM miscompile (a tail jump into a function returning a large struct, seen at -O1 and `--release`, on
Linux, Windows and macOS x86_64) leaves values there; a few calls later the stack overflows and an unrelated x87
load reads NaN. The guard (`src/platform/x87_guard.cr`) names the fault, not the culprit.

**Location**: `LayerRenderer#start_frame_checks` (both renderers, after the frame's per-frame clears; WebRenderer
inherits it, and off x86_64 the check is a stub).

**Recovery actions**, when the check finds a fault:
1. Reset the stack at once (`fnstcw; fninit; fldcw`: emptied, the control word kept - the Windows x64 CRT runs at
   0x27F, a bare `fninit` would set 0x37F).
2. One `[X87_FAULT]` line to STDERR, with the status and tag words in hex and the build (Crystal, LLVM, target,
   `--release` or not).
3. Recover in the SAME frame, before its layout: `reset_all_caches` and a full re-layout, as after a frame
   exception (the frame itself is not counted as failed). Every fault recovers, also one that recurs every frame.
4. Tell the app once per RENDERER, at the next frame tail that reaches `report_frame_failure` (a WindowRenderer
   with no window keeps it pending until a frame with one): `report_display_error` with kind `Defect`, the
   message "Display error: this build has a known defect - please report it" (no hex, and no promise of a log: a
   Windows `-Dgui` build has no console) and `details` holding the fault and the build. Merged with the frame's
   other reports, the strongest kind wins: `Defect` > `Frame` > `Unpaintable` (the cause outranks its symptom).
   With no `on_display_error`, the message goes to `on_event_exception`; with no handler at all, only the STDERR
   line remains.

**Cadence: once per renderer**, unlike a failure run's first and 10th frame. A frame failure can be transient; this
defect is in the binary and is permanent, so a second report says nothing the first did not.

**Limits, stated:**
- The GUI thread only. x87 state is per OS thread and is NOT saved by Crystal's fiber switch, so a fiber's leak
  is blamed on the next frame start; other threads are not covered at all.
- Damage is bounded, not prevented: the leaking frame plus the events handled before the next frame start. A leak
  of 8 or more slots inside one frame still overflows before the check.
- "Reset and reported", not "repaired": that frame's output and every value computed after the leak are not
  trusted; the recovery repaints from clean caches, but a value the app stored in between stays wrong.
- Every fault recovers, so a false positive (a driver leaving x87 or MMX state on the GUI thread - never
  observed, an accepted risk) would show as a defect report AND a full cache reset every frame: a slow app, not
  only a stray message. The STDERR line and `details` make such a case diagnosable.
- The guarantee for every code shape is a build-time scan of the shipping build's IR (`bin/crymble-x87-scan`, the
  README's build note); this guard is the runtime net.

## Cache Reset Methods

### Widget.reset_render_caches_recursive
Clears all render caches on widget tree:
- `@primitives_node.try(&.touch)` (touches the reactive signal to force primitive recomputation next frame)
- (a widget holds no surface: the layers' are released by `Layer.reset_for_recovery`)

### Layer.reset_for_recovery
Resets layer to clean state:
- its surface released (`self.backend = nil`), and with it the damage record that described it
- the one-shot request a raising frame may have left: `resize_shift`
- `@last_rendered_bounds = nil`
- marked for a pass (`@marked = true`)

### App.reset_all_caches
Full app reset for recovery, over the root AND the window's overlays:
- `reset_render_caches_recursive` on each
- `reset_for_recovery` on every layer of each (`each_layer_in_subtree`: owned layers too - a ScrollView's
  bands, a grid's cursor and drag overlays), and `reset_render_caches_recursive` on the widgets each layer
  hosts (grid cells)
- Clears interaction state (`@hovered_widget`, `@mouse_down_widget`, `@topmost_panel`); the gesture's button stays held, so
  its release still ends the gesture (and cancels a pending drag)
- Cancels any in-progress drag operation

**Under SFML, released means queued.** `CrSFMLBackend#dispose` only enqueues; the reaper drains after a
frame's `window.display` - a successful frame's, and a recovered frame's too (unless its display raised). One
exception is never recovered from: `DisposedBackendError` (use after release) is re-raised by both renderers. See
LAYER_RENDERING_ARCHITECTURE.md, "Backend Lifecycle".

## What Still Asserts vs. What Validates

| Scenario | Handling | Rationale |
|----------|----------|-----------|
| Zero-size widget or layer | Validate, skip silently | Empty, not a bug |
| NaN, infinite, negative or out-of-range geometry; a layer over the texture span | Validate, skip, report once per run | A bug upstream, but one widget's geometry must not blank the frame |
| A layout input the layout grid cannot hold (NaN, an INFINITY extent, Float64::MAX as a bound) | Count as zero in the parent / fault the widget; skip, report once per run with the remedy | Same: one widget's input must not fail the frame at every input |
| A frame starts with a non-empty x87 FPU stack (a miscompile) | Reset, recover, report once per renderer (see "The x87 tripwire") | The defect is in the binary; one frame's damage must not become every later frame's NaN |
| Backend type mismatch | **Assert (raise)** | Broken invariant, not a degradable condition (No-Fallbacks) |
| Sibling overlap | Assert | Invariant violation = bug |
| Missing background before render | Assert | Invariant violation = bug |
| Rendering before layout | Assert | Invariant violation = bug |

**Philosophy**: Assertions catch bugs during development. Validation handles edge cases in production.

## Debug Output

Enable with `-DDEBUG_RENDER` flag:

```
crystal build -DDEBUG_RENDER src/main.cr
```

This enables verbose logging of render operations, including widgets culled off-screen. A skip for BAD
geometry needs no flag: it is reported (Layer 1).

## Testing

See `spec/rendering/graceful_degradation_spec.cr` for tests covering:
- Exception recovery (widget throws during render)
- Cache reset verification
- Zero-size/NaN/Infinity widget validation
- The process-wide count of swallowed frame exceptions

`spec/rendering/unpaintable_geometry_spec.cr` pins each gate of Layer 1 with its own fixture and control, plus the
ghost, the merged report and its run, and the 2^29 boundary.

**In this suite, a frame that swallowed an exception fails its example.** Both renderers
recover from a frame exception exactly as the app does - that is unchanged, in production and in
specs. Where a run opts in (`LayerRenderer.fail_undeclared_swallows = true`, which crymble-ui's
`spec/spec_helper.cr` sets and production never does), the frame then raises at its very end
(`UndeclaredFrameException`, the original as its cause), so an invariant that raises inside a
frame - an assertion, a `-Dverify_bounds` check - turns its example red by itself.

A spec that MEANS the swallow (one that tests recovery) declares the act:

```crystal
CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /Intentional explosion/) { renderer.render_frame(app) }
```

The block must swallow exactly `n` frame exceptions, each matching the pattern when one is given;
its value is returned. The count is checked when the block completes (so a failure inside it keeps
its own message), and a swallow beyond `n` raises at its frame. Declarations do not nest.

**A BAD skip fails its example the same way.** Under the same opt-in, a frame in which a subject's BAD run starts
raises at its very end (`UndeclaredFrameException`) - after the swallow check, so a frame that both swallowed and
skipped raises for the swallow. A spec that MEANS the skip declares it:

```crystal
CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /NaNBoundsWidget/) { renderer.render_frame(app) }
```

`n` counts DISTINCT subjects (path_ids) whose run started inside the block - not visits, not frames - each matching
the pattern when one is given. Every frame rendering the bad fixture belongs inside it: a run that started inside
and goes on outside raises nothing, but a new one does. Declarations do not nest.

**An x87 fault fails its frame, always.** Under the same opt-in, a frame whose start found an x87 fault raises at
its very end, FIRST - before the swallow and unpaintable checks, which it pre-empts: the cause before its symptom
(`X87FaultException`, an `UndeclaredFrameException` whose message names the x87 stack). There is no declaration;
a spec that leaks on purpose answers the raise with `expect_raises`. A raise answers its fault
(`X87Guard.note_answered`). `src/testing/x87_spec_hooks.cr` (crymble-ui's and embrace's spec_helper require it)
fails the run for any fault nobody answered - one a run that did not opt in only reported, or a stack it finds
dirty when an example ends: the NEXT example fails, naming the one that left it (a hook cannot fail its own
example), and the last example's, and any made outside an example, fail the run after Spec's summary.

Not covered: a flush exception WindowRenderer's `end_frame` hands to `report_event_exception` (a
separate channel), and the two `spec/autotest/` programs, which do not load spec_helper. A swallow in
a spec hook (`before_all`, a file-level fixture) raises from the hook. Whether an invariant
violation should escape a frame in production too is an open decision; until then it recovers.

`TestRenderer.frame_exceptions_swallowed` and `last_frame_exception_message` still count across
every renderer in the process (embrace's `spec/spec_helper.cr` reads them and fails its run on any
swallow; it does not opt in to the per-frame raise).

## Design Decisions

1. **Keep assertions for invariants** - bugs should crash, not degrade silently
2. **Validation for edge cases** - zero sizes skipped silently, NaN/infinite/out-of-range geometry skipped and
   reported (a backend *type mismatch* is NOT an edge case — it raises)
3. **Reset ALL caches on exception** - can't know what's corrupted
4. **Force re-layout** - safest recovery path
5. **Log to STDERR** - visible but doesn't pollute stdout
6. **No retry limit, no back-off** - a frame that keeps raising is recovered from every time it recurs, which is
   only at input or timer rate (a failing frame does not trigger the next one by itself: measured); the user is told at
   the run's first and 10th frame and by the window title (see Layer 2)
