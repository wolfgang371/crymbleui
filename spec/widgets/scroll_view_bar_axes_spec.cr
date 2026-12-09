require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/testing/parity_scene"
require "../../src/widgets/window"

# A ScrollView's two bars are one bar on two axes: what each one draws, what a press on each of its parts does, and
# how a thumb drag moves the scroll - asserted for the vertical and the horizontal bar alike, at their edges. A bar
# lies in a 16 px strip along the view's far edge (the right one for the vertical bar, the bottom one for the
# horizontal); along it: the near arrow [0, 16), the thumb, the far arrow [length - 16, length); its length is the
# view's side, less the other bar's strip while that one shows (the corner belongs to neither).

BX_SB    = 16.0 # ScrollView::SCROLLBAR_WIDTH
BX_ARROW = 16.0 # ScrollView::ARROW_SIZE
BX_LINE  = 20.0 # ScrollView::LINE_SCROLL_AMOUNT
BX_STICKY_ROWS = 30.0
BX_STICKY_COLS = 40.0

private def bx_view(direction : CrymbleUI::ScrollDirection, content_w : Float64, content_h : Float64,
                    sticky : Bool = false) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::ScrollView}
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  window = CrymbleUI::Window.new("Bars", 400, 300)
  sv = CrymbleUI::ScrollView.new(direction: direction, id: "bx")
  if sticky
    sv.sticky_row_height = BX_STICKY_ROWS
    sv.sticky_col_width = BX_STICKY_COLS
  end
  sv.set_content(CrymbleUI::Testing::ParityScene::Swatch.new(content_h, CrymbleUI::Color.new(0, 90, 0, 255), content_w))
  window.add_child(sv)
  app.root_widget = window
  renderer.render_frame(app)
  {app, renderer, sv}
end

# The bar's geometry the spec states (not read from the view): its length, the thumb's length, start and the scroll
# range, at the offset the view shows
private record BxBar, vertical : Bool, length : Float64, thumb : Float64, thumb_length : Float64, range : Float64,
  travel : Float64, viewport : Float64

private def bx_bar(sv : CrymbleUI::ScrollView, vertical : Bool, other_shown : Bool) : BxBar
  side = vertical ? sv.bounds.height : sv.bounds.width
  length = other_shown ? side - BX_SB : side
  available = length - 2 * BX_ARROW
  viewport = (vertical ? sv.viewport_size.height : sv.viewport_size.width) - (other_shown ? BX_SB : 0.0)
  content = vertical ? sv.content_size.height : sv.content_size.width
  thumb_length = (viewport / content * available).clamp(30.0, available)
  range = content - viewport
  offset = vertical ? sv.scroll_offset.y : sv.scroll_offset.x
  travel = available - thumb_length
  BxBar.new(vertical, length, BX_ARROW + (offset / range) * travel, thumb_length, range, travel, viewport)
end

# A point of a bar in the view's own space: `along` the bar from its start, `cross` from its strip's start
private def bx_local(sv : CrymbleUI::ScrollView, vertical : Bool, along : Float64, cross : Float64) : CrymbleUI::Vec2
  b = sv.bounds
  vertical ? CrymbleUI::Vec2.new(b.width - BX_SB + cross, along) : CrymbleUI::Vec2.new(along, b.height - BX_SB + cross)
end

private def bx_window(sv : CrymbleUI::ScrollView, vertical : Bool, along : Float64, cross : Float64) : CrymbleUI::Vec2
  l = bx_local(sv, vertical, along, cross)
  abs = sv.absolute_bounds
  CrymbleUI::Vec2.new(abs.x + l.x, abs.y + l.y)
end

# The bar layer's pixel at (along, cross) of a bar (the layer spans the view)
private def bx_pixel(sv : CrymbleUI::ScrollView, vertical : Bool, along : Int32, cross : Int32) : CrymbleUI::Color?
  l = bx_local(sv, vertical, along.to_f, cross.to_f)
  sv.scrollbar_layer.not_nil!.backend.as(CrymbleUI::Testing::TestRenderBackend).get_pixel(l.x.to_i, l.y.to_i)
end

private def bx_name(vertical : Bool) : String
  vertical ? "vertical" : "horizontal"
end

private def bx_along(v : CrymbleUI::Vec2, vertical : Bool) : Float64
  vertical ? v.y : v.x
end

private def bx_across(v : CrymbleUI::Vec2, vertical : Bool) : Float64
  vertical ? v.x : v.y
end

private def bx_set(sv : CrymbleUI::ScrollView, vertical : Bool, value : Float64, other : Float64) : Nil
  sv.scroll_offset = vertical ? CrymbleUI::Vec2.new(other, value) : CrymbleUI::Vec2.new(value, other)
end

# The pixels a bar shows at the thumb's ends, the track's ends and inside each arrow
private def bx_expect_drawn(sv : CrymbleUI::ScrollView, vertical : Bool, bar : BxBar, track_end_neighbour : Symbol) : Nil
  theme = CrymbleUI::Theme.current
  track, thumb, arrow = theme.scrollbar_track, theme.scrollbar_thumb, theme.scrollbar_arrow
  name = bx_name(vertical)
  # the pixels wholly inside the thumb and wholly outside it, whichever way a fractional edge snaps
  start = bar.thumb.ceil.to_i
  before = bar.thumb.floor.to_i - 1
  stop = (bar.thumb + bar.thumb_length).floor.to_i
  len = bar.length.to_i
  # the thumb from its first pixel to its last, across the whole strip; the track on either side of it
  bx_pixel(sv, vertical, start, 1).should eq(thumb), "#{name}: the thumb's first pixel #{start}"
  bx_pixel(sv, vertical, start, 15).should eq(thumb), "#{name}: the thumb's first pixel #{start}, at the strip's end"
  bx_pixel(sv, vertical, before, 1).should eq(track), "#{name}: the track before the thumb (#{before})"
  bx_pixel(sv, vertical, stop - 1, 1).should eq(thumb), "#{name}: the thumb's last pixel #{stop - 1}"
  bx_pixel(sv, vertical, stop + 1, 1).should eq(track), "#{name}: the track past the thumb (#{stop + 1})"
  # the strip starts at the view's side less 16: the pixel before it is not the bar's
  bx_pixel(sv, vertical, 40, -1).try(&.a).should eq(0_u8), "#{name}: nothing before the strip"
  # the track's ends: its first pixel and its last, and what follows it (the corner, or the view's end)
  bx_pixel(sv, vertical, 0, 1).should eq(track), "#{name}: the track's first pixel"
  bx_pixel(sv, vertical, len - 1, 1).should eq(track), "#{name}: the track's last pixel #{len - 1}"
  if track_end_neighbour == :corner
    bx_pixel(sv, vertical, len, 1).try(&.a).should eq(0_u8), "#{name}: the corner (#{len}) is neither bar's"
  end
  # the near arrow points back (its tip at 4, its base at 12 from 4 to 12 across), the far one forward
  { {4, 12}, {len - 4, len - 12} }.each do |(tip, base)|
    bx_pixel(sv, vertical, tip, 8).should eq(arrow), "#{name}: an arrow's tip (#{tip})"
    bx_pixel(sv, vertical, tip, 7).should eq(track), "#{name}: beside an arrow's tip (#{tip})"
    bx_pixel(sv, vertical, (tip + base) // 2, 8).should eq(arrow), "#{name}: inside an arrow"
    bx_pixel(sv, vertical, base, 4).should eq(arrow), "#{name}: an arrow's base (#{base}) from 4 ..."
    bx_pixel(sv, vertical, base, 12).should eq(arrow), "#{name}: ... to 12"
    bx_pixel(sv, vertical, base, 3).should eq(track), "#{name}: before an arrow's base (#{base})"
    bx_pixel(sv, vertical, base, 13).should eq(track), "#{name}: past an arrow's base (#{base})"
  end
end

describe "a ScrollView's bars, the vertical and the horizontal alike" do
  it "draw the track, the thumb and the arrows in their strip, each track yielding the corner to the other bar" do
    [true, false].each do |vertical|
      app, renderer, sv = bx_view(CrymbleUI::ScrollDirection::Both, 800.0, 600.0)
      bar = bx_bar(sv, vertical, other_shown: true)
      bar.thumb.should eq(BX_ARROW) # instrument: the thumb at its start
      bx_expect_drawn(sv, vertical, bar, :corner)
      bx_set(sv, vertical, bar.range, 0.0) # the far end: the thumb meets the far arrow
      renderer.render_frame(app)
      bar = bx_bar(sv, vertical, other_shown: true)
      (bar.thumb + bar.thumb_length).should eq(bar.length - BX_ARROW) # instrument
      bx_expect_drawn(sv, vertical, bar, :corner)
      bx_set(sv, vertical, bar.range * 0.37, 0.0) # between: a thumb at a fractional start
      renderer.render_frame(app)
      bar = bx_bar(sv, vertical, other_shown: true)
      (bar.thumb % 1.0).should_not eq(0.0) # instrument
      bx_expect_drawn(sv, vertical, bar, :corner)
    end
  end

  it "run the view's whole side when the other bar does not show" do
    {CrymbleUI::ScrollDirection::Vertical => true, CrymbleUI::ScrollDirection::Horizontal => false}.each do |direction, vertical|
      app, renderer, sv = bx_view(direction, vertical ? 100.0 : 900.0, vertical ? 700.0 : 100.0)
      sv.needs_vertical_scrollbar?.should eq(vertical) # instrument: one bar only
      sv.needs_horizontal_scrollbar?.should eq(!vertical)
      bar = bx_bar(sv, vertical, other_shown: false)
      bar.length.should eq(vertical ? sv.bounds.height : sv.bounds.width) # instrument
      bx_set(sv, vertical, bar.range * 0.5, 0.0)
      renderer.render_frame(app)
      bx_expect_drawn(sv, vertical, bx_bar(sv, vertical, other_shown: false), :view_end)
    end
  end

  it "take a press on each part: the arrows a line, the track a page of the data area, the thumb a drag" do
    [true, false].each do |vertical|
      app, renderer, sv = bx_view(CrymbleUI::ScrollDirection::Both, 1200.0, 900.0, sticky: true)
      name = bx_name(vertical)
      other = 7.0 # the other axis's offset, which no press here moves
      probe = ->(along : Float64, cross : Float64) do
        bx_set(sv, vertical, (bx_bar(sv, vertical, true).range / 2.0).floor, other)
        before = bx_along(sv.scroll_offset, vertical)
        at = bx_window(sv, vertical, along, cross)
        app.handle_mouse_down(at)
        dragging = sv.interaction_mode.dragging_thumb?
        axis = sv.dragging_axis
        app.handle_mouse_up(at)
        bx_across(sv.scroll_offset, vertical).should eq(other), "#{name} press at #{along}/#{cross}: the other axis"
        {bx_along(sv.scroll_offset, vertical) - before, dragging, axis, sv.point_in_scrollbar_area?(at)}
      end
      bx_set(sv, vertical, (bx_bar(sv, vertical, true).range / 2.0).floor, other)
      bar = bx_bar(sv, vertical, true)
      s, e, len = bar.thumb, bar.thumb + bar.thumb_length, bar.length
      (s > BX_ARROW + 1.0 && e < len - BX_ARROW - 21.0).should be_true # instrument: the thumb clear of both arrows
      page = bar.viewport - (vertical ? BX_STICKY_ROWS : BX_STICKY_COLS)
      page.should be > 0.0 # instrument
      mid = len - BX_ARROW - 4.0 # on the track past the thumb
      expected = {
        {s, 8.0}                  => {0.0, true},   # the thumb's first edge is the thumb's
        {e - 0.25, 8.0}           => {0.0, true},
        {s - 0.25, 8.0}           => {-page, false}, # the track before the thumb pages back
        {e, 8.0}                  => {page, false},  # the thumb's far edge is the track's: pages on
        {0.0, 8.0}                => {-BX_LINE, false}, # the near arrow, from the bar's start ...
        {BX_ARROW - 0.25, 8.0}    => {-BX_LINE, false},
        {BX_ARROW, 8.0}           => {-page, false}, # ... to 16, where the track begins
        {len - BX_ARROW, 8.0}     => {BX_LINE, false}, # the far arrow, from length - 16 ...
        {len - 0.25, 8.0}         => {BX_LINE, false}, # ... to the bar's end
        {len - BX_ARROW - 0.25, 8.0} => {page, false},
        {mid, 0.0}                => {page, false},  # the strip's first column is the bar's
        {mid, BX_SB - 0.25}       => {page, false},
      }
      expected.each do |(along, cross), (delta, drag)|
        moved, dragging, axis, on_bar = probe.call(along, cross)
        moved.should eq(delta), "#{name} press at #{along}/#{cross}: moved #{moved}, expected #{delta}"
        dragging.should eq(drag), "#{name} press at #{along}/#{cross}: a thumb drag? #{dragging}"
        axis.should eq(vertical ? :vertical : :horizontal) if drag
        on_bar.should be_true, "#{name} #{along}/#{cross}: point_in_scrollbar_area?"
      end
      # off the bar: before its strip, and the corner past its end - nothing scrolls, and no scrollbar area
      { {mid, -0.25}, {len, 1.0} }.each do |(along, cross)|
        moved, dragging, _, on_bar = probe.call(along, cross)
        moved.should eq(0.0), "#{name} press at #{along}/#{cross} is off the bar: moved #{moved}"
        dragging.should be_false
        on_bar.should be_false, "#{name} #{along}/#{cross}: not the scrollbar area"
      end
    end
  end

  it "move a dragged thumb's axis by the pointer's travel times the range over the thumb's travel, only that axis" do
    [true, false].each do |vertical|
      app, renderer, sv = bx_view(CrymbleUI::ScrollDirection::Both, 1200.0, 900.0)
      name = bx_name(vertical)
      bx_set(sv, vertical, 100.0, 40.0)
      renderer.render_frame(app)
      bar = bx_bar(sv, vertical, other_shown: true)
      ratio = bar.range / bar.travel
      press = bx_window(sv, vertical, bar.thumb + 5.0, 8.0)
      app.handle_mouse_down(press)
      sv.interaction_mode.dragging_thumb?.should be_true # instrument
      [{10.0, 7.0}, {-5.0, -3.0}, {33.5, 0.0}].each do |(along, jitter)|
        to = vertical ? CrymbleUI::Vec2.new(press.x + jitter, press.y + along) : CrymbleUI::Vec2.new(press.x + along, press.y + jitter)
        app.handle_mouse_move(to)
        bx_along(sv.scroll_offset, vertical).should be_close(100.0 + along * ratio, 1e-9),
          "#{name}: a drag of #{along} moves #{along} * #{ratio}"
        bx_across(sv.scroll_offset, vertical).should eq(40.0), "#{name}: the jitter moves nothing"
      end
      app.handle_mouse_move(vertical ? CrymbleUI::Vec2.new(press.x, press.y + 2000.0) : CrymbleUI::Vec2.new(press.x + 2000.0, press.y))
      bx_along(sv.scroll_offset, vertical).should eq(bar.range) # held at the range's end
      app.handle_mouse_up(press)
    end
  end

  it "show the dragged thumb where the drag left it" do
    [true, false].each do |vertical|
      app, renderer, sv = bx_view(CrymbleUI::ScrollDirection::Both, 1200.0, 900.0)
      bar = bx_bar(sv, vertical, other_shown: true)
      press = bx_window(sv, vertical, bar.thumb + 5.0, 8.0)
      app.handle_mouse_down(press)
      app.handle_mouse_move(vertical ? CrymbleUI::Vec2.new(press.x, press.y + 60.0) : CrymbleUI::Vec2.new(press.x + 60.0, press.y))
      renderer.render_frame(app)
      moved = bx_bar(sv, vertical, other_shown: true)
      moved.thumb.should be > bar.thumb + 50.0 # instrument: the thumb moved
      bx_expect_drawn(sv, vertical, moved, :corner)
      app.handle_mouse_up(press)
    end
  end
end
