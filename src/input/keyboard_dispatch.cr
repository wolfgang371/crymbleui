require "../csfml3/wrapper"
require "../core/app"
require "../core/font_sizing"
require "../core/input_log"
require "./focus_manager"
require "./shortcut_manager"

module CrymbleUI
  # Routes SFML's keyboard events — KeyPressed, KeyReleased and TextEntered — to zoom, panel
  # cycling, focus and shortcuts. It lives apart from SFMLRenderer so a spec can feed it the SAME
  # LibCSFML::Event values the run loop polls, without opening a window: the helpers in
  # gui_test_helpers call FocusManager directly and so never exercise this translation.
  #
  # MODIFIERS COME FROM THE EVENT STREAM, NEVER FROM THE LIVE KEYBOARD. The loop drains SFML's queue
  # between frames, so under a burst (a script typing, or just a slow frame) the keyboard has moved on
  # by the time a queued event is handled. Asking `SF::Keyboard.key_pressed?` there answered for a
  # LATER keystroke: plain text queued before a Ctrl chord was dropped whole whenever the chord was
  # being held at drain time, while Tab (whose KeyEvent carries its own flags) kept navigating — cells
  # came out empty with the cursor still in step (AutoHotkey into embrace, 2026-09-22).
  #
  # A PRESS TAKEN HERE IS THAT PRESS'S WHOLE EFFECT: a press a built-in, Escape's handlers, Tab, an Enter / Space
  # activation (the focused widget's too, when it takes the key: a grid activating its cell) or a shortcut took - every
  # press but the other keys the focused widget hears - leaves the text it produces (its one TextEntered) without
  # effect: no typed built-in, no character. So Ctrl+Num+ zooms once, not again by its '+'; a "^+" item's chord
  # (Ctrl+Equal) zooms once through the item, not again by its '='; an Alt+X shortcut types no 'x'; Space on a button
  # whose action puts the keyboard on a field types no ' ' there; a grid's Space activates its cell once. A shortcut
  # whose handler did not act (a disabled widget's) took nothing: its text goes its ordinary way. Only the press's own
  # text, which comes before its release: a character that arrives after it on its own (a tool's, an IME's) types, also
  # after a taken press that made no text (F6, an F-key shortcut).
  class KeyboardDispatch
    # What a built-in chord does.
    enum BuiltIn
      NextPanel
      PreviousPanel
      Maximize
      ZoomIn
      ZoomOut
      ZoomReset
      NextPart
      PreviousPart
    end

    # The key chords handled here in code rather than registered with the ShortcutManager, each exactly (all four
    # modifiers): what an app gets without asking. Taken before the focused widget - by a shortcut of the chord that
    # acts (a shown one or the app's), else by the built-in.
    KEY_BUILT_INS = {
      Shortcut.parse("Ctrl+Tab")       => BuiltIn::NextPanel,
      Shortcut.parse("Ctrl+Shift+Tab") => BuiltIn::PreviousPanel,
      Shortcut.parse("Ctrl+M")         => BuiltIn::Maximize,
      Shortcut.parse("Ctrl+Num+")      => BuiltIn::ZoomIn,
      Shortcut.parse("Ctrl+Num-")      => BuiltIn::ZoomOut,
      Shortcut.parse("Ctrl+0")         => BuiltIn::ZoomReset,
      Shortcut.parse("Ctrl+Num0")      => BuiltIn::ZoomReset,
      Shortcut.parse("F6")             => BuiltIn::NextPart,
      Shortcut.parse("Shift+F6")       => BuiltIn::PreviousPart,
    }

    # The characters that, typed with Ctrl (and no Alt: Ctrl+Alt is AltGr, text), zoom - by the character, so they
    # work on every keyboard layout. Their key press goes its ordinary way first.
    TYPED_BUILT_INS = {'+' => BuiltIn::ZoomIn, '=' => BuiltIn::ZoomIn, '-' => BuiltIn::ZoomOut}

    # Every built-in by name (a host lists them next to an app's registered shortcuts - the web flavour's page, when it
    # names the ones a browser keeps): the key chords as Shortcut#to_display_string writes them (each parses back),
    # then the typed ones as "Ctrl+" and the CHARACTER typed. A typed name is no key chord's: "Ctrl+=" names no key,
    # and "Ctrl++" / "Ctrl+-" also name the chords Ctrl+Equal / Ctrl+Hyphen, which go their ordinary way (their text
    # then zooms).
    # spec/input/keyboard_builtins_spec.cr sweeps every chord through this class: taken before the widget iff listed.
    BUILT_INS = KEY_BUILT_INS.keys.map(&.to_display_string) + TYPED_BUILT_INS.keys.map { |char| "Ctrl+#{char}" }

    # Cost of the most recently rendered frame, stamped by the renderer for InputLog.
    property last_frame_ms : Float64 = 0.0

    # Held modifiers as of the last key event dispatched. Every TextEntered follows the KeyPressed
    # that produced it, so for text this is exactly that keystroke's chord.
    getter? control = false
    getter? alt = false
    getter? shift = false

    # The last key press was taken (see the class comment): its own text - which comes before its release - does
    # nothing. Consumed by that text; cleared by the next press and by any release (a press that made no text, F6 or
    # an F-key shortcut, takes none: a lone character after it, an IME's commit, types).
    @press_taken = false

    def initialize(@focus_manager : FocusManager, @shortcut_manager : ShortcutManager)
    end

    def keyboard_event?(event : LibCSFML::Event) : Bool
      event.type.key_pressed? || event.type.key_released? || event.type.text_entered?
    end

    # Returns true if the event requires a redraw.
    def handle(event : LibCSFML::Event, app : App) : Bool
      case event.type
      when SF::Event::KeyPressed
        observe(event.key, down: true)
        key_pressed(event.key, app)
      when SF::Event::KeyReleased
        observe(event.key, down: false)
        @press_taken = false # a press's own text comes before its release: a press that made none took none
        false
      when SF::Event::FocusLost
        # Releases that happen while another window has focus never reach us.
        @control = @alt = @shift = false
        false
      when SF::Event::TextEntered
        text_entered(event.text.unicode.chr, app)
      else
        false
      end
    end

    # A key event's flags give the modifier state around it, but for a modifier key's OWN event X11
    # reports the state BEFORE it (Ctrl's press says control=false, its release control=true), so
    # the key itself decides its own flag.
    private def observe(key : SF::Event::KeyEvent, down : Bool) : Nil
      @control = key.control
      @alt = key.alt
      @shift = key.shift
      case key.code
      when SF::Keyboard::LControl, SF::Keyboard::RControl then @control = down
      when SF::Keyboard::LAlt, SF::Keyboard::RAlt         then @alt = down
      when SF::Keyboard::LShift, SF::Keyboard::RShift     then @shift = down
      end
    end

    private def text_entered(char : Char, app : App) : Bool
      if @press_taken
        @press_taken = false
        # Traced, as the chord drop below: a press's text dropped is exactly a silent drop if the decision is wrong
        if InputLog.enabled?
          InputLog.record("taken", char.ord < 32 ? "^#{(char.ord + 64).chr}" : char.to_s, false,
            @focus_manager.focused_widget, app.needs_rebuild?, @last_frame_ms)
        end
        return false
      end
      # Ctrl+Alt is AltGr on Windows ('@', '{', '€' on a German layout): that is text, not a chord.
      if @control && !@alt
        if built_in = TYPED_BUILT_INS[char]?
          perform(built_in, app)
          return true
        end
        # Filter ALL text when Ctrl is pressed (Ctrl+key combos shouldn't insert text)
        # This prevents Ctrl+0 from inserting '0', Ctrl+S from inserting 's', etc.
        # Traced, because a wrong chord decision is exactly a silent drop.
        if InputLog.enabled?
          InputLog.record("chord", char.ord < 32 ? "^#{(char.ord + 64).chr}" : char.to_s, false,
            @focus_manager.focused_widget, app.needs_rebuild?, @last_frame_ms)
        end
        return true
      end
      # Dispatch text input to focused widget
      # Filter control characters (< 32) except for specific cases
      # Also filter DEL (127)
      @focus_manager.type_char(char, app, @last_frame_ms) if char.ord >= 32 && char.ord != 127
      true # Redraw for text input
    end

    private def key_pressed(key : SF::Event::KeyEvent, app : App) : Bool
      @press_taken = false
      if InputLog.enabled?
        InputLog.record("key", key.code.to_s, nil, @focus_manager.focused_widget,
          app.needs_rebuild?, @last_frame_ms)
      end
      # Panel shortcuts go to the keyboard's panel - the front one when nobody holds the keyboard, a popup's anchor's
      # for a widget in a popup, none for a widget of the window body.
      active_panel = app.root.try { |root| @focus_manager.keyboard_panel(root) }

      # The built-ins, before the focused widget: F6 / Shift+F6 whatever holds the keyboard (a grid keeps Tab for its
      # cursor, F6 is the way to the panel's other parts), as Ctrl+Tab. Each only when no shortcut takes its chord - an
      # item that shows Ctrl+M runs its own action - so the shortcuts are offered the press first.
      if built_in = KEY_BUILT_INS[Shortcut.of(key)]?
        return true if shortcut_took?(key, active_panel, app)
        perform(built_in, app)
        return taken
      end

      # ESC key: panel shortcuts first (dialog close), then app-level (drags, menus) - but a holder in a popup (a
      # list open in the dialog) has it first: it closes the list, not the dialog
      if key.code == SF::Keyboard::Escape
        return true if active_panel && !@focus_manager.keyboard_in_popup? && shortcut_took?(key, active_panel, app)
        return taken if app.handle_escape
      end

      # Tab/Shift+Tab: the focused widget gets first dibs (a focus scope like
      # VirtualMatrix round-robins its cell cursor and stays focused); only
      # if it declines do we cycle focus to the next/previous widget. A Tab chord with Ctrl or Alt is no Tab: it
      # goes the ordinary way below, its flags intact. Super is invisible to widgets (on_key_down has no flag for
      # it), so Super+Tab is a Tab, as Super+<key> reaches a widget as <key>.
      if key.code == SF::Keyboard::Tab && !key.control && !key.alt
        if root = app.root
          @focus_manager.handle_tab_key(key.shift, root)
        end
        return taken
      end

      # Enter/Space: a focused button, checkbox or header is pressed - what Tab reached is what Enter acts on;
      # otherwise the panel's shortcuts first (a dialog's Enter = Ok from its text field), then the widget - but a
      # holder in a popup has it first (Enter picks in a list open in the dialog).
      if key.code == SF::Keyboard::Enter || key.code == SF::Keyboard::Space
        if !(key.alt || key.control || key.shift) && @focus_manager.focused_widget.try(&.takes_activation_keys?)
          @focus_manager.handle_activation_key(key.code == SF::Keyboard::Enter ? :enter : :space)
          return taken
        end
        return true if active_panel && !@focus_manager.keyboard_in_popup? && shortcut_took?(key, active_panel, app)
      end

      # Route the key through the SHARED dispatcher: focused widget first, then
      # spatial focus navigation on a declined arrow (skipped under Alt). This is
      # the exact same path FocusManager#dispatch_key gives the headless tester,
      # so the two cannot drift (a drift here is what hid the ComboBox arrow
      # focus-escape from the suite).
      root = app.root
      handled = if root
                  @focus_manager.dispatch_key(key.code, key.control, key.shift, key.alt, root)
                else
                  @focus_manager.handle_key_down(key.code, key.control, key.shift, key.alt)
                end

      # An activation key the focused widget took - a grid activating its cell, a field submitting - is that press's
      # whole effect (as an Enter / Space activation above): its text does nothing, so a grid's Space is one
      # activation, not a second one by its ' '. A text field declines its Space key: its ' ' types.
      taken if handled && (key.code == SF::Keyboard::Enter || key.code == SF::Keyboard::Space)

      # A declined Enter/Space (dispatch_key moves focus, it does not activate; skipped under Alt) presses the focused
      # widget only if it takes activation keys - the plain key did above, so here with Ctrl or Shift - and goes no
      # further. Never another widget: a text field that accepted, or saw a typed space's key press, is not clicked
      # (a click drops its selection, two make a double-click).
      unless handled || key.alt
        case key.code
        when SF::Keyboard::Enter, SF::Keyboard::Space
          if @focus_manager.focused_widget.try(&.takes_activation_keys?)
            @focus_manager.handle_activation_key(key.code == SF::Keyboard::Enter ? :enter : :space)
            taken
          end
          handled = true
        end
      end

      # If still not handled, try keyboard shortcuts
      shortcut_took?(key, active_panel, app) unless handled
      true # Redraw for key events
    end

    # Whether a shortcut's handler acted on this press (the panel's, then the window's) - noted, so its text does nothing
    private def shortcut_took?(key : SF::Event::KeyEvent, panel : WindowPanel?, app : App) : Bool
      @press_taken = @shortcut_manager.handle_key_event(key, panel, app.root)
    end

    # This press is taken here (see the class comment): its text does nothing. True, for `return taken`.
    private def taken : Bool
      @press_taken = true
    end

    private def perform(built_in : BuiltIn, app : App) : Nil
      case built_in
      in .zoom_in?        then FontSizing.zoom_in
      in .zoom_out?       then FontSizing.zoom_out
      in .zoom_reset?     then FontSizing.reset_zoom
      in .maximize?       then app.root.try(&.find_topmost_panel).try { |panel| panel.act { panel.toggle_maximize } }
      in .next_panel?     then moving_on(app) { |root| @focus_manager.cycle_panel(forward: true, root: root) }
      in .previous_panel? then moving_on(app) { |root| @focus_manager.cycle_panel(forward: false, root: root) }
      in .next_part?      then moving_on(app) { |root| @focus_manager.cycle_focus(forward: true, root: root) }
      in .previous_part?  then moving_on(app) { |root| @focus_manager.cycle_focus(forward: false, root: root) }
      end
    end

    # A list or menu left open would sit over the next panel or part: close them first, as a press elsewhere does.
    private def moving_on(app : App, & : Widget ->) : Nil
      return unless root = app.root
      app.close_popups
      app.close_menus
      yield root
    end
  end
end
