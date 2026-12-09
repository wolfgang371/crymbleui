require "../spec_helper"
require "weak_ref"

# What a widget's layout record keeps of the widgets that laid it out (its asker, the askers of its held answers) is
# bounded: a widget kept out of every tree after its parent died keeps that parent's dead ancestor chain reachable
# until it is laid out again, or disposed itself - never longer (docs/RENDERING_LAWS.md, "The layout record").

private class HarLeaf < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(30.0, 12.0))
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private HAR_LOOSE = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(200.0, 200.0))

# root { mid { parent { kept } } } laid out, `kept` taken out, the rest disposed: weak handles on root, mid, parent
@[NoInline]
private def har_dead_chain(kept : CrymbleUI::Widget) : Array(WeakRef(CrymbleUI::Widget))
  root = CrymbleUI::VStack.new
  mid = CrymbleUI::VStack.new
  parent = CrymbleUI::VStack.new
  root.add_child(mid)
  mid.add_child(parent)
  parent.add_child(kept)
  root.layout(HAR_LOOSE, CrymbleUI::Vec2.zero)
  parent.remove_child(kept)
  root.dispose_subtree
  [root, mid, parent].map { |w| WeakRef.new(w.as(CrymbleUI::Widget)) }
end

@[NoInline]
private def har_chains(kept : Array(CrymbleUI::Widget)) : Array(Array(WeakRef(CrymbleUI::Widget)))
  kept.map { |k| har_dead_chain(k) }
end

# How many of the chains' widgets are still reachable
private def har_alive(chains : Array(Array(WeakRef(CrymbleUI::Widget)))) : Int32
  5.times { GC.collect }
  chains.sum { |chain| chain.count { |r| !r.value.nil? } }
end

@[NoInline]
private def har_relayout(kept : Array(CrymbleUI::Widget)) : Nil
  kept.each do |k|
    host = CrymbleUI::VStack.new
    host.add_child(k)
    host.layout(HAR_LOOSE, CrymbleUI::Vec2.zero)
    host.remove_child(k)
  end
end

describe "a widget kept out of every tree after its parent died" do
  it "keeps the dead chain until it is laid out again (the instrument: before, every chain is reachable)" do
    kept = (0...50).map { HarLeaf.new.as(CrymbleUI::Widget) }
    chains = har_chains(kept)
    har_alive(chains).should eq(150) # the bound: one dead chain per kept-out widget
    har_relayout(kept)
    har_alive(chains).should be <= 3 # (a conservative collector may see a stale word)
  end

  it "keeps it until it is disposed itself, while still referenced" do
    kept = (0...50).map { HarLeaf.new.as(CrymbleUI::Widget) }
    chains = har_chains(kept)
    har_alive(chains).should eq(150)
    kept.each(&.dispose_subtree)
    har_alive(chains).should be <= 3
  end
end
