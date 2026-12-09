require "../core/widget"
require "./focus_navigator"
require "./focus_cycler"
require "./focus_flash_controller"

module CrymbleUI
  # Manages keyboard focus for widgets. Only one widget can be focused at a time.
  #
  # THE PANEL IN FRONT HOLDS THE KEYBOARD. A panel raised at event time (a press in it or on its title bar,
  # Ctrl+Tab) is entered: the keyboard goes to the widget that last held it there, else the panel's home widget,
  # else its first Tab stop, else nobody - unless it is already inside. Tab, Shift+Tab and the arrows move among the
  # Tab stops of the keyboard's panel; from nobody they enter the front panel. App opens panels and hands the
  # keyboard on when its panel closes (App#settle_keyboard). See docs/LAYER_RENDERING_ARCHITECTURE.md "Keyboard and
  # panels".
  class FocusManager
    # Currently focused widget (nil = no focus)
    @focused_widget : Widget? = nil

    # Navigation components
    @navigator : FocusNavigator
    @cycler : FocusCycler
    @flash_controller : FocusFlashController

    def initialize
      @navigator = FocusNavigator.new
      @cycler = FocusCycler.new
      @flash_controller = FocusFlashController.new
    end

    # Get currently focused widget - the HOLDER of the keyboard, which a rebuild may have disabled
    def focused_widget : Widget?
      @focused_widget
    end

    # The holder while it takes the keyboard: where keys, text, Tab and activation go. A widget disabled while it
    # holds the keyboard keeps it and hears nothing - nothing jumps elsewhere, no on_blur runs mid-build, and Tab
    # moves on from where it is (FocusCycler#find_next). What the holder IS (KeyboardDispatch's Enter / Space
    # activation check, the keyboard's panel) still reads focused_widget: Enter on a disabled button is that
    # button's, and does nothing - it never falls through to a dialog's Enter = Ok.
    private def listener : Widget?
      @focused_widget.try { |w| w if w.takes_keyboard? }
    end

    # The widgets the subtrees leaving now left, innermost last (Widget#leave_tree: a grid letting a cell go, then
    # the window letting go of the open list of a box in it)
    @leaving_from = [] of Widget

    # The keyboard's holder left its tree: the widgets it left from, as @leaving_from was then (note_released); nil
    # while it has not. Set only while it holds: cleared when the keyboard is placed (focus - whoever is focused now
    # was put there after the leave) and when the holder comes back (note_rejoined), so set means the keyboard's
    # holder is out of its tree now. Read and cleared by reconcile_focus.
    @holder_left_from : Array(Widget)? = nil

    # A subtree leaves `from` for the block's length (Widget#leave_tree)
    def leaving(from : Widget, &) : Nil
      @leaving_from << from
      begin
        yield
      ensure
        @leaving_from.pop
      end
    end

    # A widget leaves its tree (Widget#release_own). When it holds the keyboard, App reconciles the keyboard after
    # the frame (App#finish_frame -> reconcile_focus): a key must not reach a widget no one sees, nor one that may
    # never come back.
    def note_released(widget : Widget) : Nil
      @holder_left_from = @leaving_from.dup if @focused_widget.same?(widget)
    end

    # A subtree joined the live tree (Widget#join_live_tree: re-added, an App's install, a grid cell an adapter handed
    # back): when the keyboard's holder left and is in it, its leave is undone - nothing to reconcile. O(depth) only
    # while a holder has left.
    def note_rejoined(subtree : Widget) : Nil
      return unless holder_left? && (holder = @focused_widget)
      @holder_left_from = nil if holder.widget_in_tree?(subtree)
    end

    # Whether the keyboard's holder is out of its tree (it left, and neither came back nor was the keyboard placed since)
    def holder_left? : Bool
      !@holder_left_from.nil?
    end

    # Focus a widget (or clear focus with nil): on_blur on the old one, on_focus on the new one, the flash moves.
    # `reveal` scrolls the new one into view; a keyboard handed back to a panel does not (it must not move what
    # the user left there). A widget that does not take the keyboard (Widget#takes_keyboard?: disabled, or not
    # focusable) is refused, whoever asks - a click on a disabled field leaves the keyboard where it was.
    def focus(widget : Widget?, reveal : Bool = true)
      return if widget && !widget.takes_keyboard?
      @holder_left_from = nil # the keyboard is placed (a list handing it back to its box): no leave is left to reconcile
      old = @focused_widget
      return if old == widget

      remember(old, widget)
      @flash_controller.stop_flash(old)
      old.try &.on_blur
      return unless @focused_widget == old # on_blur moved the keyboard itself

      @focused_widget = widget
      @keyboard_moved = false # a keystroke's reveal was the old holder's: the new one's focus files its own
      if w = widget
        w.on_focus
        w.scroll_into_view if reveal
        @flash_controller.start_flash(w)
      end
    end

    # The keyboard leaves a panel: it records the widget that held it there, for the next time it enters.
    private def remember(old : Widget?, new : Widget?) : Nil
      return unless (o = old) && (panel = o.find_panel)
      return if panel.same?(new.try(&.find_panel))
      panel.last_focus_id = o.id
    end

    # The panel the keyboard moves in: the focused widget's (Widget#find_panel: a popup's is its anchor's - a combo
    # list's field moves in its box's panel), the front one when nobody holds the keyboard or its holder is not
    # shown (a closed panel, a hidden page, a collapsed section: Widget#chain_shown?); nil when it is in the window body.
    def keyboard_panel(root : Widget) : WindowPanel?
      w = @focused_widget
      return root.find_topmost_panel if w.nil? || !w.chain_shown? # keyboard_nowhere?, spelled out to narrow w
      w.find_panel
    end

    # Whether the keyboard's holder sits in a popup (a combo list's field): the popup lies in front of its panel, so a
    # key it uses itself - Escape closes it, Enter picks - is its own before the panel's shortcuts (KeyboardDispatch).
    # O(depth).
    def keyboard_in_popup? : Bool
      !@focused_widget.try(&.find_ancestor(Popup, self_too: true)).nil?
    end

    # Nobody holds the keyboard, or its holder is not shown (Widget#chain_shown?) - as good as nobody.
    private def keyboard_nowhere? : Bool
      w = @focused_widget
      w.nil? || !w.chain_shown?
    end

    # Hand the keyboard to `panel`, unless it is already inside: the widget that last held it there, else the
    # panel's home widget, else its first Tab stop, else nobody. Callers pass live panels (a raised one, the front
    # one) - a replaced instance would hand the keyboard to an orphan.
    def enter(panel : WindowPanel) : Nil
      return if panel.closed
      return if !keyboard_nowhere? && @focused_widget.try(&.widget_in_tree?(panel))
      stops = @cycler.collect_focusable_widgets(panel)
      focus(stop(stops, panel.last_focus_id) || stop(stops, panel.home_focus_id) || stops.first?, reveal: false)
    end

    private def stop(stops : Array(Widget), id : String?) : Widget?
      id.try { |i| stops.find { |w| w.id == i } }
    end

    # Check if a specific widget has focus
    def focused?(widget : Widget) : Bool
      @focused_widget == widget
    end

    # Clear focus (blur current widget)
    def clear_focus
      focus(nil)
    end

    # Transfer focus from old widget to new widget without triggering callbacks
    # Used during reconciliation when widget instances are replaced
    # The new widget should already have state copied from old widget
    def transfer_focus(old_widget : Widget, new_widget : Widget)
      return unless @focused_widget == old_widget
      @focused_widget = new_widget
      # Also transfer the flash controller's widget reference
      # so flash toggle continues on the new widget (not the orphaned old one)
      @flash_controller.transfer_widget(old_widget, new_widget)
    end

    # Reconcile focus after a rebuild. A reconciled widget already had focus
    # carried over by transfer_focus; but a widget that was REMOVED (no
    # counterpart in the new tree — e.g. a closed dialog) leaves @focused_widget
    # dangling on an orphan. An orphan still receives keys (handle_key_down sends
    # to @focused_widget regardless of attachment), so a stale TextInput would
    # swallow Alt+Left and the panel shortcut would never fire until the user
    # clicked back in. When the focused widget is no longer in `root`, or is not shown (chain_shown?), THE RULE FOR A
    # CUT CHAIN: a holder that left with a popup (a list's field: however the list closed - Window#remove_overlay)
    # goes back to where the popup came from, without moving the view, if that is in `root` and takes the keyboard
    # (popup_return: the box, or the grid whose cell it is - a box scrolled out of view keeps it); else to the nearest
    # focus scope above the cut still in `root` (a grid that let go of the cell whose open list held it -
    # focus_scope_left); else, when the holder was in a panel - on either side of the cut, a list in its box's
    # (in_a_panel?), so a removed panel and a stack removed inside one are alike - the panel in front takes it (true:
    # App enters it - the holder's own panel while it stays, for the keyboard's panel is the front one); else nobody.
    # Where the cut was (app code, a rebuild) is not part of it: a rebuild knows no `from` (the holder's chain is its
    # old instances, whose panel is the counterpart's).
    def reconcile_focus(root : Widget) : Bool
      left_from = @holder_left_from
      @holder_left_from = nil
      return false unless w = @focused_widget
      return false if w.widget_in_tree?(root) && w.chain_shown?
      if back = popup_anchor_of(w).try { |anchor| popup_return(anchor) if anchor.widget_in_tree?(root) }
        focus(back, reveal: false) # handed back: what took the box out of view (a scroll) is the user's, and stays
        return false
      end
      if scope = left_from.try { |froms| focus_scope_left(froms, root) }
        focus(scope, reveal: false) # handed back: what the user left there does not move
        return false
      end
      clear_focus
      in_a_panel?(w) || (left_from.try(&.any? { |from| in_a_panel?(from) }) || false)
    end

    # Where the keyboard goes back to from a popup dropped from `anchor` - THE KEYBOARD RULE's target, for the user's
    # close (PopupHost#collapse) and for a holder that left with its popup (reconcile_focus): the focus scope the anchor
    # lies in (a grid whose cell's box it is: the box is the grid's proxy), else the anchor - when it takes the
    # keyboard (takes_keyboard?: enabled and shown); else nil. The scope is right only for a box that is one of its
    # cells - the keyboard reached it through the scope - so a box under a scope that is none is refused (asserted:
    # today every box under a VirtualMatrix is a cell, and a box the grid held otherwise would hand the keyboard to the
    # grid). O(depth), and the scope's cells in view.
    def popup_return(anchor : Widget) : Widget?
      if scope = anchor.focus_scope_ancestor
        assert(scope.holds_cell?(anchor), "#{anchor.class.name} lies under the focus scope #{scope.class.name} " \
                                          "but not in one of its cells: the keyboard would go back to the scope")
      end
      target = scope || anchor
      target if target.takes_keyboard?
    end

    # The anchor of the popup `holder` lies in, or nil
    private def popup_anchor_of(holder : Widget) : Widget?
      holder.find_ancestor(Popup, self_too: true).try(&.anchor)
    end

    # Whether `widget` lies in a panel - is one, or is below one; a popup's chain goes on from its anchor (a list hangs
    # from its box: the box's panel is the list's)
    private def in_a_panel?(widget : Widget) : Bool
      widget.is_a?(WindowPanel) || !widget.find_panel.nil?
    end

    # The nearest focus scope the holder's subtrees left, still in `root` and open: from the innermost leave out
    # (a closed list's window, then the grid its box's cell left), each from the widget left up its ancestors
    private def focus_scope_left(froms : Array(Widget), root : Widget) : Widget?
      froms.reverse_each do |from|
        from.each_ancestor(self_too: true) do |widget|
          return widget if widget.is_focus_scope? && widget.widget_in_tree?(root) && widget.chain_shown?
        end
      end
      nil
    end

    # === FOCUS CYCLING (Tab / Shift+Tab) ===

    # Tab (forward) / Shift+Tab: the next Tab stop of the keyboard's panel - of the window body when the keyboard
    # is there. From nobody, the front panel is entered instead.
    def cycle_focus(forward : Bool, root : Widget)
      return if enter_from_nobody(root)
      focusables = @cycler.collect_focusable_widgets(keyboard_panel(root) || root)
      return if focusables.empty?

      next_widget = @cycler.find_next(
        current: @focused_widget,
        focusables: focusables,
        forward: forward
      )

      focus(next_widget) if next_widget
    end

    # Nobody holds the keyboard (or its holder is not shown) and a panel is open: enter the front one.
    private def enter_from_nobody(root : Widget) : Bool
      return false unless keyboard_nowhere?
      return false unless front = root.find_topmost_panel
      enter(front)
      true
    end

    # Tab / Shift+Tab dispatch. The focused widget gets first dibs: a focus
    # scope that owns its own tab semantics (e.g. VirtualMatrix round-robins
    # its cell cursor) consumes Tab and stays focused. Only if the widget
    # declines do we cycle focus to the next/previous widget in tab order.
    # This mirrors the arrow-key dispatch (focused widget first, then a
    # fallback) and is the single source of truth for Tab — both the SFML
    # renderer and the headless tester route Tab through here.
    def handle_tab_key(shift : Bool, root : Widget) : Bool
      if w = listener
        before = keyboard_marks(w)
        taken = w.on_key_down(SF::Keyboard::Key::Tab, false, shift)
        note_keystroke(w, before) # a grid's Tab moves its cursor cell: revealed as an arrow's move is
        return true if taken
      end
      cycle_focus(forward: !shift, root: root)
      true
    end

    # === SPATIAL NAVIGATION (Arrow keys) ===

    # Shared key dispatch — the SINGLE source of truth for how an arrow key is
    # routed, so the SFML renderer and the headless tester can't drift (the
    # ComboBox arrow focus-escape was invisible to specs precisely because the
    # headless path skipped the navigate-on-decline step the renderer does).
    # Sends the key to the focused widget; if it declines an arrow (and Alt is
    # not held), falls back to spatial focus navigation. Returns whether handled.
    def dispatch_key(key : SF::Keyboard::Key, control : Bool, shift : Bool, alt : Bool, root : Widget) : Bool
      handled = handle_key_down(key, control, shift, alt)
      return handled if handled || alt
      dir = case key
            when SF::Keyboard::Key::Up    then Direction::Up
            when SF::Keyboard::Key::Down  then Direction::Down
            when SF::Keyboard::Key::Left  then Direction::Left
            when SF::Keyboard::Key::Right then Direction::Right
            end
      if dir
        navigate(dir, root)
        return true
      end
      false
    end

    # Navigate focus in spatial direction, among the Tab stops of the keyboard's panel (or the window body's)
    def navigate(direction : Direction, root : Widget)
      return if enter_from_nobody(root)
      return unless current = @focused_widget

      focusables = @cycler.collect_focusable_widgets(keyboard_panel(root) || root)

      target = @navigator.find_neighbor(current, focusables, direction)
      focus(target) if target
    end

    # === ACTIVATION (Enter / Space) ===

    # Handle Enter/Space activation of focused widget
    def handle_activation_key(key : Symbol)
      listener.try &.trigger_click
    end

    # === KEY DISPATCH ===

    # Handle key event - dispatch to focused widget
    # Returns true if event was handled
    def handle_key_down(key : SF::Keyboard::Key, control : Bool, shift : Bool, alt : Bool = false) : Bool
      return false unless widget = listener
      before = keyboard_marks(widget)
      handled = widget.on_key_down(key, control, shift, alt)
      note_keystroke(widget, before)
      handled
    end

    # Handle text input - dispatch to focused widget
    def handle_text_input(char : Char)
      return unless widget = listener
      before = keyboard_marks(widget)
      outcome = widget.on_text_input(char)
      note_keystroke(widget, before)
      outcome
    end

    # === A KEYSTROKE REVEALS THE KEYBOARD POINT ===

    # A keystroke moved or edited where the keyboard acts (note_keystroke); the next frame reveals it
    # (reveal_keyboard_point), once
    @keyboard_moved = false

    # Where a keystroke acts in `holder`: its own keyboard mark, and that of the cell it hands the keys to (a grid's
    # cursor cell and its editor)
    private def keyboard_marks(holder : Widget) : {KeyboardMark?, KeyboardMark?}
      {holder.keyboard_mark, holder.keyboard_cell.try(&.keyboard_mark)}
    end

    # The key moved or edited where `holder` acts - its marks differ from `before` (an edit, a caret or cursor move, a
    # selection; not a copy, a submit, a modifier, a toggle Space) - and `holder` still holds the keyboard (a key that
    # moved the focus: the focus reveals its own)
    private def note_keystroke(holder : Widget, before : {KeyboardMark?, KeyboardMark?}) : Nil
      @keyboard_moved = true if @focused_widget.same?(holder) && keyboard_marks(holder) != before
    end

    # The keystroke's reveal is not served: a pointer gesture came after it, before its frame (App#drop_keyboard_reveal)
    def drop_keyboard_reveal : Nil
      @keyboard_moved = false
    end

    # The keystroke's reveal, served once its frame is laid out (App#prepare_layout: after the rebuild the key asked
    # for, and the layout its edit needs - a line break grows the field): the holder of now brings its keyboard point
    # into view through every scroll view above it, innermost first, moving only a view that does not show it
    # (Widget#scroll_into_view - Tab's reveal; the point computed only for a view that does not show the holder whole).
    # One-shot: nothing stands, so what any scroller is scrolled to afterwards is the user's.
    def reveal_keyboard_point : Nil
      return unless @keyboard_moved
      @keyboard_moved = false
      return unless holder = listener
      holder.scroll_into_view { holder.keyboard_point }
    end

    # One typed character to the widget holding the keyboard, traced as typing (InputLog) - the one text path:
    # real keystrokes (KeyboardDispatch) and text typed from code (type_text) both take it.
    def type_char(char : Char, app : App, frame_ms : Float64 = 0.0) : Nil
      InputLog.next_in_batch if InputLog.enabled?
      outcome = handle_text_input(char)
      if InputLog.enabled?
        InputLog.record("text", char.to_s, outcome.is_a?(Bool) ? outcome : nil, @focused_widget, app.needs_rebuild?, frame_ms)
      end
    end

    # Text typed from code as a user types it (an app's "insert today's date"): each character through type_char.
    # A character whose handling makes input wait for a rebuilt frame (App#input_waits_for_frame?) ends it - real
    # input would wait, then land on a tree the caller never saw; the rest is not typed.
    def type_text(text : String, app : App) : Nil
      text.each_char do |char|
        break if app.input_waits_for_frame?
        type_char(char, app)
      end
    end

    # === PANEL CYCLING (Ctrl+Tab / Ctrl+Shift+Tab) ===

    # Rotate the open panels in z-order; the raised one takes the keyboard (bring_to_front enters it). Forward
    # (Ctrl+Tab) raises the bottom panel; backward (Ctrl+Shift+Tab), the true reverse, sends the front one to the
    # back and raises the one beneath. One open panel is raised - from the window body or from nobody, Ctrl+Tab is
    # the way into it. Returns the raised panel, nil when none is open.
    def cycle_panel(forward : Bool, root : Widget) : WindowPanel?
      panels = root.find_all_panels.reject(&.closed).sort_by(&.z_index)
      return nil if panels.empty?
      target = if forward || panels.size == 1
                 panels.first
               else
                 panels.last.send_to_back
                 panels[-2]
               end
      target.bring_to_front
      target
    end
  end
end
