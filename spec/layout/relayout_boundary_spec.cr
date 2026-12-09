require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/layout/recursive_grid"
require "../../src/widgets/tabs"
require "../../src/widgets/tree_node"
require "../../src/widgets/combo_box_item"

# A write to what a widget's layout reads re-lays out that widget under the constraints it was last laid out with;
# its parent re-lays out only when an answer the parent holds moved - the widget's size there, or what it measures
# under any other constraints the parent asked. A same-size label write costs nothing above the label; a longer one
# moves its neighbours; a parent that keeps another answer (a grid's natural column width) sees it move.

# A column that counts how often its size is computed - the "above" a write must not reach
private class RbColumn < CrymbleUI::VStack
  getter computes = 0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @computes &+= 1
    super
  end
end

# A row that counts how often its size is computed
private class RbRow < CrymbleUI::HStack
  getter computes = 0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @computes &+= 1
    super
  end
end

# A leaf with an undeclared reactive field its measure reads (its width) and one only its paint reads (its tint): the
# reads alone decide which channel a write takes
private class RbDerivedLeaf < CrymbleUI::Widget
  reactive_property width : Float64 = 30.0
  reactive_property tint : Int32 = 0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(width, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(tint.to_u8, 0_u8, 0_u8)).as(CrymbleUI::DrawPrimitive)]
  end
end

# panel { outer column { row { the widget; a neighbour }; a button below } } - or, `in_column`, the widget straight
# in the column (at the column's bounded width) above the row
private class RbApp < CrymbleUI::App
  getter outer = RbColumn.new(spacing: 4.0)
  getter row = RbRow.new(spacing: 4.0)
  getter neighbour = CrymbleUI::Button.new("right", id: "rb_right")
  getter below = CrymbleUI::Button.new("below", id: "rb_below")

  def initialize(@widget : CrymbleUI::Widget, @in_column : Bool = false)
    super()
  end

  def build : CrymbleUI::Widget
    win = CrymbleUI::Window.new("rb", 800, 600)
    panel = CrymbleUI::WindowPanel.new("Panel", x: 20.0, y: 20.0, width: 500.0, height: 400.0, id: "rb_panel")
    outer.add_child(@widget) if @in_column
    row.add_child(@widget) unless @in_column
    row.add_child(neighbour)
    outer.add_child(row)
    outer.add_child(below)
    panel.add_child(outer)
    win.add_child(panel)
    win
  end
end

# {name, the widget, its label write}
private def rb_labels
  [
    {"Text#text", CrymbleUI::Text.new("Column A"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Text).text = s }},
    {"Button#text", CrymbleUI::Button.new("Column A"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Button).text = s }},
    {"Checkbox#text", CrymbleUI::Checkbox.new("Column A"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Checkbox).text = s }},
    {"MenuItem#label_text", CrymbleUI::MenuItem.new("Column A"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::MenuItem).label_text = s }},
    {"ComboBoxItem#label_text", CrymbleUI::ComboBoxItem.new("Column A"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::ComboBoxItem).label_text = s }},
    {"Menu#label_text", CrymbleUI::Menu.new("Column A"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Menu).label_text = s }},
  ]
end

private def rb_settled(widget : CrymbleUI::Widget, in_column : Bool = false) : {RbApp, CrymbleUI::Testing::TestRenderer}
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = RbApp.new(widget, in_column)
  app.build_tree
  renderer.settle_rendering(app)
  {app, renderer}
end

# The work of applying a write and drawing the frame: {root layouts, computes of the row and the column above}
private def rb_cost(app : RbApp, renderer, &) : {Int32, Int32, Int32}
  layouts = CrymbleUI::Widget::Counters.layout_count
  row, outer = app.row.computes, app.outer.computes
  yield
  renderer.settle_rendering(app)
  {CrymbleUI::Widget::Counters.layout_count - layouts, app.row.computes - row, app.outer.computes - outer}
end

describe "a write to what a widget's layout reads" do
  it "that keeps the label's size lays out nothing above it" do
    rb_labels.each do |name, widget, write|
      app, renderer = rb_settled(widget)
      size = widget.bounds.size
      {name, rb_cost(app, renderer) { write.call(widget, "Column B") }}.should eq({name, {0, 0, 0}})
      {name, widget.bounds.size}.should eq({name, size}) # the instrument: the write kept the size
    end
  end

  it "that changes the label's size re-lays out its row and moves its neighbour (a GUARD)" do
    rb_labels.each do |name, widget, write|
      app, renderer = rb_settled(widget)
      right = app.neighbour.bounds.x
      write.call(widget, "a much longer label than before")
      renderer.settle_rendering(app)
      {name, app.neighbour.bounds.x > right}.should eq({name, true})
      {name, app.neighbour.bounds.x}.should eq({name, widget.bounds.right + 4.0})
    end
  end

  it "that wraps a flow onto another line moves what is below the flow (a GUARD)" do
    words = (0...6).map { |i| CrymbleUI::Text.new("word#{i}") }
    flow = CrymbleUI::FlowLayout.new(hspacing: 4.0, vspacing: 4.0)
    words.each { |w| flow.add_child(w) }
    app, renderer = rb_settled(flow, in_column: true)
    below = app.below.bounds.y
    height = flow.bounds.height
    words.last.text = "a word long enough to need a line of its own in this flow, and more"
    renderer.settle_rendering(app)
    flow.bounds.height.should be > height
    app.below.bounds.y.should eq(below + (flow.bounds.height - height))
  end

  it "re-lays out a grid whose tight cell's natural width grew (a GUARD: the answer the grid keeps moved)" do
    cell = CrymbleUI::Text.new("ab")
    other = CrymbleUI::Text.new("a cell")
    grid = CrymbleUI::RecursiveGrid.new(content: [[cell.as(CrymbleUI::Widget), other.as(CrymbleUI::Widget)]])
    app, renderer = rb_settled(grid)
    x = other.bounds.x
    cell.text = "a much wider first cell"
    renderer.settle_rendering(app)
    other.bounds.x.should be > x
  end

  it "takes the layout channel for a field measure reads, without declaring it, and the paint channel for a field only paint reads" do
    leaf = RbDerivedLeaf.new
    app, renderer = rb_settled(leaf)
    right = app.neighbour.bounds.x
    leaf.width = 60.0
    renderer.settle_rendering(app)
    leaf.bounds.width.should eq(60.0)
    app.neighbour.bounds.x.should eq(right + 30.0)

    full = CrymbleUI::Widget::Counters.full_layouts
    leaf.tint = 200
    renderer.settle_rendering(app)
    CrymbleUI::Widget::Counters.full_layouts.should eq(full)
  end

  it "that keeps the label's size costs no full layout either" do
    rb_labels.each do |name, widget, write|
      app, renderer = rb_settled(widget)
      full = CrymbleUI::Widget::Counters.full_layouts
      write.call(widget, "Column B")
      renderer.settle_rendering(app)
      {name, CrymbleUI::Widget::Counters.full_layouts - full}.should eq({name, 0})
    end
  end
end

# The answers a widget gave are held by whoever ASKED - not always its parent: a panel's content floor composes its
# content's min_intrinsic answers through every level, a grid of grids sizes its columns from its grandchildren, a
# menu lays its popup out. A write that moves such an answer reaches the asker, even when every answer between the
# two stayed (a tight row's size cannot move).
describe "a write that moves an answer someone other than the parent holds" do
  it "updates a panel's content floor through a tight row (the panel asked its content's min width)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(1000, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 1000, 600)
    panel = CrymbleUI::WindowPanel.new("P", 20.0, 20.0, 120.0, 200.0)
    row = CrymbleUI::HStack.new
    expanded = CrymbleUI::Expanded.new
    text = CrymbleUI::Text.new("ab")
    expanded.add_child(text)
    row.add_child(expanded)
    panel.add_child(row)
    window.add_child(panel)
    app.root_widget = window
    renderer.settle_rendering(app)
    width = panel.width
    row_width = row.bounds.width
    text.text = "a_single_word_far_wider_than_the_panel_was_asked_to_be"
    renderer.settle_rendering(app)
    panel.width.should be > width # the floor followed the content's min width
    row.bounds.width.should be > row_width
    text.bounds.width.should eq(row.bounds.width) # the Expanded's share is the whole row
  end

  it "widens a grid of grids' column when a leaf of a nested grid widens (the outer grid asked the leaf)" do
    a = CrymbleUI::Text.new("a")
    b = CrymbleUI::Text.new("b")
    c = CrymbleUI::Text.new("c")
    d = CrymbleUI::Text.new("d")
    g2a = CrymbleUI::RecursiveGrid.new(content: [[a.as(CrymbleUI::Widget), b.as(CrymbleUI::Widget)]])
    g2b = CrymbleUI::RecursiveGrid.new(content: [[c.as(CrymbleUI::Widget), d.as(CrymbleUI::Widget)]])
    g1 = CrymbleUI::RecursiveGrid.new(content: [[g2a.as(CrymbleUI::Widget)], [g2b.as(CrymbleUI::Widget)]])
    app, renderer = rb_settled(g1)
    d_x = d.absolute_bounds.x
    b.absolute_bounds.x.should eq(d_x) # the instrument: the columns line up across the nested grids
    a.text = "a much wider first column"
    renderer.settle_rendering(app)
    b.absolute_bounds.x.should be > d_x
    d.absolute_bounds.x.should eq(b.absolute_bounds.x) # g2b's column widened with g2a's
  end

  it "widens an open menu's popup when an item's label grows (the menu lays its popup out)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 800, 600)
    menubar = CrymbleUI::MenuBar.new
    menu = CrymbleUI::Menu.new("File")
    item = CrymbleUI::MenuItem.new("Open")
    other = CrymbleUI::MenuItem.new("Save")
    menu.add_child(item)
    menu.add_child(other)
    menubar.add_child(menu)
    window.add_child(menubar)
    app.root_widget = window
    renderer.settle_rendering(app)
    menu.on_click
    renderer.settle_rendering(app)
    popup_width = other.bounds.width
    item.label_text = "Open a file with a much longer label"
    renderer.settle_rendering(app)
    item.bounds.width.should be > popup_width
    other.bounds.width.should eq(item.bounds.width) # the popup's items share its width
  end
end

# measure is side-effect-free: a measure at other constraints - a floor query, a re-ask - leaves what the widget is
# laid out at as it was, so a layout after it lays the cells out at that layout's widths
describe "a grid measured at other constraints between two layouts" do
  it "lays its cells out at the constraints it is laid out at" do
    left = CrymbleUI::Text.new("left")
    right = CrymbleUI::Text.new("right cell")
    grid = CrymbleUI::RecursiveGrid.new(content: [[left.as(CrymbleUI::Widget), right.as(CrymbleUI::Widget)]])
    wide = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 40.0))
    grid.layout(wide, CrymbleUI::Vec2.zero)
    x = right.bounds.x
    grid.measure(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(150.0, 40.0)))
    grid.mark_needs_layout # a layout that does not skip, at the same constraints
    grid.layout(wide, CrymbleUI::Vec2.zero)
    right.bounds.x.should eq(x)
  end
end


describe "a write to a layout input, in the states around the write" do
  it "after the window and the panel were resized, a same-size label write still lays out nothing above it" do
    widget = CrymbleUI::Text.new("Column A")
    app, renderer = rb_settled(widget)
    panel = app.find("rb_panel").as(CrymbleUI::WindowPanel)
    [{640.0, 480.0, 420.0}, {700.0, 520.0, 460.0}, {800.0, 600.0, 500.0}].each do |w, h, pw|
      renderer.resize(w.to_i, h.to_i)
      panel.width = pw
      renderer.settle_rendering(app)
    end
    rb_cost(app, renderer) { widget.text = "Column B" }.should eq({0, 0, 0})
  end

  it "lays a widget out at its new size when it was written while out of its tree (R2)" do
    text = CrymbleUI::Text.new("ab")
    column = CrymbleUI::VStack.new
    column.add_child(text)
    app, renderer = rb_settled(column, in_column: true)
    width = text.bounds.width
    app.outer.remove_child(column)
    renderer.settle_rendering(app)
    text.text = "a much longer text than before"
    app.outer.add_child(column)
    renderer.settle_rendering(app)
    text.bounds.width.should be > width
    text.bounds.width.should eq(text.measure(CrymbleUI::BoxConstraints.new).width)
  end

  it "moves a column's children on a spacing write alone, and draws it the next frame (R8)" do
    a = CrymbleUI::Text.new("a")
    b = CrymbleUI::Text.new("b")
    column = CrymbleUI::VStack.new(spacing: 2.0)
    column.add_child(a)
    column.add_child(b)
    app, renderer = rb_settled(column, in_column: true)
    y = b.bounds.y
    column.spacing = 12.0
    renderer.render_frame(app)
    b.bounds.y.should eq(y + 10.0)
    app.below.bounds.y.should be > 0.0
  end
end

describe "a write that moves an answer a grid holds through a nested grid (R1)" do
  it "widens the column of a grid with direct leaves when a nested grid's cell widens" do
    leaf = CrymbleUI::Text.new("x")
    nested = CrymbleUI::RecursiveGrid.new(content: [[leaf.as(CrymbleUI::Widget)]])
    right = CrymbleUI::Text.new("right")
    under = CrymbleUI::Text.new("under")
    other = CrymbleUI::Text.new("o")
    grid = CrymbleUI::RecursiveGrid.new(content: [[nested.as(CrymbleUI::Widget), right.as(CrymbleUI::Widget)],
                                                  [under.as(CrymbleUI::Widget), other.as(CrymbleUI::Widget)]])
    app, renderer = rb_settled(grid)
    x = right.absolute_bounds.x
    leaf.text = "a nested cell far wider than its column was"
    renderer.settle_rendering(app)
    right.absolute_bounds.x.should be > x
    other.absolute_bounds.x.should eq(right.absolute_bounds.x)
  end

  it "widens the column of an all-nested grid three levels down" do
    leaf = CrymbleUI::Text.new("x")
    g3 = CrymbleUI::RecursiveGrid.new(content: [[leaf.as(CrymbleUI::Widget)]])
    side = CrymbleUI::Text.new("side")
    g2 = CrymbleUI::RecursiveGrid.new(content: [[g3.as(CrymbleUI::Widget), side.as(CrymbleUI::Widget)]])
    c = CrymbleUI::Text.new("c")
    d = CrymbleUI::Text.new("d")
    g2b = CrymbleUI::RecursiveGrid.new(content: [[c.as(CrymbleUI::Widget), d.as(CrymbleUI::Widget)]])
    g1 = CrymbleUI::RecursiveGrid.new(content: [[g2.as(CrymbleUI::Widget)], [g2b.as(CrymbleUI::Widget)]])
    app, renderer = rb_settled(g1)
    x = side.absolute_bounds.x
    leaf.text = "a leaf three levels down, far wider than before"
    renderer.settle_rendering(app)
    side.absolute_bounds.x.should be > x
  end
end

# A panel that counts its full layouts
class RelayoutBoundaryPanel < CrymbleUI::WindowPanel
  getter layouts = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts &+= 1
    super
  end
end

# A WindowPanel's size is its geometry, which its settle fits to the area and the content's floor BEFORE the panel is
# laid out at it, and its layout writes back (the size it grew to, it keeps). That write tells the panel as any write
# does: the flush lays it out once more at what it wrote, and the settle answers the same - its floor from what the
# content answered, not walked again.
describe "a panel whose content floor grew" do
  it "is settled once and laid out once more at the geometry it wrote" do
    renderer = CrymbleUI::Testing::TestRenderer.new(1000, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 1000, 600)
    panel = RelayoutBoundaryPanel.new("P", 20.0, 20.0, 120.0, 200.0)
    text = CrymbleUI::Text.new("ab")
    panel.add_child(text)
    window.add_child(panel)
    app.root_widget = window
    renderer.settle_rendering(app)
    width = panel.width
    layouts = panel.layouts
    CrymbleUI::WindowPanel.reset_min_floor_recompute_count
    text.text = "a_single_word_far_wider_than_the_panel_was_asked_to_be"
    renderer.settle_rendering(app)
    panel.width.should be > width # the instrument: the floor grew the panel
    # its floor walked twice: re-asked at the old width (the answer that moved), asked at the settled one
    {panel.layouts - layouts, CrymbleUI::WindowPanel.min_floor_recompute_count}.should eq({2, 2})
  end
end

# The answers a widget gave back what its asker keeps: a stack on an unbounded main axis keeps an Expanded column's
# natural (its flex rule) AND its share; the column's natural asked its leaf unbounded, its layout asks the leaf at the
# share's width. A leaf whose unbounded answer grows while its answer at the share stays (bounded) must still reach
# the stack: the answer it gave for the natural backs the stack's kept plan, which is kept (R5).
describe "a write that moves an answer only a kept plan holds" do
  it "updates a stack's flex rule from an Expanded column's natural when the leaf's unbounded answer grows (R5)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 800, 600)
    view = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Horizontal)
    row = CrymbleUI::HStack.new(spacing: 4.0)
    expanded = CrymbleUI::Expanded.new
    column = CrymbleUI::VStack.new
    leaf = CrymbleUI::Text.new("ab")
    column.add_child(leaf)
    expanded.add_child(column)
    row.add_child(CrymbleUI::Text.new("fixed"))
    row.add_child(expanded)
    view.set_content(row)
    window.add_child(view)
    app.root_widget = window
    renderer.settle_rendering(app)
    width = expanded.bounds.width
    leaf.text = "a label much wider than the share it was laid out at"
    renderer.settle_rendering(app)
    expanded.bounds.width.should be > width # the rule took the column's new natural
    leaf.bounds.width.should eq(CrymbleUI::Fixed.snap_f(leaf.measure(CrymbleUI::BoxConstraints.new).width)) # whole
  end
end

describe "a keystroke in a field" do
  it "that keeps the line count lays out nothing above it; one that adds a line moves what is below" do
    input = CrymbleUI::TextInput.new(value: "abc", multiline: true)
    app, renderer = rb_settled(input, in_column: true)
    rb_cost(app, renderer) { input.value = "abcd" }.should eq({0, 0, 0})
    below = app.below.bounds.y
    input.value = "ab\ncd"
    renderer.settle_rendering(app)
    app.below.bounds.y.should be > below
  end
end

describe "a write to a label nobody shows" do
  it "lays out nothing when the label was shown, then hidden (an inactive tab page's, a collapsed tree node's child)" do
    {:tabs, :tree}.each do |where|
      label = CrymbleUI::Text.new("Column A")
      tabs = CrymbleUI::Tabs.new
      node = CrymbleUI::TreeNode.new("head", expanded: true)
      if where == :tabs
        tabs.add_tab("A", CrymbleUI::Text.new("one"))
        tabs.add_tab("B", label)
        tabs.active = 1
      else
        node.add_child(label)
      end
      app, renderer = rb_settled(where == :tabs ? tabs : node, in_column: true)
      label.bounds.width.should be > 0.0 # the instrument: shown, so measured (a reader of its text)
      where == :tabs ? (tabs.active = 0) : (node.expanded = false)
      renderer.settle_rendering(app)
      label.bounds.width.should eq(0.0) # hidden
      layouts = CrymbleUI::Widget::Counters.layout_count
      full = CrymbleUI::Widget::Counters.full_layouts
      label.text = "Column B"
      renderer.settle_rendering(app)
      {where, CrymbleUI::Widget::Counters.layout_count - layouts, CrymbleUI::Widget::Counters.full_layouts - full}.should eq({where, 0, 0})
    end
  end

  it "widens a grid's column after the grid was hidden and shown again (its held answers stand)" do
    {:tabs, :tree}.each do |where|
      cell = CrymbleUI::Text.new("ab")
      other = CrymbleUI::Text.new("a cell")
      grid = CrymbleUI::RecursiveGrid.new(content: [[cell.as(CrymbleUI::Widget), other.as(CrymbleUI::Widget)]])
      tabs = CrymbleUI::Tabs.new
      node = CrymbleUI::TreeNode.new("head", expanded: true)
      if where == :tabs
        tabs.add_tab("A", CrymbleUI::Text.new("one"))
        tabs.add_tab("B", grid)
        tabs.active = 1
      else
        node.add_child(grid)
      end
      app, renderer = rb_settled(where == :tabs ? tabs : node, in_column: true)
      where == :tabs ? (tabs.active = 0) : (node.expanded = false)
      renderer.settle_rendering(app)
      where == :tabs ? (tabs.active = 1) : (node.expanded = true)
      renderer.settle_rendering(app)
      x = other.bounds.x
      cell.text = "a much wider first cell"
      renderer.settle_rendering(app)
      {where, other.bounds.x > x}.should eq({where, true})
    end
  end
end

describe "a widget measured outside any tree, written, then added to one" do
  it "is planned with its new input (what it read outside is read again)" do
    t = CrymbleUI::Text.new("ab")
    row = CrymbleUI::HStack.new(spacing: 4.0)
    row.add_child(t)
    app, renderer = rb_settled(CrymbleUI::Text.new("x"), in_column: true)
    row.measure(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, Float64::INFINITY)))
    t.text = "a much longer label than it had"
    app.row.add_child(row)
    renderer.settle_rendering(app)
    row.bounds.width.should be >= t.bounds.width
    row.bounds.right.should be <= app.row.bounds.width
  end
end

describe "a widget measured outside any tree" do
  it "registers nothing: throwaway widgets reading a shared Source are not kept by it" do
    shared = CrymbleUI::Source(String).new("a\nb")
    200.times { CrymbleUI::TextInput.new(bind: shared, multiline: true).measure(CrymbleUI::BoxConstraints.new) }
    shared.layout_reader_count.should eq(0)
  end
end

describe "KeptPlans" do
  it "never lets go of the slot the standing layout took, whatever is asked after it" do
    plans = CrymbleUI::KeptPlans(Int32).new
    k1 = {CrymbleUI::BoxConstraints.new(max_width: 10.0), 0_u64, 0_u64}
    k2 = {CrymbleUI::BoxConstraints.new(max_width: 20.0), 0_u64, 0_u64}
    plans.fetch(k1) { 1 }
    plans.for_layout(k1).should eq(1)
    plans.fetch(k2) { 2 }
    plans.get?(k1).should eq(1)
    plans.get?(k2).should eq(2)
    plans.fetch({CrymbleUI::BoxConstraints.new(max_width: 30.0), 0_u64, 0_u64}) { 3 }
    plans.get?(k1).should eq(1)
    plans.get?(k2).should be_nil
  end
end

# A subtree that leaves its tree and comes back with nothing it read written meanwhile keeps its answers: its revision
# says nothing moved, so its kept plans answer and its layout is skipped (only the parent that re-adds it plans again)
describe "a subtree re-added with its inputs unchanged" do
  it "is not measured or laid out again" do
    inner = RbColumn.new(spacing: 2.0)
    3.times { |i| inner.add_child(CrymbleUI::Text.new("line #{i}")) }
    app, renderer = rb_settled(inner, in_column: true)
    app.outer.remove_child(inner)
    renderer.settle_rendering(app)
    computes = inner.computes
    full = CrymbleUI::Widget::Counters.full_layouts
    app.outer.add_child(inner)
    renderer.settle_rendering(app)
    # asked once by the outer column's new plan, answered from its kept plan; laid out: the outer column and the
    # panel above it, not the re-added column or its texts
    (inner.computes - computes).should be <= 1
    (CrymbleUI::Widget::Counters.full_layouts - full).should be <= 4
  end

  it "is measured again when what it read was written while it was out (a GUARD)" do
    text = CrymbleUI::Text.new("ab")
    inner = RbColumn.new
    inner.add_child(text)
    app, renderer = rb_settled(inner, in_column: true)
    app.outer.remove_child(inner)
    renderer.settle_rendering(app)
    computes = inner.computes
    text.text = "a much longer text than before"
    app.outer.add_child(inner)
    renderer.settle_rendering(app)
    inner.computes.should be > computes
    text.bounds.width.should eq(text.measure(CrymbleUI::BoxConstraints.new).width)
  end
end

# A menu that counts its layouts
private class RbMenu < CrymbleUI::Menu
  getter layouts = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts &+= 1
    super
  end
end

describe "a same-size label write to an open menu's item" do
  it "lays out neither the menu nor anything above it: the label column is its dropdown's" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 800, 600)
    menubar = CrymbleUI::MenuBar.new
    menu = RbMenu.new("File")
    item = CrymbleUI::MenuItem.new("Open")
    other = CrymbleUI::MenuItem.new("Save")
    menu.add_child(item)
    menu.add_child(other)
    menubar.add_child(menu)
    window.add_child(menubar)
    app.root_widget = window
    renderer.settle_rendering(app)
    menu.on_click
    renderer.settle_rendering(app)
    size = item.bounds.size
    layouts, roots = menu.layouts, CrymbleUI::Widget::Counters.layout_count
    item.label_text = "Shut" # as wide as "Open" in the test font
    renderer.settle_rendering(app)
    item.bounds.size.should eq(size) # the instrument: the write kept the size
    {menu.layouts - layouts, CrymbleUI::Widget::Counters.layout_count - roots}.should eq({0, 0})
  end
end

describe "a menu opened again" do
  it "lays out none of its items again when nothing they read changed" do
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 800, 600)
    menubar = CrymbleUI::MenuBar.new
    menu = CrymbleUI::Menu.new("File")
    items = (0...6).map { |i| CrymbleUI::MenuItem.new("Item #{i}") }
    items.each { |item| menu.add_child(item) }
    menubar.add_child(menu)
    window.add_child(menubar)
    app.root_widget = window
    renderer.settle_rendering(app)
    menu.on_click
    renderer.settle_rendering(app)
    menu.on_click
    renderer.settle_rendering(app)
    full = CrymbleUI::Widget::Counters.full_layouts
    menu.on_click
    renderer.settle_rendering(app)
    # the new popup lays itself out; each item keeps its layout
    (CrymbleUI::Widget::Counters.full_layouts - full).should be < items.size
  end
end

# A container placing its one child by an undeclared field only its perform_layout reads (no setter of its own): the
# read alone makes the field a placement input
private class RbPlacer < CrymbleUI::Widget
  reactive_property shift : Float64 = 0.0
  getter layouts = 0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(200.0, 40.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts &+= 1
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(@bounds.size), position + CrymbleUI::Vec2.new(shift, 0.0)) }
  end
end

describe "a write to what only a widget's perform_layout reads (placement)" do
  it "re-lays out that widget alone, with no setter marking it" do
    placer = RbPlacer.new
    child = CrymbleUI::Text.new("placed")
    placer.add_child(child)
    app, renderer = rb_settled(placer, in_column: true)
    x = child.bounds.x
    layouts = placer.layouts
    cost = rb_cost(app, renderer) { placer.shift = 30.0 }
    child.bounds.x.should eq(x + 30.0)
    (placer.layouts - layouts).should eq(1)
    cost.should eq({0, 0, 0}) # nothing above it measured or laid out
  end
end

# A widget that never lets the frame's layout settle: laid out by its parent it writes what its child's measure reads
# (the child is told, its size moves: the flush lays this one out again), laid out by the flush it marks the tree (the
# next root pass lays it out again)
private class RbTicked < CrymbleUI::Widget
  reactive_property tick : Int32 = 0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(10.0 + tick % 2, 10.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end
end

private class RbRemarker < CrymbleUI::Widget
  @ticked = RbTicked.new

  def initialize
    super()
    add_child(@ticked)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(10.0, 10.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @ticked.layout(CrymbleUI::BoxConstraints.loose(@bounds.size), position)
    if CrymbleUI::Widget.flushing?
      mark_needs_layout
    else
      @ticked.tick = @ticked.tick + 1
    end
  end
end

describe "App#prepare_layout" do
  it "refuses a frame whose layout never settles (an invariant: the flush asserts, the root is a relayout boundary)" do
    app = TestApp.new
    window = CrymbleUI::Window.new("rb", 800, 600)
    window.add_child(RbRemarker.new)
    app.root_widget = window
    expect_raises(CrymbleUI::InvariantViolation, /the layout flush does not settle/) do
      app.prepare_layout(CrymbleUI::Size.new(800.0, 600.0))
    end
  end
end

# A leaf whose layout writes another widget's reactive field the value it holds already - an equal write, a no-op
private class RbEqualWriter < CrymbleUI::Widget
  reactive_property label : String = "Column A"
  getter layouts = 0
  getter target = RbDerivedLeaf.new

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    label # a measure input that leaves the size alone
    constraints.constrain(CrymbleUI::Size.new(30.0, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts &+= 1
    @target.tint = 0
    @bounds = CrymbleUI::Rect.new(position, constraints.constrain(CrymbleUI::Size.new(30.0, 12.0)))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

describe "a layout that writes another widget's field the value it holds" do
  it "lays out nobody: a same-size write to its input does not lay it out again" do
    writer = RbEqualWriter.new
    app, renderer = rb_settled(writer)
    layouts = writer.layouts
    writer.label = "Column B"
    renderer.settle_rendering(app)
    (writer.layouts - layouts).should eq(0)
  end
end

# A font twice as wide as the test font
private class RbWideFont < CrymbleUI::Testing::TestFont
  def measure_text(text : String, size : Float64) : CrymbleUI::Size
    narrow = super
    CrymbleUI::Size.new(narrow.width * 2.0, narrow.height)
  end
end

describe "a container's kept plan after a font change" do
  it "is planned again: the font is an input of every plan, as of every held answer" do
    loose = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))
    builders = {
      "VStack"        => ->{ CrymbleUI::VStack.new.tap(&.add_child(CrymbleUI::Text.new("abcdef"))).as(CrymbleUI::Widget) },
      "RecursiveGrid" => ->{ CrymbleUI::RecursiveGrid.new(content: [[CrymbleUI::Text.new("abcdef").as(CrymbleUI::Widget)]]).as(CrymbleUI::Widget) },
    }
    builders.each do |name, build|
      old = CrymbleUI::Widget.font
      container = build.call
      narrow = container.measure(loose)
      begin
        CrymbleUI::Widget.font = RbWideFont.new
        fresh = build.call.measure(loose)
        {name, fresh.width > narrow.width}.should eq({name, true}) # the instrument: the font moves the size
        {name, container.measure(loose)}.should eq({name, fresh})
      ensure
        CrymbleUI::Widget.font = old
      end
    end
  end
end

describe "a layout after a font change" do
  it "is not skipped at the constraints it was last given: the font is an input of every layout, as of every plan" do
    loose = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))
    old = CrymbleUI::Widget.font
    text = CrymbleUI::Text.new("abcdef")
    text.layout(loose, CrymbleUI::Vec2.zero)
    narrow = text.bounds.width
    begin
      CrymbleUI::Widget.font = RbWideFont.new
      text.layout(loose, CrymbleUI::Vec2.zero)
      wide = CrymbleUI::Text.new("abcdef").measure(loose).width
      (wide > narrow).should be_true # the instrument: the font moves the size
      text.bounds.width.should eq(CrymbleUI::Fixed.snap_f(wide))
    ensure
      CrymbleUI::Widget.font = old
    end
  end
end

describe "a size query asked between a write and the flush" do
  it "answers the written input: the write's tells reach the askers first (their kept plans and memos then miss)" do
    text = CrymbleUI::Text.new("ab")
    app, renderer = rb_settled(text)
    c = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))
    before = app.row.measure(c)
    text.text = "a much longer label than it had"
    fresh = CrymbleUI::HStack.new(spacing: 4.0).tap do |r|
      r.add_child(CrymbleUI::Text.new("a much longer label than it had"))
      r.add_child(CrymbleUI::Button.new("right"))
    end.measure(c)
    (fresh.width > before.width).should be_true # the instrument
    app.row.measure(c).should eq(fresh)
    app.outer.measure(c).width.should be >= fresh.width
  end
end

# Sized by another widget's answer: asks `source` its unbounded measure
private class RbAsker < CrymbleUI::Widget
  def initialize(@source : CrymbleUI::Widget)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(@source.measure(CrymbleUI::BoxConstraints.new).width, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

describe "a widget asked by many askers (more answers than any fixed record holds)" do
  it "tells each of them, and a same-size write lays out nothing above them" do
    source = CrymbleUI::Text.new("Column A")
    column = CrymbleUI::VStack.new
    askers = (0...12).map { RbAsker.new(source) }
    column.add_child(source)
    askers.each { |a| column.add_child(a) }
    app, renderer = rb_settled(column, in_column: true)
    # (12 askers: more than the 8 answers the record held before it walked up)
    rb_cost(app, renderer) { source.text = "Column B" }[0].should eq(0)
    source.text = "a much longer column title"
    renderer.settle_rendering(app)
    askers.map(&.bounds.width).uniq.should eq([source.bounds.width])
  end
end
