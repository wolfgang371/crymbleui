require "../dsl/primitive_builder"
require "../core/layer"
require "../core/composite_order"

module CrymbleUI
    # Window widget - container that defines window properties
    # This is a declarative representation of the window, not the actual SFML window
    class Window < Widget
        include PrimitiveBuilder

        # Shared layout constant for content padding (same as WindowPanel)
        CONTENT_PADDING = 8.0

        # The title the window shows (drawn outside the frame, LayerRenderer#title_to_apply): a changed write moves
        # title_rev, which the frame trigger folds in (Layer.frame_aggregate_rev) - the next frame shows it; an equal
        # write moves nothing
        reactive_property title : String
        # The size it is asked to open at - what its measure answers on an unbounded axis
        reactive_property width : Int32
        reactive_property height : Int32
        # Whether the user may resize the OS window (its resize border and maximize button). Read once, when the window
        # opens (CrymbleUI.run): the window's style is fixed at creation, so a rebuild that changes it changes nothing on
        # screen - like width and height. The browser has no OS window: there it has no effect.
        getter resizable : Bool

        # Root layer for non-layered widgets (text, buttons, etc.)
        getter root_layer : Layer?

        # Overlay registry for dynamic popups, tooltips, modals
        # Overlays are NOT part of DSL tree - they persist across rebuilds
        # and are auto-migrated during reconciliation
        @overlays : Array(Widget) = [] of Widget

        # The overlay list's version (an overlay added or removed): the layer recollection's trigger, and what the
        # overlay host's layout reads with the list - so an overlay opened or closed lays the host out this frame,
        # never the window
        reactive_property overlay_version : Int32 = 0, setter: :private

        # What lays the overlays out (OverlayHost): made at the first layout, linked to the window, listed nowhere -
        # and carried with the overlays to a rebuild's successor window (copy_state_from)
        @overlay_host : OverlayHost? = nil

        # The title's version: moved by each changed write of it
        def title_rev : UInt64
            @title.version
        end

        def overlays : Array(Widget)
            overlay_version # read with the list: a change re-lays out whoever lays them out
            @overlays
        end

        def initialize(title : String, width : Int32, height : Int32, id : String? = nil, @resizable : Bool = true)
            @title = Source(String).new(title)
            @width = Source(Int32).new(width)
            @height = Source(Int32).new(height)
            super(id: id)
        end

        # A Window is a root: it takes no parent (an add, another window's overlay). Its overlays are the app's - App
        # runs their close rule (follow_anchors), their clicks and their hit test from the root it holds - so a window
        # anywhere else would hold popups no rule reaches.
        protected def parent=(parent : Widget?)
            return super unless parent
            raise ArgumentError.new("#{one_list_name} cannot be linked to #{parent.one_list_name}: a Window is a root")
        end

        # The window's own menubar and statusbar composite over every panel (by position: a panel's own menubar
        # stays in its panel).
        def ranks_children? : Bool
            true
        end

        def composite_rank(owner : Widget) : Int32
            owner.parent.same?(self) && !owner.docked_edge.none? ? 1 : 0
        end

        # Add overlay (popup, tooltip, modal) - separate from DSL children. A widget another parent lists leaves that
        # list (one list); an overlay is linked to the window and listed in @overlays, not in @children.
        def add_overlay(widget : Widget)
            was_live = live_moves? && widget.in_live_tree?
            detach_from_previous(widget)
            link_unlisted(widget)
            # what it shows is live now (an anchored popup was already, through its anchor; one anchored outside the live
            # tree is not)
            widget.join_live_tree if live_moves? && !was_live && widget.in_live_tree?
            @overlays << widget
            self.overlay_version = overlay_version &+ 1 # the overlay host lays it out (its own layout, no walk)
            mark_needs_render
        end

        # An overlay another parent takes (add_child, another window's add_overlay) leaves this window's list (one
        # list: Widget#detach_from_previous asks its previous parent to unlist it)
        protected def unlist(child : Widget) : Bool
            return super unless @overlays.delete(child)
            self.overlay_version = overlay_version &+ 1
            mark_needs_render
            true
        end

        # The window's subtree joins the live tree, its overlays with it (they are linked to it, unlisted)
        def join_live_subtree : Nil
            super
            @overlays.each(&.join_live_subtree)
        end

        # THE ONE CLOSE of an overlay - its host's (a combo's collapse, a menu's close), the window's rule
        # (follow_anchors), the app's, the window's own leave (release_own): a popup's anchor is told first
        # (Widget#popup_closing: a host drops its state, a menu takes its items back), then the overlay leaves the tree
        # for good - its layers retire (surfaces released, out of the registry) and its subtree is disposed (its Dynamic
        # content nodes captured theme/zoom and would leak there forever otherwise). Only an overlay of this window;
        # once (a second remove finds nothing).
        def remove_overlay(widget : Widget)
            return unless @overlays.delete(widget)
            self.overlay_version = overlay_version &+ 1
            mark_needs_render
            widget.as?(Popup).try { |popup| popup.anchor.try &.popup_closing(popup) }
            widget.leave_tree(terminal: true, from: self) if unlink(widget)
        end

        # The window leaves its tree (a replaced root, a released app): its overlays are its own - linked to it,
        # unlisted, so no walk of its children reaches them - and each is closed as any overlay is (remove_overlay).
        # One left open would stay registered, its anchor's host holding a list no tree shows. Each close is attempted
        # (CrymbleUI.attempt): a hook of the app's raising in one overlay leaves no other open; the first failure is
        # raised after the last.
        def release_own : Nil
            super
            failure = nil.as(Exception?)
            @overlays.dup.each do |overlay| # one an earlier close closed is skipped
                CrymbleUI.attempt { remove_overlay(overlay) }.try { |ex| failure ||= ex }
            end
            failure.try { |ex| raise ex }
        end

        # Notify overlays of click for click-outside-to-close behavior (App, on mouse_down): every popup the click is not
        # inside closes. A click inside a popup is inside every popup it drops from, through its anchors (a list opened
        # from a box in a context menu): the widget it lands on (hit_test) is read along its chain (Widget#within?).
        def notify_overlays_of_click(point : Vec2)
            return unless @overlays.any?(Popup) # nothing to close: no hit test (it walks the popups)
            hit = hit_test(point)
            close_popups_where { |popup| !hit.try(&.within?(popup)) }
        end

        # Close every open popup (Ctrl+Tab does, before it moves the keyboard to another panel)
        def close_popups : Nil
            close_popups_where { true }
        end

        private def close_popups_where(& : Popup -> Bool) : Nil
            # A copy: closing an overlay removes it from @overlays, and walking the live list then
            # skipped the next one - a click outside two open popups closed only the first.
            @overlays.dup.each do |overlay|
                overlay.on_click_outside if overlay.is_a?(Popup) && yield overlay
            end
        end

        # Auto-migrate overlays during reconciliation
        def copy_state_from(old : Widget)
            super
            return unless old.is_a?(Window)
            old_window = old.as(Window)

            # Defensive: reconcile never pairs a widget kept across builds (TestApp's same root) with itself
            return if old_window.same?(self)

            # Migrate all overlays from old Window to new Window. An anchored one goes on from its anchor's successor
            # (App#carry_popups, after the reconcile); one whose anchor the rebuild leaves out is closed with the old
            # tree (its host's leave: PopupHost / Menu#leave_live_own; else the window's rule, follow_anchors).
            had_own = !@overlays.empty?
            old_window.overlays.each do |overlay|
                link_unlisted(overlay)
                @overlays << overlay
            end
            old_window.overlays.clear
            # The list goes on, and with it its version and the host that lays it out: the host's layout read that
            # version, so the carried Source still tells it of every change to the list - a rebuild lays no host out
            # anew. An overlay this window got before the carry (its build opened one) is a change to the list.
            @overlay_version, host = old_window.hand_on_overlay_state
            self.overlay_version = overlay_version &+ 1 if had_own
            if host
                host.window = self
                link_unlisted(host)
                @overlay_host = host
            end
        end

        # The overlay list's version and its host, handed on to a rebuild's successor (copy_state_from): this window
        # keeps a version of its own and no host - the two share nothing after the carry
        protected def hand_on_overlay_state : {Source(Int32), OverlayHost?}
            state = {@overlay_version, @overlay_host}
            @overlay_version = Source(Int32).new(0)
            @overlay_host = nil
            state
        end

        # The constraints the overlay pass lays every overlay out with (perform_layout) - a host that lays its popup out
        # at once (a combo's open) uses them too, so the size it places is the size drawn
        def overlay_constraints : BoxConstraints
            BoxConstraints.loose(@bounds.size)
        end

        # THE CLOSE RULE: an anchored popup - one of this window's overlays (Popup#placed_position refuses one in the
        # tree) - lives exactly while its anchor is in this window's tree, acts (Widget#acts?: it and its chain enabled
        # and shown) and some of it is in view (visible_bounds). Checked once a frame, after the layout
        # (App#prepare_layout: a scroll moves an anchor without a layout), where a living one follows its anchor
        # (Popup#follow_anchor); one that dies is closed as any overlay is (remove_overlay: its anchor is told) before
        # the frame renders - never inside a layout (the overlay pass only skips a popup whose anchor left: it has
        # nowhere to drop from). A host's own leave closes its popup at once (PopupHost / Menu#leave_live_own).
        # O(#overlays x depth); it allocates only when one closes (closed after the walk: a close changes the list).
        def follow_anchors : Nil
            dead = nil
            @overlays.each do |overlay|
                next unless (popup = overlay.as?(Popup)) && (anchor = popup.anchor)
                rect = PopupPlacement.anchor_rect(anchor) # read once, for both
                if anchor_lives?(anchor, rect)
                    popup.follow_anchor(rect) # a move only: the list holds
                else
                    (dead ||= [] of Widget) << overlay
                end
            end
            dead.try &.each { |overlay| remove_overlay(overlay) }
        end

        # THE CLOSE RULE's test (follow_anchors); `rect`: the anchor's viewport rect
        private def anchor_lives?(anchor : Widget, rect : Rect) : Bool
            anchor.widget_in_tree?(self) && anchor.acts? && !anchor.visible_bounds(rect).nil?
        end

        # Whether `overlay` is a popup whose anchor left this window's tree - its OverlayHost does not lay it out (it has
        # nowhere to drop from); follow_anchors closes it
        def anchor_left?(overlay : Widget) : Bool
            !!overlay.as?(Popup).try(&.anchor).try { |anchor| !anchor.widget_in_tree?(self) }
        end

        # Window always fills the ENTIRE available space (the actual window size): the max of its constraints,
        # its asked size (width / height) on an unbounded axis
        def perform_measure(constraints : BoxConstraints) : Size
            Size.new(constraints.max_width.finite? ? constraints.max_width : width.to_f64,
                constraints.max_height.finite? ? constraints.max_height : height.to_f64)
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
            size = measure(constraints)
            width = size.width
            height = size.height
            @bounds = Rect.new(position, size)

            # The root layer for content widgets (z-index 0, below panels): made at the first layout, never in the
            # constructor - a rebuild's successor takes its predecessor's (the own-layer rule), buffer and record
            # with it. Populated with content widgets (not panels/menubar) below.
            root = (@root_layer ||= Layer.new("__window_content_#{id}", Rect.zero, z_index: 0, owner_widget: self))
            root.widgets.clear

            # Separate children into menubar, statusbar, layered widgets, and content
            menubar = children.find(&.docked_edge.top?)
            statusbar = children.find(&.docked_edge.bottom?)
            # Self-positioned own-layer widgets (WindowPanel, LayerBox, Popup) answer compositing_z_index
            # and render in their own layers. Ask the capability polymorphically instead of the
            # `layer != nil` proxy — that proxy is FRAME-DEPENDENT now the owners create their
            # layer lazily (nil frame-1 → content, non-nil frame-2 → layered); compositing_z_index
            # is stable from construction. The docked bars don't declare it, so the select needs
            # no bar exclusion (redundant); the reject DOES (they'd fall into content).
            layered = children.select { |c| c.responds_to?(:compositing_z_index) }
            # Content widgets render in root layer (exclude the docked bars — they own their layout)
            content = children.reject { |c| !c.docked_edge.none? || c.responds_to?(:compositing_z_index) }

            # Layout menubar at top if present (flush with window top, no padding above)
            content_y_offset = 0.0
            if mb = menubar
                menubar_constraints = BoxConstraints.tight(Size.new(width, mb.measure(constraints).height))
                # Pass relative position (relative to window, which is at 0,0)
                mb.layout(menubar_constraints, Vec2.new(0.0, 0.0))
                content_y_offset = mb.bounds.height
                # Add CONTENT_PADDING BELOW MenuBar (before content)
                content_y_offset += CONTENT_PADDING
            else
                # No MenuBar: add CONTENT_PADDING at top
                content_y_offset = CONTENT_PADDING
            end

            # Layout main content below menubar (with padding on all sides)
            # Always apply CONTENT_PADDING for consistent visual design
            content_x = CONTENT_PADDING
            content_width = width - (CONTENT_PADDING * 2)
            content_height = height - content_y_offset - CONTENT_PADDING  # Bottom padding

            # Layout statusbar at bottom if present (flush with window bottom, no padding below)
            if sb = statusbar
                statusbar_constraints = BoxConstraints.new(
                    min_width: width, max_width: width,
                    min_height: 0.0, max_height: content_height
                )
                sb_size = sb.measure(statusbar_constraints)
                # Position at bottom of window
                sb.layout(statusbar_constraints, Vec2.new(0.0, height - sb_size.height))
                # Reduce content area - keep padding between content and statusbar
                content_height = height - content_y_offset - sb_size.height - CONTENT_PADDING
            end

            # Stack content widgets vertically (auto-stack behavior)
            # Special case: single child fills full height (common case: vstack/hstack)
            if content.size == 1
                # Single child gets full available space
                child_constraints = BoxConstraints.tight(Size.new(content_width, content_height))
                content.first.layout(child_constraints, Vec2.new(content_x, content_y_offset))
            else
                # Multiple children auto-stack vertically
                current_y = content_y_offset
                content.each do |child|
                    child_constraints = BoxConstraints.new(
                        min_width: 0.0,  # Allow widgets their natural width
                        max_width: content_width,  # But constrain to window width
                        min_height: 0.0,
                        max_height: content_height - (current_y - content_y_offset)
                    )
                    child.layout(child_constraints, Vec2.new(content_x, current_y))
                    current_y += child.bounds.height
                end
            end

            # Add content widgets to root layer (statusbar has its own layer)
            if root = @root_layer
                content.each { |child| root.widgets << child }
            end

            # Layered widgets (WindowPanel, LayerBox, Popup) place themselves: each is laid out once, LOOSE in the
            # panel area (between the bars) at the area's origin, and resolves its size and its place inside it in
            # its own layout - nothing fits it afterwards.
            area = panel_area_bounds
            layered.each(&.layout_layered(area))

            # The overlays (popups, tooltips, modals): laid out by the host, tight to the window - which uses no
            # overlay's size, so an overlay opened or closed re-lays out the host alone
            host = (@overlay_host ||= OverlayHost.new(self).tap { |h| link_unlisted(h) })
            host.layout(BoxConstraints.tight(size), Vec2.zero)
        end

        # Generate primitives for rendering - Window is just a container
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            # Window doesn't render anything - children render themselves
            [] of DrawPrimitive
        end

        # A click lands where things are drawn: the Window's overlays, then popups in the tree, then the children
        # - each front to back, the reverse of their composite order (Layer.composite_order).
        def hit_test(point : Vec2) : Widget?
            return nil unless absolute_bounds.contains_point(point)
            opened = @overlays.compact_map(&.as?(Popup))
            opened.each_with_index.to_a.sort_by! { |(p, i)| {p.z_index, i} }
                .reverse_each { |(popup, _)| popup.hit_test(point).try { |hit| return hit } }
            find_all_popups.reject { |p| @overlays.includes?(p) }.sort_by! { |p| {p.z_index, tree_path(p)} }
                .reverse_each { |popup| popup.hit_test(point).try { |hit| return hit } }
            children_in_hit_order { |child| child.hit_test(point).try { |hit| return hit } }
            self
        end

        # Where `widget` sits in this window's tree: the child index at each level (tree order compares these
        # as the composite order's walk visits them).
        private def tree_path(widget : Widget) : Array(Int32)
            path = [] of Int32
            node = widget
            while (parent = node.parent) && !node.same?(self)
                path.unshift(parent.children.index(node) || -1)
                node = parent
            end
            path
        end

        # Every layer of this window's tree, in composite order (back to front) - the renderer's order
        def collect_all_layers : Array(Layer)
            Layer.composite_order(self)
        end

        # Get bounds for the panel area (excludes menubar at the top AND
        # statusbar at the bottom). Used for maximize / drag-constrain so
        # panels never cover either system surface. Without the statusbar
        # exclusion, maximizing a panel filled to the very bottom of the
        # window and the statusbar disappeared underneath.
        # Before the window's first layout it answers what that layout gives at the size the window asks for (an
        # app placing panels during its first build has nothing else to measure); the first layout may override
        # that size - a renderer of another size. A window laid out at 0x0 answers its asked size too.
        def panel_area_bounds : Rect
            frame = laid_out? ? @bounds : Rect.new(0.0, 0.0, width.to_f64, height.to_f64)
            top = frame.y + bar_height(children.find(&.docked_edge.top?))
            bottom = frame.y + frame.height - bar_height(children.find(&.docked_edge.bottom?))
            Rect.new(frame.x, top, frame.width, bottom - top)
        end

        # A bar's laid-out height, or before the first layout its own measure at the asked width (a StatusBar's text
        # measures 0 high while no font is installed).
        private def bar_height(bar : Widget?) : Float64
            return 0.0 unless bar
            return bar.bounds.height if laid_out?
            bar.measure(BoxConstraints.loose(Size.new(width.to_f64, height.to_f64))).height
        end

        # Expose root layer for widget state propagation
        # This allows child widgets to find and mark the root layer
        def layer : Layer?
            @root_layer
        end

        # Pull-based layer bounds: root layer = full window bounds
        def compute_bounds_for_layer(layer : Layer) : Rect
            @bounds
        end
    end

    # What lays a Window's overlays out (Flutter's Overlay): laid out tight to the window, it lays each overlay out
    # loose in the window where it is - a popup places itself (from its anchor, or at its target). Its layout reads the
    # overlay list, so an overlay added or removed re-lays out the host alone - the window uses no overlay's size and is not laid out.
    # Paints nothing and owns no layer; linked to its window, listed in no child list.
    class OverlayHost < Widget
        def initialize(@window : Window)
            super()
        end

        # The window it serves: a rebuild's successor window takes it on (Window#copy_state_from)
        protected setter window : Window

        def perform_measure(constraints : BoxConstraints) : Size
            constraints.constrain(Size.new(constraints.max_width, constraints.max_height))
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
            @bounds = Rect.new(position, measure(constraints))
            loose = BoxConstraints.loose(@bounds.size) # the window's overlay_constraints
            # Each overlay where it is: a popup places itself (Popup#placed_position: from its anchor, or at its target;
            # with neither, where it is, clamped into the window - a fixed point). A popup whose anchor left the tree is
            # not laid out - it has nowhere to drop from: the frame's rule closes it right after this layout
            # (Window#follow_anchors), never inside it (its anchor's hook is app code). A copy: an overlay's layout may
            # close another (a grid in it lets go of a cell whose list is open) - one closed meanwhile is no overlay
            # any more (remove_overlay unlinked it) and is not laid out.
            @window.overlays.dup.each do |overlay|
                next unless overlay.parent.same?(@window) && !@window.anchor_left?(overlay)
                overlay.layout(loose, overlay.bounds.position, parent_uses_size: false)
            end
        end

        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            [] of DrawPrimitive
        end
    end
end
