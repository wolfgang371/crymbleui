require "../spec_helper"
require "../../src/crymble-ui"

# Regression: a list that opened flipped ABOVE its box (it would run past the window's bottom below it) once snapped
# back below on the next layout - a rebuild that keeps it open (a MultiComboBox gutter toggle) made it jump. The
# placement is decided again on every layout, by the same rule as at the open, so a rebuild changes nothing. Driven
# through the App and the renderer: the box's layout is the window's, never called by hand.
# A strip of fixed height: it puts the boxes near the window's bottom
private class FlipGap < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(10.0, 252.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private class FlipApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Test", 400, 300) do
      vstack do
        widget(FlipGap.new)
        hstack do
          widget(CrymbleUI::ComboBox.new(items: ["Apple", "Banana", "Cherry", "Date", "Elderberry"],
            selected: 0, width: 150.0, id: "c"))
          widget(CrymbleUI::MultiComboBox.new(items: ["Apple", "Banana", "Cherry", "Date", "Elderberry"],
            selected: Set(Int32).new, width: 150.0, id: "m") { |_s| })
        end
      end
    end
  end
end

private def flip_overlays(app : CrymbleUI::App) : Array(CrymbleUI::Widget)
  app.root.not_nil!.as(CrymbleUI::Window).overlays
end

describe "a combo's list flipped above its box" do
  {"c", "m"}.each do |id|
    it "stays flipped, unmoved, over rebuilds (#{id == "c" ? "ComboBox" : "MultiComboBox"})" do
      app = FlipApp.new
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)
      box = app.find(id).not_nil!.viewport_bounds
      click_at(app, CrymbleUI::Vec2.new(box.x + 5.0, box.y + 5.0))
      renderer.settle_rendering(app)
      flipped = flip_overlays(app).first.viewport_bounds
      (box.bottom + flipped.height).should be > 300.0 # the regime: below would run past the window's bottom
      flipped.bottom.should eq(box.y)                 # flipped above on open
      3.times do
        app.request_rebuild
        renderer.settle_rendering(app)
        flip_overlays(app).size.should eq(1)
        flip_overlays(app).first.viewport_bounds.should eq(flipped)
      end
    end
  end
end
