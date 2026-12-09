require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/surface_leaks"
require "../../src/testing/configurable_matrix_adapter"

# A RENDER SURFACE THE TREE DROPS IS RELEASED, whichever path drops it. Under SFML a surface is a driver-side
# RenderTexture the collector cannot see, so one that is dropped without `dispose` is gone for the session - and a
# zoom step dropped every texture on screen, a far grid scroll every cell texture, a recovered frame the whole
# working set. Asked the general way (the census, unreachable but unreleased), each path in turn, on one app holding
# every kind of owner: a combo popup, a drag chip, tabs over a ScrollView and a tree, a grid with sticky headers.
# Every example also asks the reverse - nothing the live tree still reaches was released - and that no frame raised.

# A widget that raises once while armed - a frame exception for the recovery path to recover from.
class BrdBomb < CrymbleUI::Widget
  class_property armed = false

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(60.0, 16.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    if BrdBomb.armed
      BrdBomb.armed = false
      raise "armed"
    end
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height),
      CrymbleUI::Color.new(200, 60, 60, 255)).as(CrymbleUI::DrawPrimitive)]
  end
end

# A grid whose every cell is a ScrollView over taller content: each cell's scroll view paints its bar on its own
# scrollbar layer - the layer surfaces the cell examples below are about. Row 0 and column 0 are sticky (the scroll order's tail).
class BrdScrollCellAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...300).to_a + [0], (1...3).to_a + [0]}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    sv = CrymbleUI::ScrollView.new(max_height: 14.0)
    sv.set_content(CrymbleUI::VStack.new(spacing: 0.0).tap { |v| 3.times { |i| v.add_child(CrymbleUI::Text.new("#{row}.#{col}.#{i}")) } })
    sv
  end
end

class BrdApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("Release", 1000, 900) do
      window_panel("A", x: 10.0, y: 10.0, width: 440.0, height: 300.0, id: "pa") do
        vstack(spacing: 4.0) do
          hstack(spacing: 6.0) do
            combo_box(items: ["alpha", "beta", "gamma"], width: 120.0, id: "combo") { |_i, _v| }
            widget(BrdBomb.new(id: "bomb"))
            widget(CrymbleUI::DraggableBox.new(CrymbleUI::TextDragData.new("x"), id: "chip").tap(&.add_child(CrymbleUI::Text.new("chip"))))
          end
          tabs(id: "tabs") do
            tab("one") do
              scroll_view(id: "sv", max_height: 120.0) do
                vstack(spacing: 2.0) { 40.times { |i| button("Button #{i}", id: "b#{i}") { } } }
              end
            end
            tab("two") do # scroll views and a grid among the tree's leaves: every layer kind, each with a surface of
              # its own (the scroll views' SCROLLBAR layers among them); no widget holds one
              tree_node("node", expanded: true, id: "tree") do
                2.times { |i| button("Leaf #{i}", id: "t#{i}") { } }
                3.times do |i|
                  scroll_view(id: "tsv#{i}", max_height: 30.0) { vstack(spacing: 2.0) { 6.times { |j| button("Item #{j}") { } } } }
                end
                widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 60, 3, 1, 1), id: "tgrid"))
              end
            end
          end
        end
      end
      window_panel("G", x: 460.0, y: 10.0, width: 420.0, height: 300.0, id: "pg") do
        widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 400, 10, 1, 1), id: "grid"))
      end
      window_panel("S", x: 10.0, y: 330.0, width: 440.0, height: 300.0, id: "ps") do
        widget(CrymbleUI::VirtualMatrix.new(BrdScrollCellAdapter.new, id: "sgrid"))
      end
    end
  end
end

# The fixture, settled, with the census recording since before the first build - a surface the act drops was made
# before the act.
private def brd_fixture : {BrdApp, CrymbleUI::Testing::TestRenderer}
  CrymbleUI::FontSizing.reset_zoom
  BrdBomb.armed = false
  CrymbleUI::Testing::TestRenderBackend.census_start
  app = BrdApp.new
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(1000, 900)
  renderer.settle_rendering(app)
  {app, renderer}
end

private def brd_find(app : BrdApp, id : String) : CrymbleUI::Widget
  app.root.not_nil!.find_by_id(id) || app.root.not_nil!.as(CrymbleUI::Window).overlays.compact_map(&.find_by_id(id)).first
end

private def brd_click(app : BrdApp, renderer, id : String) : Nil
  at = brd_find(app, id).viewport_bounds.center
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
  renderer.settle_rendering(app)
end

# Runs `act` and judges every surface the fixture ever made. `swallowed`: the frame exceptions the act is meant to
# raise (the recovery path's own); any other is a failure the renderer recovered from and must not hide. Returns
# the surfaces the act dropped from the tree (object ids), for an example to ask which kinds were among them.
# `min_dropped`: how many surfaces the act must drop at least (the instrument); 0 for an act that may replace none.
private def brd_release(app : BrdApp, renderer, swallowed = 0, min_dropped = 1, &act) : Set(UInt64)
  before = CrymbleUI::Testing::SurfaceLeaks.reachable(app.root.not_nil!, renderer, app)
  caught = renderer.exceptions_caught
  if swallowed > 0 # the act and the frames it leaves to settle swallow exactly these, as declared
    CrymbleUI::Testing::TestRenderer.expect_swallowed(swallowed, /armed/) do
      yield
      renderer.settle_rendering(app)
    end
  else
    yield
    renderer.settle_rendering(app)
  end
  (renderer.exceptions_caught - caught).should eq(swallowed)
  root = app.root.not_nil!
  after = CrymbleUI::Testing::SurfaceLeaks.reachable(root, renderer, app)
  created = CrymbleUI::Testing::TestRenderBackend.census_take
  ((before - after).size >= min_dropped).should be_true # instrument: the act dropped surfaces the tree held
  (after.size > 5).should be_true     # ...and the tree holds surfaces again (the reverse check is not vacuous)
  stranded = CrymbleUI::Testing::SurfaceLeaks.stranded(root, renderer, created, app)
  stranded.should be_empty, "#{stranded.size} of #{created.size} surfaces dropped unreleased: " \
                            "#{stranded.first(6).map { |b| "#{b.width}x#{b.height}" }.join(", ")}"
  CrymbleUI::Testing::SurfaceLeaks.disposed_live(root, renderer, app).should be_empty
  before - after
end

# The LAYER surfaces of ScrollViews' scrollbar layers under `root` (each one's scrollbar_layer.backend)
private def brd_scrollbar_surfaces(root : CrymbleUI::Widget, into = [] of CrymbleUI::RenderBackend) : Array(CrymbleUI::RenderBackend)
  if root.is_a?(CrymbleUI::ScrollView)
    root.scrollbar_layer.try(&.backend).try { |b| into << b }
  end
  root.children.each { |c| brd_scrollbar_surfaces(c, into) }
  into
end

describe "a backend setter" do
  it "releases what it replaces, and nothing when the same surface is assigned again" do
    layer = CrymbleUI::Layer.new("brd_unit", CrymbleUI::Rect.new(0.0, 0.0, 4.0, 4.0))
    first, second = Array.new(2) { CrymbleUI::Testing::TestRenderBackend.new(4, 4) }
    # (what is asked here is the release itself)
    layer.backend = first
    layer.backend = first
    first.disposed?.should be_false
    layer.backend.should be(first) # the same surface assigned again: kept, not replaced
    layer.backend = second
    first.disposed?.should be_true
    layer.backend.should be(second)
    layer.backend = nil
    second.disposed?.should be_true
    layer.unregister
  end
end

describe "a render surface the tree drops" do
  after_each { CrymbleUI::FontSizing.reset_zoom }

  it "is released by a zoom step, an open popup and a scrolled grid included" do
    app, renderer = brd_fixture
    brd_click(app, renderer, "combo")
    app.root.not_nil!.as(CrymbleUI::Window).overlays.should_not be_empty # instrument: the popup is open
    brd_find(app, "grid").as(CrymbleUI::VirtualMatrix).scroll_offset = CrymbleUI::Vec2.new(0.0, 900.0)
    renderer.settle_rendering(app)
    brd_release(app, renderer) { CrymbleUI::FontSizing.zoom_in }
  end

  it "is released by a zoom step in the middle of a drag" do
    app, renderer = brd_fixture
    chip = brd_find(app, "chip")
    from = chip.viewport_bounds.center
    app.drag_manager.begin_drag_tracking(chip, from)
    app.drag_manager.update_drag(from + CrymbleUI::Vec2.new(60.0, 40.0), app.root.not_nil!)
    renderer.settle_rendering(app)
    app.drag_manager.dragging?.should be_true # instrument: a drag with its ghost is under way
    brd_release(app, renderer) { CrymbleUI::FontSizing.zoom_in }
  end

  it "is released by frame-exception recovery, three times over, with a grid scroll pending" do
    app, renderer = brd_fixture
    grid = brd_find(app, "grid").as(CrymbleUI::VirtualMatrix)
    brd_release(app, renderer, swallowed: 3) do
      3.times do |i|
        grid.scroll_offset = CrymbleUI::Vec2.new(0.0, 40.0 * (i + 1)) # the bands and the content to place and repaint
        BrdBomb.armed = true
        brd_find(app, "bomb").mark_needs_render
        made = CrymbleUI::Testing::TestRenderBackend.census_size
        renderer.render_frame(app) # raises inside the frame; recovery resets
        BrdBomb.armed.should be_false # instrument: the bomb went off
        renderer.settle_rendering(app)
        (CrymbleUI::Testing::TestRenderBackend.census_size > made).should be_true # instrument: it re-rendered
      end
    end
  end

  # Recovery is a full reset: a surface the frame that raised left half-drawn could be anywhere - an owned layer (a
  # grid's sticky bands, a ScrollView's bars), a cell a layer hosts, an overlay - and so could a record describing
  # a buffer that is gone (a damage layer's record of what its buffer holds). Asked right after the reset, before
  # anything renders again.
  it "leaves no surface and no record of a buffer of the frame that raised" do
    app, renderer = brd_fixture
    brd_click(app, renderer, "combo") # an overlay with surfaces
    grid = brd_find(app, "grid").as(CrymbleUI::VirtualMatrix)
    grid.scroll_offset = CrymbleUI::Vec2.new(0.0, 80.0) # a scroll pending: the bands and the content to place
    root = app.root.not_nil!
    layers = CrymbleUI::Layer.active_layers(root)
    sv = grid.content_scroll_view.not_nil!
    [sv.sticky_row_layer, sv.sticky_col_layer].all? { |l| l.try(&.backend) }.should be_true # instrument: band buffers
    layers.any?(&.damage_record).should be_true # instrument: layers describe what their buffers hold
    (CrymbleUI::Testing::SurfaceLeaks.reachable(root, renderer, app).size > 20).should be_true # instrument
    app.reset_all_caches
    CrymbleUI::Testing::SurfaceLeaks.reachable(root, renderer, app).should eq(Set{renderer.backend.object_id})
    layers.none?(&.damage_record).should be_true # no record outlives its buffer
    renderer.settle_rendering(app)
    CrymbleUI::Testing::TestRenderBackend.census_take
  end

  it "is released by frame-exception recovery in the middle of a drag, the drag's own layers included" do
    app, renderer = brd_fixture
    chip = brd_find(app, "chip")
    from = chip.viewport_bounds.center
    app.drag_manager.begin_drag_tracking(chip, from)
    app.drag_manager.update_drag(from + CrymbleUI::Vec2.new(60.0, 40.0), app.root.not_nil!)
    renderer.settle_rendering(app)
    ghost = app.drag_manager.ghost_layer.try(&.backend).should_not be_nil # instrument: the ghost has a surface
    brd_release(app, renderer, swallowed: 1) do
      BrdBomb.armed = true
      brd_find(app, "bomb").mark_needs_render
      renderer.render_frame(app)
    end
    app.drag_manager.dragging?.should be_false # recovery cancels the drag...
    ghost.disposed?.should be_true             # ...and its ghost's surface goes with it
  end

  # A grid's full recenter, asked of the LAYER buffers (a layer that repaints damage drops no surface at all): the
  # content layer keeps its surface - a recenter moves or repaints its buffer, it does not replace it - and nothing
  # the frames made is stranded.
  it "strands no surface across a grid's full recenter, the content layer keeping its buffer" do
    app, renderer = brd_fixture
    grid = brd_find(app, "grid").as(CrymbleUI::VirtualMatrix)
    content = grid.content_layer.not_nil!.backend.not_nil!
    recenters = 0
    brd_release(app, renderer, min_dropped: 0) do
      [3000.0, 6000.0, 9000.0].each do |y|
        grid.scroll_offset = CrymbleUI::Vec2.new(0.0, y)
        CrymbleUI::LayerRenderer.reset_frame_counters
        renderer.render_frame(app)
        recenters += CrymbleUI::LayerRenderer::FrameCounters.frame_full_recenter_count
      end
    end
    (recenters > 0).should be_true # instrument: the buffer recentred with no overlap
    grid.content_layer.not_nil!.backend.should be(content) # the same surface...
    content.disposed?.should be_false                      # ...live
    (grid.scroll_offset.y > 8000.0).should be_true          # instrument: the grid followed the scroll
  end

  # The same cells asked of their scrollbar LAYERS' surfaces (each cell's scroll view owns a scrollbar layer; its
  # buffer is a layer surface whichever path paints it): a cell that scrolls out releases its layer's surface.
  it "releases the scrollbar layer surfaces of a grid's scroll-view cells that scroll out of it" do
    app, renderer = brd_fixture
    grid = brd_find(app, "sgrid").as(CrymbleUI::VirtualMatrix)
    b = grid.viewport_bounds
    at = CrymbleUI::Vec2.new(b.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, b.y + b.height / 2.0) # the grid's bar
    surfaced = ->{ grid.active_cells.select { |key, cell| key[0] > 0 && !brd_scrollbar_surfaces(cell).empty? } }
    3.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at); renderer.render_frame(app) }
    (surfaced.call.size > 5).should be_true # instrument: several scroll-view cells hold a scrollbar layer surface
    key, first = surfaced.call.min_by { |key, _cell| key[0] } # the top-most: the first to leave
    first.should be_a(CrymbleUI::ScrollView)                 # instrument: a scroll view...
    surface = first.as(CrymbleUI::ScrollView).scrollbar_layer.not_nil!.backend.not_nil! # ...whose scrollbar layer has a buffer
    dropped = brd_release(app, renderer) do
      10.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at); renderer.render_frame(app) }
      (grid.scroll_offset.y > 200.0).should be_true                 # instrument: the wheel scrolled the grid
      first.parent.should be_nil                                    # the cell left the grid...
      grid.active_cells.values.none?(&.same?(first)).should be_true # ...not rebound to another cell
      grid.active_cells[key]?.should be_nil                         # ...and its own cell is gone from the window
      surface.disposed?.should be_true                              # the cell that left released its layer's buffer
      2.times do
        30.times { |i| grid.scroll_offset = CrymbleUI::Vec2.new(0.0, i * 40.0); renderer.render_frame(app) }
        30.times { |i| grid.scroll_offset = CrymbleUI::Vec2.new(0.0, (29 - i) * 40.0); renderer.render_frame(app) }
      end
    end
    dropped.includes?(surface.object_id).should be_true # a scrollbar layer's surface among the dropped
  end

  it "is released when a layer is reallocated, its pixels carried over" do
    app, renderer = brd_fixture
    kept = 0
    brd_release(app, renderer) do
      grid_surface = brd_find(app, "grid").as(CrymbleUI::VirtualMatrix).content_layer.not_nil!.backend.not_nil!
      {"pa", "pg"}.each do |id| # past the 20% / 50px over-allocation, as a user drags the panel's bottom edge
        panel = brd_find(app, id).as(CrymbleUI::WindowPanel)
        start = CrymbleUI::Vec2.new(panel.x + 200.0, panel.y + panel.height - 1.0)
        panel.on_mouse_down(start)
        5.times do |i|
          panel.on_mouse_move(start + CrymbleUI::Vec2.new(0.0, 100.0 * (i + 1)))
          CrymbleUI::LayerRenderer.reset_frame_counters
          renderer.render_frame(app)
          kept += CrymbleUI::LayerRenderer::FrameCounters.frame_realloc_kept_count
        end
        panel.on_mouse_up(start + CrymbleUI::Vec2.new(0.0, 500.0))
        renderer.settle_rendering(app)
      end
      grid_surface.disposed?.should be_true # the grid's cell buffer outgrew its surface: a bigger one replaced it
    end
    (kept > 0).should be_true # instrument: a realloc with an old surface ran
  end

  # A far scroll recenters the content buffer in the same frame that repaints the sticky bands: whatever the bands
  # repaint from (a damage band's record), that frame must still show the headers a fresh render at the same scroll
  # shows.
  it "shows the headers of a fresh render in the frame a far scroll recenters the content" do
    app, renderer = brd_fixture
    grid = brd_find(app, "grid").as(CrymbleUI::VirtualMatrix)
    grid.scroll_offset = CrymbleUI::Vec2.new(37.0, 120.0)
    renderer.settle_rendering(app)
    caught = renderer.exceptions_caught
    grid.scroll_offset = CrymbleUI::Vec2.new(37.0, 6000.0)
    sv = grid.content_scroll_view.not_nil!
    CrymbleUI::LayerRenderer.reset_frame_counters
    renderer.render_frame(app)
    CrymbleUI::LayerRenderer::FrameCounters.frame_full_recenter_count.should be > 0 # instrument: the recenter ran in that frame...
    CrymbleUI::LayerRenderer.rendered_layer_ids.should contain(sv.sticky_col_layer.not_nil!.id) # ...and the row headers' band repainted in it
    renderer.exceptions_caught.should eq(caught)
    CrymbleUI::Testing::TestRenderBackend.census_take

    fresh_app, fresh = brd_fixture
    fresh_grid = brd_find(fresh_app, "grid").as(CrymbleUI::VirtualMatrix)
    fresh_grid.scroll_offset = grid.scroll_offset
    fresh.settle_rendering(fresh_app)
    fsv = fresh_grid.content_scroll_view.not_nil! # then every layer of the fresh grid cleared and rendered whole
    {fresh_grid.content_layer, fresh_grid.cursor_overlay_layer, fsv.content_layer, fsv.sticky_row_layer,
     fsv.sticky_col_layer, fsv.sticky_corner_layer}.each { |l| l.try(&.mark_needs_clear_and_render) }
    fresh.settle_rendering(fresh_app)
    CrymbleUI::Testing::TestRenderBackend.census_take

    band = grid.viewport_bounds
    left, top = band.x.to_i, band.y.to_i
    header_h = (grid.sticky_row_height_pixels + grid.ruler_row_height_pixels).to_i
    header_w = (grid.sticky_col_width_pixels + grid.ruler_col_width_pixels).to_i
    (left...(left + band.width).to_i).step(3).each do |x| # the header rows
      (top...(top + header_h)).each { |y| renderer.backend.get_pixel(x, y).should eq(fresh.backend.get_pixel(x, y)) }
    end
    (left...(left + header_w)).each do |x| # the header columns
      (top...(top + band.height).to_i).step(3).each { |y| renderer.backend.get_pixel(x, y).should eq(fresh.backend.get_pixel(x, y)) }
    end
  end

  # The same collapse and tab switch asked of the scroll views' scrollbar LAYER surfaces (a layer buffer, whichever
  # path paints it): a hidden scroll view keeps its layer (it may be shown again), and with it its buffer - live,
  # reachable from the tree, never stranded - and shown again it paints on that same buffer.
  it "strands no scrollbar layer surface when a tree collapses and a tab is switched away" do
    app, renderer = brd_fixture
    tabs = brd_find(app, "tabs").as(CrymbleUI::Tabs)
    tabs.active = 1
    renderer.settle_rendering(app)
    held = brd_scrollbar_surfaces(brd_find(app, "tree"))
    (held.size >= 3).should be_true # instrument: the tree's scroll views hold scrollbar layer surfaces
    root = app.root.not_nil!
    kept = ->{ CrymbleUI::Testing::SurfaceLeaks.reachable(root, renderer, app) }
    brd_release(app, renderer, min_dropped: 0) do
      brd_find(app, "tree").as(CrymbleUI::TreeNode).toggle # as its header click does
      renderer.settle_rendering(app)
      brd_find(app, "tree").as(CrymbleUI::TreeNode).expanded.should be_false # instrument: collapsed
      held.none?(&.disposed?).should be_true                  # the hidden scroll views' layers keep their buffers...
      held.all? { |b| kept.call.includes?(b.object_id) }.should be_true # ...reachable from the tree, not stranded
      brd_find(app, "tree").as(CrymbleUI::TreeNode).toggle
      renderer.settle_rendering(app)
      brd_scrollbar_surfaces(brd_find(app, "tree")).map(&.object_id).should eq(held.map(&.object_id)) # shown again: the same buffers
      tabs.active = 0
      renderer.settle_rendering(app)
      held.none?(&.disposed?).should be_true # the page switched away from keeps them too...
      held.all? { |b| kept.call.includes?(b.object_id) }.should be_true # ...reachable
    end
  end
end
