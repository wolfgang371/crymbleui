require "../../src/rendering/window_renderer"
require "../../src/testing/test_render_backend"

# The window renderer's shared half (the loop SFML and the web run), over a TestRenderBackend window, for
# specs that must drive WindowRenderer itself rather than the headless TestRenderer's model of it.
#
# Required by the specs that use it, NOT from spec_helper: window_renderer pulls in src/csfml3/lib, whose
# @[Link] annotations would make every spec binary built alone link CSFML and SFML.

module CrymbleUI
  abstract class Widget
    # Spec-only: the globals a WindowRenderer installs (initialize: scheduler, shortcut and focus managers;
    # start: app), read raw, nil included. The public setters take non-nil values, so "put back what was
    # there" is not expressible through them when a global was unset.
    def self.spec_renderer_globals : {Scheduler?, ShortcutManager?, FocusManager?, App?}
      {@@scheduler, @@shortcut_manager, @@focus_manager, @@app}
    end

    # Spec-only: restore what spec_renderer_globals read, exactly (nil stays nil).
    def self.spec_restore_renderer_globals(saved : {Scheduler?, ShortcutManager?, FocusManager?, App?}) : Nil
      @@scheduler, @@shortcut_manager, @@focus_manager, @@app = saved
    end
  end
end

# The platform hooks are inert: no event arrives but those a spec queues in `events` (none: idle), the window
# never closes, presenting does nothing. The window clear, the layer composite, the chrome borders and the overlays
# land on `window`.
class SpecWindowRenderer < CrymbleUI::WindowRenderer
  getter window : CrymbleUI::Testing::TestRenderBackend
  # Real events the next ticks poll, first in first out
  getter events = Deque(LibCSFML::Event).new

  def initialize(width : Int32, height : Int32)
    @window = CrymbleUI::Testing::TestRenderBackend.window(width, height)
    super()
  end

  protected def has_window? : Bool
    true
  end

  protected def window_open? : Bool
    true
  end

  protected def window_size : CrymbleUI::Size
    CrymbleUI::Size.new(@window.width.to_f64, @window.height.to_f64)
  end

  protected def poll_event : LibCSFML::Event?
    @events.shift? # idle once the queue is empty
  end

  protected def close_window : Nil
  end

  protected def display_window : Nil
  end

  protected def after_display : Nil
  end

  protected def present_after_failure : Nil
  end

  protected def apply_window_title(title : String) : Nil
  end

  protected def apply_cursor(cursor : CrymbleUI::CursorType) : Nil
  end

  protected def on_window_resized(width : Int32, height : Int32) : Nil
  end

  protected def window_backend : CrymbleUI::RenderBackend
    @window
  end

  def create_layer_backend(width : Int32, height : Int32) : CrymbleUI::RenderBackend
    CrymbleUI::Testing::TestRenderBackend.new(width, height, CrymbleUI::Color.new(0, 0, 0, 0))
  end

  def create_scratch_backend(width : Int32, height : Int32) : CrymbleUI::RenderBackend
    CrymbleUI::Testing::TestRenderBackend.new(width, height, CrymbleUI::Color.new(0, 0, 0, 0))
  end
end

# Yields a SpecWindowRenderer, then puts back exactly the globals WindowRenderer.new and #start install
# (scheduler, shortcut manager, focus manager, app), nil included, so later examples sharing the binary
# see what they saw before.
def with_spec_window_renderer(width : Int32, height : Int32, & : SpecWindowRenderer ->) : Nil
  saved = CrymbleUI::Widget.spec_renderer_globals
  begin
    yield SpecWindowRenderer.new(width, height)
  ensure
    CrymbleUI::Widget.spec_restore_renderer_globals(saved)
  end
end
