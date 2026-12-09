require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"
require "../../../src/testing/test_renderer"

# A grow WITHIN the cursor overlay's (over-allocated) backend: the column band reaches the new bottom and the overlay
# holds no stale band. The overlay paints only its current highlight region, so the newly exposed area must not keep
# the old (shorter) band - the column cursor would stop short of the last row. Stated on the overlay's PIXELS against
# a matrix laid out at the grown size from the start, whatever repaints it: the overlay widget's re-layout to the new
# size touches its derived node, and its layer repaints that damage.
private def cog_matrix(height : Float64) : {CrymbleUI::Testing::TestRenderer, TestApp, CrymbleUI::VirtualMatrix}
  renderer = CrymbleUI::Testing::TestRenderer.new(600, 600)
  app = TestApp.new
  matrix = CrymbleUI::VirtualMatrix.new(rows: 40, cols: 4, id: "cur")
  app.root_widget = matrix
  matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, height)), CrymbleUI::Vec2.zero)
  renderer.settle_rendering(app)
  {renderer, app, matrix}
end

private def cog_pixels(layer : CrymbleUI::Layer) : Array(CrymbleUI::Color)
  b = layer.backend.as(CrymbleUI::Testing::TestRenderBackend)
  b.get_pixels(0, 0, layer.bounds.width.to_i, layer.bounds.height.to_i) # snap-exempt: whole-pixel layer bounds
end

describe "VirtualMatrix cursor overlay: a grow within its backend" do
  it "repaints the column band to the new bottom, the overlay = one laid out at the grown size" do
    renderer, app, matrix = cog_matrix(300.0)
    overlay = matrix.cursor_overlay_layer.not_nil!
    backend = overlay.backend.as(CrymbleUI::Testing::TestRenderBackend)
    old_h = overlay.bounds.height

    # Grow a little - small enough to stay within the over-allocated backend (no recreate), so nothing a new backend
    # brings (a fresh, cleared surface) can make the overlay right
    matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 310.0)), CrymbleUI::Vec2.zero)
    renderer.render_frame(app)

    overlay.backend.should be(backend) # instrument: the same backend object, not recreated
    (overlay.bounds.height > old_h).should be_true # instrument: the overlay layer grew
    # the column band (cursor {0, 0}: column 0, from the top to the data's bottom) reaches into the grown strip
    x, w = matrix.painted_col(0)
    probe_x = (x + w / 2.0).to_i
    probe_y = (overlay.bounds.height - 3.0).to_i
    (probe_y >= old_h).should be_true # instrument: the probe lies in the newly exposed strip
    backend.get_pixel(probe_x, probe_y).not_nil!.a.should be > 0_u8 # positive control: the band is painted there
    # ...and nowhere a stale pixel: the overlay against one laid out at 310 from the start
    _r, _a, fresh = cog_matrix(310.0)
    fresh_overlay = fresh.cursor_overlay_layer.not_nil!
    fresh_overlay.bounds.should eq(overlay.bounds) # instrument: the same geometry
    mine = cog_pixels(overlay)
    theirs = cog_pixels(fresh_overlay)
    mine.zip(theirs).count { |(a, b)| a != b }.should eq(0)
  end
end
