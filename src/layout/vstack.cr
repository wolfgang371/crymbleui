require "./stack"
require "./flex"

module CrymbleUI
    # Vertical stack layout widget
    # Arranges children vertically with optional spacing and padding
    class VStack < Stack
        # measure and perform_layout: FlexLayout's, compiled for this class (see Stack), on the layout grid
        include FlexLayout

        private def stack_axis : FlexLayout::Axis
            FlexLayout::Axis::Vertical
        end

        # Min height = Σ children.min at the padded inner width + spacing + padding — mirrors the stacking,
        # composing children's min instead of natural. Own chain, so no INFINITY→MAX clamp.
        def perform_min_intrinsic_height(width : Float64) : Float64
            flex_min_main(width)
        end

        # Min width = MAX child min-width (width is the CROSS axis of a column; no spacing), each at the height it is
        # laid out at: an Expanded child at its share. The width dual of min_intrinsic_height.
        def perform_min_intrinsic_width(height : Float64) : Float64
            flex_min_cross(height)
        end
    end
end
