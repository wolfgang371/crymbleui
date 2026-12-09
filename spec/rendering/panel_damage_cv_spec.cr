require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/rendering/cache_validation"

# THE VALIDATOR ON PANEL LAYERS (self-tests). Every WindowPanel layer is validated in the cache_validation build, with
# nothing to opt in, and the fresh render clips a child to its parent as the panel's repaint does.
# Each example seeds the defect the check exists for and requires it to be flagged.
{% if flag?(:cache_validation) %}
  # Changes its output without invalidating itself: the stale-cache shape
  private class PcvStale < CrymbleUI::Widget
    @stale = false

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(80.0, 24.0)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    end

    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      color = @stale ? CrymbleUI::Color.new(0, 200, 0, 255) : CrymbleUI::Color.new(200, 0, 0, 255)
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
    end

    def go_stale!
      @stale = true
    end
  end

  # A fixed 100 x 30 box whose child is laid out wider: the child overflows
  private class PcvBox < CrymbleUI::Widget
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

  private class PcvBar < CrymbleUI::Widget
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

  private def pcv_app(*children : CrymbleUI::Widget) : {CrymbleUI::App, CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel}
    window = CrymbleUI::Window.new("CV", 600, 300)
    panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 500.0, 250.0, id: "panel")
    column = CrymbleUI::VStack.new(spacing: 2.0)
    children.each { |c| column.add_child(c) }
    panel.add_child(column)
    window.add_child(panel)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    renderer.settle_rendering(app)
    {app, renderer, panel}
  end

  describe "the cache validator on a WindowPanel layer" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # self-tests: the failures are the point

    it "validates the layer without an opt-in, and flags a stale widget" do
      stale = PcvStale.new
      sibling = PcvStale.new
      app, renderer, panel = pcv_app(stale, sibling)
      layer = panel.layer.not_nil!
      CrymbleUI::CacheValidation.clear_failures!
      validated = CrymbleUI::CacheValidation.validated[layer.id]
      stale.go_stale!
      layer.mark_needs_render # the layer renders; the stale widget is not marked
      renderer.render_frame(app)
      CrymbleUI::CacheValidation.validated[layer.id].should be > validated
      CrymbleUI::CacheValidation.failures.any? { |f| f.layer_id == layer.id }.should be_true
    end

    it "flags overflow ink in the buffer, because its fresh render clips a child to its parent" do
      box = PcvBox.new.tap(&.add_child(PcvBar.new))
      sibling = PcvStale.new
      app, renderer, panel = pcv_app(box, sibling)
      layer = panel.layer.not_nil!
      CrymbleUI::CacheValidation.clear_failures!
      validated = CrymbleUI::CacheValidation.validated[layer.id]
      # Paint the child's colour into the buffer just outside its parent, where a clipped repaint leaves none
      backend = layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)
      b = box.absolute_bounds
      origin = layer.content_rect
      backend.set_pixels((b.right - origin.x + 20).to_i, (b.y - origin.y + 5).to_i, 10, 10, Array.new(100, PcvBar::RED))
      layer.mark_needs_render
      renderer.render_frame(app)
      CrymbleUI::CacheValidation.validated[layer.id].should be > validated # instrument: the layer was checked
      CrymbleUI::CacheValidation.failures.any? { |f| f.layer_id == layer.id }.should be_true
    end
  end
{% end %}
