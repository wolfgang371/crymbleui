require "../csfml3/wrapper"
require "../core/types"
require "./render_backend"
require "./pixel_snap"

module CrymbleUI
  # SFML render backend wrapper
  # Wraps SF::RenderTexture to implement RenderBackend interface
  # Allows LayerRenderer to work with SFML without knowing SFML specifics
  class CrSFMLBackend
    include RenderBackend

    # What it draws into: a RenderTexture it made (a surface - a layer's buffer, a scratch), or the app's
    # RenderWindow (CrSFMLBackend.window: drawn and counted as every backend, but no surface)
    @target : SF::RenderTarget
    @width : Int32
    @height : Int32
    @font : SF::Font
    # ONE long-lived view per backend, the clip's carrier. Copied from the target's
    # DEFAULT view (sfView_create would yield centre (500,500)/size (1000,1000) and
    # silently relocate every draw). Copied ONCE: RenderTexture#view hands back an
    # interior pointer into the render texture, and a per-clip copy would both allocate
    # on the render hot path and hand View#finalize a handle destroyed manually.
    @clip_view : SF::View

    # Factory method - creates a new backend
    def self.acquire(width : Int32, height : Int32, font : SF::Font) : CrSFMLBackend
      new(width, height, font)
    end

    # Standard constructor - creates new RenderTexture
    def initialize(width : Int32, height : Int32, font : SF::Font)
      texture = SF::RenderTexture.new(width.to_u32, height.to_u32)
      @target = texture
      @font = font
      @clip_view = texture.default_view.dup
      # Cached because they must remain answerable AFTER dispose (a size-compare on a
      # released surface reads them). Querying the destroyed texture would
      # be sfRenderTexture_getSize(NULL) — a hard SEGFAULT that no raise-on-use contract can catch.
      # Equivalent by construction: sfRenderTexture_create takes exactly this size.
      @width = width
      @height = height

      # CRITICAL: Clear GPU texture immediately to prevent garbage from previous allocations
      # Without this, newly created backends inherit GPU memory from freed backends → contamination!
      # Note: For NEW textures, just clear() is sufficient. display() is only needed for REUSED textures.
      texture.clear(SF::Color::Transparent)
      made_surface
    end

    # The app's window as a backend: the compositor, the chrome borders, the background clear and the window-direct
    # overlays draw into it through the same public ops as into any layer - one geometry, one count. The renderer owns
    # the window (made, displayed, closed there); this backend never releases it.
    def self.window(window : SF::RenderWindow, font : SF::Font) : CrSFMLBackend
      new(window, font)
    end

    private def initialize(window : SF::RenderWindow, @font : SF::Font)
      @target = window
      @clip_view = window.default_view.dup
      @width = window.size.x.to_i
      @height = window.size.y.to_i
    end

    # The window was resized to width x height: its drawing stays 1:1 with it (a view of the new size, the clip
    # re-installed on it - install_scissor stays the only place the view is set)
    def resized(width : Int32, height : Int32) : Nil
      @width = width
      @height = height
      @clip_view = SF::View.new(SF.float_rect(0, 0, width.to_f32, height.to_f32))
      paint_clip(@clip_box)
    end

    # Get underlying SFML texture (for sprite creation).
    # Guarded: after dispose the underlying pointer is freed memory, and handing it to a sprite or
    # copy_to_image would be a silent use-after-free rather than a clean failure.
    def texture : SF::Texture
      assert_live("texture")
      render_texture.texture
    end

    # The RenderTexture this backend made; a window has none to sample or read back
    private def render_texture : SF::RenderTexture
      @target.as?(SF::RenderTexture) || raise RenderDefect.new("CrSFMLBackend: the window has no texture to sample or read")
    end

    def width : Int32
      @width
    end

    def height : Int32
      @height
    end

    protected def text_atlas_key : UInt64
      @font.object_id
    end

    protected def paint_clear(color : Color) : Nil
      @target.clear(to_sf_color(color)) # SFML scissors a clear by the view's clip
    end

    protected def paint_fill_rect(bounds : Rect, color : Color) : Nil
      fill_box(bounds.x.to_f32, bounds.y.to_f32, bounds.width.to_f32, bounds.height.to_f32, to_sf_color(color))
    end

    # Four filled rectangles INSIDE bounds instead of SFML's outline_thickness: an outline strokes outside the shape,
    # and centred on fractional edges it leaves sub-pixel artifacts at fractional zoom levels
    protected def paint_rect(bounds : Rect, color : Color, width : Float64) : Nil
      sf_color = to_sf_color(color)
      x = bounds.x.to_f32
      y = bounds.y.to_f32
      w = bounds.width.to_f32
      h = bounds.height.to_f32
      t = width.to_f32 # thickness
      fill_box(x, y, w, t, sf_color)         # top
      fill_box(x, y + h - t, w, t, sf_color) # bottom
      fill_box(x, y, t, h, sf_color)         # left
      fill_box(x + w - t, y, t, h, sf_color) # right
    end

    private def fill_box(x : Float32, y : Float32, w : Float32, h : Float32, color : SF::Color) : Nil
      rect = SF::RectangleShape.new(SF.vector2f(w, h))
      rect.position = SF.vector2f(x, y)
      rect.fill_color = color
      @target.draw(rect)
    end

    # A thin rotated rectangle (SFML has no line primitive of a width)
    protected def paint_line(x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64, color : Color,
                             width : Float64) : Nil
      dx = x2 - x1
      dy = y2 - y1
      length = Math.sqrt(dx * dx + dy * dy)
      angle = Math.atan2(dy, dx) * 180.0 / Math::PI
      shape = SF::RectangleShape.new(SF.vector2f(length.to_f32, width.to_f32))
      shape.position = SF.vector2f(x1.to_f32, (y1 - width / 2.0).to_f32)
      shape.rotation = angle.to_f32
      shape.fill_color = to_sf_color(color)
      @target.draw(shape)
    end

    protected def paint_circle(center_x : Float64, center_y : Float64, radius : Float64, color : Color,
                               fill : Bool) : Nil
      circle = SF::CircleShape.new(radius.to_f32)
      # SFML circles are positioned by top-left corner, so offset by radius
      circle.position = SF.vector2f((center_x - radius).to_f32, (center_y - radius).to_f32)
      if fill
        circle.fill_color = to_sf_color(color)
      else
        circle.fill_color = SF::Color::Transparent
        circle.outline_color = to_sf_color(color)
        circle.outline_thickness = 1.0
      end
      @target.draw(circle)
    end

    protected def paint_triangle(p1 : Vec2, p2 : Vec2, p3 : Vec2, color : Color) : Nil
      shape = SF::ConvexShape.new(3)
      shape.set_point(0, SF.vector2f(p1.x.to_f32, p1.y.to_f32))
      shape.set_point(1, SF.vector2f(p2.x.to_f32, p2.y.to_f32))
      shape.set_point(2, SF.vector2f(p3.x.to_f32, p3.y.to_f32))
      shape.fill_color = to_sf_color(color)
      @target.draw(shape)
    end

    # The text's box: SFML's own global_bounds
    protected def paint_text(text : String, position : Vec2, color : Color, size : Float64) : Nil
      # Ensure this target is the active OpenGL target before drawing
      # Without this, text may render to wrong texture when multiple RenderTextures exist
      @target.active = true
      @target.draw(sf_text(text, position, size).tap(&.fill_color=(to_sf_color(color))))
    end

    # What SFML's text covers (a measuring build's ledger): the same text as paint_text draws, measured
    protected def text_box(text : String, position : Vec2, size : Float64) : Rect
      gb = sf_text(text, position, size).global_bounds
      Rect.new(gb.left.to_f64, gb.top.to_f64, gb.width.to_f64, gb.height.to_f64)
    end

    # The SF::Text of `text` at `position`: one place for paint_text and text_box, so the box is the drawn text's
    private def sf_text(text : String, position : Vec2, size : Float64) : SF::Text
      sf_text = SF::Text.new(text, @font, size.round.to_u32)
      # Snap to whole pixels to avoid GPU bilinear blur on the glyph atlas (20a683b).
      # PixelSnap (not Float#round): its translation invariance keeps the widget-local
      # (texture) and layer-local (direct) render paths on the same device pixel.
      sf_text.position = SF.vector2f(PixelSnap.snap(position.x).to_f32, PixelSnap.snap(position.y).to_f32)
      sf_text
    end

    # Class-level texture cache shared across all backends (the window's too), keyed by ImageSource#key
    @@image_cache = Hash(String, SF::Texture).new

    protected def paint_image(source : ImageSource, bounds : Rect, color : Color) : Bool
      @target.active = true
      texture = @@image_cache[source.key]? || begin
        # Cache miss. Embedded bytes (compile-time, CWD-independent) take priority;
        # otherwise read the key as a disk path. Texture creation is lazy here, where
        # an OpenGL context is guaranteed to exist.
        t = if data = source.bytes
              SF::Texture.from_memory(data)
            else
              SF::Texture.from_file(source.key)
            end
        t.smooth = true
        @@image_cache[source.key] = t
        t
      rescue
        return false
      end
      sprite = SF::Sprite.new(texture)
      sprite.position = SF.vector2f(bounds.x.to_f32, bounds.y.to_f32)
      tex_size = texture.size
      if tex_size.x > 0 && tex_size.y > 0
        sprite.scale = SF.vector2f(
          (bounds.width / tex_size.x).to_f32,
          (bounds.height / tex_size.y).to_f32
        )
      end
      sprite.color = to_sf_color(color)
      @target.draw(sprite)
      true
    end

    protected def paint_display : Nil
      flush(render_texture)
    end

    # A render texture's drawing flushed. Then its GL context goes back to SFML's shared context:
    # draw_text/draw_image do `active = true` (glXMakeCurrent) but never deactivate, so a
    # TRANSIENT RT (e.g. a ComboBox popup) can be SFML's tracked-active target when the Boehm GC
    # later runs its ~RenderTexture finalizer — whose own glXMakeCurrent then fires from a dangling
    # transient-context baseline → X_GLXMakeCurrent BadAccess (crash on first dropdown open→close).
    # Deactivating here keeps that baseline clean; each RT#draw re-activates its own context anyway.
    private def flush(texture : SF::RenderTexture) : Nil
      texture.display
      texture.active = false
    end

    # Blit entire source backend to this backend at specified position
    # Creates sprite from source texture and draws it (GPU→GPU copy, fast)
    # Uses BlendMode::None to REPLACE pixels (not blend) - critical for background restoration!
    #
    # WARNING: DO NOT ADD Y-FLIP HERE! A full-texture blit does NOT need Y-flip handling: SFML handles this
    # automatically for full-texture sprites. Adding Y-flip here breaks ALL rendering (everything appears
    # upside-down). Only a partial texture_rect sample of the bottom-up FBO texture would need one, and no draw here
    # takes one (copy_within moves through full-texture blits).
    protected def paint_blit(source : RenderBackend, dest_x : Int32, dest_y : Int32) : Nil
      sprite = SF::Sprite.new(same_kind(source).texture)
      sprite.position = SF.vector2f(dest_x.to_f32, dest_y.to_f32)
      # CRITICAL: Use BlendNone to REPLACE destination pixels instead of blending!
      # With default alpha blending, transparent source pixels don't overwrite destination
      # → old widget content remains visible when restoring transparent background → double rendering!
      @target.draw(sprite, SF::RenderStates.new(SF::BlendNone))
    end

    # A layer's region composited here (the window) via sprite. Whole device pixels (composite_region snaps): a
    # non-integer position + texture_rect offset interpolates
    protected def paint_composite(source : RenderBackend, src_x : Int32, src_y : Int32, w : Int32, h : Int32,
                                  dest_x : Int32, dest_y : Int32, opacity : Float64, blend_mode : BlendMode) : Nil
      sprite = SF::Sprite.new(same_kind(source).texture)
      sprite.texture_rect = SF.int_rect(src_x, src_y, w, h)
      sprite.position = SF.vector2f(dest_x.to_f32, dest_y.to_f32)
      if opacity < 1.0
        sprite.color = SF::Color.new(255, 255, 255, (opacity * 255).to_u8)
      end
      @target.draw(sprite, render_states(blend_mode))
    end

    # Map CrymbleUI::BlendMode to SFML RenderStates for layer compositing
    private def render_states(mode : BlendMode) : SF::RenderStates
      case mode
      when BlendMode::Additive    then SF::RenderStates.new(SF::BlendAdd)
      when BlendMode::Subtractive then SF::RenderStates.new(SF::BlendSubtract)
      when BlendMode::Multiply    then SF::RenderStates.new(SF::BlendMultiply)
      else                             SF::RenderStates::Default # BlendAlpha (normal)
      end
    end

    # No-Fallbacks: a mismatched backend type is a broken invariant, not a degradable condition. One renderer pass
    # is backend-homogeneous (single per-renderer backend factory), so this is unreachable in a correct build — make
    # it loud, mirroring TestRenderBackend's raise.
    private def same_kind(source : RenderBackend) : CrSFMLBackend
      source.as?(CrSFMLBackend) ||
        raise "blit between mismatched backend types (#{source.class}) — one renderer pass is backend-homogeneous"
    end

    # An in-place move (RenderBackend#copy_within). A texture never samples itself (a GL feedback loop), so the
    # move goes through the process's ONE scratch target: this whole buffer drawn into it shifted by (dx, dy), then
    # the scratch drawn back over the destination box only. Both are FULL-texture draws (as #paint_blit draws, which
    # SFML orients itself) - never a texture_rect, whose partial sampling of the bottom-up FBO texture is what needs a
    # flip. The clip does not apply: for the draw back the scissor is the destination box, then the clip's again.
    protected def paint_move(rect : Rect, dx : Int32, dy : Int32, sx : Int32, sy : Int32, w : Int32, h : Int32,
                             tx : Int32, ty : Int32) : Nil
      texture = render_texture
      scratch = CrSFMLBackend.move_scratch(@width, @height)
      flush(texture) # what was drawn so far is what the move reads
      there = SF::Sprite.new(texture.texture)
      there.position = SF.vector2f(dx.to_f32, dy.to_f32) # scratch(x, y) = self(x - dx, y - dy), each pixel's source
      scratch.draw(there, SF::RenderStates.new(SF::BlendNone))
      flush(scratch)
      install_scissor(scissor({tx, ty, tx + w, ty + h}))
      texture.draw(SF::Sprite.new(scratch.texture), SF::RenderStates.new(SF::BlendNone))
    ensure
      paint_clip(@clip_box)
    end

    # copy_within's scratch: ONE per process, not one per backend (render textures are what SFML's GL-context failure
    # grows with), made on the first move and grown - never shrunk - each dimension on its own: it ends as the widest
    # by the tallest buffer moved (bounded by (widest viewport + 200) x (tallest + 200) x 4 bytes). It lives until the
    # process ends: a backend's dispose does not release it (an equal-sized survivor would only make it again). A
    # scratch outgrown is destroyed like a released surface, through the reaper. A bare render texture - SFML's means
    # to a move, which the move's definition already counts (GpuWork.note_move_submissions): no backend, no surface,
    # no census holder. Drawn only inside a move, on the thread that renders - so no window owns it, and one closing
    # does not take it along (LAYER_RENDERING_ARCHITECTURE, "The move's scratch").
    @@move_scratch : SF::RenderTexture? = nil

    def self.move_scratch(width : Int32, height : Int32) : SF::RenderTexture
      held = @@move_scratch
      if held
        size = held.size
        return held if size.x >= width && size.y >= height
        @@reaper << held # destroyed at the frame boundary, not mid-render
        width = {width, size.x.to_i}.max
        height = {height, size.y.to_i}.max
      end
      @@move_scratch = SF::RenderTexture.new(width.to_u32, height.to_u32).tap(&.clear(SF::Color::Transparent))
    end

    protected def read_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(Color)
      image = render_texture.texture.copy_to_image # GPU→CPU, the whole texture
      Array(Color).new(w * h) do |i|
        sf_color = image.get_pixel(x + i % w, y + i // w)
        Color.new(sf_color.r, sf_color.g, sf_color.b, sf_color.a)
      end
    end

    # The clip is per-target: each render texture carries its own view, so a clip live on one
    # backend never governs a draw on another. SFML applies the view's scissor to `clear` as well
    # as to draws, so a clear issued while a clip is live is confined to it (clear_region relies on it).
    # SFML documents the full-target scissor as equivalent to disabling the test.
    FULL_TARGET_SCISSOR = SF.float_rect(0.0, 0.0, 1.0, 1.0)

    # Hand the clip to SFML as the view's scissor rather than issuing glScissor ourselves.
    #
    # WHY, and it is the whole bug: SFML applies its own GL state inside RenderTarget#draw
    # and RenderTarget#clear, and that reset disables GL_SCISSOR_TEST while leaving the
    # box. Any scissor WE enable is therefore live only until the next render-target
    # re-activation — so the first draw after one escaped its clip, which in a grid is the
    # first cell of the layer, whose text then ran across its neighbours. Expressed as the
    # view's scissor, SFML re-applies it itself on every re-activation instead.
    # The box is RenderBackend's (ClipMath.device_box, shared by every backend: the instrument once clipped one
    # column narrower at a fractional edge, so a real right-edge defect could pass headless).
    protected def paint_clip(box : {Int32, Int32, Int32, Int32}?) : Nil
      install_scissor(box ? scissor(box) : FULL_TARGET_SCISSOR)
    end

    # A device box as the view's scissor: fractions of the target
    private def scissor(box : {Int32, Int32, Int32, Int32}) : SF::FloatRect
      x0, y0, x1, y1 = box
      SF.float_rect(x0.to_f32 / @width, y0.to_f32 / @height, (x1 - x0).to_f32 / @width, (y1 - y0).to_f32 / @height)
    end

    # The ONLY place this backend's view is touched. The view IS the clip's carrier, so
    # setting it anywhere else would silently replace the active clip; a tripwire pins
    # that (spec/rendering/instrument_tripwires_spec.cr, guard (f)).
    private def install_scissor(scissor : SF::FloatRect)
      @clip_view.scissor = scissor
      @target.view = @clip_view
    end

    # Capture rectangular region of pixels as packed UInt32 (RGBA: R in high byte)
    # GPU→CPU transfer via copy_to_image — use sparingly (cache validation only)
    protected def read_region_pixels(x : Int32, y : Int32, w : Int32, h : Int32) : Array(UInt32)
      image = render_texture.texture.copy_to_image
      result = Array(UInt32).new(w * h, 0_u32)
      h.times do |dy|
        w.times do |dx|
          px = x + dx
          py = y + dy
          if px >= 0 && px < image.size.x.to_i && py >= 0 && py < image.size.y.to_i
            sf_color = image.get_pixel(px, py)
            result[dy * w + dx] = (sf_color.r.to_u32 << 24) | (sf_color.g.to_u32 << 16) | (sf_color.b.to_u32 << 8) | sf_color.a.to_u32
          end
        end
      end
      result
    end

    # Release the native RenderTexture. NOT pooling — nothing here is ever reused; the earlier
    # pooling attempt corrupted FBO state (garbled text, ghost backgrounds) because it REUSED
    # textures, which is a different thing from freeing them. Freeing is what was missing: the GC
    # cannot feel driver memory, so an empty dispose meant no texture allocated since startup was
    # ever released (measured: 370 textures per create/drop cycle, RSS never returning).
    #
    # DEFERRED by design. Most dispose sites fire mid-render — while ANOTHER layer's RenderTexture
    # is the active target — and destroying an FBO there disturbs the GL state SFML tracks, which
    # is the corruption signature the pooling attempt produced. So dispose only ENQUEUES; the
    # renderer drains the queue once per frame at a point where nothing is mid-render.
    # The window is the renderer's: nothing to release here.
    protected def release_payload : Nil
      @target.as?(SF::RenderTexture).try { |texture| @@reaper << texture }
    end

    # Textures handed over by dispose, destroyed together at the frame boundary.
    @@reaper = [] of SF::RenderTexture

    # Destroy everything released during the frame. MUST be called with no RenderTexture active —
    # SFMLRenderer calls it after window.display, i.e. outside any layer's render.
    def self.drain_reaper : Int32
      n = @@reaper.size
      @@reaper.each(&.destroy!)
      @@reaper.clear
      n
    end

    # Convert CrymbleUI Color to SF::Color
    private def to_sf_color(color : Color) : SF::Color
      SF::Color.new(color.r, color.g, color.b, color.a)
    end
  end
end
