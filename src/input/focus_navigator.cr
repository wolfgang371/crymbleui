require "../core/widget"
require "../core/types"

module CrymbleUI
  # An arrow key's direction: the axis it moves along (`vertical?`: y for Up and Down, x for Left and Right) and its
  # sign (`forward?`: toward larger coordinates, Down and Right). A Symbol literal autocasts to it (`navigate(:right)`).
  enum Direction
    Up
    Down
    Left
    Right

    def vertical? : Bool
      up? || down?
    end

    def forward? : Bool
      down? || right?
    end
  end

  # Spatial navigation algorithm for arrow key focus movement
  # Uses geometric analysis to find the "best" widget in a given direction
  #
  # Algorithm (written once: along the arrow's axis and across it):
  # 1. Filter widgets that are in the correct direction
  # 2. Score candidates based on:
  #    - Alignment (prefer same row/column - widgets with overlapping secondary axis)
  #    - Distance (prefer closer widgets)
  # 3. Return widget with best (lowest) score; of equal scores, the first candidate
  #
  # Container containment:
  # - The nearest arrow scope above the focused widget (one that answers Widget#arrow_axes: a ScrollView, by its
  #   direction) restricts the arrow keys:
  #   - Vertical ScrollView: only up/down allowed
  #   - Horizontal ScrollView: only left/right allowed
  #   - Both ScrollView: all directions allowed
  #   and they move only among the widgets of that same scope
  # - Navigation at boundaries returns nil (focus stays on current widget)
  class FocusNavigator
    # Find the best neighbor widget in the given direction
    # Returns nil if no suitable neighbor found
    def find_neighbor(current : Widget, candidates : Array(Widget), direction : Direction) : Widget?
      if scope = arrow_scope(current)
        # Block perpendicular navigation based on the scope's axes
        axes = scope.arrow_axes
        return nil if axes && !axes.both? && axes.vertical? != direction.vertical?

        # Only search within the same scope - no fallback to other panels
        candidates = candidates.select { |w| arrow_scope(w) == scope }
      end
      find_neighbor_spatial(current, candidates, direction)
    end

    # The nearest ancestor that confines the arrows (Widget#arrow_axes answers), or nil
    private def arrow_scope(widget : Widget) : Widget?
      widget.find_ancestor { |node| !node.arrow_axes.nil? }
    end

    # Core spatial navigation algorithm
    private def find_neighbor_spatial(current : Widget, candidates : Array(Widget), direction : Direction) : Widget?
      # PAINTED positions throughout: "the next one up" is a statement about the screen, and a
      # candidate inside a scrolled view is not where its laid-out bounds say it is.
      current_bounds = current.viewport_bounds

      # Filter out current widget and find widgets in the correct direction
      in_direction = candidates.select do |candidate|
        next false if candidate == current
        in_direction?(current_bounds, candidate.viewport_bounds, direction)
      end

      # The candidate with the best (lowest) score
      in_direction.min_by? { |candidate| calculate_navigation_score(current_bounds, candidate.viewport_bounds, direction) }
    end

    private def bounds_center(rect : Rect) : Vec2
      Vec2.new(rect.x + rect.width / 2.0, rect.y + rect.height / 2.0)
    end

    # Minimum distance threshold to count as "in direction"
    # Prevents floating-point layout errors from creating false positives
    # (e.g., two widgets in the same column differing by 0.0001 pixels)
    DIRECTION_THRESHOLD = 1.0

    # Check if target is in the given direction from source
    # Requires the target's centre more than DIRECTION_THRESHOLD pixels ahead AND an overlap across the axis:
    # - For left/right: requires vertical overlap (same row)
    # - For up/down: requires horizontal overlap (same column)
    private def in_direction?(source_bounds : Rect, target_bounds : Rect, direction : Direction) : Bool
      from = along(bounds_center(source_bounds), direction)
      to = along(bounds_center(target_bounds), direction)
      ahead = direction.forward? ? to > from + DIRECTION_THRESHOLD : to < from - DIRECTION_THRESHOLD
      return false unless ahead
      a_start, a_end = across_span(source_bounds, direction)
      b_start, b_end = across_span(target_bounds, direction)
      a_start < b_end && a_end > b_start
    end

    # Calculate navigation score (lower = better)
    # Considers: distance along the axis and alignment (the centres' offset across it)
    private def calculate_navigation_score(current : Rect, target : Rect, direction : Direction) : Float64
      current_center = bounds_center(current)
      target_center = bounds_center(target)

      # Overlapping widgets get a small penalty for an offset centre, the heavy one is for an overlap of exactly 0:
      # in_direction? admits a candidate with a zero extent across the axis (either rect), whose overlap is 0
      current_start, current_end = across_span(current, direction)
      target_start, target_end = across_span(target, direction)
      overlap = Math.min(current_end, target_end) - Math.max(current_start, target_start)
      weight = overlap > 0.0 ? 0.1 : 3.0

      # Combined score: primary distance + secondary offset penalty
      (along(target_center, direction) - along(current_center, direction)).abs +
        (across(target_center, direction) - across(current_center, direction)).abs * weight
    end

    # A point's coordinate along the arrow's axis (y for up/down), and across it
    private def along(point : Vec2, direction : Direction) : Float64
      direction.vertical? ? point.y : point.x
    end

    private def across(point : Vec2, direction : Direction) : Float64
      direction.vertical? ? point.x : point.y
    end

    # A rect's extent across the arrow's axis: its start and end edge (x for up/down)
    private def across_span(rect : Rect, direction : Direction) : {Float64, Float64}
      direction.vertical? ? {rect.x, rect.x + rect.width} : {rect.y, rect.y + rect.height}
    end
  end
end
