require "../core/fixed"
require "../core/widget"
require "../core/layer"
require "../core/layer_owner"
require "../dsl/primitive_builder"

module CrymbleUI
    # LayerBox - Simple widget with its own layer for demonstrating layer hierarchy
    # Creates a child layer at specified position with higher z-index
    class LayerBox < Widget
        include PrimitiveBuilder
        include LayerOwner

        # The box's place when it is not aligned (window space), and the user's explicit size (nil: fill a bounded
        # axis, wrap the content on an unbounded one - an aligned box wraps its content). Layout never writes them:
        # what it resolves is the box's bounds. The size is read by its measure (the layout input channel); the
        # place only by its layout's `place` (the placement channel).
        reactive_property x : Float64
        reactive_property y : Float64
        reactive_property width : Float64?
        reactive_property height : Float64?

        getter z_index : Int32

        def z_index=(@z_index : Int32)
            Layer.reorder!
        end
        reactive_property background_color : Color = Color.new(0, 0, 0, 0)  # Fully transparent by default

        # Alignment properties for automatic positioning: read by its measure and its place, so a write lays it out
        # again (the layout input channel, the placement channel)
        reactive_property alignment : Alignment
        reactive_property width_spec : SizeSpec
        reactive_property height_spec : SizeSpec
        reactive_property margin : Float64

        # @internal_layer provided by LayerOwner mixin

        # A LayerBox is a compositing z-boundary: among what is painted into the same layer it composites after
        # plain content, by z (Layer.composite_order asks polymorphically, not via is_a?(LayerBox)).
        def compositing_z_index : Int32
            z_index
        end

        def initialize(x : Float64, y : Float64, width : Float64?, height : Float64?,
                       @z_index : Int32 = 1, id : String? = nil,
                       alignment : Alignment = Alignment::None,
                       width_spec : SizeSpec = nil,
                       height_spec : SizeSpec = nil,
                       margin : Float64 = 0.0)
            @alignment = Source(Alignment).new(alignment)
            @width_spec = Source(SizeSpec).new(width_spec)
            @height_spec = Source(SizeSpec).new(height_spec)
            @margin = Source(Float64).new(margin)
            @x = Source(Float64).new(x)
            @y = Source(Float64).new(y)
            @width = Source(Float64?).new(width)
            @height = Source(Float64?).new(height)
            super(id: id)
            # The compositing layer is created LAZILY on first perform_layout (not here) so a
            # reconcile reuses the carried layer (the own-layer rule) — mirroring ScrollView/VirtualMatrix.
        end

        # layer getter provided by LayerOwner mixin

        # Pull-based layer bounds: LayerBox positions itself via @bounds
        def compute_bounds_for_layer(layer : Layer) : Rect
            absolute_bounds
        end

        def perform_measure(constraints : BoxConstraints) : Size
            box_size(constraints)
        end

        private def aligned? : Bool
            alignment != Alignment::None
        end

        # The box's size, ONE rule for measure and perform_layout, within the room the constraints leave (an
        # aligned box: less its margin on each side): a spec (a percent of a bounded axis, pixels), else the
        # explicit dimension, else an unaligned box fills a bounded axis; whatever is still open is the content's
        # natural extent as perform_layout stacks it - the widest child at the height decided, the sum of their
        # heights at that width (0 for an empty box). On the layout grid (R1), so the content is laid out at it.
        private def box_size(constraints : BoxConstraints) : Size
            inset = aligned? ? 2 * margin : 0.0
            room_w = {constraints.max_width - inset, 0.0}.max
            room_h = {constraints.max_height - inset, 0.0}.max
            w = asked(width_spec, width, constraints.max_width).try { |v| Layout.on_grid({v, room_w}.min) }
            h = asked(height_spec, height, constraints.max_height).try { |v| Layout.on_grid({v, room_h}.min) }
            w ||= Layout.on_grid({stacked_width(h || room_h), room_w}.min)
            h ||= Layout.on_grid({stacked_height(w), room_h}.min)
            constraints.constrain(Size.new(w, h))
        end

        # What one axis is asked to be before its content is asked: the spec, the explicit size, or - unaligned,
        # on a bounded axis - the bound it fills. A percent of an unbounded axis asks nothing.
        private def asked(spec : SizeSpec, explicit : Float64?, max : Float64) : Float64?
            case spec
            when Percent then return spec.value * max if max.finite?
            when Float64 then return spec
            end
            explicit || (max.finite? && !aligned? ? max : nil)
        end

        # Each child measured with the height perform_layout will leave it (what the children above took is gone).
        private def stacked_width(max_height : Float64) : Float64
            widest = 0.0
            left = max_height
            children.each do |child|
                size = child.measure(BoxConstraints.new(max_width: Float64::INFINITY, max_height: {left, 0.0}.max))
                widest = {widest, size.width}.max
                left -= size.height
            end
            widest
        end

        private def stacked_height(width : Float64) : Float64
            loose = BoxConstraints.new(max_width: width, max_height: Float64::INFINITY)
            children.sum(0.0, &.measure(loose).height)
        end

        # Laid out once, in the area the constraints and the position describe (Window: the panel area): its size
        # (box_size), its place - aligned in that area, inside its margin, else at its own x, y - then the
        # children stacked at that size.
        def perform_layout(constraints : BoxConstraints, position : Vec2)
            size = measure(constraints)
            @bounds = Rect.new(place(size, Rect.new(position, Size.new(constraints.max_width, constraints.max_height))), size)

            # Lazily create the compositing layer on first layout; carried across reconciles.
            layer = (@internal_layer ||= Layer.new("layer_#{id}", Rect.zero, owner_widget: self))
            # Populate layer with children
            layer.widgets.clear
            children.each { |child| layer.widgets << child }

            # Stack children vertically (default vstack behavior), each at its natural width within the box
            current_y = 0.0
            children.each do |child|
                child_constraints = BoxConstraints.new(max_width: size.width, max_height: {size.height - current_y, 0.0}.max)
                child.layout(child_constraints, Vec2.new(0.0, current_y))
                current_y += child.bounds.height
            end
        end

        # Override hit_test to only respond to hits on children (click-through empty space)
        # This allows overlays to pass clicks through transparent areas to layers below
        def hit_test(point : Vec2) : Widget?
            return nil unless absolute_bounds.contains_point(point)

            # Check if any children handle this click
            children_in_hit_order do |child|
                if hit = child.hit_test(point)
                    return hit
                end
            end

            # Return nil instead of self - pass through to layers below
            nil
        end

        # Render background rectangle for the overlay (if background_color has alpha > 0)
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            return [] of DrawPrimitive if background_color.a == 0

            # Render full-bounds background rectangle in widget-local coordinates
            primitives do
                fill_background(bounds, background_color)
            end
        end

        # Where the box goes in `area`: by its alignment, `margin` from each edge it is aligned to (centred axes
        # take none); unaligned, at its own x, y. An unbounded axis has no far edge and no centre: the box sits at
        # its start, inside its margin.
        private def place(size : Size, area : Rect) : Vec2
            column, row = case alignment
                          in .none?          then return Vec2.new(x, y)
                          in .top_left?      then {:start, :start}
                          in .top_center?    then {:center, :start}
                          in .top_right?     then {:end, :start}
                          in .middle_left?   then {:start, :center}
                          in .center?        then {:center, :center}
                          in .middle_right?  then {:end, :center}
                          in .bottom_left?   then {:start, :end}
                          in .bottom_center? then {:center, :end}
                          in .bottom_right?  then {:end, :end}
                          end
            Vec2.new(along(column, area.x, area.width, size.width), along(row, area.y, area.height, size.height))
        end

        private def along(where : Symbol, start : Float64, room : Float64, extent : Float64) : Float64
            return start + margin unless room.finite?
            case where
            when :center then start + (room - extent) / 2.0
            when :end    then start + room - extent - margin
            else              start + margin
            end
        end
    end
end
