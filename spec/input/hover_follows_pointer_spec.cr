require "../support/hover_follow_support"

# THE HOVER FOLLOWS THE POINTER AND WHAT LIES UNDER IT (docs/RENDERING_LAWS.md, "Input follows paint"). Outside a gesture
# the hover is a function of the pointer and of the geometry under it: a move derives it at once, and a frame derives it
# once, before it paints, whenever what lies under the resting pointer may have changed since - a layout, a panel's
# raise, a scroll a view shows. The wheel reports the pointer as a move does. All through the real input path
# (TestRenderer#deliver, Driver#wheel, app code), frames run by the harness; the hover callback records what a user
# would see (the hovered widget's id, or the grid cell at the pointer) and is compared with what is painted there.
#
# RED on 62338249 (marked per example): a scroll the grid shows, a popup closed by Escape and a panel moved by app code
# re-derived nothing; a wheel over a grid ran no hover callback in the harness, and a wheel never reported its point.
# Driver#wheel calls the App's wheel handler as the WindowRenderer's wheel decoding does; that decoding itself (a real
# wheel event through WindowRenderer#tick) is driven in spec/rendering/window_renderer_hover_spec.cr.
#
# Guards are green on 62338249 too; the shrink of a scrolled ScrollView's content was red on 8cd95286 (two frames, two
# callbacks: the view's serve after the layout counted as a scroll).
#
# The counts are exact: a frame derives once, so each case runs a known number of frames and callbacks - one more is a
# derivation with nothing changed under the pointer.

private alias HF = HoverFollow
private alias K = CrymbleUI::Testing::Keys

# What the callback should name at `at` now: the cell painted there over a grid, else the id of what a press reaches
private def hf_expected(app : CrymbleUI::App, at : CrymbleUI::Vec2) : String
  w = app.widget_at(at)
  w.is_a?(CrymbleUI::VirtualMatrix) ? HF.painted_cell(w, at) : HF.under(app, at)
end

private def hf_grid(d : CrymbleUI::Testing::Driver) : CrymbleUI::VirtualMatrix
  d.find("grid").as(CrymbleUI::VirtualMatrix)
end

describe "the hover follows a scroll the grid shows under a resting pointer" do
  it "a cursor key that scrolls the grid: after each frame the callback's cell is the one painted, once per scroll (RED)" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    at = CrymbleUI::Vec2.new(450.0, 30.0)
    d.renderer.deliver(app, [K.move_to(450, 30)])
    d.renderer.deliver(app, K.click_at(450, 30)) # the grid takes the keyboard, its cursor on the cell under the pointer
    app.seen.last.should eq HF.painted_cell(grid, at) # instrument: the move hovered the painted cell
    wrong = [] of String
    scrolled = 0
    30.times do |i|
      before = grid.painted_scroll
      c0 = app.calls
      d.renderer.deliver(app, K.tap(SF::Keyboard::Key::Right))
      added = app.calls - c0
      if grid.painted_scroll != before
        scrolled += 1
        painted = HF.painted_cell(grid, at)
        wrong << "step #{i}: #{added} calls, last #{app.seen.last}, painted #{painted}" unless added == 1 && app.seen.last == painted
      else
        wrong << "step #{i}: no scroll, #{added} calls" unless added == 0
      end
    end
    (scrolled > 5).should be_true # instrument: the cursor ran past the viewport, the grid scrolled step by step
    wrong.should eq [] of String
  end

  it "a scroll written by app code under the pointer (RED)" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    at = CrymbleUI::Vec2.new(250.0, 130.0)
    d.renderer.deliver(app, [K.move_to(250, 130)])
    c0 = app.calls
    grid.scroll_offset = CrymbleUI::Vec2.new(330.0, 410.0)
    d.settle
    (app.calls - c0).should eq 1
    app.seen.last.should eq HF.painted_cell(grid, at)
  end

  it "a scroll a layout moved (the window grew past the grid's end) under the pointer (guard: a layout derived before)" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    grid.scroll_offset = CrymbleUI::Vec2.new(0.0, 1_000_000.0)
    d.settle
    bottom = grid.painted_scroll.y
    (bottom > 1000.0).should be_true # instrument: at the grid's end
    at = CrymbleUI::Vec2.new(250.0, 130.0)
    d.renderer.deliver(app, [K.move_to(250, 130)])
    d.renderer.resize(600, 600)
    d.settle
    (grid.painted_scroll.y < bottom).should be_true # instrument: the taller viewport pulled the scroll back in range
    app.seen.last.should eq HF.painted_cell(grid, at)
  end

  it "a wheel step over a grid: one callback per step, naming the cell painted at the pointer (RED)" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    at = grid.viewport_bounds.center
    d.renderer.deliver(app, [K.move_to(at.x.to_i, at.y.to_i)])
    at.should eq CrymbleUI::Vec2.new(at.x.to_i.to_f, at.y.to_i.to_f) # instrument: the wheel turns where the pointer rests
    3.times do
      before = grid.painted_scroll
      c0 = app.calls
      d.wheel("grid", -1.0)
      grid.painted_scroll.should_not eq before # instrument: it scrolled
      (app.calls - c0).should eq 1
      app.seen.last.should eq HF.painted_cell(grid, at)
    end
  end

  it "app code shrinks a scrolled ScrollView's content: one frame, one callback, naming the button there now (guard)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 100_000.0)
    d.settle
    at_end = sv.scroll_offset.y
    vb = sv.viewport_bounds
    at = CrymbleUI::Vec2.new((vb.x + 12).to_i.to_f, (vb.y + vb.height / 2 + 9).to_i.to_f)
    d.renderer.deliver(app, [K.move_to(at.x.to_i, at.y.to_i)])
    before = app.hovered_widget
    col = d.find("col")
    c0 = app.calls
    20.times { col.remove_child(col.children.last) }
    frames = HF.frames_until_idle(d, app)
    (sv.scroll_offset.y < at_end).should be_true # instrument: the shorter content pulled the scroll back in range
    app.hovered_widget.should_not eq before      # instrument: another button lies under the pointer now
    # a ScrollView's serve after the layout (pre_render_flush) echoes the offset the layout moved: no second frame
    {frames, app.calls - c0}.should eq({1, 1})
    d.renderer.loop_would_render?(app).should be_false
    app.seen.last.should eq hf_expected(app, at)
  end

  it "a wheel step over a ScrollView: one callback per step, naming the button under the pointer (guard)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    at = sv.viewport_bounds.center
    d.renderer.deliver(app, [K.move_to(at.x.to_i, at.y.to_i)])
    3.times do
      before = sv.scroll_offset
      c0 = app.calls
      d.wheel("sv", -1.0)
      sv.scroll_offset.should_not eq before # instrument: it scrolled
      (app.calls - c0).should eq 1
      app.seen.last.should eq hf_expected(app, at)
    end
  end
end

describe "the wheel reports the pointer as a move does" do
  it "the first pointer event is a wheel: the hover is what lies at the wheel point (RED)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    at = d.find("sv").viewport_bounds.center
    d.wheel("sv", -1.0)
    app.hovered_widget.should eq app.widget_at(at)
    app.seen.last?.should eq hf_expected(app, at)
  end

  it "a drag released in place, then a wheel with no move: the hover is what lies at the wheel point (RED)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    b = sv.viewport_bounds
    tx, ty = (b.x + b.width - 4).to_i, (b.y + 30).to_i # on the vertical thumb
    gx, gy = HF.center(hf_grid(d))
    d.renderer.deliver(app, [K.move_to(tx, ty)])
    d.renderer.deliver(app, [K.press_at(tx, ty)])
    d.renderer.deliver(app, [K.move_to(gx, gy)])
    d.renderer.deliver(app, [K.release_at(gx, gy)])
    (sv.scroll_offset.y > 0.0).should be_true # instrument: the thumb dragged the view
    at = hf_grid(d).viewport_bounds.center
    d.wheel("grid", -1.0)
    app.hovered_widget.should eq hf_grid(d)
    app.seen.last.should eq HF.painted_cell(hf_grid(d), at)
  end
end

describe "the hover follows a popup closed and a panel moved under a resting pointer" do
  it "a combo list closed by Escape: the hover is what lies there now, never a widget in no tree (RED)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    cx, cy = HF.center(d.find("combo"))
    d.renderer.deliver(app, [K.move_to(cx, cy)])
    d.renderer.deliver(app, K.click_at(cx, cy))
    overlays = app.root.as(CrymbleUI::Window).overlays
    item = overlays.first.find_all(&.is_a?(CrymbleUI::ComboBoxItem))[3]
    ix, iy = HF.center(item)
    d.renderer.deliver(app, [K.move_to(ix, iy)])
    app.hovered_widget.should be item # instrument: the item under the pointer is hovered
    c0 = app.calls
    d.renderer.deliver(app, K.tap(SF::Keyboard::Key::Escape))
    app.root.as(CrymbleUI::Window).overlays.should be_empty # instrument: the list closed
    at = CrymbleUI::Vec2.new(ix.to_f, iy.to_f)
    app.hovered_widget.should eq app.widget_at(at)
    (app.calls - c0).should eq 1
    app.seen.last.should eq hf_expected(app, at)
  end

  it "a menu dropdown closed by Escape: the hover is what lies there now (RED)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    fx, fy = HF.center(d.find("file"))
    d.renderer.deliver(app, [K.move_to(fx, fy)])
    d.renderer.deliver(app, K.click_at(fx, fy))
    mx, my = HF.center(d.find("mi1"))
    d.renderer.deliver(app, [K.move_to(mx, my)])
    app.hovered_widget.try(&.id).should eq "mi1" # instrument
    c0 = app.calls
    d.renderer.deliver(app, K.tap(SF::Keyboard::Key::Escape))
    at = CrymbleUI::Vec2.new(mx.to_f, my.to_f)
    app.widget_at(at).try(&.id).should_not eq "mi1" # instrument: the dropdown closed
    app.hovered_widget.should eq app.widget_at(at)
    (app.calls - c0).should eq 1
    app.seen.last.should eq hf_expected(app, at)
  end

  it "a WindowPanel moved by app code away from under the pointer (RED)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    px, py = HF.center(d.find("inpanel"))
    d.renderer.deliver(app, [K.move_to(px, py)])
    app.hovered_widget.try(&.id).should eq "inpanel" # instrument
    c0 = app.calls
    d.find("pnl").as(CrymbleUI::WindowPanel).move_to(100.0, 100.0)
    d.settle
    at = CrymbleUI::Vec2.new(px.to_f, py.to_f)
    app.hovered_widget.should eq app.widget_at(at)
    (app.calls - c0).should eq 1
    app.seen.last.should eq hf_expected(app, at)
  end
end

describe "the hover's derivation does no work for nothing (guards)" do
  it "idle frames add no callback" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    d.renderer.deliver(app, [K.move_to(250, 130)])
    c0 = app.calls
    5.times { d.renderer.render_frame(app) }
    (app.calls - c0).should eq 0
  end

  it "a cursor key that scrolls nothing adds no callback" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    d.renderer.deliver(app, [K.move_to(30, 30)])
    d.renderer.deliver(app, K.click_at(30, 30))
    before = grid.painted_scroll
    c0 = app.calls
    d.renderer.deliver(app, K.tap(SF::Keyboard::Key::Right))
    grid.painted_scroll.should eq before # instrument: the cursor moved inside the viewport
    (app.calls - c0).should eq 0
  end

  it "after a scroll the loop idles after an exact number of frames, one callback each, on the cell painted (RED)" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    at = CrymbleUI::Vec2.new(250.0, 130.0)
    d.renderer.deliver(app, [K.move_to(250, 130)])
    {-> { grid.scroll_offset = CrymbleUI::Vec2.new(330.0, 410.0) },
     -> { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), at) }}.each do |scroll|
      before = grid.painted_scroll
      c0 = app.calls
      scroll.call
      frames = HF.frames_until_idle(d, app)
      grid.painted_scroll.should_not eq before # instrument: it scrolled
      {frames, app.calls - c0}.should eq({1, 1})
      d.renderer.loop_would_render?(app).should be_false
      app.seen.last.should eq HF.painted_cell(grid, at)
    end
  end

  it "a scroll of a ScrollView by app code: one frame, one callback (guard)" do
    app = HF::MixApp.new
    d = HF.driver(app, 1000, 700)
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    at = sv.viewport_bounds.center
    d.renderer.deliver(app, [K.move_to(at.x.to_i, at.y.to_i)])
    c0 = app.calls
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 300.0)
    frames = HF.frames_until_idle(d, app)
    {frames, app.calls - c0}.should eq({1, 1})
    d.renderer.loop_would_render?(app).should be_false
    app.seen.last.should eq hf_expected(app, at)
  end
end

describe "a scroll the grid serves after the frame's derivation is owed" do
  # The grid serves a scroll written to its chrome view (a scrollbar's own gestures: the thumb, the track, the arrows)
  # once a frame, in pre_render_flush - after that frame derived the hover. Every such gesture holds a button, and a
  # hold reports no pointer, so through real input the pointer then rests on the bar, not on cells (the thumb case in
  # spec/input/hover_held_button_spec.cr). To see the owed derivation name the cell painted under the pointer, this
  # writes the chrome view as those gestures do (ScrollView#scroll_offset=) with the pointer resting on the cells. RED on
  # 62338249 ({1, 0}: no derivation), on 8cd95286 ({2, 2}: a first callback on the cell the frame no longer paints),
  # and with finish_frame's owed clause removed ({1, 0}: the hover stays on the cell scrolled away).
  it "a write to the grid's chrome view: the next frame derives once, on the cell painted (RED)" do
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    grid = hf_grid(d)
    at = CrymbleUI::Vec2.new(250.0, 130.0)
    d.renderer.deliver(app, [K.move_to(250, 130)])
    chrome = grid.content_scroll_view.not_nil!
    before = grid.painted_scroll
    c0 = app.calls
    chrome.scroll_offset = CrymbleUI::Vec2.new(0.0, chrome.scroll_offset.y + 300.0)
    frames = HF.frames_until_idle(d, app)
    grid.painted_scroll.should_not eq before # instrument: the grid served the scroll
    {frames, app.calls - c0}.should eq({2, 1})
    d.renderer.loop_would_render?(app).should be_false
    app.seen.last.should eq HF.painted_cell(grid, at)
  end
end
