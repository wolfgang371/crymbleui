# Pixel probes over a TestRenderer's window.

# How many pixels of exactly `color` the window shows inside the widget's absolute (laid-out) rect. Use it
# only where nothing scrolls the widget: then its laid-out rect is where it is painted.
def pixels_of_color_in(renderer : CrymbleUI::Testing::TestRenderer, widget : CrymbleUI::Widget,
                       color : CrymbleUI::Color) : Int32
  b = widget.absolute_bounds
  n = 0
  (b.x.to_i...(b.x + b.width).to_i).each do |x|
    (b.y.to_i...(b.y + b.height).to_i).each do |y|
      n += 1 if renderer.backend.get_pixel(x, y) == color
    end
  end
  n
end
