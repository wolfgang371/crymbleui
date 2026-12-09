require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/virtual_matrix"

# A widget standing on a discarded LAYER must have its backends released.
#
# It exists because of how the backend leak (16 panels, 160 textures per open/close cycle) evaded
# us: a layer-hosted widget falls through BOTH teardown nets. It is not in
# any parent's @children, so dispose_subtree cannot reach it (VirtualMatrix cells live in
# layer.widgets); and Layer.cleanup_orphaned_layers released only the layer's OWN surface, leaving
# every per-widget surface standing on it stranded. Under SFML those are driver-side textures the
# collector cannot see, so the process just grew — 16 panels leaked 160 textures per open/close
# cycle with the floor rising monotonically and never returning.
#
# Headless cannot reproduce the memory symptom at all (a TestRenderBackend's payload is an ordinary
# Crystal array the collector reclaims by itself, which is exactly why several headless-derived fix
# attempts measured as no-ops). So this asserts the STRUCTURAL fact underneath the symptom —
# "release was called on the discarded widget's backends" — which is deterministic, fast, and true
# on both backends. spec/autotest/ledger_parity_autotest.cr (its dispose cycle) is the witness that
# release actually destroys the driver texture.

private class ReleaseCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(
      constraints.max_width.finite? ? constraints.max_width : 80.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  # Must paint something: a widget with no primitives is skipped by the renderer and never gets a
  # backend, which would make the assertions below vacuous.
  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height),
        CrymbleUI::Color.new(30, 90, 160, 255))
    end
  end
end

private class ReleaseAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  # Every cell a ScrollView over taller content (three ReleaseCells): a layer-hosted widget that owns a layer of its
  # own - its SCROLLBAR layer, with a surface of its own. Many scroll views per grid.
  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    sv = CrymbleUI::ScrollView.new(max_height: 14.0)
    sv.set_content(CrymbleUI::VStack.new(spacing: 0.0).tap { |v| 3.times { v.add_child(ReleaseCell.new) } })
    sv
  end

  # Row 0 and column 0 last in scroll order: a sticky header row and column (cells on the bands as well as the
  # content).
  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...12).to_a + [0], (1...4).to_a + [0]}
  end
end

private class LayerHostApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  property panels = 1

  def build : CrymbleUI::Widget
    n = @panels
    window("LayerHosted", 500, 400) do
      vstack do
        n.times do |i|
          window_panel("P#{i}", x: 10.0, y: 10.0, width: 300.0, height: 200.0, id: "p#{i}") do
            widget(CrymbleUI::VirtualMatrix.new(ReleaseAdapter.new, id: "m#{i}"))
          end
        end
      end
    end
  end
end

# The LAYER surfaces under `root`: every active layer's buffer, and each layer-hosted ScrollView cell's scrollbar
# layer's. `bars` collects the cells' scrollbar layer surfaces alone.
private def layer_surfaces(root : CrymbleUI::Widget, bars = [] of CrymbleUI::RenderBackend) : Array(CrymbleUI::RenderBackend)
  found = [] of CrymbleUI::RenderBackend
  CrymbleUI::Layer.active_layers(root).each do |layer|
    layer.backend.try { |b| found << b unless found.any?(&.same?(b)) }
    layer.widgets.each do |w|
      next unless w.is_a?(CrymbleUI::ScrollView) && w.parent.is_a?(CrymbleUI::VirtualMatrix)
      w.scrollbar_layer.try(&.backend).try do |b|
        found << b unless found.any?(&.same?(b))
        bars << b unless bars.any?(&.same?(b))
      end
    end
  end
  found
end

describe "layer-hosted backend release" do
  # The same discard asked of the LAYER buffers: the panel's layer, the grid's layers and each scroll-view cell's
  # scrollbar layer give up their surfaces when the panel leaves the tree.
  it "releases the layer surfaces - the cells' scrollbar layers' among them - of a panel that is discarded" do
    app = LayerHostApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(500, 400)
    renderer.settle_rendering(app)

    bars = [] of CrymbleUI::RenderBackend
    held = layer_surfaces(app.root.not_nil!, bars)
    (bars.size > 5).should be_true # instrument: several scroll-view cells' scrollbar layers hold a surface...
    (held.size > bars.size).should be_true # ...beside the window's, the panel's and the grid's own layers
    held.none?(&.disposed?).should be_true # instrument: all live before the drop
    panel = app.find("p0").not_nil!
    panel_surfaces = [] of CrymbleUI::RenderBackend
    panel.each_layer_in_subtree { |l| l.backend.try { |b| panel_surfaces << b } }
    (panel_surfaces.size >= 2).should be_true # instrument: the panel's own layers have buffers

    app.panels = 0
    app.request_rebuild
    renderer.settle_rendering(app)

    bars.all?(&.disposed?).should be_true # each cell's scrollbar layer released its buffer
    panel_surfaces.all?(&.disposed?).should be_true # the panel's layers released theirs
    live = layer_surfaces(app.root.not_nil!)
    live.should_not be_empty # instrument: the window still has a buffer
    leaked = held.reject { |b| b.disposed? || live.any?(&.same?(b)) }
    leaked.should be_empty, "#{leaked.size} of #{held.size} layer surfaces left the tree unreleased"
  end

  it "leaves the layer surfaces of a panel that SURVIVES the rebuild untouched" do
    app = LayerHostApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(500, 400)
    renderer.settle_rendering(app)

    app.request_rebuild
    renderer.settle_rendering(app)

    bars = [] of CrymbleUI::RenderBackend
    live = layer_surfaces(app.root.not_nil!, bars)
    (bars.size > 5).should be_true # instrument: the live scroll-view cells' scrollbar layers hold surfaces
    live.count(&.disposed?).should eq(0),
      "the sweep disposed a layer surface the LIVE tree still holds - next draw reads freed memory"
  end
end
