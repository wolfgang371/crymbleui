require "../core/widget"
require "../core/types"
require "../dsl/primitive_builder"
require "../widgets/expanded"

module CrymbleUI
    # A stack: its children one after another along its axis (VStack: down, HStack: across), with spacing between
    # them, padding around them and an optional background. What differs by axis is FlexLayout's (`stack_axis`) and
    # the two min intrinsics each stack states. Each stack includes FlexLayout ITSELF, not this base: the layout is
    # then compiled per stack class, its axis a constant there - included here, every axis question would be decided
    # at run time over all stacks.
    abstract class Stack < Widget
        include PrimitiveBuilder

        reactive_property spacing : Float64 = 0.0
        reactive_property padding : Float64 = 0.0
        reactive_property background_color : Color?

        def initialize(id : String? = nil, spacing : Float64 = 0.0, padding : Float64 = 0.0,
                       background_color : Color? = nil)
            @spacing = Source(Float64).new(spacing)
            @padding = Source(Float64).new(padding)
            @background_color = Source(Color?).new(background_color)
            super(id: id)
        end

        # Draw background if color is set
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            if color = background_color
                primitives do
                    fill_background(bounds, color)
                end
            else
                [] of DrawPrimitive
            end
        end
    end
end
