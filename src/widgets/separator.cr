require "../core/widget"
require "../core/types"
require "../dsl/primitive_builder"

module CrymbleUI
    # Separator widget - horizontal line in menus
    #
    # ## Usage
    #
    # ```crystal
    # menu("File") do
    #   menu_item("New") { new_file() }
    #   separator
    #   menu_item("Exit") { exit() }
    # end
    # ```
    #
    class Separator < Widget
        include PrimitiveBuilder

        # Fixed height for separator
        SEPARATOR_HEIGHT = 5.0

        # Line rendering constants
        LINE_MARGIN = 4.0      # Horizontal margin on each side
        LINE_THICKNESS = 1.0   # Line height in pixels

        # Visual properties — live theme color (nil = follow Theme.current; explicit wins)
        theme_property color, separator_color

        def initialize(
            id : String? = nil,
            color : Color? = nil
        )
            @color = color
            super(id: id)
        end

        # Override label for path_id generation
        def label : String?
            "separator"
        end

        # One size for measure and layout: the width it is given - a bounded width whole, nothing (0) when
        # unbounded - and its fixed height, constrained. A container sizing itself from its children's natural size
        # asks unbounded, so a separator never claims a column's natural width; a column laid out at a bounded
        # width measures it at that width too.
        def perform_measure(constraints : BoxConstraints) : Size
            own_size(constraints)
        end

        include LeafLayout

        private def own_size(constraints : BoxConstraints) : Size
            width = constraints.max_width.finite? ? constraints.max_width : 0.0
            constraints.constrain(Size.new(width, SEPARATOR_HEIGHT))
        end

        # Generate primitives for rendering
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)

            # Only render if parent menu is open (dropdown visible)
            # Separators are children of Menu widgets and should only show in dropdown
            if parent = @parent
                if parent.is_a?(Menu)
                    return [] of DrawPrimitive unless parent.as(Menu).open?
                end
            end

            # Draw horizontal line centered vertically (widget-local coordinates)
            line_y = SEPARATOR_HEIGHT / 2.0
            line_rect = Rect.new(LINE_MARGIN, line_y, bounds.width - LINE_MARGIN * 2, LINE_THICKNESS)

            primitives do
                fill_rect(line_rect, color)
            end
        end
    end
end
