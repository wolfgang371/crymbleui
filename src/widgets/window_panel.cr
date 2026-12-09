require "../core/widget"
require "../core/types"
require "../input/double_click"
require "../core/layer"
require "../core/layer_owner"
require "../core/font_sizing"
require "../dsl/primitive_builder"

module CrymbleUI
    # Panel interaction mode
    enum InteractionMode
        Idle       # Not being interacted with
        Dragging   # Being dragged by title bar
        Resizing   # Being resized by edge/corner
    end

    # WindowPanel widget - A floating panel within the main window
    # V2: Draggable, resizable, closeable, z-ordered
    class WindowPanel < Widget
        include PrimitiveBuilder
        include LayerOwner

        # Pull-based layer bounds: panel bounds = self-positioned Rect(x, y, width, height) - the same in content
        # and window space, as nothing above a panel scrolls.
        def compute_bounds_for_layer(layer : Layer) : Rect
            {% if flag?(:verify_bounds) %}
                s = enclosing_scroll
                raise LayerSpaceError.new("panel '#{title}' under a scroller (#{s}): its rect is not window space") unless s.x == 0.0 && s.y == 0.0
            {% end %}
            Rect.new(x, y, width, height)
        end

        # What the panel holds is shown INSIDE its 1px border. The border is drawn fresh after content (at the
        # panel edges), so a squeezed/overflowing child (e.g. a VirtualMatrix in a too-short panel) must be
        # clipped one pixel in, or it overpaints the border.
        def clip_for(child : Widget) : Rect?
            Rect.new(x + 1, y + 1, Math.max(0.0, width - 2), Math.max(0.0, height - 2))
        end

        # A WindowPanel is a compositing z-boundary: among what is painted into the same layer it composites
        # after plain content, by z_index, its descendants' layers with it (Layer.composite_order asks this
        # polymorphically instead of type-checking WindowPanel).
        def compositing_z_index : Int32
            z_index
        end

        # A WindowPanel has a 1px chrome border in this colour, drawn by the renderer on the window around the panel's
        # composited layer, fresh each frame (LayerRenderer#chrome_border_of: whole pixels, so border and layer coincide
        # wherever the panel's float rect lies). The renderer asks for it polymorphically (responds_to?
        # :chrome_border_color) instead of sniffing the layer id and downcasting to WindowPanel.
        def chrome_border_color : Color
            border_color
        end

        # Pull-based layer background: the panel layer clears to the LIVE panel background so a
        # Theme.set recolors it without a rebuild. background_color is the live getter (override-or-theme).
        def compute_background_for_layer(layer : Layer) : Color?
            background_color
        end

        # Minimum visible area to keep panel accessible (prevents dragging completely off-screen)
        MIN_VISIBLE_MARGIN = 50.0

        # Minimum panel width/height. Enforced both during interactive resize and
        # when a maximized panel re-fits to a shrinking window, so a panel never
        # collapses to a size where its content area (width - 2*CONTENT_PADDING)
        # would go negative and feed a negative texture dimension downstream.
        MIN_PANEL_SIZE = 100.0

        # content-aware floor. The panel won't shrink below its content's intrinsic minimum,
        # so a flexible data grid (e.g. the Shape's matrix) can't be starved to nothing by config
        # sections above it. content_min depends only on STRUCTURE (which sections are expanded), not
        # on panel size, so it's recomputed in perform_layout and READ by the resize hot-path — O(1)
        # per resize frame. The grow is downward-only, no shrink-back; a panel the user never moved
        # vertically is then lifted to keep its bottom inside the window (perform_layout's place).
        # Extension: a remembered desired-height (shrink-back on collapse); capping the height at the window.
        @content_min_height : Float64 = 0.0
        # The width dual: smallest content width, cached like @content_min_height.
        @content_min_width : Float64 = 0.0

        # Global registry of all WindowPanel instances — mirrors Layer.@@all_layers (layer.cr).
        # Turns find_topmost_panel/find_all_panels from an O(total-widget) tree walk into an
        # O(#panels × depth) registry scan (widget_in_tree? walks owner→root).
        #
        # Register/unregister/iterate ONLY via the explicit `WindowPanel.`-qualified class
        # methods below (never a bare `@@all_panels << self` from an instance method) — Crystal
        # class variables are per-CLASS, not shared with subtypes: a bare access from a method
        # inherited into a subclass instance writes/reads that SUBCLASS's own separate copy, not
        # WindowPanel's (same caveat as increment_absolute_bounds_count above).
        @@all_panels = Set(WindowPanel).new

        def self.register(panel : WindowPanel) : Nil
            @@all_panels << panel
        end

        def self.unregister(panel : WindowPanel) : Nil
            @@all_panels.delete(panel)
        end

        # All registered panels reachable from root. Bumps panel_walk_visits once per registry
        # entry checked (perf-audit parity with the O(total-widget) walk this replaces — now
        # O(#panels), not O(content)).
        def self.all_in_tree(root : Widget) : Array(WindowPanel)
            @@all_panels.select do |panel|
                Widget::Counters.panel_walk_visits &+= 1
                panel.widget_in_tree?(root)
            end
        end

        # Drop panels no longer reachable from root. Set#delete only — a WindowPanel owns no GPU
        # backend to dispose (unlike Layer.cleanup_orphaned_layers); its @internal_layer is
        # cleaned up separately by the Layer registry.
        def self.cleanup_orphaned(root : Widget) : Nil
            @@all_panels.reject! { |panel| !panel.widget_in_tree?(root) }
        end

        # Clear the registry (test isolation between specs).
        def self.clear_registry : Nil
            @@all_panels.clear
        end

        # Debug counter: how many times content_min was RECOMPUTED (a structural-change cost). The
        # resize hot-path must NOT bump it (it reads the cache). Asserted by the perf-budget spec.
        @@min_floor_recompute_count = 0

        def self.min_floor_recompute_count : Int32
            @@min_floor_recompute_count
        end

        def self.reset_min_floor_recompute_count : Nil
            @@min_floor_recompute_count = 0
        end

        # Through the class: an instance method of a subclass would bump its own copy of the class var
        def self.note_min_floor_recompute : Nil
            @@min_floor_recompute_count &+= 1
        end

        # The smallest panel a content floor allows: the content's intrinsic minimum + chrome (title bar +
        # 2·CONTENT_PADDING on the height, matching Content's inset; the padding alone on the width), never below
        # MIN_PANEL_SIZE
        private def panel_min_height : Float64
            Math.max(MIN_PANEL_SIZE, @content_min_height + title_bar_height + CONTENT_PADDING * 2)
        end

        private def panel_min_width : Float64
            Math.max(MIN_PANEL_SIZE, @content_min_width + CONTENT_PADDING * 2)
        end

        reactive_property title : String

        # Override label to return title for unique path_id - two id-less panels differ by title
        # wherever a path names a widget (App#find_by_path, a panel's shortcut context)
        def label : String?
            title
        end

        reactive_property x : Float64, reconcile: true
        reactive_property y : Float64, reconcile: true
        reactive_property width : Float64, reconcile: true
        reactive_property height : Float64, reconcile: true

        # The x, y and width the app asked for: the build's x:/y:/width: at first placement, or the last write
        # from code (x=, y=, width=, move_to). Carried with no build shadow, like x/y/width, so a later build's
        # x:/y:/width: does not move a placed panel. What the user did not choose is derived from these, the
        # content's floor and the window (perform_layout).
        @[::CrymbleUI::Reconcile]
        @asked_x : Float64
        @[::CrymbleUI::Reconcile]
        @asked_y : Float64
        @[::CrymbleUI::Reconcile]
        @asked_width : Float64

        # A write from code is a new ask. Internal writes (layout, constrain, maximize/restore, the gestures)
        # go to the Source directly, so they never turn derived geometry into an ask.
        # Only a change counts (like the gestures): writing back the current, fitted value - move_by(0, dy) for
        # the x, move_by(dx, 0) for the y, width = width - must not pin derived geometry as the ask. The layout
        # fits the new ask now, not at some later unrelated layout.
        # Each setter puts the value on the layout grid FIRST (set_geometry), before the no-change guard and the
        # ask, so the ask and the geometry cannot drift apart: x = 20.3 reads back 20.30078125.
        def x=(value : Float64)
            value = Fixed.snap_f(value)
            return if value == x
            @asked_x = value
            set_geometry(value, y, width, height)
        end

        def y=(value : Float64)
            value = Fixed.snap_f(value)
            return if value == y
            @asked_y = value
            set_geometry(x, value, width, height)
        end

        def width=(value : Float64)
            value = Fixed.snap_f(value)
            return if value == width
            @asked_width = value
            set_geometry(x, y, value, height)
        end

        # Not an ask (the height grows to the content's floor on its own); its write re-lays the panel out, as any
        # geometry write (placement).
        def height=(value : Float64)
            value = Fixed.snap_f(value)
            return if value == height
            set_geometry(x, y, width, value)
        end

        # THE ONE DOOR for the panel's geometry outside layout: the constructor's values, the setters above,
        # perform_layout's settle and place, the drag, the resize, maximize and
        # restore all write through here. The panel is composited from these Sources (its layer bounds pull
        # them), so they live on the 1/256 px layout grid (R2: a bounds writer outside layout snaps what it
        # writes) - an off-grid panel would be moved by every layout of its content, at the cost of a
        # re-render. In place (Source#set ignores an unchanged value): the drag and resize loops are hot.
        private def set_geometry(x : Float64, y : Float64, w : Float64, h : Float64) : Nil
            @x.set(Fixed.snap_f(x))
            @y.set(Fixed.snap_f(y))
            @width.set(Fixed.snap_f(w))
            @height.set(Fixed.snap_f(h))
        end

        # Set by a gesture that actually moved the panel's x / its y / changed its width - not by a press,
        # maximize or restore; a vertical drag moves the y only, a top handle the y (top-left the x too), a
        # height-only resize nothing.
        # Per quantity: a moved x keeps the MIN_VISIBLE_MARGIN rule, a moved y keeps its title bar inside, a
        # sized panel keeps its width; the rest stays fitted to the window.
        reactive_property user_moved_x : Bool = false, reconcile: true
        reactive_property user_moved_y : Bool = false, reconcile: true, setter: :private
        reactive_property user_sized : Bool = false, reconcile: true, setter: :private

        # Z-ordering for overlapping panels (higher = on top)
        reactive_property z_index : Int32, reconcile: true

        # A new z re-orders the composite without a layout
        def z_index=(value : Int32)
            previous_def
            Layer.reorder!
        end

        # Close button support: the chrome paints the button while closeable (a changed write repaints the title bar)
        reactive_property closeable : Bool
        reactive_property closed : Bool = false, reconcile: true

        # Where the keyboard lands in this panel when it has no memory of a widget there (FocusManager#enter). A
        # build input the app sets every build (the DSL's window_panel(home_focus:)) - plain, not reconciled, so
        # the app's new value wins.
        property home_focus_id : String? = nil

        # The id of the widget that last held the keyboard here, written when the keyboard leaves (nil: one
        # without an id). Carried across rebuilds.
        reconcile_property last_focus_id : String? = nil

        # Whether this panel was open at the last rebuild: an open panel that was not is new or reopened, and
        # App#rebuild raises it and hands it the keyboard. Carried across rebuilds.
        reconcile_property seen_open : Bool = false

        # Close callback - invoked when panel is closed (via close button or programmatic close)
        @on_closed_callback : Proc(Nil)?

        # Maximize state
        reactive_property maximized : Bool = false, reconcile: true
        reactive_property pre_maximize_bounds : Rect = Rect.zero, reconcile: true, setter: :private

        # Double-click detection for title bar maximize: the first title click (its point), carried across a rebuild.
        # The second lands within DOUBLE_CLICK_DISTANCE of it.
        DOUBLE_CLICK_THRESHOLD_MS = 300
        DOUBLE_CLICK_DISTANCE     = 10.0
        @[Reconcile]
        @first_title_click = DoubleClick(Vec2).new(Vec2.zero)

        # Track last hit position for close button detection
        @last_hit_point : Vec2?

        # Interaction support: read by the hit test and the gestures, at the event - nothing paints or lays out from them
        # and nothing reads them in a computation, so they are plain fields (a write takes effect at the next event)
        property draggable : Bool
        property resizable : Bool

        # Optional widget placed at the leading edge of the title bar
        # (left of the title text). Sized + positioned by Chrome to fit
        # the title bar height, vertically centered. hit_test routes
        # mouse events to this widget BEFORE the panel-drag fallback —
        # so a Draggable widget here acts as a drag handle without
        # moving the whole panel. The title text shifts right so it
        # doesn't overlap.
        @title_bar_leading : Widget? = nil

        def title_bar_leading : Widget?
            @title_bar_leading
        end

        def title_bar_leading=(w : Widget?) : Widget?
            if old = @title_bar_leading
                @chrome.remove_child(old) # it leaves the tree: its layers retire
            end
            @title_bar_leading = w
            @chrome.add_child(w) if w
            mark_needs_layout
            w
        end

        reactive_property interaction_mode : InteractionMode = InteractionMode::Idle, reconcile: true, setter: :private

        # Dragging state
        # The gesture's own state: read by the gesture alone (no layout, no paint) - plain fields, carried across a
        # rebuild mid-gesture
        reconcile_property drag_offset : Vec2 = Vec2.new(0.0, 0.0), setter: :private

        # Resizing state - reconciled to preserve resize across DSL rebuilds
        reconcile_property resize_edge : ResizeEdge = ResizeEdge::None, setter: :private
        reconcile_property resize_start_pos : Vec2 = Vec2.new(0.0, 0.0), setter: :private
        # The panel's bounds at the press of a drag or a resize: what a gesture compares against to tell a
        # move from a click (reconciled, so a rebuild between the press and the first motion keeps it)
        reconcile_property press_start_bounds : Rect = Rect.zero, setter: :private

        # Visual properties — theme colors resolve live (nil = follow Theme.current; explicit wins).
        # background_color is layer-held: it also feeds the panel layer's clear via the pull-based
        # Layer#background_color (see compute_background_for_layer below).
        theme_property title_bar_color, panel_title_bar
        theme_property title_text_color, panel_title_text
        theme_property border_color, panel_border
        theme_property background_color, panel_background
        # Title font scale (relative sizing: 0 = base, +1 = larger, -1 = smaller). The title bar's height follows it:
        # Content's measure reads it (its area is the panel's less the title bar), so a write re-lays the content
        # out, and its new size the panel.
        reactive_property title_font_scale : Int32 = 0

        # Calculated title font size (for internal use)
        def title_font_size : Float64
            FontSizing.calculate_size(title_font_scale)
        end

        # Title bar and close button brightness multiplier
        CLOSE_BUTTON_BRIGHTNESS = 1.2

        # Dynamic title bar height (scales with font zoom)
        def title_bar_height : Float64
            (FontSizing.calculate_size(title_font_scale) + 16.0).round
        end

        # Dynamic close button size (proportional to title bar)
        def close_button_size : Float64
            title_bar_height * 0.65
        end

        # Dynamic close button padding
        def close_button_padding : Float64
            title_bar_height * 0.15
        end

        # Dynamic close button X padding (inside the button)
        def close_button_x_padding : Float64
            close_button_size * 0.25
        end

        # Dynamic close button X line width (also used for maximize button icon)
        def close_button_x_width : Float64
            close_button_size * 0.08
        end

        # Dynamic title text padding
        def title_text_padding : Float64
            title_bar_height * 0.25
        end
        # Title bar colors (dynamic - must follow theme changes)

        # Resize handle constants
        RESIZE_HANDLE_SIZE = 8.0  # Hit area for edge/corner resize

        # Content padding (spacing between panel edges and content)
        CONTENT_PADDING = 8.0  # Padding around panel content area

        # Inner class: Panel chrome (title bar, close button)
        # Flex widget - width varies with panel width, always re-renders on panel resize
        class Chrome < Widget
            include PrimitiveBuilder

            def initialize(id : String? = nil)
                super(id: id)
            end

            # Get parent panel (chrome is always child of WindowPanel)
            private def panel : WindowPanel
                @parent.as(WindowPanel)
            end

            # The title bar the panel lays it out at (tight: the panel's width, the title bar's height) - its
            # constraints, never the panel's geometry
            def perform_measure(constraints : BoxConstraints) : Size
                Size.new(constraints.max_width, constraints.max_height)
            end

            def perform_layout(constraints : BoxConstraints, position : Vec2)
                # Chrome bounds = title bar area only (non-overlapping with content!)
                @bounds = Rect.new(position, measure(constraints))

                # Lay out the optional leading widget (e.g., a drag handle):
                # square, sized to match the close button, vertically centred,
                # with the same edge padding the close button uses.
                if leading = panel.title_bar_leading
                    side = panel.close_button_size
                    pad = panel.close_button_padding
                    lx = position.x + pad
                    ly = position.y + (panel.title_bar_height - side) / 2.0
                    leading.layout(BoxConstraints.tight(Size.new(side, side)), Vec2.new(lx, ly))
                end
            end

            # Render title bar chrome
            def to_primitives(bounds : Rect) : Array(DrawPrimitive)
                return [] of DrawPrimitive if panel.closed

                # Determine active color: use custom title_bar_color if set, else theme active/inactive
                active_color = if panel.title_bar_color != Theme.current.panel_title_bar
                    panel.title_bar_color  # Custom color (e.g., warning dialogs)
                elsif panel.topmost?
                    Theme.current.panel_title_bar_active
                else
                    Theme.current.panel_title_bar_inactive
                end

                # Get dynamic sizes
                title_height = panel.title_bar_height
                btn_size = panel.close_button_size
                btn_x_padding = panel.close_button_x_padding
                btn_x_width = panel.close_button_x_width

                # Title bar rects in widget-local coordinates
                title_bar = Rect.new(0.0, 0.0, panel.width, title_height)
                title_bar_border = Rect.new(0.0, title_height - 1, panel.width, 1.0)

                # Title text position — shift past the leading widget if present.
                # leading.bounds is Chrome-relative (parent-relative @bounds),
                # which is the same coord system text_x lives in. Renderer adds
                # Chrome's absolute offset when drawing.
                text_x = panel.title_text_padding
                if leading = panel.title_bar_leading
                    lb = leading.bounds
                    text_x = lb.x + lb.width + panel.title_text_padding
                end
                text_y = (title_height - panel.title_font_size) / 2.0
                text_position = Vec2.new(text_x, text_y)

                primitives do
                    # Draw title bar background
                    fill_rect(title_bar, active_color)

                    # Draw title bar bottom border
                    fill_rect(title_bar_border, panel.border_color)

                    # Draw title text
                    draw_text(panel.title, text_position, panel.title_text_color, panel.title_font_scale)

                    # Draw maximize button (left of close button)
                    max_btn = panel.title_button_rect(2, Vec2.zero)

                    # Button background
                    btn_bg = active_color * CLOSE_BUTTON_BRIGHTNESS
                    fill_rect(max_btn, btn_bg)
                    draw_rect(max_btn, panel.border_color, 1.0)

                    # Draw icon: single rect for maximize, two overlapping rects for restore
                    if panel.maximized
                        # Restore icon: two overlapping rectangles
                        inner_padding = btn_x_padding * 1.2
                        small_size = btn_size - (inner_padding * 2)
                        offset = small_size * 0.25

                        # Back rectangle (upper-right)
                        draw_rect(Rect.new(max_btn.x + inner_padding + offset, max_btn.y + inner_padding,
                                  small_size - offset, small_size - offset), panel.title_text_color, btn_x_width)
                        # Front rectangle (lower-left)
                        draw_rect(Rect.new(max_btn.x + inner_padding, max_btn.y + inner_padding + offset,
                                  small_size - offset, small_size - offset), panel.title_text_color, btn_x_width)
                    else
                        # Maximize icon: single rectangle
                        draw_rect(Rect.new(max_btn.x + btn_x_padding, max_btn.y + btn_x_padding,
                                  btn_size - (btn_x_padding * 2), btn_size - (btn_x_padding * 2)),
                                  panel.title_text_color, btn_x_width)
                    end

                    # Draw close button if closeable
                    if panel.closeable
                        # Close button rect (relative to chrome bounds, which are already at panel top)
                        close_btn = panel.title_button_rect(1, Vec2.zero)

                        # Button background
                        fill_rect(close_btn, btn_bg)
                        draw_rect(close_btn, panel.border_color, 1.0)

                        # Draw X
                        x1 = close_btn.x + btn_x_padding
                        y1 = close_btn.y + btn_x_padding
                        x2 = close_btn.x + close_btn.width - btn_x_padding
                        y2 = close_btn.y + close_btn.height - btn_x_padding

                        draw_line(Vec2.new(x1, y1), Vec2.new(x2, y2), panel.title_text_color, btn_x_width)
                        draw_line(Vec2.new(x2, y1), Vec2.new(x1, y2), panel.title_text_color, btn_x_width)
                    end
                end
            end

            # Override hit_test to handle maximize button, close button, and title bar dragging
            def hit_test(point : Vec2) : Widget?
                return nil unless absolute_bounds.contains_point(point)

                # The panel handles its maximize and close buttons
                return panel if panel.maximize_button_rect.contains_point(point)
                return panel if panel.closeable && panel.close_button_rect.contains_point(point)

                # Optional leading widget (e.g., drag handle): claims hits in
                # its bounds before the panel-drag fallback below, so dragging
                # the icon doesn't move the panel.
                if leading = panel.title_bar_leading
                    if leading.absolute_bounds.contains_point(point)
                        if hit = leading.hit_test(point)
                            return hit
                        end
                    end
                end

                # Title bar hit - check for drag
                if panel.draggable
                    return panel  # Panel handles dragging
                end

                self
            end
        end

        # Inner class: Panel content container
        # Contains user-added widgets; the panel's layer repaints their damage
        class Content < Widget
            def initialize(id : String? = nil)
                super(id: id)
            end

            # Get parent panel
            private def panel : WindowPanel
                @parent.as(WindowPanel)
            end

            # Its area and its offset, from the panel's area it is laid out at (tight: the panel's size) less the
            # title bar and the padding - its constraints, never the panel's geometry. Clamped at 0, so a
            # degenerate panel can never produce a negative content area.
            private record Plan, size : Size, offset : Vec2

            kept_plans plans : Plan

            def perform_measure(constraints : BoxConstraints) : Size
                @plans.fetch(plan_key(constraints)) { plan(constraints) }.size
            end


            private def plan(constraints : BoxConstraints) : Plan
                title_height = panel.title_bar_height
                width = Math.max(0.0, constraints.max_width - (CONTENT_PADDING * 2))
                height = Math.max(0.0, constraints.max_height - title_height - (CONTENT_PADDING * 2))
                # With a MenuBar it starts at the title bar (no padding above the bar), else below it and the padding
                y = split_menubar[0] ? title_height : title_height + CONTENT_PADDING
                Plan.new(Size.new(width, height), Vec2.new(CONTENT_PADDING, y))
            end

            # Shared by perform_layout + min_intrinsic_height so the menubar split can't drift.
            private def split_menubar : {Widget?, Array(Widget)}
                {@children.find(&.docked_edge.top?), @children.reject(&.docked_edge.top?)}
            end

            # Min content-area height: the MenuBar (full panel width - the content's and the padding either side,
            # flush) + CONTENT_PADDING below it + Σ content children's min — mirroring perform_layout's stack,
            # composing min not natural.
            def perform_min_intrinsic_height(width : Float64) : Float64
                WindowPanel.note_min_floor_recompute # the perf guard counts the floor's walks
                menubar, content = split_menubar
                h = 0.0
                if mb = menubar
                    h += mb.min_intrinsic_height(width + CONTENT_PADDING * 2) + CONTENT_PADDING
                end
                content.each { |child| h += child.min_intrinsic_height(width) }
                h
            end

            # Min content-area WIDTH = MAX(menubar, content children) min-width — width is the CROSS axis so
            # MAX (not the Σ the height version uses); the MenuBar lays out edge-to-edge so it contributes
            # its min-width directly (no CONTENT_PADDING transpose — that was the vertical gap below it).
            # The width dual.
            def perform_min_intrinsic_width(height : Float64) : Float64
                menubar, content = split_menubar
                w = 0.0
                if mb = menubar
                    w = Math.max(w, mb.min_intrinsic_width(height))
                end
                content.each { |child| w = Math.max(w, child.min_intrinsic_width(height)) }
                w
            end

            # Content places itself (below the title bar and the padding, by its plan): the panel lays it out at its
            # own origin, and a skip keeps that place (Widget#layout moves a skipped widget by what its given position
            # moved).
            def perform_layout(constraints : BoxConstraints, position : Vec2)
                # Separate menubar from other content (like Window does)
                menubar, content = split_menubar

                size = measure(constraints)
                @bounds = Rect.new(@plans.for_layout(plan_key(constraints)).offset, size)

                # Track current Y offset for stacking widgets vertically
                current_y = 0.0

                # Layout menubar at top (if present)
                # MenuBar spans full panel width (edge-to-edge) and is flush with title bar
                if mb = menubar
                    menubar_constraints = BoxConstraints.new(
                        min_width: constraints.max_width,
                        max_width: constraints.max_width,
                        min_height: 0.0,
                        max_height: @bounds.height
                    )
                    # MenuBar positioned at negative offset to span full width (edge-to-edge)
                    mb.layout(menubar_constraints, Vec2.new(-CONTENT_PADDING, current_y))
                    current_y += mb.bounds.height
                    # Add CONTENT_PADDING BELOW MenuBar (before content)
                    current_y += CONTENT_PADDING
                end

                # Layout content widgets below menubar, stacking vertically
                content_height = @bounds.height - current_y
                content.each do |child|
                    # Each widget gets the content area as a LOOSE box (max = content width/remaining
                    # height, min 0). Loose — not tight — so a non-fill body takes its intrinsic size and
                    # a resize grow becomes a can_skip_layout? no-op (it didn't use the slack): a floored
                    # panel's grow stays O(1) for such a body. A fill body re-lays-out on a grow, since it
                    # grows into the new space: a ScrollView, a statusbar, and any stack holding an
                    # Expanded child or a spacer (it fills its bounded main axis) or a column holding a
                    # separator (it takes its bounded width).
                    child_constraints = BoxConstraints.new(
                        min_width: 0.0,
                        max_width: @bounds.width,
                        min_height: 0.0,
                        max_height: content_height
                    )
                    child.layout(child_constraints, Vec2.new(0.0, current_y))
                    # Stack vertically - next widget goes below this one
                    current_y += child.bounds.height
                    content_height = @bounds.height - current_y
                end
            end

            # Pure container - no visual content
            def to_primitives(bounds : Rect) : Array(DrawPrimitive)
                [] of DrawPrimitive
            end

            # The menu bar spans the panel edge to edge, past this area's padding (the border the composite draws
            # goes over its ends): it is shown within the panel's window rect (this area's, less its offset in the
            # panel); everything else within this area
            def clip_in(child : Widget, own : Rect) : Rect?
                return own unless child.docked_edge.top?
                Rect.new(own.x - bounds.x, own.y - bounds.y, panel.width, panel.height)
            end
        end

        # @internal_layer provided by LayerOwner mixin

        # Chrome and content widgets (implementation detail - users don't see this split)
        @chrome : Chrome
        @content : Content

        def initialize(
            title : String,
            x : Float64,
            y : Float64,
            width : Float64,
            height : Float64,
            z_index : Int32 = 0,
            closeable : Bool = true,
            @draggable : Bool = true,
            @resizable : Bool = true,
            id : String? = nil
        )
            # Source-back the reactive geometry fields (no-default reactive_property →
            # the macro declares them uninitialized; assign the Sources here from the
            # plain ctor params).
            @title = Source(String).new(title)
            # On the layout grid from the start, as set_geometry writes (the Sources do not exist yet)
            x = Fixed.snap_f(x)
            y = Fixed.snap_f(y)
            width = Fixed.snap_f(width)
            height = Fixed.snap_f(height)
            @x = Source(Float64).new(x)
            @y = Source(Float64).new(y)
            @width = Source(Float64).new(width)
            @asked_x = x
            @asked_y = y
            @asked_width = width
            @height = Source(Float64).new(height)
            @z_index = Source(Int32).new(z_index)
            @closeable = Source(Bool).new(closeable)
            super(id: id)

            # Create chrome and content widgets
            @chrome = Chrome.new("#{id}_chrome")
            @content = Content.new("#{id}_content")

            # Add chrome and content as internal children (not exposed to users)
            # Set parent relationship manually
            adopt(@chrome)   # Chrome first (renders first)
            adopt(@content)  # Content second

            # The compositing layer is created LAZILY on first perform_layout (not here) so a
            # reconcile reuses the carried layer (the own-layer rule) instead of the constructor making
            # a fresh one to be displaced+leaked every rebuild — mirroring ScrollView/VirtualMatrix.

            # Register in the global panel registry (qualified — see the class-var caveat above).
            WindowPanel.register(self)
        end

        # layer getter provided by LayerOwner mixin

        # THE SETTLE, the panel's own layout like every widget's: Window lays it out loose in its panel area, at the
        # area's origin. Its measure plans its size there - the geometry asked, fitted to its content's floor and to
        # the area - and its layout places it in the area and writes the settled geometry back (what it grew to, it
        # keeps; a write that moved it tells the panel as any write does, and the flush settles it once more at what it
        # wrote - the same). A maximized panel fills the area (the content clips rather than overflow); while
        # the user resizes, the gesture owns the size (clamped by the floor it found last). Nothing is exempt: a
        # drag, a resize, a maximize write the geometry plainly, and the panel lays itself out again once a frame.
        #
        # Its plan: its size, the title bar's height (the chrome's box) and the content floor it found
        private record PanelPlan, size : Size, title_height : Float64, min_width : Float64, min_height : Float64,
            floor_args : {Float64, Float64}

        # The floor questions' arguments the last settle asked (a resize gesture's frames ask the same: answered from
        # the content's held answers, O(1), and still held - a structural change mid-gesture settles the panel)
        @floor_args = {0.0, 0.0}

        kept_plans plans : PanelPlan

        def perform_measure(constraints : BoxConstraints) : Size
            @plans.fetch(plan_key(constraints)) { settle(constraints) }.size
        end

        # In two halves, width first: the width floor depends on the content's height only, so the width settles
        # between them and the height floor is asked at the width the content gets (wrapping content needs more
        # height when narrowed). The floor is the panel's question to its content: its answers back this plan (a
        # moved one settles it again). While the user resizes, the gesture owns the size and the floor is asked as the
        # last settle asked it (Content counts its walks: min_floor_recompute_count).
        private def settle(constraints : BoxConstraints) : PanelPlan
            area = Size.new(constraints.max_width.finite? ? constraints.max_width : width,
                constraints.max_height.finite? ? constraints.max_height : height)
            title_height = title_bar_height
            resizing = interaction_mode == InteractionMode::Resizing
            w = width
            h = height
            w_arg = resizing ? @floor_args[0] : Math.max(0.0, h - title_height - CONTENT_PADDING * 2)
            min_w = @content.min_intrinsic_width(w_arg)
            if maximized
                # never below the panel minimum: an absurdly narrow window must not yield a negative content area -
                # the panel then slightly overhangs it, harmless beside corrupt geometry
                w = Math.max(MIN_PANEL_SIZE, area.width)
                h = Math.max(MIN_PANEL_SIZE, area.height)
            elsif !resizing
                floor_w = Fixed.snap_f(Math.max(MIN_PANEL_SIZE, min_w + CONTENT_PADDING * 2)) # on the grid (R1)
                w = if user_sized
                        # The user's width grows to the content's floor and keeps it: chrome never clips
                        Math.max(w, floor_w)
                    else
                        # Any other width is DERIVED: the ask grown to the floor, but never wider than the area (the
                        # window wins; the content clips then), nor below MIN_PANEL_SIZE
                        Math.min(Math.max(@asked_width, floor_w), Math.max(MIN_PANEL_SIZE, area.width))
                    end
            end
            h_arg = resizing ? @floor_args[1] : Math.max(0.0, w - CONTENT_PADDING * 2)
            min_h = @content.min_intrinsic_height(h_arg)
            unless maximized || resizing
                # Height grows to its floor and keeps it (grow-only, downward)
                h = Math.max(h, Fixed.snap_f(Math.max(MIN_PANEL_SIZE, min_h + title_height + CONTENT_PADDING * 2)))
            end
            # Not capped by the area: a panel may overhang it (MIN_PANEL_SIZE in a window narrower than that, a height
            # the user chose taller than the window - its top stays inside)
            PanelPlan.new(Size.new(Fixed.snap_f(w), Fixed.snap_f(h)), title_height, min_w, min_h, {w_arg, h_arg})
        end

        # Placed in the area it is laid out in (its constraints, at `position`), at its settled size: chrome and content
        # are laid out once, at that size
        def perform_layout(constraints : BoxConstraints, position : Vec2)
            size = measure(constraints)
            plan = @plans.for_layout(plan_key(constraints))
            # the floor the resize gesture clamps by
            @content_min_width = plan.min_width
            @content_min_height = plan.min_height
            @floor_args = plan.floor_args
            area = Rect.new(position, Size.new(constraints.max_width.finite? ? constraints.max_width : size.width,
                constraints.max_height.finite? ? constraints.max_height : size.height))
            at = maximized ? area.position : place(area, size, plan.title_height)
            set_geometry(at.x, at.y, size.width, size.height) # not the setters: not an ask
            # Lazily create the compositing layer on first layout; carried across reconciles. Its background is pulled
            # (compute_background_for_layer).
            layer = (@internal_layer ||= Layer.new("panel_#{id}", Rect.zero, background_color: background_color, owner_widget: self))

            # Its widgets: chrome and content (NOT panel self!), chrome first (a pass paints them in this order)
            widgets = layer.widgets
            unless widgets.size == 2 && widgets[0].same?(@chrome) && widgets[1].same?(@content)
                widgets.clear
                widgets << @chrome << @content
            end

            # Layout chrome (title bar area) — independent of content height, at the settled width (the title-bar
            # fill is sized from it: laid out at a pre-grow width it left a stale strip on the right).
            @chrome.layout(BoxConstraints.tight(Size.new(size.width, plan.title_height)), Vec2.zero)
            @bounds = Rect.new(Vec2.new(x, y), size)

            # Layout content (below title bar with padding)
            @content.layout(BoxConstraints.tight(size), Vec2.zero)
        end

        # A move is its layer's composite: the layer pulls its bounds (compute_bounds_for_layer) and its position_rev
        # wakes the frame - nothing repaints (an O(1) drag). Its content is laid out relative to it, so nothing below
        # moved but the readers of an absolute position.
        protected def note_position_change : Nil
            Widget::Counters.position_changes &+= 1 # instrumentation
            if layer = @internal_layer
                layer.bump_position_rev
                touch_position_readers_below(layer)
            end
        end

        # Its place within `area` at `size`. The x the user moved keeps MIN_VISIBLE_MARGIN visible, as the drag does;
        # any other x is the ask, shifted inside the area (the left edge wins in an area narrower than the panel). The
        # y the user moved keeps its title bar inside; any other y is the ask, shifted up inside (the top wins for a
        # panel taller than the area - its height is not capped). No fit during a gesture: a rebuild mid-press must
        # not move the panel under the cursor - the release lays out again; the title bar stays inside meanwhile.
        private def place(area : Rect, size : Size, title_height : Float64) : Vec2
            new_x = if user_moved_x
                        # The left edge may go up to (width - MIN_VISIBLE_MARGIN) off-screen
                        x.clamp(area.x - size.width + MIN_VISIBLE_MARGIN, area.x + area.width - MIN_VISIBLE_MARGIN)
                    elsif interaction_mode == InteractionMode::Idle
                        Math.max(area.x, Math.min(@asked_x, area.x + area.width - size.width))
                    else
                        x
                    end
            new_y = if user_moved_y || interaction_mode != InteractionMode::Idle
                        y.clamp(area.y, area.bottom - title_height)
                    else
                        Math.max(area.y, Math.min(@asked_y, area.bottom - size.height))
                    end
            Vec2.new(new_x, new_y)
        end

        # Override add_child to redirect user children to content widget
        # Users don't know about chrome/content split - they just add to panel
        def add_child(child : Widget)
            @content.add_child(child)  # Redirect to content
        end

        # Polymorphic rendering control - skip rendering if closed
        def skip_render? : Bool
            closed
        end

        # Generate primitives for rendering
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        # WindowPanel is now a pure container - Chrome and Content handle rendering
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            [] of DrawPrimitive
        end

        # Override hit_test to handle close button, resize edges, and skip when closed
        def hit_test(point : Vec2) : Widget?
            return nil if closed
            return nil unless absolute_bounds.contains_point(point)

            # Store hit point for on_click to use
            @last_hit_point = point

            # Check if close button was clicked
            if closeable && close_button_rect.contains_point(point)
                return self  # Return self so on_click gets called for close button
            end

            # Check if we're over a resize edge/corner - intercept before children
            # Skip when maximized (no resize allowed, let window handle edge events)
            if resizable && !maximized && get_resize_edge(point) != ResizeEdge::None
                return self  # Return self so on_mouse_down gets called for resize
            end

            # Check children first (front to back)
            children_in_hit_order do |child|
                if hit = child.hit_test(point)
                    return hit
                end
            end

            # Return self if no child was hit (clicking on panel itself)
            self
        end

        # The resize cursor over a handle - hit_test hands the handles to the panel, before its children - else none
        def preferred_cursor(point : Vec2) : CursorType?
            return nil if maximized # a maximized panel does not resize (get_resize_edge: nor a fixed one)
            case get_resize_edge(point)
            when ResizeEdge::None                            then nil
            when ResizeEdge::TopLeft, ResizeEdge::BottomRight then CursorType::SizeNWSE
            when ResizeEdge::TopRight, ResizeEdge::BottomLeft then CursorType::SizeNESW
            when ResizeEdge::Left, ResizeEdge::Right         then CursorType::SizeHorizontal
            else                                                  CursorType::SizeVertical
            end
        end

        # Handle clicks on panel (close button or bring to front)
        def on_click
            if @last_hit_point
                hit_point = @last_hit_point.not_nil!
                # Check maximize button first (left of close button)
                if maximize_button_rect.contains_point(hit_point)
                    toggle_maximize
                    return
                end
                # Check if close button was clicked
                if closeable && close_button_rect.contains_point(hit_point)
                    close
                    return
                end
            end
            # Note: Panel is already brought to front in on_mouse_down
        end

        # Mouse down - start drag or resize
        # A press starts a gesture: its mode (the settle reads it) and its plain state (no layout reads it)
        def on_mouse_down(point : Vec2, button : MouseButton = MouseButton::Left)
            return if closed

            # Bring this panel to front
            bring_to_front

            # Also call super to handle any parent panel (nested panels)
            super(point, button)

            # What the press makes this panel do - resize, maximize, move - is its act, through the gate: a disabled
            # panel is raised (above) and does none of it
            act { press_frame(point) } if button.left? # the frame moves, resizes and maximizes by the Left button
        end

        # A press on this panel's frame: a resize from its edge, or on its title bar a double-click's maximize or a move
        private def press_frame(point : Vec2) : Nil
            # Check for resize edge/corner first (blocked when maximized)
            if resizable && !maximized
                edge = get_resize_edge(point)
                if edge != ResizeEdge::None
                    self.interaction_mode = InteractionMode::Resizing
                    self.resize_edge = edge
                    self.resize_start_pos = point
                    self.press_start_bounds = Rect.new(x, y, width, height)
                    return
                end
            end

            # Check if click is on title bar (for dragging or double-click maximize)
            title_bar = Rect.new(x, y, width, title_bar_height)
            if title_bar.contains_point(point)
                # Don't process if clicking close button
                if closeable && close_button_rect.contains_point(point)
                    return
                end

                # Don't process if clicking maximize button
                if maximize_button_rect.contains_point(point)
                    return
                end

                # A double-click toggles maximize
                second = @first_title_click.press(point, DOUBLE_CLICK_THRESHOLD_MS.milliseconds) do |first, now|
                    first.distance_to(now) < DOUBLE_CLICK_DISTANCE
                end
                if second
                    toggle_maximize
                    return
                end

                # Start dragging (blocked when maximized)
                if draggable && !maximized
                    self.interaction_mode = InteractionMode::Dragging
                    self.drag_offset = Vec2.new(point.x - x, point.y - y)
                    self.press_start_bounds = Rect.new(x, y, width, height)

                    # Trigger render to remove panel from main cache
                    mark_needs_render
                end
            end
        end

        # Mouse move - update position if dragging, or size if resizing. The gesture goes on as the panel's act, through
        # the gate: a panel disabled mid-drag (a rebuild carries the gesture) moves no further; its release still ends it.
        # The gesture writes the geometry plainly: the panel lays itself out once a frame however many moves came (the
        # flush coalesces) - a move at the same size takes its children's skip path and composites its layer elsewhere
        # (note_position_change), a resize lays its content out at the new size.
        def on_mouse_move(point : Vec2)
            act { follow_press(point) }
        end

        private def follow_press(point : Vec2) : Nil
            if interaction_mode == InteractionMode::Dragging
                # Update position
                new_x = point.x - drag_offset.x
                new_y = point.y - drag_offset.y

                # Constrain to the panel area (keep MIN_VISIBLE_MARGIN visible): the title bar never goes under the
                # menubar or the statusbar, which composite over panels - where it is drawn while dragging is
                # where it lands (relayout constrains to the same area)
                if window = find_window
                    area = window.panel_area_bounds
                    # Allow dragging left edge up to (width - MIN_VISIBLE_MARGIN) off-screen
                    min_x = area.x - width + MIN_VISIBLE_MARGIN
                    max_x = area.x + area.width - MIN_VISIBLE_MARGIN
                    # The title bar stays between the bars
                    min_y = area.y
                    max_y = area.y + area.height - title_bar_height

                    new_x = new_x.clamp(min_x, max_x)
                    new_y = new_y.clamp(min_y, max_y)
                end
                set_geometry(new_x, new_y, width, height)
                self.user_moved_x = true if !user_moved_x && x != press_start_bounds.x
                self.user_moved_y = true if !user_moved_y && y != press_start_bounds.y
            elsif interaction_mode == InteractionMode::Resizing
                # Each axis on its own (resize_axis), then one write. A resize floor is `{x, min}.max`: unbounded above.
                rsb = press_start_bounds
                min_h = panel_min_height # cached content floor (recomputed only on structural relayout)
                min_w = panel_min_width  # the width dual (cached; the resize fast-path reads it)
                edge = resize_edge
                new_x, new_width = resize_axis(edge.left?, edge.right?, rsb.x, rsb.width, point.x - resize_start_pos.x, min_w, x, width)
                new_y, new_height = resize_axis(edge.top?, edge.bottom?, rsb.y, rsb.height, point.y - resize_start_pos.y, min_h, y, height)
                # On the layout grid BY EDGES: a left or top resize keeps the opposite edge exactly where it was
                left = Fixed.snap_f(new_x)
                top = Fixed.snap_f(new_y)
                set_geometry(left, top, Fixed.snap_f(new_x + new_width) - left, Fixed.snap_f(new_y + new_height) - top)

                self.user_sized = true if !user_sized && width != rsb.width
                self.user_moved_x = true if !user_moved_x && x != rsb.x # the left edge moves the panel
                self.user_moved_y = true if !user_moved_y && y != rsb.y # so does the top
            end
        end

        # One axis of a resize by `delta` from the press (`start`, `extent`: the axis of the bounds at the press): the
        # near side (left, top) changes the size and moves the origin by as much, so the far edge stays; the far side
        # changes the size only; neither leaves the axis as it is (`pos`, `size`). Answers {origin, size}.
        private def resize_axis(near : Bool, far : Bool, start : Float64, extent : Float64, delta : Float64,
                                floor : Float64, pos : Float64, size : Float64) : {Float64, Float64}
            if near
                size = {extent - delta, floor}.max
                {start + (extent - size), size}
            elsif far
                {pos, {extent + delta, floor}.max}
            else
                {pos, size}
            end
        end

        # Mouse up - stop dragging or resizing
        def on_mouse_up(point : Vec2, button : MouseButton = MouseButton::Left)
            # The settle reads the mode: the release settles the panel (its own layout, this frame). The layer's damage
            # repaint clears where widgets moved or left, so a resize leaves no ghost pixels.
            self.interaction_mode = InteractionMode::Idle
            self.resize_edge = ResizeEdge::None
        end

        # Set callback invoked when panel is closed
        def on_closed(&block : -> Nil)
            @on_closed_callback = block
        end

        # Close this panel (hides it)
        def close
            if callback = @on_closed_callback
                callback.call
            else
                self.closed = true  # write → setter: what the panel paints, never its size (nothing to lay out)
                # Trigger app rebuild to update dynamic content (e.g., panel counts)
                Widget.app?.try(&.request_rebuild)
            end
        end

        # Open/show this panel
        def open
            self.closed = false  # write → setter
            # Trigger app rebuild to update dynamic content (e.g., panel counts)
            Widget.app?.try(&.request_rebuild)
        end

        # Toggle panel open/closed
        def toggle
            self.closed = !closed  # write → setter (RHS read via getter)
            # Trigger app rebuild to update dynamic content (e.g., panel counts)
            Widget.app?.try(&.request_rebuild)
        end

        # Maximize panel to fill window bounds
        def maximize(window_bounds : Rect)
            return if maximized

            # Store current bounds for restore
            self.pre_maximize_bounds = Rect.new(x, y, width, height)  # write → setter

            # Set to window bounds
            set_geometry(window_bounds.x, window_bounds.y, window_bounds.width, window_bounds.height) # not an ask
            self.maximized = true
        end

        # Restore panel to pre-maximize bounds
        def restore
            return unless maximized

            # not the setters: not an ask (an unmoved or unsized panel re-derives it)
            pmb = pre_maximize_bounds
            set_geometry(pmb.x, pmb.y, pmb.width, pmb.height)
            self.maximized = false
        end

        # Toggle maximize/restore state
        def toggle_maximize
            if maximized
                restore
            else
                # Need panel area bounds (excludes menubar) - find via parent chain
                if window = find_window
                    maximize(window.panel_area_bounds)
                end
            end
        end

        # Bring this panel to the front and hand it the keyboard - a raise at event time (a press, Ctrl+Tab). A
        # rebuild raises with raise_z alone: its instances are not laid out yet (App#settle_keyboard enters later).
        def bring_to_front
            raise_z
            Widget.focus_manager?.try &.enter(self)
        end

        # Send this panel behind its sibling panels - the mirror of raise_z (Ctrl+Shift+Tab).
        def send_to_back
            self.z_index = sibling_panels.min_of(&.z_index) - 10 # write → setter (re-orders the composite)
            mark_needs_render                                    # the title bar turns inactive
        end

        # No open sibling panel above this one.
        def in_front? : Bool
            sibling_panels.none? { |p| !p.closed && p.z_index > z_index }
        end

        # The WindowPanels beside this one under its parent, itself included.
        def sibling_panels : Array(WindowPanel)
            @parent.try(&.children.compact_map(&.as?(WindowPanel))) || [self]
        end

        # Bring this panel to the front (highest z-index among its sibling panels), z only
        def raise_z
            return unless parent = @parent

            panels = sibling_panels

            max_z = panels.map(&.z_index).max? || 0

            # Find the old topmost panel (if any) to mark it for re-render
            old_topmost = panels.find { |p| p != self && p.z_index == max_z }

            new_z = max_z + 10
            if z_index != new_z
                self.z_index = new_z # write → setter (re-orders the composite)
                # Mark for render (the title bar shows the active state)
                mark_needs_render
                # What the panel holds repaints (blank content after a click otherwise - Issue A+B)
                @content.notify_layer_owners_raised

                # The old topmost panel repaints its title bar as inactive
                old_topmost.try(&.mark_needs_render)
            end
        end

        # Override mark_needs_render to also mark Chrome child
        # This ensures titlebar color updates immediately when z-order changes
        def mark_needs_render : Nil
            super  # Mark self for render
            @chrome.mark_needs_render if @chrome  # Also mark Chrome (titlebar) for re-render
        end

        # The close button, in the panel's parent space (where x and y are). Public: Chrome hit-tests it and the
        # test Driver presses it.
        def close_button_rect : Rect
            title_button_rect(1, Vec2.new(x, y))
        end

        # The maximize button, left of the close button, in the same space.
        def maximize_button_rect : Rect
            title_button_rect(2, Vec2.new(x, y))
        end

        # The title bar's `slot`-th button from the right (1: close, 2: maximize), vertically centred, its x and y
        # counted from `origin` (the panel's own: the parent space; the chrome's: zero)
        protected def title_button_rect(slot : Int32, origin : Vec2) : Rect
            btn_size = close_button_size
            btn_padding = close_button_padding
            btn_x = origin.x + width - (btn_size * slot) - (btn_padding * slot)
            Rect.new(btn_x, origin.y + (title_bar_height - btn_size) / 2.0, btn_size, btn_size)
        end

        # Detect which resize edge/corner is at the given point
        def get_resize_edge(point : Vec2) : ResizeEdge
            return ResizeEdge::None unless resizable

            # Inside the panel: half-open, as every point test (Rect#contains_point)
            return ResizeEdge::None unless Rect.new(x, y, width, height).contains_point(point)

            # The handle is the RESIZE_HANDLE_SIZE units inside each edge: [x, x+8) on the left, [x+w-8, x+w) on the
            # right - at whole-pixel edges the columns x .. x+7 and x+w-8 .. x+w-1, the last the panel paints. A corner
            # is both its edges.
            handle_side(point.y, y, height, ResizeEdge::Top, ResizeEdge::Bottom) |
                handle_side(point.x, x, width, ResizeEdge::Left, ResizeEdge::Right)
        end

        # The handle on one axis at `pos`: the near side's (`start` + RESIZE_HANDLE_SIZE, open), the far side's (the
        # last RESIZE_HANDLE_SIZE units to `start + extent`), or None. Where the two overlap (a panel under 16 units)
        # the near side wins: top over bottom, left over right.
        private def handle_side(pos : Float64, start : Float64, extent : Float64, near : ResizeEdge, far : ResizeEdge) : ResizeEdge
            return near if pos - start < RESIZE_HANDLE_SIZE
            (start + extent) - pos <= RESIZE_HANDLE_SIZE ? far : ResizeEdge::None
        end

        # Programmatic movement API (for testing and animation)
        # Moves panel to absolute position. An app move: through the x and y setters, so the new position is the
        # panel's ask (kept inside the window like the build's x:/y:) - the panel lays itself out there
        def move_to(new_x : Float64, new_y : Float64)
            self.x = new_x
            self.y = new_y
        end

        # Moves panel by relative offset and updates child positions
        def move_by(dx : Float64, dy : Float64)
            move_to(x + dx, y + dy)
        end

        # Check if panel is being dragged
        def dragging? : Bool
            interaction_mode == InteractionMode::Dragging
        end

        # Debug getters for resize state (to diagnose reconciliation issues) are now
        # provided by the reactive_property macros (press_start_bounds / resize_edge /
        # resize_start_pos) — the hand-written duplicates were removed.

        # Check if this panel is topmost (highest z_index) among siblings
        def topmost? : Bool
            return true unless parent = @parent

            # Get all WindowPanel siblings (including self)
            panels = parent.children
                .select { |child| child.is_a?(WindowPanel) && !child.as(WindowPanel).closed }
                .map(&.as(WindowPanel))

            return true if panels.empty?

            max_z = panels.map(&.z_index).max
            z_index == max_z
        end

        # Concise inspect for readable spec output (prevents 80MB dumps)
        def inspect(io : IO)
            io << "WindowPanel(id=#{@id.inspect}, \"#{title}\", x=#{x}, y=#{y}, w=#{width}, h=#{height}, z=#{z_index})"
        end
    end
end
