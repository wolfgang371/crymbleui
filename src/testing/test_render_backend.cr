require "../core/types"
require "../rendering/draw_primitive"
require "../rendering/render_backend"
require "../rendering/pixel_snap"
require "../rendering/clip_math"
require "./test_font"

module CrymbleUI
  module Testing
    # Headless render backend for testing layer rendering
    # Maintains a simple pixel buffer and implements basic drawing primitives
    # Tracks render operations for performance testing
    # Implements RenderBackend interface for use with LayerRenderer
    #
    # Its writes are CrSFMLBackend's: every shape and text BLENDS as SFML's default render states do (BlendAlpha:
    # colour = src * a + dst * (1 - a), alpha = srcA + dstA * (1 - a), a = srcA / 255, each channel rounded to nearest
    # as the GPU converts it), each pixel a primitive covers once (a rect outline's corners twice: production's four
    # edge rects overlap there); clear, clear_region, blit and copy_within REPLACE (a scissored clear, BlendNone).
    # The compositor (blit_to / blit_region_to, the window's paint_composite) is CrSFMLBackend#paint_composite's: the layer's opacity quantized to
    # its sprite alpha, then BlendAlpha (Additive: BlendAdd, Subtractive: BlendSubtract) onto the opaque window.
    # Deliberate divergences: set_pixel / set_pixels REPLACE - a spec's own plant (no production backend has one);
    # Multiply composites as Normal (production: BlendMultiply). Geometry is
    # simplified, named at the primitives: draw_line's ignored width, draw_circle's midpoint circle
    # (SFML: a 30-point polygon) and fill_triangle's truncated scanline spans (GL: pixel-centre coverage).
    class TestRenderBackend
      include RenderBackend

      getter width : Int32
      getter height : Int32

      # Pixel buffer: row-major order (y * width + x)
      @pixels : Array(Color)

      # Performance tracking
      getter primitive_count : Int32 = 0
      getter fill_rect_count : Int32 = 0
      getter draw_rect_count : Int32 = 0
      getter draw_line_count : Int32 = 0
      getter draw_text_count : Int32 = 0
      getter clear_count : Int32 = 0
      # A damage repaint's clears of THIS backend (the GPU ledger is process-wide, and counts a clear's pixels with every other clear's): how many, and
      # their area in whole pixels - so a spec can tell a whole repaint of one buffer from damage elsewhere
      getter clear_region_count : Int32 = 0
      getter clear_region_pixels : Int64 = 0
      # Its copy_within calls (GpuWork's moves are process-wide): how many, and the last one's rect and delta
      getter move_count : Int32 = 0
      getter last_move : {Rect, Int32, Int32}? = nil
      # Opt-in: every clear of THIS backend, in buffer pixels (a whole clear as the whole buffer) - so a spec can tell
      # which part of a buffer a pass repainted; nil records nothing
      property clear_log : Array(Rect)? = nil
      # Opt-in: every rect THIS backend is handed to fill - a fill_rect's bounds, each of a draw_rect's four edge rects,
      # a draw_image's bounds - as handed (before the clip): so a spec can check where a draw's edges lie (the window's
      # draws: on whole pixels); nil records nothing. Logged: fills, outlines and images handed to the buffer - rects.
      # Lines, triangles and circles are NOT logged.
      property fill_log : Array(Rect)? = nil
      # A seeded defect for the validator's self-tests: while set, copy_within moves nothing (it still counts)
      property drop_moves : Bool = false

      # Clipping bug detection: tracks blit attempts at negative coordinates.
      # Both render the partial sprite, scissored by the target's clip — this counter is a
      # smell detector for layer-level clipping bugs in ScrollView, not a divergence.
      getter negative_blit_count : Int32 = 0
      getter blit_count : Int32 = 0             # full-texture blits (harness)

      # The clip (scissor-test simulation, matching SFML): RenderBackend's stack and device box (@clip_box, the box
      # CrSFMLBackend hands the GPU, from the same ClipMath.device_box), recomputed at push/pop only - deriving it per
      # pixel instead walked the stack and allocated on every write.

      # `pixels: false`: no pixel store - every call counts as it would (the GPU ledger, this backend's counters) and
      # paints nothing; a readback raises. The scorecard's measuring renderer: its instructions are the library's, not
      # a software rasterizer's.
      getter? pixel_store : Bool

      def initialize(@width : Int32, @height : Int32, background : Color = Color.new(255, 255, 255, 255),
                     pixels : Bool = true)
        @pixel_store = pixels
        @pixels = TestRenderBackend.buffer(@width, @height, background, pixels)
        @@census.try(&.<< self)
        made_surface
      end

      # A window buffer (TestRenderer's): white, as a new surface's buffer starts, but no surface - it stands for
      # SFML's window, which is none (RenderBackend#made_surface). The size as a pair: the surface constructor's
      # overload is taken by (width, height).
      def self.window(width : Int32, height : Int32, pixels : Bool = true) : TestRenderBackend
        new({width, height}, pixels)
      end

      private def initialize(size : {Int32, Int32}, pixels : Bool)
        @width, @height = size
        @pixel_store = pixels
        @pixels = TestRenderBackend.buffer(@width, @height, Color.new(255, 255, 255, 255), pixels)
      end

      # Strict: a render backend dimension is non-negative by definition. SFML's
      # RenderTexture.new(.to_u32) turns a negative Int into a huge UInt ("Arithmetic
      # overflow"); the lenient pixel buffer used to silently mask that. Fail loudly so
      # a layout bug that produces a negative size is caught headlessly, not in prod.
      protected def self.buffer(width : Int32, height : Int32, background : Color, pixels : Bool) : Array(Color)
        if width < 0 || height < 0
          raise ArgumentError.new("TestRenderBackend: negative dimensions #{width}x#{height} — a layout bug produced a negative size")
        end
        size = pixels ? width * height : 0
        Array(Color).build(size) { |buffer| fill_pixels(buffer, size, background); size }
      end

      # CENSUS — an OPT-IN registry of every backend created while it is armed. Exists so a spec
      # can ask the general question ("is any UNREACHABLE backend still unreleased?") instead of
      # the fixture-specific one ("was this particular widget's backend released?"). The general
      # form is what catches a NEW stranding site: it does not care whether a widget was held in
      # @children, in layer.widgets, in an overlay list, or in some container invented later.
      #
      # Off by default and nil-checked on a cold path: an always-on registry would pin every
      # backend the whole suite ever makes, and the suite makes a great many.
      @@census : Array(TestRenderBackend)? = nil

      # TEXT LOGS - two opt-in records of every draw_text this process makes, as paint_text receives them:
      # - text_log: {text, size} (`[] of {String, Float64}`). A public surface: dependents arm it, so its type stays.
      # - text_draws: {the backend, text, position, size} (`[] of TextDraw`; the position before the backend snaps
      #   it). Lets a spec tell the size a glyph was RASTERISED at from the pixels it left (a stretched image and a
      #   text drawn at the final size can share an ink height), and measure a text's ink where the renderer placed
      #   it on which surface (a scaled text below a fitted). While armed it holds the backends it names.
      # Either is armed without the other, or both. Both live in ONE nilable sink, created when a log is armed and
      # dropped when both are nil again, so paint_text pays one load and one branch when they are off, as it always
      # did (the scorecard counts its instructions). Off (nil) by default; a spec disarms what it armed when done.
      alias TextDraw = {TestRenderBackend, String, Vec2, Float64}

      private class TextSink
        property log : Array({String, Float64})?
        property draws : Array(TextDraw)?

        def initialize(@log, @draws)
        end

        def record(backend : TestRenderBackend, text : String, position : Vec2, size : Float64) : Nil
          @log.try(&.<<({text, size}))
          @draws.try(&.<<({backend, text, position, size}))
        end
      end

      @@text_sink : TextSink? = nil

      def self.text_log : Array({String, Float64})?
        @@text_sink.try(&.log)
      end

      def self.text_log=(log : Array({String, Float64})?) : Array({String, Float64})?
        set_text_logs(log, text_draws)
        log
      end

      def self.text_draws : Array(TextDraw)?
        @@text_sink.try(&.draws)
      end

      def self.text_draws=(draws : Array(TextDraw)?) : Array(TextDraw)?
        set_text_logs(text_log, draws)
        draws
      end

      private def self.set_text_logs(log : Array({String, Float64})?, draws : Array(TextDraw)?) : Nil
        @@text_sink = (log || draws) ? TextSink.new(log, draws) : nil
      end

      # IMAGE LOG - likewise for every image draw this process makes: {the source's identity, the destination rect,
      # the tint}, as paint_image receives them. Headless paints no image, so this is how a spec tells two images apart.
      # The identity is the key, and for embedded bytes the key with their size and FNV-1a 64 digest (image_identity):
      # one key over other bytes is another image. Off (nil) by default, and then nothing is computed; a spec arms it with
      # `[] of ...`.
      class_property image_log : Array({String, Rect, Color})? = nil

      # A surface a spec makes and keeps as its own instrument: held by the running example (SpecSurfaces.current) and
      # released when it ends - unless a layer took it meanwhile (then the layer holds it, and a layer dropped
      # without its release leaves a stray). Outside an example it is a plain surface: the spec releases it.
      def self.fixture(width : Int32, height : Int32, background : Color = Color.new(255, 255, 255, 255),
                       pixels : Bool = true) : TestRenderBackend
        new(width, height, background, pixels: pixels).tap { |made| SpecSurfaces.current.try(&.hold(made)) }
      end

      def self.census_start : Nil
        @@census = [] of TestRenderBackend
      end

      # Made by TestRenderer#create_scratch_backend: the cache validator's fresh render (a census of what the app
      # allocates leaves these out - they exist only in the -Dcache_validation build and are disposed at once)
      property scratch = false

      # How many backends were created since census_start, recording on - "did this frame make any?".
      def self.census_size : Int32
        @@census.try(&.size) || 0
      end

      # Everything created since census_start. Stops recording.
      def self.census_take : Array(TestRenderBackend)
        taken = @@census || [] of TestRenderBackend
        @@census = nil
        taken
      end

      # The region writes may land in: the clip box (or the whole buffer when there is no
      # clip) intersected with the buffer. Bulk primitives clamp their destination to this
      # ONCE rather than testing every pixel — which is both what the GPU does (a scissor is
      # a rect intersection, not a per-pixel predicate) and cheaper than the per-pixel path
      # it makes them consistent with.
      #
      # NORMALISED so it can never invert. ClipMath legitimately returns boxes that miss
      # the buffer entirely — a disjoint stack collapses to a degenerate box at, say,
      # {1000,1000,1000,1000} — and a naive intersection then yields x0 > x1, which its
      # consumers cannot take: `clamp(bx1, bx2)` raises on an inverted range, and
      # composite_rows refuses a rect outside the box.
      protected def writable_box : Tuple(Int32, Int32, Int32, Int32)
        box = @clip_box
        return {0, 0, @width, @height} if box.nil?
        x0 = box[0].clamp(0, @width)
        y0 = box[1].clamp(0, @height)
        {x0, y0, box[2].clamp(x0, @width), box[3].clamp(y0, @height)}
      end

      # Fill a half-open device box {x0, y0, x1, y1} — x1/y1 EXCLUSIVE, the same convention
      # ClipMath uses. The ONE place a bulk write happens, so the empty-box guard exists
      # once instead of in each caller.
      # `blend`: a fill_rect's translucent colour, blended per pixel (BlendAlpha); else the colour is stored, as a clear
      # (and an opaque fill, its own blend) writes it.
      private def fill_span(x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32, color : Color, blend : Bool) : Nil
        return if x0 >= x1 || y0 >= y1 # empty, or inverted (a fill_rect of negative size): nothing to write
        unless x0 >= 0 && y0 >= 0 && x1 <= @width && y1 <= @height
          raise ArgumentError.new("fill_span: box {#{x0}, #{y0}, #{x1}, #{y1}} outside the #{@width}x#{@height} buffer")
        end
        base = @pixels.to_unsafe
        if blend
          (y0...y1).each do |y|
            row = base + y * @width
            x = x0.to_i64
            while x < x1
              (row + x).value = over(color, (row + x).value)
              x += 1
            end
          end
          return
        end
        cols = x1 - x0
        if cols == @width # whole rows are one contiguous run
          TestRenderBackend.fill_pixels(base + y0 * @width, cols * (y1 - y0), color)
          return
        end
        first = base + (y0 * @width + x0)
        TestRenderBackend.fill_pixels(first, cols, color)
        (y0 + 1...y1).each { |y| (base + (y * @width + x0)).copy_from(first, cols) }
      end

      # `count` copies of `color` from `ptr` on: one store, then the written prefix memcpy'd onto the rest,
      # doubling each time. Pointer#fill stores element by element - in the debug build the specs run in,
      # a call per pixel, and filling was a third of the suite's time (measured 2026-10-21).
      protected def self.fill_pixels(ptr : Pointer(Color), count : Int32, color : Color) : Nil
        return if count <= 0 # a 0xN buffer has no memory behind its pointer
        ptr.value = color
        done = 1
        while done < count
          n = Math.min(done, count - done)
          (ptr + done).copy_from(ptr, n)
          done += n
        end
      end

      # Is this device pixel inside the clip? Four integer comparisons against the box
      # CrSFMLBackend hands to the GPU — the same box, from the same function.
      private def point_in_clip?(x : Int32, y : Int32) : Bool
        box = @clip_box
        return true if box.nil? # No clip = everything visible
        x >= box[0] && y >= box[1] && x < box[2] && y < box[3]
      end

      # Reset performance counters
      def reset_counters
        @primitive_count = 0
        @fill_rect_count = 0
        @draw_rect_count = 0
        @draw_line_count = 0
        @draw_text_count = 0
        @clear_count = 0
        @negative_blit_count = 0
        @blit_count = 0
      end

      # Headless mirror of the SFML release path. The pixel buffer is ordinary Crystal memory the
      # collector could reclaim on its own, so this is not about freeing bytes — it is about making
      # release OBSERVABLE and use-after-release LOUD. Headless can then witness the release defect
      # class deterministically (`disposed?`), where SFML can only show it as drifting RSS.
      protected def release_payload : Nil
        @pixels = Array(Color).new(0)
      end

      # An image: headless paints none, and answers drawn when production could read it - embedded bytes, or the key
      # a readable file (SFML and the web draw nothing for a source they cannot read: no sprite to count). Bytes that
      # do not decode are not detected here.
      protected def paint_image(source : ImageSource, bounds : Rect, color : Color) : Bool
        @fill_log.try(&.<<(bounds))
        @@image_log.try(&.<<({image_identity(source), bounds, color}))
        !source.bytes.nil? || File.readable?(source.key)
      end

      # The image log's identity of a source: its key; with embedded bytes, the key, their size and their FNV-1a 64
      # digest, 16 hex digits (the scorecard's digest: deterministic on every platform, no library)
      private def image_identity(source : ImageSource) : String
        return source.key unless bytes = source.bytes
        h = 0xcbf29ce484222325_u64
        bytes.each { |b| h = (h ^ b) &* 0x100000001b3_u64 }
        "#{source.key} (#{bytes.size} bytes, fnv1a64 #{h.to_s(16).rjust(16, '0')})"
      end

      # A readback of a backend without pixels is a scenario reading what was never painted: loud
      private def require_pixels(what : String) : Nil
        raise "#{what}: this TestRenderBackend has no pixels (pixels: false)" unless @pixel_store
      end

      # Get pixel color at (x, y)
      def get_pixel(x : Int32, y : Int32) : Color?
        assert_live("get_pixel")
        require_pixels("get_pixel")
        return nil if x < 0 || x >= @width || y < 0 || y >= @height
        @pixels[y * @width + x]
      end

      # Set pixel color at (x, y) - respects current clip region
      def set_pixel(x : Int32, y : Int32, color : Color)
        assert_live("set_pixel")
        require_pixels("set_pixel")
        return if x < 0 || x >= @width || y < 0 || y >= @height
        return unless point_in_clip?(x, y) # Clip check
        @pixels[y * @width + x] = color
      end

      # Get pixels from rectangular region (for background memorization)
      # Returns array in row-major order (top-to-bottom, left-to-right)
      protected def read_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(Color)
        require_pixels("get_pixels")
        Array(Color).new(w * h) { |i| @pixels[(y + i // w) * @width + x + i % w] }
      end

      # Capture rectangular region of pixels as packed UInt32 (RGBA: R in high byte)
      # Used by cache validation framework for pixel comparison
      protected def read_region_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(UInt32)
        require_pixels("capture_region_pixels")
        result = Array(UInt32).new(w * h, 0_u32)
        h.times do |dy|
          w.times do |dx|
            px = x + dx
            py = y + dy
            if color = get_pixel(px, py)
              result[dy * w + dx] = (color.r.to_u32 << 24) | (color.g.to_u32 << 16) | (color.b.to_u32 << 8) | color.a.to_u32
            end
          end
        end
        result
      end

      # Save buffer to PPM image file (no dependencies required)
      def save_ppm(path : String)
        assert_live("save_ppm")
        require_pixels("save_ppm")
        File.open(path, "w") do |f|
          f.puts "P3"
          f.puts "#{@width} #{@height}"
          f.puts "255"
          @height.times do |y|
            @width.times do |x|
              px = @pixels[y * @width + x]
              f.print "#{px.r} #{px.g} #{px.b} "
            end
            f.puts
          end
        end
      end

      # Set pixels in rectangular region (for background restoration)
      # Expects array in row-major order (top-to-bottom, left-to-right)
      def set_pixels(x : Int32, y : Int32, width : Int32, height : Int32, pixels : Array(Color))
        assert_live("set_pixels")
        require_pixels("set_pixels")
        height.times do |dy|
          width.times do |dx|
            idx = dy * width + dx
            next if idx >= pixels.size  # Safety check
            set_pixel(x + dx, y + dy, pixels[idx])
          end
        end
      end

      # Clear entire buffer to color
      protected def paint_clear(color : Color) : Nil
        @clear_count += 1
        @clear_log.try(&.<<(Rect.new(0.0, 0.0, @width.to_f64, @height.to_f64)))
        return unless @pixel_store
        # SFML applies the view's scissor to `clear` as well as to draws, so this one does too:
        # a clear while a clip is live fills only the clip (no production site does that).
        x1, y1, x2, y2 = writable_box
        fill_span(x1, y1, x2, y2, color, blend: false)
      end

      # A damage repaint's clear: one rect, inside the clip in force - not counted as a clear (clear_count)
      protected def paint_clear_region(rect : Rect, color : Color) : Nil
        @clear_region_count += 1
        @clear_region_pixels &+= (rect.width * rect.height).round.to_i64
        @clear_log.try(&.<<(rect))
        return unless @pixel_store
        x1, y1, x2, y2 = writable_box # the rect is the clip in force: clear_region pushed it
        fill_span(x1, y1, x2, y2, color, blend: false)
      end

      # Fill rectangle with color.
      # Pixel-coverage MUST match the SFML GPU rasterizer: a pixel is filled iff its CENTER
      # (i + 0.5) lies inside the rect — NOT floor(edge). The old floor(x+w) under-filled the right/
      # bottom edge by 1px whenever the edge fell on a fractional coordinate, so the headless backend
      # DIVERGED from SFML at sub-pixel boundaries — inventing 1px edge strips that don't exist live
      # and making headless pixel tests untrustworthy. Center-coverage: first covered pixel i has
      # i+0.5 >= left  → i = ceil(left - 0.5); past-the-end has i+0.5 >= right → i = ceil(right - 0.5).
      protected def paint_fill_rect(bounds : Rect, color : Color) : Nil
        @primitive_count += 1  # Count all primitives
        @fill_rect_count += 1
        @fill_log.try(&.<<(bounds))
        fill_box(bounds, color) if @pixel_store
      end

      # One filled rect's pixels: clamped to the CLIP, not merely the buffer (production scissors a fill like any other
      # draw), by centre coverage (the SFML rasterizer model)
      private def fill_box(bounds : Rect, color : Color) : Nil
        return if color.a == 0 # BlendAlpha leaves every pixel as it is
        bx1, by1, bx2, by2 = writable_box
        x0 = (bounds.x - 0.5).ceil.to_i.clamp(bx1, bx2)
        y0 = (bounds.y - 0.5).ceil.to_i.clamp(by1, by2)
        x1 = (bounds.x + bounds.width - 0.5).ceil.to_i.clamp(bx1, bx2)
        y1 = (bounds.y + bounds.height - 0.5).ceil.to_i.clamp(by1, by2)
        fill_span(x0, y0, x1, y1, color, blend: color.a != 255) # an opaque colour is its own blend: stored
      end

      # One pixel as a primitive covers it: blended (BlendAlpha), inside the buffer and the clip
      private def blend_pixel(x : Int32, y : Int32, color : Color) : Nil
        return if color.a == 0 || x < 0 || x >= @width || y < 0 || y >= @height
        set_pixel(x, y, color.a == 255 ? color : over(color, @pixels[y * @width + x])) # set_pixel: the clip
      end

      # SFML's BlendAlpha of `src` over `dst`
      private def over(src : Color, dst : Color) : Color
        a = src.a / 255.0
        b = 1.0 - a
        Color.new(unorm(src.r * a + dst.r * b), unorm(src.g * a + dst.g * b), unorm(src.b * a + dst.b * b),
          unorm(src.a + dst.a * b))
      end

      # A channel as the GPU stores it: clamped to 0..255, then rounded to nearest. Plain comparisons and a truncation,
      # not clamp/round: in the debug build the specs run in those are calls, and the compositor runs this per channel.
      private def unorm(x : Float64) : UInt8
        x <= 0.0 ? 0_u8 : (x >= 255.0 ? 255_u8 : (x + 0.5).to_i.to_u8)
      end

      # The opacity CrSFMLBackend#paint_composite composites a layer at: below 1 its sprite alpha
      # (opacity * 255).to_u8, truncated - an opacity that cannot be quantized raises there, so it does here; at 1 or
      # more (and NaN) it sets none.
      private def composite_opacity(opacity : Float64) : Float64
        return 1.0 unless opacity < 1.0
        (opacity * 255).to_u8 / 255.0
      rescue OverflowError
        raise ArgumentError.new("composite opacity #{opacity}: the sprite alpha (opacity * 255).to_u8 overflows")
      end

      # Four filled edges INSIDE bounds, `width` thick - what CrSFMLBackend and the web backend draw (four filled rects,
      # not SFML's outline_thickness), each a fill: a translucent outline's corners blend twice, as theirs do
      protected def paint_rect(bounds : Rect, color : Color, width : Float64) : Nil
        @primitive_count += 1  # Count all primitives
        @draw_rect_count += 1
        log = @fill_log
        return unless @pixel_store || log # the measuring renderer (no pixels, no log): counted, nothing more
        edges = {Rect.new(bounds.x, bounds.y, bounds.width, width),
                 Rect.new(bounds.x, bounds.y + bounds.height - width, bounds.width, width),
                 Rect.new(bounds.x, bounds.y, width, bounds.height),
                 Rect.new(bounds.x + bounds.width - width, bounds.y, width, bounds.height)}
        log.try { |l| edges.each { |edge| l << edge } }
        edges.each { |edge| fill_box(edge, color) } if @pixel_store
      end

      # Draw line from (x1, y1) to (x2, y2) with width - simple Bresenham's algorithm
      # Note: width parameter accepted but simplified rendering (just draws center line)
      # For proper thick lines, would need to draw perpendicular pixels at each point
      protected def paint_line(x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64, color : Color,
                               width : Float64) : Nil
        @primitive_count += 1  # Count all primitives
        @draw_line_count += 1
        return unless @pixel_store
        ix1 = x1.to_i
        iy1 = y1.to_i
        ix2 = x2.to_i
        iy2 = y2.to_i

        dx = (ix2 - ix1).abs
        dy = (iy2 - iy1).abs
        sx = ix1 < ix2 ? 1 : -1
        sy = iy1 < iy2 ? 1 : -1
        err = dx - dy

        x = ix1
        y = iy1

        loop do
          blend_pixel(x, y, color)
          break if x == ix2 && y == iy2

          e2 = 2 * err
          if e2 > -dy
            err -= dy
            x += sx
          end
          if e2 < dx
            err += dx
            y += sy
          end
        end
      end

      # Draw circle at center with radius (simplified rendering for tests)
      protected def paint_circle(center_x : Float64, center_y : Float64, radius : Float64, color : Color,
                                 fill : Bool) : Nil
        @primitive_count += 1
        return unless @pixel_store
        # The midpoint circle, each pixel it covers blended once, as SFML covers a pixel once per shape: filled, one
        # span per row (the widest of the octants' nested spans there); outlined, each octant point once (they
        # coincide only within one step, where y is 0 or x equals y: y rises strictly while x >= y).
        cx = center_x.to_i
        cy = center_y.to_i
        r = radius.to_i
        return if r < 0
        half = Array(Int32).new(r + 1, -1) if fill # the filled span's half-width per |row offset|
        x = r
        y = 0
        err = 0
        while x >= y
          if h = half
            h[y] = x if x > h[y]
            h[x] = y if y > h[x]
          else
            blend_quad(cx, cy, x, y, color)
            blend_quad(cx, cy, y, x, color) unless x == y
          end
          y += 1
          err += 1 + 2*y
          if 2*(err-x) + 1 > 0
            x -= 1
            err += 1 - 2*x
          end
        end
        half.try do |h|
          (-r..r).each do |dy|
            next if (w = h[dy.abs]) < 0
            (cx - w..cx + w).each { |px| blend_pixel(px, cy + dy, color) }
          end
        end
      end

      # The four points (cx +- dx, cy +- dy), each once (a zero offset is one point, not two)
      private def blend_quad(cx : Int32, cy : Int32, dx : Int32, dy : Int32, color : Color) : Nil
        blend_pixel(cx + dx, cy + dy, color)
        blend_pixel(cx - dx, cy + dy, color) unless dx == 0
        blend_pixel(cx + dx, cy - dy, color) unless dy == 0
        blend_pixel(cx - dx, cy - dy, color) unless dx == 0 || dy == 0
      end

      # Fill triangle using scanline algorithm
      protected def paint_triangle(p1 : Vec2, p2 : Vec2, p3 : Vec2, color : Color) : Nil
        @primitive_count += 1
        return unless @pixel_store
        # Sort vertices by Y coordinate
        vertices = [p1, p2, p3].sort_by(&.y)
        v0, v1, v2 = vertices[0], vertices[1], vertices[2]

        # Simple scanline fill
        y0, y1, y2 = v0.y.to_i, v1.y.to_i, v2.y.to_i

        (y0..y2).each do |y|
          next if y < 0 || y >= @height

          # Calculate x intersections at this scanline
          if y < y1
            # Upper part of triangle (v0 to v1, v0 to v2)
            t1 = (y1 == y0) ? 0.0 : (y - y0).to_f / (y1 - y0)
            t2 = (y2 == y0) ? 0.0 : (y - y0).to_f / (y2 - y0)
            x1 = v0.x + t1 * (v1.x - v0.x)
            x2 = v0.x + t2 * (v2.x - v0.x)
          else
            # Lower part of triangle (v1 to v2, v0 to v2)
            t1 = (y2 == y1) ? 0.0 : (y - y1).to_f / (y2 - y1)
            t2 = (y2 == y0) ? 0.0 : (y - y0).to_f / (y2 - y0)
            x1 = v1.x + t1 * (v2.x - v1.x)
            x2 = v0.x + t2 * (v2.x - v0.x)
          end

          # Draw horizontal span
          x_min, x_max = [x1.to_i, x2.to_i].minmax
          (x_min..x_max).each do |x|
            blend_pixel(x, y, color)
          end
        end
      end

      # Draw text at position using "barcode" rendering
      # Each character draws 2 vertical lines based on 2 LSBs of char code
      # This makes text visible and testable without real font support
      protected def paint_text(text : String, position : Vec2, color : Color, size : Float64) : Nil
        @draw_text_count += 1
        @@text_sink.try(&.record(self, text, position, size))
        paint_glyphs(text, position, color, size) if @pixel_store
      end

      # The text's box: from this backend's font (approximate: SFML's metrics differ)
      protected def text_box(text : String, position : Vec2, size : Float64) : Rect
        lines = 1
        longest = run = 0
        text.each_char { |c| c == '\n' ? (lines += 1; run = 0) : (run += 1; longest = run if run > longest) }
        pitch = (size * TestFont::CHAR_WIDTH_RATIO).to_i.clamp(4, 20)
        Rect.new(position.x, position.y, (longest * pitch).to_f64, lines * TestFont.line_step(size))
      end

      private def paint_glyphs(text : String, position : Vec2, color : Color, size : Float64) : Nil
        # Pitch comes from the FONT, not from a second copy of the ratio here: the two must
        # agree or every horizontal pixel claim in the suite is measured against a width the
        # font never reported.
        char_width = (size * TestFont::CHAR_WIDTH_RATIO).to_i.clamp(4, 20)
        # The line SLOT comes from the headless font, not from a second local formula: the
        # two must agree about where line k sits or a multi-line claim is unreadable. The
        # glyph's INK is then capped to the slot, because the existing clamp floors at 6px
        # and would otherwise make ink TALLER than the step below size 6 — an instrument
        # contradicting itself, which is the failure this whole pass exists to prevent.
        line_step = TestFont.line_step(size)
        char_height = size.to_i.clamp(6, 30)
        char_height = line_step.to_i if line_step < char_height
        # Same snap as the SFML text path — headless ink lands on production's pixel.
        origin_x = PixelSnap.snap(position.x).to_i
        x = origin_x
        y = PixelSnap.snap(position.y).to_i
        line = 0

        text.each_char do |char|
          if char == '\n'
            # SFML renders `\n` natively, so the headless backend must too: back to the
            # origin column, down one slot. Snapped from the ORIGIN each time rather than
            # accumulated, so line k lands on the same device row the font's k * step
            # predicts and rounding cannot drift across a long block.
            line += 1
            x = origin_x
            y = PixelSnap.snap(position.y + line * line_step).to_i
            next
          end
          code = char.ord
          # Draw 2 vertical stripes based on 2 LSBs
          # LSB 0 -> left stripe, LSB 1 -> right stripe
          stripe_width = (char_width // 3).clamp(1, 4)

          if (code & 0x01) != 0  # LSB 0 set -> left stripe
            draw_vertical_stripe(x, y, stripe_width, char_height, color)
          end
          if (code & 0x02) != 0  # LSB 1 set -> right stripe
            draw_vertical_stripe(x + char_width - stripe_width, y, stripe_width, char_height, color)
          end

          x += char_width
        end
      end

      # Helper: draw a filled vertical stripe
      private def draw_vertical_stripe(x : Int32, y : Int32, width : Int32, height : Int32, color : Color)
        height.times do |dy|
          width.times do |dx|
            blend_pixel(x + dx, y + dy, color)
          end
        end
      end

      # Nothing to flush headless (SFML needs this to finalize a texture)
      protected def paint_display : Nil
      end

      # Debug: print ASCII representation of buffer (for small buffers)
      def to_ascii(palette : Hash(Color, Char) = {} of Color => Char) : String
        assert_live("to_ascii")
        lines = [] of String
        @height.times do |y|
          line = String.build do |str|
            @width.times do |x|
              color = get_pixel(x, y).not_nil!
              str << (palette[color]? || '.')
            end
          end
          lines << line
        end
        lines.join('\n')
      end

      # Check for transparent pixels in a region (for debugging Inspector panel issue)
      # Returns count of transparent pixels found
      def check_transparent_pixels(x_start : Int32, y_start : Int32, width : Int32, height : Int32, context : String = "") : Int32
        assert_live("check_transparent_pixels")
        transparent_count = 0
        height.times do |y|
          width.times do |x|
            color = get_pixel(x_start + x, y_start + y)
            if color && color.a < 255
              transparent_count += 1
            end
          end
        end
        transparent_count
      end

      # Blit/composite this buffer onto target buffer at specified position
      # Supports two blend modes:
      # - BLEND mode (use_alpha_blend=true): Alpha blending, transparent pixels show target through (compositor)
      # - COPY mode (use_alpha_blend=false): Replace pixels even if transparent (widget restoration)
      # clip_width/clip_height specify the visible portion to blit (defaults to full buffer)
      # opacity: Layer opacity multiplier, applied to source alpha during blending
      #
      # The region (0, 0, clip_width, clip_height) of this buffer: clip_width/clip_height are a
      # SOURCE-side crop supplied by the caller and NOT derived from this backend - the compositor
      # passes cover()-rounded layer bounds against a span()-sized buffer - and blit_region_to bounds
      # the region by the buffer, so a row cannot read into the next one.
      def blit_to(target : TestRenderBackend, offset_x : Int32, offset_y : Int32, clip_width : Int32 = @width, clip_height : Int32 = @height, use_alpha_blend : Bool = true, opacity : Float64 = 1.0, blend_mode : BlendMode = BlendMode::Normal)
        assert_live("blit_to")
        assert_live_other(target, "blit_to", "target")
        blit_region_to(target, 0, 0, clip_width, clip_height, offset_x, offset_y, use_alpha_blend, opacity, blend_mode)
      end

      # The compositing kernel behind blit_region_to (and so blit_to): `rows` x `cols` pixels from
      # (src_x0, src_y0) here onto (dst_x0, dst_y0) of the target, the rect already clipped to both
      # buffers and to the target's writable box - exactly the pixels a per-pixel get/set loop would
      # write, since get_pixel answers nil outside the source and set_pixel drops what the box excludes.
      # Each arm writes what production composites - BlendAlpha / BlendAdd / BlendSubtract at the layer's sprite
      # alpha (composite_opacity), each channel through unorm; the per-pixel reference restated from those rules in
      # spec/rendering/blit_region_fast_path_spec.cr holds them to it.
      private def composite_rows(target : TestRenderBackend, src_x0 : Int32, src_y0 : Int32, dst_x0 : Int32,
                                 dst_y0 : Int32, cols : Int32, rows : Int32, use_alpha_blend : Bool,
                                 sprite_opacity : Float64, blend_mode : BlendMode) : Nil
        tx1, ty1, tx2, ty2 = target.writable_box # the clamp: callers clip, this refuses a rect they did not
        unless cols >= 0 && rows >= 0 && dst_x0 >= tx1 && dst_y0 >= ty1 && dst_x0 + cols <= tx2 && dst_y0 + rows <= ty2 &&
               src_x0 >= 0 && src_y0 >= 0 && src_x0 + cols <= @width && src_y0 + rows <= @height
          raise ArgumentError.new("composite_rows: rect outside the source buffer or the target's writable box")
        end
        # Row POINTERS, not indices. Both rows are already known to be inside both buffers —
        # that is what the clipping above establishes — so re-deriving and bounds-checking the
        # index for every pixel is pure overhead, and this is the hottest loop in the headless
        # renderer by a wide margin: one idle frame of a real app composites ~3.6M pixels here
        # (measured 2026-09-12: 183ms of a 290ms frame, 63%, while painting nothing at all).
        # `while`, not `cols.times do |j|`: the specs build in DEBUG mode, where the block is a
        # real closure call per pixel rather than an inlined loop body.
        # `(row + j).value`, not `row[j]`, with an Int64 `j`, for the same reason: in a debug build
        # Pointer#[] / #[]= are real calls (each through Pointer#+(Int) and a to_i64), while
        # Pointer#+(Int64) and #value are primitives, inlined even there. Measured 2026-10-26: the
        # fast suite's run phase 24 -> 16 s CPU-bound (slice sum 359 -> 234 s), results identical.
        src_base = @pixels.to_unsafe
        dst_base = target.@pixels.to_unsafe
        if !use_alpha_blend
          # COPY mode: one memcpy per row - copy_from, not `@pixels[offset, cols]`, which allocates
          # an Array per row. memcpy cannot overlap, so a backend never copies onto itself.
          raise ArgumentError.new("composite_rows copies rows with copy_from, which cannot overlap: blit onto another backend") if target.same?(self)
          r = 0
          while r < rows
            (dst_base + ((dst_y0 + r) * target.width + dst_x0)).copy_from(src_base + ((src_y0 + r) * @width + src_x0), cols)
            r += 1
          end
        elsif sprite_opacity == 1.0 && blend_mode.normal?
          # Normal blend at full opacity, the compositor's case: copy opaque pixels, blend semi-transparent.
          # Self-safe in itself (it walks per pixel), but it has always refused a self-blit and still does.
          raise ArgumentError.new("composite_rows: a Normal blend at full opacity onto the same backend is refused") if target.same?(self)
          r = 0
          while r < rows
            src_row = src_base + ((src_y0 + r) * @width + src_x0)
            dst_row = dst_base + ((dst_y0 + r) * target.width + dst_x0)
            j = 0_i64
            while j < cols
              src_color = (src_row + j).value
              if src_color.a == 255
                (dst_row + j).value = src_color
              elsif src_color.a > 0
                bg = (dst_row + j).value
                a = src_color.a / 255.0
                (dst_row + j).value = Color.new(
                  unorm(src_color.r * a + bg.r * (1 - a)),
                  unorm(src_color.g * a + bg.g * (1 - a)),
                  unorm(src_color.b * a + bg.b * (1 - a)),
                  255_u8
                )
              end
              j += 1
            end
            r += 1
          end
        else
          # Additive, Subtractive, Multiply (which blends as Normal) and any opacity but 1.0 (quantized by the
          # caller, composite_opacity). The effective alpha takes 256 values per call, so it is a table: a zero is
          # skipped. The walk is row-major over the rect, so even a backend blended onto itself reads in that order.
          # Every arm clamps, then rounds (unorm), as the GPU does.
          alphas = uninitialized StaticArray(Float64, 256)
          alpha_of = alphas.to_unsafe
          a = 0
          while a < 256
            alpha_of[a] = (a.to_u8 / 255.0) * sprite_opacity
            a += 1
          end
          r = 0
          while r < rows
            src_row = src_base + ((src_y0 + r) * @width + src_x0)
            dst_row = dst_base + ((dst_y0 + r) * target.width + dst_x0)
            j = 0_i64
            while j < cols
              src_color = (src_row + j).value
              effective_alpha = (alpha_of + src_color.a.to_i64).value
              if effective_alpha == 0.0
                # fully transparent: nothing to write
              elsif blend_mode.additive?
                bg = (dst_row + j).value
                (dst_row + j).value = Color.new(
                  unorm(bg.r + src_color.r * effective_alpha),
                  unorm(bg.g + src_color.g * effective_alpha),
                  unorm(bg.b + src_color.b * effective_alpha),
                  255_u8
                )
              elsif blend_mode.subtractive?
                bg = (dst_row + j).value
                (dst_row + j).value = Color.new(
                  unorm(bg.r - src_color.r * effective_alpha),
                  unorm(bg.g - src_color.g * effective_alpha),
                  unorm(bg.b - src_color.b * effective_alpha),
                  255_u8
                )
              elsif effective_alpha >= 1.0
                (dst_row + j).value = src_color
              else
                bg = (dst_row + j).value
                (dst_row + j).value = Color.new(
                  unorm(src_color.r * effective_alpha + bg.r * (1 - effective_alpha)),
                  unorm(src_color.g * effective_alpha + bg.g * (1 - effective_alpha)),
                  unorm(src_color.b * effective_alpha + bg.b * (1 - effective_alpha)),
                  255_u8
                )
              end
              j += 1
            end
            r += 1
          end
        end
      end

      # Blit entire source backend to this backend at specified position
      # Uses COPY mode (matches SFML's BlendNone): a reallocated layer buffer takes its old pixels as they were
      protected def paint_blit(source : RenderBackend, dest_x : Int32, dest_y : Int32) : Nil
        @blit_count += 1
        # Track negative blit destinations (indicates missing layer-level clipping).
        # SFML renders the partial sprite, scissored by the target's view; blit_to matches
        # that by clipping the destination span to the target's writable box.
        if dest_x < 0 || dest_y < 0
          @negative_blit_count += 1
        end

        same_kind(source).blit_to(self, dest_x, dest_y, use_alpha_blend: false) # COPY mode
      end

      private def same_kind(source : RenderBackend) : TestRenderBackend
        source.as?(TestRenderBackend) || raise "TestRenderBackend can only blit from another TestRenderBackend"
      end

      # Blit rectangular region from this backend to target with alpha blending
      # Copies pixels from (src_x, src_y, width, height) to target at (dest_x, dest_y)
      # Supports alpha blending and opacity (for viewport_cache layer compositing)
      def blit_region_to(target : TestRenderBackend, src_x : Int32, src_y : Int32, width : Int32, height : Int32, dest_x : Int32, dest_y : Int32, use_alpha_blend : Bool = true, opacity : Float64 = 1.0, blend_mode : BlendMode = BlendMode::Normal)
        assert_live("blit_region_to")
        assert_live_other(target, "blit_region_to", "target")
        sprite_opacity = use_alpha_blend ? composite_opacity(opacity) : 1.0 # a COPY takes no opacity (BlendNone)
        return unless @pixel_store && target.pixel_store?
        # Clip the DESTINATION to the target's writable box — its clip intersected with its buffer.
        # Production draws a blit as a sprite, so the TARGET's view scissor governs it exactly like any
        # other draw; the source's clip is correctly irrelevant. Clamping to the target's buffer alone
        # let a blit paint straight through a live clip. Every viewport-cache layer composites through
        # here (a per-pixel loop cost ~80 ns a pixel
        # against ~27 on the kernel, measured 2026-09-27).
        #
        # The source start is derived FROM the clipped destination. Computing it from the sign of the
        # offset first and clipping afterwards is the wrong variant: it drops the case where the clip's
        # near edge lies inside the buffer but beyond the destination.
        tx1, ty1, tx2, ty2 = target.writable_box
        dx0 = {dest_x, dest_x - src_x, tx1}.max
        dy0 = {dest_y, dest_y - src_y, ty1}.max
        dx1 = {dest_x + width, dest_x - src_x + @width, tx2}.min
        dy1 = {dest_y + height, dest_y - src_y + @height, ty2}.min
        return if dx0 >= dx1 || dy0 >= dy1
        composite_rows(target, dx0 - dest_x + src_x, dy0 - dest_y + src_y, dx0, dy0, dx1 - dx0, dy1 - dy0,
          use_alpha_blend, sprite_opacity, blend_mode)
      end

      # An in-place move (RenderBackend#copy_within): a memmove per row, the rows walked against the direction of
      # travel so each is read before it is overwritten (Pointer#move_from takes a row's own overlap). The clip stack
      # does not apply, as on every backend.
      protected def paint_move(rect : Rect, dx : Int32, dy : Int32, sx : Int32, sy : Int32, w : Int32, h : Int32,
                               tx : Int32, ty : Int32) : Nil
        @move_count += 1
        @last_move = {rect, dx, dy}
        return if @drop_moves # the seeded defect: the pixels stay where they were
        return unless @pixel_store
        base = @pixels.to_unsafe
        rows = dy > 0 ? (h - 1).downto(0) : 0.upto(h - 1)
        rows.each { |r| (base + ((ty + r) * @width + tx)).move_from(base + ((sy + r) * @width + sx), w) }
      end

      # The clip is RenderBackend's @clip_box, read where each write lands (writable_box, point_in_clip?)
      protected def paint_clip(box : {Int32, Int32, Int32, Int32}?) : Nil
      end

      # A layer's region composited here (the window): SFMLRenderer's sprite, its opacity and blend (blit_region_to)
      protected def paint_composite(source : RenderBackend, src_x : Int32, src_y : Int32, w : Int32, h : Int32,
                                    dest_x : Int32, dest_y : Int32, opacity : Float64, blend_mode : BlendMode) : Nil
        same_kind(source).blit_region_to(self, src_x, src_y, w, h, dest_x, dest_y, use_alpha_blend: true,
          opacity: opacity, blend_mode: blend_mode)
      end

      # Concise inspect for readable spec output (prevents dumping pixel arrays)
      def inspect(io : IO)
        io << "TestRenderBackend(#{@width}x#{@height}, prims=#{@primitive_count}, clears=#{@clear_count})"
      end
    end

    # The surfaces an example made as its own instruments (TestRenderBackend.fixture): a SurfaceHolder while the
    # example runs, released when it ends (crymble-ui/testing/surface_census_spec_hooks)
    class SpecSurfaces
      include SurfaceHolder

      class_property current : SpecSurfaces? = nil
      @held = [] of TestRenderBackend

      def hold(surface : TestRenderBackend) : Nil
        @held << surface
        SurfaceCensus.note_held(surface, self)
      end

      def holds_surface?(surface : RenderBackend) : Bool
        @held.any?(&.same?(surface))
      end

      # Releases every surface this example held (a released one twice is fine: dispose is idempotent)
      def release_all : Nil
        @held.each(&.dispose)
        @held.clear
      end
    end
  end
end
