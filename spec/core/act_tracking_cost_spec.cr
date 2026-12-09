require "../spec_helper"
require "../../src/testing/perf_counters"

# WHAT A WIDGET'S ACT CHAIN COSTS A BUILD: nothing. Whether a widget acts (Widget#acts?) reads its whole chain, and a
# render that asks captures each link's tracked state - but that state is made by the first such read, not by every
# widget a build makes: a rebuild makes thousands of widgets that no render asks (a 21,845-widget build paid 112
# bytes a widget for a Source and its dependents set before, +4.9 MB and +2 % instructions a rebuild - the
# scorecard's rebuild scenarios). The bytes are this thread's own (PerfCounters' gc_bytes: exactly what it asked
# the GC for).

private class AtLeaf < CrymbleUI::Widget
  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(10.0, 2.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position.x, position.y, 10.0, 2.0)
  end
end

private def at_bytes(counters, &) : Int64
  counters.measure { yield }.gc_bytes
end

describe "a widget's act chain" do
  it "a Source nobody read allocates only itself; its dependents are made by the first tracked read" do
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      source = nil
      made = at_bytes(counters) { source = CrymbleUI::Source(UInt64).new(0_u64) }
      set = at_bytes(counters) { source.not_nil!.set(1_u64) }
      node = CrymbleUI::Cached(UInt64).new { source.not_nil!.get }
      node.get
      source.not_nil!.dependent_count.should eq(1) # the instrument: the read was tracked
      node.mark_dirty                              # (so the set below measures the Source alone, not the node's own)
      read_then_set = at_bytes(counters) { source.not_nil!.set(2_u64) }
      counters.close
      made.should eq(instance_sizeof(CrymbleUI::Source(UInt64)))
      set.should eq(0)
      read_then_set.should eq(0) # the dependents let go, none made for nobody
      source.not_nil!.dependent_count.should eq(0)
    end
  end

  it "costs a widget nothing until a render reads it: made, it is the object and its own two lists; moved, nothing" do
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      leaf = nil
      made = at_bytes(counters) { leaf = AtLeaf.new }
      a = CrymbleUI::VStack.new(spacing: 0.0)
      b = CrymbleUI::VStack.new(spacing: 0.0)
      a.add_child(AtLeaf.new); b.add_child(AtLeaf.new) # each list's buffer made
      a.remove_child(a.children.first); b.remove_child(b.children.first)
      moved = at_bytes(counters) do
        a.add_child(leaf.not_nil!)
        a.remove_child(leaf.not_nil!)
        b.add_child(leaf.not_nil!)
        b.enabled = false
        b.enabled = true
      end
      counters.close
      # the object, its children list and its user data - nothing for its act chain
      made.should eq(instance_sizeof(AtLeaf) + instance_sizeof(Array(CrymbleUI::Widget)) + instance_sizeof(Hash(Symbol, String)))
      moved.should eq(0)
      # and no word more a widget for it: a build makes every one (cfb0e3b6, before the act chain: 384 bytes; the
      # derived layout channel's per-widget record since - its asker, its last place, its serial, its held answers and
      # eight flags - is 48 more)
      instance_sizeof(CrymbleUI::Widget).should be <= 384 + 48
    end
  end
end
