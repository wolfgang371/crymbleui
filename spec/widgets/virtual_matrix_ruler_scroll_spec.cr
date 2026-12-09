require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"

# Headerless adapter (no sticky rows/cols) — matches showcase_demo configuration.
# With show_rulers=true (default), sticky layers exist for rulers but
# reposition_sticky_cells exits early because sticky_row_count=0.
class RulerScrollTestAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    20
  end

  def col_count : Int32
    10
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    TestVisibleCell.new("R#{row}C#{col}")
  end
end

# DSL-style app for ruler scroll tests
class RulerScrollDSLApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    CrymbleUI::VirtualMatrix.new(
      adapter: RulerScrollTestAdapter.new,
      id: "ruler_scroll_test"
    )
  end
end

private def make_ruler_scroll_dsl
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 400)
  app = RulerScrollDSLApp.new
  app.build_tree
  renderer.settle_rendering(app)
  matrix = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix)
  {renderer, app, matrix}
end

# The window's pixels of a band {x, y, w, h}
private def ruler_band_pixels(renderer, band : {Int32, Int32, Int32, Int32}) : Array(UInt32)
  x, y, w, h = band
  renderer.backend.capture_region_pixels(x, y, w, h)
end

# A fresh app at `scroll`: scrolled after its first frame, then REBUILT (a new matrix, new ruler widgets: no
# primitive of the scrolled frame comes from before it) and every layer cleared and rendered whole (no pixel either)
private def ruler_fresh_render(scroll : CrymbleUI::Vec2)
  renderer = CrymbleUI::Testing::TestRenderer.new(800, 400)
  app = RulerScrollDSLApp.new
  app.build_tree
  renderer.settle_rendering(app)
  old = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix)
  old.scroll_offset = scroll
  renderer.settle_rendering(app)
  app.rebuild
  renderer.settle_rendering(app)
  CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
  renderer.settle_rendering(app)
  matrix = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix)
  matrix.same?(old).should be_false # instrument: a new matrix
  matrix.scroll_offset.should eq(scroll) # instrument: the fresh render shows the same scroll
  renderer
end

describe "VirtualMatrix ruler scroll update (headerless adapter)" do
  describe "ruler band repaint on scroll" do
    # The column ruler is the top band (20 px high, past the 40 px row ruler); the row ruler the left band
    # (40 px wide, below the 20 px column ruler). A scroll must repaint the band that moves with it: its window
    # pixels change, and equal a fresh render of the same app at the new scroll (so no stale ruler pixels show).
    it "the column ruler band repaints after a horizontal scroll (pixels = a fresh render at that scroll)" do
      renderer, app, matrix = make_ruler_scroll_dsl
      band = {40, 0, 760, 20}
      before = ruler_band_pixels(renderer, band)
      before.any? { |p| p != before.first }.should be_true # instrument: the band shows labels and lines

      # Scroll horizontally (shift+scroll). The headerless adapter has no sticky lines, so
      # reposition_sticky_cells exits early (sticky_row_count=0) and marks no band itself.
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), CrymbleUI::Vec2.new(400.0, 200.0), shift: true)
      renderer.settle_rendering(app)

      scroll = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix).scroll_offset
      scroll.x.should be > 0.0 # instrument: it scrolled
      after = ruler_band_pixels(renderer, band)
      after.should_not eq(before) # instrument: the labels moved on screen
      fresh = ruler_fresh_render(scroll)
      diff = after.zip(ruler_band_pixels(fresh, band)).count { |(a, b)| a != b }
      diff.should eq(0), "column ruler band: #{diff} px differ from a fresh render at scroll #{scroll}"
    end

    it "the row ruler band repaints after a vertical scroll (pixels = a fresh render at that scroll)" do
      renderer, app, matrix = make_ruler_scroll_dsl
      band = {0, 20, 40, 380}
      before = ruler_band_pixels(renderer, band)
      before.any? { |p| p != before.first }.should be_true # instrument: the band shows numbers and lines

      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(400.0, 200.0))
      renderer.settle_rendering(app)

      scroll = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix).scroll_offset
      scroll.y.should be > 0.0 # instrument: it scrolled
      after = ruler_band_pixels(renderer, band)
      after.should_not eq(before) # instrument: the numbers moved on screen
      fresh = ruler_fresh_render(scroll)
      diff = after.zip(ruler_band_pixels(fresh, band)).count { |(a, b)| a != b }
      diff.should eq(0), "row ruler band: #{diff} px differ from a fresh render at scroll #{scroll}"
    end

    # Layout arithmetic at frame height 20 (no sticky lines): the row ruler is 40px wide and the
    # column ruler 20px high; columns are 3 + 5.0*20 = 103px, rows 3 + 1.0*20 = 23px. Judged on the
    # labels of lines FULLY on screen both before and after, which nothing clamps: each must move by
    # exactly the scroll. Read with get_primitives, what the renderer painted from.
    it "column ruler labels rendered at correct position after horizontal scroll" do
      renderer, app, matrix = make_ruler_scroll_dsl

      ruler = matrix.col_ruler_widget.not_nil!
      before = ruler.get_primitives(ruler.bounds)
        .select(CrymbleUI::DrawText).to_h { |t| {t.text, t.position.x} }

      # Scroll horizontally (shift+wheel, 3 notches)
      scroll_point = CrymbleUI::Vec2.new(400.0, 200.0)
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -3.0), scroll_point, shift: true)
      renderer.settle_rendering(app)

      matrix = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix)
      scroll = matrix.scroll_offset.x
      scroll.should be > 0.0

      ruler_after = matrix.col_ruler_widget.not_nil!
      after = ruler_after.get_primitives(ruler_after.bounds)
        .select(CrymbleUI::DrawText).to_h { |t| {t.text, t.position.x} }

      full = (0...10).select do |i|
        start = 40.0 + 103.0 * i
        start - scroll >= 40.0 && start + 103.0 <= 800.0
      end.map { |i| "c#{i + 1}" }
      full.size.should be >= 3 # the scenario keeps several whole columns on screen
      full.each do |label|
        before.has_key?(label).should be_true, "#{label} missing before the scroll: #{before}"
        after.has_key?(label).should be_true, "#{label} missing after the scroll: #{after}"
        after[label].should be_close(before[label] - scroll, 1.0),
          "column label #{label} did not move by the scroll #{scroll}: #{before[label]} -> #{after[label]}"
      end
    end

    it "row ruler labels rendered at correct position after vertical scroll" do
      renderer, app, matrix = make_ruler_scroll_dsl

      ruler = matrix.row_ruler_widget.not_nil!
      before = ruler.get_primitives(ruler.bounds)
        .select(CrymbleUI::DrawText).to_h { |t| {t.text, t.position.y} }

      # Small vertical scroll (one notch)
      scroll_point = CrymbleUI::Vec2.new(400.0, 200.0)
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), scroll_point)
      renderer.settle_rendering(app)

      matrix = app.find("ruler_scroll_test").as(CrymbleUI::VirtualMatrix)
      scroll = matrix.scroll_offset.y
      scroll.should be > 0.0

      ruler_after = matrix.row_ruler_widget.not_nil!
      after = ruler_after.get_primitives(ruler_after.bounds)
        .select(CrymbleUI::DrawText).to_h { |t| {t.text, t.position.y} }

      # One notch is 30px against a 23px row, so row 1 leaves the band entirely; only lines fully on
      # screen before and after are judged.
      full = (0...20).select do |i|
        start = 20.0 + 23.0 * i
        start - scroll >= 20.0 && start + 23.0 <= 400.0
      end.map { |i| "#{i + 1}" }
      full.size.should be >= 3
      full.each do |label|
        before.has_key?(label).should be_true, "#{label} missing before the scroll: #{before}"
        after.has_key?(label).should be_true, "#{label} missing after the scroll: #{after}"
        after[label].should be_close(before[label] - scroll, 1.0),
          "row ruler number #{label} did not move by the scroll #{scroll}: #{before[label]} -> #{after[label]}"
      end
    end
  end
end
