require "../../spec_helper"
require "../../support/overlay_damage_support"
require "../../support/band_damage_support"
require "../../../src/widgets/window_panel"
require "../../../src/layout/vstack"

# THE MATRIX OVERLAYS, DERIVED FROM WHAT THEY READ (arc 2d): the cursor overlay (row / column bands, the cell flash,
# the change highlights) and the drag overlay (the cut / source decal, the target decal) repaint damage, and each
# follows what it draws from - the cursor, the line sizes, the scroll, the merges, the adapter, the theme, the editor
# caret, the cut - with no explicit mark. What a user sees is the claim: the WHOLE composited window (or, where the
# text under an editor differs by design, the overlay's own buffer) against an oracle named per example:
# - a FRESH BUILD of the same shape, model, scroll and line sizes, its transient state (cursor, focus and an open
#   editor, the cut decal, an explicit delta) put back through the public API, every layer cleared and rendered whole
#   (Vod.fresh / Vod.inject) - the stale-node class: a clear-and-rerender would repaint a stale node's primitives;
# - a NODE-INVALIDATING clear-and-rerender (Vod.node_rerender_diff: the overlays' nodes dropped first) where the state
#   cannot be put back (a drag in progress), and for the API line sizes (the overlays' own buffers are the claim
#   there; the window against a fresh build is live_line_sizes_spec's).
#
# RED on main, each for its own reason where it has one (the message names it): the editor opened over the cursor
# cell keeps the cell flash under it (the cell darker by it; measured on every cell kind - band, content, header,
# record label), the API col_width /
# row_height leave the bands at the old sizes, the cut set or cleared with no explicit mark is not shown, the public
# set_cursor moves no overlay and leaves the proxy (the keystroke target) on the old cell, a live theme swap blends
# the old delta (white subtracted from a dark grid: black), the band-cell editors of the 2c specs seen at the window.
# Where the pixels were already right before the overlays were derived, the example says so (it guards them).

private SW = Vmd::W

private def od_diff!(fx : Vmd::Fixture, oracle : Array(UInt32), what : String) : Nil
  n, where = Vod.pixels_diff(Vod.window(fx.renderer), oracle, SW)
  n.should eq(0), "#{what}: the window differs from a fresh build with the same state: #{where}"
end

# The overlay buffers of `fx` against a fresh build's, overlay by overlay
private def od_overlay_diff(m : CrymbleUI::VirtualMatrix, fresh : CrymbleUI::VirtualMatrix) : {Int32, String}
  parts = Vod.overlays(m).map do |n, l|
    a = Vbd.band_pixels(l)
    b = Vbd.band_pixels(Vod.overlay(fresh, n))
    {n, a.size == b.size ? a.zip(b).count { |(x, y)| x != y } : -1}
  end
  {parts.sum(&.[1]), parts.map { |(n, d)| "#{n} overlay #{d} px" }.join(", ")}
end

# Each overlay's buffer before and after a NODE-INVALIDATING clear-and-rerender (Vod.node_rerender_diff), as pixels.
# Leaves the fixture re-rendered.
private def od_overlay_rerender_diff(fx : Vmd::Fixture) : {Int32, String}
  m = fx.matrix
  before = Vod.overlays(m).transform_values { |l| Vbd.band_pixels(l) }
  Vod.node_rerender_diff(fx)
  parts = Vod.overlays(m).map do |n, l|
    a = before[n]
    b = Vbd.band_pixels(l)
    {n, a.size == b.size ? a.zip(b).count { |(x, y)| x != y } : -1}
  end
  {parts.sum(&.[1]), parts.map { |(n, d)| "#{n} overlay #{d} px" }.join(", ")}
end

# The cursor overlay holds ink at the middle of the cursor cell where the grid paints it (its bands and flash cross
# there): the overlay follows the cell's actual place
private def od_flash_at_cursor!(fx : Vmd::Fixture, what : String) : Nil
  m = fx.matrix
  rect = m.painted_rect(m.get_bounding_box(m.cursor_rc), pitch: false).not_nil!
  l = Vod.overlay(m, "cursor")
  backend = l.backend.as(CrymbleUI::Testing::TestRenderBackend)
  origin = l.content_rect
  x = (m.absolute_bounds.x + rect.center.x - origin.x).to_i
  y = (m.absolute_bounds.y + rect.center.y - origin.y).to_i
  px = backend.get_pixel(x, y)
  (px && px.a > 0).should be_true, "#{what}: the cursor overlay holds no ink at the cursor cell's painted middle (#{x}, #{y}): #{px}"
end

# Focus the matrix, place the cursor as a click does, open the editor with Enter
private def od_open_editor(fx : Vmd::Fixture, rc : {Int32, Int32}) : Nil
  m = fx.matrix
  CrymbleUI::Widget.focus_manager.focus(m)
  m.set_cursor_from_cell(rc)
  fx.renderer.settle_rendering(fx.app)
  m.on_key_down(SF::Keyboard::Key::Enter, false, false)
  fx.renderer.settle_rendering(fx.app)
  m.cursor_cell_draws_edit_caret?.should be_true # instrument: editing, a caret drawn
end

# A matrix in one WindowPanel, a TextInput in another (z above it, beside it)
private class OdPanelsApp < CrymbleUI::App
  getter adapter : Vmd::Adapter

  def initialize(@cell : Proc(Int32, Int32, CrymbleUI::Widget?)?)
    super()
    @adapter = Vmd::Adapter.new(400, 40, [] of Vmd::Merge, 2)
    @adapter.cell = @cell
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    mp = CrymbleUI::WindowPanel.new("M", 10.0, 10.0, 470.0, 380.0, z_index: 1, id: "mp")
    mp.add_child(Vmd::Matrix.new(@adapter, id: "m"))
    window.add_child(mp)
    op = CrymbleUI::WindowPanel.new("O", 490.0, 10.0, 200.0, 80.0, z_index: 2, id: "op")
    op.add_child(CrymbleUI::TextInput.new(value: "another panel", id: "other"))
    window.add_child(op)
    window
  end

  def matrix : Vmd::Matrix
    find("m").not_nil!.as(Vmd::Matrix)
  end

  def other : CrymbleUI::TextInput
    find("other").not_nil!.as(CrymbleUI::TextInput)
  end
end

private def od_panels(cell) : {OdPanelsApp, CrymbleUI::Testing::TestRenderer}
  app = OdPanelsApp.new(cell)
  app.build_tree
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.settle_rendering(app)
  {app, r}
end

# The grid in one WindowPanel and, over it, a panel of the same rect that covers it when raised
private class OdCoverApp < CrymbleUI::App
  getter adapter = Vmd::Adapter.new(400, 40, [] of Vmd::Merge, 2)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    mp = CrymbleUI::WindowPanel.new("M", 10.0, 10.0, 470.0, 380.0, z_index: 1, id: "mp")
    mp.add_child(Vmd::Matrix.new(@adapter, id: "m"))
    window.add_child(mp)
    cp = CrymbleUI::WindowPanel.new("C", 10.0, 10.0, 470.0, 380.0, z_index: 2, id: "cp")
    cp.add_child(CrymbleUI::TextInput.new(value: "the cover", id: "cover_field"))
    window.add_child(cp)
    window
  end

  def matrix : Vmd::Matrix
    find("m").not_nil!.as(Vmd::Matrix)
  end

  def panel(id : String) : CrymbleUI::WindowPanel
    find(id).not_nil!.as(CrymbleUI::WindowPanel)
  end
end

# A box laying its one child out at its own size
private class OdBox < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, @h))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@w, @h)), CrymbleUI::Vec2.zero) }
  end
end

# A matrix inside a scrolled outer ScrollView whose viewport cuts the matrix's top (band_damage_widgets' nested shape)
private def od_nested(cell) : {TestApp, CrymbleUI::Testing::TestRenderer, Vmd::Matrix}
  window = CrymbleUI::Window.new("Nest", Vmd::W, Vmd::H)
  outer = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, id: "outer")
  col = CrymbleUI::VStack.new(spacing: 0.0)
  col.add_child(OdBox.new(600.0, 150.0))
  box = OdBox.new(600.0, 380.0)
  adapter = Vmd::Adapter.new(400, 40, [] of Vmd::Merge, 2)
  adapter.cell = cell
  m = Vmd::Matrix.new(adapter, id: "m")
  box.add_child(m)
  col.add_child(box)
  col.add_child(OdBox.new(600.0, 300.0))
  outer.set_content(col)
  window.add_child(outer)
  app = TestApp.new
  app.root_widget = window
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.settle_rendering(app)
  outer.scroll_offset = CrymbleUI::Vec2.new(0.0, 200.0)
  r.settle_rendering(app)
  (m.viewport_bounds.y < outer.viewport_bounds.y).should be_true # instrument: the outer view cuts the matrix's top
  {app, r, m}
end

describe "the matrix overlays: derived from what they read (arc 2d)" do
  after_each do
    CrymbleUI::Widget.focus_manager.clear_focus
    CrymbleUI::FontSizing.reset_zoom
    CrymbleUI::Theme.set(:light)
  end

  # ===== The editor opened over the cursor cell =====
  # RED on main where it reproduces - measured: on all four kinds. The editor opened in the cursor cell (it draws the
  # caret, so the overlay must drop the cell flash): the window against a fresh build with the same cell's editor open.
  # On main nothing marks the overlay when the editor opens - it keeps the flash it drew before Enter (the cell 1734
  # px darker; the record label's whole merged box, 8634 px).
  {% for kind in [{"a band cell (a pinned column)", "sticky", 6, 0}, {"a content cell", "sticky", 6, 5},
                  {"a header cell (a pinned row)", "sticky", 1, 5}, {"a record-label cell (a merged pinned span)", "compound", 6, 0}] %}
    it "shows the editor opened in {{ kind[0].id }} as a fresh build does" do
      spec = Vmd.{{ kind[1].id }}
      rc = { {{ kind[2] }}, {{ kind[3] }} }
      cell = Vod.editors { |r, c| {r, c} == rc }
      oracle = Vod.fresh_pixels(spec, Vod::State.new(rc, editor: true), cell: cell)
      fx = Vmd.build(spec, cell: cell)
      od_open_editor(fx, rc)
      fx.matrix.active_cells[rc]?.should be_a(CrymbleUI::TextInput) # instrument: the editor is the cell
      od_diff!(fx, oracle, "the editor opened in {{ kind[0].id }}")
    end
  {% end %}

  # ===== API line sizes =====
  # The overlays' own claim after an API col_width / row_height on a pinned line: each overlay's buffer equals a
  # NODE-INVALIDATING clear-and-rerender (its node dropped first: a node that missed the change would repaint the same
  # stale primitives on a plain clear), and the cursor's bands and flash stand where the grid paints the cursor cell -
  # they follow the cells' actual places (the window against a fresh build: live_line_sizes_spec). RED on main:
  # col_width / row_height mark no overlay - its buffer keeps the old sizes.
  {% for api in [{"col_width", true, 7.0, 6.0}, {"row_height", false, 7.0, 6.0},
                 {"col_width", true, 0.7, 0.6}, {"row_height", false, 0.7, 0.6}] %}
    it "follows an API {{ api[0].id }} (+{{ api[1] ? api[2] : api[3] }}) on a pinned line with no explicit mark" do
      fx = Vmd.build(Vmd.compound)
      fx.wheel(-0.5, -1.0)
      fx.frame
      m = fx.matrix
      m.set_cursor_from_cell({1, 4}) # a column-header cell: painted at every size here (a content cell leaves the view)
      fx.renderer.settle_rendering(fx.app)
      {% if api[1] %} m.col_width(0, m.get_col_width(0) + {{ api[2] }}) {% else %} m.row_height(0, m.get_row_height(0) + {{ api[3] }}) {% end %}
      fx.renderer.settle_rendering(fx.app)
      n, where = od_overlay_rerender_diff(fx)
      n.should eq(0), "after {{ api[0].id }} the overlays differ from a node-invalidating clear-and-rerender: #{where}"
      od_flash_at_cursor!(fx, "after {{ api[0].id }}")
    end
  {% end %}

  # ===== The cut =====
  # RED on main: drag_source_cell= (a host's cut) marks no overlay - the decal shows only after an explicit mark, and
  # stays after the cut is cleared. The window against a fresh build with the same cut (none after the clear).
  it "shows the cut decal set and cleared with no explicit mark" do
    o_set = Vod.fresh_pixels(Vmd.sticky, Vod::State.new({2, 2}, cut: {4, 3}))
    o_clear = Vod.fresh_pixels(Vmd.sticky, Vod::State.new({2, 2}))
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({2, 2})
    fx.renderer.settle_rendering(fx.app)
    m.drag_source_cell = {4, 3}
    fx.renderer.settle_rendering(fx.app)
    od_diff!(fx, o_set, "the cut set")
    m.drag_source_cell = nil
    fx.renderer.settle_rendering(fx.app)
    od_diff!(fx, o_clear, "the cut cleared")
  end

  # ===== set_cursor =====
  # RED on main: the public set_cursor (a host's "move the cursor there": the reference pick, Add field) moves no
  # overlay - the bands stay on the old cell - and leaves the proxy, the keystroke target, on the old cell: the next
  # character lands there. The window against a fresh build with the cursor placed there, then a typed character.
  it "moves the overlay and the keystroke target with the public set_cursor" do
    cell = Vod.editors { |r, c| {r, c} == {3, 3} || {r, c} == {7, 5} }
    oracle = Vod.fresh_pixels(Vmd.sticky, Vod::State.new({7, 5}, focus: true), cell: cell)
    fx = Vmd.build(Vmd.sticky, cell: cell)
    m = fx.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({3, 3})
    fx.renderer.settle_rendering(fx.app)
    m.set_cursor(7, 5)
    fx.renderer.settle_rendering(fx.app)
    m.cursor_rc.should eq({7, 5}) # instrument: the cursor moved
    n, where = Vod.pixels_diff(Vod.window(fx.renderer), oracle, SW)
    CrymbleUI::Widget.focus_manager.handle_text_input('Z')
    fx.renderer.settle_rendering(fx.app)
    typed = m.active_cells.compact_map { |k, w| (t = w.as?(CrymbleUI::TextInput)) && t.value.includes?('Z') ? k : nil }
    {n, typed}.should eq({0, [{7, 5}]}), "after set_cursor(7, 5) the window differs from a fresh build with the cursor placed there: #{where}; a character typed then went to #{typed} (the keystroke target)"
  end

  # ===== The theme =====
  # RED on main: the highlight delta and the overlay's blend are taken from the theme once, at construction - after a
  # live swap the old delta blends over the new grid (light to dark: the white band subtracted, black). The window
  # against a build made in the new theme, the cursor moved after the swap.
  {% for arm in [{"to dark", ":light", ":dark"}, {"back to light", ":dark", ":light"}] %}
    it "follows a live theme swap {{ arm[0].id }} as a build made in that theme" do
      CrymbleUI::Theme.set({{ arm[2].id }})
      oracle = Vod.fresh_pixels(Vmd.sticky, Vod::State.new({4, 4}))
      CrymbleUI::Theme.set({{ arm[1].id }})
      fx = Vmd.build(Vmd.sticky)
      m = fx.matrix
      m.set_cursor_from_cell({3, 3})
      fx.renderer.settle_rendering(fx.app)
      CrymbleUI::Theme.set({{ arm[2].id }})
      fx.renderer.settle_rendering(fx.app)
      m.set_cursor_from_cell({4, 4})
      fx.renderer.settle_rendering(fx.app)
      od_diff!(fx, oracle, "after the swap {{ arm[0].id }} (blend #{Vod.overlay(m, "cursor").blend_mode}, delta #{m.cursor_highlight_delta})")
    end
  {% end %}

  # RED on main (the swap's own reason): the swap with the editor open in a content cell, against a build made dark
  # with the editor open there
  it "follows a theme swap with an editor open" do
    rc = {6, 5}
    cell = Vod.editors { |r, c| {r, c} == rc }
    CrymbleUI::Theme.set(:dark)
    oracle = Vod.fresh_pixels(Vmd.sticky, Vod::State.new(rc, editor: true), cell: cell)
    CrymbleUI::Theme.set(:light)
    fx = Vmd.build(Vmd.sticky, cell: cell)
    od_open_editor(fx, rc)
    CrymbleUI::Theme.set(:dark)
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.cursor_cell_draws_edit_caret?.should be_true # instrument: still editing
    od_diff!(fx, oracle, "the swap to dark with the editor open")
  end

  # ===== The 2c band-cell editors, at the window =====
  # The window-level halves of band_damage_widgets' band-cell editor examples (they check the band buffers): the
  # editor opened in a pinned-column cell, then wheel steps; and the same cell inside a scrolled outer ScrollView. RED
  # on main where the editor's double highlight reproduces. The window against a fresh build at the same scroll with
  # the editor open there.
  it "shows a band-cell editor, opened and wheeled, at the window as a fresh build does" do
    rc = {6, 0}
    cell = Vod.editors { |r, c| c == 0 && r >= 2 }
    # the scrolls the steps reach (a dry run), then the oracles - each build focuses its own matrix - then the fixture
    dry = Vmd.build(Vmd.sticky, cell: cell)
    offsets = [dry.matrix.scroll_offset] + (1..3).map { dry.wheel(0.0, -0.1); dry.frame; dry.matrix.scroll_offset }
    oracles = offsets.map { |o| Vod.window(Vod.fresh(Vmd.sticky, Vod::State.new(rc, editor: true), offset: o, cell: cell).renderer) }
    CrymbleUI::Widget.focus_manager.clear_focus
    fx = Vmd.build(Vmd.sticky, cell: cell)
    bad = [] of String
    od_open_editor(fx, rc)
    4.times do |i|
      fx.wheel(0.0, -0.1) if i > 0
      fx.frame
      fx.matrix.scroll_offset.should eq offsets[i] # instrument: the oracle's scroll
      n, where = Vod.pixels_diff(Vod.window(fx.renderer), oracles[i], SW)
      bad << "step #{i} (scroll #{offsets[i].y}): #{where}" if n > 0
    end
    fx.matrix.cursor_cell_draws_edit_caret?.should be_true # instrument: still editing
    bad.should eq([] of String), "the band-cell editor differs from a fresh build: #{bad.first(2).join("; ")}"
  end

  it "shows a band-cell editor inside a scrolled outer ScrollView as a fresh build does" do
    rc = {6, 0}
    cell = Vod.editors { |r, c| c == 0 && r >= 2 }
    oa, orr, om = od_nested(cell)
    Vod.inject(oa, orr, om, Vod::State.new(rc, editor: true))
    oracle = Vod.window(orr)
    CrymbleUI::Widget.focus_manager.clear_focus
    app, r, m = od_nested(cell)
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell(rc)
    r.settle_rendering(app)
    m.on_key_down(SF::Keyboard::Key::Enter, false, false)
    r.settle_rendering(app)
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: editing
    n, where = Vod.pixels_diff(Vod.window(r), oracle, SW)
    n.should eq(0), "the nested band-cell editor: the window differs from a fresh build: #{where}"
  end

  # ===== What every change of the lines goes through =====
  # GUARD on main for the pixels (a wheel step marks the overlay there; the overlay recomputes every pass, so a compute
  # that met no dimension caches leaves nothing behind) - it cannot be red for its own reason on main; RED by the
  # switch. After CODE it guards the dims read: an overlay compute while the dimension caches are dropped must still
  # capture the line Sources, so the next change follows.
  it "follows the next change after a compute that met no dimension caches" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({5, 5})
    fx.renderer.settle_rendering(fx.app)
    m.vod_drop_dimension_caches_quietly
    Vod.overlays(m).each_value { |l| l.widgets.each(&.dispose_pull_nodes); l.mark_needs_clear_and_render }
    fx.frame
    fx.wheel(0.0, -1.0)
    fx.renderer.settle_rendering(fx.app)
    m.scroll_offset.y.should be > 0.0 # instrument: it scrolled
    f = Vod.fresh(Vmd.sticky, Vod::State.new({5, 5}), offset: m.scroll_offset)
    n, where = Vmd.window_diff(fx.renderer, f.renderer)
    n.should eq(0), "after an empty-cache compute and a wheel step: #{where}"
  end

  # A merge change the model announces (invalidate_all!) over the cursor cell: the flash takes the merged box. The
  # window against a fresh build with the merge from the start. GUARD on main for the pixels (the change marks the
  # overlay there, which recomputes every pass): not red for its own reason on main: a guard.
  it "follows a merge change over the cursor cell" do
    merges = [{ {10, 4}, {12, 6} }]
    oracle = Vod.fresh_pixels(Vmd::Spec.new(400, 40, merges, 2), Vod::State.new({11, 5}))
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({11, 5})
    fx.renderer.settle_rendering(fx.app)
    fx.adapter.merges = merges
    fx.adapter.invalidate_all!
    fx.renderer.settle_rendering(fx.app)
    m.get_bounding_box({11, 5}).should eq({ {10, 4}, {12, 6} }) # instrument: merged
    od_diff!(fx, oracle, "after the merge change")
  end

  # A new adapter instance on a rebuild (the model replaced, its line sizes the defaults again): the bands at the new
  # sizes. The window against a fresh build of the new model. GUARD on main for the pixels (the change marks the overlay
  # there, which recomputes every pass): not red for its own reason on main: a guard.
  it "follows a new adapter instance" do
    oracle = Vod.fresh_pixels(Vmd.sticky, Vod::State.new({6, 5}))
    fx = Vmd.build(Vmd.sticky, new_adapter: true, line_sizes: { {4 => 3.0}, {3 => 2.5} })
    m0 = fx.matrix
    m0.set_cursor_from_cell({6, 5})
    fx.renderer.settle_rendering(fx.app)
    a0 = fx.adapter
    fx.app.request_rebuild
    fx.renderer.settle_rendering(fx.app)
    fx.adapter.should_not be(a0) # instrument: a new model
    fx.matrix.cursor_rc.should eq({6, 5}) # instrument: the cursor carried
    od_diff!(fx, oracle, "after the new adapter")
  end

  # ===== Auto-size while typing ===== The editor open in a content cell, auto-size on, each keystroke growing the
  # column (the host's fit_cell_to_content per edit, as Embrace's fit_on_edit): each keystroke's frame against a
  # node-invalidating clear-and-rerender (the editor's state cannot be rebuilt mid-typing), then the cursor overlay's
  # buffer against a fresh build whose model has the grown sizes, its editor open there (the overlay only - the typed
  # text is the editor's, not the model's). GUARD on main for the pixels (the change marks the overlay there, which
  # recomputes every pass): not red for its own reason on main: a guard.
  it "follows auto-size growing the cursor's column while typing" do
    rc = {6, 5}
    cell = Vod.editors { |r, c| {r, c} == rc }
    fx = Vmd.build(Vmd.sticky, cell: cell)
    m = fx.matrix
    m.auto_size = true
    fx.renderer.settle_rendering(fx.app)
    od_open_editor(fx, rc)
    w0 = m.get_col_width(5)
    lag = [] of String
    3.times do |i|
      CrymbleUI::Widget.focus_manager.handle_text_input('W')
      m.fit_cell_to_content(6, 5, m.active_cells[rc].bounds.width + 30.0, 18.0, 1)
      fx.frame # the keystroke's frame: the band at the new size at once
      n, where = Vod.node_rerender_diff(fx)
      lag << "keystroke #{i + 1}: #{where}" if n > 0
    end
    fx.renderer.settle_rendering(fx.app)
    lag.should eq([] of String), "the frame of a keystroke that grew the column: #{lag.first(2).join("; ")}"
    (m.get_col_width(5) > w0).should be_true # instrument: the column grew
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: still editing
    CrymbleUI::Widget.focus_manager.clear_focus
    f = Vbd.fresh_sized(fx)
    Vod.inject(f, Vod::State.new(rc, editor: true))
    a = Vod.overlay_pixels(m, "cursor")
    b = Vod.overlay_pixels(f.matrix, "cursor")
    d = a.size == b.size ? a.zip(b).count { |(x, y)| x != y } : -1
    d.should eq(0), "after auto-size grew column 5 to #{m.get_col_width(5)} the cursor overlay differs from a fresh build's by #{d} px"
  end

  # ===== Focus leaving the editing cell =====
  # The editor open in the matrix's panel, then the focus goes to a field of another panel - no matrix input: the
  # caret leaves the overlay's reading that frame (the flash rule: the cell flash shows unless the cell draws a caret).
  # The window against a fresh build where the matrix was focused, the cursor placed, then the other field focused (at
  # the scroll the editor's caret moved the grid to). GUARD on main for the pixels (the change marks the overlay there,
  # which recomputes every pass): not red for its own reason on main: a guard.
  it "drops the editor caret from the overlay the frame the focus leaves for another panel" do
    rc = {6, 5}
    cell = Vod.editors { |r, c| {r, c} == rc }
    app, r = od_panels(cell)
    m = app.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell(rc)
    r.settle_rendering(app)
    m.on_key_down(SF::Keyboard::Key::Enter, false, false)
    r.settle_rendering(app)
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: editing
    CrymbleUI::Widget.focus_manager.focus(app.other)
    r.render_frame(app) # that frame
    m.cursor_cell_draws_edit_caret?.should be_false # instrument: the caret left
    shown = Vod.window(r)
    # the oracle after: its build takes the focus; the editor scrolled the caret into view, so the same scroll
    oa, orr = od_panels(cell)
    om = oa.matrix
    CrymbleUI::Widget.focus_manager.focus(om)
    om.set_cursor_from_cell(rc)
    orr.settle_rendering(oa)
    om.scroll_offset = m.scroll_offset
    orr.settle_rendering(oa)
    CrymbleUI::Widget.focus_manager.focus(oa.other)
    orr.settle_rendering(oa)
    CrymbleUI::Layer.active_layers(oa.root.not_nil!).each(&.mark_needs_clear_and_render)
    orr.settle_rendering(oa)
    om.scroll_offset.should eq m.scroll_offset # instrument: the same scroll
    n, where = Vod.pixels_diff(shown, Vod.window(orr), SW)
    n.should eq(0), "the frame the focus left: the window differs from a fresh build: #{where}"
  end

  # ===== Zoom, decals while scrolling, the clear colour =====
  # GUARDS on main for the pixels (the texture path, since removed, drew these right; each input marks the overlays) -
  # they could not be red for their own reason on main: a guard.
  it "draws the bands, the flash and the cut decal at zoom 1.5 as a fresh build does" do
    3.times { CrymbleUI::FontSizing.zoom_in }
    CrymbleUI::FontSizing.zoom_factor.should eq 1.5 # instrument
    oracle = Vod.fresh_pixels(Vmd.sticky, Vod::State.new({5, 5}, cut: {7, 3}))
    CrymbleUI::FontSizing.reset_zoom
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({5, 5})
    m.drag_source_cell = {7, 3}
    m.mark_drag_overlay_dirty
    fx.renderer.settle_rendering(fx.app)
    3.times { CrymbleUI::FontSizing.zoom_in }
    fx.renderer.settle_rendering(fx.app)
    od_diff!(fx, oracle, "at zoom 1.5")
  end

  it "keeps the cut decal right during wheel steps and a thumb drag" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({5, 5})
    m.drag_source_cell = {9, 4}
    m.mark_drag_overlay_dirty
    fx.renderer.settle_rendering(fx.app)
    bad = [] of String
    4.times do |i|
      fx.wheel(-0.4, -0.6)
      fx.frame
      f = Vod.fresh(Vmd.sticky, Vod::State.new({5, 5}, cut: {9, 4}), offset: m.scroll_offset)
      n, where = Vmd.window_diff(fx.renderer, f.renderer)
      bad << "wheel #{i + 1}: #{where}" if n > 0
    end
    sv = Vbd.sv(fx)
    abs = sv.absolute_bounds
    at = CrymbleUI::Vec2.new(abs.x + abs.width - 8.0, abs.y + sv.vbd_vertical_thumb_center_y)
    sv.on_mouse_down(at)
    4.times do |i|
      at = CrymbleUI::Vec2.new(at.x, at.y + 5.0)
      sv.on_mouse_move(at)
      fx.frame
      n, where = Vod.node_rerender_diff(fx) # mid-drag: the state cannot be rebuilt
      bad << "thumb #{i + 1}: #{where}" if n > 0
    end
    sv.on_mouse_up(at)
    m.scroll_offset.y.should be > 0.0 # instrument: it scrolled
    bad.should eq([] of String), bad.first(3).join("; ")
  end

  # A cut on a PINNED cell (a sticky column, a scrolling row): a vertical wheel step moves the cell, and its decal with
  # it - the decal stands where the cell is painted, and a pinned cell's place moves with the scroll on its other axis.
  # Against a fresh build with the cut after each step.
  it "keeps the cut decal on a pinned cell right during wheel steps" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({5, 5})
    m.drag_source_cell = {9, 1}
    m.mark_drag_overlay_dirty # the host's public signal
    fx.renderer.settle_rendering(fx.app)
    (1 < m.sticky_col_count && 9 >= m.sticky_row_count).should be_true # instrument: a pinned cell of a scrolling row
    bad = [] of String
    4.times do |i|
      fx.wheel(0.0, -0.6)
      fx.frame
      f = Vod.fresh(Vmd.sticky, Vod::State.new({5, 5}, cut: {9, 1}), offset: m.scroll_offset)
      n, where = Vmd.window_diff(fx.renderer, f.renderer)
      bad << "wheel #{i + 1}: #{where}" if n > 0
    end
    m.scroll_offset.y.should be > 0.0 # instrument: it scrolled
    bad.should eq([] of String), bad.first(3).join("; ")
  end

  # A cut cell re-made while its grid is covered (the model announces a change of it): revealed, the decal shows where
  # the new cell is painted - against a fresh build with the change and the cut.
  it "shows the cut decal of a cell re-made while the grid was covered" do
    app = OdCoverApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
    r.settle_rendering(app)
    app.panel("mp").bring_to_front
    r.settle_rendering(app)
    m = app.matrix
    m.set_cursor_from_cell({5, 5})
    m.drag_source_cell = {6, 4}
    m.mark_drag_overlay_dirty
    r.settle_rendering(app)
    old_cell = m.active_cells[{6, 4}]
    app.panel("cp").bring_to_front
    r.settle_rendering(app)
    app.adapter.write(6, 4, CrymbleUI::Color.new(10, 200, 10, 255)) # the model announces the cell (invalidate_cell!)
    r.settle_rendering(app)
    app.panel("mp").bring_to_front
    r.settle_rendering(app)
    m.active_cells[{6, 4}].should_not be(old_cell) # instrument: the cell was re-made
    oracle = OdCoverApp.new
    oracle.adapter.write(6, 4, CrymbleUI::Color.new(10, 200, 10, 255))
    oracle.build_tree
    orr = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
    orr.settle_rendering(oracle)
    oracle.panel("mp").bring_to_front
    orr.settle_rendering(oracle)
    Vod.inject(oracle, orr, oracle.matrix, Vod::State.new({5, 5}, cut: {6, 4}))
    n, where = Vod.pixels_diff(Vod.window(r), Vod.window(orr), SW)
    n.should eq(0), "revealed, the window differs from a fresh build with the change and the cut: #{where}"
  end

  # A scroll step that moves no whole pixel moves nothing the grid paints (the painted scroll is whole): it repaints
  # none of the cursor overlay - the overlay's buffer clears 0 px that frame.
  it "repaints none of the cursor overlay on a sub-pixel scroll step" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    m.set_cursor_from_cell({5, 5})
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, 40.0)
    fx.renderer.settle_rendering(fx.app)
    backend = Vod.overlay(m, "cursor").backend.as(CrymbleUI::Testing::TestRenderBackend)
    painted = m.painted_scroll
    before = backend.clear_region_pixels
    m.scroll_offset = CrymbleUI::Vec2.new(0.0, 40.4)
    fx.renderer.settle_rendering(fx.app)
    m.painted_scroll.should eq painted # instrument: no whole pixel moved
    m.scroll_offset.y.should eq 40.4    # instrument: the scroll did move
    (backend.clear_region_pixels - before).should eq(0), "a sub-pixel scroll step cleared #{backend.clear_region_pixels - before} px of the cursor overlay"
  end

  # The overlays clear to transparent: a band left by a cursor move leaves nothing behind, Additive (dark) and
  # Subtractive (light) alike - the cursor overlay's buffer against a fresh build's after each move
  {% for theme in [":light", ":dark"] %}
    it "clears the cursor overlay to transparent between moves ({{ theme.id }} theme)" do
      CrymbleUI::Theme.set({{ theme.id }})
      fx = Vmd.build(Vmd.sticky)
      m = fx.matrix
      bad = [] of String
      [{3, 3}, {9, 7}, {1, 12}, {14, 1}].each do |rc|
        m.set_cursor_from_cell(rc)
        fx.renderer.settle_rendering(fx.app)
        f = Vod.fresh(Vmd.sticky, Vod::State.new(rc))
        a = Vod.overlay_pixels(m, "cursor")
        b = Vod.overlay_pixels(f.matrix, "cursor")
        d = a.size == b.size ? a.zip(b).count { |(x, y)| x != y } : -1
        bad << "#{rc}: #{d} px" if d != 0
        n, where = Vmd.window_diff(fx.renderer, f.renderer)
        bad << "#{rc} window: #{where}" if n > 0
      end
      bad.should eq([] of String), "the cursor overlay differs from a fresh build's: #{bad.first(3).join("; ")}"
    end
  {% end %}

  # Each overlay is the one widget of its layer and pairs with its entry of the pass before by ONE key - the same
  # across cursor moves, a cut, wheel steps and a DSL rebuild (the overlay carries) - and never a cell's (bit 63).
  # Guards the matrix's chrome table (the overlays' role keys): passed before it, as an index key.
  it "pairs each overlay by one key across moves, a cut, steps and a rebuild, never a cell's" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    seen = [] of {String, CrymbleUI::Widget, UInt64}
    CrymbleUI::LayerRenderer.damage_key_probe = ->(l : CrymbleUI::Layer, w : CrymbleUI::Widget, k : UInt64) do
      seen << {l.id.starts_with?("cursor_overlay_") ? "cursor" : "drag", w, k} if l.id.includes?("_overlay_")
      nil
    end
    begin
      m.set_cursor_from_cell({2, 2})
      fx.renderer.settle_rendering(fx.app)
      m.drag_source_cell = {4, 3}
      fx.renderer.settle_rendering(fx.app)
      2.times { fx.wheel(-1.0, -1.0); fx.frame }
      fx.app.rebuild
      fx.renderer.settle_rendering(fx.app)
      m = fx.matrix
      m.set_cursor_from_cell({3, 4})
      m.drag_source_cell = nil
      fx.renderer.settle_rendering(fx.app)
    ensure
      CrymbleUI::LayerRenderer.damage_key_probe = nil
    end
    paired = {} of String => UInt64
    {"cursor" => m.cursor_overlay_widget, "drag" => m.drag_overlay_widget}.each do |name, overlay|
      mine = seen.select { |(n, _, _)| n == name }
      mine.size.should be > 1, "the #{name} overlay ran #{mine.size} damage passes (instrument: it must pair across passes)"
      mine.all? { |(_, w, _)| w.same?(overlay) }.should be_true, "the #{name} overlay layer held another top-level widget"
      keys = mine.map(&.[2]).uniq
      keys.size.should eq(1), "the #{name} overlay paired by #{keys.size} keys: #{keys.map(&.to_s(16))}"
      (keys.first >> 63).should eq(0), "the #{name} overlay's key #{keys.first.to_s(16)} is in the cells' namespace"
      paired[name] = keys.first
    end
    # The symptom of a lost role key: an overlay falling back to its index key (0 on its layer) - the two would meet.
    # Each overlay's key is in the chrome namespace (bit 62 set, bit 63 clear) and unlike the other's and the rulers'.
    ruler_keys = Vbd.rulers(m).values.map { |w| m.damage_key(w, 0) }
    ruler_keys.size.should eq(4), "instrument: the matrix shows its four rulers"
    paired.values.uniq.size.should eq(2), "the cursor and the drag overlay paired by the same key"
    paired.each do |name, key|
      (key >> 63).should eq(0)
      (key & Vbd::ROLE_BIT).should_not eq(0), "the #{name} overlay's key #{key.to_s(16)} is outside the chrome namespace"
      ruler_keys.should_not contain(key), "the #{name} overlay's key #{key.to_s(16)} is a ruler's"
    end
  end
end

# ===== The cache validator on the overlays =====
{% if flag?(:cache_validation) %}
  private def od_flags(m : CrymbleUI::VirtualMatrix, name : String) : Int32
    id = Vod.overlay(m, name).id
    CrymbleUI::CacheValidation.failures.count { |f| f.layer_id == id }
  end

  describe "the cache validator on the matrix overlays (self-tests, arc 2d)" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # self-tests: the failures are the point

    # Was RED on main: no overlay was validated (the texture path, since removed; CacheValidation.validated stayed put).
    # The real backend over cursor moves, the cut and wheel steps: each overlay validated, nothing flagged.
    it "validates both overlays with the real backend and flags nothing" do
      fx = Vmd.build(Vmd.sticky)
      m = fx.matrix
      CrymbleUI::CacheValidation.clear_failures!
      v0 = Vod.overlays(m).transform_values { |l| CrymbleUI::CacheValidation.validated[l.id] }
      [{3, 3}, {8, 6}].each { |rc| m.set_cursor_from_cell(rc); fx.renderer.settle_rendering(fx.app) }
      m.drag_source_cell = {5, 4}
      m.mark_drag_overlay_dirty
      fx.renderer.settle_rendering(fx.app)
      3.times { fx.wheel(-0.3, -0.5); fx.frame }
      (od_flags(m, "cursor") + od_flags(m, "drag")).should eq 0
      grew = Vod.overlays(m).select { |n, l| CrymbleUI::CacheValidation.validated[l.id] > v0[n] }.keys
      grew.sort.should eq(["cursor", "drag"]), "the validator validated the overlays #{grew} (frames: #{v0})"
    end

    # RED on main: a stale cursor band (a band's pixels left where the cursor was) is not flagged - the overlay is not
    # validated. Seeded: a strip of band ink written into the cursor overlay's buffer away from the bands, then a pass
    # of that layer with nothing changed (marked for its one widget, no node touched: no damage, nothing repaints the
    # strip); the validator, which checks every pass, flags it.
    it "flags a stale cursor band" do
      fx = Vmd.build(Vmd.sticky)
      m = fx.matrix
      m.set_cursor_from_cell({3, 3})
      fx.renderer.settle_rendering(fx.app)
      CrymbleUI::CacheValidation.clear_failures!
      b = Vbd.backend(Vod.overlay(m, "cursor"))
      b.set_pixels(300, 250, 40, 6, Array.new(240, CrymbleUI::Color.new(60, 60, 60, 90)))
      l = Vod.overlay(m, "cursor")
      l.mark_needs_render
      fx.frame
      od_flags(m, "cursor").should be > 0, "the validator flagged nothing on a cursor overlay holding a stale band (#{CrymbleUI::CacheValidation.validated[Vod.overlay(m, "cursor").id]} frames validated)"
    end

    # RED on main: a stale decal in the drag overlay's buffer (seeded away from the cut's), then a pass with nothing
    # changed, as above: not flagged on main
    it "flags a stale decal" do
      fx = Vmd.build(Vmd.sticky)
      m = fx.matrix
      m.drag_source_cell = {5, 4}
      m.mark_drag_overlay_dirty
      fx.renderer.settle_rendering(fx.app)
      CrymbleUI::CacheValidation.clear_failures!
      b = Vbd.backend(Vod.overlay(m, "drag"))
      b.set_pixels(320, 260, 30, 12, Array.new(360, CrymbleUI::VirtualMatrix::DRAG_HIGHLIGHT_COLOR))
      l = Vod.overlay(m, "drag")
      l.mark_needs_render
      fx.frame
      od_flags(m, "drag").should be > 0, "the validator flagged nothing on a drag overlay holding a stale decal (#{CrymbleUI::CacheValidation.validated[Vod.overlay(m, "drag").id]} frames validated)"
    end
  end
{% end %}
