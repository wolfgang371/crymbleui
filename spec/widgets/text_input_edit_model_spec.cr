require "../spec_helper"
require "../../src/testing/driver"
require "../../src/widgets/virtual_matrix"

# The TextInput edit model: one user edit gives ONE change notification carrying the final value (and one write
# of a bound value); the field's size follows its line count, whoever wrote the value; Enter accepts and leaves a
# standalone field's caret where it was (the proxy teardown is the grid's, not the field's); a parked field's
# caret is its end.
#
# Every edit entry point is driven through the Driver (keys and typing as SFML delivers them, to a DSL app that
# builds new instances), and read where the user or the app sees it: the app's callbacks, its bound Source, the
# laid-out field and the sibling below it, the caret the field paints.

private SPACING = 6.0

private class EditApp < CrymbleUI::App
  getter events = [] of {String, String} # {event, value} of field "f"
  getter changes = [] of String          # on_change of field "g"
  getter bound = CrymbleUI::Source(String).new("")
  property seed = ""
  property mode = CrymbleUI::TextInputMode::FullEdit
  property expanded = false # "b" inside hstack { expanded { } }: measured loose, laid out tight
  property gone = false     # "f" left out of the build
  property bound_mode = CrymbleUI::TextInputMode::FullEdit
  property clear_on_submit = false # "f"'s Submit clears it, as a command or search box does
  getter seen = [] of {Int32, Bool} # "f"'s caret and whether it had a selection, as each Change saw them

  def build : CrymbleUI::Widget
    window("W", 600, 400) do
      vstack(spacing: SPACING) do
        unless @gone
          text_input(id: "f", value: @seed, multiline: true, mode: @mode,
            on_event: ->(v : String, e : CrymbleUI::TextInputEvent) { on_f(v, e); nil })
        end
        text_input(id: "g", value: @seed) { |v| @changes << v }
        if @expanded
          hstack(id: "row") { expanded { text_input(id: "b", bind: @bound, multiline: true, mode: @bound_mode) } }
        else
          text_input(id: "b", bind: @bound, multiline: true, mode: @bound_mode)
        end
        text("tail", id: "tail")
      end
    end
  end

  private def on_f(v : String, e : CrymbleUI::TextInputEvent) : Nil
    @events << {e.to_s, v}
    if e.change?
      f = find("f").as(CrymbleUI::TextInput)
      @seen << {f.cursor_pos, f.has_selection?}
    end
    find("f").as(CrymbleUI::TextInput).value = "" if e.submit? && @clear_on_submit
  end
end

private def edit_app(seed = "", mode = CrymbleUI::TextInputMode::FullEdit, expanded = false) : {CrymbleUI::Testing::Driver, EditApp}
  app = EditApp.new
  app.seed = seed
  app.mode = mode
  app.expanded = expanded
  {CrymbleUI::Testing::Driver.new(app, 600, 400), app}
end

private def field(ui, id : String) : CrymbleUI::TextInput
  ui.find(id).as(CrymbleUI::TextInput)
end

# The field is laid out at the height of the lines it holds, and what follows it moved with it - asserted with the
# line count, so a height that only happens to match a one-line field cannot pass for a multi-line one.
private def holds_lines(ui, id : String, lines : Int32, below : String) : Nil
  ui.settle
  input = field(ui, id)
  CrymbleUI::TextLines.of(input.value).line_count.should eq lines
  input.bounds.height.should eq CrymbleUI::TextInput.content_height_for(input.value, input.font_size, input.padding)
  (ui.find(below).absolute_bounds.y - input.absolute_bounds.bottom).should eq SPACING
end

# Does the field paint its caret, where caret_rect says it is? (the primitives the renderer draws from)
private def paints_caret?(input : CrymbleUI::TextInput) : Bool
  caret = input.caret_rect || return false
  input.get_primitives(input.bounds).any? { |p| p.is_a?(CrymbleUI::FillRect) && p.bounds == caret }
end

private def changes_of(app : EditApp) : Array(String)
  app.events.select { |e| e[0] == "Change" }.map(&.[1])
end

private def layout_marks_of(&) : UInt64
  CrymbleUI::Widget::Counters.layout_marks = 0_u64
  yield
  CrymbleUI::Widget::Counters.layout_marks
end

describe "TextInput edit model" do
  describe "one edit, one change notification with the final value" do
    it "typing notifies each character once (control)" do
      ui, app = edit_app
      ui.type("f", "abc")
      changes_of(app).should eq ["a", "ab", "abc"]
    end

    it "typing over a selection notifies once, with the replaced value" do
      ui, app = edit_app("hello")
      ui.press("Ctrl+A", on: "g")
      ui.type("x")
      app.changes.should eq ["x"]
    end

    it "a typed space replaces a selection, as any character does (its key press, as SFML sends it, first)" do
      ui, app = edit_app("hello")
      ui.press("Ctrl+A", on: "g")
      keys = CrymbleUI::Testing::Keys
      ui.keys([keys.pressed(SF::Keyboard::Key::Space), keys.text(' '), keys.released(SF::Keyboard::Key::Space)])
      app.changes.should eq [" "]
    end

    it "a change callback sees the edit done: the caret after the new text, no selection" do
      ui, app = edit_app("hello")
      ui.press("Ctrl+A", on: "f")
      ui.type("xy")
      app.seen.should eq [{1, false}, {2, false}]
    end

    it "typing over a selection writes a bound value once" do
      ui, app = edit_app
      app.bound.set("hello")
      ui.press("Ctrl+A", on: "b")
      before = app.bound.version
      ui.type("x")
      app.bound.get.should eq "x"
      (app.bound.version - before).should eq 1
    end

    it "pasting over a selection notifies once, with the pasted value" do
      ui, app = edit_app("hello")
      CrymbleUI::Widget.clipboard.text = "zz"
      ui.press("Ctrl+A", on: "g")
      ui.press("Ctrl+V")
      app.changes.should eq ["zz"]
    end

    {"Alt+Enter", "Ctrl+Enter", "Shift+Enter"}.each do |chord|
      it "a line break (#{chord}) over a selection notifies once" do
        ui, app = edit_app("hello")
        ui.press("Ctrl+A", on: "f")
        ui.press(chord)
        changes_of(app).should eq ["\n"]
      end
    end

    it "typing into a parked QuickEntry field replaces its value with one notification" do
      ui, app = edit_app("a\nb", CrymbleUI::TextInputMode::QuickEntry)
      ui.type("f", "x")
      changes_of(app).should eq ["x"]
      holds_lines(ui, "f", 1, below: "g")
    end

    it "Backspace and Delete over a selection, cut, a single Backspace and Delete each notify once (control)" do
      ui, app = edit_app("hello")
      ui.press("Ctrl+A", on: "g")
      ui.press("Backspace")
      app.changes.should eq [""]

      ui, app = edit_app("hello")
      ui.press("Ctrl+A", on: "g")
      ui.press("Delete")
      app.changes.should eq [""]

      ui, app = edit_app("hello")
      ui.press("Ctrl+A", on: "g")
      ui.press("Ctrl+X")
      app.changes.should eq [""]
      CrymbleUI::Widget.clipboard.text.should eq "hello"

      ui, app = edit_app("hello")
      ui.press("Backspace", on: "g")
      ui.press("Home")
      ui.press("Delete")
      app.changes.should eq ["hell", "ell"]
    end

    it "an edit that changes nothing notifies nothing (control)" do
      ui, app = edit_app("")
      ui.press("Backspace", on: "g")
      ui.press("Delete")
      CrymbleUI::Widget.clipboard.text = "\r\n" # sanitises to nothing
      ui.press("Ctrl+V")
      app.changes.should be_empty
    end

    it "an editing key that changes nothing still opens a parked field for typing: its caret shows (control)" do
      ui, app = edit_app("", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Backspace", on: "f")
      ui.settle
      paints_caret?(field(ui, "f")).should be_true
      changes_of(app).should be_empty
    end

    it "Escape tells the app the value it went back to, before it cancels" do
      ui, app = edit_app("hi")
      ui.type("f", "abc")
      ui.press("Escape")
      field(ui, "f").value.should eq "hi"
      app.events.last(3).should eq [{"Change", "hi"}, {"Cancel", "hi"}, {"Blur", "hi"}] # a standalone field lets go
    end

    it "Escape puts a bound app value back (control: the bound Source IS the value)" do
      ui, app = edit_app
      app.bound.set("hi")
      ui.press("End", on: "b")
      ui.type("abc")
      app.bound.get.should eq "hiabc"
      ui.press("Escape")
      app.bound.get.should eq "hi"
      app.request_rebuild
      ui.settle
      field(ui, "b").value.should eq "hi" # the next build shows what the app holds
    end

    it "Escape with nothing typed notifies no change (control)" do
      ui, app = edit_app("hi")
      ui.press("End", on: "f")
      ui.press("Escape")
      changes_of(app).should be_empty
      app.events.map(&.[0]).should eq ["Cancel", "Blur"]
    end

    it "Escape in a QuickEntry field tells the app and parks it again: the next character replaces" do
      ui, app = edit_app("old", CrymbleUI::TextInputMode::QuickEntry)
      ui.type("f", "ne")
      ui.press("Escape")
      field(ui, "f").value.should eq "old"
      ui.type("Y")
      field(ui, "f").value.should eq "Y"
      changes_of(app).should eq ["n", "ne", "old", "Y"]
    end

    it "Escape on a parked field keeps what the app wrote there: it has nothing to abort" do
      ui, app = edit_app
      app.bound_mode = CrymbleUI::TextInputMode::QuickEntry
      app.request_rebuild
      ui.settle
      app.bound.set("old")
      ui.press("End", on: "b") # focused, parked (QuickEntry declines End)
      app.bound.set("app")
      ui.press("Escape")
      app.bound.get.should eq "app"
    end

    it "Escape on a field the user has not edited keeps what the app wrote there" do
      ui, app = edit_app("hi")
      ui.press("End", on: "f")
      field(ui, "f").value = "app"
      ui.press("Escape")
      field(ui, "f").value.should eq "app"
      app.events.map(&.[0]).should eq ["Cancel", "Blur"]
    end

    it "Escape on a field opened for editing by Enter, with nothing typed, keeps what the app wrote there" do
      ui, app = edit_app("hi", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Enter", on: "f") # full edit of the value, nothing typed
      field(ui, "f").value = "app"
      ui.press("Escape")
      field(ui, "f").value.should eq "app"
      changes_of(app).should be_empty
    end

    it "Escape after the user's edit goes back to the value before it, whatever the app wrote since, and says so" do
      ui, app = edit_app("hi")
      ui.type("f", "x")
      field(ui, "f").value = "app"
      ui.press("Escape")
      field(ui, "f").value.should eq "hi"
      app.events.last(3).should eq [{"Change", "hi"}, {"Cancel", "hi"}, {"Blur", "hi"}]
    end
  end

  describe "a parked field: its caret is its end" do
    # A QuickEntry field opened by Enter, its caret moved to "Ali|ce", then parked again by Escape with nothing
    # changed: the caret it holds is stale.
    stale = ->(ui : CrymbleUI::Testing::Driver) {
      ui.press("Enter", on: "f")
      ui.press("Left")
      ui.press("Left")
      ui.press("Escape")
      nil
    }

    it "Shift+Left selects from its end" do
      ui, _ = edit_app("Alice", CrymbleUI::TextInputMode::QuickEntry)
      stale.call(ui)
      ui.press("Shift+Left")
      ui.type("X")
      field(ui, "f").value.should eq "AlicX"
    end

    it "a double-click opens it for editing at its end" do
      ui, _ = edit_app("Alice", CrymbleUI::TextInputMode::QuickEntry)
      stale.call(ui)
      at = field(ui, "f").viewport_bounds.center
      2.times { ui.app.handle_mouse_down(at); ui.app.handle_mouse_up(at) } # the App's mouse path, one instant
      ui.type("X")
      field(ui, "f").value.should eq "AliceX"
    end

    it "a character typed for the user (insert_char) goes at its end" do
      ui, _ = edit_app("Alice", CrymbleUI::TextInputMode::QuickEntry)
      stale.call(ui)
      field(ui, "f").insert_char('X')
      field(ui, "f").value.should eq "AliceX"
    end

    it "Shift+Right opens it for typing: its caret shows" do
      ui, _ = edit_app("Alice", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Shift+Right", on: "f")
      ui.settle
      paints_caret?(field(ui, "f")).should be_true
    end

    it "Ctrl+A then a line break replaces the value with the break, one notification" do
      ui, app = edit_app("hello", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Ctrl+A", on: "f")
      ui.press("Alt+Enter")
      field(ui, "f").value.should eq "\n"
      changes_of(app).should eq ["\n"]
    end

    it "Ctrl+A then Backspace empties it, one notification (control)" do
      ui, app = edit_app("hello", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Ctrl+A", on: "f")
      ui.press("Backspace")
      field(ui, "f").value.should eq ""
      changes_of(app).should eq [""]
    end
  end

  describe "the field's size follows its line count" do
    it "a line break grows it (control)" do
      ui, _ = edit_app("a")
      holds_lines(ui, "f", 1, below: "g")
      ui.press("End", on: "f")
      ui.press("Alt+Enter")
      holds_lines(ui, "f", 2, below: "g")
    end

    it "Backspace over a line break shrinks it" do
      ui, _ = edit_app("a\n")
      holds_lines(ui, "f", 2, below: "g")
      ui.press("Ctrl+End", on: "f")
      ui.press("Backspace")
      holds_lines(ui, "f", 1, below: "g")
    end

    it "a parked field's Backspace takes its last character, a break too, and shrinks it" do
      ui, app = edit_app("ab\n", CrymbleUI::TextInputMode::QuickEntry)
      holds_lines(ui, "f", 2, below: "g")
      ui.press("Backspace", on: "f")
      changes_of(app).should eq ["ab"]
      holds_lines(ui, "f", 1, below: "g")
    end

    it "Delete over a line break shrinks it" do
      ui, _ = edit_app("a\nb")
      holds_lines(ui, "f", 2, below: "g")
      ui.press("Ctrl+Home", on: "f")
      ui.press("Right")
      ui.press("Delete")
      holds_lines(ui, "f", 1, below: "g")
    end

    it "a three-line paste grows it" do
      ui, _ = edit_app("a")
      CrymbleUI::Widget.clipboard.text = "x\ny\nz"
      ui.press("End", on: "f")
      ui.press("Ctrl+V")
      holds_lines(ui, "f", 3, below: "g")
    end

    it "cutting a selection that holds a break shrinks it" do
      ui, _ = edit_app("a\nb")
      ui.press("Ctrl+A", on: "f")
      ui.press("Ctrl+X")
      holds_lines(ui, "f", 1, below: "g")
    end

    it "Escape back to fewer lines shrinks it" do
      ui, _ = edit_app("a")
      ui.press("End", on: "f")
      ui.press("Alt+Enter")
      holds_lines(ui, "f", 2, below: "g")
      ui.press("Escape")
      holds_lines(ui, "f", 1, below: "g")
    end

    it "a value set by the app grows it" do
      ui, _ = edit_app("a")
      holds_lines(ui, "f", 1, below: "g")
      field(ui, "f").value = "1\n2\n3"
      holds_lines(ui, "f", 3, below: "g")
    end

    it "an app write to a bound value grows and shrinks it" do
      ui, app = edit_app
      holds_lines(ui, "b", 1, below: "tail")
      app.bound.set("p\nq")
      holds_lines(ui, "b", 2, below: "tail")
      app.bound.set("p")
      holds_lines(ui, "b", 1, below: "tail")
    end

    it "an app write to a bound value grows it where a parent measures it loose and lays it out tight" do
      ui, app = edit_app(expanded: true)
      ui.settle
      app.bound.set("p\nq")
      ui.settle
      input = field(ui, "b")
      input.bounds.height.should eq CrymbleUI::TextInput.content_height_for("p\nq", input.font_size, input.padding)
    end

    it "an app write to a bound value grows a field that was taken out and put back" do
      ui, app = edit_app
      input = field(ui, "b")
      tail = ui.find("tail")
      parent = input.parent.not_nil!
      parent.remove_child(input)
      parent.remove_child(tail)
      ui.settle
      parent.add_child(input)
      parent.add_child(tail)
      ui.settle
      app.bound.set("p\nq")
      holds_lines(ui, "b", 2, below: "tail")
    end

    it "an app write to a bound value grows a field whose row was taken out and put back" do
      ui, app = edit_app(expanded: true)
      row = ui.find("row")
      tail = ui.find("tail")
      parent = row.parent.not_nil!
      parent.remove_child(row)
      parent.remove_child(tail)
      ui.settle
      parent.add_child(row)
      parent.add_child(tail)
      ui.settle
      app.bound.set("p\nq")
      ui.settle
      input = field(ui, "b")
      input.bounds.height.should eq CrymbleUI::TextInput.content_height_for("p\nq", input.font_size, input.padding)
    end

    it "a field only measured, never laid out, does not watch its bound value (an adapter sizing cells)" do
      bound = CrymbleUI::Source(String).new("a\nb")
      before = bound.dependent_count
      loose = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, Float64::INFINITY))
      5.times { CrymbleUI::TextInput.new(bind: bound, multiline: true).measure(loose) }
      bound.dependent_count.should eq before
    end

    it "an app write to a bound value while the field is out of the tree shows when it is put back" do
      ui, app = edit_app
      input = field(ui, "b")
      tail = ui.find("tail")
      parent = input.parent.not_nil!
      parent.remove_child(input)
      parent.remove_child(tail)
      ui.settle
      app.bound.set("p\nq")
      parent.add_child(input)
      parent.add_child(tail)
      holds_lines(ui, "b", 2, below: "tail")
    end

    it "a field put back, or moved to another parent, watches its bound value once and still follows it" do
      ui, app = edit_app
      input = field(ui, "b")
      tail = ui.find("tail")
      parent = input.parent.not_nil!
      ui.settle
      watchers = app.bound.dependent_count
      parent.remove_child(input)
      parent.remove_child(tail)
      ui.settle
      parent.add_child(input)
      parent.add_child(tail)
      ui.settle
      app.bound.dependent_count.should eq watchers
      box = CrymbleUI::VStack.new
      parent.add_child(box)
      box.add_child(input) # straight from one parent to the other: no leave
      ui.settle
      app.bound.dependent_count.should eq watchers
      app.bound.set("p\nq")
      ui.settle
      input.bounds.height.should eq CrymbleUI::TextInput.content_height_for("p\nq", input.font_size, input.padding)
    end

    it "rebuilds leave one watcher of a bound value, not one per generation" do
      ui, app = edit_app
      app.bound.set("p\nq")
      ui.settle
      app.request_rebuild
      ui.settle
      one = app.bound.dependent_count
      3.times { app.request_rebuild; ui.settle }
      app.bound.dependent_count.should eq one
      # the write tells the field's readers; the frame lays out what moved
      marks = layout_marks_of { app.bound.set("p"); ui.settle }
      marks.should be > 0 # instrument: the write re-lays the live field out
      app.request_rebuild
      ui.settle
      layout_marks_of { app.bound.set("p\nq"); ui.settle }.should eq marks # the dead generations mark nothing
    end

    it "an edit that keeps the line count lays nothing out, nor does an app write that keeps it" do
      ui, _ = edit_app("a\nb")
      ui.press("Ctrl+End", on: "f")
      ui.settle
      layout_marks_of { ui.type("cd"); ui.press("Backspace") }.should eq 0
      field(ui, "f").value.should eq "a\nbc"
      layout_marks_of { field(ui, "f").value = "x\ny" }.should eq 0
    end
  end

  describe "Enter in a standalone field" do
    it "keeps the caret where it was, shown, and the focus" do
      ui, app = edit_app
      ui.type("f", "abc")
      ui.press("Left")
      ui.press("Enter")
      ui.settle
      input = field(ui, "f")
      ui.focused_id.should eq "f"
      paints_caret?(input).should be_true
      ui.type("X")
      input.value.should eq "abXc" # typing goes on at the caret
      app.events.count { |e| e[0] == "Submit" }.should eq 1
    end

    it "keeps a selection: the next character replaces it" do
      ui, _ = edit_app("hello")
      ui.press("Ctrl+A", on: "f")
      ui.press("Enter")
      ui.type("x")
      field(ui, "f").value.should eq "x"
    end

    it "keeps the caret of a single-line field on a line-break chord, which submits there" do
      ui, _ = edit_app("ab")
      ui.press("Left", on: "g")
      ui.press("Alt+Enter")
      ui.settle
      input = field(ui, "g")
      input.value.should eq "ab"
      paints_caret?(input).should be_true
      ui.type("X")
      input.value.should eq "aXb"
    end

    it "accepts the value: Escape after it has nothing to undo" do
      ui, app = edit_app
      ui.type("f", "abc")
      ui.press("Enter")
      ui.press("Escape")
      field(ui, "f").value.should eq "abc"
      app.events.last(2).map(&.[0]).should eq ["Cancel", "Blur"] # no Change back to ""
    end

    it "accepts the value the app left after its Submit: Escape goes back to that, and says so" do
      ui, app = edit_app
      app.clear_on_submit = true
      ui.type("f", "sent")
      ui.press("Enter")
      field(ui, "f").value.should eq ""
      ui.type("x")
      ui.press("Escape")
      field(ui, "f").value.should eq ""
      app.events.last(3).should eq [{"Change", ""}, {"Cancel", ""}, {"Blur", ""}]
    end

    it "parks a QuickEntry field without the selection it had: nothing shows highlighted that typing would not replace" do
      ui, _ = edit_app("hello", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Enter", on: "f") # full edit
      ui.press("Ctrl+A")
      ui.press("Enter")          # accept: parked again
      ui.settle
      input = field(ui, "f")
      selection = CrymbleUI::Theme.current.input_selection
      input.get_primitives(input.bounds).any? { |p| p.is_a?(CrymbleUI::FillRect) && p.color == selection }.should be_false
    end

    it "accepts a QuickEntry field's typed value and parks it again: the next character replaces" do
      ui, app = edit_app("old", CrymbleUI::TextInputMode::QuickEntry)
      ui.type("f", "ne")
      field(ui, "f").value.should eq "ne"
      ui.press("Enter")
      ui.settle
      paints_caret?(field(ui, "f")).should be_false # parked: no caret
      ui.type("Y")
      field(ui, "f").value.should eq "Y"
      app.events.count { |e| e[0] == "Submit" }.should eq 1
    end

    it "parks a QuickEntry field again after a full edit opened by Enter" do
      ui, _ = edit_app("old", CrymbleUI::TextInputMode::QuickEntry)
      ui.press("Enter", on: "f") # opens full edit of the value
      ui.type("x")
      field(ui, "f").value.should eq "oldx"
      ui.press("Enter")
      ui.type("Y")
      field(ui, "f").value.should eq "Y"
    end

    it "leaves no caret timer behind when the app takes the field away on submit (control)" do
      ui, app = edit_app
      ui.type("f", "abc")
      ui.press("Enter")
      app.gone = true
      app.request_rebuild
      ui.settle
      ui.present?("f").should be_false
      CrymbleUI::Widget.scheduler.pending_count.should eq 0
    end
  end
end

# A grid of QuickEntry cells, each logging its events - as core's Shape does.
private class EditCellAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  getter assigned = [] of {Int32, Int32, String}
  getter events = [] of {String, String}

  def initialize(@seed : String)
  end

  def row_count : Int32
    4
  end

  def col_count : Int32
    3
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: @seed, mode: CrymbleUI::TextInputMode::QuickEntry, multiline: true).tap do |ti|
      ti.on_event = ->(v : String, e : CrymbleUI::TextInputEvent) { @events << {e.to_s, v}; nil }
    end
  end

  property moves_to : {Int32, Int32}? = nil # where cell_assign says the edited record went (a re-sorting store)

  def cell_assign(row : Int32, col : Int32, value : String)
    @assigned << {row, col, value}
    @moves_to || {row, col}
  end
end

private class EditGridApp < CrymbleUI::App
  getter adapter : EditCellAdapter

  def initialize(seed : String)
    super()
    @adapter = EditCellAdapter.new(seed)
  end

  def build : CrymbleUI::Widget
    window("W", 600, 400) do
      widget(CrymbleUI::VirtualMatrix.new(@adapter, id: "m"))
    end
  end
end

private def edit_grid(seed : String) : {CrymbleUI::Testing::Driver, EditCellAdapter}
  app = EditGridApp.new(seed)
  ui = CrymbleUI::Testing::Driver.new(app, 600, 400)
  ui.focus_cell("m", 1, 1)
  ui.settle
  {ui, app.adapter}
end

# The editor at the grid's cursor, read mid-edit - Driver#cell_text would move the cursor (and so commit).
private def cursor_editor(ui) : CrymbleUI::TextInput
  ui.find("m").as(CrymbleUI::VirtualMatrix).proxy_focused_widget.as(CrymbleUI::TextInput)
end

describe "TextInput edit model in a grid cell" do
  it "Escape tells the app the value the cell went back to, and parks it: the next character replaces" do
    ui, adapter = edit_grid("Alice")
    ui.type("Z")
    ui.press("Escape")
    cursor_editor(ui).value.should eq "Alice"
    adapter.events.last(2).should eq [{"Change", "Alice"}, {"Cancel", "Alice"}]
    adapter.assigned.should be_empty
    ui.type("Y")
    ui.press("Enter")
    adapter.assigned.should eq [{1, 1, "Y"}]
  end

  it "Enter commits the typed value once and parks the cell again (control)" do
    ui, adapter = edit_grid("Alice")
    ui.type("Z")
    ui.press("Enter")
    ui.settle
    adapter.assigned.should eq [{1, 1, "Z"}]
    paints_caret?(cursor_editor(ui)).should be_false # parked: the grid's flash marks it
    ui.type("Y")
    ui.press("Enter")
    adapter.assigned.should eq [{1, 1, "Z"}, {1, 1, "Y"}] # the next character replaced
  end

  it "a parked cell's Backspace takes its last character, wherever an abandoned edit left the caret" do
    ui, adapter = edit_grid("Alice")
    ui.press("Enter") # full edit
    ui.press("Left")
    ui.press("Left")  # the caret before "ce"
    ui.press("Escape") # nothing changed: parked again
    ui.press("Backspace")
    cursor_editor(ui).value.should eq "Alic"
    ui.press("Enter")
    adapter.assigned.should eq [{1, 1, "Alic"}]
  end

  it "a parked cell's line break goes at its end, wherever an abandoned edit left the caret" do
    ui, adapter = edit_grid("Alice")
    ui.press("Enter")
    ui.press("Left")
    ui.press("Left")
    ui.press("Escape")
    ui.press("Alt+Enter")
    cursor_editor(ui).value.should eq "Alice\n"
  end

  it "a parked cell opened by Enter shows its caret at the end, wherever an abandoned edit left it" do
    ui, adapter = edit_grid("Alice")
    ui.press("Enter")
    ui.press("Left")
    ui.press("Left")
    ui.press("Escape")
    ui.press("Enter") # full edit again
    ui.type("X")
    ui.press("Enter")
    adapter.assigned.should eq [{1, 1, "AliceX"}]
  end

  it "Enter and Enter again with nothing typed assigns nothing, and parks the cell (control)" do
    ui, adapter = edit_grid("Alice")
    ui.press("Enter")
    ui.press("Enter")
    adapter.assigned.should be_empty
    ui.type("Y")
    ui.press("Enter")
    adapter.assigned.should eq [{1, 1, "Y"}]
  end

  it "a rebuild while a cell is open with nothing typed assigns nothing (control)" do
    ui, adapter = edit_grid("Alice")
    ui.press("Enter")
    ui.app.request_rebuild
    ui.settle
    adapter.assigned.should be_empty
  end

  it "a commit that moves the edited record moves the cursor with it, and typing goes to the cursor's cell" do
    ui, adapter = edit_grid("Alice")
    adapter.moves_to = {3, 1} # the store re-sorts: the record edited at {1, 1} is at {3, 1} now
    ui.type("Z")
    ui.press("Tab") # one cell on, from where the record went: {3, 2}
    matrix = ui.find("m").as(CrymbleUI::VirtualMatrix)
    matrix.cursor_rc.should eq({3, 2})
    adapter.moves_to = nil
    ui.type("Y")
    ui.press("Enter")
    adapter.assigned.should eq [{1, 1, "Z"}, {3, 2, "Y"}]
    matrix.active_cells.select { |_, cell| cell.effectively_focused? }.keys.should eq [{3, 2}]
  end

  it "a cell's line count changing lays nothing out: the grid sizes its lines" do
    ui, adapter = edit_grid("ab\n")
    ui.settle
    layout_marks_of { ui.press("Backspace") }.should eq 0 # a parked cell's Backspace takes the break
    cursor_editor(ui).value.should eq "ab"
    layout_marks_of { ui.press("Alt+Enter") }.should eq 0
    layout_marks_of { ui.type("c") }.should eq 0
    cursor_editor(ui).value.should eq "ab\nc"
    adapter.events.select { |e| e[0] == "Change" }.map(&.[1]).should eq ["ab", "ab\n", "ab\nc"]
  end
end

private class PressApp < CrymbleUI::App
  getter presses = 0

  def build : CrymbleUI::Widget
    window("W", 300, 200) { button("Ok", id: "ok") { @presses += 1 } }
  end
end

describe "Enter and Space on a focused widget" do
  it "with Ctrl or Shift still press a focused button, which declines them (control)" do
    app = PressApp.new
    ui = CrymbleUI::Testing::Driver.new(app, 300, 200)
    ui.press("Ctrl+Enter", on: "ok")
    ui.press("Shift+Space")
    app.presses.should eq 2
  end
end
