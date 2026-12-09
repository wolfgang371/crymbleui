require "../core/widget"
require "../core/types"
require "../core/drop_target"
require "../dsl/primitive_builder"

module CrymbleUI
  # Container widget that accepts drops of specific data types
  # Used by the DSL to wrap content in a drop target container
  #
  # Has background_color that changes to hover_color when dragging over.
  # Don't set background on child widgets - let DropZoneBox handle it.
  #
  # ## Example
  # ```crystal
  # drop_zone(accept_types: ["text"], background_color: grey, hover_color: blue) do
  #   vstack(padding: 8.0) { text("Drop here") }
  # end
  # ```
  class DropZoneBox < Widget
    include DropTarget
    include PrimitiveBuilder

    @accept_types : Array(String)
    @on_drop_handler : Proc(DragData, Vec2, Nil)?
    # Live theme by default (follows Theme.set); explicit nil keeps the "draw NO background" semantic.
    @background_color : ThemeColor?

    theme_property hover_color, dropzone_hover

    # How strongly the overlay paints `hover_color`. The DragManager multiplies this into the
    # layer opacity ON TOP of the colour's own alpha, so a caller that can set only the colour
    # cannot reach the strength the drop feedback actually renders at: embrace's field list asked
    # for alpha 200/255 and got 0.31 on screen, which read as "merely slightly lighter" against
    # its saturated section backgrounds. Unset means the theme's drag-feedback strength
    # (`brightness.drag_opacity`, via DropTarget), so existing zones are unchanged.
    @highlight_opacity : Float64?

    def initialize(
      @accept_types : Array(String),
      @on_drop_handler : Proc(DragData, Vec2, Nil)? = nil,
      @background_color : ThemeColor? = Theme.ref(&.dropzone_background),
      hover_color : ThemeColor? = nil,
      @highlight_opacity : Float64? = nil,
      id : String? = nil
    )
      super(id: id)
      @hover_color = hover_color
    end

    # Override to use the configured strength for the overlay highlight; unset means the theme's.
    def highlight_opacity : Float64
      @highlight_opacity || super
    end

    def accepts_drop?(data : DragData) : Bool
      @accept_types.includes?(data.data_type)
    end

    # Override to use configured hover_color for overlay highlight
    def highlight_color : Color
      hover_color
    end

    # The handler gets the WINDOW point: it exists to place something on the window (embrace opens a menu
    # there), as a right-click's app handler does - the zone itself, like any target, gets its own space.
    def on_drop(data : DragData, position : Vec2)
      @on_drop_handler.try(&.call(data, to_window(position)))
    end

    include PassThrough # its size and its floors are its child's

    # Draw background only - hover highlight is handled by overlay layer
    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      primitives do
        if bg = @background_color
          color = bg.is_a?(ThemeColorRef) ? bg.resolve : bg
          fill_background(bounds, color)
        end
      end
    end
  end
end
