require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/driver"

# A LAYER OWNER CARRIES ITS LAYER ACROSS A REBUILD. A widget's own layers go to its reconcile successor by their type
# (the own-layer rule; every class is checked by rebuild_keeps_layers_spec), so the rebuilt widget takes the old
# widget's layer (its surface, not a new one) instead of building another. Before the rule an @[Reconcile] carried
# it, and a widget that redeclared the ivar lost the annotation silently - ScrollView did, and every rebuild cleared
# and allocated a new content layer for each one. (The carried layer shows nothing of the old content: each rebuilt widget
# restores its background over what it covered - measured even with the layer's clear disabled.)

private class LoSwatch < CrymbleUI::Widget
  def initialize(@color : CrymbleUI::Color)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(200.0, 40.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(200.0, 40.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), @color).as(CrymbleUI::DrawPrimitive)]
  end
end

private class LoApp < CrymbleUI::App
  property rows : Array(CrymbleUI::Color)?

  def initialize(@rows)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", 600, 400)
    column = CrymbleUI::VStack.new(id: "lo_col")
    view = CrymbleUI::ScrollView.new(max_height: 300.0, id: "lo_view")
    if rows = @rows
      stack = CrymbleUI::VStack.new
      rows.each { |color| stack.add_child(LoSwatch.new(color)) }
      view.set_content(stack)
    end
    column.add_child(view)
    window.add_child(column)
    window
  end
end

private LO_RED   = CrymbleUI::Color.new(200_u8, 30_u8, 30_u8)
private LO_GREEN = CrymbleUI::Color.new(30_u8, 200_u8, 30_u8)

private def lo_rebuild(driver, rows) : Nil
  driver.app.as(LoApp).rows = rows
  driver.app.request_rebuild
  driver.settle
end

private def lo_view(driver) : CrymbleUI::ScrollView
  driver.find("lo_view").as(CrymbleUI::ScrollView)
end

describe "a layer owner carries its layer across a rebuild" do
  it "keeps a ScrollView's content layer, as LayerBox keeps its own" do
    driver = CrymbleUI::Testing::Driver.new(LoApp.new([LO_RED, LO_GREEN]), 600, 400)
    layer = lo_view(driver).layer.not_nil!
    lo_rebuild(driver, [LO_RED, LO_GREEN])
    lo_view(driver).layer.should be(layer)
  end
end
