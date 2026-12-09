require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/window_panel"
require "../../src/widgets/popup"
require "../../src/widgets/text_input"
require "../../src/widgets/menubar"
require "../../src/widgets/menu"

# The cursor a hover shows is what the widget a press there reaches prefers (App#get_cursor_for_point): the frontmost
# widget under the point (hit_test) - a popup before the bars, the bars before the panels, the panels by z. A
# panel's resize handles lie over its children (the press resizes the panel), a popup lies over what is below it
# (the press reaches the popup) - and what lies inside a popup is not below it.

private def cu_app(& : CrymbleUI::Window ->) : {CrymbleUI::Testing::TestRenderer, TestApp}
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
  app = TestApp.new
  window = CrymbleUI::Window.new("T", 800, 600)
  yield window
  app.root_widget = window
  renderer.settle_rendering(app)
  {renderer, app}
end

private def cu_cursor(renderer, x : Float64, y : Float64) : CrymbleUI::CursorType
  renderer.mouse_move(x, y)
  renderer.current_cursor
end

describe "The cursor under the point" do
  it "shows a panel's resize cursor where its handle lies over its own menubar, and the menubar's arrow inside" do
    menubar = CrymbleUI::MenuBar.new(id: "mb")
    renderer, app = cu_app do |window|
      panel = CrymbleUI::WindowPanel.new("P", 100.0, 100.0, 300.0, 200.0, closeable: false, id: "p")
      menubar.add_child(CrymbleUI::Menu.new("File"))
      panel.add_child(menubar)
      window.add_child(panel)
    end
    bar = menubar.absolute_bounds
    y = bar.y + bar.height / 2.0
    bar.x.should be <= 101.0 # instrument: the bar spans the panel edge to edge, under both side handles
    cu_cursor(renderer, 102.0, y).should eq(CrymbleUI::CursorType::SizeHorizontal)
    cu_cursor(renderer, 398.0, y).should eq(CrymbleUI::CursorType::SizeHorizontal)
    cu_cursor(renderer, 150.0, y).should eq(CrymbleUI::CursorType::Arrow)
  end

  it "shows the front panel's handle over the panel behind, and the front panel's body over the back's handle" do
    renderer, app = cu_app do |window|
      window.add_child(CrymbleUI::WindowPanel.new("Back", 100.0, 100.0, 300.0, 200.0, z_index: 1, closeable: false))
      window.add_child(CrymbleUI::WindowPanel.new("Front", 200.0, 150.0, 300.0, 200.0, z_index: 2, closeable: false))
    end
    cu_cursor(renderer, 202.0, 250.0).should eq(CrymbleUI::CursorType::SizeHorizontal) # front's left, inside back
    cu_cursor(renderer, 398.0, 250.0).should eq(CrymbleUI::CursorType::Arrow) # back's right, under front's body
  end

  it "shows a text field's I-beam, also a disabled one's, and the arrow over a label and the bare window" do
    field = CrymbleUI::TextInput.new("abc", id: "f", width: 200.0)
    label = CrymbleUI::Text.new("label")
    renderer, app = cu_app do |window|
      window.add_child(label) # two children: stacked, each at its own size
      window.add_child(field)
    end
    on_label = label.absolute_bounds.center
    cu_cursor(renderer, on_label.x, on_label.y).should eq(CrymbleUI::CursorType::Arrow)
    at = field.absolute_bounds.center
    cu_cursor(renderer, at.x, at.y).should eq(CrymbleUI::CursorType::Text)
    field.enabled = false
    renderer.render_frame(app)
    cu_cursor(renderer, at.x, at.y).should eq(CrymbleUI::CursorType::Text)
    cu_cursor(renderer, 700.0, 500.0).should eq(CrymbleUI::CursorType::Arrow)
  end

  # RED on main (f2ba97a0): the chooser answered Arrow anywhere inside a popup - its own fields too (a combo's
  # filter field showed the arrow while it took the typing)
  it "shows a text field's I-beam inside a popup, which still hides the panel handle below it" do
    field = CrymbleUI::TextInput.new("abc", id: "pf", width: 80.0)
    popup = CrymbleUI::Popup.new(width: 100.0, height: 60.0)
    popup.add_child(field)
    renderer, app = cu_app do |window|
      window.add_child(CrymbleUI::WindowPanel.new("P", 100.0, 100.0, 200.0, 150.0, closeable: false))
    end
    app.root.as(CrymbleUI::Window).add_overlay(popup)
    popup.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(100.0, 60.0)), CrymbleUI::Vec2.new(296.0, 120.0))
    renderer.render_frame(app)
    cu_cursor(renderer, 298.0, 175.0).should eq(CrymbleUI::CursorType::Arrow) # the panel's right handle, under it
    at = field.absolute_bounds.center
    popup.absolute_bounds.contains_point(at).should be_true # instrument
    cu_cursor(renderer, at.x, at.y).should eq(CrymbleUI::CursorType::Text)
  end
end
