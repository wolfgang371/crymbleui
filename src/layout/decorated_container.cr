require "../core/widget"
require "../core/types"
require "../dsl/primitive_builder"
require "../widgets/expanded"
require "./flex"

module CrymbleUI
  # Abstract base class for custom widgets that combine DSL-based children
  # with custom drawing primitives (background and foreground).
  #
  # ## Usage
  # Subclass DecoratedContainer and override:
  # - `build()` to add children using DSL methods
  # - `draw_background(bounds)` for primitives rendered UNDER children
  # - `draw_foreground(bounds)` for primitives rendered OVER children
  #
  # ## Example
  # ```crystal
  # class FancyCard < CrymbleUI::DecoratedContainer
  #   def initialize(@title : String)
  #     super(padding: 15.0, spacing: 8.0)
  #   end
  #
  #   def draw_background(bounds : Rect) : Array(DrawPrimitive)
  #     primitives do
  #       fill_rect(bounds, Color.new(60, 60, 80, 255))
  #     end
  #   end
  #
  #   def draw_foreground(bounds : Rect) : Array(DrawPrimitive)
  #     primitives do
  #       draw_rect(bounds, Color.new(255, 200, 100, 255), 2.0)
  #     end
  #   end
  #
  #   def build
  #     text(@title, font_scale: 1, color: Color.new(255, 255, 255, 255))
  #     text("Description", font_scale: -1)
  #   end
  # end
  # ```
  #
  # ## Rendering Order
  # 1. Parent's draw_background primitives render first
  # 2. Children render on top (parent-first ordering in rendering pipeline)
  # 3. Parent's draw_foreground primitives render last (after all children)
  abstract class DecoratedContainer < Widget
    include PrimitiveBuilder

    reactive_property spacing : Float64 = 0.0
    reactive_property padding : Float64 = 0.0

    def initialize(id : String? = nil, spacing : Float64 = 0.0, padding : Float64 = 0.0)
      @spacing = Source(Float64).new(spacing)
      @padding = Source(Float64).new(padding)
      super(id: id)
    end

    # Override to draw primitives UNDER children
    # bounds is widget-local (0,0 origin)
    def draw_background(bounds : Rect) : Array(DrawPrimitive)
      [] of DrawPrimitive
    end

    # Override to draw primitives OVER children
    # bounds is widget-local (0,0 origin)
    def draw_foreground(bounds : Rect) : Array(DrawPrimitive)
      [] of DrawPrimitive
    end

    # Background becomes this widget's primitives (rendered before children)
    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      draw_background(Rect.new(0.0, 0.0, bounds.width, bounds.height))
    end

    # API for layer_renderer to check for foreground
    def has_foreground? : Bool
      !draw_foreground(Rect.new(0.0, 0.0, bounds.width, bounds.height)).empty?
    end

    # API for layer_renderer to get foreground primitives
    def foreground_primitives : Array(DrawPrimitive)
      draw_foreground(Rect.new(0.0, 0.0, bounds.width, bounds.height))
    end

    # Measure and layout children vertically with flex support: FlexLayout's along the height, shared with VStack
    # and HStack, on the layout grid. No min_intrinsic overrides - Widget's defaults: a subclass may lay its
    # children out otherwise (VHTreeLayout overrides measure with a 2-D layout) and must not inherit a column's
    # floors.
    include FlexLayout

    private def stack_axis : FlexLayout::Axis
      FlexLayout::Axis::Vertical
    end
  end
end
