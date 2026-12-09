require "../core/widget"
require "../core/types"
require "../core/font_scalable"
require "../dsl/primitive_builder"

module CrymbleUI
  # Internal header widget for TreeNode - renders the triangle indicator and header text.
  # This is a leaf widget (no children) so its paint covers only the header area, not the TreeNode's
  # whole bounds (which a TreeNode rendering its own primitives would repaint under its children).
  class TreeNodeHeader < Widget
    include PrimitiveBuilder
    include FontScalable

    TRIANGLE_SIZE = TreeNode::TRIANGLE_SIZE
    INDENT = TreeNode::INDENT
    HEADER_PADDING = TreeNode::HEADER_PADDING

    @header : String

    # Theme colors resolve live (nil = follow Theme.current; explicit value wins)
    theme_property text_color, text_default
    theme_property indicator_color, text_default

    def initialize(
      @header : String,
      font_scale : Int32 = 0,
      text_color : ThemeColor? = nil,
      indicator_color : ThemeColor? = nil,
      id : String? = nil
    )
      @text_color = text_color
      @indicator_color = indicator_color
      @font_scale.set(font_scale)
      super(id: id)
    end

    def label : String?
      "header"
    end

    # The expanded state is the parent TreeNode's single source of truth -- read it
    # here, NOT a stored copy. Reading it in to_primitives auto-captures the TreeNode's
    # `expanded` Source, so any change re-renders the triangle with no layout push.
    def expanded? : Bool
      parent.as?(TreeNode).try(&.expanded) || false
    end

    def perform_measure(constraints : BoxConstraints) : Size
      header_size = measure_text(@header, font_size)
      header_height = header_size.height + HEADER_PADDING * 2
      header_width = INDENT + header_size.width + HEADER_PADDING * 2
      constraints.constrain(Size.new(header_width, header_height))
    end

    include LeafLayout

    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      header_size = measure_text(@header, font_size)
      header_height = header_size.height + HEADER_PADDING * 2

      # Triangle center position
      tri_cx = TRIANGLE_SIZE + 2.0
      tri_cy = header_height / 2.0

      primitives do
        if expanded?
          # Downward-pointing triangle (expanded)
          fill_triangle(
            Vec2.new(tri_cx - TRIANGLE_SIZE/2, tri_cy - TRIANGLE_SIZE/3),
            Vec2.new(tri_cx + TRIANGLE_SIZE/2, tri_cy - TRIANGLE_SIZE/3),
            Vec2.new(tri_cx, tri_cy + TRIANGLE_SIZE/2),
            indicator_color
          )
        else
          # Right-pointing triangle (collapsed)
          fill_triangle(
            Vec2.new(tri_cx - TRIANGLE_SIZE/3, tri_cy - TRIANGLE_SIZE/2),
            Vec2.new(tri_cx + TRIANGLE_SIZE/2, tri_cy),
            Vec2.new(tri_cx - TRIANGLE_SIZE/3, tri_cy + TRIANGLE_SIZE/2),
            indicator_color
          )
        end

        # Header text — vertically centered to line up with the triangle (tri_cy)
        text_x = INDENT
        text_y = vcentered_text_y(header_height, font_scale)
        draw_text(@header, Vec2.new(text_x, text_y), chain_enabled? ? text_color : text_color.dimmed, font_scale)
      end
    end

    # Clicking the header toggles the parent TreeNode
    def on_click
      if tree_node = parent.as?(TreeNode)
        tree_node.toggle
      end
    end

    # Header is clickable
    def focusable? : Bool
      true
    end

    def takes_activation_keys? : Bool
      true
    end
  end

  # Collapsible tree node widget with triangle indicator and header text
  #
  # TreeNode is a PURE CONTAINER - it has no to_primitives of its own.
  # The header (triangle + text) is rendered by a TreeNodeHeader child widget.
  # A header change then repaints the header's span only, not the whole node under its children.
  #
  # Usage:
  #   tree_node("Root", expanded: true) do
  #     text("Child 1")
  #     tree_node("Nested") do
  #       text("Child 2")
  #     end
  #   end
  class TreeNode < Widget
    INDENT = 20.0
    TRIANGLE_SIZE = 8.0
    HEADER_PADDING = 4.0

    # Header text
    @header : String

    # Whether the node is expanded (children visible)
    reactive_property expanded : Bool = false, reconcile: true

    # Theme colors resolve live (nil = follow Theme.current; explicit value wins)
    theme_property text_color, text_default
    theme_property indicator_color, text_default

    # Click callback for toggle
    property on_toggle_callback : Proc(Nil)?

    # The header child widget (always first child)
    @header_widget : TreeNodeHeader

    def initialize(
      @header : String,
      expanded : Bool = false,
      id : String? = nil,
      font_scale : Int32 = 0,
      text_color : ThemeColor? = nil,
      indicator_color : ThemeColor? = nil,
      on_toggle : Proc(Nil)? = nil
    )
      @expanded = Source(Bool).new(expanded)
      @_build_expanded = expanded
      @text_color = text_color
      @indicator_color = indicator_color
      super(id: id)
      @on_toggle_callback = on_toggle

      # Create header as first child - it renders the triangle + header text.
      # Forward the nullable ivars (not the getters) so a nil stays nil and the
      # header resolves the theme color LIVE itself (snapshot-drop).
      # Its id follows the node's (a Tabs' headers' do), so a user's act on it - the click that opens the section - can
      # name it.
      @header_widget = TreeNodeHeader.new(
        @header,
        id: id.try { |own| "#{own}_header" },
        font_scale: font_scale,
        text_color: @text_color,
        indicator_color: @indicator_color
      )
      add_child(@header_widget)
    end

    # Override label for path_id generation
    def label : String?
      @header
    end

    # DSL children (excludes the internal header widget)
    def dsl_children : Array(Widget)
      @children.size > 1 ? @children[1..] : [] of Widget
    end

    # The header, and the children only while expanded (a collapsed section's widgets do not act: Widget#acts?)
    def shows?(child : Widget) : Bool
      expanded || child.same?(@header_widget)
    end

    # The walk's plan: the size, whether it was expanded, each shown child's height budget. ONE computation:
    # measure keeps it (KeptPlans, keyed by the constraints, the revision, the zoom and the font) and perform_layout lays the
    # children out by the plan measure kept - `expanded` is read in measure.
    private record TreePlan, size : Size, expanded : Bool, budgets : Array(Float64)

    kept_plans plans : TreePlan


    # Measure header + children (if expanded): the walk perform_layout lays them out by
    def perform_measure(constraints : BoxConstraints) : Size
      Widget::Counters.measure_count &+= 1
      @plans.fetch(plan_key(constraints)) do
        budgets = [] of Float64
        open = expanded
        TreePlan.new(tree_size(constraints, open, budgets), open, budgets)
      end.size
    end

    # The header loose in `c`, measured as it is laid out
    private def header_constraints(c : BoxConstraints) : BoxConstraints
      BoxConstraints.loose(Size.new(c.max_width, c.max_height))
    end

    # ONE budget walk for measure and layout: each child, indented, at most `c.max_width - INDENT` wide, and as tall
    # as the height left under the header and the children above it (by their measure). `budgets` (layout): each
    # child's height budget, recorded.
    private def tree_size(c : BoxConstraints, open : Bool, budgets : Array(Float64)) : Size
      header_size = @header_widget.measure(header_constraints(c))
      total_height = header_size.height
      max_width = header_size.width
      if open
        child_width = {c.max_width - INDENT, 0.0}.max         # INFINITY stays unbounded
        remaining = {c.max_height - header_size.height, 0.0}.max # likewise
        dsl_children.each do |child|
          budgets << remaining
          child_size = child.measure(BoxConstraints.loose(Size.new(child_width, remaining)))
          total_height += child_size.height
          max_width = Math.max(max_width, child_size.width + INDENT)
          remaining = {remaining - child_size.height, 0.0}.max
        end
      end
      c.constrain(Size.new(max_width, total_height))
    end

    # Min height = header + (expanded ? Σ dsl_children.min at the indented width). Mirrors measure's
    # header + indented-children stacking, composing children's min instead of natural.
    def perform_min_intrinsic_height(width : Float64) : Float64
      h = @header_widget.min_intrinsic_height(width)
      if expanded
        dsl_children.each do |child|
          h += child.min_intrinsic_height((width - INDENT).clamp(0.0, width))
        end
      end
      h
    end

    # Min width = MAX(header, INDENT + each expanded child) — width is the CROSS axis, so MAX (not the Σ
    # the height version uses); children are indented by INDENT. The width dual.
    def perform_min_intrinsic_width(height : Float64) : Float64
      w = @header_widget.min_intrinsic_width(height)
      if expanded
        dsl_children.each do |child|
          w = Math.max(w, INDENT + child.min_intrinsic_width(height))
        end
      end
      w
    end

    # Layout header and children, by the walk measure answers
    def perform_layout(constraints : BoxConstraints, position : Vec2)
      @bounds = Rect.new(position, measure(constraints))
      plan = @plans.for_layout(plan_key(constraints))
      budgets = plan.budgets

      # Layout header (always visible, first child)
      @header_widget.layout(header_constraints(constraints), Vec2.new(0.0, 0.0))

      # (No expanded push: the header pulls the TreeNode's `expanded` Source directly.)

      # Layout DSL children below header with indentation (positions relative to TreeNode), each with the budget
      # the walk measured it at
      if plan.expanded
        y_offset = @header_widget.bounds.height
        child_width = {constraints.max_width - INDENT, 0.0}.max
        dsl_children.each_with_index do |child, i|
          child.layout(BoxConstraints.loose(Size.new(child_width, budgets[i])), Vec2.new(INDENT, y_offset))
          # Position advances by what the child ACTUALLY occupies (a skipped child keeps its previous size, which
          # a fresh measure can contradict - that gap is how a stale subtree ends up overrun). The budgets stay
          # measure-derived: `measure` is bounded by them while `bounds` is not, so feeding bounds back in would
          # let one oversized child clamp the budget to zero and starve every later sibling.
          y_offset += child.bounds.height
        end
      else
        # Collapsed: reset dsl_children bounds to zero to prevent stale rendering.
        # Without this, children retain old bounds from the expanded state and get
        # rendered at stale positions during the next full_render pass.
        # Also invalidate constraints so re-expand triggers full perform_layout
        # (otherwise can_skip_layout? returns true → size stays 0×0).
        dsl_children.each(&.zero_bounds!)
      end
    end

    # Pure container - no primitives (header renders via TreeNodeHeader child)
    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      [] of DrawPrimitive
    end

    # Toggle expansion (called by TreeNodeHeader.on_click)
    def toggle
      self.expanded = !expanded # re-lays the node out
      @on_toggle_callback.try &.call
    end
  end
end
