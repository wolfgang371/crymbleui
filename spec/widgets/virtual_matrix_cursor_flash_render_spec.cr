require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/window"
require "../../src/testing/test_renderer"
require "../../src/dsl/builder"

# Regression: a cursor-flash TOGGLE must wake the render loop.
#
# The render trigger is purely version-keyed (the dirty-walk backstop was removed), so a change
# repaints only if it moves frame_aggregate_rev. The flash is TIMER-driven — there is no input event
# to force a redraw — so its dirty-mark MUST move the aggregate. When it only did mark_needs_render
# (which moves no rev), the flash never woke the loop and the cursor repainted only when some other
# timer moved the aggregate, aliasing the 400ms blink into irregular on/off durations. Today the timer toggles the
# grid's flash phase, a Source the cursor overlay's node reads: the toggle re-derives the overlay and its enqueue marks
# the overlay layer, whose render_rev the aggregate sums.
#
# Stated on the loop's decision, not on how the overlay is marked: the first example fires the flash's own timer (the
# idle path the user hits), the second calls the PUBLIC signal a host uses for "the highlights changed" (Embrace's
# change-highlight timer) - whatever the overlay's input is (a layer mark, a tracked value it reads), each must wake
# an idle loop.
class CursorFlashRenderApp < CrymbleUI::App
  include CrymbleUI::DSL::BuilderMethods

  def build : CrymbleUI::Widget
    window("Test", 400, 300) do
      widget(CrymbleUI::VirtualMatrix.new(rows: 10, cols: 5, id: "flash_grid"))
    end
  end
end

describe "VirtualMatrix cursor-flash render trigger" do
  it "a flash toggle wakes the render loop (moves the version-keyed pull trigger)" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = CursorFlashRenderApp.new
    app.build_tree
    renderer.settle_rendering(app)

    matrix = app.find("flash_grid").as(CrymbleUI::VirtualMatrix)
    matrix.set_cursor_from_cell({1, 2}) # activate the cursor overlay + start the flash timer
    renderer.settle_rendering(app)       # drain that move and re-baseline the trigger

    # Guard against a vacuous test: the overlay layer must actually exist, else the mark below no-ops.
    matrix.@cursor_overlay_layer.should_not be_nil

    # IDLE baseline: nothing changed, the flash timer is only PENDING → the loop must not render.
    renderer.render_frame_if_needed(app).should be_false

    # Fire the repeating cursor-flash timer (a 400ms toggle) by advancing well past its wake — this
    # runs the toggle callback, the exact idle path the user hits. It MUST move the pull trigger.
    CrymbleUI::Clock.advance(CrymbleUI::VirtualMatrix::CURSOR_FLASH_MS.milliseconds)
    CrymbleUI::Widget.scheduler.run_expired_timers
    renderer.render_frame_if_needed(app).should be_true
  end

  # The fix point in isolation, with the clearest failure message.
  it "mark_cursor_overlay_dirty moves the render aggregate" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = CursorFlashRenderApp.new
    app.build_tree
    renderer.settle_rendering(app)

    matrix = app.find("flash_grid").as(CrymbleUI::VirtualMatrix)
    matrix.cursor_overlay_layer.not_nil!.in_tree?(app.root.not_nil!).should be_true # instrument: an overlay to wake
    renderer.render_frame_if_needed(app).should be_false # idle baseline (the positive control's negative)

    matrix.mark_cursor_overlay_dirty # the public signal
    renderer.render_frame_if_needed(app).should be_true
  end
end
