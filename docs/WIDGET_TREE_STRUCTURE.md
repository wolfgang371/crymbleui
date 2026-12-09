# Widget Tree Structure

## Overview

The UI has a hierarchical widget tree with **layers** as the rendering abstraction.

## Test Case Structure (panel_click_blank_spec.cr)

### Widget Tree
```
Window (root)
└── WindowPanel
    ├── @chrome (Chrome, title bar)
    └── @content (Content, container)
        └── BlackRectWidget
```

### Layer Structure
```
Layer "panel_<id>" (WindowPanel's internal layer)
├── [widgets list]:
│   ├── Chrome (title bar - added directly to layer.widgets)
│   └── Content (container - added directly to layer.widgets)
│       └── BlackRectWidget (collected recursively from Content.children)
```

### Key Points

**Widget tree (`@children`):** one list per widget - a widget is in at most one parent's `@children`, once, its
parent's (widget.cr's `adopt`, `unlist`, `unlist_all`, `unlink`, `link_unlisted` - and `clear_children` and the
dispose walk, which empty a list - are the only writers; `parent=` is protected; `add_child` of a widget another
parent lists moves it). A parent link with no list membership is legal: a Window's overlays, a closed
Menu's items, a VirtualMatrix's overlay and ruler widgets. Such a link makes a widget a parent as a listed child does,
so a widget's empty `@children` never says it is nobody's ancestor. No link closes a chain - neither the parent chain
nor the act chain (`acts_within`: the parent; a popup's anchor first): both writers of a parent link, `adopt` and
`link_unlisted`, refuse a child that is the widget itself, one of its ancestors, or one whose next act link after the add (the adopting
widget; a popup child keeps its anchor) acts within it - so an anchored popup may be linked under a widget that acts
within it - before anything changes (`Widget#refuse_cycle`); `Popup#anchor=` refuses an anchor inside the popup, and
clearing the anchor while the popup's parent acts within it (the parent would become its next link). A widget no link ever
named as parent or anchor is on no chain, so a freshly built child is linked without a walk - every walk ends.
- Window has WindowPanel as child
- WindowPanel.@children = `[@chrome, @content]`; Chrome is first (renders first), Content is second
- BlackRectWidget (user-added child) lives under `@content`; `add_child` redirects all user additions to `@content`

**Layer structure (`layer.widgets`):**
- WindowPanel creates an internal layer (`@internal_layer`)
- During layout, WindowPanel populates `layer.widgets` with its internal `Chrome` and `Content` widgets (see `WindowPanel#perform_layout` in window_panel.cr)
- User-added children live under `Content`; they are NOT explicitly added to `layer.widgets`
- User children are walked recursively during rendering (the damage walk, `LayerRenderer#collect_damage_entries`)

**Rendering order:**
1. The layer's pass walks `layer.widgets` (`LayerRenderer#record_damage_entries`)
2. Starts with `layer.widgets` = `[Chrome, Content]`
3. Recursively walks: `Chrome`, then `Content` → `BlackRectWidget`
4. Result: `[Chrome, Content, BlackRectWidget]` (parent-first order)
5. Repaints in this order, so a child is painted after its parent in every damage rect

## General Structure

### Window Class (src/widgets/window.cr)

**Children:**
- MenuBar (optional) - window-level menu
- WindowPanel(s) - floating panels
- Content widgets - buttons, text, etc.

**Layers created:**
- `@root_layer` - for content widgets (z-index 0)
- Each WindowPanel creates its own layer
- Each MenuBar creates its own layer

**Layout logic** (see `Window#perform_layout`, window.cr):
```crystal
# Separate children: the docked bars (Widget#docked_edge: a MenuBar Top, a StatusBar Bottom), the layered
# widgets (WindowPanel, LayerBox, Popup: they answer compositing_z_index), the content
menubar = children.find(&.docked_edge.top?)
statusbar = children.find(&.docked_edge.bottom?)
layered = children.select { |c| c.responds_to?(:compositing_z_index) }
content = children.reject { |c| !c.docked_edge.none? || c.responds_to?(:compositing_z_index) }

# Layout menubar at top, statusbar at bottom
# Layout content between them → added to root_layer.widgets
# Layout panels (they place themselves in the panel area, between the bars)
```

### WindowPanel Class (src/widgets/window_panel.cr)

**Internal structure:**
- `@internal_layer` - Layer for panel chrome + content
- `@children` - `[@chrome, @content]` (Chrome is a genuine child of WindowPanel, not merely a content wrapper)

**Mixin: `include LayerOwner`** (src/core/layer_owner.cr)

WindowPanel includes `LayerOwner`, the required mixin for any widget that owns a rendering layer. The mixin provides:
- `can_skip_layout?` — returns `false` while the widget has a live layer, preventing stale `layer.widgets`
- `compute_bounds_for_layer` — default implementation; WindowPanel overrides it to return `Rect(x, y, width, height)`
- (`on_ancestor_raised` is Widget's, not the mixin's: every descendant of a raised panel hears it, a no-op by default; overridden when the widget's layers must repaint after its panel is raised - order follows the panel's z by itself)

Any new layer-owning widget must `include LayerOwner` and create its layer in `initialize`.

**Positional fields are `reactive_property`** (widget.cr)

`x`, `y`, `width`, `height`, `z_index`, `title`, `closed`, `maximized`, and similar fields are declared with the `reactive_property` macro, which wraps each value in a `Source(T)`. The generated setter calls `@field.set(value)`, notifying any pull-node that reads it, rather than issuing a blanket `mark_needs_render`. Behaviour from the caller's perspective is identical to a plain ivar — `panel.width = 300` works as expected — but internal resize hot-paths exploit the `.set(...)` bypass to avoid full repaints when only geometry changes.

**Layout logic** (see `WindowPanel#perform_layout`, window_panel.cr):
```crystal
# Populate layer.widgets with internal chrome and content widgets
layer.widgets.clear
layer.widgets << @chrome   # Chrome (title bar) renders first
layer.widgets << @content  # Content container renders second

# Grow the panel to its content-aware floor (both axes) BEFORE laying out the chrome,
# so the title bar is laid out at the settled width. Laying the chrome out first and
# growing width afterwards left a stale title-bar fill on the right when the panel
# floored wider than its built/zoomed width. Skipped while maximized or resizing.
recompute_content_min
self.height = panel_min_height if height < panel_min_height
self.width  = panel_min_width  if width  < panel_min_width

# Layout chrome (title bar area) at the now-settled width
# Layout content (content widget computes its own position below title bar)
# Track position for drag offset

# DON'T add user children directly to layer.widgets - they are collected
# recursively from @content during rendering (prevents double-rendering)
```

**to_primitives:**
- WindowPanel itself is a pure container: returns `[] of DrawPrimitive`
- Chrome rendering (title bar, close button, etc.) is handled by `Chrome#to_primitives` (window_panel.cr)
- Content rendering (background, user children) is handled by `Content#to_primitives` (window_panel.cr — returns empty, pure container)

## Rendering Process (src/rendering/layer_renderer.cr)

Every layer repaints damage (RENDERING_LAWS, "A layer repaints damage"). A pass walks the layer ONCE, from
`layer.widgets`, parent-first (`LayerRenderer#record_damage_entries` -> `collect_damage_entries`), and records each
painting widget with its span and the part of it its ancestors show; it diffs that record against the last one, and
repaints each damage rect from the record:

```crystal
# One walk, parent-first: each painting widget, the part of it its parents show (clip_in, carried down)
layer.widgets.each_with_index do |top, i|
  collect_damage_entries(top, key, given_clip, ...)   # records top, then recurses into its children
end
# Diff against the last record; for each damage rect:
backend.clear_region(rect, layer.background_color)
paint_damage(entries, rect, layer, backend)           # every entry meeting it, in record (parent-first) order
```

### The walk (`LayerRenderer#collect_damage_entries`)
- A widget that stands on a layer it does not paint into (`stands_on_foreign_layer?`) or `skip_render?` is skipped
  with its subtree.
- A widget whose ABSOLUTE rect cannot be painted (`widget_paintable?`: an empty size, NaN, out of range) is skipped
  and reported; its descendants are judged in turn (GRACEFUL_DEGRADATION).
- The widget is recorded (if it paints: primitives or a foreground) BEFORE its children, with the part of it its
  ancestors show (`Widget#clip_in`).
- A child that owns a layer of its own is not walked: its layer has its own pass.

The cv oracle's walk, `LayerRenderer#collect_all_widgets_recursive`, follows the same stops independently (and
silently: it reports nothing).

## Rendering Order Invariant

**For panel with children:**
```
layer.widgets = [Chrome, Content]

The walk records:
1. Chrome
2. (Chrome.children: none)
3. Content (pure container: no entry, but its clip is in its children's)
4. BlackRectWidget

Record: [Chrome, BlackRectWidget]
```

**Parent-first is what keeps a child visible.** All widgets of a layer paint into its one buffer, so a widget that
paints over its span replaces what its children had there. A damage rect is repainted from the record in order: the
parent first, then every child meeting the rect. So a title-bar colour change damages the Chrome's rect, and
whatever meets that rect is painted again after it - no child is left under a parent's fresh paint (RENDERING_LAWS,
"A parent that repaints takes its children with it").

## Summary

- Window is the root
- WindowPanel is a child of Window (not separate chrome/content)
- WindowPanel internally has a `Chrome` widget (title bar) and a `Content` widget (container for user children)
- WindowPanel populates `layer.widgets` with `[Chrome, Content]` during layout (not itself)
- User children live under `Content` and are walked recursively during rendering
- **Critical:** a parent is recorded and painted before its children (parent-first order), so a parent's repaint
  never covers a child: the child meeting the damage rect is painted after it
