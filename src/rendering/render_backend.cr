require "../core/types"
require "./pixel_snap"
require "./surface_census"
require "./clip_math"
require "./draw_primitive"
require "./gpu_work"
require "../core/measuring"

module CrymbleUI
  # An error that is a defect, never a frame hiccup: both frame loops rescue broadly and recover by resetting
  # caches, and let these out instead.
  class RenderDefect < Exception
  end

  # Raised when a backend is used after release. DISTINGUISHED on purpose: the frame loops rescue
  # broadly and recover by resetting caches, which would swallow this at 60 Hz into exactly the
  # abandonment it exists to report — a post-release use is a defect, not a transient hiccup, so
  # both renderers let this one through.
  class DisposedBackendError < RenderDefect
  end

  # A clip primitive handed to a window-direct draw (App#overlay_primitives, Renderer#render_primitives).
  # That path has no clip stack, so the clip would be ignored and the ink drawn outside it. A defect in the
  # caller, so, like a post-release use, it is let out of frame recovery.
  class WindowDirectClipError < RenderDefect
    def initialize(primitive : DrawPrimitive)
      super("#{primitive.class.name} is not supported on a window-direct draw (overlay_primitives, render_primitives)")
    end
  end

  # A layer owner painted into a layer no widget in the tree owns (a stale render_layer), under
  # Layer.strict_nesting: its layers would have no place in the composite order. A defect, let out of frame
  # recovery; a release build falls back instead (Layer.orphaned_nestings).
  class CompositeOrderError < RenderDefect
  end

  # A layer composited somewhere its render did not expect, under -Dverify_bounds: moved by a flush after its turn
  # in the render loop, or a window-space rect (a WindowPanel's) under a scroller.
  class LayerSpaceError < RenderDefect
  end

  # A frame that swallowed an exception no spec declared (LayerRenderer.expect_swallowed): raised at the frame's
  # end, after its recovery, and only where the run opted in (LayerRenderer.fail_undeclared_swallows) - a spec run;
  # production never does. Not a RenderDefect: the frame did recover, and the example that made it raise fails.
  class UndeclaredFrameException < Exception
  end

  # A frame that started with a non-empty x87 FPU stack (LayerRenderer.raise_x87_fault): a miscompile, raised at the
  # frame's end where the run opted in, as an undeclared swallow is.
  class X87FaultException < UndeclaredFrameException
  end

  # Abstract render backend interface
  # Provides SFML-like drawing operations that can be implemented by:
  # - CrSFMLBackend (wraps SF::RenderTexture)
  # - TestRenderBackend (headless pixel buffer)
  module RenderBackend
    # A serial per surface, from 1, never reused - what the GPU ledger's switch counters tell surfaces apart by (an
    # object id can be reused after a GC; GpuWork.reset must not rewind this, so it lives here)
    @@serials = 0_i64
    @@atlases = {} of {UInt64, Int32} => Int64

    def self.next_serial : Int64
      @@serials &+= 1
    end

    # A text atlas's serial: one per font and character size, as SFML keeps one texture per size
    def self.atlas_serial(font_key : UInt64, size : Int32) : Int64
      @@atlases[{font_key, size}] ||= next_serial
    end

    # The move's scratch target's serial: one per process, as SFML keeps one scratch (CrSFMLBackend.move_scratch)
    class_getter move_scratch_serial : Int64 = next_serial

    getter serial : Int64 = RenderBackend.next_serial

    abstract def width : Int32

    # Get height of render target
    abstract def height : Int32

    # THE GPU LEDGER'S CHOKE POINT. Every public op below is defined here, once, for every backend: it checks the
    # backend is live, has the backend paint (its protected paint_* - what the op IS on that backend), then counts
    # what SFML submits for it (GpuWork), by one definition whichever backend drew. A backend cannot count otherwise:
    # no backend file touches the ledger (spec/rendering/gpu_ledger_choke_point_spec.cr). Counted after the paint, so
    # a paint that raises or draws nothing (paint_image) counts nothing - and only in a measuring build
    # (Measuring.only, src/core/measuring.cr): a production build paints and counts nothing.

    # Clear entire buffer to color (inside the clip in force: SFML scissors a clear by the view)
    def clear(color : Color) : Nil
      assert_live("clear")
      paint_clear(color)
      Measuring.only do
        GpuWork.note_clear(serial, GpuWork.box_px(Rect.new(0.0, 0.0, width.to_f64, height.to_f64), @clip_box, width, height))
      end
    end

    # Clear one rect of the buffer to color, inside the clip already in force: a damage repaint's clear - SFML's
    # clear scissored by the rect, so one clear of the pixels the rect and the clip share
    def clear_region(rect : Rect, color : Color) : Nil
      assert_live("clear_region")
      push_clip(rect)
      paint_clear_region(rect, color)
      Measuring.only { GpuWork.note_clear(serial, GpuWork.box_px(rect, @clip_box, width, height)) }
      pop_clip
    end

    # Fill rectangle with color: one rect shape
    def fill_rect(bounds : Rect, color : Color) : Nil
      assert_live("fill_rect")
      paint_fill_rect(bounds, color)
      Measuring.only { submit(bounds, 1, GpuWork.fan(4)) }
    end

    # Draw rectangle outline with color and width: four filled edge rects INSIDE bounds, `width` thick (never SFML's
    # outline_thickness, which strokes outside the shape and blurs at fractional zoom) - four rect shapes
    def draw_rect(bounds : Rect, color : Color, width : Float64 = 1.0) : Nil
      assert_live("draw_rect")
      paint_rect(bounds, color, width)
      Measuring.only do
        submit(Rect.new(bounds.x, bounds.y, bounds.width, width), 1, GpuWork.fan(4))
        submit(Rect.new(bounds.x, bounds.y + bounds.height - width, bounds.width, width), 1, GpuWork.fan(4))
        submit(Rect.new(bounds.x, bounds.y, width, bounds.height), 1, GpuWork.fan(4))
        submit(Rect.new(bounds.x + bounds.width - width, bounds.y, width, bounds.height), 1, GpuWork.fan(4))
      end
    end

    # Draw line from (x1, y1) to (x2, y2) with width: one rotated rect shape
    def draw_line(x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64, color : Color, width : Float64 = 1.0) : Nil
      assert_live("draw_line")
      paint_line(x1, y1, x2, y2, color, width)
      Measuring.only { submit(GpuWork.line_box(x1, y1, x2, y2, width), 1, GpuWork.fan(4)) }
    end

    # Draw circle at center with radius (filled or outline): SFML's 30-point circle shape, and its outline's strip
    # when outlined
    def draw_circle(center_x : Float64, center_y : Float64, radius : Float64, color : Color, fill : Bool = true) : Nil
      assert_live("draw_circle")
      paint_circle(center_x, center_y, radius, color, fill)
      Measuring.only do
        submit(Rect.new(center_x - radius, center_y - radius, 2.0 * radius, 2.0 * radius), fill ? 1 : 2,
          GpuWork.fan(30) + (fill ? 0 : 2 * (30 + 1)))
      end
    end

    # Fill triangle with 3 vertices: one convex shape
    def fill_triangle(p1 : Vec2, p2 : Vec2, p3 : Vec2, color : Color) : Nil
      assert_live("fill_triangle")
      paint_triangle(p1, p2, p3, color)
      Measuring.only do
        xs = {p1.x, p2.x, p3.x}
        ys = {p1.y, p2.y, p3.y}
        submit(Rect.new(xs.min, ys.min, xs.max - xs.min, ys.max - ys.min), 1, GpuWork.fan(3))
      end
    end

    # Draw text at position: one text, a glyph quad per non-whitespace character, sampling the font's atlas for its
    # size; its box is the backend's text_box (SFML's global_bounds, the headless font's pitch, the web's estimate)
    def draw_text(text : String, position : Vec2, color : Color, size : Float64) : Nil
      assert_live("draw_text")
      paint_text(text, position, color, size)
      Measuring.only do
        glyphs = text.count { |c| !c.whitespace? }
        GpuWork.note_glyphs(glyphs)
        submit(text_box(text, position, size), 1, 6 * glyphs, RenderBackend.atlas_serial(text_atlas_key, size.round.to_i))
      end
    end

    # Draw an image (embedded or disk-loaded) at the given bounds with tint/alpha: one sprite of the image - when the
    # backend drew it (an image that cannot be read draws, and counts, nothing)
    def draw_image(source : ImageSource, bounds : Rect, color : Color) : Nil
      assert_live("draw_image")
      return unless paint_image(source, bounds, color)
      Measuring.only { submit(bounds, 1, 4, RenderBackend.atlas_serial(source.key.hash, 0)) }
    end

    # Execute ONE `primitive` on this backend, its positions shifted by (offset_x, offset_y): THE one dispatcher.
    # Each primitive is the op it names, with every field it carries. A list of primitives (a layer's widget, a
    # window-direct overlay, the validator's fresh render) goes through `execute_primitives`.
    def execute_primitive(primitive : DrawPrimitive, offset_x : Float64 = 0.0, offset_y : Float64 = 0.0) : Nil
      case primitive
      when FillRect
        fill_rect(offset(primitive.bounds, offset_x, offset_y), primitive.color)
      when DrawRect
        draw_rect(offset(primitive.bounds, offset_x, offset_y), primitive.color, primitive.width)
      when DrawLine
        draw_line(primitive.from.x + offset_x, primitive.from.y + offset_y, primitive.to.x + offset_x,
          primitive.to.y + offset_y, primitive.color, primitive.width)
      when DrawText
        draw_text(primitive.text, Vec2.new(primitive.position.x + offset_x, primitive.position.y + offset_y),
          primitive.color, primitive.size)
      when DrawCircle
        draw_circle(primitive.center.x + offset_x, primitive.center.y + offset_y, primitive.radius, primitive.color,
          primitive.fill)
      when FillTriangle
        fill_triangle(Vec2.new(primitive.p1.x + offset_x, primitive.p1.y + offset_y),
          Vec2.new(primitive.p2.x + offset_x, primitive.p2.y + offset_y),
          Vec2.new(primitive.p3.x + offset_x, primitive.p3.y + offset_y), primitive.color)
      when DrawImage
        draw_image(primitive.source, offset(primitive.bounds, offset_x, offset_y), primitive.color)
      when PushClip
        push_clip(offset(primitive.rect, offset_x, offset_y))
      when PopClip
        pop_clip
      end
    end

    # Execute each of `primitives` in order, shifted alike: every list of primitives is drawn through here (a
    # widget's span, an overlay, the validator's fresh render). A call reaching a backend through RenderBackend
    # dispatches on the backend and tests each argument's type against the target's: per primitive, a test against
    # the set of DrawPrimitive's types, compares whose shape followed the type ids' layout (a loop step of 34
    # instructions became 54 when they moved). Here the backend is known: one dispatch per list, none per primitive.
    def execute_primitives(primitives : Array(DrawPrimitive), offset_x : Float64 = 0.0, offset_y : Float64 = 0.0) : Nil
      primitives.each { |primitive| execute_primitive(primitive, offset_x, offset_y) }
    end

    private def offset(rect : Rect, x : Float64, y : Float64) : Rect
      Rect.new(rect.x + x, rect.y + y, rect.width, rect.height)
    end

    # Finalize rendering (for SFML display(), no-op for test)
    def display : Nil
      assert_live("display")
      paint_display
      Measuring.only { GpuWork.displays &+= 1 }
    end

    # Blit (copy) entire source backend to this backend at specified position: a reallocated layer buffer takes its
    # old pixels (LayerRenderer#render_layer). One full-texture sprite, replacing (BlendNone).
    def blit(source : RenderBackend, dest_x : Int32, dest_y : Int32) : Nil
      assert_live("blit")
      assert_live_other(source, "blit", "source")
      paint_blit(source, dest_x, dest_y)
      Measuring.only do
        submit(Rect.new(dest_x.to_f64, dest_y.to_f64, source.width.to_f64, source.height.to_f64), 1, 4, source.serial,
          GpuWork::BLEND_REPLACE)
      end
    end

    # Composite the `w` x `h` region of `source` at (src_x, src_y) onto this backend (the window) at (dest_x, dest_y),
    # with the layer's opacity and blend mode: one sprite sampling the layer (WindowRenderer#draw_layer_region)
    def composite(source : RenderBackend, src_x : Int32, src_y : Int32, w : Int32, h : Int32, dest_x : Int32,
                  dest_y : Int32, opacity : Float64, blend_mode : BlendMode) : Nil
      assert_live("composite")
      assert_live_other(source, "composite", "source")
      paint_composite(source, src_x, src_y, w, h, dest_x, dest_y, opacity, blend_mode)
      Measuring.only do
        submit(Rect.new(dest_x.to_f64, dest_y.to_f64, w.to_f64, h.to_f64), 1, 4, source.serial,
          blend_mode.value.to_i64 + 1)
      end
    end

    # Move the pixels of `rect` (buffer pixels, whole) by (dx, dy) WITHIN this backend, overlap allowed: every
    # destination pixel gets the source pixel as it was BEFORE the move (a scrolling content layer's recenter). The
    # source is `rect` cut to the buffer, the destination that box shifted and cut to the buffer (it may leave
    # `rect`); every other pixel keeps what it held - the caller damages the strips the move uncovered. The clip
    # stack does not apply to the move and stays in force after it. Counted as a move that moves a pixel (moves,
    # move_pixels) and as SFML submits it (GpuWork.note_move_submissions) on every backend alike: what a backend's
    # paint_move is made of (SFML's scratch target and its flushes, the web's scratch canvas) is that backend's
    # means, not more GPU work of the caller's.
    def copy_within(rect : Rect, dx : Int32, dy : Int32) : Nil
      assert_live("copy_within")
      sx, sy, w, h, tx, ty = RenderBackend.copy_within_box(rect, dx, dy, width, height) || return
      paint_move(rect, dx, dy, sx, sy, w, h, tx, ty)
      Measuring.only do
        GpuWork.note_move(w, h)
        GpuWork.note_move_submissions(serial, width, height, dx, dy, tx, ty, w, h)
      end
    end

    # copy_within's boxes in a `buffer_width` x `buffer_height` buffer: {sx, sy, w, h, tx, ty} - the w x h source at
    # (sx, sy) lands at (tx, ty) - or nil when nothing moves. The one place every backend's move is clipped.
    def self.copy_within_box(rect : Rect, dx : Int32, dy : Int32, buffer_width : Int32,
                             buffer_height : Int32) : {Int32, Int32, Int32, Int32, Int32, Int32}?
      x0 = PixelSnap.whole(rect.x, "copy_within rect.x")
      y0 = PixelSnap.whole(rect.y, "copy_within rect.y")
      x1 = {x0 + PixelSnap.whole(rect.width, "copy_within rect.width"), buffer_width, buffer_width - dx}.min
      y1 = {y0 + PixelSnap.whole(rect.height, "copy_within rect.height"), buffer_height, buffer_height - dy}.min
      x0 = {x0, 0, -dx}.max
      y0 = {y0, 0, -dy}.max
      return nil if x1 <= x0 || y1 <= y0
      {x0, y0, x1 - x0, y1 - y0, x0 + dx, y0 + dy}
    end

    # Clip rects as pushed, in FLOAT pixels: the whole stack is intersected in float and converted to device pixels
    # ONCE (ClipMath.device_box - rounding each rect first and intersecting afterwards gives a different answer at
    # fractional boundaries). One stack and one conversion for every backend: they used to keep their own and drifted.
    @clip_stack = [] of Rect
    # The clip as a device box {x0, y0, x1, y1}, x1/y1 exclusive; nil = no clip. What the backend paints within
    # (paint_clip) and what the ledger clips a submission's box by - recomputed at push/pop only.
    @clip_box : {Int32, Int32, Int32, Int32}? = nil

    # Push clipping region onto stack (all drawing will be clipped to this rect)
    # Used to prevent widget content from overflowing its bounds
    def push_clip(rect : Rect) : Nil
      assert_live("push_clip")
      @clip_stack << rect
      change_clip
    end

    # Pop clipping region from stack (an unbalanced pop raises IndexError)
    def pop_clip : Nil
      assert_live("pop_clip")
      @clip_stack.pop
      change_clip
    end

    private def change_clip : Nil
      before = @clip_box
      @clip_box = ClipMath.device_box(@clip_stack)
      paint_clip(@clip_box)
      Measuring.only { GpuWork.note_clip(before, @clip_box) }
    end

    # Current clip-stack depth. The renderer unwinds to a recorded depth on the way out
    # of a layer: a clip left pushed is now PERMANENT for the backend's life (it lives on
    # the target's view), so "pop once" is not enough — an inner cell or primitive clip
    # can be live when a render raises. Deliberately NOT assert_live: a pure read the renderer
    # makes while unwinding, where raising would replace the exception being unwound.
    def clip_depth : Int32
      @clip_stack.size
    end

    # This backend's clip as a device box (nil: none)
    def device_clip : {Int32, Int32, Int32, Int32}?
      @clip_box
    end

    # Capture rectangular region of pixels as packed UInt32 (RGBA: R in high byte)
    # Used by cache validation framework to compare cached vs uncached renders
    # Returns row-major array of width*height packed pixel values; one GPU-to-CPU transfer
    def capture_region_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(UInt32)
      assert_live("capture_region_pixels")
      pixels = read_region_pixels(x, y, w, h)
      Measuring.only { GpuWork.note_readback(w, h) }
      pixels
    end

    # Read back a rectangle inside the buffer, for diagnostics and specs: one GPU-to-CPU transfer
    def get_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(Color)
      assert_live("get_pixels")
      assert_inside(x, y, w, h, "get_pixels")
      pixels = read_pixels(x, y, w, h)
      Measuring.only { GpuWork.note_readback(w, h) }
      pixels
    end

    private def submit(box : Rect, draws : Int32, vertices : Int32, texture : Int64 = 0_i64,
                       blend : Int64 = 1_i64) : Nil
      GpuWork.note_submit(serial, width, height, @clip_box, box, draws, vertices, texture, blend)
    end

    # A surface: a render target the backend made (a layer's buffer, a scratch) - counted once, with the clear it
    # starts with, and told to the surface census. Each backend's surface constructor calls it; a WINDOW (SFML's
    # RenderWindow, the page's canvas, TestRenderer's window buffer) is no surface and never calls it.
    protected def made_surface : Nil
      Measuring.only do
        @surface = true
        GpuWork.surfaces_created &+= 1
        GpuWork.note_clear(serial, width.to_i64 * height.to_i64)
      end
      SurfaceCensus.note_made(self)
    end

    @surface = false

    # === What each backend paints: the ops above, without their checks and their counting ===

    protected abstract def paint_clear(color : Color) : Nil

    # The clear of `rect`, which clear_region has pushed as the clip: by default the whole clear the clip confines
    protected def paint_clear_region(rect : Rect, color : Color) : Nil
      paint_clear(color)
    end

    protected abstract def paint_fill_rect(bounds : Rect, color : Color) : Nil
    protected abstract def paint_rect(bounds : Rect, color : Color, width : Float64) : Nil
    protected abstract def paint_line(x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64, color : Color,
                                      width : Float64) : Nil
    protected abstract def paint_circle(center_x : Float64, center_y : Float64, radius : Float64, color : Color,
                                        fill : Bool) : Nil
    protected abstract def paint_triangle(p1 : Vec2, p2 : Vec2, p3 : Vec2, color : Color) : Nil
    protected abstract def paint_text(text : String, position : Vec2, color : Color, size : Float64) : Nil

    # The box a text drawn at `position` covers, for the ledger's fill (a measuring build only): by default the web's
    # estimate - a glyph's advance 0.6 of the size, one line high; the SFML and the headless backend know their font's
    protected def text_box(text : String, position : Vec2, size : Float64) : Rect
      Rect.new(position.x, position.y, text.count { |c| !c.whitespace? } * size * 0.6, size)
    end
    # Whether the image was drawn
    protected abstract def paint_image(source : ImageSource, bounds : Rect, color : Color) : Bool
    protected abstract def paint_display : Nil
    protected abstract def paint_blit(source : RenderBackend, dest_x : Int32, dest_y : Int32) : Nil
    protected abstract def paint_composite(source : RenderBackend, src_x : Int32, src_y : Int32, w : Int32, h : Int32,
                                           dest_x : Int32, dest_y : Int32, opacity : Float64,
                                           blend_mode : BlendMode) : Nil
    # The move of copy_within's boxes (the w x h source at (sx, sy) to (tx, ty)), the clip lifted for it
    protected abstract def paint_move(rect : Rect, dx : Int32, dy : Int32, sx : Int32, sy : Int32, w : Int32, h : Int32,
                                      tx : Int32, ty : Int32) : Nil
    # Install the clip's device box (nil: none)
    protected abstract def paint_clip(box : {Int32, Int32, Int32, Int32}?) : Nil
    protected abstract def read_region_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(UInt32)
    protected abstract def read_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(Color)

    # The key of the font whose atlas a text samples (one atlas per font and size, as SFML keeps one texture per size)
    protected def text_atlas_key : UInt64
      0_u64
    end

    # Release this backend. FINAL — implementors provide `release_payload`, not their own
    # `dispose`, so idempotence, the flag and their ordering are structural rather than discipline
    # repeated (and eventually forgotten) in every backend. Idempotent by contract: teardown paths
    # legitimately reach the same backend twice, and a double-release raise would turn that into a
    # crash. After this, the backend must not be drawn to or read from — see `assert_live`.
    def dispose : Nil
      return if @disposed
      @disposed = true
      release_payload
      Measuring.only { GpuWork.surfaces_released &+= 1 if @surface }
    end

    # What this backend actually frees. Called exactly once, by `dispose`.
    #
    # ABSTRACT ON PURPOSE: releasing used to be a no-op DEFAULT on this interface, and an inherited
    # no-op is invisible — the renderer called dispose diligently at every replace site, each with
    # a "release GPU memory" comment, and nothing was ever freed. That is how an SFML-only leak
    # survived four headless fix attempts. Every implementor must now state its policy explicitly.
    #
    # The payload is NOT reclaimable by the collector on the SFML side: it is a driver-side
    # RenderTexture behind a ~100-byte Crystal wrapper, so the GC sees nothing worth collecting
    # while multiple MB stay resident. Release is the owner's job, not the collector's.
    protected abstract def release_payload : Nil

    # Has dispose already run? ALWAYS legal, including after release — a teardown path asks this to
    # stay idempotent and specs assert release directly instead of inferring it from a memory
    # measurement.
    def disposed? : Bool
      @disposed
    end

    @disposed = false

    # Guard for every operation that touches the payload. Post-release use is a real defect —
    # under SFML it reads a destroyed driver texture — so it fails loudly rather than silently
    # drawing nothing. Anything answerable from Crystal-side state alone (width, height, disposed?,
    # counters, inspect) stays legal, because the harness aggregates those over registries that
    # deliberately outlive the backends in them.
    protected def assert_live(op : String) : Nil
      return unless @disposed
      raise DisposedBackendError.new(
        "#{self.class.name.split("::").last}##{op} on a DISPOSED backend (#{width}x#{height})")
    end

    # A read must lie inside the buffer. SFML's getPixel does not check - a rect past the edge
    # killed the process with signal 11 - and the headless twin answered transparent instead, so the
    # two disagreed exactly where a caller had a stale or oversized rect. Both raise now.
    protected def assert_inside(x : Int32, y : Int32, w : Int32, h : Int32, op : String) : Nil
      return if x >= 0 && y >= 0 && w >= 0 && h >= 0 && x + w <= width && y + h <= height
      raise ArgumentError.new("#{self.class.name.split("::").last}##{op}: rect #{x},#{y} #{w}x#{h} " \
                              "is not inside the #{width}x#{height} buffer")
    end

    # The dangerous shape is a LIVE receiver reading a DEAD source (or writing a dead target): the
    # receiver's own flag says nothing about it, so the blit family checks the other side too.
    protected def assert_live_other(other : RenderBackend, op : String, role : String) : Nil
      return unless other.disposed?
      raise DisposedBackendError.new(
        "#{self.class.name.split("::").last}##{op} with a DISPOSED #{role} backend " \
        "(#{other.width}x#{other.height})")
    end
  end
end
