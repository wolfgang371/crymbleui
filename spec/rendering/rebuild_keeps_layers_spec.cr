require "../spec_helper"
require "../support/matrix_damage_support"
require "../../src/testing/surface_leaks"

# A DSL REBUILD WITH NOTHING CHANGED REPAINTS NOTHING THE WINDOW SHOWS. Every build makes new widget instances; each takes its
# predecessor's state - and its own layers: the window's content layer, a scroll view's bar and bands, a matrix's
# layers and its chrome scroll view's. A layer that does not carry over is a new buffer with no record: the frame after
# the rebuild repaints it whole (an Embrace cell edit repainted ~4.6 M px that way). Asserted over every clear the frames
# after a rebuild make where it meets what the window shows of its buffer (a matrix's off-screen margin may lose cells
# the scroll kept), and the surfaces made -
# with the window equal to a fresh build's and no frame swallowing an exception (a fix that painted nothing, or a
# recovery that released every layer, would otherwise pass).

# The sticky shape with a stickiness the app can switch
private class RklAdapter < Vmd::Adapter
  def sticky=(value : Int32) : Nil
    @sticky = value
  end
end

private class RklApp < CrymbleUI::App
  getter adapter : RklAdapter
  property label = "a line of text"
  property buttons = 30
  property rulers = true

  def initialize(@spec : Vmd::Spec)
    super()
    @adapter = RklAdapter.new(@spec.rows, @spec.cols, @spec.merges, @spec.sticky)
  end

  def build : CrymbleUI::Widget
    window("Keep", 1000, 700, id: "w") do
      vstack(spacing: 4.0) do
        text(@label, id: "label")
        scroll_view(id: "sv", max_height: 150.0) do # taller content than its viewport: a bar shows
          vstack(spacing: 2.0) { @buttons.times { |i| button("Button #{i}", id: "b#{i}") { } } }
        end
      end
      window_panel("P", 360.0, 40.0, 600.0, 460.0, id: "p") do
        widget(Vmd::Matrix.new(@adapter, id: "m").tap(&.show_rulers = @rulers))
      end
    end
  end

  def sv : CrymbleUI::ScrollView
    find("sv").not_nil!.as(CrymbleUI::ScrollView)
  end

  def matrix : CrymbleUI::VirtualMatrix
    find("m").not_nil!.as(CrymbleUI::VirtualMatrix)
  end

  def window : CrymbleUI::Window
    root.not_nil!.as(CrymbleUI::Window)
  end
end

private def rkl_app(spec : Vmd::Spec, sv_y : Float64, m_scroll : CrymbleUI::Vec2) : {RklApp, CrymbleUI::Testing::TestRenderer}
  app = RklApp.new(spec)
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(1000, 700)
  renderer.settle_rendering(app)
  app.sv.scroll_offset = CrymbleUI::Vec2.new(0.0, sv_y)
  app.matrix.scroll_offset = m_scroll
  renderer.settle_rendering(app)
  {app, renderer}
end

# Every active layer by a stable key (its owner's path and its role among the owner's layers), with its buffer
private def rkl_layers(app : RklApp) : Hash(String, CrymbleUI::Layer)
  out = {} of String => CrymbleUI::Layer
  CrymbleUI::Layer.active_layers(app.root.not_nil!).each do |l|
    owner = l.owner_widget.not_nil!
    role = owner.layer.same?(l) ? "layer" : (l.id.split('_').first? || "?")
    out["#{owner.path_id}/#{role}"] = l
  end
  out
end

# The part of a layer's buffer the window shows: all of it, or a viewport-cache layer's sampled viewport (the
# buffer's margins hold cells the window does not show - a rebuild may drop margin cells the scroll had kept, and
# repaint where they were: off-screen, so no visible repaint)
private def rkl_visible(l : CrymbleUI::Layer, b : CrymbleUI::Testing::TestRenderBackend) : CrymbleUI::Rect
  return CrymbleUI::Rect.new(0.0, 0.0, b.width.to_f64, b.height.to_f64) unless l.viewport_cache
  w0 = CrymbleUI::PixelSnap.cover(l.bounds.width)
  h0 = CrymbleUI::PixelSnap.cover(l.bounds.height)
  x, y = l.viewport_sample_origin(b.width, b.height, w0, h0)
  CrymbleUI::Rect.new(x.to_f64, y.to_f64, w0.to_f64, h0.to_f64)
end

# What the frames until stable after `act` repainted that the window shows, per layer: every clear (a damage rect or a
# whole clear) where it meets the shown part of its buffer; a new buffer counts all it shows
private def rkl_repaint(app : RklApp, renderer : CrymbleUI::Testing::TestRenderer, &act) : {Hash(String, Int64), Int64, Int32}
  before = rkl_layers(app).transform_values do |l|
    b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
    b.try(&.clear_log = [] of CrymbleUI::Rect)
    b
  end
  surfaces = CrymbleUI::GpuWork.surfaces_created
  swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
  yield
  renderer.settle_rendering(app)
  px = {} of String => Int64
  rkl_layers(app).each do |key, l|
    b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
    next unless b
    shown = rkl_visible(l, b)
    same = b.same?(before[key]?)
    n = if same
          (b.clear_log || [] of CrymbleUI::Rect).sum(0_i64) do |r|
            ix = {r.x + r.width, shown.x + shown.width}.min - {r.x, shown.x}.max
            iy = {r.y + r.height, shown.y + shown.height}.min - {r.y, shown.y}.max
            ix > 0 && iy > 0 ? (ix * iy).to_i64 : 0_i64
          end
        else
          (shown.width * shown.height).to_i64
        end
    b.clear_log = nil
    px["#{key}#{same ? "" : " (a new buffer)"}"] = n if n > 0
  end
  {px, CrymbleUI::GpuWork.surfaces_created - surfaces, CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed - swallowed}
end

private def rkl_window_diff(a : CrymbleUI::Testing::TestRenderer, b : CrymbleUI::Testing::TestRenderer) : Int32
  w, h = a.backend.width, a.backend.height
  pa = a.backend.capture_region_pixels(0, 0, w, h)
  pb = b.backend.capture_region_pixels(0, 0, w, h)
  pa.zip(pb).count { |(x, y)| x != y }
end

private def rkl_fresh_diff(app : RklApp, renderer : CrymbleUI::Testing::TestRenderer, spec : Vmd::Spec) : Int32
  fresh, fr = rkl_app(spec, app.sv.scroll_offset.y, app.matrix.scroll_offset)
  fresh.label = app.label
  fresh.buttons = app.buttons
  fresh.rulers = app.rulers
  fresh.adapter.writes = app.adapter.writes.dup
  fresh.adapter.sticky = app.adapter.@sticky
  fresh.request_rebuild
  fr.settle_rendering(fresh)
  fresh.sv.scroll_offset.should eq app.sv.scroll_offset # instrument: the fresh build shows the same scrolls
  fresh.matrix.scroll_offset.should eq app.matrix.scroll_offset
  rkl_window_diff(renderer, fr)
end

# A widget that holds a layer it does NOT own: its parent panel's (a reference, as an overlay's back-pointer would)
private class RklPointer < CrymbleUI::Widget
  @pointed : CrymbleUI::Layer?

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(40.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(40.0, 20.0))
    node = parent
    while node && !node.is_a?(CrymbleUI::WindowPanel)
      node = node.parent
    end
    @pointed ||= node.try(&.layer)
  end
end

private class RklPointerApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Ptr", 600, 400, id: "w") do
      window_panel("P", 40.0, 40.0, 300.0, 200.0, id: "p") { vstack(id: "col") { widget(RklPointer.new(id: "ptr")); text("t", id: "t") } }
    end
  end
end

# Every layer-owning class the library ships, in one build
private class RklOwnersApp < CrymbleUI::App
  getter adapter = RklAdapter.new(60, 12, [] of Vmd::Merge, 2)

  def build : CrymbleUI::Widget
    window("Owners", 1000, 700, id: "w") do
      menubar(id: "mb") { menu("File", id: "file") { } }
      vstack(spacing: 4.0, id: "col") do
        scroll_view(id: "sv", max_height: 120.0) { vstack { 20.times { |i| button("B#{i}", id: "b#{i}") { } } } }
        fitted(id: "fit") { text("fitted", id: "ft") }
      end
      layer(x: 20.0, y: 400.0, width: 200.0, height: 80.0, id: "lb") { text("in a layer box", id: "lt") }
      window_panel("P", 360.0, 40.0, 600.0, 460.0, id: "p") { widget(Vmd::Matrix.new(@adapter, id: "m")) }
      popup(500.0, 520.0, width: 160.0, height: 60.0, id: "pop") { text("a popup", id: "pt") }
      statusbar("Ready", id: "st")
    end
  end
end

# Each widget's own layers (layer + each_owned_layer), by its path
private def rkl_owned(root : CrymbleUI::Widget) : Hash(String, {String, Array(CrymbleUI::Layer)})
  out = {} of String => {String, Array(CrymbleUI::Layer)}
  walk = [root]
  if root.responds_to?(:overlays)
    walk.concat(root.overlays)
  end
  while w = walk.shift?
    own = [] of CrymbleUI::Layer
    w.layer.try { |l| own << l if l.owner_widget.same?(w) }
    me = w
    me.each_owned_layer { |l| own << l } if me.responds_to?(:each_owned_layer)
    out[w.path_id] = {w.class.name.split("::").last, own.uniq} unless own.empty?
    walk.concat(w.children)
  end
  out
end

describe "a DSL rebuild with nothing changed" do
  {% for shape in [{"sticky", "Vmd.sticky"}, {"compound", "Vmd.compound"}] %}
    it "repaints nothing on rebuilds 1, 2 and 3, and shows what a fresh build shows ({{ shape[0].id }})" do
      spec = {{ shape[1].id }}
      app, renderer = rkl_app(spec, 60.0, CrymbleUI::Vec2.new(140.0, 230.0))
      app.sv.scroll_offset.y.should be > 0.0 # instrument: both views scrolled (bands off scroll 0)
      app.matrix.scroll_offset.x.should be > 0.0
      app.matrix.scroll_offset.y.should be > 0.0
      csv = app.matrix.content_scroll_view.not_nil!
      {app.window.layer, app.sv.scrollbar_layer, csv.sticky_row_layer, csv.sticky_col_layer, csv.sticky_corner_layer}.each_with_index do |l, i|
        l.should_not be_nil, "layer #{i} missing" # instrument: the root layer, the bar and the three bands exist
        l.not_nil!.backend.should_not be_nil
      end
      3.times do |n|
        rkl_layers(app).each { |key, l| (l.registered? && l.backend) || fail("#{key} retired or bufferless before rebuild #{n + 1}") }
        old = {app.window, app.sv, app.matrix}
        rebuilds = CrymbleUI::App.rebuild_count
        px, surfaces, swallowed = rkl_repaint(app, renderer) { app.rebuild }
        (CrymbleUI::App.rebuild_count - rebuilds).should eq 1 # instrument: a rebuild, of new instances
        old[0].same?(app.window).should be_false
        old[1].same?(app.sv).should be_false
        old[2].same?(app.matrix).should be_false
        swallowed.should eq(0), "rebuild #{n + 1}: a frame swallowed an exception"
        surfaces.should eq(0), "rebuild #{n + 1}: #{surfaces} surfaces made (repainted: #{px})"
        px.should eq({} of String => Int64), "rebuild #{n + 1} repainted #{px.values.sum} px: #{px}"
      end
      rkl_fresh_diff(app, renderer, spec).should eq 0
    end
  {% end %}

  # A band exists while it has pixel space - sticky lines or a ruler - so stickiness AND the rulers go off to drop it
  it "keeps no band it dropped: stickiness and rulers off and on across rebuilds" do
    spec = Vmd.sticky
    app, renderer = rkl_app(spec, 0.0, CrymbleUI::Vec2.new(140.0, 230.0))
    dropped = 0
    3.times do
      {0, 2}.each do |sticky|
        csv = app.matrix.content_scroll_view.not_nil!
        bands = [csv.sticky_row_layer, csv.sticky_col_layer, csv.sticky_corner_layer].compact
        app.adapter.sticky = sticky
        app.rulers = sticky > 0
        app.rebuild
        renderer.settle_rendering(app)
        next unless sticky == 0
        dropped += bands.size
        left = bands.select(&.registered?)
        left.map(&.id).should eq([] of String) # a band the view dropped is out of the registry
      end
    end
    dropped.should be >= 9 # instrument: three bands dropped on each of the three toggles
    rkl_fresh_diff(app, renderer, spec).should eq 0
  end
  # The rule, class by class: after a rebuild every widget's successor owns the very layers its predecessor owned
  it "carries every layer-owning class's own layers to its successor" do
    app = RklOwnersApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(1000, 700)
    renderer.settle_rendering(app)
    before = rkl_owned(app.root.not_nil!)
    met = before.values.map(&.[0]).to_set
    %w(Window MenuBar ScrollView Fitted LayerBox WindowPanel Matrix Popup StatusBar).each do |cls|
      met.any? { |m| m.includes?(cls) }.should be_true, "no #{cls} met (met: #{met.to_a.sort})" # instrument: coverage
    end
    app.rebuild
    renderer.settle_rendering(app)
    after = rkl_owned(app.root.not_nil!)
    lost = before.compact_map do |path, (cls, layers)|
      kept = after[path]?.try(&.[1]) || [] of CrymbleUI::Layer
      gone = layers.reject { |l| kept.any?(&.same?(l)) }
      "#{cls} #{path}: #{gone.map(&.id).join(", ")}" unless gone.empty?
    end
    lost.should eq([] of String), "own layers not carried to the successor: #{lost.join("; ")}"
  end
  # The carry must not keep what a rebuild DOES change: each family's change repaints it, as a fresh build shows it
  it "repaints what a rebuild changes, on every carried layer family" do
    spec = Vmd.sticky
    app, renderer = rkl_app(spec, 60.0, CrymbleUI::Vec2.new(140.0, 230.0))
    app.label = "another line of text" # the window's content layer
    app.buttons = 50                    # longer content: the scroll view's thumb moves (its bar)
    app.adapter.write(1, 5, CrymbleUI::Color.new(250, 20, 160, 255)) # a cell of the sticky header row (a band)
    app.adapter.write(7, 1, CrymbleUI::Color.new(20, 250, 160, 255)) # a cell of the sticky column (a band)
    px, _, swallowed = rkl_repaint(app, renderer) { app.rebuild }
    swallowed.should eq 0
    px.empty?.should be_false # instrument: the changes were repainted
    rkl_fresh_diff(app, renderer, spec).should eq 0
  end

  it "shows a theme switched across a rebuild, the bands' background included" do
    spec = Vmd.sticky
    app, renderer = rkl_app(spec, 60.0, CrymbleUI::Vec2.new(140.0, 230.0))
    begin
      CrymbleUI::Theme.set(:dark)
      app.rebuild
      renderer.settle_rendering(app)
      rkl_fresh_diff(app, renderer, spec).should eq 0 # the fresh build is made under the dark theme too
    ensure
      CrymbleUI::Theme.set(:light)
    end
  end

  it "shows a window resized before and after a rebuild as a fresh build does" do
    spec = Vmd.sticky
    app, renderer = rkl_app(spec, 60.0, CrymbleUI::Vec2.new(140.0, 230.0))
    renderer.resize(900, 640)
    renderer.settle_rendering(app)
    app.rebuild
    renderer.settle_rendering(app)
    renderer.resize(1000, 700)
    app.rebuild
    renderer.settle_rendering(app)
    rkl_fresh_diff(app, renderer, spec).should eq 0
  end

  it "strands no surface and keeps no layer out of the live tree over many rebuilds" do
    spec = Vmd.sticky
    app, renderer = rkl_app(spec, 60.0, CrymbleUI::Vec2.new(140.0, 230.0))
    6.times do
      app.rebuild
      renderer.settle_rendering(app)
    end
    root = app.root.not_nil!
    reachable = CrymbleUI::Testing::SurfaceLeaks.reachable(root, renderer)
    reachable.size.should be > 8 # instrument: the fixture holds the surfaces it should
    CrymbleUI::Testing::SurfaceLeaks.stranded(root, renderer, renderer.layer_backends).should be_empty
    CrymbleUI::Testing::SurfaceLeaks.disposed_live(root, renderer).should be_empty
    # (a registered layer out of the live tree is the census's "[layers] registered in no held tree", per example)
  end
  # Only a layer the old widget OWNS carries: a widget pointing at another's layer leaves it with its owner
  it "leaves a layer a widget only points at with its owner" do
    app = RklPointerApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
    renderer.settle_rendering(app)
    panel_layer = app.find("p").not_nil!.layer.not_nil!
    app.find("ptr").not_nil!.as(RklPointer).@pointed.should be(panel_layer) # instrument: it points at the panel's layer
    app.rebuild
    renderer.settle_rendering(app)
    owner = app.find("p").not_nil!
    owner.layer.should be(panel_layer)              # the panel's successor took it
    panel_layer.owner_widget.should be(owner)       # and owns it - not the pointer's successor
  end
end
