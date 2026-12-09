require "../spec_helper"
require "../../src/testing/test_renderer"

# The visual setters that were plain fields: a write on a LIVE widget shows at the next frame, with nothing else
# invalidated (the frame is due: render_frame_if_needed), and an equal write asks for no frame and paints nothing.
# Image source / tint, WindowPanel closeable (draggable and resizable paint nothing: no write asks for a frame),
# ScrollView's sticky extents and sticky background, the Window's title, VirtualMatrix's content background.

private VS_A    = CrymbleUI::Color.new(200, 40, 40, 255)
private VS_B    = CrymbleUI::Color.new(40, 40, 200, 255)
private VS_FILL = CrymbleUI::Color.new(40, 160, 40, 255)

private alias VsImageLog = Array({String, CrymbleUI::Rect, CrymbleUI::Color})

private class VsImageApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Image", 300, 200) do
      vstack do
        image("vs_first.png", id: "img", tint: VS_A, width: 40.0, height: 30.0)
      end
    end
  end
end

private class VsPanelApp < CrymbleUI::App
  def initialize(@closeable : Bool, @draggable : Bool = true)
    super()
  end

  def build : CrymbleUI::Widget
    window("Panel", 500, 400) do
      window_panel("P", 20.0, 20.0, 300.0, 200.0, closeable: @closeable, draggable: @draggable, id: "panel") do
        text("body")
      end
    end
  end
end

# A Both-direction view over a content larger than it, filled with VS_FILL; its bands (none at first) clear to VS_A
private class VsStickyApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Sticky", 400, 300) do
      sv = scroll_view(id: "sv", direction: CrymbleUI::ScrollDirection::Both) do
        vstack(background_color: VS_FILL) do
          text("x" * 80)
          30.times { text("row") }
        end
      end
      sv.sticky_background_color = VS_A
      sv
    end
  end
end

private class VsCellAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {[0, 1], [0, 1]}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("c")
  end
end

private class VsMatrixApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    m = CrymbleUI::VirtualMatrix.new(adapter: VsCellAdapter.new, id: "vm")
    m.content_background_color = VS_A
    window("Matrix", 400, 300) do
      widget(m)
    end
  end
end

private def vs_settled(app : CrymbleUI::App) : CrymbleUI::Testing::TestRenderer
  renderer = CrymbleUI::Testing::TestRenderer.new(app.root.not_nil!.as(CrymbleUI::Window).width,
    app.root.not_nil!.as(CrymbleUI::Window).height)
  renderer.settle_rendering(app)
  renderer
end

private def vs_build(app : CrymbleUI::App) : CrymbleUI::Testing::TestRenderer
  app.build_tree
  vs_settled(app)
end

private def vs_pixel(renderer : CrymbleUI::Testing::TestRenderer, x : Float64, y : Float64) : CrymbleUI::Color?
  renderer.backend.get_pixel(x.to_i, y.to_i)
end

# An equal write: no frame is due, and a frame forced anyway lays out and paints nothing
private def vs_no_repaint(renderer : CrymbleUI::Testing::TestRenderer, app : CrymbleUI::App) : Nil
  renderer.render_frame_if_needed(app).should be_false
  renderer.reset_counters
  renderer.render_frame(app)
  renderer.layout_count.should eq(0)
  renderer.primitive_count.should eq(0)
  renderer.layer_backend_clear_count.should eq(0)
end

describe "visual setters ask for the repaint they need" do
  describe "Image" do
    it "shows a new tint at the next frame; an equal tint asks for none" do
      app = VsImageApp.new
      renderer = vs_build(app)
      img = app.find("img").not_nil!.as(CrymbleUI::Image)
      log = CrymbleUI::Testing::TestRenderBackend.image_log = VsImageLog.new
      begin
        img.tint = VS_B
        renderer.render_frame_if_needed(app).should be_true
        log.map(&.[2]).should eq([VS_B])

        log.clear
        img.tint = VS_B
        vs_no_repaint(renderer, app)
        log.should be_empty
      ensure
        CrymbleUI::Testing::TestRenderBackend.image_log = nil
      end
    end

    it "shows a new source at the next frame, at the same place; an equal source asks for none" do
      app = VsImageApp.new
      renderer = vs_build(app)
      img = app.find("img").not_nil!.as(CrymbleUI::Image)
      log = CrymbleUI::Testing::TestRenderBackend.image_log = VsImageLog.new
      begin
        img.source = CrymbleUI::ImageSource.new("vs_second.png")
        renderer.render_frame_if_needed(app).should be_true
        log.map(&.[0]).should eq(["vs_second.png"])
        {log.first[1].width, log.first[1].height}.should eq({40.0, 30.0})

        log.clear
        img.source = CrymbleUI::ImageSource.new("vs_second.png")
        vs_no_repaint(renderer, app)
        log.should be_empty
      ensure
        CrymbleUI::Testing::TestRenderBackend.image_log = nil
      end
    end
  end

  describe "WindowPanel" do
    it "drops its close button at the next frame when made non-closeable; an equal write asks for none" do
      plain_app = VsPanelApp.new(closeable: false)
      plain = vs_build(plain_app)
      app = VsPanelApp.new(closeable: true)
      renderer = vs_build(app)
      panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
      button = panel.close_button_rect
      x, y = button.x + button.width / 2.0, button.y + 2.5 # the button's face, clear of its X
      with_button = vs_pixel(renderer, x, y)
      without_button = vs_pixel(plain, x, y)
      with_button.should_not eq(without_button) # the probe sees the button

      panel.closeable = false
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, x, y).should eq(without_button)

      panel.closeable = false
      vs_no_repaint(renderer, app)

      panel.closeable = true
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, x, y).should eq(with_button)
    end

    it "is not closed by a click on the close spot while non-closeable; after closeable = true it is" do
      app = VsPanelApp.new(closeable: false)
      renderer = vs_build(app)
      panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
      button = panel.close_button_rect
      spot = CrymbleUI::Vec2.new(button.x + button.width / 2.0, button.y + button.height / 2.0)

      click_at(app, spot)
      renderer.settle_rendering(app)
      panel.closed.should be_false

      panel.closeable = true
      renderer.settle_rendering(app)
      click_at(app, spot)
      panel.closed.should be_true
    end

    # Without its button the close spot is title bar like the rest: a double-click there does what one in the middle of
    # the title does (a dragging panel's title maximizes, a fixed one's does nothing)
    it "takes a double-click on the close spot of a non-closeable panel as one on its title" do
      [true, false].each do |draggable|
        maximized_after = ->(at_close_spot : Bool) do
          app = VsPanelApp.new(closeable: false, draggable: draggable)
          renderer = vs_build(app)
          panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
          button = panel.close_button_rect
          spot = if at_close_spot
                   CrymbleUI::Vec2.new(button.x + button.width / 2.0, button.y + button.height / 2.0)
                 else
                   CrymbleUI::Vec2.new(panel.x + panel.width / 2.0, button.y + button.height / 2.0)
                 end
          click_at(app, spot)
          click_at(app, spot)
          renderer.settle_rendering(app)
          panel.maximized
        end
        {draggable, maximized_after.call(true)}.should eq({draggable, maximized_after.call(false)})
      end
    end

    it "asks for no frame on a draggable or resizable write: nothing paints from them; the next press obeys it" do
      app = VsPanelApp.new(closeable: true)
      renderer = vs_build(app)
      panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
      panel.draggable = false
      panel.resizable = false
      vs_no_repaint(renderer, app)

      # a drag on the title and one on the right edge: the panel neither moves nor resizes
      before = {panel.x, panel.y, panel.width, panel.height}
      button = panel.close_button_rect
      title = CrymbleUI::Vec2.new(panel.x + panel.width / 2.0, button.y + button.height / 2.0)
      edge = CrymbleUI::Vec2.new(panel.x + panel.width - 2.0, panel.y + panel.height / 2.0)
      {title, edge}.each do |from|
        to = CrymbleUI::Vec2.new(from.x + 30.0, from.y + 20.0)
        app.handle_mouse_down(from)
        app.handle_mouse_move(to)
        renderer.settle_rendering(app)
        app.handle_mouse_up(to)
        renderer.settle_rendering(app)
      end
      {panel.x, panel.y, panel.width, panel.height}.should eq(before)
    end
  end

  describe "ScrollView" do
    it "shows a sticky row band at the next frame, grows it on a new height; an equal height asks for none" do
      app = VsStickyApp.new
      renderer = vs_build(app)
      sv = app.find("sv").not_nil!.as(CrymbleUI::ScrollView)
      at = sv.absolute_bounds
      vs_pixel(renderer, at.x + 50.0, at.y + 5.0).should eq(VS_FILL)

      sv.sticky_row_height = 20.0
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, at.x + 50.0, at.y + 5.0).should eq(VS_A)
      vs_pixel(renderer, at.x + 50.0, at.y + 30.0).should eq(VS_FILL)

      sv.sticky_row_height = 40.0
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, at.x + 50.0, at.y + 30.0).should eq(VS_A)

      sv.sticky_row_height = 40.0
      vs_no_repaint(renderer, app)
    end

    it "drops a sticky band that goes (to 0, to a negative extent): its layer is gone, its pixels are content again" do
      app = VsStickyApp.new
      renderer = vs_build(app)
      sv = app.find("sv").not_nil!.as(CrymbleUI::ScrollView)
      at = sv.absolute_bounds

      {0.0, -5.0}.each do |gone|
        sv.sticky_row_height = 20.0
        renderer.render_frame_if_needed(app).should be_true
        vs_pixel(renderer, at.x + 50.0, at.y + 5.0).should eq(VS_A)

        sv.sticky_row_height = gone
        renderer.render_frame_if_needed(app).should be_true
        sv.sticky_row_layer.should be_nil
        vs_pixel(renderer, at.x + 50.0, at.y + 5.0).should eq(VS_FILL)
      end
    end

    it "shows a sticky column band at the next frame; an equal width asks for none" do
      app = VsStickyApp.new
      renderer = vs_build(app)
      sv = app.find("sv").not_nil!.as(CrymbleUI::ScrollView)
      at = sv.absolute_bounds
      vs_pixel(renderer, at.x + 5.0, at.y + 50.0).should eq(VS_FILL)

      sv.sticky_col_width = 20.0
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, at.x + 5.0, at.y + 50.0).should eq(VS_A)
      vs_pixel(renderer, at.x + 30.0, at.y + 50.0).should eq(VS_FILL)

      sv.sticky_col_width = 20.0
      vs_no_repaint(renderer, app)
    end

    it "shows a new sticky background at the next frame; an equal one asks for none" do
      app = VsStickyApp.new
      app.build_tree
      app.find("sv").not_nil!.as(CrymbleUI::ScrollView).sticky_row_height = 20.0
      renderer = vs_settled(app)
      sv = app.find("sv").not_nil!.as(CrymbleUI::ScrollView)
      at = sv.absolute_bounds
      vs_pixel(renderer, at.x + 50.0, at.y + 5.0).should eq(VS_A)

      sv.sticky_background_color = VS_B
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, at.x + 50.0, at.y + 5.0).should eq(VS_B)

      sv.sticky_background_color = VS_B
      vs_no_repaint(renderer, app)
    end
  end

  describe "Window" do
    it "shows a new title with the next frame; an equal title asks for none" do
      app = VsImageApp.new
      renderer = vs_build(app)
      window = app.root.not_nil!.as(CrymbleUI::Window)
      renderer.applied_title.should eq("Image")

      window.title = "Renamed"
      renderer.render_frame_if_needed(app).should be_true
      renderer.applied_title.should eq("Renamed")

      window.title = "Renamed"
      vs_no_repaint(renderer, app)
      renderer.applied_title.should eq("Renamed")
    end
  end

  describe "VirtualMatrix" do
    it "shows a new content background at the next frame; an equal one asks for none" do
      app = VsMatrixApp.new
      renderer = vs_build(app)
      m = app.find("vm").not_nil!.as(CrymbleUI::VirtualMatrix)
      content = m.content_layer.not_nil!.bounds
      x, y = content.x + content.width - 30.0, content.y + content.height - 30.0 # past the two cells
      vs_pixel(renderer, x, y).should eq(VS_A)

      m.content_background_color = VS_B
      renderer.render_frame_if_needed(app).should be_true
      vs_pixel(renderer, x, y).should eq(VS_B)

      m.content_background_color = VS_B
      vs_no_repaint(renderer, app)
    end
  end
end
