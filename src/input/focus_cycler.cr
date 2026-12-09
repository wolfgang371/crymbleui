require "../core/widget"
require "../core/types"

module CrymbleUI
  # Handles Tab/Shift-Tab focus cycling
  # Order: top-to-bottom, left-to-right (reading order)
  class FocusCycler
    # The Tab stops of `scope` - widgets that take the keyboard (Widget#takes_keyboard?), shown - in reading order:
    # (y, x). A WindowPanel is a wall for every walk but its own: from a panel Tab never leaves it, from the window
    # body it never enters one. Cost O(n + focusables * depth) (each stop's takes_keyboard? walks its chain): with a
    # tree's depth ~ log n that is O(n log n), CREDO-tolerated - classified so, no per-node cache kept for it.
    def collect_focusable_widgets(scope : Widget) : Array(Widget)
      focusables = [] of Widget
      collect_recursive(scope, scope, focusables)

      # Sort by reading order: primary Y (top-to-bottom), secondary X (left-to-right).
      focusables.sort_by! { |widget| reading_key(widget) }
      focusables
    end

    # The stop after (forward) or before `current` in `focusables` (reading order), wrapping; nil if there is none.
    # A current that is no stop - the holder disabled while it held the keyboard - is placed by where it sits, so
    # Tab moves on from there (ahead of a stop at its very place).
    def find_next(
      current : Widget?,
      focusables : Array(Widget),
      forward : Bool
    ) : Widget?
      return focusables.first? if current.nil?
      return nil if focusables.empty?

      index = if at = focusables.index(current)
                forward ? at + 1 : at - 1
              else
                key = reading_key(current)
                after = focusables.index { |widget| reading_key(widget) >= key } || focusables.size
                forward ? after : after - 1
              end
      focusables[index % focusables.size]
    end

    # PAINTED position, not laid-out: "reading order" is what the user sees, and widgets on either side of a scrolled
    # view are only comparable once both are in window space. Integers, for a stable sort (no float noise).
    private def reading_key(widget : Widget) : {Int32, Int32}
      bounds = widget.viewport_bounds
      {bounds.y.to_i, bounds.x.to_i}
    end

    private def collect_recursive(widget : Widget, scope : Widget, result : Array(Widget))
      return if widget.is_a?(WindowPanel) && !widget.same?(scope)
      result << widget if widget.takes_keyboard?

      # Don't recurse into focus scope widgets (e.g., VirtualMatrix)
      # Their children are managed internally, not part of the tab order
      return if widget.is_focus_scope?

      widget.children.each do |child|
        collect_recursive(child, scope, result) if widget.shows?(child)
      end
    end
  end
end
