require "../spec_helper"
require "../../src/widgets/window"
require "../../src/widgets/layer_box"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"
require "../../src/rendering/cache_validation"

# The non-matrix synthetic-pixel oracle. Every layer repaints damage, and the immediate-mode validator checks every
# damage layer it renders - not only viewport_cache content layers, but the non-matrix overlay / window layers too
# (combo popups, menus, buttons), with nothing to opt in. This proves it catches a stale cache there.
{% if flag?(:cache_validation) %}
  # Synthetic, solid-color (no AA jitter), can silently change its to_primitives() output without
  # invalidating its cache — the exact stale-cache shape, on a non-matrix layer.
  class NonMatrixStaleWidget < CrymbleUI::Widget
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

    def go_stale! # change output WITHOUT mark_needs_render / invalidate — the bug
      @stale = true
    end
  end

  describe "non-matrix cv oracle (every layer validated)" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # this is a validator self-test

    it "validates a NON-matrix layer with no opt-in, and catches a stale cache there" do
      # LayerBox is the generic overlay layer-owner — the SAME non-viewport_cache layer kind that
      # combo popups / menus use. Host the synthetic widget there.
      window = CrymbleUI::Window.new("Test", 200, 120)
      box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 80.0, height: 48.0, z_index: 10, id: "box")
      widget = NonMatrixStaleWidget.new(id: "synthetic")
      sibling = NonMatrixStaleWidget.new(id: "sibling") # stays fresh; dirtying it forces a layer render
      box.add_child(widget)
      box.add_child(sibling)
      window.add_child(box)
      renderer = CrymbleUI::Testing::TestRenderer.new(200, 120)
      app = TestApp.new
      app.root_widget = window
      app.build_tree
      window.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(200.0, 120.0)), CrymbleUI::Vec2.zero)
      renderer.settle_rendering(app) # widget's pixels in the layer buffer (whichever model); layer clean

      # The box's (non-matrix, non-viewport_cache) overlay layer, left as the app built it.
      layer = box.layer
      layer.should_not be_nil
      layer.not_nil!.viewport_cache.should be_false # confirm this is NOT a matrix content layer
      layer_id = layer.not_nil!.id

      CrymbleUI::CacheValidation.clear_failures!
      CrymbleUI::CacheValidation.enable(:immediate_mode)

      # Clean frame — the (cached) buffer matches a fresh immediate render, and the validator looked at it.
      validated = CrymbleUI::CacheValidation.validated[layer_id]
      box.layer.not_nil!.mark_needs_render
      renderer.render_frame(app)
      CrymbleUI::CacheValidation.validated[layer_id].should be > validated # instrument: checked with no opt-in
      CrymbleUI::CacheValidation.failures.should be_empty

      # Silently go stale (output changes, cache NOT invalidated). The widget stays clean, so the
      # fast path keeps its stale (red) pixels in the buffer. Dirty the SIBLING to force the layer
      # to re-render (the stale widget itself is never re-rendered) — exactly the matrix stale test's
      # trick. Now the buffer (stale red) diverges from the fresh immediate render (green) → the
      # validator MUST flag it, on this layer, with nothing opted in.
      widget.go_stale!
      validated = CrymbleUI::CacheValidation.validated[layer_id]
      box.layer.not_nil!.mark_needs_render
      renderer.render_frame(app)
      CrymbleUI::CacheValidation.validated[layer_id].should be > validated
      CrymbleUI::CacheValidation.failures.any? { |f| f.layer_id == layer_id }.should be_true
    end
  end
  # A layer owner's FOREGROUND past its device span: a popup 58.8 px wide draws its border's right edge from 58.8 to
  # 59.8 (a fill: it covers pixel 59), and its span is 58 px (paint_span floors both edges). The live pass paints a
  # widget's foreground within its span as its primitives; the oracle must too, whether or not an ancestor clips.
  class CvFractionalLeaf < CrymbleUI::Widget
    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(58.80078125, 14.0)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    end
  end

  class CvFractionalPopupApp < CrymbleUI::App
    def build : CrymbleUI::Widget
      CrymbleUI::Window.new("w", 400, 300)
    end
  end

  describe "the cv oracle on a layer owner's foreground" do
    it "paints it within the owner's span, as the live pass does (a popup of a fractional width)" do
      app = CvFractionalPopupApp.new
      CrymbleUI::Widget.app = app
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      renderer.settle_rendering(app)
      popup = CrymbleUI::Popup.new(id: "frac")
      popup.target_x = 100.0
      popup.target_y = 100.0
      popup.add_child(CvFractionalLeaf.new)
      app.root.as(CrymbleUI::Window).add_overlay(popup)
      renderer.settle_rendering(app) # a stale-cache report raises here
      (popup.bounds.width % 1.0).should be > 0.0 # the regime: a fractional width
      CrymbleUI::CacheValidation.failures.select { |f| f.layer_id.starts_with?("popup_") }.should be_empty
    end
  end
{% end %}
