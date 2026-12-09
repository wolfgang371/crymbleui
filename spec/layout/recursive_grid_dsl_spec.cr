require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"
require "../../src/testing/perf_counters"

# A DSL GRID'S CONTENT IS BUILT LIKE ANY CONTAINER'S: the block of `recursive_grid` builds with the same builder as a
# vstack's block and returns the rows; the grid takes every cell the rows name. What the user sees of it: each cell in
# its own row and column, each widget inside the container it was built in (a vstack in a cell holds what its block
# made - whatever kind), each once, with the path a rebuild pairs it by - so a rebuild carries its state (focus).

private class RgDslApp < CrymbleUI::App
  property agreed = false
  property clicks = 0

  def build : CrymbleUI::Widget
    window("G", 600, 320) do
      vstack(id: "rg_holder") do
        text("above", id: "rg_above")
        recursive_grid(id: "rg_grid", spacing: 2.0) do
          [
            [text("A", id: "rg_a"), button("B", id: "rg_b") { self.clicks += 1 }],
            [vstack(id: "rg_stack", spacing: 1.0) { text("S1", id: "rg_s1"); button("S2", id: "rg_s2") { } },
             recursive_grid(id: "rg_inner", spacing: 1.0) { [[text("I1", id: "rg_i1")], [button("I2", id: "rg_i2") { }]] }],
            [text("C"), hstack { text("H1"); button("H2") { } }],
          ]
        end
        text("below", id: "rg_below")
      end
    end
  end
end

# The widening: inside a grid's vstack / hstack every builder method builds into that stack - a checkbox here was
# added to the container AROUND the grid on main (the grid's own vstack collected only text and button)
private class RgWideApp < CrymbleUI::App
  property agreed = false
  property direct = false # the oracle: the same grid made with constructors

  def build : CrymbleUI::Widget
    window("W", 400, 200) do
      vstack(id: "rw_holder") do
        if direct
          stack = CrymbleUI::VStack.new(id: "rw_stack", spacing: 10.0) # the DSL vstack's default
          stack.add_child(CrymbleUI::Text.new("top", id: "rw_top"))
          stack.add_child(CrymbleUI::Checkbox.new("Agree", checked: agreed, id: "rw_check") { self.agreed = !agreed })
          widget(CrymbleUI::RecursiveGrid.new([[CrymbleUI::Text.new("left", id: "rw_left").as(CrymbleUI::Widget), stack]], id: "rw_grid"))
        else
          recursive_grid(id: "rw_grid") do
            [[text("left", id: "rw_left"), vstack(id: "rw_stack") {
              text("top", id: "rw_top")
              checkbox("Agree", checked: agreed, id: "rw_check") { self.agreed = !agreed }
            }]]
          end
        end
      end
    end
  end
end

# Every widget of the tree as "Class path", depth-first in list order
private def rg_tree(widget : CrymbleUI::Widget, into = [] of String) : Array(String)
  into << "#{widget.class.name.split("::").last} #{widget.path_id}"
  widget.children.each { |child| rg_tree(child, into) }
  into
end

private def rg_find?(widget : CrymbleUI::Widget, path : String) : CrymbleUI::Widget?
  return widget if widget.path_id == path
  widget.children.each { |child| rg_find?(child, path).try { |found| return found } }
  nil
end

private def rg_find(root : CrymbleUI::Widget, path : String) : CrymbleUI::Widget
  rg_find?(root, path) || raise "no widget at #{path}"
end

# A widget building a grid with the DSL, outside any App
private class RgUserDataHolder < CrymbleUI::VStack
  def grid : CrymbleUI::RecursiveGrid
    recursive_grid { [[vstack { button("U", user_data: {:hover_text => "u"}) { } }]] }
  end
end

private def rg_pixels(r : CrymbleUI::Testing::TestRenderer, w = 400, h = 200) : Array(Array(CrymbleUI::Color?))
  (0...h).map { |y| (0...w).map { |x| r.backend.get_pixel(x, y) }.to_a }.to_a
end

RG_TREE = [
  "Window Window",
  "VStack Window/rg_holder",
  "Text Window/rg_holder/rg_above",
  "RecursiveGrid Window/rg_holder/rg_grid",
  "Text Window/rg_holder/rg_grid/rg_a",
  "Button Window/rg_holder/rg_grid/rg_b",
  "VStack Window/rg_holder/rg_grid/rg_stack",
  "Text Window/rg_holder/rg_grid/rg_stack/rg_s1",
  "Button Window/rg_holder/rg_grid/rg_stack/rg_s2",
  "Text Window/rg_holder/rg_grid/C",
  "HStack Window/rg_holder/rg_grid/HStack",
  "Text Window/rg_holder/rg_grid/HStack/H1",
  "Button Window/rg_holder/rg_grid/HStack/H2",
  "RecursiveGrid Window/rg_holder/rg_grid/rg_inner",
  "Text Window/rg_holder/rg_grid/rg_inner/rg_i1",
  "Button Window/rg_holder/rg_grid/rg_inner/rg_i2",
  "Text Window/rg_holder/rg_below",
]

RG_PLACES = {
  "rg_a"           => {8.0, 32.0, 36.80078125, 34.0},
  "rg_b"           => {46.80078125, 32.0, 63.6015625, 34.0},
  "rg_stack"       => {8.0, 68.0, 36.80078125, 51.0},
  "rg_stack/rg_s1" => {8.0, 68.0, 16.80078125, 14.0},
  "rg_stack/rg_s2" => {8.0, 83.0, 36.80078125, 34.0},
  "C"              => {8.0, 121.0, 36.80078125, 34.0},
  "HStack"         => {46.80078125, 121.0, 63.6015625, 34.0},
  "HStack/H1"      => {46.80078125, 131.0, 16.80078125, 14.0},
  "HStack/H2"      => {73.6015625, 121.0, 36.80078125, 34.0},
  "rg_inner"       => {46.80078125, 68.0, 63.6015625, 51.0},
  "rg_inner/rg_i1" => {46.80078125, 68.0, 63.6015625, 14.58203125},
  "rg_inner/rg_i2" => {46.80078125, 83.58203125, 63.6015625, 35.41796875},
} # measured on main (f2ba97a0): the stack and the inner grid share row 2, whose height the inner grid's two rows make

describe "a DSL recursive_grid's content" do
  it "puts every widget once, inside the container it was built in, at the path a rebuild pairs it by" do
    ui = CrymbleUI::Testing::Driver.new(RgDslApp.new, 600, 320)
    tree = rg_tree(ui.app.root.not_nil!)
    tree.should eq(RG_TREE)
  end

  it "places each cell in its row and column (a nested grid's rows make its row neighbours span)" do
    ui = CrymbleUI::Testing::Driver.new(RgDslApp.new, 600, 320)
    root = ui.app.root.not_nil!
    rects = RG_TREE.map(&.split(' ', 2)[1]).select(&.starts_with?("Window/rg_holder/rg_grid/")).map do |path|
      b = rg_find(root, path).viewport_bounds
      {path.lchop("Window/rg_holder/rg_grid/"), {b.x, b.y, b.width, b.height}}
    end.to_h
    rects.should eq(RG_PLACES)
  end

  it "carries a cell's focus over a rebuild - a cell with an id and one without (paired by position)" do
    ["Window/rg_holder/rg_grid/rg_stack/rg_s2", "Window/rg_holder/rg_grid/HStack/H2",
     "Window/rg_holder/rg_grid/rg_inner/rg_i2"].each do |path|
      ui = CrymbleUI::Testing::Driver.new(RgDslApp.new, 600, 320)
      old = rg_find(ui.app.root.not_nil!, path)
      CrymbleUI::Widget.focus_manager.focus(old)
      ui.app.request_rebuild
      ui.settle
      now = CrymbleUI::Widget.focus_manager.focused_widget.not_nil!
      now.same?(old).should be_false # a new build's widget ...
      now.path_id.should eq(path)     # ... at the same place
      rg_find(ui.app.root.not_nil!, path).same?(now).should be_true
    end
  end

  it "acts: a cell's button clicks" do
    ui = CrymbleUI::Testing::Driver.new(app = RgDslApp.new, 600, 320)
    ui.click("rg_b")
    app.clicks.should eq(1)
  end
end

describe "a checkbox inside a DSL grid's vstack" do
  it "sits in that vstack, laid out and painted as the same grid made with constructors" do
    ui = CrymbleUI::Testing::Driver.new(RgWideApp.new, 400, 200)
    oracle_app = RgWideApp.new
    oracle_app.direct = true
    oracle = CrymbleUI::Testing::Driver.new(oracle_app, 400, 200)
    rg_tree(ui.app.root.not_nil!).should eq(rg_tree(oracle.app.root.not_nil!))
    ui.find("rw_check").parent.not_nil!.id.should eq("rw_stack")
    ui.find("rw_check").viewport_bounds.should eq(oracle.find("rw_check").viewport_bounds)
    rg_pixels(ui.renderer).should eq(rg_pixels(oracle.renderer))
  end

  it "takes the keyboard by Tab, toggles by a click, and keeps its focus and state over the rebuild" do
    ui = CrymbleUI::Testing::Driver.new(app = RgWideApp.new, 400, 200)
    10.times do
      break if ui.focused_id == "rw_check"
      ui.press("Tab")
    end
    ui.focused_id.should eq("rw_check")
    ui.click("rw_check") # its action asks the app for nothing: the rebuild below shows the new state
    app.agreed.should be_true
    app.request_rebuild
    ui.settle
    ui.checked?("rw_check").should be_true
    ui.focused_id.should eq("rw_check")
  end

  it "compiles with every option the vstack's own builder takes (a button's user_data)" do
    grid = RgUserDataHolder.new.grid
    grid.children.first.children.first.user_data[:hover_text]?.should eq("u")
  end
end

# A widget the block builds and no row names is a caller's error: it raises where the grid is built, naming what was left
# (on main a text / button / checkbox / vstack there was dropped silently, a popup / text_input / layer_box went to the
# container around the grid)
private class RgUnplacedApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("U", 300, 120) do
      vstack(id: "ru_holder") do
        recursive_grid(id: "ru_grid") do
          text("lost", id: "ru_lost")
          scroll_view(max_height: 40.0) { text("inside") }
          [[text("kept", id: "ru_kept")]]
        end
      end
    end
  end
end

describe "what a DSL grid's block builds and no row names" do
  it "raises, naming how many and which widgets, and that the block must return every widget in a row" do
    error = expect_raises(Exception, /recursive_grid: 2 widget\(s\) built in the block and placed in no row/) do
      CrymbleUI::Testing::Driver.new(RgUnplacedApp.new, 300, 120)
    end
    error.message.not_nil!.should contain("Text \"ru_lost\", ScrollView")
    error.message.not_nil!.should contain("a grid's block must return every widget it builds in a row")
  end

  it "raises for a widget of a builder method the old context lacked, too (a text_input)" do
    expect_raises(Exception, /1 widget\(s\).*TextInput "ru_input"/) do
      CrymbleUI::Testing::Driver.new(RgUnplacedInputApp.new, 300, 120)
    end
  end

  it "does not raise for a grid whose block returns everything it builds - nested grids, stacks and wrapped cells too" do
    [CrymbleUI::Testing::Driver.new(RgDslApp.new, 600, 320), CrymbleUI::Testing::Driver.new(RgWideApp.new, 400, 200),
     CrymbleUI::Testing::Driver.new(RgDuplicateApp.new("ok", true), 300, 200)].each do |ui|
      ui.app.root.should_not be_nil # built to the end
    end
  end
end

# What the block builds and then nests by hand: placed where it was nested (in a returned widget: no raise; in an unplaced
# one: only that one is named) - and a kept instance the block adds again but leaves out of every row is unplaced too
private class RgHandNestedApp < CrymbleUI::App
  property mode = :returned
  getter kept = CrymbleUI::Text.new("kept", id: "rh_kept")

  def build : CrymbleUI::Widget
    window("H", 300, 120) do
      vstack(id: "rh_holder") do
        recursive_grid(id: "rh_grid") do
          case mode
          when :returned, :unplaced
            outer = vstack(id: "rh_outer") { }
            outer.add_child(text("nested", id: "rh_nested"))
            mode == :returned ? [[outer.as(CrymbleUI::Widget)]] : [[text("k").as(CrymbleUI::Widget)]]
          when :kept_placed
            widget(kept)
            [[kept.as(CrymbleUI::Widget)]]
          else # :kept_left - added twice
            widget(kept)
            widget(kept)
            [[text("k").as(CrymbleUI::Widget)]]
          end
        end
      end
    end
  end
end

describe "a widget a DSL grid's block nests by hand, or adds again" do
  it "is placed where it was nested: inside a returned widget, no raise" do
    ui = CrymbleUI::Testing::Driver.new(RgHandNestedApp.new, 300, 120)
    ui.find("rh_nested").path_id.should eq("Window/rh_holder/rh_grid/rh_outer/rh_nested")
  end

  it "inside an unplaced widget: only that widget is named" do
    app = RgHandNestedApp.new
    app.mode = :unplaced
    expect_raises(Exception, /: 1 widget\(s\) built in the block and placed in no row \(VStack "rh_outer"\)/) do
      CrymbleUI::Testing::Driver.new(app, 300, 120)
    end
  end

  it "a kept instance left out of every row on a rebuild raises, named once" do
    app = RgHandNestedApp.new
    app.mode = :kept_placed
    ui = CrymbleUI::Testing::Driver.new(app, 300, 120)
    ui.find("rh_kept").parent.not_nil!.id.should eq("rh_grid")
    app.mode = :kept_left
    expect_raises(Exception, /: 1 widget\(s\) built in the block and placed in no row \(Text "rh_kept"\)/) { app.rebuild }
  end
end

# An inner grid built in an outer grid's block is a widget of that block: placed in a row of the outer grid it is
# fine, in no row it is named
private class RgInnerGridApp < CrymbleUI::App
  property placed = true

  def build : CrymbleUI::Widget
    window("N", 300, 120) do
      vstack(id: "ri_holder") do
        recursive_grid(id: "ri_outer") do
          inner = recursive_grid(id: "ri_inner") { [[text("i", id: "ri_i")]] }
          placed ? [[inner.as(CrymbleUI::Widget)]] : [[text("o", id: "ri_o").as(CrymbleUI::Widget)]]
        end
      end
    end
  end
end

describe "an inner DSL grid in an outer grid's block" do
  it "that is placed in a row raises nothing" do
    ui = CrymbleUI::Testing::Driver.new(RgInnerGridApp.new, 300, 120)
    ui.find("ri_i").path_id.should eq("Window/ri_holder/ri_outer/ri_inner/ri_i")
  end

  it "that is placed in no row raises, naming the inner grid" do
    app = RgInnerGridApp.new
    app.placed = false
    expect_raises(Exception, /: 1 widget\(s\) built in the block and placed in no row \(RecursiveGrid "ri_inner"\)/) do
      CrymbleUI::Testing::Driver.new(app, 300, 120)
    end
  end
end

private class RgUnplacedInputApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("U", 300, 120) do
      vstack do
        recursive_grid do
          text_input(id: "ru_input")
          [[text("kept")]]
        end
      end
    end
  end
end

# Two cells with one id: the grid warns once (the stage the block builds into is no sibling list anyone wrote); with
# cell_background_color the grid's children are id-less wrappers and nothing warns. Pinned from main (f2ba97a0).
private class RgDuplicateApp < CrymbleUI::App
  def initialize(@tag : String, @wrapped : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window("D", 300, 200) do
      vstack do
        if @wrapped
          recursive_grid(id: "rd_grid_#{@tag}", cell_background_color: CrymbleUI::Color.new(1, 2, 3, 255)) { [[text("x", id: "rd_#{@tag}"), text("y", id: "rd_#{@tag}")]] }
        else
          recursive_grid(id: "rd_grid_#{@tag}") { [[text("x", id: "rd_#{@tag}"), text("y", id: "rd_#{@tag}")]] }
        end
      end
    end
  end
end

private def rg_duplicate_warnings(tag : String, wrapped : Bool) : Int32
  before = CrymbleUI::Widget::Counters.duplicate_id_warnings
  was = CrymbleUI::Widget.enable_warnings
  CrymbleUI::Widget.enable_warnings = false
  begin
    CrymbleUI::Testing::Driver.new(RgDuplicateApp.new(tag, wrapped), 300, 200)
  ensure
    CrymbleUI::Widget.enable_warnings = was
  end
  CrymbleUI::Widget::Counters.duplicate_id_warnings - before
end

describe "two cells of a DSL grid with one id" do
  it "warn once, as on main (the stage the block builds into warns nothing)" do
    rg_duplicate_warnings("plain", false).should eq(1)
  end

  it "warn nothing with cell_background_color (the grid's children are id-less wrappers), as on main" do
    rg_duplicate_warnings("wrapped", true).should eq(0)
  end
end

# Every option the constructors take, through the builder's text / button (in a grid's vstack they compiled on main:
# the old collector forwarded them to Text.new / Button.new)
private class RgOptionsHolder < CrymbleUI::VStack
  RULER = CrymbleUI::Theme.ref(&.ruler_label)

  def grid : CrymbleUI::RecursiveGrid
    recursive_grid do
      [[vstack(id: "ro_stack") do
        text("t", id: "ro_text", padding: 7.0, background_color: CrymbleUI::Color.new(9, 8, 7, 255), color: RULER)
        button("b", id: "ro_button", text_color: RULER, background_color: RULER, border_color: RULER) { }
      end]]
    end
  end

  def loose_text : CrymbleUI::Text
    text("loose", padding: 5.0)
  end

  def default_text : CrymbleUI::Text
    text("default")
  end
end

describe "text and button options inside a DSL grid's vstack" do
  it "take effect: padding, background colour and theme-colour references reach the widgets" do
    stack = RgOptionsHolder.new.grid.children.first
    text = stack.children[0].as(CrymbleUI::Text)
    text.padding.should eq(7.0)
    text.background_color.should eq(CrymbleUI::Color.new(9, 8, 7, 255))
    text.color.should eq(CrymbleUI::Theme.current.ruler_label)
    button = stack.children[1].as(CrymbleUI::Button)
    ruler = CrymbleUI::Theme.current.ruler_label
    {button.text_color, button.background_color, button.border_color}.should eq({ruler, ruler, ruler})
  end

  it "text(padding:) takes effect outside a grid too, and the default padding stays 0" do
    holder = RgOptionsHolder.new
    holder.loose_text.padding.should eq(5.0)
    holder.default_text.padding.should eq(0.0)
    holder.default_text.background_color.should be_nil
  end
end

# The COST of a DSL grid's block: building a grid of n cells with the builder lays out and detaches no more than building
# the same grid with constructors - the block builds each cell once, into the place a row puts it (no stage that adopts
# every cell first and gives it up again: two layout marks and a list scan per cell, measured in core's scorecard)
private class RgCostHolder < CrymbleUI::VStack
  def dsl(n : Int32) : CrymbleUI::RecursiveGrid
    recursive_grid do # id-less: a holder gets many - no duplicate-id bookkeeping in what is measured
      rows = (0...n).map do |i|
        [text("t#{i}", id: "rc_t#{i}"), button("b#{i}") { }, vstack(id: "rc_s#{i}") { text("s#{i}"); button("sb#{i}") { } }] of CrymbleUI::Widget
      end
      rows << [text("last"), button("lb") { }, recursive_grid(id: "rc_inner") { [[text("i1")], [button("i2") { }]] }] of CrymbleUI::Widget
      rows
    end
  end

  def direct(n : Int32) : CrymbleUI::RecursiveGrid
    rows = (0...n).map do |i|
      stack = CrymbleUI::VStack.new(id: "rc_s#{i}", spacing: 10.0)
      stack.add_child(CrymbleUI::Text.new("s#{i}"))
      stack.add_child(CrymbleUI::Button.new("sb#{i}") { })
      [CrymbleUI::Text.new("t#{i}", id: "rc_t#{i}"), CrymbleUI::Button.new("b#{i}") { }, stack] of CrymbleUI::Widget
    end
    inner = CrymbleUI::RecursiveGrid.new([[CrymbleUI::Text.new("i1").as(CrymbleUI::Widget)], [CrymbleUI::Button.new("i2") { }.as(CrymbleUI::Widget)]], id: "rc_inner")
    rows << [CrymbleUI::Text.new("last"), CrymbleUI::Button.new("lb") { }, inner] of CrymbleUI::Widget
    grid = CrymbleUI::RecursiveGrid.new(rows)
    add_child(grid)
    grid
  end

  # Without the stacks, for the bytes: a DSL vstack captures its block (a closure where the block uses self or a local -
  # the builder's own bytes, in a grid or out of one), the constructors have none
  def dsl_flat(n : Int32) : CrymbleUI::RecursiveGrid
    recursive_grid do
      rows = (0...n).map { |i| [text("t#{i}", id: "rc_t#{i}"), button("b#{i}") { }] of CrymbleUI::Widget }
      rows << [text("last"), recursive_grid(id: "rc_inner") { [[text("i1")], [button("i2") { }]] }] of CrymbleUI::Widget
      rows
    end
  end

  def direct_flat(n : Int32) : CrymbleUI::RecursiveGrid
    rows = (0...n).map { |i| [CrymbleUI::Text.new("t#{i}", id: "rc_t#{i}"), CrymbleUI::Button.new("b#{i}") { }] of CrymbleUI::Widget }
    inner = CrymbleUI::RecursiveGrid.new([[CrymbleUI::Text.new("i1").as(CrymbleUI::Widget)], [CrymbleUI::Button.new("i2") { }.as(CrymbleUI::Widget)]], id: "rc_inner")
    rows << [CrymbleUI::Text.new("last"), inner] of CrymbleUI::Widget
    add_child(grid = CrymbleUI::RecursiveGrid.new(rows))
    grid
  end
end

# {layout marks, detach scan steps} of one build
private def rg_build_cost(& : -> CrymbleUI::RecursiveGrid) : {UInt64, UInt64}
  CrymbleUI::Widget::Counters.layout_marks = 0_u64
  CrymbleUI::Widget::Counters.detach_scan_steps = 0_u64
  yield
  {CrymbleUI::Widget::Counters.layout_marks, CrymbleUI::Widget::Counters.detach_scan_steps}
end

describe "building a DSL grid's cells" do
  it "costs the layout marks and detach scans of the same grid built with constructors, at every size" do
    [1, 8, 40].each do |n|
      dsl_holder = RgCostHolder.new
      direct_holder = RgCostHolder.new
      dsl = rg_build_cost { dsl_holder.dsl(n) }
      direct = rg_build_cost { direct_holder.direct(n) }
      rg_tree(dsl_holder).should eq(rg_tree(direct_holder)) # the same grid
      {n, dsl}.should eq({n, direct})
    end
  end

  it "allocates the bytes of the same grid built with constructors, byte for byte (nothing per build for its block)" do
    dsl = [] of Int64
    direct = [] of Int64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      dsl_holder = RgCostHolder.new
      direct_holder = RgCostHolder.new
      dsl_holder.dsl_flat(8) # the first build makes the holder's container stack: not what is measured
      direct_holder.direct_flat(8)
      [20, 220].each do |count|
        dsl << counters.measure { count.times { dsl_holder.dsl_flat(8) } }.gc_bytes
        direct << counters.measure { count.times { direct_holder.direct_flat(8) } }.gc_bytes
      end
      counters.close
    end
    # 200 more grid builds: the DSL's cost what the constructors' cost (a stage widget per build was ~950 bytes)
    (dsl[1] - dsl[0]).should eq(direct[1] - direct[0]), "DSL #{dsl}, constructors #{direct}"
  end
end
