require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/window_panel"
require "../../src/widgets/button"
require "../../src/layout/hstack"

# The eight resize handles of a WindowPanel, each through the mouse as a user drags it: the near side of an axis
# (left, top) moves the origin and keeps the far edge, the far side (right, bottom) changes the size only, a corner
# does both its axes, each axis floors on its own (an empty panel's floor is MIN_PANEL_SIZE on both), and the cursor
# a hover shows says which handle a press takes. The panel: 300x200 at (200, 150), no close button (its rect would
# take a corner's click).

private RE_X = 200.0
private RE_Y = 150.0
private RE_W = 300.0
private RE_H = 200.0

private def re_panel(resizable = true) : {CrymbleUI::Testing::TestRenderer, TestApp, CrymbleUI::WindowPanel}
  renderer = CrymbleUI::Testing::TestRenderer.new(1000, 700)
  app = TestApp.new
  window = CrymbleUI::Window.new("T", 1000, 700)
  panel = CrymbleUI::WindowPanel.new("P", RE_X, RE_Y, RE_W, RE_H, closeable: false, resizable: resizable, id: "p")
  window.add_child(panel)
  app.root_widget = window
  renderer.settle_rendering(app)
  {renderer, app, panel}
end

# The handles by side: `sx` -1 the left, 1 the right, 0 neither; `sy` the same for top and bottom
private RE_HANDLES = {
  {"Left", -1, 0}, {"Right", 1, 0}, {"Top", 0, -1}, {"Bottom", 0, 1},
  {"TopLeft", -1, -1}, {"TopRight", 1, -1}, {"BottomLeft", -1, 1}, {"BottomRight", 1, 1},
}

# A point 2 units inside the handle on sides (sx, sy): the middle of a side, or the corner
private def re_handle(sx : Int32, sy : Int32) : CrymbleUI::Vec2
  x = {-1 => RE_X + 2.0, 1 => RE_X + RE_W - 2.0}.fetch(sx, RE_X + RE_W / 2.0)
  y = {-1 => RE_Y + 2.0, 1 => RE_Y + RE_H - 2.0}.fetch(sy, RE_Y + RE_H / 2.0)
  CrymbleUI::Vec2.new(x, y)
end

# Drags the handle on sides (sx, sy) by (dx, dy) and answers the panel's {x, y, width, height} after the frame
private def re_drag(sx : Int32, sy : Int32, dx : Float64, dy : Float64) : {Float64, Float64, Float64, Float64}
  renderer, app, panel = re_panel
  from = re_handle(sx, sy)
  panel.maximize_button_rect.contains_point(from).should be_false # instrument: the press is on the frame
  renderer.mouse_down(from.x, from.y)
  renderer.mouse_move(from.x + dx, from.y + dy)
  renderer.render_frame(app)
  renderer.mouse_up(from.x + dx, from.y + dy)
  renderer.render_frame(app)
  {panel.x, panel.y, panel.width, panel.height}
end

# A panel whose two floors differ: a row of buttons makes its width floor (content) well above its height floor
# (MIN_PANEL_SIZE, 100). 600x300 at (200, 150). Drags the handle on sides (sx, sy) 2 units inside by (dx, dy) and
# answers {x, y, width, height} after the frame.
private def re_drag_wide(sx : Int32, sy : Int32, dx : Float64, dy : Float64) : {Float64, Float64, Float64, Float64}
  renderer = CrymbleUI::Testing::TestRenderer.new(1400, 800)
  app = TestApp.new
  window = CrymbleUI::Window.new("T", 1400, 800)
  panel = CrymbleUI::WindowPanel.new("P", RE_X, RE_Y, 600.0, 300.0, closeable: false, id: "p")
  row = CrymbleUI::HStack.new(spacing: 4.0)
  6.times { |i| row.add_child(CrymbleUI::Button.new("Item#{i}") { }) }
  panel.add_child(row)
  window.add_child(panel)
  app.root_widget = window
  renderer.settle_rendering(app)
  x = {-1 => panel.x + 2.0, 1 => panel.x + panel.width - 2.0}.fetch(sx, panel.x + panel.width / 2.0)
  y = {-1 => panel.y + 2.0, 1 => panel.y + panel.height - 2.0}.fetch(sy, panel.y + panel.height / 2.0)
  renderer.mouse_down(x, y)
  renderer.mouse_move(x + dx, y + dy)
  renderer.render_frame(app)
  renderer.mouse_up(x + dx, y + dy)
  renderer.render_frame(app)
  {panel.x, panel.y, panel.width, panel.height}
end

describe "WindowPanel resize handles" do
  # Every handle dragged 40 left and 30 up: a near side grows (its origin follows the pointer), a far side shrinks
  # (its origin stays), an axis the handle has not is left as it is
  {
    {"Left", -1, 0, {160.0, 150.0, 340.0, 200.0}},
    {"Right", 1, 0, {200.0, 150.0, 260.0, 200.0}},
    {"Top", 0, -1, {200.0, 120.0, 300.0, 230.0}},
    {"Bottom", 0, 1, {200.0, 150.0, 300.0, 170.0}},
    {"TopLeft", -1, -1, {160.0, 120.0, 340.0, 230.0}},
    {"TopRight", 1, -1, {200.0, 120.0, 260.0, 230.0}},
    {"BottomLeft", -1, 1, {160.0, 150.0, 340.0, 170.0}},
    {"BottomRight", 1, 1, {200.0, 150.0, 260.0, 170.0}},
  }.each do |(edge, sx, sy, expected)|
    it "moves the #{edge} handle with the pointer: #{expected}" do
      re_drag(sx, sy, -40.0, -30.0).should eq(expected)
    end
  end

  # Every handle dragged 400 inward on both axes: each axis stops at its floor (100), a near side's far edge stays
  # where it was (500 on x, 350 on y)
  {
    {"Left", -1, 0, {400.0, 150.0, 100.0, 200.0}},
    {"Right", 1, 0, {200.0, 150.0, 100.0, 200.0}},
    {"Top", 0, -1, {200.0, 250.0, 300.0, 100.0}},
    {"Bottom", 0, 1, {200.0, 150.0, 300.0, 100.0}},
    {"TopLeft", -1, -1, {400.0, 250.0, 100.0, 100.0}},
    {"TopRight", 1, -1, {200.0, 250.0, 100.0, 100.0}},
    {"BottomLeft", -1, 1, {400.0, 150.0, 100.0, 100.0}},
    {"BottomRight", 1, 1, {200.0, 150.0, 100.0, 100.0}},
  }.each do |(edge, sx, sy, expected)|
    it "stops the #{edge} handle at the floor of each axis: #{expected}" do
      re_drag(sx, sy, -400.0 * sx, -400.0 * sy).should eq(expected)
    end
  end

  # Each axis floors at its OWN minimum: here the width's (the buttons' row) is above the height's (100). A floor of
  # the wrong axis would show as a width of 100 or a height of the row's
  it "floors the width at the content and the height at 100, each handle on its own axis" do
    wide = re_drag_wide(1, 0, -900.0, 0.0)
    floor_w = wide[2]
    floor_w.should be > 100.0
    wide.should eq({200.0, 150.0, floor_w, 300.0})
    re_drag_wide(-1, 0, 900.0, 0.0).should eq({200.0 + 600.0 - floor_w, 150.0, floor_w, 300.0})
    re_drag_wide(0, 1, 0.0, -900.0).should eq({200.0, 150.0, 600.0, 100.0})
    re_drag_wide(0, -1, 0.0, 900.0).should eq({200.0, 350.0, 600.0, 100.0})
    re_drag_wide(1, 1, -900.0, -900.0).should eq({200.0, 150.0, floor_w, 100.0})
    re_drag_wide(-1, -1, 900.0, 900.0).should eq({200.0 + 600.0 - floor_w, 350.0, floor_w, 100.0})
  end

  # A corner with one axis at its floor goes on along the other: 400 inward on x, 30 outward on y
  {
    {"TopLeft", -1, -1, {400.0, 120.0, 100.0, 230.0}},
    {"TopRight", 1, -1, {200.0, 120.0, 100.0, 230.0}},
    {"BottomLeft", -1, 1, {400.0, 150.0, 100.0, 230.0}},
    {"BottomRight", 1, 1, {200.0, 150.0, 100.0, 230.0}},
  }.each do |(edge, sx, sy, expected)|
    it "lets the #{edge} corner floored on x go on along y: #{expected}" do
      re_drag(sx, sy, -400.0 * sx, 30.0 * sy).should eq(expected)
    end
  end

  # The cursor a hover shows on each handle - the handle a press there takes
  {
    {"Left", -1, 0, CrymbleUI::CursorType::SizeHorizontal},
    {"Right", 1, 0, CrymbleUI::CursorType::SizeHorizontal},
    {"Top", 0, -1, CrymbleUI::CursorType::SizeVertical},
    {"Bottom", 0, 1, CrymbleUI::CursorType::SizeVertical},
    {"TopLeft", -1, -1, CrymbleUI::CursorType::SizeNWSE},
    {"BottomRight", 1, 1, CrymbleUI::CursorType::SizeNWSE},
    {"TopRight", 1, -1, CrymbleUI::CursorType::SizeNESW},
    {"BottomLeft", -1, 1, CrymbleUI::CursorType::SizeNESW},
  }.each do |(edge, sx, sy, cursor)|
    it "shows #{cursor} over the #{edge} handle" do
      renderer, app, _ = re_panel
      at = re_handle(sx, sy)
      renderer.mouse_move(at.x, at.y)
      renderer.current_cursor.should eq(cursor)
    end
  end

  it "shows no resize cursor on the frame of a panel that does not resize, nor of a maximized one" do
    renderer, app, _ = re_panel(resizable: false)
    RE_HANDLES.each { |(_, sx, sy)| app.get_cursor_for_point(re_handle(sx, sy)).should eq(CrymbleUI::CursorType::Arrow) }
    renderer, app, panel = re_panel
    panel.toggle_maximize
    renderer.settle_rendering(app)
    edge = CrymbleUI::Vec2.new(panel.x + panel.width - 2.0, panel.y + panel.height / 2.0)
    app.get_cursor_for_point(edge).should eq(CrymbleUI::CursorType::Arrow)
  end

  # The handle is the 8 units inside each side: [x, x + 8) on the left, [x + w - 8, x + w) on the right, the same
  # on y
  it "takes the 8 units inside each side, and no more" do
    _, app, _ = re_panel
    cursor = ->(x : Float64, y : Float64) { app.get_cursor_for_point(CrymbleUI::Vec2.new(x, y)) }
    mid_y = RE_Y + RE_H / 2.0
    mid_x = RE_X + RE_W / 2.0
    cursor.call(RE_X + 7.0, mid_y).should eq(CrymbleUI::CursorType::SizeHorizontal)
    cursor.call(RE_X + 8.0, mid_y).should eq(CrymbleUI::CursorType::Arrow)
    cursor.call(RE_X + RE_W - 8.0, mid_y).should eq(CrymbleUI::CursorType::SizeHorizontal)
    cursor.call(RE_X + RE_W - 9.0, mid_y).should eq(CrymbleUI::CursorType::Arrow)
    cursor.call(mid_x, RE_Y + 7.0).should eq(CrymbleUI::CursorType::SizeVertical)
    cursor.call(mid_x, RE_Y + 8.0).should eq(CrymbleUI::CursorType::Arrow)
    cursor.call(mid_x, RE_Y + RE_H - 8.0).should eq(CrymbleUI::CursorType::SizeVertical)
    cursor.call(mid_x, RE_Y + RE_H - 9.0).should eq(CrymbleUI::CursorType::Arrow)
  end

  # A handle without an axis leaves that axis as it is NOW: a second resize, from the bottom, keeps the x and the
  # width the first one (from the right) gave
  it "keeps the axis a handle does not have at what an earlier resize left" do
    renderer, app, panel = re_panel
    from = re_handle(1, 0)
    renderer.mouse_down(from.x, from.y)
    renderer.mouse_move(from.x - 40.0, from.y)
    renderer.render_frame(app)
    renderer.mouse_up(from.x - 40.0, from.y)
    renderer.render_frame(app)
    {panel.x, panel.width}.should eq({RE_X, RE_W - 40.0})
    bottom = CrymbleUI::Vec2.new(panel.x + panel.width / 2.0, panel.y + panel.height - 2.0)
    renderer.mouse_down(bottom.x, bottom.y)
    renderer.mouse_move(bottom.x + 25.0, bottom.y - 30.0)
    renderer.render_frame(app)
    renderer.mouse_up(bottom.x + 25.0, bottom.y - 30.0)
    renderer.render_frame(app)
    {panel.x, panel.y, panel.width, panel.height}.should eq({RE_X, RE_Y, RE_W - 40.0, RE_H - 30.0})
  end

  # A panel narrower (lower) than two handles: the zones overlap, and the near side takes the press
  it "gives an overlap of the two handles of an axis to the near side: left over right, top over bottom" do
    panel = CrymbleUI::WindowPanel.new("tiny", 0.0, 0.0, 12.0, 12.0)
    panel.get_resize_edge(CrymbleUI::Vec2.new(6.0, 6.0)).should eq(CrymbleUI::ResizeEdge::TopLeft)
    panel.get_resize_edge(CrymbleUI::Vec2.new(9.0, 9.0)).should eq(CrymbleUI::ResizeEdge::BottomRight)
  end
end
