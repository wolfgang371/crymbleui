require "../core/widget"
require "../core/types"
require "../core/fixed"
require "../dsl/primitive_builder"
require "./flex"

module CrymbleUI
    # Flow layout — arranges children left-to-right, wrapping to a new row
    # when the next child would overflow the available width. Think CSS
    # flex-wrap or a FlowLayoutPanel: adaptive to the parent's max_width.
    #
    # Typical use: tag lists, filter value checkboxes, button rows where
    # the total child count varies and the container's width changes.
    #
    # Constraints:
    # - Children are measured with loose constraints (max_width = available)
    # - Children shorter than the full width stay on the current row if they fit
    # - A child that alone exceeds available width still gets its own row
    # - Row height is the max child height within that row; each child is centred in it, as in an HStack
    #   (FlexLayout.center_offsets, the rule's one owner)
    # - Does NOT support Expanded flex children (use HStack/VStack for that)
    class FlowLayout < Widget
        include PrimitiveBuilder

        # Horizontal spacing between items on the same row
        reactive_property hspacing : Float64 = 0.0
        # Vertical spacing between rows
        reactive_property vspacing : Float64 = 0.0
        reactive_property padding : Float64 = 0.0
        reactive_property background_color : Color?

        def initialize(id : String? = nil, hspacing : Float64 = 0.0,
                       vspacing : Float64 = 0.0, padding : Float64 = 0.0,
                       background_color : Color? = nil)
            @hspacing = Source(Float64).new(hspacing)
            @vspacing = Source(Float64).new(vspacing)
            @padding = Source(Float64).new(padding)
            @background_color = Source(Color?).new(background_color)
            super(id: id)
        end

        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            if color = background_color
                primitives do
                    fill_background(bounds, color)
                end
            else
                [] of DrawPrimitive
            end
        end

        # A FlowLayout re-packs its rows against the available width, so a width change can change its
        # arrangement even when its own size (the widest row) stays sub-max. Opt out of the layout
        # relaxation-skip: it must re-flow on any constraint change, not just fill it. (See can_skip_layout?.)
        def layout_depends_on_available_space? : Bool
            true
        end

        # ONE row-break computation, shared by measure and perform_layout, on the layout grid (Fixed, exact
        # sums: a row that measured as fitting fits when laid out). Both used to pack on their own, in float
        # and with DIFFERENT child constraints (measure: the offered width less padding; layout: the flow's own
        # measured width less padding), so a float sum or a width-dependent child (wrapping text) could flip a
        # row break between the two. The plan fixes the child constraints and the breaks once; layout places
        # by the plan, with the constraints measure used (height cap included), and advances by each child's
        # actual extent. A zero-width leading child starts a row like any other child.
        # The breaks: true where a child starts a new row; each child's offset below its row's top (its measured
        # height, centred in the row's tallest child once the row is committed); the padding and spacings read.
        # ONE computation: measure keeps the plan (KeptPlans, keyed by the constraints, the revision, the zoom and the font), and
        # perform_layout places by the plan measure kept - what the plan reads is read in measure.
        private record FlowPlan, child_constraints : BoxConstraints, size : Size, breaks : Array(Bool),
            offsets : Array(Fixed), pad : Fixed, hs : Fixed, vs : Fixed

        kept_plans plans : FlowPlan | String


        # The plan, or the fault: an input that cannot enter the grid (perform_layout faults, measure says zero)
        private def plan_rows(constraints : BoxConstraints) : FlowPlan | String
            if reason = constraints.input_fault({"padding", padding}, {"hspacing", hspacing}, {"vspacing", vspacing})
                return reason
            end
            pad = Fixed.from(padding)
            pad2 = pad * 2
            hs = Fixed.from(hspacing)
            vs = Fixed.from(vspacing)
            # The offered width less padding; height is laid out freely, the flow decides its own height.
            # `deflate` floors with `{x, 0}.max`, never `clamp(0.0, Float64::MAX)`: INFINITY.clamp(0, MAX) is MAX, a
            # FINITE number, and a child that takes a finite width whole (a text input) then measured ~1.8e308 wide.
            child_constraints = constraints.deflate(pad2)
            inner_max_width = Fixed.from_bound(child_constraints.max_width)
            breaks = [] of Bool
            offsets = [] of Fixed
            return FlowPlan.new(child_constraints, Fixed.size(pad2, pad2), breaks, offsets, pad, hs, vs) if @children.empty?

            used_width = Fixed::ZERO   # widest row so far
            row_width = Fixed::ZERO    # accumulated width on current row (no leading hspacing)
            row_height = Fixed::ZERO   # tallest child on current row
            total_height = Fixed::ZERO # accumulated height of completed rows (excl. vspacing)
            rows = 1                   # number of rows started
            row_start = 0              # index of the current row's first child
            @children.each_with_index do |child, index|
                sz = child.measure(child_constraints)
                w = Fixed.extent(sz.width)
                h = Fixed.extent(sz.height)
                # Width this child would add if placed on current row
                addend = index == 0 ? w : w + hs
                wrap = index > 0 && (limit = inner_max_width) && row_width + addend > limit
                breaks << !!wrap
                if wrap
                    # Wrap: commit current row, start a new one with just this child
                    FlexLayout.center_offsets(offsets, row_start, row_height, Fixed::ZERO)
                    row_start = index
                    total_height += row_height
                    used_width = used_width.max(row_width)
                    rows += 1
                    row_width = w
                    row_height = h
                else
                    row_width += addend
                    row_height = row_height.max(h)
                end
                offsets << h
            end
            # Commit final row
            FlexLayout.center_offsets(offsets, row_start, row_height, Fixed::ZERO)
            total_height += row_height
            used_width = used_width.max(row_width)
            # Add inter-row vspacing between (rows - 1) gaps
            total_height += vs * (rows - 1)

            FlowPlan.new(child_constraints, Fixed.size(*constraints.constrain(used_width + pad2, total_height + pad2)),
                breaks, offsets, pad, hs, vs)
        end

        # Measure by simulating row packing. Linear in children count.
        def perform_measure(constraints : BoxConstraints) : Size
            plan = @plans.fetch(plan_key(constraints)) { plan_rows(constraints) }
            plan.is_a?(String) ? Size.zero : plan.size
        end

        # Min width = the WIDEST single child (+ padding) — a FlowLayout wraps, so it can place one child
        # per row; the floor is the widest child, NOT the packed-into-one-row Σ the greedy measure(INFINITY)
        # default computes. Height has no override: the default min_intrinsic_height already wraps correctly
        # at the given width.
        def perform_min_intrinsic_width(height : Float64) : Float64
            pad2 = Fixed.extent(padding) * 2
            return pad2.to_f64 if @children.empty?
            inner_max_height = Fixed.inner_bound(height, pad2)
            widest = Fixed::ZERO
            @children.each do |child|
                widest = widest.max(Fixed.extent(child.min_intrinsic_width(inner_max_height)))
            end
            (widest + pad2).to_f64
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
            size = measure(constraints)
            plan = @plans.for_layout(plan_key(constraints))
            if plan.is_a?(String)
                fault_layout!(position, plan)
                return
            end
            @bounds = Rect.new(position, size)
            pad, hs, vs = plan.pad, plan.hs, plan.vs
            x = pad
            y = pad
            row_height = Fixed::ZERO
            offsets = plan.offsets
            @children.each_with_index do |child, index|
                if plan.breaks[index]
                    # Wrap to next row
                    y += row_height + vs
                    x = pad
                    row_height = Fixed::ZERO
                elsif index > 0
                    x += hs
                end
                child.layout(plan.child_constraints, Fixed.vec(x, y + offsets[index]))
                # The break decision is the plan's (it needs `sz` BEFORE the child is laid out), but the cursor
                # and the row height advance by what the child actually occupies — a skipped child keeps its
                # previous size, which a fresh measure can contradict. Same rule as VStack/HStack.
                x += Fixed.extent(child.bounds.width)
                row_height = row_height.max(offsets[index] + Fixed.extent(child.bounds.height))
            end
        end
    end
end
