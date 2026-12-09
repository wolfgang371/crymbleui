require "../core/types"
require "../core/font_sizing"

module CrymbleUI
  # Base type for all drawing primitives
  # Primitives are pure data structures that describe "what to draw"
  # They know nothing about rendering backends (SFML, OpenGL, etc.)
  abstract struct DrawPrimitive
    # This primitive drawn at factor `f`: every position and extent multiplied by it, about the widget's own
    # origin (a scaled layer puts that origin at the widget's scaled place). nil when nothing is left to draw.
    # Each is a COPY with its scaled fields set, so every other field (a colour, DrawText's zoom_epoch, a
    # FillRect's covers) is carried by construction. A primitive defined outside crymbleui must implement it.
    abstract def scaled(f : Float64) : DrawPrimitive?

    # `prims` for a widget drawn at factor `f` into a device span of `span_w` x `span_h` pixels: each scaled,
    # and a covering fill (FillRect#covers) made the span itself - covering by construction, where a fill
    # scaled from the widget's width could miss the last column by an ulp across a pixel edge. At factor 1 the
    # same array comes back (no allocation).
    def self.scaled_primitives(prims : Array(DrawPrimitive), f : Float64, span_w : Int32, span_h : Int32) : Array(DrawPrimitive)
      return prims if f == 1.0
      result = Array(DrawPrimitive).new(prims.size)
      prims.each do |prim|
        if prim.is_a?(FillRect) && prim.covers
          result << FillRect.new(Rect.new(0.0, 0.0, span_w.to_f64, span_h.to_f64), prim.color, covers: true)
        elsif drawn = prim.scaled(f)
          result << drawn
        end
      end
      result
    end

    def self.scale_rect(r : Rect, f : Float64) : Rect
      Rect.new(r.x * f, r.y * f, r.width * f, r.height * f)
    end

    def self.scale_point(p : Vec2, f : Float64) : Vec2
      Vec2.new(p.x * f, p.y * f)
    end
  end

  # Fill a rectangle with a solid color
  struct FillRect < DrawPrimitive
    property bounds : Rect
    property color : Color
    # Covers the widget's whole device span (a background - PrimitiveBuilder#fill_background): scaled, it becomes
    # that span itself (DrawPrimitive.scaled_primitives), and -Ddebug_fill_coverage checks it covers.
    property covers : Bool

    def initialize(@bounds : Rect, @color : Color, @covers : Bool = false)
    end

    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.bounds = DrawPrimitive.scale_rect(@bounds, f)
      copy
    end
  end

  # Draw text at a position
  struct DrawText < DrawPrimitive
    property text : String
    property position : Vec2
    property color : Color
    property size : Float64
    property zoom_epoch : UInt64  # Epoch when created, for DEBUG_ZOOM stale cache detection

    def initialize(@text : String, @position : Vec2, @color : Color, @size : Float64)
      @zoom_epoch = FontSizing.zoom_epoch
    end

    # Rasterised at a whole size near the scaled one (crisp at any factor), the epoch kept. Below one pixel there
    # is no glyph to draw: dropped here, the one place a scaled size is decided. So is a text no whole size fits
    # (`fitting_size` nil): at 1 px it would run past its slot, cut at its span's edge (decided 2026-12-08).
    #
    # Layout measured this text at @size; a font's advances are not linear in the size, so at round(@size * f)
    # it can be wider than that slot times f, and run out of its box: the layer clips each text to its own span.
    # It is drawn at the LARGEST WHOLE SIZE at which it lies strictly within the slot layout gave it, times the
    # scale - except where the font is linear around round(@size * f), which keeps that size (`fitting_size`) - its ink
    # placed at the slot's origin times f. A font that scales linearly (the headless one) keeps round(@size * f),
    # and this primitive is today's, bit for bit. An empty text has no ink: it keeps its size and asks the font
    # nothing.
    #
    # Every repaint of a scaled text asks the font for two offsets (the slot's and the drawn size's), uncached:
    # SFMLFont builds an SF::Text for each (its top is memoised per size), as the backend does for the draw
    # itself; no memo holds offsets, and one for this alone would be a second text memo beside Widget's.
    def scaled(f : Float64) : DrawPrimitive?
      size = @size * f
      return nil if size < 1.0
      copy = self
      copy.position = DrawPrimitive.scale_point(@position, f)
      copy.size = size
      return copy if @text.empty?
      font = Widget.font || return copy
      fitting = fitting_size(size, f) || return nil
      copy.size = fitting unless fitting == size.round
      # The ink at the slot's origin times f: draw_text placed it there at @size by subtracting the font's
      # offsets at @size; the glyphs drawn carry the offsets of the size drawn.
      base_left, base_top = font.get_text_offsets(@text, @size)
      left, top = font.get_text_offsets(@text, copy.size)
      copy.position = Vec2.new(copy.position.x + (base_left * f - left), copy.position.y + (base_top * f - top))
      copy
    end

    # The largest whole size, at or below round(size) (size = @size * f), whose measured extent - width (the widest
    # line) and height (the line spacing times the lines: what layout reserved, and the one vertical extent a font
    # gives for every text) - lies within the slot's (the extent at @size) times f. round(size) itself is kept also
    # where the font is linear around it (`linear_around?`: the linear prediction holds there and at a second size;
    # a linear text exceeds the slot times f there by up to half a size step, as it always did); no lower size gets
    # that allowance. Nil when none fits (not even 1): the text is not drawn.
    #
    # The search: round(size) (fits: one measurement), else the estimate round(size) * (slot * f / its extent),
    # rounded down, then a whole size at a time - up while the next still fits, down while it does not. Each step is
    # one Widget.measure_text, held in its memo; the slot is there from layout. For a font whose extent grows with
    # the size this finds the largest fitting size, and the measurements are bounded: with a font whose advances
    # round per size (the spec's), f to 100 at three base sizes, at most 6 (other growing fonts: up to 8 seen;
    # the slot's and the linear check's second size
    # included), 4 or fewer at 80 % of the factors or more (pinned) - the estimate lands within a size or two of the
    # answer, the advances' rounding being the distance. For any other font the search still ends: it takes at
    # most `whole` steps (up while below `whole`, or down to 1), and ends at a size that fits or at nil - a text that
    # fits at no size takes at most whole + 2 measurements (the slot, whole, the linear check's second size, then the
    # estimate and each size below it to 1). size >= 1 here (`scaled` dropped smaller), so whole >= 1.
    private def fitting_size(size : Float64, f : Float64) : Float64?
      whole = size.round
      slot = Widget.measure_text(@text, @size)
      max_w = slot.width * f
      max_h = slot.height * f
      extent = Widget.measure_text(@text, whole)
      return whole if fits?(extent, max_w, max_h)
      return whole if linear_around?(whole, extent, slot)
      return nil if whole <= 1.0
      ratio = {fit_ratio(max_w, extent.width), fit_ratio(max_h, extent.height)}.min
      guess = (whole * ratio).floor.clamp(1.0, whole - 1.0)
      if fits?(Widget.measure_text(@text, guess), max_w, max_h)
        while guess + 1.0 < whole && fits?(Widget.measure_text(@text, guess + 1.0), max_w, max_h)
          guess += 1.0
        end
      else
        while guess > 1.0
          guess -= 1.0
          return guess if fits?(Widget.measure_text(@text, guess), max_w, max_h)
        end
        return nil
      end
      guess
    end

    # The font is linear around `whole`: its extent there is the slot times whole / @size, and so is its extent at a
    # second size that is neither `whole` nor @size (whole - 1; whole + 1 where that is below 1 or @size). One size
    # alone proves nothing: at whole == @size it compares the slot with itself, and where whole is a multiple of @size
    # a font's per-size rounding can land on the prediction by coincidence. The second size is measured only when the
    # first matches.
    private def linear_around?(whole : Float64, extent : Size, slot : Size) : Bool
      return false unless linear_at?(whole, extent, slot)
      other = whole - 1.0
      other = whole + 1.0 if other < 1.0 || other == @size
      linear_at?(other, Widget.measure_text(@text, other), slot)
    end

    private def linear_at?(size : Float64, extent : Size, slot : Size) : Bool
      equal?(extent.width, slot.width * size / @size) && equal?(extent.height, slot.height * size / @size)
    end

    private def fits?(extent : Size, max_w : Float64, max_h : Float64) : Bool
      extent.width <= max_w + FIT_TOLERANCE && extent.height <= max_h + FIT_TOLERANCE
    end

    private def equal?(a : Float64, b : Float64) : Bool
      (a - b).abs <= FIT_TOLERANCE
    end

    # How far a measured extent must shrink to fit `limit` (none: an axis the text has no extent on)
    private def fit_ratio(limit : Float64, extent : Float64) : Float64
      extent > 0.0 ? limit / extent : Float64::INFINITY
    end

    # Equal within the layout grid's unit (Fixed: 1/256 px): the products slot * f and a linear font's
    # measurement at the whole size can differ in their last bits.
    FIT_TOLERANCE = 1.0 / 256.0
  end

  # Draw a line between two points
  struct DrawLine < DrawPrimitive
    property from : Vec2
    property to : Vec2
    property color : Color
    property width : Float64

    def initialize(@from : Vec2, @to : Vec2, @color : Color, @width : Float64 = 1.0)
    end

    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.from = DrawPrimitive.scale_point(@from, f)
      copy.to = DrawPrimitive.scale_point(@to, f)
      copy.width = @width * f
      copy
    end
  end

  # Draw a circle (filled or outline)
  struct DrawCircle < DrawPrimitive
    property center : Vec2
    property radius : Float64
    property color : Color
    property fill : Bool

    def initialize(@center : Vec2, @radius : Float64, @color : Color, @fill : Bool = true)
    end

    # An outline stays one pixel wide: the backends draw it so.
    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.center = DrawPrimitive.scale_point(@center, f)
      copy.radius = @radius * f
      copy
    end
  end

  # Fill a triangle with a solid color
  struct FillTriangle < DrawPrimitive
    property p1 : Vec2
    property p2 : Vec2
    property p3 : Vec2
    property color : Color

    def initialize(@p1 : Vec2, @p2 : Vec2, @p3 : Vec2, @color : Color)
    end

    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.p1 = DrawPrimitive.scale_point(@p1, f)
      copy.p2 = DrawPrimitive.scale_point(@p2, f)
      copy.p3 = DrawPrimitive.scale_point(@p3, f)
      copy
    end
  end

  # Draw a rectangle outline
  struct DrawRect < DrawPrimitive
    property bounds : Rect
    property color : Color
    property width : Float64

    def initialize(@bounds : Rect, @color : Color, @width : Float64 = 1.0)
    end

    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.bounds = DrawPrimitive.scale_rect(@bounds, f)
      copy.width = @width * f
      copy
    end
  end

  # Push a clipping rectangle onto the stack
  # All subsequent primitives are clipped to this rectangle
  struct PushClip < DrawPrimitive
    property rect : Rect

    def initialize(@rect : Rect)
    end

    # Widget-local, like every position here: it scales about the widget's origin.
    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.rect = DrawPrimitive.scale_rect(@rect, f)
      copy
    end
  end

  # Pop the most recent clipping rectangle from the stack
  struct PopClip < DrawPrimitive
    def initialize
    end

    def scaled(f : Float64) : DrawPrimitive?
      self
    end
  end

  # A reference to an image: either compile-time-embedded bytes (produced by the
  # `embed_image` macro — self-contained, CWD-independent) or a plain disk path
  # loaded at render time. `key` is the texture-cache key (and the disk path when
  # `bytes` is nil).
  struct ImageSource
    getter key : String
    getter bytes : Bytes?

    def initialize(@key : String, @bytes : Bytes? = nil)
    end
  end

  # Draw an image at the given bounds. The renderer loads/caches the texture by
  # `source.key` (from embedded bytes when present, else from disk).
  # Color is used for tinting/alpha (White = no tint).
  struct DrawImage < DrawPrimitive
    getter source : ImageSource
    property bounds : Rect
    property color : Color

    def initialize(@source : ImageSource, @bounds : Rect, @color : Color = Color.white)
    end

    # Convenience: a plain disk path (loaded at render time, relative to CWD).
    def initialize(path : String, bounds : Rect, color : Color = Color.white)
      initialize(ImageSource.new(path), bounds, color)
    end

    # Texture-cache key — the embedded key or the disk path.
    def path : String
      @source.key
    end

    def scaled(f : Float64) : DrawPrimitive?
      copy = self
      copy.bounds = DrawPrimitive.scale_rect(@bounds, f)
      copy
    end
  end
end

# Embed an image file's bytes at COMPILE TIME and return an `ImageSource` that
# serves it from memory — so a standalone binary needs no external files. The path
# is resolved by the compiler relative to the build root (like `read_file`), and is
# reused as the runtime texture-cache key. Pair with `image(...)`:
#
#   LOGO = embed_image("tutorials/crystal_logo.png")
#   image(LOGO, width: 40.0, height: 40.0)
macro embed_image(path)
  ::CrymbleUI::ImageSource.new({{ path }}, {{ read_file(path) }}.to_slice)
end
