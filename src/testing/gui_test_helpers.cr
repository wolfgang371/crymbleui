require "../core/widget"
require "../core/app"
require "../core/types"

module CrymbleUI::Testing
  # GUI Test Helpers - for testing USER-VISIBLE behavior, not internal state
  #
  # These helpers verify that widgets are actually rendered and visible,
  # not just that internal data structures are correct.
  #
  # ## Why This Matters
  #
  # BAD (internal state - tests pass but demo broken):
  # ```crystal
  # popup.children.size.should eq 3   # Just checks array size
  # combo.popup_open?.should be_true  # Just checks boolean
  # ```
  #
  # GOOD (GUI behavior - tests verify what user sees):
  # ```crystal
  # assert_rendered(popup)                    # Verify popup left ink on its layer
  # click_on(app, item)                       # Simulate real user click through App
  # ```
  module GUITestHelpers
    # Verify widget is rendered: a non-zero size, and ink on the layer that paints it
    def assert_rendered(widget : CrymbleUI::Widget, msg : String = "")
      prefix = msg.empty? ? "" : "#{msg}: "
      bounds = widget.absolute_bounds
      bounds.width.should be > 0, "#{prefix}widget has zero width"
      bounds.height.should be > 0, "#{prefix}widget has zero height"
      painted_ink?(widget).should be_true, "#{prefix}widget left no ink on its layer (not rendered)"
    end

    # The last frame repainted `root`, its descendants, and only ancestors lying under it (a damage repaint redraws
    # what lies beneath a change, clipped to it) - nothing beside it. Read off LayerRenderer.rendered_widgets.
    def assert_repainted_only(root : CrymbleUI::Widget, msg : String = "")
      prefix = msg.empty? ? "" : "#{msg}: "
      painted = CrymbleUI::LayerRenderer.rendered_widgets.map { |entry| entry.split('#', 2)[1] }
      painted.should_not be_empty, "#{prefix}nothing was repainted"
      at = root.path_id
      painted.each do |path|
        (path == at || path.starts_with?(at + "/") || at.starts_with?(path + "/")).should be_true,
          "#{prefix}#{path} was repainted, and it is neither #{at}, inside it, nor under it"
      end
    end

    # Whether `widget` left ink on the layer that paints it: a pixel of its span there that is not the layer's
    # background - a spec asks the buffer, not the mechanism. Sampled every 2 px.
    def painted_ink?(widget : CrymbleUI::Widget) : Bool
      layer = widget.painting_layer || return false
      backend = layer.backend.as?(CrymbleUI::Testing::TestRenderBackend) || return false
      b = widget.absolute_bounds
      origin = layer.content_rect
      f = layer.render_scale
      x0 = ((b.x - origin.x) * f - layer.buffer_origin.x).to_i
      y0 = ((b.y - origin.y) * f - layer.buffer_origin.y).to_i
      x1 = x0 + (b.width * f).to_i
      y1 = y0 + (b.height * f).to_i
      bg = layer.background_color
      (y0...y1).step(2).any? do |y|
        (x0...x1).step(2).any? { |x| (px = backend.get_pixel(x, y)) && px != bg }
      end
    end

    # The pixels `widget` shows on the layer that paints it, row by row: its span there, cut by what its ancestors
    # show (Widget#layer_clip). Raises when that layer has no buffer: a read of nothing must not pass as "nothing painted".
    # Match the widget's OWN colour in it, never "not the background": the span holds its parent's fill too.
    def shown_pixels(widget : CrymbleUI::Widget) : Array(Array(CrymbleUI::Color))
      layer = widget.painting_layer || raise "#{widget.path_id} has no layer"
      backend = layer.backend.as?(CrymbleUI::Testing::TestRenderBackend) ||
                raise "#{widget.path_id}'s layer #{layer.id} has no buffer"
      b = widget.absolute_bounds
      if clip = widget.layer_clip
        b = b.intersection(clip) || return [] of Array(CrymbleUI::Color)
      end
      origin = layer.content_rect
      f = layer.render_scale
      x0 = ((b.x - origin.x) * f - layer.buffer_origin.x).to_i
      y0 = ((b.y - origin.y) * f - layer.buffer_origin.y).to_i
      x1 = x0 + (b.width * f).to_i
      y1 = y0 + (b.height * f).to_i
      (y0...y1).map { |y| (x0...x1).map { |x| backend.get_pixel(x, y) || raise "#{x},#{y} outside #{layer.id}'s buffer" } }
    end

    # How many of the pixels `widget` shows are exactly `color`
    def shown_count(widget : CrymbleUI::Widget, color : CrymbleUI::Color) : Int32
      shown_pixels(widget).sum(&.count(color))
    end

    # Verify widget is rendered within parent's visible area
    # Uses bounds intersection to check visibility
    def assert_visible_in_parent(widget : CrymbleUI::Widget, parent : CrymbleUI::Widget)
      parent_bounds = parent.absolute_bounds
      widget_bounds = widget.absolute_bounds
      # Widget should overlap with parent's visible area
      overlap = bounds_intersect?(parent_bounds, widget_bounds)
      overlap.should be_true, "widget not visible within parent bounds (widget: #{widget_bounds}, parent: #{parent_bounds})"
    end

    # Simulate click at widget center through App (full event path).
    # The point goes in where the real cursor does, so it must be WINDOW space: a widget inside a
    # ScrollView keeps its laid-out bounds, and aiming at those clicks whatever sits at that place
    # unscrolled — silently testing the wrong widget.
    def click_on(app : CrymbleUI::App, widget : CrymbleUI::Widget)
      bounds = widget.viewport_bounds
      center = CrymbleUI::Vec2.new(bounds.x + bounds.width/2, bounds.y + bounds.height/2)
      app.handle_mouse_down(center)
      app.handle_mouse_up(center)
    end

    # Simulate click at arbitrary point through App
    def click_at(app : CrymbleUI::App, point : CrymbleUI::Vec2)
      app.handle_mouse_down(point)
      app.handle_mouse_up(point)
    end

    # Simulate click at x, y coordinates through App
    def click_at(app : CrymbleUI::App, x : Float64, y : Float64)
      point = CrymbleUI::Vec2.new(x, y)
      app.handle_mouse_down(point)
      app.handle_mouse_up(point)
    end

    # Simulate typing a string through FocusManager (character by character)
    def type_text(text : String)
      text.each_char do |char|
        CrymbleUI::Widget.focus_manager.handle_text_input(char)
      end
    end

    # Simulate pressing a key through FocusManager.
    # NOTE: for Tab / Shift+Tab use `press_tab` instead — Tab dispatch is owned
    # by FocusManager#handle_tab_key (focused widget first, then focus cycling),
    # which this method bypasses by calling handle_key_down directly.
    def press_key(key : SF::Keyboard::Key, control : Bool = false, shift : Bool = false, alt : Bool = false)
      CrymbleUI::Widget.focus_manager.handle_key_down(key, control, shift, alt)
    end

    # Simulate pressing Tab / Shift+Tab the way the SFML renderer does:
    # through FocusManager#handle_tab_key (the single source of truth), so
    # headless tests exercise the real Tab dispatch (focused widget first,
    # focus cycling as the fallback).
    def press_tab(app : CrymbleUI::App, shift : Bool = false)
      if root = app.root
        CrymbleUI::Widget.focus_manager.handle_tab_key(shift, root)
      end
    end

    # Get widget at a specific point (for debugging)
    def widget_at(app : CrymbleUI::App, point : CrymbleUI::Vec2) : CrymbleUI::Widget?
      return nil unless root = app.root
      root.hit_test(point)
    end

    # Helper: check if two bounds intersect
    private def bounds_intersect?(a : CrymbleUI::Rect, b : CrymbleUI::Rect) : Bool
      !(a.x + a.width <= b.x ||
        b.x + b.width <= a.x ||
        a.y + a.height <= b.y ||
        b.y + b.height <= a.y)
    end
  end
end
