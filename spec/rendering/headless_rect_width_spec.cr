require "../spec_helper"

# A DrawRect IS FOUR FILLED EDGES (RenderBackend#draw_rect): CrSFMLBackend and the web backend paint four filled rects
# inside its bounds, `width` thick, each rasterized as any fill is (a pixel is covered when its centre is). The headless
# backend must paint the same pixels - the instrument matches production -, so an outline drawn at a fractional zoom
# or 2 px wide shows in a pixel spec where SFML puts it, not one floored pixel line.
private def rect_pixels(&paint : CrymbleUI::Testing::TestRenderBackend ->) : Array(CrymbleUI::Color)
  backend = CrymbleUI::Testing::TestRenderBackend.new(40, 40, CrymbleUI::Color.new(255, 255, 255, 255))
  paint.call(backend)
  backend.get_pixels(0, 0, 40, 40)
ensure
  backend.try(&.dispose)
end

private def edges(bounds : CrymbleUI::Rect, width : Float64) : Array(CrymbleUI::Rect)
  [CrymbleUI::Rect.new(bounds.x, bounds.y, bounds.width, width),
   CrymbleUI::Rect.new(bounds.x, bounds.y + bounds.height - width, bounds.width, width),
   CrymbleUI::Rect.new(bounds.x, bounds.y, width, bounds.height),
   CrymbleUI::Rect.new(bounds.x + bounds.width - width, bounds.y, width, bounds.height)]
end

describe "TestRenderBackend#draw_rect" do
  {% for c in [{3.0, 4.0, 20.0, 12.0, 1.0}, {3.0, 4.0, 20.0, 12.0, 2.0}, {2.6, 5.4, 17.3, 11.8, 1.0}, {2.6, 5.4, 17.3, 11.8, 2.5}] %}
    it "paints the four fill_rects of its edges ({{c[0]}}, {{c[1]}}, {{c[2]}} x {{c[3]}}, width {{c[4]}})" do
      bounds = CrymbleUI::Rect.new({{c[0]}}, {{c[1]}}, {{c[2]}}, {{c[3]}})
      colour = CrymbleUI::Color.new(200, 30, 40, 255)
      drawn = rect_pixels { |b| b.draw_rect(bounds, colour, {{c[4]}}) }
      filled = rect_pixels { |b| edges(bounds, {{c[4]}}).each { |e| b.fill_rect(e, colour) } }
      drawn.should eq(filled)
    end
  {% end %}

  it "blends a translucent outline's corners twice, as four overlapping fills do" do
    bounds = CrymbleUI::Rect.new(4.0, 4.0, 10.0, 10.0)
    colour = CrymbleUI::Color.new(0, 0, 0, 128)
    drawn = rect_pixels { |b| b.draw_rect(bounds, colour, 2.0) }
    filled = rect_pixels { |b| edges(bounds, 2.0).each { |e| b.fill_rect(e, colour) } }
    drawn.should eq(filled)
  end
end
