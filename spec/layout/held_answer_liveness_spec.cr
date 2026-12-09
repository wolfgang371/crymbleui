require "../spec_helper"
require "../../src/testing/test_renderer"

# A widget out of its tree keeps its held answers - as it keeps its registrations: an answer it asked of a widget that
# stayed, which moves while it is out, re-lays it out when it rejoins

# Sized by another widget's answer (not its child's): a menu reading its items, a panel its content's floor
private class HlReader < CrymbleUI::Widget
  def initialize(@source : CrymbleUI::Widget)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    width = @source.measure(CrymbleUI::BoxConstraints.new).width
    constraints.constrain(CrymbleUI::Size.new(width + 10.0, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end
end

describe "an asker out of its tree" do
  it "is re-laid out at its rejoin when the answer it holds moved while it was out" do
    source = CrymbleUI::Text.new("short")
    reader = HlReader.new(source)
    holder = CrymbleUI::VStack.new
    holder.add_child(reader)
    column = CrymbleUI::VStack.new
    column.add_child(holder)
    column.add_child(source)
    window = CrymbleUI::Window.new("hl", 800, 600)
    window.add_child(column)
    renderer = CrymbleUI::Testing::TestRenderer.new(800, 600)
    app = TestApp.new
    app.root_widget = window
    renderer.settle_rendering(app)
    reader.bounds.width.should eq(source.bounds.width + 10.0) # instrument: sized by the source

    holder.remove_child(reader)
    renderer.settle_rendering(app)
    source.text = "a much longer text than before"
    renderer.settle_rendering(app)
    holder.add_child(reader)
    renderer.settle_rendering(app)

    reader.bounds.width.should eq(source.bounds.width + 10.0)
    # its new parent's plan asked it again: answered by what it computes now, not by an answer whose backing went
    # while it was out (the questions that answer asked were let go with it, never told of the move)
    holder.bounds.width.should be >= reader.bounds.width
  end
end
