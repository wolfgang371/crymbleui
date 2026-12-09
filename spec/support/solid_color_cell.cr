require "../../src/dsl/primitive_builder"

# A cell that fills its whole box with one colour, so a pixel scan can see where it is painted.
class SolidColorCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(@color : CrymbleUI::Color)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    w = constraints.max_width.finite? ? constraints.max_width : 100.0
    h = constraints.max_height.finite? ? constraints.max_height : 20.0
    CrymbleUI::Size.new(w, h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @color)
    end
  end
end
