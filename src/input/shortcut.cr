require "../csfml3/wrapper"

module CrymbleUI
    # Represents a keyboard shortcut
    # Supports portable syntax like "^S" (the platform's primary modifier: Ctrl, or Cmd on a Mac)
    # and explicit modifiers like "Ctrl+S", "Alt+F4", "Shift+^N"
    struct Shortcut
        @[Flags]
        enum Modifier
            Ctrl
            Alt
            Shift
            System # Cmd on Mac, Win key on Windows
        end

        # How a platform writes a chord: the modifier `^` stands for, and the modifiers' names in the order a label
        # lists them (each modifier once).
        record Convention, primary : Modifier,
            labels : {Tuple(Modifier, String), Tuple(Modifier, String), Tuple(Modifier, String), Tuple(Modifier, String)}

        PC  = Convention.new(Modifier::Ctrl, { {Modifier::Ctrl, "Ctrl"}, {Modifier::Alt, "Alt"}, {Modifier::Shift, "Shift"},
                                             {Modifier::System, "Win"} })
        MAC = Convention.new(Modifier::System, { {Modifier::Shift, "Shift"}, {Modifier::Ctrl, "Ctrl"}, {Modifier::Alt, "Alt"},
                                                 {Modifier::System, "Cmd"} })

        # The build's convention, the one place the target decides it. macOS is not a supported platform: only its
        # convention is tested (both are, on every runner).
        PLATFORM = {% if flag?(:darwin) %} MAC {% else %} PC {% end %}

        getter modifiers : Modifier
        getter key : SF::Keyboard::Key

        def initialize(@modifiers : Modifier, @key : SF::Keyboard::Key)
        end

        def self.new(ctrl : Bool, alt : Bool, shift : Bool, system : Bool, key : SF::Keyboard::Key) : Shortcut
            modifiers = Modifier::None
            modifiers |= Modifier::Ctrl if ctrl
            modifiers |= Modifier::Alt if alt
            modifiers |= Modifier::Shift if shift
            modifiers |= Modifier::System if system
            new(modifiers, key)
        end

        # The chord a key event carries.
        def self.of(event : SF::Event::KeyEvent) : Shortcut
            new(event.control, event.alt, event.shift, event.system, event.code)
        end

        # Parse shortcut string like "^S", "Ctrl+N", "Shift+Alt+F", "Ctrl++", "Ctrl+Num+". The modifiers are the words
        # before a '+'; the key is what follows the last of them, so a key whose name holds a '+' keeps it - every
        # to_display_string parses back to its chord.
        def self.parse(shortcut_str : String, convention : Convention = PLATFORM) : Shortcut
            modifiers = Modifier::None
            rest = shortcut_str.strip

            while (plus = rest.index('+')) && plus > 0
                case rest[0, plus].strip.downcase
                when "ctrl"
                    modifiers |= Modifier::Ctrl
                when "alt"
                    modifiers |= Modifier::Alt
                when "shift"
                    modifiers |= Modifier::Shift
                when "cmd", "command", "super", "win"
                    modifiers |= Modifier::System
                else
                    break
                end
                rest = rest[plus + 1..].strip
            end

            # ^ is the convention's primary modifier (the platform-agnostic one)
            if rest.starts_with?('^')
                modifiers |= convention.primary
                rest = rest[1..]
            end

            raise "No key specified in shortcut '#{shortcut_str}'" if rest.empty?

            Shortcut.new(modifiers, parse_key(rest))
        end

        # The named keys, read both ways: every name parses (in any case), and a key's FIRST name is how it is
        # displayed - so every label parses back to its key. Letters, digits and Num0-9 are arithmetic (below).
        KEY_NAMES = {
            {SF::Keyboard::Space, "Space"}, {SF::Keyboard::Enter, "Enter"}, {SF::Keyboard::Enter, "Return"},
            {SF::Keyboard::Escape, "Escape"}, {SF::Keyboard::Escape, "Esc"}, {SF::Keyboard::Tab, "Tab"},
            {SF::Keyboard::Backspace, "Backspace"}, {SF::Keyboard::Delete, "Delete"}, {SF::Keyboard::Delete, "Del"},
            {SF::Keyboard::Left, "Left"}, {SF::Keyboard::Right, "Right"}, {SF::Keyboard::Up, "Up"},
            {SF::Keyboard::Down, "Down"}, {SF::Keyboard::PageUp, "PageUp"}, {SF::Keyboard::PageUp, "PgUp"},
            {SF::Keyboard::PageDown, "PageDown"}, {SF::Keyboard::PageDown, "PgDn"}, {SF::Keyboard::Home, "Home"},
            {SF::Keyboard::End, "End"}, {SF::Keyboard::Insert, "Insert"}, {SF::Keyboard::Insert, "Ins"},
            # Punctuation / math
            {SF::Keyboard::Equal, "+"}, {SF::Keyboard::Equal, "Plus"}, {SF::Keyboard::Equal, "Equal"},
            {SF::Keyboard::Hyphen, "-"}, {SF::Keyboard::Hyphen, "Minus"}, {SF::Keyboard::Hyphen, "Hyphen"},
            {SF::Keyboard::Period, "."}, {SF::Keyboard::Period, "Period"},
            {SF::Keyboard::Comma, ","}, {SF::Keyboard::Comma, "Comma"},
            {SF::Keyboard::Add, "Num+"}, {SF::Keyboard::Add, "Numpad+"}, {SF::Keyboard::Add, "NumpadAdd"},
            {SF::Keyboard::Subtract, "Num-"}, {SF::Keyboard::Subtract, "Numpad-"},
            {SF::Keyboard::Subtract, "NumpadSubtract"},
            # Function keys
            {SF::Keyboard::F1, "F1"}, {SF::Keyboard::F2, "F2"}, {SF::Keyboard::F3, "F3"}, {SF::Keyboard::F4, "F4"},
            {SF::Keyboard::F5, "F5"}, {SF::Keyboard::F6, "F6"}, {SF::Keyboard::F7, "F7"}, {SF::Keyboard::F8, "F8"},
            {SF::Keyboard::F9, "F9"}, {SF::Keyboard::F10, "F10"}, {SF::Keyboard::F11, "F11"},
            {SF::Keyboard::F12, "F12"},
        }

        # Parse key name to SF::Keyboard::Key
        private def self.parse_key(key_str : String) : SF::Keyboard::Key
            # Single letter keys
            if key_str.size == 1
                char = key_str[0].upcase
                if char >= 'A' && char <= 'Z'
                    return SF::Keyboard::Key.from_value(char.ord - 'A'.ord)
                elsif char >= '0' && char <= '9'
                    # Numbers (Num0 = 26 in SFML enum)
                    return SF::Keyboard::Key.from_value(26 + (char.ord - '0'.ord))
                end
            end

            # Numpad digits: "Num0".."Num9" (as displayed) or "Numpad0".."Numpad9"
            if key_str.size >= 4 && key_str[-1].ascii_number? && key_str[0, 3].compare("num", case_insensitive: true) == 0
                infix = key_str[3...-1]
                if infix.empty? || infix.compare("pad", case_insensitive: true) == 0
                    return SF::Keyboard::Key.from_value(SF::Keyboard::Numpad0.value + key_str[-1].to_i)
                end
            end

            entry = KEY_NAMES.find { |(_, name)| key_str.compare(name, case_insensitive: true) == 0 }
            raise "Unknown key '#{key_str}' in shortcut" unless entry
            entry[0]
        end

        # Format shortcut for display, in the convention's words and order
        def to_display_string(convention : Convention = PLATFORM) : String
            parts = [] of String

            convention.labels.each { |(modifier, label)| parts << label if @modifiers.includes?(modifier) }

            # Add key name
            parts << key_to_string(@key)

            parts.join("+")
        end

        # Convert key to readable string
        private def key_to_string(key : SF::Keyboard::Key) : String
            # Letters A-Z
            if key.value >= 0 && key.value <= 25
                return ('A'.ord + key.value).chr.to_s
            end

            # Numbers 0-9
            if key.value >= 26 && key.value <= 35
                return ('0'.ord + (key.value - 26)).chr.to_s
            end

            # Numpad digits
            if key.value >= SF::Keyboard::Numpad0.value && key.value <= SF::Keyboard::Numpad9.value
                return "Num#{key.value - SF::Keyboard::Numpad0.value}"
            end

            KEY_NAMES.find { |(k, _)| k == key }.try(&.[1]) || "?"
        end

        # What a menu item or button shows for its shortcut string: the name of the chord it binds (one parser, so the
        # label cannot drift from the binding). A string that names no chord raises, as registering it does.
        def self.to_display(shortcut_str : String?) : String?
            shortcut_str.try { |str| parse(str).to_display_string }
        end
    end
end
