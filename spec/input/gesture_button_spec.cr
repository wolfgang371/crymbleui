require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# A GESTURE IS ITS BUTTON'S. A press begins a gesture with the button it pressed; only that button's release ends it -
# its drop, its release and its click. A press of another button while it is held is no gesture of its own (it
# neither takes the gesture over nor ends it), a button the library does not map (Extra1, Extra2) is ignored whole,
# and only a Left press drags. Driven with real events through the run loop's path (TestRenderer#deliver, the
# events as SFML queues them). Each case names the mutation that turns it red.

private K = CrymbleUI::Testing::Keys
private alias B = LibCSFML::MouseButton

# A draggable that records its drag's start and end
private class GestureChip < CrymbleUI::DraggableBox
  class_property starts = 0
  class_property ends = [] of Bool
  class_property rebuild_on_end = false # the app rebuilds when a drag ends (a common host pattern)

  def self.reset : Nil
    @@starts = 0
    @@ends = [] of Bool
    @@rebuild_on_end = false
  end

  def on_drag_start(data : CrymbleUI::DragData)
    @@starts += 1
  end

  def on_drag_end(data : CrymbleUI::DragData, dropped : Bool)
    @@ends << dropped
    CrymbleUI::Widget.app?.not_nil!.request_rebuild if @@rebuild_on_end
  end
end

private class GestureBlock < CrymbleUI::Widget
  class_property releases = 0

  def on_mouse_up(point : CrymbleUI::Vec2, button : CrymbleUI::MouseButton = CrymbleUI::MouseButton::Left)
    @@releases += 1
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 40.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A drop target that counts what it takes, and what it took it from
private class GestureTarget < GestureBlock
  include CrymbleUI::DropTarget
  class_property drops = [] of String

  def accepts_drop?(data : CrymbleUI::DragData) : Bool
    true
  end

  def on_drop(data : CrymbleUI::DragData, position : CrymbleUI::Vec2)
    @@drops << data.as(CrymbleUI::TextDragData).text
  end
end

# A Button, two chips and a drop target in a column
private class GestureApp < CrymbleUI::App
  getter clicks = 0

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 600, 500, id: "window")
    column = CrymbleUI::VStack.new(spacing: 10.0, id: "column")
    column.add_child(CrymbleUI::Button.new("go", id: "go") { @clicks += 1 })
    column.add_child(GestureChip.new(CrymbleUI::TextDragData.new("a"), id: "a").tap(&.add_child(GestureBlock.new)))
    column.add_child(GestureChip.new(CrymbleUI::TextDragData.new("b"), id: "b").tap(&.add_child(GestureBlock.new)))
    column.add_child(GestureTarget.new(id: "target"))
    window.add_child(column)
    window
  end
end

private def gesture_app : {GestureApp, CrymbleUI::Testing::TestRenderer}
  GestureChip.reset
  GestureBlock.releases = 0
  GestureTarget.drops = [] of String
  renderer = CrymbleUI::Testing::TestRenderer.new(600, 500)
  app = GestureApp.new
  CrymbleUI::Widget.app = app
  app.build_tree
  renderer.settle_rendering(app)
  {app, renderer}
end

private def centre(app : CrymbleUI::App, id : String) : {Int32, Int32}
  at = app.find(id).not_nil!.viewport_bounds.center
  {at.x.to_i, at.y.to_i}
end

# A's drag started and over the target: pressed on A, moved past the threshold, then onto the target
private def drag_a_over_target(app, renderer) : {Int32, Int32}
  ax, ay = centre(app, "a")
  tx, ty = centre(app, "target")
  renderer.deliver(app, [K.press_at(ax, ay), K.move_to(ax, ay + 30), K.move_to(tx, ty)])
  app.drag_manager.dragging?.should be_true # instrument: the drag is active
  {tx, ty}
end

private class GesturePanelApp < CrymbleUI::App
  property at = 50.0
  property resizable = true

  def build : CrymbleUI::Widget
    window("W", 600, 400) do
      window_panel("P", @at, @at, 300.0, 200.0, id: "panel", resizable: @resizable) { text("content") }
    end
  end
end

private class GestureGridApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 600, 400)
    window.add_child(CrymbleUI::VirtualMatrix.new(200, 4, id: "grid"))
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

describe "a gesture is its button's" do
  # Mutation: MouseDispatch mapping an unknown button to Left (as it did).
  it "clicks a Button with Left only: Extra1 and Extra2 are ignored, Right and Middle never click" do
    {B::Left => 1, B::Right => 0, B::Middle => 0, B::Extra1 => 0, B::Extra2 => 0}.each do |button, clicks|
      app, renderer = gesture_app
      x, y = centre(app, "go")
      renderer.deliver(app, [K.press_at(x, y, button), K.release_at(x, y, button)])
      {button, app.clicks}.should eq({button, clicks})
      app.mouse_down?.should be_false
    end
  end

  # Mutation: handle_mouse_up ending a drag on any button's release (as it did).
  it "keeps a drag through a right click and drops it at the left release, once" do
    app, renderer = gesture_app
    tx, ty = drag_a_over_target(app, renderer)
    renderer.deliver(app, [K.press_at(tx, ty, B::Right), K.release_at(tx, ty, B::Right)])
    app.drag_manager.dragging?.should be_true
    GestureTarget.drops.should be_empty
    renderer.deliver(app, [K.release_at(tx, ty)])
    GestureTarget.drops.should eq(["a"])
    GestureChip.ends.should eq([true])
  end

  # Mutation: handle_mouse_down taking any button's press as a new gesture (as it did: A's drag ended, B pending, and
  # the right release dropped B).
  it "lets a right press over another draggable mid-drag neither end the drag nor start one" do
    app, renderer = gesture_app
    drag_a_over_target(app, renderer)
    bx, by = centre(app, "b")
    tx, ty = centre(app, "target")
    renderer.deliver(app, [K.move_to(bx, by), K.press_at(bx, by, B::Right), K.move_to(tx, ty),
                           K.release_at(tx, ty, B::Right)])
    app.drag_manager.state.source_widget.try(&.id).should eq("a")
    GestureChip.ends.should be_empty
    renderer.deliver(app, [K.release_at(tx, ty)])
    GestureTarget.drops.should eq(["a"])
    GestureChip.ends.should eq([true])
    GestureChip.starts.should eq(1)
  end

  # Mutation: drag tracking begun on any button's press (DragManager#begin_drag_tracking).
  it "never drags with the right or the middle button" do
    {B::Right, B::Middle}.each do |button|
      app, renderer = gesture_app
      ax, ay = centre(app, "a")
      tx, ty = centre(app, "target")
      renderer.deliver(app, [K.press_at(ax, ay, button), K.move_to(ax, ay + 30), K.move_to(tx, ty),
                             K.release_at(tx, ty, button)])
      {button, GestureChip.starts, GestureTarget.drops}.should eq({button, 0, [] of String})
    end
  end

  # Mutation: handle_mouse_down replacing the pressed widget with any button's (the click was lost).
  it "clicks the Button pressed with Left though another button was pressed and released meanwhile" do
    {B::Right, B::Middle}.each do |button|
      app, renderer = gesture_app
      gx, gy = centre(app, "go")
      tx, ty = centre(app, "target")
      renderer.deliver(app, [K.press_at(gx, gy), K.press_at(tx, ty, button), K.release_at(tx, ty, button)])
      app.mouse_down?.should be_true # the left gesture holds
      renderer.deliver(app, [K.release_at(gx, gy)])
      {button, app.clicks}.should eq({button, 1})
      app.mouse_down?.should be_false
    end
  end

  # Mutation: handle_mouse_up ending the gesture on any release (the middle release would end the Left gesture, and
  # the Left release then finds none: no click).
  it "makes a middle press and release on the Button, while Left is held there, no click of its own" do
    app, renderer = gesture_app
    gx, gy = centre(app, "go")
    renderer.deliver(app, [K.press_at(gx, gy), K.press_at(gx, gy, B::Middle), K.release_at(gx, gy, B::Middle)])
    app.clicks.should eq(0)
    renderer.deliver(app, [K.release_at(gx, gy)])
    app.clicks.should eq(1)
  end

  # A press of the button already held means its release was lost (outside the window): the new press is a new
  # gesture, as before. A guard (green on main): it bounds the rule above - only ANOTHER button's press is ignored.
  it "starts a new gesture when the held button is pressed again (its release was lost)" do
    app, renderer = gesture_app
    ax, ay = centre(app, "a")
    gx, gy = centre(app, "go")
    renderer.deliver(app, [K.press_at(ax, ay), K.press_at(gx, gy), K.release_at(gx, gy)])
    app.clicks.should eq(1)
    app.mouse_down?.should be_false
  end

  # The held button's release lost (another window took the focus): FocusLost ends the gesture - no click, and the
  # other buttons are free again. Mutation: FocusLost not ending the gesture (a stuck Right would swallow every later
  # Left press).
  it "ends a gesture when the window loses the focus, so the next Left click clicks" do
    app, renderer = gesture_app
    gx, gy = centre(app, "go")
    renderer.deliver(app, [K.press_at(gx, gy, B::Right), K.focus_lost])
    app.mouse_down?.should be_false
    renderer.deliver(app, K.click_at(gx, gy))
    app.clicks.should eq(1)
  end

  # The same button pressed again (its release was lost): the old gesture ends first - its widget hears the release,
  # so a panel pressed to move is moving no more. Mutation: the new press only replacing the pressed widget (as it
  # did: the panel stayed in its move).
  it "ends the old gesture, its widget released, when the held button is pressed again" do
    app = GesturePanelApp.new
    renderer = settled(app)
    panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
    x, y = (panel.x + 40).to_i, (panel.y + panel.title_bar_height / 2).to_i
    renderer.deliver(app, [K.press_at(x, y), K.move_to(x + 20, y + 20)])
    renderer.deliver(app, [K.press_at(560, 380), K.release_at(560, 380)]) # outside the panel, its release lost before
    app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).interaction_mode.should eq(CrymbleUI::InteractionMode::Idle)
  end

  # A drag's release lost, the left button pressed again: the old drag is cancelled and its source's on_drag_end asks
  # for a rebuild, run before the new press - which must land in the tree that rebuild made, so its release clicks.
  # Mutation: handle_mouse_down reading the root before end_gesture (the press hit the disposed old tree: no click).
  it "presses the rebuilt tree when ending the old gesture rebuilt it" do
    app, renderer = gesture_app
    GestureChip.rebuild_on_end = true
    drag_a_over_target(app, renderer)
    gx, gy = centre(app, "go")
    renderer.deliver(app, [K.press_at(gx, gy), K.release_at(gx, gy)]) # the drag's own release was lost
    GestureChip.ends.should eq([false])
    app.clicks.should eq(1)
  end

  # FocusLost is the mouse path's too (MouseDispatch, which both renderers take), not only TestRenderer's.
  # Mutation: MouseDispatch not taking FocusLost (the run loop's gesture would never end).
  it "ends a gesture by MouseDispatch on FocusLost" do
    app, renderer = gesture_app
    gx, gy = centre(app, "go")
    app.handle_mouse_down(CrymbleUI::Vec2.new(gx, gy), CrymbleUI::MouseButton::Right)
    mouse = CrymbleUI::MouseDispatch.new
    mouse.mouse_event?(K.focus_lost).should be_true
    mouse.handle(K.focus_lost, app)
    app.mouse_down?.should be_false
  end

  # An active drag ended without its release (FocusLost) ends as a drop does for the pressed widget: the drag's end
  # is what it hears (on_drag_end, undropped), not a release. Mutation: end_gesture releasing the pressed widget
  # after cancelling an active drag.
  it "ends a drag without its release as a drop ends it: no release for the pressed widget" do
    app, renderer = gesture_app
    drag_a_over_target(app, renderer)
    renderer.deliver(app, [K.focus_lost])
    GestureChip.ends.should eq([false])
    GestureBlock.releases.should eq(0)
    app.mouse_down?.should be_false
  end

  # Mutation: WindowPanel#press_frame acting on any button (a right- or middle-drag moved the panel).
  it "moves a panel by its title with Left only" do
    {B::Left => {110.0, 100.0}, B::Right => {50.0, 50.0}, B::Middle => {50.0, 50.0}}.each do |button, to|
      app = GesturePanelApp.new
      renderer = settled(app)
      panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
      x, y = (panel.x + 40).to_i, (panel.y + panel.title_bar_height / 2).to_i
      renderer.deliver(app, [K.press_at(x, y, button), K.move_to(x + 60, y + 50), K.release_at(x + 60, y + 50, button)])
      moved = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
      {button, moved.x, moved.y}.should eq({button, to[0], to[1]})
    end
  end

  # A panel's title double-clicked, then clicked a third time at once: the second click used the first up, so the third
  # is a first click again - maximized, not toggled back. Mutation: the second click recording itself as a first (as
  # WindowPanel's did: its time reset to now).
  it "toggles a panel once on a triple-click of its title" do
    app = GesturePanelApp.new
    app.at = 0.0 # at the window origin, so maximized it keeps its title bar where it was: the three clicks are on it
    app.resizable = false
    renderer = settled(app)
    panel = app.find("panel").not_nil!.as(CrymbleUI::WindowPanel)
    x, y = (panel.x + 40).to_i, (panel.y + panel.title_bar_height / 2).to_i
    renderer.deliver(app, K.click_at(x, y))
    CrymbleUI::Clock.advance(0.1.seconds)
    renderer.deliver(app, K.click_at(x, y)) # maximizes
    CrymbleUI::Clock.advance(0.1.seconds)
    renderer.deliver(app, K.click_at(x, y))
    app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).maximized.should be_true
  end

  # Mutation: VirtualMatrix#press running its Left branch for Middle (as it did: the cell activated).
  it "activates no grid cell on a middle double-click" do
    app = GestureGridApp.new
    renderer = settled(app)
    activations = 0
    grid = app.find("grid").not_nil!.as(CrymbleUI::VirtualMatrix)
    grid.on_cell_activate = ->(cell : {Int32, Int32}) { activations += 1; true }
    at = grid.active_cells[{1, 1}].absolute_bounds.center
    x, y = at.x.to_i, at.y.to_i
    {B::Middle, B::Middle, B::Left, B::Left}.each do |button| # the two left clicks: the control
      renderer.deliver(app, [K.press_at(x, y, button), K.release_at(x, y, button)])
      CrymbleUI::Clock.advance(0.1.seconds)
      activations.should eq(0) if button.middle?
    end
    activations.should eq(1)
  end

  # Mutation: VirtualMatrix#press running its Left branch for Middle (a middle drag at a column's edge resized it).
  it "resizes no grid column with the middle button" do
    {B::Middle, B::Left}.each do |button|
      app = GestureGridApp.new
      renderer = settled(app)
      grid = app.find("grid").not_nil!.as(CrymbleUI::VirtualMatrix)
      before = grid.get_col_width(1)
      edge = grid.active_cells[{1, 1}].absolute_bounds
      x, y = edge.right.to_i, (grid.viewport_bounds.y + 5).to_i # column 1's far edge, in the ruler strip
      renderer.deliver(app, [K.press_at(x, y, button), K.move_to(x + 40, y), K.release_at(x + 40, y, button)])
      {button, grid.get_col_width(1) != before}.should eq({button, button.left?})
    end
  end

  # Mutation: ScrollView's scrollbar press acting on any button (a right-drag of the thumb scrolled).
  it "drags a grid's scrollbar thumb with Left only" do
    {B::Left, B::Right}.each do |button|
      app = GestureGridApp.new
      renderer = settled(app)
      bounds = app.find("grid").not_nil!.viewport_bounds
      x, y = (bounds.right - 8).to_i, (bounds.y + 26).to_i # the thumb, just below the up arrow, at scroll 0
      renderer.deliver(app, [K.press_at(x, y, button), K.move_to(x, y + 80), K.release_at(x, y + 80, button)])
      scrolled = app.find("grid").not_nil!.as(CrymbleUI::VirtualMatrix).scroll_offset.y
      {button, scrolled > 0.0}.should eq({button, button.left?})
    end
  end
end
