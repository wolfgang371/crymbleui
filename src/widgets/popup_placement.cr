require "../core/types"
require "../core/fixed"
require "../core/widget"

module CrymbleUI
  # WHERE A POPUP GOES, in window space - the one rule for every popup (a combo's list, a menu's dropdown, a context
  # menu, the DSL's `popup(x:, y:)`): it lies inside its window whenever it fits there, and is clamped into it
  # otherwise. Pure: rects in, a position out, on the layout grid (R2: snapped once, here). Popup#placed_position asks
  # it on every layout of the popup and Popup#follow_anchor whenever its anchor may have moved.
  #
  # Window space throughout: the anchor's rect is where the user SEES it (a control inside a scrolled or scaled
  # container included), and the area is the whole window at the origin - popups composite above the menubar, the
  # statusbar and every panel. This file meets the cursor, so it joins the containment tripwire
  # (spec/rendering/window_space_containment_spec.cr): it never reads absolute_bounds.
  module PopupPlacement
    # The rect `anchor` is drawn at: what a popup dropping from it hangs below (or above)
    def self.anchor_rect(anchor : Widget) : Rect
      anchor.viewport_bounds
    end

    # Where a popup may lie: the window's rect at the origin
    def self.area(window : Window) : Rect
      Rect.new(Vec2.zero, window.bounds.size)
    end

    # A popup of `size` dropping from `anchor`: at the anchor's x, below it if it fits there, else on the side with
    # more room - which is above whenever it fits above - then clamped into `area`. So a popup taller than the room on
    # either side covers part of its own anchor, and one taller than the window starts at the window's top.
    def self.place(anchor : Rect, size : Size, area : Rect) : Vec2
      room_below = area.bottom - anchor.bottom
      below = room_below >= size.height || room_below >= anchor.y - area.y
      clamp_into(Vec2.new(anchor.x, below ? anchor.bottom : anchor.y - size.height), size, area)
    end

    # `position` moved just far enough for a popup of `size` to lie inside `area`: on each axis its far edge pulled
    # in, then its near edge - so a popup larger than the area shows its top-left part
    def self.clamp_into(position : Vec2, size : Size, area : Rect) : Vec2
      Vec2.new(Fixed.snap_f(clamp_axis(position.x, size.width, area.x, area.right)),
        Fixed.snap_f(clamp_axis(position.y, size.height, area.y, area.bottom)))
    end

    private def self.clamp_axis(at : Float64, extent : Float64, near : Float64, far : Float64) : Float64
      pulled_in = {at, far - extent}.min
      {pulled_in, near}.max
    end
  end
end
