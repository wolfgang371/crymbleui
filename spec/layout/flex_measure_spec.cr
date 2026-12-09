require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# measure(c) is the size layout gives under c. A stack measures every child with the constraint it lays it out
# with: a fixed child unbounded along the stack, an Expanded child at its share of what the fixed children leave
# (on an unbounded main axis: at least its natural size, Flutter's RenderFlex rule). A child whose cross extent
# follows its main extent - a flow wrapping into rows - is then as tall when measured as when laid out, so the
# stack is as tall as what it lays out and the widget below it starts below it. The same for the containers that
# measure a child at another box than they lay it out in: Tabs' page, TreeNode's children, Popup's children, the
# combo list, Separator, RecursiveGrid's rows.
#
# Real apps through the headless harness (TestFont), geometry by viewport_bounds, real hit-tested clicks
# (click_on / click_at), never pixels; exact measure counts with per-instance counters.

# ------------------------------------------------------------------------------------------------ helpers

private def fm_settled(app : T, w : Int32 = 800, h : Int32 = 600) : {T, CrymbleUI::Testing::TestRenderer} forall T
  renderer = CrymbleUI::Testing::TestRenderer.new(w, h)
  app.build_tree
  renderer.settle_rendering(app)
  {app, renderer}
end

private def fm_find(app : CrymbleUI::App, id : String) : CrymbleUI::Widget
  app.find(id) || raise "no widget #{id}"
end

# A flow's rows, by its children's tops - its children are of one height (a row centres each child: a shorter one
# would sit lower and count as a row of its own)
private def fm_rows(flow : CrymbleUI::Widget) : Int32
  flow.children.map(&.viewport_bounds.y).uniq.size
end

# The bottom of a flow's last row - what it lays out, whatever its own bounds say
private def fm_bottom(flow : CrymbleUI::Widget) : Float64
  flow.children.max_of(&.viewport_bounds.bottom)
end

# A widget's rect in window space, as the cursor meets it
private def fm_rect(app : CrymbleUI::App, id : String) : CrymbleUI::Rect
  fm_find(app, id).viewport_bounds
end

# A drag of the panel's right edge (or bottom edge) by `delta`, through the real event path
private def fm_drag_right(app, renderer, panel : CrymbleUI::WindowPanel, delta : Float64) : Nil
  right = panel.x + panel.width
  y = panel.y + 60.0
  app.handle_mouse_down(CrymbleUI::Vec2.new(right - 4.0, y))
  renderer.render_frame(app)
  app.handle_mouse_move(CrymbleUI::Vec2.new(right - 4.0 + delta, y))
  renderer.render_frame(app)
  app.handle_mouse_up(CrymbleUI::Vec2.new(right - 4.0 + delta, y))
  renderer.settle_rendering(app)
end

private def fm_drag_bottom(app, renderer, panel : CrymbleUI::WindowPanel, delta : Float64) : Nil
  bottom = panel.y + panel.height
  x = panel.x + panel.width / 2
  app.handle_mouse_down(CrymbleUI::Vec2.new(x, bottom - 4.0))
  renderer.render_frame(app)
  app.handle_mouse_move(CrymbleUI::Vec2.new(x, bottom - 4.0 + delta))
  renderer.render_frame(app)
  app.handle_mouse_up(CrymbleUI::Vec2.new(x, bottom - 4.0 + delta))
  renderer.settle_rendering(app)
end

# Every app here records the ids its buttons fire
private module FmClicks
  getter clicked = [] of String
end

# The ids whose real click does NOT fire their own handler (and only theirs)
private def fm_unreached(app : FmClicks, renderer, ids : Array(String)) : Array(String)
  ids.reject do |id|
    app.clicked.clear
    click_on(app.as(CrymbleUI::App), fm_find(app.as(CrymbleUI::App), id))
    renderer.settle_rendering(app.as(CrymbleUI::App))
    app.clicked == [id]
  end
end

private def fm_loose(w : Float64, h : Float64) : CrymbleUI::BoxConstraints
  CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(w, h))
end

private def fm_tight(w : Float64, h : Float64) : CrymbleUI::BoxConstraints
  CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(w, h))
end

private def fm_stack(horizontal : Bool, spacing : Float64 = 0.0, padding : Float64 = 0.0) : CrymbleUI::Widget
  horizontal ? CrymbleUI::HStack.new(spacing: spacing, padding: padding) : CrymbleUI::VStack.new(spacing: spacing, padding: padding)
end

# A leaf of a fixed size (constrained); counts ITS OWN measures (per instance); its layout does not measure
private class FmLeaf < CrymbleUI::Widget
  getter measures = 0

  def initialize(@w : Float64, @h : Float64, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @measures &+= 1
    constraints.constrain(CrymbleUI::Size.new(@w, @h))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, constraints.constrain(CrymbleUI::Size.new(@w, @h)))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# An Expanded that counts its own measures
private class FmCountingExpanded < CrymbleUI::Expanded
  getter measures = 0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @measures &+= 1
    super
  end
end

# A list that wraps into COLUMNS: as many 20-high items per column as its height holds, so its width follows its
# height - a column's dual of a flow
private class FmColumnWrap < CrymbleUI::Widget
  ITEM = 20.0
  COL  = 50.0

  def initialize(@items : Int32)
    super(id: nil)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    per_column = constraints.max_height.finite? ? {(constraints.max_height / ITEM).floor.to_i, 1}.max : @items
    columns = (@items + per_column - 1) // per_column
    constraints.constrain(CrymbleUI::Size.new(columns * COL, {per_column, @items}.min * ITEM))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A leaf whose height follows the width it takes (half of it), like a picture keeping its aspect: its natural width
# constrained - at a tight width it is as wide as the bound, and so taller than at a loose one
# A leaf whose width follows its HEIGHT bound: min(100, max_height / 2) wide, 10 high (constrained) - it tells a
# loose box (c loosened) from a loose box of its own measured size
private class FmHeightBoundLeaf < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.constrain_width({100.0, constraints.max_height / 2}.min), constraints.constrain_height(10.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private class FmAspectLeaf < CrymbleUI::Widget
  def initialize(@w : Float64)
    super(id: nil)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    w = constraints.constrain_width(@w)
    CrymbleUI::Size.new(w, constraints.constrain_height(w / 2))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# ------------------------------------------------------------------------------------------------ the apps

# The core Shape panel's former "Add filter:" row: a label beside an expanded flow of buttons, a full-width search
# field under it (the panel's search field), a button after
private class FmFilterApp < CrymbleUI::App
  include FmClicks

  property count : Int32
  property panel_width : Float64

  def initialize(@count : Int32, @flexes : Array(Int32) = [1], @panel_width : Float64 = 400.0, @grow : Int32 = 0)
    super()
  end

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      window_panel("P", 10.0, 10.0, @panel_width, 500.0, id: "fm_panel") do
        vstack(spacing: 4.0, id: "fm_col") do
          hstack(spacing: 5.0, id: "fm_row") do
            text("Add filter:")
            @flexes.each_with_index do |flex, f|
              expanded(flex: flex) do
                flow(hspacing: 5.0, vspacing: 4.0, id: "fm_flow#{f}") do
                  @count.times { |i| button("Column#{i}", id: "fm_b#{f}_#{i}") { @clicked << "fm_b#{f}_#{i}" } }
                end
              end
            end
          end
          text_input(id: "fm_field")
          if @grow > 0
            button("More", id: "fm_more") do
              @clicked << "fm_more"
              @count += @grow
              request_rebuild
            end
          end
          button("Clear all", id: "fm_below") { @clicked << "fm_below" }
        end
      end
    end
  end
end

private def fm_button_ids(count : Int32, flow : Int32 = 0) : Array(String)
  (0...count).map { |i| "fm_b#{flow}_#{i}" }
end

# The flow's rows at the row's whole inner width - what HEAD measured it at
private def fm_rows_at(flow : CrymbleUI::Widget, width : Float64) : Int32
  plan = flow.measure(fm_loose(width, Float64::INFINITY))
  # the rows follow from the height: every Column button is one line tall
  h = flow.children.first.viewport_bounds.height
  vs = 4.0
  ((plan.height + vs) / (h + vs)).round.to_i
end

# A column whose Expanded child is a fitted (its width follows the height it gets), in a row before a button
private class FmFittedApp < CrymbleUI::App
  include FmClicks

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      window_panel("P", 10.0, 10.0, 600.0, 400.0, id: "fm_fit_panel") do
        hstack(spacing: 6.0, id: "fm_fit_row") do
          vstack(spacing: 0.0, id: "fm_fit_col") do
            widget(FmLeaf.new(30.0, 200.0, id: "fm_fit_top"))
            expanded(id: "fm_fit_exp") do
              fitted(id: "fm_fitted") { widget(FmLeaf.new(40.0, 20.0)) }
            end
          end
          button("After", id: "fm_fit_after") { @clicked << "fm_fit_after" }
        end
      end
    end
  end
end

# A Tabs whose page holds a flow, a button after the Tabs
private class FmTabsApp < CrymbleUI::App
  include FmClicks

  def initialize(@panel_width : Float64)
    super()
  end

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      window_panel("P", 10.0, 10.0, @panel_width, 400.0, id: "fm_tabs_panel") do
        vstack(spacing: 4.0) do
          tabs(id: "fm_tabs") do
            tab("A") do
              flow(hspacing: 6.0, vspacing: 4.0, id: "fm_tabs_flow") do
                3.times { |i| button("Item#{i}", id: "fm_t_#{i}") { @clicked << "fm_t_#{i}" } }
              end
            end
          end
          button("After", id: "fm_tabs_after") { @clicked << "fm_tabs_after" }
        end
      end
    end
  end
end

# The panel width at which the Tabs page's flow holds one row at the Tabs' whole width less the page's padding (5 a
# side), but wraps in the page box (2 BORDER narrower): the content width is the flow's one row + 10 + one BORDER
private def fm_tabs_boundary_width : Float64
  probe, _ = fm_settled(FmTabsApp.new(700.0))
  natural = fm_find(probe, "fm_tabs_flow").measure(fm_loose(Float64::INFINITY, Float64::INFINITY)).width
  natural + 10.0 + CrymbleUI::Tabs::BORDER + CrymbleUI::WindowPanel::CONTENT_PADDING * 2
end

# A bordered, padded box (the library's DecoratedContainer: a padded column) - the wrapper the examples below put
# their rows in
private class FmBox < CrymbleUI::DecoratedContainer
  def initialize(id : String? = nil)
    super(id: id, padding: 6.0)
  end

  def draw_foreground(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { draw_rect(bounds, CrymbleUI::Color.new(90, 90, 90, 255), 2.0) }
  end
end

# A TextInput without a width beside an Expanded button, in a bordered box
private class FmGreedyApp < CrymbleUI::App
  include FmClicks

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      window_panel("P", 10.0, 10.0, 500.0, 300.0, id: "fm_greedy_panel") do
        box = FmBox.new(id: "fm_greedy_box")
        row = CrymbleUI::HStack.new(spacing: 5.0, id: "fm_greedy_row")
        row.add_child(CrymbleUI::TextInput.new(id: "fm_greedy_field"))
        exp = CrymbleUI::Expanded.new(id: "fm_greedy_exp")
        exp.add_child(CrymbleUI::Button.new("Go", id: "fm_greedy_go") { @clicked << "fm_greedy_go" })
        row.add_child(exp)
        box.add_child(row)
        widget(box)
      end
    end
  end
end

# A TreeNode holding a column: a label beside an expanded flow, a button under the flow inside the column; a
# button after the TreeNode. `wrap`: the TreeNode straight in the panel, in a VStack, or in a VStack in a bordered box (FmBox).
private class FmTreeApp < CrymbleUI::App
  include FmClicks

  def initialize(@wrap : Symbol)
    super()
  end

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      window_panel("P", 10.0, 10.0, 420.0, 520.0, id: "fm_tree_panel") do
        case @wrap
        when :panel
          tree
        when :vstack
          vstack(spacing: 4.0) { tree; after }
        else
          box = FmBox.new
          inner = CrymbleUI::VStack.new(spacing: 4.0)
          box.add_child(inner)
          widget(box)
          with_container(inner) { tree; after }
        end
      end
    end
  end

  private def tree
    tree_node("Filters", expanded: true, id: "fm_tree") do
      vstack(spacing: 4.0, id: "fm_tree_col") do
        hstack(spacing: 5.0) do
          text("Add filter:")
          expanded do
            flow(hspacing: 5.0, vspacing: 4.0, id: "fm_tree_flow") do
              12.times { |i| button("Column#{i}", id: "fm_tr_#{i}") { @clicked << "fm_tr_#{i}" } }
            end
          end
        end
        button("Inside", id: "fm_tree_inside") { @clicked << "fm_tree_inside" }
      end
    end
  end

  private def after
    button("After", id: "fm_tree_after") { @clicked << "fm_tree_after" }
  end
end

# A TreeNode whose children are a flow and a button straight under it (no stack between): the TreeNode's own
# budget walk
private class FmTreeBudgetApp < CrymbleUI::App
  include FmClicks

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      window_panel("P", 10.0, 10.0, 420.0, 480.0, id: "fm_tb_panel") do
        tree_node("Filters", expanded: true, id: "fm_tb_tree") do
          flow(hspacing: 5.0, vspacing: 4.0, id: "fm_tb_flow") do
            20.times { |i| button("Column#{i}", id: "fm_tb_#{i}") { @clicked << "fm_tb_#{i}" } }
          end
          button("Under", id: "fm_tb_under") { @clicked << "fm_tb_under" }
        end
      end
    end
  end
end

# Two Expanded children on an unbounded width: a flow and a text, in a horizontal scroll view; and the same row in a
# popup
private class FmUnboundedApp < CrymbleUI::App
  include FmClicks

  def initialize(@flexes : {Int32, Int32}, @in_popup : Bool = false)
    super()
  end

  def build : CrymbleUI::Widget
    window("T", 900, 600) do
      if @in_popup
        vstack { text("host") }
        popup(x: 20.0, y: 40.0, padding: 4.0, id: "fm_ub_popup") { row }
      else
        window_panel("P", 10.0, 10.0, 500.0, 300.0, id: "fm_ub_panel") do
          scroll_view(direction: CrymbleUI::ScrollDirection::Horizontal, id: "fm_ub_scroll") { row }
        end
      end
    end
  end

  private def row
    hstack(spacing: 0.0, id: "fm_ub_row") do
      expanded(flex: @flexes[0], id: "fm_ub_e0") do
        flow(hspacing: 4.0, vspacing: 4.0, id: "fm_ub_flow") do
          4.times { |i| button("Wide#{i}", id: "fm_ub_#{i}") { @clicked << "fm_ub_#{i}" } }
        end
      end
      expanded(flex: @flexes[1], id: "fm_ub_e1") { text("tail", id: "fm_ub_text") }
    end
  end
end

# A popup: a column of 25 buttons (taller than 400), or a flow in a popup with an explicit width
private class FmPopupApp < CrymbleUI::App
  include FmClicks

  def initialize(@kind : Symbol)
    super()
  end

  def build : CrymbleUI::Widget
    window("T", 900, 1200) do
      vstack { text("host") }
      if @kind == :tall
        popup(x: 20.0, y: 20.0, padding: 4.0, id: "fm_pop") do
          vstack(spacing: 2.0, id: "fm_pop_col") do
            25.times { |i| button("Entry #{i}", id: "fm_pop_#{i}") { @clicked << "fm_pop_#{i}" } }
          end
        end
      elsif @kind == :flow
        popup(x: 20.0, y: 20.0, width: 200.0, padding: 4.0, id: "fm_pop") do
          flow(hspacing: 4.0, vspacing: 4.0, id: "fm_pop_flow") do
            8.times { |i| button("Pick#{i}", id: "fm_pop_#{i}") { @clicked << "fm_pop_#{i}" } }
          end
        end
      else # the remedy for a long list: a scroll view with a height
        popup(x: 20.0, y: 20.0, padding: 4.0, id: "fm_pop") do
          scroll_view(max_height: 150.0, id: "fm_pop_scroll") do
            vstack(spacing: 2.0, id: "fm_pop_col") do
              25.times { |i| button("Entry #{i}", id: "fm_pop_#{i}") { @clicked << "fm_pop_#{i}" } }
            end
          end
        end
      end
    end
  end
end

# The core cell context menu's shape: a Popup overlay holding a 2-column RecursiveGrid, a title row, a separator
# row, item rows with a shortcut text
private class FmContextMenuApp < CrymbleUI::App
  getter! shortcut : CrymbleUI::Text

  def build : CrymbleUI::Widget
    w = window("T", 800, 600) { vstack { text("host") } }
    popup = CrymbleUI::Popup.new(padding: 4.0, id: "fm_ctx")
    popup.target_x = 50.0
    popup.target_y = 50.0
    rows = [] of Array(CrymbleUI::Widget)
    rows << [CrymbleUI::Text.new("Cell").as(CrymbleUI::Widget), CrymbleUI::Text.new("").as(CrymbleUI::Widget)]
    rows << [CrymbleUI::Separator.new.as(CrymbleUI::Widget), CrymbleUI::Text.new("").as(CrymbleUI::Widget)]
    rows << [CrymbleUI::Button.new("Set to undefined/empty", padding: 2.0) { }.as(CrymbleUI::Widget),
             (@shortcut = CrymbleUI::Text.new("Ctrl+U", font_scale: -1)).as(CrymbleUI::Widget)]
    rows << [CrymbleUI::Button.new("Copy", padding: 2.0) { }.as(CrymbleUI::Widget),
             CrymbleUI::Text.new("Ctrl+C", font_scale: -1).as(CrymbleUI::Widget)]
    popup.add_child(CrymbleUI::RecursiveGrid.new(content: rows, spacing: 1.0))
    w.as(CrymbleUI::Window).add_overlay(popup)
    w
  end
end

# A combo whose item is wider than its box
private class FmComboApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      vstack do
        combo_box(items: ["Short", "A rather long item, wider than the box it opens from"], width: 100.0,
          id: "fm_combo") { }
      end
    end
  end
end

# A separator beside a button; a separator in a column
private class FmSeparatorApp < CrymbleUI::App
  include FmClicks

  def build : CrymbleUI::Widget
    window("T", 800, 600) do
      vstack(spacing: 4.0) do
        hstack(spacing: 4.0, id: "fm_sep_row") do
          separator(id: "fm_sep")
          button("Next", id: "fm_sep_next") { @clicked << "fm_sep_next" }
        end
      end
    end
  end
end

# A RecursiveGrid whose first column holds a flow, scaled down to the grid's width; a button in the row below
private class FmGridApp < CrymbleUI::App
  include FmClicks

  def build : CrymbleUI::Widget
    window("T", 360, 600) do
      vstack(id: "fm_grid_holder") do
        recursive_grid(id: "fm_grid", spacing: 4.0) do
          f = CrymbleUI::FlowLayout.new(hspacing: 4.0, vspacing: 4.0, id: "fm_grid_flow")
          8.times do |i|
            f.add_child(CrymbleUI::Button.new("Cell#{i}", id: "fm_g_#{i}") { @clicked << "fm_g_#{i}" })
          end
          below = CrymbleUI::Button.new("Below", id: "fm_grid_below") { @clicked << "fm_grid_below" }
          [[f.as(CrymbleUI::Widget), text("a label of some width here")],
           [below.as(CrymbleUI::Widget), text("b")]]
        end
      end
    end
  end
end

# One Expanded holding one button: the success beside the refusal of a second child
private class FmOneChildApp < CrymbleUI::App
  include FmClicks

  def build : CrymbleUI::Widget
    window("T", 400, 300) do
      hstack(id: "fm_one_row") do
        text("Name")
        expanded(id: "fm_one_exp") { button("Wide", id: "fm_one_b") { @clicked << "fm_one_b" } }
      end
    end
  end
end

# ------------------------------------------------------------------------------------------------ examples

describe "a stack measures each child with the constraint it lays it out with" do
  before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }

  # 1
  it "makes a row as tall as the expanded flow it lays out: every button, the field under it and Clear all take their own clicks" do
    app, renderer = fm_settled(FmFilterApp.new(12))
    row = fm_rect(app, "fm_row")
    flow = fm_find(app, "fm_flow0")
    field = fm_find(app, "fm_field")
    below = fm_rect(app, "fm_below")

    # coverage: at its share the flow wraps into more rows than at the row's whole width (what HEAD measured it at)
    fm_rows(flow).should be > fm_rows_at(flow, row.width)
    # the fixture: the field spans the flow, so anything of the flow it covered would be lost under it
    (field.viewport_bounds.x <= flow.viewport_bounds.x && field.viewport_bounds.right >= flow.viewport_bounds.right).should be_true

    # the geometry: the row holds the flow, the field and Clear all start below it
    row.bottom.should be >= fm_bottom(flow)
    field.viewport_bounds.y.should be >= fm_bottom(flow)
    below.y.should be >= field.viewport_bounds.bottom

    # THE RED: the flow's last row (HEAD: under the field) takes its clicks; every other button too
    last_top = flow.children.max_of(&.viewport_bounds.y)
    last_row = (0...12).select { |i| fm_find(app, "fm_b0_#{i}").viewport_bounds.y == last_top }.map { |i| "fm_b0_#{i}" }
    last_row.empty?.should be_false
    fm_unreached(app, renderer, last_row).should eq([] of String)
    fm_unreached(app, renderer, fm_button_ids(12) + ["fm_below"]).should eq([] of String)

    # the field takes focus by a real click
    click_on(app, field)
    renderer.settle_rendering(app)
    CrymbleUI::Widget.focus_manager.focused_widget.should be(field)
  end

  # 2
  it "keeps the rows reachable when a click adds buttons (a rebuild), as a freshly built app at that size" do
    app, renderer = fm_settled(FmFilterApp.new(8, grow: 6))
    click_on(app, fm_find(app, "fm_more"))
    renderer.settle_rendering(app)
    app.count.should eq(14)
    flow = fm_find(app, "fm_flow0")
    flow.children.size.should eq(14)
    fm_rows(flow).should be > fm_rows_at(flow, fm_rect(app, "fm_row").width) # coverage

    fresh, _ = fm_settled(FmFilterApp.new(14, grow: 6))
    fresh_flow = fm_find(fresh, "fm_flow0")
    fm_rows(flow).should eq(fm_rows(fresh_flow))
    fm_rect(app, "fm_below").y.should eq(fm_rect(fresh, "fm_below").y)

    fm_find(app, "fm_field").viewport_bounds.y.should be >= fm_bottom(flow)
    fm_unreached(app, renderer, fm_button_ids(14) + ["fm_below"]).should eq([] of String)
  end

  # 3
  it "keeps every button reachable while the panel is dragged narrower by its edge, then wider" do
    app, renderer = fm_settled(FmFilterApp.new(12, panel_width: 520.0))
    panel = fm_find(app, "fm_panel").as(CrymbleUI::WindowPanel)
    flow = fm_find(app, "fm_flow0")

    [-160.0, 220.0].each do |delta|
      fm_drag_right(app, renderer, panel, delta)
      fm_rows(flow).should be > fm_rows_at(flow, fm_rect(app, "fm_row").width) # coverage, at this width

      fresh, _ = fm_settled(FmFilterApp.new(12, panel_width: panel.width))
      fm_rows(flow).should eq(fm_rows(fm_find(fresh, "fm_flow0")))
      fm_rect(app, "fm_below").y.should eq(fm_rect(fresh, "fm_below").y)

      fm_find(app, "fm_field").viewport_bounds.y.should be >= fm_bottom(flow)
      fm_unreached(app, renderer, fm_button_ids(12) + ["fm_below"]).should eq([] of String)
    end
  end

  # 4
  it "measures each of several Expanded children at its own share (flex 1 : 2)" do
    app, renderer = fm_settled(FmFilterApp.new(6, [1, 2]))
    narrow = fm_find(app, "fm_flow0")
    wide = fm_find(app, "fm_flow1")

    (wide.viewport_bounds.width / narrow.viewport_bounds.width).should be_close(2.0, 0.02) # coverage: 1 : 2
    fm_rows(narrow).should be > fm_rows(wide)
    fm_find(app, "fm_field").viewport_bounds.y.should be >= {fm_bottom(narrow), fm_bottom(wide)}.max
    fm_unreached(app, renderer, fm_button_ids(6, 0) + fm_button_ids(6, 1) + ["fm_below"]).should eq([] of String)
  end

  # 5
  it "makes a column as wide as its Expanded fitted at its share, so the button beside it starts right after it" do
    app, renderer = fm_settled(FmFittedApp.new)
    fitted = fm_rect(app, "fm_fitted")
    col = fm_rect(app, "fm_fit_col")
    top = fm_rect(app, "fm_fit_top")
    after = fm_rect(app, "fm_fit_after")

    # coverage: the fitted takes its share of the column's height, so its width follows that share
    fitted.height.should eq(col.height - top.height)
    fitted.width.should be > top.width # it is the column's widest child
    col.right.should eq(fitted.right)
    after.x.should eq(fitted.right + 6.0)
    app.clicked.clear
    click_at(app, fitted.right + 6.0 + 1.0, after.y + after.height / 2)
    app.clicked.should eq(["fm_fit_after"])
  end

  # 6
  it "floors a panel's height at what its row lays out there: at the floor no row is cut and Clear all takes its click" do
    app, renderer = fm_settled(FmFilterApp.new(12))
    panel = fm_find(app, "fm_panel").as(CrymbleUI::WindowPanel)
    row = fm_find(app, "fm_row")
    flow = fm_find(app, "fm_flow0")
    fm_drag_bottom(app, renderer, panel, -480.0) # far past the floor: the panel stops there

    row.min_intrinsic_height(row.bounds.width).should eq(row.bounds.height)
    below = fm_rect(app, "fm_below")
    content_bottom = panel.y + panel.height - CrymbleUI::WindowPanel::CONTENT_PADDING
    (below.bottom <= content_bottom + 0.01).should be_true
    fm_find(app, "fm_field").viewport_bounds.y.should be >= fm_bottom(flow)
    fm_unreached(app, renderer, fm_button_ids(12) + ["fm_below"]).should eq([] of String)
  end

  it "floors a Tabs' height at its page's floor in the page box (inset by the border) plus the border below" do
    app, _ = fm_settled(FmTabsApp.new(fm_tabs_boundary_width))
    tabs = fm_find(app, "fm_tabs")
    flow = fm_find(app, "fm_tabs_flow")
    fm_rows(flow).should eq(2) # coverage: on the page the flow wraps
    floor = tabs.min_intrinsic_height(tabs.bounds.width)
    floor.should eq(tabs.bounds.height)
    # the floor holds what the page lays out: the flow, the page's padding (5) and the border below
    (tabs.viewport_bounds.y + floor >= fm_bottom(flow) + 5.0 + CrymbleUI::Tabs::BORDER - 0.01).should be_true
  end

  # 7
  it "lays a Tabs page out in the box it measured it in: at a width where the flow wraps only in the page box, the button after the Tabs takes its click" do
    app, renderer = fm_settled(FmTabsApp.new(fm_tabs_boundary_width))
    flow = fm_find(app, "fm_tabs_flow")
    fm_rows(flow).should eq(2) # coverage: on the page the flow wraps
    fm_rect(app, "fm_tabs").bottom.should be >= fm_bottom(flow)
    fm_rect(app, "fm_tabs_after").y.should be >= fm_bottom(flow)
    fm_unreached(app, renderer, ["fm_t_0", "fm_t_1", "fm_t_2", "fm_tabs_after"]).should eq([] of String)
  end

  # 8
  it "lays a Tabs strip out with the constraint it measured it with: a strip child filling a bounded height stays at its natural height" do
    # A column holding an Expanded fills a bounded height and is 5 high unbounded: in the strip it shows which
    # height bound the strip got. A Tabs offered no height bound measures the strip with none, so it must lay it
    # out with none, or the strip grows to the whole Tabs and the page under it is pushed out.
    [CrymbleUI::BoxConstraints.new(max_width: 400.0), CrymbleUI::BoxConstraints.new,
     CrymbleUI::BoxConstraints.new(min_width: 500.0)].each do |c|
      tabs = CrymbleUI::Tabs.new
      page = FmLeaf.new(50.0, 30.0)
      tabs.add_tab("A", page)
      filler = CrymbleUI::VStack.new(spacing: 0.0)
      filler.add_child(CrymbleUI::Expanded.new.tap(&.add_child(FmLeaf.new(10.0, 5.0))))
      tabs.strip.add_child(filler)
      m = tabs.measure(c)
      tabs.layout(c, CrymbleUI::Vec2.zero)
      header = tabs.strip.children.first.bounds.height
      tabs.bounds.size.should eq(m)
      tabs.strip.bounds.height.should eq(header)
      filler.bounds.height.should eq(5.0)
      page.bounds.y.should eq(header)
      m.height.should eq(header + 30.0 + CrymbleUI::Tabs::BORDER)
    end
  end

  it "measures a fixed child unbounded along the row: a TextInput without a width leaves its Expanded neighbour room" do
    app, renderer = fm_settled(FmGreedyApp.new)
    row = fm_rect(app, "fm_greedy_row")
    exp = fm_rect(app, "fm_greedy_exp")
    go = fm_rect(app, "fm_greedy_go")
    field = fm_rect(app, "fm_greedy_field")

    exp.width.should be > 0.0
    (go.x >= field.right && go.right <= row.right + 0.01).should be_true
    fm_unreached(app, renderer, ["fm_greedy_go"]).should eq([] of String)
  end

  # 9
  it "gives a TreeNode's children the budget it measured them with: the button under the flow, inside the node's column, takes its click" do
    {:panel, :vstack, :box}.each do |wrap|
      app, renderer = fm_settled(FmTreeApp.new(wrap))
      flow = fm_find(app, "fm_tree_flow")
      inside = fm_rect(app, "fm_tree_inside")
      tree = fm_rect(app, "fm_tree")
      inside.y.should be >= fm_bottom(flow)
      tree.bottom.should be >= inside.bottom
      ids = (0...12).map { |i| "fm_tr_#{i}" } + ["fm_tree_inside"]
      ids << "fm_tree_after" unless wrap == :panel
      fm_unreached(app, renderer, ids).should eq([] of String)
      fm_rect(app, "fm_tree_after").y.should be >= tree.bottom unless wrap == :panel
    end
  end

  it "walks one budget for a TreeNode's children: the button under its flow starts below the flow" do
    app, renderer = fm_settled(FmTreeBudgetApp.new)
    flow = fm_find(app, "fm_tb_flow")
    under = fm_rect(app, "fm_tb_under")
    under.y.should be >= fm_bottom(flow)
    fm_find(app, "fm_tb_tree").bounds.height.should eq(fm_find(app, "fm_tb_tree").measure(
      fm_loose(fm_find(app, "fm_tb_tree").bounds.width, Float64::INFINITY)).height)
  end

  # 10
  it "gives every Expanded child at least its natural size on an unbounded main axis (D1): the flow stays one row" do
    [{1, 1}, {1, 3}].each do |flexes|
      app, renderer = fm_settled(FmUnboundedApp.new(flexes), 900, 600)
      flow = fm_find(app, "fm_ub_flow")
      row = fm_find(app, "fm_ub_row")
      e0 = fm_rect(app, "fm_ub_e0")
      e1 = fm_rect(app, "fm_ub_e1")
      flow_natural = flow.measure(fm_loose(Float64::INFINITY, Float64::INFINITY)).width
      text_natural = fm_find(app, "fm_ub_text").measure(fm_loose(Float64::INFINITY, Float64::INFINITY)).width

      fm_rows(flow).should eq(1)
      (e0.width >= flow_natural && e1.width >= text_natural).should be_true
      # the shares keep the flex ratio
      (e1.width / e0.width).should be_close(flexes[1].to_f / flexes[0], 0.01)
      free = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, 300.0))
      m = row.measure(free)
      row.measure(CrymbleUI::BoxConstraints.tight(m)).should eq(m)

      # every button of the flow, its last one included, takes its click
      (fm_rect(app, "fm_ub_3").right <= fm_rect(app, "fm_ub_scroll").right).should be_true # coverage: in view
      fm_unreached(app, renderer, ["fm_ub_0", "fm_ub_1", "fm_ub_2", "fm_ub_3"]).should eq([] of String)
    end
  end

  it "gives every Expanded child at least its natural size in a popup (unbounded), the flow's last button takes its click" do
    app, renderer = fm_settled(FmUnboundedApp.new({1, 1}, in_popup: true), 900, 600)
    flow = fm_find(app, "fm_ub_flow")
    fm_rows(flow).should eq(1)
    fm_unreached(app, renderer, ["fm_ub_0", "fm_ub_1", "fm_ub_2", "fm_ub_3"]).should eq([] of String)
  end

  # 11. An Expanded's own layout takes its size from its measure, answered from the size it kept for the stack's
  # question (one more call of its hook, no measure of its child): its child is measured once per question.
  it "measures each child once per layout of a row and of a column, bounded and unbounded (exact counts)" do
    {true, false}.each do |horizontal|
      {true, false}.each do |bounded|
        stack = fm_stack(horizontal, spacing: 5.0)
        fixed = FmLeaf.new(30.0, 20.0)
        exp_leaf = FmLeaf.new(10.0, 12.0)
        exp = FmCountingExpanded.new
        exp.add_child(exp_leaf)
        spacer = FmCountingExpanded.new
        stack.add_child(fixed)
        stack.add_child(exp)
        stack.add_child(spacer)
        main = bounded ? 500.0 : Float64::INFINITY
        c = horizontal ? fm_loose(main, 300.0) : fm_loose(300.0, main)
        stack.layout(c, CrymbleUI::Vec2.zero)
        label = "#{horizontal ? "row" : "column"} #{bounded ? "bounded" : "unbounded"}"
        {label, fixed.measures}.should eq({label, 1})
        {label, exp.measures}.should eq({label, bounded ? 2 : 3})
        {label, exp_leaf.measures}.should eq({label, bounded ? 1 : 2})
        {label, spacer.measures}.should eq({label, bounded ? 2 : 3})
      end
    end
  end

  it "measures a fill_area Expanded's child only where an axis needs it (exact counts), and a stack without Expanded once per child" do
    row = CrymbleUI::HStack.new(spacing: 5.0)
    leaf = FmLeaf.new(10.0, 12.0)
    exp = FmCountingExpanded.new(fill_area: true)
    exp.add_child(leaf)
    row.add_child(FmLeaf.new(30.0, 20.0))
    row.add_child(exp)
    row.layout(fm_loose(500.0, 300.0), CrymbleUI::Vec2.zero)
    exp.measures.should eq(2) # the row's question, and its own layout's (from the size it kept)
    leaf.measures.should eq(0) # both axes filled: the Expanded answers its box
    exp.bounds.height.should eq(300.0)

    {true, false}.each do |horizontal|
      stack = fm_stack(horizontal, spacing: 5.0)
      leaves = (0...4).map { FmLeaf.new(30.0, 20.0) }
      leaves.each { |l| stack.add_child(l) }
      stack.layout(fm_loose(500.0, 300.0), CrymbleUI::Vec2.zero)
      leaves.map(&.measures).should eq([1, 1, 1, 1])
    end
  end

  it "measures a Popup's children twice per layout without a width (natural, then at the laid-out width), once with one" do
    [{nil, 2}, {200.0, 1}].each do |(width, expected)|
      popup = CrymbleUI::Popup.new(width: width, padding: 4.0)
      leaves = (0...3).map { FmLeaf.new(40.0, 20.0) }
      leaves.each { |l| popup.add_child(l) }
      CrymbleUI::Window.new("W", 800, 600).add_overlay(popup) # a popup lies in a window
      popup.layout(fm_loose(800.0, 600.0), CrymbleUI::Vec2.zero)
      leaves.map(&.measures).should eq([expected] * 3)
    end
  end

  # 12
  it "lays a popup's column out at its full height (no 400 cap): the last of 25 buttons takes its click" do
    app, renderer = fm_settled(FmPopupApp.new(:tall), 900, 1200)
    col = fm_rect(app, "fm_pop_col")
    last = fm_rect(app, "fm_pop_24")
    col.height.should be > 400.0 # coverage
    col.bottom.should be >= last.bottom
    fm_unreached(app, renderer, ["fm_pop_0", "fm_pop_24"]).should eq([] of String)
  end

  it "makes a popup with a width as tall as the flow it lays out: its last button takes its click" do
    app, renderer = fm_settled(FmPopupApp.new(:flow), 900, 1200)
    flow = fm_find(app, "fm_pop_flow")
    popup = fm_rect(app, "fm_pop")
    fm_rows(flow).should be > 1 # coverage: at 200 the flow wraps
    popup.bottom.should be >= fm_bottom(flow)
    fm_unreached(app, renderer, (0...8).map { |i| "fm_pop_#{i}" }).should eq([] of String)
  end

  it "scrolls a long list in a popup by a scroll view with a height (the remedy), its last item takes its click" do
    app, renderer = fm_settled(FmPopupApp.new(:scroll), 900, 1200)
    scroll = fm_rect(app, "fm_pop_scroll")
    scroll.height.should eq(150.0)
    30.times do
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), CrymbleUI::Vec2.new(scroll.x + 10.0, scroll.y + 10.0))
      renderer.settle_rendering(app)
    end
    last = fm_rect(app, "fm_pop_24")
    (last.bottom <= scroll.bottom + 0.01).should be_true # scrolled into view
    fm_unreached(app, renderer, ["fm_pop_24"]).should eq([] of String)
  end

  it "keeps a context menu's shortcut text at its natural width (a separator in a RecursiveGrid in a Popup)" do
    app, _ = fm_settled(FmContextMenuApp.new)
    sc = app.shortcut # an overlay: not found by id from the root
    natural = CrymbleUI::Layout.on_grid(CrymbleUI::Widget.measure_text("Ctrl+U", sc.font_size).width)
    (sc.viewport_bounds.width >= natural - 0.01).should be_true
  end

  # 13
  it "opens a combo list wide enough for its widest item beside the scrollbar's reserve" do
    app, renderer = fm_settled(FmComboApp.new)
    combo = fm_find(app, "fm_combo").as(CrymbleUI::ComboBox)
    click_on(app, combo)
    renderer.settle_rendering(app)
    popup = combo.current_popup || raise "the list did not open"
    item = popup.item_widgets[1]
    natural = CrymbleUI::Layout.on_grid(item.measure(fm_loose(Float64::INFINITY, Float64::INFINITY)).width)
    (natural > combo.viewport_bounds.width).should be_true # coverage: wider than the box
    (item.viewport_bounds.width >= natural - 0.01).should be_true
  end

  it "measures a combo list without a width at its list's natural width: its search field, laid out at the inner width, asks for none" do
    popup = CrymbleUI::ComboBoxPopup.new(items: ["Apple", "Banana"])
    CrymbleUI::Window.new("W", 800, 600).add_overlay(popup) # a popup lies in a window
    c = fm_loose(800.0, 600.0)
    m = popup.measure(c)
    popup.layout(c, CrymbleUI::Vec2.zero)
    popup.bounds.size.should eq(m)
    widest = popup.item_widgets.max_of { |i| CrymbleUI::Layout.on_grid(i.measure(fm_loose(Float64::INFINITY, Float64::INFINITY)).width) }
    m.width.should eq(CrymbleUI::Layout.on_grid(widest + CrymbleUI::ScrollView::SCROLLBAR_WIDTH + popup.padding * 2))
    popup.measure(fm_tight(m.width, m.height)).should eq(m)
  end

  it "measures a combo list item at the width it lays it out at: a bounded width whole, its natural one when unbounded" do
    item = CrymbleUI::ComboBoxItem.new("Banana")
    natural = item.measure(fm_loose(Float64::INFINITY, Float64::INFINITY))
    c = fm_loose(300.0, Float64::INFINITY)
    m = item.measure(c)
    item.layout(c, CrymbleUI::Vec2.zero)
    item.bounds.size.should eq(m)
    m.width.should eq(300.0)
    item.layout(fm_loose(Float64::INFINITY, Float64::INFINITY), CrymbleUI::Vec2.zero)
    # a float measurement against laid-out bounds: on the grid, both sides (R1)
    item.bounds.width.should eq(CrymbleUI::Layout.on_grid(natural.width))
    item.bounds.height.should eq(CrymbleUI::Layout.on_grid(natural.height))
  end

  it "constrains a combo list item's size: a min width above its natural width, a min or max height off its item height" do
    item = CrymbleUI::ComboBoxItem.new("Banana")
    natural = item.measure(fm_loose(Float64::INFINITY, Float64::INFINITY))
    wide = CrymbleUI::BoxConstraints.new(min_width: natural.width + 100.0, max_width: Float64::INFINITY,
      min_height: natural.height + 20.0, max_height: Float64::INFINITY)
    short = CrymbleUI::BoxConstraints.new(max_width: 300.0, max_height: natural.height - 10.0)
    {wide  => CrymbleUI::Size.new(natural.width + 100.0, natural.height + 20.0),
     short => CrymbleUI::Size.new(300.0, natural.height - 10.0)}.each do |c, size|
      item.measure(c).should eq(size)
      item.layout(c, CrymbleUI::Vec2.zero)
      item.bounds.size.should eq(CrymbleUI::Size.new(CrymbleUI::Layout.on_grid(size.width), CrymbleUI::Layout.on_grid(size.height)))
    end
  end

  # 14
  it "lays a separator out at the width it measured: the button after it in a row takes its click" do
    app, renderer = fm_settled(FmSeparatorApp.new)
    sep = fm_rect(app, "fm_sep")
    nxt = fm_rect(app, "fm_sep_next")
    (sep.right <= nxt.x).should be_true
    fm_rect(app, "fm_sep_row").right.should be >= nxt.right
    fm_unreached(app, renderer, ["fm_sep_next"]).should eq([] of String)
  end

  it "makes a column holding a separator measure what it lays out" do
    col = CrymbleUI::VStack.new(spacing: 2.0)
    sep = CrymbleUI::Separator.new
    col.add_child(FmLeaf.new(40.0, 10.0))
    col.add_child(sep)
    c = fm_loose(300.0, Float64::INFINITY)
    m = col.measure(c)
    col.layout(c, CrymbleUI::Vec2.zero)
    col.bounds.size.should eq(m)
    (sep.bounds.right <= col.bounds.width).should be_true
  end

  # 15
  it "measures a RecursiveGrid's row at the width its cells are laid out at: the row below starts below the flow" do
    app, renderer = fm_settled(FmGridApp.new, 360, 600)
    flow = fm_find(app, "fm_grid_flow")
    below = fm_rect(app, "fm_grid_below")
    natural = flow.measure(fm_loose(Float64::INFINITY, Float64::INFINITY)).width
    (flow.viewport_bounds.width < natural).should be_true # coverage: the column is scaled down from its natural
    fm_rows(flow).should be > 1
    below.y.should be >= fm_bottom(flow)
    fm_unreached(app, renderer, (0...8).map { |i| "fm_g_#{i}" } + ["fm_grid_below"]).should eq([] of String)
  end

  # 16
  it "refuses flex <= 0 at construction, and lays out a flex 1 Expanded whose button takes its click" do
    expect_raises(ArgumentError) { CrymbleUI::Expanded.new(flex: 0) }
    expect_raises(ArgumentError) { CrymbleUI::Expanded.new(flex: -1) }
    app, renderer = fm_settled(FmOneChildApp.new, 400, 300)
    fm_rect(app, "fm_one_b").width.should eq(fm_rect(app, "fm_one_exp").width)
    fm_unreached(app, renderer, ["fm_one_b"]).should eq([] of String)
  end

  it "refuses a second child of an Expanded where it is added, and takes the one it has again" do
    exp = CrymbleUI::Expanded.new
    first = FmLeaf.new(10.0, 10.0)
    exp.add_child(first)
    exp.add_child(first) # the one it has, again: no refusal
    exp.children.size.should eq(1)
    expect_raises(ArgumentError) { exp.add_child(FmLeaf.new(10.0, 10.0)) }
    exp.children.size.should eq(1)
  end

  it "constrains an empty stack's size" do
    c = CrymbleUI::BoxConstraints.new(min_width: 50.0, max_width: 200.0, min_height: 30.0, max_height: 100.0)
    CrymbleUI::HStack.new(padding: 2.0).measure(c).should eq(CrymbleUI::Size.new(50.0, 30.0))
    CrymbleUI::VStack.new(padding: 2.0).measure(c).should eq(CrymbleUI::Size.new(50.0, 30.0))
  end

  # 17 - guards
  it "answers, for a bounded main axis with an Expanded child, the extent it lays out (both axes)" do
    {true, false}.each do |horizontal|
      stack = fm_stack(horizontal, spacing: 5.0, padding: 2.0)
      stack.add_child(FmLeaf.new(60.0, 20.0))
      stack.add_child(CrymbleUI::Expanded.new.tap(&.add_child(FmLeaf.new(10.0, 20.0))))
      c = fm_loose(500.0, 300.0)
      m = stack.measure(c)
      stack.layout(c, CrymbleUI::Vec2.zero)
      stack.bounds.size.should eq(m)
      (horizontal ? m.width : m.height).should eq(horizontal ? 500.0 : 300.0)
    end
  end

  it "keeps a single Expanded child at its natural size on an unbounded main axis" do
    row = CrymbleUI::HStack.new(spacing: 5.0)
    row.add_child(FmLeaf.new(60.0, 20.0))
    leaf = FmLeaf.new(40.0, 30.0)
    row.add_child(CrymbleUI::Expanded.new.tap(&.add_child(leaf)))
    free = fm_loose(Float64::INFINITY, 300.0)
    m = row.measure(free)
    row.layout(free, CrymbleUI::Vec2.zero)
    row.bounds.size.should eq(m)
    m.should eq(CrymbleUI::Size.new(105.0, 30.0))
    leaf.bounds.width.should eq(40.0)
  end

  it "lays a fit: :loose Expanded's child out at its natural size within the share" do
    row = CrymbleUI::HStack.new(spacing: 0.0)
    leaf = FmLeaf.new(40.0, 30.0)
    exp = CrymbleUI::Expanded.new(fit: :loose)
    exp.add_child(leaf)
    row.add_child(exp)
    row.layout(fm_loose(300.0, 100.0), CrymbleUI::Vec2.zero)
    exp.bounds.width.should eq(300.0)
    leaf.bounds.size.should eq(CrymbleUI::Size.new(40.0, 30.0))
  end

  it "measures a fit: :loose Expanded's child loose, as it lays it out: a row is as tall as the loose child, not the tight one" do
    {CrymbleUI::Expanded::Fit::Loose => {CrymbleUI::Size.new(300.0, 20.0), CrymbleUI::Size.new(40.0, 20.0)},
     CrymbleUI::Expanded::Fit::Tight => {CrymbleUI::Size.new(300.0, 150.0), CrymbleUI::Size.new(300.0, 150.0)}}.each do |fit, (row_size, leaf_size)|
      row = CrymbleUI::HStack.new(spacing: 0.0)
      leaf = FmAspectLeaf.new(40.0)
      exp = CrymbleUI::Expanded.new(fit: fit)
      exp.add_child(leaf)
      row.add_child(exp)
      c = fm_loose(300.0, 400.0)
      row.measure(c).should eq(row_size)
      row.layout(c, CrymbleUI::Vec2.zero)
      row.bounds.size.should eq(row_size)
      exp.bounds.size.should eq(row_size)
      leaf.bounds.size.should eq(leaf_size)
    end
  end

  it "lays a fit: :loose Expanded's child out at c loosened, the box it measured it in, not loose within its own size" do
    exp = CrymbleUI::Expanded.new(fit: :loose)
    leaf = FmHeightBoundLeaf.new
    exp.add_child(leaf)
    c = fm_loose(300.0, 200.0)
    exp.measure(c).should eq(CrymbleUI::Size.new(100.0, 10.0))
    exp.layout(c, CrymbleUI::Vec2.zero)
    exp.bounds.size.should eq(CrymbleUI::Size.new(100.0, 10.0))
    leaf.bounds.size.should eq(CrymbleUI::Size.new(100.0, 10.0))
  end

  it "makes a fill_area Expanded answer the cross bound it fills" do
    row = CrymbleUI::HStack.new(spacing: 0.0)
    row.add_child(FmLeaf.new(40.0, 30.0))
    exp = CrymbleUI::Expanded.new(fill_area: true)
    exp.add_child(FmLeaf.new(20.0, 10.0))
    row.add_child(exp)
    c = fm_loose(300.0, 100.0)
    row.measure(c).should eq(CrymbleUI::Size.new(300.0, 100.0))
    row.layout(c, CrymbleUI::Vec2.zero)
    exp.bounds.height.should eq(100.0)
  end

  it "insets by the padding on both axes, measured as laid out" do
    {true, false}.each do |horizontal|
      stack = fm_stack(horizontal, spacing: 3.0, padding: 7.0)
      a = FmLeaf.new(30.0, 20.0)
      stack.add_child(a)
      stack.add_child(CrymbleUI::Expanded.new.tap(&.add_child(FmLeaf.new(10.0, 10.0))))
      c = fm_loose(200.0, 150.0)
      m = stack.measure(c)
      stack.layout(c, CrymbleUI::Vec2.zero)
      stack.bounds.size.should eq(m)
      a.bounds.position.should eq(CrymbleUI::Vec2.new(7.0, 7.0))
    end
  end

  it "keeps a skipped child's place: the cursor advances by its bounds" do
    row = CrymbleUI::VStack.new(spacing: 4.0)
    a = FmLeaf.new(30.0, 20.0)
    b = FmLeaf.new(30.0, 20.0)
    row.add_child(a)
    row.add_child(CrymbleUI::Expanded.new.tap(&.add_child(FmLeaf.new(10.0, 10.0))))
    row.add_child(b)
    c = fm_loose(200.0, 300.0)
    row.layout(c, CrymbleUI::Vec2.zero)
    first = b.bounds
    row.mark_needs_layout
    row.layout(c, CrymbleUI::Vec2.zero)
    b.bounds.should eq(first)
    b.bounds.bottom.should eq(300.0)
  end

  it "answers a min_intrinsic query at MAX, NaN and 1e300 without faulting" do
    {true, false}.each do |horizontal|
      stack = fm_stack(horizontal, spacing: 5.0, padding: 2.0)
      stack.add_child(FmLeaf.new(30.0, 20.0))
      stack.add_child(CrymbleUI::Expanded.new.tap(&.add_child(FmLeaf.new(10.0, 12.0))))
      [Float64::MAX, Float64::NAN, 1e300, Float64::INFINITY].each do |v|
        stack.min_intrinsic_width(v).finite?.should be_true
        stack.min_intrinsic_height(v).finite?.should be_true
      end
    end
  end
end
