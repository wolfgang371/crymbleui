require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# A CELL THAT LEAVES THE GRID TAKES ITS PIXELS WITH IT. detach_cell leaves a departing cell's rect as it was in the
# content layer's buffer (f44b7a1a assumed a removed cell is outside the view). With an out-of-order scroll_order a
# column is culled while still inside the buffer, and its ink stays there under the sticky band.
#
# These examples read the content layer BUFFER on purpose, not the window: the stale strip is a divergence that no
# API route exposes today (every route measured that uncovers it either clears the layer or moves the strip with the
# band edge), so the buffer is the only place it shows. The buffer must equal what its cells say.
#
# Every point and colour is derived here from laid-out cell rects, the layer's buffer_origin and the fixture's own
# colours - never a pinned pixel.

# 7 rows x 13 cols, sticky row 0 and column 0 (last in scroll order), an out-of-order column scroll order, and the
# merges of the task board (all in the sticky bands). The fixture of scroll_roundtrip_pixel_spec.
class VccTaskBoardAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  MERGES = [{ {0, 1}, {0, 4} }, { {0, 5}, {0, 8} }, { {0, 9}, {0, 12} },
            { {1, 0}, {2, 0} }, { {3, 0}, {4, 0} }, { {5, 0}, {6, 0} }]

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    VccBox.new(vcc_colour(row, col))
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {[1, 2, 3, 4, 5, 6, 0], [2, 3, 4, 1, 6, 7, 8, 5, 10, 11, 12, 9, 0]}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    MERGES.each { |tl, br| return {tl, br} if row >= tl[0] && row <= br[0] && col >= tl[1] && col <= br[1] }
    { {row, col}, {row, col} }
  end
end

# 8 rows x 20 cols in natural order, sticky row 0 and column 0, and ONE merged content cell (2,2)-(2,6). It hands
# back the widget it made before (an adapter that keeps its cell widgets), so the merged cell's widget is detached
# and handed straight back when its dynamic handle migrates behind the sticky column.
class VccReuseAdapter
  include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

  MERGE = { {2, 2}, {2, 6} }
  getter made = {} of {Int32, Int32} => CrymbleUI::Widget

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @made[{row, col}] ||= VccBox.new(vcc_colour(row, col))
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    {(1...8).to_a + [0], (1...20).to_a + [0]}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    tl, br = MERGE
    return MERGE if row >= tl[0] && row <= br[0] && col >= tl[1] && col <= br[1]
    { {row, col}, {row, col} }
  end
end

# Fills its cell with one colour.
private class VccBox < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder
  getter bg_color : CrymbleUI::Color

  def initialize(@bg_color : CrymbleUI::Color)
    super(id: nil)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints, position)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @bg_color) }
  end
end

# A unique colour per cell, away from 0 and 255 (so never a white, grey or black background).
private def vcc_colour(row : Int32, col : Int32) : CrymbleUI::Color
  CrymbleUI::Color.new(((row * 37 + col * 73 + 50) % 200 + 30), ((row * 59 + col * 41 + 80) % 200 + 30),
    ((row * 83 + col * 17 + 110) % 200 + 30), 255)
end

class VccApp < CrymbleUI::App
  def initialize(&@make : -> CrymbleUI::Widget)
    super()
  end

  def build : CrymbleUI::Widget
    @make.call
  end
end

private alias VccCell = {rect: CrymbleUI::Rect, colour: CrymbleUI::Color}

private def vcc_matrix(adapter) : CrymbleUI::VirtualMatrix
  vm = CrymbleUI::VirtualMatrix.new(adapter, id: "vcc_grid")
  vm.col_width(0, 4.0)
  vm.row_height(0, 1.5)
  vm
end

private def vcc_content_layer(vm : CrymbleUI::VirtualMatrix) : {CrymbleUI::Layer, CrymbleUI::Testing::TestRenderBackend}
  layer = vm.content_layer.not_nil!
  layer.viewport_cache.should be_true # instrument: the buffer is a viewport cache, addressed by buffer_origin
  {layer, layer.backend.not_nil!.as(CrymbleUI::Testing::TestRenderBackend)}
end

# The active cells painted into the content layer: key => laid-out rect (content space) and fixture colour.
private def vcc_content_cells(vm : CrymbleUI::VirtualMatrix) : Hash({Int32, Int32}, VccCell)
  layer = vm.content_layer.not_nil!
  cells = {} of {Int32, Int32} => VccCell
  vm.active_cells.each do |key, widget|
    next unless widget.render_layer.same?(layer)
    next unless box = widget.as?(VccBox)
    cells[key] = {rect: widget.bounds, colour: box.bg_color}
  end
  cells
end

# The buffer pixels of `rect` (content space: buffer = content - buffer_origin), whole pixels inside both the rect and
# the buffer, minus those an active content cell other than `except` covers (their colour is theirs to show).
private def vcc_each_buffer_pixel(vm : CrymbleUI::VirtualMatrix, rect : CrymbleUI::Rect, except : {Int32, Int32}? = nil, &)
  layer, buffer = vcc_content_layer(vm)
  ox = layer.buffer_origin.x.to_i
  oy = layer.buffer_origin.y.to_i
  covers = vcc_content_cells(vm).reject { |key, _| key == except }.values.map(&.[:rect])
  x0 = {rect.x.ceil.to_i, ox}.max
  x1 = {(rect.x + rect.width).floor.to_i, ox + buffer.width}.min
  y0 = {rect.y.ceil.to_i, oy}.max
  y1 = {(rect.y + rect.height).floor.to_i, oy + buffer.height}.min
  (y0...y1).each do |cy|
    (x0...x1).each do |cx|
      next if covers.any? { |r| cx >= r.x && cx < r.x + r.width && cy >= r.y && cy < r.y + r.height }
      yield cx, cy, buffer.get_pixel(cx - ox, cy - oy)
    end
  end
end

# How many of a cell's buffer pixels (as above) show `colour`, of how many looked at, and the first such point.
private def vcc_count(vm : CrymbleUI::VirtualMatrix, rect : CrymbleUI::Rect, colour : CrymbleUI::Color,
                      except : {Int32, Int32}? = nil) : {Int32, Int32, {Int32, Int32}?}
  hits = 0
  seen = 0
  first = nil
  vcc_each_buffer_pixel(vm, rect, except) do |cx, cy, pixel|
    seen += 1
    if pixel == colour
      hits += 1
      first ||= {cx, cy}
    end
  end
  {hits, seen, first}
end

# One shift-wheel step over the grid, recording which content cells left (and what they were) and which came back.
private def vcc_wheel(app : CrymbleUI::App, vm : CrymbleUI::VirtualMatrix, point : CrymbleUI::Vec2, dy : Float64,
                      departed : Hash({Int32, Int32}, VccCell)) : Array({Int32, Int32})
  before = vcc_content_cells(vm)
  app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, dy), point, shift: true)
  after = vcc_content_cells(vm)
  left = before.keys.reject { |key| after.has_key?(key) }
  left.each { |key| departed[key] = before[key] }
  after.each_key { |key| departed.delete(key) }
  left
end

# The departed cells whose rect still lies (partly) in the buffer, uncovered by an active cell.
private def vcc_in_buffer(vm : CrymbleUI::VirtualMatrix, departed : Hash({Int32, Int32}, VccCell)) : Hash({Int32, Int32}, VccCell)
  departed.select { |_, cell| vcc_count(vm, cell[:rect], cell[:colour])[1] > 0 }
end

# The active content cell in the same row nearest to `rect` (left or right), with pixels in the buffer.
private def vcc_neighbour(vm : CrymbleUI::VirtualMatrix, rect : CrymbleUI::Rect) : {Int32, Int32}?
  vcc_content_cells(vm)
    .select { |key, cell| cell[:rect].y == rect.y && vcc_count(vm, cell[:rect], cell[:colour], except: key)[1] > 0 }
    .min_by? { |_, cell| {(cell[:rect].x - (rect.x + rect.width)).abs, (rect.x - (cell[:rect].x + cell[:rect].width)).abs}.min }
    .try(&.first)
end

# Where a drag-resize grabs column `col`: its far border in the column ruler, in window coordinates.
private def vcc_col_border(vm : CrymbleUI::VirtualMatrix, col : Int32) : CrymbleUI::Vec2
  x, pitch = vm.painted_col(col)
  CrymbleUI::Vec2.new(vm.absolute_bounds.x + x + pitch, vm.absolute_bounds.y + vm.ruler_row_height_pixels / 2)
end

# The active content cells with pixels of their own in the buffer (uncovered by another active cell).
private def vcc_cells_in_buffer(vm : CrymbleUI::VirtualMatrix) : Hash({Int32, Int32}, VccCell)
  vcc_content_cells(vm).select { |key, cell| vcc_count(vm, cell[:rect], cell[:colour], except: key)[1] > 0 }
end

# The active content cells missing their own colour in some of their buffer pixels: key => {shown, seen}.
private def vcc_holes(vm : CrymbleUI::VirtualMatrix) : Hash({Int32, Int32}, {Int32, Int32})
  holes = {} of {Int32, Int32} => {Int32, Int32}
  vcc_content_cells(vm).each do |key, cell|
    shown, seen, _ = vcc_count(vm, cell[:rect], cell[:colour], except: key)
    holes[key] = {shown, seen} if shown < seen
  end
  holes
end

# The resize shift the drag left for the next frame to consume: the whole pixels the resized line's leading edge
# moved since the last frame (VirtualMatrix#@resize_pending_shift_px, drained once per frame by update_visible_cells).
# The instrument that a frame IS a resize-shift frame, whatever then moves the pixels past the line (a buffer
# translate, a move, or the repaint of the moved cells): nonzero before the frame, 0 after it.
private def vcc_pending_shift(vm : CrymbleUI::VirtualMatrix) : Int32
  vm.@resize_pending_shift_px
end

# The task-board grid at 700x150, settled, with column `col`'s ruler border pressed (and the press settled: a press
# clears the content layer in its frame).
private def vcc_pressed_border(col : Int32, wheel_steps : Int32 = 0)
  vm = vcc_matrix(VccTaskBoardAdapter.new)
  app = VccApp.new { vm }
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(700, 150)
  renderer.settle_rendering(app)
  point = CrymbleUI::Vec2.new(350.0, 75.0)
  wheel_steps.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), point, shift: true); renderer.render_frame(app) }
  renderer.settle_rendering(app)
  grab = vcc_col_border(vm, col)
  renderer.mouse_down(grab.x, grab.y)
  renderer.settle_rendering(app)
  {app, renderer, vm, grab}
end

# The roundtrip state: 22 wheel steps right, 5 back (scroll 510), one frame per step - the scenario of the 6
# cache-validation failures. Returns the departed cells still in the buffer.
private def vcc_roundtrip : {VccApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::VirtualMatrix, Hash({Int32, Int32}, VccCell)}
  vm = vcc_matrix(VccTaskBoardAdapter.new)
  app = VccApp.new { vm }
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(700, 150)
  renderer.settle_rendering(app)
  point = CrymbleUI::Vec2.new(350.0, 75.0)
  departed = {} of {Int32, Int32} => VccCell
  22.times { vcc_wheel(app, vm, point, -1.0, departed); renderer.render_frame(app) }
  5.times { vcc_wheel(app, vm, point, 1.0, departed); renderer.render_frame(app) }
  (vm.scroll_offset.x > 0.0).should be_true # instrument: the grid is scrolled
  renderer.exceptions_caught.should eq(0)
  {app, renderer, vm, vcc_in_buffer(vm, departed)}
end

describe "VirtualMatrix: a departing cell's pixels are cleared from the content buffer" do
  # (a) detach_cell leaves the rect as it was, so the buffer still holds the departed cell's colour.
  it "clears a departed cell's rect in the content buffer to the layer background after a roundtrip scroll" do
    _, _, vm, stale = vcc_roundtrip
    layer, _ = vcc_content_layer(vm)
    background = layer.background_color
    stale.empty?.should be_false # instrument: a departed cell's rect still lies in the buffer
    stale.each do |key, cell|
      cell[:colour].should_not eq(background) # a leftover can be told apart from a cleared rect
      vm.active_cells.has_key?(key).should be_false
      inked, seen, first = vcc_count(vm, cell[:rect], cell[:colour])
      cleared, _, _ = vcc_count(vm, cell[:rect], background)
      inked.should eq(0), "departed cell #{key} (content rect #{cell[:rect]}) still shows its colour in #{inked} " \
                          "of #{seen} buffer pixels, first at content #{first}"
      cleared.should eq(seen), "departed cell #{key}: only #{cleared} of #{seen} buffer pixels are the layer background"
    end
  end

  # (b) Control: the clear stops at the departed cell; its active neighbour keeps every pixel of its own colour.
  it "keeps the colour of the departed cell's active neighbour in the content buffer" do
    _, _, vm, stale = vcc_roundtrip
    layer, _ = vcc_content_layer(vm)
    stale.empty?.should be_false # instrument
    checked = 0
    stale.each_value do |cell|
      next unless key = vcc_neighbour(vm, cell[:rect])
      neighbour = vcc_content_cells(vm)[key]
      neighbour[:colour].should_not eq(layer.background_color)
      shown, seen, _ = vcc_count(vm, neighbour[:rect], neighbour[:colour], except: key)
      shown.should eq(seen), "active neighbour #{key} keeps its colour in only #{shown} of #{seen} buffer pixels"
      checked += 1
    end
    checked.should be > 0 # instrument: some departed cell has an active neighbour in the buffer
  end

  # (d) A deferred clear with a moved owner: a cell departs on a wheel event, then the panel holding the grid is
  # dragged by its title bar, and only then are frames rendered. The departed rect must be cleared where its ink is
  # (content space), not where its absolute bounds were before the owner moved; the neighbour keeps its colour.
  it "clears a departed cell's rect when the owning panel is dragged before the next frame" do
    renderer = CrymbleUI::Testing::TestRenderer.new(820, 420)
    vm = vcc_matrix(VccTaskBoardAdapter.new)
    panel = CrymbleUI::WindowPanel.new("P", 40.0, 30.0, 720.0, 230.0, id: "vcc_panel")
    window = CrymbleUI::Window.new("W", 820, 420)
    panel.add_child(vm)
    window.add_child(panel)
    app = VccApp.new { window }
    app.build_tree
    renderer.settle_rendering(app)
    # The title bar is pressed and the press settled BEFORE the scroll (a press clears the grid's content layer in
    # its frame, which would wipe the ink this example is about); the wheel turns while the button is held.
    grab = CrymbleUI::Vec2.new(panel.bounds.x + 60.0, panel.bounds.y + 10.0)
    renderer.mouse_down(grab.x, grab.y)
    renderer.settle_rendering(app)

    point = vm.absolute_bounds.center
    departed = {} of {Int32, Int32} => VccCell
    pending = {} of {Int32, Int32} => VccCell
    ([-1.0] * 22 + [1.0] * 22).each do |dy|
      left = vcc_wheel(app, vm, point, dy, departed)
      # the cells that left on THIS event with ink still in the buffer, before any frame clears or paints there
      pending = vcc_in_buffer(vm, departed.select { |key, _| left.includes?(key) })
        .select { |_, cell| vcc_count(vm, cell[:rect], cell[:colour])[0] > 0 }
      break unless pending.empty?
      renderer.render_frame(app)
    end
    pending.empty?.should be_false # instrument: a wheel event detached a cell whose ink is in the buffer

    # The owner moves before the next frame: the held title bar is dragged, then released.
    layer, buffer = vcc_content_layer(vm)
    clears = buffer.clear_count
    start = panel.bounds.position
    drag = CrymbleUI::Vec2.new(30.0, 25.0)
    renderer.mouse_move(grab.x + drag.x / 2, grab.y + drag.y / 2)
    renderer.mouse_move(grab.x + drag.x, grab.y + drag.y)
    renderer.render_frame(app)
    renderer.mouse_up(grab.x + drag.x, grab.y + drag.y)
    renderer.render_frame(app)
    renderer.settle_rendering(app)
    (panel.bounds.position - start).should eq(drag) # instrument: the owner moved
    buffer.clear_count.should eq(clears)            # instrument: no full clear wiped the ink for us
    renderer.exceptions_caught.should eq(0)

    background = layer.background_color
    checked = 0
    pending.each do |key, cell|
      cell[:colour].should_not eq(background)
      inked, seen, first = vcc_count(vm, cell[:rect], cell[:colour])
      next if seen == 0 # its rect left the buffer meanwhile
      inked.should eq(0), "departed cell #{key} (content rect #{cell[:rect]}) still shows its colour in #{inked} " \
                          "of #{seen} buffer pixels after the panel drag, first at content #{first}"
      checked += 1
      if nkey = vcc_neighbour(vm, cell[:rect])
        neighbour = vcc_content_cells(vm)[nkey]
        shown, nseen, _ = vcc_count(vm, neighbour[:rect], neighbour[:colour], except: nkey)
        shown.should eq(nseen), "active neighbour #{nkey} keeps its colour in only #{shown} of #{nseen} buffer pixels"
      end
    end
    checked.should be > 0 # instrument: a departed rect is still in the buffer after the frames
  end

  # (e) Control for the merged handback: a merged content cell whose dynamic handle migrates is detached and handed
  # straight back by an adapter that keeps its widgets. It never left, so its pixels stay.
  it "keeps the pixels of a merged cell whose handle migrates and whose widget is handed straight back" do
    adapter = VccReuseAdapter.new
    vm = vcc_matrix(adapter)
    app = VccApp.new { vm }
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(700, 200)
    renderer.settle_rendering(app)
    merged = adapter.made[VccReuseAdapter::MERGE[0]]
    first_key = vm.active_cells.key_for(merged)
    point = CrymbleUI::Vec2.new(350.0, 100.0)
    departed = {} of {Int32, Int32} => VccCell
    15.times do
      break unless vm.active_cells.key_for?(merged) == first_key
      vcc_wheel(app, vm, point, -1.0, departed)
      renderer.render_frame(app)
    end
    vm.active_cells.key_for(merged).should_not eq(first_key) # instrument: its handle migrated
    merged.parent.should be(vm)                               # ... and the same widget came straight back
    renderer.render_frame(app)

    layer, _ = vcc_content_layer(vm)
    colour = merged.as(VccBox).bg_color
    colour.should_not eq(layer.background_color)
    shown, seen, _ = vcc_count(vm, merged.bounds, colour, except: vm.active_cells.key_for(merged))
    seen.should be > 0
    shown.should eq(seen), "handed-back merged cell keeps its colour in only #{shown} of #{seen} buffer pixels"
    renderer.exceptions_caught.should eq(0)
  end

  # A column drag-widen translates the buffer past the resized column (the resize shift) and moves the cells there
  # with it (shift_bounds), so a departing cell's ink and the span it hands to the fill must be read in the SAME
  # buffer state. The fill must never land on a live cell.

  # (h) Fill order versus the resize shift: one fast drag move (a single frame) widens column 1 so far that a cell
  # past it, partly in the buffer's right margin, leaves the destruction region. It departs in the flush, BEFORE the
  # shift; its span is pre-shift. Filled AFTER the shift, that span holds the shifted-in neighbour, which is
  # slot-fresh and never repainted.
  it "keeps the shifted neighbour's colour when one drag-widen move detaches a cell past the resized column" do
    app, renderer, vm, grab = vcc_pressed_border(1)
    layer, buffer = vcc_content_layer(vm)
    background = layer.background_color
    boundary = vm.placed_col_start(2)
    inked = vcc_cells_in_buffer(vm)

    clears = buffer.clear_count
    renderer.mouse_move(grab.x + 200.0, grab.y)
    pending = vcc_pending_shift(vm)
    renderer.render_frame(app)
    delta = vm.placed_col_start(2) - boundary
    (delta > 0.0).should be_true          # instrument: the column widened
    pending.should eq(delta.round.to_i)   # instrument: the frame was a resize-shift frame by that delta...
    vcc_pending_shift(vm).should eq(0)    # ... and consumed it (whatever moved the pixels past the line)
    buffer.clear_count.should eq(clears)  # ... with no whole-buffer clear
    renderer.exceptions_caught.should eq(0)

    cells = vcc_content_cells(vm)
    departed = inked.reject { |key, _| cells.has_key?(key) }.select { |_, cell| cell[:rect].x >= boundary }
    departed.empty?.should be_false # instrument: a cell past the resized column, with ink in the buffer, left
    checked = 0
    departed.each do |key, cell|
      cell[:colour].should_not eq(background)
      shifted = CrymbleUI::Rect.new(cell[:rect].x + delta, cell[:rect].y, cell[:rect].width, cell[:rect].height)
      [cell[:rect], shifted].each do |rect|
        ink, seen, first = vcc_count(vm, rect, cell[:colour])
        ink.should eq(0), "departed cell #{key} still shows its colour in #{ink} of #{seen} buffer pixels of " \
                          "content rect #{rect}, first at content #{first}"
      end
      next unless nkey = vcc_neighbour(vm, shifted)
      neighbour = cells[nkey]
      neighbour[:colour].should_not eq(background)
      shown, seen, _ = vcc_count(vm, neighbour[:rect], neighbour[:colour], except: nkey)
      shown.should eq(seen), "shifted neighbour #{nkey} of departed cell #{key} keeps its colour in only #{shown} " \
                             "of #{seen} buffer pixels after the drag move (shift #{delta})"
      checked += 1
    end
    checked.should be > 0 # instrument: a departed cell has a live neighbour in the buffer
  end

  # (g) Spans not translated by the resize shift: a drag move pushes a margin cell (straddling the buffer's right
  # edge) just past that edge, then small steps walk it out of the destruction region. Each step shifts its ink and
  # its bounds, never the span it last painted: that span still names the strip it had in the buffer, which the shift
  # has since filled with its neighbour. The strip is wider than a step, so the fill erases live ink in whichever
  # order it runs against the shift.
  it "keeps the neighbour's colour when a drag-widen walks a margin cell off the buffer and out of the destruction region" do
    app, renderer, vm, grab = vcc_pressed_border(1)
    layer, buffer = vcc_content_layer(vm)
    background = layer.background_color
    started = vcc_cells_in_buffer(vm)
    boundary = vm.placed_col_start(2)
    buffer_right = layer.buffer_origin.x + buffer.width
    margin = started.values.select { |cell| cell[:rect].x >= boundary && cell[:rect].x + cell[:rect].width > buffer_right }
    margin.empty?.should be_false # instrument: a cell past the resized column straddles the buffer's right edge
    strip = margin.max_of { |cell| buffer_right - cell[:rect].x }
    step = 5.0
    (strip > step).should be_true # instrument: its strip in the buffer is wider than a step
    off = {} of {Int32, Int32} => VccCell # cells inked at the start, since pushed wholly past the buffer
    gone = {} of {Int32, Int32} => VccCell
    moved = 0.0
    80.times do |i|
      before = vcc_content_cells(vm)
      clears = buffer.clear_count
      moved += i == 0 ? (strip + 1.0).ceil : step
      renderer.mouse_move(grab.x + moved, grab.y)
      (vcc_pending_shift(vm) > 0).should be_true # instrument: every step is a resize-shift frame...
      renderer.render_frame(app)
      vcc_pending_shift(vm).should eq(0)         # ... which the frame consumed
      buffer.clear_count.should eq(clears)       # ... with no whole-buffer clear
      after = vcc_content_cells(vm)
      gone = off.keys.reject { |key| after.has_key?(key) }.to_h { |key| {key, before[key]} }
      break unless gone.empty?
      after.each do |key, cell|
        off[key] = cell if started.has_key?(key) && vcc_count(vm, cell[:rect], cell[:colour], except: key)[1] == 0
      end
    end
    renderer.exceptions_caught.should eq(0)
    gone.empty?.should be_false # instrument: a cell walked off the buffer, then departed in a later step

    cells = vcc_content_cells(vm)
    checked = 0
    gone.each do |key, cell|
      next unless nkey = vcc_neighbour(vm, cell[:rect])
      neighbour = cells[nkey]
      neighbour[:colour].should_not eq(background)
      shown, seen, _ = vcc_count(vm, neighbour[:rect], neighbour[:colour], except: nkey)
      shown.should eq(seen), "neighbour #{nkey} of departed cell #{key} keeps its colour in only #{shown} of " \
                             "#{seen} buffer pixels"
      checked += 1
    end
    checked.should be > 0 # instrument: a departed cell has a live neighbour in the buffer
  end

  # (g2) The same untranslated span, departing on a SCROLL: on a scrolled grid one fast drag move pushes a margin
  # cell past the buffer and the drag is released (the release clears nothing, so the cell stays active with a
  # stale span). Scrolling left takes it out of the destruction region; its stale span lands on a live neighbour,
  # and the hole stays after scrolling right again. (The full-clear variant needs a cell moved WITHOUT the resize
  # shift; no route measured does that: the col_width setter does not re-lay-out live cells.)
  it "keeps every live cell's colour when a cell a drag-widen pushed off the buffer departs on a later scroll" do
    wheel_steps = 8
    app, renderer, vm, grab = vcc_pressed_border(3, wheel_steps)
    layer, buffer = vcc_content_layer(vm)
    started = vcc_cells_in_buffer(vm)
    (vm.scroll_offset.x > 0.0).should be_true # instrument: the grid is scrolled
    clears = buffer.clear_count
    renderer.mouse_move(grab.x + 140.0, grab.y)
    (vcc_pending_shift(vm) > 0).should be_true # instrument: the move is a resize-shift frame...
    renderer.render_frame(app)
    vcc_pending_shift(vm).should eq(0)         # ... which the frame consumed
    buffer.clear_count.should eq(clears)       # ... with no whole-buffer clear
    renderer.mouse_up(grab.x + 140.0, grab.y)
    renderer.settle_rendering(app)
    buffer.clear_count.should eq(clears) # instrument: the release did not clear (a clear would take the stale ink)
    pushed = vcc_content_cells(vm).select do |key, cell|
      started.has_key?(key) && vcc_count(vm, cell[:rect], cell[:colour], except: key)[1] == 0
    end
    pushed.empty?.should be_false       # instrument: a cell inked before the drag is active, wholly past the buffer
    vcc_holes(vm).empty?.should be_true # control: no live cell has a hole after the release

    point = CrymbleUI::Vec2.new(350.0, 75.0)
    departed = {} of {Int32, Int32} => VccCell
    left_pushed = false
    wheel_steps.times do
      left = vcc_wheel(app, vm, point, 1.0, departed)
      renderer.render_frame(app)
      left_pushed ||= left.any? { |key| pushed.has_key?(key) }
      holes = vcc_holes(vm)
      holes.empty?.should be_true, "after a scroll left to #{vm.scroll_offset.x}, live cells lost their colour " \
                                   "(key => shown/seen buffer pixels): #{holes}"
    end
    left_pushed.should be_true # instrument: a pushed-off cell left the destruction region on the scroll
    wheel_steps.times { vcc_wheel(app, vm, point, -1.0, departed); renderer.render_frame(app) }
    renderer.exceptions_caught.should eq(0)
    holes = vcc_holes(vm)
    holes.empty?.should be_true, "after scrolling back to #{vm.scroll_offset.x}, live cells lost their colour " \
                                 "(key => shown/seen buffer pixels): #{holes}"
  end
end

{% if flag?(:cache_validation) %}
  # (c) A cache-validation failure recorded DURING a TestRenderer frame fails that frame's example from inside it
  # (render_frame raises ValidationError and takes those failures with it), instead of escaping from spec_helper's
  # after_each, which aborts the whole binary. Each example restores the suite gate and clears the failures in its
  # ensure, so a red one here cannot abort the run.
  describe "TestRenderer under cache validation: a failure in a frame fails the example in it" do
    it "raises ValidationError from the frame that recorded the failure, and keeps no failure afterwards" do
      gate = CrymbleUI::CacheValidation.suite_gate
      begin
        CrymbleUI::CacheValidation.suite_gate = true
        vm = vcc_matrix(VccTaskBoardAdapter.new)
        app = VccApp.new { vm }
        app.build_tree
        renderer = CrymbleUI::Testing::TestRenderer.new(700, 150)
        renderer.settle_rendering(app)
        CrymbleUI::CacheValidation.failures.empty?.should be_true # instrument: a clean start

        # A synthetic ghost: a 6x6 blot of a colour no cell has, in an exposed part of the content buffer (right of
        # the sticky column, below the sticky row), then one wheel step, so the validator compares that frame.
        layer, buffer = vcc_content_layer(vm)
        band_x = vm.ruler_col_width_pixels + vm.sticky_col_width_pixels
        band_y = vm.ruler_row_height_pixels + vm.sticky_row_height_pixels
        vx = (band_x + (layer.bounds.width - band_x) / 2).to_i
        vy = (band_y + (layer.bounds.height - band_y) / 2).to_i
        bx = vx + (layer.scroll_offset.x - layer.buffer_origin.x).to_i
        by = vy + (layer.scroll_offset.y - layer.buffer_origin.y).to_i
        blot = CrymbleUI::Color.new(255, 0, 255, 255)
        blot.should_not eq(layer.background_color)
        6.times { |dy| 6.times { |dx| buffer.set_pixel(bx + dx, by + dy, blot) } }
        app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(350.0, 75.0), shift: true)

        before = CrymbleUI::CacheValidation.failures.size
        raised = begin
          renderer.render_frame(app)
          nil
        rescue error : CrymbleUI::CacheValidation::ValidationError
          error
        end
        recorded = CrymbleUI::CacheValidation.failures.size - before
        raised.should_not be_nil, "the frame recorded #{recorded} cache-validation failure(s) but render_frame " \
                                  "did not raise ValidationError"
        CrymbleUI::CacheValidation.failures.empty?.should be_true # the raise took its failures with it

        renderer.render_frame(app) # a later frame does not raise the same failure again
      ensure
        CrymbleUI::CacheValidation.clear_failures!
        CrymbleUI::CacheValidation.suite_gate = gate
      end
    end

    it "does not raise from a frame for a failure recorded before that frame" do
      gate = CrymbleUI::CacheValidation.suite_gate
      begin
        CrymbleUI::CacheValidation.suite_gate = true
        vm = vcc_matrix(VccTaskBoardAdapter.new)
        app = VccApp.new { vm }
        app.build_tree
        renderer = CrymbleUI::Testing::TestRenderer.new(700, 150)
        renderer.settle_rendering(app)
        CrymbleUI::CacheValidation.record_failure(CrymbleUI::CacheValidation::CacheLevel::ImmediateMode,
          "vcc_outside_a_frame", 1, 1, {0, 0, 0_u32, 0_u32})
        app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(350.0, 75.0), shift: true)
        renderer.render_frame(app) # a clean frame: must not raise the failure recorded before it
        CrymbleUI::CacheValidation.failures.size.should eq(1) # left for the after_each backstop, untouched
      ensure
        CrymbleUI::CacheValidation.clear_failures!
        CrymbleUI::CacheValidation.suite_gate = gate
      end
    end
  end
{% end %}
