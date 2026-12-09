require "../spec_helper"
require "../../src/input/shortcut"

describe CrymbleUI::Shortcut do
    describe ".parse" do
        it "parses ^N as Ctrl+N (the PC convention, Linux and Windows)" do
            shortcut = CrymbleUI::Shortcut.parse("^N")

            shortcut.modifiers.ctrl?.should be_true
            shortcut.modifiers.system?.should be_false

            shortcut.modifiers.alt?.should be_false
            shortcut.modifiers.shift?.should be_false
            shortcut.key.should eq(SF::Keyboard::N)
        end

        it "parses explicit Ctrl+S" do
            shortcut = CrymbleUI::Shortcut.parse("Ctrl+S")

            shortcut.modifiers.ctrl?.should be_true
            shortcut.modifiers.alt?.should be_false
            shortcut.modifiers.shift?.should be_false
            shortcut.modifiers.system?.should be_false
            shortcut.key.should eq(SF::Keyboard::S)
        end

        it "parses Alt+F4" do
            shortcut = CrymbleUI::Shortcut.parse("Alt+F4")

            shortcut.modifiers.ctrl?.should be_false
            shortcut.modifiers.alt?.should be_true
            shortcut.modifiers.shift?.should be_false
            shortcut.modifiers.system?.should be_false
            shortcut.key.should eq(SF::Keyboard::F4)
        end

        it "parses Shift+^T" do
            shortcut = CrymbleUI::Shortcut.parse("Shift+^T")

            shortcut.modifiers.ctrl?.should be_true

            shortcut.modifiers.shift?.should be_true
            shortcut.modifiers.alt?.should be_false
            shortcut.key.should eq(SF::Keyboard::T)
        end
    end

    # Punctuation keys by their character or name.
    describe ".parse punctuation" do
        it "parses Ctrl+. and Ctrl+Period as the period key" do
            CrymbleUI::Shortcut.parse("Ctrl+.").key.should eq(SF::Keyboard::Period)
            CrymbleUI::Shortcut.parse("Ctrl+Period").key.should eq(SF::Keyboard::Period)
            CrymbleUI::Shortcut.parse("Ctrl+.").modifiers.ctrl?.should be_true
        end

        it "parses Ctrl+, and Ctrl+Comma as the comma key" do
            CrymbleUI::Shortcut.parse("Ctrl+,").key.should eq(SF::Keyboard::Comma)
            CrymbleUI::Shortcut.parse("Ctrl+Comma").key.should eq(SF::Keyboard::Comma)
        end

        it "displays Ctrl+. as Ctrl+." do
            CrymbleUI::Shortcut.parse("Ctrl+.").to_display_string.should eq("Ctrl+.")
        end
    end

    describe "#to_display_string" do
        it "displays ^N as Ctrl+N (the PC convention, Linux and Windows)" do
            shortcut = CrymbleUI::Shortcut.parse("^N")
            display = shortcut.to_display_string

            display.should eq("Ctrl+N")
        end

        it "displays Alt+F4 correctly" do
            shortcut = CrymbleUI::Shortcut.parse("Alt+F4")
            display = shortcut.to_display_string

            display.should eq("Alt+F4")
        end
    end

    describe "#matches?" do
        it "matches KeyPressed event with correct modifiers" do
            shortcut = CrymbleUI::Shortcut.parse("^S")

            # Create a mock key event
            event = SF::Event::KeyPressedEvent.new
            event.control = true
            event.system = false
            event.alt = false
            event.shift = false
            event.code = SF::Keyboard::S

            (CrymbleUI::Shortcut.of(event) == shortcut).should be_true
        end

        it "doesn't match with wrong key" do
            shortcut = CrymbleUI::Shortcut.parse("^S")

            event = SF::Event::KeyPressedEvent.new
            event.control = true
            event.alt = false
            event.shift = false
            event.code = SF::Keyboard::N  # Wrong key

            (CrymbleUI::Shortcut.of(event) == shortcut).should be_false
        end

        it "doesn't match with wrong modifiers" do
            shortcut = CrymbleUI::Shortcut.parse("^S")

            event = SF::Event::KeyPressedEvent.new
            event.control = false  # Missing Ctrl
            event.alt = false
            event.shift = false
            event.system = false
            event.code = SF::Keyboard::S

            (CrymbleUI::Shortcut.of(event) == shortcut).should be_false
        end
    end

    # A platform's convention is a value the mapping takes, so both are asserted on every runner. macOS is not a
    # supported platform: its convention is the only part of it that is tested.
    describe "conventions" do
        pc, mac = CrymbleUI::Shortcut::PC, CrymbleUI::Shortcut::MAC

        it "builds for the PC convention on the platforms it supports" do
            CrymbleUI::Shortcut::PLATFORM.should eq(pc)
        end

        it "reads ^ as Ctrl on a PC and as Cmd on a Mac" do
            CrymbleUI::Shortcut.parse("^N", pc).should eq(CrymbleUI::Shortcut.new(true, false, false, false, SF::Keyboard::N))
            CrymbleUI::Shortcut.parse("^N", mac).should eq(CrymbleUI::Shortcut.new(false, false, false, true, SF::Keyboard::N))
            CrymbleUI::Shortcut.parse("Shift+^T", mac).should eq(CrymbleUI::Shortcut.new(false, false, true, true, SF::Keyboard::T))
        end

        it "reads the explicit modifiers alike under both" do
            {pc, mac}.each do |convention|
                CrymbleUI::Shortcut.parse("Ctrl+S", convention).should eq(CrymbleUI::Shortcut.new(true, false, false, false, SF::Keyboard::S))
                CrymbleUI::Shortcut.parse("Cmd+S", convention).should eq(CrymbleUI::Shortcut.new(false, false, false, true, SF::Keyboard::S))
                CrymbleUI::Shortcut.parse("Win+S", convention).should eq(CrymbleUI::Shortcut.new(false, false, false, true, SF::Keyboard::S))
            end
        end

        it "names the modifiers in each convention's order and words" do
            all = CrymbleUI::Shortcut.new(true, true, true, true, SF::Keyboard::K)
            all.to_display_string(pc).should eq("Ctrl+Alt+Shift+Win+K")
            all.to_display_string(mac).should eq("Shift+Ctrl+Alt+Cmd+K")
            CrymbleUI::Shortcut.parse("^N", mac).to_display_string(mac).should eq("Cmd+N")
            CrymbleUI::Shortcut.parse("^+", mac).to_display_string(mac).should eq("Cmd++")
            CrymbleUI::Shortcut.parse("Ctrl+.", mac).to_display_string(mac).should eq("Ctrl+.")
        end

        it "names every modifier set so that the name parses back to it, under each" do
            {pc, mac}.each do |convention|
                (0...16).each do |m|
                    chord = CrymbleUI::Shortcut.new(m.bit(0) == 1, m.bit(1) == 1, m.bit(2) == 1, m.bit(3) == 1, SF::Keyboard::K)
                    name = chord.to_display_string(convention)
                    name.split('+').size.should eq(m.popcount + 1), "#{name} names #{m.popcount} modifiers"
                    CrymbleUI::Shortcut.parse(name, convention).should eq(chord), "#{name} parses elsewhere"
                end
            end
        end

        it "names every key it can name so that the name parses back to it, and parses every name of the table" do
            SF::Keyboard::Key.values.each do |key|
                name = CrymbleUI::Shortcut.new(CrymbleUI::Shortcut::Modifier::Ctrl, key).to_display_string(pc)
                next if name == "Ctrl+?" # a key with no name
                CrymbleUI::Shortcut.parse(name, pc).key.should eq(key), "#{name} parses elsewhere"
            end
            CrymbleUI::Shortcut::KEY_NAMES.each do |(key, name)|
                CrymbleUI::Shortcut.parse("Alt+#{name.downcase}", pc).key.should eq(key)
            end
        end

        it "matches the press of the modifier ^ means under each" do
            event = SF::Event::KeyPressedEvent.new
            event.system = true
            event.code = SF::Keyboard::S
            (CrymbleUI::Shortcut.of(event) == CrymbleUI::Shortcut.parse("^S", mac)).should be_true
            (CrymbleUI::Shortcut.of(event) == CrymbleUI::Shortcut.parse("^S", pc)).should be_false
        end
    end
end
