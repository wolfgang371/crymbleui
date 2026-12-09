require "../spec_helper"
require "../../src/testing/test_renderer"

# The test backend's two opt-in TEXT logs: text_log, every text draw as {text, size} (a public surface: dependents arm
# it with `[] of {String, Float64}`), and text_draws, the richer {backend, text, position, size}. Either can be armed
# without the other; both off (nil) by default, and then paint_text pays one load and one branch.

private class TextLogApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Text log", 400, 300) do
      vstack do
        text("Alpha", id: "a")
        text("Beta", id: "b")
      end
    end
  end
end

private def tl_render : Nil
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = TextLogApp.new
  app.build_tree
  renderer.settle_rendering(app)
end

private def tl_disarm : Nil
  CrymbleUI::Testing::TestRenderBackend.text_log = nil
  CrymbleUI::Testing::TestRenderBackend.text_draws = nil
end

describe "TestRenderBackend.text_log" do
  it "is armed with `[] of {String, Float64}` (its type on main) and records each text draw as {text, size}" do
    log = [] of {String, Float64}
    (CrymbleUI::Testing::TestRenderBackend.text_log = log).should be(log)
    begin
      CrymbleUI::Testing::TestRenderBackend.text_log.not_nil!.should be(log)
      CrymbleUI::Testing::TestRenderBackend.text_draws.should be_nil # the other log stays off
      tl_render
      texts = log.map(&.[0])
      texts.should contain("Alpha")
      texts.should contain("Beta")
      log.each { |(_, size)| size.should be > 0.0 }
    ensure
      tl_disarm
    end
  end

  it "text_draws alone records {backend, text, position, size} and leaves text_log nil" do
    draws = [] of CrymbleUI::Testing::TestRenderBackend::TextDraw
    (CrymbleUI::Testing::TestRenderBackend.text_draws = draws).should be(draws)
    begin
      CrymbleUI::Testing::TestRenderBackend.text_log.should be_nil
      tl_render
      draws.map(&.[1]).should contain("Alpha")
      draws.each { |(backend, _, _, size)| backend.should be_a(CrymbleUI::Testing::TestRenderBackend); size.should be > 0.0 }
      CrymbleUI::Testing::TestRenderBackend.text_log.should be_nil
    ensure
      tl_disarm
    end
  end

  it "both armed record the same draws, in the same order" do
    log = [] of {String, Float64}
    draws = [] of CrymbleUI::Testing::TestRenderBackend::TextDraw
    CrymbleUI::Testing::TestRenderBackend.text_log = log
    CrymbleUI::Testing::TestRenderBackend.text_draws = draws
    begin
      tl_render
      log.should_not be_empty
      draws.map { |(_, text, _, size)| {text, size} }.should eq(log)
    ensure
      tl_disarm
    end
  end

  it "disarming one keeps the other recording; disarming both leaves both nil and records nothing" do
    log = [] of {String, Float64}
    draws = [] of CrymbleUI::Testing::TestRenderBackend::TextDraw
    CrymbleUI::Testing::TestRenderBackend.text_log = log
    CrymbleUI::Testing::TestRenderBackend.text_draws = draws
    begin
      CrymbleUI::Testing::TestRenderBackend.text_log = nil
      CrymbleUI::Testing::TestRenderBackend.text_draws.not_nil!.should be(draws)
      tl_render
      draws.should_not be_empty
      CrymbleUI::Testing::TestRenderBackend.text_draws = nil
      CrymbleUI::Testing::TestRenderBackend.text_log.should be_nil
      CrymbleUI::Testing::TestRenderBackend.text_draws.should be_nil
      before = draws.size
      tl_render
      draws.size.should eq(before)
      log.should be_empty
    ensure
      tl_disarm
    end
  end
end
