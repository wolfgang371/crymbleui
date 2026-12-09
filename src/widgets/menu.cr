require "../core/widget"
require "../core/types"
require "../core/font_scalable"
require "../core/overlay"
require "../dsl/primitive_builder"
require "./popup"

module CrymbleUI
    # Menu widget - top-level menu item in MenuBar that opens a dropdown
    #
    # ## Usage
    #
    # ```crystal
    # menu("File") do
    #   menu_item("New", "Ctrl+N") { new_file() }
    #   menu_item("Open", "Ctrl+O") { open_file() }
    # end
    # ```
    #
    class Menu < Widget
        include PrimitiveBuilder
        include FontScalable
        include Dismissable     # outside-click / ESC closes it

        # Border color (dynamic - must follow theme changes)

        # Dynamic default height (fallback when not constrained by menubar)
        def default_height : Float64
            FontSizing.calculate_size(font_scale) + 14.0
        end

        # Menu label — reactive so it re-renders on change.
        # NOTE: the accessor is `label_text` (not `label`); `def label` below is the
        # path_id label and intentionally returns the literal "menu".
        reactive_property label_text : String

        # Visual properties
        theme_property text_color, menu_text
        theme_property background_color, menu_background
        theme_property hover_color, menu_hover
        reactive_property padding : Float64

        # State (managed internally)
        reactive_property hovered : Bool = false

        # Preserve menu items across open/close cycles: while the menu is closed they are linked to it, unlisted - in its
        # tree and SHOWN THROUGH ITS LABEL (the menu shows its items: Widget#shows? is true for them, so their chords
        # are their clicks; a menu in a hidden page or a collapsed section hides them with itself), only their layers
        # retired while no dropdown draws them; what they hold for the tree leaves and comes back with the menu
        # (release_own / leave_live_own / join_live_own: a shown shortcut). While it is open they are its dropdown's
        # children, and the dropdown's chain is the menu (Popup#acts_within: its anchor)
        @menu_items : Array(Widget) = [] of Widget

        # Its dropdown while it is open - NOT a child (its window's overlay): a reference for closing. Not a layout
        # input: an open or a close lays out the dropdown (its window's OverlayHost), not the menu.
        getter current_popup : Popup? = nil

        # Open exactly while its dropdown exists: a menu with no items never opens (its bar's hover mode,
        # MenuBar#menu_system_active, is derived from this)
        def open? : Bool
            !@current_popup.nil?
        end

        # The menu's items, open or closed (a closed menu keeps them here, not in @children).
        def items : Array(Widget)
            @menu_items
        end

        # Closed menus keep their items in @menu_items rather than @children,
        # so the default Widget#find_by_id (which walks @children only) can't
        # reach them — which would force every headless UX test to first
        # open the parent menu before locating items by id. Override here to
        # also descend through preserved items, so logical addressing stays
        # consistent regardless of menu open/close state.
        def find_by_id(target_id : String) : Widget?
            return self if @id == target_id
            @menu_items.each { |item| item.find_by_id(target_id).try { |found| return found } }
            super
        end

        def initialize(
            label : String,
            id : String? = nil,
            font_scale : Int32 = 0,
            text_color : Color? = nil,
            background_color : Color? = nil,
            hover_color : Color? = nil,
            padding : Float64 = 10.0
        )
            @padding = Source(Float64).new(padding)
            @font_scale.set(font_scale)
            super(id: id)
            @text_color = text_color
            @background_color = background_color
            @hover_color = hover_color
            @label_text = Source(String).new(label)
        end

        # Override label for path_id generation
        def label : String?
            "menu"
        end

        # Its items, kept in @menu_items and never in @children: the menu lays out its label only; an item is laid
        # out by the open dropdown, its child there. Added as any child is (the refusals, the live tree), then still
        # linked to the menu while closed (parent-only), as an overlay is to its window. (A move, not a leave: the
        # dropdown's add_child re-parents an item, whatever it holds - layers included - goes with it.)
        def add_child(child : Widget)
            if popup = @current_popup
                popup.add_child(child)
            else
                super
                unlist(child)
            end
            @menu_items << child
        end

        # Its size from its label (its measure reads nothing of its items)
        def perform_measure(constraints : BoxConstraints) : Size
            text_width = measure_text(label_text, font_size).width
            height = constraints.max_height.finite? ? constraints.max_height : default_height
            Size.new(text_width + padding * 2, height)
        end

        # Its label; the open dropdown follows it (Popup#follow_anchor: a menu laid out outside the window's pass)
        def perform_layout(constraints : BoxConstraints, position : Vec2)
            @bounds = Rect.new(position, measure(constraints))
            if popup = @current_popup
                popup.follow_anchor
            end
        end

        # Whether it has items to show - a menu without any never opens (open_dropdown), and its hover changes nothing
        private def has_items? : Bool
            !@menu_items.empty?
        end

        # Handle click - toggle the menu (its open closes the other open menus: open_dropdown)
        def on_click
            # Toggle this menu, directly adding/removing the popup without triggering a rebuild (its bar's menu mode,
            # hover-to-open, is on while it is open: MenuBar#menu_system_active). A user's click never finds it open: a
            # press on an open menu's label closes it and is that press's whole effect (App#dismiss_menus) - the one way
            # its label closes it, acting or not; a click from code (trigger_click) on an open one closes it.
            open? ? close : open_dropdown
        end

        # Open dropdown by creating Popup - a menu with no items has none, and stays closed
        private def open_dropdown
            return unless has_items?

            # A dropdown lies in a window (Popup#placed_position): a menu opened with none above it is the app's mistake
            window = find_window.not_nil!("#{self.class.name} opened with no window above it: its dropdown has nowhere to lie")
            close_other_menus(window)

            # Dropped from this menu (it places itself: below the label, or above it - Popup#placed_position)
            popup = Dropdown.new
            popup.anchor = self
            @menu_items.each { |item| popup.add_child(item) }

            # An overlay (it persists across DSL rebuilds), laid out this frame by its window's OverlayHost
            window.add_overlay(popup)
            @current_popup = popup

            mark_needs_render
        end

        # ONE OPEN MENU AT A TIME: every other open menu closes - those are the menus its window's overlays drop from
        # (a menubar's, a panel's alike), O(#overlays) - but one this menu lies in (a submenu keeps its parent open)
        private def close_other_menus(window : Window) : Nil
            window.overlays.compact_map { |o| o.as?(Popup).try(&.anchor).try(&.as?(Menu)) }.each do |menu|
                menu.close unless menu.same?(self) || within?(menu)
            end
        end

        # Its window closes its dropdown (Window#remove_overlay - whoever asked: this menu, the window's rule, the app,
        # the window leaving) and tells it first, before the dropdown is disposed: the items are this menu's, kept for
        # the next open - they come back to it, linked and unlisted as the first layout left them (their layers retire;
        # the next open's add_child brings them back), so the disposal leaves them whole and a closed item's chain still
        # reaches its menu (acts?). Idempotent (only its own dropdown).
        def popup_closing(popup : Popup) : Nil
            return unless popup.same?(@current_popup)
            @menu_items.each { |item| take_back(item, from: popup) }
            @current_popup = nil
            mark_needs_render
        end

        # An item out of the open dropdown, back to this menu - not a leave: it stays in the tree, shown through the
        # menu's label (its shortcut with it); only its layers retire while no dropdown draws it
        private def take_back(item : Widget, from popup : Popup) : Nil
            popup.unlist(item)
            item.each_layer_in_subtree(&.retire)
            link_unlisted(item)
        end

        # Close this menu (an outside click, Escape, a pick, its leave): its window removes the open dropdown, which
        # stays its window's overlay while open (a rebuild migrates it), and tells it (popup_closing)
        def close
            @current_popup.try { |popup| popup.parent.as(Window).remove_overlay(popup) }
        end

        # Copy state from old widget during reconciliation: its @[Reconcile] properties (an open dropdown is carried
        # apart: popup_carried)
        def copy_state_from(old_widget : Widget)
            auto_copy_reconcile_properties(old_widget)
        end

        # A rebuild carried the dropdown of the menu this one replaces here (App#carry_popups: anchored here now). The
        # items it shows are the old menu's - a build's items are new instances, their checkable state the build's: the
        # old menu takes its own back (popup_closing), so they leave with the old tree, and the dropdown shows this
        # menu's; a menu the build gave no items closes it (a menu with none never opens).
        def popup_carried(popup : Popup, from old : Widget) : Nil
            old.popup_closing(popup)
            unless has_items?
                popup.parent.as(Window).remove_overlay(popup)
                return
            end
            @menu_items.each { |item| popup.add_child(item) }
            @current_popup = popup
        end

        # This menu leaves its tree (a rebuild left it out, its bar was removed): its open dropdown leaves with it
        # (leave_live_own), and its closed items let go of what they hold for the tree
        def release_own : Nil
            super
            each_closed_item_widget(&.release_own)
        end

        # A closed item stands where it stands in the dropdown (Widget#tree_place)
        protected def rank_of(child : Widget) : Int32
            @menu_items.index(&.same?(child)) || super
        end

        # Out of the live tree (a leave: release_own; a move out): it closes - an anchored popup lives while its anchor is
        # in the live tree -, and its items' shown shortcuts go with it, all of them closed items now
        def leave_live_own : Nil
            super
            close
            each_closed_item_widget(&.leave_live_own)
        end

        # Into the live tree (or a build's): its closed items' shown shortcuts with it - they are shown through its label
        def join_live_own(live : Bool) : Nil
            super
            each_closed_item_widget(&.join_live_own(live))
        end

        # Every widget of the items this menu holds closed (linked to it, unlisted - after the first layout)
        private def each_closed_item_widget(&block : Widget ->) : Nil
            @menu_items.each { |item| each_widget_of(item, block) if item.parent.same?(self) }
        end

        private def each_widget_of(widget : Widget, block : Widget ->) : Nil
            block.call(widget)
            widget.each_own_child { |child| each_widget_of(child, block) }
        end

        # Dismissable: an outside-click or ESC closes this menu. Returns true iff it was open
        # (so close_all_menus can report whether anything actually closed).
        def dismiss_overlay : Bool
            return false unless open?
            close
            true
        end

        # Mouse enter - highlight menu and auto-open if menu system is active
        def on_mouse_enter
            self.hovered = true

            # Auto-open if menu system is active (hover-to-open after first click)
            if menubar = @parent
                if menubar.is_a?(MenuBar) && menubar.menu_system_active && !open? && has_items?
                    act { open_dropdown } # a disabled menu does not open (the gate), and leaves the open one open
                end
            end
        end

        # Mouse exit - remove highlight
        def on_mouse_exit
            self.hovered = false
        end

        # Generate primitives for rendering
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)

            # Determine background color based on hover/open state
            bg_color = (hovered || open?) ? hover_color : background_color

            # Border rect (bottom border, 1px high)
            border_rect = Rect.new(0.0, 0.0 + bounds.height - MenuBar::BORDER_WIDTH, bounds.width, MenuBar::BORDER_WIDTH)

            # Get border color from parent MenuBar if possible
            border_color = Theme.current.menu_border
            if mb = @parent
                if mb.is_a?(MenuBar)
                    border_color = mb.as(MenuBar).border_color
                end
            end

            # Text position (centered)
            text_x = 0.0 + padding
            text_y = vcentered_text_y(bounds.height, font_scale)
            text_position = Vec2.new(text_x, text_y)

            primitives do
                # Background over the whole widget; the border strip below paints its last row
                fill_background(bounds, bg_color)

                # Draw bottom border
                fill_rect(border_rect, border_color)

                # Draw label text
                draw_text(label_text, text_position, text_color, font_scale)
            end
        end
    end

    # A menu's open dropdown: a popup of its items that lines their shortcuts up - the label column, the widest of
    # its items' labels, planned where the items are laid out. Its layout reads every item's label (a longer or a
    # shorter one re-lays it out in place) and stamps the column on each item before laying them out (each item the
    # reader of its own max_label_width; the setter no-ops when unchanged). An item measures at least its own label,
    # so a label grown past the column widens the dropdown at once (the item's answer moved).
    class Menu::Dropdown < Popup
        def initialize
            super(width: nil, height: nil, padding: 0.0) # auto-sized to its items
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
            column = 0.0
            @children.each { |item| column = {column, item.label_width}.max if item.is_a?(MenuItem) }
            @children.each { |item| item.max_label_width = column if item.is_a?(MenuItem) }
            super
        end
    end
end
