require "../../spec_helper"
require "../../support/matrix_damage_support"

# WHAT A CELL'S INK RULE ASKS IS DERIVED FROM WHAT THE CELL DREW (VirtualMatrix#update_ink_regions asks each cell whose
# region changed whether its ink moves under the new one). Nothing is declared: a widget that drew and placed no held
# ink has nothing a region can move, and is not marked; one that placed held ink - drawn through any cache policy, a
# Dynamic node or a Never draw - is marked when its ink moves.
#
# The scene: the compound fixture (row-spanning headers in the pinned columns 0 and 1, whose regions change on every
# vertical step), every cell of columns 0..2 a fixture cell, the rest SolidColorCells (a fill, no held ink); small
# vertical wheel steps. Observed: the flushes in which the rule marked a cell (VirtualMatrix.ink_changes).
#
# RED on main: a widget that places no held ink and declares nothing is marked on every step (nil, "can't tell").
# The held-ink examples are GUARDS (green on main).

private NOINK_FILL = CrymbleUI::Color.new(90, 140, 60, 255)
private INK_FILL   = CrymbleUI::Color.new(235, 235, 225, 255)
private INK_TEXT   = CrymbleUI::Color.new(20, 20, 20, 255)

# Fills its box and nothing else, drawn without PrimitiveBuilder
private class InkdPlainFill < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), NOINK_FILL).as(CrymbleUI::DrawPrimitive)]
  end
end

# Fills its box through PrimitiveBuilder, placing no held ink
private class InkdBuilderFill < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), NOINK_FILL) }
  end
end

# A label held in its region (PrimitiveBuilder#vcentered_text_y), drawn through `policy`
private class InkdLabel < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@text : String, @policy : CrymbleUI::CachePolicy)
    super()
  end

  def cache_policy : CrymbleUI::CachePolicy
    @policy
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(constraints.max_width.finite? ? constraints.max_width : 100.0,
      constraints.max_height.finite? ? constraints.max_height : 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), INK_FILL)
      draw_text(@text, CrymbleUI::Vec2.new(4.0, vcentered_text_y(bounds.height)), INK_TEXT)
    end
  end
end

# The compound fixture with `make` painting every cell of columns 0..2
private def inkd_fixture(make : Proc(Int32, Int32, CrymbleUI::Widget)) : Vmd::Fixture
  Vmd.build(Vmd.compound, cell: ->(r : Int32, c : Int32) { c <= 2 ? make.call(r, c).as(CrymbleUI::Widget?) : nil })
end

# `steps` small vertical wheel steps; how many of their flushes the ink rule marked a cell in (any cell's ink moved)
private def inkd_ink_flushes(fx : Vmd::Fixture, steps : Int32) : Int64
  ink0 = CrymbleUI::VirtualMatrix.ink_changes
  steps.times { fx.wheel(0.0, -0.1); fx.frame }
  CrymbleUI::VirtualMatrix.ink_changes - ink0
end

describe "a cell's ink rule answer is derived from what it drew" do
  # RED on main: no declaration, so the rule cannot tell and marks the cell on every step
  {% for klass in [InkdPlainFill, InkdBuilderFill] %}
    it "does not mark a widget that draws no held ink ({{ klass.id }}) on a scroll step" do
      fx = inkd_fixture(->(r : Int32, c : Int32) { {{ klass }}.new.as(CrymbleUI::Widget) })
      y0 = fx.matrix.scroll_offset.y
      flushes = inkd_ink_flushes(fx, 6)
      fx.matrix.scroll_offset.y.should be > y0 # instrument: it scrolled
      flushes.should eq(0), "the ink rule marked cells in #{flushes} of 6 scroll steps' flushes, none of them placing held ink"
      Vmd.fresh_diff(fx)[0].should eq 0
    end
  {% end %}

  # GUARD (green on main): held ink drawn without a primitives node is still asked, and marked when it moves
  it "marks a Never widget placing held ink on a scroll step" do
    fx = inkd_fixture(->(r : Int32, c : Int32) { InkdLabel.new("#{r}:#{c}", CrymbleUI::CachePolicy::Never).as(CrymbleUI::Widget) })
    fx.matrix.active_cells.values.select(InkdLabel).none?(&.primitives_node).should be_true # instrument: no node
    flushes = inkd_ink_flushes(fx, 6)
    flushes.should eq(6), "the ink rule marked cells in #{flushes} of 6 scroll steps' flushes, held ink in the pinned compounds"
    d, where = Vmd.fresh_diff(fx)
    d.should eq(0), where
  end
end
