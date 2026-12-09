require "../core/widget"
require "../core/types"
require "../dsl/primitive_builder"

module CrymbleUI
  # Simple widget that fills its bounds with a color
  # Used for overlay highlights (drop zones, selections, etc.)
  class HighlightWidget < Widget
    include PrimitiveBuilder

    # Its size, what its measure reads
    reactive_property width : Float64
    reactive_property height : Float64
    getter color : Color

    def initialize(width : Float64, height : Float64, @color : Color)
      @width = Source(Float64).new(width)
      @height = Source(Float64).new(height)
      super(id: "highlight")
    end

    # Update dimensions and color for reuse (avoids recreating the widget)
    def update(width : Float64, height : Float64, @color : Color)
      self.width = width
      self.height = height
      invalidate_primitive_cache
    end

    def perform_measure(constraints : BoxConstraints) : Size
      Size.new(width, height)
    end

    include LeafLayout

    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      primitives do
        fill_background(bounds, @color)
      end
    end
  end
end
