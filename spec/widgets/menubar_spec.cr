require "../spec_helper"
require "../../src/testing/driver"

# A View menu whose one checkable item is the app's state
private class MbViewApp < CrymbleUI::App
    include CrymbleUI::DSL::BuilderMethods

    property dark = false

    def build : CrymbleUI::Widget
        window("W", 400, 300) do
            menubar(id: "bar") do
                menu("View", id: "view") { menu_item("Dark Mode", checked: @dark, id: "dark") { } }
            end
        end
    end
end

describe CrymbleUI::MenuBar do
    describe ".new" do
        it "creates a menubar with default values" do
            menubar = CrymbleUI::MenuBar.new
            menubar.should_not be_nil
        end
    end

    describe "#measure" do
        it "returns fixed height and full width" do
            menubar = CrymbleUI::MenuBar.new
            constraints = CrymbleUI::BoxConstraints.new(max_width: 800.0, max_height: 600.0)
            size = menubar.measure(constraints)

            size.width.should eq(800.0)
            size.height.should eq(menubar.menubar_height)
        end
    end

    describe "#layout" do
        it "lays out menu items horizontally" do
            menubar = CrymbleUI::MenuBar.new

            # Add two menus
            menu1 = CrymbleUI::Menu.new("File")
            menu2 = CrymbleUI::Menu.new("Edit")
            menubar.add_child(menu1)
            menubar.add_child(menu2)

            constraints = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))
            menubar.layout(constraints, CrymbleUI::Vec2.zero)

            # First menu should be at x=0
            menu1.bounds.x.should eq(0.0)

            # Second menu should be after first menu
            menu2.bounds.x.should eq(menu1.bounds.width)
        end
    end

    describe "#to_primitives" do
        it "generates two primitives with no menus (full background + border)" do
            menubar = CrymbleUI::MenuBar.new
            bounds = CrymbleUI::Rect.new(0, 0, 800, 28)

            primitives = menubar.to_primitives(bounds)

            primitives.size.should eq(2)
            primitives[0].should be_a(CrymbleUI::FillRect)  # Background
            primitives[1].should be_a(CrymbleUI::FillRect)  # Border
        end

        it "full background primitive has correct bounds when no menus" do
            bg_color = CrymbleUI::Color.new(250, 250, 250, 255)
            menubar = CrymbleUI::MenuBar.new(background_color: bg_color)
            bounds = CrymbleUI::Rect.new(10, 20, 800, 28)

            primitives = menubar.to_primitives(bounds)
            background = primitives[0].as(CrymbleUI::FillRect)

            # Widget-local coordinates: origin is (0,0)
            # Background covers the whole widget (fill_background - no transparent edge strip at a fractional
            # size); the border strip is painted over its last row
            background.bounds.x.should eq(0.0)
            background.bounds.y.should eq(0.0)
            background.bounds.width.should eq(800.0)
            background.bounds.height.should eq(28.0)
            background.covers.should be_true
            background.color.should eq(bg_color)
        end

        it "generates background in empty space when menus present" do
            menubar = CrymbleUI::MenuBar.new

            # Add menus and layout them
            menu1 = CrymbleUI::Menu.new("File")
            menu2 = CrymbleUI::Menu.new("Edit")
            menubar.add_child(menu1)
            menubar.add_child(menu2)

            constraints = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(800.0, 600.0))
            menubar.layout(constraints, CrymbleUI::Vec2.zero)

            bounds = CrymbleUI::Rect.new(0, 0, 800, 28)
            primitives = menubar.to_primitives(bounds)

            # Should have background (empty space) + border
            primitives.size.should eq(2)
            background = primitives[0].as(CrymbleUI::FillRect)

            # Background should start after last menu
            last_menu_end = menu2.bounds.x + menu2.bounds.width
            background.bounds.x.should eq(last_menu_end)
            background.bounds.width.should eq(800.0 - last_menu_end)
        end

        it "border primitive has correct bounds and color" do
            border_color = CrymbleUI::Color.new(200, 200, 200, 255)
            menubar = CrymbleUI::MenuBar.new(border_color: border_color)
            bounds = CrymbleUI::Rect.new(10, 20, 800, 28)

            primitives = menubar.to_primitives(bounds)
            border = primitives[1].as(CrymbleUI::FillRect)

            # Widget-local coordinates: origin is (0,0)
            # Border is 1px high at bottom
            border.bounds.x.should eq(0.0)
            border.bounds.y.should eq(27.0)  # 28 - 1 (widget-local)
            border.bounds.width.should eq(800.0)
            border.bounds.height.should eq(1.0)
            border.color.should eq(border_color)
        end

        it "uses custom colors" do
            bg_color = CrymbleUI::Color.new(100, 100, 100, 255)
            border_color = CrymbleUI::Color.new(50, 50, 50, 255)
            menubar = CrymbleUI::MenuBar.new(background_color: bg_color, border_color: border_color)
            bounds = CrymbleUI::Rect.new(0, 0, 800, 28)

            primitives = menubar.to_primitives(bounds)

            background = primitives[0].as(CrymbleUI::FillRect)
            border = primitives[1].as(CrymbleUI::FillRect)

            background.color.should eq(bg_color)
            border.color.should eq(border_color)
        end

    end

    describe "primitive caching" do
        it "caches primitives with Dynamic policy (default)" do
            menubar = CrymbleUI::MenuBar.new
            bounds = CrymbleUI::Rect.new(0, 0, 800, 28)

            # First call generates
            primitives1 = menubar.get_primitives(bounds)
            menubar.clear_render_state_recursive  # Mark clean

            # Second call returns cached
            primitives2 = menubar.get_primitives(bounds)

            primitives1.should be(primitives2)  # Same object
        end

        it "regenerates when colors change" do
            menubar = CrymbleUI::MenuBar.new
            bounds = CrymbleUI::Rect.new(0, 0, 800, 28)

            primitives1 = menubar.get_primitives(bounds)
            bg1 = primitives1[0].as(CrymbleUI::FillRect)

            # background_color= calls mark_needs_render
            new_color = CrymbleUI::Color.new(255, 0, 0, 255)
            menubar.background_color = new_color

            primitives2 = menubar.get_primitives(bounds)
            bg2 = primitives2[0].as(CrymbleUI::FillRect)

            bg1.color.should_not eq(new_color)
            bg2.color.should eq(new_color)
        end

        it "regenerates when border color changes" do
            menubar = CrymbleUI::MenuBar.new
            bounds = CrymbleUI::Rect.new(0, 0, 800, 28)

            primitives1 = menubar.get_primitives(bounds)
            border1 = primitives1[1].as(CrymbleUI::FillRect)

            # border_color= calls mark_needs_render
            new_color = CrymbleUI::Color.new(0, 255, 0, 255)
            menubar.border_color = new_color

            primitives2 = menubar.get_primitives(bounds)
            border2 = primitives2[1].as(CrymbleUI::FillRect)

            border1.color.should_not eq(new_color)
            border2.color.should eq(new_color)
        end
    end
end

describe CrymbleUI::Menu do
    describe ".new" do
        it "creates a menu with a label" do
            menu = CrymbleUI::Menu.new("File")
            menu.label_text.should eq("File")
        end
    end

    describe "#measure" do
        it "sizes based on label width plus padding" do
            menu = CrymbleUI::Menu.new("File")
            constraints = CrymbleUI::BoxConstraints.new(max_width: 800.0, max_height: 28.0)
            size = menu.measure(constraints)

            size.height.should eq(28.0)
            # Width = text width + padding*2 (at least padding*2 = 20.0 even with zero text width)
            size.width.should be >= 20.0
        end
    end
end

describe CrymbleUI::MenuItem do
    describe ".new" do
        it "creates a menu item with label only" do
            item = CrymbleUI::MenuItem.new("New") { }
            item.label_text.should eq("New")
            item.shortcut.should be_nil
            item.checked.should be_false
        end

        it "creates a menu item with label and shortcut" do
            item = CrymbleUI::MenuItem.new("Copy", "Ctrl+C") { }
            item.label_text.should eq("Copy")
            item.shortcut.should eq("Ctrl+C")
        end

        it "creates a checkable menu item" do
            item = CrymbleUI::MenuItem.new("Dark Mode", checked: true) { }
            item.checked.should be_true
        end
    end

    describe "#measure" do
        it "returns fixed height and calculates width from content" do
            item = CrymbleUI::MenuItem.new("New") { }
            constraints = CrymbleUI::BoxConstraints.new
            size = item.measure(constraints)

            size.height.should eq(item.item_height)
            # Width = check_width(16) + label_width + spacing + shortcut_width + padding*2
            size.width.should be > 0.0
        end
    end

    describe "#trigger_click" do
        it "calls the click callback" do
            clicked = false
            item = CrymbleUI::MenuItem.new("Test") { clicked = true }

            item.trigger_click
            clicked.should be_true
        end
    end

    describe "checkable items" do
        it "auto-detects checkable when checked parameter is provided" do
            item_true = CrymbleUI::MenuItem.new("Option", checked: true) { }
            item_true.checkable.should be_true

            item_false = CrymbleUI::MenuItem.new("Option", checked: false) { }
            item_false.checkable.should be_true
        end

        it "is not checkable when checked parameter is nil" do
            item = CrymbleUI::MenuItem.new("Action") { }
            item.checkable.should be_false
        end

        it "keeps menu open when clicking checkable item (via trigger_click)" do
            # Create Menu -> Popup -> MenuItem hierarchy
            menu = CrymbleUI::Menu.new("View")

            # Create checkable item
            clicked = false
            item = CrymbleUI::MenuItem.new("Dark Mode", checked: false) { clicked = true }

            # The menu takes the item, as the DSL does, in a Window
            menu.add_child(item)
            CrymbleUI::Window.new("W", 400, 300).add_child(menu)
            menu.layout(CrymbleUI::BoxConstraints.new(max_height: 28.0), CrymbleUI::Vec2.zero)

            # Open menu
            menu.trigger_click
            menu.open?.should be_true

            # Click checkable item (using trigger_click, which is what the UI calls)
            item.trigger_click

            # Callback should be called
            clicked.should be_true

            # Menu should still be open (checkable items keep menu open)
            menu.open?.should be_true
        end

        it "closes menu when clicking non-checkable item (via trigger_click)" do
            menu = CrymbleUI::Menu.new("File")

            # Create non-checkable action item
            clicked = false
            item = CrymbleUI::MenuItem.new("New") { clicked = true }

            # The menu takes the item, as the DSL does (the item is the menu's: the one it closes), in a Window
            menu.add_child(item)
            CrymbleUI::Window.new("W", 400, 300).add_child(menu)
            menu.layout(CrymbleUI::BoxConstraints.new(max_height: 28.0), CrymbleUI::Vec2.zero)

            # Open menu: the item is in its dropdown
            menu.trigger_click
            menu.open?.should be_true
            item.parent.should be_a(CrymbleUI::Popup)

            # Click non-checkable item (using trigger_click, which is what the UI calls)
            item.trigger_click

            # Callback should be called
            clicked.should be_true

            # Menu should be closed (non-checkable items close menu)
            menu.open?.should be_false
        end
    end

    describe "menu click behavior" do
        it "clicking an open menu closes it" do
            menu = CrymbleUI::Menu.new("File")
            menu.add_child(CrymbleUI::MenuItem.new("New") { }) # a menu opens only with items to show, in a window
            CrymbleUI::Window.new("W", 400, 300).add_child(menu)

            # First click opens the menu
            menu.trigger_click
            menu.open?.should be_true

            # Second click on same menu closes it
            menu.trigger_click
            menu.open?.should be_false
        end
    end

    describe "reconciliation preserves menu state" do
        # Mutation: Menu#popup_carried leaving the old items in the dropdown (it shows the old, unchecked item)
        it "keeps menu open across rebuilds when clicking checkable item, showing the build's item" do
            app = MbViewApp.new
            ui = CrymbleUI::Testing::Driver.new(app, 400, 300)
            ui.find("view").as(CrymbleUI::Menu).trigger_click
            old_menu = ui.find("view").as(CrymbleUI::Menu)
            old_menu.open?.should be_true

            app.dark = true # the item's state changed: the rebuild makes new instances
            app.request_rebuild
            ui.settle

            new_menu = ui.find("view").as(CrymbleUI::Menu)
            new_menu.should_not be(old_menu)
            new_menu.open?.should be_true
            dropdown = ui.app.root.not_nil!.as(CrymbleUI::Window).overlays.compact_map(&.as?(CrymbleUI::Popup)).find!(&.anchor.same?(new_menu))
            dropdown.children.map(&.as(CrymbleUI::MenuItem).checked).should eq([true])
        end
    end

    describe "shortcut alignment" do
        it "sets max_label_width on all menu items for consistent shortcut positioning (the open dropdown's column)" do
            window = CrymbleUI::Window.new("w", 800, 600)
            menubar = CrymbleUI::MenuBar.new
            menu = CrymbleUI::Menu.new("File")

            # Create menu items with different label lengths but all with shortcuts
            item1 = CrymbleUI::MenuItem.new("New", "Ctrl+N") { }
            item2 = CrymbleUI::MenuItem.new("Open", "Ctrl+O") { }
            item3 = CrymbleUI::MenuItem.new("Save", "Ctrl+S") { }

            # Simulate DSL - menu captures items as children
            menu.add_child(item1)
            menu.add_child(item2)
            menu.add_child(item3)
            # In a Window, as every app's tree is: a menu with no window above it raises when it opens
            CrymbleUI::Window.new("W", 400, 300).add_child(menu)

            menubar.add_child(menu)
            window.add_child(menubar)
            window_size = CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0))
            window.layout(window_size, CrymbleUI::Vec2.zero)

            # Open menu: its dropdown's layout calculates and sets max_label_width
            menu.trigger_click
            window.layout(window_size, CrymbleUI::Vec2.zero)

            # All items should have the same max_label_width
            item1.max_label_width.should be > 0
            item2.max_label_width.should eq(item1.max_label_width)
            item3.max_label_width.should eq(item1.max_label_width)

            # max_label_width should be at least as wide as the widest label
            max_width = [item1.label_width, item2.label_width, item3.label_width].max
            item1.max_label_width.should eq(max_width)
        end
    end
end

describe CrymbleUI::Separator do
    describe "#measure" do
        it "returns its fixed height and the width it is given: a bounded width whole, 0 when unbounded" do
            # A menu sizing itself from its items' natural size asks unbounded: the separator claims no width
            # there and never dominates the list; laid out at the list's bounded width, it measures that width.
            sep = CrymbleUI::Separator.new
            size = sep.measure(CrymbleUI::BoxConstraints.new(max_width: 200.0))
            size.height.should eq(CrymbleUI::Separator::SEPARATOR_HEIGHT)
            size.width.should eq(200.0)
            sep.measure(CrymbleUI::BoxConstraints.new).width.should eq(0.0)
        end
    end
end
