require "../spec_helper"
require "../../src/core/stable_hash"

# The scorecard's CPU rows are exact (tolerance 0), so what a frame costs must not depend on where the allocator put
# its objects. A Set or Hash keyed by a node, widget or layer walks its buckets by the keys' hashes: an address hash
# made the same work cost more or less after an inert allocation (tools/scorecard.sh --layout-noise). These objects
# hash by when they were made: the same creations hash the same, wherever they lie. A Hash's walk is a function of its
# keys' hashes and its operations, so equal hashes are equal walks.

private alias Made = CrymbleUI::Source(Int32) | CrymbleUI::Cached(Int32) | CrymbleUI::Text | CrymbleUI::Layer

# One run of creations: a Source, a node reading it, a widget, a layer (made in this order, kept alive by the caller)
private def make_run : Array(Made)
  source = CrymbleUI::Source(Int32).new(1)
  node = CrymbleUI::Cached(Int32).new { source.get + 1 }
  node.get
  text = CrymbleUI::Text.new("x")
  layer = CrymbleUI::Layer.new("stable_hash_spec", CrymbleUI::Rect.zero)
  [source, node, text, layer] of Made
end

private def drop_run(run : Array(Made)) : Nil
  run.each { |object| object.as?(CrymbleUI::Layer).try(&.unregister) }
end

# What an address hash would give: Reference#hash, the address mixed
private def address_hash(object : Reference) : UInt64
  Crystal::Hasher.new.reference(object).result
end

# A DSL app: every build makes its widgets anew, and keeps each build's (alive, to compare their hashes)
private class StableHashBuildsApp < CrymbleUI::App
  getter builds = [] of Array(CrymbleUI::Widget)

  def build : CrymbleUI::Widget
    label = CrymbleUI::Text.new("label")
    window = CrymbleUI::Window.new("stable_hash_spec", 200, 100).tap { |w| w.add_child(label) }
    @builds << [window, label] of CrymbleUI::Widget
    window
  end
end

describe CrymbleUI::StableHash do
  it "hashes a node, a widget and a layer by when it was made, not where: the run again, after an inert allocation, hashes the same" do
    start = CrymbleUI::StableHash.last
    first = make_run
    pad = Array.new(16) { |i| Bytes.new(48 + 16 * i) } # inert: read by nothing, only the heap's shape differs
    after = CrymbleUI::StableHash.last
    CrymbleUI::StableHash.last = start
    again = make_run
    CrymbleUI::StableHash.last = after
    pad.size.should eq(16)

    again.map(&.hash).should eq(first.map(&.hash))
    first.zip(again) { |a, b| a.same?(b).should be_false } # two objects each, both alive: two addresses
    first.each { |object| object.hash.should_not eq(address_hash(object)) }
  ensure
    first.try { |run| drop_run(run) }
    again.try { |run| drop_run(run) }
  end

  it "keeps equality identity: two live objects that share a hash are not equal, and a set tells them apart" do
    start = CrymbleUI::StableHash.last
    first = make_run
    after = CrymbleUI::StableHash.last
    CrymbleUI::StableHash.last = start
    again = make_run
    CrymbleUI::StableHash.last = after

    first.zip(again) do |a, b|
      a.hash.should eq(b.hash)
      (a == b).should be_false
      (a == a).should be_true
    end
    set = Set(Made).new(first)
    again.none? { |object| set.includes?(object) }.should be_true
    first.all? { |object| set.includes?(object) }.should be_true
  ensure
    first.try { |run| drop_run(run) }
    again.try { |run| drop_run(run) }
  end

  it "spreads 100,000 nodes made in turn over a set's buckets: no two hash alike, no pathological bucket" do
    nodes = Array.new(100_000) { CrymbleUI::Cached(Int32).new { 0 } }
    nodes.map(&.hash).uniq.size.should eq(100_000)
    # the bucket a Hash of 2^17 indices puts each in: the low bits of the 32 it keeps (stdlib Hash#fit_in_indices)
    loads = nodes.map { |node| node.hash.to_u32! & ((1_u32 << 17) - 1) }.tally
    loads.size.should be > 65_000 # random keys fill ~69,900 of 131,072
    loads.values.max.should be <= 12
    Set(CrymbleUI::CacheNode).new(nodes).size.should eq(100_000)
  end

  # One counter for the process, never restarted: a rebuild that set it back would hand the new tree the serials of
  # objects still alive (the old tree until reconcile ends, the immortal Sources), and every set holding both would
  # walk one bucket chain for each pair. Short of a wrap (2^32 creations) no two objects alive at once share a serial.
  it "never restarts the serials: three builds of an app, alive at once, hash apart" do
    app = StableHashBuildsApp.new
    app.build_tree
    2.times { app.rebuild }
    widgets = app.builds.flatten
    widgets.size.should eq(6)
    widgets.map(&.hash).uniq.size.should eq(6)
    before = CrymbleUI::StableHash.last
    app.rebuild
    CrymbleUI::StableHash.last.should be > before # the rebuild's creations came after, never from the start again
  end

  # The serial takes the 4 bytes after the type id, where they were free: no object grows by it. A Source of a value of
  # 8 bytes was 48 bytes before the serial (2026-12-06) and stays 48 - the collector hands out 16-byte granules, so 8
  # bytes more is 16 more for each of the ~93,000 such Sources a rebuild makes (+1.49 MB a rebuild row)
  it "costs no bytes: a Source of a value of 8 bytes is as large as before the serial" do
    instance_sizeof(CrymbleUI::Source(Float64)).should eq(48)
    instance_sizeof(CrymbleUI::Source(UInt64)).should eq(48)
    instance_sizeof(CrymbleUI::Source(String)).should eq(48)
    instance_sizeof(CrymbleUI::Source(Int32)).should be <= 48 # 48 before the serial
    instance_sizeof(CrymbleUI::Source(Bool)).should be <= 48
  end
end
