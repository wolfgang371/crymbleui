require "../spec_helper"
require "../../src/input/focus_navigator"

# Helper to create a focusable test widget with specific bounds
class FocusableTestWidget < CrymbleUI::Widget
  def initialize(id : String, x : Float64, y : Float64, width : Float64 = 100.0, height : Float64 = 30.0)
    super(id: id)
    @bounds = CrymbleUI::Rect.new(x, y, width, height)
  end

  def focusable? : Bool
    true
  end

  def absolute_bounds : CrymbleUI::Rect
    @bounds
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(@bounds.width, @bounds.height)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position.x, position.y, @bounds.width, @bounds.height)
  end
end

describe CrymbleUI::FocusNavigator do
  describe "#find_neighbor" do
    it "finds widget directly below" do
      navigator = CrymbleUI::FocusNavigator.new

      # Vertical layout: top, middle, bottom
      top = FocusableTestWidget.new("top", 100.0, 50.0)
      middle = FocusableTestWidget.new("middle", 100.0, 100.0)
      bottom = FocusableTestWidget.new("bottom", 100.0, 150.0)
      candidates = [top, middle, bottom]

      result = navigator.find_neighbor(top, candidates, :down)
      result.should eq(middle)
    end

    it "finds widget directly above" do
      navigator = CrymbleUI::FocusNavigator.new

      top = FocusableTestWidget.new("top", 100.0, 50.0)
      middle = FocusableTestWidget.new("middle", 100.0, 100.0)
      bottom = FocusableTestWidget.new("bottom", 100.0, 150.0)
      candidates = [top, middle, bottom]

      result = navigator.find_neighbor(bottom, candidates, :up)
      result.should eq(middle)
    end

    it "finds widget directly to the right" do
      navigator = CrymbleUI::FocusNavigator.new

      # Horizontal layout: left, center, right
      left = FocusableTestWidget.new("left", 50.0, 100.0)
      center = FocusableTestWidget.new("center", 160.0, 100.0)
      right = FocusableTestWidget.new("right", 270.0, 100.0)
      candidates = [left, center, right]

      result = navigator.find_neighbor(left, candidates, :right)
      result.should eq(center)
    end

    it "finds widget directly to the left" do
      navigator = CrymbleUI::FocusNavigator.new

      left = FocusableTestWidget.new("left", 50.0, 100.0)
      center = FocusableTestWidget.new("center", 160.0, 100.0)
      right = FocusableTestWidget.new("right", 270.0, 100.0)
      candidates = [left, center, right]

      result = navigator.find_neighbor(right, candidates, :left)
      result.should eq(center)
    end

    it "prefers aligned widgets over closer unaligned ones" do
      navigator = CrymbleUI::FocusNavigator.new

      # Current widget at center
      current = FocusableTestWidget.new("current", 100.0, 100.0)
      # Aligned below (same X column) but further
      aligned = FocusableTestWidget.new("aligned", 100.0, 200.0)
      # Closer but off to the side
      closer_unaligned = FocusableTestWidget.new("closer", 200.0, 130.0)
      candidates = [current, aligned, closer_unaligned]

      result = navigator.find_neighbor(current, candidates, :down)
      result.should eq(aligned)
    end

    it "returns nil when no widget in direction" do
      navigator = CrymbleUI::FocusNavigator.new

      top = FocusableTestWidget.new("top", 100.0, 50.0)
      candidates = [top]

      result = navigator.find_neighbor(top, candidates, :up)
      result.should be_nil
    end

    it "excludes current widget from candidates" do
      navigator = CrymbleUI::FocusNavigator.new

      only_widget = FocusableTestWidget.new("only", 100.0, 100.0)
      candidates = [only_widget]

      result = navigator.find_neighbor(only_widget, candidates, :down)
      result.should be_nil
    end

    it "handles grid layout navigation (2x2)" do
      navigator = CrymbleUI::FocusNavigator.new

      # 2x2 grid:
      # [top_left]  [top_right]
      # [bot_left]  [bot_right]
      top_left = FocusableTestWidget.new("tl", 50.0, 50.0)
      top_right = FocusableTestWidget.new("tr", 200.0, 50.0)
      bot_left = FocusableTestWidget.new("bl", 50.0, 150.0)
      bot_right = FocusableTestWidget.new("br", 200.0, 150.0)
      candidates = [top_left, top_right, bot_left, bot_right]

      # From top_left, down should go to bot_left (same column)
      navigator.find_neighbor(top_left, candidates, :down).should eq(bot_left)
      # From top_left, right should go to top_right (same row)
      navigator.find_neighbor(top_left, candidates, :right).should eq(top_right)
      # From bot_right, up should go to top_right
      navigator.find_neighbor(bot_right, candidates, :up).should eq(top_right)
      # From bot_right, left should go to bot_left
      navigator.find_neighbor(bot_right, candidates, :left).should eq(bot_left)
    end

    it "handles overlapping widgets on secondary axis" do
      navigator = CrymbleUI::FocusNavigator.new

      # Widget A is wide, widgets B and C overlap with it horizontally
      # A: x=0, width=300 (spans full width)
      # B: x=0, width=100 (left side)
      # C: x=200, width=100 (right side)
      wide = FocusableTestWidget.new("wide", 0.0, 50.0, 300.0, 30.0)
      left = FocusableTestWidget.new("left", 0.0, 100.0, 100.0, 30.0)
      right = FocusableTestWidget.new("right", 200.0, 100.0, 100.0, 30.0)
      candidates = [wide, left, right]

      # From wide, down should prefer left (overlaps and is to the left)
      result = navigator.find_neighbor(wide, candidates, :down)
      # Both overlap with wide, but left has smaller X offset from wide's center
      # Wide center is at x=150, left center is at x=50, right center is at x=250
      # left is closer to wide's center
      result.should eq(left)
    end
  end

  # The same layouts for each arrow, turned to face it: a widget is placed by its centre's offset AHEAD of the current
  # one (along the arrow) and ASIDE of it (across), and by its length along and across. The current widget is
  # 30 along by 100 across, centred on (500, 500). Every coordinate is exact in binary, so each score is too.
  describe "#find_neighbor, for each arrow" do
    {% for arrow in [{:up, true, -1.0}, {:down, true, 1.0}, {:left, false, -1.0}, {:right, false, 1.0}] %}
      describe {{ arrow[0].id.stringify }} do
        place = ->(id : String, ahead : Float64, aside : Float64, along : Float64, across : Float64) do
          vertical = {{ arrow[1] }}
          sign = {{ arrow[2] }}
          cx, cy = vertical ? {500.0 + aside, 500.0 + sign * ahead} : {500.0 + sign * ahead, 500.0 + aside}
          w, h = vertical ? {across, along} : {along, across}
          FocusableTestWidget.new(id, cx - w / 2.0, cy - h / 2.0, w, h)
        end
        current = place.call("current", 0.0, 0.0, 30.0, 100.0)

        it "takes a nearer diagonal over a farther aligned one when its offset costs less than the distance it saves" do
          aligned = place.call("aligned", 100.0, 0.0, 30.0, 100.0)
          diagonal = place.call("diagonal", 50.0, 80.0, 30.0, 100.0) # 50 + 80 * 0.1 = 58 < 100
          CrymbleUI::FocusNavigator.new.find_neighbor(current, [current, aligned, diagonal], {{ arrow[0] }}).should eq(diagonal)
        end

        it "takes the farther aligned one when the diagonal's offset costs more than the distance it saves" do
          aligned = place.call("aligned", 100.0, 0.0, 30.0, 100.0)
          diagonal = place.call("diagonal", 95.0, 80.0, 30.0, 100.0) # 95 + 80 * 0.1 = 103 > 100
          CrymbleUI::FocusNavigator.new.find_neighbor(current, [current, diagonal, aligned], {{ arrow[0] }}).should eq(aligned)
        end

        it "never takes a widget that only touches the current one's side, on either side" do
          far = place.call("far", 400.0, 0.0, 30.0, 100.0)
          touch_low = place.call("touch_low", 20.0, -100.0, 30.0, 100.0)  # its far edge is the current one's near edge
          touch_high = place.call("touch_high", 20.0, 100.0, 30.0, 100.0) # its near edge is the current one's far edge
          navigator = CrymbleUI::FocusNavigator.new
          navigator.find_neighbor(current, [current, touch_low], {{ arrow[0] }}).should be_nil
          navigator.find_neighbor(current, [current, touch_high], {{ arrow[0] }}).should be_nil
          navigator.find_neighbor(current, [current, touch_low, touch_high, far], {{ arrow[0] }}).should eq(far)
        end

        it "takes a widget that overlaps the current one's side by a pixel, on either side" do
          navigator = CrymbleUI::FocusNavigator.new
          low = place.call("low", 20.0, -99.0, 30.0, 100.0)
          high = place.call("high", 20.0, 99.0, 30.0, 100.0)
          navigator.find_neighbor(current, [current, low], {{ arrow[0] }}).should eq(low)
          navigator.find_neighbor(current, [current, high], {{ arrow[0] }}).should eq(high)
        end

        it "needs the centre more than DIRECTION_THRESHOLD ahead: exactly 1 px is not ahead, 1.5 px is, behind never" do
          navigator = CrymbleUI::FocusNavigator.new
          at_threshold = place.call("at", 1.0, 0.0, 30.0, 100.0)
          past_threshold = place.call("past", 1.5, 0.0, 30.0, 100.0)
          behind = place.call("behind", -100.0, 0.0, 30.0, 100.0)
          navigator.find_neighbor(current, [current, at_threshold], {{ arrow[0] }}).should be_nil
          navigator.find_neighbor(current, [current, behind], {{ arrow[0] }}).should be_nil
          navigator.find_neighbor(current, [current, behind, at_threshold, past_threshold], {{ arrow[0] }}).should eq(past_threshold)
        end

        it "breaks a tie of equal scores by candidate order: the first one wins" do
          navigator = CrymbleUI::FocusNavigator.new
          low = place.call("low", 100.0, -20.0, 30.0, 100.0)  # 100 + 20 * 0.1
          high = place.call("high", 100.0, 20.0, 30.0, 100.0) # the same score
          navigator.find_neighbor(current, [current, low, high], {{ arrow[0] }}).should eq(low)
          navigator.find_neighbor(current, [current, high, low], {{ arrow[0] }}).should eq(high)
        end
      end
    {% end %}
  end
end
