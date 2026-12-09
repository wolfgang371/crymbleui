require "../core/widget"
require "../core/types"

module CrymbleUI
  # Wrapper widget that tells HStack/VStack to expand this child to fill remaining space.
  #
  # Usage:
  #   hstack do
  #     text("Label")
  #     expanded { text_input(id: "main") }  # Fills remaining width
  #     expanded(flex: 2) { content }        # Gets 2x the space
  #     expanded(fit: :loose) { button }     # Allocates space, child uses natural size
  #   end
  class Expanded < Widget
    # If fill_area is true, fill both axes (container use case)
    # If fill_area is false (default), fill only tight axis (flexible item use case)
    getter fill_area : Bool

    # Flex factor for proportional distribution (default 1): a positive weight. Higher values get proportionally
    # more space. A flex <= 0 has no share (and on an unbounded main axis no natural-size rule: n / f) and is
    # refused here, at construction, where it is written - never met mid-layout.
    getter flex : Int32

    # How the child is laid out in the space it is given (a Symbol literal names one: `fit: :loose`)
    enum Fit
      Tight # the child is forced to fill its space (the default)
      Loose # the child takes its natural size within its space
    end

    getter fit : Fit

    def initialize(id : String? = nil, @fill_area : Bool = false, @flex : Int32 = 1, @fit : Fit = Fit::Tight)
      raise ArgumentError.new("Expanded flex must be >= 1, got #{@flex}") if @flex <= 0
      super(id: id)
    end

    # It holds ONE child (a spacer: none): refused where a second one is added, before anything changes. The one it
    # has, added again, is no second child.
    protected def adopt(child : Widget, at : Int32? = nil) : Nil
      if (one = @children.first?) && !one.same?(child)
        raise ArgumentError.new("#{one_list_name} takes one child (it has a #{one.class.name.split("::").last}): " \
                                "wrap several in a vstack or hstack")
      end
      super
    end

    # measure(c) is the size it is laid out at under c (`own_size`)
    # Its size, kept (KeptPlans: its two last questions - a stack on an unbounded axis asks its natural, then its
    # share), so its own layout's measure answers what its stack just asked without measuring its child again
    kept_plans plans : Size

    def perform_measure(constraints : BoxConstraints) : Size
      @plans.fetch(plan_key(constraints)) { own_size(constraints) }
    end

    # Its floors are its child's: the flex contributes nothing of its own (PassThrough's intrinsics; its own
    # measure and layout below)
    include PassThrough

    def perform_layout(constraints : BoxConstraints, position : Vec2)
      size = measure(constraints)
      @plans.for_layout(plan_key(constraints))
      @bounds = Rect.new(position, size)
      return unless child = @children.first?
      # Loose - the child laid out at c loosened, the box own_size measured it in; Tight (the default) - it fills
      # its size
      child.layout(@fit.loose? ? constraints.loosen : BoxConstraints.tight(size), Vec2.zero)
    end

    # Its size under `c`, along each axis: fill_area fills a bounded axis; a tight axis (the stack's share) takes
    # the bound; otherwise the child's size, clamped (nothing for a spacer). The child is measured only when an
    # axis needs it, with the constraint layout gives it: `c` (Tight - it is laid out at its measured size), or
    # `c` loosened (Loose - laid out at `c` loosened too, so a child taller at a forced width than at its natural
    # one answers its loose height).
    private def own_size(c : BoxConstraints) : Size
      w = own_extent(c.min_width, c.max_width)
      h = own_extent(c.min_height, c.max_height)
      if w.nil? || h.nil?
        natural = @children.first?.try(&.measure(@fit.loose? ? c.loosen : c)) || Size.zero
        w ||= natural.width.clamp(c.min_width, c.max_width)
        h ||= natural.height.clamp(c.min_height, c.max_height)
      end
      Size.new(w, h)
    end

    private def own_extent(min : Float64, max : Float64) : Float64?
      return max if @fill_area && max.finite?
      return max if min == max
      nil
    end
  end
end
