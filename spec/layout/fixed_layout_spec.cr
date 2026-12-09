require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/configurable_matrix_adapter"
require "../../examples/showcase_demo"

# THE LAYOUT GRID. The library's own layout sums run on the 1/256 px grid, so measure and layout agree and a sum
# subtracted back is exact; the public Float64 API is unchanged. This file holds what that must deliver, as the
# user sees it where it can be seen (pixels), and as geometry where a 1-ulp error is invisible but still a broken
# law (each such case says so):
#
#   (a) a one-row flow stays one row, every child inside it      (d) an unconvertible value: skipped and reported
#   (b) a combo popup whose items fit paints no scrollbar        (h) every laid-out bounds is on the grid
#   (c) flex parts sum exactly to the space they split           (i) "unbounded" is INFINITY, never Float64::MAX
#
# and the guards on the change's side effects, which already hold: (e) no layout churn under an off-grid parent,
# (e2) no lost skip, (f) the combo popup's clears, (f2) the O(1) panel drag, (g) no false clip band, (j)
# containment under a float-placing parent, (k) a scrollbar only for real overflow.
#
# Counters follow the perf pattern: settled, zeroed right before the step they measure, absolute `le` bounds.
# Every example that zooms resets the zoom in an `ensure`.

private GRID  = 256.0
private RED   = CrymbleUI::Color.new(255_u8, 0_u8, 0_u8)
private BLUE  = CrymbleUI::Color.new(0_u8, 0_u8, 255_u8)
private GREEN = CrymbleUI::Color.new(0_u8, 160_u8, 0_u8)

# v on the 1/256 grid, half-up - the rounding the grid uses
private def grid_q(v : Float64) : Float64
  ((v * GRID) + 0.5).floor / GRID
end

private def off_grid?(v : Float64) : Bool
  v.finite? && v.abs < 1e12 && (v * GRID) != (v * GRID).round
end

private def off_grid_rect?(r : CrymbleUI::Rect) : Bool
  off_grid?(r.x) || off_grid?(r.y) || off_grid?(r.width) || off_grid?(r.height)
end

private def set_zoom(factor : Float64) : Nil
  CrymbleUI::FontSizing.reset_zoom
  while CrymbleUI::FontSizing.zoom_factor < factor - 1e-9
    CrymbleUI::FontSizing.zoom_in
  end
end

private def all_widgets(root : CrymbleUI::Widget) : Array(CrymbleUI::Widget)
  out = [] of CrymbleUI::Widget
  stack = [root] of CrymbleUI::Widget
  while w = stack.pop?
    out << w
    stack.concat(w.children)
  end
  out
end

# Is a scrollbar (track or thumb) painted in `sv`'s scrollbar column? Two rows of the column 8 px in from the right.
private def scrollbar_painted?(renderer, sv : CrymbleUI::Widget) : Bool
  ab = sv.absolute_bounds
  x = (ab.x + ab.width - 8).to_i
  track = CrymbleUI::Theme.current.scrollbar_track
  thumb = CrymbleUI::Theme.current.scrollbar_thumb
  [(ab.y + 20).to_i, (ab.y + ab.height / 2).to_i].any? do |y|
    pixel = renderer.backend.get_pixel(x, y)
    pixel == track || pixel == thumb
  end
end

# A block of one colour at a fixed size, constrained like a real leaf.
private class FxlBlock < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64, @color : CrymbleUI::Color = RED, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(@w, @h))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @color).as(CrymbleUI::DrawPrimitive)]
  end
end

# A width-dependent child: greedy word wrap at the offered max_width (wrapping text, without a font).
private class FxlWrap < CrymbleUI::Widget
  getter words : Array(Float64)

  def initialize(@words : Array(Float64), @space : Float64 = 4.3, @line_h : Float64 = 18.0)
    super(id: nil)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    widest = 0.0
    line = 0.0
    lines = 1
    @words.each_with_index do |w, i|
      if i > 0 && line + @space + w > constraints.max_width
        widest = {widest, line}.max
        line = w
        lines += 1
      else
        line = i == 0 ? w : line + @space + w
      end
    end
    widest = {widest, line}.max
    constraints.constrain(CrymbleUI::Size.new(widest, lines * @line_h))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), RED).as(CrymbleUI::DrawPrimitive)]
  end
end

# A parent OUTSIDE the grid's layout code that places its children at given float x positions with tight float
# widths (a column placer like RecursiveGrid). Its own width is xs.last + ws.last, in float.
private class FxlFloatRow < CrymbleUI::Widget
  def initialize(@xs : Array(Float64), @ws : Array(Float64), @h : Float64, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@xs.last + @ws.last, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.each_with_index do |child, i|
      child.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@ws[i], @h)), CrymbleUI::Vec2.new(@xs[i], 0.0))
    end
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# Lays its children out tight at a fixed size, at its origin.
private class FxlTightBox < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.each { |c| c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@w, @h)), CrymbleUI::Vec2.zero) }
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A parent outside the grid's layout code that hands its children Float64::MAX as "unbounded" - the producer shape
# lint (i) forbids in the library, still possible in a consumer's widget.
private class FxlMaxParent < CrymbleUI::Widget
  def initialize(id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 200.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    y = 0.0
    @children.each do |child|
      child.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::MAX, Float64::MAX)), CrymbleUI::Vec2.new(0.0, y))
      y += child.bounds.height if child.bounds.height.finite? && child.bounds.height < 1000.0
    end
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A DecoratedContainer with nothing of its own: VStack's arithmetic under another class.
private class FxlDeco < CrymbleUI::DecoratedContainer
end

private def expanded_block(w : Float64, h : Float64) : CrymbleUI::Expanded
  CrymbleUI::Expanded.new(fill_area: true).tap { |e| e.add_child(FxlBlock.new(w, h)) }
end

# ---------------------------------------------------------------------------------------------------------- apps

private class FxlComboApp < CrymbleUI::App
  ITEMS = ["Argentina", "Australia", "Austria", "Belgium", "Brazil", "Chile", "Denmark", "Egypt"]
  property n = 4

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Combo", 400, 300)
    vs = CrymbleUI::VStack.new
    vs.add_child(CrymbleUI::ComboBox.new(items: ITEMS[0, @n], selected: 0, width: 200.0, id: "combo"))
    window.add_child(vs)
    window
  end
end

private class FxlPaddedComboApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Combo", 400, 300)
    vs = CrymbleUI::VStack.new(id: "vs", padding: 3.3)
    vs.add_child(CrymbleUI::Text.new("pick", id: "t"))
    vs.add_child(CrymbleUI::ComboBox.new(items: ["Argentina", "Australia", "Austria", "Belgium"], selected: 0, width: 200.0, id: "combo"))
    window.add_child(vs)
    window
  end
end

# DSL-style: NEW instances on every build. Grid-laid-out widgets of every kind under a float-placing parent.
private class FxlChurnApp < CrymbleUI::App
  property label = 0

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Churn", 700, 400)
    vs = CrymbleUI::VStack.new(id: "root_vs", spacing: 4.0)
    vs.add_child(CrymbleUI::Text.new("label #{@label}", id: "lbl"))
    row = FxlFloatRow.new([3.3, 61.7, 140.15, 230.05], [55.1, 74.9, 85.3, 100.7], 120.3, id: "row")
    c0 = CrymbleUI::VStack.new(id: "c0", spacing: 2.0)
    c0.add_child(CrymbleUI::Button.new("a", id: "c0a"))
    c0.add_child(CrymbleUI::Button.new("b", id: "c0b"))
    c1 = CrymbleUI::HStack.new(id: "c1")
    c1.add_child(CrymbleUI::Expanded.new(id: "c1e", fill_area: true).tap { |e| e.add_child(FxlBlock.new(1.0, 10.0, id: "c1f")) })
    c2 = CrymbleUI::FlowLayout.new(id: "c2", hspacing: 2.5, vspacing: 2.0)
    %w(x yy zzz w).each_with_index { |t, i| c2.add_child(CrymbleUI::Button.new(t, id: "c2b#{i}")) }
    c3 = CrymbleUI::ScrollView.new(id: "c3")
    inner = CrymbleUI::VStack.new(id: "c3v")
    3.times { |i| inner.add_child(CrymbleUI::Button.new("s#{i}", id: "c3b#{i}")) }
    c3.set_content(inner)
    [c0, c1, c2, c3].each { |c| row.add_child(c) }
    vs.add_child(row)
    window.add_child(vs)
    window
  end
end

# A widget whose measure answers an INFINITY height: the value the grid cannot hold. (An Image given only a width
# used to do this; it measures square now, so this fixture states the case itself.)
private class FxlInfiniteWidget < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(50.0, Float64::INFINITY)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# DSL-style: a widget with an INFINITY extent above a Button, in a VStack in a ScrollView.
private class FxlImageApp < CrymbleUI::App
  property n = 0
  property clicks = 0

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("F", 400, 300)
    sv = CrymbleUI::ScrollView.new(id: "sv")
    vs = CrymbleUI::VStack.new(id: "vs")
    vs.add_child(FxlInfiniteWidget.new(id: "img"))
    vs.add_child(CrymbleUI::Button.new("Below #{@n}", id: "btn") { @clicks += 1 })
    sv.set_content(vs)
    window.add_child(sv)
    window
  end
end

# The grid-law walk's panel scene: a WindowPanel at a zoom-scaled, centred (off-grid) place holding stacks and a
# ScrollView, and a LayerBox sized by percent of the window.
private class FxlPanelApp < CrymbleUI::App
  property tick = 0

  def build : CrymbleUI::Widget
    z = CrymbleUI::FontSizing.zoom_factor
    w = 333.37 * z
    window = CrymbleUI::Window.new("P", 900, 700)
    panel = CrymbleUI::WindowPanel.new("Panel", (900.0 - w) / 2.0, 47.15 * z, w, 250.7 * z, id: "p")
    vs = CrymbleUI::VStack.new(id: "pvs", spacing: 3.3, padding: 2.7)
    vs.add_child(CrymbleUI::Text.new("tick #{@tick}", id: "tick"))
    4.times { |i| vs.add_child(CrymbleUI::Button.new("b#{i}", id: "pb#{i}") { }) }
    sv = CrymbleUI::ScrollView.new(id: "psv", max_height: 60.0)
    inner = CrymbleUI::VStack.new(id: "psvv")
    6.times { |i| inner.add_child(CrymbleUI::Button.new("s#{i}", id: "ps#{i}") { }) }
    sv.set_content(inner)
    vs.add_child(sv)
    panel.add_child(vs)
    window.add_child(panel)
    lb = CrymbleUI::LayerBox.new(0.0, 0.0, nil, nil, id: "lb", alignment: CrymbleUI::Alignment::BottomRight,
      width_spec: CrymbleUI::Percent.new(0.213), height_spec: CrymbleUI::Percent.new(0.117), margin: 3.3)
    lb.add_child(CrymbleUI::Text.new("overlay", id: "lbt"))
    window.add_child(lb)
    window
  end
end

# Fractional column widths and row heights (frame units) for the sticky matrix.
private class FxlMatrixAdapter < ConfigurableMatrixAdapter
  def get_sizes : {Array(Float64), Array(Float64)}
    rows, cols = super
    fr = [1.13, 1.37, 0.91, 1.71, 1.05]
    fc = [3.3, 2.71, 4.13, 5.07, 3.97, 6.61, 2.29]
    {rows.map_with_index { |_, i| fr[i % fr.size] }, cols.map_with_index { |_, i| fc[i % fc.size] }}
  end
end

# A parent outside the grid's layout code with an off-grid tight size, placing its child at an off-grid offset.
private class FxlOffGridBox < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64, @at : CrymbleUI::Vec2, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@w, @h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.each { |c| c.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@w - @at.x, @h - @at.y)), @at) }
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# The grid-law walk's matrix scene: a VirtualMatrix with sticky header rows and columns (compound headers) and
# fractional sizes, under an off-grid parent.
private class FxlMatrixApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("VM", 900, 650)
    box = FxlOffGridBox.new(811.7, 603.3, CrymbleUI::Vec2.new(5.3, 7.1), id: "box")
    box.add_child(CrymbleUI::VirtualMatrix.new(adapter: FxlMatrixAdapter.new(2, 2, 3, 3, 4, 2), id: "vm"))
    window.add_child(box)
    window
  end
end

# Fixed content: its arrangement does not depend on the space offered (the default), and its size is its own.
# Counts its own full layouts, for itself and its child alike.
private class FxlFixedContent < CrymbleUI::Widget
  class_property full_layouts = 0

  def initialize(@w : Float64, id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(@w, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    FxlFixedContent.full_layouts += 1
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(@bounds.size), CrymbleUI::Vec2.zero) }
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# Hands its child a loose, off-grid max width that a spec moves.
private class FxlMaxWidthParent < CrymbleUI::Widget
  property max = 10.3 + 1e-6

  def initialize(id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    @children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(@max, 20.0)), CrymbleUI::Vec2.zero) }
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# One-row button flows that the float layout broke onto two rows: {labels, hspacing, padding}. Found by a seeded
# sweep (4000 random rows of these words, Random.new(7)); each is a row whose measured width the layout's own
# re-packing did not reproduce.
private BUTTON_ROWS = [
  { %w(Riley Kaden Riley Will Arizona Jezelia Helen), 4.0, 2.0 },
  { %w(Boston Arizona Arizona Rafferty Rafferty Arizona Rafferty Denny), 6.0, 0.0 },
  { %w(Sauron Max Amanita Boston), 8.0, 0.0 },
  { %w(Jared Helen Alan Helen Samwise Alan Sauron), 4.0, 2.0 },
  { %w(Sauron Max Arizona Riley Jared), 8.0, 0.0 },
  { %w(Max Sauron Melanie Jared Rafferty), 6.0, 2.0 },
]

# ------------------------------------------------------------------------------------------------------- specs

describe "the layout grid" do
  describe "(a) a one-row flow" do
    # Child widths on and next to half-grid points ((2n+1)/512, one ulp either side), the flow at a non-zero x:
    # where a float sum lands either side of a rounding point. Offered its own measured width (shrink-wrapped),
    # the flow must lay every child out on that one row and inside its bounds - exactly (tolerance 0).
    it "stays one row, every child inside it, at half-grid widths (seeded sweep)" do
      rng = Random.new(311)
      broken = 0
      escaped = 0
      float_fit_escaped = 0
      total = 0
      first = nil
      [8.0, 3.0, 2.7].each do |pad|
        [8.0, 4.0, 2.5].each do |hs|
          400.times do
            n = rng.rand(2..8)
            ws = Array.new(n) do
              w = (2 * rng.rand(2000..30000) + 1) / 512.0
              case rng.rand(3)
              when 0 then w.prev_float
              when 1 then w
              else        w.next_float
              end
            end
            flow = CrymbleUI::FlowLayout.new(hspacing: hs, vspacing: 4.0, padding: pad)
            ws.each { |w| flow.add_child(FxlBlock.new(w, 20.0)) }
            natural = flow.measure(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, Float64::INFINITY)))
            flow.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(natural.width, Float64::INFINITY)), CrymbleUI::Vec2.new(8.0, 0.0))
            total += 1
            rows = flow.children.map(&.bounds.y).uniq.size
            inside = flow.children.all? { |c| c.bounds.right <= flow.bounds.width && c.bounds.bottom <= flow.bounds.height }
            broken += 1 if rows != 1
            escaped += 1 unless inside
            first ||= {pad, hs, ws} if rows != 1 || !inside
            # The same children offered the FLOAT sum as width (a caller that sums in float): the flow may wrap
            # there, but never lays a child outside itself.
            flow2 = CrymbleUI::FlowLayout.new(hspacing: hs, vspacing: 4.0, padding: pad)
            ws.each { |w| flow2.add_child(FxlBlock.new(w, 20.0)) }
            float_sum = pad * 2 + ws.sum + hs * (n - 1)
            flow2.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(float_sum, Float64::INFINITY)), CrymbleUI::Vec2.new(8.0, 0.0))
            float_fit_escaped += 1 unless flow2.children.all? { |c| c.bounds.right <= flow2.bounds.width && c.bounds.bottom <= flow2.bounds.height }
          end
        end
      end
      summary = "of #{total} flows: #{broken} not one row, #{escaped} with a child outside, #{float_fit_escaped} " \
                "outside at a float-sum width; first: #{first.inspect}"
      broken.should eq(0), summary
      escaped.should eq(0), summary
      float_fit_escaped.should eq(0), summary
    end

    # The same defect with real Buttons, through App: the last Button is painted in its row (where the row puts
    # it, after its neighbour), and the sibling below the flow is painted directly under it.
    BUTTON_ROWS.each do |(labels, hspacing, padding)|
      it "paints the last Button of #{labels.join(" ")} in its row (hspacing #{hspacing}, padding #{padding})" do
        renderer = CrymbleUI::Testing::TestRenderer.new(1000, 200)
        app = TestApp.new
        window = CrymbleUI::Window.new("T", 1000, 200)
        vs = CrymbleUI::VStack.new(spacing: 0.0)
        flow = CrymbleUI::FlowLayout.new(hspacing: hspacing, vspacing: 4.0, padding: padding)
        labels.each { |l| flow.add_child(CrymbleUI::Button.new(l) { }) }
        below = FxlBlock.new(900.0, 40.0, BLUE)
        vs.add_child(flow)
        vs.add_child(below)
        window.add_child(vs)
        app.root_widget = window
        renderer.settle_rendering(app)

        first = flow.children.first.absolute_bounds
        prev = flow.children[-2].absolute_bounds
        last = flow.children.last
        # instrument: a Button's own fill, 3 px into it (inside its 1 px border, above its label)
        button_fill = renderer.backend.get_pixel((first.x + 3).to_i, (first.y + 3).to_i)
        button_fill.should_not eq(renderer.backend.get_pixel((first.x - 3).to_i, (first.y + 3).to_i))
        # the last Button where its row puts it: after its neighbour, on the first Button's row
        at_x = prev.right + hspacing
        renderer.backend.get_pixel((at_x + 3).to_i, (first.y + 3).to_i).should eq(button_fill)
        renderer.backend.get_pixel((at_x + 3).to_i, (first.y + first.height - 4).to_i).should eq(button_fill)
        last.absolute_bounds.y.should eq(first.y)
        # the sibling directly below the flow, painted there
        fa = flow.absolute_bounds
        below.absolute_bounds.y.should eq(fa.bottom)
        renderer.backend.get_pixel((fa.x + 3).to_i, (fa.bottom + 3).to_i).should eq(BLUE)
      end
    end

    # A child whose height depends on the width it is offered (wrapping text): the flow lays it out with the
    # constraints it measured it with, so no child comes out taller than measured, and none escapes the flow or
    # overlaps a sibling.
    it "lays width-dependent children out as it measured them (seeded sweep)" do
      rng = Random.new(6311)
      taller = 0
      escaped = 0
      overlapping = 0
      first = nil
      3000.times do
        pad = [0.0, 2.7, 3.3, 5.1].sample(rng)
        flow = CrymbleUI::FlowLayout.new(hspacing: [2.5, 4.3, 8.0].sample(rng), vspacing: 3.1, padding: pad)
        kids = Array.new(rng.rand(1..6)) { FxlWrap.new(Array.new(rng.rand(1..7)) { rng.rand(10..60) + rng.rand }) }
        kids.each { |k| flow.add_child(k) }
        m = rng.rand(80..400) + rng.rand
        flow.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(m, Float64::INFINITY)), CrymbleUI::Vec2.new(3.3, 0.0))
        inner = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new({m - pad * 2, 0.0}.max, Float64::INFINITY))
        t = kids.count { |k| k.bounds.height > k.measure(inner).height }
        e = kids.any? { |k| k.bounds.right > flow.bounds.width || k.bounds.bottom > flow.bounds.height }
        o = kids.size > 1 && kids.each_combination(2).any? do |(a, b)|
          x = a.bounds
          z = b.bounds
          {x.right - z.left, z.right - x.left, x.bottom - z.top, z.bottom - x.top}.min > 0.0
        end
        taller += 1 if t > 0
        escaped += 1 if e
        overlapping += 1 if o
        first ||= {pad, m, kids.map(&.words)} if t > 0 || e || o
      end
      summary = "of 3000 flows: #{taller} with a child taller than measured, #{escaped} with a child outside, " \
                "#{overlapping} with overlapping children; first: #{first.inspect}"
      taller.should eq(0), summary
      escaped.should eq(0), summary
      overlapping.should eq(0), summary
    end
  end

  describe "(b) a combo popup's scrollbar" do
    # Every item count from 1 to 8 at every zoom step, zooming up from the smallest and back down: a popup whose
    # items fit paints no scrollbar, and one that overflows by a grid unit or more paints it. "Fit" is content <=
    # viewport up to float noise (1e-6): the popup is sized to its items, so where they fit the two are the same
    # sum, added up twice - the float sums differ by an ulp, which painted a scrollbar for nothing to scroll.
    # Read from the scrollbar column's pixels; content and viewport only classify the case.
    it "is painted only when the items overflow (1-8 items x every zoom step, up and down)" do
      spurious = [] of String
      missing = [] of String
      cases = 0
      begin
        (1..8).each do |n|
          CrymbleUI::FontSizing.reset_zoom
          while CrymbleUI::FontSizing.zoom_out
          end
          renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
          app = FxlComboApp.new
          app.n = n
          app.build_tree
          renderer.render_frame(app)
          combo = app.find("combo").as(CrymbleUI::ComboBox)
          click_at(app, combo.absolute_bounds.center)
          renderer.settle_rendering(app)
          direction = :up
          loop do
            # the live box: a rebuild's successor takes the open list, and the old box forgets it
            popup = app.find("combo").as(CrymbleUI::ComboBox).current_popup.not_nil!
            sv = popup.children.find(&.is_a?(CrymbleUI::ScrollView)).not_nil!.as(CrymbleUI::ScrollView)
            painted = scrollbar_painted?(renderer, sv)
            c = sv.content_size.height
            v = sv.viewport_size.height
            cases += 1
            tag = "#{n} items at #{(CrymbleUI::FontSizing.zoom_factor * 100).round.to_i} % (#{direction}): content #{c}, viewport #{v}"
            spurious << tag if painted && c <= v + 1e-6
            missing << tag if !painted && c >= v + 1.0 / GRID
            stepped = direction == :up ? CrymbleUI::FontSizing.zoom_in : CrymbleUI::FontSizing.zoom_out
            unless stepped # at an end of the zoom range: turn back once, stop at the other end
              break if direction == :down
              direction = :down
              break unless CrymbleUI::FontSizing.zoom_out
            end
            app.root.try(&.mark_needs_layout)
            app.rebuild
            renderer.settle_rendering(app)
          end
        end
      ensure
        CrymbleUI::FontSizing.reset_zoom
      end
      cases.should be >= 8 * 25 # instrument: the whole sweep ran (13 steps up, 12 back down)
      missing.should eq([] of String), "#{missing.size} of #{cases} popups that overflow paint no scrollbar: #{missing.join("; ")}"
      spurious.should eq([] of String), "#{spurious.size} of #{cases} popups whose items fit paint a scrollbar: #{spurious.join("; ")}"
    end

    # The rule at its threshold, both sides, on a plain ScrollView: content equal to the viewport paints no
    # track; content one grid unit (1/256 px) past it paints one. Viewports on and off the grid.
    [100.0, 100.3, 57.75].each do |viewport|
      it "paints a scrollbar for one grid unit of overflow and none for an exact fit (viewport #{viewport})" do
        {grid_q(viewport) => false, viewport => false, grid_q(viewport) + 1.0 / GRID => true}.each do |content, expected|
          next if content > viewport && !expected # q(v) above an off-grid v: neither side of the threshold
          renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
          app = TestApp.new
          window = CrymbleUI::Window.new("T", 300, 200)
          box = FxlTightBox.new(200.0, viewport)
          sv = CrymbleUI::ScrollView.new
          sv.set_content(CrymbleUI::VStack.new.tap { |v| v.add_child(FxlBlock.new(50.0, content)) })
          box.add_child(sv)
          window.add_child(box)
          app.root_widget = window
          renderer.settle_rendering(app)
          scrollbar_painted?(renderer, sv).should eq(expected), "content #{content} in viewport #{viewport}"
        end
      end
    end
  end

  # FLEX: the Expanded parts of a stack split the space left to them. A geometry-law tripwire: a split that
  # overshoots its parent by one ulp is not visible on screen, but it is a child outside its parent, and the
  # parts no longer tile.
  describe "(c) flex parts" do
    totals = [100.0, 99.7, 333.3, 125.6]

    it "sum exactly to the inner width in an HStack, each within one grid unit of its share (7 x flex 1)" do
      bad = [] of String
      totals.each do |t|
        hs = CrymbleUI::HStack.new
        7.times { hs.add_child(expanded_block(1.0, 10.0)) }
        hs.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(t, 20.0)), CrymbleUI::Vec2.zero)
        parts = hs.children.map(&.bounds.width)
        share = hs.bounds.width / 7
        tiled = hs.children.each_cons_pair.all? { |a, b| a.bounds.right == b.bounds.x }
        exact = hs.children.last.bounds.right == hs.bounds.width
        near = parts.all? { |p| (p - share).abs <= 1.0 / GRID }
        bad << "#{t}: parts #{parts.uniq}, last edge #{hs.children.last.bounds.right} of #{hs.bounds.width}" unless tiled && exact && near
      end
      bad.should eq([] of String)
    end

    it "sum exactly to the inner height in a VStack, each within one grid unit of its share (7 x flex 1)" do
      bad = [] of String
      totals.each do |t|
        vs = CrymbleUI::VStack.new
        7.times { vs.add_child(expanded_block(10.0, 1.0)) }
        vs.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(20.0, t)), CrymbleUI::Vec2.zero)
        parts = vs.children.map(&.bounds.height)
        share = vs.bounds.height / 7
        tiled = vs.children.each_cons_pair.all? { |a, b| a.bounds.bottom == b.bounds.y }
        exact = vs.children.last.bounds.bottom == vs.bounds.height
        near = parts.all? { |p| (p - share).abs <= 1.0 / GRID }
        bad << "#{t}: parts #{parts.uniq}, last edge #{vs.children.last.bounds.bottom} of #{vs.bounds.height}" unless tiled && exact && near
      end
      bad.should eq([] of String)
    end

    it "sum exactly to the inner height in a DecoratedContainer, each within one grid unit of its share (7 x flex 1)" do
      bad = [] of String
      totals.each do |t|
        dc = FxlDeco.new
        7.times { dc.add_child(expanded_block(10.0, 1.0)) }
        dc.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(20.0, t)), CrymbleUI::Vec2.zero)
        parts = dc.children.map(&.bounds.height)
        share = dc.bounds.height / 7
        tiled = dc.children.each_cons_pair.all? { |a, b| a.bounds.bottom == b.bounds.y }
        exact = dc.children.last.bounds.bottom == dc.bounds.height
        near = parts.all? { |p| (p - share).abs <= 1.0 / GRID }
        bad << "#{t}: parts #{parts.uniq}, last edge #{dc.children.last.bounds.bottom} of #{dc.bounds.height}" unless tiled && exact && near
      end
      bad.should eq([] of String)
    end

    # The unbounded main axis's flex rule, ceil(n * T / f), exactly on the grid and in Split's divmod form: the
    # Expanded child of weight f then gets at least its natural n out of the weight sum T (Split's part i exceeds
    # rest * f_i / T - 1 raw).
    it "computes ceil(n * T / f) exactly (scale_ceil), so every Expanded share is at least its natural extent" do
      CrymbleUI::Fixed.new(10_i64).scale_ceil(3, 2).raw.should eq(15)
      CrymbleUI::Fixed.new(11_i64).scale_ceil(3, 2).raw.should eq(17) # 16.5 up
      CrymbleUI::Fixed.new(7_i64).scale_ceil(1, 3).raw.should eq(3)   # 2.33 up
      CrymbleUI::Fixed::ZERO.scale_ceil(5, 3).raw.should eq(0)
      # within LIMIT and a weight sum of 2^26: no overflow; a result past LIMIT is a value
      big = CrymbleUI::Fixed.from(CrymbleUI::Fixed::LIMIT)
      (big.scale_ceil(1 << 20, 1) > big).should be_true
      bad = [] of String
      [{300.0, 1, 2}, {300.0, 1, 3}, {20.0, 3, 4}, {0.1, 7, 9}, {123.45, 2, 5}, {1.0 / 256, 1, 1000}].each do |(n, f, t)|
        nat = CrymbleUI::Fixed.from(n)
        rest = nat.scale_ceil(t, f)
        part = CrymbleUI::Fixed::Split.new(rest, t.to_i64).take(f)
        bad << "#{n} #{f}/#{t}: part #{part} < #{nat}" if part < nat
      end
      bad.should eq([] of String)
    end

    # A min_intrinsic query has no fault channel: a value the grid cannot hold is no bound at all
    it "reads a query's argument on the grid, nil for INFINITY, MAX, NaN and 1e300 (query_bound, inner_bound)" do
      CrymbleUI::Fixed.query_bound(20.5).should eq(CrymbleUI::Fixed.from(20.5))
      [Float64::INFINITY, Float64::MAX, Float64::NAN, 1e300].each do |v|
        CrymbleUI::Fixed.query_bound(v).should be_nil
        CrymbleUI::Fixed.inner_bound(v, CrymbleUI::Fixed.from(4.0)).should eq(Float64::INFINITY)
      end
      CrymbleUI::Fixed.inner_bound(3.0, CrymbleUI::Fixed.from(4.0)).should eq(0.0)
      CrymbleUI::Fixed.inner_bound(30.0, CrymbleUI::Fixed.from(4.0)).should eq(26.0)
    end

    # A weight <= 0 has no share (and on an unbounded main axis no natural-size rule: n / 0): it is refused where
    # it is written, never met mid-layout.
    it "refuses a flex <= 0 at construction" do
      expect_raises(ArgumentError) { CrymbleUI::Expanded.new(flex: -1) }
      expect_raises(ArgumentError) { CrymbleUI::Expanded.new(flex: 0) }
      CrymbleUI::Expanded.new(flex: 1).flex.should eq(1)
    end
  end

  # A value the grid cannot hold (an INFINITY extent, Float64::MAX as a bound) is not painted: the widget is
  # skipped and reported once, with its path and the remedy - and everything beside it is laid out and painted.
  describe "(d) a value the grid cannot hold" do
    it "reports a widget with an INFINITY extent once, by its path and the remedy, across rebuilds" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = FxlImageApp.new
      CrymbleUI::Widget.app = app
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /Window\/sv\/vs\/img\b.*Float64::INFINITY/) do
        app.build_tree
        renderer.settle_rendering(app)
        reported = CrymbleUI::LayerRenderer::Counters.frame_unpaintable_skips
        5.times do
          app.n += 1
          app.request_rebuild
          renderer.settle_rendering(app)
        end
        # the rebuilt instances keep the path: no new report
        (CrymbleUI::LayerRenderer::Counters.frame_unpaintable_skips - reported).should eq(0)
      end
    end

    it "paints the Button beside such a widget, and a click reaches it" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = FxlImageApp.new
      CrymbleUI::Widget.app = app
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1) do
        app.build_tree
        renderer.settle_rendering(app)
      end
      btn = app.find("btn").not_nil!
      bb = btn.absolute_bounds
      {bb.x, bb.y, bb.width, bb.height}.all?(&.finite?).should be_true, "the Button is laid out at #{bb}"
      (bb.bottom <= 300).should be_true, "the Button is on screen: #{bb}"
      background = renderer.backend.get_pixel(395, 295)
      renderer.backend.get_pixel((bb.x + 3).to_i, (bb.y + 3).to_i).should_not eq(background)
      click_on(app, btn)
      renderer.settle_rendering(app)
      app.clicks.should eq(1)
    end

    it "reports a VStack given Float64::MAX as a bound, naming the bound and the remedy, and paints its sibling" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = TestApp.new
      window = CrymbleUI::Window.new("T", 400, 300)
      parent = FxlMaxParent.new(id: "maxp")
      vs = CrymbleUI::VStack.new(id: "vs_max")
      vs.add_child(CrymbleUI::Button.new("Inner", id: "inner"))
      sibling = CrymbleUI::Button.new("Sibling", id: "sib")
      parent.add_child(vs)
      parent.add_child(sibling)
      window.add_child(parent)
      app.root_widget = window
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /maxp\/vs_max\b.*max_width.*\{x, 0\.0\}\.max/) do
        renderer.settle_rendering(app)
      end
      sb = sibling.absolute_bounds
      background = renderer.backend.get_pixel(395, 295)
      renderer.backend.get_pixel((sb.x + 3).to_i, (sb.y + 3).to_i).should_not eq(background)
    end
  end

  describe "(e) layout churn" do
    # Grid-laid-out widgets under a parent that places them by float sums, with DSL rebuilds (new instances): a
    # relayout of that parent or a rebuild moves nothing, clears no more than it does today, and idle stays idle.
    it "moves nothing under a float-placing parent, on relayout and rebuild" do
      renderer = CrymbleUI::Testing::TestRenderer.new(700, 400)
      app = FxlChurnApp.new
      app.build_tree
      renderer.settle_rendering(app)
      renderer.reset_counters
      renderer.render_frame_if_needed(app).should be_false

      3.times do |i|
        renderer.reset_counters
        app.request_rebuild
        renderer.settle_rendering(app)
        CrymbleUI::Widget::Counters.position_changes.should eq(0), "rebuild #{i + 1}"
        renderer.backend_clear_count.should be <= 6
      end
      3.times do |i|
        renderer.reset_counters
        app.find("row").not_nil!.mark_needs_layout
        renderer.settle_rendering(app)
        CrymbleUI::Widget::Counters.position_changes.should eq(0), "relayout #{i + 1}"
        renderer.backend_clear_count.should be <= 3
      end
      renderer.reset_counters
      app.label += 1 # a sibling of the row changes: a real rebuild cause
      app.request_rebuild
      renderer.settle_rendering(app)
      CrymbleUI::Widget::Counters.position_changes.should eq(0)
      renderer.backend_clear_count.should be <= 6
      renderer.reset_counters
      renderer.render_frame_if_needed(app).should be_false
    end

    # A fixed-content widget whose width sits just below an off-grid loose max (10.3 under 10.3 + 1e-6, so on the
    # grid it rounds up past the max) keeps its layout when the max shrinks by float noise within the same grid
    # point: neither it nor its child is laid out again. (A GROWING max is a different case: the refill check
    # re-lays out a widget that filled its old max, and rightly so.)
    it "keeps a fixed-content layout when its max shrinks by float noise" do
      renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
      app = TestApp.new
      window = CrymbleUI::Window.new("E", 300, 200)
      parent = FxlMaxWidthParent.new(id: "par")
      content = FxlFixedContent.new(10.3, id: "fixed")
      content.add_child(FxlFixedContent.new(4.0, id: "fixed_child"))
      parent.add_child(content)
      window.add_child(parent)
      app.root_widget = window
      renderer.settle_rendering(app)
      # control: the parent relaid out with the max unchanged
      renderer.reset_counters
      parent.mark_needs_layout
      renderer.settle_rendering(app)
      control = CrymbleUI::Widget::Counters.full_layouts
      [10.3 + 5e-7, 10.3 + 2e-7, 10.3 + 1e-7].each do |m|
        parent.max = m
        FxlFixedContent.full_layouts = 0
        renderer.reset_counters
        parent.mark_needs_layout
        renderer.settle_rendering(app)
        FxlFixedContent.full_layouts.should eq(0), "max #{m}"
        CrymbleUI::Widget::Counters.full_layouts.should be <= control
      end
    end
  end

  it "(f) re-lays out an open combo popup at 110 % on rebuild with no more clears than today" do
    set_zoom(1.1)
    begin
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = FxlPaddedComboApp.new
      app.build_tree
      renderer.settle_rendering(app)
      combo = app.find("combo").as(CrymbleUI::ComboBox)
      click_at(app, combo.absolute_bounds.center)
      renderer.settle_rendering(app)
      combo.current_popup.should_not be_nil
      2.times do
        renderer.reset_counters
        app.request_rebuild
        renderer.settle_rendering(app)
        app.find("combo").as(CrymbleUI::ComboBox).current_popup.should_not be_nil
        renderer.backend_clear_count.should be <= 4
      end
      renderer.reset_counters
      renderer.render_frame_if_needed(app).should be_false
    ensure
      CrymbleUI::FontSizing.reset_zoom
    end
  end

  # A panel whose height was set off the grid through its public setter: the drag stays O(1) - a whole-pixel step
  # re-renders nothing and clears at most once - with a relayout of the panel between steps. And its geometry
  # does not flip: a drag step writes the panel's bounds from its own x/y/width/height, a layout writes them from
  # the layout, and the two must agree on the height, or every step and every relayout trade one value for the
  # other (a geometry tripwire: at 300.3 the two values paint the same pixels).
  it "(f2) drags a panel set to height 300.3 without re-rendering, across relayouts" do
    renderer = CrymbleUI::Testing::TestRenderer.new(900, 700)
    app = TestApp.new
    window = CrymbleUI::Window.new("P", 900, 700)
    panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 50.0, 320.0, 250.0, id: "p")
    vs = CrymbleUI::VStack.new(spacing: 3.0, padding: 2.0)
    4.times { |i| vs.add_child(CrymbleUI::Button.new("b#{i}") { }) }
    panel.add_child(vs)
    window.add_child(panel)
    app.root_widget = window
    CrymbleUI::Widget.app = app
    renderer.settle_rendering(app)
    panel.height = 300.3
    panel.mark_needs_layout # the setter alone re-lays nothing out: the next drag step would apply it
    renderer.settle_rendering(app)
    settled = panel.bounds.height
    settled.should be_close(300.3, 1.0 / GRID) # instrument: the panel took the height
    x = panel.bounds.x + 60.0
    y = panel.bounds.y + panel.title_bar_height / 2.0
    renderer.mouse_down(x, y)
    renderer.render_frame(app)
    10.times do |i|
      x += 7.0
      y += 3.0
      renderer.reset_counters
      renderer.mouse_move(x, y)
      renderer.render_frame(app)
      renderer.primitive_count.should eq(0), "step #{i + 1}"
      renderer.backend_clear_count.should be <= 1
      panel.bounds.height.should eq(settled), "step #{i + 1}"
      renderer.reset_counters
      panel.mark_needs_layout
      renderer.settle_rendering(app)
      renderer.primitive_count.should eq(0), "relayout after step #{i + 1}"
      panel.bounds.height.should eq(settled), "relayout after step #{i + 1}"
    end
    renderer.mouse_up(x, y)
    renderer.settle_rendering(app)
    panel.bounds.x.should eq(170.0) # instrument: the drag moved it, 10 x 7 px
  end

  # A Text with a background paints a band at an edge that cuts its label. A Text exactly as wide as its label
  # cuts nothing - also where the grid rounds that width down (8.4 px per glyph: 25.2 is 6451.2/256).
  it "(g) paints no clip band on a Text whose width rounds down onto the grid" do
    bg = CrymbleUI::Color.new(10_u8, 20_u8, 30_u8)
    band = bg.contrasting_neutral(CrymbleUI::PrimitiveBuilder::CLIPPED_MARKER_MIN_RATIO)
    renderer = CrymbleUI::Testing::TestRenderer.new(300, 120)
    app = TestApp.new
    window = CrymbleUI::Window.new("T", 300, 120)
    vs = CrymbleUI::VStack.new(spacing: 4.0)
    fits = CrymbleUI::Text.new("aaa", id: "fits", background_color: bg)
    cut = CrymbleUI::Text.new("aaaaaaaa", id: "cut", background_color: bg)
    vs.add_child(fits)
    vs.add_child(FxlTightBox.new(40.0, 14.0).tap(&.add_child(cut)))
    window.add_child(vs)
    app.root_widget = window
    renderer.settle_rendering(app)
    off_grid?(fits.measure(CrymbleUI::BoxConstraints.new).width).should be_true # instrument: the case at hand
    # control: the cut Text's band, in the column 2 px in from its right edge
    cb = cut.absolute_bounds
    renderer.backend.get_pixel((cb.x + cb.width - 2).to_i, (cb.y + cb.height / 2).to_i).should eq(band)
    fb = fits.absolute_bounds
    [1.5, 2.5].each do |inset|
      renderer.backend.get_pixel((fb.x + fb.width - inset).to_i, (fb.y + fb.height / 2).to_i).should eq(bg)
    end
  end

  # THE GRID LAW. Every bounds a layout leaves lies on the 1/256 grid: recorded at the end of each Widget#layout
  # (Widget.layout_end_bounds), and walked again at frame end, which also sees the writers outside layout
  # (panel drag and resize, constrain, a LayerBox's placement). Real trees, settled, rebuilt and settled again,
  # at 100 % and 125 %. Not covered by the law, so absent at frame end: a drag ghost and the drop highlight.
  {
    "the showcase"                => ->{ ShowcaseDemo.new.as(CrymbleUI::App) },
    "a WindowPanel and a LayerBox" => ->{ FxlPanelApp.new.as(CrymbleUI::App) },
    "a sticky VirtualMatrix"      => ->{ FxlMatrixApp.new.as(CrymbleUI::App) },
  }.each do |name, make|
    it "(h) lays #{name} out on the grid at 100 % and 125 %" do
      off = [] of String
      [1.0, 1.25].each do |zoom|
        set_zoom(zoom)
        record = {} of UInt64 => {String, CrymbleUI::Rect}
        begin
          CrymbleUI::Widget.layout_end_bounds = record
          renderer = CrymbleUI::Testing::TestRenderer.new(950, 780)
          app = make.call
          CrymbleUI::Widget.app = app
          app.build_tree
          renderer.settle_rendering(app)
          app.request_rebuild
          renderer.settle_rendering(app)
          CrymbleUI::Widget.layout_end_bounds = nil
          record.size.should be > 10 # instrument: the layouts were recorded
          app.drag_manager.ghost_layer.should be_nil
          app.drag_manager.highlight_layer.should be_nil
          record.each_value { |(cls, b)| off << "#{zoom}: layout end #{cls.split("::").last} #{b}" if off_grid_rect?(b) }
          all_widgets(app.root.not_nil!).each do |w|
            off << "#{zoom}: frame end #{w.class.name.split("::").last}##{w.path_id} #{w.bounds}" if off_grid_rect?(w.bounds)
          end
        ensure
          CrymbleUI::Widget.layout_end_bounds = nil
          CrymbleUI::FontSizing.reset_zoom
        end
      end
      off.should eq([] of String), "#{off.size} off-grid bounds, e.g. #{off.first(6).join("; ")}"
    end
  end

  # UNBOUNDED IS INFINITY. A layout bound that means "unbounded" is Float64::INFINITY; a derived child constraint
  # clamps its floor only (`{x, 0.0}.max`). Float64::MAX is a finite number: it passes every `finite?` guard below
  # it, and the layout grid cannot hold it. This lint reads every file in src (comments and strings stripped) and
  # flags each Float64::MAX in code - a clamp ceiling, a Size / BoxConstraints argument, or any other use - unless
  # the line is one of the reviewed SENTINELS below (the start of a min/max search, never a bound).
  describe "(i) Float64::MAX lint" do
    sentinels = {
      {"src/widgets/virtual_matrix/sticky_math.cr", "min_screen = Float64::MAX"},
      {"src/widgets/virtual_matrix/sticky_math.cr", "max_screen = -Float64::MAX"},
      {"src/widgets/virtual_matrix/sticky_math.cr", "if min_screen < Float64::MAX"},
    }
    strip = ->(line : String) do
      s = line.gsub(/"(?:[^"\\]|\\.)*"/, "\"\"")
      (i = s.index('#')) ? s[0...i] : s
    end

    it "finds Float64::MAX in src only at the reviewed sentinels" do
      hits = [] of String
      seen = Hash({String, String}, Int32).new(0)
      src_glob("src/**/*.cr").each do |path|
        File.read_lines(path).each_with_index do |raw, i|
          code = strip.call(raw)
          next unless code.includes?("Float64::MAX")
          if s = sentinels.find { |(file, text)| file == path && code.strip == text }
            seen[s] += 1
            next
          end
          kind = if code.matches?(/clamp\([^)]*,\s*Float64::MAX\s*\)/)
                   "a clamp ceiling"
                 elsif code.matches?(/(Size\.new|BoxConstraints\.(new|loose|tight))\([^#]*Float64::MAX/)
                   "a Size/BoxConstraints argument"
                 else
                   "a use"
                 end
          hits << "#{path}:#{i + 1}: #{kind}: #{raw.strip}"
        end
      end
      sentinels.each { |s| seen[s].should eq(1), "sentinel #{s} no longer found exactly once" }
      unless hits.empty?
        fail "#{hits.size} Float64::MAX in src outside the reviewed sentinels - unbounded is Float64::INFINITY; " \
             "derive a child constraint with {x, 0.0}.max, a resize floor with {x, min}.max:\n  #{hits.join("\n  ")}"
      end
    end
  end

  # Containment under a parent outside the grid's layout code, which places its children by float sums and tight
  # float widths: a grid-laid-out parent's own children stay inside it, exactly (tolerance 0). The parent's own
  # children may escape IT by one grid unit (the stated residual), so only grid-laid-out parents are judged.
  it "(j) keeps the children of grid-laid-out parents inside them under a float-placing parent (seeded sweep)" do
    u = 1.0 / GRID
    make = ->(kind : Int32) do
      case kind
      when 0
        CrymbleUI::HStack.new.tap(&.add_child(expanded_block(1.0, 10.0))).as(CrymbleUI::Widget)
      when 1
        sv = CrymbleUI::ScrollView.new
        sv.set_content(CrymbleUI::VStack.new.tap(&.add_child(FxlBlock.new(5.0, 300.0))))
        sv.as(CrymbleUI::Widget)
      when 2
        CrymbleUI::VStack.new.tap(&.add_child(expanded_block(10.0, 1.0))).as(CrymbleUI::Widget)
      else
        expanded_block(1.0, 1.0).as(CrymbleUI::Widget)
      end
    end
    grid_parent = ->(w : CrymbleUI::Widget) do
      w.is_a?(CrymbleUI::VStack) || w.is_a?(CrymbleUI::HStack) || w.is_a?(CrymbleUI::FlowLayout) ||
        w.is_a?(CrymbleUI::ComboBoxPopup) || w.is_a?(CrymbleUI::Expanded)
    end
    escapes = [] of String
    rows = [] of FxlFloatRow
    # a child at 0.6 units with a width of 10.6 units, offset by whole pixels so the widgets are real
    4.times do |kind|
      row = FxlFloatRow.new([5.0 + 0.6 * u], [40.0 + 10.6 * u], 30.0 + 0.6 * u)
      row.add_child(make.call(kind))
      row.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(1000.0, 1000.0)), CrymbleUI::Vec2.new(0.6 * u, 0.0))
      rows << row
    end
    rng = Random.new(2311)
    2000.times do
      n = rng.rand(2..6)
      x = rng.rand * 3.0
      xs = [] of Float64
      ws = [] of Float64
      n.times do
        w = rng.rand(20..90) + (rng.rand < 0.5 ? rng.rand : (2 * rng.rand(0..255) + 1) / 512.0)
        xs << x
        ws << w
        x += w + (rng.rand < 0.5 ? 0.0 : rng.rand * 2.0)
      end
      row = FxlFloatRow.new(xs, ws, 40.0 + rng.rand)
      n.times { row.add_child(make.call(rng.rand(4))) }
      row.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(2000.0, 1000.0)), CrymbleUI::Vec2.new(rng.rand * 5.0, rng.rand * 5.0))
      rows << row
    end
    rows.each do |row|
      all_widgets(row).each do |w|
        next unless grid_parent.call(w)
        b = w.bounds
        w.children.each do |k|
          kb = k.bounds
          next unless {kb.x, kb.y, kb.right, kb.bottom}.all?(&.finite?) && kb.width > 0 && kb.height > 0
          e = {kb.right - b.width, kb.bottom - b.height, -kb.x, -kb.y}.max
          escapes << "#{w.class.name.split("::").last} #{b.size} > #{kb} by #{e * GRID}/256" if e > 0.0
        end
      end
    end
    escapes.should eq([] of String), "#{escapes.size} escapes, e.g. #{escapes.first(5).join("; ")}"
  end

  # Content equal to its viewport plus or minus float noise: no scrollbar where the content fits in float, and one
  # wherever the ROUNDED content exceeds the rounded viewport - which includes a half-grid straddle, where a
  # nanometre of overflow crosses a rounding point and scrolls (stated: the rule is the grid's, not a tolerance).
  # Between the two (content past the viewport by less than the grid resolves) the rule is not asserted here.
  it "(k) paints a scrollbar for real overflow only, at viewports on, off and halfway between grid points" do
    wrong = [] of String
    straddle = (2 * 25600 + 1) / 512.0 # 100 + 1/512: a rounding point
    viewports = [100.0, 100.0 + 1 / 512.0, 100.3, straddle.prev_float]
    viewports.each do |v|
      contents = [-1e-9, 0.0, 1e-9, 1e-6, 1 / 1024.0, 1 / 512.0, 1 / 256.0, 0.01].map { |d| v + d }
      contents += [v.prev_float, v.next_float, straddle]
      contents.each do |c|
        renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
        app = TestApp.new
        window = CrymbleUI::Window.new("T", 300, 200)
        box = FxlTightBox.new(200.0, v)
        sv = CrymbleUI::ScrollView.new
        sv.set_content(CrymbleUI::VStack.new.tap(&.add_child(FxlBlock.new(50.0, c))))
        box.add_child(sv)
        window.add_child(box)
        app.root_widget = window
        renderer.settle_rendering(app)
        painted = scrollbar_painted?(renderer, sv)
        wrong << "content #{c} in viewport #{v}: painted" if painted && c <= v
        wrong << "content #{c} in viewport #{v}: not painted" if !painted && grid_q(c) > grid_q(v)
      end
    end
    wrong.should eq([] of String)
  end
end
