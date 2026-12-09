require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# THE REGISTRY KEEPS ONLY WHAT AN APP SHOWS. Every owned layer is registered from its construction (a Window makes
# its content layer in its constructor), and a rebuild's sweep releases the owned layers whose owner is in no tree an
# App holds. A build() that raises after Window.new leaves a half-built tree no App will ever hold: its layers must go
# at the next rebuild that succeeds - or the registry keeps them, every frame's scan walks them, and through their
# owners they keep the whole half-built tree alive. Two Apps rebuilding in turn keep each other's.
private class SwFailingApp < CrymbleUI::App
  property fail = false
  getter half_built = [] of CrymbleUI::Widget # the windows of the builds that raised (strong: the spec checks them)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("SW", 300, 200)
    box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 120.0, height: 80.0, z_index: 5, id: "sw_box")
    box.add_child(CrymbleUI::Button.new("sw") { })
    window.add_child(box)
    if fail
      @half_built << window
      raise "a build that fails after its Window is made"
    end
    window
  end
end

private class SwTwinApp < CrymbleUI::App
  getter color : CrymbleUI::Color

  def initialize(@color : CrymbleUI::Color)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("SW", 200, 120)
    box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 100.0, height: 60.0, z_index: 5, id: "sw_twin_box")
    box.add_child(CrymbleUI::Button.new("twin #{@color.r}") { })
    window.add_child(box)
    window
  end
end

# The composited pixels of the app's box, row by row
private def sw_box_pixels(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer) : Array(Array(CrymbleUI::Color?))
  r = app.find("sw_twin_box").not_nil!.absolute_bounds
  (r.y.to_i...(r.y + r.height).to_i).map do |y|
    (r.x.to_i...(r.x + r.width).to_i).map { |x| renderer.backend.get_pixel(x, y) }
  end
end

private def sw_layers_owned_by(trees : Array(CrymbleUI::Widget)) : Array(CrymbleUI::Layer)
  CrymbleUI::Layer.registered_layers.select do |layer|
    top = layer.owner_widget
    while (up = top.try(&.parent))
      top = up
    end
    trees.any?(&.same?(top))
  end
end

describe "the layer registry across failed builds" do
  it "keeps no layer of a build that raised: 5 failed rebuilds, then a good one, leave the registry as it was" do
    app = SwFailingApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
    renderer.settle_rendering(app)
    before = CrymbleUI::Layer.registered_layers.size
    5.times do
      app.fail = true
      expect_raises(Exception, /fails after its Window/) { app.rebuild }
      app.fail = false
      app.rebuild
      renderer.settle_rendering(app)
    end
    app.half_built.size.should eq(5) # instrument: five builds raised after their Window
    sw_layers_owned_by(app.half_built).map(&.id).should eq([] of String) # none of theirs is registered
    CrymbleUI::Layer.registered_layers.size.should eq(before)
  end

  it "CONTROL: two Apps rebuilding in turn keep each other's layers, painted" do
    red = SwTwinApp.new(CrymbleUI::Color.new(200, 40, 40, 255))
    blue = SwTwinApp.new(CrymbleUI::Color.new(40, 40, 200, 255))
    r1 = CrymbleUI::Testing::TestRenderer.new(200, 120)
    r2 = CrymbleUI::Testing::TestRenderer.new(200, 120)
    red.build_tree
    blue.build_tree
    r1.settle_rendering(red)
    r2.settle_rendering(blue)
    first = { red.color => sw_box_pixels(red, r1), blue.color => sw_box_pixels(blue, r2) }
    first.values.each { |pixels| pixels.flatten.uniq.size.should be > 1 } # instrument: each painted its box
    first[red.color].should_not eq(first[blue.color])                     # and its own (the labels differ)
    3.times do
      red.rebuild
      r1.settle_rendering(red)
      blue.rebuild
      r2.settle_rendering(blue)
      [{red, r1}, {blue, r2}].each do |app, renderer|
        layers = [] of CrymbleUI::Layer
        app.root.not_nil!.each_layer_in_subtree { |layer| layers << layer }
        layers.each { |layer| {layer.id, layer.registered?}.should eq({layer.id, true}) }
        sw_box_pixels(app, renderer).should eq(first[app.color]) # painted as on its first frames
      end
    end
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

describe "the census of registered layers" do
  it "CONTROL: names a registered, owned layer whose owner is in no held tree" do
    TestApp.new.root_widget = CrymbleUI::Window.new("held", 50, 50) # an App: the census judges this example
    owner = CrymbleUI::Button.new("loose") { } # in no tree
    layer = CrymbleUI::Layer.new("sw_loose", CrymbleUI::Rect.new(0.0, 0.0, 10.0, 10.0), owner_widget: owner)
    CrymbleUI::SurfaceCensus.stray_layers.any?(&.includes?("sw_loose")).should be_true
    layer.unregister
    CrymbleUI::SurfaceCensus.stray_layers.any?(&.includes?("sw_loose")).should be_false
  end
end

# A SWEEP INSIDE ANOTHER APP'S BUILD. An App whose build() rebuilds another App runs that App's sweep while its own new
# tree is made and held by no App yet: the sweep must leave that tree's layers alone (no sweep runs while an App is
# inside its build) - its Window's content layer, made in the constructor, stays registered and the app paints.
private class SwInnerApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::Window.new("inner", 100, 60)
  end
end

private class SwOuterApp < CrymbleUI::App
  property inner : CrymbleUI::App? = nil

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("outer", 200, 120)
    box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 100.0, height: 60.0, z_index: 5, id: "sw_twin_box")
    box.add_child(CrymbleUI::Button.new("outer") { })
    window.add_child(box)
    inner.try(&.rebuild) # the other App's sweep, while this tree is made and not yet installed
    window
  end
end

describe "a sweep inside another App's build" do
  {% for how in [:build_tree, :rebuild] %}
    it "leaves the tree being built registered and painting ({{ how.id }})" do
      inner = SwInnerApp.new
      inner.build_tree
      outer = SwOuterApp.new
      outer.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(200, 120)
      renderer.settle_rendering(outer)
      before = sw_box_pixels(outer, renderer)
      before.flatten.uniq.size.should be > 1 # instrument: it painted
      outer.inner = inner
      outer.{{ how.id }}
      renderer.settle_rendering(outer)
      layers = [] of CrymbleUI::Layer
      outer.root.not_nil!.each_layer_in_subtree { |layer| layers << layer }
      layers.size.should be >= 2 # instrument: the window's content layer and the box's
      layers.each { |layer| {layer.id, layer.registered?}.should eq({layer.id, true}) }
      sw_box_pixels(outer, renderer).should eq(before)
      CrymbleUI::SurfaceCensus.strays.should be_empty
      CrymbleUI::SurfaceCensus.retired_in_tree.should be_empty
      inner.rebuild # outside any build: its sweep judges what the skipped one left (inner's replaced Window)
    end
  {% end %}
end

# THE CENSUS JUDGES EACH EXAMPLE BY ITS OWN APPS. An App an earlier example made - still alive (as the garbage collector
# may leave any of them) - holds no tree for a later example's judgement. The example boundary is the hooks'
# SurfaceCensus.forget_roots, done here in one example so that no split run can separate the two halves.
describe "the census across examples" do
  it "CONTROL: judges an example by the Apps it made, not by an earlier example's live one" do
    earlier = TestApp.new
    earlier.root_widget = CrymbleUI::Window.new("earlier", 50, 50)
    CrymbleUI::SurfaceCensus.take_layers  # the boundary: the earlier example's layers are judged,
    CrymbleUI::SurfaceCensus.forget_roots # and its Apps done
    TestApp.new.root_widget = CrymbleUI::Window.new("now", 50, 50) # this example's App
    earlier_root = earlier.root.not_nil!
    owner = CrymbleUI::Button.new("in the earlier tree") { }
    earlier_root.add_child(owner)
    layer = CrymbleUI::Layer.new("sw_earlier", CrymbleUI::Rect.new(0.0, 0.0, 10.0, 10.0), owner_widget: owner)
    CrymbleUI::SurfaceCensus.stray_layers.any?(&.includes?("sw_earlier")).should be_true
    layer.unregister
    earlier_root.remove_child(owner)
  end
end

# A MENU WITH NO WINDOW cannot open: there is nowhere to show a dropdown, so opening one raises (as a combo's list
# and a popup laid out in no window do) - a silent no-op hid the app's mistake. Its items go into no popup.
describe "a Menu opened with no window above it" do
  it "raises, and its items go into no popup" do
    menu = CrymbleUI::Menu.new("File")
    item1 = CrymbleUI::MenuItem.new("New", "Ctrl+N") { }
    item2 = CrymbleUI::MenuItem.new("Open a long one", "Ctrl+O") { }
    menu.add_child(item1)
    menu.add_child(item2)
    menu.layout(CrymbleUI::BoxConstraints.new(max_height: 28.0), CrymbleUI::Vec2.zero)
    before = CrymbleUI::Layer.registered_layers.size
    expect_raises(Exception, /window/) { menu.trigger_click }
    [item1, item2].each { |item| item.parent.is_a?(CrymbleUI::Popup).should be_false }
    CrymbleUI::Layer.registered_layers.size.should eq(before)
  end
end
