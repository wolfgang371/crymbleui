require "../support/hover_follow_support"

# WHILE A BUTTON IS HELD NOTHING DERIVES THE HOVER (docs/RENDERING_LAWS.md, "Input follows paint"): the pressed widget
# owns the pointer. A derivation that fell due during the hold - a layout, a scroll shown, a rebuild, a wheel's point -
# is owed and runs once, at the first frame after the gesture's end: the release (also in place, with no move) or a
# gesture ended by the window losing the focus. The hover is then what lies at the pointer in the tree that lives now.
# The pointer is the one the App keeps (a move with a button held reports none: a drag's release point does not count).
#
# Behaviour changes against 62338249 (RED, accepted): a ScrollView scrolled under a held button (thumb drag, keyboard)
# and a wheel step with a button held ran the hover callback during the hold; a rebuild under a held button hovered the
# rebuilt widget at once (now: no hover until the release); a release, or a gesture ended by focus loss, derived nothing
# that fell due. Guards (green before and after): a panel drag, a grid thumb drag and a grid keyboard scroll under a
# held button run no callback during the hold; a click that changes nothing derives nothing.

private alias HF = HoverFollow
private alias K = CrymbleUI::Testing::Keys

private def hh_expected(app : CrymbleUI::App, at : CrymbleUI::Vec2) : String
  w = app.widget_at(at)
  w.is_a?(CrymbleUI::VirtualMatrix) ? HF.painted_cell(w, at) : HF.under(app, at)
end

private def hh_setup : {HF::MixApp, CrymbleUI::Testing::Driver}
  app = HF::MixApp.new
  {app, HF.driver(app, 1000, 700)}
end

# Press at `from` (the pointer resting there first), move through `moves` with the button held; returns the callbacks
# the hold ran
private def hh_hold(app, d, from : {Int32, Int32}, moves : Array({Int32, Int32})) : Int32
  d.renderer.deliver(app, [K.move_to(*from)])
  c0 = app.calls
  d.renderer.deliver(app, [K.press_at(*from)])
  moves.each { |m| d.renderer.deliver(app, [K.move_to(*m)]) }
  app.calls - c0
end

# Release at `at` (in place: no move after the last one); returns the callbacks the release frame ran
private def hh_release(app, d, at : {Int32, Int32}) : Int32
  c0 = app.calls
  d.renderer.deliver(app, [K.release_at(*at)])
  app.calls - c0
end

private def hh_v(p : {Int32, Int32}) : CrymbleUI::Vec2
  CrymbleUI::Vec2.new(p[0].to_f, p[1].to_f)
end

describe "nothing derives the hover while a button is held; the gesture's end derives once" do
  it "a panel drag: no callback during the hold (guard); the release in place derives once (RED)" do
    app, d = hh_setup
    p = d.find("pnl").as(CrymbleUI::WindowPanel)
    from = {(p.x + 60).to_i, (p.y + p.title_bar_height / 2).to_i}
    moves = (1..5).map { |i| {from[0] - 40 * i, from[1] - 40 * i} }
    hh_hold(app, d, from, moves).should eq 0
    (p.y < 450.0).should be_true # instrument: the panel moved
    hh_release(app, d, moves.last).should eq 1
    app.hovered_widget.should eq app.widget_at(hh_v(from)) # the pointer the App keeps: where the press was
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a grid thumb drag: no callback during the hold (guard); the release in place derives once (RED)" do
    app, d = hh_setup
    g = d.find("grid").as(CrymbleUI::VirtualMatrix)
    b = g.viewport_bounds
    from = {(b.x + b.width - 4).to_i, (b.y + 30).to_i}
    moves = (1..5).map { |i| {from[0], from[1] + 20 * i} }
    hh_hold(app, d, from, moves).should eq 0
    (g.painted_scroll.y > 0.0).should be_true # instrument: the thumb scrolled the grid
    hh_release(app, d, moves.last).should eq 1
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a grid thumb drag whose last move and release come in one batch: the frame after derives on the scroll painted" do
    # The release frame derives before the grid serves the last move's scroll (pre_render_flush): that derivation is
    # owed, and the frame after derives again - its callback sees the scroll the grid paints. The pointer the App keeps is
    # the press point, on the bar (a hold reports no pointer). The loop would render that frame without the owed clause
    # too (measured: green with finish_frame's `hover_owed?` removed); the chrome-view write in
    # hover_follows_pointer_spec.cr is the case only the owed clause serves.
    app = HF::GridApp.new
    d = HF.driver(app, 600, 400)
    g = d.find("grid").as(CrymbleUI::VirtualMatrix)
    b = g.viewport_bounds
    from = {(b.x + b.width - 4).to_i, (b.y + 30).to_i}
    hh_hold(app, d, from, (1..3).map { |i| {from[0], from[1] + 20 * i} }).should eq 0
    shown = g.painted_scroll
    c0 = app.calls
    d.renderer.deliver(app, [K.move_to(from[0], from[1] + 120), K.release_at(from[0], from[1] + 120)])
    frames = HF.frames_until_idle(d, app)
    (g.painted_scroll.y > shown.y).should be_true # instrument: the last move scrolled the grid
    # the release frame and the one owed, both deliver's (it settles): none left for the loop
    {frames, app.calls - c0}.should eq({0, 2})
    d.renderer.loop_would_render?(app).should be_false
    app.scrolls_seen.last.should eq g.painted_scroll
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a ScrollView thumb drag: no callback during the hold (RED); the release in place derives once" do
    app, d = hh_setup
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    b = sv.viewport_bounds
    from = {(b.x + b.width - 4).to_i, (b.y + 30).to_i}
    moves = (1..5).map { |i| {from[0], from[1] + 20 * i} }
    hh_hold(app, d, from, moves).should eq 0
    (sv.scroll_offset.y > 0.0).should be_true # instrument
    hh_release(app, d, moves.last).should eq 1
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a keyboard scroll of a ScrollView under a held button: no callback during the hold (RED); the release derives once" do
    app, d = hh_setup
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    from = HF.center(d.find("b0"))
    hh_hold(app, d, from, [] of {Int32, Int32}).should eq 0
    c0 = app.calls
    30.times { d.renderer.deliver(app, K.tap(SF::Keyboard::Key::Tab)) }
    (sv.scroll_offset.y > 0.0).should be_true # instrument: the focus walked the view down
    (app.calls - c0).should eq 0
    hh_release(app, d, from).should eq 1
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a keyboard scroll of a grid under a held button: no callback during the hold (guard); the release derives (RED)" do
    app, d = hh_setup
    g = d.find("grid").as(CrymbleUI::VirtualMatrix)
    b = g.viewport_bounds
    from = {(b.x + 100).to_i, (b.y + 100).to_i}
    d.renderer.deliver(app, [K.move_to(*from)])
    d.renderer.deliver(app, K.click_at(*from)) # the grid takes the keyboard
    hh_hold(app, d, from, [] of {Int32, Int32}).should eq 0
    c0 = app.calls
    30.times { d.renderer.deliver(app, K.tap(SF::Keyboard::Key::Right)) }
    (g.painted_scroll.x > 0.0).should be_true # instrument
    (app.calls - c0).should eq 0
    hh_release(app, d, from).should eq 1
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a rebuild under a held button: no hover until the release (RED), then the widget of the current tree" do
    app, d = hh_setup
    from = HF.center(d.find("b2"))
    hh_hold(app, d, from, [] of {Int32, Int32}).should eq 0
    old = app.hovered_widget
    c0 = app.calls
    app.request_rebuild
    d.settle
    app.root.not_nil!.find_by_id("b2").should_not be old # instrument: the tree was rebuilt
    (app.calls - c0).should eq 0
    app.hovered_widget.should be_nil
    hh_release(app, d, from).should eq 1
    hovered = app.hovered_widget.not_nil!
    hovered.should be app.widget_at(hh_v(from))
    hovered.widget_in_tree?(app.root.not_nil!).should be_true
  end

  it "a wheel step with a button held moves no hover during the hold (RED); the release derives at the wheel point" do
    app, d = hh_setup
    from = HF.center(d.find("b0"))
    hh_hold(app, d, from, [] of {Int32, Int32}).should eq 0
    sv = d.find("sv").as(CrymbleUI::ScrollView)
    at = sv.viewport_bounds.center
    c0 = app.calls
    d.wheel("sv", -1.0)
    (sv.scroll_offset.y > 0.0).should be_true # instrument
    (app.calls - c0).should eq 0
    hh_release(app, d, from).should eq 1
    app.seen.last.should eq hh_expected(app, at)
  end

  it "a gesture ended by focus loss asks the loop for a frame, which derives once (RED)" do
    app, d = hh_setup
    p = d.find("pnl").as(CrymbleUI::WindowPanel)
    from = {(p.x + 60).to_i, (p.y + p.title_bar_height / 2).to_i}
    moves = (1..3).map { |i| {from[0] - 40 * i, from[1] - 40 * i} }
    hh_hold(app, d, from, moves).should eq 0
    # the run loop's route for the event: its answer is whether the loop renders a frame for it
    CrymbleUI::MouseDispatch.new.handle(K.focus_lost, app).should be_true
    app.mouse_down?.should be_false # instrument: the gesture ended
    c0 = app.calls
    d.settle
    (app.calls - c0).should eq 1
    app.seen.last.should eq hh_expected(app, hh_v(from))
  end

  it "a click that changes nothing under the pointer derives nothing at its release (guard)" do
    app, d = hh_setup
    from = HF.center(d.find("b5"))
    hh_hold(app, d, from, [] of {Int32, Int32}).should eq 0
    hh_release(app, d, from).should eq 0
    app.seen.last.should eq "b5"
  end
end
