require "weak_ref"
require "../core/weak_key"
require "./shortcut"
require "../core/widget"

module CrymbleUI
    # Context for shortcut activation
    enum ShortcutContext
        Global      # MenuBar, always active
        Panel       # Active panel only
        Widget      # Focused widget only (future)
    end

    # Manages keyboard shortcuts and dispatches them.
    #
    # Two kinds of entries, per chord (each kept by its object id: a leave is O(1)):
    # - A SHOWN SHORTCUT follows its widget (Widget#shortcut: a Button's, a MenuItem's): it is registered exactly while
    #   the widget is in THE LIVE TREE - under a root an App holds -, however the widget was made: every way into the
    #   live tree enters what it brings (Widget#join_live_own), every way out lets it go (Widget#leave_live_own); a
    #   detached subtree registers nothing. Its press is
    #   the widget's click (Widget#trigger_click), which acts only while the widget acts (enabled and shown along its
    #   chain). Its context is derived at the press, from the widget's chain (Widget#acts_within): the first WindowPanel
    #   up it, else the window. Held weakly (a tree nobody holds is gone, entries and all); one not under the
    #   dispatching root takes nothing.
    # - AN APP'S ACTION (register with a block) is its context's act: it runs while its panel acts (Widget#act), a
    #   window's action while the dispatching root does - a disabled dialog's Escape leaves the chord to the window's.
    #   It is the build's own: every rebuild drops them (clear_actions) and its build registers them again.
    #
    # A press goes to the active panel's entries, then the window's - another panel's never get it. In each, THE FIRST
    # THAT ACTS IN TREE ORDER TAKES IT (an action stands where its context stands: before what that context holds; two
    # of one context, the first registered) - a greyed or hidden button's chord falls through to the next that acts,
    # to the window's, then to KeyboardDispatch's built-ins, as if it were not shown. Two entries claiming one chord in
    # one context where one is an action - two actions, or an action and a shown shortcut - are a DUPLICATE: tree order
    # still decides, and check_duplicates reports it once per build, whichever came first.
    class ShortcutManager
        # An app's own action, in its context (the panel it was registered for; nil: the window's)
        class Action
            getter panel : Widget?
            getter block : Proc(Nil)

            def initialize(@panel : Widget?, @block : Proc(Nil))
            end
        end

        alias Entry = WeakRef(Widget) | Action

        # Instrumentation: entries made and let go for the shortcuts widgets show (specs read the difference)
        class_property registration_steps : UInt64 = 0_u64

        # Instrumentation: the shown shortcuts a way into the live tree entered (specs read the difference: what came in)
        class_property join_steps : UInt64 = 0_u64

        # Per chord, its entries in the order they came (a Hash keeps its insertion order), by their object id
        @entries = {} of Shortcut => Hash(UInt64, Entry)

        # The shown shortcuts by their widget (WeakKey: the table holds it weakly) - the entry and
        # the chord it is under. A widget collected while entered (a tree dropped whole, never left) is swept out once
        # the table has doubled since the last sweep (sweep_gone): amortised O(1) per enter, at most twice what is live.
        @shown = {} of UInt64 => {WeakRef(Widget), Shortcut}
        @sweep_at = SWEEP_FLOOR

        private SWEEP_FLOOR = 64

        # Moves whenever the set of registered chords may have changed (a host that shows them re-reads on a change).
        getter revision : Int32 = 0

        # Every chord with an entry (the web flavour's page names the ones a browser keeps).
        def registered : Array(Shortcut)
            @entries.compact_map { |shortcut, entries| shortcut unless entries.empty? }
        end

        # Register an app's action (its context's act). context: Global or Panel; panel: the panel (a WindowPanel) for Panel
        # context, nil for Global. Returns false when an action of the chord is registered in that context already -
        # it takes the chord, this one never runs (reported: check_duplicates).
        def register(shortcut_str : String, context : ShortcutContext, panel : Widget?, &block : -> Nil) : Bool
            case context
            in .global? then panel = nil
            in .panel?  then raise "Panel context requires the panel" unless panel
            in .widget? then raise "Widget context not implemented yet"
            end
            @revision &+= 1 # wraps: only a change matters
            shortcut = Shortcut.parse(shortcut_str)
            entries = chord_entries(shortcut)
            first = entries.each_value.none? { |entry| entry.is_a?(Action) && entry.panel.same?(panel) }
            action = Action.new(panel, block)
            entries[action.object_id] = action
            check_chord(shortcut, entries, Widget.app?.try(&.root)) unless LiveApps.building? # a build's: after its install
            first
        end

        # `widget` is in the live tree: the shortcut it shows is live. Once - a widget back in the tree it never left (a
        # menu reopened: its items re-added to the dropdown) keeps its entry. O(1).
        def enter(widget : Widget) : Nil
            return unless chord = widget.shortcut
            ShortcutManager.join_steps &+= 1
            id = WeakKey.of(widget)
            if held = @shown[id]?
                return if held[0].value.same?(widget)
                drop(id, held) # a gone widget's id, reused
            end
            sweep_gone if @shown.size >= @sweep_at
            shortcut = Shortcut.parse(chord)
            entry = WeakRef(Widget).new(widget)
            @shown[id] = {entry, shortcut}
            entries = chord_entries(shortcut)
            @revision &+= 1 if entries.empty? # a new chord (a grid scroll recycling shown ones moves nothing)
            entries[entry.object_id] = entry
            ShortcutManager.registration_steps &+= 1
        end

        # `widget` left the live tree (or shows another shortcut now): its entry goes. O(1).
        def leave(widget : Widget) : Nil
            id = WeakKey.of(widget)
            return unless (held = @shown[id]?) && held[0].value.same?(widget)
            drop(id, held)
        end

        # How many shown shortcuts are entered (collected widgets not yet swept included) - what a spec bounds.
        def shown_size : Int32
            @shown.size
        end

        # Let go of every shown shortcut whose widget is gone; the next sweep when the table has doubled again.
        private def sweep_gone : Nil
            @shown.select { |_, held| held[0].value.nil? }.each { |id, held| drop(id, held) }
            @sweep_at = {@shown.size * 2, SWEEP_FLOOR}.max
        end

        private def drop(id : UInt64, held : {WeakRef(Widget), Shortcut}) : Nil
            @shown.delete(id)
            if entries = @entries[held[1]]?
                entries.delete(held[0].object_id)
                @revision &+= 1 if entries.empty? # a chord gone
            end
            ShortcutManager.registration_steps &+= 1
        end

        # Handle key press event: true if an entry acted. `root`: the tree the press is for (a shown shortcut elsewhere
        # takes nothing); nil, any.
        def handle_key_event(event : SF::Event::KeyEvent, active_panel : Widget?, root : Widget? = nil) : Bool
            dispatch(Shortcut.of(event), active_panel, root)
        end

        # Fire a shortcut by its string, exactly as a key press would — same lookup, same order, same entries. Headless
        # tests have no key events, so without this a panel shortcut can only be proven to REGISTER, never to do
        # anything. `panel` must be the live one (found after the last rebuild): the rebuild registered on its
        # replacement; its tree is the one the press is for. Without one, the press is the live root's window's
        # (Widget.app's root, as KeyboardDispatch passes it).
        def trigger(shortcut_str : String, panel : Widget? = nil) : Bool
            root = panel ? top_of(panel) : Widget.app?.try(&.root)
            dispatch(Shortcut.parse(shortcut_str), panel, root)
        end

        # The active panel's entries first, so a dialog's Escape does not reach the app's - then the window's; in each,
        # the first that acts in tree order takes the press.
        private def dispatch(shortcut : Shortcut, panel : Widget?, root : Widget?) : Bool
            return false unless entries = @entries[shortcut]?
            entries.reject! { |_, entry| entry.is_a?(WeakRef) && entry.value.nil? } # a gone widget's
            order = entries.values # a copy: an act may change the entries (a rebuild, a shortcut set)
            (panel ? {panel, nil} : {nil}).each do |context|
                acting = order.select { |entry| in_context?(entry, context, root) && acts?(entry, root) }
                in_tree_order(acting, root).each { |entry| return true if fire(entry, root) }
            end
            false
        end

        # Whether the entry would act now: its widget (Widget#acts?), an action's context
        private def acts?(entry : Entry, root : Widget?) : Bool
            case entry
            in Action
                (entry.panel || root).try(&.acts?) != false
            in WeakRef(Widget)
                entry.value.try(&.acts?) || false
            end
        end

        # `entries` (one context's) in tree order: the order of their places in the tree (Widget#tree_place - an
        # action's place is its context's, which comes before all it holds); two of one place keep their order (actions:
        # the first registered). O(k * depth * siblings) - only for a chord two of one context show.
        private def in_tree_order(entries : Array(Entry), root : Widget?) : Array(Entry)
            return entries if entries.size < 2
            entries.map_with_index { |entry, i| { {place_of(entry, root).try(&.tree_place) || [] of Int32, i}, entry } }
                .sort_by!(&.[0]).map(&.[1])
        end

        private def place_of(entry : Entry, root : Widget?) : Widget?
            case entry
            in Action          then entry.panel || root
            in WeakRef(Widget) then entry.value
            end
        end

        # Whether the entry is `panel`'s (nil: the window's). A shown shortcut's context is its widget's chain: the first
        # WindowPanel up it, under `root`.
        private def in_context?(entry : Entry, panel : Widget?, root : Widget?) : Bool
            case entry
            in Action
                entry.panel.same?(panel)
            in WeakRef(Widget)
                return false unless widget = entry.value
                widget.find_panel.same?(panel) && (root.nil? || top_of(widget).same?(root))
            end
        end

        # Whether the entry claims its chord in `panel`'s context (nil: the window's) - a shown shortcut while its widget
        # is under `root` (nil: any); a gone widget's claims none
        private def claims?(entry : Entry, panel : Widget?, root : Widget?) : Bool
            case entry
            in Action          then entry.panel.same?(panel)
            in WeakRef(Widget) then in_context?(entry, panel, root)
            end
        end

        # THE DUPLICATE DIAGNOSTIC (check_duplicates): how many {chord, context} were found claimed twice where one claim
        # is an action - each once per build (specs read it, whatever Widget.enable_warnings says)
        getter duplicates_found : Int32 = 0

        # The {chord, context} already reported since the last clear_actions (the context by WeakKey; 0: the window)
        @reported = Set({Shortcut, UInt64}).new

        # Every chord an action claims, checked against the live tree under `root`: another action of its context, or a
        # shown shortcut whose widget is in it, is a DUPLICATE - tree order decides (the action stands where its context
        # stands, before what that context holds), and the other never runs: counted and, under Widget.enable_warnings,
        # warned, once per {chord, context} per build. App calls it after a tree is installed and the old one let go (a
        # rebuild's actions and its new widgets then meet once): O(all entries + the chords' with an action * depth), next
        # to the build's O(n). An action registered outside a build checks its own chord at once (check_chord). A shown
        # shortcut entering later (an event handler's add, a grid's recycled cell) is checked at the next build - one that
        # leaves before it is never reported: checking at each enter would cost every enter its chord's entries.
        def check_duplicates(root : Widget?) : Nil
            @entries.each { |shortcut, entries| check_chord(shortcut, entries, root) }
        end

        private def check_chord(shortcut : Shortcut, entries : Hash(UInt64, Entry), root : Widget?) : Nil
            entries.each_value do |action|
                next unless action.is_a?(Action)
                key = {shortcut, action.panel.try { |panel| WeakKey.of(panel) } || 0_u64}
                next if @reported.includes?(key)
                next unless entries.each_value.any? { |other| !other.same?(action) && claims?(other, action.panel, root) }
                @reported << key
                @duplicates_found &+= 1
                next unless Widget.enable_warnings
                where = action.panel.try { |panel| "in panel '#{panel.path_id}'" } || "(global)"
                STDERR.puts "WARNING: Duplicate shortcut '#{shortcut.to_display_string}' #{where}"
                STDERR.puts "  The first in tree order takes it; the other never runs."
            end
        end

        # A shown shortcut is its widget's click; an action its context's act (its panel's, else the root's)
        private def fire(entry : Entry, root : Widget?) : Bool
            case entry
            in Action
                if context = entry.panel || root
                    context.act { entry.block.call }
                else
                    entry.block.call
                    true
                end
            in WeakRef(Widget)
                entry.value.try(&.trigger_click) || false
            end
        end

        private def chord_entries(shortcut : Shortcut) : Hash(UInt64, Entry)
            @entries[shortcut] ||= {} of UInt64 => Entry
        end

        private def top_of(widget : Widget) : Widget
            node = widget
            while up = node.acts_within
                node = up
            end
            node
        end

        # Drop the app's actions (each rebuild: its build registers them again). The shown shortcuts stay: they follow
        # their widgets, and a widget the rebuild leaves out takes its own with it.
        def clear_actions
            @revision &+= 1
            @reported.clear
            @entries.each_value(&.reject! { |_, entry| entry.is_a?(Action) })
        end
    end
end
