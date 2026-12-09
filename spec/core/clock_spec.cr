require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/driver"
require "../../src/testing/test_renderer"
require "../../src/testing/configurable_matrix_adapter"

# ONE CLOCK. Timers and the double-click checks read CrymbleUI::Clock, so a spec (or a fuzzer) decides what "a second
# later" is: a held clock stands still while real time passes, and moves only when the spec advances it. A double
# click is two clicks close together on THAT clock, never on the wall clock of a slow or a fast machine. A spec's clock
# is held for the whole spec process, every example starting at one instant; it moves only by Clock.advance.

private def clock_click(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer, at : CrymbleUI::Vec2)
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
  renderer.settle_rendering(app)
end

private class ClockPanelApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Clock", 600, 400) do
      window_panel("P", 50.0, 50.0, 300.0, 200.0, id: "panel") { text("content") }
    end
  end
end

private class ClockGridApp < CrymbleUI::App
  getter activations = [] of {Int32, Int32}

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Clock", 600, 400)
    grid = CrymbleUI::VirtualMatrix.new(10, 4, id: "grid")
    grid.on_cell_activate = ->(cell : {Int32, Int32}) { @activations << cell; true }
    window.add_child(grid)
    window
  end
end

describe "CrymbleUI::Clock" do
  {0.1, 1.0}.each do |gap|
    double = gap < 0.5
    it "makes two title clicks #{gap} s apart on the clock #{double ? "" : "not "}a double click (maximize)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
      app = ClockPanelApp.new
      app.build_tree
      renderer.settle_rendering(app)
      panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
      at = CrymbleUI::Vec2.new(panel.x + 40.0, panel.y + panel.title_bar_height / 2.0)
      clock_click(app, renderer, at)
      CrymbleUI::Clock.advance(gap.seconds)
      clock_click(app, renderer, at)
      app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).maximized.should eq double
    end

    it "makes two clicks on a text field #{gap} s apart on the clock #{double ? "" : "not "}a double click (full edit)" do
      field = CrymbleUI::TextInput.new(value: "abc", mode: CrymbleUI::TextInputMode::QuickEntry, id: "field")
      window = CrymbleUI::Window.new("Clock", 400, 200)
      window.add_child(CrymbleUI::VStack.new.tap(&.add_child(field)))
      app = TestApp.new
      app.root_widget = window
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 200)
      renderer.settle_rendering(app)
      b = field.absolute_bounds
      at = CrymbleUI::Vec2.new(b.x + b.width / 2, b.y + b.height / 2)
      clock_click(app, renderer, at)
      CrymbleUI::Clock.advance(gap.seconds)
      clock_click(app, renderer, at)
      (field.edit_mode == CrymbleUI::TextInputMode::FullEdit).should eq double
    end

    it "makes two clicks on a grid cell #{gap} s apart on the clock #{double ? "" : "not "}a double click (activate)" do
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
      app = ClockGridApp.new
      app.build_tree
      renderer.settle_rendering(app)
      grid = app.find("grid").not_nil!.as(CrymbleUI::VirtualMatrix)
      b = grid.active_cells[{1, 1}].absolute_bounds # the middle of a cell, away from its resize edges
      at = CrymbleUI::Vec2.new(b.x + b.width / 2, b.y + b.height / 2)
      clock_click(app, renderer, at)
      CrymbleUI::Clock.advance(gap.seconds)
      clock_click(app, renderer, at)
      app.activations.size.should eq(double ? 1 : 0)
    end
  end

  # A regression guard, green on main too: TestRenderer frames run no timers, only Driver#advance does
  it "holds timers until the clock reaches them, and fires them then" do
    fired = 0
    driver = CrymbleUI::Testing::Driver.new(ClockPanelApp.new, 600, 400)
    CrymbleUI::Widget.scheduler.not_nil!.schedule(0.05.seconds) { fired += 1 }
    driver.settle
    fired.should eq 0
    driver.advance(0.05)
    fired.should eq 1
  end
end
