module CrymbleUI
  # THE LAYOUT INPUT CHANNEL (docs/RENDERING_LAWS.md, "A layout input change"). What a widget's measure reads is its
  # layout input: a reactive_property getter called while a query of it runs (measure, a min_intrinsic query, a
  # natural width) registers the widget answering as a reader of that field's Source, and a changed write tells it.
  # Every perform_layout takes its size from `measure`, so what its plan reads is read there. Nothing is declared
  # per field.
  #
  # The answers a widget gave are HELD on it with who asked (the asker: the widget computing when the question was
  # asked) and what the answer backs (a kept plan of the asker, its held answer, its layout). A told widget asks those
  # questions again; an asker whose answer moved re-lays out, after asking its own held questions again - up the
  # askers, not the parents. Its own layout is redone at the constraints and the place it was last given, unless it
  # laid out no other widget and its size there did not move: then its layout is its size.
  abstract class Widget

    # The questions one widget asks another about its size
    enum Query : UInt8
      Measure      # measure(arg)
      MinWidth     # min_intrinsic_width(arg.max_height)
      MinHeight    # min_intrinsic_height(arg.max_width)
      NaturalWidth # natural_width (arg unused)
    end

    # One answer this widget gave: the question and its argument (a min query's extent rides in the constraints, its
    # answer in the width), who asked, the token of what the answer backs for the asker (`backs?`), this answer's own
    # token (what the asker's questions while computing it back). Made when first held, updated in place. (A zoom
    # needs no epoch here: its pass plans and lays out anew, so what an older answer backed is let go.)
    class HeldAnswer
      getter query : Query
      # What it was computed at (Widget#answer_stamp): the memo's key (beside the query); here, in the padding
      property stamp : UInt64
      getter arg : BoxConstraints
      property answer : Size
      getter asker : Widget
      getter backing : UInt64
      property serial : UInt64
      # The next answer the widget holds (a list through the answers: no array to allocate, grow or mark)
      property next_held : HeldAnswer? = nil

      # Made over for a new question, in place of one whose backing is gone (its asker planned again, or left): a
      # re-plan allocates nothing
      def renew(@query : Query, @arg : BoxConstraints, @answer : Size, @asker : Widget, @backing : UInt64,
                @serial : UInt64, @stamp : UInt64) : Nil
      end

      # Free for a new answer: what it backed is gone (its asker planned again, or died) - never asked again. (A plan
      # being computed backs what it asked already: Widget.computing_under.)
      def renewable? : Bool
        !@asker.backs?(@backing)
      end

      def initialize(@query, @arg, @answer, @asker, @backing, @serial, @stamp)
      end

      def asks?(query : Query, arg : BoxConstraints, asker : Widget, backing : UInt64) : Bool
        @query == query && @asker.same?(asker) && @backing == backing && @arg == arg
      end
    end

    # What computes now (LayoutFrame), one value: the innermost widget computing - in a query or a layout: the asker
    # of any question or layout it makes; the widget answering a query or laying out, whom a reactive read registers -
    # as a layout reader inside a query, as a placement reader inside its perform_layout (`reading_placement?`); and
    # the token the questions asked now back (a held answer's, a kept plan's or a layout's serial; 0: nothing). A
    # computation saves the frame and restores it whole. State, not counters: kept in LayoutContext, outside the
    # class variables Widget's counter snapshot reads and restores.
    def self.frame : LayoutFrame
      LayoutContext.frame
    end

    def self.frame=(frame : LayoutFrame) : LayoutFrame
      LayoutContext.frame = frame
    end

    def self.computing : Widget?
      LayoutContext.frame.computing
    end

    def self.reading : Widget?
      LayoutContext.frame.reading
    end

    def self.reading_placement? : Bool
      LayoutContext.frame.placement
    end

    def self.backing : UInt64
      LayoutContext.frame.backing
    end

    # The layout calls in progress (the outermost one ends with the flush of the told widgets below it)

    def self.layout_depth : Int32
      LayoutContext.layout_depth
    end

    def self.layout_depth=(depth : Int32) : Int32
      LayoutContext.layout_depth = depth
    end
    class_property? flushing : Bool = false
    # Set when the flush laid out anything (App#prepare_layout reads it)
    class_property? flush_laid_out : Bool = false
    # Counts every layout in place (settle_own_layout), a wrapping version: the hover's derivation compares it
    # (App#follow_pointer_hover) - a layout that only places (a panel moved by app code) moves no size
    class_property relayout_version : UInt64 = 0_u64
    # Counts every change of a scroll a hit test reads, outside a layout - a wrapping version the hover's derivation
    # compares (App#follow_pointer_hover). Bumped where that scroll is written, an equal write not: a ScrollView's
    # offset as it reads it (ScrollView#show_scroll: its content's hit test and paint shift read it), a grid's painted
    # scroll (VirtualMatrix#show_scroll: its cell mapping reads it). Not a layer's composited offset: a ScrollView's
    # serve after a layout (show_layout) only echoes the offset the layout moved, which relayout_version counted.
    class_property scroll_version : UInt64 = 0_u64
    # The told widgets not yet settled
    class_getter pending_layouts = [] of Widget

    # A token unique in the process (held answers, kept plans, layouts)
    def self.next_serial : UInt64
      LayoutContext.serial &+= 1
    end

    # The answers it holds for others, linked (HeldAnswer#next_held)
    @held : HeldAnswer? = nil
    # Who laid this widget out last (nil: the App, or a caller outside any computation), and where
    @layout_asker : Widget? = nil
    @last_position : Vec2 = Vec2.zero
    @layout_serial : UInt64 = 0_u64
    # Whether the call that laid it out last reads its size (false: a layered child or an overlay, which places
    # itself in what it is given - Flutter's parentUsesSize, per call): a size that moved re-lays that one out
    @parent_uses_size = true
    # (the flags together: one word)
    # Whether its last full layout laid out another widget (its layout is then more than its size)
    @laid_out_others = true
    @layout_pending = false
    @layout_released = false
    # Whether it was ever laid out (in_laid_out_tree?), and whether a read went unregistered before: its first layout
    # then moves its revision, so a plan it kept is planned again - and reads, registered
    @layout_entered = false
    @unregistered_reads = false
    # Told through the layout channel (its answers may have moved: the flush asks them again), and through the
    # placement channel (its perform_layout read what moved: the flush lays it out, whatever its size)
    @layout_told = false
    @placement_told = false

    # Whether it was ever laid out (its layout record exists): before that, nothing it paints is in a layer
    def laid_out? : Bool
      @layout_entered
    end

    # Its first layout: from here on it is in a layout tree
    protected def enter_layout : Nil
      return if @layout_entered
      @layout_entered = true
      @layout_rev &+= 1 if @unregistered_reads
      @unregistered_reads = false
    end

    # ---- the queries ----

    # The answer to `query` from `compute` (the hook), in this widget's own query context, held with its asker
    # THE ANSWER MEMO: an answer held at this widget's current revision and epochs (answer_stamp) answers the same
    # question again without computing it - every input of a measure is reactive or moves the revision (the premise
    # KeptPlans rests on), so it cannot have moved. A new asker's answer then takes the held one's token: what the
    # computation asked backs both.
    protected def answer_query(query : Query, arg : BoxConstraints, & : -> Size) : Size
      outer = Widget.frame
      asker = outer.computing
      # asked from outside any computation (an app, a probe): the writes not yet flushed reach their askers first, so
      # what this answers from - a memo, a kept plan - is at its revision
      Widget.reach_askers(self) if asker.nil? && !Widget.pending_layouts.empty?
      outer_backing = outer.backing
      held_for = asker && !asker.same?(self) ? asker : nil
      held = held_for ? find_held(query, arg, held_for, outer_backing) : nil
      stamp = answer_stamp
      # (never in its own frame: its layout stands on what that measure asks - backed by the layout, not by an
      # answer held for another asker, which may let it go)
      memo = if asker.same?(self)
               nil
             elsif held && held.stamp == stamp
               held
             else
               find_memo(query, arg, stamp)
             end
      if memo
        answer = memo.answer
        serial = memo.serial
      else
        serial = held ? held.serial : (held_for ? Widget.next_serial : outer_backing)
        Widget.frame = LayoutFrame.new(self, self, false, serial)
        begin
          answer = Widget.computing_under(serial) { yield }
        ensure
          Widget.frame = outer
        end
      end
      if held
        held.answer = answer
        held.stamp = stamp
        held.serial = serial
      elsif held_for
        # (the memo's own answer first, when what it backed is gone: the same question - so a question asked next
        # still finds its own)
        if stale = (memo if memo && memo.renewable?) || renewable_held
          stale.renew(query, arg, answer, held_for, outer_backing, serial, stamp)
        else
          hold(HeldAnswer.new(query, arg, answer, held_for, outer_backing, serial, stamp))
        end
      end
      answer
    end

    # What a held answer was computed at: this widget's layout revision and the zoom and font epochs (each only
    # grows, so their sum moves with either), packed in one word. (A revision 2^32 writes on, while one answer is
    # held, is the one collision.)
    private def answer_stamp : UInt64
      (@layout_rev.to_u64! << 32) | Widget.measure_epoch.to_u32!.to_u64
    end

    # What every answer and every kept plan reads beside this widget's fields: the zoom and the font (each epoch only
    # grows, so their sum moves with either). ONE key for the held answers, the kept plans and a grid's passes.
    def self.measure_epoch : UInt64
      FontSizing.zoom_epoch &+ Widget.font_epoch
    end

    private def find_memo(query : Query, arg : BoxConstraints, stamp : UInt64) : HeldAnswer?
      each_held { |h| return h if h.stamp == stamp && h.query == query && h.arg == arg }
      nil
    end

    # A reactive_property getter's read of `source` while this widget computes: registered, unless it is already for
    # this channel (the getter's slow path, kept out of line)
    @[NoInline]
    protected def note_read(source) : Nil
      capture_layout_read(source) unless source.read_by?(self, Widget.reading_placement?)
    end

    # A reactive_property getter's read of `source` while this widget answers a query (its layout input) or runs its
    # perform_layout (its placement input)
    private def capture_layout_read(source) : Nil
      unless in_laid_out_tree?
        @unregistered_reads = true
        return
      end
      if Widget.reading_placement?
        source.add_placement_reader(self)
      else
        source.add_layout_reader(self)
      end
    end

    # Laid out itself, or below a widget that was: in a layout tree. A widget only measured, in a subtree nothing
    # laid out (an adapter sizing a throwaway cell), is not - no Source keeps it. O(1) once laid out.
    private def in_laid_out_tree? : Bool
      each_ancestor(self_too: true) { |node| return true if node.@layout_entered }
      false
    end

    def layout_reader_gone? : Bool
      @dead || @layout_released
    end

    # THE liveness of what this widget asked and holds: a widget out of its tree keeps its answers and what they back,
    # as it keeps its registrations (its rejoin may find them moved) - only a dead one lets them go
    protected def answers_live? : Bool
      !@dead
    end

    # ---- the record ----

    # The answer held for this question, if one is
    private def find_held(query : Query, arg : BoxConstraints, asker : Widget, backing : UInt64) : HeldAnswer?
      each_held { |h| return h if h.asks?(query, arg, asker, backing) }
      nil
    end

    # A held answer free for a new one (HeldAnswer#renewable?): renewed in place
    # (So a new answer is held only when none is free: answers that came to back nothing go at the next re-ask, or
    # are renewed by the next answer - the record has no cap and never overflows.)
    private def renewable_held : HeldAnswer?
      each_held { |h| return h if h.renewable? }
      nil
    end

    private def hold(answer : HeldAnswer) : Nil
      answer.next_held = @held
      @held = answer
    end

    # Each answer held, newest first
    private def each_held(& : HeldAnswer ->) : Nil
      h = @held
      while h
        yield h
        h = h.next_held
      end
    end

    # Whether what `token` names is still kept by this widget: its last layout, a kept plan of it, an answer it
    # holds that still backs something. An answer backing nothing kept is let go (never asked again). The walk ends:
    # an answer's backing was issued before it (its asker was computing already), so each step names an older token.
    protected def backs?(token : UInt64) : Bool
      return false if token == 0 || !answers_live?
      return true if token == @layout_serial
      return true if kept_plan_backs?(token)
      each_held do |h|
        return true if h.serial == token && h.asker.backs?(h.backing)
      end
      # (last: only a token still being computed is found here)
      LayoutContext.in_progress.includes?(token)
    end

    # A computation under a new token (a kept plan's slot, a held answer, a grid's pass): what it asks backs the token,
    # which is IN PROGRESS until it ends - backed (its slot or its answer is kept only once computed)
    def self.computing_under(token : UInt64, &)
      stack = LayoutContext.in_progress
      stack << token
      begin
        yield
      ensure
        stack.pop
      end
    end

    # A kept plan of this widget is named `token` (KeptPlans#backs?). None by default.
    protected def kept_plan_backs?(token : UInt64) : Bool
      false
    end

    # A container's kept plans (KeptPlans), its one form: the value, and that its slots back what their questions
    # asked (kept_plan_backs?) - a container cannot keep plans and forget the second half
    macro kept_plans(declaration)
      @{{declaration.var}} = ::CrymbleUI::KeptPlans({{declaration.type}}).new

      protected def kept_plan_backs?(token : UInt64) : Bool
        @{{declaration.var}}.backs?(token) || super
      end
    end

    # A plan's key: everything a plan reads - its constraints, this widget's layout revision (a write to what it read
    # moves it), the zoom and the font (measure_epoch)
    protected def plan_key(constraints : BoxConstraints) : KeptPlans::Key
      {constraints, @layout_rev, Widget.measure_epoch}
    end

    # ---- the notification ----

    # A field this widget's measure read was written (Source#set): its answers may have moved. It needs layout (no
    # skip passes it before the flush), its revision bumps (its kept plans miss), its layer is marked (the frame
    # runs) - nothing above it is marked. Out of its tree, its rejoin measures it again. Whoever wrote it - its own
    # perform_layout too (a panel writing back the geometry it settled: the flush lays it out once more, at what it
    # wrote, and the settle answers the same).
    def layout_input_changed : Nil
      return if @dead
      @layout_rev &+= 1
      @state = WidgetState::NeedsLayout
      @layout_told = true
      return if @layout_released # its rejoin hands it to the flush
      propagate_to_layer if laid_out?
      enqueue_layout_pending
    end

    # A field this widget's perform_layout read was written (Source#set): where it places what it lays out moved, not
    # what it answers. It needs layout and is laid out again by the flush at its last constraints - its kept plans
    # stand (no revision moves), no answer is asked again, nothing above it is marked.
    def placement_input_changed : Nil
      return if @dead
      @state = WidgetState::NeedsLayout
      @placement_told = true
      return if @layout_released # its rejoin hands it to the flush
      enqueue_layout_pending # (no layer is marked: what its layout moves marks what it moves)
    end

    # Laid out last by a call that uses no size of it - a root (the App uses none), a layered child, an overlay - and
    # still where it was laid out: a structural mark stops here, and the flush lays it out again
    private def relayout_boundary? : Bool
      (@parent.nil? || !@parent_uses_size) && !@last_constraints.nil? && !@layout_released
    end

    protected def enqueue_layout_pending : Nil
      return if @layout_pending
      @layout_pending = true
      Widget.pending_layouts << self
      LayoutContext.tells &+= 1
    end

    protected def layout_pending? : Bool
      @layout_pending
    end

    protected def clear_layout_pending : Nil
      @layout_pending = false
    end

    protected def layout_released? : Bool
      @layout_released
    end

    # An answer this widget asked for moved, or a widget it laid out changed size: it needs layout, its kept plans
    # miss - its parents are not marked (mark_needs_layout walks; this does not)
    protected def mark_own_layout : Nil
      Widget::Counters.layout_marks &+= 1
      @state = WidgetState::NeedsLayout
      @layout_rev &+= 1
      @layout_told = true
      @primitives_node.try(&.touch)
      return if @layout_released # its rejoin hands it to the flush
      propagate_to_layer if laid_out?
    end

    # A widget it laid out was laid out last by `asker`: its layout lays out others
    protected def note_laid_out_other : Nil
      @laid_out_others = true
    end

    # A field of `widget` was written (a changed value): a perform_layout writing another widget's field (a menu or a combo placing its
    # open dropdown) reaches beyond its size, as one laying another widget out does
    def self.note_layout_write(widget : Widget) : Nil
      return unless reading_placement? && (computing = Widget.computing) && !computing.same?(widget)
      computing.note_laid_out_other
    end

    # Dead (dispose_walk): its record lets go of whoever laid it out and asked it (a widget kept after its dispose
    # pins no dead chain of its former askers)
    protected def drop_layout_record : Nil
      @held = nil
      @layout_asker = nil
    end

    # This widget left its tree (release_own). Its registrations and its held answers stand - a write while it is
    # out tells it (its revision moves), and a Source that lets go of it while it is out tells it too
    # (add_layout_reader) - so a rejoin with nothing it read written keeps its kept plans and its layout, and one told
    # asks its held questions again (an asker that kept an answer of it - a grid's row height - sees it move).
    protected def release_layout_input : Nil
      @layout_released = true
    end

    # Back in a tree: told of a write while it was out, it goes to the flush (whoever re-adds it lays it out first,
    # as a rule); told of none, its kept plans and its layout stand. A widget that answered outside any laid-out tree
    # and now joined one: its revision moves, so its kept plans miss and the measure its new parent asks reads -
    # registered - what it read outside.
    protected def rejoin_layout_input : Nil
      if @unregistered_reads && in_laid_out_tree?
        @unregistered_reads = false
        @layout_rev &+= 1
        @state = WidgetState::NeedsLayout
      end
      return unless @layout_released
      @layout_released = false
      # told while out (whoever re-adds it may have laid it out since: its answers are still to be asked again)
      enqueue_layout_pending if @layout_told || @placement_told
    end

    # ---- the flush ----

    # The told widgets inside `root`'s tree, until none is left. Two phases per round, so each level is laid out once
    # (R7): every told widget asks its held questions again, deepest first, and each asker whose answer moved is marked
    # and asks its own; then the marked and told widgets settle shallowest first - one layout from the topmost down
    # (those below it are laid out by it). A size that moved there tells who laid it out: the next round.
    # Not reentrant: a layout inside the flush ends in it - and one asked for inside a layout (a widget told from
    # within another's perform_layout) is the outermost layout's, which ends in the flush (Widget#layout): served
    # there, never by a layout nested in one running at constraints it is being laid out away from.
    def self.flush_pending_layouts(root : Widget) : Nil
      return if flushing? || layout_depth > 0 || pending_layouts.empty?
      self.flushing = true
      begin
        rounds = 0
        loop do
          batch = take_pending_layouts(root)
          break if batch.empty?
          rounds += 1
          assert(rounds < 100_000, "the layout flush does not settle")
          settle_layout_batch(batch)
        end
      ensure
        self.flushing = false
      end
    end

    private def self.take_pending_layouts(root : Widget) : Array(Widget)
      batch = [] of Widget
      pending_layouts.reject! do |w|
        if !w.layout_pending? || w.layout_reader_gone?
          w.clear_layout_pending
          true
        elsif w.widget_in_tree?(root)
          w.clear_layout_pending
          batch << w
          true
        else
          false # another tree's: its own layout flushes it
        end
      end
      batch
    end

    private def self.settle_layout_batch(batch : Array(Widget)) : Nil
      # one widget told of its placement alone (a drag frame): nothing to ask again, no order to find
      if batch.size == 1 && !(only = batch.first).layout_told?
        only.settle_own_layout
        return
      end
      laid = reask_up(batch)
      laid.sort_by!(&.tree_depth)
      laid.each(&.settle_own_layout)
    end

    # The flush's first phase alone, for a question asked outside any computation (answer_query): the told widgets of
    # `widget`'s tree ask their held questions again, up the askers - their revisions move - and wait, with the
    # askers marked, for the flush to lay them out
    def self.reach_askers(widget : Widget) : Nil
      return if flushing?
      root = widget
      widget.each_ancestor { |up| root = up }
      batch = take_pending_layouts(root)
      return if batch.empty?
      self.flushing = true
      begin
        reask_up(batch).each(&.enqueue_layout_pending)
      ensure
        self.flushing = false
      end
    end

    # Phase one: each told widget asks its held questions again, deepest first, and each asker whose answer moved is
    # marked and asks its own - the widgets to lay out, each once
    private def self.reask_up(batch : Array(Widget)) : Array(Widget)
      queue = batch.sort_by { |w| -w.tree_depth }
      # where each widget was queued last: one at or after the cursor is still waiting (O(1) a look, not a scan)
      queued_at = Hash(Widget, Int32).new
      queue.each_with_index { |w, j| queued_at[w] = j }
      i = 0
      while i < queue.size
        w = queue[i]
        i += 1
        next unless w.take_layout_told # placement alone: its answers stand
        w.reask_held_answers.try &.each do |asker|
          next unless asker.answers_live?
          asker.mark_own_layout
          # asked again below, unless it is still waiting in the queue - or out of its tree: its rejoin hands it to
          # the flush
          next if asker.layout_released?
          next if (at = queued_at[asker]?) && at >= i
          queued_at[asker] = queue.size
          queue << asker
        end
      end
      seen = Set(Widget).new
      queue.select { |w| seen.add?(w) }
    end

    # Whether it was told through the layout channel since it last asked its held questions again (and now has)
    protected def take_layout_told : Bool
      told = @layout_told
      @layout_told = false
      told
    end

    protected def layout_told? : Bool
      @layout_told
    end

    # Laid out in full: what its perform_layout reads is read again, registered
    protected def clear_placement_told : Nil
      @placement_told = false
    end

    protected def tree_depth : Int32
      depth = 0
      each_ancestor { depth += 1 }
      depth
    end

    # Ask every held question again, as its asker (the record keeps the new answer): the askers whose answer moved,
    # nil when none did. An answer that backs nothing kept is dropped unasked.
    protected def reask_held_answers : Array(Widget)?
      return nil unless @held
      drop_stale_held
      return nil unless first = @held
      moved = nil
      # a re-ask may hold another answer here (prepended: not visited) or renew one in place - each is asked as it
      # stood: the list taken first
      if first.next_held.nil?
        moved = reasked(first, moved)
      else
        list = [] of HeldAnswer
        each_held { |h| list << h }
        list.each { |h| moved = reasked(h, moved) }
      end
      moved
    end

    # `h` asked again: `moved` with its asker added when its answer moved
    private def reasked(h : HeldAnswer, moved : Array(Widget)?) : Array(Widget)?
      answer = h.answer
      return moved if reask(h) == answer
      found = moved || [] of Widget
      found << h.asker unless found.any?(&.same?(h.asker))
      found
    end

    # The answers that back nothing kept any more go (never asked again)
    private def drop_stale_held : Nil
      kept = nil
      last = nil
      each_held do |h|
        next unless h.asker.backs?(h.backing)
        if l = last
          l.next_held = h
        else
          kept = h
        end
        last = h
      end
      last.try &.next_held = nil
      @held = kept
    end

    private def reask(h : HeldAnswer) : Size
      outer = Widget.frame
      Widget.frame = outer.copy_with(computing: h.asker, backing: h.backing)
      begin
        case h.query
        in .measure?       then measure(h.arg)
        in .min_width?     then Size.new(min_intrinsic_width(h.arg.max_height), 0.0)
        in .min_height?    then Size.new(min_intrinsic_height(h.arg.max_width), 0.0)
        in .natural_width? then Size.new(natural_width, 0.0)
        end
      ensure
        Widget.frame = outer
      end
    end

    # Its own layout, if nothing laid it out since: at the constraints and the place it was last given, as the one
    # who laid it out - unless it laid out no other widget and its size there did not move (its layout is its size).
    # A size that moved reaches who laid it out (a caller outside any computation: the walk).
    protected def settle_own_layout : Nil
      return unless needs_layout?
      return if layout_reader_gone?
      # Not laid out at any constraints now (hidden by its parent - zero_bounds! - or invalidated by a structural
      # mark that walked already): whoever lays it out next measures it
      return unless constraints = @last_constraints
      unless @placement_told || @laid_out_others || Widget.snapped(measure(constraints)) != @bounds.size
        @state = WidgetState::NeedsRender
        return
      end
      old = @bounds.size
      LayoutContext.sizes_moved = false
      relayout_in_place
      Widget.relayout_version &+= 1 # what lies under the pointer may have moved: the frame derives the hover
      # The frame re-collects its layers after a layout that changed sizes - a widget shown, a layer owner sized; one
      # that moved widgets alone (a panel dragged) composites them. A layer made or let go moves Layer.order_version
      # itself, whatever moved.
      Widget.flush_laid_out = true if LayoutContext.sizes_moved?
      return if @bounds.size == old
      return unless @parent_uses_size
      if (asker = @layout_asker) && asker.answers_live?
        asker.mark_own_layout
        asker.enqueue_layout_pending
      elsif @parent
        mark_needs_layout
      end
    end

    # A size on the layout grid, as Widget#layout leaves bounds
    def self.snapped(size : Size) : Size
      Size.new(Fixed.snap_f(size.width), Fixed.snap_f(size.height))
    end

    # A layered child of Window (WindowPanel, LayerBox, Popup) is laid out LOOSE in the panel area at its origin and
    # resolves its size and its place inside it in its own layout (a WindowPanel's settle).
    def layout_layered(area : Rect) : Nil
      layout(BoxConstraints.loose(area.size), area.position, parent_uses_size: false)
    end

    # The layout again, where it was last laid out (WindowPanel: settled in its area again)
    protected def relayout_in_place : Nil
      constraints = @last_constraints.not_nil!
      outer = Widget.frame
      Widget.frame = outer.copy_with(computing: @layout_asker)
      begin
        layout(constraints, @last_position, parent_uses_size: @parent_uses_size)
      ensure
        Widget.frame = outer
      end
      Widget::Counters.layout_count &+= 1 if @parent.nil? # the root's
    end
  end

  # What computes now (Widget.frame): saved and restored whole around every query and layout
  record LayoutFrame, computing : Widget?, reading : Widget?, placement : Bool, backing : UInt64

  # The layout input channel's process state (Widget.frame, layout_depth, next_serial)
  class LayoutContext
    # Told widgets queued so far, monotone: in Layer.frame_aggregate_rev, so a tell wakes the frame that flushes it
    class_property tells : UInt64 = 0_u64
    # Whether a layout changed a widget's size since the flush last looked (Widget#run_layout sets it)
    class_property? sizes_moved : Bool = false
    class_property frame = LayoutFrame.new(nil, nil, false, 0_u64)
    class_property layout_depth : Int32 = 0
    class_property serial : UInt64 = 0_u64
    # Moves with every font change (Widget.font=): Widget.font_epoch
    class_property font_epoch : UInt64 = 0_u64
    # The tokens of the computations running now, innermost last (Widget.computing_under)
    class_getter in_progress = [] of UInt64
  end

  # A container's kept plans: what one measure computed for its constraints - the size and how its children are
  # laid out - kept as a memo keyed by everything it reads ({constraints, the container's layout revision, the zoom
  # epoch}: a write to what it read bumps the revision), so perform_layout takes its children's boxes from the plan
  # its own `measure` just computed or kept. A measure at other constraints adds or replaces a slot; it never
  # changes what a layout at c reads. Each slot is a token the questions asked while computing it back (Widget#backs?):
  # a slot let go lets them go. Two slots: the one the standing layout took (never the one let go) and the last other
  # question's - an asker alternating two questions (a stack's natural and its share) is answered from both.
  #
  # A value inside its container: the first slot inline (the slot the standing layout took, once one did), the other
  # in a list made on the first second distinct question - so a container asked one question allocates nothing.
  struct KeptPlans(P)
    alias Key = {BoxConstraints, UInt64, UInt64}

    record Slot(P), key : Key, serial : UInt64, plan : P

    @first : Slot(P)? = nil
    @more : Array(Slot(P))? = nil

    def initialize
    end

    # The plan for `key`, kept or computed by the block (its questions back the new slot)
    def fetch(key : Key, & : -> P) : P
      if (slot = find(key))
        return slot.plan
      end
      # a slot of another revision or zoom never answers again
      if (first = @first) && (first.key[1] != key[1] || first.key[2] != key[2])
        @first = nil
      end
      @more.try &.reject! { |slot| slot.key[1] != key[1] || slot.key[2] != key[2] }
      serial = Widget.next_serial
      outer = Widget.frame
      Widget.frame = outer.copy_with(backing: serial)
      plan = begin
        Widget.computing_under(serial) { yield }
      ensure
        Widget.frame = outer
      end
      slot = Slot(P).new(key, serial, plan)
      if @first.nil?
        @first = slot
      else
        more = (@more ||= Array(Slot(P)).new(1))
        # the other slot is replaced (the first is the standing layout's)
        more.clear
        more << slot
      end
      plan
    end

    # The plan the layout at `key` takes - the measure just ran or kept it - kept first while that layout stands
    def for_layout(key : Key) : P
      first = @first
      return first.plan if first && first.key == key
      more = @more
      index = more.try(&.index { |slot| slot.key == key })
      # a broken invariant (a write during the plan moved the revision between the measure and this), refused as the
      # project refuses one: assert, not a fault the layout would paint around
      assert(more && index, "no kept plan for #{key[0]}: perform_layout takes its plan from its own measure")
      more = more.not_nil!
      index = index.not_nil!
      slot = more[index]
      if first
        more[index] = first
      else
        more.delete_at(index)
      end
      @first = slot
      slot.plan
    end

    # The plan kept for `key`, or nil - the standing layout's stays first (a question outside a layout)
    def get?(key : Key) : P?
      find(key).try(&.plan)
    end

    def backs?(serial : UInt64) : Bool
      return true if @first.try(&.serial) == serial
      @more.try(&.any? { |slot| slot.serial == serial }) || false
    end

    private def find(key : Key) : Slot(P)?
      first = @first
      return first if first && first.key == key
      @more.try &.each { |slot| return slot if slot.key == key }
      nil
    end
  end
end
