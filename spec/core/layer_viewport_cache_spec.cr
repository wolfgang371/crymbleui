require "../spec_helper"
require "../../src/core/layer"

describe "Layer viewport_cache buffer support" do
  describe "#scroll_offset" do
    it "defaults to zero" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 100, 100))
      layer.scroll_offset.should eq(CrymbleUI::Vec2.zero)
    end

    it "can be set and read" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 100, 100))
      layer.scroll_offset = CrymbleUI::Vec2.new(50.0, 75.0)
      layer.scroll_offset.x.should eq(50.0)
      layer.scroll_offset.y.should eq(75.0)
    end
  end

  describe "#viewport_cache" do
    it "defaults to false" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 100, 100))
      layer.viewport_cache.should be_false
    end

    it "can be enabled" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 100, 100))
      layer.viewport_cache = true
      layer.viewport_cache.should be_true
    end
  end

  describe "cache extent for pre-rendering" do
    it "can set and get cache_extent" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 200, 200))
      layer.cache_extent = 50.0
      layer.cache_extent.should eq(50.0)
    end

    it "defaults cache_extent to reasonable value" do
      layer = CrymbleUI::Layer.new("test", CrymbleUI::Rect.new(0, 0, 200, 200))
      # Default like Flutter's 250px or some reasonable buffer
      layer.cache_extent.should be >= 0.0
    end
  end
end
