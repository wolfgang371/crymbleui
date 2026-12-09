# Migration guide

Breaking changes for code built on CrymbleUI, newest first. See `docs/REACTIVITY.md` for the *why*.

---

## A text inside `fitted { }` is drawn at the largest whole size that stays within its box

A text below a scale was drawn at round(size * f); a real font is wider there than its base-size slot times f (the
embedded font by 4-5 %), so it ran out of its box - tutorial 30's clock was clipped at the right edge. It is now
drawn at the largest whole size at or below that at which it lies strictly within the slot layout gave it, times
the scale - width and line height - unless the font is linear around round(size * f), measured at two sizes
(`DrawText#scaled`;
docs/RENDERING_LAWS.md). What an app can notice: text inside a fitted may be drawn a few sizes
smaller than before (on the embedded font, about 4 % - a clock 590 px wide is drawn at 125 px instead of 131),
its ink starting exactly at its slot's origin times f, with the rest of its slot empty on the right and below. Layout,
measurement and the factor do not change; text outside a fitted is untouched, and the headless test font (linear)
draws as before. A text squeezed so far that no whole size fits within its box - not even 1 px - is no longer drawn
(as one scaled below one pixel never was): where a clipped 1 px smear of it showed, nothing does; its widget's other
drawing (a background) stays.

---

## `ThemeData` holds its fields behind one reference

`ThemeData` is still a struct with the same constructor, getters, `[]`, `merge_colors!` and structural `==` / `hash`;
its fields now live in one private object it points to, so `Theme.current` returns a pointer-sized value in a register
(an inline 264-byte return was the known LLVM miscompile's tail jump; README, "Build note"). What an app can notice:
`sizeof(ThemeData)` is a pointer's; `inspect`, `to_s` and `pp` show the inner object with its address
(`ThemeData(@fields=#<...>)`), so their output differs from run to run; and an instance variable read from outside
(`theme.@app_background`), or read or written in an app's reopened `struct ThemeData`, no longer compiles - use the
getter.

---

## 19 interaction-state setters are private

Setters that only their own class ever wrote are private; the getters stay public. An app that assigned one of them
from outside (`panel.user_sized = true`) no longer compiles: "private method 'user_sized=' called". They hold the
state of a gesture or an edit in progress, which the widget keeps itself; drive the widget through its handlers
(`handle_event`, the Driver in tests) instead.

- `ScrollView`: `drag_start_offset`, `drag_start_point`, `interaction_mode`
- `TextInput`: `selection_anchor`, `value_before_edit`, `goal_column`, `pending_replace`
- `SplitView`: `drag_bar`, `drag_from`, `drag_sizes`
- `WindowPanel`: `drag_offset`, `resize_edge`, `resize_start_pos`, `press_start_bounds`, `interaction_mode`,
  `pre_maximize_bounds`, `user_moved_y`, `user_sized`
- `Window`: `overlay_version`

For a widget of your own, `reactive_property` and `reconcile_property` take `setter: :private` (or `:protected`).

---

## `recursive_grid`'s block declares that it returns the rows

`recursive_grid(...) { ... }` takes `&block : -> Array(Array(Widget))`: the block's value is the rows, each an array
of cells, and the signature now says so (every other builder's block builds children and returns nothing of use).
No caller changes: `[[button(..)]]` (an `Array(Array(Button))`) and rows of different widget classes still match. A
block that returns anything else, which failed to compile before inside `RecursiveGrid.new`, now fails at the call
("expected block to return Array(Array(Widget))").

---

## PrimitiveBuilder's emitters return Nil

`fill_rect`, `fill_background`, `draw_text`, `draw_line`, `draw_circle`, `fill_triangle`, `draw_rect`,
`draw_check_glyph`, `mark_clipped_text` and `clipped` are declared `: Nil`, as RenderBackend's draw methods are. They
used to return whatever their last expression was - mostly the builder's internal primitive list, for `clipped` its
block's value; code that used that value (none in crymbleui or Embrace) reads the list `primitives { ... }` returns
instead. The defs that answer state their value type (`remembered_ink : Tuple(Float64?, Float64?, Bool, Float64,
Float64?)`; `PrimitiveBuilder.not_drawing` returns its block's value, as it did), so whether a def emits or answers
reads from its signature.

---

## Builder methods declare the widget they return

Every public builder method states its widget class as its return type (`vstack(...) : VStack`,
`combo_box(..., selected : Set(Int32), ...) : MultiComboBox`, `tab(...) : TabPage`, `file_dialog(...) : WindowPanel`,
`widget(w) : Widget`). Nothing changes for a caller: each already returned that class, and a call's type is still
what its body returns (`widget(MyWidget.new)` is a `MyWidget`). The API docs show it, and a builder whose body stops
returning its widget no longer compiles. The `checkbox(label, toggle var)` macro has no signature to declare; it
expands to a `checkbox` call.

---

## `current_window`, `folder_grid_enter` and `folder_dialog_panel` are private

The three are helpers of a build, not builders: `current_window` (the window this build is inside),
`folder_grid_enter` (Enter for a panel holding a `folder_grid`) and `folder_dialog_panel` (the panel `file_dialog` and
`dir_picker` build) are private methods of `DSL::BuilderMethods`. Call them as every caller in crymbleui and Embrace
does, without a receiver, from the app's or the building widget's own methods; `app.current_window` from outside the
app no longer compiles (between builds it answered nil anyway; the app's own method still can ask, and gets nil; a caller in another
object that asked DURING the app's build got the window and can no longer ask).

---

## `expanded(fit:)` and `split(direction)` take enums

- `Expanded#fit` is an `Expanded::Fit` (`Tight`, `Loose`), and `expanded(fit:)` / `Expanded.new(fit:)` take one;
  `split(direction)` takes a `SplitDirection` (the type `SplitView.new` already took). A Symbol LITERAL still works
  (`fit: :loose`, `split(:vertical)`: Crystal casts it to the enum), and a misspelt one is now a compile error - it
  used to mean the default silently (anything but `:loose` was tight, anything but `:vertical` horizontal). A Symbol
  held in a VARIABLE does not cast: pass the enum (`Expanded::Fit::Loose`, `SplitDirection::Vertical`). Code that
  compared `fit` with a Symbol (`exp.fit == :loose`, always false now) asks the enum: `exp.fit.loose?`.

---

## A WindowPanel's border frames its composited layer; `chrome_border` is `chrome_border_color`

On the window a pixel centre exactly on an edge is decided by the GL implementation (OpenGL leaves that tie open:
drivers disagree, and the web canvas takes `PixelSnap.fill_edge`), so crymbleui draws no edge through a pixel centre
there (docs/RENDERING_LAWS.md, "The window draws no tie").
- Pixels: a WindowPanel's chrome border is drawn around its layer's composite frame (`LayerRenderer#chrome_border_of`:
  the snapped position, the covered extent - where the layer lands), not around the panel's float rect. A panel at a
  whole-pixel rect draws the same pixels; one at a fractional x, y, width or height draws its border on the first and
  last rows and columns its layer covers (it used to lie up to a pixel off them, and on .5 its row was the driver's).
- `WindowPanel#chrome_border : NamedTuple(bounds: Rect, color: Color)` is now `WindowPanel#chrome_border_color :
  Color`; a widget that answered `chrome_border` to get a border answers `chrome_border_color` (the renderer derives
  the rect).
- `App#overlay_primitives` are drawn as handed: place their edges on whole pixels (`PixelSnap.snap` a centred
  position), or a .5 edge lands on a row each driver chooses.

---

## `KeyedCached(T, K)` is gone

`CrymbleUI::KeyedCached(T, K)` (`src/core/cached.cr`: a memoized value recomputed when its captured sources moved or
the key passed to `get(key)` changed) had no user in the library. Code that used it can hold the key beside a
`Cached(T)` and rebuild the node when the key changes.

---

## `CachePolicy::Static` is gone

`CrymbleUI::CachePolicy` has two members, `Never` and `Dynamic` (the default). No widget of the library returned
`Static` (the primitives cached once and kept through every mark), and `Widget#get_primitives` no longer has its arm.
A widget that overrides `cache_policy` to return `CachePolicy::Static` no longer compiles: drop the override (the
default `Dynamic` caches its primitives and re-derives them when something it reads changes).

Also gone: the public counter `Widget::Counters.cache_render_count` (nothing bumped it: 0 in every scenario) and the
setter `LayerRenderer.rendered_widgets=`. `LayerRenderer.rendered_widgets` now returns a fresh array of the
`Class#path_id` names, built when read: appending to it has no effect, and nothing writes it - it is read-only
instrumentation (the list behind it, `LayerRenderer.painted_widgets`, holds the widgets the frame painted).

---

## A cycle through a link no list holds, or through a popup's anchor, is refused

`add_child` raises ArgumentError, before anything changes, where the add would close a cycle the old check did not
see - it used to link it, and every later walk of that chain looped forever:
- a widget that is an ancestor of the adding widget only through a link with no list membership - a closed `Menu`
  added to one of its items (`... cannot be added to ...: it is an ancestor of it (a cycle)`);
- a child whose next act link after the add (the adding widget; a popup child keeps its anchor) acts within it through
  a popup's anchor - an open `Menu` added to one of its items or to itself, a popup's own anchor added to the popup, a
  container added into a popup anchored inside it (`... cannot be added to ...: it acts within it (a cycle)`); the
  next frame looped in `Window#follow_anchors` before. An anchored popup may still be linked under a widget that acts
  within it: its next act link stays its anchor.

`Popup#anchor=` raises ArgumentError too (`... cannot drop from ...: it is inside it (a cycle)`) for an anchor inside
the popup, and for clearing the anchor (`anchor = nil`) while the popup's parent acts within it: the parent would
become its next act link.

---

## A DSL grid's block builds like any container's; `DSL::GridContentContext` and `DSL::ChildCollector` are gone

The block of the DSL `recursive_grid` now runs with the builder itself, as a `vstack`'s block does, into a detached
stage; its value is still the rows, and the grid still takes every cell the rows name. The two narrow builders it ran
with before - `CrymbleUI::DSL::GridContentContext` (text, button, a `checked:` checkbox, vstack, hstack,
recursive_grid) and `CrymbleUI::DSL::ChildCollector` (a grid vstack's or hstack's text and button) - are gone.

- **Wider**: every builder method works in a grid's block and inside a vstack or hstack in it, with all its options
  (a `button(..., user_data: ...)` in a grid's vstack now compiles). A widget a grid's vstack builds lands in that
  vstack: a `checkbox`, `text_input`, `spacer` or any other method the old collector lacked used to land in the
  container AROUND the grid, before it. The builder's `text` now takes `background_color:` and `padding:` and a
  `ThemeColor` colour, and its `button` a `ThemeColor` for `text_color:`, `background_color:` and `border_color:`
  (the constructors' own types) - the calls the old collector let through to `Text.new` / `Button.new` still compile,
  in a grid's stack and everywhere else.
- **A widget built in a grid's block and placed in no row raises** (`recursive_grid: 1 widget(s) built in the block and
  placed in no row (Text "lost") - a grid's block must return every widget it builds in a row`; the message names
  each widget's class and, when it has one, its id: `text("...", id: "lost")` prints `Text "lost"`, a `text("...")`
  without an id prints `Text`). Before, a `text`, `button`,
  `checkbox(checked:)`, `vstack`, `hstack` or `recursive_grid` there was dropped silently, and a widget of a
  method the old context lacked (a `text_input`, a `popup`, ...) stayed in the container around the grid. Return it in
  a row, or build it outside the block.
- **Narrower (return types)**: the old context's methods were annotated `: Widget`, the builder's return the concrete
  type, so a row array a grid's block builds up from different widget kinds no longer unifies:

  ```crystal
  # before (compiled)                      # now: "expected Array(Text), not Array(Button)"
  rows = [[text("a")]]                      rows = [[text("a")]]
  rows << [button("b") { }]                 rows << [button("b") { }]
  row = [text("a")]                         row = [text("a")]
  row << button("b") { }                    row << button("b") { }
  ```

  Remedy: type the array - `rows = [[text("a")] of Widget]`, `rows << [button("b") { }.as(Widget)]` (core's grids
  already write `.as(Widget)`). A literal `[[text("a"), button("b") { }]]`, a mixed literal row and `.as(Widget)` rows
  are unaffected.
- **Layers and composites built at the top of a grid's block** act as with constructors, not as in the container around
  the grid: a `layer`, `aligned_layer` or `window_panel` there WITHOUT an explicit z gets the default of a first one
  (the block's earlier ones are not counted) - give an explicit `z_index:` when several share a grid; before, such a
  call inside a grid block was attached to the container around the grid and counted its layers. A composite widget
  (one whose `build` runs on its first adopt) built in a grid's block is built when the grid adopts it, not at the
  builder call, so its children do not exist yet inside the block.
- **Two cells with one id** warn once, as before (the grid checks its cells; the stage the block builds into checks
  nothing).
- **The block's own `self`** answers its calls (as in any container's block): `other.recursive_grid { [[text("a")]] }`
  builds `text` with the block's `self`, not with `other`. Call it on the builder whose container it goes into.

---

## The cursor is what the widget under the point prefers; inside a popup too

`App#get_cursor_for_point` answers `preferred_cursor` of the widget `hit_test` finds (in its own space, as before), or
the arrow. A WindowPanel answers its resize handles there (`WindowPanel#preferred_cursor`, new). What changed: a widget
inside a popup shows its own cursor - a text field in a popup (a combo's filter field) the I-beam, a grid in one its
resize cursors - where the arrow was shown over the whole popup. A popup still hides the cursor of what lies below
it, a panel's handle included.

A second row changes: a WindowPanel that is not a direct child of the root (nested in another panel, a ScrollView, a
Fitted or a popup) now shows its resize cursor over a handle, where the arrow was shown - only the root's direct
panels were asked for their handles before, though a press on a nested panel's handle already resized it.

---

## `ResizeEdge` is a Flags enum; `Widget#docked_edge` names the docked bars

`ResizeEdge` (now in `src/core/types.cr`) is `@[Flags]`: `Top`, `Bottom`, `Left`, `Right`, and each corner the union of
its two edges (`TopLeft == Top | Left`). Every name compiles as before, `None` is the empty set, and comparing with `==`
or `case ... when ResizeEdge::Right` answers as it did. Two things differ: a member's `value` (do not store it), and
the question methods test a bit - `ResizeEdge::TopLeft.left?` is now true; ask `edge == ResizeEdge::Left` for the
side alone. Four more differences, all of Crystal's `@[Flags]` rules: `ResizeEdge.values` and `ResizeEdge.names` no
longer list `None` (the other members keep their order); a member `ResizeEdge::All` (every edge) now exists; a
`case ... in` over the members can no longer be exhaustive (the compiler cannot prove a Flags enum from its members:
add an `else`); and `when .left?` (also `.right?`, `.top?`, `.bottom?`) now matches the corners on that side too - to
match the side alone, `when ResizeEdge::Left`.

`Widget#docked_edge : ResizeEdge` (new; `None` by default, `Top` for a MenuBar, `Bottom` for a StatusBar) is what a
Window asks to lay its bars out, composite them over its panels and keep panels between them, and what a panel asks to
put its menubar under its title bar. A subclass of MenuBar or StatusBar docks as before; a widget of another class
that defines `docked_edge` with another meaning now overrides the library's: rename it.

---

## ScrollView: `update_sticky_layer_bounds` is gone; `each_band` hands out the sticky bands

`ScrollView#update_sticky_layer_bounds` did nothing (a band's rect is pulled: `compute_bounds_for_layer`, from
`sticky_regions`). Delete the call; nothing else changes. `ScrollView#each_band` yields the sticky bands the view has -
the row band, the column band, the corner, in that order - and `each_owned_layer` yields the bar layer and then the
same bands.

---

## What a layer pulls from its owner, and the other optional widget hooks, are Widget methods with defaults

Nothing that compiled stops compiling, but for `LayerRenderer::NO_PRIMITIVES` (now `Widget::NO_PRIMITIVES`, below), and nothing behaves differently. Questions the library asked by `responds_to?`
are methods of `Widget` with a default, so a layer owner, a container or a widget overrides them as before:

- **`compute_bounds_for_layer(layer) : Rect`**: Widget's default is the rect set on the layer (`Layer#cached_bounds`,
  new: what `Layer#bounds=` and the constructor set); a LayerOwner's stays its `absolute_bounds`.
- **`compute_background_for_layer(layer) : Color?`** and **`compute_blend_for_layer(layer) : BlendMode?`**: nil by
  default (the layer's own value), as for every owner that did not define them.
- **`on_ancestor_raised : Nil`**: Widget's (a no-op), not LayerOwner's; every descendant of a raised panel hears it.
- **`foreground_primitives : Array(DrawPrimitive)`** (default `Widget::NO_PRIMITIVES`, shared, never to be mutated)
  and **`has_foreground? : Bool`** (default false). `LayerRenderer::NO_PRIMITIVES` is now `Widget::NO_PRIMITIVES`.

A widget subclass or reopen that defines a method of one of these names with another signature or return type now
overrides (or clashes with) the library's: rename it or match it. DragManager's drop search no longer names a
"closed" reason: no widget answered `closed?` (a closed panel was, and is, pruned as "is not shown").

---

## App's, DragManager's and VirtualMatrix's counters in CounterSets; the work log reads its columns from the sets

Three free-standing instrumentation counters joined CounterSet modules, as Widget's did (one copy each, snapshot and
names generated). The per-frame work ledger (`CRYMBLE_WORKLOG=<path>`, FrameWorkLog) now derives every counter column
from the sets; its header, column names, order and values are unchanged.

- `App.rebuild_count` and `App.reset_rebuild_count` stay; the counter is `App::Counters.rebuild_count`.
  `App.class_var_increment_rebuild_count` is gone (`App::Counters.rebuild_count &+= 1`).
- `DragManager.drop_target_visits` (and its setter) -> `DragManager::Counters.drop_target_visits`.
- `VirtualMatrix.row_cache_rebuild_rows` -> `VirtualMatrix::Counters.row_cache_rebuild_rows`;
  `VirtualMatrix.reset_row_cache_rebuild_rows` -> `VirtualMatrix::Counters.row_cache_rebuild_rows = 0`;
  `VirtualMatrix.increment_row_cache_rebuild_rows(n)` -> `VirtualMatrix::Counters.row_cache_rebuild_rows &+= n`.
- Inside a VirtualMatrix subclass or reopen, a bare `Counters` now names `VirtualMatrix::Counters`; write
  `Widget::Counters` for Widget's. A wrong counter NAME does not compile, but a bare `Counters.reset`,
  `counter_snapshot`, `counter_values`, `counter_names` or `restore_counters` there now compiles against
  `VirtualMatrix::Counters`, not Widget's.
- `App.rebuild_count` / `App.reset_rebuild_count` called through an App SUBCLASS now reach the one shared counter
  (before, the subclass read its own copy of the class variable, always 0).

---

## TextInput: one owner hook, `on_key`, for `on_horizontal_arrow`, `on_vertical_arrow` and `on_tab`

The three key intercepts of `TextInput` are one property, `on_key : Proc(SF::Keyboard::Key, Bool, Bool)?`, called
with the key and whether Shift is held. It is asked exactly where the three were: first, before the field handles
the key or its mode declines it, for an arrow (Left, Right, Up, Down, with any modifiers) and for Tab / Shift+Tab (a
Tab chord with Ctrl or Alt is not offered). True consumes (the field does nothing more, no `ArrowUp` / `ArrowDown`
event is told, and the key counts as handled); false declines (the field goes on as without an owner, and a Tab is
declined so focus cycles). `toggle_on_space` stays: a Space toggle lives on the character path, not on a key.

Before:

```crystal
field.on_vertical_arrow = ->(down : Bool) { move(down ? 1 : -1); true }
field.on_tab = ->(shift : Bool) { commit; false }
```

After:

```crystal
field.on_key = ->(key : SF::Keyboard::Key, shift : Bool) {
  case key
  when .up?, .down? then move(key.down? ? 1 : -1); true
  when .tab?        then commit; false
  else                   false # Left / Right: the field's own
  end
}
```

An owner that set only some of the old hooks declines the other keys it is now asked about.

## Arrow navigation: a `CrymbleUI::Direction`, and `Widget#arrow_axes` for the widgets that confine the arrows

Which widget an arrow key focuses is unchanged in every layout; the navigator's geometry is written once per axis:

- **`FocusManager#navigate(direction, root)`** and **`FocusNavigator#find_neighbor(current, candidates, direction)`**
  take a `CrymbleUI::Direction` (`Up`, `Down`, `Left`, `Right`; `vertical?` is its axis, `forward?` its sign) instead
  of a Symbol. A literal still compiles: `navigate(:right, root)` autocasts. A Symbol held in a variable or passed on
  through a `Symbol`-typed parameter does not: type it `CrymbleUI::Direction`.
- **`Widget#arrow_axes : ScrollDirection?`** is a new overridable hook (nil on Widget). A widget that answers confines
  the arrows: they move only among the Tab stops whose nearest such widget it is, and an arrow across its axes moves
  nothing. ScrollView answers its `direction`. The navigator no longer finds a ScrollView by its class name, so a
  ScrollView subclass now confines the arrows too (before, only the exact class did; the library has no subclass).

A widget subclass or reopen that defines a method named `arrow_axes`, or an app constant named `CrymbleUI::Direction`,
now collides with the library's: rename it.

## One parent walk: `Widget#each_ancestor` and `Widget#find_ancestor`

Nothing that compiled stops compiling and nothing behaves differently; the library's hand-written parent-chain loops
(hit-test consumers, focus, drag, the layer sweeps) are folded onto public methods of `Widget`, which an app may use
too:

- **`each_ancestor(self_too = false) { |ancestor| ... }`**: the widget's ancestors, nearest first, up to the root
  (with `self_too`, the widget first). It yields, so it inlines: no closure, no allocation; `break` ends the walk.
- **`find_ancestor(Type, self_too = false)`**: the nearest ancestor that is a `Type`, typed as one, or nil;
  **`find_ancestor(self_too = false) { |ancestor| ... }`**: the nearest one the block answers true for.
- **`widget_in_tree?(root)`** (unchanged): THE "does its parent chain reach `root`" question; the library's private
  copies of it are gone.

A widget subclass or reopen that defines a method named `each_ancestor` or `find_ancestor` now overrides the
library's: rename it. These walk the PARENT chain; a popup's act chain (it goes on from its anchor) stays
`acts_within`, `find_panel`, `within?`.

## ComboBox and MultiComboBox: one closed box (PopupHost)

Both combo widgets' closed box and its list are one mechanism now, the `PopupHost` module both include; a
MultiComboBox takes the ComboBox's behaviour where the two differed. Every constructor and DSL call shape compiles as
before. What changes:

- **The arrows after a typed open (ComboBox and MultiComboBox)**: a box opened by a character typed on it hands its
  arrows to its grid only when it lies in one (a VirtualMatrix cell: the highlight is committed, the cursor moves). A
  STANDALONE box keeps them: Up / Down move the list's highlight, Left / Right the caret in its filter; nothing is
  picked and the list stays open. Before, a standalone box picked the highlighted item and closed on any arrow.
- **MultiComboBox, by decision**: it fills a tight cell (no cap at twice its natural height); its collapsed text is
  clipped to its text box, with the cut marker where it overflows; a value of several lines is centred as a block; a
  character typed on the closed box opens its list filtered to it; its list's highlight starts on the LOWEST selected
  row (not the first one the Set holds).
- **MultiComboBox gains** `background_color` (a property, and a trailing constructor parameter `background_color:`),
  `content_width` (the summary without its name list - "3 of 5", the one name, "(none)" - plus the chrome),
  `on_filter`, `expand(initial_char)`; **both** gain a public `shown_value(text_width = nil)`: the string the closed
  box shows after its "»" (a MultiComboBox's summary fitted to `text_width`).
- **A checkable row's natural width** (`ComboBoxItem` in a MultiComboBox's list) counts its 20 px check gutter: a
  list opened from a narrow box is 20 px wider where its longest label set the width, and shows that label whole.
- **`ComboBoxPopup#highlighted_index`** reads -1 while the "(select all)" header is highlighted (it read the dormant
  row); `header_highlighted?` is unchanged.
- **`ComboBoxPopup::CUSTOM_INDEX`**: gone (nothing read it; the `(custom...)` row reports through
  `on_custom_requested`).
- **`Testing::Driver#text`** of a MultiComboBox reads the summary its closed box paints (it read "").
- **Moved from the class bodies into `PopupHost`**: ComboBox's and MultiComboBox's `focusable?`, `on_blur`,
  `deactivate_proxy_focus`, `on_mouse_up`, `on_key_down`, `on_text_input`, `expand`, `perform_measure`,
  `perform_layout`, `to_primitives`, `content_width`, `copy_state_from` (MultiComboBox keeps its own, which chains
  with `super`), `popup_carried` (ComboBox keeps its own, which chains with `super`), and ComboBox's `on_filter`
  property; the constants `BORDER_WIDTH`, `PADDING`, `FONT_SCALE` (`ComboBox::PADDING` and the others still resolve).
  A reopen of either class that redefines one of these methods chains with `super`, not `previous_def` (which no
  longer compiles).

## Folds: one mechanism where there were two, and the rest of the callerless API

Removed because no caller in the library, its examples, its tutorials, its tools or embrace used them (grep, then a
type-check of everything shipped). Use instead:

- **`App#request_composite`** (and `App#needs_composite_only?`, the frame-loop branch only it fed): gone - a change
  a frame must show marks its widget (`mark_needs_render`) or writes a reactive property.
- **`App#topmost_panel`**: gone - ask a panel (`WindowPanel#topmost?`) or walk the window's panels.
- **`ComboBoxPopup#item_count` / `#selection_source`**: gone - the popup's rows are its items; a multi-select's
  selection is its `MultiComboBox#selected`.
- **`MenuItem#checkmark_size`**: gone (nothing drew with it; the check glyph sizes itself from the font).
- **`LayerOwner#has_layer?`**: gone - `!widget.layer.nil?`.
- **`SFMLFont#to_sf_font`**: gone.
- **`Color#saturate`**: gone - `color.scale_saturation(1.0 + amount)`.
- **`WindowPanel#on_title_bar_right_click_handler`**: gone (no app set it); a right-click on a panel's title bar
  reaches `on_right_click_handler` like any other.
- **`Draggable#drag_threshold`**: gone - the drag never asked it; the threshold is `DragState::DRAG_THRESHOLD`.
- **`VirtualMatrix#active_cell_count` / `#cell_screen_position`**: moved to the test support
  (`crymble-ui/testing/test_renderer` loads them): only specs used them.
- **The DSL's `text_input` without a block** is one overload now, the one taking `on_event:` (nil by default): named
  calls, and positional calls up to argument 13, compile as before; a wrong call's error lists one candidate fewer.
  A call that passed `bind` as positional argument 14 (and `multiline` as 15) must now name them (`bind:`,
  `multiline:`), because argument 14 of the remaining overload is `on_event`.
- **Widget's globals** (`Widget.scheduler`, `.focus_manager`, `.clipboard`, `.shortcut_manager`): read before the
  renderer installs one, they raise `NilAssertionError` ("CrymbleUI::Widget.scheduler cannot be nil") instead of
  "Scheduler not initialized"; the `?` forms are unchanged.
- **`VStack` / `HStack`** derive from the new `abstract class Stack` (spacing, padding, background_color): their
  constructors and properties are unchanged.
- **A leaf's `perform_layout`** (Text, Button, Checkbox, Image, TextInput, MenuItem, CPUMonitor, ComboBoxItem,
  HighlightWidget, Separator and the other leaves) comes from the included `LeafLayout`, and DropZoneBox's and
  DraggableBox's `perform_measure` / `perform_layout` / min intrinsics from `PassThrough`, as do Expanded's
  `perform_min_intrinsic_height` / `perform_min_intrinsic_width`, not from the class body. These lists are examples,
  not exhaustive: the rule holds for every widget that includes `LeafLayout` or `PassThrough`. A reopen of such a
  class that redefines such a method chains with `super`, not `previous_def` (which no longer compiles: "there is no
  previous definition").

## What nothing called is gone: dead debug flags, the frame-timing switches, callerless and test-only API

Removed from the library because no caller in the library, its examples, its tutorials or embrace used them (each
checked by grep and by type-checking everything shipped). Use instead:

- **Build flags** `-DDEBUG_BLIT`, `-DCURSOR_PERF`, `-DDEBUG_INVARIANTS`, `-DDEBUG_COLLECT`, `-DDEBUG_HOVER`,
  `-DDEBUG_TEXT`, `-DPERF_LOG`, `-DPROFILE`, `-Dprobe`: no effect any more (their trace files and
  `CrSFMLBackend#get_pixels_at` are gone). `-DDEBUG_RENDER`, `-Ddebug_fill_coverage`, `-Dverify_bounds` and
  `-Dcache_validation` stay.
- **Environment switches** `CRYMBLE_PERF` and `CRYMBLE_TRACE` (`Diagnostics.perf?` / `trace?`): gone, with
  `LayerRenderer.profile_*` / `record_profile` / `flush_profile_data`. Frame cost: `CRYMBLE_WORKLOG=<path>` (the
  per-frame work ledger, FrameWorkLog) or the scorecard (`tools/scorecard.sh`). The `CRYMBLE_*_LOG` switches stay.
  FrameWorkLog has no `collect_widgets` column.
- **`BorderBox`**: gone. A bordered, padded box: subclass `DecoratedContainer` (`padding:`) and draw the border in
  `draw_foreground`.
- **`Color.from_floats`, `#rotate_hue`, `#lighten`, `#desaturate`, `Color.black`, `Color.transparent`**: gone - use
  `Color.new(r, g, b, a)` (bytes), `Color.from_hsv`, `#scale_brightness` / `#scale_saturation`. `#add_brightness`
  and `Color.red` / `.green` / `.blue` moved to the test support (`crymble-ui/testing/test_renderer` loads them):
  only specs used them.
- **`FocusOverride`** and `Widget#focus_override`: gone; arrow-key navigation is spatial only.
- **`Shortcut#ctrl` / `#alt` / `#shift` / `#system` / `#matches?`**: gone - read `shortcut.modifiers.ctrl?` (and
  so on); a key event's chord is `Shortcut.of(event)`, compared with `==`.
- **`SFMLRenderer.new(headless:)`**: gone; a headless run is `Testing::TestRenderer`.
- **`CrymbleUI::Rev`**: gone; a version a widget reads is a `Source`.
- **`alias CompositeWidget`**: gone; subclass `VStack`.
- **VirtualMatrix**: `GRID_SPACING` (use `GRID_SPACING_BASE`, a Float64 at zoom 1.0), `is_handle_cell?`,
  `cell_at_point` (use `get_top_left_cell`), `is_cell_cursored?`, `is_row_highlighted?` / `is_col_highlighted?`
  (compare with `cursor_rc`); `MatrixAdapter#insert_row` / `#delete_row` (the grid never called them; an adapter
  keeps its own); `StickyMath.visibility_range_min` / `_max`, `calc_visibles`, `sticky` (the matrix runs
  `sticky_fast`). `visible_cell_indices` moved to the test support.
- **Panels and popups**: `WindowPanel#content_clip_bounds`, `#content_area`, `CACHE_BUFFER_FACTOR`,
  `CACHE_MIN_BUFFER`, `Popup#content_area`; `WindowPanel#resizing?` (read `interaction_mode.resizing?`).
  `Layer.registry_size`, `Popup.registry_size`, `WindowPanel.registry_size` moved to the test support.
- **Smaller internals**: `Widget#menubar_child`, `Widget#dump_tree` / `App#dump_tree`, `InputLog.record_pixels`,
  `CrSFMLBackend#set_pixels` and `.pending_reaper`, `Layer#wrap_coords` / `#viewport_rect` /
  `#widget_in_viewport?` / `#bounds_changed?` / `#last_rendered_bounds`, `LayoutInput#held_answer_count`,
  `ScrollView#sticky_rows` / `#sticky_cols` (never read), ComboBoxPopup's second constructor (the first takes every
  argument it took), `LayerRenderer::Counters.collect_widgets_visits` (always 0; the scorecard row
  `renderer.layer.collect_widgets_visits` goes). `Layer#set_buffer_origin_for_test` moved to the test support;
  `LayerRenderer#merged_damage_for_spec` and `FocusFlashController#timer_running?` live in the spec (support) that
  uses them; `Widget#clear_state_for_test` is a `state =` write.

## App#release; a tree that leaves for good releases its layers

- **`App#release`**: the app is done with - its tree leaves for good (its root disposed, its window's overlays
  closed, its layers released with the widgets standing on them). An app a program discards should be released, or
  its widgets stay dependents of the global theme and zoom Sources. `Testing::TestRenderer.release_app` is gone
  (`release_rendered_apps` calls `App#release`).
- **A terminal leave** (`Widget#leave_tree(terminal: true)`: a closed overlay, a root `build_tree` replaces, a
  released app) RELEASES its subtree's layers (`Layer#release`) after the dispose, instead of retiring them: a grid's
  overlays and rulers, which stand on its layers and are in no child list, no longer stay registered with the zoom
  Source after the grid's panel closes. `leave_tree` takes `keep:` (default `from`): the tree that stays, whose
  widgets a released layer only lets go of.
- **A hook that raises ends no release** (`App#release`, a terminal leave): each widget told it leaves, a grid's
  cells detached (an open edit's commit that raises included), the dispose walk (each widget's `release_own`, a
  window's overlays one by one), each layer's release and each widget on it (a child taken out of a layer's owner
  stays on its layer until the next layout, so its hooks run there) are attempted, and the first failure is raised
  after the last (`CrymbleUI.attempt`).
  An override of `leaving_for_good` or `release_own` that raises still fails the release - after the tree is told
  once, disposed and released whole.

## One GPU ledger at the RenderBackend choke point; one primitive dispatcher; the window is a backend

Every RenderBackend public op is defined once, in `RenderBackend` (render_backend.cr): it checks, has the backend
paint, then counts. A backend implements protected hooks instead of the ops.

- A custom `RenderBackend` implements `paint_clear`, `paint_fill_rect`, `paint_rect`, `paint_line`, `paint_circle`,
  `paint_triangle`, `paint_text` (draws; its box is `text_box`, which a backend may override - by default an
  estimate), `paint_image` (returns whether it drew), `paint_display`,
  `paint_blit`, `paint_composite`, `paint_move`, `paint_clip`, `read_region_pixels`, `read_pixels` (and may override
  `paint_clear_region`, `text_atlas_key`); its surface constructor calls `made_surface`. The clip stack is
  RenderBackend's (`push_clip` / `pop_clip` / `clip_depth` / `device_clip`), so is `get_pixels`.
- New public ops: `RenderBackend#composite` (a layer's region into a window), `RenderBackend#execute_primitive(p,
  offset_x = 0, offset_y = 0)` - the one dispatcher; `TestRenderBackend#execute_primitive(p)` keeps working through
  it. `RenderBackend#execute_primitives(primitives, offset_x = 0, offset_y = 0)` exists on every backend and replaces
  `TestRenderBackend#execute_primitives`; one difference: the old one called `assert_live("execute_primitives")`
  first, the new one reaches only what the ops themselves check.
  `TestRenderBackend#clear` takes its colour (no default).
- The GPU ledger, and `LayerRenderer::Counters.whole_damage_passes` / `layer_turns_not_whole`, count only in a
  measuring build (one that compiles `Testing::TestRenderBackend`: specs, the scorecard, the parity programs): a
  production build reads 0 there and pays nothing for them (`CrymbleUI::Measuring.only`, src/core/measuring.cr).
- `GpuWork.draws`, `blits`, `blit_pixels`, `clear_regions`, `clear_region_pixels` are gone (the submission fields
  count them: a clear, a blit and a draw are each a draw call; `clear_px` holds every cleared pixel); so are
  `GpuWork.note_window_primitive`, `without_submissions`, `submission_names`, `note_blit`, `note_clear_region`.
  `GpuWork.summary` lists every counter. Per backend, TestRenderBackend's harness counters stay (`clear_count`,
  `clear_region_count`, `clear_region_pixels`, `blit_count`, `primitive_count`).
- A `WindowRenderer` implements `window_backend` (the window as a RenderBackend: `CrSFMLBackend.window`,
  `WebBackend.window`, `TestRenderBackend.window`) instead of `draw_layer_region`, `draw_border_rect`,
  `draw_primitives` and `clear_window_background`, which WindowRenderer now defines once over it. A window is no
  surface: it is neither counted as one nor told to the surface census (no `holds_surface?` / `note_held` for it).
- Pixels: a window-direct `DrawRect` (App#overlay_primitives) on SFML draws as every backend's outline - four edge
  rects INSIDE its bounds, `width` thick - where SFMLRenderer drew an SFML outline shape around them (outside the
  bounds). A layer's DrawRect, headless and web were already the former.

---

## Instrumentation counters live in CounterSet modules: one copy each

Widget's and LayerRenderer's counters moved into namespace modules (`CrymbleUI::CounterSet`), so a bump from any
subclass or renderer reaches the one counter readers read (a bare `@@x` bump in a Widget instance method used to go
to the receiver class's own copy: `Widget.mark_render_count` never moved).

- `Widget.x` -> `Widget::Counters.x` for every counter (render_count, layout_count, measure_count,
  absolute_bounds_count, mark_render_count, ...); `Widget.reset_x` -> `Widget::Counters.x = 0`;
  `Widget.increment_x` -> `Widget::Counters.x &+= 1`; `Widget.counter_snapshot` / `counter_values` /
  `counter_names` / `restore_counters` -> the same on `Widget::Counters`.
- `LayerRenderer.frame_*` -> `LayerRenderer::FrameCounters.frame_*` (reset each frame by `reset_frame_counters`);
  `LayerRenderer.whole_damage_passes`, `layer_turns_not_whole`, `collect_widgets_visits`, `shown_rect_calls`,
  `frames`, `frame_unpaintable_skips`, `frame_failures_noted` -> `LayerRenderer::Counters.*` (cumulative; the
  scorecard reports every one of them - `renderer.layer.frame_failures_noted` is gated at 0 in every scenario). The snapshot methods likewise.
- `Widget.position_touches` is gone (no reader; `Widget.position_touch_probe` stays).
- Gone, with no reader in either repo: `LayerRenderer.frame_layout_count`, `frame_resize_move_count`,
  `VirtualMatrix.damage_key_misses`, and the `-Dscroll_overflow_census` / `-Dmatrix_ink_census` surveys.
- `GpuWork.ledger_names` is gone: `GpuWork.counter_names` holds only counters now - the switch state
  (`last_target`, `last_texture`, `last_blend`) is `GpuWork::Switch`; `GpuWork.reset` resets both.
- The cache validator's save / restore: `LayerRenderer.instrument_snapshot` / `restore_instruments`.

## A keystroke reveals the keyboard point; a reveal walk stops at an overlay

- **A keystroke that edits or moves the caret scrolls every enclosing ScrollView so the caret shows** (a grid's
  cursor move, its cursor cell), once, after the key's frame is laid out; a key that moves and edits nothing scrolls
  nothing. A widget that takes keystrokes answers `Widget#keyboard_point` (where they act, in its own coordinates)
  and `Widget#keyboard_mark` (what they may change, compared before and after a key); a focus scope that hands the
  keys to a cell answers `Widget#keyboard_cell`. All three default to nil: such a widget reveals nothing.
- **`Widget#scroll_into_view(area = all of it)`** takes the part of the widget to show, and
  `ScrollView#scroll_to_visible(widget, area)` with it; a widget not in the view's content scrolls nothing.
- **A reveal of a ScrollView's direct content** (Tab to it, a programmatic focus, a keystroke in it) reads the
  content at the content's origin: it no longer scrolls by the view's own position in the window.
- **`scroll_into_view` stops at an overlay** (a popup in the tree): no view above it scrolls for what is in it.
- **`Widget#keyboard_point` lies inside the widget's bounds**: the keystroke's reveal
  (`Widget#scroll_into_view { area }`, `ScrollView#scroll_to_visible(widget) { area }`) asks for it only of a view
  that does not show the widget whole; a view that shows what is revealed keeps its offset (Tab's reveal too). A
  `KeyboardMark` compares its text by identity (an edit stores another String): a widget's `keyboard_mark` hands
  the text it holds - a fresh String each call would count every key, a modifier too, as a move that reveals.

## A press focuses without a reveal; a ScrollView's content answers its own hit test

- **The focus a mouse press or click gives no longer scrolls the enclosing ScrollView** to the widget (it is shown
  under the pointer; a reveal moved it away before the press landed). Tab and `FocusManager#focus(widget)` still
  reveal. An app that relied on a click bringing a partly hidden field into view calls `widget.scroll_into_view`
  itself. `Widget#request_focus` takes `reveal : Bool = true`; `App#focus_on_press(widget)` is the press's focus
  (the test Driver's acts use it: a Driver click reveals nothing either).
- **`ScrollView#hit_test` asks its content's `hit_test`** instead of walking the content's children: a widget with
  its own hit test (a VirtualMatrix, a Fitted, a LayerBox) as a view's direct content now answers for its subtree -
  a grid there takes presses, resize drags and the resize cursor; a Fitted's letterbox takes none. A child that overflows the
  content's bounds takes no hit there (it is not drawn there either: a child never shows outside its parent).

## A failed assert raises CrymbleUI::InvariantViolation

- **`assert` raises `CrymbleUI::InvariantViolation`** (an `Exception`), in every build alike; its message is
  unchanged ("INVARIANT VIOLATION @<file>:<line>[: <message>]"). A `rescue` of `Exception` still catches it. A spec
  that expects a failed assert expects the type: `expect_raises(CrymbleUI::InvariantViolation)` (with the message
  pattern too where it says which assert), not `expect_raises(Exception, /INVARIANT VIOLATION/)`.
- **It is the one `assert`.** An app that defined its own top-level `assert` macro competed with this one for every
  call site (which one applies depends on require order); drop it, and require
  `crymble-ui/core/assert` where a program compiles the app's code without `crymble-ui`.

---

## A content-sized grid grows live under a resize drag

- **A `shrink_to_content` VirtualMatrix follows a column / row resize drag on every move**: its size, and whatever is
  laid out beside or below it, move with the pointer; the release moves nothing (it used to grow once, at the
  release). A grid capped by `max_height` or by the width it is given stands at the cap, its scrollbar live. No API
  changes. An app that read the grid's size (or a neighbour's position) mid-drag now reads the live one.
- **A fill grid's drag is unchanged**: its moves lay nothing out; the extents land at the release.
- A resize's edge stays under the pointer, as before, also when something else moves the line mid-drag (a wheel step,
  another widget re-laying the grid out); the move a content-sized grid's own growth or shrink makes (a right-aligned
  or centred grid, a scroll clamped under its shrink) is not counted as the pointer's travel.

---

## One clock for the timers; a spec's clock is held

- **`Scheduler#run_expired_timers` takes no argument.** It reads `CrymbleUI::Clock`, as `schedule` and
  `next_wake_time` do, so timers run on the clock they were scheduled on. A spec that passed an instant moves the
  clock instead: `CrymbleUI::Clock.advance(span)`, then `run_expired_timers` (or the Driver's `advance(seconds)`).
- **A spec build's clock is held for the whole process** at one instant (`CrymbleUI::Clock::SPEC_EPOCH`), and set
  back there after every example: `CrymbleUI::Clock` does it itself whenever the spec runner is compiled in, whatever
  a spec_helper requires or in which order. Time in a spec passes only by `Clock.advance`: two presses in one example
  are a double-click unless the spec advances past the interval between them, and a timer fires only when the spec
  advances to it - at load, in a hook and between examples too. A spec no longer sets or resets the clock itself -
  `Clock.set(Time.instant)` holds are redundant, and a spec that relied on wall time moving under an unheld clock
  advances it instead. There is no clock spec hook to require.
- **`Clock.held?` is gone** (it served TestRenderer's per-frame hold under `-Dcache_validation`, now the spec build's).

---

## A shortcut's platform convention is a value

macOS is not a supported platform (no CI runner builds it). What a shortcut maps differently there - `^` as Cmd, and
its label ("Shift+Ctrl+Alt+Cmd+K" order and words) - is a value, `Shortcut::Convention`, tested on every runner:

- **`Shortcut::PC`** (`^` is Ctrl; "Ctrl+Alt+Shift+Win+K") and **`Shortcut::MAC`**; **`Shortcut::PLATFORM`** is the
  build's (MAC only for a darwin target). Linux and Windows behave as before.
- **`Shortcut.parse(str, convention = PLATFORM)`** and **`Shortcut#to_display_string(convention = PLATFORM)`** take it.
  The built-in chords (Ctrl+Tab, Ctrl+M, Ctrl+Num+, ...) are written with Ctrl and stay Ctrl under either.
- **`Shortcut#modifiers`** (a `Shortcut::Modifier` flags value) holds a chord's modifiers; `Shortcut.new(modifiers,
  key)` builds one. `Shortcut.new(ctrl, alt, shift, system, key)` and the `ctrl` / `alt` / `shift` / `system` readers
  stay. `Shortcut#inspect` shows `@modifiers` instead of four Bools.

---

## A mouse gesture is its button's; a double-click's first click survives a rebuild

- **Only the button that pressed ends a gesture.** `App#handle_mouse_up` ignores the release of any other button
  (and a release with no press held); `App#handle_mouse_down` ignores a press of another button while one is held - a
  right-click during a held left drag neither drops nor ends it. A press of the held button (its release was lost)
  ends the old gesture first. A spec that presses one button and releases another (`handle_mouse_down(p, Right)` then
  `handle_mouse_up(p)`) leaves the gesture held: release the button it pressed.
- **Unmapped buttons are ignored.** SFML's Extra1 / Extra2 (browser buttons 3 / 4) no longer act as Left.
- **`App#end_gesture`** ends a gesture with no release, as its release would but with no click or drop: an active
  drag is cancelled (the source hears `on_drag_end`, undropped), else the pressed widget hears `on_mouse_up`.
  MouseDispatch calls it on FocusLost, so both renderers do (TestRenderer#deliver too: `Testing::Keys.focus_lost`).
- **`DragManager#begin_drag_tracking(widget, position, button = Left)`**: only a Left press tracks a drag (any press
  still ends a stale one). Pass the press's button.
- **Left only:** a WindowPanel's frame (move, resize, title double-click), a ScrollView's scrollbars and a
  VirtualMatrix's cells (cursor, resize, drag, double-click) act on the Left button; a Middle press does nothing there.
- **`DoubleClick(K)`** (`src/input/double_click.cr`) holds a double-click's first click; VirtualMatrix, WindowPanel
  (its title) and TextInput carry theirs across a rebuild (an `@[Reconcile]` ivar), so two
  clicks with a rebuild between them are a double-click. The Driver's `double_click_cell` / `double_click_title` no
  longer refuse for a rebuild between the presses.

---

## `reactive_property` has no `layout:` flag: what `measure` reads is the layout input

A field's layout channel is derived from where it is read (docs/RENDERING_LAWS.md, "A layout input change"):

- **`layout: true` is gone.** Drop it: `reactive_property padding : Float64 = 0.0, layout: true` ->
  `reactive_property padding : Float64 = 0.0`. A field your widget's `perform_measure` (or a min_intrinsic hook)
  reads re-lays the widget out when written, and its parent only when an answer the parent asked for moved - a
  same-size write lays out nothing above the widget.
- **Take the size from `measure` in `perform_layout`.** `@bounds = Rect.new(position, measure(constraints))`. A
  `perform_layout` that computes its size or its children's boxes from fields its measure does not read misses
  their writes: compute them in `perform_measure` (keep them with `KeptPlans` if they are a plan, and take the plan
  from it in `perform_layout`, as FlexLayout does).
- **A field read in `perform_layout` is placement** (where the widget puts itself or its content): derived too - the
  read registers the widget, a write re-lays out that widget alone (no measure, nothing above it). Drop a setter that
  marked the layout for it (`def gap=(v); mark_needs_layout if @gap.set(v); end` -> the plain `reactive_property gap`):
  `LayerBox#x=`/`#y=` and `ScrollView#scroll_offset=` mark nothing now, nor do WindowPanel's `x=`/`y=`/`width=`,
  `maximize`/`restore`. A gesture writes plainly: the widget lays itself out once a frame, however many writes came.
- **WindowPanel lays itself out like every widget** (its settle is its measure and its layout, in the area Window
  lays it out loose in): its geometry is applied by the frame's layout, not by the handler - `bounds` and its
  children follow at the next layout. `WindowPanel#pre_render_flush` is gone; `drag_offset`, `resize_edge`,
  `resize_start_pos` and `press_start_bounds` are plain carried fields (no Source); `move_to` only asks.
- **`Widget#layout(c, at, parent_uses_size: false)`**: a caller that does not read the size it lays out (Window's
  layered children and overlays) says so per call. `layout` is a template like the size queries (and
  `natural_width` too): lay out in `perform_layout`, answer in `perform_natural_width`; an override of either entry
  fails `spec/layout/query_template_spec.cr`.
- **A held answer is a memo**: a `perform_measure` (or min_intrinsic hook) is not run again while the widget's layout
  revision and the zoom and font epochs stand - every input it reads must be a `reactive_property` (or move the
  revision through `mark_needs_layout`). Drop a hand-made memo of a measured text.
- **`Popup#target` is reactive** (a new target re-lays the popup out); a menu's dropdown is laid out as an overlay by
  its window's `OverlayHost` (`Window#overlay_version` is a `reactive_property` the host's layout reads), never by the
  menu nor the window: an open or a close lays out neither (`Menu#current_popup` is a plain reference). A menu's
  items line up in its open dropdown (`Menu::Dropdown`); a closed menu stamps no `max_label_width`.
- **A size query reads reactive fields only** (`spec/layout/measure_inputs_lint_spec.cr`): `ScrollView#direction`,
  `#max_height`, `#max_width`, `#keep_content_width`, `ComboBoxPopup#explicit_width`, `Window#width` / `#height` and
  `HighlightWidget`'s size are `reactive_property`s now (same getters and setters).
- **A structural mark stops at a relayout boundary**: `mark_needs_layout` on a widget laid out with
  `parent_uses_size: false` (a WindowPanel, a LayerBox, a Popup, an overlay) re-lays that widget out in the frame's
  flush, and marks nothing above it.
- **`ScrollView#set_scroll_offset_for_sync` and `#on_scroll_changed` are gone**: a VirtualMatrix's scroll is its chrome
  view's offset (one value - `matrix.scroll_offset` and `matrix.content_scroll_view.scroll_offset` agree at once).
  Write a view's offset with `scroll_offset=` (the composite and the bar follow, no layout).
- **`ScrollView#scroll_to` and `#set_scroll_offset_for_test` are gone**: `scroll_offset=` is the one write, and it
  lays nothing out. `scroll_offset` reads what shows: the written offset clamped to the range the laid-out content
  has now (a write past the end reads as the end; the written value stands, so content that grows back shows it).
- **A plain field (no Source) a plan reads** is a `reactive_property` now (`LayerBox#alignment`, `#width_spec`,
  `#height_spec`, `#margin`, `VirtualMatrix#shrink_to_content`, `#max_height`, `RecursiveGrid#parent_sizes` - public):
  a write tells its reader; give your own such fields a Source the same way, never a marking setter.
- **A layout flush that does not settle raises** (an invariant: a layout that tells itself again every round), as does
  a `perform_layout` taking a plan its measure did not keep (`KeptPlans#for_layout`). A write a `perform_layout`
  makes to its own input tells it like any write: it is laid out once more, at what it wrote.
- **Widget#flex** (0) is a child's share of a flex stack's leftover main extent; `Expanded` answers its own - a widget
  of yours that should take a share answers `flex` instead of being wrapped.
- **`KeptPlans(P)`** is a value held in the container (`@plans = KeptPlans(MyPlan).new`, no capacity: two slots, the
  first inline).
- **`Widget#natural_width`** is a size query (a template over `perform_natural_width`, default the unbounded measure's
  width): RecursiveGrid's protected `natural_width` is its hook now.
- **A WindowPanel is laid out by its Window** (`Widget#layout_layered(area)`: the panel settles in the area - its
  constraints are the area, its position the area's origin). Put a panel in the window, as every app does.
  A test that lays a panel out "as Window does" calls `panel.layout_layered(area)`.
- **`Window#measure`** is the size it lays itself out at: the constraints' max, its asked size on an unbounded axis.
- **Removed:** `MenuItem`'s `min_width:` constructor argument and property (never read); TreeNode no longer includes
  `FontScalable` (its `font_scale:` argument still goes to its header); StatusBar's `text=` override (a write is a
  layout input like any other); TextInput's line watch (its loose measure reads `value`, a bound Source included).
- A widget measured outside any laid-out tree (a throwaway an adapter sizes) registers on nothing it reads; added
  to a laid-out tree, it is measured again (its revision moves), so a write between the two is not missed.

## A custom widget answers its size in `perform_measure`, not `measure`

`measure`, `min_intrinsic_width` and `min_intrinsic_height` are now templates, like `layout` over `perform_layout`:
the entry stays on `Widget` and every question passes it; a widget answers in its hook. Rename the definitions, keep
every call:

- `def measure(constraints : BoxConstraints) : Size` -> `def perform_measure(constraints : BoxConstraints) : Size`
- `def min_intrinsic_width(height)` / `def min_intrinsic_height(width)` -> `def perform_min_intrinsic_width(height)` /
  `def perform_min_intrinsic_height(width)`; `super` inside them calls the parent's hook, as before.
- Calls do not change: `child.measure(c)`, `child.min_intrinsic_height(w)` and a widget's own `measure(constraints)`
  in its `perform_layout` stay as they are.
- A widget still defining `measure` compiles (Crystal has no `final`) but answers past the template; the suite's
  lint (`spec/layout/query_template_spec.cr`) refuses it in this repository.

---

## The popup lifecycle: one close rule, one close, one keyboard rule

- **An anchored popup lives exactly while its anchor is in its window's tree, acts and is partly in view**
  (`Widget#acts?`: enabled and shown along its chain; `visible_bounds`). A combo whose box is disabled - in place or by
  a rebuild - closes its list (it used to stay open, picking nothing); so does a menu disabled while open.
- **Every close is one call, `Window#remove_overlay`, and it tells the popup's anchor first**: the new hook
  `Widget#popup_closing(popup)` (nothing by default; ComboBox, MultiComboBox and Menu drop their state there). An
  app's own anchored popup is closed by the same rule (its panel closed, its anchor removed or disabled) and its
  anchor hears it: override `popup_closing` on the anchor's class to learn it. App code that removes a combo's list or
  a menu's dropdown closes it as the box or menu would (a Menu used to raise). `PopupAnchor` / `#close_popup` and
  `Widget#shown?` are removed (read `chain_shown?` and `visible_bounds`).
- **An anchored popup is an overlay**: a popup in the tree (`popup(x:, y:)`, `add_child`) with `anchor` set raises at
  layout. Anchor it on `Window#add_overlay`.
- **A window's overlays close when the window leaves its tree** (`Window#release_own`: a replaced root, a released
  app), each through `remove_overlay` - `App#install_root` has no overlay walk of its own.
- **A Menu with no items does not open**: `Menu#open?` is derived from its dropdown, so its bar's hover-to-open mode
  stays off (it used to turn on with nothing shown).
- **The selection of a ComboBox / MultiComboBox is an index, by contract** - the value the app holds (`selected:`,
  `bind:`, the on_select index); nothing remaps it when a rebuild gives the box other items (the box then shows the
  item now at that index; an app that wants the item kept maps it itself). A list OPEN across such a rebuild stays
  open and shows the new items in place (it used to close), the filter re-applied and the keyboard in its field; its
  highlight follows the box's current selection.
- **The keyboard, when a popup closes under its holder** (the window's rule, the window leaving, app code), goes back
  at the frame's end to where the popup came from - its box, or the grid whose cell the box is - if that takes the
  keyboard, without scrolling (a box scrolled out of view keeps it); else to the nearest focus scope the leave left,
  else the panel in front (`FocusManager#popup_return`). Opening a list first scrolls its box into view.
- **A click inside a popup is inside every popup it drops from** (a list opened from a box inside a context menu):
  `Window#notify_overlays_of_click` closes only the popups the clicked widget does not lie in along its chain
  (`Widget#within?`). An open menu is dismissed by the same rule: a click inside a popup that does not drop from the
  menu closes it (any popup used to count as inside every menu). `OverlaySurface` is removed.
- **An anchored popup open across a rebuild goes on from its anchor's successor** - the widget the rebuild pairs the
  anchor with - for an app's own popup as for a combo's list or a menu's dropdown (an app's own used to close when
  the build made a new anchor instance). The successor hears it: the new hook `Widget#popup_carried(popup, from:)`
  (nothing by default). ComboBox / MultiComboBox no longer store `popup_open`: `popup_open?` is derived from the open
  list (the reactive `popup_open` and its setter are gone).
- **A Window is a root**: adding one under a widget, or as another window's overlay, raises (its overlays are reached
  only from the root an App holds).
- **A focus scope answers `holds_cell?(widget)`** (a VirtualMatrix: its cells in view): the keyboard leaving a list
  goes back to the scope above the box only for a box in one of its cells, and a box under a scope that is in none
  raises there (`FocusManager#popup_return`). An app's own focus scope (`is_focus_scope?`) overrides it.

---

## The test Driver: a read changes and reveals nothing

Only an act (click, drag, hover, type, press, wheel, a cell act) changes or reveals what the screen shows. A read
answers for the screen as it is: `cell_text(matrix_id, row, col)` no longer focuses the grid, moves its cursor or
scrolls the cell into view - it reads a cell the grid shows and raises ("does not show cell r,c") for one out of view;
call `focus_cell` first where a spec relied on the read to bring a cell in (or to raise the grid's panel). A read
draws no frame either: after an app-side change (`request_rebuild`), `settle` before reading.

---

## A popup lies inside its window and places itself from its anchor; `Popup#owner` is `#anchor`

Every popup is placed in window space by one rule, `PopupPlacement`: a combo's list (ComboBox, MultiComboBox) and a
menu's dropdown drop from their anchor - below it if they fit there, else on the side with more room (above whenever
they fit above), then clamped into the window; a list taller than the window starts at its top. A targeted popup
(`popup(x:, y:)`, a context menu with `target_x`/`target_y`) is clamped into where its parent is drawn, then into the
window. The popup places itself on every layout (a window resize included) and, anchored, follows its anchor when a
scroll moves it.

- Every popup lies in a window - a window's overlay, or a child in a Window's tree: one laid out in no window (an
  App whose root is not a Window, a spec laying a popup out by itself) raises.
- `Popup#owner : Menu?` is `Popup#anchor : Widget?` - the widget it drops from. A reader that needs the menu asks
  `popup.anchor.as?(Menu)`. An app's own anchored popup sets `anchor` and lets it place itself (and close: see "The
  popup lifecycle" above).
- `Window#cleanup_orphaned_overlays` is removed: a box or a menu leaving its tree (a grid scrolling its cell out, a
  rebuild leaving it out) closes its open popup itself (`release_own`). A grid cell's open list therefore closes when
  the wheel scrolls the cell out of the grid.
- A widget holding the keyboard that leaves its tree is reconciled at the end of the frame (`App#finish_frame`,
  `FocusManager#reconcile_focus`), by one rule for a cut chain, whoever cut it (app code, a rebuild): the keyboard goes
  to the nearest focus scope above the cut still in the tree - a grid whose cell's open list closed (the wheel
  scrolled it out) holds it again; else, when the holder was in a panel (the panel removed, or a stack inside it),
  the panel in front takes it (a list's panel is its box's); else (a box removed from a plain stack outside every
  panel) nobody holds it, and the next Tab enters the panel in front. `Widget#leave_tree` takes `from:` (the widget left) for this. A holder that
  comes back within the frame (re-added; a grid cell an adapter hands back) keeps the keyboard.
- `Layer#register` / `#unregister` bump `Layer.order_version` when the registry changes (a layer made, retired, back):
  the composite set changed, and the renderer re-collects - a container no longer calls `Layer.reorder!` for cells it
  attaches or detaches. `Widget#rejoin_own` / `#rejoin_subtree` return Nil (they returned whether a layer came back).
- New: `Window#overlay_constraints` (what the overlay pass lays an overlay out with) and `Window#follow_anchors`.
- An anchored popup lives while its anchor is shown - no closed panel, hidden page or collapsed section above it, and
  in view of every clip (a scroll can take it out) - see "The popup lifecycle" above for the whole rule.
- A ComboBox / MultiComboBox or a Menu opened with no window above it raises (a box used to build a list it could not
  show, a menu to open nothing): its popup has nowhere to lie, as a popup laid out in no window.

---

## A widget not shown does not act; a chord goes to the first in tree order; shortcuts register in the live tree

**A widget that is not shown does not act** (as in Qt): `Widget#acts?` is "enabled along the chain AND shown along the
chain" - a closed panel's widgets (`skip_render?`), a hidden Tabs page's, a collapsed TreeNode's do not act. Their
shortcuts fire nothing (Tabs' hidden pages' used to keep firing), they are no Tab stops and take no keyboard, the test
Driver says they do not act (`enabled?`, its refusals). "Hidden by its container" is one O(1) predicate,
`Widget#shows?(child)` (true by default; Tabs: its inactive pages, TreeNode: its children while collapsed), which
`acts?`, `shown?` and the Tab stops read: `Widget#shown_children` is gone (walk `children` and ask `shows?`). Dimming
does not read it (`Widget#chain_enabled?`: the enabled part of the chain - a hidden widget is not drawn).

**A chord several widgets of one context show goes to the first that acts in TREE ORDER** (`Widget#tree_place`), not
the order they entered: a widget earlier in the tree whose shortcut was set later, or that left and came back, takes
it. An app's action stands where its context stands (before what that context holds). A press still goes to the
panel holding the keyboard (else the front one), then the window - another panel's shortcuts never get it.

**A popup's panel is its anchor's** (`Widget#find_panel` follows `acts_within`): while a combo list's field holds the
keyboard, its panel's shortcuts take their chords (they were dead). Escape and Enter are the list's first (it closes,
it picks), the dialog's Escape / Enter after (`FocusManager#keyboard_in_popup?`).

**A shown shortcut is registered only while its widget is in the live tree** (under a root an App holds:
`Widget#in_live_tree?`, `LiveApps.root?`): a Button with a shortcut added to a detached container registers nothing
until that container joins the live tree, one moved out of it lets its shortcut go. Every way in registers what it
brings, at the cost of what it brings (`Widget#join_live_own`, from the add's own walk; a build's adds wait for its
install: `LiveApps.built` / `.join_built`, from `App#root=`, and a kept widget the build moved into a detached container
lets go there; the reconcile is part of the build): a tree installed as it is (`App#install_root` walks it once), an
overlay a live window takes, a popup anchored into the
live tree (`Popup#anchor=`), a new `ShortcutManager` (`Widget.shortcut_manager=` takes the live trees' shown shortcuts -
one installed after the tree was built, or replacing another; the app's actions come with the next build). Every way
out lets go (`Widget#leave_live_own`): an open ComboBox or Menu moved out of the live tree closes its list or dropdown
(as a leave always did), its items' shortcuts with it. `ShortcutManager#wait` / `#join_waiting` and
`Widget.join_live_shortcuts` are gone; `Widget#rejoin_subtree` takes `live`. A closed menu's items are in the tree and
shown through its label (`Menu#join_live_own` / `#leave_live_own` carry them): their chords are their clicks. The test
Driver refuses a widget that is enabled but hidden with "is not shown" (a disabled one: "is disabled"); a TreeNode's
header takes the id `<node id>_header` (a Tabs' headers: `<tabs id>_tab_<i>`), the handle that reveals the section.
`ShortcutManager#trigger(chord)` without
a panel is the live root's window's (`Widget.app`'s root). `Widget#rejoin_tree(live)` is an add's entry and
`Widget#leave_live_own` the per-widget leave (`rejoin_own` no longer registers shortcuts nor tells the FocusManager).

---

## A disabled widget does not act; a displayed shortcut is a live shortcut, and it is a click

**A disabled container disables its subtree** (as in Qt and GTK): a widget acts only while it and every widget above
it - its parent, up to the root; a popup's anchor (a combo's list is its box's, a dropdown's items their menu's) - are
enabled. Its keyboard (`takes_keyboard?`: a header of a disabled Tabs is no Tab stop), its dimming (Button, Checkbox,
ComboBox, MultiComboBox, MenuItem, now also TabHeader and TreeNodeHeader read `chain_enabled?`, the enabled part of
`acts?`) and the test Driver's
`enabled?` / refusals all read that one answer - `Driver#enabled?(id)` is false for an enabled button inside a disabled
stack. `enabled?` itself still answers the widget's own flag. A container disabled in place repaints what it dims
(the flag and a widget's link are tracked: a render that asks `chain_enabled?` captures them). A combo list's field takes no
typing while its box does not act. `Popup#anchor=` raises for an anchor inside the popup (a cycle).

**Shown shortcuts follow the tree**: a Button or MenuItem that shows a shortcut registers it as it enters the live tree
(`Widget#join_live_own`) and lets it go as it leaves (`Widget#leave_live_own`), however it was made - `widget(Button.new(
shortcut: "Ctrl+R"))`, an adapter's cell, an app-added item - and `shortcut=` on a widget in the live tree registers the new
chord. The DSL no longer registers them; `register_shortcut` is for the app's own actions only. A chord several
entries take goes to the FIRST THAT ACTS - the active panel's entries, then the window's, each in tree order (see
above) - no later registration replaces an earlier one: an app's action registered after a widget
showing the same chord runs when that widget does not act. A key built-in (Ctrl+M, Ctrl+Tab, the zoom chords, F6)
applies only when no shortcut takes its chord: an item that shows "^M" runs its own action, and an app's own
`register_shortcut("Ctrl+Tab")` now takes Ctrl+Tab. An app's action is its context's act: a disabled panel's registered
Escape or Enter does nothing, and the chord goes on to the window's. The rebuild drops only the app's actions
(`ShortcutManager#clear_actions`, which replaces `#clear`); `ShortcutManager#handle_key_event` takes the dispatching
root (a widget of another tree takes nothing). `ShortcutManager::Handler`, `.acting` and `.clicking` and
`register(..., handler)` are gone.

Every act of a widget goes through one enabled gate, `Widget#act(&) : Bool` (it runs the block only while the widget
acts - `Widget#acts?`: it and its whole chain are enabled, `Widget#acts_within` up to the root (its parent; a popup's
anchor) - and says whether it did): a click - the mouse, Enter / Space on the widget holding the
keyboard, the shortcut it shows, a grid forwarding to its cell - through `Widget#trigger_click` (`act { on_click }`,
now returning whether it acted), a combo's open (`expand`) and its list's picks, a grid's press and a cell's
activation, a panel's frame press, a split's drag, a drag's start, a menu's hover-open. A disabled Checkbox no longer
toggles, a disabled MultiComboBox no longer opens, a greyed button's or menu item's shortcut does nothing, a disabled
Menu does not open by hover.

- The raw gestures act through the gate too. A disabled WindowPanel is still raised by a press, but its title bar's
  double-click does not maximize it and its title bar and edges do not move or resize it. A disabled SplitView's bars
  do not move. A disabled VirtualMatrix moves no cursor on a press, starts no line resize and arms no cell drag (a
  right-press still reaches the right-click handler, without moving the cursor). A disabled Draggable starts no drag;
  a disabled DropTarget takes no drop and is not highlighted (`DragManager#drop_refusal` says "is disabled"; its
  messages now end "(a <type> drag)"). Not gated: hover, a scroll, the raise of the panel a press lands in, a
  right-click, a close (Escape, a click outside, a click on an open menu's label).
- A cell's activation (`on_cell_activate`: a double-click, Enter / Space, a typed char) is the cell's act: a disabled
  cell activates nothing in an enabled grid. A gesture goes on as an act: a panel, a split or a grid disabled
  mid-drag moves or resizes no further (its release still ends the gesture). A drag-and-drop whose source is disabled
  mid-drag (a rebuild, or in place) ends at the next move, frame or release, cancelled as Escape cancels it: no drop,
  `on_drag_end(dropped: false)`.
- A combo list's picks (a click on a row, a gutter, Enter, Space, the header, `(custom...)`) are its box's acts: a
  ComboBox / MultiComboBox a rebuild disables while its list is open keeps the list open, and it picks nothing (Escape
  or a click outside closes it), nor tells its app of typing (`on_filter`). A disabled `ComboBoxItem` neither picks
  nor toggles; `ComboBoxItem#toggle` is its
  gated toggle (Space on a highlighted row calls it).

- Override `on_click`, never `trigger_click` or `act`: Button, Checkbox, MenuItem, TabHeader, TreeNodeHeader and VirtualMatrix
  act in `on_click` now (a spec tripwire holds every widget to it). `MenuItem#on_click` no longer forwards to
  `trigger_click`: called directly it acts whether the item is enabled or not - call `trigger_click`. An item that acted
  closes its menu (`Menu#close`; closing is no activation: ungated). An item's act is its menu's too: a disabled
  Menu's items do nothing, by a click on its dropdown or by their shortcut, and are not clicked: `trigger_click` answers
  false (the chord goes on to the next handler, its typed built-in runs, the test Driver refuses the click). An item's
  menu is derived (`MenuItem#menu`: its parent while the menu is closed, the dropdown's anchor while it is open).
- `Widget#takes_keyboard?` (`focusable? && acts?`) is the one keyboard rule. `FocusManager#focus` refuses a widget
  that does not take it - disabled, or not focusable (`request_focus` already ignored those) - whoever asks: a click on
  a disabled field leaves the keyboard where it was. A widget disabled while it holds the keyboard keeps it and hears
  nothing (no key, no text, no Enter); Tab moves on from where it is. A VirtualMatrix gives a disabled cell no proxy,
  and a cell disabled while it holds the proxy hears nothing (a cell its adapter repaints disabled is a new cell: the
  invalidation commits the open edit, as every invalidation does). Tab stops are the widgets that take the keyboard.
- Every widget's click is gated, those that did not check before too: a disabled Menu does not open (an open one a
  rebuild disabled closes by its label, an outside click or Escape - closing is no act), a disabled WindowPanel's close
  and maximize buttons do nothing, a disabled TabHeader or TreeNode header does not switch or toggle - nor does a
  header of a disabled Tabs or TreeNode (its parent chain) - and Ctrl+M does not maximize a disabled panel. A press on
  an open menu's label closes it and is that press's whole effect (`App#dismiss_menus` returns whether it did).
- Test Driver: `type(id, text)`, `press(chord, on: id)`, `double_click_title`, `close_panel` and `drag` (from a
  disabled source) raise on a disabled widget ("is disabled"), `type(text)` raises when the holder is disabled,
  `focus_cell`, the cell clicks and `drag_cell` raise on a disabled grid - as `click` always did; `cell_text` and
  `right_click_cell` still work there, on the cells it shows, and move no cursor (real input moves none);
  `can_drop?` from a disabled source is false.
- A shortcut clicks its widget (`{ widget.trigger_click }`): a checkable item's check cycles, a plain item closes its
  open menu, a disabled one does nothing. An app's own guard in the block for a greyed item (`{ save if @filename }`)
  is redundant.
- `BuilderMethods#register_shortcut` takes a `String` (it took `String?` and did nothing for nil).
- `MenuBar#menu_system_active` (hover-to-open) is derived - on while one of its menus is open - and read-only:
  `activate_menu_system` / `deactivate_menu_system` and `Menu#close_menu_system` are gone (`Menu#close`), and a
  MenuBar is no longer `Dismissable`.
- A disabled widget's shortcut takes nothing, so the chord goes on to the next entry of the chord, the window's, and
  the typed built-ins, as if it were not shown. Two app actions of one chord in one context: the first runs, the later
  never does (a warning under `Widget.enable_warnings`). Under the Mac convention `^` is Cmd, so "^M" there is Cmd+M.
- A press KeyboardDispatch takes - a built-in, Escape's handlers, Tab, an Enter / Space activation, a shortcut whose
  handler acted - is that press's whole effect: its own text does nothing (no typed zoom, no character). Ctrl+Num+
  zooms once (it zoomed again by its '+'); a "^+" item's chord (Ctrl+Equal) zooms once, through the item, not again by
  its '='; an Alt+X shortcut types no 'x' into the field; Space on a button whose action focuses a field types no ' '.
  An Enter / Space the focused widget takes is taken too: a grid's Space activates its cell once (it activated again
  by its ' '); a text field declines its Space key, so its ' ' types.
- `Widget#consumes_escape?` holds the keyboard rule (`takes_keyboard? && uses_escape?`): an editor overrides the
  private `uses_escape?` (TextInput: an edit began; VirtualMatrix: its cursor cell's answer), never
  `consumes_escape?` (a tripwire holds it). A widget disabled while it holds the keyboard uses no Escape.
- `Color#dimmed` is the text colour of a control that does not act; a Checkbox dims its label (its box and mark keep
  theirs), a MultiComboBox, TabHeader and TreeNodeHeader their text, as Button, ComboBox and MenuItem do.

---

## A row centres every child in its tallest child, an `expanded` one too - and each row of a `flow`

An `hstack` centred only its fixed children, in the band of its tallest FIXED child, and left an `expanded` child
at the top; a `flow` put every child at its row's top. Now both centre every child of a row in that row's tallest
child, `(band - h) / 2` floored onto the layout grid (`FlexLayout.center_offsets`, the one owner). Numbers: TestFont,
headless.

- **The fix.** A label beside an expanded field sits level with it: the file dialog's "Filename:" and its "All
  files" checkbox, the dir picker's "hidden" checkbox, each 1.95 px down to the field's centre; the folder
  breadcrumb's "/" 2 px down, level with the folder buttons; in a `flow`, a 14 px text beside a 20 px button
  moves down 3 px, beside a 24 px combo 5 px.
- **The cost.** A short child beside a tall `expanded` block (a grid, a column) moves to the block's middle: a
  label beside a 101 px block 2 -> 45.5. The rule has no top-align remedy; put the label above the block (a
  `vstack`) where it should stay at the top.
- An `expanded` child shorter than a fixed sibling moves down to the row's middle (10 px beside a 30 px child: 0 ->
  10). A `fill_area` expanded in a row is as tall as the row's bound and becomes the band: its siblings centre in
  it (a 20 px child in a 100 px bound: 0 -> 40).
- Unchanged: a row stretched taller than its tallest child (a min height, a tight parent) keeps its band at the
  top; a column keeps every child at its start edge.
- The suites (crymbleui fast and slow) asserted no position this moves beyond the examples above.

## A widget measures the size it is laid out at: a wrapping child in an `expanded` makes its row as tall as it is

A stack (`hstack`, `vstack`, a DecoratedContainer) now measures every child with the constraint it lays it out
with, so what you see below a wrapping child no longer lands on top of it. Numbers below: TestFont, headless.

- **The fix.** `hstack { text("Add filter:"); expanded { flow { 12 buttons } } }` in a 400 px panel was measured
  with the flow at the row's whole width (3 rows) and laid out at its share (4 rows): the row was 110 high and the
  field after it sat at y 162, on the flow's 4th row, so a click there hit the field. Now the row is 148 high and
  the field at 200, below the flow (196). Likewise after a rebuild that adds buttons and while the panel is dragged
  narrower (the field 200 -> 238), with `flex` 1 : 2 (124 -> 276), and for a column's `expanded { fitted }` (the
  column 726 -> 326 wide: it measured the fitted at the whole height). What follows moves down; a panel or a tab
  page can grow, or start scrolling.
- **A stack holding an `expanded` or a `spacer` measures as filling a bounded main axis**, as it was already laid
  out (a row of a 60 px child and an `expanded`, bounded 500: measured 79, now 500). Nothing moves inside it; a parent that
  sizes itself from its children's measure now gets the bound - a right-aligned button after a spacer reaches the
  parent's width (measured in the suites: the file dialog's rows 241 -> 668, a dialog row 90 -> 668, a tab strip
  191 -> 1074, each laid out at that width before). Remedy, for a container that wants a natural size: measure the
  child with that axis unbounded (`BoxConstraints.new`, or `loose(Size.new(Float64::INFINITY, h))`), as the
  Configuration tree (VHTreeLayout) does.
- **A fixed child is measured unbounded along its stack, as it was laid out**: a TextInput or ComboBox without a
  width beside an `expanded` no longer takes the whole bound (the expanded was 0 wide, now 267). A row holding a
  fill-width fixed child (a ScrollView, a TextInput without a width) measures its natural width: a row 468 -> 230,
  the width its children were laid out at - nothing inside it moves. Children are laid out with the cross bound
  they were measured with: a fixed child taller than the row is held to the row; a fill child fills it (verified:
  nothing moves in either suite).
- **On an unbounded main axis (a horizontal `scroll_view`, a popup) every `expanded` gets at least its natural
  size**: the rest is split so that the largest natural-to-flex ratio fits (Flutter's rule). `hstack { expanded {
  flow }; expanded { text } }` in a horizontal scroll view: the flow 2 rows -> 1, the row 520 wide.
- `Expanded(flex: 0)` (and negative) raises ArgumentError at construction; so does a second child added to an
  `expanded` (wrap several in a `vstack` / `hstack`). Measured: no Expanded with more than one child in either
  repo's suites.
- `expanded(fill_area: true)` measures the bound it fills (60 x 30 -> 300 x 100); a column holding one measures
  its bounded width (the Embrace field list: 15 -> 57).
- An empty stack is its padding, constrained like any size (a min 50 x 30: 4 x 4 -> 50 x 30).
- **Floors** (`min_intrinsic_*`): an `expanded` child's floor is taken at its share, so a panel's grow-only height
  floor can rise where a wrapping child sits in an `expanded` (at the panel's floor the field below the flow 162 ->
  200: no row cut). The containers without their own floor (BorderBox, DraggableBox, LayerBox, RecursiveGrid,
  DecoratedContainer) answer their measure, which follows the unbounded-axis rule above: their floor can rise with
  two unequal `expanded` children.
- **Tabs** measures its page in the page box it lays it out in: 2 BORDER narrower, the border below, so a flow on a
  page may wrap one item earlier and the Tabs is as tall as its page (a 7-button flow page: the Tabs 71 -> 110
  high, the sibling after it below the flow). Its floor width adds the border on each side (the Embrace Config tab
  at its floor: 272 -> 274).
- **TreeNode** gives each child the height left under the header and the children above it, in measure as in
  layout (one height budget for both; no size it answers was measured to move - a button under a flow inside a
  node's column, 184 -> 222, moves by the stack rule above).
- **Popup** lays each child out at its full height at the popup's width (no 400 px cap: a column of 25 buttons 400
  -> 898 high; a popup with a `width` holding a flow 62 -> 176 high). A popup is still not limited by the window;
  an explicit `height` shorter than its content leaves the rest outside. Remedy for a long list: a `scroll_view`
  with a height in the popup.
- **Separator** takes the width it is given: a bounded width whole, 0 when unbounded. In `hstack { separator;
  button }` it was measured 0 and laid out 150 wide over the button (which lay past the row's 65.6 and took no
  click); now it is 0 wide and not drawn, and the button takes its click. A column holding one measures its
  bounded width (40 -> 300). Remedy for a visible line: give the column a width or put the separator in an
  `expanded`.
- **The combo list** is measured at its scroll view's content width, and its natural width includes the
  scrollbar: where an item is wider than the box the list is 16 px wider and the widest item is laid out whole
  (list 460.8 -> 476.8, item 436.8 -> 452.8); a short list shows a blank gutter. Remedy: a combo `width:`. A
  `ComboBoxItem` measures a bounded width whole (66.4 -> 300), as it is laid out. A combo list without a width
  measures at its list's natural width (its search field asks for none; it measured the whole bound: 800 ->
  90.4); the combo box always gives its list a width, so nothing it opens moves.
- **RecursiveGrid** measures its row heights with each cell at the width it is laid out at (its scaled column),
  so the row below a flow cell starts below it (84 -> 122, the flow's bottom 118).
- API: `VerticalFlexLayout` is `FlexLayout` (`src/layout/flex.cr`); an includer defines `padding`, `spacing` and
  `private def stack_axis : FlexLayout::Axis`. `Popup::MAX_CHILD_HEIGHT` is gone.
- Cost: a stack measures each child once per measure or layout (a fixed child up to 3 times before); an `expanded`
  on an unbounded main axis twice (natural, share), and a stack keeps its last two measures under its layout
  revision and the zoom, so nested ones cost a constant number of plans per level (before: level k planned 3k + 1
  times per layout; spec/layout/flex_measure_depth_spec.cr); a Popup or combo list without a width
  twice per child; a RecursiveGrid cell twice per layout (natural width, height at its laid-out width), however
  deep the grids nest - a nested grid keeps both passes' results until something below it marks layout or the zoom
  changes (before the two-pass measure the leaf of the k-th nested grid was measured k + 1 times;
  spec/layout/recursive_grid_measure_count_spec.cr).

---

## A panel, an aligned layer and a window's popup place themselves in the panel area, in one layout

The Window lays each of its self-placing children (`window_panel`, `layer` / `aligned_layer`, a `popup` added to the
window) out once, with loose constraints the size of its panel area (between the menubar and the statusbar), at that
area's origin; the child settles its size and its place there and lays its content out once. What you see:

- An `aligned_layer` without a size is its content's natural size (the widest child, the sum of their heights at
  that width), at most the panel area less its `margin` on each side, and it follows its content (a label that grows
  widens it; it used to keep its first frame's size, cutting the new part off and leaving it unclickable). Content
  wider than the window stays inside the margin (it ran off the left edge). A size spec or an explicit size is
  held to the same room. An empty one is 0 x 0 at its corner (it covered the window: with a `background_color` it
  painted the whole window). An unchanged window pass no longer repaints it.
- A `LayerBox` without alignment and without a size fills the panel area instead of the whole window, at its x, y.
  An explicit size is held to the panel area: the DSL's `layer` without a size is the window less its content
  padding, so in a window with a menubar or a statusbar it is now cut to the area's height.
- A `Popup` made without a target (`Popup.new`) and added straight to the window opens at the panel area's origin
  (below a menubar), not at the window's corner. `popup(x: 0.0, y: 0.0)` now opens at 0, 0 like any other target
  (0, 0 was taken as "no target"); `Popup#target` is the target, nil without one.
- A maximized panel lays its content out once when the window is resized (it was laid out at the old size, then
  again).
- API: `LayerBox#constrain_to_window_bounds` and `WindowPanel#constrain_to_window_bounds` are gone: lay the widget
  out, `widget.layout(BoxConstraints.loose(area.size), area.position)`. An aligned LayerBox no longer writes its
  `x`, `y`, `width`, `height` (they stay what the app gave, nil without a size): its place and size are its
  `bounds`.

---

## The built-in chords are the listed ones; no hidden render dump; one shortcut parser

`KeyboardDispatch::BUILT_INS` is now exactly what the keyboard path takes before the focused widget (derived from
`KEY_BUILT_INS`, each chord matched with all four modifiers, and `TYPED_BUILT_INS`, the characters that zoom when typed
with Ctrl): Ctrl+Tab, Ctrl+Shift+Tab, Ctrl+M, Ctrl+Num+, Ctrl+Num-, Ctrl+0, Ctrl+Num0, F6, Shift+F6, and Ctrl with a
typed '+', '=' or '-'.

- Ctrl+Shift+D no longer dumps the layers: it is the app's. An app that wants the dump registers it,
  `register_shortcut("Ctrl+Shift+D") { puts RenderDebug.dump(root.not_nil!) }`; its default folder is
  `Dir.tempdir/render_dump` (was `/tmp/render_dump`).
- A built-in chord with another modifier is no built-in: Ctrl+Alt+Tab, Ctrl+Super+Tab, Ctrl+Shift+0, Ctrl+Super+M,
  Ctrl+Alt+Num+ (and so on) reach the focused widget and the app's shortcuts.
- A Tab chord with Ctrl or Alt is no Tab: Alt+Tab no longer moves focus, a grid's cursor or a popup editor's commit;
  the widget gets it with its flags, then the app's shortcuts. Super+Tab is still a Tab.
- `ShortcutFormat` is gone: a menu item's or button's label is `Shortcut.to_display` - the name of the chord the string
  binds (`"^+"` shows "Ctrl++", was "Ctrl+"). A string that names no chord (`""` too: no shortcut is `nil`) raises
  there as it does when registered - for an item with no action, which registers nothing, when it is first laid out.
  `Shortcut#to_display_string` names keys as menus did: Escape, Delete, PageUp, PageDown, Insert, Num0-Num9;
  `Shortcut.parse` reads every name it writes ("Ctrl++", "Ctrl+Num+", "Win+...", "PgUp").

---

## TextInput: one edit, one Change; Escape says what it put back; Enter keeps a standalone field

Every user edit of a TextInput is one write and ONE `Change`, sent last, with the final value, caret and selection (a
replaced selection used to notify twice); the field's loose height follows its line count whoever writes the value
(a bound Source too). See the `TextInputEvent` doc.

- Escape after an edit puts the value back with a `Change` BEFORE its `Cancel`. On a field nothing was edited in (a
  parked cell, an untouched field) it leaves the value as it is - an app's write stands - and sends `Cancel` only. A
  listener that re-read the value on `Cancel` can act on `Change` alone.
- `TextInput#value_on_focus` is gone. `#value_before_edit` is what Escape goes back to: nil until the user edits,
  then the value before the edit; Enter resets it after the `Submit` handler returns.
- Enter in a standalone field no longer hides its caret or moves it: FullEdit keeps the caret, selection and focus;
  QuickEntry parks again. In a grid the editor declines the key and the grid commits and re-arms the cell.
- `VirtualMatrix#proxy_focused_rc` and the `proxy_focused_widget=` / `proxy_focused_rc=` setters are gone: the proxy
  state is one record, `#proxy_edit` (widget, coordinate, the grid's commit baseline); `#proxy_focused_widget` reads
  its widget. The grid commits a value that moved from what the cell showed when it took the keyboard.
- A declined Enter or Space no longer clicks a focused widget that does not take activation keys
  (`Widget#takes_activation_keys?`): a text field's selection survives a typed space.
- `Widget#rejoin_own` / `#rejoin_subtree` (the mirror of `release_own` / `release_subtree`): a widget back in a tree
  takes up what it let go of at the leave; an override calls `super` first and keeps its Bool (holds a layer).

---

## An open dropdown keeps the user's scroll; a reveal is a ScrollView request

A ComboBox / MultiComboBox dropdown no longer scrolls its highlighted row back into view on every layout: a wheel, a
thumb drag, an arrow or a track click survives an unrelated rebuild, a zoom, a theme switch or a window resize. The
open, typing and Up / Down still show the highlight (docs/RENDERING_LAWS.md, "A reveal is a request; a scroll is the
user's").

- `ScrollView#scroll_offset=` and `#set_scroll_offset_for_sync` are scroll writes: they drop a pending reveal, so the
  offset they set holds (an offset set on an open dropdown used to be undone by its next layout).
- `ScrollView#scroll_to_visible` keeps a target taller than the viewport top-aligned - also on the first call when it
  lies below (it was bottom-aligned there, and flipped between the two ends on repeated calls). A FocusManager
  reveal of such a widget now shows its top.

---

## One render path: the per-widget texture API is removed

Every layer repaints damage from its record (docs/RENDERING_LAWS.md, "A layer repaints damage"); a widget holds no
surface and a layer keeps no dirty set. Removed, with what replaces each:

| Removed | Replacement |
|---|---|
| `Widget#widget_backend`, `#widget_backend=`, `#background_backend`, `#background_backend=` | none: a widget paints into its layer's buffer (`Layer#backend`); read its pixels there (`gui_test_helpers`' `assert_rendered`) |
| `Widget#containing_layer` | `Widget#painting_layer` (the layer whose buffer holds the widget's pixels) |
| `Widget#repaints_damage_on?`, `Layer#repaints_damage?` | none: every layer repaints damage |
| `Layer#dirty_widgets` | none: the pass diffs its record against every widget |
| `Layer#mark_needs_render(widget)`, `Layer#mark_needs_full_render` | `Layer#mark_needs_render` (no argument) |
| `Layer#state` (`WidgetState`) | `Layer#marked?` / `#needs_render?` (a layer's mark has no kind) |
| `Layer#cv_validate` | none: `-Dcache_validation` validates every layer on every pass |
| `Layer#grew?` | `Layer#size_changed?` with `#last_rendered_bounds` |
| `RenderBackend#suspend_clip`, `#resume_clip` | none: a clip is per-target, and a clear under a live clip stays clipped |
| `LayerRenderer#create_widget_backend` | `#create_scratch_backend` (a renderer implements it) |
| `LayerRenderer#assess_rebuild_staleness` | `#mark_active_layers` |
| `-Dimmediate_mode_only` | `-Dcache_validation` (the oracle compares every pass with a fresh render), `tools/cv-coherency.sh` |
| `TestRenderer#widget_backends`, `#register_widget_backend` | none: `primitive_count` sums the layer backends |
| `Widget#rendering_leaf?` (an override point) | none: the damage pass repaints every widget a damage rect meets, parent first |
| `WindowPanel#drag_offset_since_layout` | none: a drag moves the panel's layer; its widgets' bounds are current |
| `CacheValidation::CacheLevel::DirtyTracking`, `::WidgetFastPath`, `::BlitPlan` | none: `ImmediateMode` (every pass), `PrimitiveCache`, `LayoutCache` |
| `SurfaceCensus.declare_shared`, `.painting`, `.declare`, `.start` / `.stop` | none: ownership is pulled from the holders (`SurfaceHolder#holds_surface?`); `SurfaceCensus.arm` / `.take` / `.strays`, and the spec hooks `crymble-ui/testing/surface_census_spec_hooks` |

Behaviour changes:
- `MenuBar#mark_needs_render` no longer marks its menus too: the menubar's damage repaints them over the strip in the
  same pass.
- `Widget#remove_child` / `#clear_children`: the removed subtree's layers retire (their surfaces are released, they
  leave the registry) and its widgets release their pull nodes; added back, the layers rejoin and paint afresh.
- `TestRenderer#resize` releases the window buffer it replaces.
- A closed overlay (`Window#remove_overlay`: a ComboBox / MultiComboBox collapse, a Menu's dropdown) and an orphaned
  one (`cleanup_orphaned_overlays`) release their layers at once (they used to wait for the next rebuild's cleanup);
  a root `App#install_root` replaces leaves the tree the same way; `WindowPanel#title_bar_leading=` and ComboBoxPopup's
  item / header rebuild go through `remove_child` / `clear_children`. One path: `Widget#leave_tree`.
- ONE LIST: a widget is in at most one parent's `children`, once - its parent's. `add_child` of a widget another
  parent lists MOVES it: that parent drops it (and lays out again); no `remove_child` is needed, and its layers,
  surfaces and state stay (it is still in a tree) - not the same as remove-then-add, which retires its layers and
  rejoins them. Re-adding a child the parent already lists moves it to the end (it used to be listed twice). The same
  kept instance placed twice in one build: the last place wins. Adding a widget to itself or to one of its
  descendants raises ArgumentError naming both (it used to recurse until the stack overflowed).
- The breaking pattern: iterating `parent.children` while adding them elsewhere skips every other child now -
  iterate a copy (`parent.children.dup.each { ... }`). `children` is read-only by contract: add_child, remove_child and
  clear_children change it (a direct write breaks the one-list rule; a checked build's subtree walks raise on it).
- `Window#add_overlay` of a widget another parent lists takes it from that list. `Window#remove_overlay` of an overlay
  another parent has taken leaves it alive there.
- `Widget#parent=` is protected: code outside the widget classes cannot write a link; the link changes through
  `add_child` / `remove_child`. (Protection spans the whole Widget hierarchy, so a widget class could still write
  another widget's link - don't: crymble-ui's lint flags it in its own and core's code.) Code that wrote
  `w.parent = x` writes `x.add_child(w)`.
- `ScrollView#set_content(w)` refuses what add_child refuses (a dead widget, the scroll view itself, an ancestor of
  it - ArgumentError, before anything changes); w is taken from wherever it was listed, and every other child of the
  scroll view
  leaves (a replaced content is retired; it used to stay listed and painted). The content is the scroll view's one
  child (`ScrollView#content_widget`): a plain `sv.add_child(x)` on an empty scroll view makes x the content. The
  DSL's `scroll_view` builds its block into a stack, never into the scroll view; `direction: Both` keeps its first
  child only - the others leave (they used to stay listed, never laid out).
- Every subtree walk that acts on what a subtree holds (`dispose_subtree`, `release_subtree`, `each_layer_in_subtree`)
  walks the children whose link names the walker (`Widget#each_own_child`; with one list, all of them). A widget an
  app's `build` keeps across builds (a memoized ScrollView) keeps its layers and its children through `build_tree` and
  `rebuild`.
- Unsupported until containers react to a child that leaves them: a child moved away (by `add_child` elsewhere, as
  by `remove_child` before) from a SplitView (its bar stays; a drag on it does nothing), a Tabs (its header stays), a
  RecursiveGrid (its grid still places it), a VirtualMatrix's active cell (a checked build raises), a Window's overlay
  (an overlay `add_child`ed elsewhere is still composited by the window until removed) or a closed Menu's items.
- A VirtualMatrix whose adapter keeps its cell widgets (cell_paint may return the same instance): a matrix leaving for
  good - a rebuild left it out or replaced it, its popup closed, its root was replaced - releases its active cells
  (layers retired, pull nodes released, an open edit committed once); the next matrix gets them back whole. They used
  to come back dead, their children cut. An edit in progress in a matrix whose popup closes or whose root is replaced
  is committed at the close (it used to be committed later, at the next focus change or rebuild).
- Code that keeps a VirtualMatrix (or its cells) across a rebuild reads a matrix with no cells: look it up again after
  the rebuild (the old one kept its cells only by accident).
- A widget moved into a parent outside any tree keeps its layers (and surfaces) until it is attached again or the next
  rebuild's sweep: an app that never rebuilds keeps them until it attaches it.
- `add_child` brings back the layers of whatever it adds that left a tree before - a removed widget or any widget
  inside one (each layer's own registry state decides; there is no flag on the removed widget).
- A disposed widget is dead (`Widget#dead?`): a widget a build (`rebuild`, `build_tree`) left out, a closed overlay's
  subtree. `add_child` of a dead widget raises ArgumentError, naming it: build a new instance, or keep it in every
  build. A Menu takes its items back from a dropdown before closing it, so they come back whole on the next open.
- `Layer.cleanup_orphaned_layers(root)` releases an owned layer whose owner is in no tree a live App holds (every App
  made is known by weak reference): never another App's tree (it released those too), always a build's that raised
  after making its Window. It does not run while any App is inside its `build()` (a tree being made is no App's yet).
- A ComboBox / MultiComboBox popup leaves on collapse from the window it is mounted in; one never mounted (no window
  over the box) is released all the same.
- The spec hooks count two more classes, each failing the run on any: `[layers] retired in a live tree: N` (a layer
  out of the registry whose owner is in a tree an App holds) and, in an example that made an App, `[layers]
  registered in no held tree: N` (a registered owned layer whose owner is in none).

A spec that makes a render surface and keeps it as its own instrument makes it with `TestRenderBackend.fixture(w, h)`:
the running example holds it and releases it when it ends (the surface census, `src/rendering/surface_census.cr`,
asks every other live surface to be held by a live layer, a renderer, or released).

---

## An Image in a stack's free direction is square; a LayerBox without a size wraps its content

On an axis a container leaves unbounded (a VStack's height, an HStack's width), an `Image` given only one
dimension, or none, measured INFINITY: the stack's cursor broke and the next sibling landed on the image. Now the
free axis takes the other axis's resolved size, so `image(width: 200)` in a column is 200x200 (100x100 in a
100-wide one); give both dimensions to set a ratio. An Image with no size declares a floor of 0. A `LayerBox`
without a width or height fills a bounded axis as before and, on an unbounded one, takes its content's extent (the
widest child, the sum of their heights) - 0 when empty. Explicit sizes are unchanged.

---

## A widget with bind: always uses the cell of the current build

A ComboBox rebound by a rebuild to another `Source` (a detail view following the selected row) used to keep the OLD
cell whenever the new cell held the value the old one had at the previous build, so a pick was written into the
previous row. A reconciled field that
holds a caller's cell is now never carried. What an app may notice: a combo whose app stops passing `bind:` starts from
its build value (`selected:`), instead of showing and writing the cell it no longer passes.

---

## A rebuild gives each old widget's state to at most one new widget; ids are identity

Reconcile used to match an id-less new widget with whatever old sibling sat at its index, even one with an id another
new sibling claimed - two new widgets then shared one Source (two scroll views scrolled together), one Layer (the
frame raised `CompositeOrderError`), one open popup or the keyboard. The rule now (docs/ARCHITECTURE.md, "The Rebuild
Cycle"): ids match ids, in order; id-less widgets match the id-less old ones in their order among themselves; a
widget the app keeps across builds stays itself; the root follows the same rule. What an app may notice:

- A widget whose id the app drops (or adds) between builds starts fresh; it used to keep its state by position.
- A root window that gains or loses an id starts fresh below it.
- Siblings with ids that come, go or move no longer reset the id-less widgets beside them.
- Duplicate sibling ids are matched in order (the first used to take the last one's state) and reported once per
  parent and id; `Widget.duplicate_id_warnings` counts the reports.
- A widget kept across builds is no longer reconciled with itself (its `copy_state_from(self)` no longer runs: an
  open Menu keeps its popup, a TextInput's cursor timer is not restarted).

---

## Layout bounds lie on a 1/256 px grid; a value the grid cannot hold is skipped and reported

The library's own layout sums (VStack, HStack, FlowLayout, DecoratedContainer, ScrollView's overflow,
ComboBoxPopup) now run on a fixed-point grid of 1/256 px, so measure and layout agree and flex parts tile
their parent exactly. The public types are unchanged - bounds are still `Float64` - but their VALUES are
quantised. See RENDERING_LAWS.md "The layout grid". What an app or its specs may notice:

- **Bounds are quantised.** Anything set through `Widget#layout` is rounded half-up onto the grid: a widget
  laid out at 20.3 reads 20.30078125. A spec that asserts an exact off-grid float compares within half a unit:
  `bounds.x.should be_close(20.3, 1.0 / 512)` - or asserts what the layout guarantees instead (a child
  fills its parent, siblings tile).
- **A float measurement compared with laid-out bounds compares on the grid** (R1). A content width your
  widget computed in float can be up to 1/512 px wider than the box it was laid out in, which is not a cut:

  ```crystal
  # before: a "clipped" marker on about half the boxes sized to exactly their text
  clipped = text_width > bounds.width
  # after
  clipped = CrymbleUI::Layout.on_grid(text_width) > CrymbleUI::Layout.on_grid(bounds.width)
  ```
- **A value the grid cannot hold makes the widget disappear, reported once.** NaN, an INFINITY extent (an
  widget whose measure answers `Float64::INFINITY`), or `Float64::MAX` used as "unbounded" is not raised mid-layout: a child's extent
  counts as zero for its parent (its siblings are laid out and painted), and a widget whose own constraint,
  padding or spacing cannot be converted is laid out at zero size. Either is skipped and reported once with its
  path and the remedy - "use Float64::INFINITY for unbounded; derive child constraints with {x, 0.0}.max" -
  through the unpaintable channel (GRACEFUL_DEGRADATION.md; a spec that means it wraps the act in
  `TestRenderer.expect_unpaintable`). Unbounded is `Float64::INFINITY` only (R3); a resize floor is
  `{x, min}.max`, not `.clamp(min, Float64::MAX)`.
- **WindowPanel quantises what it is given.** Its constructor and its public `x=` / `y=` / `width=` /
  `height=` put the value on the grid before anything else (and so does every drag, resize, maximize and
  restore): a panel set to `x = 20.3` reads 20.30078125. Exact `panel.x == saved` comparisons, or persisting and
  restoring geometry, no longer round-trip an off-grid value; a rounded value is stable on a second pass.
- **A bounds writer of your own, outside layout,** should write `CrymbleUI::Layout.on_grid(v)` (R2). One that
  does not still works, but is outside the law: the next layout of its content snaps what it wrote, which
  costs a re-render.
- **Stated layout changes,** each within 1/512 px or a former disagreement: HStack centres a child on the
  cross axis by floor onto the grid; FlowLayout lays its children out with the constraints it measured them
  with (including the height cap, where it used to pass INFINITY), and a zero-width leading child starts a
  row like any other; a ScrollView paints a scrollbar when the ROUNDED content exceeds the ROUNDED viewport
  (an exact fit that differs by float noise no longer scrolls; one grid unit of real overflow still does).
- **`Expanded.new(flex: -1)` raises `ArgumentError`** at construction. Zero is still a valid weight (no share).

---

## A panel the user never moved keeps its bottom inside the window; `user_moved` is `user_moved_x` (1.8.0)

A WindowPanel's y is now fitted like its x: unless the user moved it vertically, it is the app's ask (the
build's `y:`, or the last `y=` / `move_to` from code), shifted up so the bottom stays inside the panel area,
the top winning for a panel taller than the window (the height itself is not capped). See ARCHITECTURE.md
"A panel lies inside its window". What an app or its specs may notice:

- A panel asked low in a short window opens higher than its `y:`; it lifts when the window loses height or
  its content grows past the bottom, and returns to its `y:` when there is room. A bottom-edge resize past
  the window makes it hop up on release.
- Panels asked at different `y:` can share one y in a short window (their x is fitted too): an app that
  cascades panels may want to step only as far as the window allows.
- `WindowPanel#user_moved` is renamed `user_moved_x`, beside the new `user_moved_y` (set by a drag that
  changed y, or a top handle). A spec that set `user_moved = true` for a "dragged" premise sets the flag of
  the axis it means.
- `y=` from code is an ask (as `x=` is): writing back the current value changes nothing.

---

## The panel in front holds the keyboard, and Tab stays inside it (1.8.0)

Keyboard focus follows the front WindowPanel: whatever raises a panel - a press in it or on its title bar,
Ctrl+Tab, a panel the app opens or reopens, the panel open at launch - hands it the keyboard (its last widget,
else `home_focus`, else its first Tab stop). See LAYER_RENDERING_ARCHITECTURE.md "Keyboard and panels". What
an app or its specs may notice:

- Tab, Shift+Tab and the arrows no longer leave a WindowPanel, nor enter one from the window body. Inside a panel
  a grid keeps Tab for its cursor; Ctrl+Tab is the way out of the panel (not to the panel's other widgets).
- F6 / Shift+F6 walk the panel's parts - its Tab stops, whatever holds the keyboard: the way out of a grid. Taken
  before the widget, as Ctrl+Tab; an app's own F6 without a modifier no longer reaches it (Ctrl+F6, Alt+F6 do).
- Any raise moves the keyboard, and a press anywhere in a panel moves it there. Code that raised a panel and
  expected the keyboard to stay behind focuses after the raise. A build-time focus into a panel behind raises
  that panel - unless a panel opened in the same rebuild: the opening entry wins, over a build-time focus on a body
  widget or into a panel behind, and so does the launch.
- `Button#focus_on_click = false` keeps the keyboard where it is only within the button's own panel: a press in a
  panel behind still raises it, and the raised panel takes the keyboard.
- The panel open at launch holds the keyboard after the first frame. A spec that asserted "nothing focused" -
  or a button's untinted pixels - clears it first (`Widget.focus_manager.clear_focus`).
- Every panel shortcut follows the keyboard's panel: a widget of the window body no longer triggers the front
  panel's Enter / Escape / other shortcuts. When nobody holds the keyboard they go to the front panel, as before.
  A list open in a dialog takes Escape (it closes the list, not the dialog).
- Enter and Space press a focused Button, Checkbox, tab or section header first (`Widget#takes_activation_keys?`),
  before the panel's Enter shortcut.
- Disabled widgets, the widgets under a collapsed TreeNode and the inactive pages of Tabs are no Tab stops
  (`Widget#shows?`).
- `window_panel(home_focus: "id")` names where the keyboard lands in a panel with no memory of one.
- Ctrl+Tab with one open panel enters it; Ctrl+Shift+Tab is the true reverse of Ctrl+Tab (it no longer flips the
  top two). Ctrl+Tab closes open popups and menus first.
- A WindowPanel without an id is no longer raised at every rebuild; a reopened panel (`open`, `toggle`, a build
  flipping `closed:`) is raised and takes the keyboard.
- `Widget#on_focus` no longer scrolls the widget into view - `FocusManager#focus(widget, reveal = true)` does
  (`Widget#scroll_into_view`, public, was the private `request_scroll_into_view`). An override of `on_focus` that
  relied on `super` for the scroll needs nothing; one that called `request_scroll_into_view` calls
  `scroll_into_view`.
- `FocusManager#reconcile_focus` returns a Bool; `FocusManager#cycle_panel` raises a single open panel instead of
  returning nil.
- The test Driver's acts focus a widget that takes focus on a click before raising its panel, as a press does;
  `focus_cell` / `cell_text` raise the grid's panel. New: `press_title(panel_id)`, `close_panel(panel_id)`.

---

## A render scale (`fitted { }`): primitives scale, and `Layer#size` is the scaled extent

`fitted { }` draws its subtree at a factor, through the existing renderer. Two consequences for code outside the
library:

- `DrawPrimitive#scaled(f : Float64) : DrawPrimitive?` is ABSTRACT. A primitive struct defined outside crymbleui
  must implement it: every position and extent multiplied by `f` (about the widget's origin), nil when nothing is
  left to draw. The library's own copy themselves and set the scaled fields:

  ```crystal
  def scaled(f : Float64) : DrawPrimitive?
    copy = self
    copy.bounds = DrawPrimitive.scale_rect(@bounds, f)
    copy
  end
  ```

- `Layer#size` is the layer's extent in buffer and window pixels: `content_rect.size * render_scale`. It equals
  `content_rect.size` for every layer but a fitted's. Code that wants the layer's pixel extent reads `size`;
  `content_rect.size` is the content-space size (unscaled). `Layer#bounds` is `(content_rect.position -
  owner.enclosing_scroll, size)`.
- A full-area background is `fill_background(bounds, color)` (it marks the fill `covers`, so a scaled widget's
  background fills its device span exactly); a hand-written `fill_rect(Rect.new(0, 0, bounds.width,
  bounds.height), ...)` still works, but can leave an edge column below a fitted.
- `Widget#enclosing_scroll` asserts it is never asked inside a fitted: cross with `to_window` / `to_content` /
  `viewport_bounds`, which scale.

---

## One input model for a grid: the non-interactive mode, `SimpleMatrix` and the DSL `matrix` are gone

A grid had two input models: the default, where the grid takes every press and forwards it to the cell under its
cursor (proxy focus), and `interactive_cells = false`, where a click went straight to the widget under the point.
The second doubled every input rule a grid has (hit testing, the wheel, a press on a cell that leaves, focus inside
a cell) for one use - small static tables. It is removed, with the sugar built on it.

- `VirtualMatrix#interactive_cells` is gone. Every grid takes the press: a cell's widget hears a click through the
  grid's release (`trigger_click` forwarded to the cursor cell), a ComboBox cell opens on a double-click, keys go
  to the cursor cell. A cell widget is never hit, hovered, a drop target or focused on its own.
- The DSL `matrix(...) { |m| m.header ...; m.row { |r| r << ... } }`, `SimpleMatrixAdapter` and
  `SimpleMatrixBuilder` are gone. The sugar gave: any widget per cell, header rows that stay sticky, a size to
  content capped by `max_height`, no rulers, direct clicks. Replace it with one of:
  - `recursive_grid { [[a, b], [c, d]] }` - any widget per cell, direct clicks, sizes to content; no sticky
    header, no virtualization, no height cap (wrap it in `scroll_view(max_height: ...)` to scroll);
  - a `VirtualMatrix` with your own adapter, `shrink_to_content = true`, `show_rulers = false` and
    `max_height = ...` - sticky headers, virtualization and a height cap; the grid's input model (a cursor, a
    click through the grid, a ComboBox opened by a double-click). A sketch, for `rows : Array(Array(String))`
    with one header row:

    ```crystal
    class TableAdapter
      include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

      def initialize(@rows : Array(Array(String)))
      end

      # Row 0 last: the sticky tail of a scroll order reads DESCENDING (see MatrixAdapter#get_scrollorder)
      def get_scrollorder : {Array(Int32), Array(Int32)}
        {(1...@rows.size).to_a + [0], (0...@rows[0].size).to_a}
      end

      def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
        CrymbleUI::Text.new(@rows[row][col])
      end
    end

    grid = CrymbleUI::VirtualMatrix.new(adapter: TableAdapter.new(rows), id: "summary")
    grid.shrink_to_content = true
    grid.show_rulers = false
    grid.max_height = 200.0
    ```
- `Testing::Driver#click` and the keyboard acts (`type`, `press(on:)`) refuse a widget inside a grid, naming the
  cell act to use (`click_cell`, `focus_cell`); the grid itself is clicked and focused as before. `select_file` /
  `open_file` press the DirBrowser row through the grid, as the mouse does.

---

## A grid cell that owns a layer lives like any widget; a stuck scroller passes the wheel on

A grid cell holding a layer owner (a ScrollView, a LayerBox, a nested grid) was not composited until some later
layout re-collected the frame's layers, and kept its layers registered (and their GPU surfaces) after it left. A
scroll view that could not move the way the wheel went swallowed the event.

- **`on_mouse_wheel(delta, point, shift) : Vec2`** returns the part of `delta` the widget did NOT take, in the input
  frame (unswapped, whatever `shift` did); `App#handle_mouse_wheel` hands it to the next ancestor that handles the
  wheel, until nothing is left. A custom widget implementing it must return `delta` when it did nothing and
  `Vec2.zero` when it took everything. ScrollView and VirtualMatrix take an axis they moved on (a partial move
  takes it whole) and hand on an axis they cannot move on; there is no latching.
- `ScrollView#hands_wheel_on?` (set by a VirtualMatrix on its chrome view): the wheel over a grid's scrollbar does
  what it does over the grid.
- A cell leaving a grid is DETACHED, never destroyed - an adapter may hand the same widget back (one that keeps
  its cell widgets does). Its layers are retired (`Layer#retire`: surface disposed, out of the registry,
  widgets kept) and re-registered when it returns (`Layer#register`); its widgets let go of what they hold -
  their pull node (the subscription to the global zoom/theme Sources) (`Widget#release_own`, `#release_subtree`;
  `dispose_subtree` uses the former). A widget holds no surface since the one render path.
- `Widget#each_layer_in_subtree` - every layer a subtree owns (was LayerRenderer's private `add_subtree_layers`).
- `Layer.reorder!` / `Layer.order_version` also announce a change of the composite SET: a container attaching or
  detaching a layer owner without a layout (a grid's cells). The renderer re-collects at a frame's start and after
  any owner's flush that moved it (`LayerRenderer.frame_in_loop_recollect_count`).
- A layer owner is painted only in the layers it owns - never into a layer it merely stands on (a grid cell that is
  a ScrollView no longer has its scrollbars painted into the grid's buffer as well).

---

## A sticky cell is where it is painted; one placement rule for a grid

`VirtualMatrix#paint_shift_for` shifted sticky cells by the scroll on their scrolling axis - but the matrix moves
them itself (their bounds hold the scroll), so a header's `viewport_bounds`, dropdown, delivered click and drag
ghost sat a scroll away; the drag decal, the change glow and the cursor marks each re-derived cell positions from
float sizes and a float scroll.

- `paint_shift_for` shifts content cells only; sticky cells, rulers and anything else by nothing. Anything that
  compensated for the double shift (added the scroll back for a header) must stop.
- New: `VirtualMatrix#painted_rect(region, pitch = true)` / `#painted_rects` - what of a region of the grid is
  painted, in the matrix's space (the visible part; nil when none) - the way to place anything on cells;
  `#painted_col` / `#painted_row` (a line), `#placed_col_start` / `#placed_row_start` (laid out),
  `#painted_scroll` (the whole scroll the grid paints with), `#placed_col_sizes` / `#placed_row_sizes`,
  `VirtualMatrix::Region`; `ScrollView#sticky_regions` (the band geometry, clamped); `Rect#union`.
- `sticky_col_width_pixels` / `sticky_row_height_pixels` are sums of the placed (whole) sizes, and the ruler
  widths are whole - a fractional width no longer puts the band edge a fraction off its cells.
- `cell_screen_position` asks the placed cells (a test helper): it raises for a cell nothing of which is painted.
- `drag_ghost_bounds` answers the drag box's painted part; nothing painted is an EMPTY rect (never nil - nil
  meant "use the whole matrix"), and DragManager shows no ghost for an empty rect. A grid replaced mid-press, not
  yet laid out, answers with the box's lines.
- The Driver aims a cell act at the centre of what of the cell's own lines is painted (a merged cell: its top-left
  part); a target with nothing painted is refused as not on screen.
- The change glow draws once per cell BOX (a merged cell once, at the strongest alpha of its cells).

---

## A layer is painted in its owner's content space, composited where drawn, clipped by its scrollers

`compute_bounds_for_layer` used to answer in WINDOW space (`viewport_bounds`), and the renderer painted a layer's
widgets relative to that - so a layer owner inside scrolled content (a ScrollView in a ScrollView, a grid in a
ScrollView) repainted its content shifted by the ancestor's scroll, and nothing clipped a nested layer to its
scrollers (it composited over what lay above them).

- **`compute_bounds_for_layer` answers in CONTENT space** - where the widget is laid out (`absolute_bounds`).
  The Layer keeps it as `Layer#content_rect` (the render origin) and derives `Layer#bounds = content_rect -
  owner.enclosing_scroll` (window space, where it composites). An override still returning `viewport_bounds` shows
  itself as content drawn a scroll away after the first repaint inside a scrolled view - correct until something
  scrolls. `spec/rendering/layer_content_space_lint_spec.cr` catches the direct spelling only (it reads source
  text): a helper that returns `viewport_bounds` is not seen. A WindowPanel's rect is window space and must not
  sit under a scroller (`LayerSpaceError` under `-Dverify_bounds`).
- Render-side code reads `layer.content_rect`, composite-side `layer.bounds`, size-only `layer.size`.
- **The composite clip is declared per child**: override `Widget#clip_for(child)` (window space, nil for no
  limit) where a widget clips what it holds; the default clips to the owner's primary layer. `ancestor_clip`
  intersects the chain. `WindowPanel#descendant_layer_clip_bounds` is gone (its interior is its `clip_for`), as
  are `LayerRenderer#find_descendant_clip_bounds` and `SFMLRenderer#composite_viewport_cache_layer`;
  `composite_layer_to_window(layer, clip)` takes the clip, and every composite goes through
  `LayerRenderer#composite_region`.
- `Widget#enclosing_scroll` is public; it, `viewport_bounds` and `ancestor_clip` stop shifting/clipping after an
  overlay (a popup places itself in window space). A tree popup with a target is clamped into where its parent is
  DRAWN and stays where it opened until a re-layout; one without a target is placed at its layout position as
  painted.
- A LayerBox is placed where it is laid out (`absolute_bounds`), not at its parent-relative bounds.
- `Widget.absolute_bounds_count` now counts parent-chain STEPS in every geometry walk (`viewport_bounds`,
  `enclosing_scroll` and `ancestor_clip` too), so walks compare by cost; budgets written against the old count
  read higher numbers.

---

## One composite order: a layer composites within the layer it is painted into

Layers used to composite by (the nearest panel's z, then a flat layer z), with every layer owner adding its offsets
to its parent's z - so a scroll view nested in a grid cell sorted its scrollbar over the grid's sticky header, and
bring_to_front re-based every nested z. Now `Layer.composite_order(root)` is the one order (the renderer, a frame
capture, `Window#collect_all_layers`, `RenderDebug.dump`, and - backwards - hit testing): a layer composites
directly above the layer it is painted into (`Widget#painting_layer`), below that layer's later siblings.

- `z_index` of a nested layer is LOCAL: it orders its owner's own layers only. `parent_layer_z_index`,
  `ScrollView#update_layer_z_indices` and the base-z parameters are gone; ScrollView and VirtualMatrix use local
  constants (VirtualMatrix: CONTENT_LAYER_Z 1, CURSOR_OVERLAY_Z 2, DRAG_OVERLAY_Z 3).
- `LayerOwner#on_ancestor_z_index_changed(base_z)` / `Widget#notify_layer_owners_z_index_changed(z)` became
  `on_ancestor_raised` / `notify_layer_owners_raised`: a raised panel's layer owners repaint; order is not theirs.
- New: `Widget#ranks_children?` / `#composite_rank(owner)` (a container ranks what is painted into its layers -
  VirtualMatrix its chrome over its cells, Window its own menubar and statusbar over every panel),
  `Widget#painting_layer`, `Widget#children_in_hit_order` (use it in any hit_test that walks children),
  `#composites_as_overlay?` (Popup), `Layer.order_version` / `Layer.reorder!`, `Layer.strict_nesting` /
  `Layer.orphaned_nestings`, `CompositeOrderError`. `RenderDefect` is the common base of the errors both frame
  loops let out of recovery.
- Behaviour: the window's menubar and statusbar composite (and take clicks) over every panel; a panel drag stops
  at the panel area, between the bars; a LayerBox composites within the layer it sits in, by its z; plain window
  content always under panels (even a z-0 one); `Window#collect_all_layers` returns composite order, not z order;
  `Popup#compositing_z_index` returns its z (overlay status is `composites_as_overlay?`);
  `Window#sorted_children` / `Widget#sorted_children` are removed.

---

## The drop highlight shows only what is visible of its target, in the target's place in the stack

The highlight layer used to cover the target's whole `viewport_bounds` at z 1000 - over a scroll view's
edge, a panel in front, a grid's sticky band. Now its bounds are the target's new `Widget#visible_bounds`
(nil when nothing shows: then there is no highlight), and the renderer composites it directly after the last
layer that paints the target (`Layer#composite_anchor`).

- `DragManager::HIGHLIGHT_Z_INDEX` is removed.
- `highlight_layer.bounds` is the VISIBLE part of the target; code reading it as the full `viewport_bounds`
  changes. A hidden highlight has no `composite_anchor` (its bounds used to be moved to -1000).
- The drag's ghost and highlight layers are released when the drag ends (`highlight_layer` / `ghost_layer`
  are nil again); `Layer.cleanup_orphaned_layers` judges owned layers only - an ownerless layer is its
  creator's to release, with the new `Layer#release(root)`.
- `DropTarget#highlight_color`'s default is the theme's `drag_highlight` (was a fixed light blue).
- `Rect#intersection` is new public API. (`Widget#containing_layer`, new here, was removed again with the
  per-widget texture path: see the top of this guide.)

---

## Panel shortcuts are keyed by the panel, not its path; a drag follows the tree under a still pointer

`ShortcutManager#register(shortcut, ShortcutContext::Panel, panel)` and `#trigger(shortcut, panel)` take the
panel widget itself (were its `path_id`): two panels with the same path - no id, the same title - no longer
share one set of shortcuts (either one's key ran the last-registered handler). `trigger` needs the LIVE panel
(found after the last rebuild). `ShortcutManager#clear_panel` is removed (it had no callers).

```crystal
# before
Widget.shortcut_manager.trigger("Escape", panel.path_id)
# after
Widget.shortcut_manager.trigger("Escape", panel)
```

During a drag, the drop target, its highlight and a grid's target cell now follow what is under the pointer
when the tree moves under it (a wheel scroll, a re-layout) - re-resolved once a frame and at the release, so
the drop lands where the highlight shows. `DropTarget#on_drag_over` is therefore also called once a frame
while the pointer is still: keep it cheap and idempotent.

---

## A grid refuses another grid's cell; `CellDragData` names its source grid

A cell dragged onto a DIFFERENT grid used to be applied there as that grid's own move - the source's
coordinates on the target's data. Now a grid takes only its own cells: an untagged grid its own (by its path,
id else index and class per ancestor - stable across a rebuild), tagged grids those with the same
`drag_owner_key`. Another owner's cell goes to `cross_drop_handler` if one is set, else it is refused (no
highlight, no drop); an untagged cell from another grid is refused everywhere - it has no owner to route to.

`CellDragData.new(row, col, display, source_path:, owner_key: nil)` - `source_path` is new and required
(named); `owner_key` keeps its meaning and becomes a named argument. Update direct constructions:

```crystal
# before
CrymbleUI::CellDragData.new(0, 0, "R0C0", owner_key: "shape-B")
# after
CrymbleUI::CellDragData.new(0, 0, "R0C0", source_path: "...", owner_key: "shape-B")
```

---

## `VirtualMatrix#drag_source_was_preexisting` is removed

A drag source set from outside (`drag_source_cell=`, e.g. a cut highlight) is now kept by the grid itself: a
press remembers it, and whatever of that press does not end in a drop puts it back - a click on another cell, on
an empty cell, a drag dropped nowhere. Stop setting the flag; setting `drag_source_cell` is enough. After a DROP
the source is cleared (rows may have moved); re-arm it from `on_cell_drop_handler` if it should outlive the move.

A cell drag also survives a rebuild between the press and the drag threshold: the payload is the gesture's,
taken from the pressed instance, and the rebuilt grid takes the drag over. For a `Draggable` of your own this
means `get_drag_data` may be asked while the press is pending (a rebuild), not only when the drag starts, and
`on_drag_start` may reach the instance a rebuild put in place of the one pressed - which is then the one that
hears `on_drag_end`. `DragManager#cancel_drag` now calls `on_drag_end` only for a drag that started. A host that sets
`drag_source_cell` while the button is held (a cut during the press) now sees it cleared after that drag DROPS,
as after any drop - before, it stayed marked on a row the move had shifted.
`App#rebuild` hands the drag, and the pressed widget, to the widgets reconcile paired them with
(`DragManager#rebind`, which takes that resolver as a block; was `DragState#update_widget_references` with a
path search) - two id-less siblings no longer share a re-find. A drag whose source a rebuild removes ends
(no `on_drag_end`); a target a rebuild replaces hears `on_drag_enter` and is hovered.

---

## `TestRenderer#render_layer_count` and `#compositor_skip_count` are removed

Neither was ever incremented - both read 0 whatever happened - so an assert on them could not fail.
Count rendered layers with `LayerRenderer.frame_layer_count`.

`TestRenderer#settle_rendering` now stops where the live loop would idle (a pending rebuild, the input barrier,
or a moved frame aggregate) instead of always rendering `max_frames` frames. A spec that relied on the extra
frames was relying on idle composites.

---

## `SFMLPaintContext` and `LibGL` are removed; a window-direct draw refuses clips

`CrymbleUI::SFMLPaintContext`, `SFMLRenderer#paint_context` and the top-level `lib LibGL` (with its
`@[Link("GL")]`) are gone: the paint context was constructed but never drew, and it was the last raw
GL scissor path. SFML links GL itself.

`App#overlay_primitives` and `Renderer#render_primitives` draw straight to the window, which has no
clip stack. A `PushClip`/`PopClip` there used to be IGNORED - its ink drew outside the clip. It now
raises `WindowDirectClipError`, before anything of the list is drawn, and frame recovery does not
swallow it. Draw clipped content in a widget instead (`PrimitiveBuilder#clipped`).

---

## `Testing::WidgetTester` is removed - use `Testing::Driver`

```crystal
# before
tester = CrymbleUI::Testing::WidgetTester.new
tester.pump(app)
tester.tap("save")
tester.text("status")

# after
require "crymble-ui/testing/driver"
ui = CrymbleUI::Testing::Driver.new(app)
ui.click "save"
ui.text("status")
```

WidgetTester built and laid out the tree but never rendered a frame, so anything a frame does - a
requested rebuild, a flush, an overlay's layout - happened only as far as it reimplemented it. The
Driver renders headlessly (TestRenderer) and runs what real input runs around a handler; see
`docs/TESTING.md`. `find_by_path`, `find_all`, `root` and `window_size` have no Driver counterpart:
a use-case spec names widgets by id, and reaches the app through `ui.app` when it must.

---

## `Clipboard#string` / `#string=` are now `#text` / `#text=`, and the getter is nilable

```crystal
# before
Widget.clipboard.string = tsv          # String
text = Widget.clipboard.string         # String — "" also meant "nothing on the clipboard"

# after
Widget.clipboard.text = tsv            # String
if text = Widget.clipboard.text        # String? — nil means NOTHING is on the clipboard
  # ...
end
```

**Why rename rather than just make the getter nilable.** Keeping the name would give only a partial
compile guard: reads like `clipboard.string.empty?` stop compiling, but `clipboard.string = x` keeps
working silently — the worst outcome for a published shard. The rename forces every call site to be
visited exactly once.

**There is deliberately no provenance.** The clipboard carries text and nothing else — no "who wrote
this" tag. A component that copies structured data (a spreadsheet-style grid, say) puts text on the
clipboard like anything else, and pasting it into a text field yields that text. That is the user's
own doing, and the library does not police it.

**What `nil` means, and what it does not mean yet.** The type now admits absence: `nil` is "there is
nothing on the clipboard", a different state from an empty string having been copied. **The SFML
backend cannot produce `nil` today** — `sfClipboard_getString` returns an empty string for no-owner,
for a timed-out conversion, and for a genuinely empty clipboard alike, so those three are one value at
that layer. Until the X11 selection reader lands, `nil` is reachable only from
`Testing::TestClipboard`. Treat the distinction as something you may write against, not yet as a
capability the SFML path delivers.

**Paste behaviour also changed** (`TextInput`). A pasted payload is now flattened for a single-line
field: the `\r\n` pair collapses to `\n`, leading/trailing line breaks are trimmed, then `\n`, `\r` and
**tab** each become a single space, then anything the typing path refuses (`< 32`, and 127) is removed.
Content is kept — nothing is truncated. Tab becomes a space rather than being dropped because it is the
TSV field separator; dropping it would silently weld `"Mueller\t30"` into `"Mueller30"`. The trim is
why copying one spreadsheet cell (`"value\r\n"`) pastes as `"value"`, and why copying an *empty* cell
(`"\r\n"`) pastes nothing at all rather than replacing your selection with a space. Spaces you actually
copied are never trimmed. A consumer that knows its payload's format can read it first through
`TextInput#paste_transform` (additive, off by default; nil from it means "not my format"); the
flattening applies to what it returns.

**`TextInput` gained a `multiline:` flag** (constructor and all three `text_input*` DSL helpers),
default `false`, which changes two things and only two: Alt+Enter / Ctrl+Enter insert a hard line
break, and a pasted break SURVIVES instead of becoming a space (tab still becomes a space on both
paths — it is the TSV field separator — and only a TERMINATING break is trimmed, so a leading blank
line is kept as content). DISPLAY is not gated by it: any `TextInput` handed a value containing `\n`
now measures, centres, carets and marks it honestly, because a consumer can set one through `value=`
or an adopted `bind:` Source and a widget that renders what it cannot describe is worse than either.
Consequently `measure_text` reports a taller box for a multi-line string (see ARCHITECTURE.md), so a
`Text` or `Button` label containing a break now lays out at its true height rather than overflowing
a one-line box.

**Non-ASCII now round-trips correctly — this was previously broken in both directions.** The wrapper
bound only the ANSI CSFML entry points, which convert through the `"C"` locale and delete every
non-ASCII codepoint: copying `Müller` put `Mller` on the OS clipboard, and reading it back yielded
`Mller`. `SF::Clipboard` now uses the UTF-32 entry points and validates foreign codepoints as it
decodes, so a value outside Unicode's range or a lone surrogate becomes U+FFFD instead of raising —
another application's bytes must not be able to crash the process.

Verified across a real process boundary in both directions (`tools/clipboard-roundtrip-probe.cr`),
since `Testing::TestClipboard` stores a Crystal `String` verbatim and therefore cannot fail on this bug.

### A parked `TextInput` no longer consumes ANY clipboard key

`TextInput` now touches the clipboard **only while it is actually editing text**. While PARKED in
`QuickEntry` (focus armed `pending_replace`, nothing typed yet) the widget is a grid cell, not a text
field, so **every** clipboard key is declined and bubbles to the owner: `Ctrl+C`/`Ctrl+Insert`,
`Ctrl+X`/`Shift+Delete`, `Ctrl+V`/`Shift+Insert`. Once typing starts, or in `FullEdit`, they act on the
text as before. `Backspace` and `Ctrl+A` are not clipboard ops and are unaffected.

Previously only the keys that had a "competing cell-op" were declined — which gated a generic widget on
which shortcuts one consumer happened to register. The consequence was that `Ctrl+C` and `Shift+Insert`
were swallowed before an application that grew a grid-level copy/paste could ever see them.

**What to check in your app:** any clipboard key you want to act on at cell/grid level now reaches your
shortcut handler while a cell is parked — register it. Conversely, `Shift+Insert` into a parked cell
used to paste text into the cell editor and now does nothing unless you bind it.

**Two test-harness changes** that affect consumer suites:

- `Testing::TestClipboard` now starts at `nil` where it used to start at `""`. A spec asserting
  `clipboard.text == ""` on a fresh instance must become `.nil?`.
- `Testing::TestRenderer` now installs a `TestClipboard` **if and only if** none is installed. Copy and
  paste paths previously raised `"Clipboard not initialized"` in a suite that installed none; they now
  work. If your suite installs its own, it is left untouched.

---

## Reactive fields are now `Source`-backed (auto-capture)

`render_property` fields (and `VirtualMatrix#scroll_offset`) are no longer plain ivars — each is a
`::CrymbleUI::Source(T)`. The getter auto-captures the read (so `to_primitives` declares its dependencies);
the setter notifies, so you no longer hand-wire invalidation. This changes how you write a custom widget that
uses these fields.

### 1. Read the getter, never the `@ivar`

The `@field` ivar is now the `Source` object, not the value. Only the **getter** returns the value *and*
registers the auto-capture dependency. A raw `@field` read won't even compile regardless of nilability — the ivar is always a `Source(T)`, never `T` or `T?`.

```crystal
# before
def to_primitives(bounds : Rect)
  primitives { draw_text(@text, ...); fill_rect(bounds, @background_color) }
end

# after — the getters (no @)
def to_primitives(bounds : Rect)
  primitives { draw_text(text, ...); fill_rect(bounds, background_color) }
end
```

This applies everywhere the field is read (`measure`, helpers, debug strings, hit-testing) — not just
`to_primitives`.

### 2. Constructors build the `Source`

A constructor that auto-assigned the field as a parameter must construct the `Source` in the body.

```crystal
# before
def initialize(@text : String, @background_color : Color? = nil)
end

# after
def initialize(text : String, background_color : Color? = nil)
  @text = Source(String).new(text)
  @background_color = Source(Color?).new(background_color)
end
```

(Build the `Source`s *before* `super` if anything in construction reads the getter, e.g. `label`.)

### 3. Stop calling `mark_needs_render` after setting a reactive field

Auto-capture invalidates for you, and the `Source` equality gate already suppresses no-op writes. The manual
mark is redundant — and for a *reconcile* field it's gone entirely from the generated setter.

```crystal
# before
self.hover_state = true
mark_needs_render          # ← delete; the field setter handles it

# after
self.hover_state = true
```

If you set several fields and want exactly one invalidation, you don't need to do anything — a node that's
already stale stays stale (re-marking is idempotent).

### 4. `needs_render?` is node-derived

For a node-backed (`Dynamic`, rendered) widget, `needs_render?` now reflects whether the primitives cache is
stale (`!node.valid?`), not the `@state` flag. If you read `needs_render?` (e.g. in a custom blit path),
nothing changes for you — it's *more* precise. But don't rely on `@state == NeedsRender` as a proxy for
"this widget's content changed"; a `Source`-backed setter no longer sets it.

### 5. `VirtualMatrix#scroll_offset =` now applies the scroll

Setting the matrix's `scroll_offset` used to trigger `mark_needs_layout` (a full re-layout). It now does the
right, cheap thing directly: notify the captured readers **and** apply the scroll (composite the content
layer + recenter visible cells). No re-layout. If you set it expecting a layout side-effect, you don't need
one — the view scrolls correctly without it.

### 6. The property macros collapsed to `reactive_property` + `reconcile_property`

`render_property` and `layout_property` are **removed** (no alias, no deprecation shim — the rename is
mechanical). Every reactive value is declared with `reactive_property` (a `Source(T)`); the two old macros'
behaviours are now flags:

```crystal
# before                                    # after
render_property    color : Color            reactive_property color : Color
layout_property    padding : Float64         reactive_property padding : Float64, layout: true
reconcile_property mode : Mode              reactive_property mode : Mode, reconcile: true
```

- `render_property X` → `reactive_property X` (render-reactivity is decided by reading the field in
  `to_primitives`, not by the macro name; storage was already a `Source`, so this is a pure rename).
- `layout_property X` → `reactive_property X, layout: true` (the setter still marks layout). The field is now
  a `Source`, so sweep its raw `@X` reads to the getter `X` and build the `Source` in the constructor
  (sections 1–2 above). Constructor writes use `@X.set(value)`, not `self.X = value` — a method call on
  `self` before all ivars are initialized makes Crystal treat later ivars as indirectly-initialized.
- `reconcile_property X` holding a **value** → `reactive_property X, reconcile: true`.

`reconcile_property` is **kept but narrowed**: it now declares any *non-reactive*, plain-ivar state that must
survive a rebuild. Managed `Layer`/`Widget` refs are the prototypical case, but non-reactive interaction
state — drag anchors, scrollbar-mode enums, layout caches, bool flags — qualifies equally. It stays a plain
ivar (not a `Source`); use it in place of a hand-written `@[Reconcile]` annotation. Reactive values always
use `reactive_property` (optionally `reconcile: true`). The rule of thumb is **Source-back what renders**.
