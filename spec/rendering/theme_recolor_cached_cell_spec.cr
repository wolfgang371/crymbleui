require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/text_input"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# A Theme.set must recolor a CACHED matrix cell with no rebuild.
#
# FINDING (investigated, on the per-widget texture path since removed): the simple cached-primitives fix — a
# rev-fresh check (@last_rendered_rev == primitive_cache_rev) on the viewport_cache fast path
# — was NECESSARY but NOT SUFFICIENT. Selective rendering only VISITED dirty cells, so on a partial
# render (edit one cell) the other cells were never reached by the fast-path check and kept their stale
# buffer pixels (measured: frame_widget_count=1, not 75). A full render (mark_needs_layout, what
# Ctrl+Shift+T does) visited more but not cleanly all (measured: 57/75 with that check).
#
# Recoloring the WHOLE matrix buffer on a theme swap — including non-dirty, non-visited slots — needed
# PER-SLOT BUFFER keying there: the buffer re-blitted a slot iff slot_rev != {widget primitive-cache key,
# pos}, so a global theme_rev bump invalidated every slot. So the recolor landed with the cached-primitives
# key PLUS per-slot buffer keying, not the cached-primitives key alone; the assertion below is the target contract.
#
# (Today the Ctrl+Shift+T toggle still recolors via mark_needs_layout re-rendering existing instances;
# this is about the version-keyed path doing it without forcing a full relayout.)
#
# The second example reads the PIXELS: a matrix of cells that fill themselves with a theme colour shows, after a bare
# Theme.set, in every whole cell on screen what a matrix built in the new theme from the start shows, and not what it
# showed before (the swap really recolors). Cells only, off the cursor's crosshair: its row / column highlight (an
# overlay layer) does not match a fresh render after a swap (measured on the texture path and the damage arm alike, bare swap
# or invalidate_all!: #000000 where a dark build shows #696969 / #919191, 15660 px) - not this claim's. That holds of the damage repaint of the cells
# whose primitives changed - where frame_widget_count says only that cells were repainted. The first example keeps
# its count claim only: its cursor highlight is the overlay above (and on the texture path, 3447 px of its light cell
# backgrounds stayed after that partial render - what the header's per-slot keying is about).
#
# The later examples compare whole regions, not cells: a layer's background (Layer#background_color, pulled live from
# the theme) shows where no widget paints - the gaps between cells, the gutter under the rulers, a popup's padding - and
# a swap marks no widget for it. So the matrix's content region (crosshair blanked), its sticky row / col / corner
# layers, a Popup, a WindowPanel must each show after a bare swap what one built in the new theme shows; also with cells
# that read no theme at all, and after a scroll past the buffer (its recenter moves pixels painted on the old colour).

private class P2MatrixAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    20
  end

  def col_count : Int32
    5
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::TextInput.new(value: "R#{row}C#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
  end
end

# A cell that fills its box with the theme's input background, read live (the getter auto-captures the theme)
private class P2ThemeFillCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Theme.current["input.background"]) }
  end
end

# A cell that fills its box with one fixed colour: it reads no theme, so a swap marks nothing of it
private class P2FixedFillCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(200_u8, 50_u8, 50_u8)) }
  end
end

# The matrix of cells that fill themselves: with the theme's colour (theme_read) or a fixed one; `sticky`: row 0 and
# col 0 are sticky (the tails of the scroll orders), so the chrome ScrollView's sticky row / col / corner layers hold
# cells
private class P2FillAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def initialize(@theme_read : Bool, @sticky : Bool = false)
  end

  def row_count : Int32
    20
  end

  def col_count : Int32
    5
  end

  def get_scrollorder : {Array(Int32), Array(Int32)}
    @sticky ? {(1...20).to_a + [0], (1...5).to_a + [0]} : super
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    @theme_read ? P2ThemeFillCell.new : P2FixedFillCell.new
  end
end

private def lr
  CrymbleUI::LayerRenderer
end

# The matrix of these examples in `theme`, laid out, focused at `cursor` and settled; `typed` keys typed after. `cells`:
# :text (TextInputs), :theme (fills in the theme's colour), :fixed (fills in a fixed colour)
private def p2_fixture(theme : Symbol, typed : String = "", cells : Symbol = :text, sticky : Bool = false,
                       cursor : {Int32, Int32} = {0, 0}) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::VirtualMatrix}
  CrymbleUI::Theme.set(theme)
  adapter = cells == :text ? P2MatrixAdapter.new : P2FillAdapter.new(theme_read: cells == :theme, sticky: sticky)
  matrix = CrymbleUI::VirtualMatrix.new(adapter, id: "m")
  renderer = CrymbleUI::Testing::TestRenderer.new(330, 220)
  app = TestApp.new
  app.root_widget = matrix
  app.build_tree
  matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(330.0, 200.0)), CrymbleUI::Vec2.zero)
  CrymbleUI::Widget.focus_manager.focus(matrix)
  matrix.cursor_rc = cursor
  renderer.settle_rendering(app)
  typed.each_char do |c|
    CrymbleUI::Widget.focus_manager.handle_text_input(c)
    renderer.render_frame(app)
  end
  {app, renderer, matrix}
end

# The window's pixels, row-major
private def p2_window(renderer : CrymbleUI::Testing::TestRenderer) : Array(CrymbleUI::Color?)
  b = renderer.backend
  (0...b.height).flat_map { |y| (0...b.width).map { |x| b.get_pixel(x, y) } }
end

# The window pixels of the cells the viewport shows whole, cell by cell (their own rects - not the rulers, gutters or
# chrome around them), off the cursor's row and column (its crosshair highlight is an overlay above the cells)
private def p2_cell_pixels(renderer : CrymbleUI::Testing::TestRenderer, matrix : CrymbleUI::VirtualMatrix) : Hash({Int32, Int32}, Array(CrymbleUI::Color?))
  view = matrix.content_layer.not_nil!.bounds
  vis = matrix.visible_cell_indices
  cursor = matrix.cursor_rc
  out = {} of {Int32, Int32} => Array(CrymbleUI::Color?)
  vis[:rows].each do |row|
    vis[:cols].each do |col|
      next if row == cursor[0] || col == cursor[1]
      cell = matrix.active_cells[{row, col}]? || next
      b = cell.absolute_bounds
      next unless b.x >= view.x && b.y >= view.y && b.right <= view.right && b.bottom <= view.bottom
      out[{row, col}] = (b.y.to_i...b.bottom.to_i).flat_map { |y| (b.x.to_i...b.right.to_i).map { |x| renderer.backend.get_pixel(x, y) } }
    end
  end
  out
end

private def p2_diff(a : Array(CrymbleUI::Color?), b : Array(CrymbleUI::Color?)) : Int32
  a.size.should eq b.size
  a.zip(b).count { |(p, q)| p != q }
end

# A box of a fixed size that fills itself with the theme's input background (theme_read) or a fixed colour
private class P2Box < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@w : Float64, @h : Float64, @theme_read : Bool)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = @theme_read ? CrymbleUI::Theme.current["input.background"] : CrymbleUI::Color.new(200_u8, 50_u8, 50_u8)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color) }
  end
end

# The window pixels of `rect` (window space), row-major, with the cursor's crosshair blanked (nil) when a matrix is
# given: the cursor overlay's row and column bands, at the pitch they are painted with, across the whole window. Their
# highlight does not match a fresh render after a swap (see the header) - not this file's claim.
private def p2_region(renderer : CrymbleUI::Testing::TestRenderer, rect : CrymbleUI::Rect,
                      matrix : CrymbleUI::VirtualMatrix? = nil) : Array(CrymbleUI::Color?)
  b = renderer.backend
  xs = ys = nil
  if matrix && (overlay = matrix.cursor_overlay_layer)
    row, col = matrix.cursor_rc
    band_y, row_h = matrix.painted_row(row)
    band_x, col_w = matrix.painted_col(col)
    o = overlay.bounds
    xs = (o.x + band_x).floor.to_i...(o.x + band_x + col_w).ceil.to_i
    ys = (o.y + band_y).floor.to_i...(o.y + band_y + row_h).ceil.to_i
  end
  x0, x1 = Math.max(rect.x.floor.to_i, 0), Math.min(rect.right.ceil.to_i, b.width)
  y0, y1 = Math.max(rect.y.floor.to_i, 0), Math.min(rect.bottom.ceil.to_i, b.height)
  (y0...y1).flat_map do |y|
    (x0...x1).map { |x| xs.try(&.includes?(x)) || ys.try(&.includes?(y)) ? nil : b.get_pixel(x, y) }
  end
end

private def p2_hex(c : CrymbleUI::Color?) : String
  c ? "%02x%02x%02x" % {c.r, c.g, c.b} : "nil"
end

# How many pixels differ, and a summary by (shown -> reference) colour pair
private def p2_compare(shown : Array(CrymbleUI::Color?), reference : Array(CrymbleUI::Color?)) : {Int32, String}
  shown.size.should eq reference.size
  pairs = Hash(String, Int32).new(0)
  shown.each_with_index { |p, i| pairs["#{p2_hex(p)} -> #{p2_hex(reference[i])}"] += 1 if p != reference[i] }
  {pairs.values.sum, pairs.map { |k, v| "#{k}: #{v} px" }.join(", ")}
end

# The matrix's content region (its content layer: the cells, the gaps between them, the rulers), crosshair blanked
private def p2_content(renderer : CrymbleUI::Testing::TestRenderer, matrix : CrymbleUI::VirtualMatrix) : Array(CrymbleUI::Color?)
  p2_region(renderer, matrix.content_layer.not_nil!.bounds, matrix)
end

# The regions of the chrome ScrollView's sticky row, col and corner layers, crosshair blanked, one after the other
private def p2_sticky(renderer : CrymbleUI::Testing::TestRenderer, matrix : CrymbleUI::VirtualMatrix) : Array(CrymbleUI::Color?)
  sv = matrix.content_scroll_view.not_nil!
  layers = {sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer}
  layers.each { |l| l.should_not be_nil } # instrument: the sticky row 0 / col 0 give all three
  layers.flat_map { |l| p2_region(renderer, l.not_nil!.bounds, matrix) }
end

# A window with a Popup holding a 40x20 box (the rest of the popup shows its layer's background), settled in `theme`
private def p2_popup_fixture(theme : Symbol, theme_read : Bool) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::Popup}
  CrymbleUI::Theme.set(theme)
  renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
  app = TestApp.new
  window = CrymbleUI::Window.new("W", 300, 200)
  popup = CrymbleUI::Popup.new(width: 120.0, height: 60.0, id: "pop")
  popup.target_x = 50.0
  popup.target_y = 50.0
  popup.add_child(P2Box.new(40.0, 20.0, theme_read))
  window.add_overlay(popup)
  app.root_widget = window
  renderer.settle_rendering(app)
  popup.layer.should_not be_nil # instrument: the popup is laid out, on its own layer
  {app, renderer, popup}
end

# A window with a WindowPanel holding an 80x30 box that reads the theme, settled in `theme`
private def p2_panel_fixture(theme : Symbol) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::WindowPanel}
  CrymbleUI::Theme.set(theme)
  renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
  app = TestApp.new
  window = CrymbleUI::Window.new("W", 300, 200)
  panel = CrymbleUI::WindowPanel.new("Panel", 10.0, 10.0, 200.0, 150.0, id: "panel")
  panel.add_child(P2Box.new(80.0, 30.0, true))
  window.add_child(panel)
  app.root_widget = window
  renderer.settle_rendering(app)
  {app, renderer, panel}
end

# A Popup in light, swapped to dark and settled: its region must show what one built dark shows
private def p2_popup_swap(theme_read : Bool) : Nil
  app, renderer, popup = p2_popup_fixture(:light, theme_read)
  light = p2_region(renderer, popup.layer.not_nil!.bounds)

  CrymbleUI::Theme.set(:dark)
  renderer.settle_rendering(app)
  swapped = p2_region(renderer, popup.layer.not_nil!.bounds)

  _, dark_renderer, dark_popup = p2_popup_fixture(:dark, theme_read)
  dark = p2_region(dark_renderer, dark_popup.layer.not_nil!.bounds)
  p2_compare(light, dark)[0].should be > 0 # instrument: the compare sees the theme
  count, pairs = p2_compare(swapped, dark)
  count.should eq(0), "#{count} px of the popup differ from one built dark: #{pairs}"
end

describe "theme swap recolors cached matrix cells" do
  it "re-renders non-dirtied cached cells after a theme swap (per-slot keyed on node.version)" do
    app, renderer, matrix = p2_fixture(:light)

    # On-SCREEN cells (the viewport), not active_cells — the latter includes the off-buffer creation
    # margin (150px) which is never rendered into the viewport_cache buffer, so it would overcount.
    vis = matrix.visible_cell_indices
    visible = vis[:rows].size * vis[:cols].size

    # Swap theme, then a PARTIAL render (edit one cell). Every visible cell must recolor because
    # theme_rev moved every slot's primitive-cache key — NOT fast-path the stale light buffer pixels.
    CrymbleUI::Theme.set(:dark)
    renderer.reset_counters
    lr.reset_frame_counters
    CrymbleUI::Widget.focus_manager.handle_text_input('X')
    renderer.render_frame(app)

    CrymbleUI::LayerRenderer::FrameCounters.frame_widget_count.should be >= visible
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # The swap alone: the frames that follow show the new theme on every cell - nothing marked a cell but the theme its
  # primitives read - as a fresh render in that theme does
  it "shows the new theme on every cell after a bare swap, as a fresh render in that theme" do
    app, renderer, matrix = p2_fixture(:light, cells: :theme)
    light = p2_cell_pixels(renderer, matrix)
    light.size.should be >= 5 # instrument: whole cells on screen to compare (measured 6)
    light_bg = CrymbleUI::Theme.current["input.background"]
    light.values.all?(&.all?(light_bg)).should be_true # instrument: each cell shows its theme colour

    CrymbleUI::Theme.set(:dark)
    renderer.settle_rendering(app)

    swapped = p2_cell_pixels(renderer, matrix)
    _, fresh_renderer, fresh_matrix = p2_fixture(:dark, cells: :theme)
    fresh = p2_cell_pixels(fresh_renderer, fresh_matrix)
    swapped.keys.should eq light.keys # instrument: the same cells, unscrolled
    fresh.keys.should eq light.keys
    CrymbleUI::Theme.current["input.background"].should_not eq light_bg # instrument: the swap changes this colour
    swapped.each { |key, px| px.should eq(fresh[key]), "cell #{key} differs from a fresh render in the new theme" }
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # The whole content region, not only the cells: the gaps between them, the gutter under the rulers, belong to no
  # widget - they show the layer's background, which a swap changes with no widget marked. (Each reference is built
  # after the swapped app settled: a build moves the focus and the theme.)
  it "shows the new theme on the whole content region after a bare swap, as a matrix built in that theme" do
    app, renderer, matrix = p2_fixture(:light, cells: :theme)
    light = p2_content(renderer, matrix)
    light.count(&.nil?).should be > 0               # instrument: the crosshair is blanked
    light.count(&.nil?).should be < light.size // 2 # instrument: and most of the region is compared

    CrymbleUI::Theme.set(:dark)
    renderer.settle_rendering(app)
    swapped = p2_content(renderer, matrix)

    _, dark_renderer, dark_matrix = p2_fixture(:dark, cells: :theme)
    dark = p2_content(dark_renderer, dark_matrix)
    p2_compare(light, dark)[0].should be > 0 # instrument: the compare sees the theme
    count, pairs = p2_compare(swapped, dark)
    count.should eq(0), "#{count} px of the content region differ from a matrix built dark: #{pairs}"
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # Cells that read no theme: nothing of them is marked by the swap, so only the layer background changes
  it "shows the new layer background after a bare swap when its cells read no theme, as a matrix built in that theme" do
    app, renderer, matrix = p2_fixture(:light, cells: :fixed)
    light = p2_content(renderer, matrix)

    CrymbleUI::Theme.set(:dark)
    renderer.render_frame_if_needed(app).should be_true # the render trigger sees the swap
    renderer.settle_rendering(app)
    swapped = p2_content(renderer, matrix)

    _, dark_renderer, dark_matrix = p2_fixture(:dark, cells: :fixed)
    dark = p2_content(dark_renderer, dark_matrix)
    p2_compare(light, dark)[0].should be > 0 # instrument
    count, pairs = p2_compare(swapped, dark)
    count.should eq(0), "#{count} px of the content region differ from a matrix built dark: #{pairs}"
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # A scroll past the buffer right after the swap recenters it (the overlap moved, the rest cleared): moved pixels keep
  # the background they were painted on - down past the buffer, then back up past it
  it "shows the new layer background after a swap and a scroll past the buffer, down and back up" do
    scrolls = [CrymbleUI::Vec2.new(0.0, 200.0), CrymbleUI::Vec2.zero]
    app, renderer, matrix = p2_fixture(:light, cells: :fixed)
    layer = matrix.content_layer.not_nil!
    CrymbleUI::Theme.set(:dark)
    swapped = scrolls.map do |scroll|
      origin = layer.buffer_origin
      matrix.scroll_offset = scroll
      renderer.settle_rendering(app)
      layer.buffer_origin.should_not eq(origin) # instrument: the scroll left the buffer - it recentered
      p2_content(renderer, matrix)
    end

    dark_app, dark_renderer, dark_matrix = p2_fixture(:dark, cells: :fixed)
    scrolls.each_with_index do |scroll, i|
      dark_matrix.scroll_offset = scroll
      dark_renderer.settle_rendering(dark_app)
      count, pairs = p2_compare(swapped[i], p2_content(dark_renderer, dark_matrix))
      count.should eq(0), "scrolled to #{scroll}: #{count} px of the content region differ from a matrix built dark: #{pairs}"
    end
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # The chrome ScrollView's sticky row / col / corner layers clear to the pulled sticky background
  it "shows the new background on the sticky row, col and corner layers after a bare swap, as a matrix built in that theme" do
    app, renderer, matrix = p2_fixture(:light, cells: :fixed, sticky: true, cursor: {5, 2})
    light = p2_sticky(renderer, matrix)

    CrymbleUI::Theme.set(:dark)
    renderer.settle_rendering(app)
    swapped = p2_sticky(renderer, matrix)

    _, dark_renderer, dark_matrix = p2_fixture(:dark, cells: :fixed, sticky: true, cursor: {5, 2})
    dark = p2_sticky(dark_renderer, dark_matrix)
    p2_compare(light, dark)[0].should be > 0 # instrument
    count, pairs = p2_compare(swapped, dark)
    count.should eq(0), "#{count} px of the sticky layers differ from a matrix built dark: #{pairs}"
  ensure
    CrymbleUI::Theme.set(:light)
  end

  it "shows the new background on a Popup whose children read no theme after a bare swap, as one built in that theme" do
    p2_popup_swap(theme_read: false)
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # REGRESSION GUARD (green before the fix as well): content that reads the theme gives the layer a pass, in which a
  # damage layer finds its record painted on another background and repaints it whole
  it "guard: shows the new background on a Popup with theme-reading content after a bare swap" do
    p2_popup_swap(theme_read: true)
  ensure
    CrymbleUI::Theme.set(:light)
  end

  # REGRESSION GUARD (green before the fix as well), as the Popup's above
  it "guard: shows the new background on a WindowPanel with theme-reading content after a bare swap" do
    app, renderer, panel = p2_panel_fixture(:light)
    light = p2_region(renderer, panel.layer.not_nil!.bounds)

    CrymbleUI::Theme.set(:dark)
    renderer.settle_rendering(app)
    swapped = p2_region(renderer, panel.layer.not_nil!.bounds)

    _, dark_renderer, dark_panel = p2_panel_fixture(:dark)
    dark = p2_region(dark_renderer, dark_panel.layer.not_nil!.bounds)
    p2_compare(light, dark)[0].should be > 0 # instrument
    count, pairs = p2_compare(swapped, dark)
    count.should eq(0), "#{count} px of the panel differ from one built dark: #{pairs}"
  ensure
    CrymbleUI::Theme.set(:light)
  end
end
