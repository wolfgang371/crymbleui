require "./types"
require "./widget"
require "../rendering/render_backend"
require "../rendering/pixel_snap"

module CrymbleUI
  # Axis of a content-layer resize move (see ResizeShift).
  enum ShiftAxis
    Horizontal # a column resize: the region RIGHT of the boundary translates in x
    Vertical   # a row resize: the region BELOW the boundary translates in y
  end

  # One-shot request to MOVE the part of a VirtualMatrix content buffer past a resized line, instead of repainting
  # it: everything before the line's trailing edge (along `axis`) stays, the resized line repaints, and everything past
  # it slides by `delta_px` - with buffer_origin UNCHANGED. Set by VirtualMatrix's resize branch
  # (Layer#mark_needs_resize_shift), consumed on the next damage pass by LayerRenderer#damage_buffer, which moves the
  # pixels and the record's entries together, or drops the shift (an untrusted record, a reset, a recenter) and lets
  # the record's diff repaint what moved: a mismatch costs a repaint, never a stale pixel.
  #
  # `line_px` is the layer-local coordinate of the resized line's leading edge and `boundary_local_px` the NEW one of
  # the first shifted line's (ruler + cumulative size). The renderer subtracts buffer_origin (the one reader).
  struct ResizeShift
    getter axis : ShiftAxis
    getter line_px : Int32
    getter boundary_local_px : Int32
    getter delta_px : Int32 # signed; > 0 widen (shift away from origin), < 0 shrink

    def initialize(@axis : ShiftAxis, @line_px : Int32, @boundary_local_px : Int32, @delta_px : Int32)
    end
  end

  # Layer represents a render target with its own backend
  # Layers are composited in the order of the widget tree (Layer.composite_order)
  #
  # Design principles:
  # - Each layer has content-sized backend (with buffer) for memory efficiency
  # - z_index orders an owner's OWN layers; where they go among the others is the tree's business
  # - Always dynamic rendering (re-render when contents change)
  # - Widgets own their layers (WindowPanel has @internal_layer)
  # - Backend is renderer-specific (SFML or test), assigned by renderer
  #
  # INVARIANT (siblings no-overlap):
  # - Sibling widgets within a layer MUST NOT have overlapping bounds
  # - Siblings paint in order, so an overlap would show whichever painted last
  # - Future: will relax with explicit z-index for widget overlapping
  class Layer
    include StableHash # the frame's layer sets walk by creation, not address
    include SurfaceHolder
    include CensusLayer
    # Global registry of all layers (for efficient lookup without tree traversal)
    @@all_layers = Set(Layer).new

    # Identity
    property id : String
    property z_index : Int32

    # Spatial properties
    # bounds is pull-based: computed from owner_widget when available; the rect set here (`bounds=`, or at
    # construction) is the answer of an ownerless layer (drag ghost, drop highlight) and of an owner that states
    # none (Widget#compute_bounds_for_layer)
    getter cached_bounds : Rect
    property opacity : Float64 # 0.0 - 1.0
    setter blend_mode : BlendMode

    # How the compositor blends the layer - PULLED from its owner like background_color (compute_blend_for_layer: a
    # grid's cursor overlay follows the live highlight delta's sign, so a Theme.set flips it); nil (Widget's
    # default), or no owner, = the value set here
    def blend_mode : BlendMode
      @owner_widget.try(&.compute_blend_for_layer(self)) || @blend_mode
    end

    # Where the layer's content lies in its owner's CONTENT space - the render origin: widgets are painted into
    # the buffer at `absolute position - content_rect.position`, so an ancestor's scroll changes nothing in the
    # buffer (only where it is composited). The owner states it (compute_bounds_for_layer: a LayerOwner's
    # absolute_bounds, Widget's default the rect set here); an ownerless layer (the drag ghost, the drop
    # highlight) is the rect set here.
    def content_rect : Rect
      (owner = @owner_widget) ? owner.compute_bounds_for_layer(self) : @cached_bounds
    end

    # The factor this layer's content is drawn at - pulled from its owner like content_rect
    # (compute_scale_for_layer: 1.0 for every owner but a fitted). The content rect's origin is the centre of
    # the scale: a content edge e lies at buffer coordinate (e - content_rect.position) * render_scale.
    def render_scale : Float64
      if owner = @owner_widget
        owner.compute_scale_for_layer(self)
      else
        1.0
      end
    end

    # Where the layer is composited, in WINDOW space: its content rect's origin minus the shift its owner's
    # ancestors paint it with (Widget#enclosing_scroll), at its `size` - the same rect when nothing above
    # scrolls or scales.
    def bounds : Rect
      rect = content_rect
      x, y = rect.x, rect.y
      if owner = @owner_widget
        s = owner.enclosing_scroll
        x, y = x - s.x, y - s.y
      end
      Rect.new(Vec2.new(x, y), extent_of(rect))
    end

    # Its extent in buffer and window pixels: the content rect's size times render_scale (just that size,
    # unscaled). A reader of the size alone takes no scroll walk.
    def size : Size
      extent_of(content_rect)
    end

    # The one rule for the layer's pixel extent: a content rect's size at render_scale (x 1.0 is exact).
    private def extent_of(rect : Rect) : Size
      f = render_scale
      Size.new(rect.width * f, rect.height * f)
    end

    # Setter: updates cached_bounds (used for drag ghost layer and initial creation)
    def bounds=(value : Rect)
      @cached_bounds = value
    end

    # Background color for buffer clearing (panel content area, over-allocated texture space).
    # Used instead of rendering full-panel background FillRect primitive: every damage rect is cleared to it
    # before the widgets meeting it repaint.
    # PULL-BASED (snapshot-drop, mirrors `bounds`): a theme-derived layer background would go
    # stale on a Theme.set, so the layer asks its owner for the live color via
    # compute_background_for_layer (nil = no theme override, Widget's default → use @cached_background_color).
    # Ownerless layers use the cached value too.
    @cached_background_color : Color

    def background_color : Color
      @owner_widget.try(&.compute_background_for_layer(self)) || @cached_background_color
    end

    def background_color=(value : Color)
      @cached_background_color = value
    end

    # Rendering backend (assigned by renderer: CrSFMLBackend or TestRenderBackend)
    getter backend : RenderBackend?

    # The surface it replaces - nil included - is released: one release point.
    def backend=(surface : RenderBackend?) : Nil
      old = @backend
      @backend = surface
      surface.try { |s| SurfaceCensus.note_held(s, self) }
      unless old.same?(surface)
        old.try(&.dispose)
        @damage_record = nil # it described the old buffer
      end
    end

    # One painting widget in a damage-repainted layer's record, in layer pixels: its span (where its primitives are
    # placed) and the part of it its ancestors show; what it draws - its primitives version, and its primitives and
    # foreground by value (a rebuild's fresh instance has a version of its own, so it is compared by what it draws);
    # `last`, the index of its last descendant's entry (itself when none): its foreground is painted after them; and
    # `place`, a hash of its place in the layer's tree (child indices: id-less siblings share a path_id), which pairs
    # it with the entry it follows. The arrays alias get_primitives' result and are never mutated.
    record DamageEntry, widget : Widget, span : Rect, shown : Rect, version : UInt64,
      primitives : Array(DrawPrimitive), foreground : Array(DrawPrimitive), last : Int32, place : UInt64

    # What a damage-repainted layer's buffer holds (LayerRenderer#render_damage): the surface and background it was
    # painted on, the extent painted, its painting widgets parent-first, an index by place (a hint: two places
    # may hash alike, and then one keeps the slot), and the scroll its widgets were painted at (its owner's
    # Widget#painted_scroll_for: a sticky band's axis of its grid's painted scroll, whole pixels - the next pass slides
    # the buffer by its change). Dropped with its buffer.
    record DamageRecord, backend : RenderBackend, background : Color, extent : Size,
      entries : Array(DamageEntry), places : Hash(UInt64, Int32), scroll : {Int32, Int32}

    property damage_record : DamageRecord? = nil

    # The containers of the record before last, cleared and filled again by the next pass (double-buffered with
    # damage_record's): a pass allocates per change, not per widget of the layer
    property spare_damage_entries = [] of DamageEntry
    property spare_damage_places = {} of UInt64 => Int32

    # Track bounds from last render for change detection
    @last_rendered_bounds : Rect?

    # Tree structure
    property parent : Layer?
    property children : Array(Layer)
    # Widgets directly in this layer (INVARIANT: siblings must not overlap)
    property widgets : Array(Widget)
    # Owner widget (e.g., WindowPanel that owns this layer)
    property owner_widget : Widget?
    # The widget an ownerless layer is composited WITH (the drop highlight's target), or nil: the renderer
    # puts the layer, each frame, directly after the last layer that paints the widget - so whatever covers
    # the widget covers it too - and composites it not at all while no layer of the frame paints the widget.
    # Its owner re-places it before every render (DragManager#follow_pointer runs in prepare_layout), so a
    # moved, closed or replaced widget needs no check here. A re-place alone never wakes a frame (the render
    # trigger sums owned layers); every re-place today rides an event that renders anyway - a layer that
    # changed by itself (an animated wash) would have to feed the trigger.
    property composite_anchor : Widget? = nil

    # One-shot content-layer resize move (set by VirtualMatrix's resize branch, consumed - moved or dropped - by the
    # next damage pass, LayerRenderer#damage_buffer).
    property resize_shift : ResizeShift? = nil

    # A pass is asked for (any mark: mark_needs_render / mark_needs_layout / the clear and resize marks); ended by the
    # pass (clear_render_state). One flag: a pass diffs the record whatever asked for it, so no mark needs a kind of
    # its own - a re-layout's sibling re-check keys on what the diff finds (LayerRenderer#render_damage).
    getter? marked : Bool = true

    # Viewport cache support for efficient scrolling
    # When viewport_cache=true, the layer uses an oversized buffer:
    # - Buffer size = viewport + 2*cache_extent (extra pixels on each side)
    # - scroll_offset tracks viewport position in content space
    # - buffer_origin tracks which content coord is at buffer position (0,0)
    # - A scroll inside the buffer only moves the composite's sample; a recenter moves the buffer's pixels and
    #   repaints the strips the move uncovered
    @scroll_offset : Vec2 = Vec2.zero

    def scroll_offset : Vec2
      @scroll_offset
    end

    # App-level pull: monotonic version of the scroll input, summed into frame_aggregate_rev so
    # a scroll (which the compositor must re-sample) moves the aggregate and triggers a frame.
    @scroll_rev : UInt64 = 0
    getter scroll_rev : UInt64

    # Monotonic version of the layer's COMPOSITE position. A panel drag moves the layer at the
    # compositor level without re-rendering any widget (window_panel.cr: "No mark_needs_render needed
    # during drag" — O(1) drag), so without this the version-keyed pull trigger is blind to the move
    # (it only repainted via the SFML event-loop push). Summed into frame_aggregate_rev and bumped at
    # the mutation site, exactly like scroll_rev. A drag thus re-composites (no widget re-render).
    @position_rev : UInt64 = 0
    getter position_rev : UInt64

    def bump_position_rev : Nil
      @position_rev &+= 1
    end

    # Monotonic version of buffer-CLEAR events (mark_needs_clear_and_render — reflow / sticky
    # reposition / zoom). A clear bumps no widget/scroll/position rev, so without this it is invisible to
    # frame_aggregate_rev. Summed into the aggregate so a clear moves the trigger directly — this is what
    # let the any_needs_render? dirty-walk backstop be deleted (the trigger is now purely version-keyed).
    @clear_rev : UInt64 = 0
    getter clear_rev : UInt64

    # Monotonic COMPLETENESS token for the layer dirty-marks that carry no other rev — the
    # mark_needs_render / mark_needs_layout family sets @marked
    # but bumps no scroll/clear/widget rev, so without this a bare layer mark is invisible to
    # frame_aggregate_rev and the pure version-keyed trigger silently drops it (the cursor-flash class).
    # Summed into content_rev so ANY layer-level dirty-mark moves the trigger. NOT a behavioural signal —
    # the kind of pass stays in @needs_clear / @resize_shift, so folding them
    # into ONE completeness counter does NOT break signal-separation; it is separate from @clear_rev by
    # that same separation (clear is the CLEAR signal), not because clear couldn't carry the value.
    @render_rev : UInt64 = 0

    # The pulled background_color as a monotone rev: bumped whenever content_rev sees it differ from the last value
    # it saw, so a Theme.set (a timer, the OS theme) moves the frame aggregate and body_rev. A colour HASH in the sum
    # would not be monotone (two layers swapping colours cancel); this keeps "a sum of monotone revs".
    @background_rev : UInt64 = 0
    @background_seen : Color? = nil

    private def note_background : Nil
      bg = background_color
      return if bg == @background_seen
      @background_seen = bg
      @background_rev &+= 1
    end

    # Version of this layer's CONTENT at its last body-render — frame_aggregate_rev's per-layer
    # contribution MINUS position_rev (see content_rev / viewport_body_stale?). A viewport_cache layer
    # re-renders its O(visible) body only when this moves; a WindowPanel DRAG bumps position_rev alone
    # (window_panel.cr: "No mark_needs_render needed during drag"), and the unconditional composite
    # already re-blits the cached buffer at the pulled bounds — so a move must NOT re-run the body. This
    # stamp records what was last rendered; it excludes position on purpose (a move is a composite).
    @rendered_content_rev : UInt64 = 0

    # Is the buffer painted on another background than the layer's now? background_color is PULLED (a Theme.set, a
    # plain setter change it with no mark), so this compares by value: the record IS the colour its pixels were
    # painted on (no record: the next pass is whole damage anyway). A stale layer needs a render (needs_render?), and
    # its pass repaints whole damage (LayerRenderer#record_trusted?).
    def background_stale? : Bool
      (record = @damage_record) ? record.background != background_color : false
    end

    def scroll_offset=(value : Vec2)
      return if value == @scroll_offset
      {% if flag?(:verify_bounds) %}
        # Only a viewport_cache layer is scrolled by its composite; any other holds the scroll in its widgets' bounds
        # (a grid's sticky bands), so a scroll written to it is honoured by nothing
        assert(@viewport_cache, "layer #{@id} is given a scroll_offset, but only a viewport_cache layer's composite scrolls")
      {% end %}
      @scroll_offset = value
      @scroll_rev &+= 1
      # Nothing is marked: a scroll inside the buffer is the composite's alone, and the body gate asks whether the
      # viewport still fits the buffer (viewport_body_stale?)
    end

    property viewport_cache : Bool = false
    property cache_extent : Float64 = 0.0     # Extra pixels to pre-render beyond viewport
    getter buffer_origin : Vec2 = Vec2.zero   # Content coord at buffer position (0,0)

    # The whole-valued backstop: render subtracts buffer_origin.to_i (truncate-first), the composite
    # truncates scroll-buffer_origin (subtract-first) — they agree only for a whole origin, else a 1px seam.
    # PRODUCTION has no public buffer_origin writer: every write funnels through recenter_origin! (the one
    # writer), which is the only caller of this backstop besides the test seam below.
    private def write_buffer_origin(value : Vec2)
      {% if flag?(:verify_bounds) %}
        if @viewport_cache
          PixelSnap.whole(value.x, "buffer_origin.x of viewport_cache layer '#{@id}'")
          PixelSnap.whole(value.y, "buffer_origin.y of viewport_cache layer '#{@id}'")
        end
      {% end %}
      @buffer_origin = value
    end

    # Composite-seam invariant: a viewport_cache composite must NEVER clamp — the origin is
    # whole+fitting by construction. The renderers pass the sample they will actually blit from; if it
    # differs from the unclamped (scroll-origin), the invariant broke → fail loudly. Checks THIS composite's
    # actual (post-clip) sample, so a legitimately clipped viewport (which only relaxes the clamp) can't
    # false-raise. Extracted so SFMLRenderer and TestRenderer share ONE check, not two copies.
    def assert_composite_fits!(sample_x : Int32, sample_y : Int32) : Nil
      {% if flag?(:verify_bounds) %}
        if @viewport_cache &&
           (sample_x != PixelSnap.origin(@scroll_offset.x - @buffer_origin.x) ||
           sample_y != PixelSnap.origin(@scroll_offset.y - @buffer_origin.y))
          raise "composite clamped viewport_cache layer '#{@id}' — buffer_origin invariant broken " \
                "(scroll=#{@scroll_offset} origin=#{@buffer_origin})"
        end
      {% end %}
    end
    # Where inside the (oversized) buffer the visible viewport starts —
    # THE single source of truth for viewport-cache sampling, used by
    # the live compositor AND capture_composited_frame so they cannot
    # diverge (2026-06-05: the capture plain-blitted from (0,0) and
    # shifted every captured PNG of a viewport-cache layer by the cache
    # margin — the instrument was the bug, not the renderer).
    def viewport_sample_origin(buffer_width : Int32, buffer_height : Int32,
                               viewport_width : Int32, viewport_height : Int32) : {Int32, Int32}
      # The clamp is a defensive memory-safety bound on the texture read. This method is PURE (no raise):
      # it is also the fit PROBE (`viewport_fits_buffer?` derives from it), so it must be able to observe a
      # clamp without failing. The invariant "a viewport_cache composite never clamps" is asserted at the
      # WRITER (`recenter_origin!`) and at the composite seam (both renderers) under -Dverify_bounds.
      x = PixelSnap.origin(@scroll_offset.x - @buffer_origin.x).clamp(0, {buffer_width - viewport_width, 0}.max)
      y = PixelSnap.origin(@scroll_offset.y - @buffer_origin.y).clamp(0, {buffer_height - viewport_height, 0}.max)
      {x, y}
    end

    # The sole writer of buffer_origin for a viewport_cache layer. Returns an ALWAYS-WHOLE origin,
    # positioned so the viewport fits the buffer at it — per axis `PixelSnap.origin(scroll - origin) ∈ [0,
    # buffer - PixelSnap.cover(viewport)]` — so `viewport_sample_origin` (the one reader) never clamps and render/composite,
    # which truncate the origin differently, agree. Preserves the cache_extent quantization grid away from
    # capacity (the scroll round-trip "19px shift" guard); clamps to whole bounds near capacity; and at zero
    # margin (empty integer range) uses floor(scroll) — the sub-pixel-best whole origin, tear-free.
    def compute_buffer_origin(buffer_width : Int32, buffer_height : Int32) : Vec2
      Vec2.new(
        compute_buffer_origin_axis(@scroll_offset.x, buffer_width, size.width),
        compute_buffer_origin_axis(@scroll_offset.y, buffer_height, size.height)
      )
    end

    private def compute_buffer_origin_axis(scroll : Float64, buffer : Int32, viewport : Float64) : Float64
      ce = @cache_extent
      return scroll.floor if ce <= 0.0
      q = (((scroll - ce) / ce).round * ce).round # quantized ideal, whole even for a fractional cache_extent
      vw = PixelSnap.cover(viewport)
      lo = (scroll - (buffer - vw)).ceil # smallest whole origin with (scroll-origin) <= buffer-vw
      hi = scroll.floor                  # largest whole origin with (scroll-origin) >= 0
      lo <= hi ? q.clamp(lo, hi) : hi    # empty range (zero margin) -> floor(scroll)
    end

    # Does the viewport fit the buffer at the LIVE buffer_origin — i.e. will the one reader
    # (`viewport_sample_origin`) return WITHOUT clamping? Derived from the reader so the predicate cannot
    # drift from the composite. One-directional: the live composite may pass a smaller ancestor-clipped
    # viewport, which only relaxes the clamp, so a `true` here never yields a shift (a `false` in the
    # clipped band is at worst a harmless extra recenter).
    def viewport_fits_buffer?(buffer_width : Int32, buffer_height : Int32) : Bool
      vw = PixelSnap.cover(size.width)
      vh = PixelSnap.cover(size.height)
      sample = viewport_sample_origin(buffer_width, buffer_height, vw, vh)
      unclamped = { PixelSnap.origin(@scroll_offset.x - @buffer_origin.x), PixelSnap.origin(@scroll_offset.y - @buffer_origin.y) }
      sample == unclamped
    end

    # The one production writer of buffer_origin: compute the whole+fitting origin and set it, asserting the fit at
    # the source under -Dverify_bounds. All viewport_cache recenter/first-render sites funnel through this
    # (LayerRenderer#damage_buffer). Returns the new origin (the recenter's move needs it as a value).
    def recenter_origin!(buffer_width : Int32, buffer_height : Int32) : Vec2
      origin = compute_buffer_origin(buffer_width, buffer_height)
      write_buffer_origin(origin)
      {% if flag?(:verify_bounds) %}
        raise "recenter_origin! produced a non-fitting origin for '#{@id}' " \
              "(scroll=#{@scroll_offset} origin=#{origin} buffer=#{buffer_width}x#{buffer_height})" \
          unless viewport_fits_buffer?(buffer_width, buffer_height)
      {% end %}
      origin
    end
    # A clear is requested: the next pass does not trust its record and repaints the whole layer
    # (LayerRenderer#record_trusted?); mark_needs_clear_and_render sets it, the pass consumes it.
    property needs_clear : Bool = false

    def initialize(@id : String, @cached_bounds : Rect, @z_index : Int32 = 0, background_color : Color = Color.new(0, 0, 0, 0), @owner_widget : Widget? = nil)
      @cached_background_color = background_color
      @opacity = 1.0
      @blend_mode = BlendMode::Normal
      @parent = nil
      @children = [] of Layer
      @widgets = [] of Widget
      @backend = nil

      register # in the global layer registry

      {% if flag?(:DEBUG_RENDER) %}
        puts "[LAYER CREATED: #{@id}, bg=#{@cached_background_color}]"
      {% end %}
    end

    # Get all layers that are currently in the active widget tree
    # Filters out orphaned layers (from old widgets after rebuild)
    # O(k × d) where k = layers (~5-10), d = tree depth (~10-15)
    def self.active_layers(root : Widget) : Array(Layer)
      @@all_layers.select { |layer| layer.in_tree?(root) }.to_a
    end

    # Check if any layer in the registry needs rendering
    # More efficient than collecting all layers when we just need a boolean
    def self.any_needs_render?(root : Widget) : Bool
      @@all_layers.any? { |layer| layer.in_tree?(root) && layer.needs_render? }
    end

    # App-level pull render-trigger: a version-keyed aggregate over all in-tree layers. The SFML
    # loop renders a frame iff this moved since the last render — the correct-by-construction
    # replacement for any_needs_render? (which can MISS a change nobody marked). Captures every input
    # under versioning: content/theme/zoom/layout (each widget's primitive_cache_rev), structure (a +1
    # per widget, so add/remove moves it), scroll (scroll_rev), layer composite position (position_rev,
    # so a panel drag re-composites). O(rendered widgets) — bounded by the
    # viewport for virtual content. The event-driven 0%-idle behaviour is preserved: no change → same
    # aggregate → no frame.
    def self.frame_aggregate_rev(root : Widget) : UInt64
      agg = 0_u64
      @@all_layers.each do |layer|
        next unless layer.in_tree?(root)
        # content_rev = scroll_rev + clear_rev + render_rev + Σ widget revs; add position_rev for the
        # composite-move axis. ONE summation lives in content_rev — the render loop reuses it to gate
        # viewport_cache layers, so the trigger and the gate can never drift apart.
        agg &+= layer.content_rev &+ layer.position_rev
      end
      # a told widget's layout is this frame's work too, and a new title the root window shows (title_to_apply)
      agg &+ LayoutContext.tells &+ (root.as?(Window).try(&.title_rev) || 0_u64)
    end

    # Not private: content_rev (an instance method) reuses it, and a private class method is not
    # callable from an instance. Pure helper, no state.
    def self.sum_widget_revs(w : Widget, agg : UInt64) : UInt64
      agg &+= w.primitives_version # the pull node's version for Dynamic widgets (residual rev otherwise)
      agg &+= 1_u64 # structure: count each widget so an add/remove moves the aggregate
      w.children.each { |c| agg = sum_widget_revs(c, agg) }
      agg
    end

    # Remove layer from registry (called when layer is no longer needed). Leaving it changes the composite set
    # (Layer.reorder!): a frame that collected it - a grid's flush retiring a closed list's layers mid-walk - collects
    # again rather than paint it on a fresh surface.
    def unregister : Nil
      Layer.reorder! if @@all_layers.delete(self)
    end

    # This layer is gone: its surface is disposed, it leaves the registry, and the widgets standing on it
    # that `root` cannot reach (with no root, none can) are released. Those fall through both teardown
    # nets - dispose_subtree only recurses @children, and a widget a layer still lists after it left its parent's
    # @children is not in it - and their pull nodes would keep the global zoom/theme Sources pinning them. A
    # reachable one lives on (a layer holds widgets it does not own), so the layer lets go of it without
    # releasing it. Whatever an app's hook raised in a widget's release, the layer is released all the same.
    def release(root : Widget?) : Nil
      self.backend = nil
      Layer.release_unreachable_widgets(self, root)
    ensure
      @widgets.clear
      unregister
    end

    # This layer's owner has LEFT the tree, and may come back (a grid detaches a cell an adapter can hand back):
    # its surface is disposed and it leaves the registry, but it keeps its widgets, so returning needs no rebuild.
    # Marked for a full render on the fresh surface it gets when it is collected again (as a zoom change does).
    def retire : Nil
      self.backend = nil
      reset_first_render
      mark_needs_layout
      unregister
    end

    # Whether this layer is in the registry (a dropped or retired one is not). O(1): the registry is a hash set of
    # references (Layer defines no ==, so the set keys by identity).
    def registered? : Bool
      @@all_layers.includes?(self)
    end

    # SurfaceHolder: the surface in its backend slot, while registered and attached (SurfaceCensus): in_tree? of a root
    # an App holds now (parent links, as the compositor walks them). An ownerless layer (the drag ghost, the drop
    # highlight) while a DragManager's slot holds it.
    def holds_surface?(surface : RenderBackend) : Bool
      return false unless registered? && @backend.same?(surface)
      return SurfaceCensus.layer_held?(self) unless @owner_widget
      SurfaceCensus.held_roots.any? { |root| in_tree?(root) }
    end

    # Joins the registry - when made, and the mirror of retire for an owner that came back. Idempotent. Joining
    # changes the composite set (Layer.reorder!), as leaving it does (unregister).
    def register : Nil
      Layer.reorder! if @@all_layers.add?(self)
      SurfaceCensus.note_layer(self)
    end

    # CensusLayer: registered and owned, with its owner in no tree an App the census knows holds
    def stray_layer? : Bool
      !@owner_widget.nil? && registered? && SurfaceCensus.held_roots.none? { |root| in_tree?(root) }
    end

    def census_name : String
      "layer #{@id} of #{@owner_widget.try(&.path_id)}"
    end

    # A copy of the registry (instrumentation: what it holds, by identity)
    def self.registered_layers : Array(Layer)
      @@all_layers.to_a
    end

    # Clear all layers from registry (useful for tests)
    def self.clear_registry
      @@all_layers.clear
    end

    # Drop and RELEASE every widget on `layer` that `root` can no longer reach.
    #
    # Both orphan sweeps below need exactly this, because it is one rule: a widget whose parent
    # chain no longer reaches the root is not rendered again from here (the renderer walks from the
    # root and from this list, and this removes it from the list), so what it holds is dead - its
    # pull nodes, which the global zoom/theme Sources would otherwise keep alive. (A grid cell an adapter may hand
    # back is never among them: the grid takes a cell off its layer's list when it detaches it, and releases it
    # itself - release_detached; and a grid found unreachable here is told it leaves for good by dispose_subtree, so
    # it releases its cells first.) Everything under it via @children is unreachable for the same reason, which is
    # what makes dispose_subtree the right instrument. A widget the rebuild already disposed (its old tree, disposed
    # before this sweep) is dead: dispose_subtree does nothing for it - no second walk, no second tell.
    #
    # Reachability is asked per widget rather than inferred from the layer's own state: a layer
    # holds widgets it does not own, so "this layer is dying" does not by itself mean "this widget
    # is dead".
    #
    # Each release is attempted (CrymbleUI.attempt): a hook of the app's that raises in one (a leaving_for_good) leaves
    # no other widget of the layer unreleased; the first failure is raised after the last.
    protected def self.release_unreachable_widgets(layer : Layer, root : Widget?) : Nil
      failure = nil.as(Exception?)
      layer.widgets.reject! do |widget|
        orphaned = !(root && widget.widget_in_tree?(root)) # nil: no root reaches it
        CrymbleUI.attempt { widget.dispose_subtree }.try { |ex| failure ||= ex } if orphaned
        orphaned
      end
      failure.try { |ex| raise ex }
    end

    # Clean up orphaned layers from the registry
    # Called during app rebuild to prevent memory accumulation
    # An orphaned layer is one whose owner_widget is not in the active widget tree
    # This fixes the issue where rapid rebuilds cause @@all_layers to grow unboundedly
    #
    # Only OWNED layers are judged: an ownerless one (the drag ghost, the drop highlight) is in no tree by
    # construction, lives across rebuilds, and is released by whoever created it. An owned layer is an orphan when its
    # owner is in no tree a live App holds (LiveApps.roots, judged by Layer#in_tree?): the old tree's left-outs, a build that raised after it
    # made a Window, anything that never reached a tree - and never another App's tree (the registry is global).
    # `root`: the tree whose widgets a released layer must not dispose (Layer#release).
    # None while an App is inside its build() (a build that rebuilds another App): the tree it is making is held by
    # no App yet, and its layers - and the kept widgets they list - are not orphans. The next sweep judges them.
    def self.cleanup_orphaned_layers(root : Widget)
      return if LiveApps.building?
      roots = LiveApps.roots
      # Collect orphaned layers (can't modify Set while iterating)
      orphaned = @@all_layers.select { |layer| layer.owner_widget && roots.none? { |held| layer.in_tree?(held) } }
      orphaned.each do |layer|
        layer.release(root)

        {% if flag?(:DEBUG_RENDER) %}
          puts "[LAYER CLEANUP] Removed orphaned layer: #{layer.id}"
        {% end %}
      end

      {% if flag?(:DEBUG_RENDER) %}
        if !orphaned.empty?
          puts "[LAYER CLEANUP] Cleaned up #{orphaned.size} orphaned layers, #{@@all_layers.size} remain"
        end
      {% end %}
    end

    # Remove orphaned widgets from all active layers.
    # After rebuild, reconciled layers may retain widgets from the old tree
    # (e.g., CursorOverlayWidget added to layer.widgets but not @[Reconcile]d).
    # New widgets get appended, old ones accumulate → stale rendering.
    def self.cleanup_orphaned_widgets(root : Widget)
      active_layers(root).each do |layer|
        {% if flag?(:DEBUG_RENDER) %}
          original_size = layer.widgets.size
        {% end %}
        # Releases, not merely drops. Stranding a surface HERE is worse than on an orphaned layer:
        # this layer stays ALIVE, so nothing else ever comes back for it. Until this was fixed the
        # release happened only INCIDENTALLY, via App#rebuild's discarded-generation walk reaching
        # the same widgets through the old root's @children — remove that walk and a WindowPanel's
        # Chrome (580x30) was left unreleased on a surviving layer.
        release_unreachable_widgets(layer, root)
        {% if flag?(:DEBUG_RENDER) %}
          removed = original_size - layer.widgets.size
          if removed > 0
            puts "[WIDGET CLEANUP] Layer '#{layer.id}': removed #{removed} orphaned widgets (#{layer.widgets.size} remain)"
          end
        {% end %}
      end
    end

    # Check if this layer's owner widget is reachable from root
    # Returns true if layer is in the active widget tree
    def in_tree?(root : Widget) : Bool
      @owner_widget.try(&.widget_in_tree?(root)) || false
    end

    # Request a pass of the layer: something painted on it changed. Nothing is named - the pass diffs its record
    # against every widget, so it finds the change (and what it moved) itself. Stays within this layer - compositor
    # handles layer changes. A repaint of the whole layer is needs_clear (mark_needs_clear_and_render).
    def mark_needs_render : Nil
      {% if flag?(:DEBUG_RENDER) %}
        puts "[LAYER #{@id}] mark_needs_render called"
      {% end %}
      @marked = true
      @render_rev &+= 1 # move the pull aggregate so the version-keyed trigger wakes (see @render_rev)
      # NOTE: Do NOT propagate to parent layer - rendering is independent per layer
    end

    # A widget on this layer was laid out anew: a pass, and a pending resize move is dropped (the diff repaints what
    # moved). Layout is confined to a single layer - does NOT propagate to parent layer
    def mark_needs_layout : Nil
      {% if flag?(:DEBUG_RENDER) %}
        puts "[LAYER #{@id}] mark_needs_layout called"
      {% end %}
      @marked = true
      @resize_shift = nil  # a full re-layout supersedes any pending resize move
      @render_rev &+= 1 # move the pull aggregate so the version-keyed trigger wakes (see @render_rev).
      # Redundant for every CURRENT caller (each is preceded by a widget-level layout mark that moves
      # the aggregate via @layout_rev) — kept for completeness-by-construction, so a future bare
      # layer.mark_needs_layout can never silently no-render. NOT dead code.
      # NOTE: Do NOT propagate to parent layer - layout is isolated per layer
    end

    # Mark layer for render with buffer clear - the heaviest mark, and the only MARK that forces a repaint: its pass
    # repaints the WHOLE layer, since the record is not trusted (LayerRenderer#record_trusted?); mark_needs_render /
    # mark_needs_layout repaint what the diff finds - what draws differently, judged by value.
    def mark_needs_clear_and_render
      @marked = true
      @needs_clear = true
      @resize_shift = nil  # a full clear+render supersedes any pending resize move
      @clear_rev &+= 1 # make the clear visible to frame_aggregate_rev
    end

    # Request a content-layer resize move on the next pass (see ResizeShift): the explicit mark of a resize drag
    # frame. Like mark_needs_clear_and_render it makes the layer needs_render and moves the pull aggregate, but it
    # does NOT set needs_clear: the pass MOVES the buffer past the line instead of repainting it whole.
    def mark_needs_resize_shift(shift : ResizeShift)
      @resize_shift = shift
      @marked = true
      @clear_rev &+= 1 # a buffer-structural change the frame aggregate must see (mirror the clear rev)
    end

    # Check if layer needs rendering
    # A layer needs rendering if it's the first render OR is marked
    # ... or its buffer was painted on another background than its pulled one now (background_stale?): a mark nobody
    # sets, so it is asked here, first - for every gate (viewport_body_stale? asks this first too). A persistent
    # true ends at the layer's next pass, which clears it whole.
    def needs_render? : Bool
      background_stale? || first_render? || @marked
    end

    # Per-layer CONTENT version: scroll + clear + render (the layer-level-mark completeness token) + background (the
    # pulled background_color, as @background_rev) + the recursive widget-rev sum — every input to this layer's
    # rendered pixels EXCEPT its composite position.
    # The per-layer analogue of frame_aggregate_rev's contribution minus position_rev (which is why
    # frame_aggregate_rev reuses it). O(visible): @widgets holds only the collected/visible roots. Recurses
    # children (Layer.sum_widget_revs) so a change inside a composite cell — a Checkbox/Button nested in a
    # cell — still moves it.
    def content_rev : UInt64
      # Read outside any CacheNode (the trigger, the gate): background_color's theme read must capture nothing
      {% if flag?(:verify_bounds) %}
        assert(CacheNode.current.nil?, "content_rev of #{@id} read while a node is capturing")
      {% end %}
      note_background
      agg = @scroll_rev &+ @clear_rev &+ @render_rev &+ @background_rev
      @widgets.each { |w| agg = Layer.sum_widget_revs(w, agg) }
      agg
    end

    # Should a viewport_cache layer (it repaints damage) re-render its BODY this frame, or is a composite-only
    # reposition enough? Stale iff a push signal is set (needs_render?/needs_clear - a resize move or a reflow
    # signals here before its pass), the viewport SIZE changed (a within-buffer grow needs the pass's recenter or the
    # composite-fit invariant trips), the content the body was rendered from moved (body_rev), or the viewport no
    # longer fits the buffer at its origin - the recenter a scroll may need, which no mark announces (scroll_offset=
    # marks no damage layer); no buffer yet is stale too. A pure panel drag and a scroll inside the buffer trip NONE
    # of these → skip → the unconditional composite repositions it (it samples the live scroll_offset).
    def viewport_body_stale? : Bool
      return true if needs_render? || needs_clear || size_changed? || body_rev != @rendered_content_rev
      !(surface = @backend) || !viewport_fits_buffer?(surface.width, surface.height)
    end

    # The content version a viewport_cache layer's body is rendered from: content_rev without scroll_rev - its buffer
    # holds content space, which a scroll does not change (the stamp viewport_body_stale? compares, set by
    # clear_render_state)
    private def body_rev : UInt64
      content_rev &- @scroll_rev
    end

    # Mark layer as clean (rendering complete)
    def clear_render_state
      @marked = false
      @needs_clear = false
      @last_rendered_bounds = bounds # Track bounds for change detection
      # Stamp the content version we just rendered so a later position-only frame (a drag) can skip the
      # body via viewport_body_stale?. Called from every render_layer exit that rendered (render_damage), never
      # the early bails, never the app-level (widget) clear sweep — so it fires iff the body rendered.
      @rendered_content_rev = body_rev if @viewport_cache
      @rendered_scroll_rev = @scroll_rev # instrumentation (LayerRenderer::FrameCounters.frame_fitting_scroll_passes)
    end

    {% if flag?(:verify_bounds) %}
      # The relative bounds of every widget the last pass walked, by object id (LayerRenderer#laid_out_anew?)
      property walked_bounds : Hash(UInt64, Rect) = {} of UInt64 => Rect
    {% end %}

    {% if flag?(:cache_validation) %}
      # The viewport_sample_origin this layer's buffer was last validated at (LayerRenderer#validate_immediate_mode):
      # a damage layer whose body the gate skips is validated again when the composite samples it elsewhere
      property cv_sample_origin : {Int32, Int32}? = nil
    {% end %}

    # Instrumentation: scroll_rev at this layer's last body render, and the layer-mark token (read by specs)
    getter rendered_scroll_rev : UInt64 = 0
    getter render_rev : UInt64

    # Check if SIZE changed (not just position)
    def size_changed? : Bool
      last = @last_rendered_bounds
      return false if last.nil? # First render, not a "change"
      current = size
      last.width != current.width || last.height != current.height
    end

    # Check if current backend is large enough for current bounds
    def backend_fits_bounds? : Bool
      return false unless b = @backend
      b.width >= PixelSnap.cover(size.width) && b.height >= PixelSnap.cover(size.height)
    end

    # Check if this is the first render (never been rendered before)
    def first_render? : Bool
      @last_rendered_bounds.nil?
    end

    # Reset first_render flag (called when backend recreated)
    def reset_first_render
      @last_rendered_bounds = nil
    end

    # Reset layer for recovery after exception (graceful degradation)
    # Releases its surface (and with it its record); clears last_rendered_bounds and the one-shot requests a frame
    # that raised may have left (a resize move) - it describes a buffer that is gone.
    # Forces full re-render on next frame
    def reset_for_recovery
      self.backend = nil
      @resize_shift = nil
      @last_rendered_bounds = nil
      @marked = true
    end

    # Backend size calculation helpers for renderers
    # Returns desired backend size with over-allocation buffer (reduces reallocation during resize)
    def calculate_backend_size(content_width : Float64, content_height : Float64) : {Int32, Int32}
      buffer_factor = 0.2 # 20% over-allocation
      min_buffer = 50.0   # Minimum buffer in pixels

      width_buffer = [content_width * buffer_factor, min_buffer].max
      height_buffer = [content_height * buffer_factor, min_buffer].max

      # The margin never takes a backend past the texture span (the GPU refuses it): a layer within the span is
      # painted, so its backend must be creatable - a 14000 px layer gets 16384, not 16800
      backend_width = Math.min(content_width + width_buffer, MAX_TEXTURE_SPAN.to_f64).to_i
      backend_height = Math.min(content_height + height_buffer, MAX_TEXTURE_SPAN.to_f64).to_i

      {backend_width, backend_height}
    end

    # Calculate buffer size for viewport_cache layers including cache extent
    # Buffer = viewport + 2×cache_extent (margin on each side)
    def calculate_buffer_size_with_cache : {Int32, Int32}
      current = size
      width = (current.width + 2 * @cache_extent).ceil.to_i
      height = (current.height + 2 * @cache_extent).ceil.to_i
      {width, height}
    end

    # Check if backend needs recreation (size changed beyond buffer)
    def backend_needs_resize?(content_width : Float64, content_height : Float64) : Bool
      return true unless backend = @backend # No backend yet

      if @viewport_cache
        # Resize only when the viewport is dimensionally too BIG for the buffer — NOT when the 2×cache_extent
        # margin is merely sub-ideal (which reallocated + re-blit the whole buffer every grow-frame — the
        # ScrollView resize storm), and NOT when the viewport merely moved (a scroll — that is the recenter's
        # move, not a resize). A grow that still fits keeps the buffer; the recenter re-positions
        # buffer_origin (clamped so the viewport fits — see compute_buffer_origin) to avoid a shifted composite.
        size.width > backend.width || size.height > backend.height
      else
        content_width > backend.width || content_height > backend.height
      end
    end

    # Concise inspect for readable spec output (prevents dumping widget arrays)
    def inspect(io : IO)
      io << "Layer(id=#{@id.inspect}, z=#{@z_index}, bounds=#{bounds}, widgets=#{@widgets.size})"
    end
  end
end
