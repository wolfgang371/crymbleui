module CrymbleUI
  # A widget that an outside-click or ESC tears down — the menu dismissal set (a MenuBar has nothing
  # to tear down: its menu mode is derived from its menus, MenuBar#menu_system_active).
  # `App#close_all_menus` dismisses every `Dismissable` in the widget tree; `dismiss_overlay`
  # returns whether it was actually open/active, so the caller can report "something closed".
  #
  # Asked via `is_a?(Dismissable)` — the capability-module pattern (like `Draggable`) — so the
  # generic App never type-checks `Menu`.
  module Dismissable
    # Tear this overlay down (close the menu). Returns true iff it
    # was open/active (i.e. this dismissal actually closed something).
    abstract def dismiss_overlay : Bool
  end
end
