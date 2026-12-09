require "../spec_helper"
require "../../src/input/shortcut"
require "../../src/widgets/menu_item"
require "../../src/widgets/button"

# What a menu item or a button shows for its shortcut is the name of the chord it binds: one parser, one name.
# There used to be a second, display-only parser, and it drifted from the binding one twice - it dropped the Shift of
# "Shift+A" (the user saw "A" for a binding that needs Shift+A), and it split "^+" at its '+' and showed "Ctrl+" for
# a zoom-in item.
private def shown(shortcut : String) : {String?, String?}
  {CrymbleUI::MenuItem.new("Item", shortcut).shortcut_display,
   CrymbleUI::Button.new("Button", shortcut).shortcut_display}
end

describe "a shortcut's label" do
  it "is the name of the chord it binds, for every form an app writes" do
    {"Ctrl+S", "^S", "Alt+F4", "Shift+A", "Ctrl+Shift+Z", "Shift+^N", "^+", "^-", "Ctrl++", "Ctrl+Num+", "Ctrl+Num-",
     "Ctrl+Period", "Ctrl+Comma", "Escape", "Esc", "Delete", "Del", "Enter", "Return", "PageUp", "PageDown", "Insert",
     "Ctrl+Space", "F2", "Alt+Left"}.each do |s|
      name = CrymbleUI::Shortcut.parse(s).to_display_string
      shown(s).should eq({name, name}), "#{s} is shown as #{shown(s)}, binds #{name}"
    end
  end

  it "keeps the Shift modifier, and shows Ctrl+Period as Ctrl+." do
    shown("Shift+A")[0].not_nil!.should contain("Shift")
    shown("Ctrl+Period").should eq({"Ctrl+.", "Ctrl+."})
    shown("^+").should eq({"Ctrl++", "Ctrl++"})
  end

  it "names a key as menus have shown it: Escape, Delete, PageUp, PageDown, Insert, Enter" do
    {"Esc" => "Escape", "Del" => "Delete", "PageUp" => "PageUp", "PageDown" => "PageDown", "Ins" => "Insert",
     "Return" => "Enter"}.each do |s, label|
      shown(s).should eq({label, label})
    end
  end
end
