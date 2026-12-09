require "../core/widget"
require "../core/types"
require "../core/layer"
require "../core/layer_owner"
require "../core/overlay"
require "../dsl/primitive_builder"

module CrymbleUI
    # MenuBar widget - horizontal container for Menu items
    # This is chrome (fixed at top), not a regular child widget
    #
    # ## Usage
    #
    # ```crystal
    # window("My App", 800, 600) do
    #   menubar do
    #     menu("File") do
    #       menu_item("New", "Ctrl+N") { new_file() }
    #       menu_item("Open", "Ctrl+O") { open_file() }
    #     end
    #     menu("Edit") do
    #       menu_item("Cut", "Ctrl+X") { cut() }
    #     end
    #   end
    # end
    # ```
    #
    class MenuBar < Widget
        include PrimitiveBuilder
        include LayerOwner

        # Border width at bottom of menubar
        BORDER_WIDTH = 1.0

        # Dynamic menubar height (scales with font zoom)
        def menubar_height : Float64
            FontSizing.calculate_size(0) + 14.0
        end

        # Visual properties
        theme_property background_color, menubar_background
        theme_property border_color, menubar_border

        # The bar's menu mode (hover-to-open): on while one of its menus is open - derived, so no flag outlives the menu
        # that set it (a menu closed by a click, an outside click, Escape, or by leaving the tree)
        def menu_system_active : Bool
            @children.any? { |child| child.is_a?(Menu) && child.open? }
        end

        # @internal_layer provided by LayerOwner mixin

        def initialize(
            id : String? = nil,
            background_color : Color? = nil,
            border_color : Color? = nil
        )
            @background_color = background_color
            @border_color = border_color
            super(id: id)
            # Layer will be created conditionally in layout() based on parent context
            # - Window menubar: needs own layer (high z-index to render above panels)
            # - Panel menubar: uses parent panel's layer (part of panel chrome)
            @internal_layer = nil
        end

        # layer getter provided by LayerOwner mixin

        # Override label for path_id generation
        def label : String?
            "menubar"
        end

        # A window's menubar docks to its top edge, a panel's under its title bar
        def docked_edge : ResizeEdge
            ResizeEdge::Top
        end

        # Measure menubar - dynamic height, full width
        def perform_measure(constraints : BoxConstraints) : Size
            width = constraints.max_width.finite? ? constraints.max_width : 800.0
            Size.new(width, menubar_height)
        end

        # Min width = Σ the menus' natural widths (the bar lays them edge-to-edge, no spacing). The bar is
        # WIDTH-GREEDY (measure fills to max_width / an 800px fallback at INFINITY), so without this override
        # the greedy default would poison a panel's content-width floor and balloon the panel.
        def perform_min_intrinsic_width(height : Float64) : Float64
            @children.sum(&.min_intrinsic_width(height))
        end

        # Layout menubar and its menu items horizontally
        def perform_layout(constraints : BoxConstraints, position : Vec2)
            size = measure(constraints)
            @bounds = Rect.new(position, size)

            # Create layer only for Window menubar (needs high z-index above panels)
            # Panel menubar uses parent panel's layer (part of panel chrome)
            if @parent.is_a?(Window) && @internal_layer.nil?
                @internal_layer = Layer.new("menubar_#{id}", Rect.zero, owner_widget: self)
            end

            # Populate layer.widgets (Window menubar only)
            if layer = @internal_layer
                layer.widgets.clear
                layer.widgets << self  # MenuBar renders background first
            end

            # Layout menu items horizontally
            x_offset = 0.0
            height = menubar_height
            @children.each do |child|
                # Each menu gets loose constraints (they size themselves)
                child_constraints = BoxConstraints.loose(Size.new(
                    constraints.max_width - x_offset,
                    height
                ))

                child_size = child.measure(child_constraints)
                # Pass relative position (relative to menubar)
                child_position = Vec2.new(x_offset, 0.0)
                child.layout(child_constraints, child_position)

                x_offset += child_size.width
            end

            # Don't add children to layer.widgets — the recursive widget collection already renders
            # them as their own same-layer widgets (on top of this strip). Adding them here too would
            # double-render (visible as "bold" text).
        end

        # Generate primitives for rendering
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)

            primitives do
                # Use bounds.width for background (correctly set to panel width by Content.layout)
                # MenuBar bounds are updated during panel resize, so this extends properly
                menubar_width = bounds.width

                # Draw background in empty space after last menu (non-overlapping)
                if @children.any?
                    last_menu_end = @children.map { |c| c.bounds.x + c.bounds.width }.max
                    # Fill from end of last menu to menubar edge
                    empty_width = menubar_width - last_menu_end
                    if empty_width > 0
                        # last_menu_end is already in widget-local coordinates (child.bounds.x is relative to parent)
                        bg_rect = Rect.new(last_menu_end, 0.0, empty_width, bounds.height - BORDER_WIDTH)
                        fill_rect(bg_rect, background_color)
                    end
                else
                    # No menus - the whole widget; the border strip below paints its last row
                    fill_background(bounds, background_color)
                end

                # Draw bottom border to menubar width
                border_rect = Rect.new(0.0, 0.0 + bounds.height - BORDER_WIDTH, menubar_width, BORDER_WIDTH)
                fill_rect(border_rect, border_color)
            end
        end
    end
end
