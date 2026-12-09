require "../spec_helper"
require "../../src/testing/test_render_backend"

# TestRenderBackend must count blit calls so a "exactly n blits" claim is falsifiable (blit_count.should eq n).
describe CrymbleUI::Testing::TestRenderBackend do
  it "counts blit calls and resets them" do
    src = CrymbleUI::Testing::TestRenderBackend.fixture(10, 10)
    dst = CrymbleUI::Testing::TestRenderBackend.fixture(20, 20)

    dst.blit_count.should eq 0

    dst.blit(src, 0, 0)
    dst.blit(src, 5, 5)
    dst.blit_count.should eq 2

    dst.reset_counters
    dst.blit_count.should eq 0
  end
end
