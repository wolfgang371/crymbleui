require "../../spec_helper"
require "../../support/overlay_damage_support"
require "../../../src/widgets/window_panel"

# THE MATRIX OVERLAYS OVER TIME (arc 2d): what moves the cursor overlay with no input - the change highlights of a
# time-based adapter (fade in, hold, fade out), the cursor flash's timer - and what a rebuild in the middle of a drag or
# a flash must keep. The spec clock is held (CrymbleUI::Clock.advance moves it: the scheduler's timers and the adapter read it)
# and the loop's own decision is the seam (TestRenderer#render_frame_if_needed: renders only when the window loop
# would). The oracle is a NODE-INVALIDATING clear-and-rerender (Vod.node_rerender_diff: the overlays' nodes dropped
# first, every layer cleared and rendered) - a highlight mid-fade, a flash phase and a drag in progress cannot be
# rebuilt.  On main the flash, the rebuilds and the change highlight are right (each timer tick, each model signal marks
# the overlay, which recomputes every pass): none can be red for its own reason there. With the overlay a derived node
# they are the claim - the highlight digest repaints a fade and not a hold, the public signal wakes a background grid,
# the flash phase is captured, a rebuild re-binds what the overlay reads.

# Fade in over 0.5 s, hold to 2.5 s, fade out to 3.0 s (Embrace's change highlight)
private OT_STAGES = [0.0, 0.5, 2.5, 3.0]

# A model whose changed cells glow on the clock, and which - as Embrace's - wakes the grid itself: a 100 ms timer that
# sends the public signal (mark_cursor_overlay_dirty) whenever the drawn highlight changes (the adapter's contract,
# MatrixAdapter#cell_highlight_alpha): on the fade frames, on the tick the fade-in reaches full (the stage boundary),
# never on the hold, and once at the end
private class OtFadeAdapter < Vmd::Adapter
  property matrix : CrymbleUI::VirtualMatrix? = nil
  getter deadlines = {} of {Int32, Int32} => Time::Instant
  getter signals = 0
  @timer : Int32? = nil
  @last_tick : Time::Instant? = nil

  def change(row : Int32, col : Int32) : Nil
    @deadlines[{row, col}] = CrymbleUI::Clock.now + OT_STAGES.last.seconds
    invalidate_cell!(row, col)
  end

  def has_active_highlights? : Bool
    now = CrymbleUI::Clock.now
    @deadlines.any? { |_, d| d > now }
  end

  def cell_highlight_alpha(row : Int32, col : Int32) : UInt8
    d = @deadlines[{row, col}]? || return 0_u8
    remaining = (d - CrymbleUI::Clock.now).total_seconds
    return 0_u8 if remaining <= 0
    t = OT_STAGES.last - remaining
    a = if t < OT_STAGES[1]
          255.0 * t / OT_STAGES[1]
        elsif t < OT_STAGES[2]
          255.0
        else
          255.0 * (1.0 - (t - OT_STAGES[2]) / (OT_STAGES[3] - OT_STAGES[2]))
        end
    a.clamp(0.0, 255.0).to_u8
  end

  def start_frame : Nil
    super
    return unless has_active_highlights? && @timer.nil?
    @timer = CrymbleUI::Widget.scheduler.schedule(100.milliseconds, repeating: true) do
      now = CrymbleUI::Clock.now
      before = @last_tick
      @last_tick = now
      if @deadlines.any? { |_, d| d > now }
        fading = @deadlines.any? do |_, d|
          t = OT_STAGES.last - (d - now).total_seconds
          # the fade-in reached full since the last tick (or before the first one): that frame's alpha differs from the
          # one drawn before
          reached_full = t >= OT_STAGES[1] && (before.nil? || OT_STAGES.last - (d - before).total_seconds < OT_STAGES[1])
          t < OT_STAGES[1] || t > OT_STAGES[2] || reached_full
        end
        signal if fading
      else
        @timer.try { |id| CrymbleUI::Widget.scheduler.cancel(id) }
        @timer = nil
        signal
      end
    end
  end

  private def signal : Nil
    @signals += 1
    @matrix.try(&.mark_cursor_overlay_dirty)
  end
end

# The fading grid in one WindowPanel, a focused field in another: the grid is in the background, unfocused (the field's
# caret blinks: frames of its own, every 0.5 s)
private class OtBackgroundApp < CrymbleUI::App
  getter adapter = OtFadeAdapter.new(200, 30, [] of Vmd::Merge, 2)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("W", Vmd::W, Vmd::H)
    mp = CrymbleUI::WindowPanel.new("M", 10.0, 10.0, 470.0, 380.0, z_index: 1, id: "mp")
    m = Vmd::Matrix.new(@adapter, id: "m")
    @adapter.matrix = m
    mp.add_child(m)
    window.add_child(mp)
    op = CrymbleUI::WindowPanel.new("O", 490.0, 10.0, 200.0, 80.0, z_index: 2, id: "op")
    op.add_child(CrymbleUI::TextInput.new(value: "editing elsewhere", id: "other"))
    window.add_child(op)
    window
  end

  def matrix : Vmd::Matrix
    find("m").not_nil!.as(Vmd::Matrix)
  end
end

# One loop iteration `dt` later: the clock, the timers, then the frame only if the loop would render one. {rendered,
# the cursor overlay's pass ran}
private def ot_tick(app : CrymbleUI::App, r : CrymbleUI::Testing::TestRenderer, m : CrymbleUI::VirtualMatrix,
                    dt : Time::Span) : {Bool, Bool}
  CrymbleUI::Clock.advance(dt)
  CrymbleUI::Widget.scheduler.run_expired_timers
  CrymbleUI::LayerRenderer.reset_frame_counters
  rendered = r.render_frame_if_needed(app)
  {rendered, rendered && CrymbleUI::LayerRenderer.rendered_layer_ids.includes?(Vod.overlay(m, "cursor").id)}
end

# The window pixel at the middle of cell `rc` where the grid paints it
private def ot_cell_px(r : CrymbleUI::Testing::TestRenderer, m : CrymbleUI::VirtualMatrix, rc : {Int32, Int32}) : UInt32
  rect = m.painted_rect(m.get_bounding_box(rc), pitch: false).not_nil!
  a = m.absolute_bounds
  r.backend.capture_region_pixels((a.x + rect.center.x).to_i, (a.y + rect.center.y).to_i, 1, 1)[0]
end

describe "the matrix overlays over time (arc 2d)" do
  after_each { CrymbleUI::Widget.focus_manager.clear_focus }

  # A change highlight on a BACKGROUND grid, no input for 3 s, woken only by the adapter's public signal. Every 100 ms
  # tick: a fade tick repaints the overlay (consecutive frames), a hold tick repaints no overlay, the end returns the
  # cell to its colour, and the loop is idle after. Pixels at several timestamps against the node-invalidating
  # rerender. The model signals whenever the drawn highlight changes - the tick the fade-in reaches full too; a digest
  # of the drawn alphas, polled each frame, repaints a frame whose alphas changed and no other (a hold tick woken by
  # another panel's caret repaints nothing).
  it "fades a change highlight in, holds it and fades it out on a background grid with no input" do
    app = OtBackgroundApp.new
    app.build_tree
    r = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
    r.settle_rendering(app)
    m = app.matrix
    CrymbleUI::Widget.focus_manager.focus(app.find("other").not_nil!)
    r.settle_rendering(app)
    m.focused?.should be_false # instrument: the grid is in the background
    rc = {6, 2}
    base = ot_cell_px(r, m, rc)
    bad = [] of String
    log = [] of String
    app.adapter.change(*rc) # the model changed (another Shape's edit): no input on this grid
    r.render_frame(app)     # the frame the change itself asks for
    checks = {3 => "fade in", 15 => "hold", 27 => "fade out", 32 => "the end"}
    40.times do |i|
      rendered, overlay = ot_tick(app, r, m, 100.milliseconds)
      t = (i + 1) * 0.1
      # the stage edges (0.5, 2.5, 3.0 s) judged by the pixels only: the tick on an edge may or may not repaint
      phase = t < 0.45 ? :fade_in : (t > 0.55 && t < 2.45 ? :hold : (t > 2.55 && t < 2.95 ? :fade_out : (t > 3.05 ? :after : :edge)))
      log << "#{t.round(1)}:#{rendered ? (overlay ? "O" : "r") : "-"}"
      case phase
      when :fade_in, :fade_out
        bad << "#{t.round(1)} s (#{phase}): no overlay repaint" unless overlay
      when :hold
        bad << "#{t.round(1)} s (hold): the overlay repainted" if overlay
      when :after
        bad << "#{t.round(1)} s (after the end): the overlay repainted" if overlay
      end
      if what = checks[i + 1]?
        n, where = Vod.node_rerender_diff(app, r)
        bad << "#{what} (#{t.round(1)} s): #{where}" if n > 0
        px = ot_cell_px(r, m, rc)
        bad << "#{what}: the cell shows no highlight" if what == "hold" && px == base
        bad << "the end: the cell is #{px.to_s(16)}, not its colour #{base.to_s(16)}" if what == "the end" && px != base
      end
    end
    app.adapter.signals.should be > 0 # instrument: the model woke the grid
    bad.should eq([] of String), "#{bad.first(4).join("; ")} (ticks, O = the overlay repainted, r = another frame: #{log.join(" ")})"
    # the loop idle afterwards: the other panel's caret (its blink is the only other timer) put away, then no frame
    CrymbleUI::Widget.focus_manager.clear_focus
    r.settle_rendering(app)
    idle = (1..5).map { ot_tick(app, r, m, 100.milliseconds)[0] }
    idle.should eq([false] * 5), "frames after the highlight ended, no input: #{idle}"
  end

  # The cursor flash's timer wakes the loop: idle before the tick, a frame on it, the flash phase drawn (the cell's
  # pixel changes and matches the node-invalidating rerender)
  it "wakes the loop on a flash tick and draws its phase" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    CrymbleUI::Widget.focus_manager.focus(m)
    m.set_cursor_from_cell({4, 4})
    fx.renderer.settle_rendering(fx.app)
    on = ot_cell_px(fx.renderer, m, {4, 4})
    woke = [] of Bool
    phases = [] of UInt32
    bad = [] of String
    woke << fx.renderer.render_frame_if_needed(fx.app) # idle
    3.times do |i|
      CrymbleUI::Clock.advance(Vod::FLASH_TICK)
      CrymbleUI::Widget.scheduler.run_expired_timers
      woke << fx.renderer.render_frame_if_needed(fx.app)
      phases << ot_cell_px(fx.renderer, m, {4, 4})
      n, where = Vod.node_rerender_diff(fx)
      bad << "tick #{i + 1}: #{where}" if n > 0
    end
    woke.should eq([false, true, true, true]), "the loop's decisions (idle, then three flash ticks): #{woke}"
    (phases[0] != on && phases[1] == on && phases[2] != on).should be_true, "the flash phases at the cell: #{on.to_s(16)} then #{phases.map(&.to_s(16))}"
    bad.should eq([] of String), bad.join("; ")
  end

  # A rebuild between two flash ticks (a DSL app: a new grid, its state carried): the next ticks still wake the loop
  # and draw their phase on the NEW grid, one toggle per tick (the old grid's timer no longer runs)
  it "keeps the flash right across a rebuild mid-flash" do
    fx = Vmd.build(Vmd.sticky)
    CrymbleUI::Widget.focus_manager.focus(fx.matrix)
    fx.matrix.set_cursor_from_cell({4, 4})
    fx.renderer.settle_rendering(fx.app)
    on = ot_cell_px(fx.renderer, fx.matrix, {4, 4})
    old = fx.matrix
    bad = [] of String
    woke = [] of Bool
    phases = [] of Bool
    CrymbleUI::Clock.advance(Vod::FLASH_TICK)
    CrymbleUI::Widget.scheduler.run_expired_timers
    fx.renderer.render_frame_if_needed(fx.app)
    fx.app.request_rebuild
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.should_not be(old) # instrument: a new grid
    fx.matrix.focused?.should be_true # instrument: the focus carried
    3.times do |i|
      CrymbleUI::Clock.advance(Vod::FLASH_TICK)
      CrymbleUI::Widget.scheduler.run_expired_timers
      woke << fx.renderer.render_frame_if_needed(fx.app)
      phases << (ot_cell_px(fx.renderer, fx.matrix, {4, 4}) == on)
      n, where = Vod.node_rerender_diff(fx)
      bad << "tick #{i + 1} after the rebuild: #{where}" if n > 0
    end
    woke.should eq([true, true, true]), "the loop's decisions on the flash ticks after the rebuild: #{woke}"
    (phases == [true, false, true] || phases == [false, true, false]).should be_true, "the flash phases after the rebuild alternate once per tick: #{phases}"
    bad.should eq([] of String), bad.join("; ")
  end

  # The overlay's primitives node read the OLD grid's drag source before the rebuild re-bound it to the new grid. A
  # write to the old grid is no change of anything on screen: it must wake no frame. No instrument that disposes the
  # overlays' pull nodes (Vod.node_rerender_diff, dispose_pull_nodes) may run before the write - a fresh node never
  # read the old grid and hides the defect (the example below does that).
  it "wakes no frame for a write to the grid a rebuild mid-drag replaced" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    a = m.absolute_bounds
    at = ->(rc : {Int32, Int32}) do
      rect = fx.matrix.painted_rect(fx.matrix.get_bounding_box(rc), pitch: false).not_nil!
      CrymbleUI::Vec2.new(a.x + rect.center.x, a.y + rect.center.y)
    end
    src = at.call({5, 4})
    fx.renderer.mouse_down(src.x, src.y)
    fx.renderer.mouse_move(src.x, src.y + 8.0)
    fx.frame
    t1 = at.call({8, 5})
    fx.renderer.mouse_move(t1.x, t1.y)
    fx.frame
    fx.app.drag_manager.dragging?.should be_true # instrument: a drag in progress
    fx.app.request_rebuild
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.should_not be(m) # instrument: a new grid
    fx.renderer.render_frame_if_needed(fx.app).should be_false # instrument: settled, no frame pending
    m.drag_source_cell = {1, 1} # the OLD grid
    fx.renderer.render_frame_if_needed(fx.app).should be_false
    fx.matrix.drag_source_cell = {1, 1} # positive control: the NEW grid's drag source is shown, so it wakes
    fx.renderer.render_frame_if_needed(fx.app).should be_true
    p = at.call({8, 5})
    fx.renderer.mouse_up(p.x, p.y)
  end

  # A rebuild in the middle of a cell drag (the decals live): the drag goes on over the NEW grid - its target decal
  # follows the pointer, the source decal stays - against the node-invalidating rerender each frame; a write to the OLD
  # grid's drag state wakes nothing
  it "keeps the drag decals right across a rebuild mid-drag" do
    fx = Vmd.build(Vmd.sticky)
    m = fx.matrix
    a = m.absolute_bounds
    at = ->(rc : {Int32, Int32}) do
      rect = fx.matrix.painted_rect(fx.matrix.get_bounding_box(rc), pitch: false).not_nil!
      CrymbleUI::Vec2.new(a.x + rect.center.x, a.y + rect.center.y)
    end
    src = at.call({5, 4})
    bad = [] of String
    fx.renderer.mouse_down(src.x, src.y)
    fx.renderer.mouse_move(src.x, src.y + 8.0)
    fx.frame
    t1 = at.call({8, 5})
    fx.renderer.mouse_move(t1.x, t1.y)
    fx.frame
    fx.app.drag_manager.dragging?.should be_true # instrument: a drag in progress
    fx.app.request_rebuild
    fx.renderer.settle_rendering(fx.app)
    fx.matrix.should_not be(m) # instrument: a new grid
    n, where = Vod.node_rerender_diff(fx)
    bad << "after the rebuild: #{where}" if n > 0
    [{9, 3}, {11, 2}].each do |rc|
      p = at.call(rc)
      fx.renderer.mouse_move(p.x, p.y)
      fx.frame
      n, where = Vod.node_rerender_diff(fx)
      bad << "over #{rc}: #{where}" if n > 0
    end
    m.drag_source_cell = {1, 1} # the OLD grid
    bad << "a write to the old grid woke the loop" if fx.renderer.render_frame_if_needed(fx.app)
    p = at.call({11, 2})
    fx.renderer.mouse_up(p.x, p.y)
    fx.renderer.settle_rendering(fx.app)
    n, where = Vod.node_rerender_diff(fx)
    bad << "after the drop: #{where}" if n > 0
    bad.should eq([] of String), bad.first(3).join("; ")
  end
end
