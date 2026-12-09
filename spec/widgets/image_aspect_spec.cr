require "../spec_helper"
require "../../src/widgets/image"
require "../../src/testing/test_renderer"

# AN IMAGE GIVEN BOTH DIMENSIONS DECLARES AN ASPECT RATIO, AND A SMALLER BOX MUST NOT BREAK IT.
#
# Wolfgang, 2026-09-17, narrowing the About dialog: the H3O logo "gets distorted (rather than either
# cropped or panel staying at minimum width)". measure() clamped each axis on its own —
# `w = explicit_width || max_width`, `h = explicit_height || max_height`, then constrain — so a box
# narrower than the request kept the requested HEIGHT and the picture was stretched to fill it.
#
# It needs no knowledge of the file to get this right: a caller passing width AND height has stated
# the ratio it wants, whatever the pixels behind it are. The About box asks for 655x655 of an 800x800
# logo, so the distortion was visible at EVERY window size, not only narrow ones — measured 15% even
# at a comfortably wide panel, because the available HEIGHT was the binding constraint there.
describe "Image, asked for both dimensions" do
  it "keeps its declared aspect ratio when the box is smaller than requested" do
    img = CrymbleUI::Image.new(CrymbleUI::ImageSource.new("logo", nil), width: 655.0, height: 655.0)

    { {900.0, 570.0}, {645.0, 285.0}, {370.0, 285.0}, {370.0, 570.0} }.each do |(mw, mh)|
      size = img.measure(CrymbleUI::BoxConstraints.new(0.0, mw, 0.0, mh))
      (size.width / size.height).should be_close(1.0, 0.01),
        "a square image in a #{mw.round.to_i}x#{mh.round.to_i} box came out #{size.width.round(1)}x#{size.height.round(1)}"
      # ...and it must FIT, not merely keep its shape.
      size.width.should be <= mw + 0.01
      size.height.should be <= mh + 0.01
    end
  end

  it "does not enlarge past what was asked for when the box is bigger" do
    img = CrymbleUI::Image.new(CrymbleUI::ImageSource.new("logo", nil), width: 100.0, height: 50.0)
    size = img.measure(CrymbleUI::BoxConstraints.new(0.0, 4000.0, 0.0, 4000.0))
    size.width.should eq(100.0)
    size.height.should eq(50.0)
  end

  it "fills the free axis of a one-sided request when that axis is bounded" do
    # width only, in a BOUNDED box: the height takes what is available, which is what fills a row. (On an unbounded
    # axis it is square instead - below.)
    img = CrymbleUI::Image.new(CrymbleUI::ImageSource.new("logo", nil), width: 100.0)
    size = img.measure(CrymbleUI::BoxConstraints.new(0.0, 900.0, 0.0, 300.0))
    size.width.should eq(100.0)
    size.height.should eq(300.0)
  end

  it "does not volunteer to be narrower than the size it asked for" do
    # WindowPanel decides how far it may be dragged from its content's min_intrinsic_width. Widget's
    # default answers by measuring with an unbounded width, which — once measure scales both axes
    # together — is limited by the available HEIGHT. That collapsed the panel's floor and let the
    # content reflow on every drag, which is what surfaced the ghosting: a viewport_cache layer has
    # repair for scroll and none for reflow.
    img = CrymbleUI::Image.new(CrymbleUI::ImageSource.new("logo", nil), width: 655.0, height: 655.0)
    [574.0, 400.0, 284.0].each do |content_h|
      img.min_intrinsic_width(content_h).should eq(655.0),
        "a short container (#{content_h.round.to_i}px) made the image offer to be narrower than it asked for"
    end
  end
end

# AN IMAGE IN A STACK'S FREE DIRECTION IS SQUARE, NEVER INFINITE. A stack leaves its main axis unbounded, and a
# one-sided Image used to answer that axis's INFINITY: its siblings were laid out from a broken cursor (the caption
# landed on the image). ImageSource knows no natural size, so the free axis takes the other axis's resolved size
# (Wolfgang, 2026-10-25: square); give both dimensions to set a ratio.
# A column of a fixed width: it hands its one child that width and the height it has.
private class IaColumn < CrymbleUI::Widget
  def initialize(@width : Float64)
    super()
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@width, constraints.max_height)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
    children.each { |child| child.layout(CrymbleUI::BoxConstraints.new(0.0, @width, 0.0, constraints.max_height), CrymbleUI::Vec2.zero) }
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private class IaApp < CrymbleUI::App
  def initialize(@image : CrymbleUI::Image, @horizontal : Bool = false, @column_width : Float64? = nil)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("I", 600, 400)
    stack = @horizontal ? CrymbleUI::HStack.new.as(CrymbleUI::Widget) : CrymbleUI::VStack.new.as(CrymbleUI::Widget)
    stack.add_child(@image)
    stack.add_child(CrymbleUI::Text.new("caption", id: "ia_caption"))
    if w = @column_width
      window.add_child(IaColumn.new(w).tap(&.add_child(stack)))
    else
      window.add_child(stack)
    end
    window
  end
end

private def ia_laid_out(app) : Nil
  CrymbleUI::Testing::TestRenderer.new(600, 400).render_frame(app.tap(&.build_tree))
end

describe "Image in a stack's free direction" do
  logo = CrymbleUI::ImageSource.new("logo", nil)

  it "is square in a column when given only a width, and the caption sits below it" do
    image = CrymbleUI::Image.new(logo, width: 200.0)
    app = IaApp.new(image)
    ia_laid_out(app)
    {image.bounds.width, image.bounds.height}.should eq({200.0, 200.0})
    app.find("ia_caption").not_nil!.bounds.y.should eq(200.0)
  end

  it "is square in a row when given only a height, and the caption sits beside it" do
    image = CrymbleUI::Image.new(logo, height: 50.0)
    app = IaApp.new(image, horizontal: true)
    ia_laid_out(app)
    {image.bounds.width, image.bounds.height}.should eq({50.0, 50.0})
    app.find("ia_caption").not_nil!.bounds.x.should eq(50.0)
  end

  it "stays square when the column is narrower than the width asked for" do
    image = CrymbleUI::Image.new(logo, width: 200.0)
    ia_laid_out(IaApp.new(image, column_width: 100.0))
    {image.bounds.width, image.bounds.height}.should eq({100.0, 100.0})
  end

  it "is square of the column's width when given no size" do
    image = CrymbleUI::Image.new(logo)
    ia_laid_out(IaApp.new(image, column_width: 120.0))
    {image.bounds.width, image.bounds.height}.should eq({120.0, 120.0})
  end

  it "declares a finite floor: what layout gives a one-sided image, and 0 for an image with no size" do
    CrymbleUI::Image.new(logo, height: 50.0).min_intrinsic_width(400.0).should eq(50.0)
    CrymbleUI::Image.new(logo, width: 200.0).min_intrinsic_height(100.0).should eq(100.0)
    CrymbleUI::Image.new(logo).min_intrinsic_width(400.0).should eq(0.0)
    CrymbleUI::Image.new(logo).min_intrinsic_height(400.0).should eq(0.0)
  end
end
