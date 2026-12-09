require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/configurable_matrix_adapter"
require "../../src/testing/perf_counters"

# A KEYSTROKE REVEALS THE KEYBOARD POINT: an edit or a caret move by keyboard (typing, Backspace / Delete, the arrows,
# Home / End, a selection, a paste, a line break) brings where the keyboard now acts - a field's caret, not the whole
# field; a grid's cursor cell - into view of every enclosing ScrollView, as a browser does. Once, after the key's frame
# is laid out (a rebuild in it, a line break that grows the field): nothing stands, so a later scroll of any scroller
# is the user's and stays. A keystroke whose point shows scrolls nothing; one that moved and edited nothing (a copy, a
# submit, a modifier, a toggle Space) scrolls nothing; the caret a click places moves no view (the focus a press gives
# files no reveal). All through App's event path (TestRenderer#mouse_down / mouse_up, #deliver of SFML key events).
#
# And a reveal of a view's DIRECT content (a text area that is the view's content) reads the content where it is
# drawn in the view: Tab to it, or a keystroke in it, scrolls by what it needs, not by the view's own position.

private alias KrKeys = CrymbleUI::Testing::Keys
private alias KrKey = SF::Keyboard::Key

private class KrBlock < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# Lays its one child out at a fixed size
private class KrBox < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64, child : CrymbleUI::Widget)
    super()
    add_child(child)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    children.each(&.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@w, @h)), CrymbleUI::Vec2.zero))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private enum KrCase
  VCut       # a field the vertical view cuts at its bottom edge
  HCut       # a field the horizontal view cuts at its right edge
  Lines      # a multi-line field the view cuts below its first lines
  Grid       # an editable grid cell the view cuts
  Nested     # a field cut by an inner view, which an outer view cuts
  Shown      # a field fully shown in a scrolled view
  DirectArea # a multi-line field that IS a view's content, the view below another field
  Rebuilt    # Lines, its field's on_change rebuilding the app
  GridRows   # an editable grid whose rows run past the view's end
  InPopup    # a field in a popup that lies in a view's content (placed in window space)
  PinnedSpan # a grid boxed at 300x120 (it scrolls itself) whose pinned row header spans all its 30 rows
  BareGrid   # an editable grid no view encloses
  ShownGrid  # an editable grid a view shows whole
end

private class KrApp < CrymbleUI::App
  @text = "one\ntwo\nthree\nfour\nfive\nsix"

  def initialize(@case : KrCase)
    super()
  end

  def build : CrymbleUI::Widget
    window("kr", 400, 300) do
      case @case
      in .v_cut?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 270.0))
            text_input(id: "field", width: 200.0) { }
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .h_cut?
        scroll_view(id: "view", direction: CrymbleUI::ScrollDirection::Horizontal) do
          hstack(spacing: 0.0) do
            widget(KrBlock.new(340.0, 40.0))
            text_input("abcdefghijklmnopqrstuvwxyz", id: "field", width: 300.0) { }
            widget(KrBlock.new(400.0, 40.0))
          end
        end
      in .lines?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 230.0))
            text_input("one\ntwo\nthree\nfour\nfive\nsix", id: "field", width: 200.0, multiline: true) { }
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .grid?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 270.0))
            widget(grid)
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .nested?
        scroll_view(id: "outer") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 210.0))
            scroll_view(id: "inner", max_height: 100.0) do
              vstack(spacing: 0.0) do
                widget(KrBlock.new(300.0, 50.0))
                text_input("one\ntwo\nthree\nfour\nfive\nsix", id: "field", width: 200.0, multiline: true) { }
                widget(KrBlock.new(300.0, 200.0))
              end
            end
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .shown?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 100.0))
            text_input("abc", id: "field", width: 200.0) { }
            widget(KrBlock.new(300.0, 600.0))
          end
        end
      in .rebuilt?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 230.0))
            text_input(@text, id: "field", width: 200.0, multiline: true) do |value|
              @text = value
              request_rebuild
            end
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .grid_rows?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 250.0))
            widget(grid(8))
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .in_popup?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 600.0))
            popup(x: 20.0, y: 20.0, width: 200.0) do
              text_input(id: "field", width: 150.0) { }
            end
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .pinned_span?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 250.0))
            widget(KrBox.new(300.0, 120.0, CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 0, 1, 1, 30, 3), id: "m").tap(&.show_rulers=(false))))
            widget(KrBlock.new(300.0, 400.0))
          end
        end
      in .bare_grid?
        vstack(spacing: 0.0) { widget(grid) }
      in .shown_grid?
        scroll_view(id: "view") do
          vstack(spacing: 0.0) do
            widget(KrBlock.new(300.0, 50.0))
            widget(grid)
            widget(KrBlock.new(300.0, 600.0))
          end
        end
      in .direct_area?
        vstack(spacing: 0.0) do
          widget(KrBlock.new(300.0, 50.0))
          text_input(id: "first", width: 200.0) { }
          scroll_view(id: "view", max_height: 100.0) do
            text_input((1..12).map { |i| "line #{i}" }.join('\n'), id: "field", width: 200.0, multiline: true) { }
          end
        end
      end
    end
  end

  # `rows` x 3 text cells, no headers, sized by its lines
  private def grid(rows = 3) : CrymbleUI::VirtualMatrix
    CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(0, 0, 1, 1, rows, 3), id: "m").tap do |m|
      m.shrink_to_content = true
      m.show_rulers = false
    end
  end
end

private def kr_start(c : KrCase) : {CrymbleUI::Testing::TestRenderer, KrApp}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = KrApp.new(c)
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  {renderer, app}
end

# Where `editor` draws its caret, in window space - nil when it draws none
private def kr_caret(editor : CrymbleUI::Widget) : CrymbleUI::Rect?
  return nil unless editor.responds_to?(:caret_rect)
  caret = editor.caret_rect || return nil
  CrymbleUI::Rect.new(editor.to_window(editor.absolute_bounds.position + caret.position), caret.size)
end

# Whether all of `widget` shows - inside every clip above it
private def kr_shown?(widget : CrymbleUI::Widget) : Bool
  whole = widget.viewport_bounds
  shown = widget.visible_bounds || return false
  (shown.width - whole.width).abs < 0.01 && (shown.height - whole.height).abs < 0.01
end

# Whether the whole caret shows - inside every clip above the editor (each enclosing view's viewport, the window)
private def kr_caret_shown?(editor : CrymbleUI::Widget) : Bool
  caret = kr_caret(editor) || return false
  shown = editor.visible_bounds(caret) || return false
  (shown.width - caret.width).abs < 0.01 && (shown.height - caret.height).abs < 0.01
end

private def kr_click(renderer, app, at : CrymbleUI::Vec2) : Nil
  renderer.mouse_down(at.x, at.y)
  renderer.mouse_up(at.x, at.y)
  renderer.settle_rendering(app)
end

# A point in the part of `widget` that shows, `inset` px in from its shown top-left (clamped to the shown part)
private def kr_on_shown(widget : CrymbleUI::Widget, inset : Float64 = 4.0) : CrymbleUI::Vec2
  shown = widget.visible_bounds.not_nil!
  CrymbleUI::Vec2.new(shown.x + Math.min(inset, shown.width / 2), shown.y + Math.min(inset, shown.height / 2))
end

# The keys delivered; then the keyboard point lies inside its holder (Widget#keyboard_point's contract, which a reveal
# relies on: a view that shows the holder whole shows its point)
private def kr_keys(renderer, app, events : Array(LibCSFML::Event)) : Nil
  renderer.deliver(app, events)
  return unless (holder = CrymbleUI::Widget.focus_manager.focused_widget) && (point = holder.keyboard_point)
  inside = point.x >= 0.0 && point.y >= 0.0 && point.x + point.width <= holder.bounds.width &&
           point.y + point.height <= holder.bounds.height
  {holder.class, point, holder.bounds.size, inside}.should eq({holder.class, point, holder.bounds.size, true})
end

# The user's wheel over `widget`'s shown part: `notches` positive scrolls back towards the start
private def kr_wheel(renderer, app, widget : CrymbleUI::Widget, notches : Float64) : Nil
  app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, notches), kr_on_shown(widget))
  renderer.settle_rendering(app)
end

private def kr_tap(key : KrKey, shift = false, control = false) : Array(LibCSFML::Event)
  [KrKeys.pressed(key, control: control, shift: shift)]
end

describe "a keystroke in a field the view cuts" do
  it "scrolls a vertical view so the typed character's caret shows; the click moved nothing" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    shown = field.visible_bounds.not_nil!
    (shown.height < field.bounds.height).should be_true # instrument: the view cuts the field
    kr_click(renderer, app, kr_on_shown(field))
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # the click's caret moved no view
    kr_caret_shown?(field).should be_false              # instrument: the caret is in the cut part
    kr_keys(renderer, app, KrKeys.typed("a"))
    field.value.should eq("a")
    kr_caret_shown?(field).should be_true
    kr_keys(renderer, app, kr_tap(KrKey::Backspace)) # an edit whose caret shows scrolls nothing
    field.value.should eq("")
    offset = view.scroll_offset
    kr_caret_shown?(field).should be_true
    kr_keys(renderer, app, KrKeys.typed("bc"))
    view.scroll_offset.should eq(offset)
  end

  it "scrolls a vertical view to the caret a paste (Ctrl+V) moved" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_caret_shown?(field).should be_false # instrument: the caret is in the cut part
    CrymbleUI::Widget.clipboard.text = "pasted"
    kr_keys(renderer, app, kr_tap(KrKey::V, control: true))
    field.value.should eq("pasted")
    kr_caret_shown?(field).should be_true
    view.scroll_offset.y.should be > 0.0
  end

  it "scrolls a horizontal view to the caret End moved into the cut part, and back for Home" do
    renderer, app = kr_start(KrCase::HCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    shown = field.visible_bounds.not_nil!
    (shown.width < field.bounds.width).should be_true # instrument: the view cuts the field
    kr_click(renderer, app, kr_on_shown(field))
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # the click moved no view
    kr_keys(renderer, app, kr_tap(KrKey::Home))
    field.cursor_pos.should eq(0)
    kr_caret_shown?(field).should be_true              # instrument: the field's start shows...
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # ...so Home scrolled nothing
    kr_keys(renderer, app, kr_tap(KrKey::End))
    field.cursor_pos.should eq(field.value.size)
    kr_caret_shown?(field).should be_true
    view.scroll_offset.x.should be > 0.0
    kr_keys(renderer, app, kr_tap(KrKey::Home))
    kr_caret_shown?(field).should be_true
  end

  it "scrolls the view to a multi-line field's caret line, also to a line its break adds" do
    renderer, app = kr_start(KrCase::Lines)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, kr_tap(KrKey::Up) * 5)
    field.cursor_pos.should be <= field.value.index!('\n') # on the first line, which shows
    kr_caret_shown?(field).should be_true
    kr_keys(renderer, app, kr_tap(KrKey::Down) * 5)
    field.cursor_pos.should be > field.value.rindex!('\n') # on the last line, which the view cut
    kr_caret_shown?(field).should be_true
    kr_keys(renderer, app, kr_tap(KrKey::End) + kr_tap(KrKey::Enter, shift: true) + kr_tap(KrKey::Enter, shift: true) +
                           KrKeys.typed("eight"))
    field.value.should end_with("six\n\neight")
    kr_caret_shown?(field).should be_true
  end

  it "scrolls the view to the caret of the grid cell typed into" do
    renderer, app = kr_start(KrCase::Grid)
    view = app.find("view").as(CrymbleUI::ScrollView)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    (m.visible_bounds.not_nil!.height < m.bounds.height).should be_true # instrument: the view cuts the grid
    kr_click(renderer, app, kr_on_shown(m, 30.0))
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
    kr_keys(renderer, app, KrKeys.typed("x"))
    editor = m.proxy_focused_widget.not_nil!
    editor.as(CrymbleUI::TextInput).value.should eq("x") # the keys went to the clicked cell's editor
    kr_caret_shown?(editor).should be_true
  end

  it "scrolls each enclosing view as needed (an inner view the outer one cuts)" do
    renderer, app = kr_start(KrCase::Nested)
    outer = app.find("outer").as(CrymbleUI::ScrollView)
    inner = app.find("inner").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    (field.viewport_bounds.bottom > inner.viewport_bounds.bottom).should be_true # instrument: the inner view cuts it
    (inner.visible_bounds.not_nil!.height < inner.bounds.height).should be_true # ...and the outer view the inner
    kr_click(renderer, app, kr_on_shown(field))
    {outer.scroll_offset, inner.scroll_offset}.should eq({CrymbleUI::Vec2.zero, CrymbleUI::Vec2.zero})
    kr_keys(renderer, app, kr_tap(KrKey::Up) * 5) # the click left the caret at the end: to the first line, shown
    {outer.scroll_offset, inner.scroll_offset}.should eq({CrymbleUI::Vec2.zero, CrymbleUI::Vec2.zero})
    kr_keys(renderer, app, kr_tap(KrKey::Down) * 5) # the caret on the last line, past both views' ends
    kr_caret_shown?(field).should be_true
    inner.scroll_offset.y.should be > 0.0
    outer.scroll_offset.y.should be > 0.0
  end
end

describe "a keystroke whose caret shows" do
  it "scrolls nothing - the edits, the arrows, Home and End" do
    renderer, app = kr_start(KrCase::Shown)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    view.scroll_offset = CrymbleUI::Vec2.new(0.0, 60.0) # the user's scroll: the field shows, 40 px down
    renderer.settle_rendering(app)
    kr_click(renderer, app, kr_on_shown(field))
    kr_caret_shown?(field).should be_true # instrument
    kr_keys(renderer, app, KrKeys.typed("de") + kr_tap(KrKey::Backspace) + kr_tap(KrKey::Left) +
                           kr_tap(KrKey::Delete) + kr_tap(KrKey::Home) + kr_tap(KrKey::End))
    field.value.should eq("abc") # instrument: the keys were the field's
    view.scroll_offset.should eq(CrymbleUI::Vec2.new(0.0, 60.0))
  end
end

describe "a reveal of a view's direct content" do
  it "Tab to it scrolls nothing when its start shows" do
    renderer, app = kr_start(KrCase::DirectArea)
    view = app.find("view").as(CrymbleUI::ScrollView)
    first = app.find("first").as(CrymbleUI::TextInput)
    field = app.find("field").as(CrymbleUI::TextInput)
    (field.bounds.height > view.bounds.height).should be_true # instrument: taller than the view - shown from its start
    kr_click(renderer, app, kr_on_shown(first))
    kr_keys(renderer, app, kr_tap(KrKey::Tab))
    field.focused?.should be_true # instrument: Tab reached the view's content
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
  end

  it "a keystroke scrolls it by what its caret needs: the caret line at the viewport's end" do
    renderer, app = kr_start(KrCase::DirectArea)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
    kr_keys(renderer, app, kr_tap(KrKey::Up) * 11)
    field.cursor_pos.should be <= field.value.index!('\n') # instrument: on the first line
    kr_keys(renderer, app, kr_tap(KrKey::Down) * 7)
    caret = kr_caret(field).not_nil!
    kr_caret_shown?(field).should be_true
    caret.bottom.should be_close(view.visible_bounds.not_nil!.bottom, 0.5) # no further than the caret needs
  end
end

describe "a keystroke's reveal is served once, after its frame is laid out" do
  # A standing request for the caret, read through every scroller between the view and the caret, would follow the
  # inner view's scroll: the outer view moved by itself (measured 26 -> 45 on a standing request).
  it "a later scroll of an inner view leaves the outer view where it is" do
    renderer, app = kr_start(KrCase::Nested)
    outer = app.find("outer").as(CrymbleUI::ScrollView)
    inner = app.find("inner").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, kr_tap(KrKey::Up) * 5 + kr_tap(KrKey::Down) * 5) # first line, then last (the click left it at the end)
    kr_caret_shown?(field).should be_true # instrument: both views scrolled to the caret
    shown = outer.scroll_offset
    (shown.y > 0.0 && inner.scroll_offset.y > 0.0).should be_true # instrument
    inner.scroll_offset = CrymbleUI::Vec2.zero # the user scrolls the inner view back
    renderer.settle_rendering(app)
    inner.scroll_offset.should eq(CrymbleUI::Vec2.zero)
    outer.scroll_offset.should eq(shown)
  end

  it "the user's wheel after a keystroke stands until the next keystroke" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, KrKeys.typed("a"))
    kr_caret_shown?(field).should be_true # instrument: the view scrolled to the caret
    kr_wheel(renderer, app, view, 10.0)
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # the wheel went back to the start...
    renderer.settle_rendering(app)
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # ...and stays there
    kr_caret_shown?(field).should be_false
    kr_keys(renderer, app, KrKeys.typed("b"))
    field.value.should eq("ab")
    kr_caret_shown?(field).should be_true # the next keystroke reveals again
  end

  it "a field whose change rebuilds the app shows the caret on the line its break adds" do
    renderer, app = kr_start(KrCase::Rebuilt)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, kr_tap(KrKey::Up) * 5 + kr_tap(KrKey::Down) * 5) # first line, then last (the click left it at the end)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_caret_shown?(field).should be_true # instrument: on the last line, revealed
    rebuilds = CrymbleUI::App.rebuild_count
    kr_keys(renderer, app, kr_tap(KrKey::Enter, shift: true) + kr_tap(KrKey::Enter, shift: true))
    (CrymbleUI::App.rebuild_count > rebuilds).should be_true # instrument: the keystrokes rebuilt the app
    field = app.find("field").as(CrymbleUI::TextInput)
    field.value.should end_with("six\n\n")
    kr_caret_shown?(field).should be_true
  end
end

describe "a keystroke that moves and edits nothing scrolls nothing" do
  it "a copy, a cut of nothing, a submit, Ctrl+S, a bare modifier: the caret stays in the cut part" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_caret_shown?(field).should be_false # instrument: the caret is in the cut part
    [kr_tap(KrKey::C, control: true), kr_tap(KrKey::Insert, control: true), kr_tap(KrKey::X, control: true),
     kr_tap(KrKey::Enter), kr_tap(KrKey::S, control: true), kr_tap(KrKey::LShift), kr_tap(KrKey::LControl)].each do |key|
      kr_keys(renderer, app, key)
      view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
    end
    field.value.should eq("") # instrument: nothing was edited
  end

  it "a Space that toggles (toggle_on_space) and inserts nothing" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    field.toggle_on_space = true
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, KrKeys.typed(" "))
    field.value.should eq("") # instrument: the Space toggled, it inserted nothing
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
  end
end

describe "a keystroke into the cut part reveals" do
  it "a Shift+arrow that extends the selection, and a Delete there, after the user scrolled the caret away" do
    renderer, app = kr_start(KrCase::HCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, kr_tap(KrKey::Home) + kr_tap(KrKey::End))
    view.scroll_offset = CrymbleUI::Vec2.zero # the user scrolls back
    renderer.settle_rendering(app)
    kr_caret_shown?(field).should be_false # instrument: the caret is in the cut part again
    kr_keys(renderer, app, kr_tap(KrKey::Left, shift: true))
    field.has_selection?.should be_true # instrument
    kr_caret_shown?(field).should be_true
    view.scroll_offset = CrymbleUI::Vec2.zero
    renderer.settle_rendering(app)
    kr_caret_shown?(field).should be_false # instrument
    kr_keys(renderer, app, kr_tap(KrKey::Delete))
    field.value.should eq("abcdefghijklmnopqrstuvwxy") # the selection deleted
    kr_caret_shown?(field).should be_true
  end
end

describe "a keystroke in a grid in a view reveals the cursor cell" do
  it "an arrow into a row the view cuts shows that cell" do
    renderer, app = kr_start(KrCase::GridRows)
    view = app.find("view").as(CrymbleUI::ScrollView)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    kr_click(renderer, app, kr_on_shown(m, 6.0))
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # instrument: the click moved nothing
    m.cursor_rc.should eq({0, 0})                       # instrument
    kr_keys(renderer, app, kr_tap(KrKey::Down) * 2)
    m.cursor_rc.should eq({2, 0})
    kr_shown?(m.proxy_focused_widget.not_nil!).should be_true # the cursor cell shows
    view.scroll_offset.y.should be > 0.0
  end

  it "Escape that parks a typed cell leaves the view where it shows" do
    renderer, app = kr_start(KrCase::GridRows)
    view = app.find("view").as(CrymbleUI::ScrollView)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    kr_click(renderer, app, kr_on_shown(m, 6.0))
    kr_keys(renderer, app, kr_tap(KrKey::Down) + KrKeys.typed("x"))
    editor = m.proxy_focused_widget.not_nil!.as(CrymbleUI::TextInput)
    editor.value.should eq("x")              # instrument: typed into the second row's cell
    kr_caret_shown?(editor).should be_true # instrument: revealed
    shown = view.scroll_offset
    kr_keys(renderer, app, kr_tap(KrKey::Escape))
    editor.draws_edit_caret?.should be_false # instrument: parked
    view.scroll_offset.should eq(shown)
  end

  it "a keystroke declined in the grid scrolls nothing" do
    renderer, app = kr_start(KrCase::GridRows)
    view = app.find("view").as(CrymbleUI::ScrollView)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    kr_click(renderer, app, kr_on_shown(m, 6.0))
    kr_keys(renderer, app, kr_tap(KrKey::Up) + kr_tap(KrKey::C, control: true) + kr_tap(KrKey::LShift))
    m.cursor_rc.should eq({0, 0}) # instrument: Up at the first row moves nothing
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
  end
end

describe "a keystroke in a popup that lies in a view's content" do
  # A popup places itself in window space: no view above it moves it, so none reveals what is in it (the walk stops
  # at the overlay, as Widget#to_window's does). Read through the content, its field would scroll the view to where
  # the popup's place would be were it content.
  it "scrolls no view" do
    renderer, app = kr_start(KrCase::InPopup)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    view.scroll_offset = CrymbleUI::Vec2.new(0.0, 300.0) # the user's scroll
    renderer.settle_rendering(app)
    kr_caret_shown?(field).should be_false # instrument: no caret before the click
    kr_click(renderer, app, kr_on_shown(field))
    field.focused?.should be_true # instrument: the popup's field took the keyboard
    kr_keys(renderer, app, KrKeys.typed("a"))
    field.value.should eq("a")
    kr_caret_shown?(field).should be_true # instrument: the popup shows it where it is
    view.scroll_offset.should eq(CrymbleUI::Vec2.new(0.0, 300.0))
  end
end

describe "a keystroke's reveal, more ways to it" do
  it "Tab that moves a grid's cursor cell into the part the view cuts shows that cell" do
    renderer, app = kr_start(KrCase::GridRows)
    view = app.find("view").as(CrymbleUI::ScrollView)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    kr_click(renderer, app, kr_on_shown(m, 6.0))
    kr_keys(renderer, app, kr_tap(KrKey::Tab) * 7)
    m.cursor_rc.should eq({2, 1}) # instrument: Tab round-robins the grid's cursor
    kr_shown?(m.proxy_focused_widget.not_nil!).should be_true
    view.scroll_offset.y.should be > 0.0
  end

  it "a wheel after the keystroke, before its frame, stands" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, KrKeys.typed("a"))
    (view.scroll_offset.y > 0.0).should be_true # instrument: revealed
    CrymbleUI::Widget.focus_manager.type_char('b', app) # one batch: the key, then the user's wheel
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, 10.0), kr_on_shown(view))
    renderer.settle_rendering(app)
    field.value.should eq("ab")
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
  end

  it "a forward Delete that edits where the caret stands, after the user scrolled it away" do
    renderer, app = kr_start(KrCase::HCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, kr_tap(KrKey::Home) + kr_tap(KrKey::End) + kr_tap(KrKey::Left))
    view.scroll_offset = CrymbleUI::Vec2.zero # the user scrolls back
    renderer.settle_rendering(app)
    kr_caret_shown?(field).should be_false # instrument
    kr_keys(renderer, app, kr_tap(KrKey::Delete))
    field.value.should eq("abcdefghijklmnopqrstuvwxy") # instrument: the caret did not move, the text changed
    kr_caret_shown?(field).should be_true
  end

  it "an arrow onto a pinned span the grid shows a slice of reveals the slice it paints" do
    renderer, app = kr_start(KrCase::PinnedSpan)
    m = app.find("m").as(CrymbleUI::VirtualMatrix)
    kr_click(renderer, app, kr_on_shown(m, 6.0).tap { |at| break CrymbleUI::Vec2.new(m.viewport_bounds.x + 150.0, at.y) })
    m.cursor_rc[1].should be > 0 # instrument: a data cell
    kr_keys(renderer, app, kr_tap(KrKey::Down) * 20)
    m.scroll_offset.y.should be > 200.0 # instrument: the grid scrolled itself far into the span
    kr_keys(renderer, app, kr_tap(KrKey::Left) * 3)
    m.cursor_rc[1].should eq(0) # instrument: on the row header, one span over all the rows
    painted = m.painted_rect(m.get_bounding_box(m.cursor_rc), pitch: false).not_nil!
    at = m.to_window(m.absolute_bounds.position + painted.position)
    window_rect = CrymbleUI::Rect.new(at, painted.size)
    shown = m.visible_bounds(window_rect).not_nil!
    {shown.width, shown.height}.should eq({window_rect.width, window_rect.height})
  end
end

describe "a pointer gesture after a keystroke, before its frame, stands" do
  # One batch: the key, then a press on the view's scrollbar track (a page) or a thumb drag's move. The reveal the key
  # asked for is not served - it would pull the view back to the caret (measured: 275 against the page's 289).
  it "a press on the scrollbar track" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, KrKeys.typed("a"))
    revealed = view.scroll_offset
    (revealed.y > 0.0).should be_true # instrument: revealed
    at = CrymbleUI::Vec2.new(view.viewport_bounds.right - 3.0, 200.0) # the track, below the thumb
    CrymbleUI::Widget.focus_manager.type_char('b', app)
    app.handle_mouse_down(at)
    app.handle_mouse_up(at)
    paged = view.scroll_offset
    (paged.y > revealed.y).should be_true # instrument: the track press paged down
    renderer.settle_rendering(app)
    field.value.should eq("ab")
    view.scroll_offset.should eq(paged)
  end

  it "a thumb drag's move" do
    renderer, app = kr_start(KrCase::VCut)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    kr_click(renderer, app, kr_on_shown(field))
    kr_keys(renderer, app, KrKeys.typed("a"))
    revealed = view.scroll_offset
    thumb = CrymbleUI::Vec2.new(view.viewport_bounds.right - 3.0, view.viewport_bounds.y + 20.0)
    app.handle_mouse_down(thumb)
    renderer.settle_rendering(app)
    CrymbleUI::Widget.focus_manager.type_char('b', app)
    app.handle_mouse_move(thumb + CrymbleUI::Vec2.new(0.0, 100.0))
    dragged = view.scroll_offset
    (dragged.y > revealed.y).should be_true # instrument: the drag moved the view
    renderer.settle_rendering(app)
    field.value.should eq("ab")
    view.scroll_offset.should eq(dragged)
    app.handle_mouse_up(thumb + CrymbleUI::Vec2.new(0.0, 100.0))
  end
end

# What a character typed through the key path (FocusManager#handle_text_input, as the scorecard types) and its frame
# cost: the bytes this fiber asked the GC for. `drop`: its reveal dropped before the frame. Then
# the frame settled and the character taken back (Backspace), so the next call starts where this one did.
private def kr_typed_cost(counters, renderer, app, drop : Bool) : Int64
  fm = CrymbleUI::Widget.focus_manager
  bytes = counters.measure do
    fm.handle_text_input('x')
    fm.drop_keyboard_reveal if drop
    renderer.render_frame(app)
  end.gc_bytes
  renderer.settle_rendering(app)
  fm.handle_key_down(KrKey::Backspace, false, false)
  renderer.settle_rendering(app)
  bytes
end

# Whether a ScrollView lies above `widget`
private def kr_in_view?(widget : CrymbleUI::Widget) : Bool
  node = widget.parent
  while node
    return true if node.is_a?(CrymbleUI::ScrollView)
    node = node.parent
  end
  false
end

# WHAT A KEYSTROKE COSTS: a key's reveal asks where the keyboard acts only of a view that does not show its widget
# whole - so a character typed where it shows costs what it did before keystrokes revealed (the bytes of its frame
# with the reveal dropped), and a key that moves nothing adds nothing to the widget's own handling. Counted on a
# pinned fiber (PerfCounters' gc_bytes: exactly what this thread asked the GC for), never timed.
describe "what a keystroke costs" do
  {KrCase::BareGrid, KrCase::Shown, KrCase::ShownGrid}.each do |c|
    it "a character typed where it shows costs its frame what that frame costs without a reveal (#{c})" do
      CrymbleUI.on_gui_thread do
        renderer, app = kr_start(c)
        target = app.find(c.shown? ? "field" : "m").not_nil!
        kr_in_view?(target).should eq(!c.bare_grid?) # instrument: a view encloses it, or none
        kr_shown?(target).should be_true             # instrument: all of it shows
        kr_click(renderer, app, kr_on_shown(target, c.shown? ? 4.0 : 30.0))
        kr_keys(renderer, app, kr_tap(KrKey::End) + kr_tap(KrKey::Left)) if c.shown? # the caret inside the text: ab|c
        editor = -> { target.as?(CrymbleUI::VirtualMatrix).try(&.proxy_focused_widget) || target }
        offset = app.find("view").try(&.as(CrymbleUI::ScrollView).scroll_offset)
        counters = CrymbleUI::Testing::PerfCounters.open
        3.times { kr_typed_cost(counters, renderer, app, drop: false) } # every cache the character meets made
        before = editor.call.as(CrymbleUI::TextInput).value
        rounds = (0...16).map { |i| kr_typed_cost(counters, renderer, app, drop: i.even?) }
        counters.close
        dropped, revealed = rounds.each_slice(2).to_a.transpose
        # A frame's bytes now and then hold more than the keystroke's (what the frame grows, in either arm): the
        # keystroke's own are the fewest, the most rounds' (the instrument)
        common = dropped.min
        dropped.count(common).should be >= dropped.size // 2
        revealed.min.should eq(common)
        app.find("view").try(&.as(CrymbleUI::ScrollView).scroll_offset).should eq(offset) # nothing scrolled
        editor.call.as(CrymbleUI::TextInput).value.should eq(before) # instrument: each character went to it, taken back
      end
    end
  end

  it "a key that moves and edits nothing adds nothing to the field's own handling of it" do
    CrymbleUI.on_gui_thread do
      renderer, app = kr_start(KrCase::Shown)
      field = app.find("field").as(CrymbleUI::TextInput)
      kr_click(renderer, app, kr_on_shown(field))
      fm = CrymbleUI::Widget.focus_manager
      fm.focused_widget.should be(field) # instrument: the field holds the keyboard
      counters = CrymbleUI::Testing::PerfCounters.open
      {KrKey::C, KrKey::Insert, KrKey::LShift}.each do |key|
        control = !key.l_shift?
        field.on_key_down(key, control, false) # whatever it makes once, made
        own = counters.measure { field.on_key_down(key, control, false) }.gc_bytes
        counters.measure { fm.handle_key_down(key, control, false) }.gc_bytes.should eq(own)
      end
      counters.close
      field.value.should eq("abc") # instrument: nothing was edited
    end
  end
end
