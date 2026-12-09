require "../../spec_helper"
require "../../support/matrix_damage_support"
require "../../../src/widgets/text_input"

# THE EDGES of a VirtualMatrix content layer on damage (arc 2b): each case's whole window against a fresh render of
# the same scroll and model. Where a case has a damage-path claim of its own (whole damage, a gate skip, a cut child's
# clip), it is asserted too and named.

private def ed_steps(fx : Vmd::Fixture, n : Int32, dx : Float64, dy : Float64) : Array(Hash(String, Int64))
  (0...n).map { Vmd.frame(fx) { fx.wheel(dx, dy) } }
end

private def ed_fresh!(fx : Vmd::Fixture, what : String) : Nil
  d, where = Vmd.fresh_diff(fx)
  d.should eq(0), "#{what}: #{where}"
end

# A cell laying its one child out wider than itself (by `over` px): the child overflows into the next cell
private class EdOverflowCell < CrymbleUI::Widget
  def initialize(@over : Float64, color : CrymbleUI::Color)
    super(id: "ocell")
    add_child(SolidColorCell.new(color).tap { |c| c.id = "obar" })
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    w = constraints.max_width.finite? ? constraints.max_width : 100.0
    h = constraints.max_height.finite? ? constraints.max_height : 20.0
    CrymbleUI::Size.new(w, h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    children.each do |c|
      c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@bounds.width + @over, @bounds.height)), CrymbleUI::Vec2.zero)
    end
  end
end

private ED_BAR = CrymbleUI::Color.new(240, 10, 200, 255)

private def ed_overflow_cell : Proc(Int32, Int32, CrymbleUI::Widget?)
  ->(row : Int32, col : Int32) { row == 3 && col == 1 ? EdOverflowCell.new(60.0, ED_BAR).as(CrymbleUI::Widget) : nil }
end

# Cells that own a layer (a ScrollView holding a swatch) and text fields
private def ed_layer_cells : Proc(Int32, Int32, CrymbleUI::Widget?)
  ->(row : Int32, col : Int32) do
    case (row + col) % 4
    when 0
      sv = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Vertical)
      sv.set_content(SolidColorCell.new(Vmd.color(row, col)))
      sv.as(CrymbleUI::Widget)
    when 1
      CrymbleUI::TextInput.new(value: "#{row}:#{col}").as(CrymbleUI::Widget)
    end
  end
end

describe "a VirtualMatrix content layer on damage: edges" do
  after_each { CrymbleUI::FontSizing.reset_zoom }

  # The empty matrix still has its content layer (instrument)
  it "0 rows: a wheel step paints what a fresh render paints" do
    fx = Vmd.build(Vmd::Spec.new(0, 8))
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed # a process-wide count: this example's
    fx.wheel(0.0, -1.0)
    fx.frame
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq swallowed
    ed_fresh!(fx, "0 rows")
    fx.matrix.content_layer.should_not be_nil
  end

  # Not a wheel step: on main a 0-column matrix's row ruler does not follow the wheel (the
  # window differs from a clear-and-rerender in the ruler band, 2286 px) - a sticky band, not the content layer.
  it "0 cols: an announced row-count change paints what a fresh render paints" do
    fx = Vmd.build(Vmd::Spec.new(40, 0))
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed # a process-wide count: this example's
    fx.adapter.rows = 60
    fx.adapter.invalidate_all!
    fx.renderer.settle_rendering(fx.app)
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq swallowed
    fx.matrix.rows.should eq 60 # instrument
    ed_fresh!(fx, "0 cols")
    fx.matrix.content_layer.should_not be_nil
  end

  it "a matrix smaller than its viewport" do
    fx = Vmd.build(Vmd::Spec.new(3, 3))
    (fx.matrix.placed_row_cum.last < fx.layer.bounds.height).should be_true # instrument: smaller
    ed_steps(fx, 3, -1.0, -1.0).sum { |s| s["swallowed"] }.should eq 0
    fx.matrix.scroll_offset.should eq CrymbleUI::Vec2.zero # instrument: nothing to scroll
    ed_fresh!(fx, "smaller")
  end

  # A wheel step at the clamped end moves nothing: no pass on either path (instrument)
  it "a wheel step at the clamped end runs no pass" do
    fx = Vmd.build
    fx.wheel(-100.0, -1000.0)
    fx.renderer.settle_rendering(fx.app)
    at = fx.matrix.scroll_offset
    at.y.should be > 0.0 # instrument: at the end
    ledger = Vmd.frame(fx) { fx.wheel(0.0, -1.0) }
    fx.matrix.scroll_offset.should eq at # instrument: clamped
    ledger["content_pass"].should eq 0
    ed_fresh!(fx, "clamped")
  end

  # Was RED on main: a jump past the buffer cleared the layer whole (the texture path, since removed), not by clear_region
  it "a jump past the buffer is whole damage" do
    fx = Vmd.build
    b0 = fx.backend
    was = fx.layer.buffer_origin
    ledger = Vmd.frame(fx) { fx.wheel(0.0, -40.0) } # 1200 px
    (fx.layer.buffer_origin.y - was.y).abs.should be >= b0.height # instrument: past the buffer
    ledger["swallowed"].should eq 0
    ed_fresh!(fx, "jump")
    b = fx.backend
    ledger["content_clear_px"].should be >= b.width.to_i64 * b.height - (b.width + b.height)
    ledger["content_moves"].should eq 0
  end

  # A dragged WindowPanel runs no content pass on either path (instrument)
  it "a matrix in a dragged WindowPanel" do
    make = ->(x : Float64, y : Float64) do
      window = CrymbleUI::Window.new("P", Vmd::W, Vmd::H)
      panel = CrymbleUI::WindowPanel.new("Grid", x, y, 400.0, 300.0, id: "panel")
      m = Vmd::Matrix.new(Vmd::Adapter.new(100, 20), id: "m")
      panel.add_child(m)
      window.add_child(panel)
      app = TestApp.new
      app.root_widget = window
      r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
      r.settle_rendering(app)
      {app, r, panel, m}
    end
    app, renderer, panel, m = make.call(20.0, 20.0)
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, 60.0)
    renderer.settle_rendering(app)
    grab = CrymbleUI::Vec2.new(panel.x + 100.0, panel.y + 8.0)
    app.handle_mouse_down(grab)
    renderer.render_frame(app)
    passes = 0
    6.times do |i|
      CrymbleUI::LayerRenderer.reset_frame_counters
      app.handle_mouse_move(CrymbleUI::Vec2.new(grab.x + 7.0 * (i + 1), grab.y + 4.0 * (i + 1)))
      renderer.render_frame(app)
      passes += CrymbleUI::LayerRenderer.rendered_layer_ids.count(m.content_layer.not_nil!.id)
    end
    app.handle_mouse_up(CrymbleUI::Vec2.new(grab.x + 42.0, grab.y + 24.0))
    renderer.settle_rendering(app)
    panel.x.should eq 62.0 # instrument: the panel moved
    passes.should eq 0
    fapp, frender, _, fm = make.call(panel.x, panel.y)
    fm.scroll_offset = m.scroll_offset
    frender.settle_rendering(fapp)
    fm.content_layer.not_nil!.mark_needs_clear_and_render
    frender.settle_rendering(fapp)
    Vmd.window_diff(renderer, frender)[0].should eq 0
  end

  it "data shrink then grow (an announced structural change)" do
    fx = Vmd.build
    ed_steps(fx, 4, 0.0, -3.0)
    fx.adapter.rows = 30
    fx.adapter.invalidate_all!
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.rows.should eq 30 # instrument
    ed_fresh!(fx, "shrunk")
    fx.adapter.rows = 260
    fx.adapter.invalidate_all!
    fx.renderer.settle_rendering(fx.app)
    ed_steps(fx, 3, 0.0, -3.0)
    fx.matrix.rows.should eq 260
    ed_fresh!(fx, "grown")
  end

  [1.0, 1.5].each do |zoom|
    it "zoom #{zoom}: wheel steps paint what a fresh render paints" do
      3.times { CrymbleUI::FontSizing.zoom_in } if zoom == 1.5
      CrymbleUI::FontSizing.zoom_factor.should eq zoom # instrument
      fx = Vmd.build(Vmd.compound)
      steps = ed_steps(fx, 6, -0.5, -1.0)
      steps.sum { |s| s["entered"] }.should be > 0 # instrument: cells entered
      ed_fresh!(fx, "zoom #{zoom}")
    end
  end

  it "insert and delete a row" do
    fx = Vmd.build
    ed_steps(fx, 2, 0.0, -1.0)
    fx.adapter.insert_row(6)
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.rows.should eq 201 # instrument
    ed_fresh!(fx, "inserted")
    fx.adapter.delete_row(9)
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.rows.should eq 200
    ed_fresh!(fx, "deleted")
  end

  it "merged and compound cells under diagonal steps and a recenter" do
    fx = Vmd.build(Vmd.compound)
    steps = ed_steps(fx, 10, -1.0, -1.0)
    steps.sum { |s| s["recentered"] }.should be > 0 # instrument: a recenter
    ed_fresh!(fx, "compound")
  end

  it "row gaps: zero-height rows between laid-out ones" do
    fx = Vmd.build(Vmd::Spec.new(200, 30, zero_rows: [3, 4, 9, 15, 16, 17]))
    fx.matrix.get_row_height(4).should eq 0.0 # instrument
    ed_steps(fx, 6, 0.0, -0.5)
    ed_fresh!(fx, "row gaps")
  end

  # The layer-owning cells' own layers are theirs; the matrix's content layer is the claim
  it "layer-owning cells (ScrollView) and text fields" do
    fx = Vmd.build(Vmd.plain(200, 12), cell: ed_layer_cells)
    steps = ed_steps(fx, 6, 0.0, -1.0)
    steps.sum { |s| s["entered"] }.should be > 0
    fx.matrix.active_cells.values.count(&.is_a?(CrymbleUI::ScrollView)).should be > 0 # instrument
    ed_fresh!(fx, "layer-owning cells")
  end

  # Was RED on main: the content layer did not clip a child to its cell (clip_for nil, visible_bounds its whole rect) -
  # on the damage path a child shows only inside its parent. Pixels (cut at the cell on both paths: the texture path,
  # since removed, by the cell's texture) and the click (what lies there: the next cell) were green on main.
  it "a cell's child overflowing its cell is cut there; a click on the cut part lands on the cell drawn there" do
    fx = Vmd.build(Vmd.plain(60, 10), cell: ed_overflow_cell)
    fx.wheel(0.0, -1.0)
    fx.frame
    fx.wheel(0.0, 1.0)
    fx.frame
    cell = fx.app.find("ocell").not_nil!
    bar = fx.app.find("obar").not_nil!
    vb = cell.viewport_bounds
    bar.viewport_bounds.right.should be > vb.right + 50.0 # instrument: the child overflows its cell
    ed_fresh!(fx, "overflow")
    py = vb.y + vb.height / 2.0
    fx.renderer.backend.get_pixel((vb.x + 10.0).to_i, py.to_i).should eq ED_BAR # instrument: the bar shows in its cell
    fx.renderer.backend.get_pixel((vb.right + 20.0).to_i, py.to_i).should_not eq ED_BAR
    cut = CrymbleUI::Vec2.new(vb.right + 20.0, py)
    fx.app.root.not_nil!.hit_test(cut).should be fx.matrix # the grid takes a click on its cells, never the bar
    {CrymbleUI::Vec2.new(vb.x + 10.0, py), cut}.each do |pt|
      fx.app.handle_mouse_down(pt)
      fx.app.handle_mouse_up(pt)
      fx.frame
    end
    fx.matrix.cursor_rc.should eq({3, 2}) # the click on the cut part: the cell drawn there
    cell.clip_for(bar).should eq vb
    bar.visible_bounds.should eq vb
  end
end
