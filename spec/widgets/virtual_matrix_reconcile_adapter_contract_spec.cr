require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# The MatrixAdapter invalidation contract at reconcile.
#
# Two exact rules replace the old dims-equality clear heuristic in copy_state_from:
#   1. CLEAR is governed by adapter IDENTITY + the announce contract: a swapped-in adapter
#      instance always clears every VM layer (it has no announce history — deliberate
#      heuristic default); a same-instance structural change must have been ANNOUNCED via
#      invalidate_all! before the rebuild — an unannounced dims drift is a contract
#      violation (raises under -Dverify_bounds; release: STDERR warning + self-heal
#      through the pending-invalidation flush).
#   2. The SIZE-CARRY (user drag-resize state) stays dims-gated and identity-INDEPENDENT —
#      exactly the pre-contract semantics. It is UX-state preservation, not the invariant's
#      guard; fresh-adapter-per-build apps (DSL matrix sugar, DirBrowser) keep their
#      resize state while still getting the correctness clear.
#
# The reconcile canary sees DIMS-drifting violations only: a same-dims structural change
# (the consumer's ghost-separator class — merged spans splitting at constant grid size) is
# invisible at reconcile time. That protection is the announce itself plus the consumer's
# cache-validation scenario.
#
# Oracles: content-layer clear_rev (the clear was requested) + backend identity + the buffer's PIXELS: a poison
# colour planted on a lattice over the whole retained buffer must be gone after a clear (every pixel repainted, the
# gutters too, which no cell paints) and still there after a rebuild that keeps the buffer. Pixels, not
# TestRenderBackend#clear_count: a layer that repaints damage clears its whole buffer as one damage rect
# (clear_region), not by a whole-surface clear - the claim is that nothing the old adapter painted survives, however
# the buffer is wiped. Sticky layers are NOT used as oracles here: perform_layout clears them unconditionally on
# every layout, so they are green noise for these cases.

private class ContractAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  property row_count_val : Int32
  property col_count_val : Int32
  property merged = false # rows 2-3 of column 3 as one cell - case (g) splits it

  def initialize(@row_count_val : Int32, @col_count_val : Int32)
  end

  def row_count : Int32
    @row_count_val
  end

  def col_count : Int32
    @col_count_val
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    TestVisibleCell.new("R#{row}C#{col}")
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    return { {2, 3}, {3, 3} } if @merged && col == 3 && (row == 2 || row == 3)
    { {row, col}, {row, col} }
  end
end

# The held-adapter model: ONE adapter instance kept across rebuilds.
private class ContractHeldAdapterApp < CrymbleUI::App
  getter held_adapter : ContractAdapter = ContractAdapter.new(30, 12)

  def build : CrymbleUI::Widget
    CrymbleUI::VirtualMatrix.new(@held_adapter, id: "contract_grid")
  end
end

# The DSL-sugar/DirBrowser model: a NEW adapter instance on every build.
private class ContractFreshAdapterApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VirtualMatrix.new(ContractAdapter.new(30, 12), id: "contract_grid")
  end
end

# Ruler-strip drag geometry (same derivation as virtual_matrix_resize_spec, private to
# this file): col border n sits at ruler_col_width + col_width_pixels * (n+1).
private CONTRACT_COL_BORDER_0 = 40.0 + 103.0

private def contract_setup(app : CrymbleUI::App)
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 400)
  app.build_tree
  renderer.settle_rendering(app)
  matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
  {renderer, matrix}
end

private def content_backend(matrix : CrymbleUI::VirtualMatrix) : CrymbleUI::Testing::TestRenderBackend
  matrix.content_layer.not_nil!.backend.as(CrymbleUI::Testing::TestRenderBackend)
end

# A colour no cell paints, planted in the retained content buffer: what survives a pass was not repainted by it
private CONTRACT_POISON = CrymbleUI::Color.new(251, 3, 247, 255)

# Plants CONTRACT_POISON every 24 px over the whole content buffer (cells, gutters and margin alike); the points
private def plant_poison(matrix : CrymbleUI::VirtualMatrix) : Array({Int32, Int32})
  backend = content_backend(matrix)
  points = [] of {Int32, Int32}
  (0...backend.height).step(24) { |y| (0...backend.width).step(24) { |x| points << {x, y} } }
  points.each { |(x, y)| backend.set_pixel(x, y, CONTRACT_POISON) }
  points.size.should be > 100 # instrument: the lattice covers the buffer
  points
end

# How many planted points still show the poison
private def poisoned(matrix : CrymbleUI::VirtualMatrix, points : Array({Int32, Int32})) : Int32
  backend = content_backend(matrix)
  points.count { |(x, y)| backend.get_pixel(x, y) == CONTRACT_POISON }
end

# The planted points no active cell covers (gutters, margin): only a clear repaints them - a cell repaints its own rect
private def uncovered(matrix : CrymbleUI::VirtualMatrix, points : Array({Int32, Int32})) : Array({Int32, Int32})
  layer = matrix.content_layer.not_nil!
  rects = matrix.active_cells.values.map do |cell|
    b = cell.absolute_bounds
    CrymbleUI::Rect.new(b.x - layer.bounds.x - layer.buffer_origin.x, b.y - layer.bounds.y - layer.buffer_origin.y,
      b.width, b.height)
  end
  points.reject { |(x, y)| rects.any? { |r| x + 0.5 >= r.x && x + 0.5 < r.right && y + 0.5 >= r.y && y + 0.5 < r.bottom } }
end

# The content-buffer pixels of the gutter band below `cell`, `from` px under its top and grid_spacing tall,
# sampled every 4px across. A sample outside the buffer is dropped, so the caller's size check sees it.
private def band_pixels(matrix : CrymbleUI::VirtualMatrix, cell : CrymbleUI::Widget, from : Float64) : Array(CrymbleUI::Color)
  layer = matrix.content_layer.not_nil!
  backend = content_backend(matrix)
  out = [] of CrymbleUI::Color
  top = cell.absolute_bounds.y + from
  (0...matrix.grid_spacing).each do |dy|
    x = cell.absolute_bounds.x + 2.0
    while x <= cell.absolute_bounds.x + cell.bounds.width - 2.0
      bx = (x - layer.bounds.x - layer.buffer_origin.x).to_i
      by = (top + dy - layer.bounds.y - layer.buffer_origin.y).to_i
      backend.get_pixel(bx, by).try { |px| out << px }
      x += 4.0
    end
  end
  out
end

# This file provokes the contract violation on purpose and asserts the SELF-HEAL, not the message.
# Silenced here only, so a genuine violation in another spec still shows up.
describe "VirtualMatrix reconcile adapter contract" do
  before_each { CrymbleUI::Widget.enable_warnings = false }
  after_each { CrymbleUI::Widget.enable_warnings = true }

  # (a) A swapped-in adapter has no announce history: the buffer's pixels were painted
  # under an adapter this instance knows nothing about — they must be cleared even when
  # the grid DIMENSIONS happen to match (the old heuristic's blind spot).
  it "(a) adapter swap with equal dims clears the content buffer" do
    app = ContractFreshAdapterApp.new
    renderer, matrix = contract_setup(app)
    layer = matrix.content_layer.not_nil!
    backend = content_backend(matrix)
    rev_before = layer.clear_rev
    points = plant_poison(matrix)

    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    new_layer = new_matrix.content_layer.not_nil!
    # Same content size → the carried layer keeps its backend; the oracle counts on it.
    content_backend(new_matrix).should be backend
    new_layer.clear_rev.should be > rev_before
    poisoned(new_matrix, points).should eq 0 # every pixel of the retained buffer repainted (control: (d) keeps all)
  end

  # (b) An announced same-instance structural change is the contract kept — it must never
  # trip the violation path, in either legal ordering.
  it "(b1) same-instance announced dims change, rebuild before the flush frame" do
    app = ContractHeldAdapterApp.new
    renderer, matrix = contract_setup(app)
    matrix.cols.should eq 12

    app.held_adapter.col_count_val = 11
    app.held_adapter.invalidate_all!
    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    new_matrix.cols.should eq 11
  end

  it "(b2) same-instance announced dims change, flushed frame before the rebuild" do
    app = ContractHeldAdapterApp.new
    renderer, matrix = contract_setup(app)

    app.held_adapter.col_count_val = 10
    app.held_adapter.invalidate_all!
    renderer.settle_rendering(app) # flush consumes the announce, re-reads dims on the old instance

    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    new_matrix.cols.should eq 10
  end

  # (c) An UNANNOUNCED same-instance dims change is the contract broken.
  {% if flag?(:verify_bounds) %}
  it "(c) unannounced same-instance dims change raises under -Dverify_bounds" do
    app = ContractHeldAdapterApp.new
    renderer, matrix = contract_setup(app)

    app.held_adapter.col_count_val = 10 # no invalidate_all! — the violation
    expect_raises(Exception, /invalidate_all!/) do
      app.rebuild
    end
    # The raise left the half-built new tree holding the layers its reconcile carried over, a tree no app holds - and
    # the app's tree (the old one) still names them: the census flags them (rightly; a rebuild is not transactional).
    # The violation is the point here, so the spec starts the app afresh: the old tree leaves, its layers with it.
    app.build_tree
    renderer.settle_rendering(app)
  end
  {% else %}
  it "(c) unannounced same-instance dims change self-heals in release" do
    app = ContractHeldAdapterApp.new
    renderer, matrix = contract_setup(app)
    backend = content_backend(matrix)
    rev_before = matrix.content_layer.not_nil!.clear_rev
    points = plant_poison(matrix)

    app.held_adapter.col_count_val = 10 # no invalidate_all! — the violation
    app.rebuild
    # Rendering after the rebuild is the crash guard: a stale-length size-carry would
    # raise IndexError in the layout/render walk below.
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    new_matrix.cols.should eq 10
    # Oracle self-validation: the carried layer must keep its backend (both configs
    # overflow the viewport → same content-area size), else the poison would be read off a new buffer.
    content_backend(new_matrix).should be backend
    new_matrix.content_layer.not_nil!.clear_rev.should be > rev_before
    poisoned(new_matrix, points).should eq 0 # degraded through the flush → the whole buffer repaired
  end
  {% end %}

  # (d) The cheap-rebuild property: a no-change rebuild on a held adapter keeps the buffer.
  it "(d) same-instance no-change rebuild keeps the content buffer" do
    app = ContractHeldAdapterApp.new
    renderer, matrix = contract_setup(app)
    layer = matrix.content_layer.not_nil!
    backend = content_backend(matrix)
    rev_before = layer.clear_rev
    # Not under -Dcache_validation: a poison that survives IS a buffer that differs from its cells, which the
    # validator reports by design
    {% unless flag?(:cache_validation) %} points = plant_poison(matrix) {% end %}

    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    content_backend(new_matrix).should be backend
    new_matrix.content_layer.not_nil!.clear_rev.should eq rev_before
    {% unless flag?(:cache_validation) %}
      # The positive control of the poison oracle: a rebuild that keeps the buffer repaints none of what no cell covers
      # (cells may repaint their own rects - measured on the texture path, since removed: 680 of 1025 points, all in
      # cells)
      gaps = uncovered(new_matrix, points)
      gaps.size.should be > 50 # instrument: the lattice reaches the gutters and margin
      poisoned(new_matrix, gaps).should eq gaps.size
    {% end %}
  end

  # (e) Fresh-adapter-per-build consumers: the clear fires on every rebuild (rule 1) AND
  # the dims-gated size-carry still preserves their drag-resize state (rule 2) — the two
  # axes are independent.
  it "(e) fresh-adapter rebuild clears the buffer and keeps carried column widths" do
    app = ContractFreshAdapterApp.new
    renderer, matrix = contract_setup(app)

    app.handle_mouse_down(CrymbleUI::Vec2.new(CONTRACT_COL_BORDER_0, 10.0))
    app.handle_mouse_move(CrymbleUI::Vec2.new(CONTRACT_COL_BORDER_0 + 40.0, 10.0))
    renderer.render_frame(app)
    app.handle_mouse_up(CrymbleUI::Vec2.new(CONTRACT_COL_BORDER_0 + 40.0, 10.0))
    renderer.render_frame(app)

    matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    pos_after_resize = matrix.cell_screen_position(0, 1).x
    backend = content_backend(matrix)
    points = plant_poison(matrix)

    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    new_matrix.cell_screen_position(0, 1).x.should eq pos_after_resize
    content_backend(new_matrix).should be backend # oracle self-validation: the SAME retained buffer
    poisoned(new_matrix, points).should eq 0      # the clear: every pixel of it repainted
  end

  # (f) The mid-drag carry: a rebuild landing between mouse_down and mouse_up must keep
  # the in-flight width (adapter-side persistence only happens at mouse_up).

  it "(f) mid-drag rebuild keeps the in-flight column width" do
    app = ContractHeldAdapterApp.new
    renderer, matrix = contract_setup(app)

    app.handle_mouse_down(CrymbleUI::Vec2.new(CONTRACT_COL_BORDER_0, 10.0))
    app.handle_mouse_move(CrymbleUI::Vec2.new(CONTRACT_COL_BORDER_0 + 40.0, 10.0))
    renderer.render_frame(app)

    matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    pos_mid_drag = matrix.cell_screen_position(0, 1).x

    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    new_matrix.cell_screen_position(0, 1).x.should eq pos_mid_drag

    app.handle_mouse_up(CrymbleUI::Vec2.new(CONTRACT_COL_BORDER_0 + 40.0, 10.0))
  end

  # (g) The supported path for a structural change that keeps the row and column COUNT: a 2-row merge
  # splits into two rows, ANNOUNCED before the rebuild - in either legal ordering. The split vacates
  # the gutter band between the two rows (cells sit at pitch minus grid_spacing); the announce is what
  # repaints it (it marks the matrix for layout, so the carried layer takes a full-render clear, and its
  # flush clears every VM layer - either route alone suffices). Unannounced, the band keeps the old
  # cell's fill - measured 75 of 75 pixels: the contract violation's consequence, which is why the
  # contract says announce. RED: the adapter's invalidate_all! as a no-op fails both orderings (75).
  {% for order in [{"g1", false, "rebuild"}, {"g2", true, "flushed frame"}] %}
  it "({{order[0].id}}) an announced same-count un-merge repaints the vacated gutter band, {{order[2].id}} first" do
    app = ContractHeldAdapterApp.new
    app.held_adapter.merged = true
    renderer, matrix = contract_setup(app)
    backend = content_backend(matrix)
    background = matrix.content_layer.not_nil!.background_color
    # Precondition: rows 2-3 are one cell, and the band that will be vacated is painted with its fill.
    merged = matrix.active_cells[{2, 3}]
    single = (merged.bounds.height + matrix.grid_spacing) / 2 - matrix.grid_spacing # one row's cell: the band starts there
    painted = band_pixels(matrix, merged, single)
    painted.size.should be >= 60 # every sampled pixel lies in the buffer - measured: 75
    painted.count { |px| px != background }.should eq painted.size

    app.held_adapter.merged = false
    app.held_adapter.invalidate_all!
    renderer.settle_rendering(app) if {{order[1]}}
    app.rebuild
    renderer.settle_rendering(app)

    new_matrix = app.find("contract_grid").as(CrymbleUI::VirtualMatrix)
    content_backend(new_matrix).should be backend # oracle self-validation: the SAME retained buffer
    top = new_matrix.active_cells[{2, 3}]
    band = band_pixels(new_matrix, top, top.bounds.height)
    band.size.should eq painted.size # the same band, all of it inside the buffer
    band.count { |px| px != background }.should eq 0
  end
  {% end %}
end
