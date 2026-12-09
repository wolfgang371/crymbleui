# Layer-Based Rendering Architecture

> **The contract is `RENDERING_LAWS.md`** — read that before changing the render path. This
> file is the REFERENCE behind it: why each invariant exists, what it cost to learn, and the
> worked examples. Add new rules to the laws file and the reasoning here.

**Status**: IMPLEMENTED ✅
**Related**: See `ARCHITECTURE.md` for DrawPrimitive architecture, and `REACTIVITY.md` for the
canonical reactive-invalidation model (auto-capture, version counting, the pull render trigger).

## Overview

CrymbleUI uses a **layer-based rendering architecture** where widgets can own render targets (layers) that cache their visual content. This enables high-performance dragging, resizing, and animations by avoiding expensive re-rendering of static content.

**Key Insight**: When a panel with 400 buttons is dragged, we don't re-render 400 buttons. We just move the cached layer texture. This is O(1) instead of O(n).

## The Core Architecture

### Widget Tree vs Layer Tree

```
Widget Tree                  Layer Tree
━━━━━━━━━━━                  ━━━━━━━━━━
Window                       RootLayer (z=0)
├─ MenuBar                      └─ (no layer)
│  └─ Menu
│     └─ MenuItem
├─ StatusBar
└─ WindowPanel ─────────►    PanelLayer (z=100)
   ├─ Button                    └─ (no layer - rendered to PanelLayer)
   ├─ Button
   └─ ... (400 buttons)
```

**Key Points:**
- Most widgets DON'T have layers - they render to their parent's layer
- Only specific widgets create layers: Window, WindowPanel, Popup
- Layer tree is SPARSE - much fewer nodes than widget tree
- Layers composite in the order of the widget tree - see [The Composite Order](#the-composite-order)

### The Composite Order

`Layer.composite_order(root)` (core/composite_order.cr) is the ONE order in which layers composite, back to
front. The renderer, a frame capture (`SFMLRenderer#capture_composited_frame`), `Window#collect_all_layers` and
`RenderDebug.dump` all use it; hit testing walks the same order backwards.

- **A layer composites directly above the layer it is painted into, and below that layer's next sibling** - at
  any depth. The layer a widget is painted into is `Widget#painting_layer`: its own `render_layer` if set (a
  VirtualMatrix sticky header cell is painted into the sticky band), else the nearest ancestor's layer. So what
  covers a widget covers the layers inside it: a grid's sticky header covers a scroll view nested in a cell, the
  scroll view's scrollbar included.
  Dirty-marking follows the same rule (`propagate_to_layer`): a widget marks the layer that paints it, so a
  checkbox nested in a sticky header cell marks the band - except a layer owner, which marks its own layer.
- **z orders an owner's OWN layers only** (ScrollView: content 1 < sticky 2..4 < scrollbar 5; VirtualMatrix:
  content 1 < cursor band 2 < drag decal 3). What is painted into the content layer composites right after it,
  before the owner's next layer - a grid's cells' layers and its chrome under its cursor band.
- **Owners painted into the same layer X** order by (the rank X's owner gives them - `Widget#composite_rank`,
  asked when `ranks_children?`; boundaries after plain content; a boundary's z; tree order). A VirtualMatrix
  ranks its chrome ScrollView (sticky bands, scrollbars) over its cells; a Window ranks its own menubar and
  statusbar over every panel.
- **Boundaries are local**: a WindowPanel or LayerBox (`compositing_z_index`) orders by its z among what is
  painted into the same layer - a LayerBox in a panel stays within the panel.
- **Overlays come after the whole tree** (`composites_as_overlay?` - Popup): popups in the tree by (z, tree
  order), then the Window's overlays by (z, opening order). The drag ghost, ownerless, is appended last by the
  renderer; the drop highlight is inserted after its target's last layer (below).
- **A click lands where things are drawn**: every `hit_test` that walks children walks
  `Widget#children_in_hit_order` (the reverse of the composite child order; plain reverse order, no allocation,
  unless the container ranks its children or holds a boundary - a Window does both); Window checks its overlays, then tree popups, then its children, each
  front to back. Hit order and paint order agree because siblings never overlap: a plain sibling orders by tree
  order, while an owner's layers composite after everything painted into its X - an overlapping container would
  need an "owns a layer" tier.
- **Re-ordering**: the renderer re-collects after a layout, and when `Layer.order_version` moved - bumped by a
  WindowPanel, LayerBox or Popup z change (a raise re-orders without a layout) and by a layer joining or leaving the
  registry (`Layer#register` / `#unregister`).
- **Every layer has a place**: a layer owner painted into a layer no widget owns (a stale `render_layer`, on it or
  inherited from its cell) raises `CompositeOrderError` under `Layer.strict_nesting` (specs, checked builds); a
  release build places it under the nearest ancestor layer that IS in the tree and counts
  `Layer.orphaned_nestings`.

```
composite order, one frame (back to front)        a grid in a panel, a scroll view in a cell
  window content layer
    [plain content owners]
    panel P (z 1)                                  <- a boundary, by z
      grid content layer
        cell's scroll view: content, scrollbar     <- painted into the grid content (rank 0)
        grid chrome: content, sticky row/col/corner, scrollbar   <- rank 1: over every cell
      grid cursor band, drag decal                 <- the grid's own later layers
    panel Q (z 2)
    the window's menubar, statusbar                <- rank 1 under the window: over every panel
  popups in the tree, then opened popups (by z)
  drag ghost
```

### What is a Layer?

```crystal
class Layer
  property id : String
  property z_index : Int32           # Order among its OWNER's layers (higher = on top); see The Composite Order
  property bounds : Rect             # Position and size in window coordinates
  property opacity : Float64         # 0.0 - 1.0
  property blend_mode : BlendMode    # PULLED from the owner (compute_blend_for_layer), else the value set
  property background_color : Color  # For clearing buffer - PULLED from the owner (the theme), see below

  property backend : RenderBackend?  # Render target (texture)
  property parent : Layer?
  property children : Array(Layer)
  property widgets : Array(Widget)   # Widgets that render to this layer

  getter? marked : Bool              # a pass is asked for (any mark); the pass ends it
  property damage_record : DamageRecord?  # What the buffer was painted from - the next pass diffs against it
end
```

**Layer Responsibilities:**
1. **Own a render target** (texture/framebuffer) to cache rendering
2. **Track which widgets** render to this layer
3. **Hold the damage record** its buffer was painted from (each painting widget's span, shown part, primitives)
4. **Provide background color** for clearing (instead of rendering FillRect)
5. **Maintain bounds** for positioning during composite

## Three-Phase Rendering Pipeline

Every frame goes through exactly 3 phases:

```
┌─────────────────────────────────────────────────┐
│  PHASE 1: LAYOUT                                │
│  - Calculate widget positions/sizes             │
│  - Update widget.bounds (absolute coordinates)  │
│  - Performance: O(n) - walks entire tree        │
│  - Triggered by: size changes, structure changes│
│  - NOT triggered by: position-only changes      │
└──────────────────┬──────────────────────────────┘
                   │
┌──────────────────▼──────────────────────────────┐
│  PHASE 2: RENDER                                │
│  - Diff each due layer against its record       │
│  - Clear + repaint only the damage rects        │
│  - Performance: O(walk) + O(damage) painted     │
│  - Triggered by: content changes, layout changes│
│  - NOT triggered by: layer position changes     │
└──────────────────┬──────────────────────────────┘
                   │
┌──────────────────▼──────────────────────────────┐
│  PHASE 3: COMPOSITE                             │
│  - Copy layer textures to window                │
│  - Composite order, opacity, blending           │
│  - Performance: O(layers) - very few layers     │
│  - Triggered by: ALWAYS (even if no re-render)  │
│  - Handles layer position changes               │
└─────────────────────────────────────────────────┘
```

### When Each Phase Runs

| Change Type | Layout | Render | Composite | Example |
|------------|--------|--------|-----------|---------|
| **Widget size changed** | ✅ Yes | ✅ Yes | ✅ Yes | Panel resized |
| **Widget structure changed** | ✅ Yes | ✅ Yes | ✅ Yes | Button added to panel |
| **Widget content changed** | ❌ No | ✅ Yes | ✅ Yes | Button text changed |
| **Layer position changed** | ❌ No | ❌ No | ✅ Yes | **Panel dragged** ← KEY! |
| **Nothing changed** | ❌ No | ❌ No | ✅ Yes | Static frame |

**CRITICAL INVARIANT**: Position-only changes (drag) don't need layout or render - only compositor update!

## Performance Model

Understanding the cost of each phase is critical:

```
LAYOUT Phase:     O(n) where n = total widgets
                  - Walks entire widget tree
                  - Recalculates all positions
                  - EXPENSIVE with many widgets
                  - Example: 400 buttons = 76ms

RENDER Phase:     O(walk) + O(damage)
                  - One walk of each due layer builds its record
                  - Paints only what meets a damage rect
                  - Example: 1 button = 0.2ms, not 400!

COMPOSITE Phase:  O(layers) where layers = # of layer objects
                  - Copies cached textures to window
                  - Very fast (usually < 1ms)
                  - Example: 2 layers = 0.1ms

DISPLAY:          O(1) - Single call per frame
                  - window.display swaps back buffer
                  - MUST be called exactly once per frame
```

**Rule: Single `window.display` per frame**

Multiple display calls per frame cause:
- Extra vsync waits (16ms each at 60Hz) - kills frame rate
- Potential screen tearing
- Wasted GPU cycles

```crystal
# BAD - Do not call display multiple times!
window.display  # First display
do_more_work()
window.display  # WRONG - wastes 16ms+ waiting for vsync

# GOOD - Single display at end of render loop
render_all_layers(...)
composite_all_layers(...)
window.display  # Once, at the very end
```

### Cost Breakdown Examples

**Scenario 1: Panel Drag (400 buttons)**
```
Without layer caching:
  Layout:    76ms   (re-layout 400 buttons)
  Render:    154ms  (re-render 400 buttons)
  Composite: 0.1ms
  TOTAL:     230ms  ← Freezes for 1/4 second!

With layer caching (current):
  Layout:    0ms    (position-only, no layout!)
  Render:    0ms    (cached layer texture)
  Composite: 0.1ms  (just move layer)
  TOTAL:     0.1ms  ← Smooth 60 FPS!
```

**Scenario 2: Button Hover (1 button changes)**
```
  Layout:    0ms    (no size change)
  Render:    0.2ms  (1 button's rect is the damage)
  Composite: 0.1ms
  TOTAL:     0.3ms  ← Smooth!
```

**Scenario 3: Panel Resize**
```
  Layout:    76ms   (must recalculate 400 button positions)
  Render:    154ms  (every span moved: the whole layer is damage)
  Composite: 0.1ms
  TOTAL:     230ms  ← Acceptable for resize (one-time)
```

## Incremental Layout Optimization

**Status**: IMPLEMENTED ✅ (as of 2025-12)

Layout is expensive O(n), so we optimize by skipping layout for widgets that don't need it.

### The Template Method Pattern

The `Widget` base class uses a template method pattern for layout:

```crystal
abstract class Widget
  # Last constraints used for layout (for incremental optimization)
  @last_constraints : BoxConstraints?

  # Template method: handles skip check, delegates to perform_layout
  def layout(constraints : BoxConstraints, position : Vec2)
    # Skip layout if constraints unchanged and widget is clean
    if can_skip_layout?(constraints)
      @bounds = Rect.new(position, @bounds.size)  # Just update position
      return
    end

    @state = WidgetState::Clean
    perform_layout(constraints, position)  # Delegate to subclass
    @last_constraints = constraints
  end

  # Check if layout can be skipped
  protected def can_skip_layout?(constraints : BoxConstraints) : Bool
    return false if needs_layout?              # Marked dirty
    return false if @last_constraints.nil?     # First layout
    @last_constraints == constraints           # Same constraints
  end

  # Subclasses implement this instead of layout()
  abstract def perform_layout(constraints : BoxConstraints, position : Vec2)
end
```

### Skip Condition

A widget can skip layout if ALL of these are true:
1. `!needs_layout?` - widget not marked dirty via `mark_needs_layout()`
2. `@last_zoom_epoch == FontSizing.zoom_epoch` - zoom unchanged since the last layout
3. `@last_constraints != nil` - not first layout
4. EITHER `@last_constraints == constraints` (same available space from parent), OR the new constraints
   are a **relaxation this widget did not use**: its last size still fits them, and in each axis whose
   max grew it was not already filling the old max. See `docs/ARCHITECTURE.md` "Loose content +
   relaxation-skip" for why a panel hands its content a loose box.
5. `!subtree_layout_depends_on_available_space?` - neither this widget nor any descendant re-arranges
   against the available space. A wrapping `FlowLayout` does, and the check has to be the SUBTREE
   closure: the skip that would strand it happens at an ancestor, which returns before the flow's
   `layout()` is reached. (Condition 5 does not apply to case "identical constraints" in 4 — nothing can
   change when the available space did not.)

**Key insight**: Position is irrelevant for layout. A widget's internal layout depends ONLY on constraints (available space). Position is just a translation applied at the end.

### Performance Model

When a widget calls `mark_needs_layout()`:
1. It propagates UP to root (lazy trigger)
2. It invalidates `@last_constraints` (forces re-layout even if constraints unchanged)
3. During layout pass, only the dirty path re-layouts

```
Window (dirty via propagation)
  ├── Sidebar (Clean, same constraints) ← SKIPPED (just update position)
  │     └── 100 widgets...              ← NOT VISITED (parent skipped)
  └── VStack (dirty via propagation)
        ├── Button1 (dirty) ← the changed one, full layout
        ├── Button2 (Clean) ← skip (check only, no recursion into children)
        └── Button3 (Clean) ← skip
```

| Scenario | Widgets Visited | Full Layout |
|----------|-----------------|-------------|
| One leaf dirty | O(path + siblings) | O(path) |
| No changes | O(1) - root only | O(0) |
| Window resize | O(n) | O(n) |

### Layer-Owning Widgets

Widgets with their own layers (Popup, MenuBar, WindowPanel, ScrollView, ...) never skip their layout once they hold
their layer - the `LayerOwner` mixin says so, for all of them:

```crystal
module LayerOwner
  protected def can_skip_layout?(constraints : BoxConstraints) : Bool
    return false if layer # never skip while it holds its layer
    super
  end
end
```

**Why**: the layer's bounds are pulled (`compute_bounds_for_layer`), but `perform_layout` also populates
`layer.widgets`, syncs the layer's z-index after a reconcile and updates layer-specific state (scroll offsets, cache
extent); skipped, they go stale. A Popup also places itself there (see "Coordinate Systems", popups), so a popup is
placed on every layout of the window.

### Self-Positioning Widgets

Some widgets compute their own position internally rather than using the `position` parameter passed to `layout()`. These also override `can_skip_layout?`:

```crystal
class WindowPanel::Content < Widget
  protected def can_skip_layout?(constraints : BoxConstraints) : Bool
    false  # Always run perform_layout to compute correct position
  end

  def perform_layout(constraints, position)  # position parameter ignored!
    content_y = panel.title_bar_height + CONTENT_PADDING
    @bounds = Rect.new(CONTENT_PADDING, content_y, ...)  # Computes own position
  end
end
```

**Why**: The skip path does `@bounds = Rect.new(position, @bounds.size)`, which uses the `position` parameter. But self-positioning widgets ignore this parameter and compute position from internal state (e.g., `panel.title_bar_height`). If the skip path runs, `@bounds` gets the wrong position.

**Pattern applies to**: `WindowPanel::Content`, `LayerBox` (any widget that ignores the `position` parameter).

### LayerOwner Ancestor Notifications

Layer-owning widgets need to update their layer bounds when an ancestor moves or resizes. The `LayerOwner` mixin provides notification callbacks:

```crystal
# Callbacks (override in layer-owning widgets)
def on_ancestor_position_changed(delta : Vec2)    # Ancestor dragged
def on_ancestor_resize_start                       # Ancestor resize started
def on_ancestor_resize_move(dw, dh)               # Ancestor resizing (delta from start)
def on_ancestor_resize_end                         # Ancestor resize ended
def on_ancestor_raised                             # Ancestor panel raised (repaint)

# Broadcasting (call from parent widget)
notify_layer_owners_position_changed(delta)
notify_layer_owners_resize_start
notify_layer_owners_resize_move(dw, dh)
notify_layer_owners_resize_end
notify_layer_owners_raised
```

**Example**: `WindowPanel` broadcasts position changes to `@content`, which propagates to any nested `ScrollView` widgets. Each `ScrollView` updates its own layer bounds without WindowPanel needing to know about ScrollView-specific internals.

**Why notifications instead of direct calls?**
- Decouples parent from child's layer implementation details
- Any `LayerOwner` widget automatically receives notifications
- Adding new layer-owning widgets doesn't require parent changes

## WidgetState Enum

The state machine that controls rendering:

```crystal
enum WidgetState
  Clean         # No changes, skip rendering
  NeedsRender   # Content changed: the layer's next pass repaints its damage
  NeedsLayout   # Size/structure changed, full layout + render
end
```

### State Transitions

```
Clean ──content_change──> NeedsRender ──render()──> Clean
  │                                                    ▲
  │                                                    │
  └───size/structure_change──> NeedsLayout ──layout()─┘
```

### State Propagation Rules

**Content invalidation is no longer pushed through `mark_needs_render`.** A reactive value (a
`reactive_property`, see `REACTIVITY.md`) read in `to_primitives` is auto-captured as a dependency of the
widget's cached primitives node; changing it moves a version counter, which marks the node stale and enqueues
the widget for re-render. The author never wires this up, and the edge cannot be forgotten because *reading*
the value is what declares it.

`mark_needs_render` survives only as a **structural** signal — for state that is not paint content expressed
as a `Source`: `visible`/`enabled`/`focus_highlighted`, drag/reflow transitions, and the like. It still
requests a pass of the layer below, but it is no longer the channel for "the color/text changed."

```crystal
# Structural re-render request (NOT used for ordinary content changes anymore)
widget.mark_needs_render
  → widget.state = WidgetState::NeedsRender
  → widget.layer.mark_needs_render  # Requests a pass; nothing is named - the pass diffs its record

widget.mark_needs_layout
  → widget.state = WidgetState::NeedsLayout
  → widget.invalidate_last_constraints  # Force re-layout even if constraints unchanged
  → widget.parent.mark_needs_layout  # Propagate WITHIN layer only (stops at layer boundary)
  → widget.layer.mark_needs_layout  # A pass, and a pending resize move dropped
  → DOES NOT propagate to parent layers  # Layout is confined to single layer
```

> Layout stays an imperative pass (not a pull node), but its input is captured too: a `reactive_property` read by
> a `measure` registers the widget as a layout reader, and a write re-lays out only what the change reaches - the
> widget, and its askers while an answer moved (docs/RENDERING_LAWS.md, "A layout input change"). A structural
> change (a child added or removed, a zoom) still marks `mark_needs_layout`, which walks up to the first relayout
> boundary (a widget laid out with `parent_uses_size: false`), else to the root.

**Layout Scope and Isolation (as of 2025-11-30)**

Layout changes are **confined to a single layer** and do NOT propagate across layer boundaries:

- `Widget.mark_needs_layout` propagates UP the widget tree within the same layer
- When reaching a widget that owns a layer (Window, MenuBar, Popup, LayerBox), propagation STOPS
- `Layer.mark_needs_layout` does NOT propagate to parent layers
- This isolation prevents expensive O(n) cascades across the entire window tree

**Example: CPUMonitor in Overlay**
```crystal
# Overlay layer structure:
Window (owns root layer)
  └─ LayerBox (owns overlay layer)  ← Layer boundary
       └─ CPUMonitor (flexible size)

# When CPUMonitor size changes:
CPUMonitor.mark_needs_layout
  → LayerBox.mark_needs_layout  # Propagates to parent
  → STOPS (LayerBox owns a layer - boundary reached)
  → Overlay layer marked for a pass
  → Root layer unaffected ✓

# Performance: O(overlay widgets) not O(all widgets)
```

**Why This Matters**

- Small overlay widgets (CPUMonitor, tooltips) don't trigger full window layouts
- Each layer can be laid out independently
- Overlay layers are typically tiny (1-5 widgets) vs root layer (100+ widgets)
- Layout cost scales with layer size, not total widget count

## Rendering Scope and Isolation (as of 2025-11-30)

Rendering changes, like layout changes, are **confined to a single layer** and do NOT propagate across layer boundaries:

- `Widget.mark_needs_render` requests a pass of the layer that paints it
- `Layer.mark_needs_render` requests a pass, naming nothing (the pass diffs its record against every widget); a repaint of the WHOLE layer is `mark_needs_clear_and_render` (needs_clear: the record is not trusted). Does NOT notify the parent layer
- This isolation prevents expensive cascading re-renders up the layer tree

**Architecture: Independent Layer Rendering**

Each layer is an independent render target:

1. **Root layer** has opaque background (window background color)
2. **Child layers** can have transparent backgrounds (show parent layers through)
3. **Each layer renders independently** to its own texture/backend
4. **Compositor blits all layers** on top of each other (in composite order)

**Example: Button hover in WindowPanel**
```
Button hover in panel
→ Panel layer needs a pass (the button's primitives version moved)
→ Its damage repaint finds the button's rect changed, clears it, repaints what meets it
→ NO notification to Window layer (parent)
→ Compositor blits Window layer (unchanged) + Panel layer (updated)
```

**Why parent notification is NOT needed:**

- Each layer maintains its own buffer
- When a child layer changes, it repaints its own damage
- Parent layer's texture stays unchanged
- Compositor always runs and blits all layers together
- Transparency works at composite time (lower layers show through)

**When layers DO need coordination:**

Layers should coordinate ONLY for structural changes:
- Boundary z changes - a panel raised, a LayerBox/popup re-z'd (Layer.order_version: re-orders the composite)
- Layer added/removed (compositor needs to know)
- Layer opacity changes (affects alpha blending)

These are handled explicitly, not via automatic propagation.

## Drag-and-Drop Overlay Layers

Drag-and-drop uses overlay layers to provide visual feedback without triggering expensive cache invalidation.

### Architecture

```
composite order, one frame (back to front)
  Root Layer                   ← normal widget content
  panel B's layers             ← the TARGET's panel: its content layer, then its scroll views' ...
    Highlight Layer            ← inserted right after the last layer that paints the target
  panel C's layers             ← a panel in front of B: covers the target AND its highlight
  popups ...
  Ghost Layer (z=9999)         ← drag preview (70% opacity), above everything
```

**Components:**
- `DragManager` - Coordinates drag operations, creates the overlay layers and releases them when the drag ends
- `Draggable` mixin - Widgets that can be dragged (`get_drag_data`, `on_drag_start/end`)
- `DropTarget` mixin - Widgets that accept drops (`accepts_drop?`, `on_drop`)
- `GhostWidget` - Semi-transparent preview in ghost layer
- `HighlightWidget` - Drop zone highlight in highlight layer

### Performance Model

| Operation | Cost | Why |
|-----------|------|-----|
| Ghost position update | O(1) | Only `layer.bounds` changes, no re-render |
| Drop target enter/leave | O(1) + O(target subtree) once | The one highlight layer is re-placed (or hidden between targets), never recreated; the layers painting the new target are found once (again after a re-collect) |
| Drop target follow, per frame while a drag is active | O(depth) + O(layers) | The hit test is re-run at the still pointer (the tree may have moved under it); the highlight re-renders only when its target's visible rect, colour or opacity changed; the frame's layer list is the cached one with the highlight inserted - no re-collect, no re-sort |
| Drag start | O(1) | Create ghost layer + one render |

### Where the highlight composites

The highlight shows the target as the user sees it, so it follows two rules:

- **Only over what shows.** Its bounds are the target's `Widget#visible_bounds`: `viewport_bounds` cut by
  `Widget#ancestor_clip` - every ancestor's `clip_for` the target (a scroll view's viewport, a panel's
  interior, a popup's layer), up to the first overlay - the same clip its layers composite through. A target
  half scrolled out is washed on the half that shows; one entirely out has no highlight.
- **In the target's place in the stack.** The layer is not in the collected layer list. Each frame
  `render_all_layers` inserts it into a copy, directly after the LAST layer that paints the target - its
  containing layer plus every layer (primary and auxiliary) its subtree owns (`Layer#composite_anchor`
  names the target). So what covers the target covers the wash: a panel in front, a grid's sticky band, a
  popup above; and what the target contains lies under it, a scroll view's scrollbar inside it included.
  A new target re-collects and re-sorts nothing. While no layer of the frame paints the target, the
  highlight is composited nowhere - put on top instead, it would wash over whatever covers the target.

DragManager re-places the highlight in `follow_pointer`, which runs in `prepare_layout` before every render,
so a scrolled, closed or rebuilt-away target is handled before the renderer reads the anchor. A re-place does
not wake a frame by itself (the render trigger sums owned layers): today every re-place rides an event that
renders anyway. The wash is placed with the composite order's own rule (Widget#painting_layer, the target's
subtree layers), so a target in a sticky header cell is washed over the band, and a target holding a scroll view
in a grid cell under the header is covered by the header.

The ghost and highlight layers are OWNERLESS: in no tree, they survive rebuilds (the rebuild's orphan sweep
judges owned layers only), and DragManager releases them (`Layer#release`) when the drag ends.

**Key insight:** Ghost movement is O(1) because we only update `layer.bounds`:

```crystal
# In DragManager.update_ghost_position - O(1)
layer.bounds = Rect.new(
  position.x - @ghost_offset.x,
  position.y - @ghost_offset.y,
  layer.bounds.width,
  layer.bounds.height
)
# NO mark_needs_render! Layer content unchanged, just composited elsewhere.
```

### Why Overlay Layers?

**Problem:** If drop zones changed background color on hover, every hover would repaint the zone and everything
on it (a parent's damage repaints its children with it) - O(subtree) per hover.

**Solution:** Overlay layer with opacity:
- Drop zone background stays static (nothing on its layer changes)
- `HighlightWidget` renders on separate layer at 40% opacity
- `layer.opacity` applied during compositing (`sfml_renderer.cr` lines 298-300 for standard layers, lines 376-378 for viewport-cache layers)
- Result: O(1) visual feedback, no widget cache touched

### DSL Usage

```crystal
# Draggable item
draggable(data: TextDragData.new("Task A")) do
  hstack(padding: 8.0, background_color: blue) do
    text("Task A")
  end
end

# Drop zone
drop_zone(accept_types: ["text"], on_drop: ->(data, pos) {
  puts "Received: #{data.display_text}"
}) do
  vstack(padding: 8.0) do
    text("Drop here")
  end
end
```

### Customization

Override in `DropTarget` implementations:
- `highlight_color : Color` - Overlay color (default: blue)
- `highlight_opacity : Float64` - Overlay opacity 0.0-1.0 (default: 0.4)

## Damage Repaint

### The record and the diff (every layer)

A layer keeps a record of what its buffer holds - each painting widget's span, version and primitives - and
each pass compares the widgets with it. Where they differ (a widget moved, appeared, left, or draws something else) is
damage: those rects are cleared and the widgets meeting them repainted parent-first from their cached primitives,
each clipped to its parent. Nothing is captured, nothing is blitted: a hover costs no surface, no copy and no
readback (the GPU ledger, `GpuWork`). The walk that
diffs visits every widget of the layer once; the walk that paints visits only what the damage meets. Because the
record is compared by value, a rebuild that creates fresh instances repaints only what they draw differently, and
after a rebuild every layer is only asked for a pass (`mark_active_layers`). The rules, with their
enforcing symbols: RENDERING_LAWS.md, "A layer repaints damage". It is the one render path - every layer of every
owner: window content, panels, popups, a ScrollView's content layer (a matrix's chrome view's holds no widget;
asserted under `-Dverify_bounds`), sticky bands and scrollbar layer, a VirtualMatrix's content layer and overlays.
No widget keeps a surface: every surface is held by a live holder (a registered layer, a renderer's window, the
copy_within scratch) or released (the surface census, `src/rendering/surface_census.cr`, armed around every spec
example).

**The owner's flush runs before the gate.** `LayerRenderer#render_all_layers` runs an owner's `pre_render_flush`
once per frame, at the turn of its first layer and BEFORE that layer's gate (covered or not); the flush checks its own
state and returns false at once when nothing changed (an idle owner costs nothing), true when it ran work. No pass
flushes. The flush's marks - a matrix's held ink, deferred thumb scroll, sticky pass, fit; a
panel's coalesced resize relayout - so reach the gates of the owner's layers. `Layer.order_version` is sampled before
the flush and compared at the TAIL of every turn, whichever branch it took (pass, gate skip, hidden skip): a flush
that created layers has the list re-collected (new layers prepared, occlusion re-decided) before the next turn, the
last turn's included. Work a later owner's flush queues for an owner that already flushed waits for the next frame,
which its marks wake: an owner's flush moves only what comes after it (`-Dverify_bounds`' turn-region check).

**Pairing.** A pass pairs each widget with its entry of the pass before by its place in the layer's tree; for the
layer's top-level widgets the key is the owner's (`Widget#damage_key(child, index)`, by default the index). A
VirtualMatrix keys a content cell by the {row, col} of its merged region's canonical top-left (`@damage_keys`), so a
scroll repaints only the cells that entered or left; a miss falls back to the index and is counted. Its chrome
widgets (the rulers on the bands, the one widget of each overlay layer) pair by role, `(1 << 62) | role`
(`chrome_role_key`); a ScrollView itself on its scrollbar layer pairs by index.

**A VirtualMatrix's overlays are derived.** Its cursor and drag overlay widgets are `CachePolicy::Dynamic`: each one's
primitives node captures every input as a Source (the line and scroll Sources, cursor, flash phase, drag state,
highlight delta, theme, the caret and highlight digest the grid polls at the head of its `pre_render_flush`, and the
host's signal counters). Nothing marks them; a change re-derives the node, its enqueue wakes the frame, and the diff
repaints the band the overlay left and the one it drew. RENDERING_LAWS.md, "A VirtualMatrix's overlays are DERIVED".


**A scrolling content layer** (a ScrollView's, `viewport_cache`) repaints damage in its oversized BUFFER: the buffer
is viewport + 2 x cache_extent and holds content space from `buffer_origin` on, so every span is `paint_span` less
the whole-pixel origin (`LayerRenderer#damage_buffer`, the one helper that owns this case). A wheel step that stays
inside the buffer runs NO pass: the composite samples the buffer at the new `scroll_offset - buffer_origin`. The
scroll-only gate that makes this so: `Layer#scroll_offset=` marks no damage layer, the body gate
(`Layer#viewport_body_stale?`) compares a scroll-free content version and asks `viewport_fits_buffer?`, and a
ScrollView's own render enqueue (its scrollbar chrome) goes to its scrollbar layer, not its content layer. When the
viewport leaves the buffer, the pass RECENTERS it: the buffer's pixels MOVE by the origin's change
(`RenderBackend#copy_within`), the record moves with them, and only the strips the move uncovered are damage; a jump
of at least the buffer is whole damage. A pass still visits every widget of the layer once (the diff), O(content), as
a panel's does. A VirtualMatrix's LINE RESIZE moves the buffer past the line the same way (`ResizeShift`, consumed by
`damage_buffer` on every exit: moved on a trusted record with neither a reset nor a recenter - the region past the
line's old trailing edge by the delta, the record's entries there with it, the line and the uncovered strip repainted
- else dropped, and the diff repaints the moved cells).

**The move's scratch** (CrSFMLBackend). A GPU texture cannot be drawn into itself, so `copy_within` goes through a
scratch render texture: the buffer drawn into it shifted, then drawn back clipped to the destination - two
full-texture blits, never a partial `texture_rect` sample (whose bottom-up FBO texture needs a flip). Its lifetime:
ONE per process (`CrSFMLBackend.move_scratch`), not one per backend - render textures are what SFML's GL-context
failure grows with; made on the first move and grown, never shrunk, each dimension on its own - so it ends as the
largest WIDTH by the largest HEIGHT of any buffer moved (a 4000 x 300 buffer and a 300 x 4000 one leave a
4000 x 4000 scratch). A content buffer is its viewport + 2 x cache_extent (200 px) per axis, so the scratch is
bounded by (widest viewport + 200) x (tallest viewport + 200) x 4 bytes - about 11 MB for viewports up to a full-HD
window; kept until the
process ends (a backend's dispose does not release it - an equal-sized survivor would only make it again); one it
outgrew is destroyed through the reaper (`drain_reaper`, at the frame boundary). A bare render texture - SFML's means
to a move, which the move's definition already counts (`GpuWork.note_move_submissions`): no backend, no surface. It is drawn only
inside a move, on the render thread, and is a render texture with SFML's context of its own, so no window owns it:
a window closing does not take it along. The web flavour's move is crymble.js' self-copy through its one scratch
canvas (grown, never shrunk); headless, a row memmove.

### Whole damage

```crystal
def render_damage(layer : Layer, backend : RenderBackend)
  entries = record_damage_entries(layer, ...)       # one walk: each painting widget, its span, what it shows
  damage = if record.nil? || !record_trusted?(record, layer, backend)
             [whole]                                # the buffer is not what the record describes
           else
             damage_between(record, entries, extent) # where the record and the widgets now differ
           end
  merge_damage(damage, whole).each do |rect|
    backend.clear_region(rect, layer.background_color)
    paint_damage(entries, rect, layer, backend)     # parent-first, each within what it shows
  end
  layer.damage_record = DamageRecord.new(backend, layer.background_color, extent, entries, ...)
end
```

The WHOLE layer is damage when the record cannot be trusted (`LayerRenderer#record_trusted?`): no record (a first
pass, a new surface), another surface than the one it describes, another background than it was painted on, or a
requested clear (`needs_clear`, `mark_needs_clear_and_render`). The layer background is pulled live from its owner
(`compute_background_for_layer`) and read outside any capture, so a `Theme.set` marks nothing for it:
`Layer#background_stale?` compares it by value with the record's - the first term of `needs_render?` - and the pass's
`record_trusted?` turns it into whole damage. The render trigger sees it through `content_rev`'s monotone
`@background_rev` (RENDERING_LAWS.md, "Buffers and caches").

A layer keeps no set of dirty widgets: `Layer#mark_needs_render` names no widget, it only requests a pass,
and the pass diffs the record against EVERY widget. So no mark can be lost - a layer covered while it needed a pass
diffs everything when it is revealed - and a parent's damage repaints its children with it (they are painted after
it in every damage rect: RENDERING_LAWS, "A parent that repaints takes its children with it").

### The Version-Keyed Fast Path

Inside the diff, a per-widget **version gate** decides whether a widget is damage at all. Each widget exposes a primitives version (its cached node's version TOKEN - a new one whenever the fold of its
`local_rev` and every auto-captured dependency moves, and on every recompute; REACTIVITY.md). A widget whose
version is unchanged
since the last pass (same object, same span, same shown part, same foreground) is no damage: no `to_primitives`, no
paint - its cached primitives are drawn again only where another widget's damage rect meets it. This is the
render-side counterpart of the frame trigger described in `REACTIVITY.md`: identity by version, never by deep
comparison (a rebuild's NEW instance is compared by its primitives' value, since its version is its own).

### viewport_cache Layers: the Body Gate

A `viewport_cache` layer (a ScrollView's content, a VirtualMatrix's content) repaints damage in its buffer (above): a
pass diffs every widget against the record and repaints only what changed; scrolling is *spatial coherence* (the
composite resamples the buffer, a recenter moves it), distinct from a value edit, which is *dependency freshness* -
see the "two orthogonal axes" section of `REACTIVITY.md`.

**Layer-level gate.** The diff pass is itself O(content) — cheap per cell, but not free when a maximized matrix is
dragged and a frame fires per mouse-move. So a `viewport_cache` layer runs the pass **only when its content could
have changed**: `Layer#viewport_body_stale?` gates it on a per-layer scroll-free version (`content_rev` less
`scroll_rev`: `clear_rev + render_rev + background_rev + Σ widget `primitives_version``) plus the push flags
(`needs_render?`/`needs_clear` - a resize move marks its layer), `size_changed?`, and whether the viewport still fits
the buffer at its origin (a recenter due). Crucially it
**excludes `position_rev`**: a WindowPanel *drag* bumps only the layer's composite position, and the
unconditional composite already re-blits the cached buffer at the pulled `bounds` (`compute_bounds_for_layer` →
`absolute_bounds`, live parent chain, less the enclosing scroll). So a position-only frame skips the whole pass — the matrix drags as a
pure composite, exactly like a button panel (this was the fix for a ~90%-CPU maximized-drag). `content_rev` is
the same per-layer sum `frame_aggregate_rev` folds for the render trigger (minus `position_rev`), so trigger
and gate cannot drift; the stamp of "what was last rendered" lives in `clear_render_state`.

> **PRECONDITION — change must move a version, not just a per-frame poll.** The gate assumes appearance
> changes move a *version* (as the RULE below already requires). Two concrete traps:
> - A `CachePolicy::Never` widget that repaints on an external clock (its `primitives_version` does **not**
>   move per frame) placed **directly on a `viewport_cache` layer** would freeze between content changes.
>   Today none exist there (the drag ghosts are the only Never widgets, on their own layer; a grid's cursor
>   overlay is Dynamic and derived, its flash a Source); a future one must force `needs_render?` on its layer
>   each tick, or live on a non-`viewport_cache` layer.
> - A `MatrixAdapter` whose `start_frame`/`cell_read` change-poll is the **only** notice of a value change
>   (a derived / background-recomputed cell with no version bump) is polled only on a content-rendering
>   frame, so its change-flash is deferred across a pure drag until release. Embrace's flashes are
>   reactive-driven (they move a rev → `content_rev` → the layer wakes), so this is latent, not live; bump a
>   version if a poll-detected change must animate mid-drag.

## Cache-Coherency Contract (what invalidates what)

Cache garbling is almost always a **missing invalidation**: a value changed, but the signal that should
have re-rendered the cache depending on it was either never sent or sent on the *wrong channel*. This
section is the single "what invalidates what" reference, so a widget author picks the right channel.

### The caches

| Cache | Holds | Owned by |
|-------|-------|----------|
| **A1 primitives** (the primitives node) | the widget's DrawPrimitives at (0,0) origin | every widget |
| **A2 damage record** (`Layer#damage_record`) | what a layer's buffer holds: each painting widget's span, shown part, version, primitives | every layer |
| **A3 layer texture** | the composited layer | layer-owning widgets |

> **Testing note:** a widget keeps no surface, so "did this cell paint?" is a `get_pixel` on the **layer buffer**
> or the window, or its entry in the layer's damage record. The renderer's per-frame **disposition**
> (`widget_disposition(cell)` → `:rendered`; `nil` = not painted this frame) is recorded where a damage pass draws
> a widget's primitives - so it says "a damage rect met it", not "it is on screen".
>
> **Re-render after a cull.** The pixels are the oracle: a cell that left the record has its old rect repainted
> as background on every backend, so a dropped cell shows - compare the window against a fresh render.
>
> **Border pixel-parity:** a damage pass draws a cell's primitives at a *buffer offset*, the cv oracle's fresh
> render likewise, so a border must render the same at any offset. It does, because nothing skips an edge:
> `draw_rect` draws all four edges INSIDE bounds, which is the shape `CrSFMLBackend#draw_rect` produces (four
> filled rects). An edge on the clip boundary is inside the scissor and IS drawn; an edge genuinely outside is
> removed by the ordinary clip.
>
> Its edges are fills: the headless `draw_rect` paints its four edges as four `fill_rect`s, `width` thick (centre
> coverage, as every fill), as CrSFMLBackend and the web backend do; a window-direct DrawRect draws through the same
> backend op (one dispatcher, `RenderBackend#execute_primitive`).

### Two kinds of signal — and the trap

There are exactly two ways to mark a cache stale, and they are **not** interchangeable:

- **PERSISTENT — a version bump.** A widget's `primitives_version` is its Cached-node version for a rendered
  Dynamic widget (auto-capturing content/theme/zoom), falling back to the residual
  `primitive_cache_rev = content_rev + layout_rev` otherwise (theme/zoom reach the residual via the node or a
  rebuild; the global `theme_rev` counter was deleted). It is a *value*, so it survives until the widget is
  actually re-rendered. You raise it by **reading a `reactive_property` getter in `to_primitives`**
  (content/theme/zoom auto-capture → content_rev) or by **`mark_needs_layout`** (size/structure → layout_rev).
- **TRANSIENT — a render request.** `Layer#mark_needs_render` requests a pass of the widget's layer (its mark
  is **swept by `clear_render_state` at the pass's end**); it keeps no set of widgets.

**THE TRAP.** The pass diffs every widget against the record and repaints only an entry whose version,
primitives, foreground or span changed. So a transient `mark_needs_render` that moves no version and changes no
output is **silently dropped**: the pass runs, and finds nothing to repaint. The widget keeps its stale pixels.

> **RULE:** an *appearance* change for anything on a layer (a VirtualMatrix's content among them) must
> move a **version** (`primitive_cache_rev`) — express it as a `reactive_property` read in `to_primitives`, or as
> `mark_needs_layout` for size. Never rely on `mark_needs_render` alone there.
>
> *Worked example:* a grid cell's selection highlight toggled via `mark_needs_render` repainted fine in a
> normal panel but never updated in the matrix viewport — the version-gated diff ignored the request.
> Routing the highlight through a versioned (reactive) field fixed it.

### What invalidates what

| You changed… | Send… | Channel | Cost |
|--------------|-------|---------|------|
| paint content (color, text, …) | read a `reactive_property` getter in `to_primitives` | content_rev — **persistent** | O(1) re-render |
| theme / zoom | *(automatic)* `Theme.theme_rev` / `FontSizing.zoom_*` | theme_rev / zoom_rev — **persistent** | O(visible) |
| a layer's background (`Layer#background_color`, pulled: a theme swap, `background_color=`) | *(automatic)* `Layer#background_stale?` compares it with what the buffer was painted on | the gate's first term (`needs_render?`) + content_rev's `@background_rev` — **persistent** | O(layer): whole damage |
| structural state not backed by a `Source` (focus highlight, drag/reflow) | `mark_needs_render` | a pass request — **transient**: repaints only output that changed | O(walk) |
| a field a measure reads (`reactive_property`) | *(automatic)* its layout readers are told | layout_rev of each widget re-laid out — **persistent** | O(what moved): the widget, its askers while an answer moved |
| structure | `mark_needs_layout` | layout_rev — **persistent** | O(n) layout |
| position only (drag) | set `layer.bounds` | composite | O(layers) |
| widget hidden / collapsed | `zero_bounds!` | releases the cache | O(subtree) |
| DSL rebuild (`app.rebuild`) | — | per-layer **content-staleness**: after layout repopulates `layer.widgets`, the renderer's `mark_active_layers` requests a pass on every layer: its diff is the assessment (the reconciled `Layer` carries its record; the new instances pair by place and compare by what they draw). | O(walk) per layer per rebuild; **0** repainted pixels for an unchanged layer, the changed rects for a changed one |

### Footprint vacate: release the whole subtree

When a widget leaves the visible area (TreeNode collapse, hide), `zero_bounds!` zeroes its bounds **and
recurses into the whole subtree**, dropping every descendant's cached primitives. A walk discovers widgets by
their *bounds*; if `zero_bounds!` cleared only the top node, a grandchild would keep stale bounds and primitives,
and a walk that reached it some other way would record it again - a ghost.

> *Worked example:* collapsing a TreeNode inside a ScrollView left its children for one frame, then a stale
> copy re-appeared — the collapse had released only the top node's pixels, not the subtree's.

### Note on off-buffer paints

An earlier hypothesis held that a widget partly outside its layer buffer could paint-skip and leave a stale
strip. It was tested and **refuted** — the renderer *clips*, it does not skip — so there is no off-buffer
special case to guard. The coherency hazards that remain are the two above: the wrong signal *channel*
(transient vs persistent) and an *incomplete footprint release*.

## Backend Lifecycle: One Owner, Release Is Real

A render backend (a layer's surface, or a scratch) holds a native payload under SFML - a RenderTexture - so
dropping the reference frees nothing. The rules:

- **`dispose` releases.** It is abstract on `RenderBackend`: the inherited no-op it replaced is what
  let every "release GPU memory" call site free nothing for months (d8bdd09).
- **The setter is the release point.** `Layer#backend=` releases the backend it replaces - nil included - and
  drops the damage record that described it, so no path drops one without freeing it (a zoom step, a ScrollView
  exit, a tab switch, a resize, recovery: each used to strand surfaces). `spec/core/backend_release_on_drop_spec.cr`
  asks each path, both ways (nothing unreachable unreleased, nothing reachable released).
- **No other holder.** A widget keeps no surface (a damage record names widgets and their primitives, never a
  surface), and every surface is held by a live holder - a registered layer, a renderer's window, the copy_within
  scratch (`CrSFMLBackend.move_scratch`) - or released: the surface census (`src/rendering/surface_census.cr`; the
  spec hooks arm it
  around every example and prints `[surfaces] stray surfaces: N` at exit, `tools/parallel-spec.sh` fails a run on
  any). A layer
  resize creates the new surface, blits the old one into it, THEN assigns - so the old one is read before it
  is released.
- **Destruction happens at one point per frame.** `CrSFMLBackend#dispose` only enqueues; the
  renderer drains the queue after `window.display` (`sfml_renderer.cr`, `CrSFMLBackend.drain_reaper`),
  where no layer's RenderTexture is the active target. Destroying mid-render - while another layer
  is bound - disturbs the GL state SFML tracks; a finalizer-driven destroy crashed exactly so.
- **Use after release raises.** Anything touching the payload of a disposed backend raises
  `DisposedBackendError`; size and counters stay answerable (`spec/rendering/disposed_backend_contract_spec.cr`).
  The frame rescue re-raises it rather than recovering, so it is never swallowed.
- **Teardown reaches every backend.** `dispose_subtree` walks `@children` - a VirtualMatrix's cells are its children,
  and it releases them first (`VirtualMatrix#leaving_for_good`, through its one cell-leave, so an adapter can hand
  them to the next matrix); widgets listed only by a layer are released by `Layer#release` - from
  `Layer.cleanup_orphaned_layers` for an owned layer whose owner left the tree, from DragManager for its own two -
  once unreachable (`spec/core/layer_hosted_backend_release_spec.cr`).
- **A raising hook ends no release.** In `App#release` and a terminal leave (`Widget#leave_for_good`: a closed
  overlay, a replaced root) every step that runs an app's hook is attempted (`CrymbleUI.attempt`,
  src/core/attempt.cr): each widget told it leaves (`Widget#notify_leaving_for_good`; a grid's own leave detaches
  every cell whole, whatever the commit of an open edit raised - `VirtualMatrix#destroy_active_cells`), the dispose
  walk (each widget's `release_own` - a window's closes its overlays one by one - and each child's walk), each layer's
  release (`Widget#leave_for_good`) and each widget on it (`Layer.release_unreachable_widgets`; the layer leaves the
  registry all the same), each app's release (`TestRenderer.release_rendered_apps`). A layer's release runs app hooks
  too: a child an app took out of a layer's owner (a LayerBox's child, a ScrollView's content) stays on that layer,
  not dead, until the next layout, and a terminal leave before it disposes the child there. The first failure is
  raised after the last: whatever an app's hook raised, the tree is told once, dead, and nothing of it stays
  registered (`spec/core/app_release_spec.cr`, "a step raising"). Not yet so: a rebuild's discarded tree and its
  orphan sweeps (`Layer.cleanup_orphaned_layers`, `Layer.cleanup_orphaned_widgets`), a Menu's closed items.

**The trade.** A holder of a backend that this section does not know about - something keeping one across a
call that may replace it - is now a use after release, which raises `DisposedBackendError` and is never
recovered from: a crash where there used to be a silent leak. Re-read a backend through its owner; never
keep one. Under SFML a recovered frame's releases are queued and drained after its own display (unless that display
raised; see GRACEFUL_DEGRADATION.md).

## `buffer_origin` Reader/Writer Invariant

`viewport_cache` layers carry a `buffer_origin : Vec2` that records which content coordinate sits at the
buffer's top-left corner. Render and composite both subtract this offset — if they ever observe different
values the entire viewport appears shifted. The invariant is enforced by a single-reader /
single-production-writer seam in `src/core/layer.cr`:

- **One reader**: `Layer#viewport_sample_origin` (`layer.cr:218`) — pure method that computes the
  integer sample position `(scroll - buffer_origin).to_i` for the live compositor and the cv instrument.
  Every composite pass calls this; no other site reads `buffer_origin` directly.
- **Private writer**: `Layer#write_buffer_origin` (`layer.cr:175`) — the only assignment to
  `@buffer_origin`. Under `-Dverify_bounds` it asserts the value is whole-valued (a fractional origin
  produces a 1px render/composite seam).
- **One production writer**: `Layer#recenter_origin!` (`layer.cr:270`) — the sole external entry point
  for recenter operations. All `viewport_cache` recenter and first-render sites funnel through this; it
  calls `write_buffer_origin` and asserts the resulting origin fits the buffer under `-Dverify_bounds`.
- **Pure computation**: `Layer#compute_buffer_origin` (`layer.cr:235`) computes a candidate whole+fitting
  origin given scroll and buffer dimensions but **never writes** `@buffer_origin`.
- **Test seam**: `Layer#set_buffer_origin_for_test` (`src/testing/test_only_api.cr`) — the only non-production writer,
  used to position the buffer at an arbitrary offset in isolation without triggering a full recenter.
- **Deleted**: `quantized_buffer_origin` no longer exists; its quantization logic was absorbed into
  `compute_buffer_origin_axis`.

`Layer#assert_composite_fits!` (`layer.cr:195`) guards the invariant at composite time: both the SFML
renderer and the TestRenderer call it after computing the sample position, and it raises under
`-Dverify_bounds` if the sample differs from `(scroll - buffer_origin).to_i` — catching any divergence
between what the renderer wrote and what the compositor reads.

## Coordinate Systems

Three coordinate systems that must be kept distinct - and, below a `fitted`, a fourth that only three walks
cross (see "A scaled subtree" below):

### Absolute Coordinates (widget.bounds)

```crystal
window = Window.new(800, 600)
  panel = WindowPanel.new(100, 100, 200, 150)  # x=100, y=100
    button = Button.new("Click")

# After layout:
window.bounds  = Rect(0, 0, 800, 600)
panel.bounds   = Rect(100, 100, 200, 150)     # Absolute position
button.bounds  = Rect(110, 130, 50, 24)       # Absolute position
```

**Used for:**
- Layout calculations (parent → child positioning)
- A layer's CONTENT rect (`Layer#content_rect` - the origin its widgets are painted from)

These are CONTENT-space positions. They are the same as window positions only while nothing
between the widget and the root scrolls — see the next section before using them against a
cursor.

### Window Coordinates (`widget.viewport_bounds`) — what meets the cursor

A widget inside a `ScrollView` does NOT move when the view scrolls: it keeps its laid-out
position and the LAYER composites shifted, which is the whole point of `viewport_cache`
(one bounds change instead of a re-layout of the content). So for such a widget
`absolute_bounds` is where it WOULD be at scroll 0, and

```
painted position = absolute_bounds - scroll_offset        # the renderer's own rule, per layer
```

`Widget#viewport_bounds` is that painted position: one parent walk, asking each parent how much
it shifts the child below it — `Widget#paint_shift_for(child)`, which is zero by default. At
scroll 0 it equals `absolute_bounds`, so it is always the safe one to ask.

**Scrolling is not a ScrollView privilege**, which is why the walk asks a hook instead of naming
a class:

| scroller | shifts | holds still |
|---|---|---|
| `ScrollView` | its content widget, by `scroll_offset` | its scrollbars |
| `VirtualMatrix` | its content cells, by `scroll_offset` | its sticky cells - it MOVES them (their bounds hold the scroll), so they shift by nothing |

A matrix keeps its content cells' laid-out bounds and paints them shifted exactly as a ScrollView does —
measured: a cell stays at x=143 while the matrix scrolls 46 → 60 — so anything anchored to a cell
(a cell editor's dropdown, a ghost, a highlight) needs this too. Teaching the hook to a new
scroller is the whole integration.

**The rule has two halves, and the second is what keeps the first from being a discipline
everyone must remember:**

1. **A widget always sees points in its own space.** `hit_test` had always worked that way
   (`ScrollView#hit_test` converts for its content); delivery does too, so the line
   every handler writes — `point - absolute_bounds` — is right by construction, scrolled or not.
   The conversion lives where points are delivered — `App`'s four dispatch sites and `DragManager`'s
   two drop-target hooks — always via `Widget#to_content`.
2. **Anything that LEAVES the widget tree works in window space** — a ghost, a drop highlight, a
   popup, a menu position — because it is drawn by the window, not by the scrolled layer. Those
   convert outward, explicitly, with `Widget#to_window` / `viewport_bounds`.

`to_content` and `to_window` are inverses over the same walk, so there is no third rule to get
wrong. Concretely:

| consumer | space | how |
|---|---|---|
| `ScrollView#hit_test` | converts the POINT inward | `point + scroll_offset`, then asks its content's own `hit_test` |
| mouse handlers (`on_mouse_down/move/up/wheel`) | receive the widget's OWN space | `App` converts with `widget.to_content(point)` before delivering |
| `on_right_click_handler` | window | `to_window(point)` — the handler exists to place something on the screen |
| drop-target hooks (`on_drop`, `on_drag_over`) | receive the target's OWN space | `DragManager` converts with `target.to_content(point)` before delivering |
| a `DropZoneBox`'s `on_drop_handler` | window | `to_window(point)` — like a right-click handler, it exists to place something on the screen |
| drop-target hit test | converts the POINT inward | `root.hit_test(point)` (`drag_manager.cr#find_drop_target`), as a click finds its widget |
| drag ghost | converts the WIDGET outward | `viewport_bounds` (`drag_manager.cr`) |
| drop highlight | converts the WIDGET outward, then clips | `visible_bounds` (`widget.cr`): `viewport_bounds` cut by `ancestor_clip` |
| every popup (a combo's list, a menu's dropdown, a context menu, the DSL's `popup(x:, y:)`) | window | `PopupPlacement` (`popup_placement.cr`): an anchored popup is placed from its anchor's `viewport_bounds` - below it if it fits, else on the side with more room, then clamped into the window's rect at the origin; a targeted one at its target, clamped into where its parent is drawn, then into the window. The popup places itself on every layout (`Popup#placed_position`) and follows its anchor every frame (`Window#follow_anchors`, from `App#prepare_layout`: a scroll moves an anchor without a layout) and when its host is laid out outside the window's pass (the host's `perform_layout` calls `follow_anchor`). It lives exactly while its anchor is in its window's tree, acts and is in view (the close rule, `Window#follow_anchors`; an anchored popup is an overlay); every close is `Window#remove_overlay`, which tells the anchor first (`Widget#popup_closing`); across a rebuild it goes on from the anchor's successor (`App#carry_popups`, `Widget#popup_carried`) |
| a layer's content rect | content | `compute_bounds_for_layer` → `absolute_bounds` (never `viewport_bounds`): `Layer#content_rect`, the origin its widgets are painted from - see below |
| a layer's bounds | converts the LAYER outward | `Layer#bounds` = `(content_rect.position - owner.enclosing_scroll, Layer#size)`: where it composites onto the WINDOW (`size` = `content_rect.size * render_scale`) |
| a layer's composite clip | window | `owner.ancestor_clip`, through `LayerRenderer#composite_region` - see below |
| foreground primitives | buffer space | `paint_span(layer, content_rect, abs)` minus `buffer_origin` — the same rule the widget's own primitives use (unscaled) |
| a scaled child (inside a `fitted`) | crosses only by the three walks | `viewport_bounds`, `to_window`, `to_content` apply `scale_for`; its `absolute_bounds` is pre-scale - see "A scaled subtree" |
| Tab order / arrow navigation | painted | `viewport_bounds`: "the next one down" is a statement about the screen |
| `VirtualMatrix#drag_ghost_bounds` | asks the placed cells | `viewport_bounds.position + painted_rect(drag box)` - where the box is painted (its visible part) |

Mixing the two costs exactly the scroll amount, and the symptom names the culprit: an overlay
that is correct at the top of a list and drifts further down the further you scroll. That was the
2026-09 arc — the drag ghost and the drop highlight were built from `absolute_bounds`, so dragging a
field in a scrolled config panel put the ghost hundreds of pixels below the cursor and
highlighted the wrong row (it never showed up while the only draggables lived in unscrolled
panels). The same walk found the combo popups, which opened at the unscrolled position AND took
the flip-above decision there. A VirtualMatrix cell editor is NOT affected: its parent chain is
the matrix alone, so the two spaces coincide.

### A layer inside scrolled content: painted in its owner's space, composited where drawn, clipped by its scrollers

A layer owner can sit in scrolled content - a ScrollView in a ScrollView, a grid in a ScrollView, a LayerBox in
a panel's stack. Its layer has two rects, and each side of the pipeline uses its own:

| | rect | who uses it |
|---|---|---|
| `Layer#content_rect` | the owner's rect in CONTENT space - what `compute_bounds_for_layer` returns (`absolute_bounds`-based for every layer owner, the rect set on the layer for a plain widget's; a WindowPanel's and the Window's rects are the same in both spaces, nothing above them scrolls - for a panel asserted under `-Dverify_bounds`; the Window is the root) | RENDER: widgets are painted at `abs - content_rect` (+ `buffer_origin`); a damage pass's spans (less `buffer_origin` in a viewport_cache buffer) |
| `Layer#bounds` | `(content_rect.position - owner.enclosing_scroll, size)`: WINDOW space | COMPOSITE: where the buffer is blitted; occlusion; the drop highlight's place |
| `Layer#size` | the extent in buffer and window pixels: `content_rect.size * render_scale` (just the content size when unscaled) | readers of the layer's pixel extent - the backend size, the layer clip, culling - no scroll walk |

An ancestor's scroll therefore changes nothing in the buffer - it only moves the composite - and a repaint
paints the content where it is laid out. Unscrolled, both rects are one, so an unscrolled scene renders exactly
as before. The origin is stated in content space, never recovered from the window rect: `(a - s) + s` loses the
last bit for some values (`scrolled_layer_space_spec`, "render origin exactly").

**The composite clip is declared per child**, like the shift: `Widget#clip_for(child)` (window space, nil for no
limit) - a layer owner clips its children to its primary layer's bounds; a `ScrollView` clips its content child
to its viewport and not its own scrollbars; a `VirtualMatrix` clips a cell to the layer painting it and not its
chrome ScrollView; a `WindowPanel` clips to its interior. `Widget#ancestor_clip` intersects them along the parent
chain - all four sides, every depth. Both walks (`enclosing_scroll`, `ancestor_clip`) STOP after an overlay: a
popup places itself in window space and is clipped by nothing above it, wherever it is parented.

`LayerRenderer#composite_region(layer, bounds, clip, ...)` turns that into whole device pixels - the one rule for the
SFML composite, the headless composite and `capture_composited_frame`: an edge the clip does not reach keeps the
unclipped arithmetic (`snap(bounds)`, `cover(extent)`); a clipped left/top edge moves both the destination and
the source sample; a clipped right/bottom edge shortens the extent. The viewport-cache sample is asserted on the
unclipped rect.

A layer COUNTS as what it shows (`shown_rect`: bounds cut by the clip): occlusion compares shown rects, so an
opaque layer is never credited with covering what its clip cut away. A layer showing nothing is skipped - asked
at ITS turn in the render loop, after the flushes of the layers before it (an owner's flush runs at its first
layer's turn, before that layer's gate), so a layer a flush reveals - a panel's deferred resize layout, a grid's scroll - is painted in the
frame it appears. Under `-Dverify_bounds` each rendered layer's shown rect at the composite must equal the one it
had after its turn (`LayerSpaceError`).

A flush may also change the composite SET - a grid attaching cells that own layers, or detaching them, a cell's
open list closing with it - which the layers announce themselves: joining or leaving the registry bumps
`Layer.order_version` (`Layer#register` / `#unregister`). At the tail of that turn (whichever branch it took) the loop re-collects the
frame's list (`collect_frame_layers`: the composite order, the ghost, the drop highlight) and turns every layer it
has not yet visited, WHEREVER it sorts; the new layers are
prepared (a backend, the size checks) and occlusion is decided again. Occlusion is decided before the loop and
re-asked: at a covered layer's turn (a flush before it may have moved what covered it), and once the flushes are done
for a layer still skipped as covered (its occluder sorts after it, so it flushes after its turn) - which then gets
its turn. A layer is rendered at most once a frame. A layer owner is painted only in the layers it owns, never into
a layer it merely stands on (a grid cell that is a ScrollView stands on the grid's content layer).

Pinned by `spec/rendering/scrolled_layer_space_spec.cr` (headless) and the parity sweep's window-composite
scene `scrolled_layer_space` (`src/testing/scrolled_layer_space_scene.cr`, run by
`spec/autotest/sfml_parity_autotest.cr` in SFML, window and capture, and by its headless twin in that spec); a layer owner
INSIDE a grid cell by `spec/widgets/virtual_matrix/layer_owning_cell_spec.cr` and the loop's re-collect and re-asks by `spec/rendering/flush_changes_composite_spec.cr`.

### A scaled subtree (`fitted`): one factor, about the child's origin

`fitted { }` (`src/widgets/fitted.cr`) draws its one child uniformly scaled into the box it is given: the child is
laid out with no limit on either axis (its natural size `N`), and drawn at `f` = the smallest of `max / N` over the
axes the box bounds (none bounded: 1; a bounded max of 0: 0) into a layer the fitted owns. Nothing inside knows.

The factor has ONE owner, pulled - `Layer#render_scale` asks `owner.compute_scale_for_layer` (1.0 for every other
owner), as `content_rect` asks `compute_bounds_for_layer`. The centre of the scale is the layer's content origin
`C` (the child's `absolute_bounds` position, centred in a box larger than the image):

```
buffer coordinate of a content edge e = (e - C) * f
window coordinate                     = (C - owner.enclosing_scroll) + (e - C) * f
Layer#size                            = content_rect.size * f
Layer#bounds                          = (C - owner.enclosing_scroll, Layer#size)
```

Painting: every paint path asks `LayerRenderer#paint_span(layer, c, start, len)` per axis for a widget's
layer-local origin and device span. Unscaled it delegates to `round_to_layer_pixels` / `device_pixel_span`
(bit-identical to before); scaled it floors both scaled EDGES, so siblings that share an edge share its pixel. The
widget's primitives are scaled by `f` about its own origin (`DrawPrimitive#scaled` per struct, through
`DrawPrimitive.scaled_primitives` - the same array at 1.0); a covering fill (`FillRect#covers`, from
`fill_background`) becomes the device span itself; text is rasterised at `size * f` (crisp), and dropped below one
pixel.

Mapping: the scale is declared per child, like the shift and the clip - `Widget#scale_for(child)` - and applied by
the three walks that cross a boundary: `viewport_bounds` (the rect accumulated so far maps about the scaled child's
position, its size times f), `to_window` (`Widget.scale_about`) and `to_content` (`Widget.unscale_about`; at f == 0
every point maps to the origin, so a captured drag while the window collapses hands its handler a finite point).
`Fitted#hit_test` answers nil outside its box and in the letterbox (what lies behind takes the click), and hands
the child the unscaled point. A descendant's `absolute_bounds` is pre-scale: it means nothing to any ancestor.

`enclosing_scroll` is only the ADDITIVE part of the crossing and asserts it is never asked below a scale. No layer
owner may stand inside a fitted (its layer would composite at an additive position that does not exist): the
fitted refuses one on every layout, before laying the child out, naming it, where it is and what to do - and the
assertion is the backstop if one slips past (its `Layer#bounds` asks `enclosing_scroll`). A viewport_cache layer
being scaled is asserted at `render_layer`'s entry.

A factor change (`Fitted#apply_scale`) marks the layer for a clear and a render (`mark_needs_clear_and_render`): the
record is not trusted, so the pass is whole damage at the new device size - as a zoom change does. A live resize
therefore repaints the layer whole each frame - inherent, every span changes. The factor is a reconciled property, so a rebuild that keeps it re-scales
nothing.

Layout: the fitted's size is its constraints applied to `N * f`. In a tight slot (a window's single child, an
`expanded(fill_area: true)`) it fills and centres the image; in a loose one it takes `N * f` and its parent places
it, flush at the slot's start. It never skips its own layout (a layer owner), and it fills its binding axis, so an
ancestor whose extent comes from it fills too and none takes the relaxation skip on a grow of that axis. Its
minimum intrinsic size is 0 (a scaler has no smallest acceptable size; the inherited default would make a window
panel floor at the image's height-bound width). `-Dverify_bounds`'s containment check exempts it
(`Widget#contains_children?`): its child's laid-out rect may exceed it, what is painted does not.

Known limits: popups and dropdowns opened from inside open at natural size (they mount into `Window.overlays`,
anchored at the scaled `viewport_bounds`); a DrawCircle outline stays 1px; text bearing offsets are computed at
natural size (~1px at a large factor); a text whose natural width changes moves the factor (keep its length
constant); Ctrl+zoom inside a filling fitted is cancelled by the fit; nothing that owns a layer inside.

Pinned by `spec/widgets/fitted_spec.cr`, `spec/widgets/fitted_cv_spec.cr` (cached vs immediate under
the cache-coherency gate), and rows in `spec/rendering/window_space_containment_spec.cr` and
`spec/rendering/scroll_space_sweep_spec.cr`.

### Widget-Local Coordinates (primitives)

```crystal
# Button.get_primitives() returns primitives at (0,0) origin
button.get_primitives(button.bounds)
  → [
      FillRect(bounds: Rect(0, 0, 50, 24), color: bg_color),
      DrawText("Click", Vec2(5, 5), color: text_color)
    ]
```

**Why widget-local?**
- Primitives can be cached and reused when widget moves
- Just update layer.bounds, primitives don't change!
- This is how drag works without re-rendering

### Coordinate Translation (Rendering)

```crystal
# Layer renderer translates widget-local → layer-local
def execute_primitive_on_backend(
  primitive, backend,
  widget_x, widget_y,    # Widget absolute position
  layer_x, layer_y       # Layer absolute position
)
  case primitive
  when FillRect
    # Primitive coords are widget-local (0,0 origin)
    # Translate to layer-local coords
    bounds = Rect.new(
      primitive.bounds.x + widget_x - layer_x,  # To layer-local
      primitive.bounds.y + widget_y - layer_y,
      primitive.bounds.width,
      primitive.bounds.height
    )
    backend.fill_rect(bounds, primitive.color)
  end
end
```

**Example:**
```
Widget at absolute (110, 130)
Layer at absolute (100, 100)
Primitive at widget-local (0, 0)

Layer-local position = 0 + 110 - 100 = 10
                       0 + 130 - 100 = 30

So primitive renders at (10, 30) within layer texture
```

**The formula above is COMPLETE ONLY for a layer whose buffer is the viewport.** A
`viewport_cache` layer's buffer is larger than the viewport and starts at `buffer_origin`
(negative by the cache extent, e.g. -100), so the full rule has a third term:

```
non-viewport_cache: buffer position = abs - layer.content_rect
viewport_cache:     buffer position = abs - layer.content_rect - buffer_origin
scaled (a fitted):  buffer position = (abs - layer.content_rect) * render_scale     # both EDGES snapped
```

The first two are what `LayerRenderer#paint_span` computes for an unscaled layer (it delegates to
`round_to_layer_pixels` / `device_pixel_span`); the third is its scaled form - see "A scaled subtree (`fitted`)"
above. A viewport_cache layer is never scaled.

`scroll_offset` does NOT appear here, and that is the point: the buffer stores CONTENT, and the
COMPOSITE step is what applies the viewport transform (`scroll_offset - buffer_origin`). Painting
is content space; only compositing knows where the viewport currently is.

The first term has one owner, `LayerRenderer#paint_span` — use it, do not re-derive it (it is the scaled form
below a `fitted`); every paint path then subtracts the buffer origin as whole pixels, AFTER paint_span
(`LayerRenderer#damage_buffer`'s shift). `buffer_origin` is `Vec2.zero` off the viewport_cache path (its single
production writer is `recenter_origin!`), so the one rule is correct for every layer.

> Written down in 2026-09 because it was NOT written down: a foreground pass derived its own
> position as `abs - layer.bounds`, exactly the incomplete rule documented above, and so painted
> every DecoratedContainer foreground 100px off inside any scrolled view — embrace's Configurator
> arrows pointing into empty space (`spec/rendering/foreground_scroll_offset_spec`). A rule stated
> three times is a rule that will disagree with itself; the damage walk and the validator now both
> place through `paint_span`.

### Float-to-Integer Coordinate Rounding — the PixelSnap policy

Widget bounds use `Float64` for layout precision (sub-pixel positioning, DPI scaling, layout division).
GPU operations require `Int32` pixel coordinates. Every float→device-pixel conversion follows ONE
policy, keyed by the coordinate's ROLE — ad-hoc rounding is the defect class behind a long line of
shipped 1px/blur/ghost/seam bugs (scissor-vs-compositor edge seams, glyph-atlas blur, ghosted
sprites, cache-validator false seams, the cursor-cell text jitter from parity-dependent
ties-to-even rounding). The policy is ENFORCED by `spec/rendering/pixel_snap_lint_spec.cr`, which
fails on any raw conversion in render-path files outside its reviewed per-file baseline — covering
the rendering core (`src/rendering/`), the headless instruments, the matrix blit/park internals
(`src/widgets/virtual_matrix/`), and the layer sampling seam (`src/core/layer.cr`).

**Why floats in the public API, and a grid inside layout:** the public geometry stays `Float64` -
smooth scrolling (scroll_offset accumulates sub-pixel deltas), zoom/DPI scaling (fractional sizes) and
drag offsets all produce fractions, and every widget author already speaks floats. But float SUMS are not
associative: a stack's measure and its layout add the same extents in different orders (or once with a
padding subtracted back), and the two differ by an ulp - which broke a one-row FlowLayout onto two rows,
painted a ScrollView scrollbar with nothing to scroll, and let `300px / 7` flex parts overshoot their
parent. So the library's own layout sums run on THE LAYOUT GRID: `Fixed` (`src/core/fixed.cr`), an Int64
count of 1/256 px, exact under addition and integer split. A float enters it once, rounded half-up, and
leaves exactly; bounds set through `Widget#layout` lie on the grid (row 1 below; the law, its scope and
its residual are in RENDERING_LAWS.md, "The layout grid").

**The role table:**

| Coordinate role | Conversion | Owner | Why |
|-----------------|-----------|-------|-----|
| LAYOUT bounds (anything set through `Widget#layout`, and the library's writers outside layout) | `Fixed.snap_f` / `Layout.on_grid` onto the 1/256 px grid (half-up, `floor(v*256 + 0.5)/256`), still `Float64` - NOT a device conversion | `src/core/fixed.cr`; `Widget#layout` (the position at entry, then x/w each on its own) | Exact layout sums (see "Why floats" above). DOUBLE ROUNDING, stated: a coordinate is first grid-snapped, then converted per its role below, so a value within 1/512 px of a device rounding point can land one pixel over from where its raw float would have - a 1 px move, never a blur (the second rounding is the role's, as before). |
| DRAW position: glyph-atlas text, texture-blit sprite/layer-composite destinations | `PixelSnap.snap` (half-up, `floor(v+0.5)`) | `src/rendering/pixel_snap.cr` | Whole pixels avoid GPU bilinear blur on the glyph atlas; half-up is TRANSLATION-INVARIANT (`snap(v+n) == snap(v)+n` for integer n), so the same content placed at any whole-pixel offset (a buffer origin, a recenter's move) lands on the same device pixel, and the headless and SFML compositors place layers identically. `Float#round`'s ties-to-even is parity-dependent at exact .5 fractions and violated this — text visibly jumped 1px between two placements of one cell. |
| Value WHOLE BY CONSTRUCTION (viewport-cache `buffer_origin`) | `PixelSnap.whole` (asserting cast, exact tolerance) | `pixel_snap.cr` + the single writer (`recenter_origin!`) | Not a rounding: a fractional value is a broken invariant. The buffer-origin quantization itself is a separate, deliberately bespoke owner. |
| Widget/layer-local ORIGIN | `PixelSnap.origin` (floor) | `paint_span` → `round_to_layer_pixels` → PixelSnap | Floor of the DIFFERENCE (never floor terms separately — `floor(a-b) != floor(a)-floor(b)`). Floor equals the old truncation for non-negative coords and, unlike it, stays translation-invariant at negative fractions (top/left-clipped content at fractional zoom). |
| Backend/texture EXTENT | `PixelSnap.span` (via `device_pixel_span`) | `paint_span` → `device_pixel_span` → `pixel_snap.cr` | Defined AS `origin(start+len) - origin(start)`, so both edges share origin's floor direction BY CONSTRUCTION — exact sibling tiling, and a 1px widget at a negative fractional start keeps its pixel (truncate-both-edges dropped it). |
| Origin and extent below a SCALE (a fitted's layer) | `PixelSnap.origin` of both scaled EDGES: `l = origin((start - c) * f)`, span `origin((start + len - c) * f) - l` | `paint_span` (its scaled branch) | Siblings sharing an edge share its pixel by construction: the start + length form (`origin(l)` plus a span from the scaled length) leaves a background column or an overlap at a fractional factor. Kept apart from the unscaled form on purpose: the edge form is not bit-identical at f = 1 (`(a + w - c)` vs `(a - c) + w` differ in the last ulp). A covering fill becomes this span itself (`FillRect#covers`). |
| Culling/visibility BOUND | `PixelSnap.cover` (ceil) | culling sites | Conservative: may over-include, never under-include (`cover(len) >= span(start, len)` for every placement), so edge widgets are not prematurely culled. |
| Blit destinations (the layer→window composite) | `snap` | the compositors | The whole-layer composite to the window snaps (half-up) like every draw position. Nothing is blitted into a layer: a widget's primitives are drawn into it at `paint_span`'s origin. |
| Vector shapes: fills, lines, borders, circles | RAW (no snapping) | — | Sub-pixel BY DESIGN: the GPU rasterizes them by center coverage (the headless backend models the same rule). Snapping them would cause fill seams. Only glyph-atlas text and texture-blit destinations snap - and the one shape crymbleui draws on the window itself, a chrome border (next row but one). |
| Fill edges in a backend that rasterizes itself (the web flavour's canvas) | `PixelSnap.fill_edge` (`ceil(v - 0.5)`); on a y-flipped target's y axis `fill_edge_y_flipped` (`floor(v + 0.5)`) | `pixel_snap.cr`; callers in `src/web/web_backend.cr`, the same rule for polygons in `web/crymble.js` | The rule SFML's GPU applies to a raw float fill: pixel i is painted when its centre i + 0.5 is inside, a centre exactly on an edge by a tie rule, left-and-top. An SFML RenderTexture is y-flipped, which makes it left-and-bottom there in device coordinates (measured: tools/wasm/conformance, "fill_rect fractional"). Not a snapping of the shape: it names the pixels the raw shape covers, so the canvas paints exactly the pixels the desktop paints. (TestRenderBackend's `fill_rect` uses `ceil(v - 0.5)` on both axes, on every buffer; on a RenderTexture it differs from the GPU only for a centre exactly on a top or bottom edge.) |
| Edges on the WINDOW | whole pixels: crymbleui draws no edge exactly through a pixel centre there | `LayerRenderer#composite_region` (a composite), `LayerRenderer#chrome_border_of` (a chrome border: the layer's composite frame, `composite_frame`); the clear covers the window | On the window a centre exactly on an edge is decided by the GL implementation: OpenGL leaves that tie open, and drivers disagree (one puts it on the other row than the web canvas, which takes `fill_edge` there). So what crymbleui draws on the window itself is whole by construction, and a WindowPanel's border frames exactly the pixels its layer was composited to, wherever the panel's float rect lies. An app's overlay primitives (`App#overlay_primitives`) are drawn as handed, raw like every primitive: the app places their edges on whole pixels (a centred splash: `PixelSnap.snap` its position). The window conformance cases draw off ties. Asserted: `spec/rendering/window_direct_edges_spec.cr` (the rects the window is handed, and its pixels) and the conformance case "window-direct panel border fractional". |
| Sizes (font size, zoom-scaled metrics like grid spacing) | RAW (as INPUTS; a laid-out extent they produce is on the layout grid, row 1) | their single owner | One producer, all consumers see the same value — no cross-frame invariant at stake. Migrating them would CHANGE layout at tie values (e.g. a zoom-scaled spacing hitting exactly .5). The layout code reads them through one checked `Fixed.from` each; the metric itself is not quantised. |
| CONTENT-SPACE values (scroll grids, scroll-into-view targets, visible cell ranges) | RAW, or content-quantized via the `x.to_i.to_f64` round-trip | matrix scroll sites | Content pixels, not device pixels: the round-trip RETURNS to `Float64`, so it is never a device conversion (the lint recognizes the idiom and leaves it in scope-exempt content space). LAW: every consumer of the same content-space predicate must use the SAME quantized value — the sticky park predicates in `sticky_reposition` read `VirtualMatrix#painted_scroll` (the floor of the scroll, what the content layer composites at), so the sticky pass and every check of it agree about whether a header is parked. |

**FBO surface orientation (the Y-flip convention):** a RenderTexture's texture is bottom-up; the
window and copy_to_image are top-down; a FULL-sprite blit needs NO flip (SFML orients it). Only a
partial `texture_rect` sample of the FBO texture would need a manual flip - and none is made:
`RenderBackend#blit_region`, the one that did (and mis-positioned copies, 7e79842), is removed, and
`copy_within` moves through full-texture blits. Clipping is NOT a flip of ours either — see
"Clipping" below: SFML performs the scissor's flip itself. The real FBO orientation is witnessed
by the SFML parity sweep (`tools/sfml-parity.sh`).

### Clipping (who owns the scissor)

A clip pushed on a `RenderBackend` governs every subsequent draw on that backend until it is popped.
That is now true by construction, and it was not before — the how matters, because two plausible
fixes were built and refuted against it:

- **The clip is the target VIEW's scissor**, set in `CrSFMLBackend#apply_clip`, not a `glScissor` we
  issue. SFML applies its own GL state *inside* `RenderTarget#draw` and `#clear`, and that reset
  disables `GL_SCISSOR_TEST` while leaving the box. Any scissor we enable ourselves therefore
  survives only until the next render-target re-activation, so the FIRST draw after one escaped its
  clip — in a grid, the first cell of the layer, whose text then ran across its neighbours and out
  into empty panel space. Expressed as the view's scissor, SFML re-applies it on every
  re-activation instead of clearing it. Re-applying our own scissor before each draw does NOT work:
  SFML's reset happens after ours, inside the draw.
- **The clip is per-TARGET, not global.** Measured: with a clip live on one backend, a draw on
  another comes back completely unclipped. The old "OpenGL scissor is global state" comments were
  folklore. SFML applies the view scissor to `clear` as well as to draws, so a clear issued while
  that backend's own clip is live is confined to it - on both backends (`TestRenderBackend` clamps a
  clear to its `writable_box`).
- **A view carries ONE scissor**, so `apply_clip` collapses the stack to its INTERSECTION (it used
  to apply only the top, i.e. inner-replaces-outer). It intersects in float and converts once at the
  end — origin floors, extents `PixelSnap.cover` — because rounding each rect first and intersecting
  afterwards gives a different answer at fractional boundaries, and because a rounded-to-nearest
  extent would re-open the seam note below. An empty intersection is clamped to zero extent: a
  negative extent reaching `glScissor` is `GL_INVALID_VALUE`, which drops the call and leaves the
  PREVIOUS box live — a silent wrong-clip rather than a no-op.
- **Never `setView` a backend RenderTexture** anywhere else: the view is the clip's carrier, and
  SFML re-applies whatever view it holds.

Witness: `tools/clip-containment-probe.cr` (needs a real DISPLAY; no headless spec can see any of
this, because `TestRenderBackend` clips in software with no GL context).

**Historical seam note:**
Scissor clipping once truncated (giving 298 for bounds 298.666) while the compositor ceiled (giving 299):
pixel 298 was never rendered but was sampled — white/garbage pixels at the right edge. The lesson
generalizes: two code paths converting the SAME coordinate MUST share one conversion — which is what
PixelSnap and the lint tripwire enforce structurally.

The same seam then reappeared BETWEEN the backends: `TestRenderBackend` truncated both clip edges
while `CrSFMLBackend` floored the origin and covered the extent, so headless clipped one column
narrower than production — it under-included, and a real right-edge defect could pass a green suite.
Both now derive the clip's device box from one function, `ClipMath.device_box(stack)`
(`src/rendering/clip_math.cr`), which owns the stack collapse, the empty case and the rounding
together; a helper sharing only the rounding would have left the collapse — the half that had already
drifted three ways — hand-copied. Guarded by `spec/rendering/clip_math_spec.cr` (including the
deliberately-kept limitation that `cover(far - near)` under-covers by a pixel at a fractional origin)
and by tripwire (g) in `spec/rendering/instrument_tripwires_spec.cr`, which catches the side the
PixelSnap lint structurally cannot: production's clip locals carry no carrier word.

That parity now covers EVERY primitive, not just the per-pixel path. `fill_rect`, `clear` and
`blit_to`'s fast path used to write the pixel buffer directly and consult no clip at all — so the
same blit clipped or not depending on its blend mode, and a widget overhanging its layer clip left
content in the headless buffer that production scissors away. They now clamp their destination once
against `writable_box` (the clip box intersected with the buffer, normalised so it can never invert),
which is also what the GPU does: a scissor is a rect intersection, not a per-pixel predicate. Every
blend mode and opacity now composites through one kernel, `composite_rows`, clamped the same way; the
per-pixel blend loops that remained for Additive, Subtractive, Multiply and partial opacity are gone,
and `spec/rendering/blit_region_fast_path_spec.cr` holds the kernels to a per-pixel reference.

Two consequences worth knowing. A blit is governed by the **target's** clip — the source's clip is
irrelevant, because production draws a blit as a sprite onto the target's render surface. And a pop
re-installs the OUTER stack's box, because production's `push_clip`/`pop_clip` call `apply_clip`
unconditionally, so a cached box cannot go stale.

Guards: `spec/testing/clip_parity_spec.cr` (behaviour, including exact-area assertions in BOTH
directions so an over-clip is caught too), tripwire (h) in
`spec/rendering/instrument_tripwires_spec.cr` (no bulk write may bypass the clamp), and case M of
`tools/clip-containment-probe.cr` (real GL: a sprite blit under a live clip IS scissored).

**Cache-validation instrument (`render_layer_immediate`):**
The `render_layer_immediate` method (the ground-truth pass used by the cache-validation harness,
`-Dcache_validation`) places and sizes each widget's span via `paint_span` (`device_pixel_span`),
matching production's damage walk (`damage_span`) exactly. Using `.ceil.to_i` in the instrument while
production uses `device_pixel_span` caused false ~1px "stale cache" seam failures at every
fractional-width widget edge — the instrument painted one extra column the cache had never written.
Aligning the instrument to `device_pixel_span` was the fix; production code was unchanged. This
alignment is a correctness invariant of the validator: the ground-truth path and the production path
must agree on widget extent, or the seam the instrument reports is its own error, not a cache bug.

## Layer Background Color

Critical optimization for drag performance:

### The Problem

Panel has a background color and 400 child buttons. Two approaches:

**Approach A (BAD):** Render background as FillRect primitive
```crystal
class WindowPanel
  def get_primitives(bounds)
    primitives do
      fill_rect(bounds, background_color)  # Panel background
      # ... panel chrome primitives ...
    end
  end
end

# Problem during a damage pass:
# - Button changes: its rect is the damage
# - The rect is cleared to the layer background, THEN the panel's FillRect is repainted over it
#   (clipped to the rect), then the button
# - Every damage rect paints the background twice, and the colour has two owners
#   (the layer's and the primitive's) that a theme switch can set apart
```

**Approach B (GOOD):** Background is layer property
```crystal
class Layer
  property background_color : Color
end

def render_damage(layer, backend)
  merged.each do |rect|
    backend.clear_region(rect, layer.background_color)  # The background IS the clear
    paint_damage(entries, rect, layer, backend)          # widgets on top, parent-first
  end
end

# During a damage pass:
# - Each damage rect is cleared to the layer background
# - Only the widgets meeting it paint over it
# - The background is painted once, by its one owner
```

### Implementation

```crystal
class WindowPanel < Widget
  def initialize(title, x, y, width, height)
    # ...
    @internal_layer = Layer.new(
      "panel_#{id}",
      bounds,
      z_index: 100,
      background_color: @background_color  # ← Set layer background
    )
  end

  def get_primitives(bounds)
    primitives do
      # DON'T render background here!
      # fill_rect(bounds, @background_color)  ← NO!

      # Only render panel chrome (border, title bar, etc.)
      draw_rect(bounds, border_color)
      fill_rect(title_bar_bounds, title_bg_color)
      draw_text(@title, title_pos, title_color)
    end
  end
end
```

## The Repaint's Rules

A layer holds ONE buffer and one record of it; widgets hold primitives, never a surface. Painting a damage rect
clears it to the layer background and draws, parent-first, every recorded widget meeting it, each within the part
its ancestors show. The rules this rests on, each with what asserts it (the contract: RENDERING_LAWS.md, "The rules
the repaint rests on"):

#### Record trust
**Rule**: a record is diffed only against the buffer it describes - the same surface, the same background, no
requested clear (`LayerRenderer#record_trusted?`). Otherwise the WHOLE layer is damage. A realloc that blits the old
pixels into the new surface carries the record with them; `Layer#backend=` drops it with the surface it described.

**Asserted by**: the cv oracle's whole-layer check on every pass (`-Dcache_validation`, `tools/cv-coherency.sh`) and
`spec/rendering/theme_switch_background_spec.cr` (a theme switch + rebuild repaints whole: a widget that paints
nothing shows the new background).

#### Clip, one seed
**Rule**: a child never shows outside its parent (`Widget#clip_in(child, own)`, by default the parent's own rect;
`Widget#layer_clip` walks it up). The damage walk seeds ONCE, at the layer's top-level widget, with what that
widget's parent shows it within (`LayerRenderer#record_damage_entries`), and carries the clip down - never walking
up for it. Only the clips below the layer's owner apply in the buffer; the owner's and those above are the
compositor's.

**Asserted by**: the cv oracle's independent clip (`oracle_clip`: `layer_clip` walked up the chain, not the walk's
carried one) and `spec/rendering/layer_damage_repaint_spec.cr` (the "shows nothing of an overflowing child outside
its parent ..." examples: window content, StatusBar, MenuBar, LayerBox).

#### Primitives are local, or their position reads are captured
**Rule**: a widget's primitives depend on its size and the Sources it reads, not on where it sits. A POSITION-ONLY
move marks the layer, never the widget's primitives node (the record repaints both places from the same
primitives); only a node that captured a position read (`absolute_bounds`, `layer_clip` inside its compute:
`CacheNode#reads_position?`) is re-derived - the moved widget's and its same-layer descendants'
(`Widget#note_position_change`).

**Asserted by**: `spec/widgets/virtual_matrix/band_damage_widgets_spec.cr` (the "moved position-only" TextInput
examples) and cv (a fresh `to_primitives` against what the pass painted).

#### A Never widget repaints its part on every pass
**Rule**: no version follows a `CachePolicy::Never` widget's output, so `damage_between` damages its shown part on
every pass that runs (and only that part).

**Asserted by**: `spec/rendering/panel_damage_repaint_spec.cr` ("repaints a Never widget on a pass, over its own
span only").

#### (siblings) No overlap
**Rule**: sibling widgets cannot have overlapping bounds. An overlap is a layout defect: siblings paint in order, so
the overlap shows whichever painted last, and hit order and paint order would no longer agree.

**Relaxation today**: boundaries (a WindowPanel, a LayerBox) may overlap their siblings - they composite in their own
layers, ordered by z (The Composite Order). Plain siblings may not.

**Enforcement**: over every widget the damage walk visits (`LayerRenderer#validate_sibling_bounds`; O(n) adjacent
pairs under a VStack/HStack, O(n²) pairs elsewhere). In a release build the raising check runs only on a pass with no
record (a layer's first), not on scroll frames. An overlap introduced by a LATER layout change used to escape
entirely - that is how a stale-skip overlap reached a beta tester - so under `-Dverify_bounds` every pass whose walk finds a
widget moved, resized or new against the record (what a re-layout does: `spans_changed?`) re-checks it as a **warn +
`Widget::Counters.sibling_overlap_warnings`** (`warn_sibling_overlaps`) rather than a raise; a pass that moved nothing
re-checks nothing.

**Asserted by**: `spec/rendering/sibling_overlap_guard_spec.cr` (run by the cache-coherency gate).

**Known limit**: this checks siblings against each other, never a child against its parent. Stacks size themselves
from `measure` but advance their cursor by each child's post-layout `bounds`, so a child whose laid-out extent
exceeds its measured one escapes the PARENT instead of overlapping a sibling. That case is covered by the
containment warning in `Widget#layout`'s own `-Dverify_bounds` block.

### Performance Characteristics

**Memory** (for a 400-button panel): one layer buffer, 300×400×4 = ~480KB; no per-widget surface.

**Render performance**:
```
First pass / whole damage:  O(n) widgets painted
  - Panel + 400 buttons:    ~154ms (rare: first render, theme switch, requested clear)

Leaf change (hover):        O(n) walk + the one button's rect painted
  - Button hover:           ~0.2ms

Parent change:              its rect, and every child meeting it, repainted

Panel drag:                 O(1) - only compositor
  - Update layer.bounds:    <0.1ms
```

## The Drag Performance Bug (Case Study)

> History (Nov 2025). Today a drag writes the panel's geometry and the panel lays itself out once a frame: a move at
> the same size takes its children's skip path and moves its layer's composite (`WindowPanel#note_position_change`);
> `layout_children` is gone. The lesson below - nothing O(content) per mouse event - stands.

### What We Discovered (Nov 2025)

**Symptom**: Panel drag with 400 buttons caused multi-second freezes

**Root Cause**: `layout_children()` called on EVERY mouse move

```crystal
# BEFORE (BROKEN):
def on_mouse_move(point : Vec2)
  if @interaction_mode == InteractionMode::Dragging
    # Update position
    @x = new_x
    @y = new_y
    @bounds = Rect.new(@x, @y, @width, @height)

    # Update layer bounds
    if layer = @internal_layer
      layer.bounds = Rect.new(@x, @y, @width, @height)
    end

    layout_children  # ← THE BUG! Re-layouts 400 buttons = 76ms
  end
end
```

**Why it was called**: Comment said "Re-layout children to update absolute positions for hit testing"

**Why comment was WRONG**:
- Don't need hit testing during drag (mouse is held down)
- Children absolute positions updated once in on_mouse_up
- Primitives are widget-local, don't need absolute positions

**Profiling Evidence**:
```
Slow Frame:
  layout: 76.84ms        ← layout_children(400 buttons)
  render_layers: 154ms   ← Triggered by layout
  render_frame: 233ms    ← Multi-second freeze during fast drag!
```

**The Fix**:
```crystal
# AFTER (FIXED):
def on_mouse_move(point : Vec2)
  if @interaction_mode == InteractionMode::Dragging
    @x = new_x
    @y = new_y
    @bounds = Rect.new(@x, @y, @width, @height)

    # Update layer bounds to match new panel position
    if layer = @internal_layer
      layer.bounds = Rect.new(@x, @y, @width, @height)
    end

    # NOTE: No layout_children needed during drag!
    # Children absolute positions will be updated in on_mouse_up
    # During drag, hit testing is not needed (mouse is held down)
  end
end

def on_mouse_up(point : Vec2)
  if @interaction_mode == InteractionMode::Dragging
    layout_children  # Update children bounds ONCE after drag
    mark_needs_layout  # Trigger full layout if needed
  end
end
```

**Result**:
- Before: 78 frames in 3s, frequent 200+ms freezes
- After: 417 frames in 3s (4x improvement!), 0 primitives during drag
- Drag now truly O(1) - just updates layer.bounds, no layout/render

### The Critical Invariant

**RULE**: Position-only changes DON'T need layout

```crystal
# Position change (drag) - the Sources directly: the x=/y= setters are the app's ask and lay out:
@x.set(new_x)
@y.set(new_y)
panel.bounds = Rect.new(new_x, new_y, @width, @height)
layer.bounds = panel.bounds  # ← Only this!
# NO mark_needs_layout!
# NO layout_children!

# Size change (resize):
panel.width = new_width
panel.height = new_height
panel.bounds = Rect.new(@x, @y, new_width, new_height)
mark_needs_layout  # ← Full layout needed!
```

**Why?**
- Layout calculates positions relative to parent
- When parent moves, relative positions don't change
- Only absolute positions change, but those aren't used during rendering
- Primitives are widget-local (0,0 origin), so they don't change
- Compositor uses layer.bounds to position the layer's buffer

## Instrumentation Gaps (Lessons Learned)

### What We Had

```crystal
class TestRenderer
  getter primitive_count : Int32         # ✅ Counts rendering
  getter compositor_call_count : Int32   # ✅ Counts composites
  getter backend_clear_count : Int32     # ✅ Counts buffer clears
  getter backend_blit_count : Int32      # ✅ Counts layer-to-window composite blits
  def layout_count : Int32               # ✅ Delegates to Widget::Counters.layout_count
end
```

### Viewport-Cache Recenter Counters

Module-level class properties on `LayerRenderer` (reset by `LayerRenderer.reset_frame_counters`) track how each `viewport_cache` recenter was resolved. Use these in
perf-budget specs to measure the delta across a scroll session, not an absolute duration:

| Counter | What it counts |
|---------|----------------|
| `LayerRenderer::FrameCounters.frame_full_recenter_count` | Recenters with no usable overlap — buffer cleared and fully re-rendered |
| `LayerRenderer::FrameCounters.frame_blit_shift_count` | Recenters by a move — the buffer's pixels moved by one `copy_within` (`GpuWork.moves`), the record with them, and the uncovered strips repainted as damage |
| `LayerRenderer::FrameCounters.frame_realloc_count` | Backend buffer reallocations (a grow event; the "allocation storm" these counters guard against) |

A healthy scroll session shows `frame_blit_shift_count >> frame_full_recenter_count` and
`frame_realloc_count == 0`, confirming the sliding-window cache is working correctly.

### What We Didn't Have (Gap Now Resolved)

At the time of the drag bug discovery, layout was not instrumented:

**Why it mattered then**:
- Tests showed `primitive_count = 0` (perfect caching!) ✅
- Tests showed `compositor_call_count = 10` (one per frame) ✅
- Tests DIDN'T show `layout_count = 10` (layout on every frame!) ❌

**Lesson**: Instrument what's expensive (layout!), not just what's visible (primitives)

**Current state**: `layout_count` is implemented. `TestRenderer#layout_count` (`test_renderer.cr:39`)
delegates to `Widget::Counters.layout_count` (a class-variable counter incremented inside `Widget#layout`).
`backend_blit_count` is also present; layers rendered per frame are `LayerRenderer::FrameCounters.frame_layer_count`. Do not re-add hand-rolled versions of these counters.

### Using the Instrumentation in Tests

```crystal
it "drag doesn't trigger layout" do
  renderer.reset_counters

  drag_panel(100px)

  renderer.layout_count.should eq 0
  renderer.primitive_count.should eq 0
  renderer.compositor_call_count.should eq 10  # One per frame
end
```

## Widget-with-Chrome Pattern

**Use Case**: Widgets that need to render decorations (chrome) around their content, with their own layer for clipping, z-index control, or caching.

**Examples**: MenuBar (background/border), WindowPanel (title bar/border via separate widgets), ScrollView (scrollbar around viewport), Popup (border/shadow)

### Two Implementation Patterns

#### Pattern A: Self-Registration (MenuBar, ScrollView)

**When to use**: Widget has simple chrome (background, border, scrollbar) that's part of the widget itself.

**Implementation**:
```crystal
class MenuBar < Widget  # or ScrollView
  include PrimitiveBuilder

  @internal_layer : Layer?

  def layer : Layer?
    @internal_layer
  end

  def perform_layout(constraints : BoxConstraints, position : Vec2)
    # ... layout logic ...

    if layer = @internal_layer
      layer.bounds = absolute_bounds

      # Register SELF to layer.widgets (for chrome rendering)
      layer.widgets.clear
      layer.widgets << self  # This widget renders chrome (background, scrollbar, etc.)

      # Children are rendered RECURSIVELY when self is rendered
      # DO NOT add children to layer.widgets (causes double-rendering)
    end

    # Layout children at appropriate positions
    children.each { |child| child.layout(...) }
  end

  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    primitives do
      # Render chrome: background, border, scrollbar, etc.
      fill_rect(background_rect, background_color)
      fill_rect(scrollbar_rect, scrollbar_color)
    end
  end
end
```

**How it works**:
1. Widget registers itself to `layer.widgets`
2. Widget's `to_primitives` renders chrome (background, scrollbar, etc.)
3. Widget's children are rendered **recursively** by the rendering system
4. Children render at positions set by `child.layout()` calls

**Critical**: Don't add children to `layer.widgets` - they're already rendered when the parent is rendered. Adding them causes double-rendering (visible as bold text).

#### Pattern B: Separate Chrome Widget (WindowPanel)

**When to use**: Chrome is complex enough to warrant its own widget class, or chrome and content need different update frequencies.

**Implementation**:
```crystal
class WindowPanel < Widget
  class Chrome < Widget
    def to_primitives(bounds)
      # Render title bar, close button, etc.
    end
  end

  class Content < Widget
    def to_primitives(bounds)
      [] of DrawPrimitive  # Pure container
    end
  end

  @internal_layer : Layer?
  @chrome : Chrome
  @content : Content

  def layer : Layer?
    @internal_layer
  end

  def perform_layout(constraints, position)
    # ... layout logic ...

    if layer = @internal_layer
      layer.bounds = absolute_bounds

      # Register Chrome and Content widgets (NOT panel itself)
      layer.widgets.clear
      layer.widgets << @chrome    # Chrome first (renders first)
      layer.widgets << @content   # Content second
    end

    # Layout chrome and content
    @chrome.layout(...)
    @content.layout(...)
  end

  def to_primitives(bounds)
    [] of DrawPrimitive  # Panel itself renders nothing
  end
end
```

**When to choose Pattern B**:
- Chrome is complex (title bar with buttons, menus, drag handles)
- Chrome and content update independently (title bar static, content changes)
- Need separate cache invalidation for chrome vs content

### Common Mistakes

❌ **Don't add children to layer.widgets when using Pattern A**:
```crystal
# WRONG - causes double-rendering
layer.widgets << self
children.each { |child| layer.widgets << child }  # ← Don't do this!
```

✅ **Children are rendered recursively**:
```crystal
# CORRECT - children rendered automatically
layer.widgets << self
# Children are rendered when self is rendered
```

❌ **Don't forget to register self when widget has chrome**:
```crystal
# WRONG - chrome won't render
layer.widgets.clear
layer.widgets << content  # Only content, scrollbar won't show!
```

✅ **Register self for chrome rendering**:
```crystal
# CORRECT - both chrome and content render
layer.widgets.clear
layer.widgets << self     # Renders scrollbar via to_primitives
# Content renders recursively as child
```

## Best Practices

### When to Call What

```crystal
# Content changed (button text, color, etc.)
# DON'T call mark_needs_render — declare a reactive_property and READ ITS GETTER in to_primitives.
reactive_property color : Color = Color::White
def to_primitives(bounds)
  primitives { fill_rect(bounds, color) }   # reading `color` auto-captures it as a dependency
end
# Setting `self.color = ...` bumps the version → node stale → widget re-renders.
  → Triggers: Render (the widget's rect is the damage) + Composite
  → Cost: O(1) paint - one widget
  → Example: Button hover

# Structural state changed (visible/enabled/focus highlight, drag/reflow)
widget.mark_needs_render
  → For state that ISN'T paint content backed by a Source. The escape hatch, not the default.
  → Triggers: a pass of the layer + Composite - repaints only output that changed
  → Cost: O(walk), O(1) paint

# Size changed (widget resized)
widget.mark_needs_layout         # structure; a field its measure reads re-lays out by itself
  → Triggers: Layout (full) + Render (full) + Composite
  → Cost: O(n) - entire tree
  → Example: Panel resize

# Position changed (widget moved)
widget.bounds = new_bounds
layer.bounds = new_bounds  # If widget has layer
# NO mark_needs_layout!
# NO mark_needs_render!
  → Triggers: Composite only
  → Cost: O(layers) - very few
  → Example: Panel drag
```

**Author contract**: the default for content is *not* a method call — declare a `reactive_property` and read
its getter in `to_primitives`; the change invalidates automatically (see `REACTIVITY.md`). Reserve
`mark_needs_render` for structural state that isn't expressed as a `Source`.

### Testing Performance

```crystal
it "operation has O(1) performance" do
  renderer.settle_rendering  # Render until stable
  renderer.reset_counters    # Zero everything

  # Test operation
  perform_operation()

  # Assert on absolute counter values
  renderer.layout_count.should eq 0        # No layouts
  renderer.primitive_count.should eq 0     # No re-renders (cached)
  renderer.compositor_call_count.should eq 1  # Just compositor
end
```

### Common Mistakes

❌ **DON'T: Call layout during drag**
```crystal
def on_mouse_move(point)
  # Update position
  layout_children  # ← EXPENSIVE! O(n)
end
```

✅ **DO: Only update layer bounds**
```crystal
def on_mouse_move(point)
  # Update position
  layer.bounds = new_bounds  # ← CHEAP! O(1)
end
```

❌ **DON'T: Mark layout for position change**
```crystal
@x = new_x
mark_needs_layout  # ← Unnecessary full layout!
```

✅ **DO: Only update bounds**
```crystal
@x = new_x
@bounds = Rect.new(@x, @y, @width, @height)
layer.bounds = @bounds
```

❌ **DON'T: Render a layer owner's background as a primitive**
```crystal
def get_primitives(bounds)
  primitives do
    fill_rect(bounds, background_color)  # ← painted again over every damage rect, after the clear did
    # children rendered after this
  end
end
```

✅ **DO: Use layer background_color**
```crystal
def initialize
  @layer = Layer.new(id, bounds, background_color: @bg_color)
end

def get_primitives(bounds)
  primitives do
    # NO background fill here!
    # Just panel chrome (border, title, etc.)
  end
end
```

## Architecture Diagrams

### Rendering Pipeline Flow

```
User drags panel
        │
        ▼
WindowPanel.on_mouse_move(point)
        │
        ├─► Update @x, @y, @bounds
        ├─► Update layer.bounds
        └─► NO layout_children!  ← Critical optimization

Next frame (60 FPS)
        │
        ▼
SFMLRenderer.render_frame(app)
        │
        ├─► Layout phase
        │   ├─► app.prepare_layout(window_size)
        │   └─► if root.needs_layout? → layout()
        │       └─► NO! Position change doesn't need layout
        │
        ├─► Render phase
        │   ├─► render_all_layers(root)
        │   ├─► For each layer:
        │   │   └─► if layer.needs_render? → render_layer()
        │   └─► NO! Position change doesn't need render
        │
        └─► Composite phase
            ├─► clear_window_background()
            └─► For each layer (composite order):
                └─► composite_layer_to_window(layer)
                    └─► Draw cached texture at NEW position ← Only this!
```

### State Machine

```
Widget State Machine:
┌──────────┐  content_change   ┌─────────────┐
│  Clean   │──────────────────►│ NeedsRender │
└──────────┘                    └──────┬──────┘
     ▲                                 │
     │                                 │ render()
     │                                 │
     │                          ┌──────▼──────┐
     │          layout()        │   Clean     │
     └──────────────────────────┤             │
                                └─────────────┘
     ┌──────────┐  size_change
     │  Clean   │──────────────────┐
     └──────────┘                  │
                                   ▼
                            ┌──────────────┐
                            │ NeedsLayout  │
                            └──────┬───────┘
                                   │ layout() + render()
                                   ▼
                            ┌─────────────┐
                            │   Clean     │
                            └─────────────┘
```

## Summary

**Key Architectural Points:**

1. **Two Trees**: Widget tree (UI structure) and Layer tree (render caching)
2. **Three Phases**: Layout (O(n)) → Render (O(damage)) → Composite (O(layers))
3. **Critical Invariant**: Position changes don't need layout - only compositor update
4. **Damage Repaint**: each layer diffs its record and repaints only what changed - the one render path
5. **Widget-Local Coords**: Primitives at (0,0) origin enable caching across moves
6. **Layer Background**: Background is layer property, not primitive (the damage clear paints it)
7. **Incremental Layout**: Template method pattern skips layout for clean widgets with unchanged constraints

**Performance Model:**
- Layout: O(path) for dirty widget, O(n) only for window resize
- Render: O(walk) + O(damage) painted
- Composite: O(layers) - always runs, very fast

**Layout Optimization (Template Method):**
- `layout()` is template method in Widget base class
- Subclasses implement `perform_layout()` instead
- Skip check: `!needs_layout? && constraints == @last_constraints`
- When skipping: just update `@bounds.position`, no recursion
- Layer-owning widgets (Popup, MenuBar, ...: `LayerOwner#can_skip_layout?`) never skip while they hold their layer

**Instrumentation:**
- MUST track layout calls (would have caught the bug!)
- MUST track primitive counts
- MUST track compositor calls

**Critical for Understanding:**
- Position change ≠ layout needed
- Layer caching = O(1) drag performance
- Background color architecture: the background is painted once, by the clear
- Constraint caching = O(path) layout for single dirty widget

## Keyboard and panels

**The panel in front holds the keyboard.** The keyboard's panel is the front WindowPanel, or the keyboard is in
no panel at all (a widget of the window body, a popup, or nobody).

- **A raise hands over the keyboard.** A raise at event time is `WindowPanel#bring_to_front`: a press in a panel
  or on its title bar, or Ctrl+Tab. It enters the panel (`FocusManager#enter`) unless the keyboard is already
  inside. The keyboard goes to the widget that last held it there, else the panel's home widget (`home_focus_id`,
  the DSL's `window_panel(home_focus:)`), else its first Tab stop, else nobody.
  - A real press focuses a focusable hit first (`App#handle_mouse_down`), so the press keeps it.
  - An entry does not scroll: the keyboard is handed back without moving what the user left there.
  - Each panel remembers its widget (`last_focus_id`) when the keyboard leaves it. The memory is carried across
    rebuilds.
- **Opening a panel is a raise too.** That covers a new or reopened panel (`seen_open`, carried across rebuilds)
  and the launch: `App#install_root` treats the panels open at launch the same way. A rebuild raises them z-only
  (`raise_z`). Its instances are not laid out yet, so the entry waits for `App#settle_keyboard` in the next
  `prepare_layout`, and no input runs before it.
- **Losing the keyboard's panel moves it to the front panel.** When the keyboard's panel closes or vanishes, the
  panel now in front takes the keyboard (`reconcile_focus` returns true). The same frame enforces the rule: a
  keyboard that a build or a program put into a panel behind raises that panel - unless a panel opened in the same
  rebuild, whose entry comes first and wins.
- **The focus flash.** The widget holding the keyboard flashes (`FocusFlashController`: `focus_highlighted` toggles
  every 300 ms) only if it paints the flash - `Widget#paints_focus_flash?`, true for Button and Checkbox. Every toggle
  marks the widget for render, so on any other widget it would cost a frame that paints nothing new: a
  VirtualMatrix shows its cursor by its own overlay flash, a TextInput its focus by its border and caret.
  `spec/input/focus_flash_painters_spec.cr` holds every focusable widget class to its answer.
- **Tab stops.** A Tab stop takes the keyboard (`Widget#takes_keyboard?`: focusable and it acts - enabled and shown
  along its chain; `Widget#shows?`: a collapsed TreeNode shows only its header, Tabs only its active page). Tab,
  Shift+Tab and the arrows move among the Tab stops of the keyboard's panel; from a holder that is no stop (disabled
  while it held the keyboard) Tab moves on from where it sits (`FocusCycler#find_next`).
- **A disabled widget never takes the keyboard.** `FocusManager#focus` refuses a widget that does not
  `takes_keyboard?`, whoever asks: a click on a disabled field leaves the keyboard where it was. A widget disabled
  while it holds the keyboard (a rebuild greyed it) keeps it and hears nothing - keys, text, Tab's first dibs and
  Enter / Space go to `FocusManager#listener`, the holder only while it takes the keyboard - so nothing jumps
  elsewhere and no on_blur runs mid-build. Enter / Space on such a button is still that button's (KeyboardDispatch
  reads the holder): it does nothing and never falls through to a dialog's Enter = Ok. Its focus flash runs on.
  - A WindowPanel is a wall for every walk but its own. From a panel, Tab never leaves it; from the window body,
    Tab never enters one.
  - From nobody, Tab and the arrows enter the front panel.
  - The focused widget still gets the key first: a VirtualMatrix keeps Tab for its cursor. F6 / Shift+F6 walk the
    same Tab stops without asking it - the way from a grid to its panel's other parts.
- **Keys go to the keyboard's panel.** Every panel shortcut goes to the keyboard's panel: the front one when
  nobody holds the keyboard, a popup's anchor's for a widget in a popup (a combo list's field: its box's panel - the
  list takes Escape and Enter first), none for a widget of the window body. Another panel's shortcuts never get a
  press; among one context's, the first that acts in tree order takes it. Enter and Space first press a
  focused widget that `takes_activation_keys?` (Button, Checkbox, tab header, section header). A dialog's Enter
  shortcut (Ok) therefore acts from its text field, not from a focused Cancel.
- **Ctrl+Tab rotates.** Ctrl+Tab closes open popups and menus, then rotates the open panels in z-order; this is a
  rotation, not a most-recent order. Forward raises the bottom panel. Backward (`send_to_back`) sends the front
  panel back and raises the one beneath. With one open panel, Ctrl+Tab raises it, which is the way into it from
  the window body. The raised panel takes the keyboard.
- **F6 walks the panel's parts.** F6 / Shift+F6 (no Ctrl, Alt or Super) close open popups and menus, then move to the
  next / previous Tab stop of the keyboard's panel - of the window body from a widget there; from nobody into the
  front panel - before the focused widget sees the key, as Ctrl+Tab. With a modifier F6 stays the widget's and the
  app's.
- **Nested panels are out of scope.** A panel inside a panel is its own Tab scope. Raise, z order and the
  rotation stay per sibling set, and `find_topmost_panel` compares z across depths.

Specs: `spec/input/focus_scope_spec.cr`.

## Proxy Focus

Proxy focus is the mechanism by which a container widget (currently VirtualMatrix) delegates keyboard events and focus visuals to a child widget without transferring real FocusManager focus. The container retains focus ownership for grid-level navigation while child widgets (TextInput, Button, etc.) behave as if focused.

### Pattern

```
VirtualMatrix (real focus, owns grid nav)
  └── @proxy_edit (ProxyEdit: widget, rc, commit baseline) → TextInput cell
        @proxy_focused = true
        effectively_focused? = true → renders cursor, handles text
```

VirtualMatrix manages `@proxy_edit` (read as `proxy_focused_widget`). When the cursor moves to a new cell, it
commits the old cell's edit (a value moved from the record's commit baseline), calls `deactivate_proxy_focus` on it
and `activate_proxy_focus` on the new one (if the cell `takes_keyboard?`: focusable and enabled). A cell instance disabled
while it holds the proxy keeps it and hears nothing: the grid forwards clicks, keys and text only to a proxy that takes
the keyboard. A cell its adapter repaints disabled (an invalidation) is a new cell: the invalidation ends the open edit,
as every invalidation does (committed), and the repainted cell takes no proxy.

### Widget Contract

| Method | Purpose |
|--------|---------|
| `takes_keyboard?` | Container checks this to decide if a cell can receive proxy focus (`focusable?` and enabled) |
| `activate_proxy_focus` | Called on cell when it gains proxy focus (setup: start cursor blink, etc.) |
| `deactivate_proxy_focus` | Called on cell when it loses proxy focus (teardown) |
| `effectively_focused?` | Returns true if real-focused OR proxy-focused — use for render decisions |
| `wants_arrow_keys?` | If true, container forwards arrow keys to cell instead of grid-navigating |
| `is_focus_scope?` | Container returns true so FocusCycler won't Tab into individual cells |

### Event Forwarding

VirtualMatrix's `on_key_down` dispatches events in two phases:

1. **Proxy forwarding** (if `proxy_focused_widget` exists):
   - Arrow keys → forwarded only if `wants_arrow_keys?` (TextInput FullEdit mode)
   - Tab → not forwarded; falls through to grid navigation below
   - Everything else (Enter, Escape, Backspace, Delete, etc.) → forwarded to cell

2. **Grid navigation** (runs if proxy didn't consume the event):
   - Arrow keys → `move_cursor` + `snap_to_cursor`
   - Tab/Shift+Tab → `move_cursor(:tab)` round-robin + `snap_to_cursor`; the
     matrix consumes Tab and stays focused (spreadsheet semantics). Tab dispatch
     is owned by `FocusManager#handle_tab_key`: the focused widget gets first
     dibs, and only widgets that decline cause focus to cycle - within the
     keyboard's panel ("Keyboard and panels").

Text input (`on_text_input`) is always forwarded to the proxy widget if one exists.

### Example: TextInput in VirtualMatrix

TextInput overrides the proxy focus methods:
- `activate_proxy_focus`: sets `@proxy_focused = true`, starts cursor blink timer
- `deactivate_proxy_focus`: sets `@proxy_focused = false`, stops cursor blink
- `wants_arrow_keys?`: returns true in FullEdit mode (after Enter), false in QuickEntry mode

In QuickEntry mode (default), arrow keys move the VirtualMatrix cursor between cells. In FullEdit mode (after pressing Enter), arrows move the text cursor within the TextInput.

## Window.overlays System

Overlays are widgets (typically `Popup` instances) managed by `Window` separately from
the DSL child tree. They are used for popup menus, tooltips, and modals that must
persist across DSL rebuilds.

### Why a Separate List?

DSL-style apps recreate the entire widget tree on every `build()` call. A popup opened
in response to a click would be destroyed on the next rebuild. Overlays solve this:
they live outside the DSL tree, so reconciliation cannot touch them.

### API

```crystal
# Add a popup or modal that persists across rebuilds
window.add_overlay(popup)   # Takes it from any parent's list, links it to the window (not into @children)

# Remove it when dismissed
window.remove_overlay(popup)  # Drops it from @overlays; if still the window's, it leaves the tree for good
```

Both methods are defined in `src/widgets/window.cr`.

### Auto-Migration During Reconciliation

`Window.copy_state_from` migrates overlays from the old Window instance to the new one:

```crystal
def copy_state_from(old : Widget)
  super
  return unless old.is_a?(Window)
  old_window = old.as(Window)
  return if old_window.same?(self)

  old_window.overlays.each do |overlay|
    link_unlisted(overlay)
    @overlays << overlay
  end
  old_window.overlays.clear
end
```

This ensures that an open popup is not lost when the DSL app rebuilds - unless the rebuild gave a combo other items:
then its list closes (a pick there would name an index into the old list), and the user opens it again.

### Hit Testing and Click-Outside Behavior

`Window.hit_test` checks the opened overlays first, then popups in the tree, then its children - each front to
back, the reverse of their composite order (overlays: z, then opening order; tree popups: z, then tree order) -
so the topmost one always receives the click.

`Window.notify_overlays_of_click(point)` is called by `App` on every `mouse_down`
event. Any `Popup` overlay whose bounds do not contain the click receives
`on_click_outside`, which is the standard mechanism for closing popups on
outside-click.

### Layout

Overlays are laid out by `Window.perform_layout` after all DSL children. They
position themselves (their `bounds.position` is used as the layout origin), so the
caller is responsible for placing the overlay at the correct screen position before
adding it.

