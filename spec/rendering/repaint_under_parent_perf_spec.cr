require "../spec_helper"
require "../../src/testing/test_renderer"

# What a parent's repaint costs: its own subtree, nothing else, and nothing in the next frame. The pixels are
# repaint_under_parent_cv_spec's (a parent that repaints takes its children with it); this file holds the budgets,
# kept out of the cv list because the validator's second render inflates the counters.
private class RupPerfCard < CrymbleUI::VStack
  reactive_property lit : Bool = false

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = lit ? CrymbleUI::Color.new(120, 200, 250, 255) : CrymbleUI::Color.new(240, 200, 60, 255)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
  end
end

private class RupPerfApp < CrymbleUI::App
  getter cards = [] of RupPerfCard

  def initialize(@panel : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    @cards.clear
    outer = CrymbleUI::VStack.new(spacing: 6.0)
    4.times do |i|
      card = RupPerfCard.new(padding: 8.0)
      3.times { |j| card.add_child(CrymbleUI::Text.new("c#{i} #{j}")) }
      @cards << card
      outer.add_child(card)
    end
    window("RepaintPerf", 400, 300) do
      if @panel
        window_panel("P", 0.0, 0.0, 380.0, 280.0, id: "panel") { widget(outer) }
      else
        scroll_view(id: "sv") { widget(outer) }
      end
    end
  end
end

# A long ScrollView whose content root PAINTS (a background): every recenter re-renders the root, and its visible
# cards with it.
private class RupPaintingRootApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("PaintingRoot", 400, 300) do
      scroll_view(id: "sv") do
        vstack(spacing: 6.0, background_color: CrymbleUI::Color.new(30, 30, 30, 255)) do
          400.times do |i|
            widget(CrymbleUI::VStack.new(padding: 8.0, background_color: CrymbleUI::Color.new(240, 200, 60, 255)).tap do |card|
              3.times { |j| card.add_child(CrymbleUI::Text.new("card #{i} line #{j}")) }
            end)
          end
        end
      end
    end
  end
end

describe "a parent's repaint budget" do
  {false, true}.each do |panel|
    it "renders the hovered card and its children only, and nothing in the frame after (#{panel ? "panel" : "scroll view"})" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = RupPerfApp.new(panel)
      app.build_tree
      renderer.settle_rendering(app)
      card = app.cards[1]
      card.lit = true
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.render_frame(app)
      CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count.should eq 1 + card.children.size # the card and its 3 Texts
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.render_frame(app)
      CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count.should eq 0 # no repaint carried into the next pass
    end
  end

  it "re-renders a painting content root's visible cards on a recenter, within the measured bound" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = RupPaintingRootApp.new
    app.build_tree
    renderer.settle_rendering(app)
    sv = app.find("sv").not_nil!
    at = CrymbleUI::Vec2.new(sv.absolute_bounds.x + 20.0, sv.absolute_bounds.y + 20.0)
    content = sv.as(CrymbleUI::ScrollView).content_layer.not_nil!
    rendered = 0
    moved = 0
    200.times do
      CrymbleUI::LayerRenderer.reset_frame_counters
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -2.0), at)
      before = content.buffer_origin
      renderer.render_frame(app)
      rendered += CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count
      moved += 1 unless content.buffer_origin == before
    end
    moved.should be > 0 # instrument: it recentred (the content layer's buffer_origin moved)
    # The repaint rule's own cost (the root repaints whole at every recenter, its visible cards follow), measured
    # 3016 over these 200 frames. A ceiling against more, not a target: making the root repaint only its exposed
    # band lowers it.
    rendered.should be <= 3016
  end
end
