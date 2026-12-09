require "../spec_helper"
require "../support/scroll_damage_support"
require "../support/matrix_damage_support"

# A ScrollView's bars are drawn from its box, the content's extent against it and its direction: a layout that moves
# the extent repaints them, one that moves nothing does not. A plain view (its content measured in its layout) and a
# grid's chrome view (its grid sets the extent it lays out by) alike.

class BarRepaintApp < CrymbleUI::App
  getter card = Svd::Card.new(300.0, height: 100.0)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Bars", Svd::W, Svd::H)
    view = CrymbleUI::ScrollView.new(id: "view")
    view.add_child(@card)
    window.add_child(view)
    window
  end

  def view : CrymbleUI::ScrollView
    find("view").not_nil!.as(CrymbleUI::ScrollView)
  end
end

# How often `layer` rendered over `frames`
private def br_renders(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer, layer : CrymbleUI::Layer,
                       frames : Int32 = 3) : Int32
  count = 0
  frames.times do
    CrymbleUI::LayerRenderer.reset_frame_counters
    renderer.render_frame(app)
    count += CrymbleUI::LayerRenderer.rendered_layer_ids.count(layer.id)
  end
  count
end

private def br_view : {BarRepaintApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::Layer}
  app = BarRepaintApp.new
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(Svd::W, Svd::H)
  renderer.settle_rendering(app)
  {app, renderer, app.view.scrollbar_layer.not_nil!}
end

describe "a plain ScrollView's bars" do
  it "repaint for a layout that moves the content's extent" do
    app, renderer, bars = br_view
    app.card.h = 1000.0 # the content now overflows: the vertical bar appears
    br_renders(app, renderer, bars).should eq(1)
  end

  it "do not repaint for a layout that moves nothing" do
    app, renderer, bars = br_view
    app.view.mark_needs_layout
    br_renders(app, renderer, bars).should eq(0)
  end
end

describe "a grid's chrome view's bars" do
  it "repaint for a reload whose lines move the content's extent" do
    fx = Vmd.build(Vmd.plain(5, 3))
    bars = fx.matrix.content_scroll_view.not_nil!.scrollbar_layer.not_nil!
    fx.adapter.line_sizes = { {0 => 200.0}, {} of Int32 => Float64 }
    fx.adapter.invalidate_all!
    br_renders(fx.app, fx.renderer, bars).should eq(1)
  end

  it "do not repaint for a reload whose lines move nothing" do
    fx = Vmd.build(Vmd.plain(5, 3))
    bars = fx.matrix.content_scroll_view.not_nil!.scrollbar_layer.not_nil!
    fx.adapter.seed += 1
    fx.adapter.invalidate_all!
    br_renders(fx.app, fx.renderer, bars).should eq(0)
  end
end
