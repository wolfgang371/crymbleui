require "../core/widget"
require "./combo_box_popup"

module CrymbleUI
  # THE CLOSED BOX AND ITS LIST, for both combo widgets (ComboBox, MultiComboBox): its keys and clicks, the one way its
  # list opens (open_list), the list's shared wiring (closing, Tab, the arrows of a typed open), the carry of an open
  # list over a rebuild, the focus guard while the keyboard moves into the list, and the hand-back when it closes.
  # What differs between the two is data each class gives through plain methods, bound statically (the module is
  # included per concrete class): `build_list` (the list, made for an open), `list_highlight` (the row the list's
  # highlight starts on, at an open and on a relist), and its own picks, added by its `wire_popup` after `super`.
  #
  # THE HOST'S CONTRACT. The host ANCHORS its list (mount_popup); it never positions it - the list places itself from
  # its anchor on every layout (Popup#placed_position) and follows it every frame (Window#follow_anchors). The host's
  # perform_layout calls `@current_popup.try(&.follow_anchor)`: load-bearing only for a host laid out outside the
  # window's pass (a grid's cell in the grid's flush, after the frame's follow) - inside it the overlay pass, which
  # comes after every host, places the list again. Over a rebuild the box put in place takes the open list (the
  # reconcile carries every anchored popup to its anchor's successor, App#carry_popups, and tells it: popup_carried -
  # the old box forgets it, the new one re-wires it and relists it with this build's items); a box that leaves its
  # tree lets go of it (leave_live_own). However the list closes, its window removes it and tells the box
  # (popup_closing). The box is open exactly while it holds its list (popup_open?: one fact, no flag beside it).
  #
  # The including widget declares @items, text_background_colors and background_color. Its one open entry is `expand`
  # (a click's release, Enter, a typed char, a grid's double-click all reach it), which runs through the gate
  # (Widget#act): a disabled combo does not open.
  module PopupHost
    # The closed box's chrome and font
    BORDER_WIDTH = 1.0
    PADDING      = 4.0
    FONT_SCALE   =   0
    # A list's height before it scrolls
    LIST_MAX_HEIGHT = 200.0

    # Its open list (NOT a child - its window's overlay): open exactly while it holds one (popup_open?)
    @current_popup : ComboBoxPopup? = nil

    # The box's width as made (nil: the constraint's, or a flat 200 px on an unbounded axis)
    @explicit_width : Float64?

    # True while the keyboard moves into the list's filter field (mount_popup): the box's resulting blur keeps it open
    @expanding : Bool = false

    # Fired on every change of the open list's filter text - typed, deleted or pasted - from its first character on
    # (the one that opens the list, when typed on the closed box); not when the list merely opens. Tells a consumer
    # the user is typing into this box, before anything is picked.
    property on_filter : Proc(String, Nil)? = nil

    def focusable? : Bool
      true
    end

    # The one open entry: a click's release, Enter, a typed character (its first filter character), a grid's
    # double-click - through the gate (Widget#act): a disabled combo does not open
    def expand(initial_char : Char? = nil) : Nil
      act { open_list(initial_char) }
    end

    # A character typed on the closed box opens its list filtered to it (type-ahead)
    def on_text_input(char : Char)
      expand(initial_char: char) if collapsed?
    end

    # The keyboard left the box (Tab, a click elsewhere): its list closes - not while the keyboard moves into it
    def on_blur
      collapse if popup_open? && !@expanding
    end

    # A grid's cursor moved away from the cell this box is: its list closes - not while the keyboard moves into it
    def deactivate_proxy_focus
      collapse if popup_open? && !@expanding
      super
    end

    # A left click's release opens the closed box
    def on_mouse_up(point : Vec2, button : MouseButton = MouseButton::Left)
      expand if collapsed? && button == MouseButton::Left
    end

    # Enter opens the closed box; Escape closes its list
    def on_key_down(key : SF::Keyboard::Key, control : Bool, shift : Bool, alt : Bool = false) : Bool
      if collapsed? && (key.return? || key.enter?)
        expand
        return true
      end
      if popup_open? && key == SF::Keyboard::Key::Escape
        collapse
        return true
      end
      false
    end

    include LeafLayout

    # A leaf's layout (no children), and an open list follows the box (the host's contract)
    def perform_layout(constraints : BoxConstraints, position : Vec2)
      super
      @current_popup.try(&.follow_anchor)
    end

    # Its @[Reconcile] state carried (auto_copy_reconcile_properties), then the base widget's
    def copy_state_from(old_widget : Widget)
      auto_copy_reconcile_properties(old_widget)
      super
    end

    # The width the closed box's content needs - the drawn string ("»" and the shown value at its natural width)
    # plus the chrome around it. Deliberately neither `measure` (which fills its constraint) nor
    # `min_intrinsic_width` (a resize FLOOR that WindowPanel feeds into panel_min_width). See TextInput#content_width.
    def content_width : Float64
      PopupHost.content_width_for(shown_value(nil))
    end

    # The same for a value, without a box
    def self.content_width_for(value : String, font_size : Float64 = FontSizing.calculate_size(FONT_SCALE)) : Float64
      Widget.measure_text("»#{value}", font_size).width + (PADDING + BORDER_WIDTH) * 2
    end

    # The closed box measures the string it paints, "»" and its shown value (asked with no width: its natural one)
    def perform_measure(constraints : BoxConstraints) : Size
      display_text = "»#{shown_value(nil)}"
      font_size = FontSizing.calculate_size(FONT_SCALE)
      text_size = Widget.measure_text(display_text, font_size)

      # Height: tight constraints → fill exactly; loose → natural, clamped to max.
      # (Same idiom as TextInput#measure — the two share matrix cells: a tight
      # height fills a merged VirtualMatrix row-header spanning several record
      # rows, e.g. a factored-out reference header.)
      height = text_size.height + (PADDING + BORDER_WIDTH) * 2
      if constraints.min_height == constraints.max_height && constraints.max_height.finite?
        height = constraints.max_height  # Tight: fill cell (e.g., merged VirtualMatrix cells)
      elsif constraints.max_height.finite?
        height = Math.min(height, constraints.max_height)  # Loose: clamp down only
      end

      # Width: prefer explicit, then constraint max, then natural
      width = @explicit_width || constraints.max_width
      width = Math.min(width, constraints.max_width) if constraints.max_width.finite?
      width = 200.0 if !width.finite?

      Size.new(width, height)
    end

    # The closed box paints "»" and its shown value, fitted to its text box's width by the class if it fits text
    # (shown_value is handed the RAW width: the class subtracts what it draws besides its value)
    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      display_text = "»#{shown_value(bounds.width - PADDING * 2)}"
      local_bounds = Rect.new(0.0, 0.0, bounds.width, bounds.height)
      # A disabled combo renders dimmed and does not open (mirrors Button) — for
      # callers that keep the control in place when there's nothing to pick (e.g.
      # an app's merge-source picker when no branch is mergeable).
      txt_color = Theme.current.combo_text
      txt_color = txt_color.dimmed unless chain_enabled?

      primitives do
        # Background — override-able so callers can tint the cell (e.g. to
        # highlight a changed cell) without losing the combo widget.
        fill_background(bounds, background_color || Theme.current.combo_background)
        # Border
        draw_rect(local_bounds, Theme.current.combo_border)
        # Text (vertically centered in content area, matching TextInput alignment)
        content_y = BORDER_WIDTH + PADDING
        content_height = bounds.height - (BORDER_WIDTH + PADDING) * 2
        # Anchored as a BLOCK. A referenced value can carry line breaks — measure_text now
        # reserves a slot per line and SFML renders them natively — so at a row dragged tall
        # enough to read one, a collapsed reference cell centred as a single line would sit
        # at a different height from the text cell beside it, in the same row. Identical to
        # vcentered_text_y for a single line, at every box height.
        text_y = vcentered_block_y(content_height, TextLines.count(display_text), FONT_SCALE, content_y)
        text_pos = Vec2.new(PADDING, text_y)
        # Say so where the value is cut, BEFORE the clip so the band sits behind the glyphs.
        # Derived from the colour actually painted above — callers tint this cell — and
        # measuring the DRAWN string, since the "»" is part of it here.
        font_px = FontSizing.calculate_size(FONT_SCALE)
        mark_clipped_text(
          clipped_text_bands(Rect.new(PADDING, text_y, bounds.width - PADDING * 2, font_px),
            0.0, measure_text(display_text, font_px).width),
          on: background_color || Theme.current.combo_background)
        # X-only clip to the text's own box, so a long value stops where that box ends
        # instead of running over the padding and the border ring. Y stays unclipped: a
        # tight matrix cell centres a full-size font in a shorter box, so the glyphs
        # legitimately overhang it. The ring above is emitted OUTSIDE the clip and survives.
        clipped(Rect.new(PADDING, 0.0, bounds.width - PADDING * 2, bounds.height), within: local_bounds) do
          draw_text(display_text, text_pos, txt_color, FONT_SCALE)
        end
      end
    end

    # The list opens: made by the box (build_list), wired to it, mounted in its window; a character typed on the
    # closed box (`initial_char`) goes into its filter after the wiring - the first change on_filter hears. Only
    # mark_needs_render, never mark_needs_layout: a layout mark propagates up and rebuilds a grid's cells, which would
    # discard this box and orphan its list - and the list is the window's overlay, no child of the box.
    private def open_list(initial_char : Char?) : Nil
      return if popup_open?
      # A list lies in a window (Popup#placed_position): a box opened with none above it is the app's mistake
      window = find_window.not_nil!("#{self.class.name} opened with no window above it: its list has nowhere to lie")
      popup = build_list
      popup.type_to_filter = !initial_char.nil?
      wire_popup(popup)
      mount_popup(popup, window)
      initial_char.try { |char| popup.text_input.insert_char(char) }
      mark_needs_render
    end

    # The list's closing (Escape, a click outside it - App.handle_mouse_down -> Window.notify_overlays_of_click), its
    # filter changes (on_filter, read when it fires) and its filter field's owner keys (hand_back_key: Tab, and on a
    # typed open the arrows), pointed at THIS box: expanded INTO the including class's wire_popup beside its picks, so
    # all its closures share that method's one context (a method of its own would make a second one at every open).
    macro wire_list_shared(popup)
      {{popup}}.on_cancel = -> { collapse }
      {{popup}}.on_click_outside_callback = -> { collapse }
      {{popup}}.on_filter = ->(filter : String) { @on_filter.try &.call(filter); nil }
      {{popup}}.text_input.on_key = ->(key : SF::Keyboard::Key, shift : Bool) { hand_back_key({{popup}}, key, shift) }
    end

    # The keys the list's filter field offers this box (TextInput#on_key), asked when the key fires:
    # - Tab / Shift+Tab commit the highlighted value, then - inside a focus-scope (VirtualMatrix) - go to the scope so
    #   the grid cursor advances and focus stays in the matrix (true: the Tab-trap holds); standalone, false, so
    #   FocusManager cycles on - from this box, which the commit's collapse refocused, so Tab stays in the box's panel.
    # - An arrow after a typed open, inside a focus scope (a grid whose cell this box is): the open list commits its
    #   highlighted item and the arrow goes to the scope, true. Standalone, or after a clicked open: false - the filter
    #   field keeps the arrow (the highlight, the caret). The scope is the one the Tab asks for
    #   (FocusManager#popup_return: a box under a scope is one of its cells).
    # The arrows read the box's open list when they fire (a rebuild carry re-wires and replaces it).
    private def hand_back_key(popup : ComboBoxPopup, key : SF::Keyboard::Key, shift : Bool) : Bool
      if key.tab?
        popup.select_highlighted
        return false unless scope = focus_scope_ancestor
        scope.on_key_down(key, false, shift)
        return true
      end
      return false unless popup.type_to_filter? && (open = @current_popup) && (scope = focus_scope_ancestor)
      open.select_highlighted
      scope.on_key_down(key, false, false)
      true
    end

    # Open exactly while it holds its list (Menu#open? likewise)
    def popup_open? : Bool
      !@current_popup.nil?
    end

    def collapsed? : Bool
      @current_popup.nil?
    end

    def current_popup : ComboBoxPopup?
      @current_popup
    end

    # Its window closes its list (Window#remove_overlay - whoever asked: the box itself, the window's rule, the app,
    # the window leaving) and tells it first: the box forgets the list and shows itself closed, the flash stops.
    # Idempotent (only the box's own list). The keyboard is not moved here: a holder that left with the list goes back
    # at the frame's end (FocusManager#reconcile_focus).
    def popup_closing(popup : Popup) : Nil
      return unless (list = @current_popup) && list.same?(popup)
      list.stop_highlight_flash
      @current_popup = nil
      mark_needs_render
    end

    # Mount an already-constructed-and-wired popup in `window` (expand asks for the window before it builds one: a
    # box opened with no window above it raises): the box scrolled into view (a box the user scrolled out keeps the
    # keyboard; Enter on it opens its list where it is seen), anchored to this box, it joins the window's overlays, the box shows
    # itself open, and it is sized at least as wide as the box and laid out at once - with the overlay pass's own
    # constraints, so the size placed is the size drawn; it places itself, below the box or above it (Popup#placed_position). Then
    # the keyboard goes into its filter field (guarded, so the resulting on_blur does not collapse it).
    #
    # Does NOT call mark_needs_render — callers do that last (after any initial char).
    private def mount_popup(popup : ComboBoxPopup, window : Window)
      scroll_into_view # a list lives while its box is in view (Window#follow_anchors): the box comes into view first
      popup.anchor = self
      window.add_overlay(popup)
      @current_popup = popup

      natural = popup.measure(BoxConstraints.loose(Size.new(Float64::INFINITY, Float64::INFINITY))) # its natural width
      popup.explicit_width = {@explicit_width || viewport_bounds.width, natural.width}.max
      popup.layout(window.overlay_constraints, Vec2.zero)

      # Focus TextInput inside popup (guard to prevent on_blur from closing)
      @expanding = true
      popup.focus_text_input
      @expanding = false
    end

    # The list closes - Escape, a pick, a click outside it, the box's blur: it leaves, and the keyboard goes back
    # where it came from (hand_back_keyboard).
    def collapse : Nil
      return if collapsed?
      unmount_popup
      hand_back_keyboard
    end

    # The box leaves the live tree - a grid lets its cell go (a wheel scrolled it out), a rebuild left it out, an add
    # moved it into a detached tree: its open list leaves with it, for an anchored popup lives while its anchor is in the
    # live tree. The box hands nothing back: the focus scope it came from is no longer reachable from it. The keyboard was on the list's
    # filter field, which leaves with the list; at the end of the frame App reconciles a keyboard whose holder left
    # (FocusManager#note_released, App#finish_frame): it goes to the nearest focus scope still in the tree that the
    # leaving subtrees left - the grid that let the cell go - else nobody holds it.
    def leave_live_own : Nil
      super
      unmount_popup
    end

    # A rebuild carried the box this one replaces' open list here (App#carry_popups: anchored here now): this box
    # holds it, and the old one forgets it, so its release - the old tree is disposed after the rebuild - lets go of
    # nothing. Its callbacks re-pointed to this box, and it lists this build's items, the highlight where an open puts
    # it (ComboBoxPopup#relist: the same items change nothing).
    def popup_carried(popup : Popup, from old : Widget) : Nil
      list = @current_popup = popup.as(ComboBoxPopup)
      old.as(PopupHost).forget_popup
      wire_popup(list)
      list.relist(@items, list_highlight, text_background_colors)
    end

    protected def forget_popup : Nil
      @current_popup = nil
    end

    # The open list leaves its window (remove_overlay disposes it, and tells this box first: popup_closing). A popup
    # is mounted only in a window, and stays its overlay while open (a rebuild migrates it to the new window); one
    # the app removed has told the box already.
    private def unmount_popup : Nil
      @current_popup.try { |popup| popup.parent.as(Window).remove_overlay(popup) }
    end

    # The keyboard goes back where the list came from (FocusManager#popup_return: the box, or the grid it is a cell
    # of), the view following it - the user's close
    private def hand_back_keyboard : Nil
      return unless fm = Widget.focus_manager?
      fm.popup_return(self).try { |widget| fm.focus(widget) }
    end
  end
end
