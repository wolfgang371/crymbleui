require "../spec_helper"
require "../../src/widgets/virtual_matrix"

# AN APP RELEASES ITSELF (App#release), AND WHAT LEAVES A TREE FOR GOOD IS RELEASED WHOLE. A discarded app stays a
# dependent of the global theme and zoom Sources, and a grid's overlays and rulers (standing on its layers, not in any
# @children) hold the grid: only the library can release what its tree registered - its layers, its window's
# overlays, its root - and the spec hook that releases every example's app (TestRenderer.release_rendered_apps) is one
# caller of it, not the place it lives. The same terminal leave ends a replaced root (build_tree again) and a closed
# overlay (Window#remove_overlay): each must let go of what its grid's layers hold, as a rebuild's discarded tree does.

class AppReleaseAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...20).to_a + [0], (1...6).to_a + [0]}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("#{row}:#{col}")
  end
end

class AppReleaseApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0).tap { |v| v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g")) }
  end
end

# A window with one plain child; a panel holding a grid is opened on it as an overlay
class AppReleaseWindowApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("w", 400, 300).tap(&.add_child(CrymbleUI::Text.new("x")))
  end
end

# build() hands back the same root every time (TestApp's memoized root)
class AppReleaseMemoApp < CrymbleUI::App
  @root_widget : CrymbleUI::Widget? = nil

  def build : CrymbleUI::Widget
    @root_widget ||= CrymbleUI::VStack.new(spacing: 0.0).tap { |v| v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g")) }
  end
end

# A widget whose leave raises (an app's hook): the release must still let go of everything else
class AppReleaseRaisingLeaf < CrymbleUI::Text
  def leaving_for_good : Nil
    super
    raise "a hook that raises"
  end
end

class AppReleaseRaisingApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
      v.add_child(AppReleaseRaisingLeaf.new("x"))
      v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g"))
    end
  end
end

# The raising leaf on a layer of its own (a LayerBox lists its children on its layer), before the grid
class AppReleaseRaisingLayerApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
      v.add_child(CrymbleUI::LayerBox.new(0.0, 0.0, 50.0, 20.0).tap(&.add_child(AppReleaseRaisingLeaf.new("x"))))
      v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g"))
    end
  end
end

# A LayerBox (it lists its children on its layer) holding the raising leaf and a plain one, before a grid. The app
# takes children out of the box (a leave that may come back): until the next layout they stay on the box's layer,
# not dead, reached by no child list - the layer's release disposes them, so the app's hook runs there
class AppReleaseRemovedChildApp < CrymbleUI::App
  getter box = CrymbleUI::LayerBox.new(0.0, 0.0, 50.0, 20.0)
  getter raising = AppReleaseRaisingLeaf.new("x")
  getter plain = CrymbleUI::Text.new("y")

  def build : CrymbleUI::Widget
    @box.add_child(@raising)
    @box.add_child(@plain)
    CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
      v.add_child(@box)
      v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g"))
    end
  end
end

# An adapter that keeps its cell widgets (cell_paint hands back the same instance) - a cell is a box with a label, so a
# cell disposed by mistake shows empty (its children gone) or refuses to come back
class AppReleaseKeptAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter
  getter made = {} of {Int32, Int32} => CrymbleUI::Widget

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(0...20).to_a, (0...4).to_a}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= CrymbleUI::VStack.new(spacing: 0.0).tap(&.add_child(CrymbleUI::Text.new("#{row}:#{col}")))
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    { {row, col}, {row, col} }
  end
end

# The raising leaf BEFORE a grid whose adapter keeps its cells
class AppReleaseRaisingKeptApp < CrymbleUI::App
  def initialize(@adapter : AppReleaseKeptAdapter)
    super()
  end

  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
      v.add_child(AppReleaseRaisingLeaf.new("x"))
      v.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "g"))
    end
  end
end

# A cell editor whose leave raises (an app's hook)
class AppReleaseRaisingInput < CrymbleUI::TextInput
  def leaving_for_good : Nil
    super
    raise "a hook that raises"
  end
end

# Editable cells whose leave raises, and an assign that raises: the grid's own leave (it commits the open edit) fails
# part way, the cells it detached before the editor still on its layer
class AppReleaseRaisingEditAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    5
  end

  def col_count : Int32
    3
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    AppReleaseRaisingInput.new(value: "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end

  def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
    raise "a hook that raises"
  end
end

# The editing grid, then a plain one (its layers come after the editing grid's)
class AppReleaseDoubleFaultApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
      v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseRaisingEditAdapter.new, id: "m"))
      v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g"))
    end
  end
end

# A leaf whose leave raises (with its own message), counting how often it is told
class AppReleaseCountingLeaf < CrymbleUI::Text
  class_property told = 0

  def initialize(text : String, @message = "a hook that raises")
    super(text)
  end

  def leaving_for_good : Nil
    super
    @@told += 1
    raise @message
  end
end

# A window holding the counting leaf and a grid
class AppReleaseRaisingWindowApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("w", 600, 300).tap do |w|
      w.add_child(CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
        v.add_child(AppReleaseCountingLeaf.new("x"))
        v.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g"))
      end)
    end
  end
end

# Kept editable cells (cell_paint hands back the same instance) and an assign that raises: the grid's own leave fails
# at its open edit's commit
class AppReleaseKeptEditAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter
  getter made = {} of {Int32, Int32} => CrymbleUI::Widget

  def row_count : Int32
    5
  end

  def col_count : Int32
    3
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= CrymbleUI::TextInput.new(value: "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end

  def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
    raise "a hook that raises"
  end
end

class AppReleaseKeptEditApp < CrymbleUI::App
  def initialize(@adapter : AppReleaseKeptEditAdapter)
    super()
  end

  def build : CrymbleUI::Widget
    CrymbleUI::VStack.new(spacing: 0.0).tap(&.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "m")))
  end
end

# A leaf whose own release raises (an app's override of release_own), before a sibling that counts how often it is told
class AppReleaseRaisingReleaseLeaf < CrymbleUI::Text
  def release_own : Nil
    super
    raise "a hook that raises"
  end
end

class AppReleaseToldLeaf < CrymbleUI::Text
  class_property told = 0

  def leaving_for_good : Nil
    super
    @@told += 1
  end
end

class AppReleaseRaisingReleaseApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("w", 400, 300).tap do |w|
      w.add_child(CrymbleUI::VStack.new(spacing: 0.0).tap do |v|
        v.add_child(AppReleaseRaisingReleaseLeaf.new("x"))
        v.add_child(AppReleaseToldLeaf.new("y"))
      end)
    end
  end
end

private def zoom_dependents : Int32
  CrymbleUI::FontSizing.zoom_source_dependent_count
end

private def rendered(app : CrymbleUI::App, width = 400, height = 300) : CrymbleUI::Testing::TestRenderer
  CrymbleUI::Widget.app = app
  app.build_tree
  CrymbleUI::Testing::TestRenderer.new(width, height).tap(&.settle_rendering(app))
end

private def sampled(renderer : CrymbleUI::Testing::TestRenderer) : Array(CrymbleUI::Color?)
  (0...300).step(7).flat_map { |y| (0...400).step(9).map { |x| renderer.backend.get_pixel(x, y) } }.to_a
end

describe "App#release" do
  it "releases what its rendered grid registered with the zoom Source, overlays and rulers included" do
    before = zoom_dependents
    app = AppReleaseApp.new
    rendered(app)
    (zoom_dependents > before).should be_true # instrument: the grid registered
    app.release
    zoom_dependents.should eq(before)
    app.root.not_nil!.children.should be_empty
  end

  it "is done once: a second release finds nothing left and raises nothing" do
    before = zoom_dependents
    app = AppReleaseApp.new
    rendered(app)
    app.release
    app.release
    zoom_dependents.should eq(before)
  end
end

describe "App#release, a step raising" do
  it "still releases the layers and forgets the app, then raises the failure" do
    before = zoom_dependents
    app = AppReleaseRaisingApp.new
    rendered(app)
    expect_raises(Exception, "a hook that raises") { app.release }
    zoom_dependents.should eq(before)
    CrymbleUI::LiveApps.root?(app.root.not_nil!).should be_false
  end

  it "releases every other layer when the raising widget stands on a layer of its own" do
    before = zoom_dependents
    app = AppReleaseRaisingLayerApp.new
    rendered(app)
    expect_raises(Exception, "a hook that raises") { app.release }
    zoom_dependents.should eq(before)
  end

  # A layer's release runs the app's hook: a child the app took out of a LayerBox stays on the box's layer until the
  # next layout, and a terminal leave before it disposes it there. Its raise ends neither that layer's release nor
  # any later layer's: no layer of the tree stays registered, nothing stays a dependent of the zoom Source
  it "releases every layer when a child taken out of a layer's owner raises in that layer's release" do
    before = zoom_dependents
    layers = CrymbleUI::Layer.registered_layers.size
    app = AppReleaseRemovedChildApp.new
    rendered(app)
    app.box.remove_child(app.raising)
    expect_raises(Exception, "a hook that raises") { app.release }
    CrymbleUI::Layer.registered_layers.size.should eq(layers)
    zoom_dependents.should eq(before)
  end

  # The same layer's release disposes every widget on it whatever one raised: a second child taken out after the
  # raising one is released too (told, no dependent of the zoom Source left)
  it "releases every widget on that layer after the raising one" do
    before = zoom_dependents
    app = AppReleaseRemovedChildApp.new
    rendered(app)
    app.box.remove_child(app.raising)
    app.box.remove_child(app.plain)
    expect_raises(Exception, "a hook that raises") { app.release }
    app.plain.dead?.should be_true
    zoom_dependents.should eq(before)
  end

  # Each widget is told on its own: a raising one before a grid leaves the grid told, so the grid hands its adapter's
  # cells back - the next grid shows them as the first did (told nothing, it would dispose them with the tree)
  it "tells every later widget it leaves: a grid after the raising one hands its kept cells back whole" do
    adapter = AppReleaseKeptAdapter.new
    first = AppReleaseRaisingKeptApp.new(adapter)
    shown = sampled(rendered(first))
    shown.uniq.size.should be > 2 # instrument: the cells' labels painted
    expect_raises(Exception, "a hook that raises") { first.release }
    second = AppReleaseRaisingKeptApp.new(adapter)
    sampled(rendered(second)).should eq(shown)
    expect_raises(Exception, "a hook that raises") { second.release }
  end

  # The double fault: the grid's own leave fails at its open edit's commit, and the cells' hooks raise too. The grid
  # still detaches every cell whole (none half detached, left on its layer for the layer's release to tell again):
  # every cell and every layer is released, the second grid's too.
  it "releases every layer, and every widget on one, when the grid's leave and its cells' hooks raise" do
    before = zoom_dependents
    layers = CrymbleUI::Layer.registered_layers.size
    app = AppReleaseDoubleFaultApp.new
    renderer = rendered(app, 600, 300)
    matrix = app.find("m").as(CrymbleUI::VirtualMatrix)
    matrix.cursor_rc = {1, 1}
    renderer.settle_rendering(app)
    CrymbleUI::Widget.focus_manager.focus(matrix)
    CrymbleUI::Widget.focus_manager.handle_text_input('X') # an open edit on a cell that is not the grid's first
    expect_raises(Exception, "a hook that raises") { app.release }
    zoom_dependents.should eq(before)
    CrymbleUI::Layer.registered_layers.size.should eq(layers)
  end

  # A grid's leave that fails at its open edit's commit still lets go of every cell as a cell leaves (detached, off
  # its list and its layers, released): the adapter's kept cells come back whole in the next grid - none disposed
  # with the tree, none left half detached
  it "hands every kept cell back when the grid's leave fails at its open edit's commit" do
    adapter = AppReleaseKeptEditAdapter.new
    first = AppReleaseKeptEditApp.new(adapter)
    renderer = rendered(first, 600, 300)
    matrix = first.find("m").as(CrymbleUI::VirtualMatrix)
    matrix.cursor_rc = {1, 1}
    renderer.settle_rendering(first)
    CrymbleUI::Widget.focus_manager.focus(matrix)
    CrymbleUI::Widget.focus_manager.handle_text_input('X') # an open edit on a cell that is not the grid's first
    expect_raises(Exception, "a hook that raises") { first.release }
    adapter.made.values.count(&.dead?).should eq(0)
    second = AppReleaseKeptEditApp.new(adapter)
    rendered(second, 600, 300) # the kept cells taken up again: a dead one fails this frame (undeclared swallow)
    second.find("m").as(CrymbleUI::VirtualMatrix).active_cells.values.map(&.as(CrymbleUI::TextInput).value).should contain("R0C0")
    second.release
  end

  # The dispose walks the whole subtree whatever one widget's own release raised: a later sibling is disposed by it
  # (told once, released - no dependent of the global Sources left)
  it "disposes every later sibling when a widget's own release raises: each is told once" do
    before = zoom_dependents
    app = AppReleaseRaisingReleaseApp.new
    rendered(app)
    AppReleaseToldLeaf.told = 0
    expect_raises(Exception, "a hook that raises") { app.release }
    AppReleaseToldLeaf.told.should eq(1)
    zoom_dependents.should eq(before)
  end

  # A window's overlays close as the window is disposed: a hook raising in one ends neither the other overlays'
  # closing nor the window's dispose - every widget is told once, and nothing stays registered
  it "closes every overlay and disposes the window's tree when a hook in an overlay raises" do
    before = zoom_dependents
    layers = CrymbleUI::Layer.registered_layers.size
    app = AppReleaseRaisingWindowApp.new
    renderer = rendered(app, 600, 300)
    window = app.root.as(CrymbleUI::Window)
    raising = CrymbleUI::WindowPanel.new("p", 10.0, 10.0, 200.0, 100.0)
    raising.add_child(AppReleaseCountingLeaf.new("y", "an overlay's hook raises"))
    window.add_overlay(raising)
    gridded = CrymbleUI::WindowPanel.new("q", 250.0, 10.0, 300.0, 200.0)
    gridded.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g2"))
    window.add_overlay(gridded)
    renderer.settle_rendering(app)
    AppReleaseCountingLeaf.told = 0
    # the first failure: the window's own leaf, told before the dispose closes the overlays
    expect_raises(Exception, "a hook that raises") { app.release }
    AppReleaseCountingLeaf.told.should eq(2) # once each
    zoom_dependents.should eq(before)
    CrymbleUI::Layer.registered_layers.size.should eq(layers)
  end
end

describe "A tree that leaves for good" do
  it "a root replaced by build_tree releases the old tree's grid, overlays and rulers included" do
    app = AppReleaseApp.new
    renderer = rendered(app)
    one_tree = zoom_dependents
    app.build_tree
    renderer.settle_rendering(app)
    zoom_dependents.should eq(one_tree) # the new tree's grid only
    app.release
  end

  it "a memoized build_tree keeps its live tree whole (the same root is no replaced one)" do
    app = AppReleaseMemoApp.new
    renderer = rendered(app)
    one_tree = zoom_dependents
    layers = CrymbleUI::Layer.active_layers(app.root.not_nil!).size
    app.build_tree
    renderer.settle_rendering(app)
    zoom_dependents.should eq(one_tree)
    CrymbleUI::Layer.active_layers(app.root.not_nil!).size.should eq(layers)
    app.release
  end

  it "a closed overlay releases the grid it holds, overlays and rulers included" do
    app = AppReleaseWindowApp.new
    renderer = rendered(app)
    window_only = zoom_dependents
    window = app.root.as(CrymbleUI::Window)
    panel = CrymbleUI::WindowPanel.new("p", 10.0, 10.0, 300.0, 200.0)
    panel.add_child(CrymbleUI::VirtualMatrix.new(AppReleaseAdapter.new, id: "g"))
    window.add_overlay(panel)
    renderer.settle_rendering(app)
    (zoom_dependents > window_only).should be_true # instrument: the grid registered
    window.remove_overlay(panel)
    renderer.settle_rendering(app)
    zoom_dependents.should eq(window_only)
    app.release
  end
end
