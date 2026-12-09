# Wheel a VirtualMatrix by a distance in PIXELS, as a user does, then settle.
#
# The pixels per wheel unit are the grid's own: VirtualMatrix#scroll_speed is SCROLL_SPEED_BASE (30) times
# the font zoom. Only the conversion uses it; the caller's oracle stays the pixel distance it asked for.
# Positive dx scrolls right, positive dy down. `at` must be over the grid. The body is only type-checked
# when called, so specs without VirtualMatrix are unaffected by its reference.
def wheel_by_px(app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer, at : CrymbleUI::Vec2,
                dx : Float64 = 0.0, dy : Float64 = 0.0) : Nil
  per_unit = CrymbleUI::VirtualMatrix::SCROLL_SPEED_BASE * CrymbleUI::FontSizing.zoom_factor
  app.handle_mouse_wheel(CrymbleUI::Vec2.new(-dx / per_unit, -dy / per_unit), at)
  renderer.settle_rendering(app)
end
