require "../spec_helper"
require "../../src/testing/test_renderer"

# `background_color:` on the two block `checkbox` builders (checked: and state:), as the `bind:` overload already
# takes it: the colour fills the checkbox's box, and without it the checkbox paints no background (the default).

private CB_BG = CrymbleUI::Color.new(200, 30, 40, 255)

private class CheckboxBackgroundApp < CrymbleUI::App
  def initialize(@bg : CrymbleUI::Color?)
    super()
  end

  def build : CrymbleUI::Widget
    window("Checkbox background", 400, 300) do
      vstack do
        if bg = @bg
          checkbox("Accept", checked: false, id: "bool", background_color: bg) { }
          checkbox("All", state: CrymbleUI::CheckState::Indeterminate, id: "tri", background_color: bg) { }
        else
          checkbox("Accept", checked: false, id: "bool") { }
          checkbox("All", state: CrymbleUI::CheckState::Indeterminate, id: "tri") { }
        end
      end
    end
  end
end

# The top row of the checkbox, in its middle: above the box (centred, at least 2 px below the top) and the label
private def cb_top_pixel(renderer : CrymbleUI::Testing::TestRenderer, cb : CrymbleUI::Widget) : CrymbleUI::Color?
  b = cb.absolute_bounds
  renderer.backend.get_pixel((b.x + b.width / 2.0).to_i, b.y.ceil.to_i)
end

# A pixel of the window beside the checkbox, on the same row: what shows where no checkbox paints
private def cb_beside_pixel(renderer : CrymbleUI::Testing::TestRenderer, cb : CrymbleUI::Widget) : CrymbleUI::Color?
  b = cb.absolute_bounds
  renderer.backend.get_pixel((b.x + b.width).ceil.to_i + 5, b.y.ceil.to_i)
end

describe "checkbox(background_color:) on the checked: and state: builders" do
  it "paints the colour behind both checkboxes" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = CheckboxBackgroundApp.new(CB_BG)
    app.build_tree
    renderer.settle_rendering(app)

    {"bool", "tri"}.each do |id|
      cb = app.find(id).not_nil!.as(CrymbleUI::Checkbox)
      cb.background_color.should eq(CB_BG)
      cb_top_pixel(renderer, cb).should eq(CB_BG)
    end
  end

  it "paints no background by default: the checkbox's top row shows what lies beside it" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = CheckboxBackgroundApp.new(nil)
    app.build_tree
    renderer.settle_rendering(app)

    {"bool", "tri"}.each do |id|
      cb = app.find(id).not_nil!.as(CrymbleUI::Checkbox)
      cb.background_color.should be_nil
      beside = cb_beside_pixel(renderer, cb)
      beside.should_not eq(CB_BG)
      cb_top_pixel(renderer, cb).should eq(beside)
    end
  end
end
