require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# A GESTURE OUTLIVES A REBUILD BY THE WIDGET IT TARGETS. A press's widget is handed to its reconcile successor (App's
# counterpart), so a scrollbar thumb drag goes on; and a double-click's FIRST click is the widget's state like any
# other, carried to its successor - two clicks on a grid cell, a panel's title or a text field are a double-click
# though the app rebuilt between them. And a widget born now has had no first click. The spec clock is held
# (src/core/clock.cr), so "close together" is the spec's, never the machine's. Each case names the mutation that
# turns it red.

private K = CrymbleUI::Testing::Keys

private class RebuildGridApp < CrymbleUI::App
  getter activations = 0

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 600, 400)
    grid = CrymbleUI::VirtualMatrix.new(200, 4, id: "grid")
    grid.on_cell_activate = ->(cell : {Int32, Int32}) { @activations += 1; true }
    window.add_child(grid)
    window
  end
end

private class RebuildPanelApp < CrymbleUI::App
  property at = 50.0
  property resizable = true

  def build : CrymbleUI::Widget
    window("W", 600, 400) do
      window_panel("P", @at, @at, 300.0, 200.0, id: "panel", resizable: @resizable) { text("content") }
    end
  end
end

private class RebuildFieldApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 400, 200)
    field = CrymbleUI::TextInput.new(value: "abc", mode: CrymbleUI::TextInputMode::QuickEntry, id: "field")
    window.add_child(CrymbleUI::VStack.new(id: "column").tap(&.add_child(field)))
    window
  end
end

private def settled(app : CrymbleUI::App, width = 600, height = 400) : CrymbleUI::Testing::TestRenderer
  renderer = CrymbleUI::Testing::TestRenderer.new(width, height)
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  renderer
end

# Two clicks at `at`, 0.1 s apart on the held clock (a double-click by every widget's time), with a rebuild between
# them when `rebuild` - the widget the second click lands on is then its first's successor
private def double_click(app : CrymbleUI::App, renderer, at : CrymbleUI::Vec2, rebuild : Bool) : Nil
  x, y = at.x.to_i, at.y.to_i
  renderer.deliver(app, K.click_at(x, y))
  if rebuild
    app.rebuild
    renderer.settle_rendering(app)
  end
  CrymbleUI::Clock.advance(0.1.seconds)
  renderer.deliver(app, K.click_at(x, y))
end

private def panel(app) : CrymbleUI::WindowPanel
  app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
end

describe "a gesture outlives a rebuild" do
  # Mutation: VirtualMatrix's first click (its cell and time) in plain ivars (as it was: lost with the old grid).
  it "activates a grid cell double-clicked across a rebuild" do
    {false, true}.each do |rebuild|
      app = RebuildGridApp.new
      renderer = settled(app)
      cell = app.find("grid").not_nil!.as(CrymbleUI::VirtualMatrix).active_cells[{1, 1}].absolute_bounds
      double_click(app, renderer, cell.center, rebuild)
      {rebuild, app.activations}.should eq({rebuild, 1})
    end
  end

  # Mutation: WindowPanel's first title click in plain ivars (as it was).
  it "maximizes a panel whose title was double-clicked across a rebuild" do
    {false, true}.each do |rebuild|
      app = RebuildPanelApp.new
      renderer = settled(app)
      at = CrymbleUI::Vec2.new(panel(app).x + 40.0, panel(app).y + panel(app).title_bar_height / 2.0)
      double_click(app, renderer, at, rebuild)
      {rebuild, panel(app).maximized}.should eq({rebuild, true})
    end
  end

  # Mutation: TextInput's first click in a plain ivar (as it was).
  it "takes a text field double-clicked across a rebuild into full edit" do
    {false, true}.each do |rebuild|
      app = RebuildFieldApp.new
      renderer = settled(app, 400, 200)
      field = app.find("field").not_nil!
      double_click(app, renderer, field.absolute_bounds.center, rebuild)
      mode = app.find("field").not_nil!.as(CrymbleUI::TextInput).edit_mode
      {rebuild, mode}.should eq({rebuild, CrymbleUI::TextInputMode::FullEdit})
    end
  end

  # A panel born now has had no first click: its first title click, at once, at the spot a never-clicked panel's
  # record names (the window origin), is a single click. Mutation: WindowPanel's first-click time initialised to now
  # (as it was: the single click maximized a non-resizable panel at the origin).
  it "never takes a panel's first title click right after its build as a double-click" do
    app = RebuildPanelApp.new
    app.at = 0.0
    app.resizable = false # no resize band at the corner: the press reaches the title
    renderer = settled(app)
    renderer.deliver(app, K.click_at(2, 2))
    panel(app).maximized.should be_false
  end

  # A guard, green on main (the chrome ScrollView pairs with its predecessor): a thumb drag with a rebuild between two
  # moves scrolls as far as one without. Mutation: drop the chrome view's adopt in VirtualMatrix#copy_state_from.
  it "goes on with a grid's scrollbar thumb drag across a rebuild" do
    scrolled = {false, true}.map do |rebuild|
      app = RebuildGridApp.new
      renderer = settled(app)
      bounds = app.find("grid").not_nil!.viewport_bounds
      x, y = (bounds.right - 8).to_i, (bounds.y + 26).to_i # the thumb, just below the up arrow, at scroll 0
      renderer.deliver(app, [K.press_at(x, y), K.move_to(x, y + 40)])
      if rebuild
        app.rebuild
        renderer.settle_rendering(app)
      end
      renderer.deliver(app, [K.move_to(x, y + 80), K.release_at(x, y + 80)])
      app.find("grid").not_nil!.as(CrymbleUI::VirtualMatrix).scroll_offset.y
    end
    scrolled[0].should be > 0.0
    scrolled[1].should eq(scrolled[0])
  end
end
