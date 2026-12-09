require "../core/widget"
require "../core/types"
require "../core/layer"
require "../core/layer_owner"
require "../core/overlay"
require "../dsl/primitive_builder"
require "./popup_placement"

module CrymbleUI
    # Popup widget - A floating container without chrome
    #
    # Similar to WindowPanel but simpler:
    # - No title bar, dragging, or resizing
    # - Absolute positioning
    # - Auto-sizes to content if width/height not specified
    # - Used for dropdowns, tooltips, context menus
    #
    # ## Usage
    #
    # ```crystal
    # popup(x: 100.0, y: 50.0, width: 200.0) do
    #   menu_item("Copy") { copy() }
    #   menu_item("Paste") { paste() }
    # end
    # ```
    class Popup < Widget
        include PrimitiveBuilder
        include LayerOwner

        # Global registry of all Popup instances — mirrors Layer.@@all_layers (layer.cr) and
        # WindowPanel.@@all_panels (window_panel.cr). Turns find_all_popups from an O(total-widget)
        # tree walk into an O(#popups × depth) registry scan (widget_in_tree? walks owner→root).
        #
        # Register/unregister/iterate ONLY via the explicit `Popup.`-qualified class methods below
        # (never a bare `@@all_popups << self` from an instance method) — Crystal class variables
        # are per-CLASS, not shared with subtypes: ComboBoxPopup < Popup would otherwise scatter
        # its own separate copy of @@all_popups, and Popup.@@all_popups would miss every dropdown.
        @@all_popups = Set(Popup).new

        def self.register(popup : Popup) : Nil
            @@all_popups << popup
        end

        def self.unregister(popup : Popup) : Nil
            @@all_popups.delete(popup)
        end

        # All registered popups reachable from root. Bumps popup_walk_visits once per registry
        # entry checked (perf-audit parity with the O(total-widget) walk this replaces — now
        # O(#popups), not O(content)).
        def self.all_in_tree(root : Widget) : Array(Popup)
            @@all_popups.select do |popup|
                Widget::Counters.popup_walk_visits &+= 1
                popup.widget_in_tree?(root)
            end
        end

        # Drop popups no longer reachable from root. Set#delete only — a Popup owns no GPU
        # backend to dispose (unlike Layer.cleanup_orphaned_layers); its @internal_layer is
        # cleaned up separately by the Layer registry.
        def self.cleanup_orphaned(root : Widget) : Nil
            @@all_popups.reject! { |popup| !popup.widget_in_tree?(root) }
        end

        # Clear the registry (test isolation between specs).
        def self.clear_registry : Nil
            @@all_popups.clear
        end

        # Layout constants
        MIN_AUTO_WIDTH = 120.0       # Minimum width when auto-sizing with no children
        BORDER_MARGIN = 1.0          # Margin for border stroke rendering

        reactive_property width : Float64? = nil  # nil = auto-size to content
        reactive_property height : Float64? = nil # nil = auto-size to content

        # Where the popup was asked to open (window space; the DSL's x:, y:, a context menu's point), or
        # nil: then it goes where it is laid out. Set by coordinate; 0, 0 is a target like any other. Its layout
        # places by it: a new target re-lays it out.
        reactive_property target : Vec2? = nil

        def target_x : Float64
            target.try(&.x) || 0.0
        end

        def target_y : Float64
            target.try(&.y) || 0.0
        end

        def target_x=(value : Float64)
            self.target = Vec2.new(value, target_y)
        end

        def target_y=(value : Float64)
            self.target = Vec2.new(target_x, value)
        end

        # Visual properties
        theme_property background_color, popup_background
        theme_property border_color, popup_border
        reactive_property padding : Float64 = 0.0

        # Z-ordering among the overlays (higher = on top)
        getter z_index : Int32

        def z_index=(@z_index : Int32)
            Layer.reorder!
        end

        # A popup is an overlay: it (and its descendants) composite above the whole tree, by z
        # (Layer.composite_order asks this polymorphically, not via is_a?(Popup)).
        def composites_as_overlay? : Bool
            true
        end

        def compositing_z_index : Int32
            z_index
        end

        # @internal_layer provided by LayerOwner mixin

        # The widget this popup drops from - a combo's box, a menu's label - or nil: a targeted popup (`target`) or
        # one laid out where its parent puts it. An anchored popup is one of its window's overlays (refused in the
        # tree: placed_position); it places itself from its anchor on every layout and follows it when it moves
        # (follow_anchor); it lives while its anchor is in its window, acts and is in view (Window#follow_anchors), and
        # however it closes its anchor is told (Widget#popup_closing). A reader that needs the host asks for it by type
        # (`anchor.as?(Menu)`). It is this popup's next link (acts_within): never inside the popup.
        getter anchor : Widget?

        def anchor=(anchor : Widget?) : Nil
            return if anchor.same?(@anchor)
            # no link closes a chain (Widget#refuse_cycle): its next link (the anchor, else its parent) is not inside it
            if (next_link = anchor || parent) && next_link.within?(self)
                raise ArgumentError.new("#{one_list_name} cannot drop from #{next_link.one_list_name}: " \
                                        "it is inside it (a cycle)")
            end
            anchor.try &.note_linked_to
            was_live = live_moves? && in_live_tree?
            @anchor = anchor
            chain_moved # its chain is another one now (acts?)
            return unless live_moves?
            # what it shows comes into the live tree with it, or goes (an anchor is a way in and out, as an add is)
            live = in_live_tree?
            join_live_tree if live && !was_live
            leave_live_tree if was_live && !live
        end

        # A popup's acts are its anchor's (a combo list's picks are its box's, a dropdown's items its menu's): the
        # anchor is its chain's next link (Widget#acts?), else its parent - the window it lies in
        def acts_within : Widget?
            @anchor || parent
        end

        # Its next act link under `parent` (Widget#refuse_cycle): its anchor, else that parent - as acts_within
        protected def act_link_under(parent : Widget) : Widget?
            @anchor || parent
        end

        # Callback for click-outside-to-close behavior
        property on_click_outside_callback : Proc(Nil)?

        # Called when user clicks outside this popup's bounds
        def on_click_outside
            @on_click_outside_callback.try(&.call)
        end

        def initialize(
            width : Float64? = nil,
            height : Float64? = nil,
            background_color : Color? = nil,
            border_color : Color? = nil,
            padding : Float64 = 0.0,
            @z_index : Int32 = 1000,  # High z-index for popups
            id : String? = nil
        )
            @width = Source(Float64?).new(width)
            @height = Source(Float64?).new(height)
            @padding.set(padding)
            @background_color = background_color
            @border_color = border_color
            super(id: id)
            # The compositing layer is created LAZILY on first perform_layout (not here) so a
            # reconcile reuses the carried layer (the own-layer rule) — mirroring ScrollView/VirtualMatrix.
            # Register in the global popup registry (qualified — see the class-var caveat above).
            Popup.register(self)
        end

        # A popup that leaves for good (its overlay closed - remove_overlay disposes it -, a rebuild left it out, its
        # root was replaced) leaves the registry with it: a menu makes a new Popup at every open, and a closed one kept
        # here would stay alive and lengthen every find_all_popups walk, several a frame, until the next rebuild
        def leaving_for_good : Nil
            Popup.unregister(self)
        end

        # layer getter provided by LayerOwner mixin

        # Lazily create the compositing layer on first layout, then reuse it — carried across
        # reconciles via @[Reconcile]. Both Popup#perform_layout and the ComboBoxPopup override
        # (which does its own layout but shares the layer) call this, so the creation lives once.
        protected def ensure_layer : Layer
            @internal_layer ||= Layer.new("popup_#{id}", Rect.zero, background_color: self.background_color, owner_widget: self)
        end

        # Pull-based layer bounds (content space): expand absolute_bounds by border margin
        def compute_bounds_for_layer(layer : Layer) : Rect
            abs = absolute_bounds
            Rect.new(
                abs.x - BORDER_MARGIN,
                abs.y - BORDER_MARGIN,
                abs.width + BORDER_MARGIN * 2,
                abs.height + BORDER_MARGIN * 2
            )
        end

        # Pull-based layer background: the popup layer clears to the LIVE popup background so a
        # Theme.set recolors it without a rebuild. background_color is the live getter (override-or-theme).
        def compute_background_for_layer(layer : Layer) : Color?
            background_color
        end

        # Override label for path_id generation
        def label : String?
            "popup"
        end

        # The walk's plan: the popup's size, the children's width, each child's height at it, the padding read.
        # ONE computation: measure keeps it (KeptPlans) and perform_layout stacks the children by the plan measure
        # kept - what it reads is read in measure.
        private record PopupPlan, size : Size, inner : Float64, heights : Array(Float64), padding : Float64

        kept_plans plans : PopupPlan

        # Its size - auto-sized to its children where width/height is not specified. A popup is not limited by
        # the area it is offered: measure is the size perform_layout gives whatever the constraints.
        def perform_measure(constraints : BoxConstraints) : Size
            @plans.fetch(plan_key(constraints)) { popup_plan }.size
        end

        # The ONE walk of measure and layout. The children are stacked at the width layout gives them - the
        # explicit width less the padding, else the widest natural width (each asked unbounded) - and each is as
        # tall as it measures at that width, TIGHT across, unbounded down (no cap: a child taller than the window
        # gets its height; a long list scrolls in a scroll_view with a height).
        private def popup_plan : PopupPlan
            w = width
            h = height
            pad = padding
            pad2 = pad * 2
            heights = [] of Float64
            inner = if w
                        {w - pad2, 0.0}.max
                    else
                        widest = 0.0
                        @children.each { |child| widest = {widest, child.measure(BoxConstraints.new).width}.max }
                        widest == 0.0 ? MIN_AUTO_WIDTH : widest # nothing to size to: a minimum width
                    end
            total_height = 0.0
            at_width = BoxConstraints.new(min_width: inner, max_width: inner, min_height: 0.0, max_height: Float64::INFINITY)
            @children.each do |child|
                child_height = child.measure(at_width).height
                heights << child_height
                total_height += child_height
            end
            PopupPlan.new(Size.new(w || inner + pad2, h || total_height + pad2), inner, heights, pad)
        end

        # Layout popup and children
        def perform_layout(constraints : BoxConstraints, position : Vec2)
            size = measure(constraints)
            plan = @plans.for_layout(plan_key(constraints))
            inner = plan.inner
            heights = plan.heights
            @bounds = Rect.new(placed_position(size, position), size)

            layer = ensure_layer
            # Populate layer.widgets (popup first for background, then children)
            layer.widgets.clear
            layer.widgets << self  # Popup renders background first

            # The children stacked inside the popup (relative to it, not the window), each laid out at the width and
            # the height the walk measured it at
            child_y = plan.padding
            @children.each_with_index do |child, i|
                child.layout(BoxConstraints.tight(Size.new(inner, heights[i])), Vec2.new(plan.padding, child_y))
                child_y += child.bounds.height
            end

            # Don't add children to layer.widgets - they're already rendered recursively
            # when popup is rendered (see layer_renderer.cr render_widget_to_backend)
            # Adding them here causes double-rendering (visible as "bold" text)
        end

        # Where this popup goes at `size`, relative to its parent's content origin - inside its window whenever it fits
        # there, else clamped into it (PopupPlacement). Every popup lies in a window: a window's overlay, or a child in
        # its tree (asserted - a popup laid out in no window, or in an app whose root is no Window, has nowhere to lie);
        # an anchored one is an overlay (asserted: the window's close rule walks its overlays).
        # A popup is drawn where it is laid out - nothing above it shifts it (enclosing_scroll stops at it) - so its
        # window-space place less its parent's origin is its position. Anchored: dropped from its anchor
        # (PopupPlacement.place), which is in its window. Targeted (`target`, window space): at its target,
        # clamped into where its parent is DRAWN (a context menu opened near the right edge was having its right column
        # clipped), then into its window - last, so the window wins over a parent narrower than the popup. Neither:
        # where it is laid out, as painted (its position less its parent's own shift), clamped into its window.
        protected def placed_position(size : Size, position : Vec2, anchor_rect : Rect? = nil) : Vec2
            window = find_window.not_nil!("#{self.class.name} laid out in no window: a popup lies in a window (an overlay, or in its tree)")
            area = PopupPlacement.area(window)
            parent = @parent.not_nil! # in a window: an overlay's parent is the window, an in-tree popup's its container
            origin = parent.absolute_bounds.position
            place = if anchor = @anchor
                assert(parent.same?(window), "#{one_list_name} is anchored but lies in #{parent.one_list_name}: an anchored popup lies in a window's overlays (Window#add_overlay)")
                assert(anchor.widget_in_tree?(window), "popup anchored to #{anchor.class.name}, which left its window")
                PopupPlacement.place(anchor_rect || PopupPlacement.anchor_rect(anchor), size, area)
            elsif target = self.target
                PopupPlacement.clamp_into(PopupPlacement.clamp_into(target, size, parent.viewport_bounds), size, area)
            else
                shift = parent.enclosing_scroll
                PopupPlacement.clamp_into(Vec2.new(origin.x + position.x - shift.x, origin.y + position.y - shift.y), size, area)
            end
            Vec2.new(place.x - origin.x, place.y - origin.y)
        end

        # Re-place this popup from its anchor, at its size, when the anchor may have moved without this popup being
        # laid out: a scroll moved it (Window#follow_anchors, every frame) or its host was laid out outside the
        # window's pass (a grid's cell in the grid's flush: the host's perform_layout calls this). A move only. The
        # popup owns its layer and its children paint there, so the move is its layer's composite position - the
        # layer's position_rev tells the render trigger, as a panel drag does.
        # `anchor_rect`: the anchor's rect when the caller read it already (Window#follow_anchors), else read here.
        def follow_anchor(anchor_rect : Rect? = nil) : Nil
            return unless @anchor
            to = placed_position(@bounds.size, @bounds.position, anchor_rect)
            return if to == @bounds.position
            @bounds = Rect.new(to, @bounds.size)
            @internal_layer.try(&.bump_position_rev)
        end

        # Generate primitives for rendering
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        # The popup paints NOTHING under its children. Its background comes
        # solely from the LAYER CLEAR (compute_background_for_layer → background_color):
        # every damage rect is cleared to it before the children repaint there.
        # The border is drawn as a FOREGROUND (after children, at the edges only), so it
        # never overlaps the interior where children live.
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            [] of DrawPrimitive
        end

        def has_foreground? : Bool
            true
        end

        def foreground_primitives : Array(DrawPrimitive)
            local_bounds = Rect.new(0.0, 0.0, @bounds.width, @bounds.height)
            primitives do
                draw_rect(local_bounds, border_color)
            end
        end

    end
end
