require "./stack"
require "./flex"

module CrymbleUI
    # Horizontal stack layout widget
    # Arranges children horizontally with optional spacing and padding
    class HStack < Stack
        # measure and perform_layout: FlexLayout's, compiled for this class (see Stack), on the layout grid
        include FlexLayout

        private def stack_axis : FlexLayout::Axis
            FlexLayout::Axis::Horizontal
        end

        # Min width = Σ children.min at the padded inner height + spacing + padding (width is HStack's STACKING
        # axis — the dual of VStack/height). Own chain, no clamp.
        def perform_min_intrinsic_width(height : Float64) : Float64
            flex_min_main(height)
        end

        # Min height = MAX child min-height (height is the CROSS axis of a row — MAX, no spacing), each at the width
        # it is laid out at: an Expanded child at its share. Needed once an HStack holds a height-shrinkable child (a
        # fill VirtualMatrix).
        def perform_min_intrinsic_height(width : Float64) : Float64
            flex_min_cross(width)
        end
    end
end
