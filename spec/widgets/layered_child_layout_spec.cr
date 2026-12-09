require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# Window lays each self-positioning child (an aligned LayerBox, a WindowPanel) out ONCE per pass, loose in the
# panel area: the child resolves its size and its place there, in its own layout, and lays its content out at
# that size. Nothing re-lays it out afterwards, and a pass that changes nothing about it paints nothing of it.
# Real apps through the headless harness (TestFont); counts per instance, exact.

# A leaf that counts every layout call it receives, a skipped one included. It re-arranges against the space it
# is offered (as a flow does), so a layout at another size is never a relaxation it may skip.
private class LayoutCountingLeaf < CrymbleUI::Widget
  getter layout_calls = 0
  property extent : Float64 = 50.0

  def layout_depends_on_available_space? : Bool
    true
  end

  # (every layout call asks it first, a skipped one included: the layout is a template no widget redefines)
  protected def can_skip_layout?(constraints : CrymbleUI::BoxConstraints) : Bool
    @layout_calls += 1
    super
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(extent, 20.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end

  def grow_to(value : Float64) : Nil
    @extent = value
    mark_needs_layout
  end
end

# A label in the content, an aligned box holding a counting leaf, a panel holding another.
private class LayeredApp < CrymbleUI::App
  getter box_leaf = LayoutCountingLeaf.new(id: "lcl_box_leaf")
  getter panel_leaf = LayoutCountingLeaf.new(id: "lcl_panel_leaf")
  getter wide = 0

  def build : CrymbleUI::Widget
    window("L", 600, 300) do
      vstack { text("label", id: "lcl_label") }
      window_panel("P", 100.0, 60.0, 200.0, 120.0, id: "lcl_panel") { current_container.add_child(panel_leaf) }
      aligned_layer(CrymbleUI::Alignment::BottomRight, margin: 10.0, id: "lcl_box") do
        current_container.add_child(box_leaf)
      end
      aligned_layer(CrymbleUI::Alignment::TopRight, margin: 10.0, id: "lcl_wide_box") do
        button("W" * 200, id: "lcl_wide") { @wide += 1 }
      end
    end
  end
end

# A window with a menubar: an unaligned box without a size, a popup made without a target, a DSL popup at 0, 0.
private class BarredApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("B", 600, 300) do
      menubar { menu("File") { menu_item("Quit") { } } }
      current_container.add_child(CrymbleUI::LayerBox.new(20.0, 40.0, nil, nil, id: "lcl_fill_box"))
      untargeted = CrymbleUI::Popup.new(id: "lcl_untargeted")
      untargeted.add_child(CrymbleUI::Text.new("u"))
      current_container.add_child(untargeted)
      popup(x: 0.0, y: 0.0, id: "lcl_at_origin") { text("o") }
    end
  end
end

private def settled(renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)) : {LayeredApp, CrymbleUI::Testing::TestRenderer}
  app = LayeredApp.new
  app.build_tree
  renderer.settle_rendering(app)
  {app, renderer}
end

private def find(app : CrymbleUI::App, id : String) : CrymbleUI::Widget
  app.find(id) || raise "no widget #{id}"
end

# A window pass that changes nothing about the layered children: the content's label changes.
private def unrelated_window_pass(app : LayeredApp, renderer : CrymbleUI::Testing::TestRenderer, text : String) : Nil
  label = find(app, "lcl_label").as(CrymbleUI::Text)
  label.text = text
  label.find_window.not_nil!.mark_needs_layout # the window pass (a text write lays out only what its size moved)
  renderer.settle_rendering(app)
end

describe "Window laying out its self-positioning children" do
  before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }

  it "lays an aligned box's content out once on the first frame, at the box's resolved size" do
    app, _ = settled
    app.box_leaf.layout_calls.should eq(1)
    find(app, "lcl_box").bounds.size.should eq(app.box_leaf.bounds.size) # the box is its content's natural size
  end

  it "paints nothing of an aligned box's layer on a window pass that changes nothing about it, its content laid out once" do
    app, renderer = settled
    unrelated_window_pass(app, renderer, "first change") # settles whatever the first frames left
    before = app.box_leaf.layout_calls
    CrymbleUI::LayerRenderer.rendered_layer_ids.clear
    box_layer = find(app, "lcl_box").as(CrymbleUI::LayerBox).layer.not_nil!

    unrelated_window_pass(app, renderer, "second change")

    CrymbleUI::LayerRenderer.rendered_layer_ids.any?(&.starts_with?("__window_content_")).should be_true # coverage: the pass painted the content
    app.box_leaf.layout_calls.should eq(before + 1) # the box (a layer owner) is laid out every pass; its content skips
    CrymbleUI::LayerRenderer.rendered_layer_ids.should_not contain(box_layer.id)
  end

  it "lays an aligned box's content out once when the content changes, the box following it" do
    app, renderer = settled
    before = app.box_leaf.layout_calls
    app.box_leaf.grow_to(120.0)
    renderer.settle_rendering(app)

    app.box_leaf.layout_calls.should eq(before + 1)
    box = find(app, "lcl_box").viewport_bounds
    box.width.should eq(120.0)
    box.right.should eq(600.0 - 10.0) # still at its corner, inside the margin
  end

  it "keeps an aligned box whose content is wider than the window inside the window's margin, its content taking clicks" do
    app, _ = settled
    box = find(app, "lcl_wide_box").viewport_bounds
    wide = find(app, "lcl_wide").as(CrymbleUI::Button)
    (CrymbleUI::Widget.measure_text(wide.display_text, wide.font_size).width > 600.0).should be_true # coverage

    box.x.should eq(10.0)
    box.right.should eq(600.0 - 10.0)
    click_at(app, box.x + 5.0, wide.viewport_bounds.y + wide.viewport_bounds.height / 2)
    app.wide.should eq(1)
  end

  it "follows a window that grows: a bottom-right box moves to the new corner" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    app, _ = settled(renderer)
    renderer.resize(800, 500)
    renderer.settle_rendering(app)

    box = find(app, "lcl_box").viewport_bounds
    box.right.should eq(800.0 - 10.0)
    box.bottom.should eq(500.0 - 10.0)
  end

  it "lays a maximized panel's content out once when the window is resized" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    app, _ = settled(renderer)
    panel = find(app, "lcl_panel").as(CrymbleUI::WindowPanel)
    panel.toggle_maximize
    renderer.settle_rendering(app)
    before = app.panel_leaf.layout_calls

    renderer.resize(800, 500)
    renderer.settle_rendering(app)

    panel.viewport_bounds.size.should eq(CrymbleUI::Size.new(800.0, 500.0)) # coverage: it filled the new window
    app.panel_leaf.layout_calls.should eq(before + 1)
  end

  it "places an aligned box on an unbounded axis at that axis's start, inside its margin" do
    box = CrymbleUI::LayerBox.new(0.0, 0.0, 40.0, 20.0, alignment: CrymbleUI::Alignment::BottomRight, margin: 10.0)
    box.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(600.0, Float64::INFINITY)), CrymbleUI::Vec2.zero)
    box.bounds.should eq(CrymbleUI::Rect.new(600.0 - 40.0 - 10.0, 10.0, 40.0, 20.0))

    centred = CrymbleUI::LayerBox.new(0.0, 0.0, 40.0, 20.0, alignment: CrymbleUI::Alignment::Center)
    centred.layout(CrymbleUI::BoxConstraints.new, CrymbleUI::Vec2.new(5.0, 7.0))
    centred.bounds.should eq(CrymbleUI::Rect.new(5.0, 7.0, 40.0, 20.0))
  end

  describe "in a window with a menubar" do
    it "fills the panel area with an unaligned box without a size, at its own x, y" do
      app = BarredApp.new
      app.build_tree
      CrymbleUI::Testing::TestRenderer.new(600, 300).settle_rendering(app)
      area = app.root.as(CrymbleUI::Window).panel_area_bounds
      (area.y > 0.0).should be_true # coverage: the menubar takes the top

      find(app, "lcl_fill_box").viewport_bounds.should eq(CrymbleUI::Rect.new(20.0, 40.0, area.width, area.height))
    end

    it "opens a popup made without a target at the panel area's origin, one at 0, 0 at the window's" do
      app = BarredApp.new
      app.build_tree
      CrymbleUI::Testing::TestRenderer.new(600, 300).settle_rendering(app)
      area = app.root.as(CrymbleUI::Window).panel_area_bounds

      find(app, "lcl_untargeted").viewport_bounds.position.should eq(area.position)
      find(app, "lcl_at_origin").viewport_bounds.position.should eq(CrymbleUI::Vec2.zero)
    end
  end
end
