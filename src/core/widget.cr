require "./types"
require "./fixed"
require "./cached"
require "./counter_set"
require "./attempt"
require "./assert" # widget.cr uses the assert() macro (auto_copy_reconcile_properties)
require "./scheduler"
require "./cache_policy"
require "./font"
require "./clipboard"
require "../rendering/draw_primitive"
require "../input/shortcut_manager"
require "../input/focus_manager"

module CrymbleUI
    enum MouseButton
        Left
        Right
        Middle
    end

    # Annotation for properties that should be automatically copied during reconciliation
    # Emitted by reactive_property(reconcile: true) and reconcile_property
    # The auto_copy_reconcile_properties method iterates all @[Reconcile] annotated vars
    annotation Reconcile
    end

    # Annotation for properties explicitly excluded from reconciliation.
    # Used with -Daudit_reconcile to ensure every ivar is classified.
    annotation NoReconcile
    end

    # Widget invalidation state
    # Clean: no changes needed
    # NeedsRender: visual changes only (animations, colors) - its layer's pass repaints it
    # NeedsLayout: structural changes (size, position, children) - full layout + render
    enum WidgetState
        Clean
        NeedsRender
        NeedsLayout
    end

    # Where a keystroke acts in a widget, as a value (Widget#keyboard_mark): the place - a caret's index, or a cursor
    # cell's {row, column} -, the selection's other end, the text edited there and whether a caret is drawn. Compared
    # before and after a key: equal, the key moved and edited nothing.
    record KeyboardMark, place : Int32 | {Int32, Int32}, anchor : Int32? = nil, text : String? = nil,
        caret : Bool = false do
        # The text by identity: a String never changes, so an edit holds another one (an equal write keeps the one it
        # had - Source#set) - O(1) at any length
        def ==(other : KeyboardMark) : Bool
            place == other.place && anchor == other.anchor && text.same?(other.text) && caret == other.caret
        end
    end

    # Abstract base class for all widgets (a LayoutReader: cached.cr, the layout input channel)
    abstract class Widget < LayoutReader
        # The globals the renderer installs (a spec installs stubs): the scheduler, the keyboard focus manager and the
        # clipboard. `x?` is nil before one is installed - a caller that may run earlier branches on it instead of
        # rescuing the raise of `x`.
        class_property! scheduler : Scheduler, focus_manager : FocusManager, clipboard : Clipboard

        # The shortcut manager (installed by the renderer; its setter below)
        class_getter! shortcut_manager : ShortcutManager

        # Global app reference for triggering rebuilds
        @@app : App?

        # Global font for text measurement (set by renderer; its setter below)
        class_getter font : Font?

        # WIDGET INSTRUMENTATION - Widget's counters, ONE copy each (CounterSet: a namespace module, never inherited, so
        # a subclass's bump reaches it; a bare `@@x` bump in a Widget instance method went to the receiver's class's own
        # copy). Cumulative and wrapping (`&+=`); a spec resets what it reads (`Widget::Counters.x = 0`) or reads a delta.
        module Counters
            class_property render_count : Int32 = 0         # widgets whose primitives were rendered
            class_property layout_count : Int32 = 0         # layouts run
            # ancestry_bounds_valid?: widgets whose ancestry was evaluated (not answered from a pass's memo)
            class_property ancestry_walk_steps : Int32 = 0
            class_property measure_count : Int32 = 0        # measures run (VStack/HStack's optimisation)
            # Parent-chain STEPS in every geometry walk - absolute_bounds (uncached, O(depth): one per level),
            # viewport_bounds, enclosing_scroll, ancestor_clip: a pure grow must take O(1) of them in content size, not
            # O(content), the shape of the resize regression a per-frame grow walk re-introduced
            class_property absolute_bounds_count : Int32 = 0
            # mark_needs_render calls: each walks the parent chain to a layer and inserts into a set - the propagation
            # wall that regressed live resize (be1ffa9), invisible to primitive counts (a mark storm over culled
            # widgets renders nothing)
            class_property mark_render_count : Int32 = 0
            # Registry entries checked by WindowPanel.all_in_tree / Popup.all_in_tree: O(#panels) / O(#popups),
            # guarding against the O(content) tree walk they replaced creeping back onto the per-frame path
            class_property panel_walk_visits : Int32 = 0
            class_property popup_walk_visits : Int32 = 0
            # clear_render_state_recursive's visits: STILL an O(total-widget) walk per non-layout frame - guarded
            # against regressing further, not a claim it is O(1)
            class_property state_sweep_visits : Int32 = 0
            # children_in_hit_order calls that SORT (a container that ranks its children or holds a compositing
            # boundary): a hit test - every mouse move - must sort only where something asks for it
            class_property hit_order_sorts : Int32 = 0
            # duplicate sibling ids add_child reported, whether or not warnings print (a spec asserts it silently)
            class_property duplicate_id_warnings : Int32 = 0
            # bind:'s stability guard: fresh-Source-per-build warnings (note_bind_reconcile), whatever enable_warnings
            class_property bind_stability_warnings : Int32 = 0
            # overlaps the -Dverify_bounds re-layout check reported (warn_sibling_overlaps); 0 without that flag
            class_property sibling_overlap_warnings : Int32 = 0
            # LAYOUT CHURN: a layout that moves a settled widget costs a background drop and a layer clear
            # (note_position_change), one that does not skip costs a perform_layout of the subtree; a spec bounds both
            class_property position_changes : Int32 = 0
            class_property full_layouts : Int32 = 0
            class_property containment_warnings : Int32 = 0 # children laid out outside their parent (-Dverify_bounds)
            class_property layout_marks : UInt64 = 0_u64      # mark_needs_layout calls
            # refuse_cycle's walks: a link to a widget no link ever named as parent or anchor walks no chain
            class_property cycle_walks : UInt64 = 0_u64
            # list elements looked at while a child is taken off its previous parent's list
            class_property detach_scan_steps : UInt64 = 0_u64

            include CounterSet
        end

        # Text-measurement cache (text+size → visual Size). measure_text is a layout HOT PATH: every
        # Button/Text re-measures each layout pass, so a live panel resize fired hundreds of SFML
        # font queries per frame (~40ms, the resize-CPU cost). The result is deterministic per font,
        # so cache it; cleared on font change (font=). Bounded to cap growth from dynamic text.
        @@measure_text_cache = Hash(Tuple(String, Float64), Size).new

        # Control warnings for conflicts (duplicate IDs, duplicate shortcuts, etc.)
        # Can be disabled for tests
        class_property enable_warnings : Bool = true

        # What was reported, so a DSL app (a fresh parent every build) hears of a pair once, not on every rebuild.
        # Keyed by the parent's path when the child is added - a build usually fills a container before attaching
        # it, so that is often its own segment alone: stable from build to build, not a tree path. Bounded by the
        # distinct pairs an app builds.
        @@duplicate_ids_reported = Set({String, String}).new

        # True when the pair is new (and counts it)
        def self.report_duplicate_id?(parent_path : String, id : String) : Bool
            return false unless @@duplicate_ids_reported.add?({parent_path, id})
            Counters.duplicate_id_warnings &+= 1
            true
        end

        # Set the global shortcut manager (called by renderer). It takes the shown shortcuts of the live trees (a tree
        # built before it, or under the manager it replaces: registration is derived from the tree, whenever the
        # manager comes); the app's actions come with the next build (App#rebuild registers them).
        def self.shortcut_manager=(manager : ShortcutManager)
            @@shortcut_manager = manager
            LiveApps.roots.each(&.join_live_subtree)
        end

        # Set the global app (called by renderer)
        def self.app=(app : App)
            @@app = app
        end

        # Get the global app
        def self.app? : App?
            @@app
        end

        # Set the global font (called by renderer). Nilable, so a caller that installs a font
        # temporarily can put back what it found. The getter has always been `Font?`; with a
        # non-nil-only setter "restore the previous value" was inexpressible, so a spec that
        # swapped the font in could only leak it into every later file sharing the binary.
        def self.font=(font : Font?)
            @@font = font
            LayoutContext.font_epoch &+= 1
            @@measure_text_cache.clear # font changed → cached measurements are invalid
        end

        # Moves with every font change: a widget's own memo of a measured text is keyed by it. State, not a counter:
        # kept in LayoutContext, outside the integer class variables that are Widget's counters (counter_snapshot)
        def self.font_epoch : UInt64
            LayoutContext.font_epoch
        end

        # LAYOUT-GRID diagnostic: while a spec arms this with a Hash, every Widget#layout - full or skipped -
        # records the bounds it leaves (object_id => {class name, bounds}), so the spec can judge what the layout
        # pass produced rather than what a later writer left. nil (the default) records nothing.
        class_property layout_end_bounds : Hash(UInt64, Tuple(String, Rect))? = nil

        # CONTAINMENT diagnostic - children found outside their parent by the -Dverify_bounds check in
        # Widget#layout. Zero in an un-flagged build; a spec asserts zero without scraping STDERR.

        # Measure text dimensions using global font
        # This is a pure geometry query - no rendering required
        # Can be called during measure() phase
        # Returns the visual size of the text (width/height only, no offsets)
        # Use with draw_text() which automatically compensates for SFML local_bounds offsets
        # How many distinct strings a per-string memo may retain before it is dropped
        # wholesale. Dynamic text (cell values, labels a user types) has no natural bound, so
        # an unbounded memo grows for the life of the process; a full clear rather than an LRU.
        # It must still hold a WHOLE TABLE: auto-size measures every cell, not only the ones on
        # screen, and a table larger than the limit clears the memo in the middle of every pass,
        # so each re-measure measured every cell again - measured on 3000 rows x 11 columns
        # (~33,000 strings), a re-measure took 455 ms at 20,000 and 85 ms at this limit.
        # Shared by every memo keyed on a string — see CrymbleUI::TextLines.
        TEXT_MEMO_LIMIT = 200_000

        def self.measure_text(text : String, size : Float64) : Size
            return Size.new(0.0, 0.0) unless font = @@font

            key = {text, size}
            if cached = @@measure_text_cache[key]?
                return cached
            end
            # Delegate to Font implementation (SFML or headless)
            result = font.measure_text(text, size)
            @@measure_text_cache.clear if @@measure_text_cache.size > TEXT_MEMO_LIMIT
            @@measure_text_cache[key] = result
            result
        end

        # Instance method for convenience
        def measure_text(text : String, size : Float64) : Size
            Widget.measure_text(text, size)
        end

        # Explicit ID for reconciliation: a rebuild matches it to the old sibling with the same id. When nil, the widget
        # is matched in order among its id-less siblings of the same class (docs/ARCHITECTURE.md, "The Rebuild Cycle"):
        # give an id to any stateful widget whose siblings come and go
        property id : String?

        # Generic user data - can store custom string attributes
        # Useful for attaching metadata (e.g., hover text, tooltips, shortcuts)
        # User can also subclass widgets and add typed properties instead
        property user_data : Hash(Symbol, String) = {} of Symbol => String

        # Parent widget (nil for root). Written only by widget.cr's primitives (adopt, link_unlisted, unlink): the
        # setter is protected, so a link cannot disagree with the lists from outside.
        getter parent : Widget?

        protected def parent=(@parent : Widget?)
            @parent.try &.note_linked_to
            chain_moved # its chain is another one now (acts?)
        end

        # A link named this widget as its target - a parent link (listed or not: parent=) or a popup's anchor
        # (Popup#anchor=): from now on it may lie on a chain (refuse_cycle)
        protected def note_linked_to : Nil
            @linked_to = true
        end

        protected def linked_to? : Bool
            @linked_to
        end

        # Children widgets - READ-ONLY by contract: add_child / remove_child / clear_children change them (a write to the
        # array itself bypasses the one-list rule: a checked build's subtree walks raise on what it leaves). Inside
        # widget.cr, besides adopt / unlist / unlist_all: clear_children and the dispose walk empty the list after
        # leaving or disposing every child.
        getter children : Array(Widget)

        # Whether build() has been called (for auto-build on add_child)
        getter? built : Bool = false

        # Mark widget as built (called by add_child before triggering build)
        protected def mark_built
            @built = true
        end

        # Widget bounds after layout (parent-relative coordinates)
        property bounds : Rect

        # Layer ownership (overridden by widgets with their own layers: Window, WindowPanel, MenuBar, Popup, LayerBox)
        # Most widgets don't have their own layer - they render into parent's layer
        def layer : Layer?
            nil
        end

        # The factor `layer`'s content is drawn at, about its content rect's origin (Layer#render_scale, read once per
        # painted span): 1.0 - only a fitted scales what it holds. A Widget method, so the one override is a single
        # type test (a LayerOwner-only method was a responds_to? over every owner class: a type-id switch whose shape
        # followed the type ids' layout, and LLVM stopped inlining it when they moved).
        def compute_scale_for_layer(layer : Layer) : Float64
            1.0
        end

        # The rest of what a layer pulls from its owner, asked of Widget the same way (one virtual call, no
        # responds_to?): where its content lies (Layer#content_rect) - a widget that states none answers the rect
        # set on the layer, a LayerOwner its absolute_bounds; its background and its blend - nil, the layer's own
        # value, unless the owner overrides (a theme-following background, a matrix's cursor blend).
        def compute_bounds_for_layer(layer : Layer) : Rect
            layer.cached_bounds
        end

        def compute_background_for_layer(layer : Layer) : Color?
            nil
        end

        def compute_blend_for_layer(layer : Layer) : BlendMode?
            nil
        end

        # Calculate absolute window coordinates from parent-relative bounds
        # Traverses parent chain to convert relative position to absolute
        # WHERE THIS WIDGET PLACES ITS INK, in its own local frame (origin = its box).
        #
        # `pos`/`size` are the REGION the content names — its line, or a whole span for a compound
        # header, which is NOT the same as the box once that box has been pinned. `band_lo`/
        # `band_hi` are the part of the world on screen. nil is not "no adjustment": it means "my
        # region IS my box, and nothing can move it" - all of it visible, or no taller than one line
        # (`hold`) - so a widget that loses this silently starts placing against a different region.
        # A compound must never be without one. `hold` is one default line's box: the part of the
        # region the band never takes (PrimitiveBuilder#centred_in).
        #
        # `compound` says the region is a GROUP of lines rather than one. THE PLACEMENT RULE DOES
        # NOT READ IT — `centred_in` treats every region identically, and stopped taking the flag
        # at all on 2026-09-11. What reads it is the carrier gate (VirtualMatrix#ink_region_for): a
        # one-line region withdraws when nothing can move it, because the widget's own answer is
        # then the rule's answer, while a compound must keep its region wherever it sits,
        # since its span is not its box and losing it would switch the label to being placed
        # against the box (measured as a 6px jump for 1px of scroll).
        #
        # Set by a scrolling container's per-frame pass; see VirtualMatrix#update_ink_regions.
        # It carried the widget's own height as `box` until 2026-09-11, for two consumers that both
        # went: the rule's own box clamp (redundant with PrimitiveBuilder#confine, which uses the
        # CURRENT box rather than this copy) and the geometric guess at `pinned`, now told.
        # `pinned` is a FACT the matrix knows, not something to infer from these numbers: the
        # cell's box is positioned and CLIPPED by StickyMath.compound_axis (a compound on a sticky
        # column, outside the sticky rows — see sticky_reposition.cr), so the box is held still
        # while the span scrolls and says nothing about where the group is. The rule read it off
        # the geometry until 2026-09-11 (`region reaches outside box`), which is the same answer
        # only by luck: a pinned box whose span happens to fit reads as unpinned.
        record InkRegion, pos : Float64, size : Float64, band_lo : Float64, band_hi : Float64,
          hold : Float64, compound : Bool = false, pinned : Bool = false

        property ink_region : InkRegion? = nil

        # Would `region` move a pixel of this widget's ink? Asked by a grid's ink rule (VirtualMatrix#update_ink_regions)
        # of a cell whose region changed: true or nil ("can't tell") repaints it. Only PrimitiveBuilder places ink by a
        # region (it is the one reader of ink_region), so a widget without it has none to move; PrimitiveBuilder answers
        # from the ink its last draw placed (#begin_draw).
        def ink_moves_under?(region) : Bool?
            false
        end

        # A draw of this widget's primitives starts (get_primitives, whatever the cache policy; a placement-only call -
        # PrimitiveBuilder.not_drawing - is none). PrimitiveBuilder forgets the ink the previous draw placed here.
        protected def begin_draw : Nil
        end

        def absolute_bounds : Rect
            Widget::Counters.absolute_bounds_count &+= 1
            CacheNode.note_position_read # a primitives node reading this depends on where the widget sits
            if parent = @parent
                parent_abs = parent.absolute_bounds
                Rect.new(
                    @bounds.x + parent_abs.x,
                    @bounds.y + parent_abs.y,
                    @bounds.width,
                    @bounds.height
                )
            else
                # Root widget has no parent - bounds are already absolute
                @bounds
            end
        end

        # Where this widget is PAINTED, in window coordinates.
        #
        # `absolute_bounds` sums the parent chain, which is CONTENT space: a widget whose parent
        # scrolls keeps its laid-out position and the pixels move instead (a ScrollView composites
        # its layer shifted; a VirtualMatrix paints its cells shifted). Anything that meets the
        # CURSOR - the drag ghost, the drop highlight, a popup anchored under a control - lives in
        # window space and must convert, or it is displaced by exactly the scroll amount. Mouse
        # handlers get the opposite conversion, done once in App (`to_content`).
        #
        # ONE walk, like `absolute_bounds`: sum the chain and subtract what each parent shifts its
        # child by, so this costs the same as the position it corrects. A parent that SCALES its child
        # (scale_for - a fitted) maps the rect accumulated so far about that child's origin: below a scale,
        # absolute_bounds is in a pre-scale space no ancestor understands, and this is the way out.
        def viewport_bounds : Rect
            Widget::Counters.absolute_bounds_count &+= 1 # one per step of the walk, as absolute_bounds counts
            x = @bounds.x
            y = @bounds.y
            w = @bounds.width
            h = @bounds.height
            shifting = !Layer.overlay?(self) # nothing above an overlay shifts it (it places itself in window space)
            node : Widget = self
            current = @parent
            while current
                Widget::Counters.absolute_bounds_count &+= 1
                if shifting && (f = current.scale_for(node)) != 1.0
                    # x, y are relative to `current` here; node.bounds is the scaled child's place in it
                    p = Widget.scale_about(Vec2.new(x, y), node.bounds.position, f)
                    x = p.x
                    y = p.y
                    w *= f
                    h *= f
                end
                x += current.bounds.x
                y += current.bounds.y
                if shifting
                    shift = current.paint_shift_for(node)
                    x -= shift.x
                    y -= shift.y
                    shifting = !Layer.overlay?(current)
                end
                node = current
                current = current.parent
            end
            Rect.new(x, y, w, h)
        end

        # Does this widget rank the layer owners painted into its layers (composite_rank)? Most do not, and the
        # hit test takes its fast path over their children.
        def ranks_children? : Bool
            false
        end

        # Where `owner`, painted into one of this widget's layers, composites among the others painted there:
        # a higher rank comes later (on top). Asked only when ranks_children?.
        def composite_rank(owner : Widget) : Int32
            0
        end

        # The window edge this widget docks to as a bar - a Window lays a MenuBar at its top, a StatusBar at its
        # bottom, and a panel its MenuBar under the title bar; None for every other widget (laid out as content)
        def docked_edge : ResizeEdge
            ResizeEdge::None
        end

        # The layer this widget is PAINTED into: its own render_layer if it has one (a sticky header cell is
        # painted into the sticky band), else the nearest ancestor's layer, or its render_layer. What the
        # composite order nests this widget's own layers under, and what a drop highlight over it follows.
        def painting_layer : Layer?
            if own = render_layer
                return own
            end
            each_ancestor do |node|
                l = node.layer || node.render_layer
                return l if l
            end
            nil
        end

        # The part of this widget the compositor SHOWS, in window coordinates, or nil when none of it shows: its
        # viewport_bounds (`rect`, when the caller read it already) cut by ancestor_clip.
        def visible_bounds(rect : Rect = viewport_bounds) : Rect?
            if clip = ancestor_clip
                rect = rect.intersection(clip) || return nil
            end
            rect
        end

        # The window rect `child` is shown within, or nil for no limit. Per CHILD, like paint_shift_for, because
        # one widget clips one child and not another: a ScrollView clips its content, not its own scrollbars. By
        # default a layer owner clips what it contains to its layer, and a widget painted on a layer shows its
        # children as clip_in says (RENDERING_LAWS, "A layer repaints damage"); one painted on none clips nothing.
        def clip_for(child : Widget) : Rect?
            if own = layer
                own.bounds
            elsif painting_layer
                clip_in(child, viewport_bounds) # window space, as clip_for is (a Fitted scales content space)
            end
        end

        # On a layer this widget owns that repaints damage: the key that pairs `child`, the layer's top-level widget at
        # `index` in `layer.widgets`, with its entry of the pass before (LayerRenderer#record_damage_entries). By
        # default its position, `index + 1`. A hook: an owner whose top-level widgets come and go in no stable order
        # answers by what each one stands for.
        def damage_key(child : Widget, index : Int32) : UInt64
            (index + 1).to_u64
        end

        # On a layer this widget owns that repaints damage: the scroll its widgets are painted at, in whole pixels - a
        # pass SLIDES the buffer by the change since its record was painted (LayerRenderer#render_damage). By default
        # {0, 0}: nothing on the layer moves with a scroll. (A grid's sticky bands answer their axis of its painted
        # scroll.)
        def painted_scroll_for(layer : Layer) : {Int32, Int32}
            {0, 0}
        end

        # Instrumentation: told of each position-only move that touches the moved widget's primitives node
        # (note_position_change's mark) - nil tells nothing; a spec counts its own widgets
        class_property position_touch_probe : Proc(Widget, Nil)? = nil

        # On a layer that repaints damage: the rect this widget shows `child` within, given its own rect in the SAME
        # space - window space from clip_for, content space from the repaint's walk and layer_clip (which carry it
        # down, never walking up for it) - so an override must not depend on the space; nil for no limit. By default
        # itself: a child never shows outside its parent. An exception on such a layer overrides this, not clip_for, so that
        # the repaint, clip_for and layer_clip read it alike. (ScrollView and VirtualMatrix override clip_for for the
        # layers they own; the repaint's walk stops at a layer owner, so it never reads their clip_in.)
        def clip_in(child : Widget, own : Rect) : Rect?
            own
        end

        # Where this widget can show at all, in window space: the intersection of every ancestor's clip_for along
        # the chain, up to the first overlay (a popup is clipped by nothing above it) - or nil for no limit. A
        # clip that excludes everything is an EMPTY rect, never nil. What the compositor clips a layer to (its
        # owner's ancestor_clip) and what visible_bounds cuts by. `memo` shares the walk between the widgets of one
        # phase (a frame's occlusion, its composite): each widget's clip is computed once.
        def ancestor_clip(memo : Hash(Widget, Rect?)? = nil) : Rect?
            return nil if Layer.overlay?(self)
            parent = @parent || return nil
            if m = memo
                return m[self] if m.has_key?(self)
            end
            Widget::Counters.absolute_bounds_count &+= 1
            clip = Widget.intersect_clips(parent.ancestor_clip(memo), parent.clip_for(self))
            memo.try { |m| m[self] = clip }
            clip
        end

        # Whether this widget is a top-level widget of a layer it owns (its self-paint: Widget#layer_clip's owner rule)
        private def paints_on_own_layer? : Bool
            return true if (own = layer) && own.widgets.includes?(self)
            if (me = self).responds_to?(:each_owned_layer)
                me.each_owned_layer { |owned| return true if owned.widgets.includes?(self) }
            end
            false
        end

        # Where the widgets of this one's painting layer show it, in CONTENT space (absolute_bounds - before a Fitted's
        # scale), on a layer that repaints damage - the clip the repaint's walk gives it (LayerRenderer#
        # record_damage_entries): the clip_in of each ancestor down from the layer's TOP-LEVEL widget, seeded with what
        # that widget's parent shows it within (none when the parent is the layer's owner; an owner painted on its own
        # layer - a Popup - clips its children like any widget there). nil: no limit, or on no layer. The buffer
        # holds its widgets as this clips them; the owner's clip for its layer and the ones above it (ancestor_clip) are
        # the compositor's. The top-level widget is found by its render_layer, set where a layer's top-level widgets
        # are not its owner's descendants (a grid's sticky band cells and rulers, whose parent is the grid); elsewhere
        # the walk reaches the owner at the same point. The seed's owner rule is the walk's too: an owner painted on a
        # layer of its own (a Popup, a MenuBar, a StatusBar lists itself there; a ScrollView paints its scrollbars on its
        # scrollbar layer) is cut by nothing here - only by the compositor.
        # Walked up from here (O(depth) absolute_bounds each): for the validator and a caret, not for a walk.
        def layer_clip : Rect?
            CacheNode.note_position_read # where it sits decides what clips it
            return nil if paints_on_own_layer?
            return nil unless painted = painting_layer
            owner = painted.owner_widget
            # ...and such an owner is a widget of its layer like any other: it clips its children (the walk's rule)
            painted_owner = owner && painted.widgets.includes?(owner)
            clip = nil
            node = self
            while (up = node.parent) && (painted_owner || !up.same?(owner))
                clip = Widget.intersect_clips(clip, up.clip_in(node, up.absolute_bounds))
                break if up.same?(owner) || node.render_layer.same?(painted) # the owner, or the walk's seed
                node = up
            end
            clip
        end

        # nil is no limit; an empty intersection is an empty rect (at the first rect's corner), not nil.
        def self.intersect_clips(a : Rect?, b : Rect?) : Rect?
            return b unless a
            return a unless b
            a.intersection(b) || Rect.new(a.x, a.y, 0.0, 0.0)
        end

        # How much THIS widget shifts the given child when painting it. A widget that scrolls its
        # children keeps their laid-out bounds and moves the pixels instead, so a child's painted
        # position is its laid-out position minus this. Default: nothing moves.
        #
        # Per-CHILD, not per-widget, because the same parent shifts one child and not another: a
        # ScrollView's scrollbars stay put while its content scrolls, and a matrix's sticky cells
        # are moved by the matrix itself (their bounds hold the scroll). Only the shifting widget
        # knows which is which.
        def paint_shift_for(child : Widget) : Vec2
            Vec2.zero
        end

        # How much THIS widget SCALES the given child when painting it: the child's subtree is drawn
        # uniformly scaled by this factor about the child's own content origin (a fitted). Default 1.0.
        # Declared per child, like paint_shift_for and clip_for - the only declaration of a scale; the walks
        # below (viewport_bounds, to_window, to_content) apply it without naming a class.
        def scale_for(child : Widget) : Float64
            1.0
        end

        # A point p, scaled by f about c: where p is painted when what holds it is drawn at f about c.
        def self.scale_about(p : Vec2, c : Vec2, f : Float64) : Vec2
            Vec2.new(c.x + (p.x - c.x) * f, c.y + (p.y - c.y) * f)
        end

        # The inverse of scale_about. At f == 0 a collapsed image maps every point to its origin: no NaN or
        # infinity reaches a handler (a captured drag while the window collapses).
        def self.unscale_about(p : Vec2, c : Vec2, f : Float64) : Vec2
            return c if f == 0.0
            Vec2.new(c.x + (p.x - c.x) / f, c.y + (p.y - c.y) / f)
        end

        # The ADDITIVE part of the crossing between this widget's space and the window's: the sum of
        # `paint_shift_for` along the parent chain, up to the first overlay (a popup places itself in window
        # space: nothing above it shifts it). A layer's window position is its content rect minus it.
        #
        # Below a SCALE (scale_for != 1) no additive shift describes the crossing, so this must never be asked
        # there: it asserts so. That is the backstop behind a fitted's refusal of a layer owner inside it - such
        # an owner's Layer#bounds asks this and fails loud instead of compositing silently in the wrong place.
        # Points cross with to_window / to_content, rects with viewport_bounds: those scale.
        def enclosing_scroll : Vec2
            x = 0.0
            y = 0.0
            node : Widget = self
            current = @parent
            while current && !Layer.overlay?(node)
                Widget::Counters.absolute_bounds_count &+= 1
                assert(current.scale_for(node) == 1.0,
                    "enclosing_scroll asked of #{path_id}, below the scale of #{current.class.name.split("::").last}" \
                    "##{current.path_id}: a scaled space has no additive shift (cross with to_window / to_content)")
                shift = current.paint_shift_for(node)
                x += shift.x
                y += shift.y
                node = current
                current = current.parent
            end
            Vec2.new(x, y)
        end

        # A point of MINE, placed on the window. Use it for anything that leaves the widget tree:
        # an overlay, a menu position, a ghost - they are drawn by the window, not by the scroller.
        # Innermost step first: each parent scales its child about the child's origin (scale_for), then
        # shifts it (paint_shift_for).
        def to_window(point : Vec2) : Vec2
            x = point.x
            y = point.y
            node : Widget = self
            current = @parent
            while current && !Layer.overlay?(node)
                Widget::Counters.absolute_bounds_count &+= 1
                if (f = current.scale_for(node)) != 1.0
                    p = Widget.scale_about(Vec2.new(x, y), node.absolute_bounds.position, f)
                    x = p.x
                    y = p.y
                end
                shift = current.paint_shift_for(node)
                x -= shift.x
                y -= shift.y
                node = current
                current = current.parent
            end
            Vec2.new(x, y)
        end

        # A window point, brought into MY space - the space `bounds` and `absolute_bounds` live in.
        # This is what a widget's mouse handlers are given, so `point - absolute_bounds` is correct
        # without anyone having to think about scrolling or scaling. The inverse of to_window: the
        # outermost step first, each undone (the shift added back, then the scale undone).
        def to_content(point : Vec2) : Vec2
            parent = @parent
            return point if parent.nil? || Layer.overlay?(self)
            Widget::Counters.absolute_bounds_count &+= 1
            q = parent.to_content(point)
            shift = parent.paint_shift_for(self)
            q = Vec2.new(q.x + shift.x, q.y + shift.y)
            if (f = parent.scale_for(self)) != 1.0
                q = Widget.unscale_about(q, absolute_bounds.position, f)
            end
            q
        end

        # Widget invalidation state (Clean, NeedsRender, NeedsLayout)
        property state : WidgetState

        # The layer painting_layer answers for this subtree (set by VirtualMatrix on its cells: the content layer or a
        # sticky band), which dirty-marking follows too
        property render_layer : Layer?

        # Enabled state. A DISABLED WIDGET DOES NOT ACT, NOR DOES ANYTHING IN IT: a widget acts only while it and its
        # whole chain are enabled (acts?: its parent, up to the root; a popup's anchor - acts_within) - a disabled
        # container disables its subtree, as in Qt and GTK, and a list or a menu's dropdown is its box's or its menu's.
        # NOR DOES ONE THAT IS NOT SHOWN (acts? again: a closed panel's widgets, a hidden Tabs page's, a collapsed
        # TreeNode's - as in Qt). Shown is derived from the chain, with no exception: a container shows a child unless
        # it says otherwise (shows?), so a closed menu's items are shown through its label (their chords are their
        # clicks) and hidden with it (a menu on a hidden page). A disabled one renders (dimmed where it has text: Button, Checkbox, ComboBox,
        # MultiComboBox, MenuItem, TabHeader, TreeNodeHeader read chain_enabled?) but nothing a user does makes it act.
        # An ACT is whatever a user's input makes the widget change or run for its app: its value, its selection or
        # cursor, its geometry (a panel's move, resize or maximize, a split's bar, a grid's line), a popup it opens or a
        # pick in it, a drag it starts or a drop it takes, an app callback (a click, a cell's activation). Every act
        # runs through the one gate (Widget#act: a click through trigger_click, a combo's open, a pick in its list, a
        # grid's press and a cell's activation, a panel's frame press, a split's drag, a drag's start - and the drag
        # lasts only while its source acts, DragManager#follow_pointer -, a menu's hover-open, an app's shortcut action
        # registered in a panel - the panel's act, ShortcutManager; a drop target's question DragManager#accept_reason).
        # It never takes the keyboard (takes_keyboard?; one that stops acting while it holds the keyboard keeps it and
        # hears nothing - FocusManager#listener - uses no Escape - consumes_escape? - and keeps its focus flash), and
        # the shortcut it shows fires nothing, leaving the chord to the next that acts (ShortcutManager). NOT acts, so
        # not gated: what shows where the pointer is (hover), what moves the view and not the widget (a scroll), the
        # raise of the panel a press lands in, a right-click (it opens a context menu: its handler's, not the widget's),
        # and a list's or menu's close (Escape, a click outside or on an open menu's label closes it:
        # App#dismiss_menus). The raw mouse handlers (on_mouse_down / on_mouse_up) hear such a press for those; what it
        # would make the widget do goes through act.
        #
        # Tracked, with the widget's link: a to_primitives that asks chain_enabled? captures ONE node, the widget's
        # chain node (@chain_node: its own flag AND its next link's chain node - a chain of nodes mirroring the act
        # chain, each touched by a change of its flag or its link). A container disabled in place repaints what it dims
        # (in its anchored popups too: the change propagates down the nodes), and so does a widget moved under another
        # chain (a kept widget re-added, a list re-anchored); a render depends on its own node only, so a top link's
        # node has its next links' nodes as dependents, not every render below it. The node is made by the first such
        # read: a build makes thousands of widgets no render asks, and those pay nothing for it
        # (spec/core/act_tracking_cost_spec.cr).
        @enabled : Bool = true
        # The widget's other flags share @enabled's word (declared here for that: a build makes every widget)
        @focus_highlighted : Bool = false
        @proxy_focused : Bool = false
        @dead : Bool = false
        @linked_to : Bool = false # a link ever named it its parent or anchor (note_linked_to): refuse_cycle
        @chain_node : Cached(Bool)? = nil

        # The widget's own flag (what dims and gates is the chain's: chain_enabled?, acts?)
        def enabled? : Bool
          @enabled
        end

        def enabled=(value : Bool)
          return if @enabled == value
          @enabled = value
          act_changed
        end

        # This widget's next link changed (a parent, a popup's anchor): what read its chain reads it again
        protected def chain_moved : Nil
          act_changed
        end

        # Nothing to tell while no render read it
        private def act_changed : Nil
          @chain_node.try(&.touch)
        end

        # Focus highlight state (for flashing animation when widget has keyboard focus)
        # Managed by FocusFlashController for the widget holding the keyboard (only one that paints the flash:
        # paints_focus_flash?, as each toggle costs a frame) - and by ComboBoxPopup for its items, which it flashes
        # itself. Widgets should not set this directly (@focus_highlighted, declared beside @enabled)

        # Whether to_primitives draws the keyboard focus flash (FocusFlashController). The flash runs only on a widget
        # that says so - a toggle marks it for render, a frame that paints nothing new on any other
        # (spec/input/focus_flash_painters_spec.cr holds every focusable widget to its answer).
        def paints_focus_flash? : Bool
            false
        end

        def focus_highlighted? : Bool
            @focus_highlighted
        end

        def focus_highlighted=(value : Bool)
            return if @focus_highlighted == value
            @focus_highlighted = value
            mark_needs_render
        end

        # The Dynamic-policy primitive cache as a pull node. Its recompute is
        # to_primitives(@primitives_bounds), which AUTO-CAPTURES theme/zoom (Sources) it reads; content
        # and layout are signalled via touch() from mark_needs_render / mark_needs_layout. Lazily created
        # on first render.
        @primitives_node : Cached(Array(DrawPrimitive))? = nil
        @primitives_bounds : Rect = Rect.new(0.0, 0.0, 0.0, 0.0)

        # Last constraints used for layout (for incremental layout optimization)
        # If current constraints match and widget is clean, layout can be skipped
        @last_constraints : BoxConstraints?

        # The zoom and font at the last layout (Widget.measure_epoch: either moving forces a re-layout)
        @last_measure_epoch : UInt64 = 0

        # Per-widget revision axes for the primitive cache.
        # content_rev bumps on mark_needs_render (visual change), layout_rev on mark_needs_layout
        # (size/structure). Summed with the global Theme.theme_rev + FontSizing.zoom_epoch they form
        # the validity key (see primitive_cache_rev) — replacing `needs_render? || nil`, which was
        # blind to theme/zoom swaps that issue no mark_needs_render.
        @content_rev : UInt64 = 0
        @layout_rev : UInt64 = 0

        def initialize(@id : String? = nil)
            @parent = nil
            @children = [] of Widget
            @bounds = Rect.zero
            @state = WidgetState::NeedsLayout
            @render_layer = nil
        end

        # Path-based ID for hierarchical identification (ImGui-inspired)
        # Example: "window/toolbar/save_button"
        def path_id : String
            if @parent
                parent_path = @parent.not_nil!.path_id
                my_segment = @id || label || self.class.name.split("::").last
                "#{parent_path}/#{my_segment}"
            else
                @id || label || self.class.name.split("::").last
            end
        end

        # Label for display/identification (can be overridden)
        def label : String?
            nil
        end

        # ONE LIST: a widget is in at most one parent's @children, once - its parent's (a parent link with no list
        # membership is legal: a Window's overlays, a closed Menu's items, a VirtualMatrix's overlay and ruler widgets).
        # Every link and list write lives here: adopt, link_unlisted, unlist, unlist_all, unlink - and clear_children
        # and the dispose walk, which empty a list after leaving or disposing every child (the link's setter is
        # protected). add_child MOVES a widget another
        # parent lists (that parent drops it and marks needs-layout; nothing retires - it is still in a tree); a re-add
        # to the same parent moves it to the end.
        def add_child(child : Widget)
            live = live_moves? && in_live_tree?
            was_live = live_moves? && !live && child.in_live_tree? # moved out of it? (into it: what waits joins)
            adopt(child)
            after_adopt(child, live, was_live)
        end

        # Whether an add outside a build may move a widget into or out of the live tree (in_live_tree?): a build's adds
        # go into the tree no App holds yet, and its install joins it whole (App#root=)
        protected def live_moves? : Bool
            !LiveApps.building?
        end

        # A widget's name in a refusal, without walking its parents (a cycle would loop there)
        protected def one_list_name : String
            "#{self.class.name.split("::").last}##{@id || object_id}"
        end

        # Take `child` into this widget's list (at `at`, an index into the list after the child left its old place; nil:
        # the end) and link it. Refused, before anything changes: a dead widget (disposed: its children are gone), the
        # widget itself, an ancestor of it (a cycle: refuse_cycle).
        protected def adopt(child : Widget, at : Int32? = nil) : Nil
            if child.dead?
                raise ArgumentError.new("#{child.one_list_name} is dead: it was disposed (a build left it out of the " \
                                        "tree, or its overlay closed) - build a new instance or keep it in every build")
            end
            refuse_cycle(child)
            detach_from_previous(child)
            child.parent = self
            at ? @children.insert(at, child) : (@children << child)
        end

        # What add_child does after adopt (set_content shares it): the duplicate-id warning (the child itself is no
        # duplicate), its subtree's rejoin, the live tree joined (`live`: this widget is in it) or left (`was_live`: the
        # child was in it before the add), its build, the layout mark
        private def after_adopt(child : Widget, live : Bool, was_live : Bool) : Nil
            if child_id = child.id
                if @children.any? { |sibling| !sibling.same?(child) && sibling.id == child_id } &&
                   Widget.report_duplicate_id?(path_id, child_id)
                    if Widget.enable_warnings
                        STDERR.puts "WARNING: Duplicate widget ID '#{child_id}' among siblings of #{self.class.name}"
                        STDERR.puts "  find() answers the first; a rebuild matches them to the old ones in order."
                    end
                end
            end
            # Whatever of the added subtree left a tree before (by a remove of it or of an ancestor: its layers
            # retired, its pull nodes released) is back - idempotent: each layer's own state says so.
            child.rejoin_tree(live)
            child.leave_live_tree if was_live

            # Auto-trigger build for composite widgets (only once)
            unless child.built?
                child.mark_built
                child.build
            end

            mark_needs_layout
        end

        # The parent `child` has now lets it go from its list (with its layout mark, when the list held it; its own
        # widget: no mark - the add marks). Not a leave: the child stays in a tree.
        private def detach_from_previous(child : Widget) : Nil
            return unless previous = child.parent
            previous.mark_needs_layout if previous.unlist(child) && !previous.same?(self)
        end

        # Link `child` to this widget without listing it: a widget it shows outside @children (an overlay, a matrix's
        # overlay and ruler widgets, a closed Menu's items). Refused, before anything changes: a cycle (refuse_cycle).
        protected def link_unlisted(child : Widget) : Nil
            refuse_cycle(child)
            child.parent = self
        end

        # NO LINK CLOSES A CHAIN - neither the parent chain nor the act chain (acts_within: the parent; a popup's anchor
        # first). Asked by both writers of a parent link, adopt and link_unlisted, before anything changes (the anchor's
        # writer, Popup#anchor=, asks its own side): `child` linked under this widget is refused when it is this widget,
        # when it is on this widget's parent chain, or when its next act link after the link (act_link_under: this
        # widget, unless it is a popup acting from its anchor) acts within it. The chains are the only witnesses: an
        # ancestor may hold the widget below it with no list membership (a closed Menu's items, a Window's overlays, a
        # matrix's chrome). A widget no link ever named as parent or anchor is on nobody's chain; the bit (linked_to?)
        # only ever errs towards walking - so a freshly built leaf costs no walk; else O(depth), each chain once.
        private def refuse_cycle(child : Widget) : Nil
            return unless child.same?(self) || (child.linked_to? && closes_chain?(child))
            why = if child.same?(self)
                      "itself"
                  elsif widget_in_tree?(child)
                      "it is an ancestor of it"
                  else
                      "it acts within it"
                  end
            raise ArgumentError.new("#{child.one_list_name} cannot be added to #{one_list_name}: #{why} (a cycle)")
        end

        # Whether linking `child` (some link named it) under this widget closes a chain: this widget's parent chain, or
        # the act chain from the child's next act link after the add, reaches it (refuse_cycle)
        private def closes_chain?(child : Widget) : Bool
            Counters.cycle_walks &+= 1
            widget_in_tree?(child) || closes_act_chain?(child)
        end

        # The act half of closes_chain?. Out of the adopt (NoInline): inlined, it costs every fresh child's add
        # registers (measured: +3..4 Ir each)
        @[NoInline]
        private def closes_act_chain?(child : Widget) : Bool
            # past this widget the act chain is its next act link's: none (a root, unanchored) - nothing to walk; the
            # child's own next link is then this widget (on no chain but its own) or its anchor (no link changes)
            return false unless acts_within
            !!child.act_link_under(self).try(&.within?(child))
        end

        # The next link of this widget's act chain (acts_within) once `parent` is its parent: the parent (a popup's
        # anchor first, Popup#act_link_under)
        protected def act_link_under(parent : Widget) : Widget?
            parent
        end

        # `child` out of this list (no mark). The ends first: a list re-added in order or in reverse finds each child
        # there - then a scan. True when the list held it.
        protected def unlist(child : Widget) : Bool
            i = if @children.first?.same?(child)
                    Counters.detach_scan_steps &+= 1
                    0
                elsif @children.last?.same?(child)
                    Counters.detach_scan_steps &+= 2
                    @children.size - 1
                else
                    @children.index do |c|
                        Counters.detach_scan_steps &+= 1
                        c.same?(child)
                    end
                end
            return false unless i
            @children.delete_at(i)
            true
        end

        # Every child of `gone` out of this list in one pass (no mark, no unlink): a grid letting many cells go at once
        protected def unlist_all(gone : Set(Widget)) : Nil
            Counters.detach_scan_steps &+= @children.size
            @children.reject! { |child| gone.includes?(child) }
        end

        # `child`'s link cleared - only while it is this widget. True when it was.
        protected def unlink(child : Widget) : Bool
            return false unless child.parent.same?(self)
            child.parent = nil
            true
        end

        # Remove child widget. It leaves the tree: the layers its subtree owns retire (their surfaces are released and
        # they leave the registry, keeping their widgets) - a layer stays registered only while its owner is in a
        # tree. Added again - it, or any widget of its subtree - the added subtree's layers rejoin (add_child) and paint
        # afresh. Not this widget's child: nothing happens.
        def remove_child(child : Widget)
            return unless unlist(child)
            mark_needs_layout
            release_child(child)
        end

        # Clear all children (each leaves the tree, as remove_child says)
        def clear_children
            @children.each { |child| release_child(child) }
            @children.clear
            mark_needs_layout
        end

        # `child`, just dropped from @children, leaves the tree (its link is this widget's - one list)
        private def release_child(child : Widget) : Nil
            child.leave_tree(from: self) if unlink(child)
        end

        # THE ONE LEAVE: this widget left its tree (remove_child / clear_children, a closed overlay, an orphaned one).
        # Its subtree's layers retire (surfaces released, out of the registry) and its widgets let go of their pull
        # nodes (release_subtree: the global zoom/theme Sources stop holding them) - what a rebuild's cleanup does for
        # a subtree that left, done at the leave, since no rebuild may follow. `terminal`: it will not come back (a
        # closed overlay, a replaced root, a released app) - as a rebuild's discarded tree: dispose_subtree tells it it
        # leaves for good (a matrix hands its adapter's cells back: their layers retire, kept for the adapter), severs
        # its links and marks it dead; then each layer of it still registered is RELEASED (Layer#release), not retired:
        # its surface, and the widgets standing on it that no list reaches (a grid's overlays and rulers) and `keep`
        # does not - they would stay dependents of the global Sources. Nothing marks a widget that left: whatever of it
        # is added again rejoins (add_child: rejoin_subtree). `from`: the widget it left (its parent until now; none
        # for a replaced root) - the FocusManager hears it, so a keyboard whose holder leaves with this subtree goes
        # back to the nearest focus scope still in the tree (FocusManager#leaving). `keep`: the tree that stays (by
        # default `from`; a replaced root's successor), whose widgets a released layer only lets go of.
        def leave_tree(terminal : Bool = false, from : Widget? = nil, keep : Widget? = from) : Nil
            if from && (fm = Widget.focus_manager?)
                fm.leaving(from) { leave_subtree(terminal, keep) }
            else
                leave_subtree(terminal, keep)
            end
        end

        private def leave_subtree(terminal : Bool, keep : Widget?) : Nil
            return leave_for_good(keep) if terminal
            each_layer_in_subtree(&.retire)
            release_subtree
        end

        # Its own method: the captured block below closes over `layers`, and a method holding such a closure makes its
        # context on every call - a leave that may come back allocates nothing (act_tracking_cost_spec)
        # Every step is attempted (CrymbleUI.attempt) - the dispose, then each layer's release - and the first failure is
        # raised after all. A layer's release runs app hooks too: it disposes the widgets standing on it that no list
        # reaches and the dispose left alive - a grid's overlays and rulers, and an app's child taken out of a layer's
        # owner (a LayerBox's, a ScrollView's content) that stays on the layer until the next layout. Whatever one
        # raises, no other layer stays registered.
        private def leave_for_good(keep : Widget?) : Nil
            layers = [] of Layer
            each_layer_in_subtree { |layer| layers << layer }
            failure = CrymbleUI.attempt { dispose_subtree }
            layers.each do |layer|
                CrymbleUI.attempt { layer.release(keep) if layer.registered? }.try { |ex| failure ||= ex }
            end
            failure.try { |ex| raise ex }
        end

        # Instrumentation (specs read them; reset by the spec that reads). layout_marks: calls of mark_needs_layout.
        # detach_scan_steps: list elements looked at while a child is taken off its previous parent's list.

        # Mark widget as needing layout (structural change)
        # This implies rendering will also be needed. The mark walks up to the first widget whose caller uses no size
        # of it (a RELAYOUT BOUNDARY, Flutter's: a layered child, an overlay - parent_uses_size false at its last
        # layout): that one is laid out again where it was last given, by the flush (its held answers asked again
        # first), and nothing above it is marked.
        def mark_needs_layout : Nil
            Counters.layout_marks &+= 1
            @state = WidgetState::NeedsLayout
            @layout_rev &+= 1             # bump layout axis
            @primitives_node.try(&.touch) # signal the pull node (layout is an intrinsic change)

            if relayout_boundary?
                @layout_told = true
                @placement_told = true
                enqueue_layout_pending
            else
                # Invalidate cached constraints (forces re-layout even if constraints unchanged)
                invalidate_last_constraints

                @parent.try &.mark_needs_layout
            end

            # Propagate to containing layer ONLY if already laid out
            # Skip during initial build phase (bounds not set yet) - massive performance win
            # After first layout, layer propagation keeps rendering in sync with layout changes
            propagate_to_layer if laid_out?
        end

        # Mark widget as needing render (visual change only)
        # Does not trigger layout unless already needed
        def mark_needs_render : Nil
            Counters.mark_render_count &+= 1 # the propagation (Counters)
            @content_rev &+= 1  # bump content axis (any visual change)
            @primitives_node.try(&.touch) # signal the pull node (content is an intrinsic change)
            # Don't downgrade from NeedsLayout to NeedsRender
            @state = WidgetState::NeedsRender if @state == WidgetState::Clean

            # The layer's pass diffs its record: it repaints this widget's span, and with it whatever of the
            # widget's children that span shows (they paint over it, parent-first). O(1) walks for a leaf change.

            # Propagate to containing layer (replaces parent propagation for rendering)
            # Layer propagation handles the hierarchy - no need to propagate up parent chain
            propagate_to_layer
        end

        # Propagate state change to the layer that paints this widget: its render_layer (a matrix cell, painted into
        # the content layer or a sticky band), the layer it owns (WindowPanel, MenuBar, Popup, LayerBox: its content),
        # else painting_layer - so a widget nested in a sticky header cell marks the band, not the matrix's content.
        private def propagate_to_layer
            return unless layer = @render_layer || self.layer || painting_layer
            if @state == WidgetState::NeedsLayout
                layer.mark_needs_layout # disables viewport culling for new widgets
            else
                layer.mark_needs_render # its pass finds the change by its record
            end
        end

        # The node-driven layer enqueue. The widget's primitives node calls this
        # (via on_dirty) when it goes value-stale, marking this widget's layer for a pass.
        # Reuses propagate_to_layer, so the layer is marked exactly as the push path marks it (a widget that
        # needs layout drops a pending resize move) — they coexist idempotently with the push.
        protected def enqueue_dirty_to_layer : Nil
            propagate_to_layer
        end

        # Widget property macros — two concerns, two macros:
        #
        #   reactive_property  — a reactive VALUE (the workhorse). A tracked Source(T): read it in
        #                        to_primitives and it auto-captures; a change re-renders.
        #   reconcile_property — non-reactive infrastructure that must survive a DSL rebuild (a managed
        #                        Widget ref). A plain ivar, carried across the rebuild — NOT a value. (A widget's
        #                        own Layer needs neither: it carries by its type - auto_copy_reconcile_properties.)
        #
        # Usage:
        #   reactive_property text : String                              # read while painting AND while measuring
        #   reactive_property mode : Mode = Mode::None, reconcile: true   # value survives a rebuild
        #   reconcile_property overlay_widget : OverlayWidget?            # carried object ref, not reactive
        #   reconcile_property drag_from : Float64 = 0.0, setter: :private # only the class itself writes it
        #
        # `setter:` (both macros): the setter's visibility - :public (the default), :protected or :private - for a
        # field its own class alone writes (a gesture's state); the getter stays public.

        # reactive_property: the unified reactive field. The field is a tracked Source(T) — the getter
        # reads it (so to_primitives AUTO-CAPTURES it → the primitives node depends on it; a measure's read
        # registers the widget measuring as its LAYOUT READER - layout_input.cr), the setter notifies (→ node
        # stale → the on_dirty callback enqueues this widget; → the layout readers re-ask their answers). No
        # manual mark and no declaration: where it is read decides the channel, and the equality gate
        # suppresses no-op writes.
        #   reconcile: true → @[Reconcile] + a PLAIN build-shadow (the @[Reconcile] copy compares it by ==;
        #                     a Source-typed shadow would compare by identity and never reconcile), so the
        #                     value survives a DSL rebuild.
        macro reactive_property(declaration, reconcile = false, setter = :public)
            {% raise "reactive_property #{declaration}: setter: is :public, :protected or :private" unless [:public, :protected, :private].includes?(setter) %}
            {% if declaration.is_a?(TypeDeclaration) %}
                {% if reconcile %}
                    @[::CrymbleUI::Reconcile]
                {% end %}
                {% if !declaration.value.is_a?(Nop) %}
                    @{{declaration.var}} : ::CrymbleUI::Source({{declaration.type}}) = ::CrymbleUI::Source({{declaration.type}}).new({{declaration.value}})
                    {% if reconcile %}
                        @_build_{{declaration.var}} : {{declaration.type}} = {{declaration.value}}
                    {% end %}
                {% else %}
                    @{{declaration.var}} : ::CrymbleUI::Source({{declaration.type}})
                {% end %}

                # (inline: outside a computation - a paint - a read costs what a plain Source read does)
                @[AlwaysInline]
                def {{declaration.var}} : {{declaration.type}}
                    if %reader = ::CrymbleUI::Widget.reading
                        %reader.note_read(@{{declaration.var}})
                    end
                    @{{declaration.var}}.get
                end

                # (an equal write is no write: nobody is told, and a layout making one lays nobody out)
                {% if setter == :private %}private {% elsif setter == :protected %}protected {% end %}def {{declaration.var}}=(value : {{declaration.type}}) : Nil
                    ::CrymbleUI::Widget.note_layout_write(self) if @{{declaration.var}}.set(value)
                end
            {% end %}
        end

        # reconcile_property: non-reactive carry-over for infrastructure that must survive a DSL rebuild
        # but is NOT a reactive value — a managed Layer/Widget ref (content_layer, cursor_overlay_widget,
        # VirtualMatrix's proxy_edit). A plain ivar (NOT a Source): Source-wrapping a managed object would be a
        # dishonest abstraction and buys no auto-capture (these are never read in to_primitives). The field
        # is carried from the old widget on rebuild via @[Reconcile] (see auto_copy_reconcile_properties).
        # When a default exists, a @_build_<name> shadow gates the copy (app-wins-if-changed); without a
        # default it is always carried. Reactive VALUES use reactive_property(reconcile: true) instead.
        macro reconcile_property(declaration, setter = :public)
            {% raise "reconcile_property #{declaration}: setter: is :public, :protected or :private" unless [:public, :protected, :private].includes?(setter) %}
            {% if declaration.is_a?(TypeDeclaration) %}
                @[::CrymbleUI::Reconcile]
                {% if !declaration.value.is_a?(Nop) %}
                    @{{declaration.var}} : {{declaration.type}} = {{declaration.value}}
                    @_build_{{declaration.var}} : {{declaration.type}} = {{declaration.value}}
                {% else %}
                    @{{declaration.var}} : {{declaration.type}}
                {% end %}

                def {{declaration.var}} : {{declaration.type}}
                    @{{declaration.var}}
                end

                {% if setter == :private %}private {% elsif setter == :protected %}protected {% end %}def {{declaration.var}}=(value : {{declaration.type}})
                    @{{declaration.var}} = value
                end
            {% end %}
        end

        # theme_property: a theme-derived Color that resolves LIVE.
        # Stores nil by default → the getter falls back to Theme.current.<theme_key> at READ time, so
        # a Theme.set recolors the widget immediately (paired with theme_rev invalidating the cache).
        # An explicit value (constructor arg or setter) is stored and WINS. This is the Flutter/ImGui
        # idiom: read the theme role at render, an explicit override takes precedence.
        # IMPORTANT: to_primitives MUST read the getter (`name`), never the `@name` ivar — the ivar is
        # the nullable override store, not the resolved color.
        macro theme_property(name, theme_key)
            # Stores nil (follow theme), a concrete Color (sticky override), or a live ThemeColorRef
            # (a different theme key, resolved at read time — see Theme.ref).
            @{{name.id}} : ThemeColor? = nil

            def {{name.id}} : Color
                v = @{{name.id}}
                case v
                in ThemeColorRef then v.resolve
                in Color         then v
                in Nil           then Theme.current.{{theme_key.id}}
                end
            end

            def {{name.id}}=(value : ThemeColor?)
                @{{name.id}} = value
                mark_needs_render
            end
        end

        # Check if widget needs rendering. For a node-backed (Dynamic, rendered) widget
        # this is NODE-DERIVED — render is needed iff the primitives cache is stale (a Source.set or a
        # touch invalidated it). This is more precise than the @state flag (which a Source-backed setter
        # no longer sets). Never / not-yet-rendered widgets fall back to the @state flag.
        def needs_render? : Bool
            if node = @primitives_node
                !node.valid?
            else
                @state >= WidgetState::NeedsRender
            end
        end

        # Check if widget needs layout
        def needs_layout? : Bool
            @state == WidgetState::NeedsLayout
        end

        # Half-pixel slack for the "did I fill?" test below. Erring toward "filled" (< EPS below max ⇒
        # treat as filling ⇒ re-layout) is the SAFE direction: at worst we re-layout a body that would
        # have been stable; the unsafe direction (skipping a fill body) would leave it the wrong size.
        LAYOUT_FILL_EPS = 0.5

        # Does this widget's child arrangement depend on the incoming constraint's AVAILABLE space, beyond
        # just its own resulting size? A wrapping/packing layout (FlowLayout) does — it re-packs rows
        # against max_width, so a width change can change its layout even though its own size stayed a
        # sub-max "widest row". Such a widget must NOT take the can_skip_layout? relaxation branch (which
        # assumes a sub-max body is intrinsic and unaffected by more space); it skips only on identical
        # constraints. Default false. Override → true to opt out of relaxation.
        #
        # Declaring it is NOT enough on its own: the skip that matters happens at an ANCESTOR, which
        # returns before this widget's layout() is ever reached. The closure below is what carries the
        # declaration upward.
        def layout_depends_on_available_space? : Bool
            false
        end

        # The SUBTREE closure of layout_depends_on_available_space? — true iff this widget or any
        # descendant re-arranges against the available space. This, not the own-only predicate, is what
        # can_skip_layout? must consult: a container whose own size is sub-max would otherwise take the
        # relaxation branch and never call the wrapping descendant that needed the re-flow (the filter
        # chip list that stopped re-packing when its panel was widened).
        #
        # Recomputed bottom-up at the end of every non-skip layout(), where children's flags are already
        # fresh. Sound by induction: a child either re-laid-out this pass, or skipped — and a skip means
        # its subtree is unchanged, so its flag still holds. Any structural change marks the whole
        # ancestor chain NeedsLayout (add_child/remove_child/clear_children), which precedes the skip check.
        #
        # Seeded TRUE so the unsafe direction (a stale false ⇒ a wrongly skipped re-flow) is unreachable
        # by construction rather than by audit: a widget that has never completed a layout already fails
        # can_skip_layout? via needs_layout?/@last_constraints, so the conservative seed costs nothing and
        # the first real layout replaces it. zero_bounds! clears it — see there for why that is exact.
        #
        # Scope: the closure is over @children, so a widget that lays out NON-children is outside it and
        # must opt out itself. The known cases are the popup/overlay ones — Menu (which also empties
        # @children into @menu_items during perform_layout), PopupHost, Window's @overlays — and they are
        # safe for a different reason than layer ownership (Menu owns no layer): Window#perform_layout
        # lays out EVERY overlay on every pass, and App#prepare_layout only enters that pass when the
        # root needs layout, so the root never takes a skip branch. Nor can a host's skip strand its
        # popup's position: the popup places itself from its anchor (Popup#placed_position) and follows
        # it every frame (Window#follow_anchors).
        getter? subtree_layout_depends_on_available_space : Bool = true

        # Re-close the dependency over the CURRENT children. Widget#layout does this for every widget it
        # lays out; this is the escape hatch for containers that populate @children outside
        # add_child/remove_child (VirtualMatrix's virtualized cells), where the bottom-up pass can
        # otherwise miss a child that appeared after the container was laid out.
        protected def refresh_subtree_layout_dependency : Nil
            was = @subtree_layout_depends_on_available_space
            @subtree_layout_depends_on_available_space =
                layout_depends_on_available_space? || @children.any?(&.subtree_layout_depends_on_available_space?)
            return if was || !@subtree_layout_depends_on_available_space
            # A false→true flip OUTSIDE a layout pass — the escape-hatch case, where cells arrive from
            # pre_render_flush after this widget was already laid out — has to reach the ANCESTORS too.
            # Writing the flag locally would leave one of them holding a stale false and skipping the
            # subtree that just became re-flow-dependent: the very defect this closure exists to prevent,
            # moved one level up. Stops at the first ancestor that already knows, so it costs O(depth)
            # once, on the frame the wrapping descendant appears.
            each_ancestor do |ancestor|
                break if ancestor.subtree_layout_depends_on_available_space?
                ancestor.mark_needs_layout
            end
        end

        # Check if layout can be skipped (incremental layout optimization).
        # Skips when the widget is clean, zoom and font are unchanged, and the new constraints can't change its
        # layout — either identical constraints, OR a RELAXATION the widget didn't use (its last size
        # still fits the new constraints and, in each axis whose max grew, it wasn't already filling the
        # old max). The relaxation case is what lets a floored panel's non-fill content skip a resize
        # grow (intrinsic body: size < max ⇒ a bigger max changes nothing); a fill body (size == max)
        # re-lays-out, since it grows into the new space.
        protected def can_skip_layout?(constraints : BoxConstraints) : Bool
            return false if needs_layout?
            return false if @last_measure_epoch != Widget.measure_epoch
            old = @last_constraints
            return false if old.nil?
            return true if old == constraints
            return false if subtree_layout_depends_on_available_space?

            sz = @bounds.size
            # On the grid (R1): the laid-out size is on it and the constraints are floats, so a size that rounded
            # UP within the max's own grid point still fits - the layout code converts constraints the same way.
            return false unless Fixed.snap_f(constraints.min_width) <= sz.width <= Fixed.snap_f(constraints.max_width)
            return false unless Fixed.snap_f(constraints.min_height) <= sz.height <= Fixed.snap_f(constraints.max_height)
            return false if constraints.max_width > old.max_width && sz.width >= old.max_width - LAYOUT_FILL_EPS
            return false if constraints.max_height > old.max_height && sz.height >= old.max_height - LAYOUT_FILL_EPS
            true
        end

        # Invalidate cached constraints (forces re-layout on next pass)
        protected def invalidate_last_constraints
            @last_constraints = nil
        end

        # Do this widget's children lie within its bounds? The -Dverify_bounds containment check asks. A
        # widget that draws a child SCALED (a fitted) answers false: its child's laid-out rect may exceed it,
        # but what is painted does not.
        def contains_children? : Bool
            true
        end

        # Polymorphic rendering control methods
        # These allow widgets to control their rendering behavior without
        # requiring type checks in the renderer

        # Should this widget be skipped entirely during rendering?
        # Used by widgets that can be hidden/closed (e.g., WindowPanel when closed)
        def skip_render? : Bool
            false  # Default: render everything
        end

        # A layer owner's deferred work (a grid's cell updates during a thumb drag, a panel's coalesced resize
        # relayout), run by the renderer once per frame at the turn of the owner's first layer, before that layer's
        # gate. It checks its own state and returns false at once when nothing changed - an idle owner costs nothing -
        # and true when it ran work that may mark or move; its marks then reach the gate of every layer it owns.
        def pre_render_flush : Bool
            false
        end

        # True when an Escape given to this widget now would abort an edit or close something the user sees. A host
        # that handles Escape BEFORE the focused widget (App#handle_escape) asks the focused widget first. Only a widget
        # that takes the keyboard uses an Escape (a holder disabled since hears none - FocusManager#listener); what it
        # uses it for, each editor answers for its own Escape branch (uses_escape?; a container that forwards keys, for
        # what it forwards to). Never overridden (a tripwire in spec/input/disabled_activation_spec.cr).
        def consumes_escape? : Bool
          takes_keyboard? && uses_escape?
        end

        # Whether this widget's Escape branch would act now, were it given one (consumes_escape?): false by default
        private def uses_escape? : Bool
          false
        end

        # Structural work the next input depends on, applied by App#finish_frame for a widget that
        # registered it (request_frame_before_input / register_input_flush) - whether or not it painted
        # this frame. True when something ran. Nothing by default.
        def flush_before_input : Bool
          false
        end

        # Build widget tree (declarative approach)
        # Subclasses override this to create their UI
        def build : Widget
            self
        end

        # THE QUERIES: what one widget asks another about its size. Each is a template like `layout`: the entry here
        # is final, a widget answers in its hook (perform_measure, perform_min_intrinsic_height/width), so every
        # question passes one place (spec/layout/query_template_spec.cr refuses a widget overriding an entry).

        # Each answers in this widget's own query context: what the hook reads registers it (the layout input channel,
        # layout_input.cr), and the answer is held with its asker.

        # The size this widget wants under `constraints`
        def measure(constraints : BoxConstraints) : Size
            answer_query(Query::Measure, constraints) { perform_measure(constraints) }
        end

        # Smallest height at which this widget still renders acceptably, at the given width
        def min_intrinsic_height(width : Float64) : Float64
            arg = BoxConstraints.new(min_width: 0.0, max_width: width, min_height: 0.0, max_height: 0.0)
            answer_query(Query::MinHeight, arg) { Size.new(perform_min_intrinsic_height(width), 0.0) }.width
        end

        # Smallest width at which this widget still renders acceptably, at the given height
        def min_intrinsic_width(height : Float64) : Float64
            arg = BoxConstraints.new(min_width: 0.0, max_width: 0.0, min_height: 0.0, max_height: height)
            answer_query(Query::MinWidth, arg) { Size.new(perform_min_intrinsic_width(height), 0.0) }.width
        end

        # The width this widget wants with nothing bounding it - what a grid sizes its columns from
        def natural_width : Float64
            answer_query(Query::NaturalWidth, BoxConstraints.new) { Size.new(perform_natural_width, 0.0) }.width
        end

        # Its share of a flex stack's main extent left over (FlexLayout), as a weight: 0, none - laid out at its natural
        # size (an Expanded answers its flex)
        def flex : Int32
            0
        end

        # The hook behind natural_width: the unbounded measure's width (RecursiveGrid keeps its column widths)
        def perform_natural_width : Float64
            measure(BoxConstraints.new).width
        end

        # Measure widget size given constraints (the hook behind `measure`)
        # Returns the size the widget wants to be
        abstract def perform_measure(constraints : BoxConstraints) : Size

        # Smallest height at which this widget still renders acceptably, at the given width.
        # Its own chain (NOT BoxConstraints-clamped like measure) so an unbounded request can't be
        # turned finite mid-compose. Default = the natural measured height — correct for LEAVES,
        # which can't shrink below their content. A CONTAINER with a shrinkable descendant (e.g. a
        # fill VirtualMatrix) MUST override, composing children's min the way its measure/perform_layout
        # stacks them; otherwise this default measures the greedy fill and the floor is wrong.
        def perform_min_intrinsic_height(width : Float64) : Float64
            h = measure(BoxConstraints.new(min_width: 0.0, max_width: width, min_height: 0.0, max_height: Float64::INFINITY)).height
            {% if flag?(:verify_bounds) %}
                if !@children.empty? && h > 100_000.0
                    STDERR.puts "[min_intrinsic_height] #{self.class.name} fell through to the greedy measure default (#{h.round(0)}) — a container with a shrinkable descendant needs an override"
                end
            {% end %}
            h
        end

        # The WIDTH dual of min_intrinsic_height: smallest width at which this widget still renders
        # acceptably, at the given height. Own chain (NOT BoxConstraints-clamped), default = the natural
        # measured width — correct for LEAVES. A CONTAINER with a width-shrinkable descendant (a fill
        # VirtualMatrix / ScrollView) MUST override, composing children's min the way measure/perform_layout
        # arranges them on the WIDTH axis; otherwise this greedy-measures the fill and the floor is wrong.
        def perform_min_intrinsic_width(height : Float64) : Float64
            w = measure(BoxConstraints.new(min_width: 0.0, max_width: Float64::INFINITY, min_height: 0.0, max_height: height)).width
            {% if flag?(:verify_bounds) %}
                if !@children.empty? && w > 100_000.0
                    STDERR.puts "[min_intrinsic_width] #{self.class.name} fell through to the greedy measure default (#{w.round(0)}) — a container with a width-shrinkable descendant needs an override"
                end
            {% end %}
            w
        end

        # A widget moved within its parent. Both layout paths funnel here so they cannot drift apart again.
        #
        # The move marks the LAYER, not this widget's primitives: they are local-space, the same wherever it sits, and
        # the layer's record repaints both places (the old span "left", the new one "appeared") - no clear. Only
        # primitives that READ the position - their node captured an absolute_bounds or layer_clip read
        # (CacheNode#reads_position?) - are re-derived: this widget's, and those of its descendants on the same layer,
        # which moved with it (their own bounds did not change, so nothing else tells them). On no layer at all, this
        # widget's are re-derived.
        private def note_position_change : Nil
            Widget::Counters.position_changes &+= 1 # instrumentation
            painted = painting_layer
            if painted && !primitives_read_position?
                propagate_to_layer
            else
                touch_for_position
            end
            painted.try { |l| touch_position_readers_below(l) }
        end

        # Whether this widget's primitives, as last derived, read its position
        protected def primitives_read_position? : Bool
            @primitives_node.try(&.reads_position?) || false
        end

        # A position-only move re-derives this widget's primitives
        protected def touch_for_position : Nil
            Widget.position_touch_probe.try(&.call(self))
            mark_needs_render
        end

        # This widget moved: re-derive the primitives of every descendant painted on `painted` that read a position -
        # O(subtree), on a move only. A descendant with a layer of its own paints its subtree there (its compositor
        # moves it whole), and one carrying another render_layer paints elsewhere.
        protected def touch_position_readers_below(painted : Layer) : Nil
            return if layer # its children paint on its own layer
            @children.each do |child|
                next if (own = child.render_layer) && !own.same?(painted)
                child.touch_for_position if child.primitives_read_position?
                child.touch_position_readers_below(painted)
            end
        end

        # Layout widget and children at given position
        # Template method: handles skip check, then delegates to perform_layout. It records who laid this widget out
        # and where (the flush lays it out there again), and the outermost layout ends with the flush of the told
        # widgets below it (layout_input.cr).
        def layout(constraints : BoxConstraints, position : Vec2, *, parent_uses_size : Bool = true)
            # THE LAYOUT GRID (Fixed): the incoming position goes onto the grid at ENTRY, on both paths, so the
            # skip path below compares snapped with snapped - an off-grid parent (one placing by float sums)
            # would otherwise move this widget, a background drop and a layer clear, on every pass.
            position = Vec2.new(Fixed.snap_f(position.x), Fixed.snap_f(position.y))
            enter_layout
            asker = Widget.computing
            unless asker.same?(self)
                asker.try(&.note_laid_out_other)
                @layout_asker = asker
                @parent_uses_size = parent_uses_size
            end
            given_before = @last_position
            @last_position = position
            Widget.layout_depth &+= 1
            begin
                run_layout(constraints, position, given_before)
            ensure
                Widget.layout_depth &-= 1
            end
            Widget.flush_pending_layouts(self) if Widget.layout_depth == 0
        end

        private def run_layout(constraints : BoxConstraints, position : Vec2, given_before : Vec2) : Nil
            # Skip layout if constraints unchanged and widget is clean
            if can_skip_layout?(constraints)
                # Just update position, skip full layout: it moves by what the position it is given moved (a widget
                # that places itself - a panel in its area, a panel's content below its title bar - keeps its place
                # in what it is given)
                old_pos = @bounds.position
                @bounds = Rect.new(old_pos + (position - given_before), @bounds.size)
                # Position changed → the layer's record repaints the old and the new span
                # (Pull-based: layer bounds auto-update via compute_bounds_for_layer.)
                note_position_change if old_pos != @bounds.position
                note_layout_end
                return
            end
            Widget::Counters.full_layouts &+= 1 # instrumentation

            # Set state to Clean first (before perform_layout)
            @state = WidgetState::Clean

            # Remember old geometry for change detection
            old_width = @bounds.width
            old_height = @bounds.height
            old_pos = @bounds.position

            # Re-judged by this layout; a skip keeps the fault, as it keeps the constraints that caused it
            @layout_fault = nil

            # Delegate to subclass implementation, in this widget's layout context: what it asks backs this layout
            @layout_serial = Widget.next_serial
            @laid_out_others = false
            clear_placement_told
            outer = Widget.frame
            Widget.frame = LayoutFrame.new(self, self, true, @layout_serial)
            begin
                perform_layout(constraints, position)
            ensure
                Widget.frame = outer
            end
            snap_bounds_to_grid

            # Invalidate primitive cache when size changes.
            # Cached primitives (e.g., fill_rect) use the old bounds dimensions and would
            # leave unfilled regions in the new, differently-sized span.
            if old_width != @bounds.width || old_height != @bounds.height
                mark_needs_render
                LayoutContext.sizes_moved = true
            end

            # …and when it merely MOVED. Compare the resulting bounds, not the `position` argument —
            # self-positioning widgets (WindowPanel::Content) ignore it.
            note_position_change if old_pos.x != @bounds.x || old_pos.y != @bounds.y

            # Verify bounds satisfaction: widget size must respect constraints.
            # Found by Z3 verification: Image, Expanded, TextInput violated this.
            {% if flag?(:verify_bounds) %}
              if constraints.max_width.finite? && @bounds.width > constraints.max_width + 0.5
                STDERR.puts "[BOUNDS] #{self.class.name}##{path_id} width #{@bounds.width.round(1)} > max #{constraints.max_width.round(1)}"
              end
              if constraints.max_height.finite? && @bounds.height > constraints.max_height + 0.5
                STDERR.puts "[BOUNDS] #{self.class.name}##{path_id} height #{@bounds.height.round(1)} > max #{constraints.max_height.round(1)}"
              end
              if @bounds.width < constraints.min_width - 0.5
                STDERR.puts "[BOUNDS] #{self.class.name}##{path_id} width #{@bounds.width.round(1)} < min #{constraints.min_width.round(1)}"
              end
              if @bounds.height < constraints.min_height - 0.5
                STDERR.puts "[BOUNDS] #{self.class.name}##{path_id} height #{@bounds.height.round(1)} < min #{constraints.min_height.round(1)}"
              end
              # Containment, the dual of the sibling no-overlap check. Stacks size themselves from
              # `measure` but advance their cursor by each child's post-layout bounds, so a child whose
              # laid-out extent exceeds its measured one no longer overlaps its sibling — it escapes the
              # PARENT instead, where a siblings-only check cannot see it.
              if contains_children?
                @children.each do |child|
                  if child.bounds.right > @bounds.width + 0.5 || child.bounds.bottom > @bounds.height + 0.5
                    Widget::Counters.containment_warnings &+= 1
                    STDERR.puts "[BOUNDS] #{self.class.name}##{path_id} child " \
                                "#{child.class.name.split("::").last}##{child.path_id} #{child.bounds} " \
                                "overflows parent #{@bounds.size}"
                  end
                end
              end
            {% end %}

            # Save constraints and the zoom and font (measure_epoch) for the next skip check
            @last_constraints = constraints
            @last_measure_epoch = Widget.measure_epoch

            # Re-close the available-space dependency over the subtree, now that perform_layout has
            # refreshed every child's own flag. Only on this path: a skipped subtree cannot have changed.
            refresh_subtree_layout_dependency
            note_layout_end
        end

        # THE LAYOUT GRID, after perform_layout: this widget's own bounds onto the 1/256 px grid - the position
        # again (a self-positioning widget ignores the one it was given) and the extent, EACH ON ITS OWN (x/w),
        # so `bounds.width == Fixed.from(the width perform_layout set)` whatever x is. Snapping the far edge
        # instead made the width depend on x and broke containment under an off-grid parent. A value the grid
        # cannot hold passes through unchanged: the unpaintable gates skip and report it.
        private def snap_bounds_to_grid : Nil
            b = @bounds
            snapped = Rect.new(Fixed.snap_f(b.x), Fixed.snap_f(b.y), Fixed.snap_f(b.width), Fixed.snap_f(b.height))
            @bounds = snapped unless snapped == b
        end

        # Why the last full layout gave up, or nil: one of this widget's own layout inputs (a bound, its padding
        # or spacing) cannot enter the layout grid. A faulted widget is skipped and reported once by the
        # unpaintable gates (LayerRenderer#widget_paintable?, with this text) and hides its subtree.
        getter layout_fault : String? = nil

        # Gives up this layout for `reason` (BoxConstraints#input_fault's "name value"): laid out at zero size
        # where it was placed, its subtree zeroed so no stale child paints, the fault kept until the next full
        # layout. The unpaintable channel, never a raise mid-layout - the frame and every sibling go on.
        def fault_layout!(position : Vec2, reason : String) : Nil
            @layout_fault = "#{self.class.name.split("::").last} layout input #{reason} cannot be converted to the layout grid; #{Fixed::REMEDY}"
            @bounds = Rect.new(position, Size.zero)
            @children.each(&.zero_bounds!)
        end

        # The end of a layout, on both paths: the layout-grid instruments only. Records, never changes, anything -
        # the bounds this layout left (Widget.layout_end_bounds, while a spec arms it) and, under -Dverify_bounds,
        # the sibling-overlap recorder (the sub-tolerance overlaps the no-overlap tripwire lets through) over the
        # children it placed.
        private def note_layout_end : Nil
            if record = Widget.layout_end_bounds
                record[object_id] = {self.class.name, @bounds}
            end
            {% if flag?(:verify_bounds) %}
                Testing::SiblingOverlapRecorder.after_layout(self)
            {% end %}
        end

        # Reposition for a resize move: translate this widget's bounds by (dx, dy) WITHOUT invalidating its
        # cached primitives or marking it. The pixels are moved by its LAYER, not by the caller: a grid's resize
        # (Layer#mark_needs_resize_shift) has the next damage pass move the buffer past the resized line and its
        # record with it (LayerRenderer#damage_buffer) - or, when it cannot, repaint the moved widget from the
        # record's diff. Contrast layout()'s position-only path, which marks it (note_position_change). Because
        # @bounds is parent-local, this shifts absolute_bounds (and every descendant's) by the same delta.
        def shift_bounds(dx : Float64, dy : Float64) : Nil
            @bounds = Rect.new(Vec2.new(@bounds.x + dx, @bounds.y + dy), @bounds.size)
        end

        # Perform actual layout (implemented by subclasses)
        # Called by layout() after skip check passes
        # Subclasses must set @bounds and layout children
        abstract def perform_layout(constraints : BoxConstraints, position : Vec2)

        # Auto-copy all @[Reconcile] annotated properties from old widget
        # Called by copy_state_from - widgets can override copy_state_from for custom logic
        # Note: reconcile_property always adds @[Reconcile]; reactive_property adds it only with
        # `reconcile: true`. Fields with a @_build_<name> shadow are gated (app-wins-if-changed);
        # fields without one (a no-default reconcile_property object ref) are always carried. A field that holds a
        # caller's bind: cell, on either widget, is never carried.
        protected def auto_copy_reconcile_properties(old_widget : Widget)
            # A WIDGET'S OWN LAYERS CARRY TO ITS RECONCILE SUCCESSOR, by the ivar's type - no annotation: every
            # instance variable holding a Layer the OLD widget owns is taken over and re-owned (its buffer and its
            # record go on, so a rebuild with nothing changed repaints nothing). A Layer the old widget only points at
            # (another widget's) is left alone; @render_layer is "where I am painted", never mine. A layer retired
            # before the carry rejoins the registry (it has no buffer then: it repaints whole, correctly).
            {% for ivar in @type.instance_vars %}
                {% if ivar.type.union_types.any? { |t| t.type_vars.any? { |v| v.union_types.any? { |u| u == ::CrymbleUI::Layer } } } %}
                    {% raise "#{@type}@#{ivar.name}: a collection of Layers is not carried by the own-layer rule - hold each own layer in its own ivar" %}
                {% end %}
                {% if ivar.name.stringify != "render_layer" && ivar.type.union_types.any? { |t| t == ::CrymbleUI::Layer } %}
                    {% if ivar.annotation(::CrymbleUI::Reconcile) %}
                        {% raise "#{@type}@#{ivar.name}: an own Layer is carried by its type - drop its @[Reconcile]" %}
                    {% end %}
                    if (carried = old_widget.as(typeof(self)).@{{ivar.name}}).is_a?(::CrymbleUI::Layer) && carried.owner_widget.same?(old_widget)
                        assert_no_constructor_layer(@{{ivar.name}}, carried)
                        @{{ivar.name}} = carried
                        carried.owner_widget = self
                        carried.register
                    end
                {% end %}
            {% end %}
            {% for ivar in @type.instance_vars %}
                {% if ivar.annotation(::CrymbleUI::Reconcile) %}
                    # A caller's cell (bind:) is never carried: neither onto a widget that holds a cell of its own
                    # (it may be another row's), nor from one that held a cell this build no longer passes.
                    unless bound_cell?(@{{ivar.name}}) || old_widget.bound_cell?(old_widget.as({{@type}}).@{{ivar.name}})
                    {% build_var = "_build_#{ivar.name}".id %}
                    {% has_build = @type.instance_vars.any? { |v| v.name == build_var } %}
                    {% if has_build %}
                        # Only reconcile if build value didn't change (app didn't change it)
                        if @{{build_var}} == old_widget.as({{@type}}).@{{build_var}}
                            @{{ivar.name}} = old_widget.as({{@type}}).@{{ivar.name}}
                        end
                    {% else %}
                        # No build tracking (manual @[Reconcile]) — always reconcile
                        @{{ivar.name}} = old_widget.as({{@type}}).@{{ivar.name}}
                    {% end %}
                    end
                {% end %}
            {% end %}
        end

        # Is `value` the caller's cell this widget adopted through bind:? Identity on live objects; a value type is
        # never a cell. Protected: auto_copy_reconcile_properties asks the old widget too.
        protected def bound_cell?(value : Reference) : Bool
            (cell = @bind_source) ? value.same?(cell) : false
        end

        protected def bound_cell?(value) : Bool
            false
        end

        # The own-layer rule's INVARIANT guard: an own Layer is created LAZILY, at first use (@x ||= Layer.new in
        # perform_layout), never in the constructor - a constructor-created layer is displaced by the carried one at the
        # first reconcile and leaks into @@all_layers (its owner is the live new instance, so in_tree? never reaps it).
        # Called before the carry overwrites the ivar: `current` is the new instance's, `incoming` the carried one.
        # `current.same?(incoming)` keeps it quiet under the DOUBLE auto_copy of override-then-super widgets
        # (VirtualMatrix): pass 2 sees the layer pass 1 carried.
        protected def assert_no_constructor_layer(current, incoming) : Nil
            assert(
                !current.is_a?(::CrymbleUI::Layer) || current.same?(incoming),
                "an own Layer must be created lazily, at first use (@x ||= Layer.new in perform_layout), " \
                "not in the constructor — a constructor-created layer leaks into @@all_layers every reconcile"
            )
        end

        # bind: STABILITY GUARD state. A two-way-bound widget must adopt the SAME app-owned Source each
        # build (a stable ivar), NOT a fresh Source.new(...) per build() — else every reconcile re-adopts
        # a new cell and edits + cross-widget sharing silently break. We can't hard-raise: a legitimate
        # one-time rebind (a detail widget re-bound to the newly-selected row's Source) also changes
        # identity, and sustained legitimate rebinding is indistinguishable at this seam. So we WARN once,
        # only after the bound Source's identity changed on 2 CONSECUTIVE reconciles (skips the one-time
        # swap). Unbound widgets (@bind_source nil) legitimately own a fresh Source each build → exempt.
        # Mirrors the duplicate-widget-ID warning in add_child. We HOLD the adopted Source (not its
        # object_id) so identity is compared on LIVE objects via same? — a stored address is UNSOUND
        # (Boehm can reuse a freed Source's address, aliasing two distinct cells). The hold adds no GC
        # cost: @value/@checked/@selected_index already keep that same object alive. (Extend the union
        # when a new bind: widget type ships, e.g. MultiComboBox Source(Set(Int32)).)
        # A reconciled field that holds this cell is never carried by auto_copy_reconcile_properties: a rebind keeps
        # the new build's cell, and a widget whose app dropped bind: starts from its build value. A hand-written
        # `.set` in a copy_state_from is not covered and must check itself - a forward note for a MultiComboBox
        # bind: (its build-value push onto the carried @selection would write into the caller's cell).
        @bind_source : (Source(String) | Source(Bool) | Source(Int32))? = nil # adopted cell; nil ⇒ unbound
        @bind_swap_streak : Int32 = 0    # consecutive reconciles the bound Source changed identity

        protected def note_bind_reconcile(old_widget : Widget) : Nil
            cur = @bind_source
            return unless cur                     # unbound ⇒ fresh-per-build is legitimate here
            prev = old_widget.@bind_source
            if prev && !cur.same?(prev)           # identity on LIVE objects (both held) — sound
                @bind_swap_streak = old_widget.@bind_swap_streak + 1
                if @bind_swap_streak == 2         # the crossing — warn exactly once per episode
                    Widget::Counters.bind_stability_warnings &+= 1
                    if Widget.enable_warnings
                        STDERR.puts "WARNING: bind: Source changed identity on 2 consecutive rebuilds for " \
                          "#{self.class.name}##{path_id} — pass a STABLE app-owned Source (an ivar re-passed " \
                          "each build), not a fresh Source.new(...) in build(). Edits and cross-widget " \
                          "sharing will silently break. (Ignore if this is a deliberate, sustained rebind.)"
                    end
                end
            else
                @bind_swap_streak = 0             # stable, or a one-time swap that then settled
            end
        end

        # Copy internal state from old widget during reconciliation
        # Override this in subclasses for custom logic (e.g., callback re-wiring)
        # Call auto_copy_reconcile_properties(old_widget) first, then add custom logic
        # Base implementation copies constraints, focus, and all @[Reconcile] properties. A widget holds no pixels:
        # its layer's record pairs the new instance with what the old one painted (Layer::DamageEntry).
        def copy_state_from(old_widget : Widget)
            note_bind_reconcile(old_widget) # bind: stability guard (warns on fresh-Source-per-build)
            # Copy cached constraints (enables layout skipping after rebuild)
            @last_constraints = old_widget.@last_constraints

            # Transfer focus if old widget had it (applies to all focusable widgets)
            # This ensures flash animation continues on the new widget after rebuild
            if old_widget.focused?
                # Carry the flash phase as state, so the transfer's marking setter finds it equal: a render mark on a
                # fresh (NeedsLayout) instance escalates to a layout of its whole layer (docs/ARCHITECTURE.md, "carries
                # state"). Fresh only - a rendered, kept instance needs the mark. old's flag is the controller's phase.
                if cache_policy != CachePolicy::Never && @primitives_node.nil?
                    @focus_highlighted = old_widget.focus_highlighted?
                end
                Widget.focus_manager?.try &.transfer_focus(old_widget, self)
            end

            # Auto-copy all @[Reconcile] annotated properties, and carry the widget's own layers (by their type: the
            # rule in auto_copy_reconcile_properties) - each re-owned, so none keeps the discarded widget as owner.
            auto_copy_reconcile_properties(old_widget)

        end

        # === PRIMITIVE-BASED RENDERING (New Architecture) ===

        # Cache policy for primitive generation
        # Subclasses override this to declare their caching behavior
        # Default: Dynamic (cache primitives, invalidate on state change)
        def cache_policy : CachePolicy
            CachePolicy::Dynamic
        end

        # Generate primitives describing what to draw
        # Subclasses override this to use primitive rendering
        # Default: empty array (widget uses old render() path)
        # Base class handles all caching via get_primitives()
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            [] of DrawPrimitive
        end

        NO_PRIMITIVES = [] of DrawPrimitive # the foreground of a widget that has none: shared, never mutated

        # What is drawn OVER the children, after them (a DecoratedContainer's border, a popup's frame): none by
        # default. Asked of every recorded widget (LayerRenderer#record_damage_entries); has_foreground? by the
        # cache-validation oracle.
        def foreground_primitives : Array(DrawPrimitive)
            NO_PRIMITIVES
        end

        def has_foreground? : Bool
            false
        end

        # The residual primitive-cache validity key: this widget's content_rev (visual changes) +
        # layout_rev (size). Both monotonic, so the wrapping &+ sum is a pure monotonic key (never
        # raising); a bump on either axis forces a regenerate. Theme/zoom are NOT summed here (see the
        # method body): a rendered Dynamic widget captures them via its Cached node version, a zoom bump
        # also moves layout_rev, and a theme switch reaches the residual via rebuild — so the global
        # theme_rev counter was deleted. This AUGMENTS the old `needs_render? || nil` key (blind to
        # theme/zoom swaps, which issue no mark_needs_render).
        def primitive_cache_rev : UInt64
            # The residual version for Never / pre-first-render widgets only
            # (rendered Dynamic widgets use the node version). Theme/zoom dropped here: Dynamic widgets
            # auto-capture them via the Cached node; a zoom change also bumps layout_rev (relayout); and a
            # theme switch reaches the residual via rebuild. The global theme_rev counter is now deleted.
            @content_rev &+ @layout_rev
        end

        # The per-widget version the render-trigger aggregate folds. For a rendered
        # Dynamic widget this is the pull node's version token (a new one when its fold - auto-captured
        # theme/zoom + touch-driven local rev - moves, and on every recompute) — so the trigger moves iff this
        # widget's primitives WOULD change, correct-by-construction
        # and more precise than the global rev (only widgets that read theme move on a theme swap). For
        # Never (re-rendered every frame,
        # triggered elsewhere — the drag ghosts) and a not-yet-rendered Dynamic widget fall
        # back to the hand-rolled primitive_cache_rev — a DECIDED PERMANENT residual (reseating these
        # no-node cases onto Cached nodes is awkward + zero value). version() is CHEAP — re-folds at most, never
        # recomputes.
        def primitives_version : UInt64
            if cache_policy == CachePolicy::Dynamic && (node = @primitives_node)
                node.version
            else
                primitive_cache_rev
            end
        end

        # Get primitives (may be cached)
        # Renderer calls this method - never call to_primitives directly
        # Base class manages caching based on cache_policy
        def get_primitives(bounds : Rect) : Array(DrawPrimitive)
            case cache_policy
            in CachePolicy::Never
                # Always generate fresh (the drag ghosts)
                draw_primitives(bounds)

            in CachePolicy::Dynamic
                # The cache is a pull node. Its recompute (to_primitives) auto-captures
                # the theme/zoom it reads; content/layout are signalled via touch() from
                # mark_needs_render / mark_needs_layout. The node memoizes and re-derives only on a real
                # change — correct-by-construction (a global edge the widget reads can't be forgotten).
                @primitives_bounds = bounds
                node = @primitives_node
                unless node
                    node = Cached(Array(DrawPrimitive)).new { draw_primitives(@primitives_bounds) }
                    # When this node goes value-stale, mark this widget's layer for a pass — the
                    # pull-side twin of mark_needs_render's push (which still COEXISTS). Fires once per
                    # clean→stale edge.
                    node.on_dirty = -> { enqueue_dirty_to_layer }
                    @primitives_node = node
                end
                node.get
            end
        end

        # A draw: to_primitives, begun (begin_draw) unless the caller only places (PrimitiveBuilder.not_drawing)
        private def draw_primitives(bounds : Rect) : Array(DrawPrimitive)
            begin_draw if PrimitiveBuilder.drawing?
            to_primitives(bounds)
        end

        # Invalidate primitive cache (called on state changes)
        def invalidate_primitive_cache
            @primitives_node.try(&.touch)
        end

        # Check if widget has valid cached primitives (for scroll optimization)
        # Returns true if primitives were generated and haven't been invalidated
        def has_valid_primitive_cache? : Bool
            if node = @primitives_node
                node.valid? # Dynamic policy: fresh iff the node's memoized value is current
            else
                false # Never, or not rendered yet: no cache
            end
        end

        # The pull node backing get_primitives (nil before first render / after dispose). Exposed for
        # tests asserting node IDENTITY survives a rebuild — a wrongfully-disposed live widget would
        # recreate a DIFFERENT node, a regression the disposition oracle can't see (a disposed node
        # self-heals on the next render, so widget_disposition stays non-nil).
        def primitives_node : Cached(Array(DrawPrimitive))?
            @primitives_node
        end

        # === END PRIMITIVE-BASED RENDERING ===

        # Can this widget and every ancestor be painted (Rect#paintable? on each one's bounds, no layout fault, not
        # hidden by skip_render?)? The layer gate (LayerRenderer#valid_layer_dimensions?) asks it of a layer's owner,
        # so every layer under a collapsed, closed (a hidden WindowPanel) or BAD ancestor is hidden with it: it shows
        # nothing (shown_rect - so it covers nothing), is not painted and is not composited. Not cached on the widget:
        # a cache was never invalidated downward (an ancestor's change left its descendants' answers stale) and
        # `false` was never kept. `memo` shares the walk across one pass over the layers (as ancestor_clip's does),
        # O(depth) per layer without it.
        def ancestry_bounds_valid?(memo : Hash(Widget, Bool)? = nil) : Bool
            if m = memo
                known = m[self]?
                return known unless known.nil?
            end
            Counters.ancestry_walk_steps &+= 1 # instrumentation
            valid = bounds.paintable? && @layout_fault.nil? && !skip_render? # a faulted or hidden widget hides what it holds
            if valid && (p = @parent)
                valid = p.ancestry_bounds_valid?(memo)
            end
            memo.try { |m| m[self] = valid }
            valid
        end

        # Zero bounds and invalidate all caches. Called when a widget becomes hidden
        # (e.g., TreeNode collapse). Ensures no stale cached state persists —
        # prevents ghost pixels and stale primitive caches.
        def zero_bounds!
            @bounds = Rect.zero
            invalidate_last_constraints
            @primitives_node.try(&.touch)
            # A zeroed subtree is not laid out, so it cannot re-arrange against available space: clearing
            # the closure is exact, not merely cheap. It also matters — a collapsed section is never
            # re-laid-out, so a retained `true` here would latch forever and cost every ancestor its
            # relaxation skip for the rest of the session. Safe because the recursion below invalidates
            # every descendant's constraints (nothing inside can skip) and re-expanding marks the whole
            # ancestor chain NeedsLayout, which recomputes the closure before anyone reads it.
            @subtree_layout_depends_on_available_space = false
            # A vacated footprint drops the caches of the WHOLE subtree, not just this node:
            # a descendant keeping stale bounds or primitives would be recorded again by a walk
            # that reached it some other way.
            @children.each(&.zero_bounds!)
        end

        # THE PARENT WALK: this widget's ancestors, nearest first, up to the root - with `self_too`, this widget
        # first. A yielding method: it inlines at each call (no closure, no allocation), so a per-event or per-frame
        # walk costs what its hand-written loop did; `break` ends the walk, `return` the caller. The parent chain
        # only: a popup's act chain goes on from its anchor (acts_within - find_panel, within?), and the walks that
        # carry a child-parent pair (viewport_bounds, to_window, layer_clip) stop at an overlay of their own.
        def each_ancestor(self_too : Bool = false, & : Widget ->) : Nil
            node : Widget? = self_too ? self : @parent
            while node
                yield node
                node = node.parent
            end
        end

        # The nearest ancestor (with `self_too`, this widget first) that is a `type`, typed as one - or nil
        def find_ancestor(type : T.class, self_too : Bool = false) : T? forall T
            each_ancestor(self_too) { |node| return node if node.is_a?(T) }
            nil
        end

        # The nearest ancestor (with `self_too`, this widget first) the block answers true for, or nil
        def find_ancestor(self_too : Bool = false, & : Widget -> Bool) : Widget?
            each_ancestor(self_too) { |node| return node if yield node }
            nil
        end

        # Whether this widget is `root` or lies under it: its parent chain reaches `root`. O(depth).
        def widget_in_tree?(root : Widget) : Bool
            each_ancestor(self_too: true) { |node| return true if node.same?(root) }
            false
        end

        # Hit test - the frontmost widget under the point, its children only inside it: an overflowing child is not
        # clickable past its parent (on a damage-repainted layer it is not painted there either), and a popup is an
        # overlay, not a child that escapes
        def hit_test(point : Vec2) : Widget?
            return nil unless absolute_bounds.contains_point(point)

            children_in_hit_order do |child|
                if hit = child.hit_test(point)
                    return hit
                end
            end

            # Return self if no child was hit
            self
        end

        # The children front to back - the reverse of the order they composite in (Layer.sibling_key), so a click
        # lands where things are drawn. Every hit_test that walks children walks them through this. Plain
        # reverse order unless one of them is ranked or a boundary (no allocation on the common path).
        def children_in_hit_order(& : Widget ->) : Nil
            if ranks_children? || @children.any? { |child| Layer.boundary?(child) }
                Widget::Counters.hit_order_sorts &+= 1
                @children.each_with_index.to_a
                    .sort_by! { |(child, i)| Layer.sibling_key(self, child, i) }
                    .reverse_each { |(child, _)| yield child }
            else
                @children.reverse_each { |child| yield child }
            end
        end

        # THE ENABLED GATE: what a user's act makes a widget do runs only while it acts (acts?: it and its whole chain
        # are enabled - see @enabled for the acts): a click (trigger_click), a combo's open (PopupHost#expand: its
        # release, Enter, a typed char, a grid's double-click) and its list's picks (ComboBoxPopup#pick), a grid's press
        # and a cell's activation, a panel's frame press, a split's drag, a drag's start, a menu's hover-open. Returns
        # whether it acted, which is whether it acts: one asked to act has acted by definition, whatever its block did -
        # a button with a displayed shortcut and no action takes its chord (ShortcutManager reads this), as its click
        # takes the press. Never overridden (a tripwire in spec/input/disabled_activation_spec.cr; nor is acts?).
        def act(& : -> _) : Bool
            return false unless acts?
            yield
            true
        end

        # Whether this widget's act would run now: it and every link of its chain (acts_within, up to the root) are
        # enabled AND SHOWN - nothing hides a link (a closed panel: skip_render?; a hidden page or a collapsed section:
        # its parent's shows?), as in Qt a hidden widget does not act. O(depth), no allocation.
        def acts? : Bool
            chain_shown? && enabled_along_chain?
        end

        # Whether nothing up its chain hides it - acts?'s shown half (a closed panel: skip_render?; a hidden page or a
        # collapsed section: its parent's shows?): what the keyboard reads for a holder no one sees (FocusManager) and an
        # anchored popup lives by (acts?: Window#follow_anchors). O(depth), no allocation.
        def chain_shown? : Bool
            node : Widget? = self
            while node
                return false if node.skip_render?
                return false if (parent = node.parent) && !parent.shows?(node)
                node = node.acts_within
            end
            true
        end

        # Whether it and every link of its chain are enabled - what a widget's dimming reads (a widget that does not act
        # for being hidden is not drawn, so being shown is no part of it). O(depth); under a render, its chain node
        # (one capture; the nodes capture each other down the chain - @chain_node).
        def chain_enabled? : Bool
            # under a render, through the chain nodes (each captures its next link's: @enabled)
            return chain_node.get if CacheNode.current
            enabled_along_chain?
        end

        # acts?'s enabled half, read directly (no capture)
        private def enabled_along_chain? : Bool
            node : Widget? = self
            while node
                return false unless node.enabled?
                node = node.acts_within
            end
            true
        end

        private def chain_node : Cached(Bool)
            @chain_node ||= Cached(Bool).new { @enabled && acts_within.try(&.chain_enabled?) != false }
        end

        # The next link of this widget's act chain (acts?): the widget it is part of - its parent; a popup answers its
        # anchor (Popup#acts_within). Nil: the root.
        def acts_within : Widget?
            @parent
        end

        # A click, from any path - the mouse (App#handle_mouse_up), Enter / Space on the widget holding the keyboard,
        # the shortcut it shows (ShortcutManager), a grid forwarding to its cell, the test Driver -
        # through the gate (act): a disabled widget does not act. Returns whether it acted. Never overridden (the same
        # tripwire): a widget's action is its on_click.
        def trigger_click : Bool
            act { on_click }
        end

        # What a click does (override in subclasses); reached through trigger_click only
        def on_click
            # Default: do nothing
        end

        # Whether this widget claimed the mouse_down for its own purpose
        # (e.g., resize), suppressing DragManager tracking.
        def suppresses_drag? : Bool
            false
        end

        # Right-click callback (set by caller, dispatched from on_mouse_down)
        property on_right_click_handler : Proc(Vec2, Nil)? = nil

        # Hover text shown in statusbar when mouse is over this widget
        property hover_text : String? = nil

        # Mouse event handlers (override in subclasses for drag support)
        def on_mouse_down(point : Vec2, button : MouseButton = MouseButton::Left)
            # Bring containing panel to front if inside one
            bring_containing_panel_to_front
            # `point` is in MY space; the handler is handed window coordinates (trigger_right_click).
            trigger_right_click(to_window(point)) if button == MouseButton::Right
        end

        # Run the nearest right-click handler at or above this widget, handing it `at` - a WINDOW
        # point: a right-click handler exists to put something on the SCREEN (embrace hangs its
        # context menus off this). on_mouse_down calls it for a real right-click; the test Driver
        # calls it for a right-click by id, at the widget's centre. Returns whether a handler ran.
        def trigger_right_click(at : Vec2 = viewport_bounds.center) : Bool
            each_ancestor(self_too: true) do |node|
                next unless handler = node.on_right_click_handler
                handler.call(at)
                return true
            end
            false
        end

        def on_mouse_move(point : Vec2)
            # Default: do nothing
        end

        def on_mouse_up(point : Vec2, button : MouseButton = MouseButton::Left)
            # Default: do nothing
        end

        # Preferred cursor when hovering this widget (override in subclasses)
        # Return nil to use default Arrow cursor
        def preferred_cursor(point : Vec2) : CursorType?
            nil
        end

        def on_mouse_enter
            # Default: do nothing
        end

        def on_mouse_exit
            # Default: do nothing
        end

        # === FOCUS AND KEYBOARD INPUT ===

        # Check if widget can receive keyboard focus
        # Override in focusable widgets (TextInput, etc.)
        def focusable? : Bool
            false
        end

        # Whether this widget takes the keyboard now: focusable, and it acts (acts?: a header of a disabled Tabs is no
        # Tab stop) - the one rule FocusManager#focus (a widget that does not act, or a non-focusable one, is refused,
        # whoever asks), FocusCycler (the Tab stops) and VirtualMatrix (the cell that takes the grid's proxy) read.
        def takes_keyboard? : Bool
            focusable? && acts?
        end

        # Whether a mouse press on this widget moves the keyboard focus to it (App#handle_mouse_down).
        # Focusable widgets do by default; Button and Checkbox can opt out (focus_on_click).
        def takes_focus_on_click? : Bool
            focusable?
        end

        # Whether Enter and Space, with this widget focused, press it - before its panel's shortcuts (a dialog's
        # Enter = Ok). A button, a checkbox, a tab or section header: what Tab reached is what Enter acts on.
        def takes_activation_keys? : Bool
            false
        end

        # Called when widget gains keyboard focus. Scrolling it into view is FocusManager#focus's, not this hook's:
        # a keyboard handed back to a panel must not move what the user left there.
        def on_focus
        end

        # Bring this widget - or `area` of it, in its own coordinates and inside its bounds - into view: every scroll
        # view above it, innermost first (an inner view scrolls it into its viewport, then each outer one scrolls it,
        # where the inner scroll draws it, into its own), so it is in view of every clip that visible_bounds reads. Up
        # to an overlay (a popup places itself in window space: no view above it moves it), as to_window crosses.
        def scroll_into_view(area : Rect = Rect.new(Vec2.zero, bounds.size)) : Nil
            scroll_into_view { area }
        end

        # scroll_into_view with the area the block gives, moving only a view that does not show it
        # (ScrollView#scroll_to_visible). The area lies in the widget (keyboard_point's contract), so it shows wherever
        # the widget shows whole: it is asked once, and only of a view that does not show all of this widget - where it
        # costs (a keystroke's keyboard point) it is computed only for a view that may have to move. Inlined (yield;
        # the memo on the stack): the walk allocates nothing. Nil: nowhere - no view moves for it.
        def scroll_into_view(& : -> Rect?) : Nil
            asked = false
            area = nil.as(Rect?)
            each_enclosing_view do |view|
                view.scroll_to_visible(self) do
                    unless asked
                        asked = true
                        area = yield
                    end
                    area
                end
            end
        end

        # Every scroll view above this widget, innermost first, up to an overlay (a popup places itself in window space:
        # no view above it moves it), as to_window crosses
        private def each_enclosing_view(&) : Nil
            node : Widget = self
            current = @parent
            while current && !Layer.overlay?(node)
                yield current if current.is_a?(ScrollView)
                node = current
                current = current.parent
            end
        end

        # Where a keystroke given to this widget acts now, in its own coordinates and inside its bounds (TextInput:
        # its caret; VirtualMatrix: its cursor cell, where it is drawn) - nil when nowhere. What a keystroke that moved
        # or edited it reveals (FocusManager#reveal_keyboard_point).
        def keyboard_point : Rect?
            nil
        end

        # What a keystroke may move or edit in this widget, as a value (TextInput: its caret, selection and text;
        # VirtualMatrix: its cursor cell): equal before and after a key, the key moved and edited nothing - it reveals
        # nothing (FocusManager). Nil for a widget no keystroke moves anything in.
        def keyboard_mark : KeyboardMark?
            nil
        end

        # The cell this focus scope hands the keyboard to now (VirtualMatrix: its cursor cell's editor), nil for none -
        # where the keys a focused scope takes end up, so a keystroke there is the scope's (FocusManager)
        def keyboard_cell : Widget?
            nil
        end

        # Whether `widget` lies in one of the cells this focus scope proxies the keyboard to (VirtualMatrix: its cells
        # in view). False for a widget that is no focus scope.
        def holds_cell?(widget : Widget) : Bool
            false
        end

        # The nearest focus scope above this widget (a grid whose cell it is), or nil
        def focus_scope_ancestor : Widget?
            find_ancestor(&.is_focus_scope?)
        end

        # Called when widget loses keyboard focus
        def on_blur
            # Default: do nothing
        end

        # Handle key down event
        # Returns true if event was handled
        def on_key_down(key : SF::Keyboard::Key, control : Bool, shift : Bool, alt : Bool = false) : Bool
            false  # Not handled
        end

        # Handle text input (printable characters)
        def on_text_input(char : Char)
            # Default: do nothing
        end

        # Request keyboard focus for this widget. `reveal: false` for the focus a pointer gesture gives (its press or
        # click): what is pressed is shown under the pointer, and a reveal could only move it away from there.
        def request_focus(reveal : Bool = true)
            Widget.focus_manager?.try &.focus(self, reveal: reveal) # refused unless it takes_keyboard?
        end

        # Release keyboard focus (if this widget has it)
        def release_focus
            if fm = Widget.focus_manager?
                fm.clear_focus if fm.focused?(self)
            end
        end

        # Check if this widget has keyboard focus
        def focused? : Bool
            Widget.focus_manager?.try(&.focused?(self)) || false
        end

        # === PROXY FOCUS ===
        #
        # Proxy focus lets a parent container (e.g. VirtualMatrix) delegate focus
        # visuals and keyboard events to a child widget without giving it real
        # FocusManager focus. The container stays focused (owns grid navigation)
        # but forwards events to the proxy-focused child.
        #
        # **Widget contract for cells/children:**
        # - `focusable?` → return true so the container knows this widget can
        #   accept proxy focus (the container reads `takes_keyboard?`: focusable, and it acts)
        # - `activate_proxy_focus` / `deactivate_proxy_focus` → override for
        #   setup/teardown (e.g. TextInput starts/stops cursor blink)
        # - `effectively_focused?` → returns true when either real-focused or
        #   proxy-focused; use this for rendering decisions (cursor, highlight)
        # - `wants_arrow_keys?` → return true to consume arrow keys (TextInput
        #   FullEdit mode), return false to let the container handle grid nav
        #   (TextInput QuickEntry mode)
        #
        # **The lifecycle is the container's:** it activates and deactivates the proxy, and it owns what the
        # proxy's edit is judged against - VirtualMatrix commits a TextInput whose value moved from the one it
        # showed when it took the keyboard (its own commit baseline). A proxy never tears itself down: a TextInput's
        # Enter accepts and declines the key, and the grid commits and re-arms the cell.
        #
        # **Event forwarding rules (in VirtualMatrix):**
        # - Enter, Escape, Backspace, Delete, Home, End → always forwarded
        # - Arrow keys → forwarded only if `wants_arrow_keys?` returns true
        # - Tab → not forwarded; the matrix consumes it to round-robin its cell
        #   cursor (spreadsheet semantics) and stays focused. A focus-scope grid
        #   that consumes Tab is a keyboard focus trap BY DESIGN — Ctrl+Tab
        #   (panel cycling) is the intended escape hatch, so don't "fix" the
        #   missing Tab-order leak.
        #   The complement (overlay cell-editors): a cell editor that opens an
        #   overlay and steals real focus (e.g. ComboBox's dropdown TextInput) is
        #   NOT a proxy, so this forwarding doesn't apply — instead it must commit
        #   and re-dispatch Tab back to its focus-scope ancestor itself (see
        #   PopupHost#hand_back_key), so Tab never escapes the matrix.
        # - Text input → always forwarded
        #
        # **Default behavior:** The base Widget implementation works for simple
        # widgets — just sets `@proxy_focused` bool and calls `mark_needs_render`.
        # Only override for special behavior (e.g. TextInput cursor blink).

        # Whether this widget has proxy focus (parent container delegates focus visuals)
        property proxy_focused : Bool # false (declared beside @enabled)

        # True if widget has real focus OR proxy focus (use for rendering decisions)
        def effectively_focused? : Bool
          focused? || @proxy_focused
        end

        # True if this widget renders its own text caret when (effectively) focused,
        # so a container's cursor-cell flash would just compete with it. VirtualMatrix
        # suppresses its whole-cell flash on cursor cells that return true.
        def draws_edit_caret? : Bool
          false
        end

        # Called by parent container to activate proxy focus on this widget.
        # Override for setup (e.g. TextInput starts cursor blink).
        def activate_proxy_focus
          @proxy_focused = true
          mark_needs_render
        end

        # Called by parent container to deactivate proxy focus on this widget.
        # Override for teardown (e.g. TextInput stops cursor blink).
        def deactivate_proxy_focus
          @proxy_focused = false
          mark_needs_render
        end

        # Whether this widget defines a focus scope boundary.
        # FocusCycler won't recurse into children of focus scope widgets.
        def is_focus_scope? : Bool
          false
        end

        # Whether this widget currently wants to consume arrow keys.
        # Used by proxy focus containers to decide whether to forward arrows
        # or handle grid navigation.
        def wants_arrow_keys? : Bool
          false
        end

        # The axes the arrow keys move focus along inside this widget, or nil when it does not confine them. A widget
        # that answers is an arrow scope (FocusNavigator): the arrows stay among the Tab stops whose nearest scope it
        # is, and an arrow across its axes moves nothing. ScrollView answers its direction.
        def arrow_axes : ScrollDirection?
          nil
        end

        # === END PROXY FOCUS ===

        # === END FOCUS AND KEYBOARD INPUT ===

        # Find and bring to front any WindowPanel ancestor. Public because a mouse-down does it for
        # every button, and the test Driver does it for every act by id. Starts at the parent, so
        # a WindowPanel does not raise itself here.
        def bring_containing_panel_to_front
            find_ancestor(WindowPanel).try(&.bring_to_front)
        end


        # Schedule a timer callback
        # delay: how long to wait before firing
        # repeating: if true, timer repeats every delay interval
        # Returns timer ID that can be used to cancel
        def schedule_timer(delay : Time::Span, repeating : Bool = false, &block : -> Nil) : Int32
            Widget.scheduler.schedule(delay, repeating, &block)
        end

        # Cancel a scheduled timer
        def cancel_timer(timer_id : Int32)
            Widget.scheduler.cancel(timer_id)
        end

        # Find widget by ID in this subtree
        def find_by_id(target_id : String) : Widget?
            return self if @id == target_id

            @children.each do |child|
                if found = child.find_by_id(target_id)
                    return found
                end
            end

            nil
        end

        # Find widget by path ID in this subtree
        def find_by_path(target_path : String) : Widget?
            return self if path_id == target_path

            @children.each do |child|
                if found = child.find_by_path(target_path)
                    return found
                end
            end

            nil
        end

        # Find all widgets matching predicate
        def find_all(&block : Widget -> Bool) : Array(Widget)
            results = [] of Widget
            results << self if yield self

            @children.each do |child|
                results.concat(child.find_all(&block))
            end

            results
        end

        # Find all WindowPanel widgets reachable from this subtree — an O(#panels × depth)
        # registry scan (WindowPanel.@@all_panels), not a tree walk. `self` is the root argument
        # (widget_in_tree? walks a candidate panel's parent chain looking for `self`).
        def find_all_panels : Array(WindowPanel)
            WindowPanel.all_in_tree(self)
        end

        # The nearest WindowPanel up this widget's chain (acts_within; itself excluded): a popup's panel is its anchor's
        # (a combo list's field is in its box's panel). Nil in the window body.
        def find_panel : WindowPanel?
            current = acts_within
            while current
                return current.as(WindowPanel) if current.is_a?(WindowPanel)
                current = current.acts_within
            end
            nil
        end

        # A popup dropped from this widget (Popup#anchor) is closing: its window is removing it (Window#remove_overlay -
        # whoever asked: its host, the window's rule, the app, the window leaving), and tells its anchor first, before
        # the popup is disposed. Nothing by default; an anchor that keeps state for its popup drops it here (PopupHost:
        # the box shows itself closed; Menu: takes its items back), as an app's own anchor learns its popup closed.
        def popup_closing(popup : Popup) : Nil
        end

        # A rebuild carried `popup` from `old` - the widget this one replaces (its reconcile pair, of this class) - to
        # this widget: it drops from here now (App#carry_popups, for every anchored popup open across the rebuild).
        # Nothing by default; an anchor that keeps state for its popup takes it over here (PopupHost: the box holds the
        # list, the old one forgets it; Menu: the dropdown shows this menu's items), as an app's own anchor may.
        def popup_carried(popup : Popup, from old : Widget) : Nil
        end

        # Whether this widget is `other` or lies in it along its chain (acts_within: a popup's next link is its anchor,
        # so a list opened from a box in a context menu lies in that menu) - THE ONE "inside" a click is asked about:
        # a popup it is not inside closes (Window#notify_overlays_of_click), a menu likewise (App#dismiss_menus).
        # O(depth).
        def within?(other : Widget) : Bool
            return true if same?(other)
            node = acts_within
            while node
                return true if node.same?(other)
                node = node.acts_within
            end
            false
        end

        # This widget's place in the tree: the rank of each link of its chain (acts_within) under the next, from the top
        # down - comparing two places is comparing their tree order (an ancestor's comes first). What decides a chord
        # several widgets show (ShortcutManager). O(depth * siblings), asked only for a chord two widgets of one context
        # show: per press O(k * depth * siblings) - with depth ~ log n, CREDO-tolerated (classified so, no cache kept).
        def tree_place : Array(Int32)
            place = [] of Int32
            node = self
            while up = node.acts_within
                place << up.rank_of(node)
                node = up
            end
            place.reverse!
        end

        # Where `child` (one whose chain's next link is this widget) stands among this widget's own: its index in the
        # list; one linked unlisted (an overlay, a popup dropped from it) after them all. Menu answers for its closed
        # items, VirtualMatrix for its cells (by their place in the grid).
        protected def rank_of(child : Widget) : Int32
            @children.index(&.same?(child)) || @children.size
        end

        # Whether this widget shows `child`, one of its own: THE ONE ANSWER to "is it hidden by its container?" - what a
        # widget's acts? (a hidden one does not act), its chain_shown? and the Tab stops (FocusCycler) read. O(1), no
        # allocation. True by default; a container that keeps hidden children answers for them (Tabs: its inactive
        # pages; TreeNode: its children while collapsed).
        def shows?(child : Widget) : Bool
            true
        end

        # Find ancestor Window
        def find_window : Window?
            find_ancestor(Window)
        end

        # Find the topmost (highest z_index) non-closed WindowPanel in this subtree
        def find_topmost_panel : WindowPanel?
            panels = find_all_panels.reject(&.closed)
            return nil if panels.empty?
            panels.max_by(&.z_index)
        end

        # Find all Popup widgets reachable from this subtree — an O(#popups × depth) registry
        # scan (Popup.@@all_popups), not a tree walk. Also finds Window overlay popups (added via
        # Window#add_overlay, which sets popup.parent = window directly rather than adding it to
        # @children) since widget_in_tree? follows the parent chain regardless of how it got set.
        def find_all_popups : Array(Popup)
            Popup.all_in_tree(self)
        end

        # Called when an ancestor panel was raised (bring-to-front): repaint what it needs to - nothing, but for a layer
        # owner whose layers must (a ScrollView's, a grid's). Order is not this callback's business -
        # Layer.composite_order follows the panel's z.
        def on_ancestor_raised : Nil
        end

        # === LAYER OWNER NOTIFICATION BROADCASTING ===
        # These methods broadcast notifications to all LayerOwner descendants.
        # Used by WindowPanel to notify ScrollView (and other layer owners) of
        # size changes and raises without direct type coupling.
        # Position changes are handled by pull-based bounds (compute_bounds_for_layer).

        # Tell every descendant its panel was raised (on_ancestor_raised)
        protected def notify_layer_owners_raised
          @children.each do |child|
            child.on_ancestor_raised
            child.notify_layer_owners_raised
          end
        end

        # Clear render state recursively
        def clear_render_state_recursive
            Widget::Counters.state_sweep_visits &+= 1 # perf-audit: bump once per node visited
            @state = WidgetState::Clean
            @children.each(&.clear_render_state_recursive)
        end

        # Reset all render-related caches (for graceful degradation recovery)
        # Clears: the primitives node's value (a widget holds no pixels; the layers' buffers
        # are reset by their own recovery, Layer#reset_for_recovery)
        # Used when exception occurs mid-frame and caches may be corrupted
        def reset_render_caches_recursive
            @primitives_node.try(&.touch)
            @children.each(&.reset_render_caches_recursive)
        end

        # Dispose the pull-cache node(s) this widget owns — unregistering them from the global Sources
        # (theme/zoom) their recompute captured, and dropping the enqueue closure that held this widget.
        # The OVERRIDE SEAM: the base owns @primitives_node (the sole pull node today); a subclass that
        # owns another overrides as `super` + disposes
        # its own. Contract: every pull node a widget owns is released here. Does NOT touch
        # focus/parent. A widget released
        # this way may be shown again (a grid cell handed back): get_primitives then mints a fresh node.
        def dispose_pull_nodes
            @primitives_node.try(&.dispose)
            @primitives_node = nil
            @chain_node.try(&.dispose)
            @chain_node = nil
        end

        # Release a whole DISCARDED subtree: its pull nodes and its own parent/child links. Called on
        # old_root after a rebuild and on a dropped overlay.
        #
        # Two distinct reasons, both load-bearing:
        #  (1) pull nodes — the immortal global Sources (theme/zoom) stop pinning the dead generation;
        #  (2) links — Boehm scans CONSERVATIVELY, so one stale word that merely looks like a pointer
        #      pins one node; and because a generation is a densely-linked graph, that single false
        #      positive would otherwise keep the WHOLE generation resident. Severing the graph makes a
        #      false positive cost ONE node instead of the entire tree.
        #
        # It releases only what this widget alone OWNS (release_own, below). Recurse BEFORE clearing
        # @children, or the walk loses its own subtree.
        #
        # @parent is deliberately KEPT. Clearing the DOWNWARD links is what breaks the cascade (a
        # retained node would otherwise pin every descendant); an
        # upward chain pins only a bounded ancestor path. (The rebuild walk at App#rebuild can never
        # reach an overlay at all — overlays live in Window@overlays, never in @children, and
        # Window#copy_state_from re-points a migrated overlay's parent to the NEW window, so focus and
        # find_window from a carried list's field reach the live window: combo_box_reconcile_focus_spec.)
        #
        # Terminal: the widget is dead from here on (dead?) - its children are gone, so add_child refuses it rather than
        # show it empty. Whatever may come back leaves its list first (remove_child: Menu takes its items back before it
        # disposes a dropdown). Its subtree is told it leaves for good first (notify_leaving_for_good: a matrix
        # releases the cells its adapter may hand to the next one). ONCE: a dead widget is not disposed again - the
        # rebuild disposes its old tree before the sweep, so the sweep's release of unreachable widgets finds them dead.
        # A hook that raises (an app's leaving_for_good) ends neither the telling nor the dispose: the subtree is told
        # and dead whatever one hook did - so nothing of it stays a dependent of the global Sources, and nothing tells
        # it again - and the first failure is raised after.
        def dispose_subtree
            return if @dead
            failure = CrymbleUI.attempt { notify_leaving_for_good }
            CrymbleUI.attempt { dispose_walk }.try { |ex| failure ||= ex }
            failure.try { |ex| raise ex }
        end

        # The dispose itself, the subtree told already (by dispose_subtree). Its own release and each child's walk are
        # attempted (CrymbleUI.attempt): a window's release closes its overlays, whose hooks may raise
        # (Window#release_own), and so may an app's override - the subtree is disposed all the same, and the first
        # failure raised after.
        protected def dispose_walk : Nil
            @dead = true
            failure = CrymbleUI.attempt { release_own }
            drop_layout_record
            each_own_child { |child| CrymbleUI.attempt { child.dispose_walk }.try { |ex| failure ||= ex } }
            @children.clear
            failure.try { |ex| raise ex }
        end

        # THIS SUBTREE LEAVES FOR GOOD (a rebuild left it out, its overlay closed, its root was replaced, a sweep found
        # it unreachable): each widget of it is told - leaving_for_good - in pre-order, collected first, so no list is
        # walked while a hook runs app code (a matrix's release commits an open edit); a hook that raises skips no other
        # widget's, the first failure raised after all. A widget is told only if it is
        # still in the subtree at its turn: the root, or a child whose collected parent was told and whose link still
        # names that parent - a cell its matrix released (link cleared) is not, nor anything inside it. O(n).
        def notify_leaving_for_good : Nil
            widgets = [] of Widget
            parents = [] of Int32
            collect_own_preorder(widgets, parents, -1)
            told = Array(Bool).new(widgets.size, false)
            failure = nil.as(Exception?)
            widgets.each_with_index do |widget, i|
                up = parents[i]
                told[i] = up < 0 || (told[up] && widget.parent.same?(widgets[up]))
                CrymbleUI.attempt { widget.leaving_for_good }.try { |ex| failure ||= ex } if told[i]
            end
            failure.try { |ex| raise ex }
        end

        protected def collect_own_preorder(widgets : Array(Widget), parents : Array(Int32), parent_index : Int32) : Nil
            mine = widgets.size
            widgets << self
            parents << parent_index
            each_own_child(&.collect_own_preorder(widgets, parents, mine))
        end

        # This widget leaves for good (notify_leaving_for_good, from dispose_subtree - once per widget: a dead widget is
        # not disposed again): release what is not its own to dispose (VirtualMatrix: its adapter's cells). Nothing by
        # default. An override never walks the subtree (the walk is notify_leaving_for_good's).
        def leaving_for_good : Nil
        end

        # Whether this widget was disposed (dispose_subtree: a build left it out, its overlay closed, its tree was
        # dropped). A dead widget is never added again. (@dead is declared beside @enabled.)
        def dead? : Bool
            @dead
        end

        # Every subtree walk that acts on what a subtree holds (dispose, release, its layers) goes through here. One list
        # holds by construction (the link's setter is protected; the list's writers are adopt / unlist / unlist_all,
        # clear_children and the dispose walk, all here); a listed child whose link names another widget
        # can only come from app code writing `children` (read-only by contract): a checked build (-Dverify_bounds,
        # -Dcache_validation) raises, naming both; a release build skips it - a leave must not take another's child.
        def each_own_child(& : Widget ->) : Nil
            @children.each do |child|
                if child.parent.same?(self)
                    yield child
                else
                    {% if flag?(:verify_bounds) || flag?(:cache_validation) %}
                        raise "one list broken: #{child.one_list_name} is listed by #{one_list_name} but its parent is " \
                              "#{child.parent.try(&.one_list_name) || "none"}"
                    {% end %}
                end
            end
        end

        # What this widget HOLDS for the tree it was shown in, let go of, its structure left intact: its pull
        # node (the subscription to the global zoom/theme Sources - get_primitives re-creates it lazily). A widget
        # holds no surface (its pixels are its layer's). A widget shown again - a grid cell an adapter hands back -
        # renders afresh. It leaves the live tree with it (leave_live_own). Overrides let go of what else they hold for
        # that tree, super first: a box's or a menu's open popup (PopupHost / Menu#leave_live_own).
        def release_own : Nil
            dispose_pull_nodes
            leave_live_own
            release_layout_input
        end

        # The same for this whole subtree (a grid cell that left).
        def release_subtree : Nil
            release_own
            each_own_child(&.release_subtree)
        end

        # The mirror of a leave (its layers retired by leave_tree, then release_own), for a widget back in a tree
        # (after_adopt; a grid cell an adapter handed back): its layers back in the registry (the composite set
        # changed: Layer#register says so), and what a subclass holds only while in a tree taken up again (none in
        # the library now; super first). Nothing marks a widget that came back for layout, so what layout would make,
        # this makes. Idempotent.
        def rejoin_own : Nil
            rejoin_layout_input
            each_own_layer(&.register)
        end

        # THE LIVE TREE: the tree a root an App holds is at the end of (LiveApps.root?). Whether this widget is in it:
        # its chain (acts_within - a popup's through its anchor) ends at such a root. O(depth).
        def in_live_tree? : Bool
            node = self
            while up = node.acts_within
                node = up
            end
            LiveApps.root?(node)
        end

        # This subtree comes into a tree (an add: after_adopt; a grid cell an adapter handed back): it rejoins, and it
        # joins THE LIVE TREE with `live` - the tree is the live one: a holder of the keyboard in it is back (its leave
        # undone: FocusManager#note_rejoined), and the shortcuts it shows register - one walk, the add's own
        # (rejoin_subtree / join_live_own): a way in costs what came in.
        def rejoin_tree(live : Bool) : Nil
            Widget.focus_manager?.try &.note_rejoined(self) if live
            rejoin_subtree(live)
        end

        # This subtree joins the live tree where no add brings it: an overlay a live window takes (Window#add_overlay),
        # a popup anchored into the live tree (Popup#anchor=)
        def join_live_tree : Nil
            Widget.focus_manager?.try &.note_rejoined(self)
            join_live_subtree
        end

        # Every widget of this subtree joins the live tree (join_live_own); a Window's overlays with it (a new
        # ShortcutManager walks the live roots: Widget.shortcut_manager=)
        def join_live_subtree : Nil
            join_live_own(true)
            each_own_child(&.join_live_subtree)
        end

        # This widget comes into the live tree (`live`), or into a build's tree, which its install makes the live one
        # (LiveApps.building?): the shortcut it shows registers, or waits for that install (LiveApps.built /
        # .join_built). Into a detached tree outside a build, nothing: the way that brings that tree in joins it then -
        # an add's walk, or App#install_root's (a tree installed as it is comes in whole). The mirror of
        # leave_live_own; overrides join what else they show there, super first (Menu: its closed items').
        def join_live_own(live : Bool) : Nil
            return unless shortcut
            if live
                Widget.shortcut_manager?.try &.enter(self)
            elsif LiveApps.building?
                LiveApps.built(self)
            end
        end

        # The mirror, for a subtree moved out of the live tree into a detached one (after_adopt; a leave lets go through
        # release_own)
        def leave_live_tree : Nil
            leave_live_own
            each_own_child(&.leave_live_tree)
        end

        # This widget leaves the live tree (release_own, leave_live_tree): a holder of the keyboard tells the
        # FocusManager (App reconciles it after the frame), and the shortcut it shows goes (it waits to come back:
        # ShortcutManager#leave). Overrides let go of what else they hold there, super first (Menu: its closed items').
        # Idempotent.
        def leave_live_own : Nil
            Widget.focus_manager?.try &.note_released(self)
            Widget.shortcut_manager?.try &.leave(self) if shortcut
        end

        # The shortcut this widget SHOWS (Button, MenuItem answer theirs), or nil. A shown shortcut is a live one, and it
        # is a click: it is registered EXACTLY WHILE THE WIDGET IS IN THE LIVE TREE (ShortcutManager#enter / #leave),
        # derived from the tree at every way in - an add's walk (rejoin_tree), an App's install (its build's adds:
        # LiveApps.join_built), an overlay or an anchor that brings a subtree in (join_live_tree), a new
        # ShortcutManager (Widget.shortcut_manager=) - and every way out (leave_live_own); a new chord through the
        # widget's setter (shortcut_changed). A widget not yet in a tree registers nothing: its add does.
        def shortcut : String?
            nil
        end

        # A widget's shown shortcut was set (its setter): it registers in the old one's place where it is (the live tree;
        # a build's)
        protected def shortcut_changed : Nil
            return unless manager = Widget.shortcut_manager?
            manager.leave(self)
            join_live_own(in_live_tree?) unless @dead
        end

        # The mirror of release_subtree: every widget of this subtree rejoins (rejoin_own), and joins the live tree with
        # `live`, else a build's tree while one runs (join_live_own)
        def rejoin_subtree(live : Bool) : Nil
            rejoin_own
            join_live_own(live)
            each_own_child(&.rejoin_subtree(live))
        end

        # The layers this widget holds itself: the one it owns and the ones it owns besides (each_owned_layer: a
        # ScrollView's scrollbar layers). Yielding, not capturing: a rejoin walks every widget an add brings back,
        # and a captured block would be a closure allocated per widget.
        def each_own_layer(& : Layer ->) : Nil
            layer.try { |owned| yield owned }
            me = self
            me.each_owned_layer { |owned| yield owned } if me.responds_to?(:each_owned_layer)
        end

        # Every layer of this subtree: each widget's own (each_own_layer), and its descendants'.
        def each_layer_in_subtree(&block : Layer ->) : Nil
            each_own_layer { |owned| block.call(owned) }
            each_own_child { |child| child.each_layer_in_subtree(&block) }
        end

        # Default inspect for readable spec output (can be overridden by subclasses)
        def inspect(io : IO)
            io << "#{self.class.name}(id=#{@id.inspect}, bounds=#{@bounds})"
        end
    end

    # A leaf's layout: it takes the size its measure answers, at the position its parent gives, and has no children
    # to place. Not a default on Widget: a container that forgets its layout still fails to compile.
    module LeafLayout
        # (through the setter: an ivar a module writes would be a declaration of the includer's own)
        def perform_layout(constraints : BoxConstraints, position : Vec2)
            self.bounds = Rect.new(position, measure(constraints))
        end
    end

    # A wrapper around ONE child whose size is the child's: it measures as its child, its min intrinsics are its
    # child's (never the greedy measure Widget answers), and it lays the child out at its own origin. An includer
    # that sizes otherwise (Expanded) states its own measure and layout and keeps the intrinsics.
    module PassThrough
        def perform_measure(constraints : BoxConstraints) : Size
            @children.first?.try(&.measure(constraints)) || Size.new(0.0, 0.0)
        end

        def perform_min_intrinsic_height(width : Float64) : Float64
            @children.first?.try(&.min_intrinsic_height(width)) || 0.0
        end

        def perform_min_intrinsic_width(height : Float64) : Float64
            @children.first?.try(&.min_intrinsic_width(height)) || 0.0
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
            self.bounds = Rect.new(position, measure(constraints))
            @children.first?.try(&.layout(constraints, Vec2.new(0.0, 0.0)))
        end
    end
end

require "./composite_order" # Layer.sibling_key (children_in_hit_order)
require "./layout_input"    # the layout input channel: queries held, told readers, the flush
{% if flag?(:verify_bounds) %}
  require "../testing/sibling_overlap_recorder" # note_layout_end's sub-tolerance sibling gate
{% end %}
