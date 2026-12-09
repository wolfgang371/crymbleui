require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# HOW THE REPAINT RULE'S COSTS SCALE (deterministic: counters, never clocks). "A parent that repaints takes its
# children with it" (RENDERING_LAWS) has two costs, each measured here at two content sizes, so its complexity is
# read off the counters, not guessed:
#   - a recenter classifies every widget the layer paints: O(content) per recenter (the texture path's fix-up, since
#     removed, visited the layer's top-level entries only, O(1); a damage layer's record diff, until a spatial index);
#   - a painting parent's repaint re-renders its subtree: O(subtree), and nothing outside it.
# (A live resize of a panel of cards was measured too, on the texture path since removed: 0 background captures per
# frame, so it showed nothing here.)
# The bounds are the measured shape with headroom; what they EXCLUDE: wall time and GPU readback cost per capture.

private class ScaleCard < CrymbleUI::VStack
  reactive_property lit : Bool = false

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = lit ? CrymbleUI::Color.new(120, 200, 250, 255) : CrymbleUI::Color.new(240, 200, 60, 255)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
  end
end

private def scale_card(i : Int32, texts : Int32) : ScaleCard
  ScaleCard.new(padding: 4.0).tap { |c| texts.times { |j| c.add_child(CrymbleUI::Text.new("c#{i} l#{j}")) } }
end

private class ScaleScrollApp < CrymbleUI::App
  def initialize(@cards : Int32)
    super()
  end

  def build : CrymbleUI::Widget
    window("Scale", 400, 300) do
      scroll_view(id: "sv") { vstack(spacing: 4.0) { @cards.times { |i| widget(scale_card(i, 3)) } } }
    end
  end
end

private class ScalePanelApp < CrymbleUI::App
  getter cards = [] of ScaleCard

  def initialize(@count : Int32, @texts : Int32)
    super()
  end

  def build : CrymbleUI::Widget
    @cards.clear
    window("Scale", 900, 700) do
      window_panel("P", 10.0, 10.0, 600.0, 650.0, resizable: true, id: "panel") do
        vstack(spacing: 2.0) do
          @count.times do |i|
            c = scale_card(i, @texts)
            @cards << c
            widget(c)
          end
        end
      end
    end
  end
end

# Scroll down through recenters; widget visits per recenter. A recenter is a frame in which the content layer's
# buffer_origin moved; its visits are the widgets that frame's record diff classified (frame_damage_diff_visits - a
# ScrollView's content layer repaints damage, so there is no other path; the texture path's recenter fix-up counter
# that used to be added here went with that fix-up). Only the recenter frames are summed: an in-buffer step is not
# a recenter.
private def visits_per_recenter(cards : Int32) : Float64
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = ScaleScrollApp.new(cards)
  app.build_tree
  renderer.settle_rendering(app)
  sv = app.find("sv").not_nil!
  content = sv.as(CrymbleUI::ScrollView).content_layer.not_nil!
  at = CrymbleUI::Vec2.new(sv.absolute_bounds.x + 20.0, sv.absolute_bounds.y + 20.0)
  visits = 0
  moved = 0
  80.times do
    CrymbleUI::LayerRenderer.reset_frame_counters
    app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at)
    before = content.buffer_origin
    renderer.render_frame(app)
    next if content.buffer_origin == before
    moved += 1
    visits += CrymbleUI::LayerRenderer::FrameCounters.frame_damage_diff_visits
  end
  moved.should be > 0 # instrument: it recentred (the content layer's buffer_origin moved)
  visits.should be > 0 # instrument: the record diff classified them - a recenter is never a no-pass frame here
  visits / moved
end

# One card of `texts` Texts changes its background: widgets rendered in that frame
private def renders_for_one_card(texts : Int32) : Int32
  renderer = CrymbleUI::Testing::TestRenderer.new(900, 700)
  app = ScalePanelApp.new(10, texts)
  app.build_tree
  renderer.settle_rendering(app)
  app.cards[3].lit = true
  CrymbleUI::LayerRenderer.reset_frame_counters
  renderer.render_frame(app)
  CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count
end

describe "the repaint rule's costs" do
  it "classifies every widget the layer paints at each recenter: O(content)" do
    small = visits_per_recenter(100) # 100 cards of 4 widgets, plus the list
    big = visits_per_recenter(400)
    puts "\n[scaling] widget visits per recenter: 100 cards #{small.round}, 400 cards #{big.round}"
    small.should be <= 100 * 4 + 2
    big.should be <= 400 * 4 + 2
    (big / small).should be > 3.0 # it grows with the content: the cost this rule added, stated
  end

  it "re-renders a repainted card's subtree, and nothing else: O(subtree)" do
    small = renders_for_one_card(3)
    big = renders_for_one_card(30)
    puts "\n[scaling] renders when one card repaints: 3 children #{small}, 30 children #{big}"
    small.should eq 1 + 3
    big.should eq 1 + 30
  end
end
