require "../spec_helper"
require "../../src/widgets/window_panel"
require "../../src/widgets/popup"
require "../../src/widgets/window"
require "../../src/testing/test_renderer"
require "../../src/testing/driver"
require "../../src/testing/keys"

# WindowPanel/Popup topmost-lookup registry (mirrors Layer.@@all_layers, spec/core/layer_spec.cr).
# find_all_panels/find_all_popups (widget.cr) now read WindowPanel.all_in_tree/Popup.all_in_tree
# instead of walking the whole widget tree. This spec covers the two correctness risks that
# a registry (unlike a tree walk) introduces:
#
#   1. equal-z tie-break: find_topmost_panel breaks a z_index tie via Enumerable#max_by, which
#      keeps the FIRST-encountered element on a tie. Pre-refactor that was DFS order (self, then
#      @children in array order); post-refactor it's registry (Set) iteration order, which Crystal
#      guarantees is INSERTION order (i.e. construction order — Popup/WindowPanel.register runs in
#      initialize). For the natural "construct, then immediately attach as a child" pattern used
#      throughout this codebase, construction order == attach order == DFS order, so the two
#      mechanisms agree without any extra tie-break machinery.
#   2. lifecycle: the registry must not grow unboundedly across rebuild/root-swap, a dropped panel
#      must stop winning find_topmost_panel, a re-created panel must register fresh, and a
#      closed-but-in-tree panel must stay excluded from find_topmost_panel.
describe "WindowPanel/Popup registry" do
  describe "equal-z tie-break" do
    it "find_topmost_panel picks the FIRST-constructed panel on a z_index tie" do
      window = CrymbleUI::Window.new("W", 800, 600)

      # Construct-then-attach, in sequence — panel1 fully attached before panel2 is even
      # constructed. DFS order (window.children array order) == construction/registration
      # order here, so the two tie-break mechanisms (old: DFS-first, new: registry-first)
      # necessarily agree in this — the realistic — case.
      panel1 = CrymbleUI::WindowPanel.new("Panel 1", 10.0, 10.0, 200.0, 150.0, id: "p1")
      window.add_child(panel1)
      panel2 = CrymbleUI::WindowPanel.new("Panel 2", 220.0, 10.0, 200.0, 150.0, id: "p2")
      window.add_child(panel2)

      panel1.z_index.should eq(panel2.z_index) # both default z=0 — the tie under test

      window.find_topmost_panel.should eq(panel1)
    end

    it "agrees regardless of which panel is queried as root's descendant (both orders exercised)" do
      window = CrymbleUI::Window.new("W", 800, 600)
      first = CrymbleUI::WindowPanel.new("First", 10.0, 10.0, 100.0, 100.0, id: "first")
      window.add_child(first)
      second = CrymbleUI::WindowPanel.new("Second", 130.0, 10.0, 100.0, 100.0, id: "second")
      window.add_child(second)
      third = CrymbleUI::WindowPanel.new("Third", 250.0, 10.0, 100.0, 100.0, id: "third")
      window.add_child(third)

      # All three tie at the default z=0; the winner must be deterministic and equal to the
      # first constructed/attached, not an arbitrary registry-iteration artifact.
      window.find_topmost_panel.should eq(first)
    end
  end

  describe "lifecycle" do
    it "registry_size does not grow unboundedly across repeated root-swaps" do
      last_panel = nil
      5.times do |i|
        window = CrymbleUI::Window.new("W#{i}", 800, 600)
        panel = CrymbleUI::WindowPanel.new("Panel", 10.0, 10.0, 200.0, 150.0, id: "p")
        window.add_child(panel)
        last_panel = panel
        CrymbleUI::WindowPanel.cleanup_orphaned(window)
      end

      CrymbleUI::WindowPanel.registry_size.should eq(1)
      CrymbleUI::WindowPanel.all_in_tree(CrymbleUI::Window.new("Other", 10, 10)).should_not contain(last_panel)
    end

    it "a dropped panel no longer wins find_topmost_panel after cleanup_orphaned" do
      window = CrymbleUI::Window.new("W", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 10.0, 10.0, 200.0, 150.0, z_index: 99, id: "p")
      window.add_child(panel)
      window.find_topmost_panel.should eq(panel)

      new_root = CrymbleUI::Window.new("W2", 800, 600)
      CrymbleUI::WindowPanel.cleanup_orphaned(new_root)

      new_root.find_topmost_panel.should be_nil
      # The stale panel itself must be gone from the registry entirely (not just filtered),
      # so it can never again win a lookup against ANY root.
      CrymbleUI::WindowPanel.all_in_tree(window).should_not contain(panel)
    end

    it "a re-created panel (fresh instance via app.rebuild) registers fresh; the old instance is pruned" do
      app = RegistryRebuildPanelApp.new
      app.build_tree
      first_root = app.root.not_nil!
      first_panel = first_root.find_by_id("p").not_nil!.as(CrymbleUI::WindowPanel)
      CrymbleUI::WindowPanel.all_in_tree(first_root).should contain(first_panel)

      app.rebuild # build() constructs a BRAND NEW WindowPanel instance for id "p"
      second_root = app.root.not_nil!
      second_panel = second_root.find_by_id("p").not_nil!.as(CrymbleUI::WindowPanel)

      second_panel.should_not eq(first_panel) # reconciliation copies state, not identity
      CrymbleUI::WindowPanel.all_in_tree(second_root).should contain(second_panel)
      CrymbleUI::WindowPanel.all_in_tree(second_root).should_not contain(first_panel)
    end

    it "a closed-but-in-tree panel is excluded from find_topmost_panel while a lower-z open one wins" do
      window = CrymbleUI::Window.new("W", 800, 600)
      low = CrymbleUI::WindowPanel.new("Low", 10.0, 10.0, 200.0, 150.0, z_index: 1, id: "low")
      window.add_child(low)
      high = CrymbleUI::WindowPanel.new("High", 10.0, 10.0, 200.0, 150.0, z_index: 5, id: "high")
      window.add_child(high)
      high.closed = true

      window.find_topmost_panel.should eq(low)
    end
  end

  describe "Popup registry lifecycle" do
    it "prunes an orphaned popup after cleanup_orphaned (root-swap)" do
      window = CrymbleUI::Window.new("W", 800, 600)
      popup = CrymbleUI::Popup.new(width: 50.0, height: 50.0)
      window.add_child(popup)

      CrymbleUI::Popup.all_in_tree(window).should contain(popup)

      new_root = CrymbleUI::Text.new("Replacement")
      CrymbleUI::Popup.cleanup_orphaned(new_root)

      CrymbleUI::Popup.all_in_tree(new_root).should_not contain(popup)
      CrymbleUI::Popup.all_in_tree(window).should_not contain(popup)
    end
  end
end

# Constructs a BRAND NEW WindowPanel (id "p") on every build() call — models a real reactive
# app (unlike TestApp's root_widget=, which just returns the same instance back).
class RegistryRebuildPanelApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 800, 600)
    panel = CrymbleUI::WindowPanel.new("Panel", 10.0, 10.0, 200.0, 150.0, z_index: 0, id: "p")
    window.add_child(panel)
    window
  end
end

# A CLOSED POPUP LEAVES THE REGISTRY: a menu opens a new Popup each time and its close drops it for good (the window's
# remove_overlay disposes it), so the registry - walked by every find_all_popups, several times a frame - must not keep
# it. Each closing path, opened and closed 6 times through the App; the registry holds no closed one, and a frame's
# registry walk costs what it did after the first cycle.
private class RegistryCloseApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("registry", 800, 600) do
      vstack(spacing: 4.0) do
        menubar(id: "rc_bar") do
          menu("File", id: "rc_file") { 3.times { |i| menu_item("Item #{i}") { } } }
        end
        hstack { widget(CrymbleUI::ComboBox.new(%w(a b c), width: 120.0, id: "rc_combo")) }
      end
    end
  end
end

private def registry_center(w : CrymbleUI::Widget) : CrymbleUI::Vec2
  b = w.absolute_bounds
  CrymbleUI::Vec2.new(b.x + b.width / 2.0, b.y + b.height / 2.0)
end

describe "a closed popup" do
  {% for path in %w(title_again outside escape item combo_outside root_replaced) %}
    it "leaves the popup registry when it closes ({{ path.id }}): a frame's registry walk stays what one cycle left" do
      CrymbleUI::Popup.clear_registry
      app = RegistryCloseApp.new
      app.build_tree
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600, pixels: false)
      renderer.settle_rendering(app)
      combo = {{ path == "combo_outside" }}
      opener = combo ? app.find("rc_combo").not_nil! : app.find("rc_file").not_nil!
      click = ->(at : CrymbleUI::Vec2) do
        CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
        renderer.mouse_down(at.x, at.y)
        renderer.mouse_up(at.x, at.y)
        renderer.render_frame(app)
      end
      walks = [] of Int32
      6.times do
        click.call(registry_center(opener))
        app.root.not_nil!.find_all_popups.size.should eq(1) # instrument: it opened
        {% if path == "title_again" %}
          click.call(registry_center(opener))
        {% elsif path == "outside" || path == "combo_outside" %}
          click.call(CrymbleUI::Vec2.new(700.0, 500.0))
        {% elsif path == "root_replaced" %}
          app.build_tree # a new root while the menu is open: the old window's open dropdown leaves with it
          renderer.render_frame(app)
          opener = app.find("rc_file").not_nil!
        {% elsif path == "escape" %}
          renderer.deliver(app, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Escape)) # the run loop's path
        {% else %}
          click.call(registry_center(app.root.not_nil!.find_all_popups.first.children.first))
        {% end %}
        app.root.not_nil!.find_all_popups.should be_empty # instrument: it closed
        CrymbleUI::Widget::Counters.popup_walk_visits = 0
        renderer.render_frame(app)
        walks << CrymbleUI::Widget::Counters.popup_walk_visits
        # nothing is open now, so nothing may stay registered
        CrymbleUI::Popup.registry_size.should eq(0)
      end
      walks.uniq.size.should eq(1)
    end
  {% end %}
end

# A menu the app KEEPS across builds (memoized), open when a new root replaces the old: it closes as a menu closes - its
# items taken back first - so its dropdown leaves the registry and the next open shows its items again
private class RegistryKeptMenuApp < CrymbleUI::App
  getter bar : CrymbleUI::MenuBar = CrymbleUI::MenuBar.new(id: "rk_bar").tap { |bar|
    bar.add_child(CrymbleUI::Menu.new("File", id: "rk_file").tap { |m|
      3.times { |i| m.add_child(CrymbleUI::MenuItem.new("Item #{i}")) }
    })
  }

  def build : CrymbleUI::Widget
    window("kept menu", 800, 600) { vstack { widget(bar) } }
  end
end

describe "a kept open menu across a new root" do
  it "closes with its old window: its dropdown leaves the registry, and it opens again with its items" do
    CrymbleUI::Popup.clear_registry
    app = RegistryKeptMenuApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600, pixels: false)
    renderer.settle_rendering(app)
    click = ->(w : CrymbleUI::Widget) do
      CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
      at = registry_center(w)
      renderer.mouse_down(at.x, at.y)
      renderer.mouse_up(at.x, at.y)
      renderer.render_frame(app)
    end
    file = app.find("rk_file").not_nil!.as(CrymbleUI::Menu)
    click.call(file)
    file.open?.should be_true # instrument
    app.build_tree
    renderer.render_frame(app)
    app.find("rk_file").not_nil!.same?(file).should be_true # instrument: kept
    file.open?.should be_false
    app.bar.menu_system_active.should be_false # closed as a dismiss closes it: no hover opens a sibling unasked
    CrymbleUI::Popup.registry_size.should eq(0)
    click.call(file)
    open = app.root.not_nil!.find_all_popups
    open.size.should eq(1)
    open.first.children.size.should eq(3)
    open.first.children.each { |item| item.dead?.should be_false }
  end
end

# A ComboBox the app keeps, open when a new root replaces the old: it collapses as a click outside collapses it, so its
# dropdown leaves the registry and the box opens again (an expand while it still counts as open does nothing)
private class RegistryKeptComboApp < CrymbleUI::App
  getter combo = CrymbleUI::ComboBox.new(%w(a b c), width: 120.0, id: "rk_combo")

  def build : CrymbleUI::Widget
    window("kept combo", 800, 600) { vstack { hstack { widget(combo) } } }
  end
end

describe "a kept open combo box across a new root" do
  it "collapses with its old window: its dropdown leaves the registry, and it opens again" do
    CrymbleUI::Popup.clear_registry
    app = RegistryKeptComboApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600, pixels: false)
    renderer.settle_rendering(app)
    click = -> do
      CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
      at = registry_center(app.combo)
      renderer.mouse_down(at.x, at.y)
      renderer.mouse_up(at.x, at.y)
      renderer.render_frame(app)
    end
    click.call
    app.combo.popup_open?.should be_true # instrument
    app.build_tree
    renderer.render_frame(app)
    app.combo.popup_open?.should be_false
    CrymbleUI::Popup.registry_size.should eq(0)
    click.call
    app.combo.popup_open?.should be_true
    open = app.root.not_nil!.find_all_popups
    open.size.should eq(1)
    open.first.dead?.should be_false
  end
end
