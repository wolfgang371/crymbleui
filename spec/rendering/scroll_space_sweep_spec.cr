require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# THE SWEEP. One invariant, every scroll configuration: a widget whose ancestors scroll keeps its
# laid-out bounds, so everything that MEETS THE CURSOR or LEAVES THE WIDGET TREE must use the
# painted position, and everything a widget is HANDED must already be in its own space.
#
# Written because fixing the reported symptoms one at a time is not coverage: the same missing
# term produced a drag ghost far below the cursor, a dropdown opening in the wrong place, the
# Configurator's arrows left behind, and a cell editor popping up in a scrolled grid's unscrolled
# position. This asserts the rule for each consumer across the axis configurations, with an
# unscrolled control that must stay exact.
class SweepRow < CrymbleUI::Widget
  include CrymbleUI::Draggable
  include CrymbleUI::DropTarget

  getter seen : CrymbleUI::Vec2? = nil
  getter dropped = false

  def initialize(@label : String, id : String? = nil)
    super(id: id)
  end

  def get_drag_data : CrymbleUI::DragData?
    CrymbleUI::TextDragData.new(@label)
  end

  def accepts_drop?(data : CrymbleUI::DragData) : Bool
    data.data_type == "text"
  end

  def on_drop(data : CrymbleUI::DragData, position : CrymbleUI::Vec2)
    @dropped = true
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 40.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(300.0, 40.0))
  end

  def to_primitives(b : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end

  def on_mouse_down(point : CrymbleUI::Vec2, button : CrymbleUI::MouseButton = CrymbleUI::MouseButton::Left)
    @seen = point
    super(point, button)
  end
end

class SweepFgBox < CrymbleUI::DecoratedContainer
  MARK = CrymbleUI::Color.new(255, 0, 255, 255)

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 40.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(300.0, 40.0))
  end

  def draw_foreground(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, 6.0), MARK)
    end
  end
end

class SweepFiller < CrymbleUI::Widget
  def initialize(id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 40.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(300.0, 40.0))
  end

  def to_primitives(b : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# A blank 80px gap left of the combo: the combo sits at content x 80..200, so every case's
# horizontal scroll (<= 80) keeps it whole in the 200px view and focusing it scrolls nothing.
private class SweepGap < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(80.0, 24.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(80.0, 24.0))
  end

  def to_primitives(b : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private def build_sweep(direction : CrymbleUI::ScrollDirection, scroll : CrymbleUI::Vec2)
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  window = CrymbleUI::Window.new("Sweep", 400, 300)
  root = CrymbleUI::VStack.new(spacing: 0.0)

  sv = CrymbleUI::ScrollView.new(direction: direction, max_height: 260.0, max_width: 200.0, id: "sv")
  content = CrymbleUI::VStack.new(spacing: 0.0)
  drag_row = SweepRow.new("drag", id: "drag_row")
  drop_row = SweepRow.new("drop", id: "drop_row")
  fg_box = SweepFgBox.new
  fg_box.add_child(SweepFiller.new)
  combo = CrymbleUI::ComboBox.new(items: ["A", "B", "C"], selected: 0, width: 120.0, id: "combo")
  combo_row = CrymbleUI::HStack.new(spacing: 0.0)
  combo_row.add_child(SweepGap.new)
  combo_row.add_child(combo)
  inner = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical, max_height: 60.0, id: "inner")
  inner_content = CrymbleUI::VStack.new(spacing: 0.0)
  3.times { inner_content.add_child(SweepFiller.new) }
  inner.set_content(inner_content)

  14.times do |i|
    content.add_child(case i
    when 1 then drag_row.as(CrymbleUI::Widget)
    when 2 then drop_row.as(CrymbleUI::Widget)
    when 3 then fg_box.as(CrymbleUI::Widget)
    when 4 then combo_row.as(CrymbleUI::Widget)
    when 5 then inner.as(CrymbleUI::Widget)
    else SweepFiller.new
    end)
  end
  # A scaled consumer, last: a row inside a fitted, whose painted rect is its laid-out one scaled
  scaled_row = SweepRow.new("scaled", id: "scaled_row")
  fitted = CrymbleUI::Fitted.new(id: "fitted")
  fitted.add_child(scaled_row)
  content.add_child(fitted)
  sv.set_content(content)
  root.add_child(sv)

  outside = CrymbleUI::Button.new("outside", id: "outside") { }
  root.add_child(outside)

  window.add_child(root)
  app.root_widget = window
  renderer.render_frame(app)
  sv.scroll_offset = scroll
  renderer.render_frame(app)

  {renderer: renderer, app: app, window: window, sv: sv, drag_row: drag_row, drop_row: drop_row,
   fg_box: fg_box, combo: combo, inner: inner, outside: outside, scaled_row: scaled_row, fitted: fitted}
end


# A probe that aims at a CLIPPED position proves nothing — the first run of this sweep failed
# four examples that way, not because the code was wrong but because the subject was outside the
# viewport. These two keep every probe on a pixel the user could actually hit.

# Scroll the subject into view on whatever axes this direction can scroll, keeping the case's
# scroll on the other. Returns the applied offset.
private def sweep_focus(f, subject : CrymbleUI::Widget, direction : CrymbleUI::ScrollDirection,
                        base : CrymbleUI::Vec2) : CrymbleUI::Vec2
  sv = f[:sv]
  # The control case stays at zero — scrolling it to a subject would quietly delete the control.
  return sv.scroll_offset if base.x == 0.0 && base.y == 0.0
  vertical = direction.vertical? || direction.both?
  y = vertical ? {subject.absolute_bounds.y - sv.absolute_bounds.y - 20.0, 0.0}.max : 0.0
  x = (direction.horizontal? || direction.both?) ? base.x : 0.0
  sv.scroll_offset = CrymbleUI::Vec2.new(x, y)
  f[:renderer].render_frame(f[:app])
  sv.scroll_offset
end

# What is actually VISIBLE of the subject: its painted rect clipped to `v`.
private def sweep_visible_rect(subject : CrymbleUI::Widget, v : CrymbleUI::Rect) : CrymbleUI::Rect
  sweep_clip(subject.viewport_bounds, v)
end

# The centre of what is actually VISIBLE of the subject.
private def sweep_visible_point(subject : CrymbleUI::Widget, sv : CrymbleUI::Widget) : CrymbleUI::Vec2
  sweep_visible_rect(subject, sv.viewport_bounds).center
end

# Independent oracles for the consumers below: the painted rect by arithmetic written HERE, the
# laid-out rect minus the scroll the view applied (nothing else above these rows scrolls or scales).
# Never viewport_bounds: that is the code under test, and a consumer that shares it would move with it.
private def sweep_painted(subject : CrymbleUI::Widget, applied : CrymbleUI::Vec2) : CrymbleUI::Rect
  a = subject.absolute_bounds
  CrymbleUI::Rect.new(a.x - applied.x, a.y - applied.y, a.width, a.height)
end

# `r` clipped to `v`, which must leave something a user could hit.
private def sweep_clip(r : CrymbleUI::Rect, v : CrymbleUI::Rect) : CrymbleUI::Rect
  left = {r.x, v.x}.max
  right = {r.x + r.width, v.x + v.width}.min
  top = {r.y, v.y}.max
  bottom = {r.y + r.height, v.y + v.height}.min
  (right - left).should be > 2.0
  (bottom - top).should be > 2.0
  CrymbleUI::Rect.new(left, top, right - left, bottom - top)
end

SWEEP_CASES = [
  {"vertical", CrymbleUI::ScrollDirection::Vertical, CrymbleUI::Vec2.new(0.0, 120.0)},
  {"horizontal", CrymbleUI::ScrollDirection::Horizontal, CrymbleUI::Vec2.new(80.0, 0.0)},
  {"both axes", CrymbleUI::ScrollDirection::Both, CrymbleUI::Vec2.new(60.0, 100.0)},
  {"unscrolled control", CrymbleUI::ScrollDirection::Vertical, CrymbleUI::Vec2.zero},
]

describe "scroll-space sweep" do
  SWEEP_CASES.each do |name, direction, scroll|
    describe name do
      it "paints every subject at absolute minus the scroll" do
        f = build_sweep(direction, scroll)
        applied = f[:sv].scroll_offset
        [f[:drag_row], f[:drop_row], f[:combo], f[:inner]].each do |w|
          w.viewport_bounds.x.should be_close(w.absolute_bounds.x - applied.x, 0.5)
          w.viewport_bounds.y.should be_close(w.absolute_bounds.y - applied.y, 0.5)
        end
      end

      it "finds the widget under the painted position, and hands it its own space" do
        f = build_sweep(direction, scroll)
        row = f[:drag_row]
        sweep_focus(f, row, direction, scroll)
        click = sweep_visible_point(row, f[:sv])
        offset_x = click.x - row.viewport_bounds.x
        offset_y = click.y - row.viewport_bounds.y

        f[:window].hit_test(click).should eq(row)
        f[:app].handle_mouse_down(click)
        seen = row.seen.should_not be_nil
        # The widget localises against its OWN bounds and gets the offset the cursor really had.
        (seen.x - row.absolute_bounds.x).should be_close(offset_x, 0.5)
        (seen.y - row.absolute_bounds.y).should be_close(offset_y, 0.5)
      end

      it "keeps the drag ghost under the cursor and highlights the row the cursor is over" do
        f = build_sweep(direction, scroll)
        renderer = f[:renderer]
        app = f[:app]
        row = f[:drag_row]
        target = f[:drop_row]
        applied = sweep_focus(f, row, direction, scroll)
        # The scroll view itself has no scrolled ancestor: its laid-out rect is where it shows.
        view = f[:sv].absolute_bounds
        painted = sweep_painted(row, applied)
        grab = sweep_clip(painted, view).center
        grab_dx = grab.x - painted.x
        grab_dy = grab.y - painted.y

        # The user path: press on the row as painted, move past the drag threshold.
        renderer.mouse_down(grab.x, grab.y)
        renderer.mouse_move(grab.x, grab.y + 8.0)
        ghost = app.drag_manager.ghost_layer.should_not be_nil
        # The ghost keeps the grab offset the cursor had on the painted row.
        ghost.bounds.x.should be_close(grab.x - grab_dx, 0.5)
        ghost.bounds.y.should be_close(grab.y + 8.0 - grab_dy, 0.5)

        over = sweep_clip(sweep_painted(target, applied), view).center
        renderer.mouse_move(over.x, over.y)
        app.drag_manager.state.current_target.should eq(target)
        highlight = app.drag_manager.highlight_layer.should_not be_nil
        # Over the part of the row that shows: the scroll may have taken part of it out of the content
        # viewport, and a scrollbar is over its end (neither is the row's to wash)
        shown = sweep_clip(sweep_painted(target, applied), f[:sv].layer.not_nil!.bounds)
        highlight.bounds.x.should be_close(shown.x, 0.5)
        highlight.bounds.y.should be_close(shown.y, 0.5)
        highlight.bounds.right.should be_close(shown.right, 0.5)
        highlight.bounds.bottom.should be_close(shown.bottom, 0.5)
        renderer.mouse_up(over.x, over.y)
      end

      it "anchors a popup to the painted control" do
        f = build_sweep(direction, scroll)
        combo = f[:combo]
        applied = sweep_focus(f, combo, direction, scroll)
        # A click where the user sees the control (its visible centre, by the arithmetic above).
        click_at(f[:app], sweep_clip(sweep_painted(combo, applied), f[:sv].absolute_bounds).center)
        f[:renderer].render_frame(f[:app])
        popup = combo.current_popup.should_not be_nil
        # Coverage: the click scrolled nothing (the control was whole in view), so the case still scrolls.
        f[:sv].scroll_offset.should eq(applied)
        painted = sweep_painted(combo, applied)
        popup.bounds.x.should be_close(painted.x, 0.5)
        # Below the cell, or flipped above it — but anchored to the PAINTED cell either way.
        below = (popup.bounds.y - (painted.y + painted.height)).abs <= 0.5
        above = (popup.bounds.y - (painted.y - popup.bounds.height)).abs <= 0.5
        (below || above).should be_true
      end

      it "paints a foreground decoration on the content it decorates" do
        f = build_sweep(direction, scroll)
        sweep_focus(f, f[:fg_box], direction, scroll)
        backend = f[:renderer].backend
        painted = f[:fg_box].viewport_bounds
        found = false
        y = 0
        while y < backend.height && !found
          x = 0
          while x < backend.width
            if backend.get_pixel(x, y) == SweepFgBox::MARK
              found = true
              y.should be_close(painted.y.to_i, 2)
              break
            end
            x += 1
          end
          y += 1
        end
        found.should be_true
      end

      it "composites a nested scroller's layer at its painted position" do
        f = build_sweep(direction, scroll)
        sweep_focus(f, f[:inner], direction, scroll)
        inner = f[:inner]
        layer = inner.layer.should_not be_nil
        painted = inner.viewport_bounds
        layer.bounds.x.should be_close(painted.x, 1.0)
        layer.bounds.y.should be_close(painted.y, 1.0)
      end

      # A fitted in the content takes the content's width. Painted = laid out, scaled into that slot. It is the
      # last row, so only a case that scrolls vertically shows it (the unscrolled control stays at zero): no
      # such probe in the others.
      unless direction.horizontal? || scroll.y == 0.0
        it "finds a scaled row under its painted position, and hands it its own space" do
          f = build_sweep(direction, scroll)
          row = f[:scaled_row]
          fitted = f[:fitted]
          sweep_focus(f, row, direction, scroll)
          if direction.vertical?
            expected = fitted.parent.not_nil!.bounds.width / 300.0
            (expected - 1.0).abs.should be > 0.05 # coverage: a real scale
            row.viewport_bounds.width.should be_close(300.0 * expected, 0.5)
          end
          scale = row.viewport_bounds.width / row.absolute_bounds.width
          click = sweep_visible_point(row, f[:sv])
          f[:window].hit_test(click).should eq(row)
          f[:app].handle_mouse_down(click)
          seen = row.seen.should_not be_nil
          (seen.x - row.absolute_bounds.x).should be_close((click.x - row.viewport_bounds.x) / scale, 0.5)
          (seen.y - row.absolute_bounds.y).should be_close((click.y - row.viewport_bounds.y) / scale, 0.5)
        end
      end

      it "orders focus by what the user sees" do
        f = build_sweep(direction, scroll)
        order = CrymbleUI::FocusCycler.new.collect_focusable_widgets(f[:window])
        painted = order.map { |w| w.viewport_bounds.y }
        painted.each_cons(2) { |pair| pair[1].should be >= pair[0] }
      end
    end
  end
end
