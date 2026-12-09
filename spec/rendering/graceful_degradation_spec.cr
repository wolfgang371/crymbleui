require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/configurable_matrix_adapter"

# Tests for graceful degradation (Option A + Option C)
# These tests verify that:
# 1. Exceptions during render don't crash the app
# 2. State is properly reset after exception
# 3. Next frame renders correctly after recovery
# 4. Invalid widgets (zero-size, NaN bounds) are skipped gracefully

# Widget that throws during rendering (for testing exception recovery)
class ExplodingWidget < CrymbleUI::Widget
  property should_explode : Bool = true

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 50.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position.x, position.y, 100.0, 50.0)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    if @should_explode
      raise "Intentional explosion for testing graceful degradation"
    end
    # Return a simple rectangle when not exploding
    [CrymbleUI::FillRect.new(bounds, CrymbleUI::Color.new(255_u8, 0_u8, 0_u8, 255_u8))] of CrymbleUI::DrawPrimitive
  end
end

# Widget with zero-size bounds (for testing validation)
class ZeroSizeWidget < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(0.0, 0.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position.x, position.y, 0.0, 0.0)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    # This should never be called if validation works
    raise "ZeroSizeWidget.to_primitives should not be called"
  end
end

# Widget with NaN bounds at render time (for testing validation)
# Has valid measure() to not break layout math, but sets NaN bounds in perform_layout
class NaNBoundsWidget < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(50.0, 30.0)  # Valid size for layout
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    # Set invalid bounds AFTER layout math completes
    @bounds = CrymbleUI::Rect.new(position.x, position.y, Float64::NAN, Float64::NAN)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    # This should never be called if validation works
    raise "NaNBoundsWidget.to_primitives should not be called"
  end
end

# Widget with infinite bounds at render time (for testing validation)
# Has valid measure() to not break layout math, but sets infinite bounds in perform_layout
class InfiniteBoundsWidget < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(50.0, 30.0)  # Valid size for layout
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    # Set invalid bounds AFTER layout math completes
    @bounds = CrymbleUI::Rect.new(position.x, position.y, Float64::INFINITY, Float64::INFINITY)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    # This should never be called if validation works
    raise "InfiniteBoundsWidget.to_primitives should not be called"
  end
end

# No separate app classes needed - tests use TestApp with root_widget=
# (same pattern as passing cache reset tests)

# `n` scroll views over taller content, stacked: each one paints its bar on a scrollbar layer of its own
private def gd_scroll_views(n : Int32) : CrymbleUI::Widget
  CrymbleUI::VStack.new(spacing: 4.0).tap do |stack|
    n.times do |i|
      sv = CrymbleUI::ScrollView.new(max_height: 40.0, id: "gd_sv#{i}")
      sv.set_content(CrymbleUI::VStack.new(spacing: 2.0).tap { |v| 8.times { |j| v.add_child(CrymbleUI::Text.new("line #{j}")) } })
      stack.add_child(sv)
    end
  end
end

# The scroll views under `root`
private def gd_scroll_views_in(root : CrymbleUI::Widget, into = [] of CrymbleUI::ScrollView) : Array(CrymbleUI::ScrollView)
  into << root if root.is_a?(CrymbleUI::ScrollView)
  root.children.each { |c| gd_scroll_views_in(c, into) }
  into
end

# A window of two scroll views, settled
private def gd_recovery_app
  app = TestApp.new
  window = CrymbleUI::Window.new("Test", 400, 300)
  window.add_child(gd_scroll_views(2))
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new
  renderer.settle_rendering(app)
  {app, renderer}
end

describe "Graceful Degradation" do
  describe "Option A: Frame-Boundary Exception Handling" do
    it "recovers from exception during render and continues" do
      exploding = ExplodingWidget.new
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(exploding)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # First frame - explodes (exception caught by graceful degradation)
      CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /Intentional explosion/) { renderer.render_frame(app) }
      renderer.exceptions_caught.should eq 1

      # Disable explosion for recovery
      exploding.should_explode = false

      # Second frame should work normally after recovery
      renderer.reset_counters
      renderer.render_frame(app)

      # Should have rendered successfully (render_frame completed)
      renderer.render_frame_count.should eq 1
    end

    it "calls reset_all_caches on exception" do
      exploding = ExplodingWidget.new
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(exploding)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # First render - explodes (exception caught by graceful degradation)
      CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /Intentional explosion/) { renderer.render_frame(app) }
      renderer.exceptions_caught.should eq 1

      # render_frame completed without crashing
      renderer.render_frame_count.should eq 1

      # mark_needs_layout was called (part of exception handling)
      window.needs_layout?.should be_true
    end

    it "exception handler sets needs_layout for recovery" do
      exploding = ExplodingWidget.new
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(exploding)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # First render - explodes
      CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /Intentional explosion/) { renderer.render_frame(app) }
      renderer.exceptions_caught.should eq 1

      # After exception handling, root should need layout
      # (handle_frame_exception calls mark_needs_layout)
      window.needs_layout?.should be_true
    end

    it "next frame renders correctly after recovery" do
      exploding = ExplodingWidget.new
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(exploding)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # First frame - explodes
      CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /Intentional explosion/) { renderer.render_frame(app) }
      renderer.exceptions_caught.should eq 1

      # Disable explosion
      exploding.should_explode = false

      # Mark needs layout to force re-render
      app.root.try(&.mark_needs_layout)

      # Second frame - should render normally
      renderer.reset_counters
      renderer.render_frame(app)

      # Should have rendered (primitive from ExplodingWidget)
      renderer.primitive_count.should be > 0
    end
  end

  describe "Option C: Validation-Before-Render" do
    it "skips widgets with zero-size bounds without crashing" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(ZeroSizeWidget.new)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # Should not crash - zero-size widget silently skipped
      # (ZeroSizeWidget.to_primitives raises if called)
      renderer.render_frame(app)

      # Render completed without crash
      renderer.render_frame_count.should eq 1
    end

    it "skips widgets with NaN bounds without crashing" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(NaNBoundsWidget.new)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # Should not crash - NaN bounds widget skipped, and reported (a bad size, not an empty one)
      # (NaNBoundsWidget.to_primitives raises if called)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /NaNBoundsWidget/) { renderer.render_frame(app) }

      # Render completed without crash
      renderer.render_frame_count.should eq 1
    end

    it "skips widgets with infinite bounds without crashing" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(InfiniteBoundsWidget.new)
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new

      # Should not crash - infinite bounds widget skipped, and reported (a bad size, not an empty one)
      # (InfiniteBoundsWidget.to_primitives raises if called)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /InfiniteBoundsWidget/) { renderer.render_frame(app) }

      # Render completed without crash
      renderer.render_frame_count.should eq 1
    end
  end

  describe "Cache Reset Methods" do
    # The widget-level reset asked of what every path keeps: each scroll view's primitive cache (its bar's
    # primitives, whichever layer paints them) is dropped. A widget reset releases no LAYER buffer - that is
    # App#reset_all_caches' layer walk (below) - so the scrollbar layers keep their surfaces live.
    it "Widget.reset_render_caches_recursive drops every primitive cache and leaves the layers' buffers" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(gd_scroll_views(3))
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new
      renderer.settle_rendering(app)

      views = gd_scroll_views_in(window)
      views.size.should eq 3 # instrument
      views.all?(&.has_valid_primitive_cache?).should be_true # instrument: each painted its bar from a cache
      surfaces = [] of CrymbleUI::RenderBackend
      views.each { |v| v.scrollbar_layer.try(&.backend).try { |b| surfaces << b } }
      surfaces.size.should eq 3 # instrument: each scrollbar layer has a buffer

      window.reset_render_caches_recursive

      views.none?(&.has_valid_primitive_cache?).should be_true
      surfaces.none?(&.disposed?).should be_true # the layers' buffers are not the widget walk's
    end

    it "Layer.reset_for_recovery releases the buffer, and the next frame repaints the layer whole" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 200, 150), z_index: 0)
      renderer = CrymbleUI::Testing::TestRenderer.new
      renderer.ensure_layer_backend(layer, 200, 150)
      layer.backend.should_not be_nil # instrument: the layer has a buffer
      layer.reset_for_recovery
      layer.backend.should be_nil

      # In an app: every layer's buffer left wrong (as a frame that raised mid-paint may leave it), every layer reset
      # as a recovery does, then ONE frame - each reset layer has its pass, and the window shows what a fresh build
      # of the same tree shows (none of the wrong pixels)
      app, renderer = gd_recovery_app
      layers = CrymbleUI::Layer.active_layers(app.root.not_nil!)
      layers.size.should be > 1 # instrument: the window's layer and the scroll views'
      layers.each { |l| l.backend.as(CrymbleUI::Testing::TestRenderBackend).clear(CrymbleUI::Color.new(255, 0, 255, 255)) }
      layers.each(&.reset_for_recovery)
      released = layers.all?(&.backend.nil?)
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.render_frame(app)
      unrendered = layers.map(&.id).reject { |id| CrymbleUI::LayerRenderer.rendered_layer_ids.includes?(id) }
      unrendered.should be_empty, "reset layers without a pass in the next frame: #{unrendered}"
      _, fresh = gd_recovery_app
      w, h = renderer.backend.width, renderer.backend.height
      a = renderer.backend.capture_region_pixels(0, 0, w, h)
      b = fresh.backend.capture_region_pixels(0, 0, w, h)
      b.any? { |px| px != b.first }.should be_true # instrument: a fresh window shows ink
      diff = a.zip(b).count { |(x, y)| x != y }
      diff.should eq(0), "after recovery: #{diff} px differ from a fresh render"
      released.should be_true # every layer's buffer was released by the reset
    end

    # The recovery reset asked of the LAYER buffers: every layer of the tree - the window's, each scroll view's
    # content and scrollbar layer - gives up its surface (Layer#reset_for_recovery through App#reset_all_caches'
    # layer walk), whichever path paints it.
    it "App.reset_all_caches releases every layer's buffer, the scrollbar layers' included" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(gd_scroll_views(3))
      app.root_widget = window

      renderer = CrymbleUI::Testing::TestRenderer.new
      renderer.settle_rendering(app)
      views = gd_scroll_views_in(window)
      bars = views.compact_map(&.scrollbar_layer)
      bar_surfaces = [] of CrymbleUI::RenderBackend
      bars.each { |l| l.backend.try { |b| bar_surfaces << b } }
      bar_surfaces.size.should eq 3 # instrument: each scroll view's scrollbar layer has a buffer to release
      layers = [] of CrymbleUI::Layer
      window.each_layer_in_subtree { |l| layers << l }
      surfaces = [] of CrymbleUI::RenderBackend
      layers.each { |l| l.backend.try { |b| surfaces << b } }
      (surfaces.size > bar_surfaces.size).should be_true # instrument: content layers' buffers too

      app.update_hover(views.first.viewport_bounds.center)
      app.hovered_widget.should_not be_nil # instrument: something is hovered

      app.reset_all_caches

      app.hovered_widget.should be_nil
      layers.all?(&.backend.nil?).should be_true
      surfaces.all?(&.disposed?).should be_true # every layer's buffer released, the scrollbar layers' among them
      bar_surfaces.all? { |b| surfaces.any?(&.same?(b)) }.should be_true

      renderer.settle_rendering(app) # and the tree paints again on fresh buffers
      bars.all? { |l| l.backend.try { |b| !b.disposed? } }.should be_true
    end
  end

  it "counts frame exceptions swallowed by any renderer, and keeps the last message" do
    before = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    2.times do
      exploding = ExplodingWidget.new
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)
      window.add_child(exploding)
      app.root_widget = window
      CrymbleUI::Testing::TestRenderer.expect_swallowed(1, /Intentional explosion/) { CrymbleUI::Testing::TestRenderer.new.render_frame(app) }
    end
    (CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed - before).should eq 2
    CrymbleUI::Testing::TestRenderer.last_frame_exception_message.to_s.should contain("Intentional explosion")
  end
end
