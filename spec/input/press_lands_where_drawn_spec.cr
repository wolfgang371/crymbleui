require "../spec_helper"
require "../support/matrix_damage_support"
require "../../src/testing/configurable_matrix_adapter"

# A PRESS LANDS WHERE IT IS DRAWN, WHEREVER THE WIDGET SITS: a press on a grid's line border starts THAT line's resize
# in every nesting - the grid in the window, in a WindowPanel, in a stack in a ScrollView, or a ScrollView's direct
# content (vertical, horizontal, both; in the window or in a panel) - with the view scrolled or not, a fill or a
# content-sized grid, a row or a column, a sticky line or a scrolling one. Without rulers no border is grabbed. All
# through App's event path (TestRenderer#mouse_down / mouse_move / mouse_up), nothing called on the grid.
#
# The focus a pointer gesture gives files no reveal: what is pressed or clicked is shown under the pointer, and a
# reveal could only move it away from there.
#
# RED on main fed4f464, two causes:
# - a grid that is a view's DIRECT content took no press at all: ScrollView#hit_test walked its content's children
#   itself, so the grid's own hit_test (the grid takes every press) never ran and its chrome view answered;
# - in a scrolled view, the press focused the grid with a reveal before the point was converted: the view scrolled
#   to the grid's start inside the press, so the press landed where the content had moved - on no border, or on the
#   line before (a row pitch scrolled: row 2's press resized row 1); and the release of a click on a text cell, which
#   the cell takes the keyboard for and the grid takes back, revealed the grid again.

private enum PlNest
  Window     # the grid in the window
  Panel      # the grid in a WindowPanel
  StackView  # the grid in a vstack in a vertical view
  View       # the grid the direct content of a vertical view
  HView      # ... of a horizontal view
  BothView   # ... of a view scrolling both ways
  PanelView  # ... of a vertical view in a WindowPanel

  def in_view? : Bool
    !(window? || panel?)
  end

  # Whether the view around the grid scrolls the axis a line of `rows` (true) or columns is resized along
  def scrolls?(rows : Bool) : Bool
    return false unless in_view?
    rows ? !h_view? : (h_view? || both_view?)
  end
end

private class PlApp < CrymbleUI::App
  def initialize(@nest : PlNest, @shrink : Bool, @rulers : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window("pl", 400, 300) do
      case @nest
      in .window?     then widget(grid)
      in .panel?      then window_panel("p", 0.0, 0.0, 400.0, 300.0) { widget(grid) }
      in .stack_view? then scroll_view(id: "view") { vstack { widget(grid) } }
      in .view?       then scroll_view(id: "view") { widget(grid) }
      in .h_view?     then scroll_view(id: "view", direction: CrymbleUI::ScrollDirection::Horizontal) { widget(grid) }
      in .both_view?  then scroll_view(id: "view", direction: CrymbleUI::ScrollDirection::Both) { widget(grid) }
      in .panel_view? then window_panel("p", 0.0, 0.0, 400.0, 300.0) { scroll_view(id: "view") { widget(grid) } }
      end
    end
  end

  # 31 x 13 lines, header row 0 and header column 0 sticky: more than the window shows either way
  private def grid : CrymbleUI::VirtualMatrix
    CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 30, 12, 1, 1), id: "m").tap do |m|
      m.shrink_to_content = @shrink
      m.show_rulers = @rulers
    end
  end
end

private def pl_sizes(m : CrymbleUI::VirtualMatrix) : {Array(Float64), Array(Float64)}
  {(0...m.rows).map { |r| m.get_row_height(r) }, (0...m.cols).map { |c| m.get_col_width(c) }}
end

# Build, scroll the view (when `scrolled`) by one pitch of the line's axis, press `line`'s border where it shows,
# move 10 px along the axis, release. Returns the line sizes before and after, the cursor the pointer showed over the
# border before the press, and the view's scroll before the press and after the release.
private def pl_drag(nest : PlNest, shrink : Bool, rulers : Bool, scrolled : Bool, rows : Bool, line : Int32)
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = PlApp.new(nest, shrink, rulers)
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  m = app.find("m").as(CrymbleUI::VirtualMatrix)
  border = ->(i : Int32) { rows ? Vmd.row_border(m, i) : Vmd.col_border(m, i) }
  if scrolled
    view = app.find("view").as(CrymbleUI::ScrollView)
    pitch = border.call(2) - border.call(1) # one scrolling line: the press would land on the line before
    view.scroll_offset = rows ? CrymbleUI::Vec2.new(0.0, pitch.y) : CrymbleUI::Vec2.new(pitch.x, 0.0)
    renderer.settle_rendering(app)
    (rows ? view.scroll_offset.y : view.scroll_offset.x).should be > 0.0 # instrument: the view scrolled
  end
  at = m.to_window(border.call(line)) # where the border shows
  m.viewport_bounds.contains_point(at).should be_true # instrument: on the grid where it shows
  if view = app.find("view").try(&.as(CrymbleUI::ScrollView))
    view.viewport_bounds.contains_point(at).should be_true # instrument: inside the view
  end
  before = pl_sizes(m)
  renderer.mouse_move(at.x, at.y) # the pointer comes to rest over the border: the cursor it shows
  cursor = renderer.current_cursor
  view = app.find("view").try(&.as(CrymbleUI::ScrollView))
  offset = view.try(&.scroll_offset)
  to = at + (rows ? CrymbleUI::Vec2.new(0.0, 10.0) : CrymbleUI::Vec2.new(10.0, 0.0))
  renderer.mouse_down(at.x, at.y)
  renderer.mouse_move(to.x, to.y)
  renderer.render_frame(app)
  renderer.mouse_up(to.x, to.y)
  renderer.settle_rendering(app)
  {before, pl_sizes(m), cursor, offset, view.try(&.scroll_offset)}
end

private def pl_where(nest : PlNest, shrink : Bool, scrolled : Bool) : String
  "#{nest}, #{shrink ? "content-sized" : "fill"} grid#{scrolled ? ", scrolled" : ""}"
end

describe "a press on a grid's line border" do
  {% for nest in %w(Window Panel StackView View HView BothView PanelView) %}
    {% for shrink in [false, true] %}
      {% for rows in [true, false] %}
        {% for line in [0, 2] %}
          {% for scrolled in [false, true] %}
            if !{{ scrolled }} || PlNest::{{ nest.id }}.scrolls?({{ rows }})
              it "resizes {{ (rows ? "row" : "column").id }} {{ line }} by the travel: #{pl_where(PlNest::{{ nest.id }}, {{ shrink }}, {{ scrolled }})}" do
                before, after, cursor, offset, offset_after = pl_drag(PlNest::{{ nest.id }}, {{ shrink }}, true, {{ scrolled }}, {{ rows }}, {{ line }})
                fh = CrymbleUI::VirtualMatrix::FRAME_HEIGHT_BASE * CrymbleUI::FontSizing.zoom_factor
                resized, other = {{ rows }} ? {0, 1} : {1, 0}
                changed = (0...before[resized].size).select { |i| after[resized][i] != before[resized][i] }
                changed.should eq([{{ line }}]), "the press resized #{changed} instead of [{{ line }}]"
                after[resized][{{ line }}].should be_close(before[resized][{{ line }}] + 10.0 / fh, 1e-9)
                after[other].should eq(before[other])
                cursor.should eq({{ rows }} ? CrymbleUI::CursorType::SizeVertical : CrymbleUI::CursorType::SizeHorizontal)
                offset_after.should eq(offset) # the gesture scrolled nothing
              end
            end
          {% end %}
        {% end %}
      {% end %}
    {% end %}

    {% for shrink in [false, true] %}
      {% for rows in [true, false] %}
        it "resizes nothing without rulers ({{ (rows ? "row" : "column").id }}): #{pl_where(PlNest::{{ nest.id }}, {{ shrink }}, false)}" do
          before, after, _, _, _ = pl_drag(PlNest::{{ nest.id }}, {{ shrink }}, false, false, {{ rows }}, 2)
          after.should eq(before)
        end
      {% end %}
    {% end %}
  {% end %}
end

# A click on a data cell (a text field cell) moves the grid's cursor to it and moves no view: the press focuses the
# grid, the release clicks the cell (which takes the keyboard) and the grid takes the keyboard back - none of it
# scrolls what the user clicked
describe "a click on a grid's cell" do
  {% for nest in %w(Window Panel StackView View HView BothView PanelView) %}
    {% for shrink in [false, true] %}
      {% for scrolled in [false, true] %}
        if !{{ scrolled }} || PlNest::{{ nest.id }}.in_view?
          it "moves the cursor to it and scrolls nothing: #{pl_where(PlNest::{{ nest.id }}, {{ shrink }}, {{ scrolled }})}" do
            renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
            app = PlApp.new(PlNest::{{ nest.id }}, {{ shrink }}, true)
            CrymbleUI::Widget.app = app
            app.build_tree
            renderer.settle_rendering(app)
            m = app.find("m").as(CrymbleUI::VirtualMatrix)
            view = app.find("view").try(&.as(CrymbleUI::ScrollView))
            if {{ scrolled }} && (v = view)
              pitch = CrymbleUI::Vec2.new(Vmd.col_border(m, 2).x - Vmd.col_border(m, 1).x,
                Vmd.row_border(m, 2).y - Vmd.row_border(m, 1).y)
              v.scroll_offset = pitch
              renderer.settle_rendering(app)
              (v.scroll_offset.x + v.scroll_offset.y).should be > 0.0 # instrument: the view scrolled
            end
            offset = view.try(&.scroll_offset)
            row, col = 3, 2
            at = m.to_window(CrymbleUI::Vec2.new((Vmd.col_border(m, col - 1).x + Vmd.col_border(m, col).x) / 2.0,
              (Vmd.row_border(m, row - 1).y + Vmd.row_border(m, row).y) / 2.0))
            m.viewport_bounds.contains_point(at).should be_true # instrument: on the grid where it shows
            renderer.mouse_down(at.x, at.y)
            view.try(&.scroll_offset).should eq(offset) # the press moved nothing under the pointer
            renderer.mouse_up(at.x, at.y)
            renderer.settle_rendering(app)
            view.try(&.scroll_offset).should eq(offset)
            m.cursor_rc.should eq({row, col})
          end
        end
      {% end %}
    {% end %}
  {% end %}
end

# A widget that counts the presses it takes
private class PlProbe < CrymbleUI::Widget
  getter downs = 0

  def initialize(@w : Float64, @h : Float64, id : String? = nil)
    super(id: id)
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

  def on_mouse_down(point : CrymbleUI::Vec2, button : CrymbleUI::MouseButton = CrymbleUI::MouseButton::Left)
    @downs += 1
  end
end

# A Fitted as a horizontal view's direct content: a probe twice the view's height is drawn at about half its size, so
# right of the drawn image lies what would be the probe's natural rect - a press there is no press on the probe
private class PlFittedApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("plf", 400, 300) do
      scroll_view(id: "view", direction: CrymbleUI::ScrollDirection::Horizontal) do
        fitted(id: "f") { widget(PlProbe.new(300.0, 600.0, id: "probe")) }
      end
    end
  end
end

describe "a press in a Fitted that is a view's direct content" do
  it "reaches the child where it is drawn, and not where its natural rect would be" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = PlFittedApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer.settle_rendering(app)
    probe = app.find("probe").as(PlProbe)
    drawn = app.find("f").not_nil!.viewport_bounds
    natural = CrymbleUI::Rect.new(drawn.position, probe.bounds.size)
    (drawn.width < natural.width).should be_true # instrument: the image is drawn smaller than the natural rect
    inside = drawn.center
    renderer.mouse_down(inside.x, inside.y)
    renderer.mouse_up(inside.x, inside.y)
    probe.downs.should eq(1) # green on main
    beside = CrymbleUI::Vec2.new(drawn.right + (natural.right - drawn.right) / 2.0, drawn.center.y)
    app.find("view").not_nil!.viewport_bounds.contains_point(beside).should be_true # instrument: in the view, beside
    renderer.mouse_down(beside.x, beside.y)
    renderer.mouse_up(beside.x, beside.y)
    probe.downs.should eq(1)
  end
end

# A field the view cuts at its bottom edge, the view scrolled to its top. The press's focus (App#focus_on_press) is
# what this guards: TextInput's own click focus then changes nothing (the grid's text cells above guard that one)
private class PlFieldApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("plt", 400, 300) do
      scroll_view(id: "view") do
        vstack(spacing: 0.0) do
          widget(PlProbe.new(300.0, 270.0))
          text_input(id: "field", width: 200.0)
          widget(PlProbe.new(300.0, 400.0))
        end
      end
    end
  end
end

describe "a press that focuses a widget the view cuts" do
  it "keeps the view where it is, and the keys go to the widget" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = PlFieldApp.new
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer.settle_rendering(app)
    view = app.find("view").as(CrymbleUI::ScrollView)
    field = app.find("field").as(CrymbleUI::TextInput)
    shown = field.viewport_bounds.intersection(view.viewport_bounds).not_nil!
    (shown.height < field.bounds.height).should be_true # instrument: the view cuts the field
    at = shown.center
    renderer.mouse_down(at.x, at.y)
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero) # the press moved nothing under the pointer
    renderer.mouse_up(at.x, at.y)
    renderer.settle_rendering(app)
    view.scroll_offset.should eq(CrymbleUI::Vec2.zero)
    type_text("ab")
    field.value.should eq("ab")
  end
end
