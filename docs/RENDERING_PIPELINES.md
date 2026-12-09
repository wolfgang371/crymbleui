# Rendering Pipelines & Automatic Verification

CrymbleUI has ONE render path: every layer repaints damage from a record of what
its buffer holds (the **Crymble pipeline**, cached). Beside it stands an **oracle**:
under `-Dcache_validation`, an immediate-mode painter's-algorithm render that
bypasses all caches produces the ground truth, and the **cache validation framework**
compares the two pixel-by-pixel after every pass to catch caching bugs.

## What Widget Authors Need to Know

**Almost nothing about the rendering pipeline.** The entire caching and
verification system is invisible to widget code. A widget only needs to:

### 1. Define Primitives

Override `to_primitives()` to describe what to draw using backend-agnostic
`DrawPrimitive` structs. Coordinates are widget-local (0,0 origin):

```crystal
class MyButton < Widget
  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    primitives do
      fill_rect(bounds, @background_color)
      draw_rect(bounds, @border_color, 1.0)
      draw_text(@label, Vec2.new(8.0, 4.0), @text_color, 14)
    end
  end
end
```

The renderer handles everything else: layer buffers, caching primitives, repainting
what changed, compositing layers, and validating correctness.

### 2. Use Property Macros for Invalidation

Property macros declare a widget's reactive fields. Reading the getter in
`to_primitives` auto-captures it as a dependency, so a change re-renders the
widget — no manual invalidation call:

```crystal
class MyButton < Widget
  reactive_property color : Color = Color::White            # any reactive value — the default
  reactive_property padding : Float64 = 0.0                 # read in measure: a change re-lays out what it reaches
  reactive_property hover : Bool = false, reconcile: true   # value survives a DSL rebuild
  reconcile_property mode : Mode = Mode::None               # plain ivar carried across rebuilds (never painted)
  theme_property text_color, button_text                    # getter resolves Theme.current.button_text live
end
```

- `reactive_property` → a `Source(T)` field; the getter auto-captures (read it in
  `to_primitives` and a change re-renders), the setter notifies. The default for
  anything painted. Read in `measure`, it is a layout input: a change re-asks the widget's answers and re-lays out
  only what moved (docs/RENDERING_LAWS.md, "A layout input change"). Flag: `reconcile: true` (value survives a DSL
  rebuild).
- `reconcile_property` → a plain ivar (no `Source`) carried across a rebuild — for
  infrastructure refs (a `Layer`/`Widget`) that are never painted.
- `theme_property` → a getter that resolves a global `Theme` `Source`, so the
  color follows the theme.

`render_property` and `layout_property` no longer exist. **See `REACTIVITY.md` for
the canonical model** (auto-capture, version counting, the pull render trigger, and
which macro to reach for) — that doc is the single source of truth for the macros.

> **One trap worth knowing up front:** a transient `mark_needs_render` that moves no version and
> changes no output is *repainted as nothing* — the pass keeps no set of marked widgets and
> repaints only what its record says changed (a version, the primitives, the foreground, a span), so
> an appearance change must move a *version* (a `reactive_property` read, or `mark_needs_layout`). The full "what invalidates
> what" reference is the **Cache-Coherency Contract** in `LAYER_RENDERING_ARCHITECTURE.md`.

### 3. Choose a Cache Policy (Optional)

Override `cache_policy` if the default (`Dynamic`) isn't right:

```crystal
def cache_policy : CachePolicy
  CachePolicy::Dynamic  # Default — re-render when state changes
  CachePolicy::Never    # Always generate fresh primitives (menus, popups)
end
```

### What You Do NOT Touch

The renderer manages all of this internally — widget code never interacts with:
- Layer buffers and their damage records
- Layer compositing and viewport caching
- The recenter move during scroll (`copy_within`)
- The diff that decides what is damage
- Coordinate translation (widget-local → layer-local → buffer-relative)

## The Crymble Pipeline (Cached, Default)

Every frame proceeds through three passes:

### Layout pass (O(dirty path), skipped if unchanged)

Widgets with `needs_layout?` recompute bounds top-down. Template method pattern:
`layout()` checks constraints → `perform_layout()` runs if changed → recurses to
children. Unchanged subtrees are skipped entirely.

### Render pass (O(walk) + O(damage))

Every layer due a pass repaints damage (`LayerRenderer#render_damage`; RENDERING_LAWS.md, "A layer repaints
damage"):
1. **Record**: one walk of the layer records each painting widget - its span, the part its ancestors show, its
   primitives version and its primitives (`Layer::DamageRecord`)
2. **Diff**: where that record and the last differ (a widget moved, resized, appeared, left, or draws something
   else) is damage; the WHOLE layer when the buffer is not what the last record describes (`record_trusted?`)
3. **Repaint**: each damage rect is cleared to the layer background and the recorded widgets meeting it are drawn,
   parent-first, from their cached primitives, each within the part it shows

No widget holds a surface or a captured background: unchanged widgets keep their pixels in the layer buffer.

### Composite pass (O(layers))

Layer textures are blitted to the window in composite order (`Layer.composite_order`). For viewport_cache
layers (scrollable content), the compositor samples the correct viewport region
from the larger buffer using `texture_rect`. This makes panel drag O(1) — just
move the layer position, no re-rendering.

### Scroll Recenter (a scrolling damage layer)

A scrolling content layer (a ScrollView's, a VirtualMatrix's) holds a buffer of viewport + 2 x cache_extent. A
scroll inside it runs no pass: the composite samples the buffer at the new offset. When the viewport leaves the
buffer, the pass recenters it (`LayerRenderer#damage_buffer`): the buffer's pixels MOVE by the origin's change
(`RenderBackend#copy_within`), the damage record moves with them, and only the strips the move uncovered are
repainted - plus, on a matrix, the cells that entered or left (paired across passes by their {row, col}). A move of
at least the buffer is whole damage.

### Departed Cells and Resized Lines

A VirtualMatrix cell that leaves the grid (`detach_cell`, then `release_detached`) leaves the content layer's damage
record with it: the next pass damages what it showed, wherever it stood (behind the sticky band, in the cache margin).
A line resize MOVES the buffer past the line instead of repainting it (`Layer#mark_needs_resize_shift`, consumed by
`damage_buffer` on every exit): on a trusted record with neither a reset nor a recenter, the region past the line's
old trailing edge moves by the delta with its record entries, and the line and the uncovered strip are repainted;
otherwise the shift is dropped and the record's diff repaints the moved cells. Pixels and record move together, so a
mismatch costs a repaint, never a stale pixel.

## The Oracle (Uncached Ground Truth)

The oracle (`LayerRenderer#render_layer_immediate`, run only under `-Dcache_validation`) renders a layer's viewport
with a naive painter's algorithm that bypasses all caching:

1. Create a fresh viewport-sized scratch backend (`create_scratch_backend`), clear to `layer.background_color`
2. Collect ALL widgets of the layer in parent-first order (depth-first traversal, its own walk)
3. For each widget, parent-first:
   a. Call `to_primitives()` directly — NOT `get_primitives()`, which would
      return cached primitives for the Dynamic policy
   b. Place its span with `paint_span` (`device_pixel_span(start, length)`) — production's geometry. Using
      `ceil(length)` instead would add a fractional-edge column absent from the cached buffer and generate false
      "stale cache" CV mismatches (the instrument, not the cache, would be the bug).
   c. Draw the primitives DIRECT into the fresh buffer, within the span cut by its own clip: `Widget#layer_clip`,
      walked up the chain (`oracle_clip`) - not the damage walk's carried clip
4. Second pass: render foreground primitives for DecoratedContainers

It is independent of production in its walk, its primitives and its clip; it shares production's primitive
dispatcher (`RenderBackend#execute_primitive`) and ClipMath.

**Key insight**: `to_primitives()` vs `get_primitives()`. The cached pipeline
calls `get_primitives()` which returns the primitives node's memoized value when the cache policy
allows it. The oracle calls `to_primitives()` which always
generates primitives from scratch. This means cache validation can detect bugs in
primitive caching, not just rendering caching.

### Compile Flags

| Flag | Effect |
|------|--------|
| (none) | The render path only, zero validation overhead |
| `-Dcache_validation` | The oracle runs after every pass of every layer, pixel comparison |
| `-Dverify_bounds` | Asserts the viewport-cache `buffer_origin` invariant at its sole writer and at both composite seams (SFMLRenderer + TestRenderer); raises on a non-whole origin or a composite that would clamp. Also re-checks the sibling no-overlap invariant on every re-LAYOUT (release checks it only on a layer's first pass) — that one WARNS and bumps `Widget::Counters.sibling_overlap_warnings` instead of raising, so a retro-fitted invariant can be triaged rather than aborting a run. Paired with `-Dcache_validation` by the cache-coherency gate, whose spec list therefore also carries the layout/panel specs. |

The oracle is the ground truth for visual debugging: build with `-Dcache_validation` (or run
`tools/cv-coherency.sh`). A failure names the layer and the pixels where the cached buffer differs from the
fresh render - the bug is in caching. A bug that survives with no failure is in layout or primitive
generation (both renders read the same bounds and the same `to_primitives`).

## Cache Validation Framework

### How It Works

With `-Dcache_validation`, after each pass of every layer (`LayerRenderer#validate_immediate_mode`, no opt-in), the validator:

1. Captures the viewport region from the cached buffer (the "cached result")
2. Renders the same layer via the oracle's painter's algorithm (the "fresh result")
3. Compares pixel-by-pixel

Any mismatch means a caching bug: the optimized path diverges from ground truth.

The check leaves no trace. Its fresh render draws into scratch backends nothing tracks
(`create_scratch_backend`), and every counter of LayerRenderer and Widget is put back after it
(`counter_snapshot` / `restore_counters`, generated from their Int class variables, so a new
counter is covered without a list). A perf spec reads the same numbers with and without
`-Dcache_validation`: `spec/rendering/cv_untracked_oracle_spec.cr` compares every counter and every
widget's cached state across one frame, with the validator off and on.

### Validation Levels

| Level | Cache | Status | What It Catches |
|-------|-------|--------|-----------------|
| 1 | **Immediate mode** (all caches) | Implemented | Any divergence between cached and uncached rendering |
| 5 | Primitive cache | Planned | the primitives node's value diverging from `to_primitives()` |
| 7 | Layout cache | Implemented for sticky cells (the sticky pass, at its start) | A sticky cell moved behind the sticky pass (stale bounds - the pixel check cannot see it: both renders read the bounds) |

### Runtime Control

```crystal
CrymbleUI::CacheValidation.enable(:immediate_mode)
CrymbleUI::CacheValidation.disable_all

# After running:
CrymbleUI::CacheValidation.assert_no_failures!
# Or inspect:
CrymbleUI::CacheValidation.failures.each { |f| puts f }
```

### Headless vs SFML

| Backend | What It Catches | Limitation |
|---------|----------------|------------|
| TestRenderBackend (headless) | Logic bugs in caching, coordinate math, widget collection | No GPU — can't detect SFML-specific FBO/texture quirks |
| CrSFMLBackend (SFML) | All of the above + GPU-specific issues (Y-flip, texture staleness, scissor state) | Requires display (DISPLAY=:0 or Xvfb) |

Both backends implement the same `RenderBackend` interface, and both support
`capture_region_pixels` for pixel comparison. The oracle works identically on both.

Some bugs are SFML-only (stale FBO clipping state, a scissor that escaped after a render-target re-activation).
These can only be caught on SFML with `-Dcache_validation` - the parity sweep (`tools/sfml-parity.sh`) - not by
headless specs.

### Writing Cache Validation Tests

```crystal
# Headless spec (crystal spec -Dcache_validation)
{% if flag?(:cache_validation) %}
describe "Cache Validation" do
  before_each do
    CrymbleUI::CacheValidation.clear_failures!
    CrymbleUI::CacheValidation.enable_all
  end
  after_each { CrymbleUI::CacheValidation.disable_all }

  it "cached rendering matches immediate mode after scroll" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = MyTestApp.new
    app.build_tree
    renderer.settle_rendering(app)

    # Scroll past the buffer to trigger a recenter
    scroll_widget(app, 7.times)
    renderer.settle_rendering(app)

    CrymbleUI::CacheValidation.assert_no_failures!
  end
end
{% end %}
```

### The Cache-Coherency Gate

The dual-renderer gate is CI's "Cache-coherency gate" step (`.github/workflows/ci.yml`). It builds with both
`-Dcache_validation` and `-Dverify_bounds` in a single compile, then runs the spec files that step lists:
VirtualMatrix, ScrollView, the damage-repainted layers (panels, popups, menu and status bars, LayerBox), drag and
drop, the text clips and the layout specs. A spec with a branch only these flags compile must be on that list, or the
branch runs nowhere: spec/tools/ci_coverage_spec.cr fails until it is (docs/TESTING.md, "Which CI job runs a spec").
Any cached-buffer divergence from the immediate-mode ground truth, or any
buffer-origin invariant violation, raises immediately. A divergence raises
`ValidationError` from the end of the `TestRenderer#render_frame` that found it,
so it fails that example and the run goes on. Two cases are still left to
spec_helper's `after_each`, whose raise aborts the binary: a failure recorded
outside a TestRenderer frame, and the failures of a frame that raised for another
reason (a `RenderDefect`, a raise at the frame's end) before reaching its end.

Usage: `source setup.sh`, then `tools/cv-coherency.sh` (or the step's `crystal spec -Dcache_validation
-Dverify_bounds ...` command).

Every layer is validated on every pass, with no opt-in: the sticky bands among them (their widgets hold the scroll
in their bounds: the oracle subtracts a scroll only on viewport_cache layers), a matrix's overlays and a
ScrollView's scrollbar layer.

## Performance Model

| Operation | Cost | Example |
|-----------|------|---------|
| Leaf widget change (hover, text edit) | O(1) ~0.2ms | Button hover in 400-button panel |
| Parent widget change (recolor) | its rect + the children meeting it | a parent's damage repaints its children with it |
| Panel drag | O(1) <0.1ms | Compositor only, no re-render |
| Scroll (within cache) | O(0) | Viewport shifts, no rendering |
| Scroll (recenter) | one move + the uncovered strips | a matrix also repaints the cells that entered or left |
| Scroll (a jump past the buffer) | O(visible) | whole damage |
| Full layout | O(n) ~76ms | Window resize |
