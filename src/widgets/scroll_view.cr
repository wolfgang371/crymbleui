require "../core/widget"
require "../core/types"
require "../core/fixed"
require "../core/layer"
require "../core/layer_owner"
require "../dsl/primitive_builder"

module CrymbleUI
  enum ScrollDirection
    Vertical
    Horizontal
    Both
  end

  # Interaction states for scrollbar dragging
  enum ScrollbarInteractionMode
    Idle
    DraggingThumb
  end

  class ScrollView < Widget
    include PrimitiveBuilder
    include LayerOwner

    # What it scrolls and how it sizes are what its measure reads: reactive, so a write re-lays it out
    reactive_property direction : ScrollDirection

    # Scroll state - all use reconcile macros for automatic copy_state_from
    reactive_property scroll_offset : Vec2 = Vec2.zero, reconcile: true

    # THE offset the view shows - a COMPOSITING input, read by no layout of the view (its content is laid out at the
    # origin; the content layer composites the offset): the standing reveal request served (#reveal), the written
    # offset otherwise - clamped, where it is read, to the range its laid-out content has now. So a range change (the
    # content shrank, the viewport grew) needs no write back, and a request is served against whatever the target's
    # layout is now. The written offset stands until the next write. A view with no laid-out content has no range of
    # its own: not laid out yet, or a grid's chrome view, whose grid holds the range (VirtualMatrix#clamped_scroll).
    def scroll_offset : Vec2
      written = previous_def
      return written unless (content = content_widget) && content.laid_out?
      written = in_range(written)
      (target = @reveal_target) && in_content?(target) ? reveal_offset(bounds_relative_to_content(target), written) : written
    end

    # The macro's public setter, redefined: a set offset is a scroll write like the user's (take_scroll) - it drops a
    # standing reveal request and shows at once, laying nothing out. Unclamped: the range a program writes against may
    # come with the next layout (a restored scroll, a VirtualMatrix's chrome view); the read clamps.
    def scroll_offset=(value : Vec2)
      take_scroll(value)
    end

    reconcile_property viewport_size : Size = Size.zero
    reconcile_property content_size : Size = Size.zero
    # What the bars were last drawn for (show_bars): the view's size, the content's extent, the direction
    @bars_drawn_for : {Size, Size, ScrollDirection}? = nil

    # Scrollbar interaction state (reconcile for drag state preservation)
    reconcile_property interaction_mode : ScrollbarInteractionMode = ScrollbarInteractionMode::Idle, setter: :private
    reconcile_property drag_start_offset : Vec2 = Vec2.zero, setter: :private  # Scroll offset when drag started
    reconcile_property drag_start_point : Vec2 = Vec2.zero, setter: :private   # Mouse position when drag started (absolute coords)
    reactive_property dragging_axis : Symbol? = nil, reconcile: true  # Which axis is being dragged (:vertical or :horizontal)

    # @internal_layer (the content layer) comes from LayerOwner. It and the layers below carry to a rebuild's successor
    # by their type (the own-layer rule, Widget#auto_copy_reconcile_properties).
    @scrollbar_layer : Layer?  # Separate layer for scrollbars (non-viewport_cache overlay)

    # Sticky header layers (non-viewport_cache, render at fixed positions)
    @sticky_row_layer : Layer?     # Horizontal header (scrolls X only, fixed Y)
    @sticky_col_layer : Layer?     # Vertical header (fixed X, scrolls Y only)
    @sticky_corner_layer : Layer?  # Corner (fixed X and Y)

    # The sticky bands' extents (the total pixel height of the sticky rows, the width of the sticky cols). Plain fields:
    # sticky_regions reads them on the composite path - each band layer's rect, several reads a frame, some inside a
    # computing node - where a tracked read would subscribe that node on every frame. A changed write asks for what
    # it moves (sticky_extent_written): which bands exist is this view's layout's, where each lies its composite's.
    getter sticky_row_height : Float64 = 0.0
    getter sticky_col_width : Float64 = 0.0

    def sticky_row_height=(value : Float64) : Nil
      was, @sticky_row_height = @sticky_row_height, value
      sticky_extent_written(was, value)
    end

    def sticky_col_width=(value : Float64) : Nil
      was, @sticky_col_width = @sticky_col_width, value
      sticky_extent_written(was, value)
    end

    # A band appears or goes (an extent from or to 0): this view's layout makes or drops it (setup_sticky_layers) - its
    # placement is told, one self re-layout at its last constraints (before its first layout nothing: that layout
    # reads them). Else the bands only lie elsewhere: each is marked for a pass at its new rect (sticky_regions).
    # An equal write asks for nothing.
    private def sticky_extent_written(was : Float64, value : Float64) : Nil
      return if value == was || !laid_out?
      if (was > 0) != (value > 0)
        placement_input_changed
      else
        each_band(&.mark_needs_render)
      end
    end

    # Sticky-layer background — live theme (nil = follow Theme.current.grid_content_background; explicit wins)
    @sticky_background_color : Color? = nil

    def sticky_background_color : Color
      @sticky_background_color || Theme.current.grid_content_background
    end

    def sticky_background_color=(value : Color?)
      @sticky_background_color = value
    end

    @visible_widgets : Set(Widget) = Set(Widget).new  # Track which widgets are in viewport
    @last_visibility_offset : Vec2 = Vec2.new(-1.0, -1.0)  # Last offset where visibility was updated (for dedup)

    # The standing reveal request (#reveal): the widget every layout keeps in view until a scroll write drops it. Not
    # reconciled - a rebuilt ScrollView starts without one.
    @reveal_target : Widget? = nil
    # The layout (its serial) whose offset, visibility and request the view last showed (pre_render_flush)
    @shown_layout : UInt64 = 0_u64

    # Optional size-to-content caps. When set, the ScrollView shrinks to its
    # content's intrinsic size along the scrolling axis (or both, for
    # Both-direction) up to these caps. When nil, the ScrollView fills the
    # parent's constraint (falling back to 200 px if the constraint is
    # infinite) — the legacy behaviour.
    reactive_property max_height : Float64?
    reactive_property max_width : Float64?

    def initialize(direction = ScrollDirection::Vertical, max_height : Float64? = nil, max_width : Float64? = nil, id : String? = nil)
      @direction = Source(ScrollDirection).new(direction)
      @max_height = Source(Float64?).new(max_height)
      @max_width = Source(Float64?).new(max_width)
      super(id: id)
    end

    # Local z of this view's own layers - the order they composite in (Layer.composite_order). What this
    # view contains composites right after the content layer, under the sticky bands and scrollbars.
    CONTENT_Z       = 1
    STICKY_ROW_Z    = 2 # horizontal headers (scroll X only)
    STICKY_COL_Z    = 3 # vertical headers (scroll Y only)
    STICKY_CORNER_Z = 4 # fixed corner
    SCROLLBAR_Z     = 5 # overlay scrollbars

    def layer : Layer?
      @internal_layer
    end

    # Pull-based layer background: the sticky layers clear to the LIVE sticky background so a
    # Theme.set recolors them without a rebuild. Content/scrollbar layers keep their cached color.
    def compute_background_for_layer(layer : Layer) : Color?
      case layer
      when @sticky_row_layer, @sticky_col_layer, @sticky_corner_layer
        sticky_background_color
      else
        nil
      end
    end

    # The four regions a sticky grid shows, relative to this view: the corner, the sticky row band, the sticky
    # column band, and the CONTENT region - the viewport minus both bands (the content layer itself spans the
    # whole viewport, under the bands). The one owner of the band geometry: the layers' rects
    # (compute_bounds_for_layer) and what a grid clips its cells' painted rects to (VirtualMatrix#painted_rect).
    #
    # A sticky extent BIGGER than the viewport is possible — the sizes come from the consumer's grid, and a
    # resize drag has no upper bound. Unclamped it laid the bands outside the widget, compositing over whatever
    # sits next to it, while the perpendicular subtraction went to zero and took the other header strip with it
    # (measured: a tall sticky row collapsed the sticky COLUMN layer to 0.0 height). Bounding it here, where the
    # value is read, covers every producer — content sizing, the drag, and any future one.
    def sticky_regions : NamedTuple(corner: Rect, row: Rect, col: Rect, content: Rect)
      ew = Math.max(0.0, effective_viewport_width)
      eh = Math.max(0.0, effective_viewport_height)
      sw = Math.min(sticky_col_width, ew)
      sh = Math.min(sticky_row_height, eh)
      {corner: Rect.new(0.0, 0.0, sw, sh),
       row: Rect.new(sw, 0.0, ew - sw, sh),
       col: Rect.new(0.0, sh, sw, eh - sh),
       content: Rect.new(sw, sh, ew - sw, eh - sh)}
    end

    # Pull-based layer bounds: dispatch by layer identity (content space: the layer derives where it is
    # composited, Layer#bounds). The sticky layers are the regions of sticky_regions.
    def compute_bounds_for_layer(layer : Layer) : Rect
      abs = absolute_bounds
      region = case layer
               when @internal_layer
                 Rect.new(0.0, 0.0, Math.max(0.0, effective_viewport_width), Math.max(0.0, effective_viewport_height))
               when @scrollbar_layer
                 Rect.new(0.0, 0.0, Math.max(0.0, @viewport_size.width), Math.max(0.0, @viewport_size.height))
               when @sticky_row_layer    then sticky_regions[:row]
               when @sticky_col_layer    then sticky_regions[:col]
               when @sticky_corner_layer then sticky_regions[:corner]
               else                           return abs
               end
      Rect.new(abs.x + region.x, abs.y + region.y, region.width, region.height)
    end

    # Content layer (viewport_cache for efficient scrolling)
    def content_layer : Layer?
      @internal_layer
    end

    # Scrollbar layer (non-viewport_cache overlay)
    def scrollbar_layer : Layer?
      @scrollbar_layer
    end

    # Sticky row layer (horizontal header - scrolls X only)
    def sticky_row_layer : Layer?
      @sticky_row_layer
    end

    # Sticky col layer (vertical header - scrolls Y only)
    def sticky_col_layer : Layer?
      @sticky_col_layer
    end

    # Sticky corner layer (fixed position)
    def sticky_corner_layer : Layer?
      @sticky_corner_layer
    end

    # Auxiliary layers this ScrollView owns beyond its primary content layer
    # (@internal_layer, returned by #layer): the scrollbar overlay + 3 sticky
    # headers. Published for Layer.composite_order (the each_owned_layer
    # protocol) so none is ever missed by the render pass.
    def each_owned_layer(& : Layer ->)
      @scrollbar_layer.try { |l| yield l }
      each_band { |l| yield l }
    end

    # The sticky bands this view has - the row band, the column band, the corner (sticky_regions places each)
    def each_band(& : Layer ->)
      @sticky_row_layer.try { |l| yield l }
      @sticky_col_layer.try { |l| yield l }
      @sticky_corner_layer.try { |l| yield l }
    end

    # Mark all layers as needing full render
    # Called by WindowPanel.bring_to_front() to fix blank content on click
    def mark_layers_need_render
      @internal_layer.try(&.mark_needs_layout)
      each_owned_layer(&.mark_needs_layout)
    end

    def on_ancestor_raised
      mark_layers_need_render
    end

    # Count of widgets currently visible in viewport
    def visible_widget_count : Int32
      @visible_widgets.size
    end

    # The arrows move along the axes it scrolls (Widget#arrow_axes): a vertical view keeps left and right out
    def arrow_axes : ScrollDirection?
      direction
    end

    # The content IS this scroll view's one child (derived: nothing to keep in step). add_child of a widget makes it
    # the content when the scroll view has none; set_content replaces whatever it had.
    def content_widget : Widget?
      @children.first?
    end

    # `widget` becomes the content: taken in first (adopt's refusals - a cycle, a dead widget - before anything
    # changes; its own child stays where it is), then every other child leaves (retired: a replaced content is gone).
    def set_content(widget : Widget)
      live = live_moves? && in_live_tree?
      was_live = live_moves? && !live && widget.in_live_tree?
      adopt(widget, at: 0) unless widget.parent.same?(self) && @children.includes?(widget)
      @children.reject(&.same?(widget)).each { |other| remove_child(other) }
      after_adopt(widget, live, was_live)
    end

    # This widget's own inputs that cannot enter the layout grid (Float64::MAX as a bound, NaN): perform_layout
    # faults (the unpaintable channel) and measure answers zero. The max_width/max_height caps are inputs too.
    private def sv_fault(constraints : BoxConstraints) : String?
      constraints.input_fault({"max_width cap", max_width || 0.0}, {"max_height cap", max_height || 0.0})
    end

    def perform_measure(constraints : BoxConstraints) : Size
      return Size.zero if sv_fault(constraints) # perform_layout faults; measure agrees
      # Legacy default: fill available space; fall back to 200 px when unbounded.
      width = constraints.max_width.finite? ? constraints.max_width : 200.0
      height = constraints.max_height.finite? ? constraints.max_height : 200.0

      # Opt-in size-to-content: when max_height / max_width is set, we first
      # measure the content at the scrolling axis with infinity, then shrink
      # the viewport to min(content_extent, cap). The non-scrolling axis
      # (and the scrolling axis when no content is attached) keeps the
      # legacy fill-the-constraint behaviour.
      if (mh = max_height) && direction != ScrollDirection::Horizontal
        content_h = 0.0
        if content = content_widget
          content_w_cap = Math.min(width, max_width || Float64::INFINITY)
          # the capped width less the scrollbar, on the grid (the arithmetic of perform_layout's content width)
          cwc = (Fixed.extent(content_w_cap) - SCROLLBAR_WIDTH_FX).to_f64
          measured = content.measure(BoxConstraints.new(
            min_width: cwc, max_width: cwc,
            min_height: 0.0, max_height: Float64::INFINITY
          ))
          content_h = measured.height
        end
        height = Math.min(Math.min(height, mh), content_h)
      end
      if (mw = max_width) && direction != ScrollDirection::Vertical
        content_w = 0.0
        if content = content_widget
          content_h_cap = Math.min(height, max_height || Float64::INFINITY)
          chc = (Fixed.extent(content_h_cap) - SCROLLBAR_WIDTH_FX).to_f64 # likewise, the capped height
          measured = content.measure(BoxConstraints.new(
            min_width: 0.0, max_width: Float64::INFINITY,
            min_height: chc, max_height: chc
          ))
          content_w = measured.width
        end
        width = Math.min(Math.min(width, mw), content_w)
      end

      Size.new(width, height)
    end

    # A ScrollView scrolls its content, so it imposes NO intrinsic height floor — it can shrink to
    # any viewport and scroll the rest. (Without this it falls through to the greedy measure default
    # and forces its container taller than it needs to be.)
    def perform_min_intrinsic_height(width : Float64) : Float64
      0.0
    end

    # A ScrollView scrolls horizontally too, so it imposes NO intrinsic WIDTH floor either — the width
    # dual. This is the OPT-IN escape valve: embed shrinkable content in a ScrollView and the panel can
    # shrink past it (the floor is 0); otherwise the content's own min floors the panel.
    #
    # `keep_content_width` opts OUT of the valve on the width axis, for the case the valve does not
    # serve: a vertically-scrolling column of controls. There the escape valve lets the container
    # shrink past the content, and since a Vertical ScrollView cannot scroll sideways the content
    # has nowhere to go — it is squeezed instead, down to unreadable stubs. With this set, the
    # content's own minimum floors the container again, exactly as it would without a ScrollView
    # in the chain. Deliberately opt-in: the default stays the documented valve.
    reactive_property keep_content_width : Bool = false

    def perform_min_intrinsic_width(height : Float64) : Float64
      return 0.0 unless keep_content_width
      # The content's own floor, WITHOUT the scrollbar's width added on. Adding it made the floor
      # unsatisfiable: the container grows to honour the min, its own chrome eats the difference,
      # and the content area lands exactly SCROLLBAR_WIDTH short of the floor it just caused —
      # a violation that never resolves (verify_bounds: "Content width 1084.0 < min 1100.0").
      content_widget.try(&.min_intrinsic_width(height)) || 0.0
    end

    def perform_layout(constraints : BoxConstraints, position : Vec2)
      if reason = sv_fault(constraints) # the unpaintable channel, not a raise
        fault_layout!(position, reason)
        return
      end
      # Viewport size matches what we reported in measure()
      measured = measure(constraints)
      # On the layout grid at assignment (Widget#layout would snap @bounds anyway), so the overflow decision
      # and compute_bounds_for_layer read the values the bounds hold
      @viewport_size = Size.new(Fixed.snap_f(measured.width), Fixed.snap_f(measured.height))
      @bounds = Rect.new(position, @viewport_size)

      # Measure content first to determine if scrollbars are needed
      if content = content_widget
        # Direction-aware constraints: constrain the non-scrolling axis (TIGHT)
        # For vertical scroll: width TIGHT (items fill width), height infinite
        # For horizontal scroll: height TIGHT (items fill height), width infinite
        content_constraints = case direction
        when ScrollDirection::Vertical
          # Reserve space for scrollbar, make width TIGHT so VStack fills it
          content_width = (Fixed.extent(@viewport_size.width) - SCROLLBAR_WIDTH_FX).to_f64
          BoxConstraints.new(
            min_width: content_width, max_width: content_width,  # TIGHT
            min_height: 0.0, max_height: Float64::INFINITY
          )
        when ScrollDirection::Horizontal
          # Reserve space for scrollbar, make height TIGHT so content fills it
          content_height = (Fixed.extent(@viewport_size.height) - SCROLLBAR_WIDTH_FX).to_f64
          BoxConstraints.new(
            min_width: 0.0, max_width: Float64::INFINITY,
            min_height: content_height, max_height: content_height  # TIGHT
          )
        else  # Both directions - both infinite
          BoxConstraints.loose(Size.new(Float64::INFINITY, Float64::INFINITY))
        end
        old_content_size = @content_size
        @content_size = content.measure(content_constraints)

      end

      # NOTE: Must be OUTSIDE the content_widget block — VirtualMatrix's internal
      # ScrollView has no content_widget (it manages cells directly via layers).
      show_bars

      # This view's layers, made on its first layout. Each one's rect is pulled (compute_bounds_for_layer: the content
      # layer spans the viewport less the scrollbars, which composite on their own layer above everything), so the
      # rect a layer is made with is never read.
      layer = @internal_layer ||= Layer.new("scrollview_#{id}", Rect.zero, z_index: CONTENT_Z, owner_widget: self)
      layer.viewport_cache = true  # Enable viewport_cache buffer for efficient scrolling
      layer.cache_extent = 100.0  # Pre-render 100px margin around viewport for smooth scrolling

      # Sticky layers render headers at fixed positions relative to scroll
      setup_sticky_layers

      # Separate scrollbar layer (non-viewport_cache overlay): it sits above content and doesn't scroll with it
      bars = @scrollbar_layer ||= Layer.new("scrollbar_#{id}", Rect.zero, z_index: SCROLLBAR_Z, owner_widget: self)
      bars.viewport_cache = false  # Scrollbars are fixed, not viewport_cache
      bars.cache_extent = 0.0  # No extra buffer space for scrollbar layer

      # Register self to scrollbar layer for scrollbar chrome rendering
      # MOVED OUTSIDE if block - scrollbars should work even without content_widget
      # (Widget-with-Chrome Pattern - LAYER_RENDERING_ARCHITECTURE.md lines 1416-1424)
      bars.widgets.clear
      bars.widgets << self

      # Layout content child (if present)
      if content = content_widget
        # VIEWPORT_CACHE: Layout content at (0,0) in content-local coordinates
        # Scroll offset is handled by the layer, NOT by widget positions
        # This enables O(1) scrolling without re-layout
        content_position = Vec2.new(0.0, 0.0)
        content.layout(
          BoxConstraints.tight(@content_size),
          content_position
        )

        # Register content to layer for rendering
        layer.widgets.clear
        layer.widgets << content
      end
    end

    # What a layout moved - the range, the revealed target, the content's geometry - shows once a frame, before this
    # view's first layer is rendered (or before a scroll write, which shows at once from there: take_scroll): the
    # content layer composites the offset read now, and the visibility is found again at it. A view laid out again
    # since it last showed, only.
    def pre_render_flush : Bool
      show_layout
      false
    end

    private def show_layout : Nil
      return if @shown_layout == @layout_serial
      @shown_layout = @layout_serial
      serve_reveal
      offset = scroll_offset
      @internal_layer.try &.scroll_offset = offset
      content_widget.try { |content| update_visibility_tracking(content, offset) }
    end

    # Create/update sticky layers for header rendering
    # Sticky layers enable fixed header rows/columns that don't scroll with content
    #
    # Layer layout:
    #   +------------+---------------------------+
    #   |  corner    |    sticky_row (top)       |  <- fixed Y, scrolls X
    #   | (fixed)    |                           |
    #   +------------+---------------------------+
    #   | sticky_col |                           |
    #   | (left)     |      content              |  <- scrolls both X and Y
    #   | scrolls Y  |                           |
    #   +------------+---------------------------+
    #
    # A band exists while its extent does: dimensions, not counts, so rulers show even with 0 sticky data rows/cols.
    # The row band scrolls X only, the column band Y only, and the corner is fixed (the bands' widgets hold the scroll
    # in their bounds; sticky_regions is where each lies).
    private def setup_sticky_layers : Nil
      rows = sticky_row_height > 0
      cols = sticky_col_width > 0
      @sticky_row_layer = band(@sticky_row_layer, rows, "sticky_row", STICKY_ROW_Z)
      @sticky_col_layer = band(@sticky_col_layer, cols, "sticky_col", STICKY_COL_Z)
      @sticky_corner_layer = band(@sticky_corner_layer, rows && cols, "sticky_corner", STICKY_CORNER_Z)
    end

    # One band: made on first use (its rect pulled, as the content layer's), or dropped when it is no longer `wanted`.
    # NOT viewport_cache, and no scroll_offset: its widgets hold the scroll in their bounds (a grid's sticky pass places
    # them), and a scroll SLIDES the band's pixels (LayerRenderer#render_damage).
    private def band(layer : Layer?, wanted : Bool, name : String, z : Int32) : Layer?
      return drop_band(layer) unless wanted
      layer ||= Layer.new("#{name}_#{id}", Rect.zero, z_index: z, background_color: sticky_background_color,
        owner_widget: self)
      layer.viewport_cache = false
      layer
    end

    # A band this view no longer has (its stickiness went off) is let go of: its surface released, its widgets
    # dropped (not released - the grid owns its rulers and cells, alive), out of the registry. Left registered it
    # would stay an active layer of this live view, one more per toggle, carried across every rebuild.
    private def drop_band(band : Layer?) : Nil
      return unless band
      band.backend = nil
      band.widgets.clear
      band.unregister
    end

    # Constants for scrollbar rendering
    SCROLLBAR_WIDTH = 16.0
    SCROLLBAR_WIDTH_FX = Fixed.from(SCROLLBAR_WIDTH) # on the layout grid
    ARROW_SIZE = 16.0
    THUMB_MIN_SIZE = 30.0

    # Scrollbars are resolved JOINTLY: each scrollbar steals SCROLLBAR_WIDTH from the OTHER axis, so a
    # borderline overflow on one axis can be *created* by the other axis's scrollbar. Fixed-point it
    # (mirrors VirtualMatrix#effective_content_size, which was already joint): seed both from the raw
    # viewport, then if vertical is needed recheck horizontal against width-SB, and if horizontal then
    # becomes needed recheck vertical against height-SB (2 rechecks converge). The old non-joint checks
    # disagreed with the matrix's joint reservation at the boundary band -> the bottom partial row
    # landed in a 16px limbo strip the two layers disagreed about.
    # The decision is on the layout grid: content and viewport each enter it once, so two floats that differ
    # only by noise (the same sum, added up twice) are equal and an exact fit is not an overflow. A value past
    # the grid's range SATURATES (`Fixed.saturated`): content beyond MAX_PAINT_COORD still overflows.
    private def resolve_scrollbars : Tuple(Bool, Bool) # {vertical, horizontal}
      ch = Fixed.saturated(@content_size.height)
      cw = Fixed.saturated(@content_size.width)
      vh = Fixed.saturated(@viewport_size.height)
      vw = Fixed.saturated(@viewport_size.width)
      sb = SCROLLBAR_WIDTH_FX
      v = ch > vh
      h = cw > vw
      h = cw > vw - sb if v && !h
      v = ch > vh - sb if h && !v
      {v, h}
    end

    def needs_vertical_scrollbar? : Bool
      resolve_scrollbars[0]
    end

    def needs_horizontal_scrollbar? : Bool
      resolve_scrollbars[1]
    end

    # Effective viewport dimensions (excluding scrollbar space when scrollbars are visible): along an axis, less the
    # other bar's strip while that one shows
    private def effective_viewport_fx(vertical : Bool, other_bar : Bool) : Fixed
      extent = Fixed.extent(vertical ? @viewport_size.height : @viewport_size.width)
      other_bar ? extent - SCROLLBAR_WIDTH_FX : extent
    end

    private def effective_viewport_width_fx : Fixed
      effective_viewport_fx(false, needs_vertical_scrollbar?)
    end

    private def effective_viewport_height_fx : Fixed
      effective_viewport_fx(true, needs_horizontal_scrollbar?)
    end

    private def effective_viewport_width : Float64
      effective_viewport_width_fx.to_f64
    end

    private def effective_viewport_height : Float64
      effective_viewport_height_fx.to_f64
    end

    # Maximum scroll offsets (content size minus effective viewport), exact and never negative
    private def max_scroll_x : Float64
      max_scroll(@content_size.width, effective_viewport_width_fx)
    end

    private def max_scroll_y : Float64
      max_scroll(@content_size.height, effective_viewport_height_fx)
    end

    # On the grid; content past its range (a VirtualMatrix beyond MAX_PAINT_COORD) keeps the float difference,
    # so the end stays reachable; NaN content scrolls nothing
    private def max_scroll(content : Float64, viewport : Fixed) : Float64
      return 0.0 if content.nan?
      return {content - viewport.to_f64, 0.0}.max unless Fixed.convertible?(content)
      (Fixed.from(content) - viewport).max(Fixed::ZERO).to_f64
    end

    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      primitives { each_bar { |bar| draw_bar(bar) } }
    end

    # A bar: its track, its thumb (held inside the track) and at each end of the track an arrow pointing out of it
    private def draw_bar(bar : Bar) : Nil
      theme = Theme.current
      thumb = bar.thumb_start { scroll_offset }.clamp(0.0, bar.length - bar.thumb_length)
      fill_rect(bar.rect(0.0, bar.length), theme.scrollbar_track)
      fill_rect(bar.rect(thumb, bar.thumb_length), theme.scrollbar_thumb)
      margin = 4.0 # of an arrow in its ARROW_SIZE square
      cross = bar.edge - SCROLLBAR_WIDTH
      low, mid, high = cross + margin, cross + SCROLLBAR_WIDTH / 2.0, cross + SCROLLBAR_WIDTH - margin
      fill_triangle(bar.point(margin, mid), bar.point(ARROW_SIZE - margin, low), bar.point(ARROW_SIZE - margin, high),
        theme.scrollbar_arrow)
      base = bar.length - ARROW_SIZE + margin
      fill_triangle(bar.point(bar.length - margin, mid), bar.point(base, low), bar.point(base, high), theme.scrollbar_arrow)
    end

    # No manual copy_state_from needed - all state uses reconcile macros:
    # - scroll_offset: reactive_property (reconcile: true) — Source-backed; read by no layout (a compositing input)
    # - viewport_size, content_size: reconcile_property (auto-reconcile, no invalidation)
    # - interaction_mode, drag_start_*, dragging_axis: auto-reconcile, no invalidation
    # - @reveal_target: NOT carried - a request belongs to the instance its requester holds (the dropdown keeps its
    #   popup, and so its ScrollView, across a rebuild)
    # - @internal_layer, @scrollbar_layer, @sticky_*_layer: carried by their type (the own-layer rule)

    # Mouse wheel scrolling
    SCROLL_WHEEL_SPEED = 20.0  # Pixels per wheel notch

    # The wheel, in the input frame. Returns what this view did NOT take, in that same frame, for
    # App#handle_mouse_wheel to hand on to the next scroller: an axis it moved on is taken whole (a partial
    # move still takes it - the rest is dropped, as in a browser), an axis it cannot move on goes on - no
    # overflow there, or already at its end. Shift swaps the axes it READS; the leftover goes back unswapped,
    # so the next handler swaps it once. No latching: each event is judged on its own.
    def on_mouse_wheel(delta : Vec2, point : Vec2, shift : Bool = false) : Vec2
      # Only handle scroll if point is within our bounds - and a grid's chrome view takes nothing: the wheel
      # over the grid's scrollbar does what it does over the grid (one scroll, the grid's clamp)
      return delta unless absolute_bounds.contains_point(point) && !hands_wheel_on?

      read = shift ? Vec2.new(delta.y, delta.x) : delta # Shift key swaps horizontal and vertical axes
      before = scroll_offset

      # Each direction only responds to its matching axis; the other passes on
      step = case direction
             when ScrollDirection::Vertical   then Vec2.new(0.0, read.y)
             when ScrollDirection::Horizontal then Vec2.new(read.x, 0.0)
             else                                  read
             end
      return delta if step == Vec2.zero # only an axis this view does not scroll: no scroll of this view, all goes on
      # The user's scroll, also when it moves nothing (at an end): a standing reveal is dropped either way
      take_scroll(in_range(Vec2.new(before.x - step.x * SCROLL_WHEEL_SPEED, before.y - step.y * SCROLL_WHEEL_SPEED)))
      after = scroll_offset
      return delta if after == before # stuck both ways: nothing to repaint, all of it goes on

      left = Vec2.new(after.x == before.x ? read.x : 0.0, after.y == before.y ? read.y : 0.0)
      shift ? Vec2.new(left.y, left.x) : left
    end

    # Set by a VirtualMatrix on its chrome view (sticky bands, scrollbars): the grid owns the scroll.
    property? hands_wheel_on : Bool = false

    # The bars are drawn from the view's box, the content's extent against it and the direction (which bars show,
    # their tracks and thumbs' size), all the layout's to apply - so a layout that changes what they are drawn from
    # repaints them, and one that changes nothing does not (a scroll moves the thumbs: show_scroll repaints them).
    # Either extent can change through a plain setter before the layout (a grid sets the extents its chrome view lays
    # out by), so this compares with what they were drawn for. (Not carried on a rebuild: the bars' layer passes for
    # its new widget anyway - measured, its damage paints nothing.)
    # The chrome GEOMETRY is perform_layout's, so the bar layer is laid out again, not only repainted.
    private def show_bars : Nil
      bars = {@bounds.size, @content_size, direction}
      return if bars == @bars_drawn_for
      @bars_drawn_for = bars
      @state = WidgetState::NeedsRender if @state == WidgetState::Clean
      invalidate_primitive_cache
      @scrollbar_layer.try(&.mark_needs_layout)
    end

    # THE writer of the scroll (instrument_tripwires (l)) - the user's gestures, the setter, scroll_to_visible, a
    # dropped request: each replaces a standing reveal request, and what shows moves at once (show_scroll), no layout -
    # no layout reads the offset. A gesture writes in range (in_range: it steps from what shows).
    private def take_scroll(offset : Vec2) : Nil
      show_layout
      shown = scroll_offset
      @reveal_target = nil
      @scroll_offset.set(offset)
      register_scroll_owner
      show_scroll(shown) unless scroll_offset == shown
    end

    # `offset` within the range the view has now (the content's extent past the viewport)
    private def in_range(offset : Vec2) : Vec2
      Vec2.new(offset.x.clamp(0.0, max_scroll_x), offset.y.clamp(0.0, max_scroll_y))
    end

    # A grid's chrome view (hands_wheel_on?): the grid owns the scroll and serves it (its cells, its composite) once a
    # frame - also when none of its layers paints this frame (covered, hidden), before the next input: App#finish_frame
    private def register_scroll_owner : Nil
      return unless hands_wheel_on? && (owner = @parent)
      Widget.app?.try &.register_input_flush(owner)
    end

    # A scroll shows without a layout: the content layer composites another part of its buffer, the visibility follows,
    # and the scrollbar repaints. `shown` is the offset read before the write: an offset that moved moves what lies under
    # the pointer when the view has a content - its hit test and paint shift read the offset (a grid's chrome view has
    # none: its grid's painted scroll is what its cells are found by) - and the frame derives the hover again
    # (Widget.scroll_version, App#follow_pointer_hover).
    private def show_scroll(shown : Vec2)
      Widget.scroll_version &+= 1 if content_widget && scroll_offset != shown
      if layer = @internal_layer
        layer.scroll_offset = scroll_offset
      end
      update_visibility_on_scroll
      mark_scrollbar_needs_render
    end

    # A ScrollView paints only its scrollbar chrome, on its scrollbar layer: its RENDER enqueue goes there - never to
    # its content layer (#layer, which Widget's walk would name) nor, as a grid CELL, to the band or content layer it
    # stands on (its render_layer): a scrollbar repaint is no content change, and neither layer paints it (a widget
    # that owns a layer is painted on its own - LayerRenderer#stands_on_foreign_layer?). A layout still marks the content layer, as any layer owner's does.
    # Before the first layout there is no scrollbar layer, and nothing to mark: the first render of each layer is whole.
    private def propagate_to_layer
      return super if @state == WidgetState::NeedsLayout
      @scrollbar_layer.try(&.mark_needs_render)
    end

    # Mark self for re-render on scrollbar layer (for scrollbar primitives)
    # ScrollView is registered in @scrollbar_layer.widgets, so mark that layer dirty
    private def mark_scrollbar_needs_render
      @state = WidgetState::NeedsRender if @state == WidgetState::Clean
      @primitives_node.try(&.touch) # invalidate the pull node directly (was bridged
      # only by the get_primitives needs_render? combinator). Makes this the last widget-level @state
      # writer to become node-touching, so that combinator is now redundant.
      if scrollbar_layer = @scrollbar_layer
        scrollbar_layer.mark_needs_render
      end
    end

    # === SCROLL TO VISIBLE ===

    # Where `widget` is DRAWN in this view's content: its bounds walked up to the content widget, each level's position
    # added and its paint shift taken off (an inner scroll view between them shows it scrolled - Widget#paint_shift_for,
    # as viewport_bounds reads it), so an outer view reveals it where the inner one put it. The content itself is at
    # the content's origin. `widget` is in the content (in_content?).
    private def bounds_relative_to_content(widget : Widget) : Rect
      x = y = 0.0
      node = widget
      until node.same?(content_widget)
        parent = node.parent.not_nil!
        shift = parent.paint_shift_for(node)
        x += node.bounds.x - shift.x
        y += node.bounds.y - shift.y
        node = parent
      end
      Rect.new(x, y, widget.bounds.width, widget.bounds.height)
    end

    # Scroll to make `area` of a widget in the content (its own coordinates: all of it, its caret) visible in the
    # viewport, once (reveal_offset's rule) - Widget#scroll_into_view: Tab's focus, a keystroke's keyboard point. A
    # newer reveal from an event: a standing request is replaced (dropped), whether or not this one moved. A widget
    # not in the content (the view's own chrome) moves nothing.
    def scroll_to_visible(widget : Widget, area : Rect = Rect.new(Vec2.zero, widget.bounds.size)) : Nil
      scroll_to_visible(widget) { area }
    end

    # scroll_to_visible with the area the block gives (lying in `widget`), asked only while this view does not show all
    # of `widget` - one that does shows any part of it. A view that shows the area keeps its offset (cancel_reveal:
    # the standing request dropped all the same; nothing to do while none stands), as does a nil area (nowhere).
    def scroll_to_visible(widget : Widget, & : -> Rect?) : Nil
      return unless in_content?(widget)
      offset = scroll_offset
      at = bounds_relative_to_content(widget)
      return cancel_reveal if in_viewport?(at, offset)
      return cancel_reveal unless area = yield
      target = Rect.new(at.x + area.x, at.y + area.y, area.width, area.height)
      in_viewport?(target, offset) ? cancel_reveal : take_scroll(reveal_offset(target, offset))
    end

    # === REVEAL REQUEST ===

    # Keep `widget` (inside the content) in view: a REQUEST that stands until a scroll write drops it (the user's
    # wheel, thumb, arrow or track click; the setter; scroll_to_visible) or a newer request replaces it. While it
    # stands, the offset read is the request's (#scroll_offset) against the target's layout of now - serving a
    # satisfied request changes nothing, so a laid-out tree stays a fixed point. A laid-out view shows it at once;
    # otherwise its next frame does (pre_render_flush). A target that leaves the content is shown no longer.
    def reveal(widget : Widget) : Nil
      shown = scroll_offset
      @reveal_target = widget
      return if needs_layout?
      serve_reveal
      show_scroll(shown)
    end

    # Drop the standing reveal request, scrolling nothing (a requester with nothing to show; the thumb press): what
    # shows is written
    def cancel_reveal : Nil
      take_scroll(scroll_offset) if @reveal_target
    end

    # The standing request's offset written, so the view stays where it shows when the request lets go of a target
    # that left the content (its rows rebuilt, the content replaced). The request stands: it is no scroll write.
    private def serve_reveal : Nil
      return unless target = @reveal_target
      if in_content?(target)
        @scroll_offset.set(scroll_offset)
      else
        @reveal_target = nil
      end
    end

    # Whether `widget` is the content or inside it
    private def in_content?(widget : Widget) : Bool
      content_widget.try { |content| widget.widget_in_tree?(content) } || false
    end

    # Where the scroll must be for `target` (content space) to show: inside the viewport, no change; bigger than the
    # viewport, its start aligned (always - also when it covers the viewport, unlike CSS scrollIntoView 'nearest');
    # starting before the viewport, its start; ending past it, its end; then clamped - from the offset `from`.
    # Idempotent: from the offset it returns, it returns that offset again.
    private def reveal_offset(target : Rect, from : Vec2) : Vec2
      x, y = from.x, from.y
      y = reveal_axis(y, target.y, target.height, effective_viewport_height) unless direction.horizontal?
      x = reveal_axis(x, target.x, target.width, effective_viewport_width) unless direction.vertical?
      in_range(Vec2.new(x, y))
    end

    private def reveal_axis(offset : Float64, start : Float64, extent : Float64, viewport : Float64) : Float64
      if in_viewport_axis?(offset, start, extent, viewport)
        offset
      elsif extent > viewport || start < offset
        start
      else
        start + extent - viewport
      end
    end

    # Whether all of `target` (in the content) is in the viewport at `offset`, on every axis this view scrolls - what
    # reveal_offset leaves where it is
    private def in_viewport?(target : Rect, offset : Vec2) : Bool
      (direction.horizontal? || in_viewport_axis?(offset.y, target.y, target.height, effective_viewport_height)) &&
        (direction.vertical? || in_viewport_axis?(offset.x, target.x, target.width, effective_viewport_width))
    end

    private def in_viewport_axis?(offset : Float64, start : Float64, extent : Float64, viewport : Float64) : Bool
      !(extent > viewport || start < offset || start + extent > offset + viewport)
    end

    # === SCROLLBAR INTERACTION ===

    # Override hit_test to intercept clicks on scrollbar areas
    # Without this, clicks on scrollbars would go to content behind them
    # Also adjusts for scroll offset in viewport_cache mode
    # Only the CONTENT rides the scroll; the scrollbars are painted where they are laid out.
    def paint_shift_for(child : Widget) : Vec2
      child.same?(content_widget) ? scroll_offset : Vec2.zero
    end

    # The content shows within the viewport; the view's own chrome is not clipped by it
    def clip_for(child : Widget) : Rect?
      child.same?(content_widget) ? @internal_layer.try(&.bounds) : nil
    end

    # The view of a grid that owns its scroll (hands_wheel_on?: a VirtualMatrix's chrome) holds the grid's cells and
    # rulers on its sticky bands: the grid pairs them (VirtualMatrix#damage_key) and says what scroll they are painted
    # at (VirtualMatrix#painted_scroll_for). Any other view's bands pair by index, at no scroll; and the view itself,
    # the one widget of its scrollbar layer, is no grid cell - it pairs by index on every view.
    def damage_key(child : Widget, index : Int32) : UInt64
      (grid = scroll_owner) && !child.same?(self) ? grid.damage_key(child, index) : super
    end

    # A VirtualMatrix's chrome view holds no widget on its content layer (the matrix's cells stand on the matrix's
    # own): its passes only recenter an empty buffer - asserted under -Dverify_bounds, once per pass.
    def painted_scroll_for(layer : Layer) : {Int32, Int32}
      {% if flag?(:verify_bounds) %}
        assert(!(hands_wheel_on? && layer.same?(@internal_layer)) || layer.widgets.empty?,
          "a VirtualMatrix's chrome ScrollView #{path_id} holds #{layer.widgets.size} widget(s) on its content layer #{layer.id}")
      {% end %}
      (grid = scroll_owner) ? grid.painted_scroll_for(layer) : super
    end

    # The grid that owns this view's scroll: a hands_wheel_on? view is a grid's chrome, and its PARENT is that grid
    # (VirtualMatrix#setup_scroll_view makes it its child) - the one assumption the delegation above rests on
    private def scroll_owner : Widget?
      parent if hands_wheel_on?
    end

    def hit_test(point : Vec2) : Widget?
      abs = absolute_bounds
      return nil unless abs.contains_point(point)

      # Check scrollbar areas FIRST - return self to handle these
      local_point = Vec2.new(point.x - abs.x, point.y - abs.y)
      each_bar { |bar| return self if bar.hit(local_point) }

      # The content answers for its own subtree, at the point in content space (the scroll undone): a hit test asks
      # its own children only, so a content's own hit_test (a grid takes every press, a Fitted's letterbox) holds
      # here as anywhere. A child never shows outside its parent (Widget#clip_in), so nothing outside the content
      # is drawn to be hit.
      content_point = Vec2.new(point.x + scroll_offset.x, point.y + scroll_offset.y)
      content_widget.try &.hit_test(content_point).try { |hit| return hit }
      self # in the viewport, on no content
    end

    # Public method to check if an absolute point is in the scrollbar area.
    # Used by parent widgets (e.g., VirtualMatrix) to delegate scrollbar hits.
    def point_in_scrollbar_area?(point : Vec2) : Bool
      abs = absolute_bounds
      return false unless abs.contains_point(point)

      local_point = Vec2.new(point.x - abs.x, point.y - abs.y)
      each_bar { |bar| return true if bar.hit(local_point) }
      false
    end

    # Mouse down handler for scrollbar interactions
    def on_mouse_down(point : Vec2, button : MouseButton = MouseButton::Left)
      super(point, button)  # Call parent for panel z-ordering
      return unless button.left? # the scrollbars are the Left button's

      # Convert absolute click coordinates to widget-local coordinates
      # Must use absolute_bounds (not @bounds) because @bounds.x/y are relative to parent
      abs = absolute_bounds
      local_point = Vec2.new(point.x - abs.x, point.y - abs.y)
      each_bar do |bar|
        next unless at = bar.hit(local_point)
        press(bar, at, point)
        return
      end
    end

    # Mouse move handler for scrollbar dragging: the thumb follows the pointer along the dragged axis - the view's own,
    # or a Both view's pressed one; the pointer's motion across it moves nothing (no jitter on the other axis)
    def on_mouse_move(point : Vec2)
      return unless @interaction_mode == ScrollbarInteractionMode::DraggingThumb
      bar = scrollbar(direction.both? ? dragging_axis == :vertical : direction.vertical?)
      travel = bar.available - bar.thumb_length # what the thumb moves over, the whole range
      return unless bar.available > bar.thumb_length && bar.range > 0
      # Point and @drag_start_point are both in absolute coordinates
      moved = bar.along(point) - bar.along(@drag_start_point)
      take_scroll(in_range(bar.at(scroll_offset, bar.along(@drag_start_offset) + moved * (bar.range / travel))))
    end

    # Mouse up handler to stop dragging
    def on_mouse_up(point : Vec2, button : MouseButton = MouseButton::Left)
      was_dragging = @interaction_mode == ScrollbarInteractionMode::DraggingThumb
      @interaction_mode = ScrollbarInteractionMode::Idle
      self.dragging_axis = nil

      # Do deferred full visibility update after drag ends
      if was_dragging
        @last_visibility_offset = Vec2.new(-1.0, -1.0)  # Force update
        update_visibility_on_scroll
      end
    end

    # Suppress ancestor drag tracking when scrollbar thumb is being dragged.
    # Without this, DragManager (tracking a Draggable ancestor like VirtualMatrix)
    # intercepts mouse_move events during its Pending phase, causing the first
    # few pixels of thumb drag to not update the scroll view.
    def suppresses_drag? : Bool
      @interaction_mode == ScrollbarInteractionMode::DraggingThumb
    end

    # One scrollbar, a value built where it is used (scrollbar, each_bar) and kept nowhere - the same for either axis.
    # Its strip lies along the view's far edge across it (`edge`: the view's width for the vertical bar, its height for
    # the horizontal one), [edge - SCROLLBAR_WIDTH, edge); its track runs along it from 0 to `length` - the view's side,
    # less the other bar's strip while that one shows (both yield: the corner is neither bar's). An arrow fills each end
    # of the track, [0, ARROW_SIZE) and [length - ARROW_SIZE, length); between them the thumb, its share of the track
    # the viewport's of the content, moves over the rest as the offset over the scroll's `range`.
    private record Bar, vertical : Bool, edge : Float64, length : Float64, content : Float64, viewport : Float64,
      range : Float64 do
      # The track between the arrows
      def available : Float64
        length - 2 * ARROW_SIZE
      end

      def thumb_length : Float64
        (viewport / content * available).clamp(THUMB_MIN_SIZE, available)
      end

      # Where the thumb starts at the offset the block gives - asked only while there is a range to scroll; not held
      # inside the track (the draw holds it)
      def thumb_start(& : -> Vec2) : Float64
        return ARROW_SIZE unless range > 0 # at the near arrow
        ARROW_SIZE + (along(yield) / range) * (available - thumb_length)
      end

      def along(v : Vec2) : Float64
        vertical ? v.y : v.x
      end

      # `v` with `value` along this bar
      def at(v : Vec2, value : Float64) : Vec2
        vertical ? Vec2.new(v.x, value) : Vec2.new(value, v.y)
      end

      # The point `along` the bar and `cross` across the view, in the view's own space
      def point(along : Float64, cross : Float64) : Vec2
        vertical ? Vec2.new(cross, along) : Vec2.new(along, cross)
      end

      # The strip's part `extent` long from `start` along the bar
      def rect(start : Float64, extent : Float64) : Rect
        cross = edge - SCROLLBAR_WIDTH
        vertical ? Rect.new(cross, start, SCROLLBAR_WIDTH, extent) : Rect.new(start, cross, extent, SCROLLBAR_WIDTH)
      end

      # Where `local` (the view's own space) lies along the bar, or nil off its strip and track
      def hit(local : Vec2) : Float64?
        along, cross = vertical ? {local.y, local.x} : {local.x, local.y}
        along if cross >= edge - SCROLLBAR_WIDTH && cross < edge && along >= 0.0 && along < length
      end
    end

    # The bar on an axis, from the bars that show (`shown`: resolve_scrollbars' {vertical, horizontal})
    private def scrollbar(vertical : Bool, shown = resolve_scrollbars) : Bar
      other = vertical ? shown[1] : shown[0]
      side, edge = vertical ? {@bounds.height, @bounds.width} : {@bounds.width, @bounds.height}
      viewport = effective_viewport_fx(vertical, other)
      content = vertical ? @content_size.height : @content_size.width
      Bar.new(vertical, edge, other ? side - SCROLLBAR_WIDTH : side, content, viewport.to_f64, max_scroll(content, viewport))
    end

    # The bars that show, the vertical first
    private def each_bar(& : Bar ->)
      shown = resolve_scrollbars
      yield scrollbar(true, shown) if shown[0]
      yield scrollbar(false, shown) if shown[1]
    end

    # A press `at` along a bar: on the thumb (asked first) it starts a drag, on an arrow it steps a line, on the track
    # it pages toward the press
    private def press(bar : Bar, at : Float64, abs_point : Vec2) : Nil
      start = bar.thumb_start { scroll_offset }
      stop = start + bar.thumb_length
      if at >= start && at < stop
        cancel_reveal # the user took the scroll, before the first move writes it
        @interaction_mode = ScrollbarInteractionMode::DraggingThumb
        self.dragging_axis = bar.vertical ? :vertical : :horizontal # the axis a Both view drags
        @drag_start_offset = scroll_offset
        @drag_start_point = abs_point # absolute, as the moves come
      elsif at < ARROW_SIZE
        step(bar, -LINE_SCROLL_AMOUNT)
      elsif at >= bar.length - ARROW_SIZE
        step(bar, LINE_SCROLL_AMOUNT)
      elsif at < start || at >= stop
        # A page is the SCROLLABLE data area, not the full viewport: the other bar (bar.viewport is the effective one)
        # and any pinned sticky headers + ruler (@sticky_*) sit inside the viewport and do NOT scroll, so paging the
        # full extent overshoots by that much and skips the rows/cols behind them. A plain ScrollView has neither.
        page = {bar.viewport - (bar.vertical ? sticky_row_height : sticky_col_width), 0.0}.max
        step(bar, at < start ? -page : page)
      end
    end

    # Scroll by line (arrow click)
    LINE_SCROLL_AMOUNT = 20.0

    # The user's scroll `by` along a bar, from what shows
    private def step(bar : Bar, by : Float64) : Nil
      shown = scroll_offset
      take_scroll(in_range(bar.at(shown, bar.along(shown) + by)))
    end

    # === VISIBILITY TRACKING ===

    # Visibility tracking after a layout: all widgets that intersect the viewport at `offset`
    private def update_visibility_tracking(content : Widget, offset : Vec2)
      # Visibility is current at this offset: a scroll back to it must not be skipped by the dedup as a repeat of an
      # older one (a range change or a reveal moved what shows without update_visibility_on_scroll)
      @last_visibility_offset = offset
      @visible_widgets.clear

      # Calculate viewport rectangle in content coordinates
      viewport = Rect.new(
        offset.x,
        offset.y,
        effective_viewport_width,
        effective_viewport_height
      )

      # Traverse content tree to find visible widgets
      collect_visible_widgets(content, viewport)
    end

    # Recursively collect widgets that intersect viewport
    # Uses content-relative bounds (accumulated from parent positions)
    private def collect_visible_widgets(widget : Widget, viewport : Rect, parent_offset : Vec2 = Vec2.zero)
      # Calculate widget bounds in content-relative coordinates
      content_bounds = Rect.new(
        widget.bounds.x + parent_offset.x,
        widget.bounds.y + parent_offset.y,
        widget.bounds.width,
        widget.bounds.height
      )

      # Check if widget's bounds intersect viewport
      if bounds_intersect?(content_bounds, viewport)
        @visible_widgets << widget
      end

      # Check children recursively with accumulated offset
      child_offset = Vec2.new(content_bounds.x, content_bounds.y)
      widget.children.each do |child|
        collect_visible_widgets(child, viewport, child_offset)
      end
    end

    # Check if two rects intersect
    private def bounds_intersect?(a : Rect, b : Rect) : Bool
      !(a.x + a.width <= b.x ||
        b.x + b.width <= a.x ||
        a.y + a.height <= b.y ||
        b.y + b.height <= a.y)
    end

    # Update visibility on scroll (without triggering layout): the widgets leaving the viewport lose their hover (the
    # pointer's widget is found again by the frame: App#follow_pointer_hover)
    private def update_visibility_on_scroll
      # OPTIMIZATION: Skip if already updated at this scroll offset (dedup multiple calls per frame)
      if scroll_offset.x == @last_visibility_offset.x && scroll_offset.y == @last_visibility_offset.y
        return
      end
      @last_visibility_offset = scroll_offset
      update_visibility_on_scroll_impl
    end

    private def update_visibility_on_scroll_impl
      return unless @internal_layer && (content = content_widget)

      # Calculate new viewport rectangle
      viewport = Rect.new(
        scroll_offset.x,
        scroll_offset.y,
        effective_viewport_width,
        effective_viewport_height
      )

      # Build new visible set
      new_visible = Set(Widget).new
      collect_visible_widgets_into(content, viewport, new_visible)

      # The content layer repaints damage (LayerRenderer#render_damage): its buffer keeps what it holds wherever the viewport
      # is, so a scroll marks nothing - the composite shows another part of the buffer, and a recenter is the body
      # gate's (Layer#viewport_body_stale?). A widget that scrolled out of view loses its hover.
      (@visible_widgets - new_visible).each do |widget|
        widget.on_mouse_exit if widget.responds_to?(:on_mouse_exit)
      end

      # Update visible set
      @visible_widgets = new_visible
    end

    # Helper to collect visible widgets into a provided set
    # OPTIMIZATION: Early-exit if widget is completely outside viewport (skip entire subtree)
    # Uses content-relative bounds (accumulated from parent positions)
    private def collect_visible_widgets_into(widget : Widget, viewport : Rect, result : Set(Widget), parent_offset : Vec2 = Vec2.zero)
      # Calculate widget bounds in content-relative coordinates
      content_bounds = Rect.new(
        widget.bounds.x + parent_offset.x,
        widget.bounds.y + parent_offset.y,
        widget.bounds.width,
        widget.bounds.height
      )

      # If widget doesn't intersect viewport, skip it AND all children
      return unless bounds_intersect?(content_bounds, viewport)

      result << widget

      # Pass accumulated offset to children
      child_offset = Vec2.new(content_bounds.x, content_bounds.y)
      widget.children.each do |child|
        collect_visible_widgets_into(child, viewport, result, child_offset)
      end
    end
  end
end
