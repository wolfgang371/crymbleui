require "../core/counter_set"

module CrymbleUI
  # What the renderer hands to the GPU, counted at ONE choke point: RenderBackend's public ops (render_backend.cr),
  # which every backend - CrSFMLBackend, TestRenderBackend, WebBackend, each window among them - passes, so a headless
  # spec can assert the GPU work a change costs, and an SFML or web run reports the same ledger by construction.
  # Counts, not times: exact, and indifferent to load. What they EXCLUDE: how long the GPU takes for each (a large blit
  # and a small one are one draw each; the pixel totals carry the size), and the driver's own work. Counted in a
  # MEASURING build only (Measuring.only, src/core/measuring.cr: one that compiles the measuring backend - the specs,
  # the scorecard, the parity programs); a production build has none of it, and reads 0 here.
  module GpuWork
    include CounterSet

    # OBJECTS - what the backends make and do beyond drawing
    class_property surfaces_created : Int64 = 0 # render targets made (RenderBackend#made_surface; a window is none)
    class_property surfaces_released : Int64 = 0
    class_property readbacks : Int64 = 0        # GPU-to-CPU transfers (pixel captures)
    class_property readback_pixels : Int64 = 0
    class_property displays : Int64 = 0         # a surface's drawing flushed
    class_property moves : Int64 = 0            # in-place moves of a surface's pixels (RenderBackend#copy_within)
    class_property move_pixels : Int64 = 0

    # SUBMISSIONS - what the GPU is handed, by ONE definition whichever backend draws: SFML's own decomposition (a
    # move is two full-texture draws through its scratch target, compositing into the window counts, a window is one
    # more target, an outlined circle is two draws - its fill and its outline). EXCLUDED, stated: set_pixels' upload (a
    # test seam), the GPU's own execution time and the driver's work, and a layer saved as a PNG (RenderDebug.dump,
    # Testing::LayerCapture.save_layer_image): what a person reads, never what a run is measured by.
    class_property draw_calls : Int64 = 0       # SFML draw submissions: a shape, a sprite, a text, a clear - draw_rect 4
    class_property vertices : Int64 = 0         # as submitted: a Shape's fan (points + 2), a sprite 4, 6 a glyph quad
    class_property glyph_quads : Int64 = 0      # a text's non-whitespace characters
    class_property fill_px : Int64 = 0          # each draw's bounding box within the clip and the surface (not coverage)
    class_property clear_px : Int64 = 0         # every cleared pixel (whole clears and damage rects)
    class_property target_switches : Int64 = 0  # a draw into another surface than the last draw
    class_property texture_switches : Int64 = 0 # a draw sampling another texture than the last textured draw
    class_property blend_switches : Int64 = 0   # a draw with another blend than the last draw
    class_property clip_changes : Int64 = 0     # an effective scissor change
    # The switches' state: serials (RenderBackend.next_serial - never reused) and blend codes; 0 = none yet. State, not
    # counters - never shown -, but saved and restored with them (the cache validator's own render leaves no phantom
    # switch): a CounterSet of its own.
    module Switch
      class_property last_target : Int64 = 0
      class_property last_texture : Int64 = 0
      class_property last_blend : Int64 = 0

      include CounterSet
    end

    # The ledger and its switch state, as a process starts
    def self.reset : Nil
      previous_def
      Switch.reset
    end

    BLEND_REPLACE = 100_i64 # a blit's BlendNone; a BlendMode is its value + 1

    # One submission: `draws` draw calls of `vertices` vertices into `target`, filling `box` (clipped to `clip`, a
    # device box {x0, y0, x1, y1} or nil, and to the target's `width` x `height`), sampling `texture` (0: none) with
    # `blend`.
    def self.note_submit(target : Int64, width : Int32, height : Int32, clip : {Int32, Int32, Int32, Int32}?,
                         box : Rect, draws : Int32, vertices : Int32, texture : Int64 = 0,
                         blend : Int64 = 1_i64) : Nil
      @@draw_calls &+= draws
      @@vertices &+= vertices
      @@fill_px &+= box_px(box, clip, width, height)
      note_state(target, texture, blend)
    end

    # A clear of `px` pixels of `target` (a whole clear, or a damage rect's)
    def self.note_clear(target : Int64, px : Int64) : Nil
      @@draw_calls &+= 1
      @@clear_px &+= px
      @@target_switches &+= 1 if Switch.last_target != target
      Switch.last_target = target
    end

    def self.note_glyphs(count : Int32) : Nil
      @@glyph_quads &+= count
    end

    # The effective scissor changed (from `before` to `after`, device boxes or nil)
    def self.note_clip(before : {Int32, Int32, Int32, Int32}?, after : {Int32, Int32, Int32, Int32}?) : Nil
      @@clip_changes &+= 1 if before != after
    end

    private def self.note_state(target : Int64, texture : Int64, blend : Int64) : Nil
      @@target_switches &+= 1 if Switch.last_target != target
      Switch.last_target = target
      if texture != 0
        @@texture_switches &+= 1 if Switch.last_texture != texture
        Switch.last_texture = texture
      end
      @@blend_switches &+= 1 if Switch.last_blend != blend
      Switch.last_blend = blend
    end

    # The pixels of `box` inside `clip` and a `width` x `height` surface
    def self.box_px(box : Rect, clip : {Int32, Int32, Int32, Int32}?, width : Int32, height : Int32) : Int64
      x0 = Math.max(box.x, 0.0)
      y0 = Math.max(box.y, 0.0)
      x1 = Math.min(box.x + box.width, width.to_f64)
      y1 = Math.min(box.y + box.height, height.to_f64)
      if c = clip
        x0 = Math.max(x0, c[0].to_f64)
        y0 = Math.max(y0, c[1].to_f64)
        x1 = Math.min(x1, c[2].to_f64)
        y1 = Math.min(y1, c[3].to_f64)
      end
      return 0_i64 if x1 <= x0 || y1 <= y0
      ((x1 - x0) * (y1 - y0)).round.to_i64
    end

    # The bounding box of the rect `length` x `width` along the segment from (x1, y1) - SFML's line shape
    def self.line_box(x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64, width : Float64) : Rect
      dx = x2 - x1
      dy = y2 - y1
      length = Math.sqrt(dx * dx + dy * dy)
      return Rect.new(x1, y1 - width / 2.0, 0.0, width) if length == 0.0
      nx = -dy / length * width / 2.0
      ny = dx / length * width / 2.0
      xs = {x1 + nx, x1 - nx, x2 + nx, x2 - nx}
      ys = {y1 + ny, y1 - ny, y2 + ny, y2 - ny}
      Rect.new(xs.min, ys.min, xs.max - xs.min, ys.max - ys.min)
    end

    # The vertices SFML submits for a convex shape of `points` points (a triangle fan with its centre, closed)
    def self.fan(points : Int32) : Int32
      points + 2
    end

    # A move (RenderBackend#copy_within) as SFML submits it: the whole buffer drawn into the process's scratch target
    # shifted by (dx, dy) - its fill counted within the buffer's own size, whatever the scratch grew to - then the
    # scratch drawn back over the destination box (tx, ty, w, h). Both replace (BlendNone).
    def self.note_move_submissions(target : Int64, width : Int32, height : Int32, dx : Int32, dy : Int32,
                                   tx : Int32, ty : Int32, w : Int32, h : Int32) : Nil
      scratch = RenderBackend.move_scratch_serial
      note_submit(scratch, width, height, nil, Rect.new(dx.to_f64, dy.to_f64, width.to_f64, height.to_f64), 1, 4,
        texture: target, blend: BLEND_REPLACE)
      note_submit(target, width, height, nil, Rect.new(tx.to_f64, ty.to_f64, w.to_f64, h.to_f64), 1, 4,
        texture: scratch, blend: BLEND_REPLACE)
    end

    def self.note_move(width : Int32, height : Int32) : Nil
      @@moves &+= 1
      @@move_pixels &+= width.to_i64 * height.to_i64
    end

    def self.note_readback(width : Int32, height : Int32) : Nil
      @@readbacks &+= 1
      @@readback_pixels &+= width.to_i64 * height.to_i64
    end

    # The whole ledger, one `name=value` per counter
    def self.summary : String
      counter_names.zip(counter_snapshot).join(" ") { |(name, value)| "#{name}=#{value}" }
    end
  end
end
