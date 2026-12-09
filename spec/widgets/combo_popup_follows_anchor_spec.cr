require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/combo_box"
require "../../src/widgets/multi_combo_box"

# An open combo's list stays where it opened - right below the box (or flipped above it) - while the box moves and
# is laid out again (a rebuild while the list is open): the list moves by exactly what the box moved, never by more.
# The list places itself from its box (Popup#placed_position, Popup#follow_anchor) whatever position the window's
# overlay host gives it: a later layout of every overlay (another one opening) never moves it a second time by what
# the box moved.

# Something above the box whose height a write changes
private class CfSpacer < CrymbleUI::Widget
  reactive_property tall : Float64 = 10.0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(40.0, tall))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private class CfApp < CrymbleUI::App
  getter spacer = CfSpacer.new

  def initialize(@box : CrymbleUI::Widget)
    super()
  end

  def build : CrymbleUI::Widget
    win = CrymbleUI::Window.new("cf", 800, 600)
    column = CrymbleUI::VStack.new(spacing: 0.0)
    column.add_child(spacer)
    column.add_child(@box)
    win.add_child(column)
    win
  end
end

private def cf_boxes
  [
    {"ComboBox", -> { CrymbleUI::ComboBox.new(items: ["Apple", "Banana", "Cherry"], selected: 0, width: 150.0).as(CrymbleUI::Widget) },
     ->(w : CrymbleUI::Widget) { w.as(CrymbleUI::ComboBox).expand; w.as(CrymbleUI::ComboBox).current_popup.not_nil!.as(CrymbleUI::Widget) }},
    {"MultiComboBox", -> { CrymbleUI::MultiComboBox.new(items: ["Apple", "Banana", "Cherry"], selected: Set{0}, width: 150.0) { }.as(CrymbleUI::Widget) },
     ->(w : CrymbleUI::Widget) { w.as(CrymbleUI::MultiComboBox).expand; w.as(CrymbleUI::MultiComboBox).current_popup.not_nil!.as(CrymbleUI::Widget) }},
  ]
end

describe "an open combo's list while its box moves" do
  cf_boxes.each do |(name, make, open)|
    it "#{name}: moves by what the box moved when the box is laid out again, staying right below it" do
      renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
      box = make.call
      app = CfApp.new(box)
      app.build_tree
      renderer.settle_rendering(app)
      popup = open.call(box)
      renderer.settle_rendering(app)
      popup.viewport_bounds.y.should eq box.viewport_bounds.bottom # instrument: it opened below the box

      top = box.viewport_bounds.y - app.spacer.tall
      [30.0, 70.0, 20.0].each do |tall|
        app.spacer.tall = tall
        box.mark_needs_layout # the box is laid out again where it moved to
        renderer.settle_rendering(app)
        # another overlay opens (a tooltip, a context menu): the window's overlay host lays every overlay out again
        other = CrymbleUI::Popup.new(width: 20.0, height: 20.0)
        other.target = CrymbleUI::Vec2.new(500.0, 500.0)
        box.find_window.not_nil!.add_overlay(other)
        renderer.settle_rendering(app)
        box.viewport_bounds.y.should eq top + tall # the box moved
        popup.viewport_bounds.y.should eq box.viewport_bounds.bottom
      end
    end
  end
end
