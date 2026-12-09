require "../spec_helper"

# Widget's counters are its integer class variables (counter_snapshot / counter_values / counter_names /
# restore_counters are generated from them). An epoch is no counter: what a measure memo is keyed by must never be
# reported as work done, nor put back by the cache validator's restore around its own render.
describe "Widget's counters" do
  it "leave the font epoch out" do
    CrymbleUI::Widget::Counters.counter_names.should_not contain("font_epoch")
  end

  it "restored, keep the font epoch where a font change moved it" do
    saved = CrymbleUI::Widget::Counters.counter_snapshot
    before = CrymbleUI::Widget.font_epoch
    CrymbleUI::Widget.font = CrymbleUI::Widget.font # the same font set again: the epoch moves
    CrymbleUI::Widget::Counters.restore_counters(saved)
    CrymbleUI::Widget.font_epoch.should eq(before &+ 1)
  end

  # ONE COPY OF EACH WIDGET COUNTER. A Crystal class variable is copied per subclass, and an instance method is
  # instantiated per subclass: a bare `@@x &+= 1` in a Widget instance method bumps the RECEIVER's class's copy, so
  # Widget's own never moved - Widget.mark_render_count read 0 whatever a Button, a Text or a VirtualMatrix marked,
  # and resize_live_perf_spec's propagation bound and FrameWorkLog's mark_render column guarded nothing. Every
  # subclass's bump must reach the one counter the readers read.
  it "counts a subclass's mark_needs_render in the one counter readers read" do
    CrymbleUI::Widget::Counters.mark_render_count = 0
    CrymbleUI::Button.new("b").mark_needs_render
    CrymbleUI::Text.new("t").mark_needs_render
    CrymbleUI::Widget::Counters.mark_render_count.should eq(2)
  end
end
