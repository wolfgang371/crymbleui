require "../spec_helper"
require "../../src/testing/test_renderer"

# A view's scroll offset is a compositing input: its layout lays the content out at the origin and reads no offset,
# so a scroll write lays nothing out - the composite, the visibility and the bar show it - and a range change shows
# the offset clamped where it is read, with no write back

private def ci_view(rows = 60)
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TestApp.new
  window = CrymbleUI::Window.new("Test", 400, 300)
  sv = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
  column = CrymbleUI::VStack.new(spacing: 0.0)
  rows.times { |i| column.add_child(CrymbleUI::Button.new("Row #{i}") { }) }
  sv.set_content(column)
  window.add_child(sv)
  app.root_widget = window
  renderer.settle_rendering(app)
  {renderer, app, sv, column}
end

describe "a scroll view's offset (a compositing input)" do
  it "is read by no layout of the view" do
    _, _, sv, _ = ci_view
    sv.@scroll_offset.read_by?(sv, true).should be_false
    sv.@scroll_offset.read_by?(sv, false).should be_false
  end

  it "written through its setter, lays nothing out and shows at once" do
    renderer, app, sv, _ = ci_view
    layouts = CrymbleUI::Widget::Counters.full_layouts
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 120.0)
    sv.content_layer.not_nil!.scroll_offset.should eq(CrymbleUI::Vec2.new(0.0, 120.0))
    renderer.settle_rendering(app)
    (CrymbleUI::Widget::Counters.full_layouts - layouts).should eq(0)
    sv.scroll_offset.should eq(CrymbleUI::Vec2.new(0.0, 120.0))
  end

  it "shows clamped to a range its content shrank to, without a scroll write" do
    renderer, app, sv, column = ci_view
    sv.scroll_offset = CrymbleUI::Vec2.new(0.0, 100_000.0)
    bottom = sv.scroll_offset
    bottom.y.should be > 0.0
    40.times { column.remove_child(column.children.last) }
    renderer.settle_rendering(app)
    shrunk = sv.scroll_offset
    shrunk.y.should be < bottom.y
    sv.content_layer.not_nil!.scroll_offset.should eq(shrunk)
    shrunk.y.should eq(column.bounds.height - sv.content_layer.not_nil!.bounds.height)
  end

  it "keeps a revealed widget in view at once, and the next layout keeps it there" do
    renderer, app, sv, column = ci_view
    target = column.children[50]
    sv.reveal(target)
    revealed = sv.scroll_offset
    revealed.y.should be > 0.0
    sv.content_layer.not_nil!.scroll_offset.should eq(revealed)
    renderer.settle_rendering(app)
    sv.scroll_offset.should eq(revealed)
  end
end
