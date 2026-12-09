require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# A CONTENT CHANGE AT THE SAME BOUNDS REPAINTS. A panel repainting damage must find a widget whose output changed
# while its span did not - through each source a widget's version moves by - and leave the layer exactly as a fresh
# render of the end state would. (The damage spike missed exactly these: a relayout emptied the dirty set, and a
# span-only diff then skipped them.) A zoom is not one of these cases: it replaces every layer's backend, so the
# whole layer is repainted anyway.

# A card painting a colour from its own reactive property (a Dynamic node's Source)
private class CcCard < CrymbleUI::VStack
  reactive_property lit : Bool = false

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = lit ? CrymbleUI::Color.new(120, 200, 250, 255) : CrymbleUI::Color.new(240, 200, 60, 255)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
  end
end

# A card painting a colour held in a plain ivar, invalidated by mark_needs_render (content_rev)
private class CcPlainCard < CrymbleUI::VStack
  @warm = true

  def warm=(value : Bool)
    @warm = value
    mark_needs_render
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = @warm ? CrymbleUI::Color.new(240, 120, 60, 255) : CrymbleUI::Color.new(60, 120, 240, 255)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
  end
end

# A card painting the theme's text colour (read through Theme.current, so the theme is a dependency)
private class CcThemeCard < CrymbleUI::VStack
  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Theme.current.text_default)] of CrymbleUI::DrawPrimitive
  end
end

private def cc_window(card : CrymbleUI::Widget) : CrymbleUI::Window
  window = CrymbleUI::Window.new("Change", 500, 300)
  panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 400.0, 250.0, id: "panel")
  column = CrymbleUI::VStack.new(spacing: 2.0)
  column.add_child(card)
  2.times { |i| column.add_child(CrymbleUI::Text.new("line #{i}")) }
  card.add_child(CrymbleUI::Text.new("on the card"))
  panel.add_child(column)
  window.add_child(panel)
  window
end

private def cc_run(root : CrymbleUI::Window) : {CrymbleUI::App, CrymbleUI::Testing::TestRenderer}
  app = TestApp.new
  app.root_widget = root
  renderer = CrymbleUI::Testing::TestRenderer.new(500, 300)
  renderer.settle_rendering(app)
  {app, renderer}
end

private def cc_layer_pixels(app : CrymbleUI::App) : Array(UInt32)
  backend = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
  backend.capture_region_pixels(0, 0, backend.width, backend.height)
end

private def cc_differing(a : Array(UInt32), b : Array(UInt32)) : Int32
  a.size == b.size ? a.zip(b).count { |(x, y)| x != y } : -1
end

private class CcRebuildApp < CrymbleUI::App
  property warm = true

  def build : CrymbleUI::Widget
    color = warm ? CrymbleUI::Color.new(240, 120, 60, 255) : CrymbleUI::Color.new(60, 120, 240, 255)
    window("Rebuild", 500, 300) do
      window_panel("P", 10.0, 10.0, 400.0, 250.0, id: "panel") do
        vstack(spacing: 2.0, background_color: color) do # a container with same-layer descendants: Guard A's case
          3.times { |i| text("row #{i}") }
        end
      end
    end
  end
end

describe "a content change at the same bounds on a panel" do
  it "repaints a reactive property's change (a Dynamic node's Source)" do
    card = CcCard.new(padding: 4.0)
    app, renderer = cc_run(cc_window(card))
    card.lit = true
    renderer.settle_rendering(app)
    fresh, _ = cc_run(cc_window(CcCard.new(padding: 4.0).tap(&.lit = true)))
    cc_differing(cc_layer_pixels(app), cc_layer_pixels(fresh)).should eq 0
  end

  it "repaints a plain state change marked by mark_needs_render (content_rev)" do
    card = CcPlainCard.new(padding: 4.0)
    app, renderer = cc_run(cc_window(card))
    card.warm = false
    renderer.settle_rendering(app)
    fresh, _ = cc_run(cc_window(CcPlainCard.new(padding: 4.0).tap(&.warm = false)))
    cc_differing(cc_layer_pixels(app), cc_layer_pixels(fresh)).should eq 0
  end

  # Red on main, measured: the card repaints, but the layer's NEW background colour never reaches the buffer where no
  # widget paints (129,604 px stay the old light one) - a same-object rebuild never clears the layer. Under damage
  # repaint a new background means the buffer is not intact, so the whole layer is damaged.
  it "repaints a theme switch through a rebuild that keeps the same widget objects" do
    begin
      card = CcThemeCard.new(padding: 4.0)
      app, renderer = cc_run(cc_window(card))
      CrymbleUI::Theme.set(:dark)
      app.rebuild # as the app does on a theme switch; TestApp's rebuild keeps the same widget objects
      renderer.settle_rendering(app)
      fresh, _ = cc_run(cc_window(CcThemeCard.new(padding: 4.0)))
      cc_differing(cc_layer_pixels(app), cc_layer_pixels(fresh)).should eq 0
    ensure
      CrymbleUI::Theme.set(:light)
    end
  end

  it "repaints a DSL rebuild that changes a container holding other widgets (through Guard A)" do
    app = CcRebuildApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(500, 300)
    renderer.settle_rendering(app)
    app.warm = false
    app.rebuild
    renderer.settle_rendering(app)
    fresh = CcRebuildApp.new.tap(&.warm = false)
    fresh.build_tree
    CrymbleUI::Testing::TestRenderer.new(500, 300).settle_rendering(fresh)
    cc_differing(cc_layer_pixels(app), cc_layer_pixels(fresh)).should eq 0
  end
end
