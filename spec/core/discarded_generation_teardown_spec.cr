require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/surface_leaks"
require "../../src/testing/configurable_matrix_adapter"

# A discarded widget generation must be UNLINKED, not merely dropped.
#
# Boehm scans conservatively: one stale word that happens to look like a pointer pins one node,
# and because a widget generation is a densely-linked graph (parent <-> children, and every
# rendered widget holds multi-megabyte backends), that single false positive keeps the WHOLE
# generation — and all its textures — alive. Measured on the embrace app: a discarded generation
# held 522 live backends; breaking the links released 330 of them (63%) in one collection.
#
# So teardown is not about "helping the GC" in general — it is about making a false positive
# cost ONE node instead of half a gigabyte. `dispose_subtree` already runs on the discarded root
# on every rebuild (App#rebuild); this pins that it also severs the graph and drops the
# generation's backend references.
#
# It releases the PAYLOAD too, not just the reference. That was safe only because `copy_state_from`
# TRANSFERRED a widget's memorized background to the reconciled widget instead of copying it (the
# per-widget texture path, which no layer takes now): a surface still present on a discarded widget
# was provably unshared. While both sides held the same object this was NOT safe, and the
# resulting "release references only" policy is what left every discarded texture resident under
# SFML — see spec/core/layer_hosted_backend_release_spec.cr for the other half of that leak.

private class TeardownApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("Teardown", 400, 300) do
      # With scroll views: the case is the layer surfaces a discarded generation holds - every layer repaints damage
      # into its own buffer, and no widget holds one. Several scroll views (each with its SCROLLBAR layer), and a grid
      # beside them (a tree that holds layers of every kind).
      vstack do
        4.times { |i| combo_box(items: ["a", "b"], width: 120.0, id: "c#{i}") { |_i, _v| } }
        3.times do |i|
          scroll_view(id: "sv#{i}", max_height: 30.0) { vstack { 6.times { |j| button("Item #{j}") { } } } }
        end
        widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 20, 4, 1, 1), id: "grid"))
      end
    end
  end
end

private def each_widget(w : CrymbleUI::Widget, &block : CrymbleUI::Widget ->)
  block.call(w)
  w.children.each { |c| each_widget(c, &block) }
end

describe "discarded generation teardown" do
  # The same rebuild asked of the LAYER buffers (each a layer surface, whichever path paints it): every surface a
  # layer of the discarded generation held is either carried into the live tree or released - none left behind,
  # reachable from nothing - and the live tree's layers draw on live surfaces.
  it "leaves no layer surface of the discarded generation stranded" do
    CrymbleUI::Testing::TestRenderBackend.census_start
    app = TeardownApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)

    old_root = app.root.not_nil!
    old = [] of CrymbleUI::RenderBackend
    bars = [] of CrymbleUI::RenderBackend
    old_root.each_layer_in_subtree do |l|
      l.backend.try { |b| old << b unless old.any?(&.same?(b)) }
    end
    each_widget(old_root) do |w|
      w.as?(CrymbleUI::ScrollView).try(&.scrollbar_layer).try(&.backend).try { |b| bars << b }
    end
    (bars.size >= 3).should be_true # instrument: several scroll views' scrollbar layers hold a surface
    bars.all? { |b| old.any?(&.same?(b)) }.should be_true # ...among the generation's layer surfaces
    old.none?(&.disposed?).should be_true # instrument: all live before the rebuild

    app.request_rebuild
    renderer.settle_rendering(app)

    live_root = app.root.not_nil!
    live_root.should_not be(old_root) # instrument: a new generation
    old_root.children.should be_empty  # the discarded root is severed
    live = CrymbleUI::Testing::SurfaceLeaks.reachable(live_root, renderer, app)
    stranded = old.reject { |b| b.disposed? || live.includes?(b.object_id) }
    stranded.should be_empty, "#{stranded.size} of #{old.size} layer surfaces of the discarded generation stranded"
    CrymbleUI::Testing::SurfaceLeaks.stranded(live_root, renderer, CrymbleUI::Testing::TestRenderBackend.census_take, app)
      .select { |b| old.any?(&.same?(b)) }.should be_empty
    CrymbleUI::Testing::SurfaceLeaks.disposed_live(live_root, renderer, app).should be_empty
    live_bars = [] of CrymbleUI::RenderBackend
    each_widget(live_root) do |w|
      w.as?(CrymbleUI::ScrollView).try(&.scrollbar_layer).try(&.backend).try { |b| live_bars << b }
    end
    (live_bars.size >= 3).should be_true # the live generation's scroll views draw their bars on live layer surfaces
    live_bars.none?(&.disposed?).should be_true
  end

  # The links, whatever the layers paint with (kept from the widget-texture examples removed in arc 2d, whose texture
  # halves went false): the discarded generation is severed DOWNWARD - one conservatively retained node would pin it
  # all - while a descendant keeps its @parent (a migrated overlay, an open popup surviving a rebuild, reaches the LIVE
  # window through a chain of old-tree widgets: spec/widgets/combo_box_reconcile_focus_spec.cr); the live tree is
  # untouched by the teardown - its root has children and every child still knows its parent.
  it "severs the discarded generation downward only, and leaves the live tree linked" do
    app = TeardownApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)
    old_root = app.root.not_nil!
    deep = nil.as(CrymbleUI::Widget?)
    each_widget(old_root) { |w| deep ||= w if w.is_a?(CrymbleUI::ScrollView) }
    deep.should_not be_nil # instrument: a descendant several levels down

    app.request_rebuild
    renderer.settle_rendering(app)

    old_root.children.should be_empty
    deep.not_nil!.parent.should_not be_nil
    live_root = app.root.not_nil!
    live_root.should_not be(old_root) # instrument: a new generation
    live_root.children.should_not be_empty
    each_widget(live_root) { |w| w.children.each { |c| c.parent.should be(w) } }
  end
end
