require "../../spec_helper"
require "../../support/matrix_damage_support"
require "../../../src/widgets/text_input"
require "../../../src/layout/vstack"
require "../../../src/widgets/button"

# THE FLUSH BEFORE THE GATE (arc 2b CODE 2): render_all_layers runs an owner's pre_render_flush once per frame, at the
# turn of its first layer and BEFORE that layer's gate, and only with work pending (Step 0: a scroll since its last
# flush, a pending fit / ink / cell update). So the flush's marks - held ink, a deferred thumb scroll, a pending cell
# update, a WindowPanel's coalesced resize relayout - make its layers stale before the gate is asked; a flush that
# creates layers (a layer-owning cell, a ScrollView a relayout adds) has the list recollected at the tail of that
# turn, whichever branch it took (pass, gate skip, hidden skip) - the last layer's too.
#
# RED on main, each through the flush-order instrument (Vmd::Matrix and a WindowPanel probe note, at each pre_render_flush,
# whether the owner's layer had already had its pass this frame): on main the flush runs INSIDE the layer's pass
# (render_layer / render_damage), after the gate - and a covered matrix does not flush in the render loop at all. The
# pixel half of each (the whole window against a fresh render, or a twin with every cell repainted) is green on main.

private def fl_twin_diff(a : CrymbleUI::Testing::TestRenderer, b : CrymbleUI::Testing::TestRenderer) : Int32
  Vmd.window_diff(a, b)[0]
end

# The window against the same tree with every cell repainted and every matrix layer cleared (the held-ink oracle
# where no twin reaches the same state by scrolling)
private def fl_repaint_diff(renderer : CrymbleUI::Testing::TestRenderer, app : CrymbleUI::App, m : CrymbleUI::VirtualMatrix) : Int32
  w, h = renderer.backend.width, renderer.backend.height
  before = renderer.backend.capture_region_pixels(0, 0, w, h)
  m.active_cells.each_value(&.mark_needs_render)
  Vmd.each_matrix_layer(m) { |l| l.mark_needs_clear_and_render }
  renderer.render_frame(app)
  after = renderer.backend.capture_region_pixels(0, 0, w, h)
  before.zip(after).count { |(a, b)| a != b }
end

# A tall-row shape with held ink (one_line_hold's: rows 5 and 14 2.5 lines tall, a six-line value in column 2 of
# each): a wheel step moves the ink of the cells the ink rule marks in the flush
private class FlInkShape
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  def initialize(@texts = {} of Tuple(Int32, Int32) => String)
  end

  def row_count : Int32
    30
  end

  def col_count : Int32
    6
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...30).to_a + [0], (1...6).to_a + [0]}
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: @texts[{row, col}]? || "#{row}.#{col}", multiline: true)
  end
end

private FL_W = 600
private FL_H = 300

private def fl_ink_matrix(probe : Bool) : {CrymbleUI::Testing::TestRenderer, TestApp, CrymbleUI::VirtualMatrix}
  six = (0...6).map { |i| ('A' + i).to_s }.join("\n")
  shape = FlInkShape.new({ {5, 2} => six, {14, 2} => six })
  rows = Array.new(shape.row_count, 1.0)
  rows[5] = 2.5
  rows[14] = 2.5
  shape.custom_row_heights = rows
  matrix = probe ? Vmd::Matrix.new(shape, id: "ink") : CrymbleUI::VirtualMatrix.new(shape, id: "ink")
  app = TestApp.new
  app.root_widget = matrix
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(FL_W, FL_H)
  renderer.settle_rendering(app)
  {renderer, app, matrix}
end

# A window of WindowPanels, each holding a Vmd::Matrix (its spec, at its rect); `cover`: an opaque empty panel on top
# at that rect; `offsets`: each matrix's scroll from its first frame (a whole render there)
private record FlWin, app : TestApp, renderer : CrymbleUI::Testing::TestRenderer, matrices : Array(Vmd::Matrix),
  panels : Array(CrymbleUI::WindowPanel), cover : CrymbleUI::WindowPanel?

private def fl_window(specs : Array({Vmd::Spec, CrymbleUI::Rect}), cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil,
                      cover : CrymbleUI::Rect? = nil, offsets : Array(CrymbleUI::Vec2)? = nil) : FlWin
  window = CrymbleUI::Window.new("Grids", Vmd::W, Vmd::H)
  matrices = [] of Vmd::Matrix
  panels = [] of CrymbleUI::WindowPanel
  specs.each_with_index do |(spec, r), i|
    panel = CrymbleUI::WindowPanel.new("Grid #{i}", r.x, r.y, r.width, r.height, id: "p#{i}")
    adapter = Vmd::Adapter.new(spec.rows, spec.cols, spec.merges, spec.sticky, spec.zero_rows)
    adapter.cell = cell
    m = Vmd::Matrix.new(adapter, id: "m#{i}")
    panel.add_child(m)
    window.add_child(panel)
    matrices << m
    panels << panel
  end
  cover_panel = cover.try do |c|
    CrymbleUI::WindowPanel.new("Cover", c.x, c.y, c.width, c.height, id: "cover").tap { |p| window.add_child(p) }
  end
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  renderer.settle_rendering(app)
  if o = offsets
    matrices.each_with_index { |m, i| m.scroll_offset = o[i] }
    renderer.settle_rendering(app)
    matrices.each { |m| m.content_layer.try(&.mark_needs_clear_and_render) }
    renderer.settle_rendering(app)
  end
  matrices.each(&.take_flushes)
  FlWin.new(app, renderer, matrices, panels, cover_panel)
end

private def fl_adapter(m : Vmd::Matrix) : Vmd::Adapter
  m.adapter.as(Vmd::Adapter)
end

# Every flush of `m` this frame ran before its content layer's pass, and it flushed
private def fl_before_gate!(flushes : Array(Bool), name : String) : Nil
  flushes.size.should be > 0, "#{name} ran no pre_render_flush in the render loop this frame"
  flushes.count(false).should eq(0), "#{flushes.count(false)} of #{flushes.size} flushes of #{name} ran inside its content layer's pass (after its gate)"
end

private def fl_frame(w : FlWin) : Array(Array(Bool))
  w.matrices.each(&.take_flushes)
  CrymbleUI::LayerRenderer.reset_frame_counters
  w.renderer.render_frame(w.app)
  w.matrices.map(&.take_flushes)
end

# A cell that owns a layer: a ScrollView holding a swatch of the cell's colour
private def fl_layer_cell : Proc(Int32, Int32, CrymbleUI::Widget?)
  ->(row : Int32, col : Int32) do
    if (row + col) % 3 == 0
      sv = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Vertical)
      sv.set_content(SolidColorCell.new(Vmd.color(row, col)))
      sv.as(CrymbleUI::Widget)
    end
  end
end

private def fl_cell_layers(m : CrymbleUI::VirtualMatrix) : Int32
  m.active_cells.values.count { |w| w.is_a?(CrymbleUI::ScrollView) && !w.as(CrymbleUI::ScrollView).content_layer.nil? }
end

describe "a VirtualMatrix's flush runs before its content layer's gate" do
  # RED on main: the flush (update_ink_regions' marks) runs inside the pass. Pixels green on main.
  it "held ink under a wheel step: every frame shows what a twin with every cell repainted shows" do
    renderer, app, m = fl_ink_matrix(true)
    twin_r, twin_a, twin = fl_ink_matrix(false)
    probe = m.as(Vmd::Matrix)
    probe.take_flushes
    worst = 0
    ink0 = CrymbleUI::VirtualMatrix.ink_changes
    flushes = [] of Bool
    160.times do
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0 / 30.0), CrymbleUI::Vec2.new(FL_W / 2.0, FL_H / 2.0))
      CrymbleUI::LayerRenderer.reset_frame_counters
      renderer.render_frame(app)
      flushes.concat(probe.take_flushes)
      twin.scroll_offset = m.scroll_offset
      twin_r.render_frame(twin_a)
      twin.active_cells.each_value(&.mark_needs_render)
      Vmd.each_matrix_layer(twin) { |l| l.mark_needs_clear_and_render } # a mark alone repaints only what changed
      twin_r.render_frame(twin_a)
      worst = Math.max(worst, fl_twin_diff(renderer, twin_r))
    end
    m.scroll_offset.y.should be > 50.0                   # instrument: it scrolled
    (CrymbleUI::VirtualMatrix.ink_changes - ink0).should be > 0 # instrument: the ink rule moved held ink
    worst.should eq 0                                    # green on main
    fl_before_gate!(flushes, "the matrix")
  end

  # RED on main: the deferred scroll is flushed inside the content pass. Pixels green on main.
  it "a thumb drag with sticky rows and columns: bands and content agree with a fresh render on every frame" do
    fx = Vmd.build(Vmd.sticky)
    sv = fx.matrix.content_scroll_view.not_nil!
    abs = sv.absolute_bounds
    press = CrymbleUI::Vec2.new(abs.x + abs.width - 8.0, abs.y + CrymbleUI::ScrollView::ARROW_SIZE + 4.0) # the thumb at scroll 0
    s_before = fx.matrix.scroll_offset
    sv.on_mouse_down(press)
    fx.matrix.scroll_offset.should eq s_before # instrument: the press is on the thumb (no track jump)
    y = press.y
    [1.0, 1.0, 2.0, -1.0, 3.0, -4.0, 1.0, 2.0].each_with_index do |dy, i|
      y += dy
      s0 = fx.matrix.scroll_offset.y
      ledger = Vmd.frame(fx) { sv.on_mouse_move(CrymbleUI::Vec2.new(press.x, y)) }
      fx.matrix.scroll_offset.y.should_not eq(s0) # instrument: the thumb moved the grid
      ledger["swallowed"].should eq 0
      d, where = Vmd.fresh_diff(fx)
      d.should eq(0), "thumb move #{i + 1}: #{where}" # green on main
      Vmd.flushed_before_gate!(ledger)
    end
    sv.on_mouse_up(CrymbleUI::Vec2.new(press.x, y))
  end

  # RED on main: the flush that creates the cells runs inside the content pass. Pixels green on main.
  it "a layer-owning cell created by the flush is composited in that frame" do
    fx = Vmd.build(Vmd.plain(200, 12), cell: fl_layer_cell)
    layers0 = fl_cell_layers(fx.matrix)
    ledger = Vmd.frame(fx) { fx.wheel(0.0, -3.0) }
    (fl_cell_layers(fx.matrix) - layers0).should_not eq 0 # instrument: the step created / released layer-owning cells
    ledger["swallowed"].should eq 0
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), where # green on main
    Vmd.flushed_before_gate!(ledger)
  end

  # RED on main: a covered matrix runs no flush in the render loop (finish_frame applies its scroll after the frame);
  # the early flush runs at its turn, before the hidden skip, and the layers its cells create are recollected there
  it "a COVERED matrix whose flush creates layer-owning cells: they are there when it is uncovered" do
    w = fl_window([{Vmd.plain(200, 12), CrymbleUI::Rect.new(10.0, 10.0, 420.0, 380.0)}], fl_layer_cell,
      cover: CrymbleUI::Rect.new(0.0, 0.0, Vmd::W.to_f64, Vmd::H.to_f64))
    m = w.matrices[0]
    layers0 = fl_cell_layers(m)
    # inside the buffer: a covered layer gets no pass, so a scroll past its buffer would composite clamped
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, 120.0)
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed # a process-wide count: this example's
    flushes = fl_frame(w)[0]
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq swallowed
    CrymbleUI::LayerRenderer.rendered_layer_ids.includes?(m.content_layer.not_nil!.id).should be_false # instrument: covered
    # The cover's close button, pressed through the App (a closed panel is hidden: it stays in the window)
    close = w.cover.not_nil!.close_button_rect.center
    w.app.handle_mouse_down(close)
    w.app.handle_mouse_up(close)
    w.cover.not_nil!.closed.should be_true # instrument: the click closed it
    w.renderer.settle_rendering(w.app)
    (fl_cell_layers(m) - layers0).should_not eq 0 # instrument: the scroll created layer-owning cells
    fresh = fl_window([{Vmd.plain(200, 12), CrymbleUI::Rect.new(10.0, 10.0, 420.0, 380.0)}], fl_layer_cell,
      offsets: [m.scroll_offset])
    d, where = Vmd.window_diff(w.renderer, fresh.renderer)
    d.should eq(0), where # green on main
    fl_before_gate!(flushes, "the covered matrix")
  end

  # RED on main: as above (the flush inside the pass). The matrix in the TOPMOST panel: its layers come last in the
  # composite order, so the layers its flush creates are recollected at the tail of the last turns
  it "the matrix's layers LAST in composite order, a flush creating a layer: composited in that frame" do
    rects = [{Vmd.plain(60, 8), CrymbleUI::Rect.new(10.0, 10.0, 300.0, 380.0)},
             {Vmd.plain(200, 12), CrymbleUI::Rect.new(330.0, 10.0, 360.0, 380.0)}]
    w = fl_window(rects, fl_layer_cell)
    m = w.matrices[1]
    w.panels[1].bring_to_front
    w.renderer.settle_rendering(w.app)
    w.matrices.each(&.take_flushes)
    layers0 = fl_cell_layers(m)
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, 600.0)
    flushes = fl_frame(w)[1]
    (fl_cell_layers(m) - layers0).should_not eq 0 # instrument: its flush created / released layer-owning cells
    fresh = fl_window(rects, fl_layer_cell, offsets: [CrymbleUI::Vec2.zero, m.scroll_offset])
    fresh.panels[1].bring_to_front
    fresh.renderer.settle_rendering(fresh.app)
    d, where = Vmd.window_diff(w.renderer, fresh.renderer)
    d.should eq(0), where # green on main
    fl_before_gate!(flushes, "the topmost matrix")
  end

  # RED on main: work a LATER owner queues for an owner that already flushed waits a frame - and is painted by the
  # NEXT frame (a lost wake would leave it unpainted). The later matrix's start_frame (in its flush) writes a cell of
  # the earlier one. Red through the order instrument on the later matrix; pixels green on main.
  it "late work queued by a later owner's flush is painted by the next frame" do
    rects = [{Vmd.plain(60, 8), CrymbleUI::Rect.new(10.0, 10.0, 300.0, 380.0)},
             {Vmd.plain(200, 12), CrymbleUI::Rect.new(330.0, 10.0, 360.0, 380.0)}]
    w = fl_window(rects)
    a, b = w.matrices[0], w.matrices[1]
    red = CrymbleUI::Color.new(230, 20, 20, 255)
    armed = true
    fl_adapter(b).on_start_frame = -> { fl_adapter(a).write(1, 1, red) if armed; armed = false; nil }
    b.scroll_offset = CrymbleUI::Vec2.new(0.0, 90.0)
    flushes = fl_frame(w)
    armed.should be_false # instrument: the later matrix's flush wrote the earlier one's cell
    w.renderer.render_frame(w.app) # the next frame
    fresh = fl_window(rects, offsets: [CrymbleUI::Vec2.zero, b.scroll_offset])
    fl_adapter(fresh.matrices[0]).write(1, 1, red)
    fresh.renderer.settle_rendering(fresh.app)
    d, where = Vmd.window_diff(w.renderer, fresh.renderer)
    d.should eq(0), "the late write after the next frame: #{where}" # green on main
    fl_before_gate!(flushes[1], "the later matrix")
  end
end

# A VStack that, laid out narrower than `@at`, adds a ScrollView child (a layer owner) - a relayout that creates a layer
private class FlAddsScroll < CrymbleUI::VStack
  getter added = false
  # Whether its panel's layer had had its pass when the relayout added the ScrollView (the order instrument)
  getter added_before_pass : Bool? = nil
  property panel_layer : String? = nil

  def initialize(@at : Float64)
    super(spacing: 4.0)
    add_child(SolidColorCell.new(Vmd.color(1, 1)))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    if !@added && constraints.max_width < @at
      @added = true
      @added_before_pass = !(id = @panel_layer).nil? && !CrymbleUI::LayerRenderer.rendered_layer_ids.includes?(id)
      sv = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Vertical)
      sv.set_content(SolidColorCell.new(Vmd.color(2, 7)))
      add_child(sv)
    end
    super
  end
end

private def fl_panel_window(width : Float64, at : Float64) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel, FlAddsScroll}
  window = CrymbleUI::Window.new("P", Vmd::W, Vmd::H)
  other = CrymbleUI::WindowPanel.new("Below", 20.0, 20.0, 200.0, 200.0, id: "below")
  window.add_child(other)
  panel = CrymbleUI::WindowPanel.new("Top", 60.0, 40.0, width, 300.0, resizable: true, id: "top")
  body = FlAddsScroll.new(at)
  panel.add_child(body)
  window.add_child(panel)
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  renderer.settle_rendering(app)
  panel.bring_to_front
  CrymbleUI::Widget.focus_manager.clear_focus
  renderer.settle_rendering(app)
  {app, renderer, panel, body}
end

describe "a WindowPanel's resize relayout runs before its layer's gate" do
  # RED on main through the order instrument: the panel's coalesced resize relayout ran inside its layer's damage
  # pass (now the panel's own layout, in the frame's layout). The TOPMOST panel's relayout adds a ScrollView (a new layer). Its pixels on that frame (6640 px of the
  # panel's first child stale for one frame, red before and after arc 2b) are a backlog entry's, not this spec's.
  it "a topmost WindowPanel whose resize relayout adds a ScrollView: its relayout runs before its layer's gate" do
    app, renderer, panel, body = fl_panel_window(400.0, 380.0)
    right = panel.x + panel.width
    app.handle_mouse_down(CrymbleUI::Vec2.new(right - 4.0, panel.y + 150.0))
    renderer.render_frame(app)
    body.panel_layer = panel.layer.not_nil!.id
    app.handle_mouse_move(CrymbleUI::Vec2.new(right - 40.0, panel.y + 150.0)) # narrower than 380: the relayout adds it
    CrymbleUI::LayerRenderer.reset_frame_counters
    renderer.render_frame(app)
    body.added.should be_true # instrument: the relayout added the ScrollView
    body.added_before_pass.should be_true
    app.handle_mouse_up(CrymbleUI::Vec2.new(right - 40.0, panel.y + 150.0))
  end
end

# A column that counts its content layouts (a panel's relayout lays it out again)
private class FlLayoutCount < CrymbleUI::VStack
  getter layouts = 0

  def initialize
    super(spacing: 4.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @layouts += 1
    super
  end
end

describe "an owner flushes only with work pending" do
  # RED on main: the pending work's flush runs inside the pass. Its wrong-skip side: an idle matrix (no scroll since
  # its last flush) with a pending cell update / fit / ink still flushes and paints it. Pixels green on main.
  it "a pending cell update on an idle matrix still flushes and paints" do
    fx = Vmd.build
    red = CrymbleUI::Color.new(230, 20, 20, 255)
    ledger = Vmd.frame(fx) { fx.adapter.write(2, 3, red) }
    ledger["swallowed"].should eq 0
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), where # green on main
    Vmd.flushed_before_gate!(ledger)
  end

  it "a pending fit on an idle matrix still flushes and paints" do
    fx = Vmd.build
    fx.matrix.auto_size = true
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.take_flushes
    w0 = fx.matrix.get_col_width(1)
    ledger = Vmd.frame(fx) { fx.matrix.fit_cell_to_content(2, 1, w0 + 60.0, 18.0, 1) } # an edit's content grew
    fx.matrix.get_col_width(1).should_not eq w0 # instrument: the fit changed the column
    ledger["swallowed"].should eq 0
    d, where = Vmd.rerender_diff(fx)
    d.should eq(0), where # green on main
    Vmd.flushed_before_gate!(ledger)
  end

  # GUARD (green on main): owners whose flush finds nothing to do run no work - beside a caret blinking and a hover in
  # another panel, an idle matrix runs no adapter start_frame (no change-animation scan) and neither panel re-lays its
  # content out; a resize drag on the matrix's panel then does, once a frame (the positive control)
  it "an owner whose flush finds nothing to do runs no work" do
    window = CrymbleUI::Window.new("Idle", Vmd::W, Vmd::H)
    grid_panel = CrymbleUI::WindowPanel.new("Grid", 10.0, 10.0, 360.0, 300.0, id: "pg")
    grid_col = FlLayoutCount.new
    adapter = Vmd::Adapter.new(60, 12)
    grid_col.add_child(Vmd::Matrix.new(adapter, id: "m"))
    grid_panel.add_child(grid_col)
    side = CrymbleUI::WindowPanel.new("Side", 400.0, 10.0, 280.0, 300.0, id: "ps")
    side_col = FlLayoutCount.new
    ti = CrymbleUI::TextInput.new(value: "caret here", id: "ti")
    b1 = CrymbleUI::Button.new("Hover A") { }
    b2 = CrymbleUI::Button.new("Hover B") { }
    [ti, b1, b2].each { |w| side_col.add_child(w) }
    side.add_child(side_col)
    window.add_child(grid_panel)
    window.add_child(side)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
    renderer.settle_rendering(app)
    CrymbleUI::Widget.focus_manager.focus(ti)
    renderer.settle_rendering(app)
    pa, pb = b1.absolute_bounds, b2.absolute_bounds
    starts, grid_layouts, side_layouts = adapter.start_frames, grid_col.layouts, side_col.layouts
    carets = Set(Bool).new
    40.times do |i|
      CrymbleUI::Clock.advance(16.milliseconds)
      CrymbleUI::Widget.scheduler.run_expired_timers
      p = i.even? ? pa : pb
      app.handle_mouse_move(CrymbleUI::Vec2.new(p.x + 5.0, p.y + 5.0))
      renderer.render_frame(app)
      carets << ti.cursor_visible
    end
    carets.size.should eq 2 # instrument: the caret blinked elsewhere
    adapter.start_frames.should eq starts
    grid_col.layouts.should eq grid_layouts
    side_col.layouts.should eq side_layouts
    # the positive control: a resize drag on the grid's panel re-lays its content out in each frame
    CrymbleUI::Widget.focus_manager.clear_focus
    right = grid_panel.x + grid_panel.width
    app.handle_mouse_down(CrymbleUI::Vec2.new(right - 4.0, grid_panel.y + 150.0))
    renderer.render_frame(app)
    [-20.0, -40.0, -60.0].each do |dx|
      before = grid_col.layouts
      app.handle_mouse_move(CrymbleUI::Vec2.new(right + dx, grid_panel.y + 150.0))
      renderer.render_frame(app)
      grid_col.layouts.should be > before
    end
    app.handle_mouse_up(CrymbleUI::Vec2.new(right - 60.0, grid_panel.y + 150.0))
  end

  it "pending held ink on an idle matrix (a cell's ink moved by a resize of its row) still flushes and paints" do
    renderer, app, m = fl_ink_matrix(true)
    probe = m.as(Vmd::Matrix)
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, m.placed_row_start(5) - m.placed_row_start(1) + 12.0) # row 5 cut by the band
    renderer.settle_rendering(app)
    probe.take_flushes
    ink0 = CrymbleUI::VirtualMatrix.ink_changes
    m.row_height(5, m.get_row_height(5) + 7.0)
    CrymbleUI::LayerRenderer.reset_frame_counters
    renderer.render_frame(app)
    flushes = probe.take_flushes
    renderer.settle_rendering(app)
    (CrymbleUI::VirtualMatrix.ink_changes - ink0).should be > 0 # instrument: the ink rule moved held ink
    fl_repaint_diff(renderer, app, m).should eq 0 # green on main
    fl_before_gate!(flushes, "the matrix")
  end
end
