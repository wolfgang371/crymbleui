
# CrymbleUI

[![CI](https://github.com/wolfgang371/crymbleui/actions/workflows/ci.yml/badge.svg)](https://github.com/wolfgang371/crymbleui/actions/workflows/ci.yml)
[![Latest tag](https://img.shields.io/github/v/tag/wolfgang371/crymbleui?label=release&sort=semver)](https://github.com/wolfgang371/crymbleui/tags)
[![Crystal](https://img.shields.io/badge/made%20with-Crystal-black?logo=crystal&logoColor=white)](https://crystal-lang.org/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Live demo](https://img.shields.io/badge/demo-try%20it%20in%20your%20browser-2ea44f)](https://wolfgang371.github.io/crymbleui/)

**Version 1.12.0**

A nice and fast GUI framework for Crystal.
Declarative and reactive.

Its name is a pun of Crystal and nimble :smiley:

Desktop apps with an SFML 3.0 backend, for Linux and Windows (Windows needed slight patching of SFML, included
here; macOS is not a supported platform - no CI runner builds it, and of it only the shortcut mapping, Cmd for `^`, is
tested) - and the same app, unchanged, as a web page running in the browser (WebAssembly; see [Building for the browser](#building-for-the-browser)).

**Try it in your browser** - nothing to install (a desktop browser with mouse and keyboard; tested in Chromium and Firefox):

- [the showcase](https://wolfgang371.github.io/crymbleui/) - this repository's widgets, scrolling, layers and drag and drop
- [Minesweeper](https://wolfgang371.github.io/minesweeper/) - a small app of its own, crymble-ui as a shard; [its repository](https://github.com/wolfgang371/minesweeper) is the one to start from
- [Embrace](https://h3o.de/demo) - a large desktop app for structured data, unchanged

CrymbleUI is fully AI generated.

Its first line of code emerged 2.11.2025, 19:46.

Currently it has:
- src/: ~46208 LOC
- spec/: ~129914 LOC

## Used by

[**H3O Embrace**](https://github.com/holistic3fficientsolutions/embrace) is built entirely on
CrymbleUI: a data application whose grid is one big `VirtualMatrix`, with pinned headers, content
sizing and live editing over tables of thousands of records - and, built for the web, it runs in the
browser too: [h3o.de/demo](https://h3o.de/demo).

It is worth naming because most of this library's harder machinery exists for it. The virtual
matrix, the sticky row and column layers, content auto-sizing, the viewport cache and the
blit-shift scrolling path were all built against a real application under real load, and the bugs
that shaped them -- stale pixels after a fast scroll, a column that would not narrow again, a
ghosted logo behind a resized panel -- were found by using it, not by testing it.

## Also for Rust

[**crymbleui-rs**](https://github.com/wolfgang371/crymbleui-rs) is this library for Rust: a typed Rust builder
generated from this library's own builder signatures, with this engine linked in as a static library. Every
tutorial and example of this repository is ported there and compared with its original here, pixel for pixel.

## Features

- **Declarative DSL** - Build UIs with a clean, SwiftUI-inspired syntax
- **Reactive State** - Pull-based, auto-capturing: widgets re-render whenever a value they read changes
- **Performant** - damage repaint (each layer repaints only what changed) and layer compositing; performance is gated by counted instructions, not by timing
- **Rich Widget Set** - Buttons, text inputs, checkboxes, single- and multi-select combo boxes, scroll views, menus, panels, and more
- **Drag & Drop** - Type-safe drag and drop with accept filtering
- **Keyboard Navigation** - Tab focus, shortcuts, and accessibility support
- **VirtualMatrix widget** (since v0.3.0)
  - arbitrary size matrix
  - arbitrary cell widgets
  - fully flexible automatic sticky headers (both rows and columns, arbitrary nesting)
  - fully flexible automatic cell combination, independent of sticky headers
  - fully transparent internal caching mechanisms to guarantee best performance
  - cell editing, keyboard actions (cut/paste/insert/delete), cell drag-and-drop
  - see tutorial-22.cr (<100LOC) or virtual_matrix_demo.cr
- **Centralized color theme handling** (since v0.3.0)
  - light and dark themes with runtime switching
  - fully user controllable via JSON
  - instance overrides, custom app background color
  - see tutorial-23.cr
- **Image widget** (since v0.4.0) - display PNG/JPG with tinting and alpha
- **TreeNode widget** (since v0.4.0) - collapsible sections for hierarchical content
- **Disabled buttons and menu items** (since v0.4.0) - visual feedback, no click handling
- **Right-click context menus** - handler bubbling up the widget tree
- **Window title sync** - dynamic window title from root widget
- **Headless use-case testing** (since v1.7.0) - a test Driver clicks, types, drags and reads
  widgets by id, the way a use case reads: no window, no pixels, no coordinates. See tutorial-29.cr
  and [Testing](docs/TESTING.md)
- **Tabs widget** (since v1.5.0) - several pages in one panel, a tab strip on top. Every page
  is built, not just the visible one, so a hidden page keeps its widget ids and the keyboard
  shortcuts it declares keep firing for the panel

## Installation

Add to your `shard.yml`:

```yaml
dependencies:
  crymble-ui:
    github: wolfgang371/crymbleui
```

Then run:

```bash
shards install
```

Shipping an optimized (`--release`) build on x86_64? Read the [build note](#build-note-optimized-x86_64-builds-and-a-known-llvm-bug) first.

## Quick Start

In `src/hello.cr`:

```crystal
require "crymble-ui"

class HelloApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Hello", 400, 200) do
      text("Hello, CrymbleUI!")
    end
  end
end

CrymbleUI.run(HelloApp.new)
```

Then run:

```bash
source lib/crymble-ui/setup.sh
crystal run src/hello.cr
```

## Examples

[![Screenshot](screenshots/showcase.png)](https://wolfgang371.github.io/crymbleui/)

[Try the showcase in your desktop browser](https://wolfgang371.github.io/crymbleui/) (mouse and keyboard; tested in Chromium and Firefox; ~1.5 MB download)

and many more in examples/

## New Features

### v1.12.0

The engine, overhauled - some 1,360 commits since v1.11.0. What an app notices:

1. **One render path** - damage repaint per layer, and layout arithmetic on a 1/256 px grid.
2. **Actions follow the tree** - a widget acts only while it is shown and enabled, a shortcut is a click, and two actions on one chord are reported.
3. **The hover follows what is under the pointer** - also when the content moves under a resting pointer (a scroll, a popup that closes, a resize).
4. **A stricter DSL** - every builder declares what it returns, options are typed (`expanded(fit:)`, `split(direction)`), and a grid's block builds each cell once.
5. **WindowPanel** - borders on whole pixels, resize handles per axis, and the cursor is what the widget under the point prefers.
6. **Narrower surface** - 19 setters only their own class writes are private; the checkbox builders take `background_color:`. See [Migration](docs/MIGRATION.md).
7. **Reproducible performance** - widgets hash by a creation serial instead of their address, so instruction counts repeat run to run.

---

#### For Rust
[crymbleui-rs](https://github.com/wolfgang371/crymbleui-rs) brings this library to Rust: a typed builder generated from this library's builder signatures, this engine linked in as a static library, and all tutorials and examples ported and compared with their originals. It needs this release or later.

---

### v1.9.0

#### In a browser
Any crymble-ui app also builds, unchanged, as a static web page: the same Crystal compiled to WebAssembly, drawing on an HTML canvas through a second backend that paints the desktop's pixels. `bin/crymble-web` (installed by `shards install`) sets up the toolchain once, builds a page per target and serves it to try. No line of the app changes; see [Building for the browser](#building-for-the-browser) and [docs/WEB.md](docs/WEB.md).

---

### v1.7.0

#### Tutorial 29: Testing it headless
A small to-do app and its use-case spec, which runs headless: no window, no pixels, no coordinates. The spec acts on widgets by id through the test Driver and reads what the user would see.



<details>
<summary>The app under test - <code>tutorials/tutorial-29.cr</code></summary>

```crystal
require "../src/crymble-ui"

class TodoApp < CrymbleUI::App
  record Item, number : Int32, title : String, done : Bool = false

  state items : Array(Item) = [] of Item
  state draft : String = ""
  @next_number = 1

  def build : CrymbleUI::Widget
    window("Tutorial 29: Testing it headless", 420, 320) do
      vstack(spacing: 8.0, padding: 16.0) do
        hstack(spacing: 8.0) do
          text_input(value: draft, placeholder: "What needs doing?", width: 260.0, id: "new_title") do |value|
            self.draft = value
          end
          button("Add", id: "add") { add }
        end

        items.each do |item|
          hstack(spacing: 8.0) do
            checkbox(item.title, checked: item.done, id: "done_#{item.number}") { toggle(item) }
            button("Remove", id: "remove_#{item.number}") { remove(item) }
          end
        end

        text("#{items.count { |item| !item.done }} open", id: "open_count")
      end
    end
  end

  private def add : Nil
    return if draft.blank?
    self.items = items + [Item.new(@next_number, draft.strip)]
    @next_number += 1
    self.draft = ""
  end

  private def toggle(item : Item) : Nil
    self.items = items.map { |i| i.number == item.number ? i.copy_with(done: !i.done) : i }
  end

  private def remove(item : Item) : Nil
    self.items = items.reject { |i| i.number == item.number }
  end
end

CrymbleUI.run(TodoApp.new)
```

</details>

The spec that drives it, headless - `spec/tutorials/tutorial_29_spec.cr`, part of the test suite. It requires the app above and acts on it by widget id:

```crystal
require "../spec_helper"
require "../../src/testing/driver"
require "../../tutorials/tutorial-29"

describe TodoApp do
  it "adds items and counts the open ones" do
    ui = CrymbleUI::Testing::Driver.new(TodoApp.new)

    ui.type "new_title", "Milk"
    ui.click "add"
    ui.type "new_title", "Bread"
    ui.click "add"

    ui.text("done_1").should eq("Milk")
    ui.text("done_2").should eq("Bread")
    ui.text("new_title").should eq("")
    ui.text("open_count").should eq("2 open")

    ui.click "done_1"
    ui.checked?("done_1").should be_true
    ui.text("open_count").should eq("1 open")
  end

  it "keeps an item's ids when an item above it goes" do
    ui = CrymbleUI::Testing::Driver.new(TodoApp.new)
    ui.type "new_title", "Milk"
    ui.click "add"
    ui.type "new_title", "Bread"
    ui.click "add"
    ui.click "done_2"

    ui.click "remove_1"

    ui.present?("done_1").should be_false
    ui.text("done_2").should eq("Bread")
    ui.checked?("done_2").should be_true
    ui.text("open_count").should eq("0 open")
  end
end
```

---
### v1.5.0

#### Tutorial 28: Tabs
Putting several pages in one panel, with a tab strip on top.

![Tutorial 28: Tabs](screenshots/tutorial-28.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial28App < CrymbleUI::App
  state ones : Int32 = 0
  state twos : Int32 = 0

  def build : CrymbleUI::Widget
    window("Tutorial 28: Tabs", 620, 420) do
      window_panel("Report", 20.0, 20.0, 560.0, 340.0, id: "report") do
        # Kept OUTSIDE the tabs on purpose: a strip of context that should stay readable
        # whichever page is forward.
        text("Both pages are live. Ctrl+1 and Ctrl+2 work from either one.")

        tabs(id: "views", active: 0) do
          tab("Summary") do
            text("Summary page")
            text("counted on this page: #{@ones}")
            button("Count here", "^1", id: "count_one") { self.ones += 1 }
          end

          tab("Details") do
            text("Details page")
            text("counted on this page: #{@twos}")
            button("Count there", "^2", id: "count_two") { self.twos += 1 }
          end
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial28App.new)
```

</details>

---
### v1.0.0

The first stable release. What defines CrymbleUI:

1. **Declarative & reactive** — a clean, SwiftUI-inspired DSL over pull-based, auto-capturing state: widgets re-render when a value they read changes.
2. **VirtualMatrix** — a flagship virtual grid of arbitrary size, with automatic sticky headers (rows *and* columns, arbitrarily nested), automatic cell merging, in-cell editing, keyboard cut/paste/insert/delete, and cell drag-and-drop.
3. **RecursiveGrid** — a 2D layout grid with automatic cell spanning; any cell can nest another grid, and its neighbours span to match.
4. **Fast by construction** — damage repaint (each layer repaints only what changed), layer compositing, and moving a scrolled buffer's pixels in place make scrolling *and* column/row resizing translate cached pixels instead of re-rendering the grid.
5. **Batteries included** — buttons, text inputs, checkboxes, single- and multi-select combo boxes, scroll views, menus, panels, trees and images; type-safe drag & drop, keyboard navigation, and right-click context menus.
6. **Themeable & portable** — runtime light/dark theming (JSON-configurable) on an SFML 3.0 backend for Linux and Windows, with a headless test renderer for pixel-level testing.

---

### v0.7.0

#### Truly reactive — and faster
The entire render-invalidation model is now pull-based and auto-capturing: a widget re-renders automatically whenever a value it *reads* changes, with no hand-wired invalidation. A forgotten dependency becomes a missing read (a structurally impossible stale-pixel "garble"), not a silent missing push. Switching the theme or zoom now recolors/resizes every widget live, with no rebuild. And it renders *less* while doing more — the VirtualMatrix viewport renders cells on demand, slot by slot (~6.5× fewer cell renders per scroll than before).

---

#### Tutorial 27: MultiComboBox
A multi-select dropdown: checkable items with a tristate "(select all)" header. Click a checkbox to toggle (the list stays open); click a row body to pick one and close.

![Tutorial 27: MultiComboBox](screenshots/tutorial-27.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial27App < CrymbleUI::App
  state selected : Set(Int32) = Set{0}

  FRUITS = ["Apple", "Banana", "Cherry", "Date", "Elderberry"]

  def build : CrymbleUI::Widget
    window("Tutorial 27: MultiComboBox", 420, 420) do
      vstack(padding: 20.0, spacing: 12.0) do
        text("Pick some fruits:")

        # No custom `summary:` — the default labels the cell nicely: one pick shows the
        # name, several show "N of M (Apple, Ban…)" filling the width.
        combo_box(
          items: FRUITS,
          selected: selected,
          width: 240.0
        ) do |new_set|
          self.selected = new_set
        end

        text("Selected: #{selected.to_a.sort.map { |i| FRUITS[i] }.join(", ")}", font_scale: -1)
      end
    end
  end
end

CrymbleUI.run(Tutorial27App.new)
```

</details>

---
#### Theme.ref — live theme-keyed colors
A widget color can follow a chosen theme key, resolved at draw time — so a theme switch recolors it live.

---

### v0.6.0

A stabilization release — bugfixes and hardening only (VirtualMatrix robustness, focus handling, the SFML `--release` crash fix). No new widgets.

---

### v0.5.0

#### Tutorial 26: FlowLayout
Wrap-aware horizontal layout. Arranges children left-to-right and automatically wraps to the next row when they don't fit the available width. Think CSS flex-wrap, or a tag cloud that reflows on resize.

![Tutorial 26: FlowLayout](screenshots/tutorial-26.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial26App < CrymbleUI::App
  state check_count : Int32 = 0

  TAGS = %w(
    crystal ruby python rust go java c++ typescript javascript elixir haskell
    scala kotlin swift lua perl ocaml clojure racket zig nim
  )

  def build : CrymbleUI::Widget
    window("Tutorial 26: FlowLayout", 600, 400) do
      vstack(padding: 15.0, spacing: 12.0) do
        text("Resize the window — the tags below reflow automatically.", font_scale: 1)

        # Plain flow of buttons. No chunking, no max-per-row — the flow
        # measures each child against the available width and wraps as needed.
        flow(hspacing: 8.0, vspacing: 6.0) do
          TAGS.each do |tag|
            button(tag, padding: 4.0) { self.check_count += 1 }
          end
        end

        text("Clicks: #{check_count}", font_scale: -1)

        text("Mixed widths also wrap correctly:", font_scale: 1)
        flow(hspacing: 8.0, vspacing: 6.0) do
          [
            "short",
            "a somewhat longer chip",
            "tiny",
            "medium length",
            "an even longer one that takes a lot of width",
            "x",
            "another",
            "final entry"
          ].each do |s|
            button(s, padding: 4.0) { }
          end
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial26App.new)
```

</details>

---
### v0.4.0

#### Tutorial 24: Image Widget
Displaying images with tinting and sizing options.

![Tutorial 24: Image Widget](screenshots/tutorial-24.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial24App < CrymbleUI::App
  LOGO = embed_image("tutorials/crystal_logo.png")

  def build : CrymbleUI::Widget
    window("Tutorial 24: Image Widget", 600, 400) do
      vstack(padding: 15.0, spacing: 15.0) do
        text("Image Widget Examples", font_scale: 1)

        hstack(spacing: 20.0) do
          vstack(spacing: 5.0) do
            text("Original (128×128)", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0)
          end

          vstack(spacing: 5.0) do
            text("Red tint", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0,
                  tint: Color.new(255, 100, 100, 255))
          end

          vstack(spacing: 5.0) do
            text("Blue tint", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0,
                  tint: Color.new(100, 100, 255, 255))
          end

          vstack(spacing: 5.0) do
            text("Semi-transparent", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0,
                  tint: Color.new(255, 255, 255, 128))
          end
        end

        separator

        text("Small (48×48):", font_scale: -1)
        hstack(spacing: 10.0) do
          image(LOGO, width: 48.0, height: 48.0)
          image(LOGO, width: 48.0, height: 48.0, tint: Color.new(100, 255, 100, 255))
          image(LOGO, width: 48.0, height: 48.0, tint: Color.new(255, 200, 50, 255))
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial24App.new)
```

</details>

---
#### Tutorial 25: TreeNode
Collapsible tree sections for hierarchical content.

![Tutorial 25: TreeNode](screenshots/tutorial-25.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial25App < CrymbleUI::App
  state click_count : Int32 = 0

  def build : CrymbleUI::Widget
    window("Tutorial 25: TreeNode", 500, 500) do
      vstack(padding: 15.0, spacing: 10.0) do
        text("Collapsible Tree Sections", font_scale: 1)

        expanded do scroll_view(direction: ScrollDirection::Vertical) do
          vstack(spacing: 4.0) do
            tree_node("Getting Started", expanded: true, font_scale: 1) do
              vstack(padding: 10.0, spacing: 5.0) do
                text("CrymbleUI is a declarative GUI framework for Crystal.")
                text("It uses a reactive state model for automatic UI updates.")
              end
            end

            tree_node("Widgets", expanded: true) do
              vstack(padding: 10.0, spacing: 4.0) do
                tree_node("Basic Widgets", expanded: true) do
                  vstack(padding: 10.0, spacing: 5.0) do
                    text("- Button: clickable actions")
                    text("- Text: display labels")
                    text("- TextInput: text entry")
                    text("- Checkbox: boolean toggles")
                    text("- ComboBox: dropdown selection")
                  end
                end

                tree_node("Layout Widgets") do
                  vstack(padding: 10.0, spacing: 5.0) do
                    text("- VStack: vertical arrangement")
                    text("- HStack: horizontal arrangement")
                    text("- Expanded: fill remaining space")
                    text("- ScrollView: scrollable content")
                    text("- RecursiveGrid: auto-spanning grids")
                  end
                end

                tree_node("Advanced Widgets") do
                  vstack(padding: 10.0, spacing: 5.0) do
                    text("- VirtualMatrix: large scrollable tables")
                    text("- WindowPanel: floating panels")
                    text("- TreeNode: collapsible sections (this!)")
                    text("- Image: display images")
                  end
                end
              end
            end

            tree_node("Interactive Example") do
              vstack(padding: 10.0, spacing: 8.0) do
                text("Buttons work inside tree nodes:")
                hstack(spacing: 10.0) do
                  button("Click me") { self.click_count += 1 }
                  text("Clicked: #{click_count} times")
                end
              end
            end

            tree_node("About", text_color: Color.new(150, 150, 150, 255)) do
              vstack(padding: 10.0, spacing: 5.0) do
                text("CrymbleUI v#{`shards version`.chomp}", font_scale: -1,
                     color: Color.new(150, 150, 150, 255))
              end
            end
          end
        end end
      end
    end
  end
end

CrymbleUI.run(Tutorial25App.new)
```

</details>

---
### v0.3.0

#### Tutorial 22: VirtualMatrix
VirtualMatrix widget with arbitrary sized matrix, arbitrary cell widgets and fully flexible automatic sticky headers

https://github.com/user-attachments/assets/6d237ce3-f7b2-49c7-aed8-9b40cf9d04cc

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"
include CrymbleUI
include CrymbleUI::Widgets::VirtualMatrix

class TutorialAdapter
  include MatrixAdapter

  @total_rows : Int32
  @total_cols : Int32
  @data : Hash(Tuple(Int32, Int32), String)
  property on_button_click : Proc(Nil) = ->{ }

  def initialize(@data_rows : Int32, @data_cols : Int32)
    @total_rows = 2 + @data_rows
    @total_cols = 2 + @data_cols
    @data = Hash(Tuple(Int32, Int32), String).new { |h, k| h[k] = default_value(k[0], k[1]) }
  end
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(2...@total_rows).to_a + [1, 0], (2...@total_cols).to_a + [1, 0]}
  end
  def get_sizes : {Array(Float64), Array(Float64)}
    {Array.new(@total_rows) { |r| r < 2 ? 1.5 : 1.0 }, Array.new(@total_cols) { |c| c < 2 ? 3.0 : 5.0 }}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    if row < 2 && col < 2
      { {row, 0}, {row, 1} }
    elsif col < 2 && row >= 2
      span = col == 0 ? 4 : 2
      start = 2 + ((row - 2) // span) * span
      { {start, col}, {start + span - 1, col} }
    elsif row < 2 && col >= 2
      span = row == 0 ? 4 : 2
      start = 2 + ((col - 2) // span) * span
      { {row, start}, {row, start + span - 1} }
    else
      { {row, col}, {row, col} }
    end
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    white = Color.new(255, 255, 255, 255)
    return Text.new(@data[{row, col}], background_color: white, padding: 4.0) if row < 2 && col < 2
    return Text.new(@data[{row, col}], color: Color.new(60, 90, 180, 255), background_color: white, padding: 4.0) if col < 2
    return Text.new(@data[{row, col}], color: Color.new(180, 100, 40, 255), background_color: white, padding: 4.0) if row < 2
    return Checkbox.new("Check", background_color: white) if row == 10 && col == 5
    return Button.new("Click") { @on_button_click.call } if row == 11 && col == 5
    TextInput.new(value: @data[{row, col}], mode: TextInputMode::QuickEntry) { |v| @data[{row, col}] = v }
  end

  private def default_value(row : Int32, col : Int32) : String
    return "" if row < 2 && col < 2
    return "r#{col + 1}#{idx_letter((row - 2) // (col == 0 ? 4 : 2))}" if col < 2
    return "c#{row + 1}#{idx_letter((col - 2) // (row == 0 ? 4 : 2))}" if row < 2
    "(#{row - 2},#{col - 2})"
  end

  private def idx_letter(i : Int32) : String; r = "a"; i.times { r = r.succ }; r; end
end

class Tutorial22App < CrymbleUI::App
  state grid_size : Int32 = 100
  state checked : Bool = false
  @adapter : TutorialAdapter?
  @prev_size : Int32?

  def build : CrymbleUI::Widget
    if @prev_size != grid_size
      @prev_size = grid_size
      @adapter = TutorialAdapter.new(grid_size, grid_size)
    end
    adapter = @adapter.not_nil!
    adapter.on_button_click = ->{ self.checked = !checked }

    window("Tutorial 22: VirtualMatrix + Sticky Headers", 900, 600) do
      aligned_layer(align: Alignment::TopRight, margin: 10.0, z_index: 100) { cpu_monitor }
      vstack(padding: 10.0, spacing: 5.0) do
        text("Grid: #{grid_size}×#{grid_size} data cells, 2 sticky row + 2 sticky col headers")
        hstack(spacing: 10.0) do
          [100, 1000, 10000].each { |s| button("#{s}²") { self.grid_size = s } }
          checkbox("Toggled by grid button", checked: checked) { }
        end
        expanded do
          widget(CrymbleUI::VirtualMatrix.new(adapter: adapter, id: "matrix",
            content_background_color: Color.new(200, 200, 205, 255),
            cursor_highlight_delta: -40))
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial22App.new)
```

</details>

---
#### Tutorial 23: Color Themes
Demonstrates runtime theme switching, custom app background color, and disabled buttons.

![Tutorial 23: Color Themes](screenshots/tutorial-23.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial23App < CrymbleUI::App
  state current_theme : Symbol = :light
  state notify : Bool = false
  state input_value : String = ""
  state bg_mode : Symbol = :theme  # :theme, :green, :blue

  # Custom window background color based on bg_mode
  def app_background_color : CrymbleUI::Color?
    case @bg_mode
    when :green then Color.new(0, 40, 0, 255)
    when :blue  then Color.new(0, 0, 40, 255)
    else             nil # use theme default
    end
  end

  def build : CrymbleUI::Widget
    window("Tutorial 23: Theme Switcher", 700, 550) do
      menubar do
        menu("View") do
          menu_item("Light Theme", checked: current_theme == :light, checkable: true) do
            Theme.set(:light)
            self.current_theme = :light
          end
          menu_item("Dark Theme", checked: current_theme == :dark, checkable: true) do
            Theme.set(:dark)
            self.current_theme = :dark
          end
          separator
          menu_item("Background: Theme Default", checked: bg_mode == :theme, checkable: true) do
            self.bg_mode = :theme
          end
          menu_item("Background: Dark Green", checked: bg_mode == :green, checkable: true) do
            self.bg_mode = :green
          end
          menu_item("Background: Dark Blue", checked: bg_mode == :blue, checkable: true) do
            self.bg_mode = :blue
          end
        end
      end

      vstack(padding: 15.0, spacing: 10.0, background_color: Theme.current.panel_background) do
        text("Current theme: #{current_theme}, background: #{bg_mode}")

        separator

        hstack(spacing: 10.0) do
          button("Click Me") { }
          button("Another Button") { }
          b = button("Disabled") { }
          b.enabled = false
        end

        separator

        text_input(value: input_value, placeholder: "Type here...") { |v| self.input_value = v }

        separator

        checkbox("Enable notifications", toggle: notify)

        separator

        combo_box(items: ["Option A", "Option B", "Option C"], width: 200.0)

        separator

        text("Disabled buttons appear greyed out and don't respond to clicks.")
        text("Custom backgrounds are set via app_background_color override.")
        text("Try View menu to switch theme and background.")
      end

      statusbar("Theme: #{current_theme} | Background: #{bg_mode}")
    end
  end
end

CrymbleUI.run(Tutorial23App.new)
```

</details>

---
## Tutorials
### Tutorial 01: Hello World
The simplest CrymbleUI application.

![Tutorial 01: Hello World](screenshots/tutorial-01.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class HelloWorld < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Hello World", 400, 200) do
      text("Hello, CrymbleUI!")
    end
  end
end

CrymbleUI.run(HelloWorld.new)
```

</details>

---
### Tutorial 02: Button
Buttons with click events.

![Tutorial 02: Button](screenshots/tutorial-02.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class ButtonDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Button Demo", 400, 200) do
      button("Click me!") do
        puts "Button was clicked!"
      end
    end
  end
end

CrymbleUI.run(ButtonDemo.new)
```

</details>

---
### Tutorial 03: VStack Layout
Vertical stacking of widgets.

![Tutorial 03: VStack Layout](screenshots/tutorial-03.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class VStackDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("VStack Demo", 400, 300) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("First item (top)")
        text("Second item")
        text("Third item")
        text("Fourth item (bottom)")
      end
    end
  end
end

CrymbleUI.run(VStackDemo.new)
```

</details>

---
### Tutorial 04: HStack Layout
Horizontal stacking of widgets.

![Tutorial 04: HStack Layout](screenshots/tutorial-04.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class HStackDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("HStack Demo", 500, 200) do
      vstack(spacing: 20.0, padding: 20.0) do
        text("Buttons in a row:")

        hstack(spacing: 10.0) do
          button("Left") { puts "Left clicked" }
          button("Middle") { puts "Middle clicked" }
          button("Right") { puts "Right clicked" }
        end
      end
    end
  end
end

CrymbleUI.run(HStackDemo.new)
```

</details>

---
### Tutorial 05: State Management
Reactive state with automatic UI updates.

![Tutorial 05: State Management](screenshots/tutorial-05.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class CounterApp < CrymbleUI::App
  # Reactive state - UI rebuilds when this changes
  state count : Int32 = 0

  def build : CrymbleUI::Widget
    window("Counter", 400, 200) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("Count: #{count}", font_scale: 3)

        hstack(spacing: 10.0) do
          button("- Decrement") { self.count -= 1 }
          button("+ Increment") { self.count += 1 }
          button("Reset") { self.count = 0 }
        end
      end
    end
  end
end

CrymbleUI.run(CounterApp.new)
```

</details>

---
### Tutorial 06: Checkbox
Boolean toggles and tristate checkboxes.

![Tutorial 06: Checkbox](screenshots/tutorial-06.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class CheckboxDemo < CrymbleUI::App
  state option1 : Bool = false
  state option2 : Bool = true
  state tristate : CrymbleUI::CheckState = CrymbleUI::CheckState::Indeterminate

  def build : CrymbleUI::Widget
    window("Checkbox Demo", 400, 250) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("Auto-toggle with toggle:")
        checkbox("Option 1 (#{option1})", toggle: option1)

        text("Manual toggle:")
        checkbox("Option 2 (#{option2})", checked: option2) do
          self.option2 = !option2
        end

        text("Tristate (cycles through states):")
        checkbox("Tristate (#{tristate})", state: tristate) do
          self.tristate = case tristate
          when CrymbleUI::CheckState::Unchecked     then CrymbleUI::CheckState::Checked
          when CrymbleUI::CheckState::Checked       then CrymbleUI::CheckState::Indeterminate
          when CrymbleUI::CheckState::Indeterminate then CrymbleUI::CheckState::Unchecked
          else CrymbleUI::CheckState::Unchecked
          end
        end
      end
    end
  end
end

CrymbleUI.run(CheckboxDemo.new)
```

</details>

---
### Tutorial 07: TextInput
Single-line text entry fields.

![Tutorial 07: TextInput](screenshots/tutorial-07.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class TextInputDemo < CrymbleUI::App
  state name : String = ""
  state submitted : String = ""

  def build : CrymbleUI::Widget
    window("TextInput Demo", 450, 250) do
      vstack(spacing: 12.0, padding: 20.0) do
        text("Simple mode (block receives value on each change):")
        text_input(value: name, placeholder: "Type here...") do |value|
          self.name = value
        end
        text("Value: #{name}", font_scale: -1)

        spacer

        text("Event mode (press Enter to submit):")
        text_input(value: submitted, placeholder: "Type and press Enter...",
          on_event: ->(value : String, event : CrymbleUI::TextInputEvent) {
            self.submitted = value if event.submit?
          }
        )
        text("Submitted: #{submitted}", font_scale: -1)
      end
    end
  end
end

CrymbleUI.run(TextInputDemo.new)
```

</details>

---
### Tutorial 08: ComboBox
Dropdown selection lists.

![Tutorial 08: ComboBox](screenshots/tutorial-08.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class ComboBoxDemo < CrymbleUI::App
  state selected_index : Int32 = 0

  FRUITS = ["Apple", "Banana", "Cherry", "Date", "Elderberry"]

  def build : CrymbleUI::Widget
    window("ComboBox Demo", 400, 400) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("Select a fruit:")

        combo_box(items: FRUITS, selected: selected_index) do |index, value|
          self.selected_index = index
          puts "Selected: #{value} (index #{index})"
        end

        text("You selected: #{FRUITS[selected_index]}")
      end
    end
  end
end

CrymbleUI.run(ComboBoxDemo.new)
```

</details>

---
### Tutorial 09: Expanded & Spacer
Filling remaining space in layouts.

![Tutorial 09: Expanded & Spacer](screenshots/tutorial-09.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class ExpandedDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Expanded Demo", 500, 300) do
      vstack(spacing: 10.0, padding: 20.0) do
        text("Spacer pushes button to bottom:")

        spacer  # Takes all remaining vertical space

        button("I'm at the bottom!") { }

        text("---")
        text("Flex ratios (1:2:1):")

        hstack(spacing: 5.0) do
          expanded(flex: 1) do
            button("1x") { }
          end
          expanded(flex: 2) do
            button("2x (double width)") { }
          end
          expanded(flex: 1) do
            button("1x") { }
          end
        end
      end
    end
  end
end

CrymbleUI.run(ExpandedDemo.new)
```

</details>

---
### Tutorial 10: ScrollView
Scrollable containers for large content.

![Tutorial 10: ScrollView](screenshots/tutorial-10.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class ScrollViewDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("ScrollView Demo", 400, 300) do
      vstack(spacing: 10.0, padding: 10.0) do
        text("Scroll down to see more items:")

        expanded do
          scroll_view(direction: CrymbleUI::ScrollDirection::Vertical) do
            vstack(spacing: 5.0) do
              30.times do |i|
                button("Item #{i + 1}") { puts "Clicked item #{i + 1}" }
              end
            end
          end
        end
      end
    end
  end
end

CrymbleUI.run(ScrollViewDemo.new)
```

</details>

---
### Tutorial 11: Styling Widgets
Customizing colors and fonts.

![Tutorial 11: Styling Widgets](screenshots/tutorial-11.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class StylingDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Styling Demo", 450, 300) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("Small text", font_scale: -1)
        text("Normal text", font_scale: 0)
        text("Large text", font_scale: 2)
        text("Huge text", font_scale: 4)

        text("Colored text", color: CrymbleUI::Color.new(255, 100, 100, 255))

        hstack(spacing: 10.0) do
          button("Red",
            background_color: CrymbleUI::Color.new(200, 50, 50, 255),
            text_color: CrymbleUI::Color.new(255, 255, 255, 255)) { }

          button("Green",
            background_color: CrymbleUI::Color.new(50, 200, 50, 255),
            text_color: CrymbleUI::Color.new(255, 255, 255, 255)) { }

          button("Blue",
            background_color: CrymbleUI::Color.new(50, 50, 200, 255),
            text_color: CrymbleUI::Color.new(255, 255, 255, 255)) { }
        end
      end
    end
  end
end

CrymbleUI.run(StylingDemo.new)
```

</details>

---
### Tutorial 12: WindowPanel
Floating, draggable, resizable panels.

![Tutorial 12: WindowPanel](screenshots/tutorial-12.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class WindowPanelDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("WindowPanel Demo", 600, 400) do
      window_panel(title: "Panel A", x: 20.0, y: 20.0, width: 200.0, height: 150.0) do
        vstack(padding: 10.0) do
          text("I'm Panel A")
          text("Drag my title bar!")
        end
      end

      window_panel(title: "Panel B", x: 250.0, y: 50.0, width: 200.0, height: 150.0,
                   closeable: true) do
        vstack(padding: 10.0) do
          text("I'm Panel B")
          text("I have a close button")
          button("Click me") { puts "Panel B button!" }
        end
      end

      window_panel(title: "Resizable", x: 100.0, y: 200.0, width: 250.0, height: 120.0,
                   resizable: true) do
        vstack(padding: 10.0) do
          text("Resize me from edges!")
        end
      end
    end
  end
end

CrymbleUI.run(WindowPanelDemo.new)
```

</details>

---
### Tutorial 13: MenuBar
Application menus with dropdown items.

![Tutorial 13: MenuBar](screenshots/tutorial-13.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class MenuBarDemo < CrymbleUI::App
  state status : String = "Ready"

  def build : CrymbleUI::Widget
    window("MenuBar Demo", 500, 300) do
      menubar do
        menu("File") do
          menu_item("New") { self.status = "New file" }
          menu_item("Open") { self.status = "Open file" }
          menu_item("Save") { self.status = "Save file" }
          separator
          menu_item("Quit") { quit }
        end

        menu("Edit") do
          menu_item("Undo") { self.status = "Undo" }
          menu_item("Redo") { self.status = "Redo" }
          separator
          menu_item("Cut") { self.status = "Cut" }
          menu_item("Copy") { self.status = "Copy" }
          menu_item("Paste") { self.status = "Paste" }
        end

        menu("Help") do
          menu_item("About") { self.status = "About CrymbleUI" }
        end
      end

      vstack(padding: 20.0) do
        text("Status: #{status}")
        text("Click the menus above!")
      end
    end
  end
end

CrymbleUI.run(MenuBarDemo.new)
```

</details>

---
### Tutorial 14: Popup & Overlays
Floating popup containers.

![Tutorial 14: Popup & Overlays](screenshots/tutorial-14.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class PopupDemo < CrymbleUI::App
  state show_popup : Bool = false

  def build : CrymbleUI::Widget
    window("Popup Demo", 500, 350) do
      vstack(spacing: 20.0, padding: 20.0) do
        text("Click the button to show a popup:")

        button(show_popup ? "Hide Popup" : "Show Popup") do
          self.show_popup = !show_popup
        end

        text("The popup appears as an overlay.")
      end

      if show_popup
        popup(x: 150.0, y: 120.0, padding: 15.0) do
          vstack(spacing: 10.0) do
            text("I'm a popup!")
            text("I float above content.")
            button("Close me") { self.show_popup = false }
          end
        end
      end
    end
  end
end

CrymbleUI.run(PopupDemo.new)
```

</details>

---
### Tutorial 15: StatusBar
Information display at window bottom.

![Tutorial 15: StatusBar](screenshots/tutorial-15.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class StatusBarDemo < CrymbleUI::App
  state click_count : Int32 = 0
  state last_action : String = "Ready"

  def build : CrymbleUI::Widget
    window("StatusBar Demo", 500, 300) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("Click buttons to update the status bar:")

        hstack(spacing: 10.0) do
          button("Action A") do
            self.click_count += 1
            self.last_action = "Action A"
          end

          button("Action B") do
            self.click_count += 1
            self.last_action = "Action B"
          end

          button("Reset") do
            self.click_count = 0
            self.last_action = "Reset"
          end
        end

        spacer
      end

      statusbar(text: "Clicks: #{click_count} | Last: #{last_action}")
    end
  end
end

CrymbleUI.run(StatusBarDemo.new)
```

</details>

---
### Tutorial 16: Keyboard Focus
Tab navigation between focusable widgets.

![Tutorial 16: Keyboard Focus](screenshots/tutorial-16.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class FocusDemo < CrymbleUI::App
  state value1 : String = ""
  state value2 : String = ""
  state checked : Bool = false

  def build : CrymbleUI::Widget
    window("Focus Demo", 450, 300) do
      vstack(spacing: 15.0, padding: 20.0) do
        text("Press Tab to move between widgets:")
        text("(Focus is shown with a highlight border)")

        text_input(value: value1, placeholder: "First input") do |val|
          self.value1 = val
        end

        text_input(value: value2, placeholder: "Second input") do |val|
          self.value2 = val
        end

        checkbox("A checkbox", checked: checked) do
          self.checked = !checked
        end

        hstack(spacing: 10.0) do
          button("Button A") { puts "A pressed" }
          button("Button B") { puts "B pressed" }
          button("Button C") { puts "C pressed" }
        end
      end
    end
  end
end

CrymbleUI.run(FocusDemo.new)
```

</details>

---
### Tutorial 17: Keyboard Shortcuts
Explicit shortcuts on widgets and built-in framework shortcuts.

![Tutorial 17: Keyboard Shortcuts](screenshots/tutorial-17.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class ShortcutsDemo < CrymbleUI::App
  state message : String = "Try the shortcuts!"

  def build : CrymbleUI::Widget
    window("Shortcuts Demo", 550, 500) do
      menubar do
        menu("File") do
          menu_item("New", shortcut: "^N") { self.message = "New (Ctrl+N)" }
          menu_item("Save", shortcut: "^S") { self.message = "Save (Ctrl+S)" }
          separator
          menu_item("Quit", shortcut: "^Q") { quit }
        end
      end

      vstack(spacing: 15.0, padding: 20.0) do
        text("Shortcuts on menu items (see File menu)")

        text("---")
        text("Shortcuts on buttons:")

        hstack(spacing: 10.0) do
          button("Open", shortcut: "^O") do
            self.message = "Open (Ctrl+O)"
          end

          button("Print", shortcut: "^P") do
            self.message = "Print (Ctrl+P)"
          end
        end

        text("---")
        text("Built-in shortcuts (always available):")
        text("  Ctrl++/-  : Zoom in/out")
        text("  Ctrl+0    : Reset zoom to 100%")
        text("  Ctrl+M    : Maximize panel (see tutorial-12)")
        text("  Ctrl+MouseWheel : Zoom")

        spacer

        text(message, font_scale: 2)
      end
    end
  end
end

CrymbleUI.run(ShortcutsDemo.new)
```

</details>

---
### Tutorial 18: RecursiveGrid
2D grid layout with array-based DSL.

![Tutorial 18: RecursiveGrid](screenshots/tutorial-18.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class RecursiveGridDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("RecursiveGrid Demo", 500, 350) do
      vstack(spacing: 20.0, padding: 20.0) do
        text("Simple 2x2 grid:")

        recursive_grid(spacing: 5.0) do
          [
            [button("A") { }, button("B") { }],
            [button("C") { }, button("D") { }]
          ]
        end

        text("Grid with nested subgrid (A spans 2 rows):")

        recursive_grid(spacing: 5.0) do
          [
            [button("A", padding: 20.0) { },
             recursive_grid(spacing: 3.0) {
               [
                 [button("B1") { }],
                 [button("B2") { }]
               ]
             }]
          ]
        end
      end
    end
  end
end

CrymbleUI.run(RecursiveGridDemo.new)
```

</details>

---
### Tutorial 19: Drag and Drop
Type-safe drag and drop with accept_types filtering.

![Tutorial 19: Drag and Drop](screenshots/tutorial-19.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class DragDropDemo < CrymbleUI::App
  state last_drop : String = "(none)"

  def build : CrymbleUI::Widget
    window("Drag & Drop Demo", 550, 300) do
      vstack(spacing: 20.0, padding: 20.0) do
        text("Drag items to matching drop zones:")

        text("Draggable items:")
        hstack(spacing: 15.0) do
          # Text items (type: "text")
          draggable(data: CrymbleUI::TextDragData.new("Note A")) do
            hstack(padding: 8.0, background_color: CrymbleUI::Color.new(100, 150, 200, 255)) do
              text("Note A", color: CrymbleUI::Color.new(255, 255, 255, 255))
            end
          end

          draggable(data: CrymbleUI::TextDragData.new("Note B")) do
            hstack(padding: 8.0, background_color: CrymbleUI::Color.new(100, 150, 200, 255)) do
              text("Note B", color: CrymbleUI::Color.new(255, 255, 255, 255))
            end
          end

          # Widget items (type: "widget") - using a button as the widget reference
          draggable(data: CrymbleUI::WidgetDragData.new(CrymbleUI::Button.new("Item"))) do
            hstack(padding: 8.0, background_color: CrymbleUI::Color.new(200, 150, 100, 255)) do
              text("Widget", color: CrymbleUI::Color.new(50, 50, 50, 255))
            end
          end
        end

        text("Drop zones (only accept matching types):")
        hstack(spacing: 15.0) do
          # Only accepts "text" type
          drop_zone(accept_types: ["text"], on_drop: ->(data : CrymbleUI::DragData, pos : CrymbleUI::Vec2) {
            self.last_drop = "Text zone: #{data.display_text}"
          }) do
            vstack(padding: 10.0) do
              text("Text Zone")
              text("(accepts: text)", font_scale: -1)
            end
          end

          # Only accepts "widget" type
          drop_zone(accept_types: ["widget"], on_drop: ->(data : CrymbleUI::DragData, pos : CrymbleUI::Vec2) {
            self.last_drop = "Widget zone: #{data.display_text}"
          }) do
            vstack(padding: 10.0) do
              text("Widget Zone")
              text("(accepts: widget)", font_scale: -1)
            end
          end
        end

        text("Last drop: #{last_drop}")
      end
    end
  end
end

CrymbleUI.run(DragDropDemo.new)
```

</details>

---
### Tutorial 20: Layers and Alignment
Floating overlays with automatic positioning.

![Tutorial 20: Layers and Alignment](screenshots/tutorial-20.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

class LayersDemo < CrymbleUI::App
  state click_count : Int32 = 0

  def build : CrymbleUI::Widget
    window("Layers Demo", 600, 400) do
      # Main content (z_index 0 by default)
      vstack(spacing: 15.0, padding: 20.0) do
        text("Main Content Area", font_scale: 3)
        text("Click the button below - overlays don't block it!")

        button("Click me! (#{click_count})") do
          self.click_count += 1
        end

        text("Layers render on top but transparent areas allow click-through.")
      end

      # =================================================================
      # Example 1: aligned_layer with TopRight (common pattern for HUDs)
      # =================================================================
      aligned_layer(align: CrymbleUI::Alignment::TopRight, margin: 10.0, z_index: 100) do
        hstack(padding: 8.0, background_color: CrymbleUI::Color.new(50, 50, 50, 200)) do
          text("TopRight", font_scale: -1, color: CrymbleUI::Color.new(255, 255, 255, 255))
        end
      end

      # =================================================================
      # Example 2: aligned_layer with BottomLeft
      # =================================================================
      aligned_layer(align: CrymbleUI::Alignment::BottomLeft, margin: 10.0, z_index: 100) do
        hstack(padding: 8.0, background_color: CrymbleUI::Color.new(100, 50, 50, 200)) do
          text("BottomLeft", font_scale: -1, color: CrymbleUI::Color.new(255, 255, 255, 255))
        end
      end

      # =================================================================
      # Example 3: Center-aligned layer (auto-sized to content)
      # =================================================================
      aligned_layer(
        align: CrymbleUI::Alignment::BottomCenter,
        margin: 10.0,
        z_index: 50
      ) do
        hstack(padding: 10.0, background_color: CrymbleUI::Color.new(50, 80, 120, 220)) do
          text("BottomCenter", font_scale: -1, color: CrymbleUI::Color.new(255, 255, 255, 255))
        end
      end

      # =================================================================
      # Example 4: Basic layer() with explicit position
      # =================================================================
      layer(x: 10.0, y: 10.0, z_index: 200) do
        hstack(padding: 8.0, background_color: CrymbleUI::Color.new(50, 100, 50, 200)) do
          text("Explicit x=10, y=10", font_scale: -1, color: CrymbleUI::Color.new(255, 255, 255, 255))
        end
      end
    end
  end
end

CrymbleUI.run(LayersDemo.new)
```

</details>

---
### Tutorial 21: Custom Widgets
Creating custom widget classes using DSL composition.

![Tutorial 21: Custom Widgets](screenshots/tutorial-21.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

# =============================================================================
# PATTERN 1: DSL-based custom widget (simple containers)
# =============================================================================
# Extend a container and use DSL in build() to compose children.
# This is the main pattern for creating reusable UI components.

class InfoCard < CrymbleUI::VStack
  def initialize(@title : String, @description : String)
    super(spacing: 5.0, padding: 10.0,
          background_color: CrymbleUI::Color.new(60, 60, 80, 255))
  end

  def build
    text(@title, font_scale: 1, color: CrymbleUI::Color.new(255, 220, 100, 255))
    text(@description, font_scale: -1, color: CrymbleUI::Color.new(180, 180, 180, 255))
  end
end

# =============================================================================
# PATTERN 2: Primitive-based custom widget (pure custom drawing)
# =============================================================================
# For widgets that need custom rendering (shapes, charts, etc.)

class ColoredCircle < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  property radius : Float64
  property color : CrymbleUI::Color

  def initialize(@radius = 20.0, @color = CrymbleUI::Color.new(100, 150, 255, 255))
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@radius * 2, @radius * 2)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      draw_circle(CrymbleUI::Vec2.new(bounds.width / 2, bounds.height / 2), @radius, @color, fill: true)
    end
  end
end

# =============================================================================
# PATTERN 3: DecoratedContainer (DSL + custom drawing combined!)
# =============================================================================
# Use DecoratedContainer to have BOTH:
# - DSL children via build()
# - Custom primitives via draw_background() and draw_foreground()
#
# Rendering order:
# 1. draw_background() renders UNDER children
# 2. Children render on top
# 3. draw_foreground() renders OVER everything

class FancyCard < CrymbleUI::DecoratedContainer
  def initialize(@title : String)
    super(padding: 15.0, spacing: 8.0)
  end

  # Custom background: gradient-like effect with two colors
  def draw_background(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      # Top half: lighter
      fill_rect(CrymbleUI::Rect.new(0, 0, bounds.width, bounds.height / 2),
                CrymbleUI::Color.new(80, 80, 120, 255))
      # Bottom half: darker
      fill_rect(CrymbleUI::Rect.new(0, bounds.height / 2, bounds.width, bounds.height / 2),
                CrymbleUI::Color.new(50, 50, 90, 255))
    end
  end

  # Custom foreground: gold border on top of everything
  def draw_foreground(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      draw_rect(bounds, CrymbleUI::Color.new(255, 200, 100, 255), 2.0)
    end
  end

  # DSL children: text widgets positioned normally
  def build
    text(@title, font_scale: 1, color: CrymbleUI::Color.new(255, 255, 255, 255))
    text("Custom background + foreground!", font_scale: -1, color: CrymbleUI::Color.new(180, 180, 180, 255))
  end
end

# =============================================================================
# App using all three custom widget patterns
# =============================================================================

class CustomWidgetDemo < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Custom Widget Demo", 550, 450) do
      vstack(spacing: 20.0, padding: 20.0) do
        text("Pattern 1: DSL-based (extends VStack):")
        hstack(spacing: 15.0) do
          widget InfoCard.new("Feature A", "Uses DSL internally")
          widget InfoCard.new("Feature B", "Extends VStack")
        end

        text("Pattern 2: Primitive-based (custom drawing):")
        hstack(spacing: 10.0) do
          widget ColoredCircle.new(radius: 15.0, color: CrymbleUI::Color.new(255, 100, 100, 255))
          widget ColoredCircle.new(radius: 20.0, color: CrymbleUI::Color.new(100, 255, 100, 255))
          widget ColoredCircle.new(radius: 25.0, color: CrymbleUI::Color.new(100, 100, 255, 255))
        end

        text("Pattern 3: DecoratedContainer (DSL + custom drawing!):")
        hstack(spacing: 15.0) do
          widget FancyCard.new("Fancy Card A")
          widget FancyCard.new("Fancy Card B")
        end
      end
    end
  end
end

CrymbleUI.run(CustomWidgetDemo.new)
```

</details>

**Layout arithmetic in a custom widget.** The library lays its own widgets out on a grid of 1/256 px (bounds
stay `Float64`; a widget laid out at 20.3 reads 20.30078125 - see docs/RENDERING_LAWS.md, "The layout grid"). A
custom widget keeps computing in floats and needs no new type; three rules keep it on good terms with the grid:

- **R1 - compare on the grid.** A float measurement compared with laid-out bounds can differ from them by up to
  1/512 px without meaning anything; compare `CrymbleUI::Layout.on_grid(measured) > CrymbleUI::Layout.on_grid(bounds.width)`.
- **R2 - write on the grid.** A widget that sets bounds outside `layout` (a drag, an overlay placement) writes
  `CrymbleUI::Layout.on_grid(v)`; otherwise the next layout snaps it, at the cost of a re-render.
- **R3 - unbounded is `Float64::INFINITY`.** Derive a child constraint with `{x - padding * 2, 0.0}.max`, never a
  clamp to `Float64::MAX`: MAX is a finite number, and a widget handed it as a bound is skipped and reported.

---
### Tutorial 22: VirtualMatrix with Sticky Headers
VirtualMatrix widget with arbitrary sized matrix, arbitrary cell widgets and fully flexible automatic sticky headers

https://github.com/user-attachments/assets/6d237ce3-f7b2-49c7-aed8-9b40cf9d04cc

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"
include CrymbleUI
include CrymbleUI::Widgets::VirtualMatrix

class TutorialAdapter
  include MatrixAdapter

  @total_rows : Int32
  @total_cols : Int32
  @data : Hash(Tuple(Int32, Int32), String)
  property on_button_click : Proc(Nil) = ->{ }

  def initialize(@data_rows : Int32, @data_cols : Int32)
    @total_rows = 2 + @data_rows
    @total_cols = 2 + @data_cols
    @data = Hash(Tuple(Int32, Int32), String).new { |h, k| h[k] = default_value(k[0], k[1]) }
  end
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(2...@total_rows).to_a + [1, 0], (2...@total_cols).to_a + [1, 0]}
  end
  def get_sizes : {Array(Float64), Array(Float64)}
    {Array.new(@total_rows) { |r| r < 2 ? 1.5 : 1.0 }, Array.new(@total_cols) { |c| c < 2 ? 3.0 : 5.0 }}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    if row < 2 && col < 2
      { {row, 0}, {row, 1} }
    elsif col < 2 && row >= 2
      span = col == 0 ? 4 : 2
      start = 2 + ((row - 2) // span) * span
      { {start, col}, {start + span - 1, col} }
    elsif row < 2 && col >= 2
      span = row == 0 ? 4 : 2
      start = 2 + ((col - 2) // span) * span
      { {row, start}, {row, start + span - 1} }
    else
      { {row, col}, {row, col} }
    end
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    white = Color.new(255, 255, 255, 255)
    return Text.new(@data[{row, col}], background_color: white, padding: 4.0) if row < 2 && col < 2
    return Text.new(@data[{row, col}], color: Color.new(60, 90, 180, 255), background_color: white, padding: 4.0) if col < 2
    return Text.new(@data[{row, col}], color: Color.new(180, 100, 40, 255), background_color: white, padding: 4.0) if row < 2
    return Checkbox.new("Check", background_color: white) if row == 10 && col == 5
    return Button.new("Click") { @on_button_click.call } if row == 11 && col == 5
    TextInput.new(value: @data[{row, col}], mode: TextInputMode::QuickEntry) { |v| @data[{row, col}] = v }
  end

  private def default_value(row : Int32, col : Int32) : String
    return "" if row < 2 && col < 2
    return "r#{col + 1}#{idx_letter((row - 2) // (col == 0 ? 4 : 2))}" if col < 2
    return "c#{row + 1}#{idx_letter((col - 2) // (row == 0 ? 4 : 2))}" if row < 2
    "(#{row - 2},#{col - 2})"
  end

  private def idx_letter(i : Int32) : String; r = "a"; i.times { r = r.succ }; r; end
end

class Tutorial22App < CrymbleUI::App
  state grid_size : Int32 = 100
  state checked : Bool = false
  @adapter : TutorialAdapter?
  @prev_size : Int32?

  def build : CrymbleUI::Widget
    if @prev_size != grid_size
      @prev_size = grid_size
      @adapter = TutorialAdapter.new(grid_size, grid_size)
    end
    adapter = @adapter.not_nil!
    adapter.on_button_click = ->{ self.checked = !checked }

    window("Tutorial 22: VirtualMatrix + Sticky Headers", 900, 600) do
      aligned_layer(align: Alignment::TopRight, margin: 10.0, z_index: 100) { cpu_monitor }
      vstack(padding: 10.0, spacing: 5.0) do
        text("Grid: #{grid_size}×#{grid_size} data cells, 2 sticky row + 2 sticky col headers")
        hstack(spacing: 10.0) do
          [100, 1000, 10000].each { |s| button("#{s}²") { self.grid_size = s } }
          checkbox("Toggled by grid button", checked: checked) { }
        end
        expanded do
          widget(CrymbleUI::VirtualMatrix.new(adapter: adapter, id: "matrix",
            content_background_color: Color.new(200, 200, 205, 255),
            cursor_highlight_delta: -40))
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial22App.new)
```

</details>

---
### Tutorial 23: Theme Switcher
Demonstrates runtime theme switching, custom app background color, and disabled buttons.

![Tutorial 23: Theme Switcher](screenshots/tutorial-23.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial23App < CrymbleUI::App
  state current_theme : Symbol = :light
  state notify : Bool = false
  state input_value : String = ""
  state bg_mode : Symbol = :theme  # :theme, :green, :blue

  # Custom window background color based on bg_mode
  def app_background_color : CrymbleUI::Color?
    case @bg_mode
    when :green then Color.new(0, 40, 0, 255)
    when :blue  then Color.new(0, 0, 40, 255)
    else             nil # use theme default
    end
  end

  def build : CrymbleUI::Widget
    window("Tutorial 23: Theme Switcher", 700, 550) do
      menubar do
        menu("View") do
          menu_item("Light Theme", checked: current_theme == :light, checkable: true) do
            Theme.set(:light)
            self.current_theme = :light
          end
          menu_item("Dark Theme", checked: current_theme == :dark, checkable: true) do
            Theme.set(:dark)
            self.current_theme = :dark
          end
          separator
          menu_item("Background: Theme Default", checked: bg_mode == :theme, checkable: true) do
            self.bg_mode = :theme
          end
          menu_item("Background: Dark Green", checked: bg_mode == :green, checkable: true) do
            self.bg_mode = :green
          end
          menu_item("Background: Dark Blue", checked: bg_mode == :blue, checkable: true) do
            self.bg_mode = :blue
          end
        end
      end

      vstack(padding: 15.0, spacing: 10.0, background_color: Theme.current.panel_background) do
        text("Current theme: #{current_theme}, background: #{bg_mode}")

        separator

        hstack(spacing: 10.0) do
          button("Click Me") { }
          button("Another Button") { }
          b = button("Disabled") { }
          b.enabled = false
        end

        separator

        text_input(value: input_value, placeholder: "Type here...") { |v| self.input_value = v }

        separator

        checkbox("Enable notifications", toggle: notify)

        separator

        combo_box(items: ["Option A", "Option B", "Option C"], width: 200.0)

        separator

        text("Disabled buttons appear greyed out and don't respond to clicks.")
        text("Custom backgrounds are set via app_background_color override.")
        text("Try View menu to switch theme and background.")
      end

      statusbar("Theme: #{current_theme} | Background: #{bg_mode}")
    end
  end
end

CrymbleUI.run(Tutorial23App.new)
```

</details>

---
### Tutorial 24: Image Widget
Displaying images with tinting and sizing options.

![Tutorial 24: Image Widget](screenshots/tutorial-24.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial24App < CrymbleUI::App
  LOGO = embed_image("tutorials/crystal_logo.png")

  def build : CrymbleUI::Widget
    window("Tutorial 24: Image Widget", 600, 400) do
      vstack(padding: 15.0, spacing: 15.0) do
        text("Image Widget Examples", font_scale: 1)

        hstack(spacing: 20.0) do
          vstack(spacing: 5.0) do
            text("Original (128×128)", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0)
          end

          vstack(spacing: 5.0) do
            text("Red tint", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0,
                  tint: Color.new(255, 100, 100, 255))
          end

          vstack(spacing: 5.0) do
            text("Blue tint", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0,
                  tint: Color.new(100, 100, 255, 255))
          end

          vstack(spacing: 5.0) do
            text("Semi-transparent", font_scale: -1)
            image(LOGO, width: 128.0, height: 128.0,
                  tint: Color.new(255, 255, 255, 128))
          end
        end

        separator

        text("Small (48×48):", font_scale: -1)
        hstack(spacing: 10.0) do
          image(LOGO, width: 48.0, height: 48.0)
          image(LOGO, width: 48.0, height: 48.0, tint: Color.new(100, 255, 100, 255))
          image(LOGO, width: 48.0, height: 48.0, tint: Color.new(255, 200, 50, 255))
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial24App.new)
```

</details>

---
### Tutorial 25: TreeNode
Collapsible tree sections for hierarchical content.

![Tutorial 25: TreeNode](screenshots/tutorial-25.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial25App < CrymbleUI::App
  state click_count : Int32 = 0

  def build : CrymbleUI::Widget
    window("Tutorial 25: TreeNode", 500, 500) do
      vstack(padding: 15.0, spacing: 10.0) do
        text("Collapsible Tree Sections", font_scale: 1)

        expanded do scroll_view(direction: ScrollDirection::Vertical) do
          vstack(spacing: 4.0) do
            tree_node("Getting Started", expanded: true, font_scale: 1) do
              vstack(padding: 10.0, spacing: 5.0) do
                text("CrymbleUI is a declarative GUI framework for Crystal.")
                text("It uses a reactive state model for automatic UI updates.")
              end
            end

            tree_node("Widgets", expanded: true) do
              vstack(padding: 10.0, spacing: 4.0) do
                tree_node("Basic Widgets", expanded: true) do
                  vstack(padding: 10.0, spacing: 5.0) do
                    text("- Button: clickable actions")
                    text("- Text: display labels")
                    text("- TextInput: text entry")
                    text("- Checkbox: boolean toggles")
                    text("- ComboBox: dropdown selection")
                  end
                end

                tree_node("Layout Widgets") do
                  vstack(padding: 10.0, spacing: 5.0) do
                    text("- VStack: vertical arrangement")
                    text("- HStack: horizontal arrangement")
                    text("- Expanded: fill remaining space")
                    text("- ScrollView: scrollable content")
                    text("- RecursiveGrid: auto-spanning grids")
                  end
                end

                tree_node("Advanced Widgets") do
                  vstack(padding: 10.0, spacing: 5.0) do
                    text("- VirtualMatrix: large scrollable tables")
                    text("- WindowPanel: floating panels")
                    text("- TreeNode: collapsible sections (this!)")
                    text("- Image: display images")
                  end
                end
              end
            end

            tree_node("Interactive Example") do
              vstack(padding: 10.0, spacing: 8.0) do
                text("Buttons work inside tree nodes:")
                hstack(spacing: 10.0) do
                  button("Click me") { self.click_count += 1 }
                  text("Clicked: #{click_count} times")
                end
              end
            end

            tree_node("About", text_color: Color.new(150, 150, 150, 255)) do
              vstack(padding: 10.0, spacing: 5.0) do
                text("CrymbleUI v#{`shards version`.chomp}", font_scale: -1,
                     color: Color.new(150, 150, 150, 255))
              end
            end
          end
        end end
      end
    end
  end
end

CrymbleUI.run(Tutorial25App.new)
```

</details>

---
### Tutorial 26: FlowLayout
Wrap-aware horizontal layout. Arranges children left-to-right and automatically wraps to the next row when they don't fit the available width. Think CSS flex-wrap, or a tag cloud that reflows on resize.

![Tutorial 26: FlowLayout](screenshots/tutorial-26.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial26App < CrymbleUI::App
  state check_count : Int32 = 0

  TAGS = %w(
    crystal ruby python rust go java c++ typescript javascript elixir haskell
    scala kotlin swift lua perl ocaml clojure racket zig nim
  )

  def build : CrymbleUI::Widget
    window("Tutorial 26: FlowLayout", 600, 400) do
      vstack(padding: 15.0, spacing: 12.0) do
        text("Resize the window — the tags below reflow automatically.", font_scale: 1)

        # Plain flow of buttons. No chunking, no max-per-row — the flow
        # measures each child against the available width and wraps as needed.
        flow(hspacing: 8.0, vspacing: 6.0) do
          TAGS.each do |tag|
            button(tag, padding: 4.0) { self.check_count += 1 }
          end
        end

        text("Clicks: #{check_count}", font_scale: -1)

        text("Mixed widths also wrap correctly:", font_scale: 1)
        flow(hspacing: 8.0, vspacing: 6.0) do
          [
            "short",
            "a somewhat longer chip",
            "tiny",
            "medium length",
            "an even longer one that takes a lot of width",
            "x",
            "another",
            "final entry"
          ].each do |s|
            button(s, padding: 4.0) { }
          end
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial26App.new)
```

</details>

---
### Tutorial 27: MultiComboBox
A multi-select dropdown: checkable items with a tristate "(select all)" header. Click a checkbox to toggle (the list stays open); click a row body to pick one and close.

![Tutorial 27: MultiComboBox](screenshots/tutorial-27.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial27App < CrymbleUI::App
  state selected : Set(Int32) = Set{0}

  FRUITS = ["Apple", "Banana", "Cherry", "Date", "Elderberry"]

  def build : CrymbleUI::Widget
    window("Tutorial 27: MultiComboBox", 420, 420) do
      vstack(padding: 20.0, spacing: 12.0) do
        text("Pick some fruits:")

        # No custom `summary:` — the default labels the cell nicely: one pick shows the
        # name, several show "N of M (Apple, Ban…)" filling the width.
        combo_box(
          items: FRUITS,
          selected: selected,
          width: 240.0
        ) do |new_set|
          self.selected = new_set
        end

        text("Selected: #{selected.to_a.sort.map { |i| FRUITS[i] }.join(", ")}", font_scale: -1)
      end
    end
  end
end

CrymbleUI.run(Tutorial27App.new)
```

</details>

---
### Tutorial 28: Tabs
Putting several pages in one panel, with a tab strip on top.

![Tutorial 28: Tabs](screenshots/tutorial-28.png)

<details>
<summary>View source code</summary>

```crystal
require "../src/crymble-ui"

include CrymbleUI

class Tutorial28App < CrymbleUI::App
  state ones : Int32 = 0
  state twos : Int32 = 0

  def build : CrymbleUI::Widget
    window("Tutorial 28: Tabs", 620, 420) do
      window_panel("Report", 20.0, 20.0, 560.0, 340.0, id: "report") do
        # Kept OUTSIDE the tabs on purpose: a strip of context that should stay readable
        # whichever page is forward.
        text("Both pages are live. Ctrl+1 and Ctrl+2 work from either one.")

        tabs(id: "views", active: 0) do
          tab("Summary") do
            text("Summary page")
            text("counted on this page: #{@ones}")
            button("Count here", "^1", id: "count_one") { self.ones += 1 }
          end

          tab("Details") do
            text("Details page")
            text("counted on this page: #{@twos}")
            button("Count there", "^2", id: "count_two") { self.twos += 1 }
          end
        end
      end
    end
  end
end

CrymbleUI.run(Tutorial28App.new)
```

</details>

---
### Tutorial 29: Testing it headless
A small to-do app and its use-case spec, which runs headless: no window, no pixels, no coordinates. The spec acts on widgets by id through the test Driver and reads what the user would see.



<details>
<summary>The app under test - <code>tutorials/tutorial-29.cr</code></summary>

```crystal
require "../src/crymble-ui"

class TodoApp < CrymbleUI::App
  record Item, number : Int32, title : String, done : Bool = false

  state items : Array(Item) = [] of Item
  state draft : String = ""
  @next_number = 1

  def build : CrymbleUI::Widget
    window("Tutorial 29: Testing it headless", 420, 320) do
      vstack(spacing: 8.0, padding: 16.0) do
        hstack(spacing: 8.0) do
          text_input(value: draft, placeholder: "What needs doing?", width: 260.0, id: "new_title") do |value|
            self.draft = value
          end
          button("Add", id: "add") { add }
        end

        items.each do |item|
          hstack(spacing: 8.0) do
            checkbox(item.title, checked: item.done, id: "done_#{item.number}") { toggle(item) }
            button("Remove", id: "remove_#{item.number}") { remove(item) }
          end
        end

        text("#{items.count { |item| !item.done }} open", id: "open_count")
      end
    end
  end

  private def add : Nil
    return if draft.blank?
    self.items = items + [Item.new(@next_number, draft.strip)]
    @next_number += 1
    self.draft = ""
  end

  private def toggle(item : Item) : Nil
    self.items = items.map { |i| i.number == item.number ? i.copy_with(done: !i.done) : i }
  end

  private def remove(item : Item) : Nil
    self.items = items.reject { |i| i.number == item.number }
  end
end

CrymbleUI.run(TodoApp.new)
```

</details>

The spec that drives it, headless - `spec/tutorials/tutorial_29_spec.cr`, part of the test suite. It requires the app above and acts on it by widget id:

```crystal
require "../spec_helper"
require "../../src/testing/driver"
require "../../tutorials/tutorial-29"

describe TodoApp do
  it "adds items and counts the open ones" do
    ui = CrymbleUI::Testing::Driver.new(TodoApp.new)

    ui.type "new_title", "Milk"
    ui.click "add"
    ui.type "new_title", "Bread"
    ui.click "add"

    ui.text("done_1").should eq("Milk")
    ui.text("done_2").should eq("Bread")
    ui.text("new_title").should eq("")
    ui.text("open_count").should eq("2 open")

    ui.click "done_1"
    ui.checked?("done_1").should be_true
    ui.text("open_count").should eq("1 open")
  end

  it "keeps an item's ids when an item above it goes" do
    ui = CrymbleUI::Testing::Driver.new(TodoApp.new)
    ui.type "new_title", "Milk"
    ui.click "add"
    ui.type "new_title", "Bread"
    ui.click "add"
    ui.click "done_2"

    ui.click "remove_1"

    ui.present?("done_1").should be_false
    ui.text("done_2").should eq("Bread")
    ui.checked?("done_2").should be_true
    ui.text("open_count").should eq("0 open")
  end
end
```

---
### Tutorial 30: Fitted - a clock that follows the window
A clock whose digits grow and shrink with the window: `fitted { }` shows its one child scaled to the space it is given, and no widget inside knows about it. The text is rasterised at a whole size (crisp at any size; the largest at which it stays within its box), and a click lands where it is drawn.



<details>
<summary>The app under test - <code>tutorials/tutorial-30.cr</code></summary>

```crystal
require "../src/crymble-ui"

class ClockApp < CrymbleUI::App
  state now : String = ""

  # Where the time comes from - the spec hands in a clock it moves itself.
  def initialize(@clock : -> Time = -> { Time.local })
    super()
    @now = tick
  end

  def on_start
    every(1.second) { self.now = tick }
  end

  def build : CrymbleUI::Widget
    window("Tutorial 30: Fitted", 360, 160) do
      vstack(spacing: 4.0) do
        text("Resize the window - the clock follows it", id: "hint")
        expanded(fill_area: true) do
          fitted(id: "clock_box") do
            text(now, id: "clock")
          end
        end
      end
    end
  end

  private def tick : String
    @clock.call.to_s("%H:%M:%S")
  end
end

CrymbleUI.run(ClockApp.new)
```

</details>

The spec that drives it, headless - `spec/tutorials/tutorial_30_spec.cr`, part of the test suite. It requires the app above and acts on it by widget id:

```crystal
require "../spec_helper"
require "../../src/testing/driver"
require "../../tutorials/tutorial-30"
require "../support/scaled_text_fonts"

describe ClockApp do
  it "shows the time and ticks every second" do
    time = Time.local(2026, 10, 10, 12, 0, 0)
    ui = CrymbleUI::Testing::Driver.new(ClockApp.new(-> { time }), 360, 160)
    ui.text("clock").should eq("12:00:00")

    time += 1.second
    ui.advance(1.0)
    ui.text("clock").should eq("12:00:01")
  end

  # What the user sees of it: the clock is as wide as the space it is given, centred there, and
  # follows the window when it is resized.
  it "draws the clock across the width it is given, and follows the window" do
    ui = CrymbleUI::Testing::Driver.new(ClockApp.new(-> { Time.local(2026, 10, 10, 12, 0, 0) }), 360, 160)
    {360, 520}.each do |width|
      ui.renderer.resize(width, 160)
      ui.app.root.not_nil!.mark_needs_layout
      ui.settle
      box = ui.find("clock_box").viewport_bounds
      clock = ui.find("clock").viewport_bounds
      clock.width.should be_close(box.width, 0.5) # a wide clock: the width binds
      clock.center.y.should be_close(box.center.y, 0.5)
      box.width.should be_close(width - CrymbleUI::Window::CONTENT_PADDING * 2, 0.5)
    end
  end

  # A real font's advances are not linear in the size: the clock, measured at 14 px and drawn at round(14 * f),
  # ran past its box and was clipped at the right edge. Under a font whose advances round per size (as a hinted
  # real font's do) its ink - measured with that font at the size the layer drew it - lies within the clock's box.
  it "draws the clock within its box at every window size, under a font whose advances round per size" do
    font = RoundedAdvanceFont.new
    stx_with_font(font) do
      ui = CrymbleUI::Testing::Driver.new(ClockApp.new(-> { Time.local(2026, 10, 10, 20, 41, 16) }), 360, 160)
      {
        {360, 160}, {590, 160}, {590, 400}, {800, 400}, {1200, 300}, {1400, 900},
      }.each do |(width, height)|
        ui.renderer.resize(width, height)
        ui.app.root.not_nil!.mark_needs_layout
        ui.settle
        fitted = ui.find("clock_box")
        drawn = stx_repaint(ui.app, ui.renderer, fitted)
        drawn.map(&.text).should eq(["20:41:16"])
        stx_assert_within_image(fitted, drawn, font)
      end
    end
  end
end
```

---

---

## Running the Tutorials

Build all tutorials:

```bash
make tutorials
```

Run a specific tutorial:

```bash
./bin/tutorial-01
./bin/tutorial-05
# etc.
```

## Build note: optimized x86_64 builds and a known LLVM bug

An optimized build (`-O1` and up, or `--release`) on x86_64 may hit a known LLVM miscompile: a function returning
a large struct is turned into a tail jump that leaves part of the struct on the x87 FPU stack, and float values go
wrong (NaN) a few calls later, somewhere unrelated. It affects Linux, Windows and macOS on x86_64 alike (not
aarch64 or wasm32); debug builds do not do it.

crymble-ui detects it at runtime: every frame checks that the x87 stack is empty, as the ABI promises. On a fault
it resets the stack, rebuilds its caches, writes one `[X87_FAULT] ...` line to STDERR with the details, and tells
your app once through `App#report_display_error` - kind `DisplayErrorKind::Defect`, the message "Display error:
this build has a known defect - please report it", and the details (the fault in hex, Crystal and LLVM versions,
the build) as the third argument of `App#on_display_error`. Set `on_display_error` to show the details where a
user can copy them: a Windows `-Dgui` build has no console. With only `on_event_exception` set your app gets the
message alone, and with neither handler only the STDERR line remains.

The message means the binary was miscompiled, not that the app misbehaved: values computed before the reset are
not trusted. Rebuild in debug to confirm, and see `docs/BUGFIXING.md`, "Reading an x87 fault", for finding the
function.

The runtime check sees a leak only once the leaking code runs. Scan the binary before you ship it: add
`--emit llvm-ir` to your SHIPPING build - that very call, so the IR is the one that binary was made from - and run
`bin/crymble-x87-scan <binary> <its .ll>` (installed by `shards install`; on Windows, run it under Git Bash):

```bash
shards build my_app --release --no-debug --emit=llvm-ir    # shards takes the `=` form; the .ll lands beside the binary
bin/crymble-x87-scan bin/my_app bin/my_app.ll
```

It exits 0 when the build is clean (or its target has no x87 stack), 1 when it finds a tail jump into a function
that returns part of its result on the x87 stack - it names each caller - and 2 when it cannot judge: the .ll is
missing or from another build, it meets a tail call whose callee or type it cannot read, the program is too small
for a clean verdict to mean much (`--min N` lowers that floor), or the target is 32-bit x86, where every float
returns on the x87 stack and the rule does not hold. To check that the scan sees what your compiler does, build its
repro the same way and run `bin/crymble-x87-scan --control <repro> <its .ll>`: it exits 2 when the scan is blind.
`bin/crymble-x87-scan --control-source` prints where the repro is.

When it hits, break the tail call: return the whole struct and take the field where it is used, or keep the field
in a local and use it before returning - or build with another compiler version. Then scan again.
## Building for the browser

Since crymble-ui v1.9.0, any crymble-ui app also builds, unchanged, as a static web page: the same Crystal,
compiled to WebAssembly, drawing on an HTML canvas. No line of the app changes and nothing is conditionally compiled -
crymble-ui brings a second backend and a build tool, `bin/crymble-web`, which `shards install` puts into your app's
`bin/`. The app runs in the visitor's browser tab only; there is no server side. The apps already running in a
browser are listed at the top.

From your app's root (Linux x86_64 build host; [docs/WEB.md](docs/WEB.md) lists what the toolchain needs):

```bash
bin/crymble-web setup                # once: the WebAssembly toolchain, into ~/.cache/crymble-wasm (a few minutes, ~1 GB)
bin/crymble-web build src/hello.cr   # bin/web/hello/: index.html, hello.wasm, the page's scripts, NOTICES
bin/crymble-web serve hello          # try it: http://127.0.0.1:8765/
```

`bin/crymble-web build` without arguments builds every target in your `shard.yml`; it is quick to compile (-O0), for
trying things out. A site to publish is built with `--release` (LLVM-optimized: several times faster in the browser,
about 40% smaller, about 1.7 times longer to compile). The folder `bin/web/<target>/` is the whole site: copy it to
any static web server. Visitors need a current desktop browser (Chrome, Edge,
Firefox or Safari - WebAssembly exception handling; tested in Chromium and Firefox so far) with a mouse and a keyboard;
files the app saves live in the tab and are gone when it closes. [docs/WEB.md](docs/WEB.md) explains the architecture, the page an app can bring
along, the differences to the desktop, and how the result is checked.
## Documentation

- [Architecture](docs/ARCHITECTURE.md) - DrawPrimitive system, cache policies
- [Layer Rendering](docs/LAYER_RENDERING_ARCHITECTURE.md) - Layer tree, rendering pipeline
- [Rendering Pipelines](docs/RENDERING_PIPELINES.md) - Rendering pipelines, cache validation, widget author guide
- [Reactivity](docs/REACTIVITY.md) - the pull-based, auto-capturing render model
- [Migration](docs/MIGRATION.md) - upgrade notes & breaking changes (Source-backed reactive fields)
- [Testing](docs/TESTING.md) - use-case specs by widget id: the test Driver
- [In a browser](docs/WEB.md) - the web flavour: architecture, building, what differs from the desktop

## License

MIT