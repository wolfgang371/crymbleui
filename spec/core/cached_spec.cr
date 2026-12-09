require "spec"
require "../../src/core/cached"

# The Cached(T) / VersionSource / Source core with AUTO-CAPTURE.
#
# Make-or-break: does fully-auto-capture work cleanly in Crystal? A dependency is created by READING
# its source during recompute (read-interception), so:
#   - it cannot be FORGOTTEN (positive: reading X means X invalidates me), and
#   - an unread source does NOT invalidate me (NEGATIVE: the load-bearing proof this is real
#     auto-capture, not @deps-by-hand — and that there is no over-capture either).
# Performance (Coder gate, load-bearing): an unchanged node does ZERO dep-walk on read — the version
# fold is memoized via dirty-propagation, not re-summed every frame.

describe "Cached / Source (auto-capture core)" do
  it "memoizes: recomputes only when a read dependency moves" do
    x = CrymbleUI::Source(Int32).new(1)
    runs = 0
    n = CrymbleUI::Cached(Int32).new { runs += 1; x.get * 10 }

    n.get.should eq 10
    runs.should eq 1
    n.get.should eq 10 # memo — no recompute
    runs.should eq 1

    x.set(2)
    n.get.should eq 20 # x moved → recompute
    runs.should eq 2

    x.set(2) # same value → no version move
    n.get.should eq 20
    runs.should eq 2
  end

  it "auto-captures the POSITIVE edge: reading a source registers the dependency (no hand-declared @deps)" do
    theme = CrymbleUI::Source(Int32).new(0)
    runs = 0
    n = CrymbleUI::Cached(Int32).new { runs += 1; theme.get }

    n.get
    runs.should eq 1
    theme.set(1)
    n.get.should eq 1
    runs.should eq 2 # invalidated purely because recompute READ theme
  end

  it "auto-capture NEGATIVE: a source NOT read does not invalidate (forgetting impossible, over-capture impossible)" do
    x = CrymbleUI::Source(Int32).new(1)
    y = CrymbleUI::Source(Int32).new(1)
    runs = 0
    n = CrymbleUI::Cached(Int32).new { runs += 1; x.get } # reads x, never y

    n.get
    runs.should eq 1
    y.set(99) # y is unrelated — n never read it
    n.get
    runs.should eq 1 # NOT invalidated by y
  end

  it "re-captures CONDITIONAL deps each recompute" do
    flag = CrymbleUI::Source(Bool).new(false)
    y = CrymbleUI::Source(Int32).new(0)
    runs = 0
    n = CrymbleUI::Cached(Int32).new { runs += 1; flag.get ? y.get : -1 }

    n.get.should eq -1
    runs.should eq 1
    y.set(5) # flag false → y was NOT read → not a dependency
    n.get.should eq -1
    runs.should eq 1
    flag.set(true) # flip → recompute now READS y, capturing it
    n.get.should eq 5
    runs.should eq 2
    y.set(6) # y is now a dependency
    n.get.should eq 6
    runs.should eq 3
  end

  # A dep the last compute no longer read must not reach the node: it would mark it dirty (a spurious recompute, and an
  # on_dirty that wakes a frame for a change the node does not read) and hold on to it.
  it "drops a Source the last recompute no longer read: it neither counts the node nor reaches it" do
    flag = CrymbleUI::Source(Bool).new(true)
    y = CrymbleUI::Source(Int32).new(0)
    runs = 0
    n = CrymbleUI::Cached(Int32).new { runs += 1; flag.get ? y.get : -1 }
    n.get.should eq 0
    y.dependent_count.should eq 1 # instrument: y was read and counts the node
    flag.set(false)
    n.get.should eq -1 # this compute read flag only
    runs.should eq 2
    y.dependent_count.should eq 0 # no write to y yet: set would empty its set either way

    fires = 0
    n.on_dirty = -> { fires += 1; nil }
    y.set(5)
    n.valid?.should be_true
    fires.should eq 0 # no wake
    n.get
    runs.should eq 2 # no recompute
  end

  it "drops a node the last recompute no longer read: its change does not reach the reader" do
    flag = CrymbleUI::Source(Bool).new(true)
    inner = CrymbleUI::Cached(Int32).new { 7 }
    outer = CrymbleUI::Cached(Int32).new { flag.get ? inner.get : -1 }
    outer.get.should eq 7
    inner.dependent_count.should eq 1 # instrument: outer read inner
    flag.set(false)
    outer.get.should eq -1
    inner.dependent_count.should eq 0

    fires = 0
    outer.on_dirty = -> { fires += 1; nil }
    inner.touch
    outer.valid?.should be_true
    fires.should eq 0
  end

  it "folds NESTED Cached nodes (a node reading a node)" do
    x = CrymbleUI::Source(Int32).new(1)
    inner_runs = 0
    outer_runs = 0
    inner = CrymbleUI::Cached(Int32).new { inner_runs += 1; x.get * 2 }
    outer = CrymbleUI::Cached(Int32).new { outer_runs += 1; inner.get + 1 }

    outer.get.should eq 3
    inner_runs.should eq 1
    outer_runs.should eq 1
    outer.get.should eq 3 # both memoized
    inner_runs.should eq 1
    outer_runs.should eq 1

    x.set(10) # x → inner (20) → outer (21), propagated up
    outer.get.should eq 21
    inner_runs.should eq 2
    outer_runs.should eq 2
  end

  it "version() reflects a dep change WITHOUT recomputing the value (cheap aggregate fold)" do
    # The render-trigger aggregate folds node versions every frame; reading a version must NOT run the
    # compute (e.g. to_primitives). Value recompute is deferred to get().
    x = CrymbleUI::Source(Int32).new(1)
    runs = 0
    node = CrymbleUI::Cached(Int32).new { runs += 1; x.get }
    node.get
    runs.should eq 1
    v0 = node.version

    x.set(2)
    node.version.should_not eq v0 # version reflects the change...
    runs.should eq 1              # ...WITHOUT recomputing the value
    node.get.should eq 2          # value recomputed only on get
    runs.should eq 2
  end

  it "does ZERO dep-walk on an unchanged read (memoized version fold)" do
    x = CrymbleUI::Source(Int32).new(1)
    n = CrymbleUI::Cached(Int32).new { x.get }
    n.get # prime

    CrymbleUI::CacheNode.fold_iterations = 0
    5.times do
      n.get
      n.version
    end
    CrymbleUI::CacheNode.fold_iterations.should eq 0 # clean → no dep iteration at all

    x.set(2)
    n.get # now it must fold (one recompute)
    CrymbleUI::CacheNode.fold_iterations.should be > 0
  end

  it "registers a dependency in O(1) per read — a globally-read Source stays linear, not quadratic" do
    # The garbling-proofing win makes globals (theme/zoom) Sources that EVERY widget-node reads. With an
    # Array @dependents, each read's `includes?` dedup scans the whole list → O(N²) across N distinct
    # reader nodes (N = widget count, thousands in a matrix). A Set keeps each registration O(1). The
    # dep-probe instrument counts membership scan steps; this asserts the total stays O(N).
    source = CrymbleUI::Source(Int32).new(0)
    n = 150
    CrymbleUI::CacheNode.dep_probe_iterations = 0
    n.times do
      node = CrymbleUI::Cached(Int32).new { source.get } # each fresh node reads the one global Source
      node.get                                           # recompute registers node as a dependent
    end
    # Linear: ~O(N). The Array path is N(N-1)/2 ≈ 11_175 for N=150 — far past this non-brittle bound.
    CrymbleUI::CacheNode.dep_probe_iterations.should be <= 4 * n
  end

  it "touch() bumps the node's OWN version and forces recompute, independent of deps" do
    # A widget's content/layout change isn't a Source it reads — it's an intrinsic change the widget
    # signals. touch() must move the node's version (so consumers/aggregates see it) AND recompute.
    x = CrymbleUI::Source(Int32).new(1)
    runs = 0
    node = CrymbleUI::Cached(Int32).new { runs += 1; x.get }

    node.get
    runs.should eq 1
    v0 = node.version
    node.touch # intrinsic change, no dep moved
    node.get
    runs.should eq 2 # recomputed
    node.version.should_not eq v0 # version moved → consumers observe it
  end

  it "touch propagates to dependents (a touched child invalidates its parent)" do
    child = CrymbleUI::Cached(Int32).new { 1 }
    parent_runs = 0
    parent = CrymbleUI::Cached(Int32).new { parent_runs += 1; child.get + 1 }

    parent.get
    parent_runs.should eq 1
    child.touch
    parent.get
    parent_runs.should eq 2 # child's intrinsic change propagated up
  end

  it "fires on_dirty exactly once per clean→stale transition (the node-driven layer-enqueue hook)" do
    # A node going value-stale must enqueue its owning widget into the layer dirty index. The
    # generic hook is on_dirty, fired once on the clean→stale edge (re-enqueueing an already-dirty node
    # is wasted — it's already in the set).
    x = CrymbleUI::Source(Int32).new(1)
    node = CrymbleUI::Cached(Int32).new { x.get }
    fires = 0
    node.on_dirty = -> { fires += 1; nil }

    node.get # prime → clean
    fires.should eq 0
    x.set(2) # clean → stale: fires
    fires.should eq 1
    x.set(3) # already stale (not yet recomputed) → no new transition
    fires.should eq 1
    node.get # recompute → clean again
    x.set(4) # clean → stale: fires again
    fires.should eq 2
  end

  it "fires on_dirty on an intrinsic touch() too (content/layout change, not a dep)" do
    node = CrymbleUI::Cached(Int32).new { 1 }
    fires = 0
    node.on_dirty = -> { fires += 1; nil }
    node.get
    node.touch
    fires.should eq 1
  end

  it "DEFERS an on_dirty fired mid-recompute until the recompute completes (no re-entrant enqueue)" do
    # Safety rail: if a Source is set DURING another node's recompute (the forbidden 'mutate while
    # rendering' anti-pattern), the enqueue must not re-enter mid-compute — it fires after.
    sink = CrymbleUI::Source(Int32).new(0)
    log = [] of String
    watcher = CrymbleUI::Cached(Int32).new { sink.get }
    watcher.on_dirty = -> { log << "enqueue"; nil }
    watcher.get # prime → clean

    driver = CrymbleUI::Cached(Int32).new do
      log << "compute-start"
      sink.set(1) # marks watcher dirty mid-recompute → must DEFER
      log << "compute-end"
      42
    end
    driver.get
    log.should eq ["compute-start", "compute-end", "enqueue"] # fired AFTER the compute, not between
  end
end

# A node's version is a CHANGE TOKEN its consumers compare across recomputes (a damage record, a slot, the frame
# aggregate): it must move whenever the value may have changed and never return to an earlier token. A version that
# is the SUM of the current deps' versions fails that: a recompute that reads another dep set can land on the same
# sum (measured: a focus border left on screen, focus_scope_spec under -Dcache_validation).
# flag picks the dep: a (moved twice) or b (moved once) - fold before: flag 0 + a 2 = 2, after: flag 1 + b 1 = 2
private def coinciding : {CrymbleUI::Source(Bool), CrymbleUI::Cached(Int32)}
  flag = CrymbleUI::Source(Bool).new(false)
  a = CrymbleUI::Source(Int32).new(0)
  b = CrymbleUI::Source(Int32).new(0)
  a.set(1)
  a.set(2)
  b.set(1)
  {flag, CrymbleUI::Cached(Int32).new { flag.get ? b.get * 100 : a.get }}
end

describe "a node's version token" do
  it "moves when a recompute reads another dep set whose versions sum the same" do # RED: the sum repeats
    flag, n = coinciding
    n.get.should eq 2
    before = n.version
    flag.set(true)
    n.get.should eq 100 # instrument: the value changed
    n.version.should_not eq before
  end

  it "never returns to an earlier token, read stale in between or not" do # RED: read stale it moves, then falls back
    flag, n = coinciding
    n.get
    first = n.version
    flag.set(true)
    stale = n.version # before the recompute
    n.get
    after = n.version
    stale.should be >= first
    after.should be >= stale
    after.should_not eq first
  end

  it "moves a node reading it, too (the token propagates through a fold)" do # RED: the inner stays, so the outer does
    flag, inner = coinciding
    outer = CrymbleUI::Cached(Int32).new { inner.get + 1 }
    outer.get.should eq 3
    before = outer.version
    flag.set(true)
    outer.get.should eq 101 # instrument
    outer.version.should_not eq before
  end

  it "is unique across nodes: a node minted later never shows a token an earlier one showed" do # RED: both start at their sums
    x = CrymbleUI::Source(Int32).new(0)
    first = CrymbleUI::Cached(Int32).new { x.get }
    first.get
    seen = first.version
    second = CrymbleUI::Cached(Int32).new { x.get } # a widget's re-minted node after release_own
    second.get
    second.version.should be > seen
  end

  it "shows no token 0 once computed (0 is \"never computed\")" do
    n = CrymbleUI::Cached(Int32).new { 1 }
    n.get
    n.version.should_not eq 0
  end

  it "takes no token on a clean read, and one per change (guard)" do
    x = CrymbleUI::Source(Int32).new(0)
    n = CrymbleUI::Cached(Int32).new { x.get }
    n.get
    v = n.version
    n.version.should eq v
    n.get
    n.version.should eq v
    x.set(1)
    n.get
    n.version.should_not eq v
  end
end
