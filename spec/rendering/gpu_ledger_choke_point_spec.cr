require "../spec_helper"

# ONE GPU LEDGER, COUNTED AT THE ONE CHOKE POINT EVERY BACKEND PASSES (GpuWork). Each backend once bumped the ledger by
# hand in each of its draw methods, two ledgers side by side, and the backends had drifted: a headless draw_image
# counted nothing while SFML's counted a draw, and the web backend counted no display, surface or readback at all. Now
# RenderBackend defines every public op once - it counts the op, then hands it to the backend's protected paint_* - so
# a backend cannot count otherwise, and no backend file touches the ledger.

private def ledger : Hash(String, Int64)
  CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
end

describe "the GPU ledger's choke point" do
  it "counts a headless draw_image as SFML submits it: one sprite of the image's box" do
    b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: false)
    before = ledger
    b.draw_image(embed_image("tutorials/crystal_logo.png"), CrymbleUI::Rect.new(10.0, 10.0, 20.0, 5.0), CrymbleUI::Color.new(255, 255, 255, 255))
    after = ledger
    {after["draw_calls"] &- before["draw_calls"], after["vertices"] &- before["vertices"],
     after["fill_px"] &- before["fill_px"]}.should eq({1, 4, 100})
  end

  # An image production cannot read draws nothing there (CrSFMLBackend, WebBackend: no texture, no sprite), so it
  # counts nothing on any backend - headless too, which paints no image but must not report one SFML never submits
  it "counts no sprite for an image no backend can read" do
    b = CrymbleUI::Testing::TestRenderBackend.fixture(100, 100, pixels: false)
    before = ledger
    b.draw_image(CrymbleUI::ImageSource.new("no/such/image.png"), CrymbleUI::Rect.new(10.0, 10.0, 20.0, 5.0), CrymbleUI::Color.new(255, 255, 255, 255))
    (ledger["draw_calls"] - before["draw_calls"]).should eq(0)
  end

  # A window is no surface: making one, and replacing it on a resize, counts no surface and no first clear
  it "counts no surface for a window" do
    before = ledger
    renderer = CrymbleUI::Testing::TestRenderer.new(80, 60)
    CrymbleUI::Testing::TestRenderBackend.window(40, 30).dispose
    renderer.resize(100, 70)
    after = ledger
    {after["surfaces_created"] - before["surfaces_created"], after["surfaces_released"] - before["surfaces_released"],
     after["clear_px"] - before["clear_px"]}.should eq({0, 0, 0})
  end

  it "is the only place the ledger is counted: no other src file bumps GpuWork" do
    allowed = {"src/rendering/render_backend.cr", "src/rendering/gpu_work.cr", "src/core/counter_set.cr"}
    hand = src_glob("src/**/*.cr").reject { |path| allowed.includes?(path) || path.starts_with?("src/testing/scorecard") }.flat_map do |path|
      File.read_lines(path).each_with_index.compact_map do |line, i|
        "#{path}:#{i + 1}: #{line.strip}" if line.sub(/#.*/, "").includes?("GpuWork.")
      end.to_a
    end
    hand.should be_empty, "the ledger is counted by RenderBackend's public ops only - counted by hand at:\n  " + hand.join("\n  ")
  end
end
