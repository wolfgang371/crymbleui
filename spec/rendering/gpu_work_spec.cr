require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# THE GPU LEDGER (GpuWork): what a frame hands to the GPU, counted at the backend boundary - the same in the headless
# backend as in SFML's, so the GPU cost of a change is asserted here, deterministically, and an SFML run reports the
# same numbers. Counts, not times (what they exclude: how long the GPU takes for each).

private class GpuCard < CrymbleUI::VStack
  reactive_property lit : Bool = false

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    color = lit ? CrymbleUI::Color.new(120, 200, 250, 255) : CrymbleUI::Color.new(240, 200, 60, 255)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
  end
end

private class GpuApp < CrymbleUI::App
  getter cards = [] of GpuCard

  def build : CrymbleUI::Widget
    @cards.clear
    window("Gpu", 500, 400) do
      window_panel("P", 10.0, 10.0, 460.0, 360.0, id: "panel") do
        vstack(spacing: 4.0) do
          6.times do |i|
            c = GpuCard.new(padding: 4.0)
            3.times { |j| c.add_child(CrymbleUI::Text.new("c#{i} l#{j}")) }
            @cards << c
            widget(c)
          end
        end
      end
    end
  end
end

private def gpu_frame(renderer, app) : Hash(String, Int64)
  CrymbleUI::GpuWork.reset
  renderer.render_frame(app)
  CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
end

describe CrymbleUI::GpuWork do
  it "counts nothing on a frame that renders nothing, and no readback on a repaint" do
    renderer = CrymbleUI::Testing::TestRenderer.new(500, 400)
    app = GpuApp.new
    app.build_tree
    renderer.settle_rendering(app)

    idle = gpu_frame(renderer, app)
    app.cards[2].lit = true
    hover = gpu_frame(renderer, app)
    puts "\n[gpu] hover of a card with 3 Texts: #{CrymbleUI::GpuWork.summary}"

    # nothing made, released or read back on the idle frame (its draws are the window's clear and the composite)
    {idle["surfaces_created"], idle["surfaces_released"], idle["readbacks"]}.should eq({0, 0, 0})
    hover["fill_px"].should be > idle["fill_px"] # instrument: the repaint drew, beyond the idle composite
    hover["readbacks"].should eq 0               # and read nothing back to the CPU
  end
end
