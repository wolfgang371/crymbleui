require "../../spec_helper"
require "../../../src/crymble-ui"
require "../../../src/testing/test_renderer"

# A MATRIX LEAVING FOR GOOD RELEASES ITS CELLS, IT DOES NOT DISPOSE THEM. A cell is the adapter's (MATRIX_LAWS: a cell
# that leaves is detached, never destroyed): an adapter may keep its cell widgets and hand the same instance to the
# next matrix - after a rebuild (reconciled or not), a closed popup, a replaced root. The old matrix releases its
# active cells the way a cell leaves (layers retired, pull nodes released, an open edit committed once) before
# anything disposes its tree; the next matrix gets them back whole. The oracle is the first frame's pixels, compared
# after natural triggers (a hover, a scroll out and back, the pointer away) and after every layer is cleared and
# repainted (a stale layer buffer would hide a cell that came back empty).

private class KclSwatch < CrymbleUI::Widget
  def initialize(@color : CrymbleUI::Color)
    super(id: nil)
  end

  def perform_measure(c : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(c.max_width.finite? ? c.max_width : 80.0, 14.0)
  end

  def perform_layout(c : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(c))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @color).as(CrymbleUI::DrawPrimitive)]
  end
end

# A layer-owning cell (a LayerBox laid out where the grid puts it; public: LayerBox's reconcile macro names the class)
class KclCellBox < CrymbleUI::LayerBox
  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    super
    @bounds = CrymbleUI::Rect.new(position, @bounds.size)
  end
end

# An adapter that keeps its cell widgets (cell_paint hands back the same instance), 60 rows by 4 columns
private class KclAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter
  getter made = {} of {Int32, Int32} => CrymbleUI::Widget

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= KclCellBox.new(0.0, 0.0, nil, nil)
      .tap(&.add_child(KclSwatch.new(CrymbleUI::Color.new(0, (60 + row * 9) % 250, 40 + col * 20, 255))))
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...60).to_a, (0...4).to_a}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    { {row, col}, {row, col} }
  end
end

# `dropped`: the matrix's wrapper alternates VStack / HStack across builds, so the new matrix pairs with no old one
private class KclApp < CrymbleUI::App
  getter adapter = KclAdapter.new
  property dropped = false
  property flip = false

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("K", 500, 300)
    wrap = dropped && flip ? CrymbleUI::HStack.new : CrymbleUI::VStack.new
    wrap.add_child(CrymbleUI::VirtualMatrix.new(adapter: @adapter, id: "kcl_matrix"))
    window.add_child(wrap)
    window
  end
end

private def kcl_snap(r) : Array(Array(CrymbleUI::Color?))
  (0...300).step(7).map { |y| (0...500).step(9).map { |x| r.backend.get_pixel(x, y) }.to_a }.to_a
end

private def kcl_diff(a, b) : Int32
  n = 0
  a.each_with_index { |row, y| row.each_with_index { |c, x| n += 1 if b[y][x] != c } }
  n
end

# A hover, 8 wheel steps down and 8 back (cells detached and attached again), the pointer away; then the pixels
private def kcl_natural(app, r, matrix : CrymbleUI::Widget) : Array(Array(CrymbleUI::Color?))
  b = matrix.absolute_bounds
  at = CrymbleUI::Vec2.new(b.x + 60.0, b.y + 60.0)
  app.handle_mouse_move(at)
  r.settle_rendering(app)
  8.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -10.0), at); r.settle_rendering(app) }
  8.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, 10.0), at); r.settle_rendering(app) }
  app.handle_mouse_move(CrymbleUI::Vec2.new(495.0, 295.0))
  r.settle_rendering(app)
  kcl_snap(r)
end

# Every layer cleared and repainted from its widgets; then the pixels
private def kcl_forced(app, r) : Array(Array(CrymbleUI::Color?))
  CrymbleUI::Layer.composite_order(app.root.not_nil!).each(&.mark_needs_clear_and_render)
  r.settle_rendering(app)
  kcl_snap(r)
end

describe "a matrix leaving for good, its adapter keeping its cells" do
  {% for dropped in [false, true] %}
    # RED on HEAD: the old matrix's disposal disposes the kept cells (dead, children cut) and the new matrix shows
    # them empty - 1012 sampled pixels differ (spiked)
    it "shows the kept cells whole after rebuilds ({{ dropped ? "dropped: the new matrix pairs with no old one".id : "reconciled".id }})" do
      app = KclApp.new
      app.dropped = {{ dropped }}
      app.build_tree
      r = CrymbleUI::Testing::TestRenderer.new(500, 300)
      r.settle_rendering(app)
      before = kcl_snap(r)
      before.flatten.uniq.size.should be > 20 # instrument: the cells painted their colours
      2.times do
        app.flip = !app.flip
        app.rebuild
        r.settle_rendering(app)
      end
      matrix = app.find("kcl_matrix").not_nil!
      kcl_diff(before, kcl_natural(app, r, matrix)).should eq(0)
      kcl_diff(before, kcl_forced(app, r)).should eq(0)
      CrymbleUI::SurfaceCensus.strays.should be_empty
      CrymbleUI::SurfaceCensus.retired_in_tree.should be_empty
    end
  {% end %}

  # RED on HEAD: closing the popup disposes its subtree, the kept cells with it - 1056 sampled pixels differ (spiked)
  it "shows the kept cells whole in a new matrix after the popup that held the old one closed" do
    adapter = KclAdapter.new
    window = CrymbleUI::Window.new("P", 500, 300)
    app = TestApp.new
    app.root_widget = window
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    open = ->{
      popup = CrymbleUI::Popup.new(width: 480.0, height: 280.0, padding: 0.0)
      popup.add_child(CrymbleUI::VirtualMatrix.new(adapter: adapter, id: "kcl_popup_matrix"))
      window.add_overlay(popup)
      window.mark_needs_layout
      r.settle_rendering(app)
      popup
    }
    popup = open.call
    before = kcl_snap(r)
    before.flatten.uniq.size.should be > 20 # instrument
    window.remove_overlay(popup)
    r.settle_rendering(app)
    again = open.call
    matrix = again.children.first
    kcl_diff(before, kcl_natural(app, r, matrix)).should eq(0)
    kcl_diff(before, kcl_forced(app, r)).should eq(0)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end

  # RED on HEAD: the replaced root's leave disposes the kept cells - 1012 sampled pixels differ (spiked)
  it "shows the kept cells whole after a second build_tree replaced the root" do
    app = KclApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    before = kcl_snap(r)
    app.build_tree
    r.settle_rendering(app)
    matrix = app.find("kcl_matrix").not_nil!
    kcl_diff(before, kcl_natural(app, r, matrix)).should eq(0)
    kcl_diff(before, kcl_forced(app, r)).should eq(0)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# A MATRIX INSIDE A KEPT CELL comes back with that cell: the outer matrix releases the cell (its parent link cleared),
# and nothing inside it is told to leave - the inner matrix keeps its cells.
private class KclInnerAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter
  @made = {} of {Int32, Int32} => CrymbleUI::Widget

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= KclCellBox.new(0.0, 0.0, nil, nil)
      .tap(&.add_child(KclSwatch.new(CrymbleUI::Color.new(200, (30 + row * 40) % 250, 30 + col * 60, 255))))
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...3).to_a, (0...2).to_a}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    { {row, col}, {row, col} }
  end
end

private class KclOuterAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter
  @made = {} of {Int32, Int32} => CrymbleUI::Widget

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= CrymbleUI::VirtualMatrix.new(adapter: KclInnerAdapter.new, id: "kcl_inner_#{row}_#{col}")
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...2).to_a, (0...2).to_a}
  end

  def get_sizes : {Array(Float64), Array(Float64)}
    {[120.0, 120.0], [220.0, 220.0]}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    { {row, col}, {row, col} }
  end
end

private class KclNestApp < CrymbleUI::App
  getter adapter = KclOuterAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("N", 500, 300)
    window.add_child(CrymbleUI::VirtualMatrix.new(adapter: @adapter, id: "kcl_outer"))
    window
  end
end

describe "a matrix inside a kept cell" do
  # RED on HEAD (to confirm): the outer matrix's disposal disposes its kept cells - the inner matrices - and their
  # cells; repainted, the inner grids show empty. CODE-phase mutation: tell every collected widget (no reach check) -
  # the inner matrices release their own cells too
  it "comes back with its cell, its own cells whole" do
    app = KclNestApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    before = kcl_snap(r)
    before.flatten.uniq.size.should be > 6 # instrument: the inner cells painted
    app.rebuild
    r.settle_rendering(app)
    kcl_diff(before, kcl_forced(app, r)).should eq(0)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# AN EDIT IN PROGRESS when its matrix leaves for good is committed - exactly once, whoever ends it (MATRIX_LAWS: a
# cell that leaves has its edit committed). Counted through App, read before any teardown (TestRenderer's teardown
# disposes the tree).
private class KclEditAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter
  getter log = [] of {Int32, Int32, String}
  getter data = {} of {Int32, Int32} => String
  property keep = false
  property move_to : {Int32, Int32}? = nil # cell_assign writes this record instead and answers its rc
  property on_assign : Proc(Nil)? = nil
  @made = {} of {Int32, Int32} => CrymbleUI::Widget

  def row_count : Int32
    5
  end

  def col_count : Int32
    3
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    return make(row, col) unless keep
    @made[{row, col}] ||= make(row, col)
  end

  private def make(row, col) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: @data[{row, col}]? || "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end

  def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
    @log << {row, col, value}
    rc = move_to || {row, col}
    @data[rc] = value
    on_assign.try(&.call)
    rc
  end
end

private class KclEditApp < CrymbleUI::App
  getter adapter = KclEditAdapter.new
  property dropped = false
  property flip = false

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("E", 600, 300)
    wrap = dropped && flip ? CrymbleUI::HStack.new : CrymbleUI::VStack.new
    wrap.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "kcl_edit_matrix"))
    window.add_child(wrap)
    window
  end
end

# "XY" typed into (0, 0) of the app's matrix
private def kcl_type_edit(app) : Nil
  fm = CrymbleUI::Widget.focus_manager
  fm.focus(app.find("kcl_edit_matrix").not_nil!)
  fm.handle_text_input('X')
  fm.handle_text_input('Y')
end

describe "an edit in progress when its matrix leaves for good" do
  {% for c in [{false, false}, {true, false}, {false, true}, {true, true}] %}
    # Controls on HEAD (1 - spiked). CODE-phase mutations: for a reconciled matrix, the old matrix's proxy pointers
    # left set after copy_state_from -> 2 (the release commits again); for a dropped one, the release's commit removed
    # together with the blur's -> 0
    it "is committed exactly once across a rebuild ({{ c[0] ? "kept".id : "fresh".id }} cells, {{ c[1] ? "dropped".id : "reconciled".id }})" do
      app = KclEditApp.new
      app.adapter.keep = {{ c[0] }}
      app.dropped = {{ c[1] }}
      app.build_tree
      r = CrymbleUI::Testing::TestRenderer.new(600, 300)
      r.settle_rendering(app)
      kcl_type_edit(app)
      app.adapter.log.should be_empty # instrument: not committed yet
      app.flip = true
      app.rebuild
      r.settle_rendering(app)
      app.adapter.log.should eq([{0, 0, "XY"}])
    end
  {% end %}

  # A control on HEAD (one commit). CODE-phase mutation: the old pointers left set -> a second cell_assign at the
  # stale rc writes another record
  it "leaves every other record alone when cell_assign moves the record" do
    app = KclEditApp.new
    app.adapter.move_to = {3, 2}
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(600, 300)
    r.settle_rendering(app)
    kcl_type_edit(app)
    app.flip = true
    app.rebuild
    r.settle_rendering(app)
    app.adapter.log.size.should eq(1)
    app.adapter.data.should eq({ {3, 2} => "XY" })
  end
end

# A ComboBox cell holding the proxy focus (collapsed) across a rebuild is deactivated once
class KclCombo < CrymbleUI::ComboBox
  class_property deactivations = 0

  def deactivate_proxy_focus
    KclCombo.deactivations += 1
    super
  end
end

private class KclComboAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter
  property keep = false
  @made = {} of {Int32, Int32} => CrymbleUI::Widget

  def row_count : Int32
    4
  end

  def col_count : Int32
    2
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    return KclCombo.new(["a", "b", "c"], id: "kcl_combo_#{row}_#{col}") unless keep
    @made[{row, col}] ||= KclCombo.new(["a", "b", "c"], id: "kcl_combo_#{row}_#{col}")
  end

  def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
    {row, col}
  end
end

private class KclComboApp < CrymbleUI::App
  getter adapter = KclComboAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("C", 600, 300)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "kcl_combo_matrix"))
    window
  end
end

describe "a proxy-focused ComboBox cell across a rebuild" do
  {% for keep in [false, true] %}
    # A control on HEAD (1 - spiked). CODE-phase mutation: the old pointers left set -> 2
    it "is deactivated once ({{ keep ? "kept".id : "fresh".id }} cells)" do
      app = KclComboApp.new
      app.adapter.keep = {{ keep }}
      app.build_tree
      r = CrymbleUI::Testing::TestRenderer.new(600, 300)
      r.settle_rendering(app)
      CrymbleUI::Widget.focus_manager.focus(app.find("kcl_combo_matrix").not_nil!)
      r.settle_rendering(app)
      KclCombo.deactivations = 0
      app.rebuild
      r.settle_rendering(app)
      KclCombo.deactivations.should eq(1)
    end
  {% end %}
end

# CLOSING A POPUP OR REPLACING A ROOT that holds a matrix with an edit in progress commits the edit AT the close.
private def kcl_edit_popup(window, adapter, r, app) : CrymbleUI::Popup
  popup = CrymbleUI::Popup.new(width: 400.0, height: 200.0, padding: 0.0)
  popup.add_child(CrymbleUI::VirtualMatrix.new(adapter, id: "kcl_edit_matrix"))
  popup.on_click_outside_callback = -> { window.remove_overlay(popup); nil }
  window.add_overlay(popup)
  window.mark_needs_layout
  r.settle_rendering(app)
  popup
end

describe "an edit in progress at a close" do
  # RED on HEAD if HEAD commits it later (the next focus change or rebuild): 0 at this point. If HEAD reads 1 here
  # (the outside click's own focus change commits in the same handler), this is a control, and its CODE-phase
  # mutation is the release's commit removed
  it "is committed when an outside click closes the popup holding its matrix (counted as the click's handler returns)" do
    adapter = KclEditAdapter.new
    window = CrymbleUI::Window.new("P", 600, 300)
    app = TestApp.new
    app.root_widget = window
    r = CrymbleUI::Testing::TestRenderer.new(600, 300)
    r.settle_rendering(app)
    kcl_edit_popup(window, adapter, r, app)
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(window.overlays.first.children.first)
    fm.handle_text_input('X')
    fm.handle_text_input('Y')
    adapter.log.should be_empty # instrument
    app.handle_mouse_down(CrymbleUI::Vec2.new(590.0, 290.0)) # the named trigger: a press outside the popup
    window.overlays.should be_empty                           # instrument: the press closed it
    adapter.log.should eq([{0, 0, "XY"}])
    app.handle_mouse_up(CrymbleUI::Vec2.new(590.0, 290.0))
  end

  # RED on HEAD if the replaced root's matrix drops the edit or commits it only later: 0 here. If HEAD reads 1, a
  # control (mutation: the release's commit removed)
  it "is committed when a second build_tree replaces the root holding its matrix (counted as build_tree returns)" do
    app = KclEditApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(600, 300)
    r.settle_rendering(app)
    kcl_type_edit(app)
    app.adapter.log.should be_empty # instrument
    app.build_tree
    app.adapter.log.should eq([{0, 0, "XY"}])
  end

  # RED on HEAD if the close commits nothing (0); otherwise a control (mutation: the release's commit removed). The
  # adapter's cell_assign asks for a rebuild and invalidates everything - from inside the close
  it "survives a cell_assign that requests a rebuild and invalidates the matrix during the close: no raise, one commit" do
    adapter = KclEditAdapter.new
    window = CrymbleUI::Window.new("P", 600, 300)
    app = TestApp.new
    app.root_widget = window
    r = CrymbleUI::Testing::TestRenderer.new(600, 300)
    r.settle_rendering(app)
    kcl_edit_popup(window, adapter, r, app)
    adapter.on_assign = -> { app.request_rebuild; adapter.invalidate_all!; nil }
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(window.overlays.first.children.first)
    fm.handle_text_input('X')
    app.handle_mouse_down(CrymbleUI::Vec2.new(590.0, 290.0))
    adapter.log.size.should eq(1)
    app.handle_mouse_up(CrymbleUI::Vec2.new(590.0, 290.0))
    r.settle_rendering(app)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# WHAT THE USER HELD IN A KEPT CELL across a rebuild: the real focus is lost (as before - dropped before the old
# matrix is told it leaves: reconcile_focus finds the cell in no tree). The matrix keeps the keyboard. (A press on a
# cell is the grid's - MATRIX_LAWS: the grid takes the press -, carried by the grid's counterpart: spec/core/
# one_list_spec.cr has the press across a rebuild.)
class KclPressCell < KclCellBox
  getter ups = 0

  def on_mouse_up(point : CrymbleUI::Vec2, button : CrymbleUI::MouseButton = CrymbleUI::MouseButton::Left)
    @ups += 1
  end
end

private class KclHoldAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter
  getter made = {} of {Int32, Int32} => CrymbleUI::Widget

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= (col == 0 ? CrymbleUI::TextInput.new(value: "t#{row}", width: 100.0) : KclPressCell.new(0.0, 0.0, nil, nil)
      .tap(&.add_child(KclSwatch.new(CrymbleUI::Color.new(30, 30, 200, 255)))))
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...5).to_a, (0...2).to_a}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    { {row, col}, {row, col} }
  end
end

private class KclHoldApp < CrymbleUI::App
  getter adapter = KclHoldAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("H", 500, 300)
    window.add_child(CrymbleUI::VirtualMatrix.new(adapter: @adapter, id: "kcl_hold_matrix"))
    window
  end
end

describe "what the user held in a kept cell across a rebuild" do
  # A control pinning HEAD. CODE-phase mutation: reconcile_focus skipped after the rebuild (app.cr) - the focus stays
  # on the released cell and keys reach a widget in no tree
  it "loses the real focus of a widget inside the cell" do
    app = KclHoldApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    input = app.adapter.made[{0, 0}]
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(input)
    fm.focused_widget.should be(input) # instrument
    app.rebuild
    r.settle_rendering(app)
    fm.focused_widget.should_not be(input)
  end
end

# THE ADAPTER HANDED TO THE NEXT BUILD'S MATRIX (core does: embrace.cr hands its shape's adapter to every build's
# matrix) - fresh cells, painted, nothing raised. A control.
private class KclFreshApp < CrymbleUI::App
  getter adapter = KclAdapter.new

  def build : CrymbleUI::Widget
    @adapter.made.clear # a fresh-cell adapter: nothing kept across builds
    window = CrymbleUI::Window.new("F", 500, 300)
    window.add_child(CrymbleUI::VirtualMatrix.new(adapter: @adapter, id: "kcl_fresh_matrix"))
    window
  end
end

describe "an adapter handed to the next build's matrix" do
  it "paints the same after rebuilds, nothing raised" do
    app = KclFreshApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    before = kcl_snap(r)
    2.times { app.rebuild; r.settle_rendering(app) }
    kcl_diff(before, kcl_forced(app, r)).should eq(0)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# A LEAVING SUBTREE IS TOLD ONCE: one rebuild tells the old matrix once (the old tree is disposed once, before the
# sweep - a dead widget is not disposed again), and so does a closed popup.
class KclCountingMatrix < CrymbleUI::VirtualMatrix
  class_property told = 0

  def leaving_for_good : Nil
    KclCountingMatrix.told += 1
    super
  end
end

private class KclCountApp < CrymbleUI::App
  getter adapter = KclAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("C", 500, 300)
    window.add_child(KclCountingMatrix.new(adapter: @adapter, id: "kcl_count_matrix"))
    window
  end
end

describe "a matrix leaving for good is told" do
  # RED on ce2b908e: the rebuild tells the old tree, then the sweep's release of the old tree's unreachable widgets
  # disposes the old matrix again - and tells it again (2)
  it "once per rebuild" do
    app = KclCountApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    KclCountingMatrix.told = 0
    app.rebuild
    KclCountingMatrix.told.should eq(1)
    r.settle_rendering(app)
  end

  # A control (one path: the close's leave disposes the popup once)
  it "once when the popup holding it closes" do
    window = CrymbleUI::Window.new("P", 500, 300)
    app = TestApp.new
    app.root_widget = window
    r = CrymbleUI::Testing::TestRenderer.new(500, 300)
    r.settle_rendering(app)
    popup = CrymbleUI::Popup.new(width: 480.0, height: 280.0, padding: 0.0)
    popup.add_child(KclCountingMatrix.new(adapter: KclAdapter.new, id: "kcl_count_popup_matrix"))
    window.add_overlay(popup)
    window.mark_needs_layout
    r.settle_rendering(app)
    KclCountingMatrix.told = 0
    window.remove_overlay(popup)
    KclCountingMatrix.told.should eq(1)
    r.settle_rendering(app)
  end
end
