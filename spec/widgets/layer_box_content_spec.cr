require "../spec_helper"
require "../../src/testing/test_renderer"

# A LAYERBOX WITHOUT A SIZE FILLS A BOUNDED AXIS AND WRAPS ITS CONTENT ON AN UNBOUNDED ONE - never INFINITY.
# It stacks its children vertically, so its content is the sum of their heights and the widest of them; an empty
# box has none (Wolfgang, 2026-10-25). It still sits at its own x, y, not at a stack's cursor.
private class LbcApp < CrymbleUI::App
  def initialize(@box : CrymbleUI::LayerBox)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("L", 600, 400)
    stack = CrymbleUI::VStack.new
    stack.add_child(@box)
    window.add_child(stack)
    window
  end
end

private def lbc_laid_out(box) : Nil
  CrymbleUI::Testing::TestRenderer.new(600, 400).render_frame(LbcApp.new(box).tap(&.build_tree))
end

describe "LayerBox without a size" do
  it "takes its content's height in a column (the sum) and still fills the column's width" do
    a = CrymbleUI::Text.new("first")
    b = CrymbleUI::Text.new("second, longer")
    box = CrymbleUI::LayerBox.new(0.0, 0.0, nil, nil).tap { |l| l.add_child(a); l.add_child(b) }
    lbc_laid_out(box)
    box.bounds.height.should eq(a.bounds.height + b.bounds.height)
    box.bounds.width.should eq(584.0) # the column's width: bounded, so it fills
  end

  it "is 0 tall in a column when it holds nothing" do
    box = CrymbleUI::LayerBox.new(0.0, 0.0, nil, nil)
    lbc_laid_out(box)
    box.bounds.height.should eq(0.0)
  end
end
