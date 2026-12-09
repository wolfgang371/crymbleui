require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/window"
require "../../src/widgets/window_panel"
require "../../src/core/layer_owner"
require "../../src/dsl/primitive_builder"

# A compositing z-boundary (compositing_z_index) orders by its z among what is painted into the same layer
# (Layer.composite_order), asked POLYMORPHICALLY (responds_to?) - not by type-checking WindowPanel/LayerBox. So
# (1) overlapping panels order by z_index, and (2) ANY widget that opts into the capability participates.

# A minimal custom layer-owning widget that declares compositing_z_index — a type
# the renderer never heard of. Under is_a?(WindowPanel/LayerBox/Popup) its layer
# would be treated as root (Int32::MIN) and composite BELOW panels.
class ZProbe < CrymbleUI::Widget
  include CrymbleUI::LayerOwner
  include CrymbleUI::PrimitiveBuilder

  def initialize(@px : Float64, @py : Float64, @pw : Float64, @ph : Float64,
                 @z : Int32, @fill : CrymbleUI::Color, id : String? = nil)
    super(id: id)
    @internal_layer = CrymbleUI::Layer.new("zprobe_#{id}", CrymbleUI::Rect.zero,
      z_index: @z, background_color: CrymbleUI::Color.new(0, 0, 0, 0), owner_widget: self)
  end

  def compositing_z_index : Int32
    @z
  end

  def compute_bounds_for_layer(layer : CrymbleUI::Layer) : CrymbleUI::Rect
    @bounds
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@pw, @ph)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(@px, @py, @pw, @ph)
    if l = @internal_layer
      l.z_index = @z
      l.widgets.clear
      l.widgets << self
    end
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @fill) }
  end
end

private def render(window) : CrymbleUI::Testing::TestRenderer
  r = CrymbleUI::Testing::TestRenderer.new(400, 400)
  app = TestApp.new
  app.root_widget = window
  app.build_tree
  window.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 400.0)), CrymbleUI::Vec2.zero)
  r.settle_rendering(app)
  r
end

describe "compositing z-order" do
  it "overlapping WindowPanels order by z_index (behaviour-preserving)" do
    red = CrymbleUI::Color.new(200, 0, 0, 255)
    blue = CrymbleUI::Color.new(0, 0, 200, 255)
    red.should_not eq blue
    # Both tree orders: with the higher-z panel added FIRST, tree order alone would put the low one on top, so
    # only its z_index can bring it in front.
    [true, false].each do |high_first|
      window = CrymbleUI::Window.new("Test", 400, 400)
      low = CrymbleUI::WindowPanel.new("low", 20.0, 20.0, 200.0, 200.0)
      low.background_color = red
      low.z_index = 0
      high = CrymbleUI::WindowPanel.new("high", 120.0, 120.0, 200.0, 200.0)
      high.background_color = blue
      high.z_index = 10
      if high_first
        window.add_child(high); window.add_child(low)
      else
        window.add_child(low); window.add_child(high)
      end
      r = render(window)
      # Each panel shows alone where the other does not reach
      r.backend.get_pixel(60, 100).should eq red
      r.backend.get_pixel(280, 280).should eq blue
      # Overlap interior (both panels' content areas cover (180,180), below both title bars): higher z on top
      {high_first, r.backend.get_pixel(180, 180)}.should eq({high_first, blue})
    end
  end

  it "a CUSTOM widget opting into compositing_z_index composites above a panel (inversion proof)" do
    window = CrymbleUI::Window.new("Test", 400, 400)
    panel = CrymbleUI::WindowPanel.new("p", 20.0, 20.0, 200.0, 200.0)
    panel.background_color = CrymbleUI::Color.new(0, 0, 200, 255) # blue
    panel.z_index = 10
    probe = ZProbe.new(120.0, 120.0, 150.0, 150.0, 9999, CrymbleUI::Color.new(0, 200, 0, 255), id: "probe") # green, z above the panel
    window.add_child(panel); window.add_child(probe)
    r = render(window)
    # At the overlap (180,180), the custom widget (z 9999) must be ON TOP — green, not the
    # panel's blue. Under is_a?(WindowPanel) the probe would be root (Int32::MIN) → BELOW → blue.
    p = r.backend.get_pixel(180, 180).not_nil!
    {p.r, p.g, p.b}.should eq({0, 200, 0})
  end
end
