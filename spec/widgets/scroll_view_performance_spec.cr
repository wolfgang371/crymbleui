require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# WHAT A SCROLL STEP COSTS on the content layer's damage record (an in-buffer step runs no pass, a recenter moves
# the buffer and repaints the strips it uncovered):
# - an in-buffer step draws on the content layer's own backend at most SVP_PER_CARD x the cards that ENTERED the
#   viewport (a button's fill and label, or its texture's one blit; 0 once a step runs no pass);
# - a recenter (buffer_origin moved) draws + blits there at most SVP_PER_STRIP_CARD x the cards meeting the strips
#   it uncovered, plus SVP_RECENTER_FIXED (a clear, the move);
# - accepted, NOT guarded: a pass's diff walk visits every widget of the content (O(content)) until a spatial index;
#   frame_damage_diff_visits is therefore not bounded here.
private SVP_PER_CARD       = 3
private SVP_PER_STRIP_CARD = 4 # 2 primitives a card; a card the strip's edge cuts is drawn again (measured <= 2.9)
private SVP_RECENTER_FIXED = 2

private def svp_draws(layer : CrymbleUI::Layer) : Int32
  b = layer.backend.as(CrymbleUI::Testing::TestRenderBackend)
  b.primitive_count + b.blit_count + b.clear_count
end

private def svp_reset(layer : CrymbleUI::Layer) : Nil
  layer.backend.as(CrymbleUI::Testing::TestRenderBackend).reset_counters
end

# The cards the viewport shows (window space, a shared edge is not an overlap)
private def svp_shown(sv : CrymbleUI::ScrollView, cards : Array(CrymbleUI::Widget)) : Set(CrymbleUI::Widget)
  viewport = sv.content_layer.not_nil!.bounds
  cards.select { |c| c.viewport_bounds.intersection(viewport) }.to_set
end

# The cards meeting the part of the buffer at `now` that the buffer at `was` did not cover (the uncovered strips)
private def svp_strip_cards(layer : CrymbleUI::Layer, cards : Array(CrymbleUI::Widget), was : CrymbleUI::Vec2, now : CrymbleUI::Vec2) : Int32
  b = layer.backend.not_nil!
  at = layer.content_rect
  new_buf = CrymbleUI::Rect.new(at.x + now.x, at.y + now.y, b.width.to_f, b.height.to_f)
  old_buf = CrymbleUI::Rect.new(at.x + was.x, at.y + was.y, b.width.to_f, b.height.to_f)
  cards.count do |c|
    next false unless part = c.absolute_bounds.intersection(new_buf)
    kept = part.intersection(old_buf)
    kept.nil? || kept.width * kept.height < part.width * part.height
  end
end

# One wheel step and its frame: {draws on the content layer's backend, cards that entered, cards meeting the uncovered
# strips (nil: buffer_origin did not move - an in-buffer step)}
private def svp_step(app, renderer, sv : CrymbleUI::ScrollView, cards : Array(CrymbleUI::Widget), dy = -1.0) : {Int32, Int32, Int32?}
  layer = sv.content_layer.not_nil!
  before = svp_shown(sv, cards)
  was = layer.buffer_origin
  offset = sv.scroll_offset
  svp_reset(layer)
  sv.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, dy), CrymbleUI::Vec2.new(200.0, 150.0))
  renderer.render_frame(app)
  sv.scroll_offset.should_not eq(offset) # instrument: it scrolled
  entered = (svp_shown(sv, cards) - before).size
  strip = layer.buffer_origin == was ? nil : svp_strip_cards(layer, cards, was, layer.buffer_origin)
  {svp_draws(layer), entered, strip}
end

describe "ScrollView performance" do
  describe "idle frame rendering" do
    it "renders 0 widgets after settle (diagnostic)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      # Simple ScrollView with content
      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      20.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      # Settle initial rendering
      renderer.settle_rendering(app)

      # Reset all counters
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.reset_counters

      # Render one more frame with NO interaction
      renderer.render_frame(app)

      # Diagnostic: show which widgets were rendered
      widget_count = CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count
      if widget_count > 0
        widget_list = CrymbleUI::LayerRenderer.rendered_widgets.join("\n  ")
        fail "Expected 0 widgets on idle frame, got #{widget_count}:\n  #{widget_list}"
      end
    end
  end

  describe "O(1) scroll performance" do
    it "layout_count is 0 during mouse wheel scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      # Settle initial rendering
      renderer.settle_rendering(app)
      renderer.reset_counters

      # Scroll 10 times
      10.times do
        scroll_view.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
        renderer.render_frame(app)
      end

      # NO layout calls during scroll - this is the key O(1) metric
      renderer.layout_count.should eq(0)
    end

    it "an in-buffer scroll step draws at most the cards that entered the viewport" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window
      renderer.settle_rendering(app)

      # Small steps inside the buffer: a card enters every other one. Already-visible cards only moved - their
      # content is unchanged, nothing may redraw them.
      entered_total = 0
      4.times do |i|
        draws, entered, strip = svp_step(app, renderer, scroll_view, vstack.children)
        strip.should be_nil # instrument: an in-buffer step (buffer_origin did not move)
        draws.should be <= SVP_PER_CARD * entered, "step #{i}: #{draws} draws for #{entered} entered"
        entered_total += entered
      end
      entered_total.should be > 0 # instrument: cards entered the viewport
    end

    it "continuous scroll draws what entered, and a recenter what its strips meet" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      renderer.settle_rendering(app)

      # Scroll 12 frames continuously: steps inside the buffer and recenters among them - NOT a redraw of every
      # visible card each frame (10 per frame here)
      in_buffer = recenters = 0
      12.times do |i|
        draws, entered, strip = svp_step(app, renderer, scroll_view, vstack.children)
        if strip
          recenters += 1
          strip.should be > 0 # instrument: the recenter uncovered cards
          draws.should be <= SVP_PER_STRIP_CARD * strip + SVP_RECENTER_FIXED, "recenter at step #{i}: #{draws} draws, #{strip} strip cards"
        else
          in_buffer += 1
          draws.should be <= SVP_PER_CARD * entered, "step #{i}: #{draws} draws for #{entered} entered"
        end
      end
      in_buffer.should be > 0 # instrument: both kinds of step ran
      recenters.should be > 0
    end

    it "primitive count scales with viewport, not content" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)

      # Test with 50 buttons
      app_50 = TestApp.new
      window_50 = CrymbleUI::Window.new("Test", 400, 300)
      scroll_view_50 = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack_50 = CrymbleUI::VStack.new(spacing: 5.0)
      50.times { vstack_50.add_child(CrymbleUI::Button.new("Button") { }) }
      scroll_view_50.set_content(vstack_50)
      window_50.add_child(scroll_view_50)
      app_50.root_widget = window_50

      renderer.settle_rendering(app_50)
      renderer.reset_counters
      scroll_view_50.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
      renderer.render_frame(app_50)
      prims_50 = renderer.primitive_count

      # Test with 500 buttons (10x more)
      app_500 = TestApp.new
      window_500 = CrymbleUI::Window.new("Test", 400, 300)
      scroll_view_500 = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack_500 = CrymbleUI::VStack.new(spacing: 5.0)
      500.times { vstack_500.add_child(CrymbleUI::Button.new("Button") { }) }
      scroll_view_500.set_content(vstack_500)
      window_500.add_child(scroll_view_500)
      app_500.root_widget = window_500

      renderer.settle_rendering(app_500)
      renderer.reset_counters
      scroll_view_500.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
      renderer.render_frame(app_500)
      prims_500 = renderer.primitive_count

      # O(1) performance: primitive count should be similar (not 10x)
      # Allow 3x variance for edge effects, but definitely not 10x
      prims_500.should be <= prims_50 * 3
    end

    it "layout_count is 0 during scrollbar thumb drag" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { vstack.add_child(CrymbleUI::Button.new("Button") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      renderer.settle_rendering(app)
      renderer.reset_counters

      # The thumb, in the point space the handlers take (absolute here: the scroll view sits in the window's padding).
      # At offset 0 the thumb starts just below the up arrow.
      abs = scroll_view.absolute_bounds
      scrollbar_x = abs.x + abs.width - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0
      thumb_y = abs.y + CrymbleUI::ScrollView::ARROW_SIZE + 4.0
      abs_point = CrymbleUI::Vec2.new(scrollbar_x, thumb_y)

      # Mouse down on thumb
      scroll_view.on_mouse_down(abs_point)
      renderer.render_frame(app)
      pressed_at = scroll_view.scroll_offset.y

      renderer.reset_counters

      # Drag down
      5.times do |i|
        move_point = CrymbleUI::Vec2.new(scrollbar_x, thumb_y + (i + 1) * 10.0)
        scroll_view.on_mouse_move(move_point)
        renderer.render_frame(app)
      end
      scroll_view.scroll_offset.y.should be > pressed_at # instrument: the drag moved the view (the press hit the thumb)

      # NO layout calls during drag
      renderer.layout_count.should eq(0)

      scroll_view.on_mouse_up(CrymbleUI::Vec2.new(scrollbar_x, thumb_y + 50.0))
    end

    it "layout_count is 0 during arrow click scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { vstack.add_child(CrymbleUI::Button.new("Button") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      renderer.settle_rendering(app)
      renderer.reset_counters

      # Click the down arrow multiple times: the bottom of the vertical track (a vertical view has no horizontal bar), in
      # the point space the handlers take
      abs = scroll_view.absolute_bounds
      arrow_x = abs.x + abs.width - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0
      down_arrow_y = abs.y + abs.height - CrymbleUI::ScrollView::ARROW_SIZE / 2.0

      5.times do
        scroll_view.on_mouse_down(CrymbleUI::Vec2.new(arrow_x, down_arrow_y))
        scroll_view.on_mouse_up(CrymbleUI::Vec2.new(arrow_x, down_arrow_y))
        renderer.render_frame(app)
      end
      scroll_view.scroll_offset.y.should be > 0.0 # instrument: the clicks hit the arrow

      # NO layout calls during arrow clicks
      renderer.layout_count.should eq(0)
    end

    it "layout_count is 0 during track click scroll" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { vstack.add_child(CrymbleUI::Button.new("Button") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      renderer.settle_rendering(app)
      renderer.reset_counters

      # Click in the track below the thumb (page down), in the point space the handlers take: the middle of the track
      # (the thumb of 100 buttons is short, and the clicks stop once it reaches the point)
      abs = scroll_view.absolute_bounds
      track_click_x = abs.x + abs.width - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0
      track_click_y = abs.y + abs.height / 2.0

      3.times do
        scroll_view.on_mouse_down(CrymbleUI::Vec2.new(track_click_x, track_click_y))
        scroll_view.on_mouse_up(CrymbleUI::Vec2.new(track_click_x, track_click_y))
        renderer.render_frame(app)
      end
      scroll_view.scroll_offset.y.should be > 0.0 # instrument: the clicks hit the track

      # NO layout calls during track clicks
      renderer.layout_count.should eq(0)
    end
  end

  describe "O(visible) drawing" do
    it "a recenter in a large grid draws what its uncovered strips meet, not the buffer" do
      # A large grid like the "both" panel: 32x32 = 1024 buttons. A recenter must not redraw every card the buffer
      # holds (~100 here), only those meeting the strips it uncovered. (Which widgets the pass VISITS is O(content)
      # on a damage layer - accepted, see the header.)
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Both)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      cards = [] of CrymbleUI::Widget
      32.times do |row|
        hstack = CrymbleUI::HStack.new(spacing: 5.0)
        32.times do |col|
          button = CrymbleUI::Button.new("#{row},#{col}") { }
          cards << button
          hstack.add_child(button)
        end
        vstack.add_child(hstack)
      end
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window
      renderer.settle_rendering(app)

      recenters = 0
      12.times do |i|
        draws, entered, strip = svp_step(app, renderer, scroll_view, cards)
        if strip
          recenters += 1
          strip.should be > 0 # instrument: the recenter uncovered cards
          draws.should be <= SVP_PER_STRIP_CARD * strip + SVP_RECENTER_FIXED, "recenter at step #{i}: #{draws} draws, #{strip} strip cards"
        else
          draws.should be <= SVP_PER_CARD * entered, "step #{i}: #{draws} draws for #{entered} entered"
        end
      end
      recenters.should be > 0 # instrument: the buffer recentred (buffer_origin moved)
    end
  end

  describe "memory efficiency" do
    it "holds no surface for widgets that scroll out of the viewport" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("Test", 400, 300)

      scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
      vstack = CrymbleUI::VStack.new(spacing: 5.0)
      100.times { |i| vstack.add_child(CrymbleUI::Button.new("Button #{i}") { }) }
      scroll_view.set_content(vstack)

      window.add_child(scroll_view)
      app.root_widget = window

      renderer.settle_rendering(app)
      first_button = vstack.children.first
      viewport = scroll_view.content_layer.not_nil!.bounds
      first_button.viewport_bounds.intersects(viewport).should be_true # instrument: it is visible at first
      shown_at_start = vstack.children.count(&.viewport_bounds.intersects(viewport))

      # Scroll down step by step, a frame each (the first button and many after it scroll out). What the
      # content holds is counted on the GPU ledger: no widget surface at all (the layer repaints damage) -
      # never one per widget scrolled past.
      CrymbleUI::GpuWork.reset
      50.times do
        scroll_view.on_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(200.0, 150.0))
        renderer.render_frame(app)
      end
      first_button.viewport_bounds.intersects(viewport).should be_false # instrument: it scrolled out
      passed = vstack.children.count { |c| c.viewport_bounds.bottom < viewport.top }
      passed.should be > shown_at_start # instrument: more widgets left than the viewport holds
      held = CrymbleUI::GpuWork.surfaces_created - CrymbleUI::GpuWork.surfaces_released
      held.should be <= 2, "#{held} more surfaces held after #{passed} widgets scrolled out" # a realloc's slack
    end
  end

  describe "O(visible) drawing scaling" do
    it "scroll draws scale with the cards that entered, not with the content" do
      # A 500-card list draws no more on a step than a 50-card one: what entered the viewport, whatever the content
      # holds. The pass's diff VISITS are O(content) on a damage layer - accepted until a spatial index, not
      # guarded (see the header).
      create_scroll_app = ->(n : Int32) {
        app = TestApp.new
        window = CrymbleUI::Window.new("Test", 400, 300)
        scroll_view = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
        vstack = CrymbleUI::VStack.new(spacing: 5.0)
        n.times { vstack.add_child(CrymbleUI::Button.new("Button") { }) }
        scroll_view.set_content(vstack)
        window.add_child(scroll_view)
        app.root_widget = window
        {app, scroll_view, vstack}
      }

      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      {50, 500}.each do |n|
        app, scroll_view, vstack = create_scroll_app.call(n)
        renderer.settle_rendering(app)
        entered_total = 0
        4.times do |i|
          draws, entered, strip = svp_step(app, renderer, scroll_view, vstack.children)
          strip.should be_nil # instrument: in-buffer steps
          draws.should be <= SVP_PER_CARD * entered, "#{n} cards, step #{i}: #{draws} draws for #{entered} entered"
          entered_total += entered
        end
        entered_total.should be > 0 # instrument: cards entered
      end
    end
  end
end
