require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/gui_test_helpers"

include CrymbleUI::Testing::GUITestHelpers

# A WIDGET IS IN ONE PARENT'S LIST - THE LAST ADD'S. add_child of a widget another parent lists takes it from that
# list: the old parent no longer lays it out, paints it or hit-tests it, and nothing is retired (it is still in a
# tree). Every example is user-visible: the oracle is a FRESH render of the scene as it should end (never a colour),
# and a click at the widget's old spot reaches nothing of it.

# A fixed-size widget painting one colour, counting its clicks
private class OlMark < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder
  getter clicks = 0

  def initialize(@color : CrymbleUI::Color, id : String? = nil, @w : Float64 = 60.0, @h : Float64 = 40.0)
    super(id: id)
  end

  def perform_measure(c : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(c : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, @h))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, @w, @h), @color) }
  end

  def on_click
    @clicks += 1
  end
end

OL_RED   = CrymbleUI::Color.new(200, 40, 40, 255)
OL_GREEN = CrymbleUI::Color.new(40, 160, 60, 255)
OL_BLUE  = CrymbleUI::Color.new(40, 60, 200, 255)

private def ol_app(window : CrymbleUI::Window, w = 420, h = 170)
  app = TestApp.new
  app.root_widget = window
  r = CrymbleUI::Testing::TestRenderer.new(w, h)
  r.settle_rendering(app)
  {app, r}
end

private def ol_pixels(r, w = 420, h = 170) : Array(Array(CrymbleUI::Color?))
  (0...h).map { |y| (0...w).map { |x| r.backend.get_pixel(x, y) }.to_a }.to_a
end

private def ol_region(r, rect : CrymbleUI::Rect) : Array(Array(CrymbleUI::Color?))
  (rect.y.to_i...(rect.y + rect.height).to_i).map { |y| (rect.x.to_i...(rect.x + rect.width).to_i).map { |x| r.backend.get_pixel(x, y) }.to_a }.to_a
end

private def ol_click(app, at : CrymbleUI::Vec2) : Nil
  app.handle_mouse_move(at)
  app.handle_mouse_down(at)
  app.handle_mouse_up(at)
end

# Two LayerBoxes side by side (a's and b's own layers); `in_a` / `in_b` go into them
private def ol_boxes(in_a : Array(CrymbleUI::Widget), in_b : Array(CrymbleUI::Widget))
  window = CrymbleUI::Window.new("OL", 420, 170)
  a = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 190.0, height: 140.0, z_index: 10, id: "ol_a")
  b = CrymbleUI::LayerBox.new(x: 220.0, y: 10.0, width: 190.0, height: 140.0, z_index: 10, id: "ol_b")
  in_a.each { |c| a.add_child(c) }
  in_b.each { |c| b.add_child(c) }
  window.add_child(a)
  window.add_child(b)
  {window, a, b}
end

# Two stacks in one row of the window's own layer
private def ol_stacks(in_a : Array(CrymbleUI::Widget), in_b : Array(CrymbleUI::Widget))
  window = CrymbleUI::Window.new("OL", 420, 170)
  row = CrymbleUI::HStack.new(spacing: 30.0)
  a = CrymbleUI::VStack.new(spacing: 4.0, id: "ol_sa")
  b = CrymbleUI::VStack.new(spacing: 4.0, id: "ol_sb")
  in_a.each { |c| a.add_child(c) }
  in_b.each { |c| b.add_child(c) }
  row.add_child(a)
  row.add_child(b)
  window.add_child(row)
  {window, a, b}
end

describe "add_child of a widget another parent lists" do
  # RED on HEAD: a still lists w - w is painted in both layers (a's spot keeps it), a click there reaches it
  it "takes it from the old parent: the old spot shows what a fresh scene shows, a click there misses it (two LayerBoxes)" do
    w = OlMark.new(OL_RED, id: "ol_w")
    window, a, b = ol_boxes([w.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    old_spot = w.absolute_bounds.center
    b.add_child(w)
    r.settle_rendering(app)
    fresh_window, _, _ = ol_boxes([] of CrymbleUI::Widget, [OlMark.new(OL_RED).as(CrymbleUI::Widget)])
    _, fresh = ol_app(fresh_window)
    ol_pixels(r).should eq(ol_pixels(fresh))
    ol_click(app, old_spot)
    w.clicks.should eq(0)
    a.children.should be_empty # instrument
  end

  # RED on HEAD: both stacks lay w out and paint it (one layer's record lists it twice)
  it "takes it from the old parent within one layer: the pixels a fresh scene shows, one clear-free repaint" do
    w = OlMark.new(OL_RED, id: "ol_sw")
    window, a, b = ol_stacks([OlMark.new(OL_GREEN).as(CrymbleUI::Widget), w], [OlMark.new(OL_BLUE).as(CrymbleUI::Widget)])
    app, r = ol_app(window)
    old_spot = w.absolute_bounds.center
    r.reset_counters
    b.add_child(w)
    r.settle_rendering(app)
    fresh_window, _, _ = ol_stacks([OlMark.new(OL_GREEN).as(CrymbleUI::Widget)], [OlMark.new(OL_BLUE).as(CrymbleUI::Widget), OlMark.new(OL_RED)])
    _, fresh = ol_app(fresh_window)
    ol_pixels(r).should eq(ol_pixels(fresh))
    r.layer_backend_clear_count.should eq(0) # damage repaint: the vacated and the new span, no whole-layer clear
    ol_click(app, old_spot)
    w.clicks.should eq(0)
  end

  # RED on HEAD: app1's a still lists w - app1 composites it at its old spot, a click through app1 reaches it
  it "takes it from another App's tree: app1 shows its fresh scene, a click through app1 misses it" do
    w = OlMark.new(OL_RED, id: "ol_aw")
    window1, a, _ = ol_stacks([OlMark.new(OL_GREEN).as(CrymbleUI::Widget), w], [] of CrymbleUI::Widget)
    app1, r1 = ol_app(window1)
    window2, _, b2 = ol_stacks([] of CrymbleUI::Widget, [OlMark.new(OL_BLUE).as(CrymbleUI::Widget)])
    app2, r2 = ol_app(window2)
    old_spot = w.absolute_bounds.center
    b2.add_child(w)
    r2.settle_rendering(app2)
    r1.settle_rendering(app1)
    fresh_window, _, _ = ol_stacks([OlMark.new(OL_GREEN).as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    _, fresh = ol_app(fresh_window)
    ol_pixels(r1).should eq(ol_pixels(fresh))
    ol_click(app1, old_spot)
    w.clicks.should eq(0)
  end
end

# A kept (memoized) widget across builds: the last place a build puts it is its place
private class OlKeptApp < CrymbleUI::App
  getter kept = OlMark.new(OL_RED, id: "ol_kept")
  getter keeper = CrymbleUI::VStack.new(spacing: 4.0, id: "ol_keeper") # kept too, holding `kept` from the start
  property mode = :keeper                                              # :keeper, :moved, :twice

  def initialize
    super
    @keeper.add_child(OlMark.new(OL_GREEN))
    @keeper.add_child(@kept)
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("K", 420, 170)
    row = CrymbleUI::HStack.new(spacing: 30.0)
    other = CrymbleUI::VStack.new(spacing: 4.0)
    other.add_child(OlMark.new(OL_BLUE))
    third = CrymbleUI::VStack.new(spacing: 4.0)
    case mode
    when :moved then other.add_child(@kept)
    when :twice
      third.add_child(@kept)
      other.add_child(@kept) # placed twice in one build: the last place wins
    end
    row.add_child(@keeper)
    row.add_child(other)
    row.add_child(third)
    window.add_child(row)
    window
  end
end

# The scene OlKeptApp should end in, built fresh: keeper [green], other [blue, red], third []
private def ol_kept_oracle
  window = CrymbleUI::Window.new("K", 420, 170)
  row = CrymbleUI::HStack.new(spacing: 30.0)
  keeper = CrymbleUI::VStack.new(spacing: 4.0)
  keeper.add_child(OlMark.new(OL_GREEN))
  other = CrymbleUI::VStack.new(spacing: 4.0)
  other.add_child(OlMark.new(OL_BLUE))
  other.add_child(OlMark.new(OL_RED))
  row.add_child(keeper)
  row.add_child(other)
  row.add_child(CrymbleUI::VStack.new(spacing: 4.0))
  window.add_child(row)
  _, fresh = ol_app(window)
  fresh
end

describe "a kept widget a build places elsewhere" do
  {% for mode in [:moved, :twice] %}
    # RED on HEAD: the kept parent still lists it{{ mode == :twice ? ", and so does the first place of the two - laid out twice in one stack, the frame raises the sibling-overlap invariant (the widget over itself)".id : " - painted twice".id }}
    it "is painted once, at the last place the build put it ({{ mode.id }})" do
      app = OlKeptApp.new
      app.build_tree
      r = CrymbleUI::Testing::TestRenderer.new(420, 170)
      r.settle_rendering(app)
      old_spot = app.kept.absolute_bounds.center
      app.mode = {{ mode }}
      app.rebuild
      r.settle_rendering(app)
      ol_pixels(r).should eq(ol_pixels(ol_kept_oracle))
      ol_click(app, old_spot)
      app.kept.clicks.should eq(0)
    end
  {% end %}
end

describe "add_child of a child the parent already lists" do
  {% for dir in [:HStack, :VStack] %}
    # RED on HEAD: listed twice - laid out twice (a gap, or a second copy), a duplicate-id warning for itself
    it "moves it to the last slot: the pixels of a fresh [others..., w], one Tab stop, no duplicate-id warning ({{ dir.id }})" do
      x = CrymbleUI::TextInput.new(value: "x", width: 60.0, id: "ol_rx_{{ dir.id }}")
      w = CrymbleUI::TextInput.new(value: "w", width: 60.0, id: "ol_readd_w_{{ dir.id }}")
      y = CrymbleUI::TextInput.new(value: "y", width: 60.0, id: "ol_ry_{{ dir.id }}")
      stack = CrymbleUI::{{ dir.id }}.new(spacing: 6.0, id: "ol_readd_{{ dir.id }}")
      [x, w, y].each { |c| stack.add_child(c) }
      window = CrymbleUI::Window.new("R", 420, 170)
      window.add_child(stack)
      app, r = ol_app(window)
      warnings = CrymbleUI::Widget::Counters.duplicate_id_warnings
      stack.add_child(w)
      r.settle_rendering(app)
      CrymbleUI::Widget::Counters.duplicate_id_warnings.should eq(warnings)
      fresh_stack = CrymbleUI::{{ dir.id }}.new(spacing: 6.0)
      %w(x y w).each { |v| fresh_stack.add_child(CrymbleUI::TextInput.new(value: v, width: 60.0)) }
      fresh_window = CrymbleUI::Window.new("R", 420, 170)
      fresh_window.add_child(fresh_stack)
      _, fresh = ol_app(fresh_window)
      ol_pixels(r).should eq(ol_pixels(fresh))
      fm = CrymbleUI::Widget.focus_manager
      fm.focus(x)
      visited = [] of CrymbleUI::Widget
      6.times { fm.cycle_focus(true, window); fm.focused_widget.try { |f| visited << f } }
      visited.count(&.same?(w)).should eq(2) # six Tab presses over three stops: each visited twice, w no more
    end
  {% end %}
end

describe "the attach paths besides add_child" do
  # RED on HEAD: a still lists w - painted at its old spot as well as an overlay
  it "add_overlay of a former child takes it from its parent: the scene a fresh overlay shows" do
    w = OlMark.new(OL_RED, id: "ol_ow")
    window, _, _ = ol_boxes([w.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    old_spot = w.absolute_bounds.center
    window.add_overlay(w)
    window.mark_needs_layout
    r.settle_rendering(app)
    fresh_window, _, _ = ol_boxes([] of CrymbleUI::Widget, [] of CrymbleUI::Widget)
    fresh_window.add_overlay(OlMark.new(OL_RED))
    fresh_window.mark_needs_layout
    _, fresh = ol_app(fresh_window)
    ol_pixels(r).should eq(ol_pixels(fresh))
    w.clicks.should eq(0) # (the overlay's own spot is not the old one: no click asked there)
    ol_click(app, old_spot) if old_spot != w.absolute_bounds.center
    w.clicks.should eq(0)
  end

  # RED on HEAD: a still lists w - painted at its old spot and as the scroll view's content
  it "set_content of a widget another parent lists takes it from that parent" do
    w = OlMark.new(OL_RED, id: "ol_cw")
    sv = CrymbleUI::ScrollView.new(max_height: 120.0, id: "ol_sv")
    window, _, _ = ol_boxes([w.as(CrymbleUI::Widget)], [sv.as(CrymbleUI::Widget)])
    app, r = ol_app(window)
    old_spot = w.absolute_bounds.center
    sv.set_content(w)
    r.settle_rendering(app)
    fresh_sv = CrymbleUI::ScrollView.new(max_height: 120.0)
    fresh_sv.set_content(OlMark.new(OL_RED))
    fresh_window, _, _ = ol_boxes([] of CrymbleUI::Widget, [fresh_sv.as(CrymbleUI::Widget)])
    _, fresh = ol_app(fresh_window)
    ol_pixels(r).should eq(ol_pixels(fresh))
    ol_click(app, old_spot)
    w.clicks.should eq(0)
  end

  # RED on HEAD: the old content stays listed - painted under the new one, its layers registered
  it "set_content replacing the content: the old content's pixels are gone, its layers retired" do
    old_content = CrymbleUI::ScrollView.new(max_height: 60.0, id: "ol_old_content")
    old_content.set_content(OlMark.new(OL_GREEN, w: 150.0, h: 200.0))
    sv = CrymbleUI::ScrollView.new(max_height: 120.0, id: "ol_sv2")
    sv.set_content(old_content)
    window, _, _ = ol_boxes([sv.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    layers = [] of CrymbleUI::Layer
    old_content.each_layer_in_subtree { |l| layers << l }
    layers.should_not be_empty # instrument
    sv.set_content(OlMark.new(OL_RED))
    r.settle_rendering(app)
    fresh_sv = CrymbleUI::ScrollView.new(max_height: 120.0)
    fresh_sv.set_content(OlMark.new(OL_RED))
    fresh_window, _, _ = ol_boxes([fresh_sv.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    _, fresh = ol_app(fresh_window)
    ol_pixels(r).should eq(ol_pixels(fresh))
    layers.each { |l| {l.id, l.registered?}.should eq({l.id, false}) }
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end

  # RED on HEAD: remove_overlay disposes w although b took it - w's children are cut, it paints empty, its button
  # cannot be clicked
  it "remove_overlay of an overlay another parent took leaves it alive where it is" do
    hits = 0
    w = CrymbleUI::VStack.new(id: "ol_overlay_w")
    button = CrymbleUI::Button.new("Go", id: "ol_overlay_button") { hits += 1 }
    w.add_child(button)
    window, _, b = ol_boxes([] of CrymbleUI::Widget, [] of CrymbleUI::Widget)
    window.add_overlay(w)
    window.mark_needs_layout
    app, r = ol_app(window)
    b.add_child(w)
    window.remove_overlay(w)
    r.settle_rendering(app)
    w.dead?.should be_false
    w.children.size.should eq(1)
    fresh_w = CrymbleUI::VStack.new
    fresh_w.add_child(CrymbleUI::Button.new("Go") { })
    fresh_window, _, _ = ol_boxes([] of CrymbleUI::Widget, [fresh_w.as(CrymbleUI::Widget)])
    _, fresh = ol_app(fresh_window)
    ol_pixels(r).should eq(ol_pixels(fresh))
    click_on(app, button)
    hits.should eq(1)
  end

  # A control on HEAD (a disposed widget raises). CODE-phase mutation: the dead check moved after the detach - the
  # old parent loses the child before the raise
  it "refuses a dead widget and changes nothing" do
    holder = CrymbleUI::VStack.new
    dead = CrymbleUI::VStack.new(id: "ol_dead")
    dead.add_child(OlMark.new(OL_RED))
    dead.dispose_subtree
    other = CrymbleUI::VStack.new
    expect_raises(ArgumentError, /ol_dead.*dead/) { other.add_child(dead) }
    other.children.should be_empty
    holder.children.should be_empty
  end
end

describe "what the user holds on a moved widget" do
  # RED on HEAD: a still lists the input - Tab meets it twice (in a and in b). (Its pixels at the old spot are a
  # control on HEAD: typing repaints it on b's layer and a's pass drops it.)
  it "keeps the keyboard on a focused TextInput moved within the App: typed text lands in it, nothing left at the old spot, one Tab stop" do
    input = CrymbleUI::TextInput.new(value: "", width: 120.0, id: "ol_input")
    other = CrymbleUI::TextInput.new(value: "o", width: 120.0, id: "ol_other_input")
    window, a, b = ol_boxes([other.as(CrymbleUI::Widget), input], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(input)
    fm.handle_text_input('a')
    b.add_child(input)
    fm.handle_text_input('b')
    r.settle_rendering(app)
    input.value.should eq("ab")
    fresh_window, fresh_a, _ = ol_boxes([CrymbleUI::TextInput.new(value: "o", width: 120.0).as(CrymbleUI::Widget)],
      [CrymbleUI::TextInput.new(value: "ab", width: 120.0).as(CrymbleUI::Widget)])
    _, fresh = ol_app(fresh_window)
    fm.focus(other)
    r.settle_rendering(app)
    fm.focus(input)
    r.settle_rendering(app)
    fm.clear_focus
    r.settle_rendering(app)
    ol_region(r, a.absolute_bounds).should eq(ol_region(fresh, fresh_a.absolute_bounds)) # the old spot: a's region
    fm.focus(other)
    visited = [] of CrymbleUI::Widget
    4.times { fm.cycle_focus(true, window); fm.focused_widget.try { |f| visited << f } }
    visited.count(&.same?(input)).should eq(2) # two stops, four presses: the input twice, no more
  end

  # RED on HEAD: a still lists the button - its hover ink stays at the old spot
  it "leaves no hover ink at the old spot" do
    button = CrymbleUI::Button.new("Hover", id: "ol_hover") { }
    window, a, b = ol_boxes([button.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    app.handle_mouse_move(button.absolute_bounds.center)
    r.settle_rendering(app)
    b.add_child(button)
    r.settle_rendering(app)
    fresh_window, fresh_a, _ = ol_boxes([] of CrymbleUI::Widget, [CrymbleUI::Button.new("Hover") { }.as(CrymbleUI::Widget)])
    _, fresh = ol_app(fresh_window)
    ol_region(r, a.absolute_bounds).should eq(ol_region(fresh, fresh_a.absolute_bounds))
  end

  # A control on HEAD (the hit test at the old spot finds no w - rev 1's probe). CODE-phase mutation: trigger_click
  # without the hit compare
  it "fires no click when the press was on it and the release lands where it no longer is" do
    w = OlMark.new(OL_RED, id: "ol_pw")
    window, _, b = ol_boxes([w.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    at = w.absolute_bounds.center
    app.handle_mouse_move(at)
    app.handle_mouse_down(at)
    b.add_child(w)
    r.settle_rendering(app)
    app.handle_mouse_up(at)
    w.clicks.should eq(0)
  end

  # A control pinning today's behaviour (see the cross-App focus task): the one FocusManager keeps the moved widget;
  # app1's rebuild drops it. Mutation: reconcile_focus not run after app1's rebuild - keys still reach it
  it "keeps keys on a focused widget moved into another App's tree until the first App rebuilds" do
    input = CrymbleUI::TextInput.new(value: "", width: 120.0, id: "ol_xinput")
    window1, _, _ = ol_boxes([input.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app1, r1 = ol_app(window1)
    window2, _, b2 = ol_boxes([] of CrymbleUI::Widget, [] of CrymbleUI::Widget)
    app2, r2 = ol_app(window2)
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(input)
    b2.add_child(input)
    r2.settle_rendering(app2)
    fm.handle_text_input('z')
    input.value.should eq("z")
    app1.rebuild
    fm.handle_text_input('q')
    input.value.should eq("z")
  end
end

# A Draggable that logs its start / end; a target that logs drops
private class OlSource < OlMark
  include CrymbleUI::Draggable
  getter log = [] of String

  def get_drag_data : CrymbleUI::DragData?
    CrymbleUI::TextDragData.new("ol")
  end

  def on_drag_start(data : CrymbleUI::DragData)
    @log << "start"
  end

  def on_drag_end(data : CrymbleUI::DragData, dropped : Bool)
    @log << "end:#{dropped}"
  end
end

private class OlTarget < OlMark
  include CrymbleUI::DropTarget
  getter drops = 0

  def accepts_drop?(data : CrymbleUI::DragData) : Bool
    true
  end

  def on_drop(data : CrymbleUI::DragData, position : CrymbleUI::Vec2)
    @drops += 1
  end
end

describe "a drag whose source is moved mid-drag" do
  # A control on HEAD (the drag holds its source by reference and resolves the target at the pointer). CODE-phase
  # mutation: the drop resolved against the source's old parent
  it "goes on: the drop reaches the target under the pointer, the source ends once" do
    source = OlSource.new(OL_RED, id: "ol_src")
    target = OlTarget.new(OL_BLUE, id: "ol_tgt")
    window, _, b = ol_boxes([source.as(CrymbleUI::Widget)], [target.as(CrymbleUI::Widget)])
    app, r = ol_app(window)
    from = source.absolute_bounds.center
    app.handle_mouse_down(from)
    app.handle_mouse_move(CrymbleUI::Vec2.new(from.x + 30.0, from.y + 30.0))
    r.render_frame(app)
    app.drag_manager.dragging?.should be_true # instrument
    holder = CrymbleUI::VStack.new
    window.add_child(holder)
    holder.add_child(source)
    r.settle_rendering(app)
    to = target.absolute_bounds.center
    app.handle_mouse_move(to)
    app.handle_mouse_up(to)
    r.settle_rendering(app)
    target.drops.should eq(1)
    source.log.should eq(["start", "end:true"])
  end
end

describe "a Menu reopened" do
  # A control: HEAD's numbers as bounds (3 opens: 36 layout marks, layout_count 1). CODE-phase
  # mutation: the previous parent marked on every adopt (the Menu marked once per item per open: 45)
  it "costs no more layout marks than before" do
    menu = CrymbleUI::Menu.new("File", id: "ol_menu")
    3.times { |i| menu.add_child(CrymbleUI::MenuItem.new("Item #{i}")) }
    bar = CrymbleUI::MenuBar.new
    bar.add_child(menu)
    window = CrymbleUI::Window.new("M", 400, 300)
    window.add_child(bar)
    app, r = ol_app(window, 400, 300)
    marks = 0_u64
    layouts = 0
    3.times do
      CrymbleUI::Widget::Counters.layout_marks = 0_u64
      r.reset_counters
      click_on(app, menu)
      r.settle_rendering(app)
      marks += CrymbleUI::Widget::Counters.layout_marks
      layouts += r.layout_count
      menu.close
      r.settle_rendering(app)
    end
    marks.should be <= 36 # HEAD: 36
    layouts.should be <= 1 # HEAD: 1
  end
end

# A DSL BUILDER METHOD INSIDE A GRID'S BLOCK: the widget it builds (text_input) is added to the block's stage and the
# grid takes it as a cell. Before one list the grid's own content context lacked text_input and the outer
# builder added it to the container around the grid: listed in both, the frame raised the sibling-overlap invariant;
# with one list it is the grid's cell only (the pixels of the same grid built with the widget made directly).
private class OlGridApp < CrymbleUI::App
  property via_fallback = true

  def build : CrymbleUI::Widget
    window("G", 420, 170) do
      vstack(id: "ol_grid_holder") do
        recursive_grid(id: "ol_grid", spacing: 2.0) do
          cell = via_fallback ? text_input(value: "cell", width: 120.0, id: "ol_grid_cell") : CrymbleUI::TextInput.new(value: "cell", width: 120.0, id: "ol_grid_cell")
          [[text("a"), cell.as(CrymbleUI::Widget)]]
        end
      end
    end
  end
end

describe "a DSL builder method falling back out of a grid's content" do
  it "puts the widget in the grid only: the pixels of the grid built directly" do
    app = OlGridApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(420, 170)
    r.settle_rendering(app)
    oracle = OlGridApp.new
    oracle.via_fallback = false
    oracle.build_tree
    fresh = CrymbleUI::Testing::TestRenderer.new(420, 170)
    fresh.settle_rendering(oracle)
    ol_pixels(r).should eq(ol_pixels(fresh))
  end
end

describe "containers that keep side state, a child moved out (smoke)" do
  # Their full behaviour is a later task; here only: no raise, each remaining handle still answers. Controls (under
  # -Dcache_validation RED on HEAD: the old parent's cached layer still shows the moved child)
  it "a SplitView: the bar between the remaining panes still drags (the stale bar after them raises nothing)" do
    split = CrymbleUI::SplitView.new(id: "ol_split")
    3.times { |i| split.add_child(OlMark.new(OL_GREEN, id: "ol_pane_#{i}")) }
    other = CrymbleUI::VStack.new
    window = CrymbleUI::Window.new("S", 420, 170)
    row = CrymbleUI::HStack.new
    row.add_child(split)
    row.add_child(other)
    window.add_child(row)
    app, r = ol_app(window)
    other.add_child(split.panes[1])
    r.settle_rendering(app)
    # Every bar is dragged; the stale one (its pane left) only has to raise nothing
    moved = (0...split.bars.size).map do |i|
      at = split.bar_window_rect(i).center
      app.handle_mouse_down(at)
      app.handle_mouse_move(CrymbleUI::Vec2.new(at.x + 5.0, at.y))
      app.handle_mouse_up(CrymbleUI::Vec2.new(at.x + 5.0, at.y))
      r.settle_rendering(app)
      split.bar_window_rect(i).center.x - at.x
    end
    moved.first.should be > 0.0 # it followed the drag to the right
  end

  it "a Tabs: each header still answers a click" do
    tabs = CrymbleUI::Tabs.new(id: "ol_tabs")
    tabs.add_tab("A", CrymbleUI::VStack.new.tap(&.add_child(CrymbleUI::Text.new("page A"))))
    tabs.add_tab("B", CrymbleUI::VStack.new.tap(&.add_child(CrymbleUI::Text.new("page B"))))
    other = CrymbleUI::VStack.new
    window = CrymbleUI::Window.new("T", 420, 170)
    row = CrymbleUI::HStack.new
    row.add_child(tabs)
    row.add_child(other)
    window.add_child(row)
    app, r = ol_app(window)
    other.add_child(tabs.pages.first)
    r.settle_rendering(app)
    headers = tabs.strip.children.compact_map(&.as?(CrymbleUI::TabHeader))
    # Clicked last first: the first is active already, so its click alone would show nothing
    active = headers.reverse.map do |header|
      ol_click(app, header.absolute_bounds.center)
      r.settle_rendering(app)
      headers.map(&.active?)
    end
    active.should eq([[false, true], [true, false]])
  end

  it "a RecursiveGrid: the remaining cells still answer a click" do
    cells = [OlMark.new(OL_GREEN, id: "ol_gc0"), OlMark.new(OL_BLUE, id: "ol_gc1")]
    grid = CrymbleUI::RecursiveGrid.new([cells.map(&.as(CrymbleUI::Widget))])
    other = CrymbleUI::VStack.new
    window = CrymbleUI::Window.new("G", 420, 170)
    row = CrymbleUI::HStack.new(spacing: 20.0)
    row.add_child(grid)
    row.add_child(other)
    window.add_child(row)
    app, r = ol_app(window)
    other.add_child(cells[0])
    r.settle_rendering(app)
    ol_click(app, cells[1].absolute_bounds.center)
    cells[1].clicks.should eq(1)
  end
end

describe "a settled matrix" do
  # A control (HEAD: nothing to lay out). CODE-phase mutation: setup_scroll_view without its own-child guard - its
  # adopt moves the chrome scroll view to the end and marks on every layout
  it "lays nothing out on the next frame" do
    matrix = CrymbleUI::VirtualMatrix.new(rows: 20, cols: 5, id: "ol_matrix")
    window = CrymbleUI::Window.new("V", 420, 170)
    window.add_child(matrix)
    app, r = ol_app(window)
    CrymbleUI::Widget::Counters.layout_marks = 0_u64
    r.reset_counters
    r.render_frame(app)
    CrymbleUI::Widget::Counters.layout_marks.should eq(0)
    r.layout_count.should eq(0)
  end
end

# Writes a link the lists do not agree with - as only app code writing `children` could (the link's setter is
# protected: a widget class may call it on another widget)
class OlRogue < CrymbleUI::VStack
  def plant(child : CrymbleUI::Widget, parent : CrymbleUI::Widget) : Nil
    child.parent = parent # one-list: planted violation
  end
end

{% if flag?(:verify_bounds) || flag?(:cache_validation) %}
  describe "the one-list checks of a checked build" do
    # RED on HEAD (no check): a matrix's active cell taken by another parent - the matrix's next layout raises,
    # naming the cell
    it "raises when a matrix's active cell has another parent" do
      matrix = CrymbleUI::VirtualMatrix.new(rows: 20, cols: 5, id: "ol_vm_check")
      window = CrymbleUI::Window.new("V", 420, 170)
      window.add_child(matrix)
      app, r = ol_app(window)
      cell = matrix.active_cells.values.first
      thief = CrymbleUI::VStack.new
      thief.add_child(cell)
      expect_raises(Exception, /active cell/) do
        matrix.mark_needs_layout
        r.render_frame(app)
      end
    end

    # RED on HEAD (the walk skips it silently): a listed child whose parent link names another widget - a dispose
    # raises, naming both
    it "raises when a subtree walk meets a listed child whose parent is another" do
      holder = CrymbleUI::VStack.new(id: "ol_holder")
      child = OlMark.new(OL_RED, id: "ol_stray_child")
      holder.add_child(child)
      OlRogue.new.plant(child, CrymbleUI::VStack.new(id: "ol_elsewhere"))
      expect_raises(Exception, /ol_stray_child/) { holder.dispose_subtree }
    end
  end
{% end %}

describe "a subtree moved out of every tree" do
  # Its layers stay registered while it is out (no retire), and it comes back whole. RED on HEAD: a still lists it
  # after the round trip, so a lists it twice - the composite order emits its layers twice (CompositeOrderError)
  it "keeps its layers while out and paints as before once attached again" do
    sv = CrymbleUI::ScrollView.new(max_height: 60.0, id: "ol_off_sv")
    sv.set_content(OlMark.new(OL_GREEN, w: 150.0, h: 200.0))
    window, a, _ = ol_boxes([sv.as(CrymbleUI::Widget)], [] of CrymbleUI::Widget)
    app, r = ol_app(window)
    before = ol_pixels(r)
    loose = CrymbleUI::VStack.new
    loose.add_child(sv)
    a.add_child(sv)
    r.settle_rendering(app)
    ol_pixels(r).should eq(before)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

describe "a kept list re-added in order" do
  # Controls on HEAD (no detach: no scan). CODE-phase mutation: plain Array#delete - each move scans its whole old
  # list (about N^2 / 2)
  {% for order in [:in_order, :reversed] %}
    it "looks at most about 2N elements to take N rows off their old list ({{ order.id }})" do
      rows = Array(CrymbleUI::Widget).new(200) { OlMark.new(OL_GREEN, h: 2.0) }
      old = CrymbleUI::VStack.new
      rows.each { |row| old.add_child(row) }
      CrymbleUI::Widget::Counters.detach_scan_steps = 0_u64
      fresh = CrymbleUI::VStack.new
      ({{ order == :reversed ? "rows.reverse".id : "rows".id }}).each { |row| fresh.add_child(row) }
      CrymbleUI::Widget::Counters.detach_scan_steps.should be <= 2 * rows.size + 8
    end
  {% end %}

  # A control: a shuffled re-add lands in the order of the adds (pixels of the same order built fresh)
  it "lands in the order of the adds when shuffled" do
    colors = (0...30).map { |i| CrymbleUI::Color.new(10 + i * 7, 100, 200 - i * 5, 255) }
    rows = colors.map { |c| OlMark.new(c, w: 100.0, h: 4.0).as(CrymbleUI::Widget) }
    old = CrymbleUI::VStack.new(spacing: 0.0)
    rows.each { |row| old.add_child(row) }
    order = (0...30).to_a.shuffle(Random.new(7))
    fresh = CrymbleUI::VStack.new(spacing: 0.0)
    order.each { |i| fresh.add_child(rows[i]) }
    window = CrymbleUI::Window.new("S", 200, 170)
    window.add_child(fresh)
    _, r = ol_app(window, 200, 170)
    oracle_stack = CrymbleUI::VStack.new(spacing: 0.0)
    order.each { |i| oracle_stack.add_child(OlMark.new(colors[i], w: 100.0, h: 4.0)) }
    oracle_window = CrymbleUI::Window.new("S", 200, 170)
    oracle_window.add_child(oracle_stack)
    _, oracle = ol_app(oracle_window, 200, 170)
    ol_pixels(r, 200, 170).should eq(ol_pixels(oracle, 200, 170))
  end
end

# A PRESS ACROSS A REBUILD (CLAUDE.md's pattern): pressed on a Button the build makes afresh, a rebuild between press
# and release, released where it is - the release reaches the new Button (the old one's counterpart) and its click
# fires once. Nothing of the one-list change touches press handling: a control, its mutation the old
# @mouse_down_widget kept (the release then reaches the replaced button, the hit test finds the new one: no click).
private class OlPressApp < CrymbleUI::App
  getter clicks = 0

  def build : CrymbleUI::Widget
    window("P", 420, 170) do
      vstack(id: "ol_press_box") do
        button("Press", id: "ol_press") { @clicks += 1 }
      end
    end
  end
end

describe "a press across a rebuild" do
  it "clicks the button that replaced the pressed one, once" do
    app = OlPressApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(420, 170)
    r.settle_rendering(app)
    pressed = app.find("ol_press").not_nil!
    at = pressed.absolute_bounds.center
    app.handle_mouse_move(at)
    app.handle_mouse_down(at)
    app.request_rebuild
    r.settle_rendering(app)
    app.find("ol_press").should_not be(pressed) # instrument: the build made a new button
    app.handle_mouse_up(at)
    app.clicks.should eq(1)
  end
end

describe "a matrix laid out again" do
  # A control (its chrome scroll view is adopted once). CODE-phase mutation: setup_scroll_view without its own-child
  # guard - every layout adopts it again, moving it after the cells and marking the matrix
  it "keeps its chrome scroll view listed once, before the cells, and settles" do
    matrix = CrymbleUI::VirtualMatrix.new(rows: 20, cols: 5, id: "ol_relayout")
    window = CrymbleUI::Window.new("V", 420, 170)
    window.add_child(matrix)
    app, r = ol_app(window)
    r.resize(500, 200) # a frame that lays the matrix out again
    app.root.not_nil!.mark_needs_layout
    r.settle_rendering(app)
    chrome = matrix.children.select(&.is_a?(CrymbleUI::ScrollView))
    chrome.size.should eq(1)
    cells = matrix.active_cells.values
    cells.should_not be_empty # instrument
    first_cell = matrix.children.index { |c| cells.any?(&.same?(c)) }.not_nil!
    matrix.children.index { |c| c.same?(chrome.first) }.not_nil!.should be < first_cell
    CrymbleUI::Widget::Counters.layout_marks = 0_u64
    r.reset_counters
    r.render_frame(app)
    CrymbleUI::Widget::Counters.layout_marks.should eq(0)
    r.layout_count.should eq(0)
  end
end

describe "a widget disposed while still in its parent's list" do
  # A control: the add is refused before anything changes. CODE-phase mutation: the dead check after the detach - the
  # parent loses the child before the raise
  it "is refused by another parent, both lists untouched" do
    parent = CrymbleUI::VStack.new(id: "ol_dead_parent")
    child = CrymbleUI::VStack.new(id: "ol_dead_child")
    child.add_child(OlMark.new(OL_RED))
    parent.add_child(child)
    child.dispose_subtree # disposed directly - no remove_child: still in parent's list
    other = CrymbleUI::VStack.new(id: "ol_dead_other")
    expect_raises(ArgumentError, /ol_dead_child.*dead/) { other.add_child(child) }
    parent.children.map(&.id).should eq(["ol_dead_child"])
    other.children.should be_empty
  end
end
