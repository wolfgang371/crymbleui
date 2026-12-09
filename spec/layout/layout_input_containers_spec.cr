require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/layout/recursive_grid"
require "../../src/layout/decorated_container"
require "../../src/layout/split_view"
require "../../src/widgets/tabs"
require "../../src/widgets/layer_box"
require "../../src/widgets/popup"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/tree_node"

# Every perform_layout takes its size from `measure` and its children's boxes from the plan that SAME measure computed
# and kept: what a container's plan reads is read while its measure runs, so a write to it re-lays the container out -
# also when its parent lays it out without asking its measure (Window's single content child, laid out tight; a
# layered child, loose in the panel area). Nothing is declared per field.

# A decorated column (DecoratedContainer is abstract)
private class LicDecorated < CrymbleUI::DecoratedContainer
end

# `content` as the window's own child: its single content child (tight, unmeasured) or a layered one
private def lic_settled(content : CrymbleUI::Widget) : {TestApp, CrymbleUI::Testing::TestRenderer}
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = TestApp.new
  window = CrymbleUI::Window.new("lic", 800, 600)
  window.add_child(content)
  app.root_widget = window
  renderer.settle_rendering(app)
  {app, renderer}
end

private def lic_texts(n : Int32) : Array(CrymbleUI::Text)
  (0...n).map { |i| CrymbleUI::Text.new("t#{i}") }
end

describe "a write to a container's plan input, the container laid out without a measure" do
  it "moves a column's children on a spacing write (VStack)" do
    a, b = lic_texts(2)
    column = CrymbleUI::VStack.new(spacing: 2.0)
    column.add_child(a)
    column.add_child(b)
    app, renderer = lic_settled(column)
    y = b.bounds.y
    column.spacing = 12.0
    renderer.settle_rendering(app)
    b.bounds.y.should eq(y + 10.0)
  end

  it "moves a row's children on a padding write (HStack)" do
    a = CrymbleUI::Text.new("a")
    row = CrymbleUI::HStack.new
    row.add_child(a)
    app, renderer = lic_settled(row)
    x = a.bounds.x
    row.padding = 8.0
    renderer.settle_rendering(app)
    a.bounds.x.should eq(x + 8.0)
  end

  it "moves a decorated container's children on a spacing write (DecoratedContainer)" do
    a, b = lic_texts(2)
    box = LicDecorated.new(spacing: 2.0)
    box.add_child(a)
    box.add_child(b)
    app, renderer = lic_settled(box)
    y = b.bounds.y
    box.spacing = 12.0
    renderer.settle_rendering(app)
    b.bounds.y.should eq(y + 10.0)
  end

  it "moves a flow's children on an hspacing write (FlowLayout)" do
    a, b = lic_texts(2)
    flow = CrymbleUI::FlowLayout.new(hspacing: 2.0)
    flow.add_child(a)
    flow.add_child(b)
    app, renderer = lic_settled(flow)
    x = b.bounds.x
    flow.hspacing = 12.0
    renderer.settle_rendering(app)
    b.bounds.x.should eq(x + 10.0)
  end

  it "lays a tree node's children out when it is expanded (TreeNode)" do
    child = CrymbleUI::Text.new("child")
    node = CrymbleUI::TreeNode.new("head")
    node.add_child(child)
    app, renderer = lic_settled(node)
    child.bounds.height.should eq(0.0) # the instrument: collapsed, the child is not laid out
    node.expanded = true
    renderer.settle_rendering(app)
    child.bounds.height.should be > 0.0
  end

  it "sizes a layer box on a width write and places it on an x write (LayerBox)" do
    box = CrymbleUI::LayerBox.new(10.0, 10.0, 100.0, 50.0)
    box.add_child(CrymbleUI::Text.new("in"))
    app, renderer = lic_settled(box)
    box.width = 200.0
    renderer.settle_rendering(app)
    box.bounds.width.should eq(200.0)
    box.x = 50.0
    renderer.settle_rendering(app)
    box.bounds.x.should eq(50.0)
  end

  it "moves a popup's children on a padding write and sizes it on a width write (Popup)" do
    child = CrymbleUI::Text.new("in")
    popup = CrymbleUI::Popup.new(width: 150.0)
    popup.add_child(child)
    app, renderer = lic_settled(popup)
    x = child.bounds.x
    popup.padding = 6.0
    renderer.settle_rendering(app)
    child.bounds.x.should eq(x + 6.0)
    popup.width = 300.0
    renderer.settle_rendering(app)
    popup.bounds.width.should eq(300.0)
  end

  it "resizes a split's panes on a ratios write (SplitView)" do
    a, b = lic_texts(2)
    split = CrymbleUI::SplitView.new(ratios: [0.5, 0.5])
    split.add_child(a)
    split.add_child(b)
    app, renderer = lic_settled(split)
    x = b.bounds.x
    split.ratios = [0.25, 0.75]
    renderer.settle_rendering(app)
    b.bounds.x.should be < x
  end

  it "moves a grid's cells on a spacing and a border write (RecursiveGrid)" do
    a, b = lic_texts(2)
    grid = CrymbleUI::RecursiveGrid.new(content: [[a.as(CrymbleUI::Widget), b.as(CrymbleUI::Widget)]])
    app, renderer = lic_settled(grid)
    x = b.bounds.x
    grid.spacing = 10.0
    renderer.settle_rendering(app)
    b.bounds.x.should be > x
    ax = a.bounds.x
    grid.border_color = CrymbleUI::Color.new(255_u8, 0_u8, 0_u8)
    renderer.settle_rendering(app)
    a.bounds.x.should be > ax
  end

  it "shows another page on an active write (Tabs)" do
    one = CrymbleUI::Text.new("one")
    two = CrymbleUI::Text.new("two")
    tabs = CrymbleUI::Tabs.new
    tabs.add_tab("A", one)
    tabs.add_tab("B", two)
    app, renderer = lic_settled(tabs)
    two.bounds.width.should eq(0.0) # the instrument: an inactive page is not laid out
    tabs.active = 1
    renderer.settle_rendering(app)
    two.bounds.width.should be > 0.0
    one.bounds.width.should eq(0.0)
  end

  it "moves a panel's content on a title font scale write (WindowPanel)" do
    text = CrymbleUI::Text.new("in")
    panel = CrymbleUI::WindowPanel.new("P", 20.0, 20.0, 300.0, 200.0)
    panel.add_child(text)
    app, renderer = lic_settled(panel)
    y = text.absolute_bounds.y
    panel.title_font_scale = 4
    renderer.settle_rendering(app)
    text.absolute_bounds.y.should be > y
  end

  it "takes the rulers' room away on a show_rulers write (VirtualMatrix)" do
    matrix = CrymbleUI::VirtualMatrix.new(4, 4)
    app, renderer = lic_settled(matrix)
    view = matrix.children.find(&.is_a?(CrymbleUI::ScrollView)).not_nil!.as(CrymbleUI::ScrollView)
    width = view.sticky_col_width
    width.should be > 0.0 # the instrument: the row ruler's column
    bands = {view.@sticky_row_layer, view.@sticky_col_layer, view.@sticky_corner_layer}.to_a.compact
    bands.size.should eq(3) # the instrument: the rulers' bands
    matrix.show_rulers = false
    renderer.settle_rendering(app)
    view.sticky_col_width.should be < width
    # the bands it dropped are rendered no more: no surface is made for them
    bands.each { |band| band.backend.should be_nil }
  end

  it "shows the rulers' bands again on a show_rulers write (VirtualMatrix)" do
    matrix = CrymbleUI::VirtualMatrix.new(4, 4)
    matrix.show_rulers = false
    app, renderer = lic_settled(matrix)
    view = matrix.children.find(&.is_a?(CrymbleUI::ScrollView)).not_nil!.as(CrymbleUI::ScrollView)
    view.@sticky_col_layer.should be_nil # the instrument: no ruler band
    matrix.show_rulers = true
    renderer.settle_rendering(app)
    band = view.@sticky_col_layer.not_nil!
    band.backend.should_not be_nil # collected and rendered in the frame its band appeared
  end
end
