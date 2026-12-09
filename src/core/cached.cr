require "./stable_hash"

module CrymbleUI
  # Pull-cache core. Two orthogonal axes (see docs/REACTIVITY.md):
  #   1. dependency freshness — AUTO-CAPTURED reads (this file): a dependency is created by READING its
  #      source during a recompute, so an edge cannot be forgotten and an unread source cannot invalidate.
  #   2. spatial coherence — WHERE cached pixels live, not WHAT they depend on: no node carries a buffer position (a
  #      layer keeps its buffer's position itself, Layer#buffer_origin).
  #
  # The model is pull-on-read with dirty-propagation (SolidJS/Salsa-style): a Source bump marks its
  # dependents dirty (push the bit up); a clean node's read returns its memo with ZERO dep-walk; a dirty
  # node recomputes, RE-capturing its dependency set (so conditional deps are always current).

  # Anything exposing a monotonic version. A raw counter (Source) OR a derived node (CacheNode). A base class,
  # not a module: a node's dependency set keys by it, and one hierarchy gives its hash and == one implementation each
  # (a module's includers are a union the set's every probe dispatches over, one more case per Source type).
  abstract class VersionSource
    include StableHash # a node's dependency and dependent sets walk by creation, not address

    abstract def version : UInt64

    # Unregister `node` as a dependent of self. Called from CacheNode#dispose and from the start of every
    # CacheNode#recompute, over the node's captured deps (a Set(VersionSource)) — so every VersionSource must
    # answer it. NO-OP default: a version with no dependents to track.
    # Source and CacheNode override. Off Source#get's path: one Set delete per dep per recompute.
    def remove_dependent(node : CacheNode) : Nil
    end
  end

  # Whoever's LAYOUT read a Source (Widget: a reactive_property read while one of its size queries runs, or while its
  # perform_layout runs - docs/RENDERING_LAWS.md, "A layout input change"). A changed write tells it; a reader that left
  # its tree or died is let go. Widget's base class, so this file stays Widget-free (a class, not a module: a field of
  # it takes one word).
  abstract class LayoutReader
    # A Widget hashes by its creation serial (the frame's widget sets and hashes walk by creation, not address). Here,
    # in Widget's base, the field takes the 4 bytes after the type id; declared in Widget it lands after the fields of
    # the modules Widget includes, and every widget grows by 8 bytes (measured: instance_sizeof(Text) 512 -> 520)
    include StableHash

    # A Source this reader's size query read was written with a new value: its answers may have moved
    abstract def layout_input_changed : Nil

    # A Source this reader's perform_layout read (where it places what it lays out) was written with a new value
    abstract def placement_input_changed : Nil

    # Let go of it at the next registration: dead, or out of its tree
    abstract def layout_reader_gone? : Bool
  end

  # A Source's readers beyond the one inline (Source#@readers): the layout channel's and the placement channel's. Made
  # on the second reader or the first placement read; kept (emptied) across writes, so a Source read every frame
  # allocates nothing per write.
  class LayoutReaders
    getter layout = [] of LayoutReader
    getter placement = [] of LayoutReader
  end

  # A tracked input value. Reading it during a recompute auto-registers it as a dependency of the
  # currently-computing node; setting a *different* value bumps its version and marks dependents dirty.
  class Source(T) < VersionSource
    # The value, first after the creation serial (StableHash, in the 4 bytes after the type id), and then the channels
    # the one inline reader read it through (LAYOUT_READ | PLACEMENT_READ): a value of 4 bytes or less and the byte
    # share one word (a Source(Bool), Source(Int32) or Source(Color) is 40 bytes, one of a value of 8 bytes 48 - none
    # larger than before the serial: spec/core/stable_hash_spec.cr)
    @value : T
    @inline_reads : UInt8 = 0_u8
    @version : UInt64 = 0
    # A Hash used as a set (each key's value nil), not an Array: dependent registration must be O(1) per read — a
    # globally-read Source (theme/zoom) accumulates one dependent per widget, and an Array `includes?` dedup would make
    # every read O(dependents) (quadratic across the widget tree). Dedup is by object identity either way. Made by the
    # first tracked read, let go by a set: a Source nobody depends on holds none (most never get one). A Hash, not a
    # Set: a nilable Hash is one word (a reference), a nilable Set a struct of two - with it a Source of a value of 8
    # bytes grew 48 -> 56 bytes (spec/core/stable_hash_spec.cr). The same walk either way: Set is a Hash(T, Nil).
    @dependents : Hash(CacheNode, Nil)? = nil
    # The layout readers (LayoutReader): one reader inline - a widget's own field, read by its own measure, its own
    # perform_layout or both (@inline_reads) - else LayoutReaders. Cleared by a changed write, as the dependents are;
    # they register again on their next read.
    @readers : LayoutReader | LayoutReaders | Nil = nil

    LAYOUT_READ    = 1_u8
    PLACEMENT_READ = 2_u8

    def initialize(@value : T)
    end

    def get : T
      if cur = CacheNode.current
        cur.register_dep(self)
        CacheNode.note_dep_probe # one O(1) Set probe per registration
        (@dependents ||= Hash(CacheNode, Nil).new)[cur] = nil
      end
      @value
    end

    # Returns whether the value changed (an equal write notifies nobody). The layout readers are told after the
    # dependents (the render enqueue sees the state before the layout mark).
    def set(value : T) : Bool
      return false if value == @value
      @value = value
      @version &+= 1
      # Mark dependents dirty and let them go — they re-register on their next recompute
      if stale = @dependents
        @dependents = nil
        stale.each_key(&.mark_dirty)
      end
      notify_layout_readers
      true
    end

    # A read of this Source by `reader`'s size query: `reader` is told of the next changed write. Each registration lets
    # go of the readers that are gone (dead, or out of their tree), so a Source read by generation after generation of
    # rebuilt widgets holds the live ones only; one let go while out of its tree is told (layout_input_changed) - it
    # can no longer be told of a write, so its rejoin measures it again.
    def add_layout_reader(reader : LayoutReader) : Nil
      add(reader, LAYOUT_READ)
    end

    # A read of this Source by `reader`'s perform_layout (placement): told of the next changed write by
    # placement_input_changed
    def add_placement_reader(reader : LayoutReader) : Nil
      add(reader, PLACEMENT_READ)
    end

    # Whether `reader` is registered for this channel already (a read registers nothing new: the getter's fast path)
    @[AlwaysInline]
    def read_by?(reader : LayoutReader, placement : Bool) : Bool
      @readers.same?(reader) && @inline_reads & (placement ? PLACEMENT_READ : LAYOUT_READ) != 0
    end

    # Whether `reader`'s size query is told of the next changed write (a reader registered inline or in the list)
    def layout_reader?(reader : LayoutReader) : Bool
      case r = @readers
      when Nil           then false
      when LayoutReaders then r.layout.any?(&.same?(reader))
      else                    read_by?(reader, false)
      end
    end

    private def add(reader : LayoutReader, channel : UInt8) : Nil
      case first = @readers
      when Nil
        @readers = reader
        @inline_reads = channel
      when LayoutReaders
        add_reader(channel == LAYOUT_READ ? first.layout : first.placement, reader)
      else
        if first.same?(reader)
          @inline_reads |= channel
        elsif first.layout_reader_gone? && @inline_reads == channel
          first.layout_input_changed
          @readers = reader
        else
          list = LayoutReaders.new
          list.layout << first if @inline_reads & LAYOUT_READ != 0
          list.placement << first if @inline_reads & PLACEMENT_READ != 0
          @readers = list
          add_reader(channel == LAYOUT_READ ? list.layout : list.placement, reader)
        end
      end
    end

    private def add_reader(list : Array(LayoutReader), reader : LayoutReader) : Nil
      return if list.any?(&.same?(reader))
      list.reject! { |r| r.layout_reader_gone?.tap { |gone| r.layout_input_changed if gone } }
      list << reader
    end

    # Observability: how many readers this Source would tell (either channel)
    def layout_reader_count : Int32
      case r = @readers
      when Nil           then 0
      when LayoutReaders then r.layout.size + r.placement.size
      else                    1
      end
    end

    private def notify_layout_readers : Nil
      case r = @readers
      when Nil
      when LayoutReaders
        tell(r.layout, &.layout_input_changed)
        tell(r.placement, &.placement_input_changed)
      else
        reads = @inline_reads
        @readers = nil
        @inline_reads = 0_u8
        r.layout_input_changed if reads & LAYOUT_READ != 0
        r.placement_input_changed if reads & PLACEMENT_READ != 0
      end
    end

    # Each reader registered now told and let go (they register again on their next read); one registering while told
    # stays
    private def tell(list : Array(LayoutReader), & : LayoutReader ->) : Nil
      n = list.size
      return if n == 0
      n.times { |i| yield list[i] }
      list.delete_at(0, n)
    end

    # Drop a dependent that is disposed or recomputing (CacheNode#dispose / #recompute). Between `set`s this is
    # the ONLY thing that shrinks @dependents — the fix for immortal global Sources (theme/zoom) that would
    # otherwise pin every rebuilt widget's node forever (they're `set` only on a theme/zoom toggle) - and for a
    # Source a node stopped reading, which would otherwise still mark it dirty.
    def remove_dependent(node : CacheNode) : Nil
      @dependents.try(&.delete(node))
    end

    # Observability: the leak shows as @dependents growing per rebuild; the fix keeps it steady.
    def dependent_count : Int32
      @dependents.try(&.size) || 0
    end

    def version : UInt64
      @version
    end
  end

  # Base for memoized derived nodes. Holds the shared dependency/dirty/version machinery; a subclass (Cached) says
  # how its value is computed. Non-generic so the capture
  # stack and back-edges can hold heterogeneous nodes.
  abstract class CacheNode < VersionSource

    # The node currently recomputing (the auto-capture target). The render loop is single-threaded, so a
    # class variable is the capture context; recompute pushes/pops it.
    @@current : CacheNode? = nil

    def self.current : CacheNode?
      @@current
    end

    # Write through an explicit CacheNode class method (not a bare `@@current = …` in an inherited
    # method) — a bare assignment from a Cached(T) subclass method targets the SUBCLASS's
    # copy of the class var, which Source would never read.
    def self.current=(node : CacheNode?) : CacheNode?
      @@current = node
    end

    # Every version token is drawn from this one process-wide epoch: unique across nodes and generations (a widget's
    # node re-minted after release_own never shows a token the old one showed), monotonic per node. A class method,
    # for the same subclass-copy reason as current=.
    @@epoch : UInt64 = 0

    def self.next_epoch : UInt64
      @@epoch &+= 1
    end

    # Perf instrument: counts dep-fold iterations so a spec can assert zero dep-walk on an unchanged read.
    class_property fold_iterations : Int32 = 0

    # Explicit class-method increment — a bare `@@fold_iterations += 1` from a subclass method would hit
    # the subclass's copy, not the one the instrument reads.
    def self.note_fold : Nil
      @@fold_iterations &+= 1
    end

    # Perf instrument: counts dependent/dep membership-probe steps so a spec can witness
    # that registering a dependency is O(1) per read (a `Set`), not O(n) (the old `Array#includes?` scan
    # — quadratic for a globally-read Source like theme/zoom that one widget-node per widget reads).
    class_property dep_probe_iterations : Int32 = 0

    def self.note_dep_probe : Nil
      @@dep_probe_iterations &+= 1
    end

    # Deferred enqueue list: an on_dirty fired while a recompute is in flight
    # (CacheNode.current != nil — the forbidden mutate-during-render anti-pattern) is queued here and
    # fired when the OUTERMOST recompute completes, so an enqueue never re-enters a compute.
    @@pending = [] of -> Nil

    def self.defer(callback : -> Nil) : Nil
      @@pending << callback
    end

    def self.drain_pending : Nil
      return if @@pending.empty?
      batch = @@pending
      @@pending = [] of -> Nil
      batch.each(&.call)
    end

    @deps = Set(VersionSource).new
    # (made on the first dependent: most nodes - a widget's primitives - have none)
    @dependents : Set(CacheNode)? = nil
    # The FOLD (local_rev + the deps' versions) is the node's internal staleness signal; the exposed version is a
    # TOKEN that moves with it: a fold that moved, and every recompute (its dep set may differ, and a different set
    # can sum the same), take a new token from the epoch. 0 means "never computed, never seen stale".
    @last_fold : UInt64 = 0
    @version : UInt64 = 0
    @local_rev : UInt64 = 0
    # Two independent staleness bits so the render-trigger aggregate can read node versions CHEAPLY:
    # reading version() only re-FOLDS (sum of cheap dep revs) — it never recomputes the value. The
    # expensive value recompute is deferred to get(). Both start true (never computed).
    @version_stale : Bool = true
    @value_stale : Bool = true

    # The node-driven enqueue hook: fired ONCE on the clean→stale edge, set by the
    # owning widget to mark its layer for a pass. Generic `-> Nil` so
    # cached.cr stays Widget-free.
    @on_dirty : (-> Nil)? = nil

    def on_dirty=(callback : (-> Nil)?) : Nil
      @on_dirty = callback
    end

    # Whether this node's last compute read a POSITION (Widget#absolute_bounds, Widget#layer_clip) - itself or
    # through a node it read: its value depends on where its widget sits, not only on the Sources it read. Captured
    # as a dependency is, and re-captured by each recompute. A position read outside any compute is not seen.
    getter? reads_position : Bool = false

    # A position was read: the node computing now, if any, depends on where its widget sits
    def self.note_position_read : Nil
      CacheNode.current.try(&.reads_position!)
    end

    protected def reads_position! : Nil
      @reads_position = true
    end

    # Called by a dependency's getter while this node is recomputing (forward edge, for the fold).
    def register_dep(dep : VersionSource) : Nil
      CacheNode.note_dep_probe # one O(1) Set probe per registration
      @deps.add(dep)
    end

    # Signal an INTRINSIC change — one not expressed as a tracked Source the node reads (e.g. a widget's
    # content/layout change). Bumps the node's own rev - which moves its fold, so its next version read takes a
    # token - and marks it dirty (recompute on next read), propagating to dependents.
    def touch : Nil
      @local_rev &+= 1
      mark_dirty
    end

    # Mark stale and propagate up to my own dependents. The version bit is always re-set (so a later
    # version() re-folds); the value bit + propagation fire once per clean→stale transition.
    def mark_dirty : Nil
      @version_stale = true
      return if @value_stale
      @value_stale = true
      fire_on_dirty
      if stale = @dependents
        @dependents = nil
        stale.each(&.mark_dirty)
      end
    end

    # Fire the enqueue hook — but DEFER if a recompute is in flight (current != nil), so an on_dirty
    # triggered mid-compute fires after the outermost recompute, never re-entrantly.
    private def fire_on_dirty : Nil
      cb = @on_dirty
      return unless cb
      if CacheNode.current
        CacheNode.defer(cb)
      else
        cb.call
      end
    end

    # My version token (see @last_fold). CHEAP: a clean node returns it (O(1), zero dep-walk); a stale node only
    # RE-FOLDS (no value recompute) and takes a new token if the fold moved.
    def version : UInt64
      if @version_stale
        fold = fold_version
        @version = CacheNode.next_epoch if fold != @last_fold
        @last_fold = fold
        @version_stale = false
      end
      @version
    end

    # Has a fresh memoized value (computed and not since invalidated)? False before the first get and
    # after any touch / dep change, until the next get recomputes.
    def valid? : Bool
      !@value_stale
    end

    # Drop a dependent node that is disposed or recomputing (node→node back-edge; mirrors Source#remove_dependent).
    def remove_dependent(node : CacheNode) : Nil
      @dependents.try &.delete(node)
    end

    def dependent_count : Int32
      @dependents.try(&.size) || 0
    end

    # Sever this node from the reactive graph: unregister it from every source/node it read (so an
    # immortal global Source stops pinning it) and drop the enqueue hook (releasing its captured
    # widget). Called on the DISCARDED widget tree in App#rebuild, on a dropped overlay, and on a grid cell
    # that left (Widget#release_own) - which may be shown again: get_primitives then lazily mints a FRESH
    # node, so a disposed node is never used again. Idempotent: a second call finds @deps already empty.
    def dispose : Nil
      @deps.each(&.remove_dependent(self))
      @deps.clear
      @on_dirty = nil
    end

    # Register me with the node reading me (nested fold), if any.
    protected def track : Nil
      if cur = CacheNode.current
        cur.register_dep(self)
        CacheNode.note_dep_probe # one O(1) Set probe per registration
        (@dependents ||= Set(CacheNode).new).add(cur)
      end
    end

    # Recompute the value under the capture context (re-capturing deps), then fold the NEW dep set and take a token.
    # It first leaves every dep it read last time: a dep this compute does not read again must not reach it (a
    # spurious recompute and wake) nor hold it; one it reads again re-registers on the read.
    protected def recompute : Nil
      @deps.each(&.remove_dependent(self))
      @deps.clear
      @reads_position = false
      prev = CacheNode.current
      CacheNode.current = self
      begin
        compute_value
      ensure
        CacheNode.current = prev
      end
      @last_fold = fold_version
      @version = CacheNode.next_epoch
      @version_stale = false
      @value_stale = false
      CacheNode.drain_pending if prev.nil? # outermost recompute done → fire any deferred enqueues
    end

    private def fold_version : UInt64
      v = @local_rev
      @deps.each do |dep|
        CacheNode.note_fold
        v &+= dep.version
      end
      v
    end

    # Subclass hook: recompute and store the value (reads its sources, which auto-register).
    protected abstract def compute_value : Nil
  end

  # A memoized derived value, pulled on read, recomputed iff a dep moved (its fold); its version is a token that
  # moves with every recompute. The dependency set is discovered by READING sources inside the compute block.
  class Cached(T) < CacheNode
    @value : T?

    def initialize(&@compute : -> T)
    end

    def get : T
      track
      recompute if @value_stale
      CacheNode.note_position_read if @reads_position # what it read, its reader read
      @value.as(T)
    end

    protected def compute_value : Nil
      @value = @compute.call
    end
  end
end
