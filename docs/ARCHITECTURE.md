**It is a structural test, never a widget-type test.** The questions asked are *how many lines does

> **Orientation, not contract.** The rules a change must satisfy live in `RENDERING_LAWS.md`,
> `MATRIX_LAWS.md`, `PLACEMENT_CASES.md` and the repo's `CREDO.md`. Read this for the WHY:
> the problem the architecture solves and the principles behind it.
this region's content occupy* and *does this cell name more than one line*. Nothing asks whether a
cell is a header, a ruler, a rank or a value, and nothing asks whether it is multiline —
`is_multiline` is not a term in the rule. That is what lets it survive a cell factory returning an
arbitrary `Widget`.

**Beware the near-miss predicates.** Three have cost a day each. "Does the span differ from the box"
is not the compound test — it is true only while `StickyMath.compound_axis` has PINNED the box, 2 of
325 live cells, so it silently unheld every unpinned compound header (I2, `cell:r2c`). "How tall is
the row's content in pixels" is not `cell_natural_size[:height]` — that includes the widget's own
padding, and using it shifted every row at once (I1, I5, I6 and I9 together). And a THRESHOLD on
box-versus-content ("is this row tall?") is not a substitute for the row's line count: every value
of that constant is wrong for someone.

# CrymbleUI Architecture

## The Core Problem

**Current state**: Business logic, state management, and rendering are entangled. This causes:
- Behavior bugs that can't be unit tested (must run visual app to verify)
- Cache invalidation bugs (ghost dropdowns, stale rendering)
- No clear contracts for when things need re-rendering
- Render-related issues that take days to debug

**Key insight**: If we can't unit test behavior, the architecture is wrong.

## Architectural Principles

### 1. Complete Separation of Concerns

```
┌─────────────────────────────────────────────────┐
│  UI BUILDING DSL (Structure)                    │
│  - Declarative widget tree construction         │
│  - Knows NOTHING about rendering                │
│  - Pure parent-child relationships              │
│                                                  │
│  window("App") do                               │
│    vstack { button("Click") { ... } }           │
│  end                                             │
└─────────────────┬───────────────────────────────┘
                  │ Builds Widget Tree
┌─────────────────▼───────────────────────────────┐
│  STATE LAYER (Pure Logic)                       │
│  - Business logic & behavior                    │
│  - 100% unit testable                           │
│  - No rendering knowledge                       │
│  - Emits state changes                          │
└─────────────────┬───────────────────────────────┘
                  │ State Changes
┌─────────────────▼───────────────────────────────┐
│  WIDGET LAYER (Coordination)                    │
│  - Owns state objects                           │
│  - Handles events → state changes               │
│  - Produces DrawPrimitives (via DSL)            │
│  - Manages cache policies                       │
└─────────────────┬───────────────────────────────┘
                  │ Array(DrawPrimitive)
┌─────────────────▼───────────────────────────────┐
│  PRIMITIVE DSL (Rendering Description)          │
│  - Describes "what to draw"                     │
│  - Backend-agnostic data structures             │
│  - Knows NOTHING about SFML/OpenGL              │
│                                                  │
│  primitives do                                   │
│    fill_rect(bounds, color)                     │
│    draw_text("Hello", pos, color)               │
│  end                                             │
└─────────────────┬───────────────────────────────┘
                  │ DrawPrimitive Structs
┌─────────────────▼───────────────────────────────┐
│  RENDERER (Backend Execution)                   │
│  - Executes primitives on backend               │
│  - Knows NOTHING about widgets/DSL              │
│  - Swappable: SFML/OpenGL/Canvas/Terminal       │
│  - Respects cache policies                      │
└─────────────────────────────────────────────────┘
```

### 2. Reactive Change Tracking

A widget's visual output is a memoized **pull node**: reactive fields (declared with `reactive_property`) are `Source` cells, and *reading one in `to_primitives` auto-captures it as a dependency*. Changing the value moves its version, the node goes stale, and the widget re-renders — no setter has to remember to call `mark_needs_render`. Layout is an imperative pass (not a pull node), so layout-affecting changes still poke `mark_needs_layout` explicitly. Parent changes cascade to children; the renderer skips widgets whose primitives are still fresh.

See `docs/REACTIVITY.md` for the full model (auto-capture, version counting, the pull render trigger).

### 3. The Rebuild Cycle (DSL Apps)

In DSL-style apps, `build()` creates the **entire widget tree from scratch** on every call. The framework reconciles old and new trees, preserving widget state via `copy_state_from`.

**Which old widget a new one takes its state from** (App#reconcile_children). Among one parent's children, each
old widget gives its state to at most one new widget:

- **An id is identity.** The k-th new sibling with id `x` takes the state of the k-th old sibling with `x`. Dropping
  an id between builds starts that widget fresh; giving one does too. An id match whose class changed copies no
  state, but its children are still matched.
- **Id-less widgets keep their order among themselves.** The k-th id-less new sibling takes the k-th id-less old
  one's state if they are of the same class, and starts fresh otherwise. Adding, removing or moving siblings that
  have ids does not disturb them.
- **A widget the app keeps across builds** (the same instance returned again) stays itself and takes no other
  widget's state. Re-added by the build, it leaves its old parent's list (one list: `add_child` moves it).
- The root follows the same rule.

What this means for an app:

- Give a stable id to any stateful widget (a scroll view, a text field, a combo box, a panel) whose siblings come and
  go. A conditional label or spacer counts as a sibling that comes and goes.
- Ids are matched among siblings only, not across the tree. An id is looked up only among the children of a parent
  that was itself matched, so an id'd widget inside an id-less container that shifts starts fresh. Put the id on the
  container, or on the conditional sibling.
- Duplicate sibling ids are matched in order and reported once per parent and id (`Widget::Counters.duplicate_id_warnings`);
  `find` answers the first.

**What a successor takes besides its `@[Reconcile]` state: its predecessor's own layers.** Every instance variable
holding a Layer the old widget owns goes to the new one, by its type - no annotation (Widget#auto_copy_reconcile_
properties; a Layer the old widget only points at, and `@render_layer`, stay where they are). The window's content
layer, a scroll view's content, bar and bands, a panel's, a matrix's layers: each carries with its buffer and its
record, so a rebuild with nothing changed repaints nothing. An own layer is made lazily, at first use, never in the
constructor (`assert_no_constructor_layer`); a layer a widget drops when its configuration changes (a band whose
stickiness went off) is released as it drops. A widget's INTERNAL child - one the build does not make, as a matrix's
chrome ScrollView - pairs like a DSL child when the new widget lists it, with its stable id, by the end of its
`copy_state_from` (the child reconcile runs after it): it takes its predecessor's state and layers the same way.

**`request_rebuild`** tells the framework: "my app state changed — call `build()` again on the next frame."

**When to call `request_rebuild`:**
- App state changed that affects which widgets exist or their structure
  (opening/closing dialogs, adding/removing shapes, changing data that adds/removes rows)
- Example: `@dialogs << dialog; request_rebuild`

**When NOT to call `request_rebuild`:**
- Widget-internal state changes (typing, scrolling, cursor movement, hover)
  — these use `mark_needs_render` or `mark_needs_layout` internally
- Data changes that only affect cell VALUES, not tree structure
  — use `invalidate_all!` on the adapter instead

**Key rule:** If `build()` would produce a **different widget tree** (different widgets, different structure), call `request_rebuild`. If the same widgets just need to repaint with new data, use `mark_needs_render` or `invalidate_all!`.

**`copy_state_from` carries state; it never marks a fresh instance for RENDER.** It runs on an instance that has
not been laid out yet (still NeedsLayout), so a `mark_needs_render` from it - directly or through a marking setter -
escalates to a `mark_needs_layout` of its whole layer: the panel re-renders at every rebuild. Write the carried
field (an `@[Reconcile]` property, or the ivar) instead; the rebuild's own staleness check compares the new
instance's primitives with what the layer buffer holds. (A structural `mark_needs_layout`, as VirtualMatrix's
auto_size handover does, is a layout by intent.) The base class does this for the focus flash (`Widget#copy_state_from`
writes `@focus_highlighted` before the focus transfer).

**Structure changes go through `request_rebuild`** — only it rebuilds a DSL app (`App#needs_rebuild?`); a
`mark_needs_layout` that reaches the root lays the tree out again but does not rebuild it. Use `mark_needs_render`
for visual-only changes.

### Renderers, and driving the loop

Four classes share the rendering engine, each adding what its setting needs:

| | what it is | who uses it |
|---|---|---|
| `LayerRenderer` (module) | the engine: layout-driven layer rendering, the damage repaint, `composite_region`, zoom response | every renderer |
| `WindowRenderer` (abstract class) | a window app: the loop's decisions, event dispatch (`LibCSFML::Event` in), cursor choice, the frame (`render_frame`), the composite decisions (`composite_layer_to_window`, chrome borders) | `SFMLRenderer`, and the web flavour's renderer |
| `SFMLRenderer < WindowRenderer` | the native platform: the SFML window (its backend, `CrSFMLBackend.window`, which every window draw goes through), its events and cursors, the font, and the blocking loop's two waits (`run` = `start` + `WindowRenderer::BlockingLoop#run_loop`) | desktop apps (`CrymbleUI.run`) |
| `Testing::TestRenderer` | headless: no window, no OS loop; mirrors the loop's render decision (`loop_would_render?`) | the specs |

A platform implements `WindowRenderer`'s hooks (`has_window?`, `window_open?`, `window_size`, `poll_event`,
`display_window` + `after_display`, `present_after_failure`, `apply_window_title`, `apply_cursor`,
`on_window_resized`, `window_backend`, the backend factories) and runs the SAME decisions as every other platform -
nothing of the loop or the dispatch is copied per platform. A platform whose window system blocks includes
`WindowRenderer::BlockingLoop` and adds its two waits, `wait_event` and `pause` (SFML; the web, whose host owns the
frame clock, has neither). `has_window?` (false headless) is what the shared half's guards ask, not `window_open?`:
after a quit inside a dispatch, the iteration's frame still renders on the closed window, so its end
(`App#finish_frame`) runs.

**Driving the loop.** One iteration is: platform work due before it (`before_iteration`), the queued events
(`EventBatch` through `dispatch`), the expired timers, then `finish_iteration` - a pending rebuild, else the pull
(`RenderTrigger`), the input barrier's and the flushed frame's force, and the frame. Two drivers:

- `SFMLRenderer#run` blocks (`start`, then `BlockingLoop#run_loop`, until the window closes): with timers due it
  drains events and sleeps in chunks until the next one (a redraw, the barrier or a flushed frame ends the wait
  early); without timers it waits for an event. Its first
  iteration renders whatever it finds: with timers due, `needs_redraw = true` ends the first wait at once;
  without timers it waits in `wait_event` first, and the window system's own startup events (Resized,
  FocusGained on map) end that wait.
- `WindowRenderer#start` once, then `#tick` per host frame (a browser's `requestAnimationFrame`): the same
  iteration without the waits; returns whether it rendered. Its gate on input is the no-timer branch's: no
  draining while the barrier is up or after a frame whose end applied deferred work - a host frame paints that
  work first and takes the input at the next tick.

When timers fired, their verdict is ASSIGNED to the redraw decision (it can replace a redraw an event in the same
iteration forced; the iteration's pull then decides) - the loop's rule as it has always been, now stated once in
`WindowRenderer#fire_timers`. Pinned headlessly by `spec/rendering/window_renderer_spec.cr` (a scripted platform
driven with real `LibCSFML::Event`s, in the CI command) - `run_loop` there too, over a scripted wait: it returns
on a quitting first frame and on a quit with no timer pending (its limit: the script's wait raises where SFML's
blocks, and its pause raises - the timer branch's sleeps are not driven headlessly); through the real SFML window,
`start` + `tick` by `spec/autotest/ledger_parity_autotest.cr` and `run`'s idle timer path by the parity sweep
(`tools/sfml-parity.sh`), which timers alone drive to its end.

**The window lives on a pinned thread.** A GL context is current per OS thread, and Crystal's execution-context
runtime moves a scheduler blocked in a marked syscall (`Fiber.syscall`: `open()`, `flock`, `getaddrinfo`) onto
another OS thread - a render loop it moved finds no context current, and SFML's next `glXMakeCurrent` fails ("Failed
to activate the window's context"). So `SFMLRenderer` makes its window, cursors, font and clipboard in `start`
(`ensure_window`, never in the constructor), and `run` runs `start` and the loop through `CrymbleUI.on_gui_thread`
(`src/core/gui_thread.cr`): inline when the caller is already in an `Isolated` execution context (`CrymbleUI.run`
puts `build_tree` there too), else in a new one it waits for. A `start` + `tick` host drives the frames itself and must
already be on that thread (`ledger_parity_autotest` wraps itself in `CrymbleUI.on_gui_thread`). While the GUI thread runs, an
app's `spawn` and a `Signal#trap` handler run in parallel with it on the default context: they never touch widgets
or GL, and hand results over through the scheduler or a channel. A runtime without execution contexts (an older
Crystal, the web flavour's `-Dwithout_mt`) is single-threaded and runs inline. Pinned by
`spec/core/gui_thread_spec.cr` (headless: the block stays on one OS thread through the move the runtime makes, made
every time by `spec/support/thread_move.cr`; and `run` reaches its loop only through it).

### 3. Testability First

All business logic must be testable without rendering:

```crystal
# GOOD: Test observable widget state directly
it "button callback fires on click" do
  fired = false
  button = Button.new("OK") { fired = true }
  button.on_click
  fired.should be_true
end

# BAD: Requires visual inspection
it "menu stays open when clicking checkable item" do
  # Can't test without running app and looking at screen
end
```

## The Caching Challenge

Performance requires aggressive caching, but caching is the source of bugs. How do we cache safely?

### Cache Architecture

```
┌────────────────────────────────────────────────┐
│  CACHE LAYER SYSTEM                            │
├────────────────────────────────────────────────┤
│  Dynamic Cache (changes on interaction)        │
│  - Panel content, buttons, text                │
│  - Invalidate on: state changes                │
├────────────────────────────────────────────────┤
│  Never Cache (always render fresh)             │
│  - Menus, popups, tooltips                     │
│  - Animations, live updates                    │
└────────────────────────────────────────────────┘
```

### Explicit Cache Contracts

Widgets declare their caching behavior:

```crystal
abstract class Widget
  # Override to declare caching behavior
  def cache_policy : CachePolicy
    CachePolicy::Dynamic  # Default: cache but invalidate on state change
  end
end

enum CachePolicy
  Dynamic  # Cache but invalidate on state changes
  Never    # Always render fresh
end
```

In practice, `Dynamic` is the default for all widgets. `Never` is declared only by the drag ghosts, `GhostWidget` (the default, with its label) and `SimpleGhostWidget` (a custom preview's). All other widgets inherit `Dynamic` - a `VirtualMatrix`'s cursor and drag overlays among them: each is derived, its node capturing every input as a Source (the cursor flash phase included).

### Cache Invalidation Rules

Invalidation is **pull-based and mostly automatic**. A widget's primitives live in a memoized cache node; the reactive values it reads while painting (`reactive_property` fields, theme, zoom) are auto-captured as dependencies. When one of those values changes its version moves, the node is stale, and the widget re-renders on the next frame — nothing pushes `mark_needs_render`.

The remaining explicit signals are for things that aren't expressed as captured reactive reads:

- **`mark_needs_layout`** — a layout-affecting change (size/padding). Layout is an imperative pass, not a pull node, so it must be poked. Propagates to parent and children.
- **`mark_needs_render`** — kept only for structural widget *state* (`visible`/`enabled`/`focus_highlighted`) and a few method-level marks (drag/reflow), which are gates rather than paint content.

See `docs/REACTIVITY.md` for how auto-capture and version counting answer "is this stale?" cheaply.

## DrawPrimitive: Backend-Agnostic Rendering

### Primitives are Pure Data Structures

**Critical**: DrawPrimitives are data, not code. They describe "what to draw", not "how to draw it".

```crystal
# Pure data - no rendering logic, no backend dependencies
abstract struct DrawPrimitive
end

struct FillRect < DrawPrimitive
  property bounds : Rect
  property color : Color
end

struct DrawText < DrawPrimitive
  property text : String
  property position : Vec2
  property color : Color
  property size : Float64
end

struct DrawLine < DrawPrimitive
  property from : Vec2
  property to : Vec2
  property color : Color
  property width : Float64
end

struct DrawCircle < DrawPrimitive
  property center : Vec2
  property radius : Float64
  property color : Color
  property fill : Bool
end

struct FillTriangle < DrawPrimitive
  property p1 : Vec2
  property p2 : Vec2
  property p3 : Vec2
  property color : Color
end

struct DrawRect < DrawPrimitive  # rectangle outline
  property bounds : Rect
  property color : Color
  property width : Float64
end

# Clipping — see "Clipping" subsection below
struct PushClip < DrawPrimitive
  property rect : Rect
end

struct PopClip < DrawPrimitive
end

struct DrawImage < DrawPrimitive
  getter source : ImageSource
  property bounds : Rect
  property color : Color  # tint/alpha; Color.white = no tint
end
```

### Benefits of Primitive-Based Rendering

1. **Backend Independence**: Primitives know nothing about SFML, OpenGL, or any renderer
2. **Testability**: Assert on primitive list without any rendering
3. **Serializability**: Save/load/replay rendering commands
4. **Debuggability**: Inspect exactly what was drawn
5. **Swappable Backends**: Same primitives → different renderers

```crystal
# Test rendering without any backend
it "checked menu item produces checkmark primitive" do
  item = MenuItem.new("Dark Mode", checked: true)
  primitives = item.to_primitives(bounds)

  checkmark = primitives.find { |p| p.is_a?(DrawText) && p.text == "✓" }
  checkmark.should_not be_nil
end
```

### Primitive DSL (No Boilerplate)

Widgets use a DSL to build primitives declaratively:

```crystal
module PrimitiveBuilder
  @primitives : Array(DrawPrimitive)?

  # DSL entry point
  def primitives(&block) : Array(DrawPrimitive)
    @primitives = [] of DrawPrimitive
    yield
    @primitives.not_nil!
  end

  # DSL methods - append to @primitives
  def fill_rect(bounds : Rect, color : Color) ...
  # fill_background: like fill_rect but uses ceil(width/height) to cover the
  # pixel-snapped widget backend when the widget sits on a fractional position
  # (avoids a 1px transparent strip at the right/bottom edge on some window widths).
  def fill_background(bounds : Rect, color : Color) ...
  def draw_text(text : String, pos : Vec2, color : Color, font_scale : Int32 = 0)
    size = FontSizing.calculate_size(font_scale)
    if font = Widget.font
      left_offset, top_offset = font.get_text_offsets(text, size)
      adjusted_pos = Vec2.new(pos.x - left_offset, pos.y - top_offset)
      @primitives.not_nil! << DrawText.new(text, adjusted_pos, color, size)
    else
      @primitives.not_nil! << DrawText.new(text, pos, color, size)  # fallback: no font loaded
    end
  end
  # vcentered_text_y: returns the local Y that vertically centres one text line
  # in a band by the real ink height (reference_height), not the em size.
  def vcentered_text_y(band_height : Float64, font_scale : Int32 = 0, band_top : Float64 = 0.0) : Float64 ...
  # vcentered_block_y: the same for a BLOCK of `line_count` lines — centred when the block
  # fits, and anchored exactly where a single line would sit when it does not, so a
  # multi-line cell keeps its row's shared baseline. Identical to vcentered_text_y at
  # line_count == 1, at every band height. Prefer it wherever the text may contain '\n'.
  def vcentered_block_y(band_height : Float64, line_count : Int32, font_scale : Int32 = 0, band_top : Float64 = 0.0) : Float64 ...
  def draw_line(from : Vec2, to : Vec2, color : Color, width : Float64 = 1.0) ...
  def draw_circle(center : Vec2, radius : Float64, color : Color, fill : Bool = true) ...
  def fill_triangle(p1 : Vec2, p2 : Vec2, p3 : Vec2, color : Color) ...
  def draw_rect(bounds : Rect, color : Color, width : Float64 = 1.0) ...  # outline
  # Clipping — push/pop a scissor rect; consumed by the renderer (see "Clipping" below)
  def push_clip(rect : Rect) ...
  def pop_clip ...
  # draw_check_glyph: shared checkbox/checkmark glyph (outline box + state mark).
  def draw_check_glyph(state : CheckState, rect : Rect, box_color : Color, check_color : Color, ...) ...
end
```

### Where content sits in a band

One rule governs every label, number and value the library places vertically, and it is stated
here because it is the thing three separate mechanisms used to answer differently:

> **Content is CENTRED in what the band leaves of its region - and the band takes no more of a
> region than the region exceeds ONE LINE - then confined to its own box.**

A region is the cell's own row for an ordinary cell and for a ruler number; the whole SPAN for a
compound. That is the entire rule — no conditions, no thresholds, and no distinction between a row
and a span:

```
give    = max(0, region.size - hold)                     # hold: one default line's box
lo      = band.lo clamped into [region.lo, region.lo + give]
hi      = band.hi clamped into [region.hi - give, region.hi]
natural = lo + (hi - lo - content) / 2       # a MULTI-LINE block anchors at lo instead
```

`hold` is one default line's placed box (`VirtualMatrix#line_extent`, `#column_extent` for the
column ruler on X), so it scales with zoom. A one-line row gives the band nothing: an edge - the
panel's bottom as it shrinks, the sticky header as the rows scroll - cuts it where it sits, like its
background (UC-5, reported 2026-09-30: the row's label used to ride its padding up as the edge cut
it). A taller region gives exactly its excess, so its label slides until one line of it is left and
then leaves with that line. The matrix gives a non-compound region no taller than `hold` no ink
region at all (nothing can move it), which also keeps a multi-line value that overflows a one-line
row where it sits at rest.

It reached this form on 2026-09-11, after two days of branches that each served one field report and
broke another. What made them look necessary was a WRONG READING of the oldest of them: "sticky"
(#93-#96) was taken to mean "the label's offset inside its own span changes", so the rule grew
clauses to hold that offset rigid. Sticky means STOPPED — the label halting at the band edge while
the rows keep scrolling — and that is what a POSITION clamp does. Clamping the REGION never halts
anything. Measured on the reporting fixture: 84 steps while a group leaves, none of them stalled,
the label moving at half the scroll throughout and landing within 1.5px of its last visible row.

Everything else the reports asked for falls out of the one line, rather than being asked for:

| behaviour | why it happens |
|---|---|
| a fully visible region centres plainly | the slice IS the region |
| a one-line row cut by an edge keeps its label where it sits | it gives the band nothing (UC-5) |
| a region taller than the band centres in the BAND | the slice is the band; it stays there however the row grows |
| a group leaving takes its label with it, never stalling | the slice shrinks continuously; no position is ever pinned |
| ...and the label leaves with the group's last visible line | with one line left, the region gives no more (#93-#96, UC-26) |
| resizing a cut row across one line moves its label continuously | the give grows from 0 with the excess; there is no threshold |
| a group arriving shows its label at once | the slice grows from the far edge, the mirror of leaving (#45/#50) |
| both edges move a label at the same rate | one moving end, so half the scroll, whichever end (#105-#108) |
| a ruler number and its cell never part | they share a region, so they share a slice, so they share a centre |
| adjacent labels never converge and stack | each is clamped into its OWN region, never into a shared band |

**Levelness is not a second rule — it is what centring produces when two cells share a region.**
Enforcing it directly is what broke this arc: `docs/PLACEMENT_CASES.md` has the table that answers
"should these two be level?" by asking whether they name the same region.

In one expression:

```
THREE STEPS, three jobs, in this order:

  centred_in       where it WANTS to be   — centred in what the band leaves of the region, which
                                            keeps at least one line (`hold`) of it
  held_in_region   keep it in its REGION  — plus a floor at the band for a PINNED clone, a fact the
                                            matrix TELLS the rule (its Y box comes from
                                            StickyMath.compound_axis, so it is held while the span
                                            scrolls); the floor yields as the span leaves, by the
                                            same `hold`, or the label would stall at the edge
  confine          keep it in its BOX     — the box as it is NOW, which the region's copy may not
                                            be: auto-size can re-fit a row in the same frame

A MULTI-LINE block anchors at the slice's start instead of centring in it; that is the rule's one
asymmetry and the row's quantised height is what forces it (see below).
```

The clamp is on the SLICE, never on the position: that is what keeps a line together, because every
cell of a line shares a region and therefore a slice. A `band_lo + padding` floor measured in each
cell's own glyph — which is what stood here until 2026-09-10 — moves a ruler number and its cell by
different amounts, and it has no counterpart at the far edge at all.

**A multi-line block anchors at its region's top rather than centring**, and this is the rule's one
asymmetry. Auto-size fits a row to the block's NATURAL height, which carries the block's own leading
and padding — the row ends up some 40px taller than the ink in it. Centred, that slack splits and the
row's text starts 24.5px below its top grid line where every ordinary row starts 3px below it: "more
space to the upper grid than other rows" (#79). Reading starts at line 1, so the slack belongs after
the text. Both placement paths — the one for a cell with an ink region and the plain one for a cell
without — must anchor the same way, or the seam shows: letting only one of them centre made a block
reverse direction mid-scroll at the frame its region appeared.

**BOUNDING BY THE REGION IS WHAT MAKES THIS SETTLE.** Everything that thrashed through 2026-09-08
came from content that could be pulled arbitrarily far to chase the viewport's edge: it tracked that
edge 1:1 while the panel resized (#74/#75), reversed direction when a second clamp took over
(#69-#73), and needed a taper to hand back continuously — a taper that went slack exactly when the
panel collapsed and dropped a label out through the bottom border (#80/#81). Clamped to a SLICE of
its own region, content can never travel further than that region does: it moves at half the input's
rate at most, stops when the slice is down to one line of its region, and leaves with that line.
Nothing left to track, reverse, or taper. Wolfgang stated the bound himself:
*"every cell should be visible as long as possible, but not scrolled more to the top or left than
normal top/left aligned; except compound cells"* — and `slice.lo >= region.lo` is exactly that.

**Everything below falls OUT of that expression rather than being asked for**, which is why it
replaced a three-term formula, an arrival clause and a separate box-clipping mechanism:

| behaviour | why it happens |
|---|---|
| a fully visible region centres plainly | the slice IS the region; every clamp is inert |
| a region taller than the band centres in the BAND | the slice is the band, so its centre is the band's centre — and it stays there however the row grows, because both ends are clamped |
| a region on its way out takes its content with it | the slice shrinks from the leading edge down to one line of the region, and the content leaves with that line |
| a region arriving from below shows its content as its first line arrives | the slice shrinks from the far edge instead, down to that first line - the mirror of the same clause |
| a ruler number and its cell never part | they share a region, so they share a slice, so they share a centre — whatever their glyph sizes |
| adjacent labels never converge and stack | each is clamped into its OWN region, never into a shared band |
| a group you can see all of leaves with its group | its slice keeps one line of the span, so the label lands on the last line and leaves with it |
| a group hanging off the bottom keeps moving as the panel grows | its slice grows with the panel, so its centre moves at HALF the panel's rate and settles when the whole span is on screen — never riding the edge 1:1 (#103/#104) |

**Continuity is the property, not a nicety.** Swept across `region_size == band` the anchor holds a
constant slope with no step. A placement written as separate formulas either side of "does it fit"
made text jump a whole line in the running app, and every threshold since has produced the same
class of report — a label jumping 1-3px as some branch engaged.

**The one clause that is NOT continuous, and why it stays:** content that cannot be shown whole AND
is more than one line is not moved at all — it stays where its widget put it, scrolls with its box
and is clipped by it, because otherwise a long value would be pinned to the viewport and you could
never read past its first screenful (core `doc/08-shapes.md`, UC-3). That steps slightly when a
resize grows the band past the content's extent. It is the least visible discontinuity available: it
bites on a value you are scrolling through, never on a label. A SINGLE line never takes the exit
however thin the band — it has no second screenful to reach, and opting it out cost a 198.5px jump
for 1px of resize at the frame the band passed one line's height.

**Deliberately given up (2026-09-07):** an arriving region's label parks at the trailing edge instead
of riding in with its rows at content speed. While a region arrives, the near edge of its visible
part moves with the rows and the far edge is the viewport, so anything centred in that window moves
at HALF the region's speed — visibility and content-speed arrival cannot both hold. Visibility was
judged worth more; the history is in
`spec/widgets/virtual_matrix/compound_enters_at_content_speed_spec.cr`.

**It is a structural test, never a widget-type test.** The one question asked is *does this cell
name more than one line* (`line_span`: `lo_r != hi_r`). Nothing asks whether a cell is a header, a
ruler, a rank or a value, and nothing asks whether it is multiline — `is_multiline` is not a term in
the rule. A multiline block is simply *taller*, so it is more often the one that does not fit the
band and is therefore left to scroll. That is what lets the rule survive a cell factory returning an
arbitrary `Widget`.

**Beware the near-miss predicate.** "Does the span differ from the box" looks like the same question
and is not: it is true only while `StickyMath.compound_axis` has PINNED the box, which was 2 of 325
live cells in the demo. Using it silently unheld every compound header that happened not to be
shifted (caught by I2 on `cell:r2c`, 2026-09-08).

**Composition with the block regimes.** When the content does not fit, the fallback is
`vcentered_block_y`'s own answer, which top-aligns an overflowing block so line 1 — what you read
first — is never the cut one. The holding rule therefore never overrides that property; it only ever
applies to content small enough to be shown whole. A ROW's block is never moved above that anchor:
the ceilings (its region's end, its box's) yield to it and it overflows at the bottom, which is the
answer with no region at all - so a row's block does not step when an edge gives it one. A SPAN's
block, placed by its region at rest too, stays contained (`PrimitiveBuilder#place_ink`).

**What a single line does.** In a row no taller than one line it stays where it sits and either edge
cuts it, exactly as it cuts the row's background (UC-5): it is never pulled up off the viewport's
bottom edge (#74/#75, and again 2026-09-30), and never pushed down into what is left of its row under
the header (it was until 2026-10-01; #82 reversed). In a taller row it slides into view by no more
than the row exceeds one line, then leaves with that line.

**What a COMPOUND does.** The same, against its SPAN — which can be many times the viewport's height,
so the middle of that span, where the label naturally sits, is routinely below the fold. The band may
take all of the span but one line, so the label is pulled up into view, at most to its span's top.
Without that it simply vanishes while its group is plainly on screen (#80/#81: `a` dropping out
through the bottom border; and I2 caught the same thing at y=648 against a band ending at 600).

**The paragraph that used to be here was wrong**, and it is worth recording why: it claimed a short
value in a tall row is held, and that this is what makes a ruler number, a row header and the value
beside it land on one line instead of three. Those three name the SAME LINE — they agree because
they share an extent, not because they are displaced together. Holding merely displaced all three
equally, so it did not break the alignment it was credited with creating. The alignment is now
asserted directly (I9) rather than assumed, and asserting it found two real defects the old
explanation had hidden: the ruler centred its number in the full row PITCH while every cell is laid
out at pitch MINUS the gutter (a constant 1.5px, every row, every scroll position), and the hold
clamped each item by its OWN content height, so a small ruler glyph and a full-height cell glyph
were pushed by different amounts and parted company by up to 4.2px on a cut row.

**Two harnesses, and they catch different things.** `placement_invariants_spec` holds the named
cases, each written after a field report. `placement_sweep_spec` is the general one: five fixtures
by four inputs, a pixel at a time, checking jump, velocity, reversal, both bounds, visibility and
box containment on every label in every frame. The named cases cannot find what nobody thought to
look for — the sweep found a compound label jumping 198.5px for one pixel of resize, at a single
panel height, in one fixture, because the not-moved exit for long values was also swallowing
single-line labels when the band passed one line's height.

**Usage**:
```crystal
class MenuItem < Widget
  include PrimitiveBuilder

  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    primitives do
      # Declarative, no array boilerplate!
      fill_rect(bounds, @hover_color) if @hovered
      draw_text("✓", checkmark_pos, text_color) if @checked
      draw_text(@label, label_pos, text_color)
      draw_text(@shortcut, shortcut_pos, @shortcut_color) if @shortcut
    end
  end
end
```

## Widget Property Macros

Widget fields are declared with macros that wire up reactivity and reconciliation. The reactive model behind them — auto-capture, version counting, the pull render trigger — is documented in `docs/REACTIVITY.md`; this section only catalogs the macros and when to reach for each. (The old `render_property` / `layout_property` macros, which pushed `mark_needs_render`/`mark_needs_layout` from the setter, have been **removed**; see `docs/MIGRATION.md` for the before/after.)

### The three macros

The `Widget` base class (`src/core/widget.cr`) provides:

| macro | what it gives you | use it for |
|---|---|---|
| **`reactive_property name : T`** | a `Source(T)` field + a getter that **auto-captures** when read in `to_primitives`, and a setter that notifies dependents | any reactive value — **the default** |
| **`reconcile_property name : T`** | a *plain* ivar (no `Source`) carried across a DSL rebuild via `@[Reconcile]` | a managed `Widget` ref — infrastructure, never painted (a widget's own `Layer` carries by its type, no macro; `@[Reconcile]` on one is a compile error) |
| **`theme_property name, key`** | a getter that resolves the global `Theme` color live (an explicit override wins) | a color that should follow the theme |

```crystal
class Button < Widget
  include PrimitiveBuilder

  reactive_property text_color : Color           # read in to_primitives → change re-renders
  reactive_property background_color : Color
  reactive_property padding : Float64                # read in measure → a change re-lays out what it reaches
end
```

**Where it is read decides the channel; one flag refines `reactive_property`:**

- read in `to_primitives` → a change re-renders; read in `measure` (the size queries) → it is a layout input: the
  widget re-asks the answers it gave, and only what they moved re-lays out (docs/RENDERING_LAWS.md, "A layout input
  change"); read only in `perform_layout` → placement, served by its setter (REACTIVITY.md).
- **`reconcile: true`** — the value survives a DSL rebuild (`@[Reconcile]` plus a plain build-shadow that the reconciler compares by `==`). Use for state that must persist across rebuilds (e.g. `scroll_offset`, a selected color).

**Rule of thumb: Source-back what renders.** Read the field's *getter* (`text_color`, never the `@text_color` ivar — that's the raw `Source` object) inside `to_primitives`, and a change re-renders automatically. A field never read while painting doesn't earn a `Source`: a managed object uses `reconcile_property`, and a handful of structural state fields (`visible`/`enabled`/`focus_highlighted`) keep an explicit `mark_needs_render` because they're gates, not paint content. (A rebuild carries `focus_highlighted` onto the fresh instance WITHOUT that mark - see "copy_state_from carries state" above.)

See `docs/REACTIVITY.md` for *why* this works (reading a value is what declares the dependency, so an edge can never be forgotten) and for the one case where you reach for a bare `Source(T)` (a global signal with no widget to hang a property on).

### Layout Template Method Pattern

The Widget base class uses a template method pattern for incremental layout optimization:

```crystal
# Base class handles skip check
def layout(constraints : BoxConstraints, position : Vec2)
  if can_skip_layout?(constraints)
    @bounds = Rect.new(position, @bounds.size)  # Just update position
    return
  end
  @state = WidgetState::Clean
  perform_layout(constraints, position)  # Delegate to subclass
  @last_constraints = constraints
end

# Subclasses implement this instead of layout()
abstract def perform_layout(constraints : BoxConstraints, position : Vec2)
```

**Benefits:**
- Clean widgets with unchanged constraints skip layout entirely
- Only the dirty path from leaf to root re-layouts (O(path) instead of O(n))
- Position-only changes still work (just update bounds, no recursion)

See `LAYER_RENDERING_ARCHITECTURE.md` for full details on incremental layout.

See `GRACEFUL_DEGRADATION.md` for render-time exception handling and recovery.

### When NOT to Use Property Macros

`reactive_property` is the default. Reach for a hand-written setter only when a write needs *extra* logic — clamping, re-deriving a sibling field, restarting a timer. Even then, prefer to keep the value in a `Source` (declared via `reactive_property`) so the dependency is still auto-captured; do the extra work in an overriding setter that delegates to it. A plain ivar with a manual `mark_needs_render` is reserved for the few structural-state fields that are gates rather than paint content.

## Layered Widget Composition

Widgets form layers, from primitive to complex. All share the same interface: `to_primitives()`.

### Layer 1: Primitive Widgets

Directly produce DrawPrimitives:

```crystal
class Text < Widget
  include PrimitiveBuilder

  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    primitives do
      draw_text(@text, bounds.position, @color, @font_scale)
    end
  end
end

```

### Layer 2: Composite Widgets

Aggregate primitives from children OR produce directly:

```crystal
class Button < Widget
  include PrimitiveBuilder

  # Option A: Produce primitives directly
  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    primitives do
      fill_rect(bounds, @bg_color)
      draw_text(@label, center_pos(bounds), @text_color)
    end
  end

  # Option B: Use child widgets (if built with DSL)
  # def to_primitives(bounds : Rect) : Array(DrawPrimitive)
  #   children.flat_map { |child| child.to_primitives(child.bounds) }
  # end
end
```

### Layer 3: Container Widgets

Lay out children; the renderer visits each child's layer independently — the parent does **not** aggregate child primitives into its own return. `VStack` and `HStack` emit only an optional background fill (or an empty array):

```crystal
class VStack < Widget
  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    if color = background_color
      primitives { fill_background(bounds, color) }
    else
      [] of DrawPrimitive
    end
  end
end
# HStack is identical in structure
```

### Layer 4: Pure Containers

Some complex widgets delegate all painting to specialised child widgets on their own layers and return nothing themselves:

```crystal
class WindowPanel < Widget
  # Chrome and Content are separate child widgets on separate layers;
  # WindowPanel itself has nothing to paint.
  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    [] of DrawPrimitive
  end
end
```

**Key**: Every widget has a `to_primitives()` method; containers that delegate entirely to children simply return an empty array.

## Cache Implementation Strategy

### Two-Level Caching: Primitives + Layer Buffers

**Important**: Cache primitives per widget (lightweight); pixels are cached per LAYER, never per widget.

#### Primitive Cache (Level 1) - ESSENTIAL

**Purpose**: Architectural separation + minor performance benefit
- Enables unit testing (assert on primitives without rendering)
- Backend independence (primitives work with any renderer)
- Cheap to store (~200 bytes per widget)
- Avoids re-running `to_primitives()` logic

**Always used**: Yes, for the Dynamic policy

#### Layer Buffer (Level 2) - THE PIXELS

**Purpose**: a layer's buffer holds its widgets' pixels across frames
- Stores rendered pixels in GPU memory (2MB per 800x600 buffer)
- A pass repaints only its damage - where the layer's record and its widgets now differ - from the
  widgets' cached primitives (Level 1); unchanged widgets keep their pixels
- A drag or a scroll inside the buffer moves or resamples the buffer, repainting nothing

**Always used**: every layer repaints damage - the one render path (LAYER_RENDERING_ARCHITECTURE.md, "Damage Repaint")

### Base Widget Class Manages ALL Caching

**Critical Design**: Widget subclasses NEVER touch cache code. Base class handles everything.
`cache_policy` selects how the primitives are cached:

- **`Never`** — always regenerate (menus, popups, animations). No node.
- **`Dynamic`** (the default) — primitives live in a **memoized pull node** (`Cached(Array(DrawPrimitive))`, `src/core/cached.cr`) whose recompute is `to_primitives`. The node auto-captures the reactive values it reads while painting and is validated by **version**, not by a dirty flag: a clean node returns its memoized result with no `to_primitives` call; a change to a captured `Source` (or a `touch` from `mark_needs_layout`/content) moves the version, and the next read re-derives. Correct by construction — a value the widget reads can't be forgotten.

```crystal
# Widget base class (widget.cr) — sketch; see src/core/widget.cr for the real thing
abstract class Widget
  @primitives_node : Cached(Array(DrawPrimitive))?   # Dynamic policy

  def get_primitives(bounds : Rect) : Array(DrawPrimitive)
    case cache_policy
    in CachePolicy::Never   then to_primitives(bounds)
    in CachePolicy::Dynamic then (@primitives_node ||= make_node).get  # version-keyed, auto-capturing
    end
  end

  def cache_policy : CachePolicy
    CachePolicy::Dynamic
  end

  # Subclasses override this to describe what to draw.
  # The base class provides a concrete default (empty array) so pure-container
  # widgets like WindowPanel need not override it.
  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    [] of DrawPrimitive
  end
end
```

`needs_render?` for a node-backed widget is derived from the node (`!node.valid?`), not a flag — see `docs/REACTIVITY.md` for the version-counting that makes this cheap.

### Subclasses: Just Describe, Don't Cache

**Widget authors focus only on "what to draw", never "when to cache"**

```crystal
class MenuItem < Widget
  include PrimitiveBuilder

  # 1. Declare cache policy (optional - defaults to Dynamic)
  def cache_policy : CachePolicy
    CachePolicy::Dynamic
  end

  # 2. Describe what to draw - NO cache management!
  def to_primitives(bounds : Rect) : Array(DrawPrimitive)
    primitives do
      fill_rect(bounds, @hover_color) if @hovered
      draw_text("✓", pos, color) if @checked
      draw_text(@label, pos, color)
    end
  end

  # That's it! No cache field, no cache logic
  # Base class handles all caching automatically
end
```

**Benefits**:
1. Widget authors never write cache code
2. Consistent caching behavior across all widgets
3. Cache strategy can be changed globally
4. Simple, declarative approach

### Layer-Based Render Caching

Texture-level caching is handled by the layer architecture, not a per-widget `RenderCache` object. Each `Layer` owns a `RenderBackend` (an off-screen texture); the `LayerRenderer` composites all layers onto the window each frame. No widget holds a render backend: every layer repaints damage from a record of what its buffer holds. The `buffer_origin` mechanism within viewport-cache layers handles large virtual grids by keeping only a window of rows/columns in GPU memory and shifting the origin on scroll.

See `docs/LAYER_RENDERING_ARCHITECTURE.md` for the full layer tree, damage-repaint, and buffer-origin model.

### Cache Benefits with Primitives

1. **Lightweight**: Primitives are small structs, cheap to cache
2. **Testable**: Assert on cached primitives without rendering
3. **Clear invalidation**: Primitive-cache staleness (version key) vs layer re-composite

## The Resulting Architecture

The primitive-based pipeline is fully in place. The durable shape it settled into:

- **DrawPrimitive infrastructure**: a `DrawPrimitive` base with concrete structs (`FillRect`, `DrawText`, …) and the `PrimitiveBuilder` DSL mixin. Every widget implements `to_primitives(bounds)`; the old `render(context)`/`PaintContext` path is gone.
- **Backend-only renderer**: `SFMLRenderer` executes primitives and knows nothing about widgets.
- **Cache policies**: a `CachePolicy` enum (`Never`/`Dynamic`) on `Widget`, with `Dynamic` the default. `Never` is declared only by the drag ghosts, `GhostWidget` and `SimpleGhostWidget` (a `VirtualMatrix`'s cursor overlay is `Dynamic`, derived from Sources). All other widgets inherit `Dynamic`. There is no ad-hoc per-widget cache-skipping (`is_a?(Popup)` checks) — policy plus the version-keyed node decide everything.

**Optional optimizations not enabled**: batched primitive rendering, GPU acceleration via alternate backends. (Dirty-rectangle repaint is the render path itself: every layer repaints its damage.)

## Testing Strategy

### Unit Tests (Primitive Layer)

Test primitive generation without any rendering:

```crystal
describe MenuItem do
  describe "#to_primitives" do
    it "produces checkmark when checked" do
      item = MenuItem.new("Dark Mode", checked: true)
      bounds = Rect.new(0.0, 0.0, 200.0, 24.0)

      primitives = item.to_primitives(bounds)

      # Assert on primitives - no rendering needed!
      checkmark = primitives.find { |p|
        p.is_a?(DrawText) && p.text == "✓"
      }
      checkmark.should_not be_nil
    end

    it "produces correct number of primitives when hovered" do
      item = MenuItem.new("Copy", "Ctrl+C")
      item.on_mouse_enter  # Set hovered state
      bounds = Rect.new(0.0, 0.0, 200.0, 24.0)

      primitives = item.to_primitives(bounds)

      # Should have: hover background + label + shortcut
      primitives.size.should eq(3)
      primitives[0].should be_a(FillRect)  # Hover background
      primitives[1].should be_a(DrawText)  # Label
      primitives[2].should be_a(DrawText)  # Shortcut
    end

    it "uses correct colors for text" do
      item = MenuItem.new("Test")
      bounds = Rect.new(0.0, 0.0, 200.0, 24.0)

      primitives = item.to_primitives(bounds)

      text_primitive = primitives.find { |p| p.is_a?(DrawText) }.as(DrawText)
      text_primitive.color.should eq(Color.new(0, 0, 0, 255))
    end
  end
end
```

### Integration Tests (Widget Layer)

```crystal
describe MenuItem do
  it "fires callback on click" do
    clicked = false
    item = MenuItem.new("Test") { clicked = true }

    item.on_click

    clicked.should be_true
  end
end
```

### Pixel Tests (Rendering Verification)

Verify that primitives actually render to pixels correctly using `TestRenderBackend`:

**What is Pixel Testing?**
- Validates that rendering logic produces actual pixel output (not blank/white)
- Catches bugs where primitives are generated but coordinates are wrong
- Tests the full rendering pipeline without SFML window
- Lightweight: No GPU, no display, pure CPU-based rendering

**TestRenderBackend Usage**:
```crystal
require "../../src/testing/test_render_backend"

# Create backend with size and optional background color
backend = CrymbleUI::Testing::TestRenderBackend.new(
  200,  # width
  200,  # height
  CrymbleUI::Color.new(255, 255, 255, 255)  # Optional: white background
)

# Render primitives
primitives.each do |primitive|
  backend.execute_primitive(primitive)
end

# Check pixels: verify non-white pixels exist (content rendered)
white = CrymbleUI::Color.new(255, 255, 255, 255)
non_white_count = 0

20.times do |y|
  20.times do |x|
    pixel = backend.get_pixel(x, y)
    non_white_count += 1 if pixel && pixel != white
  end
end

# Assert that content was actually rendered
non_white_count.should be > 0
```

**Common Patterns**:

1. **Testing button rendering** (spec/rendering/actual_rendering_output_spec.cr):
   ```crystal
   it "renders button to layer texture (not blank)" do
     # Setup widget tree
     window = CrymbleUI::Window.new("Test", 800, 600)
     panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
     button = CrymbleUI::Button.new("Click") { }

     panel.add_child(button)
     window.add_child(panel)

     # Layout
     constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
     window.layout(constraints, CrymbleUI::Vec2.zero)

     # Create test backend matching layer size
     layer = panel.layer.not_nil!
     backend = CrymbleUI::Testing::TestRenderBackend.new(
       layer.bounds.width.to_i,
       layer.bounds.height.to_i,
       CrymbleUI::Color.new(255, 255, 255, 255)
     )

     # Render widgets to backend (with layer coordinate translation)
     layer_offset_x = layer.content_rect.x # the render origin: the owner's content-space rect
     layer_offset_y = layer.content_rect.y

     layer.widgets.each do |widget|
       widget_abs = widget.absolute_bounds
       primitives = widget.get_primitives(widget.bounds)

       primitives.each do |primitive|
         # Translate from absolute coords to layer-local coords
         case primitive
         when CrymbleUI::FillRect
           local_bounds = CrymbleUI::Rect.new(
             widget_abs.x - layer_offset_x,
             widget_abs.y - layer_offset_y,
             primitive.bounds.width,
             primitive.bounds.height
           )
           backend.fill_rect(local_bounds, primitive.color)
         # ... handle other primitive types
         end
       end
     end

     # Verify pixels: button should render (not blank)
     white = CrymbleUI::Color.new(255, 255, 255, 255)
     non_white_pixels = 0

     20.times do |y|
       20.times do |x|
         pixel = backend.get_pixel(x, y)
         non_white_pixels += 1 if pixel && pixel != white
       end
     end

     non_white_pixels.should be > 0
   end
   ```

2. **Testing coordinate translation** (layer-local vs absolute):
   ```crystal
   it "translates widget absolute coords to layer-relative coords" do
     # Setup and layout
     window = CrymbleUI::Window.new("Test", 800, 600)
     panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 200.0, 150.0)
     button = CrymbleUI::Button.new("Button") { }

     panel.add_child(button)
     window.add_child(panel)

     constraints = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
     window.layout(constraints, CrymbleUI::Vec2.zero)

     layer = panel.layer.not_nil!

     # With parent-relative bounds:
     # - button.bounds is relative to panel (e.g., x=0, y=30)
     # - button.absolute_bounds is in window coords (e.g., x=100, y=130)
     # - layer.content_rect is absolute (panel position, e.g., x=98, y=98) - its render origin

     # Calculate layer-local coordinates for rendering
     button_abs = button.absolute_bounds
     layer_offset_x = layer.content_rect.x # the render origin: the owner's content-space rect
     layer_offset_y = layer.content_rect.y

     button_local_x = button_abs.x - layer_offset_x
     button_local_y = button_abs.y - layer_offset_y

     # Verify coordinates are within layer bounds
     button_local_x.should be >= 0
     button_local_y.should be >= 0
     button_local_x.should be < layer.bounds.width
     button_local_y.should be < layer.bounds.height
   end
   ```

**When to Use Pixel Testing**:
- ✅ Verifying layer rendering produces non-blank output
- ✅ Testing coordinate translation (absolute → layer-local)
- ✅ Catching rendering bugs where primitives exist but pixels don't
- ✅ Validating that a damage pass repaints only what changed
- ❌ Not needed for primitive-level tests (use `to_primitives()` assertions)
- ❌ Not needed for behavior tests (use state-level tests)

**Key Benefits**:
1. **Catches coordinate bugs**: Primitives might be generated with wrong offsets
2. **No visual inspection**: Automated verification of actual pixel output
3. **Fast**: CPU-based, no GPU/window initialization
4. **Deterministic**: Same primitives → same pixels every time

### Visual Tests (Rendering Layer)

Only final SFML rendering needs visual verification. Pixel tests cover rendering logic.

## Benefits

### Primary Goals Achieved

1. **100% Testable Logic**
   - State behavior: Unit test without rendering
   - Primitive generation: Assert on output without backend
   - No more "run app and look" debugging

2. **Clear Separation of Concerns**
   - UI DSL: Structure (widget tree)
   - State: Logic (behavior)
   - Primitives: Description (what to draw)
   - Renderer: Execution (backend-specific)

3. **No More Cache Bugs**
   - Explicit cache policies (Never/Dynamic)
   - Clear invalidation rules
   - No ad-hoc "skip this widget" checks

4. **Backend Independence**
   - Swap SFML → OpenGL → Canvas by changing renderer
   - Same primitives work everywhere
   - Test rendering without graphics hardware

5. **Performance Without Complexity**
   - Two-level caching: primitives per widget + one buffer per layer
   - Lightweight primitive structs
   - Aggressive caching where safe

6. **Debuggability**
   - Inspect primitive list to see what was drawn
   - Serialize primitives for replay/debugging
   - State changes are explicit events

7. **Maintainability**
   - Logic is separated, easy to understand
   - Each layer has single responsibility
   - Can reason about each layer independently

## Text Measurement and Rendering

### The SFML Text Padding Problem

SFML text has built-in padding/offsets that must be handled consistently between measurement and rendering:

**SFML Text Bounds**:
- `local_bounds`: Full bounding box including padding (left/top can be negative)
  - `left`: Offset from position to first pixel (often negative, e.g., -2)
  - `top`: Offset from position to first pixel (often negative, e.g., -3)
  - `width`: Full extent including padding
  - `height`: Full extent including padding
- `global_bounds`: Visual text only, excludes some padding
  - `width`: Visual width only
  - `height`: Visual height only

### Architectural Decision: Measure and Render with Padding (Option A)

**Rule**: Measurement and rendering must use the SAME bounds. We chose to include SFML padding in BOTH.

**Implementation**:

1. **Measurement** (`Widget.measure_text` in widget.cr, delegates to `SFMLFont#measure_text`):
   ```crystal
   def self.measure_text(text : String, size : Float64) : Size
     return Size.new(0.0, 0.0) unless font = @@font
     key = {text, size}
     return cached if cached = @@measure_text_cache[key]?  # per-{text,size} memoization
     result = font.measure_text(text, size)
     # SFMLFont: width = local_bounds.width (the WIDEST line), height = get_line_spacing
     # (consistent across glyphs) x the LINE COUNT — SFML renders '\n' natively, so a
     # measurement of one line would reserve a third of what a 3-line string paints
     @@measure_text_cache[key] = result
     result
   end
   ```
   The cache is a class-level `Hash(Tuple(String,Float64), Size)` initialised at startup and flushed whenever the font changes.

2. **Rendering** (`draw_text` in primitive_builder.cr):
   ```crystal
   # Takes font_scale : Int32 (passed to FontSizing.calculate_size for zoom-aware sizing)
   def draw_text(text : String, position : Vec2, color : Color, font_scale : Int32 = 0)
     size = FontSizing.calculate_size(font_scale)
     if font = Widget.font
       # Left offset: text's own local_bounds.left.
       # Top offset: reference_top(size) — cached per font size using the glyph "Ag",
       #   so all same-size text shares the same baseline regardless of content.
       left_offset, top_offset = font.get_text_offsets(text, size)
       adjusted_position = Vec2.new(position.x - left_offset, position.y - top_offset)
       @primitives.not_nil! << DrawText.new(text, adjusted_position, color, size)
     else
       @primitives.not_nil! << DrawText.new(text, position, color, size)  # no font loaded
     end
   end
   ```

3. **Clipping** (explicit `PushClip`/`PopClip` primitives in the draw list):

   Clipping is not applied automatically by the renderer — widgets that need to clip their content emit `PushClip`/`PopClip` structs via `PrimitiveBuilder#clipped`:

   ```crystal
   # In a widget's to_primitives:
   clipped(clip_rect, within: local_bounds) do
     # ... primitives that must be clipped ...
   end
   ```

   `clipped` owns the pair: its `ensure` makes an unbalanced emission unrepresentable, so an early return or a conditional branch inside the block cannot leak a clip into the rest of the list. `push_clip`/`pop_clip` are **private** to `PrimitiveBuilder` precisely so that guarantee holds rather than being a convention. `within:` is the widget's own local bounds — when the rect covers them the clip is a no-op *given* the damage pass's own clip (each widget is drawn within its span), so it is not emitted at all and a widget that clips nothing costs no primitives.

   Shared helpers build on it for the cut-content marker. On X, `clipped_text_bands(text_row, offset, text_width)` returns the left/right marker rects (or nil per edge) — pass the *same* rect to `clipped` and to `clipped_text_bands`, since that identity is what stops "is this cut?" and "where do we cut it?" disagreeing. A multi-line widget passes the whole value box, so the bar spans the cell: per-line segments were tried and read as artifacts beside a block, and `measure_text(value).width` is the widest line, so one bar lights whenever ANY line overflows. On Y, `clipped_block_bands(box, ink_top, ink_bottom, content_above, content_below)` returns the top/bottom bands; its predicate is the caller's: a line counts as cut until its ink is COMPLETELY inside the box (a bar that goes out when a line merely STARTS to appear claims the value is whole while half of it is missing), and the caller must gate it on `line_count > 1` — a single line's glyphs legitimately overhang a tight cell, so an ungated ink test marks every cell in every table. It is the exact transposition of the horizontal bar — same nominal thickness, same third-of-the-box cap, same backdrop, drawn behind the glyphs — so the two axes are one cue rather than two that merely sit near each other. `mark_clipped_text(bands, on: backdrop)` takes any `Enumerable(Rect?)` — a two-Tuple satisfies it — and fills them in a colour derived from the backdrop the widget actually paints, derived lazily and ONCE per call, since the derivation costs four `pow` and most cells fit: hand it all of a block's bands in one call rather than calling it per line.

   The renderer executes `PushClip`/`PopClip` in the primitive stream as a clip stack, and **nested clips INTERSECT** — an inner clip can only ever shrink the region an outer one allows, never widen it. (It used to be inner-replaces-outer, which let an inner rect paint outside its parent.) The clip itself is not a `glScissor` the renderer issues: it is the render target's view scissor, so it survives SFML re-activating that target — see `docs/LAYER_RENDERING_ARCHITECTURE.md`, "Clipping (who owns the scissor)". A window-direct primitive list (`App#overlay_primitives`) carries no clip: one with `PushClip`/`PopClip` is refused before any of it draws (`WindowDirectClipError`). Every backend executes primitives through the one dispatcher, `RenderBackend#execute_primitive`.

**How it works**:
- `measure_text` returns visual size: width from `local_bounds.width` — which for a multi-line string is the WIDEST line — and height from `font.get_line_spacing` (consistent across glyphs) **times the line count**, since SFML renders `\n` natively; results are memoized. A string with no break measures exactly as it always did.
- Widget.bounds is sized using measured size plus padding
- `draw_text` calls `font.get_text_offsets`: left comes from the text's `local_bounds.left`; top comes from a per-size reference glyph ("Ag") so all text at the same size shares the same baseline
- Visual glyphs render exactly at the requested position

**Why Option A**:
- Simple: One measurement function, one rendering function
- Consistent: Bounds match actual rendering extent
- Explicit: Clipping is declared by the widget, not inferred by the renderer

**Alternative Options Rejected**:
- **Option B** (Measure excluding padding, render excluding padding): Would show SFML baseline artifacts
- **Option C** (Separate rendering bounds): More complex, requires tracking two sets of bounds

### Text Rendering Best Practices

**Use `draw_text()` for all text rendering**:
- Automatically compensates for SFML baseline offsets (local_bounds.left/top)
- Ensures equal visual padding on all sides
- Text renders exactly at the requested position
- Based on SFML Game Development Book's centerOrigin() approach

**Use `measure_text()` for layout**:
- Returns visual text size (width, height) without offsets
- Matches `draw_text()` rendering extent exactly
- Widgets add padding on all sides equally

**How it works together**:
```crystal
# Measure text using a pixel size (returns width, height)
text_size = measure_text("Hello", FontSizing.calculate_size(@font_scale))  # => Size(50, 15)

# Size widget: add equal padding
widget_size = Size(text_size.width + 20, text_size.height + 20)  # Equal 10px padding

# Position text: simple padding offset
text_pos = Vec2(widget.x + 10, widget.y + 10)  # 10px from edges

# Render: draw_text takes font_scale (Int32) and compensates for SFML offsets automatically
draw_text("Hello", text_pos, color, @font_scale)  # Glyphs appear exactly at text_pos
```

**Result**: Equal visual padding on all sides, regardless of font size or glyphs (including descenders like 'y', 'g', 'q')

### SFML Text: Integer Coordinates Required

**CRITICAL**: All SFML text positions MUST be snapped to integer pixels before rendering —
via `PixelSnap.snap` (`src/rendering/pixel_snap.cr`), never `Float#round`.

Fractional (sub-pixel) coordinates cause GPU bilinear interpolation on the font glyph atlas,
producing visually washed-out/blurry text. This is most visible after zoom (e.g. 110%) where
centering arithmetic produces non-integer positions like (143.7, 28.3).

The snap must also be **translation-invariant** (`snap(v + n) == snap(v) + n` for integer n):
the same text primitive is rasterized at a layer offset that changes by whole pixels (a buffer
origin, a recenter's move, the cv oracle's viewport-relative render), and every placement must
land on the same device pixel. `Float#round`'s ties-to-even breaks this for exact .5 fractions
(the result depends on the integer part's parity) — a vertically-centered text y like 3.5 then
renders 1px lower at one offset than at another, and the text visibly jumps 1px.
`PixelSnap.snap` is half-up (`floor(v + 0.5)`), which commutes with all integer offsets;
guarded by `spec/rendering/pixel_snap_spec.cr`.

This applies to ALL `SF::Text` position assignments across the codebase:
- `CrSFMLBackend.draw_text` — text drawn into a layer buffer
- `SFMLRenderer` DrawText execution — direct-to-window primitives

Similarly, sprite positions for layer compositing snap via PixelSnap (sub-pixel sprite
positioning caused ghosted text in viewport_cache layers; both the SFML and headless
compositors share the same snap, so instrument and production cannot drift).

**History**: Fixed in commit 20a683b (blurry button text) and commit 7fb1c03 (ghosted text);
the ties-to-even path divergence (1px cursor-cell text jitter) fixed with PixelSnap.

## Intrinsic Minimum Size & the WindowPanel Content Floor

`measure(constraints)` answers "how big do I *want* to be." A separate, parallel query —
`Widget#min_intrinsic_height(width)` — answers "what's the *smallest* height at which I still render
acceptably." It runs on its **own** recursive chain (not through `BoxConstraints`). It was split off
because an unbounded request mid-compose used to be silently clamped: `VStack#measure` turned `INFINITY`
into `Float64::MAX`, which is `.finite?`, so a greedy widget keyed on `.finite?` never saw "unbounded."
That clamp is gone - unbounded is `Float64::INFINITY` only, child constraints are derived with
`{x, 0.0}.max`, and a lint (`spec/layout/fixed_layout_spec.cr` (i)) fails on any `Float64::MAX` in src
outside its reviewed min/max-search sentinels. MAX is also a value the layout grid cannot hold: a widget
handed it as a bound is skipped and reported (RENDERING_LAWS.md, "The layout grid").

- **Default** = `measure(...).height` — correct for leaves (they can't shrink below their content).
- **Containers override** to compose children's min the way they stack them: `VStack` sums,
  `Expanded`/`DropZoneBox` pass through, `TreeNode` = header + (expanded) indented children,
  `Content` = menubar + padding + body, `Tabs` = strip + the page's floor in its page box + the border.
  A stack's cross-axis floor (`FlexLayout#flex_min_cross`: an HStack's height, a VStack's width) asks each
  child at the main extent layout gives it - a fixed child unbounded, an Expanded child at its share of the
  rest (a bounded query: the extent less the fixed naturals and the spacing; an unbounded one: the
  unbounded-axis flex rule over the naturals, RENDERING_LAWS.md "Layout laws") - so a wrapping child in an
  Expanded floors its row at the height it lays out there; the naturals are measured at an unbounded cross
  axis (a query has no cross bound). A query's argument the grid cannot hold (INFINITY, MAX, NaN, 1e300) is
  no bound (`Fixed.query_bound`), never a fault. DecoratedContainer keeps the defaults below: a subclass may
  lay its children out otherwise (VHTreeLayout). A container that *forgets* to override falls through to the
  greedy `measure` default — a `-Dverify_bounds` warning fires when that happens on a widget that has
  children (the generic missed-container guard).
- **Shrinkable widgets report a small floor**: a `ScrollView` returns `0` (it scrolls); a fill
  `VirtualMatrix` returns `ruler + 1 row` (a virtual grid scrolls, so one row is its floor — a
  generic fact, not app policy). `VirtualMatrix#measure` itself is untouched.

`WindowPanel` uses this so its flexible content (e.g. a data grid) can never be starved to nothing by
rigid content above it: `panel_min = @content.min_intrinsic_height + chrome`, cached in
`perform_layout` (recomputed only on a layout of the panel — a *structural* change, a rebuild, a window resize — and merely
READ by the resize fast-path, so a resize frame stays O(1); `@@min_floor_recompute_count` guards
this). The panel **won't resize below** `panel_min`, and **grows to it before** laying content out
(so opening a section enlarges the panel in a single pass). Growth is **downward-only** and
**grow-only** — collapsing a section does NOT shrink the panel back; a `maximized` panel skips the
floor and clips rather than overflow.

**Both axes.** The same protocol exists for WIDTH — `min_intrinsic_width(height)`: `HStack` sums
(width is *its* stacking axis; `HStack` also gains the cross-axis `min_intrinsic_height` twin),
`VStack`/`TreeNode`/`Content` take the MAX (width is their cross axis), `FlowLayout` reports its widest
single child (it wraps to one-per-row), and width-greedy widgets that fill (`MenuBar`, `ScrollView`,
fill `VirtualMatrix`) override or they poison the floor (`MenuBar` = Σ its menus; `VirtualMatrix` =
ruler-col + 1 col). `WindowPanel` floors **and grows-at-build on WIDTH like height**, with two
differences (below): the window caps it, and a width the user never chose returns to the app's ask when
the floor drops. The width is settled first, so the height floor is measured at the width the content
gets. The
governing principle (the user's law): **scrolling is OPT-IN** — wrap content in a `ScrollView` (reports
min 0 on both axes) and the panel can shrink past it while the ScrollView clips/scrolls; otherwise the
floor guarantees **nothing clips**. The lib never imposes a scrollbar. **Window-boundary caveat**:
"never clips" holds only while the window can *contain* the content — the window wins over the floor.

**A panel lies inside its window** unless the user chose otherwise, per quantity
(`window_panel_window_fit_spec.cr`). This applies to a panel directly in the `Window`, which lays it out
in its panel area; the panel settles and places itself there in its one layout. The size is not
settled while the panel is maximized or being resized.
- **Width.** Unless the user resized it (`user_sized`), the width is DERIVED at every layout:
  `max(ask, floor)`, capped at the window's width, never below `MIN_PANEL_SIZE`. It narrows when the
  window does and widens back when the window does; the content clips meanwhile. A width the user
  chose keeps the grow-only floor and no cap.
- **x.** Unless the user moved it (`user_moved_x`), x is the ask, shifted inside the window, the left
  edge winning in a window narrower than the panel. A moved x keeps `MIN_VISIBLE_MARGIN` visible, as
  the drag does.
- **y.** Unless the user moved it (`user_moved_y`), y is the ask, shifted up so the bottom stays inside
  the panel area (below the menubar, above the statusbar), the top winning for a panel taller than the
  area. A moved y keeps the title bar inside, as the drag does. So a panel lifts when the window loses
  height, when its content grows past the bottom (right after the click that grew it), and when a
  bottom-edge resize past the window is released (it hops up, its height kept - the twin of the right
  edge); it returns to its ask when there is room again.
- **The ask** is the build's `x:`/`y:`/`width:` at first placement, or the last write from code (`x=`,
  `y=`, `width=`, `move_to`). It's carried across rebuilds like the geometry, so a later build's `x:`/`y:`
  doesn't move a placed panel.
- **The flags are set only by a gesture that changed that quantity.** A drag sets `user_moved_x` when x
  changed and `user_moved_y` when y did; the left handles move the x, the top handles the y. A press,
  a height-only resize, maximize and restore set nothing. There is no slop: a 1 px wobble across a
  vertical drag (or down a horizontal one) hands that axis over too. Internal writes go to the Source,
  never through the setters, so derived geometry never becomes an ask.
- **No position fit during a gesture.** A rebuild mid-press must not move the panel under the cursor;
  the title bar is still kept inside meanwhile, and the release lays out again.
- **The asymmetry is deliberate:** the width returns to the ask on collapse, while the height stays
  grow-only (above).
- **Height** is not fitted - only the position is: a panel taller than the area keeps its top, and its
  bottom leaves the window. A `maximized` panel fills the window and clips.

**Loose content + relaxation-skip (grow is O(1)).** A panel hands its content a **loose** box
(`min 0`, `max` = content area), NOT a tight one. So a non-fill body takes its **intrinsic** size (and
sits top-left with margin), while a fill body (`ScrollView`, statusbar, a full-width `VirtualMatrix`)
measures to the max and fills — standard loose-constraint semantics. This is what makes a resize *grow*
cheap: `Widget#can_skip_layout?` skips not only on identical constraints but on a **relaxation the body
didn't use** — if the last size still fits the new constraints and, in each axis whose max grew, the
body wasn't already at the old max (i.e. it wasn't filling), the layout can't have changed, so the whole
content subtree is skipped (zero re-measures). A fill body (size == max) fails the test and re-lays-out,
correctly. The one exception is a widget whose *arrangement* depends on the available space while its own
size stays sub-max — a wrapping `FlowLayout` re-packs rows against `max_width` — which would be silently
skipped; such widgets override `layout_depends_on_available_space? → true` to opt out of the relaxation
branch (they re-flow on any constraint change).

**The opt-out is SUBTREE-wide, not per widget.** Declaring it is not enough on its own: the skip that
matters happens at an *ancestor*, which returns before the wrapping widget's `layout()` is ever reached.
So `can_skip_layout?` consults `subtree_layout_depends_on_available_space?` — the closure of that
predicate over `@children`, recomputed bottom-up at the end of every non-skip `layout()` (a skipped
subtree cannot have changed, and any structural change marks the whole ancestor chain `NeedsLayout`
first). It is seeded `true` so a never-laid-out widget can never be wrongly skipped, and cleared by
`zero_bounds!` so a collapsed section — which is never re-laid-out — cannot latch its ancestors into
permanent re-layout. A container that lays out NON-children (`Menu` → its popup overlay,
`PopupHost`, `Window` → `@overlays`) is outside the closure and must opt out itself. Those cases are
safe today for a reason other than layer ownership (`Menu` owns no layer): `Window#perform_layout` lays
out every overlay on every pass, and `App#prepare_layout` only enters that pass when the root needs
layout, so the root never takes a skip branch. Nor can a host's skip strand its popup's position: the
popup places itself from its anchor (`Popup#placed_position`) and follows it every frame
(`Window#follow_anchors`).

**Consequence for the "grow is O(1)" claim above**: it holds for content that contains no wrapping
layout. A panel whose content *does* — e.g. embrace's shape panel while its Filter section is expanded —
re-measures that path on every grow frame, and returns to the fast path when the section is collapsed.
That is the price of a correct re-flow; `spec/layout/subtree_relaxation_skip_spec.cr` pins both halves
(the skip survives for non-wrapping content, and the cost stays bounded to the wrapping subtree).

Before the loose-content change, panel content got a tight width that changed every grow-frame ⇒ the
entire content tree was re-measured per frame (an ~30%-CPU live-resize cost). Consequence to know:
**content no longer auto-stretches to the panel width** — use a fill widget (or an explicit width) if
you want that. Pinned by `spec/rendering/grow_resize_perf_spec.cr` (measure/grow-frame is
content-independent *for content with no wrapping layout* — see the paragraph above for the exception).

*Deferred extensions*: a remembered desired-height to shrink back on collapse (the width has it: its
ask); capping the height at the window (today a panel taller than the window keeps its top, and its
bottom edge goes off-screen).

## Event Handling and Input

### SFML Event Serialization (Verified 2024-11-10)

**Key Finding**: SFML properly queues and serializes all input events, eliminating the event-ordering problems seen in ImGui with fast input (e.g., AutoHotkey scripts).

**Test Results**: When sending rapid mixed input (e.g., "abc^S^Vdef"):
```
KeyPressed: A
TextEntered: 'a' (0x61)
KeyPressed: B
TextEntered: 'b' (0x62)
KeyPressed: C
TextEntered: 'c' (0x63)
KeyPressed: LControl
KeyPressed: Ctrl+S
TextEntered: <CTRL-S> (0x13)    ← Control character sent!
KeyPressed: D
TextEntered: 'd' (0x64)
...
```

**Observations**:
1. **Events are properly serialized**: Each `KeyPressed` is followed by its corresponding `TextEntered`
2. **Order is preserved**: Even with rapid input, SFML maintains correct sequence
3. **All events arrive in one poll loop**: Multiple events are queued by SFML, retrieved via `poll_event`
4. **Control characters ARE sent**: `Ctrl+S` generates `TextEntered(0x13)` control character
5. **No frame boundary issues**: All events between frames are properly queued

**The one frame-boundary trap: live device state.** The queue is drained between frames, so a queued
event is handled AFTER the input source has moved on. Anything a handler asks the live devices
(`SF::Keyboard.key_pressed?`, `SF::Mouse.get_position`) answers for a later moment. The TextEntered
branch once filtered text by the live Ctrl key: under an AutoHotkey burst, plain text queued before a
Ctrl chord was dropped whenever the chord was held at drain time, while Tab (whose KeyEvent carries its
own flags) kept navigating — cells came out empty with the cursor in step (2026-09-22). Modifiers are
therefore tracked from the event stream by `KeyboardDispatch` (`src/input/keyboard_dispatch.cr`), which
owns KeyPressed/KeyReleased/TextEntered routing and is driven headlessly by
`spec/input/keyboard_dispatch_spec.cr`; the wheel reads its position from its own event.

**The other trap: deferred structure.** A handler that changes structure only requests the work — a
rebuild, or a VirtualMatrix `invalidate_all!` — which the frame after the batch applies. An event
dispatched in between acts on the state that work replaces: Tabs queued behind Ctrl+R (add a record)
navigated the old one-row grid and wrapped back to row 0 (2026-09-23); a character queued behind a
commit found no edit proxy (2026-07-29). Both raise the **input barrier**
(`App#input_waits_for_frame?`); a batch ends at the first event that raises it, and the rest wait for
the frame, whose `prepare_layout` lifts it (`EventBatch`, `src/input/event_batch.cr`). Layout,
scrolling and single-cell refreshes do not raise it, so a drag still coalesces. A rebuild that only
refreshes other views of the data - embrace's per-cell write - is requested with
`request_rebuild(blocks_input: false)`: applied at the end of the batch, without ending it, so a
script typing into a grid does not pay a rebuild per committed cell. Specs reproduce queued
input with `TestRenderer#deliver` and `Testing::Keys`; `key_down` renders after every key and cannot
see a batch.

**Text typed from code** (an app's "insert today's date") takes the same text path as a keystroke:
`FocusManager#type_char` - the focused widget's `on_text_input`, traced as typing (`InputLog`) - which
`KeyboardDispatch`'s TextEntered branch calls too. `FocusManager#type_text` types character by
character and ends at the input barrier: real input would wait for the frame, then land on a tree the
caller never saw, so the rest is not typed (embrace's Ctrl+. on a drill-down cell drills once).

### Implementation Guidelines for Text Input

When implementing text fields, use the same pattern as SFML's text_input example:

```crystal
when SF::Event::KeyPressed
  # Handle shortcuts first (Ctrl+S, Ctrl+A, etc.)
  if event.control || event.alt || event.system
    handle_shortcut(event)
    # Don't return - let TextEntered be processed too
  end

  # Handle navigation keys (arrows, home, end, etc.)
  case event.code
  when SF::Keyboard::Left
    cursor_left()
  when SF::Keyboard::Right
    cursor_right()
  # ...
  end

when SF::Event::TextEntered
  # Filter: only accept printable characters
  if event.unicode >= ' '.ord && event.unicode != 0x7f
    # Insert character at cursor position
    insert_character(event.unicode.chr)
  end
  # Control characters (< 32) are automatically ignored
  # This filters out Ctrl+S (0x13), Ctrl+A (0x01), etc.
```

**Why This Works**:
- Shortcuts process `KeyPressed(Ctrl+S)` → trigger save action
- Text field ignores `TextEntered(0x13)` → control char filtered out
- Normal typing processes both `KeyPressed('a')` and `TextEntered('a')` → character inserted
- No event consumption tracking needed!

**Key Insight**: The `unicode >= ' '.ord` filter is all you need. SFML's event serialization handles the rest.

### No Complex Event Consumption System Needed

**Initial concern**: ImGui has issues when fast input (AHK) sends both normal characters and shortcuts in one frame, disrupting evaluation.

**Reality with SFML**: This doesn't happen because:
1. SFML queues events in order
2. Each event is processed individually via `poll_event`
3. `TextEntered` filtering handles control characters naturally
4. No need for event consumption tracking, priority systems, or event pairing

**Conclusion**: Keep the architecture simple. Text fields filter `TextEntered` events to only accept printable characters (≥ 32); the shortcut system and SFML's event queue handle everything else correctly.

<!-- (Historical "Open Questions"/"Next Steps" design-phase blocks removed — the state-ownership
     and change-batching questions were resolved by the shipped pull-based version-counting model,
     documented above and in REACTIVITY.md; the batching "Current proposal: Mark needs_render, render
     once per frame" was the OPPOSITE of what shipped.) -->

## Future Work

### Widget Property Standardization

**Problem**: Every widget class currently defines its own set of common properties (font_scale, text_color, background_color, etc.), leading to:
- Code duplication across 5+ widgets
- Inconsistent naming (`color:` vs `text_color:`)
- Maintenance burden when adding new common properties
- DSL helpers must explicitly forward every parameter

**Proposed Solutions**:

**Option A: Style Hash/Struct**
```crystal
cpu_monitor(style: { font_scale: 3, text_color: Color.gray })
```
- Pros: Flexible, easy to add properties, DRY
- Cons: Lose type safety, no autocomplete, runtime errors

**Option B: Mixin Modules** (Composition)
```crystal
class CPUMonitor
  include TextProperties      # adds font_scale, text_color
  include BackgroundProperties # adds background_color, border_color
end
```
- Pros: DRY, modular, type-safe, each widget includes what it needs
- Cons: Parameter passing complexity, macro overhead

**Option C: Base Widget Properties**
```crystal
class Widget
  property font_scale : Int32?
  property text_color : Color?
end
```
- Pros: Very DRY, standardized
- Cons: Not all widgets need all properties (containers don't need font_scale)

**Option D: Standardize Current Approach**
- Accept some duplication but enforce consistency
- Always use `text_color:` (not `color:`)
- Standard order: `id, font_scale, text_color, background_color`
- Document as convention

**Recommendation**: Option B (Mixins) + Option D (Standardization)
1. Create `TextProperties`, `BackgroundProperties` modules
2. Widgets include what they need
3. Standardize parameter names/order across all widgets
4. Leverage Crystal's named parameters for clarity
5. Keeps type safety, reduces duplication, stays idiomatic to Crystal

**Status**: Discussion phase - needs decision before implementation

### RenderBackend Pixel Access API

**Current state**:
- Single pixels: `get_pixel(x, y)` / `set_pixel(x, y, color)` - TestRenderBackend only
- Whole backends: `blit(source, dest_x, dest_y)` - abstract interface
- In-place moves: `copy_within(rect, dx, dy)` - abstract interface (a scrolling content layer's recenter); the
  partial-region `blit_region` is removed (its texture_rect sample of the FBO texture needed a Y-flip)

- Rectangular reads: `get_pixels(x, y, width, height) : Array(Color)` and `capture_region_pixels` (packed) -
  concrete methods of the shared RenderBackend module (every backend: liveness and bounds checks, the readback
  noted on the GPU ledger), each over the backend's own `read_pixels`

**Gap**: `set_pixels(x, y, width, height, pixels : Array(Color))` exists in TestRenderBackend only.

**Usage**: Currently used only in tests. Production copies regions GPU→GPU with full-texture `blit`s at an offset
(a realloc carries the old surface's pixels into the new one) and moves pixels in place with `copy_within` (a recenter, a resize move).

**Status**: low priority
