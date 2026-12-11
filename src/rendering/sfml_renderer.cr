require "../csfml3/wrapper"
require "../core/types"
require "../core/widget"
require "../core/app"
require "../core/embedded_font"
require "./window_renderer"
require "./pixel_snap"
require "./sfml_font"
require "./sfml_clipboard"
require "./draw_primitive"
require "./crsfml_backend"
require "./render_debug"
require "../core/gui_thread"

module CrymbleUI
  # The third-party lines an app's About should show for the backend this flavour was built with (native: the
  # SFML libraries it links and the embedded font). Ask this instead of naming the backend, so the same About
  # is right in every flavour.
  def self.backend_notices : Array(String)
    ["CSFML (version #{SF::VERSION}, Zlib license)", "SFML (version #{SF::SFML_VERSION}, Zlib license)"] +
      EmbeddedFont::ATTRIBUTION
  end

  # SFML-based renderer for CrymbleUI applications: the native platform under WindowRenderer's shared half -
  # the window, its events and cursors, the font, and drawing layer regions onto the window.
  class SFMLRenderer < WindowRenderer
    include WindowRenderer::BlockingLoop # run blocks: it waits for events, or sleeps until the next timer
    getter window : SF::RenderWindow?
    # The window as a backend (CrSFMLBackend.window), made with it
    @window_backend : CrSFMLBackend? = nil

    # Default font for text rendering
    @default_font : SF::Font
    @font_path : String? # Store for font reloading on zoom

    # Cursors for different resize/interaction directions
    # The system cursors, made with the window (X calls: on the GUI thread)
    private record Cursors, arrow : SF::Cursor, text : SF::Cursor, size_horizontal : SF::Cursor,
      size_vertical : SF::Cursor, size_nwse : SF::Cursor, size_nesw : SF::Cursor
    @cursors : Cursors? = nil
    @width : Int32
    @height : Int32
    @title : String
    # The style the OS window is created with (ensure_window): SFML's default, without Resize for a window that is not
    # resizable (no resize border, no maximize button). Fixed at creation: SFML cannot change a window's style.
    getter window_style : UInt32

    # Target framerate for smooth rendering without lag
    TARGET_FPS = 60

    # The embedded font's attribution lives in EmbeddedFont (both flavours embed the same font). The old public
    # name stays for its callers (an app's About; font_invariants_spec); new code asks CrymbleUI.backend_notices.
    FONT_ATTRIBUTION = EmbeddedFont::ATTRIBUTION

    def initialize(
      width : Int32 = 800,
      height : Int32 = 600,
      title : String = "CrymbleUI Application",
      font_path : String? = nil,
      resizable : Bool = true,
    )
      # Load font from memory (embedded at compile time) or from file if provided
      @font_path = font_path # Store for reloading on zoom
      @default_font = if font_path
                        SF::Font.from_file(font_path)
                      else
                        SF::Font.from_memory(EmbeddedFont::BYTES.to_slice)
                      end

      # The window, its cursors, the font and the clipboard are made where the window then runs - ensure_window, from
      # start, on the GUI thread (CrymbleUI.on_gui_thread): nothing here touches GL or the display.
      @width = width
      @height = height
      @title = title
      @window_style = resizable ? SF::Style::Default : SF::Style::Titlebar | SF::Style::Close

      # Scheduler, shortcut and focus managers, input dispatch, frame ledger (WindowRenderer)
      super()
    end

    # The renderer for the app whose built root is `window` (CrymbleUI.run): its title, size and resizability open
    # the OS window.
    def self.for(window : Window) : SFMLRenderer
      new(width: window.width, height: window.height, title: window.title, resizable: window.resizable)
    end

    # The GUI resources, once: the window, its cursors, the global font and clipboard. Called by
    # start, so whoever opens the window - run, or a start + tick host - makes it on the thread it then runs on.
    private def ensure_window : Nil
      return if @window
      window = @window = SF::RenderWindow.new(SF::VideoMode.new(@width.to_u32, @height.to_u32), @title, @window_style)
      window.vertical_sync_enabled = false # otherwise there is always a lag between mouse cursor and e.g. dragged panels
      # On Windows, SFML's framerate limiter uses Sleep() with 15.6ms
      # default granularity, causing severe input lag and dropped events.
      # crymble-ui's own event loop already gates rendering via wait_event
      # and needs_redraw, so the SFML limiter is redundant on Windows.
      # See SFML issues #1962, #2191.
      {% if flag?(:win32) %}
        window.framerate_limit = 0
      {% else %}
        window.framerate_limit = TARGET_FPS
      {% end %}
      @window_backend = CrSFMLBackend.window(window, @default_font)

      # Set global font for text measurement (wrap in SFMLFont)
      Widget.font = SFMLFont.new(@default_font)

      # Set global clipboard to the platform (SFML) clipboard
      Widget.clipboard = SFMLClipboard.new

      @cursors = Cursors.new(
        arrow: system_cursor(SF::Cursor::Arrow),
        text: system_cursor(SF::Cursor::Text),
        size_horizontal: system_cursor(SF::Cursor::SizeHorizontal),
        size_vertical: system_cursor(SF::Cursor::SizeVertical),
        # Diagonal cursors: try Linux-specific first, fall back to cross-platform, then arrow
        size_nwse: system_cursor(SF::Cursor::SizeTopLeft, SF::Cursor::SizeTopLeftBottomRight),
        size_nesw: system_cursor(SF::Cursor::SizeBottomLeft, SF::Cursor::SizeBottomLeftTopRight))
    end

    # The first of `types` the system has, else the arrow
    private def system_cursor(*types : SF::Cursor::Type) : SF::Cursor
      cursor = SF::Cursor.new
      cursor.load_from_system(SF::Cursor::Arrow) unless types.any? { |type| cursor.load_from_system(type) }
      cursor
    end

    # Opens the window here (ensure_window), then starts as every window renderer does. A start + tick host drives the
    # frames itself: it must already be on the GUI thread (CrymbleUI.on_gui_thread) - the library cannot switch
    # threads per tick.
    def start(app : App) : Nil
      ensure_window
      super
    end

    # === LayerRenderer Abstract Method Implementations ===

    # Create SFML backend for layer
    def create_layer_backend(width : Int32, height : Int32) : RenderBackend
      CrSFMLBackend.acquire(width, height, @default_font)
    end

    # An offscreen SFML surface no layer owns (LayerRenderer#create_scratch_backend)
    def create_scratch_backend(width : Int32, height : Int32) : RenderBackend
      CrSFMLBackend.acquire(width, height, @default_font)
    end

    # Capture the composited frame to an image (for testing/debugging): every active layer composited into a surface
    # of the window's size by the window's own op (RenderBackend#composite - the live compositor's region, opacity and
    # blend), then read back. Counted as the GPU work it is - a surface, its clear, a composite per layer, a readback:
    # a diagnostic an SFML run makes is in that run's ledger, not beside it (Instrument matches production).
    def capture_composited_frame(app : App) : SF::Image
      window = @window.not_nil!
      w = window.size.x.to_i
      h = window.size.y.to_i
      frame = CrSFMLBackend.acquire(w, h, @default_font)
      frame.clear(Color.new(200, 200, 200, 255))
      if root = app.root
        clips = Hash(Widget, Rect?).new
        ancestry = Hash(Widget, Bool).new
        Layer.composite_order(root).each do |layer|
          bounds = layer.bounds
          next unless valid_layer_dimensions?(layer, bounds, ancestry, "capture")
          next unless backend = layer.backend
          # The live compositor's region (composite_region: clip, viewport-cache sample, snap) - one instrument, and
          # its clip judged as the live composite judges it
          clip = layer.owner_widget.try(&.ancestor_clip(clips))
          next if clip && !clip.paintable?
          next unless region = composite_region(layer, bounds, clip, backend.width, backend.height)
          frame.composite(backend, region.src_x, region.src_y, region.width, region.height, region.dest_x,
            region.dest_y, layer.opacity, layer.blend_mode)
        end
      end
      frame.display
      pixels = frame.capture_region_pixels(0, 0, w, h)
      frame.dispose # to the reaper: destroyed at the next frame boundary
      SF::Image.new(w.to_u32, h.to_u32).tap do |image|
        pixels.each_with_index do |px, i|
          image.set_pixel((i % w).to_u32, (i // w).to_u32, SF::Color.new((px >> 24).to_u8, (px >> 16 & 0xff).to_u8,
            (px >> 8 & 0xff).to_u8, (px & 0xff).to_u8))
        end
      end
    end

    # === WindowRenderer hooks ===

    protected def has_window? : Bool
      !@window.nil?
    end

    protected def window_open? : Bool
      @window.not_nil!.open?
    end

    protected def window_size : Size
      window = @window.not_nil!
      Size.new(window.size.x.to_f64, window.size.y.to_f64)
    end

    protected def poll_event : LibCSFML::Event?
      @window.not_nil!.poll_event
    end

    protected def close_window : Nil
      @window.try &.close
    end

    protected def display_window : Nil
      @window.not_nil!.display
    end

    # THE one drain point for released RenderTextures. Deliberately here and nowhere else:
    # after display, no layer's RenderTexture is the active render target, so destroying FBOs
    # cannot disturb the GL state SFML tracks mid-frame (the corruption mode the old pooling
    # attempt hit). CrSFMLBackend#dispose only enqueues; this is what actually frees.
    protected def after_display : Nil
      CrSFMLBackend.drain_reaper
    end

    protected def present_after_failure : Nil
      begin
        @window.not_nil!.display
      rescue
        return # the reaper waits for the next good frame: after a display that raised, the GL state is unknown
      end
      # What the recovery released is freed here, in the state the success path drains in (after display) - a
      # frame that keeps raising would otherwise park the working set in the reaper again and again.
      CrSFMLBackend.drain_reaper
    end

    protected def apply_window_title(title : String) : Nil
      @window.not_nil!.title = title
    end

    # Convert the CursorType to the SFML cursor loaded for it and install it
    protected def apply_cursor(cursor : CursorType) : Nil
      cursors = @cursors.not_nil!
      sf_cursor = case cursor
                  when CursorType::Text           then cursors.text
                  when CursorType::SizeHorizontal then cursors.size_horizontal
                  when CursorType::SizeVertical   then cursors.size_vertical
                  when CursorType::SizeNWSE       then cursors.size_nwse
                  when CursorType::SizeNESW       then cursors.size_nesw
                  else                                 cursors.arrow
                  end
      @window.not_nil!.mouse_cursor = sf_cursor
    end

    protected def on_window_resized(width : Int32, height : Int32) : Nil
      # Its drawing stays 1:1 with the window (no content scaling): the window backend's view follows the size
      @window_backend.not_nil!.resized(width, height)

      # Force re-apply cursor after window resize
      # OS takes over cursor during resize, we must reclaim it
      @window.not_nil!.mouse_cursor = @cursors.not_nil!.arrow
    end

    protected def window_backend : RenderBackend
      @window_backend.not_nil!
    end

    # Run the application with event loop: the blocking desktop loop - it waits for events (no timers) or until
    # the next timer, then runs the iteration WindowRenderer#tick runs too.
    # The loop runs on the GUI thread (CrymbleUI.on_gui_thread): the window is made there (start) and every frame runs
    # there, whatever blocks in a syscall.
    def run(app : App)
      # Set global app reference for widgets to trigger rebuilds
      Widget.app = app
      CrymbleUI.on_gui_thread { run_on_gui_thread(app) }
    end

    private def run_on_gui_thread(app : App) : Nil
      start(app)
      run_loop(app)
    end

    # BlockingLoop: the window's own wait (X11 and the others block in the system's event queue)
    protected def wait_event : LibCSFML::Event?
      @window.not_nil!.wait_event
    end

    protected def pause(span : Time::Span) : Nil
      sleep(span)
    end

    # === GLOBAL ZOOM HANDLING ===

    # === FONT RELOAD ON ZOOM ===
    #
    # IMPORTANT: do NOT recreate SF::Font on zoom change. SFML's Font keeps
    # an independent glyph atlas (Page) per character size in m_pages, so a
    # single Font instance correctly serves all zoom levels — recreating it
    # is pure waste.
    #
    # Note: the historical "fresh font per zoom" workaround was originally
    # added because of the Windows random-glyph-garbling bug. That was a
    # red herring: the real cause was missing GPU sync after texture
    # uploads in upstream SFML, which we fix out-of-tree (see
    # docs/WINDOWS_SFML_GL_SYNC_BUG.md and the patch alongside the lib at
    # locallib/sfml3/lib/win32/sfml-graphics-windows-glsync.patch).
    # Backend-specific font reload on zoom — overrides the LayerRenderer hook,
    # invoked from the shared apply_zoom_change. The renderer-agnostic backend/layer
    # invalidation + re-layout now lives in LayerRenderer (shared with TestRenderer).
    protected def reload_font_for_zoom
      # Refresh the SFMLFont wrapper (cheap, just a Crystal-side adapter).
      # Downstream code may hold onto the wrapper and expect a new instance
      # after zoom change to invalidate its caches.
      Widget.font = SFMLFont.new(@default_font)
    end
  end
end
