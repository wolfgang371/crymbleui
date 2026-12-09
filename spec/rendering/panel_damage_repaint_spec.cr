require "../spec_helper"
require "../support/frame_ledger"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/perf_counters"

# A WINDOWPANEL LAYER REPAINTS DAMAGE (RENDERING_LAWS). Its widgets hold no textures: a change damages the spans it
# touches, each damage rect is cleared and repainted parent-first from cached primitives, and a child is clipped to
# its parent. Asserted by the GPU ledger (GpuWork) and the layer's pixels, never by internals: what a frame hands to
# the GPU, and what the buffer holds.

private class PdCard < CrymbleUI::VStack
  reactive_property lit : Bool = false

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = lit ? CrymbleUI::Color.new(120, 200, 250, 255) : CrymbleUI::Color.new(240, 200, 60, 255)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
  end
end

private def pd_card(i : Int32) : PdCard
  PdCard.new(padding: 4.0).tap { |c| 3.times { |j| c.add_child(CrymbleUI::Text.new("c#{i} l#{j}")) } }
end

private class PdApp < CrymbleUI::App
  getter cards = [] of PdCard

  def initialize(@count : Int32 = 6, @extra : (-> CrymbleUI::Widget)? = nil)
    super()
  end

  def build : CrymbleUI::Widget
    @cards.clear
    window("Damage", 900, 900) do
      window_panel("P", 10.0, 10.0, 860.0, 860.0, id: "panel") do
        vstack(spacing: 2.0) do
          # rows of 20 past 40 cards, so a large layer stays paintable (a single column of 400 would not)
          (@count > 40 ? @count.times.each_slice(20).to_a : @count.times.map { |i| [i] }.to_a).each do |row|
            hstack(spacing: 2.0) do
              row.each do |i|
                c = pd_card(i)
                @cards << c
                widget(c)
              end
            end
          end
          @extra.try { |e| widget(e.call) }
        end
      end
    end
  end
end

# A box of a fixed 100 x 30 whose one child is laid out at its own (wider) size: the child overflows its parent
private class PdOverflowBox < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 30.0)
  end

  def perform_min_intrinsic_width(height : Float64? = nil) : Float64
    100.0
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(100.0, 30.0))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(1000.0, 30.0)), CrymbleUI::Vec2.zero) }
  end
end

private class PdBar < CrymbleUI::Widget
  RED = CrymbleUI::Color.new(220, 30, 30, 255)

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 30.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(300.0, 30.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), RED)] of CrymbleUI::DrawPrimitive
  end
end

# Repaints every frame by policy: its output is not keyed by any version
private class PdNever < CrymbleUI::Widget
  def cache_policy : CrymbleUI::CachePolicy
    CrymbleUI::CachePolicy::Never
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(40.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(40.0, 20.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(10, 120, 10, 255))] of CrymbleUI::DrawPrimitive
  end
end

private def pd_settled(app : CrymbleUI::App) : CrymbleUI::Testing::TestRenderer
  renderer = CrymbleUI::Testing::TestRenderer.new(900, 900)
  app.build_tree
  renderer.settle_rendering(app)
  renderer
end


# The widgets painted into the widget's layer: it and its descendants without a layer of their own
private def pd_count_on_layer(widget : CrymbleUI::Widget) : Int32
  1 + widget.children.sum { |c| c.layer ? 0 : pd_count_on_layer(c) }
end

private def pd_panel_pixel(app, abs_x : Float64, abs_y : Float64) : CrymbleUI::Color?
  panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
  backend = panel.layer.not_nil!.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
  origin = panel.layer.not_nil!.content_rect
  backend.get_pixel((abs_x - origin.x).to_i, (abs_y - origin.y).to_i)
end

describe "a WindowPanel layer's damage repaint" do
  # A hover's heap allocation must not grow per widget of the layer, or the garbage collector runs more often the more
  # a layer holds (a fresh record per pass cost ~360 bytes a widget: an SFML window-content hover +31% instructions,
  # most of it GC marking). Steady state - two warm-up hovers first, the containers grow once - the median of 9; the
  # growth from 40 to 400 cards divided by the widgets added. The texture path (since removed) grew ~9 bytes a widget.
  # The bytes are the frame thread's own (PerfCounters' gc_bytes), not GC.stats' process-wide total, where the
  # runtime's monitor thread adds a few KB a second - wall time.
  it "allocates no more than a few bytes per widget of the layer for a hover" do
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      per_hover = {40, 400}.map do |n|
        app = PdApp.new(n)
        renderer = pd_settled(app)
        layer = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
        widgets = layer.widgets.sum { |w| pd_count_on_layer(w) }
        bytes = (0...11).map do |k|
          counters.measure do
            app.cards[k % 9].lit = !app.cards[k % 9].lit
            renderer.render_frame(app)
          end.gc_bytes
        end
        {bytes[2..].sort[4], widgets}
      end
      counters.close
      small, small_widgets = per_hover[0]
      big, big_widgets = per_hover[1]
      small.should be > 0 # instrument: the frames rendered (and allocated something)
      (big_widgets - small_widgets).should be > 1000 # instrument: the layers differ by that much
      ((big.to_f - small) / (big_widgets - small_widgets)).should be <= 32.0
    end
  end
  it "repaints a hovered card's span only: no surface, no copy, one damage clear, no layer clear" do
    app = PdApp.new
    renderer = pd_settled(app)
    card = app.cards[2]
    ledger, layer_clears = frame_ledger(renderer, app) { card.lit = true }
    span = card.absolute_bounds
    {ledger["surfaces_created"], ledger["layer_blits"], ledger["readbacks"]}.should eq({0, 0, 0})
    ledger["displays"].should be <= 1
    ledger["layer_clear_regions"].should eq 1
    ledger["layer_clear_region_pixels"].should be_close(span.width * span.height, span.width + span.height + 1)
    layer_clears.should eq 0
    ledger["layer_primitives"].should be <= 1 + 3 + 2 # the card, its Texts, the stack and panel fills under it
  end

  it "does nothing on a frame where nothing changed (a guard)" do
    app = PdApp.new
    renderer = pd_settled(app)
    ledger, layer_clears = frame_ledger(renderer, app) { }
    {ledger["surfaces_created"], ledger["layer_blits"], ledger["readbacks"], ledger["layer_clear_regions"]}.should eq({0, 0, 0, 0})
    layer_clears.should eq 0
  end

  # The window's own clear and composite draw on every frame, idle too: the panel's share is what a frame adds to it
  it "draws nothing on a relayout that moves nothing (beyond the window's own clear and composite)" do
    app = PdApp.new
    renderer = pd_settled(app)
    layer = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
    idle, _ = frame_ledger(renderer, app) { }
    ledger, layer_clears = frame_ledger(renderer, app) { layer.mark_needs_layout }
    CrymbleUI::LayerRenderer.rendered_layer_ids.should contain layer.id # instrument: the panel's layer took a pass
    ledger["layer_primitives"].should eq idle["layer_primitives"]
    {ledger["layer_blits"], ledger["layer_clear_regions"]}.should eq({0, 0})
    layer_clears.should eq 0
  end

  it "visits a hover's own subtree in its paint, and each layer widget once in its diff, at any layer size" do
    walks = {100, 400}.map do |n|
      app = PdApp.new(n)
      renderer = pd_settled(app)
      layer = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
      on_layer = layer.widgets.sum { |w| pd_count_on_layer(w) }
      frame_ledger(renderer, app) { app.cards[3].lit = true }
      {CrymbleUI::LayerRenderer::FrameCounters.frame_damage_paint_visits, CrymbleUI::LayerRenderer::FrameCounters.frame_damage_diff_visits, on_layer}
    end
    small, big = walks
    small[0].should be > 0 # instrument: the paint ran
    big[0].should be <= small[0] + 2         # the paint: the card's depth and subtree, not the layer
    big[1].should eq big[2]                  # the diff: each widget of the layer once
    (big[1] / small[1].to_f).should be > 3.0 # ... which grows with the layer, as stated
  end

  it "repaints a Never widget on a pass, over its own span only" do
    app = PdApp.new(2, -> { PdNever.new(id: "never").as(CrymbleUI::Widget) })
    renderer = pd_settled(app)
    layer = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
    idle, _ = frame_ledger(renderer, app) { }
    ledger, _ = frame_ledger(renderer, app) { layer.mark_needs_layout } # a pass nothing else changes in
    span = app.find("never").not_nil!.absolute_bounds
    ledger["layer_primitives"].should be > idle["layer_primitives"]
    ledger["layer_clear_regions"].should eq 1
    ledger["layer_clear_region_pixels"].should be_close(span.width * span.height, span.width + span.height + 1)
  end

  it "clips a child to its parent: nothing of an overflowing child shows outside it" do
    app = PdApp.new(1, -> { PdOverflowBox.new(id: "box").tap(&.add_child(PdBar.new)).as(CrymbleUI::Widget) })
    pd_settled(app)
    box = app.find("box").not_nil!.absolute_bounds
    inside = pd_panel_pixel(app, box.x + 50.0, box.y + 15.0)
    outside = pd_panel_pixel(app, box.right + 50.0, box.y + 15.0)
    inside.should eq PdBar::RED # instrument: the child painted
    outside.should_not eq PdBar::RED
  end

  it "merges many scattered changes into one damage rect" do
    app = PdApp.new(40)
    renderer = pd_settled(app)
    ledger, _ = frame_ledger(renderer, app) { app.cards.each_with_index { |c, i| c.lit = true if i.even? } }
    ledger["layer_clear_regions"].should eq 1 # past 16 rects: their bounding rect
    app.cards.each_with_index do |c, i|
      b = c.absolute_bounds
      (pd_panel_pixel(app, b.x + 2.0, b.y + 2.0) == CrymbleUI::Color.new(120, 200, 250, 255)).should eq i.even?
    end
  end

  it "leaves the layers of what it holds alone when it repaints beside them" do
    holder = -> { CrymbleUI::ScrollView.new(id: "inner").tap(&.add_child(CrymbleUI::Text.new("inside"))).as(CrymbleUI::Widget) }
    app = PdApp.new(3, holder)
    renderer = pd_settled(app)
    frame_ledger(renderer, app) { app.cards[1].lit = true }
    inner = app.find("inner").not_nil!.as(CrymbleUI::ScrollView).layer.not_nil!
    CrymbleUI::LayerRenderer.rendered_layer_ids.should_not contain inner.id
    b = app.cards[1].absolute_bounds
    pd_panel_pixel(app, b.x + 2.0, b.y + 2.0).should eq CrymbleUI::Color.new(120, 200, 250, 255)
  end
end
