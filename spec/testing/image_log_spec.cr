require "../spec_helper"
require "../../src/testing/test_renderer"

# The test backend's opt-in IMAGE LOG, beside its text log: every image draw as the backend receives it - the source's
# key, the destination rect, the tint. Headless paints no image, so this is what a spec reads to tell two images apart.
# Off (nil) by default.

private IL_RED  = CrymbleUI::Color.new(255, 0, 0, 255)
private IL_BLUE = CrymbleUI::Color.new(0, 0, 255, 128)

private class ImageLogApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Image log", 400, 300) do
      vstack do
        image("image_log_a.png", id: "a", tint: IL_RED, width: 40.0, height: 30.0)
        image("image_log_b.png", id: "b", tint: IL_BLUE, width: 20.0, height: 10.0)
      end
    end
  end
end

# Two embedded sources under ONE key, with different bytes (3 bytes each: 1 2 3 and 1 2 4)
private class ImageLogBytesApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("Image log bytes", 400, 300) do
      vstack do
        image(CrymbleUI::ImageSource.new("image_log_same", Bytes[1, 2, 3]), id: "a", width: 40.0, height: 30.0)
        image(CrymbleUI::ImageSource.new("image_log_same", Bytes[1, 2, 4]), id: "b", width: 40.0, height: 30.0)
      end
    end
  end
end

private def il_render(app : CrymbleUI::App = ImageLogApp.new) : Nil
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app.build_tree
  renderer.settle_rendering(app)
end

describe "TestRenderBackend.image_log" do
  it "records each image draw: its source's key, its destination rect and its tint - two images told apart" do
    CrymbleUI::Testing::TestRenderBackend.image_log = [] of {String, CrymbleUI::Rect, CrymbleUI::Color}
    begin
      il_render
      log = CrymbleUI::Testing::TestRenderBackend.image_log.not_nil!
      a = log.select { |(key, _, _)| key == "image_log_a.png" }
      b = log.select { |(key, _, _)| key == "image_log_b.png" }
      a.size.should eq(1)
      b.size.should eq(1)
      _, a_rect, a_tint = a.first
      _, b_rect, b_tint = b.first
      a_tint.should eq(IL_RED)
      b_tint.should eq(IL_BLUE)
      {a_rect.width, a_rect.height}.should eq({40.0, 30.0})
      {b_rect.width, b_rect.height}.should eq({20.0, 10.0})
      b_rect.y.should be >= a_rect.y + a_rect.height # stacked below the first
    ensure
      CrymbleUI::Testing::TestRenderBackend.image_log = nil
    end
  end

  # The entry's first field is the source's identity: its key alone for a disk path (as above), and for embedded bytes
  # the key with their size and FNV-1a 64 digest (deterministic on every platform), so one key over other bytes differs
  it "tells two embedded sources under one key apart by their bytes: size and FNV-1a digest beside the key" do
    CrymbleUI::Testing::TestRenderBackend.image_log = [] of {String, CrymbleUI::Rect, CrymbleUI::Color}
    begin
      il_render(ImageLogBytesApp.new)
      log = CrymbleUI::Testing::TestRenderBackend.image_log.not_nil!
      log.map(&.[0]).should eq(["image_log_same (3 bytes, fnv1a64 d0aa6218672cf5ab)",
                                "image_log_same (3 bytes, fnv1a64 d0aa6718672cfe2a)"])
    ensure
      CrymbleUI::Testing::TestRenderBackend.image_log = nil
    end
  end

  it "records nothing while off (the default)" do
    CrymbleUI::Testing::TestRenderBackend.image_log.should be_nil
    il_render
    CrymbleUI::Testing::TestRenderBackend.image_log.should be_nil
  end
end
