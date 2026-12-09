require "../spec_helper"
require "../../src/testing/own_executable"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# NO LINK CLOSES A CHAIN. Adding a widget to itself, an ancestor to one of its descendants, or a widget to one that
# acts within it (the act chain: a popup's next link is its anchor) raises ArgumentError naming both, before anything
# changes - whatever made it an ancestor: a listed child, or a link with no list membership (a Window's overlay, a
# closed Menu's item, a VirtualMatrix's ruler) - and whichever way the add links it: add_child, set_content. Without
# the guard such an add recurses without end inside add_child (the subtree walks, mark_needs_layout up the parents) or
# loops in a walk - at once, or in the next frame (Window#follow_anchors walks the act chain) - and takes the process
# with it, so each example runs the add in a CHILD process: this very spec binary re-run on this one example (`-e`,
# its description unique; SPEC_SPLIT removed so a slice filter cannot drop it). The child prints, flushed,
# CHILD_START, the state, BEFORE_ADD, does the add, then AFTER_ADD and either "RAISED: <message>" with the state
# again, or NO_RAISE - then, where the example has an App, FRAME_START, one frame, FRAME_DONE. The state is each
# widget's list and link, a window's overlays, a menu's open dropdown. The parent judges its output:
# - the refusal (green): the RAISED line names both widgets, the state printed after equals the state before, the
#   frame after it returned, the census lines the child printed at its end are 0, and exactly one example ran;
# - the overflow (RED): CHILD_START once, BEFORE_ADD without AFTER_ADD, and "Stack overflow" in its output (a child
#   that overflowed exits without Spec's summary);
# - the endless walk (RED): BEFORE_ADD without AFTER_ADD, the child killed by a signal - on Unix it runs under a
#   limit of CHILD_CPU_SECONDS of CPU time (`ulimit -t`: work done, not time passed - a loaded machine stretches the
#   wall clock, not the count), which a refusal stays far below (well under a second) and a parent walk looping on a
#   cycle reaches; elsewhere it is waited for to its end (a hung run, which the CI step's timeout-minutes stops);
# - the endless frame (RED): the add returned, the frame after it did not (killed at the CPU limit);
# - anything else fails as a wrong reason, printing the child's output.

# The CPU seconds a child may spend (Unix): a refusal needs well under one
CHILD_CPU_SECONDS = 60

CYCLE_CHILD = ENV["CRYMBLE_CYCLE_CHILD"]?

# Each widget's list and its link (a link with no list membership counts: an overlay's, a closed menu's item's), a
# window's overlays, a menu's open dropdown - what an add or a close can leave behind
private def cycle_lists(widgets : Array(CrymbleUI::Widget)) : String
  widgets.map do |w|
    state = "#{w.id}=[#{w.children.map(&.id).join(",")}]^#{w.parent.try(&.id) || "-"}"
    w.as?(CrymbleUI::Window).try { |win| state += "{overlays #{win.overlays.map(&.id).join(",")}}" }
    w.as?(CrymbleUI::Popup).try { |pop| state += "{anchor #{pop.anchor.try(&.id) || "-"}}" }
    w.as?(CrymbleUI::Menu).try { |m| state += "{open #{m.open?} #{m.current_popup.try(&.id) || "-"}}" }
    state
  end.join(" ")
end

private def cycle_child(description : String, widgets : Array(CrymbleUI::Widget), frame : Proc(Nil)? = nil, &act) : Nil
  STDOUT.puts "CHILD_START #{description}"
  STDOUT.puts "LISTS #{cycle_lists(widgets)}"
  STDOUT.puts "BEFORE_ADD"
  STDOUT.flush
  begin
    act.call
    STDOUT.puts "AFTER_ADD"
    STDOUT.puts "NO_RAISE"
  rescue ex : ArgumentError
    STDOUT.puts "AFTER_ADD"
    STDOUT.puts "RAISED: #{ex.message}"
  end
  STDOUT.puts "LISTS #{cycle_lists(widgets)}"
  STDOUT.flush
  if f = frame
    STDOUT.puts "FRAME_START"
    STDOUT.flush
    f.call
    STDOUT.puts "FRAME_DONE"
    STDOUT.flush
  end
end

private def cycle_judge(description : String, names : Array(String), frame : Bool = false) : Nil
  captured = IO::Memory.new
  env = {"CRYMBLE_CYCLE_CHILD" => description, "SPEC_SPLIT" => nil} of String => String?
  # Waited for to its end: no verdict on time (a guard that recursed without end overflows the child's stack, below;
  # one that loops in a parent walk spends its CPU limit)
  command, args = CrymbleUI::Testing.own_executable, ["-e", description]
  {% if flag?(:unix) %}
    command, args = "/bin/sh", ["-c", "ulimit -t #{CHILD_CPU_SECONDS} && exec \"$0\" \"$@\"", command] + args
  {% end %}
  status = Process.run(command, args, env: env, output: captured, error: captured)
  out = captured.to_s
  lines = out.lines
  starts = lines.count(&.==("CHILD_START #{description}"))
  lists = lines.select(&.starts_with?("LISTS "))
  raised = lines.find(&.starts_with?("RAISED: "))
  census = lines.select(&.matches?(/^\[(surfaces|layers|frames)\] .*: \d+$/))
  if raised && names.all? { |n| raised.includes?(n) } && lists.size == 2 && lists[0] == lists[1] && starts == 1 &&
     out.includes?("1 examples") && (!frame || lines.includes?("FRAME_DONE")) && !census.empty? &&
     census.all?(&.ends_with?(": 0"))
    return # refused, naming both, nothing changed, nothing left behind
  end
  if starts == 1 && lines.includes?("BEFORE_ADD") && !lines.includes?("AFTER_ADD") && out.includes?("Stack overflow")
    fail "the add recursed without end (the child overflowed its stack): no cycle guard"
  end
  if starts == 1 && lines.includes?("BEFORE_ADD") && !lines.includes?("AFTER_ADD") && status.signal_exit?
    fail "the add never returned (a walk looped until the child's CPU limit killed it: #{status}): no cycle guard"
  end
  if starts == 1 && lines.includes?("FRAME_START") && !lines.includes?("FRAME_DONE") && status.signal_exit?
    fail "the frame after the add never returned (a walk looped until the child's CPU limit killed it: #{status})"
  end
  fail "wrong reason - the child's output:\n#{out}"
end

describe "add_child refusing a cycle" do
  it "refuses a widget added to itself (cycle: self-add)" do
    if CYCLE_CHILD == "refuses a widget added to itself (cycle: self-add)"
      a = CrymbleUI::VStack.new(id: "cyc_self")
      cycle_child(CYCLE_CHILD.not_nil!, [a.as(CrymbleUI::Widget)]) { a.add_child(a) }
    else
      cycle_judge("refuses a widget added to itself (cycle: self-add)", ["cyc_self"])
    end
  end

  it "refuses an ancestor added to its descendant (cycle: ancestor-add)" do
    if CYCLE_CHILD == "refuses an ancestor added to its descendant (cycle: ancestor-add)"
      a = CrymbleUI::VStack.new(id: "cyc_top")
      b = CrymbleUI::VStack.new(id: "cyc_mid")
      c = CrymbleUI::VStack.new(id: "cyc_low")
      a.add_child(b)
      b.add_child(c)
      cycle_child(CYCLE_CHILD.not_nil!, [a, b, c] of CrymbleUI::Widget) { c.add_child(a) }
    else
      cycle_judge("refuses an ancestor added to its descendant (cycle: ancestor-add)", ["cyc_low", "cyc_top"])
    end
  end

  it "refuses a scroll view's ancestor as its content (cycle: set_content)" do
    if CYCLE_CHILD == "refuses a scroll view's ancestor as its content (cycle: set_content)"
      a = CrymbleUI::VStack.new(id: "cyc_holder")
      sv = CrymbleUI::ScrollView.new(max_height: 50.0, id: "cyc_sv")
      a.add_child(sv)
      cycle_child(CYCLE_CHILD.not_nil!, [a, sv] of CrymbleUI::Widget) { sv.set_content(a) }
    else
      cycle_judge("refuses a scroll view's ancestor as its content (cycle: set_content)", ["cyc_sv", "cyc_holder"])
    end
  end
end

# A widget whose ancestors link it without listing it: refused as the listed case is (RED while the guard asked only a
# widget with listed children: the add linked a cycle)
private class CycAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...4).to_a, (0...3).to_a}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("r#{row}c#{col}")
  end
end

private class CycMatrixApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VirtualMatrix.new(CycAdapter.new, id: "cyc_matrix")
  end
end

# A widget whose ancestors link it without listing it: refused as the listed case is. RED on main only the closed
# menu's item (the old guard asked only a widget with listed children); the window case is refused on main by Window's
# root rule (a Window takes no parent), the matrix case by the old guard (the matrix lists its scroll view)
describe "add_child refusing a cycle through a link no list holds" do
  it "refuses a window with no listed children added to its overlay (cycle: overlay)" do
    if CYCLE_CHILD == "refuses a window with no listed children added to its overlay (cycle: overlay)"
      w = CrymbleUI::Window.new("W", 200, 100, id: "cyc_window")
      popup = CrymbleUI::Popup.new(id: "cyc_popup")
      w.add_overlay(popup)
      cycle_child(CYCLE_CHILD.not_nil!, [w, popup] of CrymbleUI::Widget) { popup.add_child(w) }
    else
      cycle_judge("refuses a window with no listed children added to its overlay (cycle: overlay)",
        ["cyc_popup", "cyc_window"])
    end
  end

  it "refuses a closed menu added to one of its items (cycle: menu item)" do
    if CYCLE_CHILD == "refuses a closed menu added to one of its items (cycle: menu item)"
      menu = CrymbleUI::Menu.new("File", id: "cyc_menu")
      item = CrymbleUI::VStack.new(id: "cyc_item")
      menu.add_child(item)
      cycle_child(CYCLE_CHILD.not_nil!, [menu, item] of CrymbleUI::Widget) { item.add_child(menu) }
    else
      cycle_judge("refuses a closed menu added to one of its items (cycle: menu item)", ["cyc_item", "cyc_menu"])
    end
  end

  it "refuses a matrix added to its column ruler (cycle: matrix chrome)" do
    if CYCLE_CHILD == "refuses a matrix added to its column ruler (cycle: matrix chrome)"
      app = CycMatrixApp.new
      app.build_tree
      CrymbleUI::Testing::TestRenderer.new(400, 200).settle_rendering(app)
      matrix = app.find("cyc_matrix").as(CrymbleUI::VirtualMatrix)
      ruler = matrix.col_ruler_widget.not_nil!
      ruler.id = "cyc_ruler"
      cycle_child(CYCLE_CHILD.not_nil!, [matrix, ruler] of CrymbleUI::Widget) { ruler.add_child(matrix) }
    else
      cycle_judge("refuses a matrix added to its column ruler (cycle: matrix chrome)", ["cyc_ruler", "cyc_matrix"])
    end
  end
end

# THE ACT CHAIN. A popup's next link is its anchor (Popup#acts_within), so a parent link can close a chain on it that
# the parent chain does not show: the add is refused before anything changes, and the frame after it (follow_anchors
# walks every anchored popup's chain) returns. RED on main for every example but the closed self-add (refused there
# by the self check): the add was accepted, and that frame looped forever.
private def cyc_open_menu(prefix : String)
  w = CrymbleUI::Window.new("W", 300, 200, id: "#{prefix}_window")
  menu = CrymbleUI::Menu.new("File", id: "#{prefix}_menu")
  item = CrymbleUI::VStack.new(id: "#{prefix}_item")
  menu.add_child(item)
  w.add_child(menu)
  app = TestApp.new
  app.root_widget = w
  renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
  renderer.render_frame(app)
  menu.on_click
  renderer.render_frame(app)
  dropdown = menu.current_popup.not_nil!
  dropdown.id = "#{prefix}_dropdown"
  {w, menu, item, dropdown, -> { renderer.render_frame(app); nil }}
end

describe "add_child refusing a cycle on the act chain" do
  it "refuses an open menu added to one of its items (act chain: open menu item)" do
    if CYCLE_CHILD == "refuses an open menu added to one of its items (act chain: open menu item)"
      w, menu, item, dropdown, frame = cyc_open_menu("cyc_om")
      cycle_child(CYCLE_CHILD.not_nil!, [w, menu, item, dropdown] of CrymbleUI::Widget, frame) { item.add_child(menu) }
    else
      cycle_judge("refuses an open menu added to one of its items (act chain: open menu item)",
        ["cyc_om_menu", "cyc_om_item"], frame: true)
    end
  end

  it "refuses an open menu added to itself (act chain: open self-add)" do
    if CYCLE_CHILD == "refuses an open menu added to itself (act chain: open self-add)"
      w, menu, item, dropdown, frame = cyc_open_menu("cyc_os")
      cycle_child(CYCLE_CHILD.not_nil!, [w, menu, item, dropdown] of CrymbleUI::Widget, frame) { menu.add_child(menu) }
    else
      cycle_judge("refuses an open menu added to itself (act chain: open self-add)", ["cyc_os_menu", "cyc_os_dropdown"],
        frame: true)
    end
  end

  it "refuses a closed menu added to itself (self-add: refused on main by the self check)" do
    if CYCLE_CHILD == "refuses a closed menu added to itself (self-add: refused on main by the self check)"
      menu = CrymbleUI::Menu.new("File", id: "cyc_cs_menu")
      item = CrymbleUI::VStack.new(id: "cyc_cs_item")
      menu.add_child(item)
      cycle_child(CYCLE_CHILD.not_nil!, [menu, item] of CrymbleUI::Widget) { menu.add_child(menu) }
    else
      cycle_judge("refuses a closed menu added to itself (self-add: refused on main by the self check)", ["cyc_cs_menu"])
    end
  end

  it "refuses a popup adopting its own anchor (act chain: anchor)" do
    if CYCLE_CHILD == "refuses a popup adopting its own anchor (act chain: anchor)"
      w = CrymbleUI::Window.new("W", 300, 200, id: "cyc_an_window")
      a = CrymbleUI::Text.new("a", id: "cyc_an_anchor") # a leaf: only the anchor link names it (no parent link)
      w.add_child(a)
      app = TestApp.new
      app.root_widget = w
      renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
      renderer.render_frame(app)
      pop = CrymbleUI::Popup.new(id: "cyc_an_popup")
      pop.anchor = a
      w.add_overlay(pop)
      renderer.render_frame(app)
      frame = -> { renderer.render_frame(app); nil }
      cycle_child(CYCLE_CHILD.not_nil!, [w, a, pop] of CrymbleUI::Widget, frame) { pop.add_child(a) }
    else
      cycle_judge("refuses a popup adopting its own anchor (act chain: anchor)", ["cyc_an_anchor", "cyc_an_popup"],
        frame: true)
    end
  end

  # The chain through an anchor further down: a popup anchored at a widget inside a container, the container added
  # into that popup's content
  it "refuses a container added into a popup anchored inside it (act chain: through an anchor)" do
    if CYCLE_CHILD == "refuses a container added into a popup anchored inside it (act chain: through an anchor)"
      w = CrymbleUI::Window.new("W", 300, 200, id: "cyc_th_window")
      box = CrymbleUI::VStack.new(id: "cyc_th_box")
      x = CrymbleUI::Text.new("x", id: "cyc_th_x")
      box.add_child(x)
      w.add_child(box)
      app = TestApp.new
      app.root_widget = w
      renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
      renderer.render_frame(app)
      pop = CrymbleUI::Popup.new(id: "cyc_th_popup")
      inner = CrymbleUI::VStack.new(id: "cyc_th_inner")
      pop.add_child(inner)
      pop.anchor = x
      w.add_overlay(pop)
      renderer.render_frame(app)
      frame = -> { renderer.render_frame(app); nil }
      cycle_child(CYCLE_CHILD.not_nil!, [w, box, pop, inner] of CrymbleUI::Widget, frame) { inner.add_child(box) }
    else
      cycle_judge("refuses a container added into a popup anchored inside it (act chain: through an anchor)",
        ["cyc_th_box", "cyc_th_inner"], frame: true)
    end
  end

  # The anchor's writer asks the same: clearing an anchor makes the parent the popup's next link. P1 (anchored in the
  # window) is linked under y, which lies in P2's content, P2 anchored inside P1's content: accepted while P1 keeps its
  # anchor; clearing it would make y its act link, and y -> P2 -> its anchor -> P1 reaches P1
  it "refuses clearing a popup's anchor when its parent lies on its act chain (act chain: clearing an anchor)" do
    if CYCLE_CHILD == "refuses clearing a popup's anchor when its parent lies on its act chain (act chain: clearing an anchor)"
      w = CrymbleUI::Window.new("W", 300, 200, id: "cyc_ca_window")
      x0 = CrymbleUI::VStack.new(id: "cyc_ca_x0")
      w.add_child(x0)
      p1 = CrymbleUI::Popup.new(id: "cyc_ca_p1")
      q = CrymbleUI::Text.new("q", id: "cyc_ca_q")
      p1.add_child(q)
      p1.anchor = x0
      w.add_overlay(p1)
      p2 = CrymbleUI::Popup.new(id: "cyc_ca_p2")
      y = CrymbleUI::VStack.new(id: "cyc_ca_y")
      p2.add_child(y)
      p2.anchor = q
      w.add_overlay(p2)
      y.add_child(p1) # accepted: p1 keeps its anchor as its next act link
      cycle_child(CYCLE_CHILD.not_nil!, [w, x0, p1, q, p2, y] of CrymbleUI::Widget) { p1.anchor = nil }
    else
      cycle_judge("refuses clearing a popup's anchor when its parent lies on its act chain (act chain: clearing an anchor)",
        ["cyc_ca_p1", "cyc_ca_y"])
    end
  end
end

# THE LINKS THAT CLOSE NO CHAIN, accepted as before - each popup-linking shape of the library, and a frame after it
describe "popup links that close no chain" do
  it "an overlay anchored inside its window, with content of its own" do
    w = CrymbleUI::Window.new("W", 300, 200)
    a = CrymbleUI::VStack.new(id: "a")
    a.add_child(CrymbleUI::Text.new("a"))
    w.add_child(a)
    app = TestApp.new
    app.root_widget = w
    renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
    renderer.render_frame(app)
    pop = CrymbleUI::Popup.new(id: "pop")
    pop.anchor = a
    w.add_overlay(pop)
    pop.add_child(CrymbleUI::Text.new("in it", id: "t"))
    renderer.render_frame(app)
    w.overlays.should eq([pop] of CrymbleUI::Widget)
    pop.children.map(&.id).should eq(["t"])
  end

  it "a popup anchored inside another anchored popup" do
    w = CrymbleUI::Window.new("W", 300, 200)
    a = CrymbleUI::VStack.new(id: "a")
    a.add_child(CrymbleUI::Text.new("a"))
    w.add_child(a)
    app = TestApp.new
    app.root_widget = w
    renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
    renderer.render_frame(app)
    outer = CrymbleUI::Popup.new(id: "outer")
    x = CrymbleUI::Text.new("x", id: "x")
    outer.add_child(x)
    outer.anchor = a
    w.add_overlay(outer)
    inner = CrymbleUI::Popup.new(id: "inner")
    inner.add_child(CrymbleUI::Text.new("y"))
    inner.anchor = x
    w.add_overlay(inner)
    renderer.render_frame(app)
    w.overlays.map(&.id).should eq(["outer", "inner"])
    inner.within?(outer).should be_true
  end

  it "a combo box's list opened, and a menu with a submenu opened" do
    w = CrymbleUI::Window.new("W", 400, 300)
    combo = CrymbleUI::ComboBox.new(["one", "two"], id: "combo")
    menu = CrymbleUI::Menu.new("File", id: "menu")
    sub = CrymbleUI::Menu.new("More", id: "sub")
    sub.add_child(CrymbleUI::VStack.new(id: "deep"))
    menu.add_child(sub)
    w.add_child(combo)
    w.add_child(menu)
    app = TestApp.new
    app.root_widget = w
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.render_frame(app)
    combo.expand
    renderer.render_frame(app)
    combo.current_popup.should_not be_nil
    menu.on_click
    renderer.render_frame(app)
    sub.on_click
    renderer.render_frame(app)
    menu.open?.should be_true
    sub.open?.should be_true
  end

  # An anchored popup's next act link stays its anchor whatever its parent: linked under a popup anchored inside it,
  # it closes no chain (the link only - an anchored popup lies among its window's overlays: its layout refuses the tree)
  it "an anchored popup linked under a popup anchored inside it (its act link stays its anchor)" do
    a = CrymbleUI::VStack.new(id: "a")
    outer = CrymbleUI::Popup.new(id: "outer")
    x = CrymbleUI::Text.new("x", id: "x")
    outer.add_child(x)
    outer.anchor = a
    inner = CrymbleUI::Popup.new(id: "inner")
    inner.anchor = x
    inner.add_child(outer)
    outer.parent.should be(inner)
    outer.acts_within.should be(a)
  end

  # A popup anchored at its own parent: its next link is the anchor, the widget it hangs under - no cycle
  it "a popup anchored at its own parent (its act link is that parent)" do
    w = CrymbleUI::Window.new("W", 300, 200)
    a = CrymbleUI::VStack.new(id: "a")
    w.add_child(a)
    pop = CrymbleUI::Popup.new(id: "pop")
    pop.add_child(CrymbleUI::Text.new("in it", id: "t"))
    a.add_child(pop)
    pop.anchor = a
    pop.anchor.should be(a)
    pop.acts_within.should be(a)
    pop.parent.should be(a)
  end

  it "a popup in the tree as a child (a DSL popup, no anchor)" do
    w = CrymbleUI::Window.new("W", 300, 200)
    pop = CrymbleUI::Popup.new(id: "pop")
    pop.add_child(CrymbleUI::Text.new("in it", id: "t"))
    w.add_child(pop)
    app = TestApp.new
    app.root_widget = w
    renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
    renderer.render_frame(app)
    pop.parent.should be(w)
  end
end

# THE COST: an add of a widget no link ever named as parent or anchor walks no chain - a DSL build's fresh leaves
describe "add_child of a fresh widget" do
  it "walks no chain; a widget that is someone's parent walks once" do
    root = CrymbleUI::VStack.new
    deep = root
    10.times { deep = CrymbleUI::VStack.new.tap { |v| deep.add_child(v) } }
    CrymbleUI::Widget::Counters.cycle_walks = 0_u64
    50.times { deep.add_child(CrymbleUI::Text.new("leaf")) }
    CrymbleUI::Widget::Counters.cycle_walks.should eq(0)
    holder = CrymbleUI::VStack.new
    holder.add_child(CrymbleUI::Text.new("in it"))
    deep.add_child(holder)
    CrymbleUI::Widget::Counters.cycle_walks.should eq(1)
  end
end

# Every add that closes no cycle goes on as before: a re-add, a move, a move up the tree, a widget whose own children
# are linked without a list, a kept instance a rebuild places again
private class CycKeptApp < CrymbleUI::App
  getter kept = CrymbleUI::Text.new("kept", id: "cyc_kept")
  property flip = false

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("K", 200, 100)
    a = CrymbleUI::VStack.new(id: "cyc_a")
    b = CrymbleUI::VStack.new(id: "cyc_b")
    (flip ? b : a).add_child(@kept)
    window.add_child(a)
    window.add_child(b)
    window
  end
end

describe "add_child of a widget that closes no cycle" do
  it "re-adds a child to its own parent: it moves to the end" do
    a = CrymbleUI::VStack.new(id: "a")
    b = CrymbleUI::VStack.new(id: "b")
    b.add_child(CrymbleUI::Text.new("in b"))
    c = CrymbleUI::Text.new("c", id: "c")
    a.add_child(b)
    a.add_child(c)
    a.add_child(b)
    a.children.map(&.id).should eq(["c", "b"])
    b.parent.should be(a)
  end

  it "moves a subtree from one sibling to another" do
    root = CrymbleUI::VStack.new(id: "root")
    x = CrymbleUI::VStack.new(id: "x")
    y = CrymbleUI::VStack.new(id: "y")
    z = CrymbleUI::VStack.new(id: "z")
    z.add_child(CrymbleUI::Text.new("leaf"))
    root.add_child(x)
    root.add_child(y)
    x.add_child(z)
    y.add_child(z)
    x.children.should be_empty
    y.children.map(&.id).should eq(["z"])
    z.parent.should be(y)
  end

  it "takes a former descendant up the tree (a grandchild to its grandparent)" do
    a = CrymbleUI::VStack.new(id: "a")
    b = CrymbleUI::VStack.new(id: "b")
    c = CrymbleUI::VStack.new(id: "c")
    c.add_child(CrymbleUI::Text.new("in c"))
    a.add_child(b)
    b.add_child(c)
    a.add_child(c)
    a.children.map(&.id).should eq(["b", "c"])
    b.children.should be_empty
    c.parent.should be(a)
  end

  it "adds a closed menu with items where it is no ancestor, and to a window with an overlay and the overlay" do
    bar = CrymbleUI::HStack.new(id: "bar")
    menu = CrymbleUI::Menu.new("File", id: "menu")
    item = CrymbleUI::VStack.new(id: "item")
    menu.add_child(item)
    bar.add_child(menu)
    menu.parent.should be(bar)
    item.parent.should be(menu)
    inner = CrymbleUI::VStack.new(id: "inner")
    item.add_child(inner) # under an item: the item's own list
    inner.parent.should be(item)

    w = CrymbleUI::Window.new("W", 200, 100, id: "w")
    popup = CrymbleUI::Popup.new(id: "popup")
    w.add_overlay(popup)
    w.add_child(CrymbleUI::VStack.new(id: "panel"))
    w.children.map(&.id).should eq(["panel"])
    popup.add_child(CrymbleUI::Text.new("in the popup", id: "t"))
    popup.children.map(&.id).should eq(["t"])
  end

  it "re-adopts a kept instance a rebuild places elsewhere" do
    app = CycKeptApp.new
    app.build_tree
    app.kept.parent.try(&.id).should eq("cyc_a")
    app.flip = true
    app.rebuild
    app.kept.parent.try(&.id).should eq("cyc_b")
    app.find("cyc_a").not_nil!.children.should be_empty
  end
end
