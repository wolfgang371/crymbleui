require "../spec_helper"
require "../../src/testing/driver"
require "../../src/layout/split_view"

# What a builder's `expanded(fit:)` and `split(direction)` mean on screen: a loose expanded's child keeps its natural
# width in its share, a tight one's fills it; a vertical split stacks its panes, the default one sets them side by side.

# Two equal shares of a 400 px row: a loose expanded (and `flexible`, its sugar) and a tight one, each around a button
private class FitApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("W", 600, 200) do
      vstack(spacing: 0.0) do
        hstack(spacing: 0.0, id: "fit_row") do
          expanded(fit: :loose, id: "fit_loose") { button("L", id: "fit_loose_b") { } }
          expanded(id: "fit_tight") { button("T", id: "fit_tight_b") { } }
        end
        hstack(spacing: 0.0, id: "flex_row") do
          flexible(id: "fit_flexible") { button("F", id: "fit_flexible_b") { } }
          expanded(fit: :tight, id: "fit_tight2") { button("T2", id: "fit_tight2_b") { } }
        end
      end
    end
  end
end

# A vertical split whose bottom pane is a split of the default direction
private class DirectionApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("W", 600, 400) do
      split(:vertical, id: "dir_vertical") do
        text("top", id: "dir_top")
        split(id: "dir_default") do
          text("left", id: "dir_left")
          text("right", id: "dir_right")
        end
      end
    end
  end
end

# The pixels of the composited window over `r` that differ from the window's background at its corner
private def ink_in(ui, r : CrymbleUI::Rect) : Int32
  bg = ui.renderer.backend.get_pixels(0, 0, 1, 1).first
  px = ui.renderer.backend.get_pixels(r.x.to_i, r.y.to_i, r.width.to_i, r.height.to_i)
  px.count(&.!= bg)
end

describe "expanded(fit:) in a build" do
  it "keeps a loose expanded's button at its natural width, at the start of its share; a tight one's fills its share" do
    ui = CrymbleUI::Testing::Driver.new(FitApp.new, 600, 200)
    loose = ui.find("fit_loose").viewport_bounds
    tight = ui.find("fit_tight").viewport_bounds
    loose.width.should eq tight.width # the two shares are equal: fit says nothing about the share

    loose_b = ui.find("fit_loose_b").viewport_bounds
    loose_b.x.should eq loose.x
    loose_b.width.should be < loose.width / 2 # "L" at its natural width
    ui.find("fit_tight_b").viewport_bounds.should eq tight

    # On screen: the loose share is blank right of its button, the tight one painted to its end
    blank = CrymbleUI::Rect.new(loose_b.x + loose_b.width + 2.0, loose.y + 2.0, loose.width - loose_b.width - 4.0, loose.height - 4.0)
    ink_in(ui, blank).should eq 0
    painted = CrymbleUI::Rect.new(tight.x + tight.width - 20.0, tight.y + 2.0, 18.0, tight.height - 4.0)
    ink_in(ui, painted).should be > 0
  end

  it "makes flexible loose and fit: :tight the default's fill" do
    ui = CrymbleUI::Testing::Driver.new(FitApp.new, 600, 200)
    flexible = ui.find("fit_flexible").viewport_bounds
    ui.find("fit_flexible_b").viewport_bounds.width.should be < flexible.width / 2
    ui.find("fit_tight2_b").viewport_bounds.should eq ui.find("fit_tight2").viewport_bounds
  end
end

describe "split(direction) in a build" do
  it "stacks a vertical split's panes, one below the other; the default sets them side by side" do
    ui = CrymbleUI::Testing::Driver.new(DirectionApp.new, 600, 400)
    top = ui.find("dir_top").viewport_bounds
    bottom = ui.find("dir_default").viewport_bounds
    bottom.x.should eq top.x
    bottom.y.should be >= top.y + top.height

    left = ui.find("dir_left").viewport_bounds
    right = ui.find("dir_right").viewport_bounds
    right.y.should eq left.y
    right.x.should be >= left.x + left.width
  end
end
