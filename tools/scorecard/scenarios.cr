# crymble-ui's scorecard scenarios (tools/scorecard.sh; docs/perf/README.md). Each a fixed large input (CREDO), driven
# only through App / renderer input (MouseDispatch) and render_frame: forth / back (one closed cycle), acted?, state, and
# the counters it must produce.

# A grid of text cells: 10,000 rows x 8 columns
class ScGridAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    10_000
  end

  def col_count : Int32
    8
  end

  def cell_read(row : Int32, col : Int32) : String
    "r#{row} c#{col}"
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new(cell_read(row, col))
  end
end

class ScGridApp < CrymbleUI::App
  getter adapter = ScGridAdapter.new

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("grid", 1200, 800)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "grid"))
    window
  end
end

class ScPanelApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("panels", 1200, 800) do
      window_panel("Panel", x: 100.0, y: 100.0, width: 360.0, height: 240.0, id: "panel") do
        vstack(spacing: 2.0) { 12.times { |i| text("line #{i} of the panel") } }
      end
    end
  end
end

# A 4-ary tree of stacks, 8 levels: (4^8 - 1) / 3 = 21,845 widgets, text at the leaves
class ScTreeApp < CrymbleUI::App
  DEPTH = 7
  property marked = false # the first leaf reads "leaf*" while set
  getter builds = 0       # how many times build ran
  @leaves = 0

  # Whether the built tree shows the mark (its first leaf's text)
  def shown_mark? : Bool
    first_leaf(root.not_nil!).try(&.as?(CrymbleUI::Text)).try(&.text) == "leaf*"
  end

  private def first_leaf(w : CrymbleUI::Widget) : CrymbleUI::Widget?
    w.children.empty? ? w : first_leaf(w.children.first)
  end

  def build : CrymbleUI::Widget
    @builds += 1
    @leaves = 0
    window = CrymbleUI::Window.new("tree", 1200, 800)
    window.add_child(level(0))
    window
  end

  private def level(depth : Int32) : CrymbleUI::Widget
    if depth == DEPTH
      first = @leaves == 0
      @leaves += 1
      return CrymbleUI::Text.new(first && marked ? "leaf*" : "leaf")
    end
    stack = depth.even? ? CrymbleUI::VStack.new(spacing: 0.0) : CrymbleUI::HStack.new(spacing: 0.0)
    4.times { stack.add_child(level(depth + 1)) }
    stack
  end
end

# A grid of collapsed LAZY ComboBoxes, each tinted - core's reference cells (its Shape builds each one so: the collapsed
# text, an items provider run only on the first open, a background colour): 2,000 rows x 6 columns
class ScComboGridAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter
  TINT  = CrymbleUI::Color.new(200, 230, 200, 255)
  ITEMS = ["Apple", "Banana", "Cherry"]

  def row_count : Int32
    2_000
  end

  def col_count : Int32
    6
  end

  def cell_read(row : Int32, col : Int32) : String
    ITEMS[(row + col) % ITEMS.size]
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    provider = -> : CrymbleUI::ComboBox::LazyItems { {items: ITEMS, colors: nil, selected: 0, payloads: [0, 1, 2]} }
    CrymbleUI::ComboBox.new(selected_text: cell_read(row, col), items_provider: provider, background_color: TINT) { |_, _| }
  end
end

# The same grid of collapsed MultiComboBoxes, each with two of its items selected (the summary "2 of 3 (...)")
class ScMultiComboGridAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    2_000
  end

  def col_count : Int32
    6
  end

  def cell_read(row : Int32, col : Int32) : String
    ""
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::MultiComboBox.new(ScComboGridAdapter::ITEMS, Set{(row + col) % 3, (row + col + 1) % 3}) { |_| }
  end
end

class ScComboGridApp < CrymbleUI::App
  def initialize(@adapter : CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("combo grid", 1200, 800)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "grid"))
    window
  end
end

# One standalone ComboBox (or MultiComboBox) under a few lines of text, its list long enough to filter
class ScComboApp < CrymbleUI::App
  ITEMS = ["Apple", "Banana", "Blueberry", "Boysenberry", "Cherry", "Date", "Elderberry", "Fig", "Grape", "Kiwi",
           "Lemon", "Lime", "Mango", "Melon", "Orange", "Papaya", "Peach", "Pear", "Plum", "Quince"]

  def initialize(@multi : Bool)
    super()
  end

  def build : CrymbleUI::Widget
    window("combo", 1200, 800) do
      vstack(spacing: 2.0) do
        6.times { |i| text("line #{i} above the box") }
        if @multi
          combo_box(items: ITEMS, selected: Set{0}, width: 240.0, id: "combo") { |_| }
        else
          combo_box(items: ITEMS, selected: 0, width: 240.0, id: "combo") { |_, _| }
        end
        6.times { |i| text("line #{i} below the box") }
      end
    end
  end
end

private def sc_count(widget : CrymbleUI::Widget) : Int32
  1 + widget.children.sum { |c| sc_count(c) }
end

# The vertical thumb's centre, in the scroll view's space (its geometry is private in src)
class CrymbleUI::ScrollView
  def sc_vertical_thumb_center_y : Float64
    (bar = scrollbar(true)).thumb_start { scroll_offset } + bar.thumb_length / 2.0
  end
end

# The demo model with what a consumer attaches to its cells for auto-size (embrace's Shape does the same): a
# keystroke (Change) fits the cell's lines to the value typed, Escape (Cancel, after the value is restored) to the
# value it went back to - the library itself fits nothing
class ScTypingAdapter < ConfigurableMatrixAdapter
  property matrix : CrymbleUI::VirtualMatrix? = nil

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    super.tap do |cell|
      cell.as(CrymbleUI::TextInput).on_event = ->(v : String, ev : CrymbleUI::TextInputEvent) do
        if (ev.change? || ev.cancel?) && (m = @matrix)
          size = CrymbleUI::FontSizing.calculate_size(0)
          m.fit_cell_to_content(row, col, CrymbleUI::TextInput.content_width_for(v, size),
            CrymbleUI::TextInput.content_height_for(v, size), CrymbleUI::TextLines.of(v).line_count)
        end
        nil
      end
    end
  end
end

# A matrix with a pinned header row and column: 400 x 60 data cells of QuickEntry TextInputs (virtual_matrix_demo's
# model, repaint_perf's PLAIN shape)
class ScMatrixApp < CrymbleUI::App
  property adapter : CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter = ConfigurableMatrixAdapter.new(1, 1, 400, 60, 1, 1)
  property auto_size = false

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("matrix", 1200, 800)
    window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "matrix").tap { |m| m.auto_size = @auto_size })
    window
  end
end

# A shrink_to_content matrix of QuickEntry TextInputs (40 x 6 data cells under a pinned header row and column, its
# height capped) in a row beside a side column of 12 buttons, under a title and over a footer - what a grid growing
# live under a resize drag moves: the side column right of it
class ScShrinkApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("shrink", 1200, 800) do
      vstack(spacing: 4.0) do
        text("a table beside its tools", id: "title")
        hstack(spacing: 8.0) do
          widget(CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(1, 1, 40, 6, 1, 1), id: "shrink").tap do |m|
            m.shrink_to_content = true
            m.max_height = 500.0
          end)
          vstack(spacing: 4.0, id: "side") { 12.times { |i| button("tool #{i}", id: "tool#{i}") { } } }
        end
        text("footer under the row", id: "footer")
      end
    end
  end
end

class ScMenuApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("menu", 1200, 800) do
      menubar(id: "bar") do
        menu("File", id: "file") { 12.times { |i| menu_item("Item #{i}") { } } }
      end
      vstack(spacing: 2.0) { 30.times { |i| text("line #{i} under the menu") } }
    end
  end
end

# The 21,845-widget tree of ScTreeApp built by the DSL: TOP-DOWN - each container is added to its parent when it is
# made, before its children (each child's add marks a parent already in the new tree), where ScTreeApp builds each
# subtree whole and adds it last (BOTTOM-UP: a child's add marks only its own detached subtree)
class ScDslTreeApp < ScTreeApp
  def build : CrymbleUI::Widget
    @leaves = 0
    window("tree", 1200, 800) { dsl_level(0) }
  end

  private def dsl_level(depth : Int32) : Nil
    if depth == DEPTH
      first = @leaves == 0
      @leaves += 1
      text(first && marked ? "leaf*" : "leaf")
    elsif depth.even?
      vstack(spacing: 0.0) { 4.times { dsl_level(depth + 1) } }
    else
      hstack(spacing: 0.0) { 4.times { dsl_level(depth + 1) } }
    end
  end
end

# A kept list: 10,000 Text rows made once (a memoized list), re-added on every build in `order` into a fresh VStack
# (the old one dies), under a heading
class ScKeptApp < CrymbleUI::App
  N = 10_000
  getter rows : Array(CrymbleUI::Text) = Array.new(N) { |i| CrymbleUI::Text.new("row #{i}") }
  property order : Array(Int32) = (0...N).to_a
  property heading = "pass 1"

  def build : CrymbleUI::Widget
    window("kept", 1200, 800) do
      vstack(spacing: 0.0) do
        text(heading, id: "heading")
        scroll_view(id: "kept_sv", max_height: 700.0) do
          vstack(id: "kept", spacing: 0.0) { order.each { |i| widget(rows[i]) } }
        end
      end
    end
  end

  def kept : CrymbleUI::Widget
    find("kept").not_nil!
  end

  # Whether the list shows the kept instances themselves, in `order`
  def shows_order? : Bool
    list = kept.children
    list.size == N && order.each_with_index.all? { |i, at| list[at].same?(rows[i]) }
  end

  def shown : String
    "#{find("heading").as(CrymbleUI::Text).text}: #{kept.children.map { |w| w.as(CrymbleUI::Text).text }.join(",")}"
  end
end

# 2000 Buttons in a DSL scroll_view (its staged build), the first one's label set by `marked`
class ScDslListApp < CrymbleUI::App
  N = 2000
  property marked = false

  def build : CrymbleUI::Widget
    window("list", 1200, 800) do
      scroll_view(id: "list_sv", max_height: 700.0, max_width: 1100.0) do
        N.times { |i| button(i == 0 && marked ? "B0*" : "B#{i}", id: "list_b#{i}") { } }
      end
    end
  end

  def shown : String
    "#{find("list_b0").as(CrymbleUI::Button).text}, #{buttons(root.not_nil!)} buttons"
  end

  private def buttons(w : CrymbleUI::Widget) : Int32
    (w.is_a?(CrymbleUI::Button) ? 1 : 0) + w.children.sum { |c| buttons(c) }
  end
end

module ScorecardScenarios
  STEPS = 10

  # One factory per scenario: `measure X` builds X's app only
  FACTORIES = {
    "matrix_wheel"                 => ->(r : CrymbleUI::Testing::TestRenderer) { matrix_wheel(r) },
    "panel_drag"                   => ->(r : CrymbleUI::Testing::TestRenderer) { panel_drag(r) },
    "rebuild_bottom_up"            => ->(r : CrymbleUI::Testing::TestRenderer) { rebuild(r) },
    "column_drag"                  => ->(r : CrymbleUI::Testing::TestRenderer) { column_drag(r, "column_drag", false) },
    "pin_drag"                     => ->(r : CrymbleUI::Testing::TestRenderer) { column_drag(r, "pin_drag", true) },
    "shrink_drag_moves"            => ->(r : CrymbleUI::Testing::TestRenderer) { shrink_drag(r, "shrink_drag_moves", false) },
    "shrink_drag_release"          => ->(r : CrymbleUI::Testing::TestRenderer) { shrink_drag(r, "shrink_drag_release", true) },
    "thumb_drag"                   => ->(r : CrymbleUI::Testing::TestRenderer) { thumb_drag(r) },
    "typing_autosize"              => ->(r : CrymbleUI::Testing::TestRenderer) { typing_autosize(r) },
    "popup_open_close"             => ->(r : CrymbleUI::Testing::TestRenderer) { popup_open_close(r) },
    "rebuild_top_down"             => ->(r : CrymbleUI::Testing::TestRenderer) { rebuild_top_down(r) },
    "second_build_tree"            => ->(r : CrymbleUI::Testing::TestRenderer) { second_build_tree(r) },
    "kept_list_readd_in_order"     => ->(r : CrymbleUI::Testing::TestRenderer) { kept_list_readd(r, "kept_list_readd_in_order", (0...ScKeptApp::N).to_a) },
    "kept_list_readd_reversed"     => ->(r : CrymbleUI::Testing::TestRenderer) { kept_list_readd(r, "kept_list_readd_reversed", (0...ScKeptApp::N).to_a.reverse) },
    "kept_list_readd_shuffled"     => ->(r : CrymbleUI::Testing::TestRenderer) { kept_list_readd(r, "kept_list_readd_shuffled", SHUFFLE) },
    "dsl_scroll_view_2000_rebuild" => ->(r : CrymbleUI::Testing::TestRenderer) { dsl_scroll_view_2000(r) },
    "combo_cells_repaint"          => ->(r : CrymbleUI::Testing::TestRenderer) { combo_cells(r, "combo_cells_repaint", ScComboGridAdapter.new) },
    "multi_combo_cells_repaint"    => ->(r : CrymbleUI::Testing::TestRenderer) { combo_cells(r, "multi_combo_cells_repaint", ScMultiComboGridAdapter.new) },
    "combo_open_filter_close"      => ->(r : CrymbleUI::Testing::TestRenderer) { combo_open_filter_close(r, "combo_open_filter_close", false) },
    "multi_combo_open_filter_close" => ->(r : CrymbleUI::Testing::TestRenderer) { combo_open_filter_close(r, "multi_combo_open_filter_close", true) },
  } of String => CrymbleUI::Scorecard::CLI::Factory

  private def self.settled_setup(app, renderer) : Nil
    CrymbleUI::Widget.app = app
    app.build_tree
    renderer.settle_rendering(app)
  end

  # The wheel over a 10,000-row grid: STEPS notches down, STEPS back up
  def self.matrix_wheel(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScGridApp.new
    grid = -> { app.find("grid").as(CrymbleUI::VirtualMatrix) }
    at = -> { b = grid.call.absolute_bounds; CrymbleUI::Vec2.new(b.x + 200.0, b.y + 200.0) }
    start = 0.0
    CrymbleUI::Scorecard::Scenario.new("matrix_wheel", steps: 2 * STEPS).tap do |s|
      s.setup { settled_setup(app, renderer); start = grid.call.scroll_offset.y } # acted? compares with where it began
      s.forth do
        STEPS.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at.call); renderer.render_frame(app) }
      end
      s.acted? { grid.call.scroll_offset.y > start }
      s.back { STEPS.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, 3.0), at.call); renderer.render_frame(app) } }
      s.state { "offset #{grid.call.scroll_offset}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # A panel dragged by its title, STEPS moves right, STEPS back
  def self.panel_drag(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScPanelApp.new
    panel = -> { app.find("panel").as(CrymbleUI::WindowPanel) }
    start = 0.0
    at = CrymbleUI::Vec2.zero
    CrymbleUI::Scorecard::Scenario.new("panel_drag", steps: 2 * STEPS).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        p = panel.call
        start = p.x # acted? compares with where it began, not with a value forth takes
        at = CrymbleUI::Vec2.new(p.x + 40.0, p.y + p.title_bar_height / 2.0)
      end
      s.forth do
        # each cycle's press is a separate click: the clock past the double-click interval (else the second cycle's
        # press maximizes the panel - the Driver's own rule)
        CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
        renderer.mouse_down(at.x, at.y) # MouseDispatch: the path SFMLRenderer's loop takes (a press, a drag)
        (1..STEPS).each { |i| renderer.mouse_move(at.x + 8.0 * i, at.y); renderer.render_frame(app) }
      end
      s.acted? { panel.call.x > start }
      s.back do
        (0...STEPS).reverse_each { |i| renderer.mouse_move(at.x + 8.0 * i, at.y); renderer.render_frame(app) }
        renderer.mouse_up(at.x, at.y)
        renderer.render_frame(app)
      end
      s.state { "panel at #{panel.call.x}, #{panel.call.y}, maximized #{panel.call.maximized}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # A rebuild of 21,845 widgets (every widget a new instance, reconciled), then the frame: forth with one leaf's label
  # changed, back without - each half a whole rebuild, and back undoes forth. Built BOTTOM-UP (ScTreeApp: each subtree
  # whole before it is added); rebuild_top_down is the same tree built by the DSL
  def self.rebuild(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScTreeApp.new
    CrymbleUI::Scorecard::Scenario.new("rebuild_bottom_up", steps: 2).tap do |s|
      s.setup { settled_setup(app, renderer) }
      s.forth { app.marked = true; app.rebuild; renderer.render_frame(app) }
      s.acted? { app.shown_mark? && sc_count(app.root.not_nil!) == 21_845 + 1 } # the tree and its window
      s.back { app.marked = false; app.rebuild; renderer.render_frame(app) }
      s.state { "widgets #{sc_count(app.root.not_nil!)}, marked #{app.shown_mark?}" }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # The window point at the fraction (fx, fy) of the matrix's data area (right of and below the pinned bands)
  private def self.cell_point(m : CrymbleUI::VirtualMatrix, fx : Float64, fy : Float64) : CrymbleUI::Vec2
    b = m.absolute_bounds
    x0 = m.ruler_col_width_pixels + m.sticky_col_width_pixels
    y0 = m.ruler_row_height_pixels + m.sticky_row_height_pixels
    CrymbleUI::Vec2.new(b.x + x0 + (b.width - x0 - 20.0) * fx, b.y + y0 + (b.height - y0 - 20.0) * fy)
  end

  # The window point on the right border of column `col` in the column ruler (a resize handle)
  private def self.col_border(m : CrymbleUI::VirtualMatrix, col : Int32) : CrymbleUI::Vec2
    scroll = col < m.sticky_col_count ? 0.0 : m.painted_scroll.x
    x = m.ruler_col_width_pixels + m.placed_col_cum[col + 1] - scroll
    CrymbleUI::Vec2.new(m.absolute_bounds.x + x, m.absolute_bounds.y + m.ruler_row_height_pixels / 2.0)
  end

  # A column border dragged: STEPS moves widening it 4 px each, STEPS back, released. `pinned`: the last pinned
  # column's border (repaint_perf's PINDRAG), else the first data column's clear of the pinned band
  def self.column_drag(renderer, name : String, pinned : Bool) : CrymbleUI::Scorecard::Scenario
    app = ScMatrixApp.new
    grid = -> { app.find("matrix").as(CrymbleUI::VirtualMatrix) }
    col = 0
    at = CrymbleUI::Vec2.zero
    start = 0
    CrymbleUI::Scorecard::Scenario.new(name, steps: 2 * STEPS).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        m = grid.call
        band = m.absolute_bounds.x + m.ruler_col_width_pixels + m.sticky_col_width_pixels + 20.0
        col = pinned ? m.sticky_col_count - 1 : ((m.sticky_col_count...m.cols).find { |c| col_border(m, c).x > band } || m.sticky_col_count)
        at = col_border(m, col)
        start = m.placed_col_sizes[col]
      end
      s.forth do
        CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
        renderer.mouse_down(at.x, at.y)
        (1..STEPS).each { |i| renderer.mouse_move(at.x + 4.0 * i, at.y); renderer.render_frame(app) }
      end
      s.acted? { m = grid.call; m.resize_axis.col? && m.resize_index == col && m.placed_col_sizes[col] > start }
      s.back do
        (0...STEPS).reverse_each { |i| renderer.mouse_move(at.x + 4.0 * i, at.y); renderer.render_frame(app) }
        renderer.mouse_up(at.x, at.y)
        renderer.render_frame(app)
      end
      s.state { m = grid.call; "column #{col} width #{m.placed_col_sizes[col]}, resizing #{m.resize_axis}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # A column border of ScShrinkApp's shrink_to_content grid dragged STEPS moves widening it 4 px each, STEPS back -
  # the grid and the side column beside it follow every move. `release` false: pressed once in setup, the cycle is the moves alone (every
  # frame a drag frame); true: each half its own gesture - press, STEPS moves, release - so the cycle's excess over the
  # moves-only one is its two release frames
  def self.shrink_drag(renderer, name : String, release : Bool) : CrymbleUI::Scorecard::Scenario
    app = ScShrinkApp.new
    grid = -> { app.find("shrink").as(CrymbleUI::VirtualMatrix) }
    side = -> { app.find("side").not_nil! }
    col = 0
    at = CrymbleUI::Vec2.zero
    start = 0
    press = ->(x : Float64) do
      CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
      renderer.mouse_down(x, at.y)
    end
    CrymbleUI::Scorecard::Scenario.new(name, steps: 2 * STEPS).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        m = grid.call
        band = m.absolute_bounds.x + m.ruler_col_width_pixels + m.sticky_col_width_pixels + 20.0
        col = (m.sticky_col_count...m.cols).find { |c| col_border(m, c).x > band } || m.sticky_col_count
        at = col_border(m, col)
        start = m.placed_col_sizes[col]
        press.call(at.x) unless release
      end
      s.forth do
        press.call(at.x) if release
        (1..STEPS).each { |i| renderer.mouse_move(at.x + 4.0 * i, at.y); renderer.render_frame(app) }
        if release
          renderer.mouse_up(at.x + 4.0 * STEPS, at.y)
          renderer.render_frame(app)
        end
      end
      s.acted? { m = grid.call; m.placed_col_sizes[col] > start }
      s.back do
        press.call(at.x + 4.0 * STEPS) if release
        (0...STEPS).reverse_each { |i| renderer.mouse_move(at.x + 4.0 * i, at.y); renderer.render_frame(app) }
        if release
          renderer.mouse_up(at.x, at.y)
          renderer.render_frame(app)
        end
      end
      s.state do
        m = grid.call
        "column #{col} width #{m.placed_col_sizes[col]}, grid #{m.bounds.width}, side at #{side.call.bounds.x}, resizing #{m.resize_axis}"
      end
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # The vertical scrollbar's thumb pressed and dragged down STEPS x 12 px, back up, released
  def self.thumb_drag(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScMatrixApp.new
    grid = -> { app.find("matrix").as(CrymbleUI::VirtualMatrix) }
    sv = -> { grid.call.content_scroll_view.not_nil! }
    at = CrymbleUI::Vec2.zero
    start = 0.0
    CrymbleUI::Scorecard::Scenario.new("thumb_drag", steps: 2 * STEPS).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        b = sv.call.absolute_bounds
        at = CrymbleUI::Vec2.new(b.x + b.width - 8.0, b.y + sv.call.sc_vertical_thumb_center_y)
        start = grid.call.scroll_offset.y
      end
      s.forth do
        CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
        renderer.mouse_down(at.x, at.y)
        (1..STEPS).each { |i| renderer.mouse_move(at.x, at.y + 12.0 * i); renderer.render_frame(app) }
      end
      s.acted? { sv.call.interaction_mode.dragging_thumb? && grid.call.scroll_offset.y > start }
      s.back do
        (0...STEPS).reverse_each { |i| renderer.mouse_move(at.x, at.y + 12.0 * i); renderer.render_frame(app) }
        renderer.mouse_up(at.x, at.y)
        renderer.render_frame(app)
      end
      s.state { "offset #{grid.call.scroll_offset}, #{sv.call.interaction_mode}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # Typing TYPED's characters into a data cell with auto-size on (each keystroke fits its column to the text), then
  # Escape
  def self.typing_autosize(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScMatrixApp.new
    adapter = ScTypingAdapter.new(1, 1, 400, 60, 1, 1)
    app.adapter = adapter
    app.auto_size = true
    grid = -> { app.find("matrix").as(CrymbleUI::VirtualMatrix) }
    text = -> { m = grid.call; m.active_cells[m.cursor_rc]?.try(&.as?(CrymbleUI::TextInput)).try(&.value) }
    col = 0
    start_text = ""
    start_width = 0
    CrymbleUI::Scorecard::Scenario.new("typing_autosize", steps: TYPED.size + 1).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        adapter.matrix = grid.call
        at = cell_point(grid.call, 0.3, 0.4)
        renderer.mouse_down(at.x, at.y)
        renderer.mouse_up(at.x, at.y)
        renderer.settle_rendering(app)
        col = grid.call.cursor_rc[1]
        start_text = text.call || ""
        start_width = grid.call.placed_col_sizes[col]
      end
      s.forth do
        TYPED.each_char do |c|
          CrymbleUI::Widget.focus_manager.handle_text_input(c)
          renderer.render_frame(app)
        end
      end
      s.acted? { text.call == TYPED && grid.call.placed_col_sizes[col] > start_width }
      s.back { renderer.deliver(app, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Escape)) }
      s.state { m = grid.call; "cell #{m.cursor_rc} reads #{text.call.inspect}, column #{col} width #{m.placed_col_sizes[col]}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # A menu bar's File menu opened by a click on its title and closed by another (the clock past the double-click
  # interval between the clicks)
  def self.popup_open_close(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScMenuApp.new
    file = -> { app.find("file").as(CrymbleUI::Menu) }
    popups = -> { app.root.not_nil!.find_all_popups }
    at = CrymbleUI::Vec2.zero
    click = -> do
      CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
      renderer.mouse_down(at.x, at.y)
      renderer.mouse_up(at.x, at.y)
      renderer.render_frame(app)
    end
    CrymbleUI::Scorecard::Scenario.new("popup_open_close", steps: 2).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        b = file.call.absolute_bounds
        at = CrymbleUI::Vec2.new(b.x + b.width / 2.0, b.y + b.height / 2.0)
      end
      s.forth { click.call }
      s.acted? do
        open = popups.call
        open.size == 1 && (open.first.layer.try(&.damage_record).try { |r| !r.entries.empty? } || false)
      end
      s.back { click.call }
      s.state { "open #{file.call.open?}, popups #{popups.call.size}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  def self.rebuild_top_down(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScDslTreeApp.new
    CrymbleUI::Scorecard::Scenario.new("rebuild_top_down", steps: 2).tap do |s|
      s.setup { settled_setup(app, renderer) }
      s.forth { app.marked = true; app.rebuild; renderer.render_frame(app) }
      s.acted? { app.shown_mark? && sc_count(app.root.not_nil!) == 21_845 + 1 }
      s.back { app.marked = false; app.rebuild; renderer.render_frame(app) }
      s.state { "widgets #{sc_count(app.root.not_nil!)}, marked #{app.shown_mark?}" }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # build_tree a second time: a new root replaces the old (no reconcile), with a leaf marked, then again without
  def self.second_build_tree(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScTreeApp.new
    before = 0
    CrymbleUI::Scorecard::Scenario.new("second_build_tree", steps: 2).tap do |s|
      s.setup { settled_setup(app, renderer) }
      s.forth { before = app.builds; app.marked = true; app.build_tree; renderer.render_frame(app) }
      s.acted? { app.builds > before && app.shown_mark? }
      s.back { app.marked = false; app.build_tree; renderer.render_frame(app) }
      s.state { "widgets #{sc_count(app.root.not_nil!)}, marked #{app.shown_mark?}" }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # The kept list re-added by a rebuild: forth in `order`, back in its own order (0...N). In order, the heading
  # changes (pass 2) so the cycle has something to undo
  def self.kept_list_readd(renderer, name : String, order : Array(Int32)) : CrymbleUI::Scorecard::Scenario
    app = ScKeptApp.new
    identity = app.order
    CrymbleUI::Scorecard::Scenario.new(name, steps: 2).tap do |s|
      s.setup { settled_setup(app, renderer) }
      s.forth { app.order = order; app.heading = "pass 2"; app.rebuild; renderer.render_frame(app) }
      s.acted? { app.shows_order? && app.find("heading").as(CrymbleUI::Text).text == "pass 2" }
      s.back { app.order = identity; app.heading = "pass 1"; app.rebuild; renderer.render_frame(app) }
      s.state { app.shown }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # A rebuild reconciling 2000 DSL children of a scroll_view from the same data - the first one's label changed, then
  # back (a first build is not this scenario)
  def self.dsl_scroll_view_2000(renderer) : CrymbleUI::Scorecard::Scenario
    app = ScDslListApp.new
    CrymbleUI::Scorecard::Scenario.new("dsl_scroll_view_2000_rebuild", steps: 2).tap do |s|
      s.setup { settled_setup(app, renderer) }
      s.forth { app.marked = true; app.rebuild; renderer.render_frame(app) }
      s.acted? { app.shown == "B0*, 2000 buttons" }
      s.back { app.marked = false; app.rebuild; renderer.render_frame(app) }
      s.state { app.shown }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # The wheel over a grid of collapsed combo boxes: STEPS notches down, STEPS back up - each notch builds, measures and
  # paints the rows it brings in (a lazy ComboBox's collapsed path: core's reference cells)
  def self.combo_cells(renderer, name : String, adapter) : CrymbleUI::Scorecard::Scenario
    app = ScComboGridApp.new(adapter)
    grid = -> { app.find("grid").as(CrymbleUI::VirtualMatrix) }
    at = -> { b = grid.call.absolute_bounds; CrymbleUI::Vec2.new(b.x + 200.0, b.y + 200.0) }
    start = 0.0
    CrymbleUI::Scorecard::Scenario.new(name, steps: 2 * STEPS).tap do |s|
      s.setup { settled_setup(app, renderer); start = grid.call.scroll_offset.y }
      s.forth do
        STEPS.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), at.call); renderer.render_frame(app) }
      end
      s.acted? { grid.call.scroll_offset.y > start }
      s.back { STEPS.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, 3.0), at.call); renderer.render_frame(app) } }
      s.state { "offset #{grid.call.scroll_offset}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # A standalone combo box opened by a click, "b" typed into its filter, Down, three flash periods of its highlight on
  # the held clock; back: Escape (nothing picked, the list closed)
  def self.combo_open_filter_close(renderer, name : String, multi : Bool) : CrymbleUI::Scorecard::Scenario
    app = ScComboApp.new(multi)
    box = -> { app.find("combo").not_nil! }
    list = -> { box.call.as(CrymbleUI::PopupHost).current_popup }
    at = CrymbleUI::Vec2.zero
    CrymbleUI::Scorecard::Scenario.new(name, steps: 7).tap do |s|
      s.setup do
        settled_setup(app, renderer)
        b = box.call.absolute_bounds
        at = CrymbleUI::Vec2.new(b.x + 20.0, b.y + b.height / 2.0)
      end
      s.forth do
        CrymbleUI::Clock.advance(CrymbleUI::Testing::Driver::DOUBLE_CLICK_STEP)
        renderer.mouse_down(at.x, at.y)
        renderer.mouse_up(at.x, at.y)
        renderer.render_frame(app)
        renderer.deliver(app, CrymbleUI::Testing::Keys.typed("b"))
        renderer.deliver(app, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Down))
        3.times do
          CrymbleUI::Clock.advance(CrymbleUI::ComboBoxPopup::FLASH_INTERVAL_MS.milliseconds)
          CrymbleUI::Widget.scheduler.run_expired_timers
          renderer.render_frame(app)
        end
      end
      s.acted? { (l = list.call) ? l.text_input.value == "b" && l.highlighted_index == 1 : false }
      s.back { renderer.deliver(app, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Escape)) }
      s.state do
        b = box.call
        shown = b.is_a?(CrymbleUI::ComboBox) ? b.selected_index.to_s : b.as(CrymbleUI::MultiComboBox).selected.to_a.sort.to_s
        "open #{!list.call.nil?}, selected #{shown}"
      end
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  TYPED   = "abcdefghijklmnopqrst"
  # one fixed permutation by construction (7919 is prime, coprime to N): no stdlib shuffle whose algorithm may change
  SHUFFLE = (0...ScKeptApp::N).map { |i| (i * 7919) % ScKeptApp::N }
end
