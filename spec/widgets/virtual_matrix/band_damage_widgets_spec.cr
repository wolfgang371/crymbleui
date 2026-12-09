require "../../spec_helper"
require "../../support/band_damage_support"
require "../../../src/widgets/text_input"
require "../../../src/widgets/combo_box"
require "../../../src/widgets/popup"
require "../../../src/layout/vstack"

# WIDGETS ON AND AROUND THE STICKY BANDS (arc 2c): what the band switch, the source rule (a position-only move marks
# the layer, not the widget's node - unless the node captured a position read, as TextInput's does: its shown_width
# reads layer_clip and absolute_bounds; a descendant's too, moved with its container), the one clip seed (layer_clip stops at the painting layer's
# top-level widget) and the removed ScrollView enqueue arm must not break: an editing, parent-cut TextInput moved
# position-only on three hosts; a combo dropdown in a scrolled ScrollView and a TextInput in a Popup (the seed outside
# the bands); a plain ScrollView's sticky layers; a layer-owning cell ScrollView's thumb in a band cell and a content
# cell; a matrix inside a scrolled outer ScrollView (its bands and a band-cell caret).
#
# Pixels are the WHOLE window against a clear-and-rerender of every layer (focus, a caret and an open dropdown cannot be
# rebuilt fresh) or against a fresh build. Most examples are GUARDS (green on main); the reds are the switch (a plain
# ScrollView's sticky layers and a matrix's bands kept the texture path, since removed, on main) and, under
# -Dcache_validation, the bands never validated on main.

private BW_INK = CrymbleUI::Color.new(40, 90, 200, 255)

# A fixed-size row: a spacer `gap` wide, then its second child at `child_w` (tight), cut by the row's own box - moving
# `gap` moves the child position-only and changes how much of it the row shows
private class BwRow < CrymbleUI::Widget
  reactive_property gap : Float64 = 20.0

  # Placement: read by perform_layout only (never by measure), so its setter marks the layout itself
  def gap=(value : Float64) : Nil
    mark_needs_layout if @gap.set(value)
  end

  def initialize(@w : Float64, @h : Float64, @child_w : Float64)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, @h))
    children.each { |c| c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@child_w, @h)), CrymbleUI::Vec2.new(gap, 0.0)) }
  end
end

# A fixed-size box laying its one child out at its own size
private class BwBox < CrymbleUI::Widget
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

private def bw_app(root : CrymbleUI::Widget) : {TestApp, CrymbleUI::Testing::TestRenderer}
  app = TestApp.new
  app.root_widget = root
  r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  r.settle_rendering(app)
  {app, r}
end

# The window against the same tree with every layer it shows cleared and rendered whole
private def bw_rerender_diff(app : CrymbleUI::App, r : CrymbleUI::Testing::TestRenderer) : {Int32, String}
  w, h = r.backend.width, r.backend.height
  before = r.backend.capture_region_pixels(0, 0, w, h)
  CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
  r.render_frame(app)
  after = r.backend.capture_region_pixels(0, 0, w, h)
  n = 0
  minx, miny, maxx, maxy = Int32::MAX, Int32::MAX, -1, -1
  before.each_with_index do |v, i|
    next if v == after[i]
    n += 1
    x, y = i % w, i // w
    minx, maxx, miny, maxy = Math.min(minx, x), Math.max(maxx, x), Math.min(miny, y), Math.max(maxy, y)
  end
  {n, n > 0 ? "#{n} px differ from a clear-and-rerender at x=#{minx}..#{maxx} y=#{miny}..#{maxy}" : ""}
end

private def bw_rerender!(app, r, what : String) : Nil
  n, where = bw_rerender_diff(app, r)
  n.should eq(0), "#{what}: #{where}"
end

# Focus a field, caret at its end, the caret shown (the clock held, so it does not blink away)
private def bw_edit(app, r, ti : CrymbleUI::TextInput) : Nil
  CrymbleUI::Widget.focus_manager.focus(ti)
  ti.on_key_down(SF::Keyboard::Key::End, false, false)
  r.settle_rendering(app)
  ti.focused?.should be_true    # instrument: editing
  ti.cursor_visible.should be_true # instrument: the caret shows
end

# A WindowPanel > a row `gap` in, cutting at 260 px > a 200 px holder > an editing TextInput: the holder moves when the
# gap does, and the row cuts the field
private def bw_held_field(gap : Float64) : {TestApp, CrymbleUI::Testing::TestRenderer, BwRow, CrymbleUI::TextInput}
  window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
  panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 500.0, 300.0, id: "p")
  row = BwRow.new(260.0, 30.0, 200.0)
  row.gap = gap
  holder = BwBox.new(200.0, 30.0)
  ti = CrymbleUI::TextInput.new(value: "a value long enough to reach past the cut", id: "ti")
  holder.add_child(ti)
  row.add_child(holder)
  panel.add_child(row)
  window.add_child(panel)
  app, r = bw_app(window)
  bw_edit(app, r, ti)
  {app, r, row, ti}
end

# A cell-sized ScrollView over taller content (a layer-owning cell): its scrollbar shows
private def bw_sv_cell(r : Int32, c : Int32) : CrymbleUI::Widget
  sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
  col = CrymbleUI::VStack.new(spacing: 0.0)
  8.times { |i| col.add_child(SolidColorCell.new(Vmd.color(r * 7 + i, c))) }
  sv.set_content(col)
  sv
end

# Drag `sv`'s vertical thumb down by `dy`, in steps, a frame each; the window against a clear-and-rerender each frame
private def bw_drag_thumb(fx : Vmd::Fixture, sv : CrymbleUI::ScrollView, steps : Int32, what : String) : Nil
  abs = sv.viewport_bounds
  press = CrymbleUI::Vec2.new(abs.x + abs.width - 6.0, abs.y + sv.vbd_vertical_thumb_center_y)
  sv.on_mouse_down(press)
  y = press.y
  steps.times do |i|
    y += 3.0
    sv.on_mouse_move(CrymbleUI::Vec2.new(press.x, y))
    fx.frame
    n, where = Vmd.rerender_diff(fx)
    n.should eq(0), "#{what}, thumb step #{i + 1}: #{where}"
  end
  sv.on_mouse_up(CrymbleUI::Vec2.new(press.x, y))
end

# The nested fixture: Window > ScrollView(outer) > VStack > [a 150 px spacer, a box holding the matrix], the outer
# scrolled 200 so the matrix's top 50 px lie above its viewport
private def bw_nested(cell : Proc(Int32, Int32, CrymbleUI::Widget?)? = nil) : {TestApp, CrymbleUI::Testing::TestRenderer, Vmd::Matrix, CrymbleUI::ScrollView}
  window = CrymbleUI::Window.new("Nest", Vmd::W, Vmd::H)
  outer = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, id: "outer")
  col = CrymbleUI::VStack.new(spacing: 0.0)
  col.add_child(BwBox.new(600.0, 150.0))
  box = BwBox.new(600.0, 380.0)
  adapter = Vmd::Adapter.new(400, 40, [] of Vmd::Merge, 2)
  adapter.cell = cell
  m = Vmd::Matrix.new(adapter, id: "m")
  box.add_child(m)
  col.add_child(box)
  col.add_child(BwBox.new(600.0, 300.0))
  outer.set_content(col)
  window.add_child(outer)
  app, r = bw_app(window)
  outer.scroll_offset = CrymbleUI::Vec2.new(0.0, 200.0)
  r.settle_rendering(app)
  (m.viewport_bounds.y < outer.viewport_bounds.y).should be_true # instrument: the matrix's top is cut by the outer view
  {app, r, m, outer}
end

private def bw_bands(m : CrymbleUI::VirtualMatrix) : Array(CrymbleUI::Layer)
  sv = m.content_scroll_view.not_nil!
  [sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer].compact
end

describe "widgets on and around the sticky bands (arc 2c)" do
  after_each { CrymbleUI::Widget.focus_manager.clear_focus }

  # ===== An editing, parent-cut TextInput moved position-only =====
  # GUARD (green on main: every move touches the node): its parent's cut changes with the move, so its output does
  # (shown_width reads layer_clip and absolute_bounds) - its node captured those reads and keeps the node touch under
  # the source rule. Three moves, the caret at the cut each time.
  it "repaints an editing TextInput its parent cuts, moved position-only, on a WindowPanel (guard)" do
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 500.0, 300.0, id: "p")
    row = BwRow.new(260.0, 30.0, 200.0)
    ti = CrymbleUI::TextInput.new(value: "a value long enough to reach past the cut", id: "ti")
    row.add_child(ti)
    panel.add_child(row)
    window.add_child(panel)
    app, r = bw_app(window)
    bw_edit(app, r, ti)
    3.times do |i|
      x0 = ti.absolute_bounds.x
      row.gap = 20.0 + 25.0 * (i + 1)
      r.settle_rendering(app)
      (ti.absolute_bounds.x - x0).should eq 25.0 # instrument: moved, its size kept
      ti.bounds.width.should eq 200.0
      bw_rerender!(app, r, "move #{i + 1}")
    end
  end

  # RED on main: the field's CONTAINER moves position-only inside the row that cuts it - the field's own bounds stay,
  # so only the container is told of the move, and the field keeps the caret and text it showed at the old cut. The
  # oracle is a fresh build at the new gap, edited alike (a clear-and-rerender repaints the same stale primitives).
  it "repaints an editing TextInput whose container moves position-only inside the parent that cuts it" do
    gaps = (1..3).map { |i| 20.0 + 25.0 * i }
    # the oracles first: building one focuses its field, which would take the focus from the field under test
    fresh = gaps.map { |g| bw_held_field(g)[1].backend.capture_region_pixels(0, 0, Vmd::W, Vmd::H) }
    app, r, row, ti = bw_held_field(20.0)
    gaps.each_with_index do |gap, i|
      x0 = ti.absolute_bounds.x
      local0 = ti.bounds
      clip0 = ti.layer_clip
      row.gap = gap
      r.settle_rendering(app)
      (ti.absolute_bounds.x - x0).should eq 25.0 # instrument: moved with its container...
      ti.bounds.should eq local0                 # ...its own bounds unchanged
      ti.focused?.should be_true                 # instrument: still editing
      n = r.backend.capture_region_pixels(0, 0, Vmd::W, Vmd::H).zip(fresh[i]).count { |(a, b)| a != b }
      n.should eq(0), "move #{i + 1} (the cut #{clip0.try(&.width)} -> #{ti.layer_clip.try(&.width)} px wide): #{n} px differ from a fresh build"
    end
  end

  it "repaints an editing TextInput its parent cuts, moved position-only, in ScrollView content (guard)" do
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, id: "sv")
    col = CrymbleUI::VStack.new(spacing: 0.0)
    col.add_child(BwBox.new(400.0, 80.0))
    row = BwRow.new(260.0, 30.0, 200.0)
    ti = CrymbleUI::TextInput.new(value: "a value long enough to reach past the cut", id: "ti")
    row.add_child(ti)
    col.add_child(row)
    col.add_child(BwBox.new(400.0, 800.0))
    sv.set_content(col)
    window.add_child(sv)
    app, r = bw_app(window)
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 40.0)
    r.settle_rendering(app)
    bw_edit(app, r, ti)
    3.times do |i|
      x0 = ti.absolute_bounds.x
      row.gap = 20.0 + 25.0 * (i + 1)
      r.settle_rendering(app)
      (ti.absolute_bounds.x - x0).should eq 25.0 # instrument
      bw_rerender!(app, r, "move #{i + 1}")
    end
  end

  # RED on main by the switch: the editor just opened in a pinned-column cell, then the matrix wheels - each step moves
  # the band cell position-only (its bounds hold the scroll); the caret stays painted where the field shows. The band
  # layers' buffers against a clear-and-rerender (the bands' own claim): the window over them shows the cursor
  # overlay too, which paints the cursor cell's highlight twice when the editor opens (the cell 1734 px darker) - a
  # defect of the overlay, its window-level claim that defect's first red, still to be written.
  it "repaints an editing TextInput in a sticky band cell, opened and moved position-only by the wheel" do
    make = ->(r : Int32, c : Int32) {
      c == 0 && r >= 2 ? CrymbleUI::TextInput.new(value: "edit #{r} with a long value", mode: CrymbleUI::TextInputMode::QuickEntry).as(CrymbleUI::Widget?) : nil
    }
    fx = Vmd.build(Vmd.sticky, cell: make)
    m = fx.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({6, 0})
    fx.renderer.settle_rendering(fx.app)
    m.on_key_down(SF::Keyboard::Key::Enter, false, false) # open the editor
    fx.renderer.settle_rendering(fx.app)
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: editing, a caret drawn
    editor = m.active_cells[{6, 0}].as(CrymbleUI::TextInput)
    Vbd.band_of(fx, editor).should eq "col" # instrument: on the column band
    n, where = Vbd.band_rerender_diff(fx)
    n.should eq(0), "the editor just opened in a band cell: #{where}"
    4.times do |i|
      y0 = editor.absolute_bounds.y
      fx.wheel(0.0, -0.1)
      fx.frame
      editor.absolute_bounds.y.should_not eq y0 # instrument: moved position-only
      n, where = Vbd.band_rerender_diff(fx)
      n.should eq(0), "wheel step #{i + 1}: #{where}"
    end
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: still editing
  end

  # ===== The seed outside the bands =====
  # GUARD (green on main): a ComboBox's dropdown opened inside a scrolled ScrollView - the popup's widgets paint on a
  # layer whose owner is their ancestor, so the clip seed is the walk's as today; pixels, and (cv) nothing flagged
  it "shows a combo dropdown opened inside a scrolled ScrollView (guard)" do
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, id: "sv")
    col = CrymbleUI::VStack.new(spacing: 0.0)
    col.add_child(BwBox.new(400.0, 260.0))
    combo = CrymbleUI::ComboBox.new(items: (0...12).map { |i| "Item #{i}" }, width: 200.0, id: "combo") { |_i, _v| }
    col.add_child(combo)
    col.add_child(BwBox.new(400.0, 800.0))
    sv.set_content(col)
    window.add_child(sv)
    app, r = bw_app(window)
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 180.0)
    r.settle_rendering(app)
    {% if flag?(:cache_validation) %} CrymbleUI::CacheValidation.clear_failures! {% end %}
    click_on(app, combo)
    r.settle_rendering(app)
    combo.popup_open?.should be_true # instrument: open
    bw_rerender!(app, r, "the open dropdown")
    {% if flag?(:cache_validation) %} CrymbleUI::CacheValidation.failures.size.should eq 0 {% end %}
  end

  # GUARD (green on main): an editing TextInput in a Popup (its owner paints on its own layer)
  it "shows an editing TextInput in a Popup (guard)" do
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    popup = CrymbleUI::Popup.new(width: 260.0, height: 80.0, id: "pop")
    popup.target_x, popup.target_y = 100.0, 100.0
    ti = CrymbleUI::TextInput.new(value: "typed in a popup", id: "ti")
    popup.add_child(ti)
    window.add_overlay(popup)
    app, r = bw_app(window)
    {% if flag?(:cache_validation) %} CrymbleUI::CacheValidation.clear_failures! {% end %}
    bw_edit(app, r, ti)
    ti.on_text_input('x')
    r.settle_rendering(app)
    ti.value.should contain("x") # instrument: the typing landed
    bw_rerender!(app, r, "the popup's editor")
    {% if flag?(:cache_validation) %} CrymbleUI::CacheValidation.failures.size.should eq 0 {% end %}
  end

  # ===== Every ScrollView's sticky layers =====
  # RED on main: CODE 1's predicate is one rule - every sticky layer of a ScrollView repaints damage, not only a
  # matrix's chrome view's. A plain ScrollView with sticky sizes gets the three sticky layers (no widget is put on
  # them - only a VirtualMatrix assigns its cells and rulers there; they show their background over the content);
  # pixels against a fresh render (green on main), then the switch.
  it "repaints a plain ScrollView's sticky layers on damage, pixels as a fresh render" do
    build = ->(offset : CrymbleUI::Vec2?) do
      window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
      sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Both, id: "sv")
      sv.sticky_row_height = 30.0
      sv.sticky_col_width = 50.0
      col = CrymbleUI::VStack.new(spacing: 0.0)
      40.times { |i| col.add_child(BwRow.new(900.0, 20.0, 880.0).tap(&.add_child(SolidColorCell.new(Vmd.color(i, 3))))) }
      sv.set_content(col)
      window.add_child(sv)
      app, r = bw_app(window)
      offset.try do |o|
        sv.scroll_offset = o
        r.settle_rendering(app)
        CrymbleUI::Layer.active_layers(window).each(&.mark_needs_clear_and_render)
        r.settle_rendering(app)
      end
      {app, r, sv}
    end
    app, r, sv = build.call(nil)
    3.times do
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(-1.0, -1.0), CrymbleUI::Vec2.new(300.0, 200.0))
      r.render_frame(app)
    end
    sv.scroll_offset.x.should be > 0.0 # instrument: scrolled on both axes
    sv.scroll_offset.y.should be > 0.0
    layers = {sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer}.to_a.compact
    layers.size.should eq 3 # instrument: the sticky layers exist
    _, fresh, _ = build.call(sv.scroll_offset)
    n, where = Vmd.window_diff(r, fresh)
    n.should eq(0), "the plain ScrollView with sticky sizes differs from a fresh render: #{where}"
  end

  # ===== The enqueue arm =====
  # GUARD (green on main), then the switch: a layer-owning cell (a ScrollView) whose thumb is dragged - its scrollbar
  # repaints on its own scrollbar layer, never through the ScrollView#propagate_to_layer arm that marked its render
  # layer (CODE 9 deletes it). Rows 5..6 tall enough for a thumb. The switch for a band cell that owns layers: no widget
  # standing on a band holds a widget texture, but through a scrollbar layer of its own (the texture path until the
  # scrollbar layers moved to damage).
  {% for host in [{"a band cell", 5, 0}, {"a content cell", 5, 3}] %}
    it "repaints a cell ScrollView's dragged thumb in {{ host[0].id }}" do
      cell = ->(r : Int32, c : Int32) { r == {{ host[1] }} && c == {{ host[2] }} ? bw_sv_cell(r, c).as(CrymbleUI::Widget?) : nil }
      fx = Vmd.build(Vmd.sticky, cell: cell, line_sizes: { { 5 => 5.0 }, {} of Int32 => Float64 })
      sv = fx.matrix.active_cells[{ {{ host[1] }}, {{ host[2] }} }].as(CrymbleUI::ScrollView)
      {% if host[2] == 0 %}Vbd.band_of(fx, sv).should eq "col"{% else %}Vbd.band_of(fx, sv).should be_nil{% end %} # instrument: the host
      sv.scrollbar_layer.should_not be_nil # instrument: its scrollbar shows
      bw_drag_thumb(fx, sv, 4, "{{ host[0].id }}")
      sv.scroll_offset.y.should be > 0.0 # instrument: the thumb moved its content
    end
  {% end %}

  # ===== The clip seed inside a scrolled outer ScrollView =====
  # GUARD on main for the pixels; RED under -Dcache_validation (the bands are never validated on main - the texture
  # path's blit plan is not). Wheel steps on a matrix whose top the outer view cuts: the window against a
  # clear-and-rerender; under cv each band validated on the steps, 0 failures on them.
  it "keeps a matrix in a scrolled outer ScrollView right, its bands validated clean" do
    app, r, m, _ = bw_nested
    bands = bw_bands(m)
    bands.size.should eq 3 # instrument
    {% if flag?(:cache_validation) %}
      CrymbleUI::CacheValidation.clear_failures!
      before = bands.map { |l| CrymbleUI::CacheValidation.validated[l.id] }
    {% end %}
    4.times do |i|
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(-1.0, -1.0), CrymbleUI::Vec2.new(300.0, 250.0))
      r.render_frame(app)
      bw_rerender!(app, r, "wheel step #{i + 1}")
    end
    (m.scroll_offset.x > 0.0 && m.scroll_offset.y > 0.0).should be_true # instrument: scrolled on both axes
    {% if flag?(:cache_validation) %}
      grew = bands.each_with_index.select { |(l, i)| CrymbleUI::CacheValidation.validated[l.id] > before[i] }.map(&.[0].id).to_a
      grew.should eq(bands.map(&.id)), "the validator validated the bands #{grew} of #{bands.map(&.id)}"
      bands.sum { |l| CrymbleUI::CacheValidation.failures.count { |f| f.layer_id == l.id } }.should eq 0
    {% end %}
  end

  # RED on main by the switch. A band-cell caret in the nested fixture: on the damage path layer_clip must stop at the
  # band's top-level widget (CODE 7) - walking up to the root would intersect the OUTER view's clip (another space) and
  # cut the field's shown_width, moving the caret (on main band cells got no layer_clip at all: the texture path, since
  # removed). The caret inside the field, the band layers' buffers against a clear-and-rerender (the window over them
  # shows the
  # cursor overlay's double-painted highlight, a defect of the overlay - its window-level claim that defect's first
  # red, still to be written), the caret's ink drawn there.
  it "shows a band-cell caret inside a scrolled outer ScrollView where the field shows" do
    make = ->(r : Int32, c : Int32) {
      c == 0 && r >= 2 ? CrymbleUI::TextInput.new(value: "r#{r}", mode: CrymbleUI::TextInputMode::QuickEntry).as(CrymbleUI::Widget?) : nil
    }
    app, r, m, _ = bw_nested(make)
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({6, 0})
    r.settle_rendering(app)
    m.on_key_down(SF::Keyboard::Key::Enter, false, false)
    r.settle_rendering(app)
    m.cursor_cell_draws_edit_caret?.should be_true # instrument: editing
    editor = m.active_cells[{6, 0}].as(CrymbleUI::TextInput)
    band = m.content_scroll_view.not_nil!.sticky_col_layer.not_nil!
    editor.render_layer.should be(band) # instrument: on the column band
    caret = editor.caret_rect.not_nil!
    v = editor.viewport_bounds
    caret_x = v.x + caret.x + caret.width / 2.0
    (caret_x > v.x && caret_x < v.right).should be_true, "the caret at x=#{caret_x} lies outside the field shown at #{v}"
    n, where = Vbd.band_rerender_diff(app, r, bw_bands(m))
    n.should eq(0), "the band-cell caret: #{where}"
    lit = r.backend.capture_region_pixels(caret_x.to_i, (v.y + caret.y + 2.0).to_i, 1, (caret.height - 4.0).to_i)
    editor.cursor_visible = false
    r.render_frame(app)
    dark = r.backend.capture_region_pixels(caret_x.to_i, (v.y + caret.y + 2.0).to_i, 1, (caret.height - 4.0).to_i)
    (lit != dark).should be_true, "no caret ink at x=#{caret_x.to_i} (the caret is not drawn where the field shows)"
  end
end
