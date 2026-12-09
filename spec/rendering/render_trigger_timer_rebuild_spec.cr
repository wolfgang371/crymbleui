require "../spec_helper"
require "../../src/testing/test_renderer"
require "../support/window_renderer_double"

# Render-trigger completeness — the REBUILD signal (structural / timer-driven app-state change).
#
# render_trigger_completeness_spec covers the aggregate-pull axes (resize/text/scroll/theme). This file
# covers the OTHER render signal: App#needs_rebuild?. A repeating timer that changes app `state` (a live
# clock, polled data, an animation) requests a rebuild OFF the input path. The frame decision must honor
# it — the SFML main loop used to apply needs_rebuild? only `if event_count > 0`, so an idle timer-driven
# rebuild was silently dropped and deferred to the next input event (the "frozen until you move the mouse,
# then a rebuild on every move" class). The decision lives in WindowRenderer#finish_iteration, so the
# example drives WindowRenderer itself (tick), through inert platform hooks over a TestRenderBackend
# window (SpecWindowRenderer: no event ever arrives), as window_renderer_spec does.

private class TimerRebuildApp < CrymbleUI::App
  state tick : Int32 = 0

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("T", 400, 300)
    window.add_child(CrymbleUI::Text.new("tick #{@tick}"))
    window
  end
end

describe "Render-trigger completeness: timer-driven app-state rebuild" do
  it "a pending app-state rebuild (off the input path) requests a render — not silently dropped" do
    # WindowRenderer.new and #start install their scheduler, managers and app globally: the helper puts
    # back exactly what was there.
    with_spec_window_renderer(400, 300) do |renderer|
      app = TimerRebuildApp.new
      renderer.start(app)
      20.times { break unless renderer.tick } # the first frames, until the loop idles
      renderer.tick.should be_false            # quiet: nothing to do without input or a timer

      # The window as shown before the timer: the text reads "tick 0".
      before = renderer.window.get_pixels(0, 0, 400, 300)

      # What a repeating timer callback does: change app state with no input event and no other dirtiness.
      CrymbleUI::Widget.scheduler.schedule(Time::Span.zero) { app.tick = app.tick + 1 }

      # The idle iteration (no event) must honour the pending rebuild and render it...
      renderer.tick.should be_true
      # ...so the window shows the new state ("tick 1"), not the frozen "tick 0".
      after = renderer.window.get_pixels(0, 0, 400, 300)
      before.zip(after).count { |b, a| b != a }.should be > 0
    end
  end
end
