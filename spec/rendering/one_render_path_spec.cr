require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# ONE RENDER PATH: every layer repaints damage from its record (docs/RENDERING_LAWS.md, "A layer repaints damage"). The
# per-widget texture path that came before it is deleted, and two tripwires keep it so:
#
# - THE LINT: none of its names appears in the tree - comments included, since a comment naming a mechanism that is
#   gone teaches it. docs/plans (the plans' history) and docs/MIGRATION.md (it names what was removed, and its
#   replacement) are excepted.
#   Its control: a fixture string with a deleted name is caught.
# - THE SURFACE CENSUS (src/rendering/surface_census.cr; spec_helper arms it around every example and fails the run on
#   a stray): every surface a frame makes is a layer's, released, or a declared shared scratch. Its control: a widget
#   that keeps a surface of its own, as the texture path did, is flagged.

ORP_ROOTS      = %w(src spec tools examples tutorials web docs CLAUDE.md README.md)
ORP_EXCEPT     = %w(docs/plans/ docs/MIGRATION.md core/doc/plans/ tools/wasm/node_modules/ web/vendor/)
ORP_EXTENSIONS = %w(.cr .sh .py .mjs .js .md .jsonl .json .yml .html .txt)
# Each a substring - a compound of one (create_widget_backend, relinquish_background_backend) is caught by it - but
# a word of ORP_WORDS, matched only as a whole identifier, since a live name contains it (cv_validated_before,
# bypass_ids, clear_whole_row). A line naming two where one contains the other reports the longer.
ORP_WORDS = %w(cv_validate pass_id clear_whole perform_clear grew? under_repaint repainted_pass containing_layer
  DirtyTracking WidgetFastPath BlitPlan declare_shared)
ORP_DELETED = %w(widget_backend background_backend render_single_widget suspend_clip resume_clip repaints_damage
  dirty_widgets cv_validate immediate_mode_only texture_path_renders frame_background_captures
  invalidate_children_backgrounds mark_rendered_to_layer rendered_to_layer_at_current_bounds
  last_rendered_layer_position buffer_just_cleared cleared_background rendered_content_signature signature_has_image
  build_widget_signature refresh_rendered_signature misaligned_signature collect_ink @ghost_layers flush_ghost_layers
  census-zero containing_layer free_own_surfaces perform_clear clear_whole consume_needs_clear mark_repainted
  under_repaint repainted_pass pass_id register_widget_backend grew? rendering_leaf? mark_needs_full_render
  assess_rebuild_staleness DirtyTracking WidgetFastPath BlitPlan render_foreground_primitives repaint_exposed_on_grow
  check_layer_transparency DEBUG_TRANSPARENCY collect_layer_content collect_widgets_to_render scissor_suspended
  structural_change? has_collected_descendant? render_and_composite declare_shared drag_offset_since_layout
  children_layout_position containing_layer_for_repair)

# Every line of `files` ({path => text}) naming a deleted name: "path:line: name"
def orp_hits(files : Hash(String, String)) : Array(String)
  hits = [] of String
  files.each do |path, text|
    text.each_line.with_index(1) do |line, n|
      named = ORP_DELETED.select do |name|
        ORP_WORDS.includes?(name) ? line =~ /(?<![A-Za-z0-9_])#{Regex.escape(name)}(?![A-Za-z0-9_])/ : line.includes?(name)
      end
      named.reject! { |name| named.any? { |other| other != name && other.includes?(name) } }
      named.each { |name| hits << "#{path}:#{n}: #{name}" }
    end
  end
  hits
end

def orp_tree : Hash(String, String)
  root = File.expand_path("../..", __DIR__).gsub('\\', '/')
  me = File.expand_path(__FILE__).gsub('\\', '/')
  files = {} of String => String
  roots = ORP_ROOTS.map { |dir| {dir, File.join(root, dir)} }
  core = File.expand_path("../core", root).gsub('\\', '/') # core's src and docs, when it sits beside this repo
  if Dir.exists?(File.join(core, "src"))
    roots.concat(%w(src spec tools doc CLAUDE.md).map { |dir| {"core/#{dir}", File.join(core, dir)} })
  else
    STDERR.puts "[lint] no core beside this repo (#{core}): its src, spec, tools, doc and CLAUDE.md are not read"
  end
  roots.each do |name, top|
    top = top.gsub('\\', '/')
    # "/", not File.join: on Windows a "\" in a glob pattern is an escape, and the glob would match nothing
    paths = File.file?(top) ? [top] : src_glob("#{top}/**/*")
    paths.each do |path|
      next unless File.file?(path) && ORP_EXTENSIONS.includes?(File.extname(path)) && path != me
      relative = path == top ? name : "#{name}/#{path.lchop("#{top}/")}"
      next if ORP_EXCEPT.any? { |prefix| relative.starts_with?(prefix) }
      files[relative] = File.read(path)
    end
  end
  files
end

# A widget that keeps a surface it made in its layout - outside any frame's paint
private class OrpLayoutKeeper < CrymbleUI::Widget
  getter kept : CrymbleUI::Testing::TestRenderBackend? = nil

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(40.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @kept ||= CrymbleUI::Testing::TestRenderBackend.new(40, 20)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end
end

# A widget that keeps a surface it made in an event handler
private class OrpClickKeeper < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder
  getter kept : CrymbleUI::Testing::TestRenderBackend? = nil

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(40.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 40.0, 20.0), CrymbleUI::Color.blue) }
  end

  def on_mouse_down(point : CrymbleUI::Vec2, button : CrymbleUI::MouseButton = CrymbleUI::MouseButton::Left)
    @kept ||= CrymbleUI::Testing::TestRenderBackend.new(40, 20)
  end
end

# A widget that keeps a surface of its own, made while it paints - the shape the texture path had
private class OrpSurfaceKeeper < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder
  getter kept : CrymbleUI::Testing::TestRenderBackend? = nil

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(40.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    @kept ||= CrymbleUI::Testing::TestRenderBackend.new(40, 20)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, 40.0, 20.0), CrymbleUI::Color.red) }
  end
end

private def orp_app(child : CrymbleUI::Widget) : {CrymbleUI::App, CrymbleUI::Testing::TestRenderer}
  renderer = CrymbleUI::Testing::TestRenderer.new(200, 120)
  app = TestApp.new
  window = CrymbleUI::Window.new("ORP", 200, 120)
  window.add_child(child)
  app.root_widget = window
  renderer.settle_rendering(app)
  {app, renderer}
end

describe "one render path" do
  describe "the lint" do
    it "finds none of the texture path's names in the tree, comments included" do
      files = orp_tree
      files.size.should be > 500 # instrument: it reads the tree
      files.keys.any?(&.starts_with?("src/rendering/")).should be_true
      files.has_key?("docs/RENDERING_LAWS.md").should be_true # and the docs (docs/plans excepted), in a release too
      claude = File.expand_path("../../CLAUDE.md", __DIR__)   # not in a release (export-ignore): read when it is there
      files.has_key?("CLAUDE.md").should eq(File.exists?(claude))
      files.keys.any?(&.starts_with?("docs/plans/")).should be_false
      orp_hits(files).should eq([] of String)
    end

    it "CONTROL: catches a deleted name in a fixture, in code and in a comment" do
      fixture = {"src/x.cr" => "a = 1\nwidget.widget_backend = nil\n# restores the background_backend first\nl.cv_validate = true\n"}
      orp_hits(fixture).should eq(["src/x.cr:2: widget_backend", "src/x.cr:3: background_backend", "src/x.cr:4: cv_validate"])
      orp_hits({"src/y.cr" => "layer.backend = nil # one release point\n"}).should be_empty
    end

    it "CONTROL: catches each name the arc deleted besides, and not a live word that contains one" do
      deleted = {
        "containing_layer" => "w.containing_layer", "free_own_surfaces" => "free_own_surfaces",
        "perform_clear" => "perform_clear(layer, b)", "clear_whole" => "clear_whole(l, b)",
        "consume_needs_clear" => "consume_needs_clear(l, b)", "mark_repainted" => "LayerRenderer.mark_repainted(w)",
        "under_repaint" => "under_repaint?(w)", "repainted_pass" => "w.repainted_pass", "pass_id" => "x = pass_id",
        "register_widget_backend" => "register_widget_backend(b)", "grew?" => "layer.grew?",
        "rendering_leaf?" => "w.rendering_leaf?", "mark_needs_full_render" => "layer.mark_needs_full_render",
        "assess_rebuild_staleness" => "r.assess_rebuild_staleness(root)", "DirtyTracking" => "Level::DirtyTracking",
        "WidgetFastPath" => "Level::WidgetFastPath", "BlitPlan" => "Level::BlitPlan",
        "render_foreground_primitives" => "render_foreground_primitives(w)",
        "repaint_exposed_on_grow" => "repaint_exposed_on_grow(l)", "check_layer_transparency" => "check_layer_transparency",
        "DEBUG_TRANSPARENCY" => "flag?(:DEBUG_TRANSPARENCY)", "collect_layer_content" => "collect_layer_content(l)",
        "collect_widgets_to_render" => "collect_widgets_to_render(l)", "scissor_suspended" => "@scissor_suspended",
        "drag_offset_since_layout" => "p.drag_offset_since_layout", "children_layout_position" => "@children_layout_position",
        "containing_layer_for_repair" => "w.containing_layer_for_repair",
      }
      deleted.each do |name, line|
        orp_hits({"src/z.cr" => "#{line}\n"}).should eq(["src/z.cr:1: #{name}"])
      end
      orp_hits({"src/z.cr" => "bypass_ids = clear_whole_row\nlayer.grew_by\n"}).should be_empty # words, not prefixes
      # an instance variable of a deleted name is the name too
      {"pass_id" => "@pass_id &+= 1", "cv_validate" => "@cv_validate = true", "containing_layer" => "@containing_layer"}.each do |name, line|
        orp_hits({"src/z.cr" => "#{line}\n"}).should eq(["src/z.cr:1: #{name}"])
      end
    end

    it "reads core's src and docs when core sits beside this repo" do
      next unless Dir.exists?(File.expand_path("../../../core/src", __DIR__))
      orp_tree.keys.any?(&.starts_with?("core/src/")).should be_true
      orp_tree.keys.any?(&.starts_with?("core/doc/")).should be_true
      orp_tree.keys.any?(&.starts_with?("core/spec/")).should be_true
      orp_tree.keys.any?(&.starts_with?("core/tools/")).should be_true
      claude = File.expand_path("../../../core/CLAUDE.md", __DIR__) # core has none today: read when there is one
      orp_tree.has_key?("core/CLAUDE.md").should eq(File.exists?(claude))
    end
  end

  describe "the surface census" do
    it "finds no stray after a frame of an app: its surfaces are its layers'" do
      app, renderer = orp_app(CrymbleUI::Button.new("ok") { })
      app.root.not_nil!.layer.try(&.backend).should_not be_nil # instrument: the frame made a layer surface
      CrymbleUI::SurfaceCensus.strays.should be_empty
    end

    it "CONTROL: flags a surface a widget keeps, made while a frame paints, until it is released" do
      keeper = OrpSurfaceKeeper.new
      orp_app(keeper)
      kept = keeper.kept.not_nil! # instrument: the widget made it in the frame
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(kept)).should be_true
      kept.dispose
      CrymbleUI::SurfaceCensus.strays.should be_empty
    end

    it "CONTROL: flags a surface a widget keeps, made in its layout (outside any paint)" do
      keeper = OrpLayoutKeeper.new
      orp_app(keeper)
      kept = keeper.kept.not_nil! # instrument: the layout made it
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(kept)).should be_true
      kept.dispose
    end

    it "CONTROL: flags a surface a widget keeps, made in an event handler" do
      keeper = OrpClickKeeper.new
      app, renderer = orp_app(keeper)
      b = keeper.absolute_bounds
      app.handle_mouse_down(CrymbleUI::Vec2.new(b.x + 5.0, b.y + 5.0))
      kept = keeper.kept.not_nil! # instrument: the press reached it
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(kept)).should be_true
      kept.dispose
    end

    it "CONTROL: flags the surface of a layer dropped without releasing it" do
      box = CrymbleUI::LayerBox.new(x: 0.0, y: 0.0, width: 40.0, height: 20.0, z_index: 1, id: "orp_box")
      orp_app(box)
      layer = box.layer.not_nil!
      surface = layer.backend.not_nil!                                       # instrument: the frame made it
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(surface)).should be_false # a live layer's
      layer.unregister                                                       # dropped: out of the registry, its surface never released
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(surface)).should be_true
      CrymbleUI::SurfaceCensus.retired_in_tree.any?(&.includes?("orp_box")).should be_true # and its owner is in the tree
      surface.dispose
      layer.register
    end

    it "CONTROL: flags the surface of an ownerless layer no drag holds" do
      layer = CrymbleUI::Layer.new("orp_ownerless", CrymbleUI::Rect.new(0.0, 0.0, 8.0, 8.0))
      surface = CrymbleUI::Testing::TestRenderBackend.new(8, 8)
      layer.backend = surface # registered, but no DragManager slot holds it
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(surface)).should be_true
      layer.unregister
      surface.dispose
    end

    it "flags a window buffer a resize replaces without releasing it (or the resize releases it)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(40, 30)
      old = renderer.backend
      renderer.resize(60, 40)
      (old.disposed? || CrymbleUI::SurfaceCensus.strays.any?(&.same?(old))).should be_true
    end

    it "flags a spec's fixture handed to a layer that is then dropped without releasing it" do
      layer = CrymbleUI::Layer.new("orp_fixture_dropped", CrymbleUI::Rect.new(0.0, 0.0, 8.0, 8.0))
      surface = CrymbleUI::Testing::TestRenderBackend.fixture(8, 8)
      layer.backend = surface
      layer.unregister # dropped: its surface never released
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(surface)).should be_true
      surface.dispose
    end

    it "releases the surfaces of a panel's layers when the panel leaves the tree (a registered layer is a live one)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("ORP", 400, 300)
      panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 200.0, 150.0, id: "orp_panel")
      panel.add_child(CrymbleUI::Button.new("b") { })
      window.add_child(panel)
      app.root_widget = window
      renderer.settle_rendering(app)
      surface = panel.layer.not_nil!.backend.not_nil! # instrument: the panel painted
      window.remove_child(panel)
      renderer.render_frame(app)
      surface.disposed?.should be_true
      panel.layer.not_nil!.registered?.should be_false
      window.add_child(panel) # it comes back: registered again, painted afresh
      renderer.settle_rendering(app)
      panel.layer.not_nil!.registered?.should be_true
      panel.layer.not_nil!.backend.should_not be_nil
    end

    it "holds a spec's fixture for its example; a spec surface nothing holds is a stray like any" do
      fixture = CrymbleUI::Testing::TestRenderBackend.fixture(4, 4)
      loose = CrymbleUI::Testing::TestRenderBackend.new(4, 4)
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(loose)).should be_true # instrument: every creation is asked
      CrymbleUI::SurfaceCensus.strays.any?(&.same?(fixture)).should be_false
      loose.dispose
      CrymbleUI::SurfaceCensus.strays.should be_empty
    end
  end
end
