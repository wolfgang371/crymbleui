require "../core/widget"
require "../core/types"
require "../core/fixed"
require "../widgets/expanded"

module CrymbleUI
  # A stack's measure and flex layout along its axis - ONE algorithm for HStack (along the width), VStack and
  # DecoratedContainer (along the height). The includer provides `padding`, `spacing` and a private `stack_axis`.
  #
  # measure(c) is exactly the size perform_layout gives under c: both read ONE plan (`flex_plan`), and every
  # child is laid out with the very constraint the plan measured it with.
  # - A fixed child: its natural main extent - the main axis unbounded - and at most the offered inner cross
  #   bound across (`free`), so a TextInput without a width beside an Expanded takes its natural width.
  # - An Expanded child: its share (`Fixed::Split`, by flex) of the rest - what the fixed children and the
  #   spacing leave - TIGHT along the main axis, at most the cross bound across. A child whose cross extent
  #   follows its main extent (a flow wrapping into rows) is therefore as tall when measured as when laid out.
  #   A stack holding one fills a bounded main axis.
  # - On an UNBOUNDED main axis there is nothing to fill: the rest is max_i ceil(n_i * T / f_i) over the
  #   Expanded children (n_i its natural extent, f_i its flex, T the flex sum; Flutter's RenderFlex rule), so
  #   every Expanded child gets at least its natural size and measure(tight(measure(c))) == measure(c). A min
  #   main extent above that goes to the Expanded children too.
  # Each child is measured once per plan (an Expanded child twice on an unbounded main axis: its natural, then
  # its share). ONE computation: measure keeps its last two plans under the stack's layout revision and the zoom
  # (`@flex_plans`, KeptPlans), and perform_layout takes its size from measure and its children's boxes from the
  # plan that measure kept - so what the plan reads (every child below, padding, spacing) is read in measure, and a
  # stack asked again for the same constraints - by its Expanded's own layout, by the other plan of the stack
  # above, by its own layout - answers without re-planning; nested Expanded children cost a constant number of
  # plans per level; a parent laying the stack out at another bound re-plans.
  # Across, a column keeps every child at its start (left) edge; a row (HStack) centres every child, Expanded ones
  # too, in the band of its tallest child (`center_offsets`). The band is the tallest CHILD, not the stack's cross
  # extent: a row stretched taller (a min height) keeps its band at the top.
  #
  # The arithmetic is on THE LAYOUT GRID (Fixed): every sum is exact, so measure and layout agree and the
  # Expanded parts tile the space they split. Each Float64 enters once, through `Fixed.from` / `Fixed.extent`,
  # and leaves exactly through `to_f64`. Unbounded (INFINITY) is a nil bound and never enters arithmetic.
  #
  # A value the grid cannot hold: a CHILD's extent counts as zero (`Fixed.extent`; the child's own bounds are
  # skipped and reported by the unpaintable gates); this widget's OWN input (a bound, padding, spacing) faults
  # it (Widget#fault_layout!), and its measure answers Size.zero. An extent past the grid's range (a flex rule
  # result) stays a value: the children laid out at it fault through `input_fault`.
  module FlexLayout
    enum Axis
      Horizontal
      Vertical
    end

    abstract def padding : Float64
    abstract def spacing : Float64

    # One measure's or layout's plan: the stack's extents, the rest the Expanded children share and their flex
    # sum, the padding and spacing (read once), a fixed child's constraint and the cross bound every child gets
    private record FlexPlan, main : Fixed, cross : Fixed, rest : Fixed, flex : Int64, pad : Fixed, sp : Fixed,
      free : BoxConstraints, cross_bound : Float64

    # A kept plan: the size, what the layout places by - the rest the Expanded children share and their flex sum, the
    # padding and spacing, the cross bound (a fixed child's constraint follows from it) - and on a row each child's
    # cross offset (by child index; nil on a column)
    private record FlexKept, size : Size, rest : Fixed, flex : Int64, pad : Fixed, sp : Fixed, cross_bound : Float64,
      offsets : Array(Fixed)?

    # The last two plans, each under the key it holds for: the constraints, this stack's layout revision and the
    # zoom and font epochs (Widget.measure_epoch). A write to what a plan read - padding, spacing, a child's answer that moved - bumps this revision (the
    # layout input channel: the stack is the reader of its own fields, the asker of its children's answers); a zoom
    # or a font is keyed by its epoch. Two, for the order the questions come in: on an unbounded main axis a plan asks an
    # Expanded's stack its natural, then its share, and the next plan (the stack above measured, then laid out)
    # asks the same two again - measure(tight(measure(c))) == measure(c) keeps the levels below asking the same
    # ones - so the alternation answers from the two kept; the one question a layout adds per level (the share at
    # the tighter cross bound the Expanded's fill gives) is planned once. Re-planned per question, nested ones cost
    # a plan count growing per level.
    Widget.kept_plans flex_plans : FlexKept


    # A row's cross rule, its ONE owner (a stack's row and each row of a FlowLayout): each extent recorded from
    # index `from` on becomes its offset, `pad + (band - extent) // 2` - centred in the band by floor onto the
    # grid, within 1/512 px of the exact half. A short label then lines up with the taller button beside it.
    def self.center_offsets(extents : Array(Fixed), from : Int32, band : Fixed, pad : Fixed) : Nil
      (from...extents.size).each { |i| extents[i] = pad + (band - extents[i]) // 2 }
    end

    def perform_measure(constraints : BoxConstraints) : Size
      return Size.zero if flex_fault(constraints) # perform_layout faults; measure agrees
      @flex_plans.fetch(plan_key(constraints)) do
        offsets = stack_axis.horizontal? ? [] of Fixed : nil
        plan = flex_plan(constraints, offsets)
        FlexLayout.center_offsets(offsets, 0, offsets.max? || Fixed::ZERO, plan.pad) if offsets
        FlexKept.new(flex_size(plan.main, plan.cross), plan.rest, plan.flex, plan.pad, plan.sp, plan.cross_bound, offsets)
      end.size
    end

    def perform_layout(constraints : BoxConstraints, position : Vec2)
      if reason = flex_fault(constraints)
        fault_layout!(position, reason)
        return
      end
      # through the plain `bounds=` property: a module that assigns @bounds itself would re-declare the ivar
      # (nilable) in every includer
      self.bounds = Rect.new(position, measure(constraints))
      plan = @flex_plans.for_layout(plan_key(constraints))
      offsets = plan.offsets
      free = free_constraints(plan.cross_bound)

      split = Fixed::Split.new(plan.rest, plan.flex)
      main = plan.pad
      @children.each_with_index do |child, i|
        child_constraints =
          child.flex > 0 ? share_constraints(split.take(child.flex), plan.cross_bound) : free
        child.layout(child_constraints, flex_vec(main, offsets ? offsets[i] : plan.pad))
        # Advance by what the child ACTUALLY occupies, not its measure: a skipped child keeps its previous size,
        # and a fresh measure can disagree with it - that gap let a stale subtree be overrun by its neighbour.
        main += main_of(child.bounds.size) + plan.sp
      end
    end

    private def flex_fault(constraints : BoxConstraints) : String?
      constraints.input_fault({"padding", padding}, {"spacing", spacing})
    end

    # Only once `flex_fault` said nil. `offsets` (a row's layout): each child's measured cross extent, by index.
    private def flex_plan(constraints : BoxConstraints, offsets : Array(Fixed)?) : FlexPlan
      pad = Fixed.from(padding)
      sp = Fixed.from(spacing)
      pad2 = pad * 2
      # `deflate` floors at zero on a bounded axis only, so an unbounded axis stays INFINITY (never Float64::MAX)
      inner = constraints.deflate(pad2)
      cross_bound = cross_of(inner.max_width, inner.max_height)
      free = free_constraints(cross_bound)
      main_bound = Fixed.from_bound(main_of(constraints.max_width, constraints.max_height))
      if @children.empty?
        main, cross = constrain(constraints, pad2, pad2)
        return FlexPlan.new(main, cross, Fixed::ZERO, 0_i64, pad, sp, free, cross_bound)
      end
      total_flex = @children.sum(0_i64) { |child| child.flex.to_i64 }

      # Pass 1: the fixed children at their natural main extent; on an unbounded main axis each Expanded child's
      # natural extent too, for the flex rule
      fixed = Fixed::ZERO
      cross = Fixed::ZERO
      rule = Fixed::ZERO
      @children.each do |child|
        if child.flex > 0
          rule = rule.max(main_of(child.measure(free)).scale_ceil(total_flex, child.flex)) unless main_bound
          offsets << Fixed::ZERO if offsets
        else
          size = child.measure(free)
          fixed += main_of(size)
          extent = cross_of(size)
          cross = cross.max(extent)
          offsets << extent if offsets
        end
      end
      spacing_total = sp * (@children.size - 1)
      main, _ = constrain(constraints, fixed + spacing_total + rule + pad2, Fixed::ZERO)
      main = main_bound if main_bound && total_flex > 0 # an Expanded child fills a bounded main axis
      rest = (main - pad2 - fixed - spacing_total).max(Fixed::ZERO)

      # Pass 2: each Expanded child at its share - the constraint it is laid out with
      if total_flex > 0
        split = Fixed::Split.new(rest, total_flex)
        @children.each_with_index do |child, i|
          next unless child.flex > 0
          extent = cross_of(child.measure(share_constraints(split.take(child.flex), cross_bound)))
          cross = cross.max(extent)
          offsets[i] = extent if offsets
        end
      end
      _, cross = constrain(constraints, main, cross + pad2)
      FlexPlan.new(main, cross, rest, total_flex, pad, sp, free, cross_bound)
    end

    # Smallest main extent at the cross extent `cross`: the children's minimums stacked, each at the padded inner
    # cross bound
    private def flex_min_main(cross : Float64) : Float64
      pad2 = Fixed.extent(padding) * 2
      return pad2.to_f64 if @children.empty?
      inner_cross = Fixed.inner_bound(cross, pad2)
      total = Fixed.extent(spacing) * (@children.size - 1)
      @children.each { |child| total += Fixed.extent(min_main_of(child, inner_cross)) }
      (total + pad2).to_f64
    end

    # Smallest cross extent at the main extent `main`: the largest child minimum, each at the main extent it is
    # laid out at - a fixed child unbounded, an Expanded child its share of the same rest as layout's (a bounded
    # query: the inner extent less the fixed children's naturals and the spacing; an unbounded or non-convertible
    # one: the flex rule over the naturals). A min query has no cross bound: the naturals are measured at cross
    # INFINITY (a fixed child whose main extent depends on its cross bound may be laid out narrower or wider).
    # The naturals are measured only when an Expanded child exists.
    private def flex_min_cross(main : Float64) : Float64
      pad2 = Fixed.extent(padding) * 2
      return pad2.to_f64 if @children.empty?
      total_flex = @children.sum(0_i64) { |child| child.flex.to_i64 }
      inner_main = Fixed.query_bound(main).try { |m| (m - pad2).max(Fixed::ZERO) }
      free = free_constraints(Float64::INFINITY)
      cross = Fixed::ZERO
      fixed = Fixed::ZERO
      rule = Fixed::ZERO
      @children.each do |child|
        if child.flex > 0
          rule = rule.max(main_of(child.measure(free)).scale_ceil(total_flex, child.flex)) unless inner_main
        else
          cross = cross.max(Fixed.extent(min_cross_of(child, Float64::INFINITY)))
          fixed += main_of(child.measure(free)) if total_flex > 0 && inner_main
        end
      end
      if total_flex > 0
        rest = inner_main.try { |m| (m - fixed - Fixed.extent(spacing) * (@children.size - 1)).max(Fixed::ZERO) } || rule
        split = Fixed::Split.new(rest, total_flex)
        @children.each do |child|
          next unless child.flex > 0
          cross = cross.max(Fixed.extent(min_cross_of(child, split.take(child.flex).to_f64)))
        end
      end
      (cross + pad2).to_f64
    end

    # ----------------------------------------------------------------------------------------------- the axis

    private def main_of(size : Size) : Fixed
      Fixed.extent(stack_axis.horizontal? ? size.width : size.height)
    end

    private def cross_of(size : Size) : Fixed
      Fixed.extent(stack_axis.horizontal? ? size.height : size.width)
    end

    private def main_of(width : Float64, height : Float64) : Float64
      stack_axis.horizontal? ? width : height
    end

    private def cross_of(width : Float64, height : Float64) : Float64
      stack_axis.horizontal? ? height : width
    end

    private def flex_size(main : Fixed, cross : Fixed) : Size
      stack_axis.horizontal? ? Fixed.size(main, cross) : Fixed.size(cross, main)
    end

    private def flex_vec(main : Fixed, cross : Fixed) : Vec2
      stack_axis.horizontal? ? Fixed.vec(main, cross) : Fixed.vec(cross, main)
    end

    # `BoxConstraints#constrain` along the axes: {main, cross}
    private def constrain(constraints : BoxConstraints, main : Fixed, cross : Fixed) : {Fixed, Fixed}
      if stack_axis.horizontal?
        constraints.constrain(main, cross)
      else
        w, h = constraints.constrain(cross, main)
        {h, w}
      end
    end

    # A fixed child: its natural main extent (unbounded), at most `cross` across
    private def free_constraints(cross : Float64) : BoxConstraints
      if stack_axis.horizontal?
        BoxConstraints.loose(Size.new(Float64::INFINITY, cross))
      else
        BoxConstraints.loose(Size.new(cross, Float64::INFINITY))
      end
    end

    # An Expanded child: exactly its share along the main axis (it must fill), at most `cross` across
    private def share_constraints(share : Fixed, cross : Float64) : BoxConstraints
      s = share.to_f64
      if stack_axis.horizontal?
        BoxConstraints.new(min_width: s, max_width: s, min_height: 0.0, max_height: cross)
      else
        BoxConstraints.new(min_width: 0.0, max_width: cross, min_height: s, max_height: s)
      end
    end

    private def min_main_of(child : Widget, cross : Float64) : Float64
      stack_axis.horizontal? ? child.min_intrinsic_width(cross) : child.min_intrinsic_height(cross)
    end

    private def min_cross_of(child : Widget, main : Float64) : Float64
      stack_axis.horizontal? ? child.min_intrinsic_height(main) : child.min_intrinsic_width(main)
    end
  end
end
