require "../spec_helper"
require "../../src/testing/test_renderer"

# Widget that only fills TOP HALF of its bounds - bottom half shows background
class PartialBox < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  reactive_property color : CrymbleUI::Color
  reactive_property fixed_width : Float64
  reactive_property fixed_height : Float64

  def initialize(color : CrymbleUI::Color, fixed_width : Float64, fixed_height : Float64, id : String? = nil)
    @color = CrymbleUI::Source(CrymbleUI::Color).new(color)
    @fixed_width = CrymbleUI::Source(Float64).new(fixed_width)
    @fixed_height = CrymbleUI::Source(Float64).new(fixed_height)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(fixed_width, fixed_height)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @state = CrymbleUI::WidgetState::Clean
    mark_needs_render
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    half = (bounds.height / 2).to_i.to_f64
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, half), color) }
  end
end

# App that rebuilds with different box height (triggers reconcile path). `in_scroll` puts the box in a ScrollView
# inside the panel: while a ScrollView's content layer kept per-widget textures (since removed), that fixture was the
# one that reached the bug's path - a background memorized at the old size; repainting damage like a panel, it asks the
# same question there (a grow inside scrolled content shows as a fresh render does).
class GrowingBoxApp < CrymbleUI::App
  property box_height : Float64 = 20.0
  property in_scroll = false

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Test", 400, 300)
    panel = CrymbleUI::WindowPanel.new("Panel", 70.0, 70.0, 150.0, 100.0, id: "panel")
    box = PartialBox.new(CrymbleUI::Color.new(0_u8, 0_u8, 255_u8, 255_u8), 80.0, @box_height, id: "box")
    if in_scroll
      panel.add_child(CrymbleUI::ScrollView.new(max_height: 60.0, id: "sv").tap(&.set_content(box)))
    else
      panel.add_child(box)
    end
    window.add_child(panel)
    window
  end
end

private def grown_box_rows(in_scroll : Bool, grow : Bool) : {Array(Array(CrymbleUI::Color)), CrymbleUI::Widget, CrymbleUI::Testing::TestRenderer}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = GrowingBoxApp.new
  app.in_scroll = in_scroll
  app.box_height = 22.0 unless grow # the fresh render: built at 22 px from the start
  app.build_tree
  renderer.settle_rendering(app)
  if grow
    if in_scroll # instrument: the box showed at 20 px on the ScrollView's content layer before it grew
      old_box = app.root.not_nil!.find_by_id("box").not_nil!
      old_box.painting_layer.should be(app.root.not_nil!.find_by_id("sv").as(CrymbleUI::ScrollView).content_layer)
      shown = shown_pixels(old_box)
      shown.size.should eq(20)
      shown[5].count(CrymbleUI::Color.new(0_u8, 0_u8, 255_u8, 255_u8)).should eq(80)
    end
    app.box_height = 22.0
    app.rebuild
    renderer.settle_rendering(app)
  end
  box = app.root.not_nil!.find_by_id("box").not_nil!
  {shown_pixels(box), box, renderer}
end

# Bug (of the old per-widget texture path): when a widget's size changed via rebuild, reconcile
# carried its old memorized background (wrong size) to the new widget; blitting the smaller
# background into the larger widget surface left uninitialized rows → transparent pixels.
# Judged on pixels against a fresh render.
describe "Reconcile size mismatch" do
  {false, true}.each do |in_scroll|
    it "shows a box grown via rebuild as a fresh render does#{in_scroll ? " (in a ScrollView: textures)" : ""}" do
      rows, box, renderer = grown_box_rows(in_scroll, grow: true)
      fresh, _, _ = grown_box_rows(in_scroll, grow: false)
      blue = CrymbleUI::Color.new(0_u8, 0_u8, 255_u8, 255_u8)
      rows.size.should eq(22)           # instrument: the box grew and shows whole
      rows[5].count(blue).should eq(80) # instrument: its own fill, in the top half
      # The grown row shows its layer's background (a ScrollView's layer is transparent, composited over the panel)
      rows[20].all?(&.==(box.painting_layer.not_nil!.background_color)).should be_true, "grown row: #{rows[20].uniq}"
      rows.should eq(fresh)
      b = box.viewport_bounds # ...and the window shows no transparent pixel there
      (b.x.to_i...(b.x + b.width).to_i).each { |x| renderer.backend.get_pixel(x, (b.y + 20).to_i).not_nil!.a.should eq(255) }
    end
  end

  it "should not leave transparent pixels when widget grows via rebuild" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = GrowingBoxApp.new

    # Initial render with 20px box
    app.build_tree
    renderer.render_frame(app)
    renderer.settle_rendering(app)

    # Rebuild with 22px box (reconcile copies 20px background to 22px widget)
    app.box_height = 22.0
    app.rebuild
    renderer.render_frame(app)
    renderer.settle_rendering(app)

    # Check layer pixel in grown area (row 20 of 22px widget)
    panel = app.root.not_nil!.find_by_id("panel").as(CrymbleUI::WindowPanel)
    layer_backend = panel.layer.not_nil!.backend.as(CrymbleUI::Testing::TestRenderBackend)

    # Box at layer-local (8, 38), grown area at widget row 20 → layer y = 38 + 20 = 58
    pixel = layer_backend.get_pixel(18, 58)
    pixel.should_not be_nil
    pixel.not_nil!.a.should eq(255), "Layer has transparent pixel at (18, 58) - reconcile size mismatch bug!"
  end
end
