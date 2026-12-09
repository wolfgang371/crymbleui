require "../../spec_helper"
require "../../support/matrix_damage_support"
require "../../../src/widgets/text_input"
require "../../../src/widgets/checkbox"
require "../../../src/widgets/combo_box"
require "../../../src/widgets/button"
require "../../../src/layout/vstack"
require "../../../src/layout/flow"
require "../../../src/widgets/expanded"

# GUARDS for a VirtualMatrix's content layer on damage (arc 2b) - every example here is GREEN on main and must stay
# green once a wheel step that creates no cell and moves no ink runs NO pass, and the matrix flushes before its gate:
# what such a skip must not lose (a hover, a caret, a write in the scrolling frame, the cursor overlay), every input
# that recenters the buffer, the deferred thumb path, a WindowPanel's resize relayout, and the idle matrix's adapter
# timing. Pixels are the WHOLE window (bands + content + overlays + scrollbars) against a fresh render of the same
# scroll and model (Vmd.fresh_diff), or - where a fresh build cannot hold the state (a hover, an open editor, a drag
# in progress) - against the same tree with every matrix layer cleared and rendered whole (Vmd.rerender_diff). Each
# example has an instrument that its case happened. No theme swap here, so the cursor crosshair is never excluded.

class CrymbleUI::ScrollView # spec-side: the thumb's geometry, for a press on it (private in src)
  def vmdg_vertical_thumb_center_y : Float64
    (bar = scrollbar(true)).thumb_start { scroll_offset } + bar.thumb_length / 2.0
  end

  def vmdg_vertical_thumb_bottom : Float64
    (bar = scrollbar(true)).thumb_start { scroll_offset } + bar.thumb_length
  end
end

VMDG_HOT = CrymbleUI::Color.new(60, 180, 90, 255)
VMDG_RED = CrymbleUI::Color.new(220, 30, 30, 255)

# A solid cell that lights while hovered (no moving ink)
class VmdgHoverCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder
  reactive_property hot : Bool = false

  def initialize(@color : CrymbleUI::Color)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    c = hot ? VMDG_HOT : @color
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), c) }
  end

  def on_mouse_enter
    super
    self.hot = true
  end

  def on_mouse_exit
    super
    self.hot = false
  end
end

# The content cell shown at window point `p`
private def vmdg_cell_at(fx : Vmd::Fixture, p : CrymbleUI::Vec2) : CrymbleUI::Widget?
  fx.matrix.active_cells.values.find { |w| w.render_layer.same?(fx.layer) && w.viewport_bounds.contains_point(p) }
end

private def vmdg_within?(w : CrymbleUI::Widget?, cell : CrymbleUI::Widget) : Bool
  while w
    return true if w.same?(cell)
    w = w.parent
  end
  false
end

private def vmdg_pixel(fx : Vmd::Fixture, p : CrymbleUI::Vec2) : CrymbleUI::Color?
  fx.renderer.backend.get_pixel(p.x.to_i, p.y.to_i)
end

private def vmdg_fresh!(fx : Vmd::Fixture, what : String) : Nil
  n, where = Vmd.fresh_diff(fx)
  n.should eq(0), "#{what}: #{where}"
end

private def vmdg_rerender!(fx : Vmd::Fixture, what : String) : Nil
  n, where = Vmd.rerender_diff(fx)
  n.should eq(0), "#{what}: #{where}"
end

# Frames of `step` until the content buffer recentres (its buffer_origin moves), each frame's window against a fresh
# render - or, for an input that moves the cursor (its flash animation runs on a timer a fresh build does not have),
# against a clear-and-rerender of the same tree on the recenter frame; returns the frames it took. Raises if it never does: the fixture is
# wrong, not the path.
private def vmdg_until_recenter(fx : Vmd::Fixture, what : String, max : Int32 = 80, rerender : Bool = false,
                                &step : -> Nil) : Int32
  moved = false
  max.times do |i|
    offset = fx.matrix.scroll_offset
    ledger = Vmd.frame(fx) { step.call }
    ledger["swallowed"].should eq 0
    moved ||= fx.matrix.scroll_offset != offset
    # (a clear-and-rerender gives the buffer a fresh origin around the viewport, so in that mode only the recenter
    # frame is compared - comparing every frame would keep the viewport from ever leaving the buffer)
    vmdg_fresh!(fx, "#{what}, frame #{i + 1}") unless rerender
    if ledger["recentered"] > 0 && rerender
      vmdg_rerender!(fx, "#{what}, frame #{i + 1} (the recenter)")
    end
    if ledger["recentered"] > 0
      moved.should be_true # instrument: it scrolled
      return i + 1
    end
  end
  raise "#{what}: no recenter in #{max} frames (scroll #{fx.matrix.scroll_offset})"
end

# The window point of the chrome view's vertical scrollbar at local y
private def vmdg_vbar(fx : Vmd::Fixture, y : Float64) : CrymbleUI::Vec2
  abs = fx.matrix.content_scroll_view.not_nil!.absolute_bounds
  CrymbleUI::Vec2.new(abs.x + abs.width - 8.0, abs.y + y)
end

private def vmdg_click(fx : Vmd::Fixture, p : CrymbleUI::Vec2) : Nil
  fx.app.handle_mouse_down(p)
  fx.app.handle_mouse_up(p)
end

private def vmdg_key(fx : Vmd::Fixture, key : SF::Keyboard::Key, control : Bool = false) : Nil
  fx.matrix.on_key_down(key, control, false)
end

describe "a VirtualMatrix's content layer on damage: wrong-skip guards" do
  {
    {"ComboBox", ->(r : Int32, c : Int32) { CrymbleUI::ComboBox.new(items: ["r#{r}", "c#{c}"]) { |_i, _v| }.as(CrymbleUI::Widget?) }},
    {"Checkbox", ->(r : Int32, c : Int32) { CrymbleUI::Checkbox.new("#{r},#{c}", checked: (r + c).even?).as(CrymbleUI::Widget?) }},
  }.each do |(kind, make)|
    # GUARD (green on main): the pointer rests while the wheel moves another cell under it. A matrix hit-tests as
    # ITSELF (its cells get no hover of their own): the hover stays the matrix's, no cell keeps a hover state from the
    # cell that was there, and the window is what a fresh render shows
    it "the pointer resting on a #{kind} cell while wheeling: the matrix keeps the hover, the cell now under it shows fresh" do
      fx = Vmd.build(Vmd.plain(100, 12), cell: make)
      p = fx.inside
      fx.app.handle_mouse_move(p)
      fx.frame
      first = vmdg_cell_at(fx, p).not_nil!
      first.class.name.should contain(kind) # instrument: the pointer rests on a #{kind} cell
      fx.app.hovered_widget.should be(fx.matrix) # instrument: the hover is the grid's
      3.times do |i|
        ledger = Vmd.frame(fx) { fx.wheel(0.0, -1.0) }
        ledger["swallowed"].should eq 0
        fx.app.hovered_widget.should be(fx.matrix)
        vmdg_fresh!(fx, "#{kind} step #{i + 1}")
      end
      vmdg_cell_at(fx, p).same?(first).should be_false # instrument: another cell came under the pointer
    end
  end

  # GUARD (green on main): a cell that lights on hover is never lit inside a matrix (the grid holds the hover), and
  # a pointer move after a scroll lights none - no hover state is left on a cell the scroll moved
  it "a hover after a scroll lights no cell (the matrix holds the hover), pixels = a fresh render" do
    fx = Vmd.build(Vmd.plain(100, 12), cell: ->(r : Int32, c : Int32) { VmdgHoverCell.new(Vmd.color(r, c)).as(CrymbleUI::Widget?) })
    p = fx.inside
    fx.app.handle_mouse_move(p)
    fx.frame
    before = vmdg_cell_at(fx, p).not_nil!
    before.is_a?(VmdgHoverCell).should be_true # instrument
    Vmd.frame(fx) { fx.wheel(0.0, -1.0) }
    Vmd.frame(fx) { fx.app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + 1.0, p.y)) }
    vmdg_cell_at(fx, p).same?(before).should be_false # instrument: the scroll put another cell under the pointer
    fx.app.hovered_widget.should be(fx.matrix)
    fx.matrix.active_cells.values.count { |w| w.as?(VmdgHoverCell).try(&.hot) }.should eq 0
    vmdg_fresh!(fx, "hover after a scroll")
  end

  # GUARD (green on main): a caret blinks in an edited cell while the matrix scrolls by small steps
  it "a caret blinking in an edited cell while scrolling" do
    make = ->(r : Int32, c : Int32) {
      c == 1 ? CrymbleUI::TextInput.new(value: "#{r},#{c}", mode: CrymbleUI::TextInputMode::QuickEntry).as(CrymbleUI::Widget?) : nil
    }
    fx = Vmd.build(Vmd.plain(100, 12), cell: make)
    m = fx.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({4, 1})
    fx.renderer.settle_rendering(fx.app)
    vmdg_key(fx, SF::Keyboard::Key::Enter) # open the editor
    fx.renderer.settle_rendering(fx.app)
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: a caret is drawn
    editor = m.active_cells[{4, 1}].as(CrymbleUI::TextInput)
    seen = Set(Bool).new
    s0 = m.scroll_offset
    12.times do |i|
      CrymbleUI::Clock.advance(180.milliseconds)
      CrymbleUI::Widget.scheduler.run_expired_timers
      Vmd.frame(fx) { fx.wheel(0.0, -0.1) } # 3 px: no cell enters on most steps
      seen << editor.cursor_visible
      vmdg_rerender!(fx, "caret frame #{i + 1}")
    end
    seen.size.should eq 2 # instrument: the caret blinked (shown and hidden) during the steps
    m.scroll_offset.y.should be > s0.y # instrument: it scrolled
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: still editing
  end

  # GUARD (green on main): one frame holding a wheel step and a model write to a cell that shows
  it "a wheel step and a cell write in one frame" do
    fx = Vmd.build(Vmd.plain(100, 12))
    ledger = Vmd.frame(fx) do
      fx.wheel(0.0, -0.1)
      fx.adapter.write(4, 2, VMDG_RED)
    end
    ledger["swallowed"].should eq 0
    fx.matrix.scroll_offset.y.should be > 0.0 # instrument: it scrolled
    cell = fx.matrix.active_cells[{4, 2}]
    vb = cell.viewport_bounds
    vmdg_pixel(fx, CrymbleUI::Vec2.new(vb.x + 3.0, vb.y + 3.0)).should eq VMDG_RED # instrument: the write shows
    vmdg_fresh!(fx, "wheel + write")
  end

  # GUARD (green on main): the cursor overlay stays on its cell after a step that changes no cell (one that will run
  # no content pass)
  it "the cursor overlay aligned after a no-pass step" do
    fx = Vmd.build(Vmd.plain(100, 12), cursor: {5, 2})
    3.times do |i|
      ledger = Vmd.frame(fx) { fx.wheel(0.0, -0.1) }
      (ledger["entered"] + ledger["left"] + ledger["recentered"]).should eq 0 # instrument: nothing but the offset moved
      vmdg_fresh!(fx, "cursor step #{i + 1}")
    end
    fx.matrix.scroll_offset.y.should be > 0.0 # instrument
    fx.matrix.active_cells[{5, 2}].viewport_bounds.intersection(fx.layer.bounds).should_not be_nil # the cursor cell shows
  end

  # GUARD (green on main): typing into a QuickEntry cell, then scrolling: the typed text scrolls with its cell
  it "QuickEntry typing then a scroll" do
    make = ->(r : Int32, c : Int32) {
      c == 1 ? CrymbleUI::TextInput.new(value: "#{r},#{c}", mode: CrymbleUI::TextInputMode::QuickEntry).as(CrymbleUI::Widget?) : nil
    }
    fx = Vmd.build(Vmd.plain(100, 12), cell: make)
    m = fx.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({3, 1})
    fx.renderer.settle_rendering(fx.app)
    "abc".each_char { |ch| m.on_text_input(ch) }
    fx.renderer.settle_rendering(fx.app)
    m.active_cells[{3, 1}].as(CrymbleUI::TextInput).value.should contain("abc") # instrument: the typing landed
    # Down commits the edit and moves on (a QuickEntry arrow): the typed text now stands in a cell that is not the
    # cursor's. (Compared while the editor is still open, the cursor overlay over the edited cell differs from a
    # clear-and-rerender by the cell's highlight - a pre-existing overlay difference, not the content's.)
    vmdg_key(fx, SF::Keyboard::Key::Down)
    fx.renderer.settle_rendering(fx.app)
    m.cursor_rc.should eq({4, 1}) # instrument: moved on
    m.active_cells[{3, 1}].as(CrymbleUI::TextInput).value.should contain("abc") # instrument: the text stayed
    vmdg_rerender!(fx, "after typing")
    s0 = m.scroll_offset.y
    4.times do |i|
      Vmd.frame(fx) { fx.wheel(0.0, -0.5) }
      vmdg_rerender!(fx, "scroll #{i + 1} after typing")
    end
    m.scroll_offset.y.should be > s0 # instrument: it scrolled
  end
end

describe "a VirtualMatrix's content layer on damage: every input that recenters" do
  # GUARD (green on main): a thumb drag far enough to leave the buffer
  it "a thumb drag recenters, pixels = a fresh render every frame" do
    fx = Vmd.build(Vmd.plain(400, 12))
    sv = fx.matrix.content_scroll_view.not_nil!
    press = vmdg_vbar(fx, sv.vmdg_vertical_thumb_center_y)
    fx.app.handle_mouse_down(press)
    sv.interaction_mode.dragging_thumb?.should be_true # instrument: the press is on the thumb
    y = press.y
    vmdg_until_recenter(fx, "thumb") do
      y += 6.0
      fx.app.handle_mouse_move(CrymbleUI::Vec2.new(press.x, y))
    end
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(press.x, y))
    fx.renderer.settle_rendering(fx.app)
    vmdg_fresh!(fx, "thumb released")
  end

  # GUARD (green on main): clicks on the down arrow
  it "arrow clicks recenter, pixels = a fresh render every frame" do
    fx = Vmd.build(Vmd.plain(400, 12))
    abs = fx.matrix.content_scroll_view.not_nil!.absolute_bounds
    arrow = vmdg_vbar(fx, abs.height - CrymbleUI::ScrollView::SCROLLBAR_WIDTH - 8.0)
    vmdg_until_recenter(fx, "arrow") { vmdg_click(fx, arrow) }
  end

  # GUARD (green on main): clicks on the track below the thumb (a page each)
  it "track clicks recenter, pixels = a fresh render every frame" do
    fx = Vmd.build(Vmd.plain(400, 12))
    sv = fx.matrix.content_scroll_view.not_nil!
    vmdg_until_recenter(fx, "track") { vmdg_click(fx, vmdg_vbar(fx, sv.vmdg_vertical_thumb_bottom + 6.0)) }
  end

  # GUARD (green on main): the cursor walks down; its scroll-into-view recenters
  it "the cursor's scroll-into-view recenters, pixels = a clear-and-rerender on the recenter frame" do
    fx = Vmd.build(Vmd.plain(400, 12))
    vmdg_until_recenter(fx, "cursor Down", rerender: true) { vmdg_key(fx, SF::Keyboard::Key::Down) }
    fx.matrix.cursor_rc[0].should be > 0 # instrument: the cursor moved
  end

  # GUARD (green on main): the matrix has no PageDown key (it falls through to the editor), so the page-sized jumps
  # are Ctrl+Down / Ctrl+Up - the first and last row - past the buffer each way
  it "a jump to the last row and back (Ctrl+Down, Ctrl+Up) recenters, pixels = a clear-and-rerender" do
    fx = Vmd.build(Vmd.plain(400, 12))
    vmdg_until_recenter(fx, "Ctrl+Down", max: 1, rerender: true) { vmdg_key(fx, SF::Keyboard::Key::Down, control: true) }
    fx.matrix.cursor_rc[0].should eq 399 # instrument
    vmdg_until_recenter(fx, "Ctrl+Up", max: 1, rerender: true) { vmdg_key(fx, SF::Keyboard::Key::Up, control: true) }
    fx.matrix.cursor_rc[0].should eq 0
  end

  # GUARD (green on main): Ctrl+End to the last cell, then Ctrl+Home to the first
  it "Home-End (Ctrl+End, Ctrl+Home) recenter, pixels = a clear-and-rerender" do
    fx = Vmd.build(Vmd.plain(400, 40))
    vmdg_until_recenter(fx, "Ctrl+End", max: 1, rerender: true) { vmdg_key(fx, SF::Keyboard::Key::End, control: true) }
    fx.matrix.cursor_rc.should eq({399, 39}) # instrument
    vmdg_until_recenter(fx, "Ctrl+Home", max: 1, rerender: true) { vmdg_key(fx, SF::Keyboard::Key::Home, control: true) }
    fx.matrix.cursor_rc.should eq({0, 0})
  end

  # GUARD (green on main): a program puts the cursor on a far cell and scrolls it into view
  it "a programmatic scroll-to-cell recenters, pixels = a clear-and-rerender" do
    fx = Vmd.build(Vmd.plain(400, 40))
    vmdg_until_recenter(fx, "scroll-to-cell", max: 1, rerender: true) do
      fx.matrix.set_cursor_from_cell({250, 30})
      fx.matrix.snap_to_cursor
    end
    fx.matrix.active_cells[{250, 30}].viewport_bounds.intersection(fx.layer.bounds).should_not be_nil # instrument
  end
end

describe "a VirtualMatrix's content layer on damage: the deferred thumb path" do
  # GUARD (green on main): sticky rows and columns - the bands and the content agree on every frame of a thumb drag,
  # one frame per move, with steps inside the buffer
  it "band and content agree on every frame of a thumb drag (sticky rows + columns)" do
    fx = Vmd.build(Vmd.sticky)
    fx.wheel(0.0, -8.5) # 255 px: a recenter
    fx.renderer.settle_rendering(fx.app)
    fx.wheel(0.0, 1.5) # back 45 px: inside the buffer
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.sticky_row_count.should eq 2 # instrument: bands exist
    fx.matrix.sticky_col_count.should eq 2
    sv = fx.matrix.content_scroll_view.not_nil!
    press = vmdg_vbar(fx, sv.vmdg_vertical_thumb_center_y)
    fx.app.handle_mouse_down(press)
    sv.interaction_mode.dragging_thumb?.should be_true # instrument: on the thumb
    y = press.y
    scrolled = 0
    [1.0, 1.0, 2.0, -1.0, 3.0, -4.0, 1.0, 2.0].each_with_index do |dy, i|
      y += dy
      s0 = fx.matrix.scroll_offset
      ledger = Vmd.frame(fx) { fx.app.handle_mouse_move(CrymbleUI::Vec2.new(press.x, y)) }
      ledger["swallowed"].should eq 0
      scrolled += 1 if fx.matrix.scroll_offset != s0
      vmdg_fresh!(fx, "thumb move #{i + 1}")
    end
    scrolled.should be >= 6 # instrument: the moves scrolled
    fx.app.handle_mouse_up(CrymbleUI::Vec2.new(press.x, y))
  end

  # GUARD (green on main): one thumb move scrolls further than the creation margin and stays inside the buffer
  it "an in-buffer thumb step past the creation margin paints every cell in the frame it lands" do
    fx = Vmd.build(Vmd.plain(400, 12))
    fx.wheel(0.0, -8.5)
    fx.renderer.settle_rendering(fx.app)
    fx.wheel(0.0, 1.5) # back 45 px: the viewport near the buffer's top
    fx.renderer.settle_rendering(fx.app)
    sv = fx.matrix.content_scroll_view.not_nil!
    press = vmdg_vbar(fx, sv.vmdg_vertical_thumb_center_y)
    fx.app.handle_mouse_down(press)
    sv.interaction_mode.dragging_thumb?.should be_true # instrument
    s0 = fx.matrix.scroll_offset.y
    ledger = Vmd.frame(fx) { fx.app.handle_mouse_move(CrymbleUI::Vec2.new(press.x, press.y + 7.0)) }
    step = fx.matrix.scroll_offset.y - s0
    step.should be > CrymbleUI::VirtualMatrix::CREATION_BUFFER # instrument: past the creation margin
    ledger["recentered"].should eq 0                         # instrument: inside the buffer
    vmdg_fresh!(fx, "thumb step of #{step} px")
    fx.app.handle_mouse_up(press)
  end
end

private def vmdg_panel_window(w : Float64) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel, CrymbleUI::FlowLayout}
  window = CrymbleUI::Window.new("P", Vmd::W, Vmd::H)
  panel = CrymbleUI::WindowPanel.new("Shape", 50.0, 30.0, w, 360.0, resizable: true, id: "panel")
  body = CrymbleUI::VStack.new(spacing: 5.0)
  flow = CrymbleUI::FlowLayout.new(hspacing: 8.0, vspacing: 4.0, id: "chips")
  10.times { |i| flow.add_child(CrymbleUI::Button.new("Chip #{i}") { }) }
  body.add_child(flow)
  exp = CrymbleUI::Expanded.new
  exp.add_child(Vmd::Matrix.new(Vmd::Adapter.new(60, 12), id: "m"))
  body.add_child(exp)
  panel.add_child(body)
  window.add_child(panel)
  app = TestApp.new
  app.root_widget = window
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.render_frame(app)
  CrymbleUI::Widget.focus_manager.clear_focus
  r.settle_rendering(app)
  {app, r, panel, flow}
end

describe "a VirtualMatrix's content layer on damage: a WindowPanel resize drag" do
  # GUARD (green on main): the panel's coalesced relayout runs in every drag frame (its own layout), the chips re-pack and
  # the matrix in it follows; each frame's window against a fresh build at the panel's width. SHRINK only: a panel
  # grown past its initial width during a resize drag shows a known pre-existing difference from a fresh build (552
  # px, on the texture path, since removed, too) - filed, not this arc's.
  it "re-lays out its children every frame, a matrix among them, pixels = a fresh build" do
    app, renderer, panel, flow = vmdg_panel_window(500.0)
    right = panel.x + panel.width
    app.handle_mouse_down(CrymbleUI::Vec2.new(right - 4.0, panel.y + 200.0))
    CrymbleUI::Widget.focus_manager.clear_focus
    renderer.render_frame(app)
    relayouts = 0
    packs = 0
    before = flow.children.map(&.bounds)
    [-40.0, -80.0, -120.0, -60.0, -100.0, -140.0].each_with_index do |dx, i|
      app.handle_mouse_move(CrymbleUI::Vec2.new(right + dx, panel.y + 200.0))
      laid = CrymbleUI::Widget::Counters.full_layouts
      renderer.render_frame(app)
      relayouts += 1 if CrymbleUI::Widget::Counters.full_layouts > laid
      now = flow.children.map(&.bounds)
      packs += 1 if now != before
      before = now
      panel.width.should be < 500.0 # instrument: never past the initial width
      _, fresh, _, _ = vmdg_panel_window(panel.width)
      n, where = Vmd.window_diff(renderer, fresh)
      n.should eq(0), "resize frame #{i + 1} (panel width #{panel.width}): #{where}"
    end
    relayouts.should eq 6 # instrument: the coalesced relayout ran in every frame
    packs.should be > 0   # instrument: the chips re-packed
    app.handle_mouse_up(CrymbleUI::Vec2.new(right - 140.0, panel.y + 200.0))
  end
end

describe "a VirtualMatrix's content layer on damage: an idle matrix's adapter timing" do
  # GUARD (green on main): an idle matrix beside a caret blinking and a hover in another panel runs no adapter
  # start_frame (no change-animation scan) on those frames; a write to it shows in the frame it is made, with its
  # start_frame in that frame
  it "an idle matrix beside activity elsewhere: no start_frame while idle, a write shows in its own frame" do
    window = CrymbleUI::Window.new("Idle", Vmd::W, Vmd::H)
    grid = CrymbleUI::WindowPanel.new("Grid", 10.0, 10.0, 380.0, 380.0, id: "grid")
    adapter = Vmd::Adapter.new(100, 12)
    m = Vmd::Matrix.new(adapter, id: "m")
    grid.add_child(m)
    window.add_child(grid)
    side = CrymbleUI::WindowPanel.new("Side", 420.0, 10.0, 260.0, 300.0, id: "side")
    col = CrymbleUI::VStack.new(spacing: 4.0)
    ti = CrymbleUI::TextInput.new(value: "caret here", id: "ti")
    b1 = CrymbleUI::Button.new("Hover A") { }
    b2 = CrymbleUI::Button.new("Hover B") { }
    col.add_child(ti)
    col.add_child(b1)
    col.add_child(b2)
    side.add_child(col)
    window.add_child(side)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
    renderer.settle_rendering(app)
    CrymbleUI::Widget.focus_manager.focus(ti)
    renderer.settle_rendering(app)
    pa, pb = b1.absolute_bounds, b2.absolute_bounds
    starts = adapter.start_frames
    carets = Set(Bool).new
    hovers = Set(String).new
    60.times do |i|
      CrymbleUI::Clock.advance(16.milliseconds)
      CrymbleUI::Widget.scheduler.run_expired_timers
      p = i.even? ? pa : pb
      app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + 5.0, p.y + 5.0))
      renderer.render_frame(app)
      carets << ti.cursor_visible
      app.hovered_widget.try { |h| hovers << h.path_id }
    end
    carets.size.should eq 2 # instrument: the caret blinked elsewhere
    hovers.size.should be >= 2 # instrument: the hover moved elsewhere
    adapter.start_frames.should eq starts
    # a write to the idle matrix: shown in the frame it is made
    cell = m.active_cells[{3, 2}]
    vb = cell.viewport_bounds
    adapter.write(3, 2, VMDG_RED)
    renderer.render_frame(app)
    renderer.backend.get_pixel((vb.x + 3.0).to_i, (vb.y + 3.0).to_i).should eq VMDG_RED
    adapter.start_frames.should be > starts
  end
end
