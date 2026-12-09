require "weak_ref"
require "./weak_key"
require "./widget"
require "./drag_manager"
require "./overlay"
require "../dsl/builder"

module CrymbleUI
  # What a Display error report is about, so an app can tell them apart (embrace adds where to report a defect):
  # a frame that raised and was recovered from, geometry a gate could not paint, or a defect in the build itself
  # (a miscompile the renderer detected). App#on_display_error receives it with report_display_error's message.
  enum DisplayErrorKind
    Frame
    Unpaintable
    Defect
  end

  # THE LIVE APPS - the one registry of the trees an App holds: every App that installed a root (App#root=), by weak
  # reference - an App nothing else holds is gone, and so is its tree. Keyed by WeakKey (a dead entry's key may be
  # reused: a live entry is the same object). Each entry carries the tick of its last root write, so a judgement can
  # ask for the Apps noted since a mark (the surface census: each example's own). A module, not App's class variable:
  # each App subclass would get its own copy of that.
  module LiveApps
    @@live = {} of UInt64 => {WeakRef(App), UInt64}
    @@tick = 0_u64
    @@building = 0 # Apps inside their build() now (one inside another's: a build that rebuilds another App)
    # The roots the Apps hold, by WeakKey (weakly: a root nothing else holds is gone) - Widget#in_live_tree?'s answer
    @@roots = {} of UInt64 => WeakRef(Widget)
    # The widgets showing a shortcut that a running build's adds brought into its tree (Widget#join_live_own): no live
    # tree until its install registers them (join_built)
    @@built = [] of Widget

    # Runs an App's build(): while any App is inside one, a tree is made that no App holds yet
    def self.building(&)
      @@building &+= 1
      begin
        yield
      ensure
        @@building &-= 1
      end
    end

    # Whether some App is inside its build() - its tree made, not yet installed: no sweep may judge it
    def self.building? : Bool
      @@building > 0
    end

    # `widget` shows a shortcut and came into a build's tree (Widget#join_live_own)
    def self.built(widget : Widget) : Nil
      @@built << widget
    end

    # An App installed a tree (App#root=): what came into trees no App held registers where it is in the live tree now -
    # O(built * depth), what came in. One a build still running made (a build inside another's) waits for that build's
    # install; the rest is in no live tree (a widget the reconcile left out, a kept one the build moved into a detached
    # container) and lets go: it may have been registered before the build moved it, and no leave runs while a build
    # moves (Widget#live_moves?). If it joins later, the add that brings it in registers it.
    def self.join_built : Nil
      return if @@built.empty?
      manager = Widget.shortcut_manager?
      @@built.reject! do |widget|
        if widget.in_live_tree?
          manager.try &.enter(widget)
          true
        elsif building?
          false
        else
          manager.try &.leave(widget)
          true
        end
      end
    end

    # `app` wrote its root (App#root=), `old` the one it replaced. O(1).
    def self.note(app : App, root : Widget, old : Widget?) : Nil
      @@tick &+= 1
      @@live[WeakKey.of(app)] = {WeakRef(App).new(app), @@tick}
      old.try { |o| @@roots.delete(WeakKey.of(o)) unless o.same?(root) }
      @@roots[WeakKey.of(root)] = WeakRef(Widget).new(root)
    end

    # `app` was released (App#release): it holds no live tree any more, its `root` none. O(1).
    def self.forget(app : App, root : Widget) : Nil
      @@live.delete(WeakKey.of(app))
      @@roots.delete(WeakKey.of(root))
    end

    # Whether `widget` is a root an App holds now (THE LIVE TREE's top: Widget#in_live_tree?). O(1).
    def self.root?(widget : Widget) : Bool
      @@roots[WeakKey.of(widget)]?.try(&.value).same?(widget)
    end

    # A mark: the Apps noted after it are roots(since: mark)'s
    def self.mark : UInt64
      @@tick
    end

    # The roots the live Apps hold now - of the Apps noted after `since` (pruning the Apps that are gone)
    def self.roots(since : UInt64 = 0_u64) : Array(Widget)
      @@live.reject! { |_, entry| entry[0].value.nil? }
      @@roots.reject! { |_, root| root.value.nil? }
      roots = [] of Widget
      @@live.each_value do |ref, tick|
        next unless tick > since
        ref.value.try(&.root).try { |root| roots << root }
      end
      roots
    end
  end

  # Base class for Crystal UI applications
  # Users extend this and implement build() to create their UI
  abstract class App
    include DSL::BuilderMethods

    # Root widget of the application. Written only by root= (a lint in instrument_tripwires_spec holds it).
    getter root : Widget? = nil

    # THE ONE ROOT WRITE: the App holds this tree from now on, and LiveApps knows it (the rebuild's sweep and the surface
    # census judge trees by the roots LiveApps knows): it is THE LIVE TREE, and what waited for it joins it (a build
    # made it while no App held it: the shortcuts its adds brought in waited - LiveApps.join_built - and a holder of the
    # keyboard in it is back). An App with no root yet holds no tree: nothing to note before. The root it replaces
    # leaves before (install_root) or after (rebuild: its dispose).
    private def root=(root : Widget) : Nil
      old = @root
      @root = root
      LiveApps.note(self, root, old)
      Widget.focus_manager?.try &.note_rejoined(root)
      LiveApps.join_built
    end

    # Callback for exceptions during event handling (set by app for statusbar warnings)
    property on_event_exception : Proc(String, Nil)? = nil

    # Display errors with their kind and, for a defect, the details to report (the short message names none).
    # When it is not set, report_display_error falls back to on_event_exception with the message alone.
    property on_display_error : Proc(String, DisplayErrorKind, String?, Nil)? = nil

    # App's counters (CounterSet: a namespace module, so every App subclass's rebuild bumps the one copy). Cumulative
    # and wrapping (`&+=`).
    module Counters
      class_property rebuild_count : Int32 = 0 # rebuild() calls

      include CounterSet
    end

    def self.rebuild_count : Int32
      Counters.rebuild_count
    end

    def self.reset_rebuild_count
      Counters.rebuild_count = 0
    end

    # Hover tracking (which widget is currently under the mouse)
    # Rebuild flag: explicitly set when DSL tree needs to be rebuilt.
    # Separate from mark_needs_layout which only affects geometry.
    @needs_rebuild : Bool = false
    # The panel in front takes the keyboard at the next frame (settle_keyboard)
    @enter_front_pending : Bool = false

    # Set at the end of rebuild(), consumed by the renderer AFTER prepare_layout (once layer.widgets is
    # repopulated): every active layer is marked for a pass (LayerRenderer#mark_active_layers), whose record diff
    # repaints only what changed - an unchanged layer keeps its carried buffer. One-shot.
    property rebuild_needs_assessment : Bool = false

    # Request a DSL rebuild on the next frame.
    # Call this when app state changes require build() to produce a new widget tree.
    #
    # `blocks_input`: whether input queued behind this request must wait for the rebuilt tree (the
    # input barrier below). True unless the caller knows the change leaves everything the input acts
    # on in place - embrace's per-cell write, whose rebuild only refreshes the OTHER views of the
    # data. Such a request is applied at the end of the batch, like any rebuild, without ending it:
    # a script typing into a grid would otherwise pay a rebuild per committed cell.
    def request_rebuild(blocks_input : Bool = true) : Nil
      @needs_rebuild = true
      @frame_before_input = true if blocks_input
      @root.try &.mark_needs_layout  # layout needed after rebuild
    end

    def needs_rebuild? : Bool
      @needs_rebuild
    end

    # THE INPUT BARRIER. Structural work deferred to the next frame - a blocking rebuild request, or
    # a widget's announced structural change (VirtualMatrix#invalidate_all!) - leaves state that the
    # next queued event would read stale. EventBatch stops dispatching while this holds, and the run
    # loop renders the frame that applies the work; prepare_layout, which every frame runs, lifts it.
    # Layout, scrolling and content refreshes do not raise it: their coalescing is what keeps a drag
    # to one frame per batch.
    #
    # The frame that lifts it applies that work for EVERY widget that announced it - painted or not.
    # A widget applies it while it paints, but occlusion culling, a closed or hidden panel or an empty
    # viewport skip the painting, and the barrier comes down all the same; so an announcing widget
    # (`owner`) also registers, and finish_frame applies what it still holds before the next input.
    def request_frame_before_input(owner : Widget? = nil) : Nil
      @frame_before_input = true
      owner.try { |w| register_input_flush(w) }
    end

    # Registers structural work the next input depends on without raising the barrier - a per-cell
    # invalidation, a deferred scroll: they keep coalescing within a batch, and finish_frame applies
    # them after the frame whether or not the widget painted.
    def register_input_flush(owner : Widget) : Nil
      @input_flushers << owner
    end

    # Once per frame, after the frame is rendered and its render trigger stamped, before the next input
    # is dispatched: every registered widget still in the tree applies the structural work it holds
    # (Widget#flush_before_input - a no-op for one that painted). A widget a rebuild replaced is skipped:
    # its successor inherited the work and registered itself. A registration made during these flushes
    # lands in the next frame; nothing is carried forward. True when some work ran - its marks moved
    # the render trigger after the stamp, so the renderer must not idle before the next frame.
    #
    # Every registered widget is flushed even if one raises - one failure must not strand the others'
    # work behind a lowered barrier - and the first failure is raised after the last. What it means is
    # the renderer's to say, as for any frame: SFMLRenderer reports it, TestRenderer lets it out.
    #
    # Also true when a hover derivation is owed (hover_owed?: a grid's scroll served after this frame's derivation): the
    # next frame derives it.
    def finish_frame : Bool
      ran = false
      begin
        ran = flush_input_work
      ensure # a flusher that raised must not keep a released holder the keyboard into the next input
        released = reconcile_released_keyboard
      end
      ran || released || hover_owed?
    end

    # The keyboard's holder is out of its tree at the frame's end (Widget#release_own - a grid scrolled out the cell
    # whose open list held it, a flush released it, its panel or a stack around it was removed): the keyboard is
    # reconciled before the next input, as after a rebuild (reconcile_keyboard). True: it moves - the holder is out
    # of its tree, and nothing placed the keyboard since (a list that handed it back to its box leaves nothing to do:
    # FocusManager#holder_left? is false then).
    private def reconcile_released_keyboard : Bool
      return false unless (fm = Widget.focus_manager?) && fm.holder_left? && (root = @root)
      reconcile_keyboard(fm, root)
      true
    end

    # The keyboard reconciled to `root` (FocusManager#reconcile_focus, the rule for a cut chain): when it dropped out
    # of a panel, the panel now in front takes it
    private def reconcile_keyboard(fm : FocusManager, root : Widget) : Nil
      enter_front_panel if fm.reconcile_focus(root)
    end

    # The registered widgets' structural work (finish_frame)
    private def flush_input_work : Bool
      return false if @input_flushers.empty?
      flushers = @input_flushers
      @input_flushers = Set(Widget).new
      return false unless root = @root
      failure : Exception? = nil
      ran = flushers.reduce(false) do |acc, widget|
        next acc unless widget.widget_in_tree?(root)
        begin
          widget.flush_before_input || acc
        rescue ex
          failure ||= ex
          acc
        end
      end
      failure.try { |ex| raise ex }
      ran
    end

    # An exception from handling input (or from a frame's end) that the app did not handle: to its
    # on_event_exception (embrace: the status bar), else STDERR.
    def report_event_exception(ex : Exception) : Nil
      if handler = @on_event_exception
        handler.call(ex.message.to_s)
      else
        STDERR.puts "Unhandled exception: #{ex.inspect_with_backtrace}"
      end
    end

    # A Display error the renderer recovered from - a frame that raised, geometry it could not paint, or a defect of
    # the build it detected (`kind`; a defect brings `details`, what to report). The renderer already wrote the
    # backtrace or the fault to STDERR. To on_display_error when set, else `message` alone to on_event_exception
    # (embrace: the status bar). Without either, nothing more to say.
    def report_display_error(message : String, kind : DisplayErrorKind = :frame, details : String? = nil) : Nil
      if handler = @on_display_error
        handler.call(message, kind, details)
      else
        @on_event_exception.try(&.call(message))
      end
    end

    @input_flushers = Set(Widget).new

    def input_waits_for_frame? : Bool
      @frame_before_input
    end

    @frame_before_input = false

    @hovered_widget : Widget? = nil
    # The pointer: where the last move (outside a gesture) or wheel was reported, nil before the first
    @last_mouse_position : Vec2? = nil
    # What the hover was last derived from (update_hover): the pointer and the versions of what can move the geometry
    # under it without a layout of the root - a widget laid out again in place, a scroll a hit test reads
    @hover_derived_from : {Vec2?, UInt64, UInt64}? = nil
    # The root was laid out or the front panel changed while a button was held: a derivation the gesture's end owes
    @hover_owed : Bool = false

    # Get the currently hovered widget (ImGui-style API)
    def hovered_widget : Widget?
      @hovered_widget
    end

    # Check if a specific widget is currently hovered (ImGui-style API)
    def is_widget_hovered?(widget : Widget) : Bool
      @hovered_widget == widget
    end

    # Callback invoked when hover state changes
    @hover_change_callback : Proc(Nil)? = nil

    # Set callback to be invoked when hover state changes
    # Typically called in build() to wire up hover-dependent UI updates
    def on_hover_change(&block : -> Nil)
      @hover_change_callback = block
    end

    # Callback invoked when close is requested (X button, Alt+F4, etc.)
    @close_callback : Proc(Nil)? = nil

    # Set close callback - context-aware:
    # Inside a window_panel block: sets panel's on_closed callback
    # Otherwise: sets App's window close callback
    #
    # Example (App-level):
    #   on_closed do
    #     save_data()
    #     self.quit  # Actually close the window
    #   end
    #
    # Example (panel-level):
    #   window_panel("My Panel", ...) do
    #     on_closed { handle_panel_close }
    #   end
    def on_closed(&block : -> Nil)
      # Check if we're inside a window_panel DSL block
      if (stack = @container_stack) && !stack.empty?
        container = stack.last
        if container.is_a?(WindowPanel)
          container.on_closed(&block)
          return
        end
      end
      @close_callback = block
    end

    # Internal: Handle close request from window manager
    def handle_close_request
      if callback = @close_callback
        callback.call
      else
        # No callback set - default behavior is to quit immediately
        quit
      end
    end

    # The gesture in progress: the button that pressed it (nil: none), the widget it pressed (nil when the press hit
    # nothing) and where the pointer was last seen during it
    @pressed_button : MouseButton? = nil
    @mouse_down_widget : Widget? = nil
    @gesture_point : Vec2 = Vec2.zero

    # Drag-and-drop manager
    @drag_manager : DragManager = DragManager.new

    # During a rebuild: the widgets the gesture in progress holds (the pressed one, the drag's), each mapped to the
    # new widget reconcile copied its state into (to itself while unpaired).
    @counterparts = {} of Widget => Widget

    # During a rebuild: every widget of the old tree, taken before build() - a new child found in it is a widget the
    # app kept across builds. It holds the old widgets alive until reconcile ends, so a freed address can never
    # come back as a new widget's (identity: Widget's == is Reference's, its hash its creation serial - StableHash).
    @old_tree = Set(Widget).new

    # Get the drag manager (for layer rendering)
    def drag_manager : DragManager
      @drag_manager
    end

    # Cached topmost panel (for rendering optimization)
    @topmost_panel : WindowPanel? = nil

    # Callback to quit the application (set by renderer)
    @quit_callback : Proc(Nil)? = nil

    def initialize
    end

    # Request application quit (closes the window)
    # Call this from menu items or shortcuts to exit the app
    def quit
      @quit_callback.try &.call
    end

    # Set quit callback (called by renderer)
    def quit_callback=(callback : Proc(Nil))
      @quit_callback = callback
    end

    # Override in subclasses to set a custom window background color.
    # Returns nil to use Theme.current.app_background (the default).
    def app_background_color : Color?
      nil
    end

    # Overlay primitives drawn directly to the window after all layers
    # Override in subclasses for splash screens, overlays, etc.
    # Receives window dimensions; primitives use absolute screen coordinates. Drawn straight to the
    # window, as handed, with no clip stack: a PushClip/PopClip raises WindowDirectClipError. Place their
    # edges on whole pixels (PixelSnap.snap a centred position): on the window a pixel centre exactly on
    # an edge is decided by the GL implementation, and drivers - and the web canvas - disagree.
    def overlay_primitives(window_width : Float64, window_height : Float64) : Array(DrawPrimitive)?
      nil
    end

    # State property macro - automatically triggers rebuild when changed
    # Usage: state count : Int32 = 0
    # This generates a property with a custom setter that calls rebuild
    #
    # Provides automatic UI updates when state changes.
    #
    # Example:
    #   class MyApp < CrymbleUI::App
    #     state count : Int32 = 0
    #
    #     def build
    #       button("Increment") { @count += 1 }  # Auto-rebuilds!
    #     end
    #   end
    macro state(declaration)
            {% if declaration.is_a?(TypeDeclaration) %}
                {% if !declaration.value.is_a?(Nop) %}
                    @{{declaration.var}} : {{declaration.type}} = {{declaration.value}}
                {% else %}
                    @{{declaration.var}} : {{declaration.type}}
                {% end %}

                def {{declaration.var}} : {{declaration.type}}
                    @{{declaration.var}}
                end

                # Nil, so `-> { self.x = v }` is a Proc(Nil) itself: a setter leaks no counter into the callbacks
                # that end in one.
                def {{declaration.var}}=(value : {{declaration.type}}) : Nil
                    @{{declaration.var}} = value
                    # Request rebuild — app state changed, DSL tree needs updating
                    request_rebuild
                end
            {% end %}
        end

    # FUTURE: Observable Objects Pattern (Option 2)
    #
    # For more complex state management with nested objects, we may want
    # to implement an Observable pattern.
    #
    # Concept:
    #   class UserData
    #     include Observable
    #     published property name : String = ""
    #     published property age : Int32 = 0
    #   end
    #
    #   class MyApp < CrymbleUI::App
    #     observe user_data : UserData = UserData.new
    #
    #     def build
    #       text(@user_data.name)  # Auto-rebuilds when name changes
    #     end
    #   end
    #
    # This would require:
    # - Observable module with published macro
    # - observe macro in App that subscribes to object changes
    # - Change notification system
    #
    # For now, the `state` macro handles simple properties well enough.
    # We'll add this if/when we need nested object tracking.

    # Build the application UI (abstract - users implement this)
    # Should return the root widget
    #
    # A widget the build keeps (memoized in the App) may move between parents within one build. A kept widget that
    # a build leaves out of every tree is disposed when the rebuild (or build_tree) ends - its children and links
    # dropped - and is dead: a later build that adds it again raises. Keep it in every build, or build a new instance.
    # One the build moves into a container outside the tree (one the App holds) is not disposed: it leaves the live
    # tree (its shown shortcut goes: LiveApps.join_built) and may come back.
    abstract def build : Widget

    # Called once, when the app starts running: the renderer (and its scheduler, focus and shortcut
    # managers) is up and the tree is built, before the first frame. Start the app's timers here -
    # `build` describes the UI and runs again on every rebuild, and its first run (which reads the
    # window's size and title) comes before the renderer exists.
    #
    #   def on_start
    #     every(1.second) { self.now = Time.local.to_s("%H:%M:%S") }
    #   end
    def on_start
    end

    @started = false

    # Run on_start, once. Called by the renderer (WindowRenderer#start, TestRenderer#render_frame).
    def start : Nil
      return if @started
      @started = true
      on_start
    end

    # Run the block every `interval`, until the returned Timer is cancelled.
    def every(interval : Time::Span, &block : -> Nil) : Timer
      scheduler = Widget.scheduler
      Timer.new(scheduler, scheduler.schedule(interval, repeating: true, &block))
    end

    # Run the block once, after `delay`.
    def after(delay : Time::Span, &block : -> Nil) : Timer
      scheduler = Widget.scheduler
      Timer.new(scheduler, scheduler.schedule(delay, &block))
    end

    # Build and set the widget tree
    def build_tree
      # Drop the app's shortcut actions before the build registers them again (the shortcuts widgets show follow
      # their widgets). Skipped before the renderer installs the manager (first build).
      Widget.shortcut_manager?.try(&.clear_actions)

      install_root(LiveApps.building { build() })
    end

    # The app is done with: its tree leaves for good, as a root build_tree replaces does (Widget#leave_tree) - its
    # root disposed, its window's overlays closed, its layers released with the widgets standing on them, so nothing
    # of it stays a dependent of the global theme and zoom Sources. The root stays the app's, dead; a second release
    # finds nothing left. A released app holds no live tree (LiveApps forgets it), even when a hook of its raises - the
    # raise goes on after.
    def release : Nil
      # once: a released app is no live one - a release a hook made raise is not run again (its tree is half told)
      return unless (root = @root) && LiveApps.root?(root)
      begin
        root.leave_tree(terminal: true)
      ensure # released whatever an app's hook raised in its leave
        LiveApps.forget(self, root)
      end
    end

    # Make `root` the app's tree as a first build does: its open panels count as seen (no raise), and the front
    # one takes the keyboard at the next frame, as any panel the app opens does - launch is an opening.
    protected def install_root(root : Widget) : Nil
      # A root it replaces leaves the app's tree for good, as a rebuild's old tree does (Widget#leave_tree): what the
      # new tree did not take is disposed - dead, like a rebuild's left-out (see #build) - and its layers released; a
      # window's overlays with it (Window#release_own)
      @root.try do |old|
        next if old.same?(root)
        old.leave_tree(terminal: true, keep: root)
      end
      self.root = root
      # the tree comes in whole - one a build made, or one installed as it is (made outside any build: no add queued
      # what it shows): what it shows registers (idempotent for what the build queued). O(tree), what came in, once.
      root.join_live_subtree
      Widget.shortcut_manager?.try &.check_duplicates(root) # its actions meet what it shows, once
      root.find_all_panels.each { |panel| panel.seen_open = !panel.closed }
      enter_front_panel if root.find_topmost_panel
    end

    # The panel in front takes the keyboard at the next frame, laid out (settle_keyboard); no input runs before.
    private def enter_front_panel : Nil
      @enter_front_pending = true
      request_frame_before_input
    end

    # Find widget by ID in the widget tree
    def find(id : String) : Widget?
      @root.try &.find_by_id(id)
    end

    # Find widget by path ID
    def find_by_path(path : String) : Widget?
      @root.try &.find_by_path(path)
    end

    # Find all widgets matching condition
    def find_all(&block : Widget -> Bool) : Array(Widget)
      if r = @root
        r.find_all(&block)
      else
        [] of Widget
      end
    end

    # Trigger rebuild of widget tree with reconciliation
    def rebuild
      {% if flag?(:DEBUG_RENDER) %}
        puts "\n[REBUILD TRIGGERED - Layer objects will be recreated!]"
        # Print callstack to see what triggered rebuild
        begin
          raise Exception.new
        rescue ex
          ex.backtrace.each_with_index do |line, i|
            break if i >= 10 # Limit to 10 lines
            puts "  #{line}"
          end
        end
      {% end %}

      Counters.rebuild_count &+= 1

      # Drop the app's shortcut actions before the build registers them again; the shortcuts widgets show follow
      # their widgets (the old tree's leave with it, below: dispose_subtree)
      Widget.shortcut_manager?.try(&.clear_actions)

      old_root = @root

      # The widgets a gesture in progress holds (the pressed one - crucial for e.g. scrollbar scrolling - and
      # the drag's): reconcile records what it pairs each with, and they are handed on after it.
      @counterparts.clear
      held = @drag_manager.held_widgets
      @mouse_down_widget.try { |w| held << w }
      held.each { |widget| @counterparts[widget] ||= widget }
      # The open anchored popups: each goes on from its anchor's successor (carry_popups) - an anchor is held, so
      # reconcile records what it pairs it with
      anchored = open_anchored(old_root)
      anchored.try &.each { |popup| popup.anchor.try { |anchor| @counterparts[anchor] ||= anchor } }

      # The old tree, before build() can move a kept widget out of it (add_child takes it from its old list). Within one
      # build a kept widget may move between parents; one the build leaves out is disposed below and dead (see #build).
      @old_tree.clear
      old_root.try { |root| collect_old_tree(root) }

      # Build new tree
      new_root = LiveApps.building { build() }

      # Reconcile old and new trees. A panel open now that was not at the last rebuild (new, or reopened) comes to
      # the front and takes the keyboard - raise_z only: these instances are not laid out yet, settle_keyboard
      # hands the keyboard over at the next frame.
      if old_root
        # the reconcile is the build's: it moves what it carries (an open popup, re-anchored: carry_popups) into the
        # tree no App holds yet - no way out of the live tree (Widget#live_moves?)
        LiveApps.building { reconcile_tree(old_root, new_root, anchored) } if root_pairs?(old_root, new_root)
        self.root = new_root
        opened = false
        new_root.find_all_panels.each do |panel|
          if !panel.closed && !panel.seen_open
            panel.raise_z
            opened = true
          end
          panel.seen_open = !panel.closed
        end
        enter_front_panel if opened
      else
        install_root(new_root)
      end

      # The hovered widget is of the old tree: none until the next frame derives it on the new one (follow_pointer_hover:
      # the rebuild lays the root out) or the pointer moves
      @hovered_widget = nil

      # Reconcile keyboard focus to the new tree. A reconciled widget already had
      # focus transferred in reconcile() above; but a widget that was REMOVED
      # (e.g. a closed dialog) leaves focus dangling on an orphan that keeps
      # eating key events (a stale TextInput swallows Alt+Left so the panel
      # shortcut never fires). Mirrors the @hovered_widget reset.
      Widget.focus_manager?.try { |fm| reconcile_keyboard(fm, new_root) }

      # Hand the gesture to the widgets that replaced the ones it holds - the pressed one (a drag of a
      # scrollbar or a panel goes on) and the drag's (a pending drag keeps the payload its pressed source
      # offered). Without this they point at dead nodes.
      @mouse_down_widget = @mouse_down_widget.try { |w| counterpart(w, new_root) }
      @drag_manager.rebind { |w| counterpart(w, new_root) }
      # The DISCARDED tree is disposed now - once, BEFORE the sweep below: dispose_subtree tells it it leaves for good
      # (a matrix releases its adapter's cells: the sweep's Layer#release would otherwise dispose them with the rest
      # of a released layer's unreachable widgets) and kills it, so the sweep's release finds its widgets dead and
      # does not dispose (nor tell) them again. Its own lists: a kept widget is the new tree's (its link moved with it)
      # and is not walked. Disposing releases the old widgets' pull-cache nodes (Dynamic widgets' @primitives_node
      # captured the immortal theme/zoom Sources; without this every rebuild would pin another dead generation) -
      # safe: reconcile built new_root fresh and never copies @primitives_node, and the repointing above is done.
      # (Overlays are migrated live out of old_root and disposed on their own drop paths.) NEVER on the live tree: a
      # build() that memoizes its root (TestApp#build after root_widget=) makes old_root the new root - disposing it
      # would gut the live tree.
      old_root.try { |r| r.dispose_subtree unless r.same?(new_root) }
      Widget.shortcut_manager?.try &.check_duplicates(new_root) # the build's actions meet the live tree, once
      @counterparts.clear
      @old_tree.clear

      # Clean up orphaned layers from the registry
      # Old layers from the old widget tree are no longer reachable - remove them
      # This prevents @@all_layers from growing unboundedly with each rebuild
      Layer.cleanup_orphaned_layers(new_root)

      # Same cleanup for the WindowPanel/Popup topmost-lookup registries (mirrors Layer's).
      # Old panel/popup instances from the discarded old_root are no longer reachable — drop
      # them so @@all_panels/@@all_popups don't grow unboundedly across rebuilds.
      WindowPanel.cleanup_orphaned(new_root)
      Popup.cleanup_orphaned(new_root)

      # Clean up orphaned widgets from active layers.
      # Reconciled layers may retain widgets from the old tree that weren't
      # @[Reconcile]d — new widgets get appended, old ones accumulate.
      Layer.cleanup_orphaned_widgets(new_root)

      # After a rebuild every layer gets a pass, deferred until prepare_layout repopulates layer.widgets:
      # its record diff repaints what the new widgets changed and nothing else (LayerRenderer#mark_active_layers,
      # gated on @rebuild_needs_assessment + did_layout).
      @rebuild_needs_assessment = true

      @needs_rebuild = false
    end

    # The rebuild's reconcile of the old tree into the new one, then the carry of the anchored popups open across it
    private def reconcile_tree(old_root : Widget, new_root : Widget, anchored : Array(Popup)?) : Nil
      reconcile(old_root, new_root)
      anchored.try { |popups| carry_popups(popups, new_root) }
    end

    # Reconcile old and new widget trees: copy each paired old widget's state into its new widget, then pair their
    # children. Which widgets pair is reconcile_children's (and root_pairs?'s) decision; this one decides only by
    # class - an id match across classes copies nothing, but its children are still paired.
    private def reconcile(old_widget : Widget, new_widget : Widget)
      {% if flag?(:DEBUG_RENDER) %}
        puts "[RECONCILE] old=#{old_widget.class.name.split("::").last}##{old_widget.path_id} vs new=#{new_widget.class.name.split("::").last}##{new_widget.path_id}"
      {% end %}
      copy_widget_state(old_widget, new_widget) if old_widget.class == new_widget.class
      reconcile_children(old_widget, new_widget)
    end

    # The root pairs by the same rule as any child: a kept root stays itself (reconciled not at all), equal ids or
    # two id-less roots of one class pair, anything else starts fresh.
    private def root_pairs?(old_root : Widget, new_root : Widget) : Bool
      return false if @old_tree.includes?(new_root)
      (id = new_root.id) ? old_root.id == id : old_root.id.nil? && old_root.class == new_root.class
    end

    # Pair the children - EACH OLD CHILD AT MOST ONCE, or two new widgets share its Sources and its Layer:
    # - a widget kept across builds (the same instance, in @old_tree) stays itself: it is not paired, and
    #   counts toward nothing below;
    # - ids match ids, in order: the k-th new child with an id takes the k-th old one with it;
    # - id-less children match the id-less old ones in their order among themselves; an old head of
    #   another class is used up, and the new child starts fresh (k-th with k-th);
    # - an old child with an id is never paired by position.
    # The two queues share no old child, so one pass in new-child order is enough (and keeps the side effects of
    # copy_state_from in that order). A kept child the build moved into the new tree is in old_parent's list no more
    # (add_child moves it: one list).
    private def reconcile_children(old_parent : Widget, new_parent : Widget)
      by_id = {} of String => Deque(Widget)
      id_less = Deque(Widget).new
      old_parent.children.each do |old_child|
        # One list: a listed child's link names its lister. Only app code writing `children` breaks that - a checked
        # build raises, a release build leaves that child unpaired.
        unless old_child.parent.same?(old_parent)
          {% if flag?(:verify_bounds) || flag?(:cache_validation) %}
            raise "one list broken: #{old_child.class.name}##{old_child.id} is listed by #{old_parent.class.name}##{old_parent.id} but its parent is another"
          {% end %}
          next
        end
        if id = old_child.id
          (by_id[id] ||= Deque(Widget).new) << old_child
        else
          id_less << old_child
        end
      end

      new_parent.children.each do |new_child|
        next if @old_tree.includes?(new_child)
        old_child = (id = new_child.id) ? by_id[id]?.try(&.shift?) : id_less.shift?
        if old_child.nil? || (id.nil? && old_child.class != new_child.class)
          {% if flag?(:DEBUG_RENDER) %}
            puts "[RECONCILE] no old match for #{new_child.class.name.split("::").last}##{new_child.id} -> fresh"
          {% end %}
          next
        end
        reconcile(old_child, new_child)
      end
    end

    private def collect_old_tree(widget : Widget) : Nil
      @old_tree << widget
      widget.children.each { |child| collect_old_tree(child) }
    end

    # The anchored popups open in `root`'s window (its overlays), or nil when none is - no allocation then
    private def open_anchored(root : Widget?) : Array(Popup)?
      return nil unless overlays = root.as?(Window).try(&.overlays)
      return nil unless overlays.any? { |o| o.as?(Popup).try(&.anchor) }
      overlays.compact_map { |o| o.as?(Popup).try { |popup| popup if popup.anchor } }
    end

    # THE CARRY: an anchored popup open across a rebuild goes on from its anchor's successor - the widget reconcile
    # paired the anchor with (counterpart) - and the successor is told (Widget#popup_carried): a library host's list, a
    # menu's dropdown and an app's own popup alike. An anchor still in the new tree (kept, or inside an overlay the
    # window migrated) needs none; one the build left out has no successor, and its popup closes with the old tree (its
    # host's leave, else the window's rule: Window#follow_anchors); one the build itself closed (app code: close_popups)
    # is no overlay any more and goes nowhere. Inside the build's reconcile: no way out of the live tree
    # (Popup#anchor=).
    private def carry_popups(popups : Array(Popup), new_root : Widget) : Nil
      popups.each do |popup|
        next unless popup.parent.same?(new_root) # still open: one the build closed was disposed (remove_overlay)
        next unless (old = popup.anchor) && (successor = counterpart(old, new_root)) && !successor.same?(old)
        popup.anchor = successor
        successor.popup_carried(popup, from: old)
      end
    end

    # Copy state from old to new widget (preserves positions, etc.)
    private def copy_widget_state(old : Widget, new : Widget)
      record_counterpart(old, new)
      new.bounds = old.bounds
      new.copy_state_from(old)
    end

    # Remember `new` as the counterpart of a widget the gesture holds. Reconcile pairs each old widget once, so
    # this is the only pairing it gets.
    private def record_counterpart(old : Widget, new : Widget) : Nil
      return if @counterparts.empty? # no gesture held: the common rebuild, no probe for each reconciled widget
      @counterparts[old] = new if @counterparts.has_key?(old)
    end

    # The widget that is `old` after the rebuild into `new_root`: `old` itself if it is still in the new tree
    # (a memoized root, an overlay the window migrated) - its parent chain reaches the new root; else the one
    # reconcile paired it with; else nil (it is gone). (One false positive, accepted: an old child of a
    # memoized parent still points at it.)
    private def counterpart(old : Widget, new_root : Widget) : Widget?
      return old if old.widget_in_tree?(new_root)
      paired = @counterparts[old]?
      paired unless paired.nil? || paired.same?(old)
    end

    # Update hover state based on what's under the mouse
    # Returns true if hover changed (needs redraw), false otherwise
    def update_hover(point : Vec2) : Bool
      return false unless root = @root

      # The pointer reported: a frame derives the hover here again when what lies under it moves (follow_pointer_hover)
      @last_mouse_position = point

      # Find widget under mouse
      current_hover = root.hit_test(point)

      # Check if hover changed
      hover_changed = (current_hover != @hovered_widget)
      if hover_changed
        @hovered_widget.try &.on_mouse_exit
        @hovered_widget = current_hover
        current_hover.try &.on_mouse_enter
      end

      # Tell the hovered widget where the mouse is, in its own space: what it highlights may be a part of
      # it (a bar, a cell). Optional, duck-typed: `on_hover_move(point)`.
      if (hovered = current_hover) && hovered.responds_to?(:on_hover_move)
        hovered.on_hover_move(hovered.to_content(point))
      end
      stamp_hover # before the callback: what the app's callback moves under the pointer is derived again

      # Always fire hover callback (position-dependent widgets like VirtualMatrix
      # need updates on every move, not just widget changes)
      @hover_change_callback.try &.call

      hover_changed
    end

    # A press begins a GESTURE, its button's: only that button's release ends it (handle_mouse_up). A press of another
    # button while one is held is no gesture of its own and is ignored whole; a press of the held button means its
    # release was lost - that gesture ends first (end_gesture).
    def handle_mouse_down(point : Vec2, button : MouseButton = MouseButton::Left)
      drop_keyboard_reveal
      if held = @pressed_button
        return unless held == button
        end_gesture # first: it may rebuild, and the press lands in the tree it made
      end
      return unless root = @root

      dismiss_popups(point)

      @pressed_button = button
      @gesture_point = point
      # A press focuses what it hits - only a focusable widget, so a scrollbar leaves a TextInput its
      # focus - and clears focus on a press that hits nothing. Here, not in a renderer, so every path
      # to a press (both renderers, test helpers, a spec calling this) gives the focus a real one does.
      if widget = root.hit_test(point)
        focus_on_press(widget)
        @mouse_down_widget = widget
        if dismiss_menus(widget) # it closed the menu it landed on: that is its whole effect
          @mouse_down_widget = nil
          return
        end

        # Start drag tracking if widget or an ancestor is Draggable
        if draggable = widget.find_ancestor(self_too: true, &.is_a?(Draggable))
          @drag_manager.begin_drag_tracking(draggable, point, button)
        end

        # Into the widget's own space: hit_test already found it by converting the point on the
        # way down through every ScrollView; delivering the raw window point would make the
        # widget's own `point - absolute_bounds` wrong by exactly the scroll.
        widget.on_mouse_down(widget.to_content(point), button)

        # Cancel drag tracking if widget claimed the click for its own purpose
        # (e.g., VirtualMatrix resize — drag tracking would intercept mouse_move)
        if @drag_manager.state.pending? && widget.suppresses_drag?
          @drag_manager.cancel_drag
        end
        # Rebuild only if explicitly requested (not for layout-only changes); it hands the press to the pressed
        # widget's replacement
        rebuild if needs_rebuild?
      else
        Widget.focus_manager?.try &.clear_focus
      end
    end

    # A press focuses what it hits - only a widget that takes the focus on a click - and files no reveal: the pressed
    # widget is shown under the pointer, and a reveal would scroll it away before the press is delivered (it once
    # landed a grid's border press on the line before). Tab and a programmatic focus reveal; an act the click
    # triggers (a list's open) files its own reveal. Named, like the dismissals below, so the test Driver's act
    # focuses as a press does.
    def focus_on_press(widget : Widget) : Nil
      Widget.focus_manager?.try &.focus(widget, reveal: false) if widget.takes_focus_on_click?
    end

    # The two dismissals a mouse-down makes around its handler, named so the test Driver runs the
    # same ones for an act by id (src/testing/driver.cr). Their ORDER is part of the contract and
    # is kept by handle_mouse_down: popups first, before the hit test, so a popup a click outside
    # closes can never be the widget that click lands on; menus after, because whether they close
    # depends on WHERE the click landed.

    # Close every popup the click at `point` (window space) is outside of.
    def dismiss_popups(point : Vec2) : Nil
      @root.as?(Window).try &.notify_overlays_of_click(point)
    end

    # A click dismisses every open menu it is not inside - by the one rule a popup closes by (Widget#within?: a click
    # in its dropdown, or in a popup dropped from it, is inside the menu). `target` is what the click landed on; nil
    # (nothing hit) dismisses nothing, as ever. A press on an open menu's label closes that menu - the one way its label
    # closes it: a close is no act, so a menu that does not act closes so too - and is that press's whole effect: true,
    # and no handler hears it and no click follows (the click would open it again).
    def dismiss_menus(target : Widget?) : Bool
      return false unless (widget = target) && (root = @root)
      return true if widget.is_a?(Dismissable) && widget.dismiss_overlay
      close_all_menus(root, outside_of: widget)
      false
    end

    # Dismiss every dismissable overlay in the tree (close menus, deactivate menubars).
    # Returns true iff something was actually open — so ESC can report it consumed the key.
    # Dispatched via the Dismissable capability; the App never type-checks Menu/MenuBar.
    private def close_all_menus(widget : Widget, outside_of hit : Widget? = nil) : Bool
      dismissed = false
      widget.find_all { |w| w.is_a?(Dismissable) }.each do |w|
        next if hit.try(&.within?(w))
        dismissed = true if w.as(Dismissable).dismiss_overlay
      end
      dismissed
    end

    # Close every open popup (Ctrl+Tab does, as a press elsewhere does)
    def close_popups : Nil
      @root.as?(Window).try &.close_popups
    end

    # Close every open menu (Ctrl+Tab does, as a press elsewhere does). True when one was open.
    def close_menus : Bool
      @root.try { |r| close_all_menus(r) } || false
    end

    # Handle ESC key press - cancels drags and closes menus
    # Returns true if something was cancelled/closed
    def handle_escape : Bool
      # Priority 1: Cancel active drag
      if @drag_manager.dragging? || @drag_manager.state.pending?
        @drag_manager.cancel_drag
        return true
      end

      # Priority 2: Close menus
      close_menus
    end

    # Handle mouse move events (for dragging and hover)
    # Returns true if needs redraw, false otherwise
    def handle_mouse_move(point : Vec2) : Bool
      @gesture_point = point if mouse_down?
      drop_keyboard_reveal if mouse_down?
      # Drag-and-drop takes priority
      if @drag_manager.state.phase != DragPhase::Idle
        if root = @root
          return @drag_manager.update_drag(point, root)
        end
      end

      # Handle widget dragging if mouse is down (WindowPanel, ScrollView, etc.)
      if mouse_down?
        if widget = @mouse_down_widget
          widget.on_mouse_move(widget.to_content(point))
          # Rebuild only if explicitly requested (not for layout-only changes)
          rebuild if needs_rebuild? # it hands the press to the pressed widget's replacement
          # Return true to trigger redraw during drag
          return true
        end
      end

      # Update hover when not dragging (matches SFML renderer behavior)
      update_hover(point)
    end

    # The release of the gesture's button ends it: its drop, its widget's release and - Left - its click. Any other
    # release (another button's, or one with no gesture held) is ignored.
    def handle_mouse_up(point : Vec2, button : MouseButton = MouseButton::Left)
      return unless root = @root
      return unless button == @pressed_button

      # Complete drag-and-drop if active
      if @drag_manager.dragging?
        # The drop lands on what is under the release now - a scroll since the last move (with no frame
        # between, in one input batch) may have moved another target there.
        @drag_manager.follow_pointer(point, root)
        @drag_manager.end_drag(point)
        # Skip normal click processing after drag
        @pressed_button = nil
        @mouse_down_widget = nil
        return
      end

      # Cancel pending drag if threshold not reached
      if @drag_manager.state.pending?
        @drag_manager.cancel_drag
      end

      # Call on_mouse_up on the widget that was pressed
      if widget = @mouse_down_widget
        widget.on_mouse_up(widget.to_content(point), button)

        # If mouse released over the same widget, trigger click (left-click only)
        if button == MouseButton::Left
          if hit = root.hit_test(point)
            if hit == widget
              widget.trigger_click
            end
          end
        end

        # Rebuild if explicitly requested
        if needs_rebuild?
          rebuild
        end
      end

      @pressed_button = nil
      @mouse_down_widget = nil
    end

    # End the gesture in progress without its release - the release happened where the app never hears it (the window
    # lost the focus), or was lost (the held button is pressed again). It ends as its release would, with no drop and
    # no click: an active drag is cancelled (its source hears on_drag_end, undropped; the pressed widget hears nothing
    # more, as after a drop), else a pending drag is cancelled and the pressed widget hears the release where the
    # pointer was last seen.
    def end_gesture : Nil
      return unless button = @pressed_button
      dragged = @drag_manager.dragging?
      @drag_manager.cancel_drag
      if !dragged && (widget = @mouse_down_widget)
        widget.on_mouse_up(widget.to_content(@gesture_point), button)
      end
      @pressed_button = nil
      @mouse_down_widget = nil
      rebuild if needs_rebuild?
    end

    # Handle mouse wheel scroll events
    # delta: Vec2 where y is vertical scroll (positive = up, negative = down)
    # point: Mouse position in window coordinates
    # shift: Whether shift key is held (for horizontal scrolling)
    # Ctrl+wheel (`steps`: notches, positive away from the user). Offered first to the widgets under the
    # mouse, innermost first, that zoom content of their own - `on_zoom_wheel(steps, point) : Bool`, the
    # point in the widget's space - and only when none takes it, the whole UI's font zoom.
    def handle_ctrl_wheel(steps : Float64, point : Vec2) : Nil
      @last_mouse_position = point # the wheel reports the pointer as a move does: the frame derives the hover there
      @root.try(&.hit_test(point)).try do |hit|
        hit.each_ancestor(self_too: true) do |current|
          next unless current.responds_to?(:on_zoom_wheel) && current.on_zoom_wheel(steps, current.to_content(point))
          rebuild if needs_rebuild?
          return
        end
      end
      if steps > 0
        FontSizing.zoom_in
      elsif steps < 0
        FontSizing.zoom_out
      end
    end

    def handle_mouse_wheel(delta : Vec2, point : Vec2, shift : Bool = false)
      drop_keyboard_reveal
      @last_mouse_position = point # the wheel reports the pointer as a move does: the frame derives the hover there
      return unless root = @root

      # Find widget under mouse, then walk up the tree handing the wheel to each scroller in turn: each takes
      # the axes it can move on and returns the rest (ScrollView#on_mouse_wheel), in the input frame and in its
      # own space, until nothing is left - a scroller that cannot move that way passes the wheel on
      if widget = root.hit_test(point)
        left = delta
        widget.each_ancestor(self_too: true) do |current|
          break if left.x == 0.0 && left.y == 0.0
          if current.responds_to?(:on_mouse_wheel)
            left = current.on_mouse_wheel(left, current.to_content(point), shift: shift)
          end
        end
        # Rebuild only if explicitly requested
        rebuild if needs_rebuild?
      end
    end

    # A pointer gesture (a press, a drag's move, the wheel) after a keystroke, before its frame (one input batch): the
    # user's newer act - what it scrolls or presses stands, and the keystroke's reveal is not served
    # (FocusManager#reveal_keyboard_point)
    private def drop_keyboard_reveal : Nil
      Widget.focus_manager?.try &.drop_keyboard_reveal
    end

    # Get the widget currently under the mouse (for cursor updates)
    def widget_at(point : Vec2) : Widget?
      @root.try &.hit_test(point)
    end

    # Check if mouse is currently down (for cursor updates during drag)
    def mouse_down? : Bool
      !@pressed_button.nil?
    end

    # Prepare layout if needed, update topmost panel cache
    # Returns true if layout happened OR topmost panel changed, false otherwise
    def prepare_layout(window_size : Size) : Bool
      @frame_before_input = false # this frame applies what the barrier was waiting for
      return false unless root = @root

      did_layout = false
      Widget.flush_laid_out = false
      # The root's layout (what a structural mark walked to), which ends with the flush of the told widgets (a layout
      # input change: each re-lays out under its last constraints, its askers only while an answer moved) - else that
      # flush alone. A mark the flush walks up to the root lays the root out again within it: the root is a relayout
      # boundary (the App uses no size of it).
      if root.needs_layout?
        root.layout(BoxConstraints.loose(window_size), Vec2.new(0.0, 0.0))
        root.state = WidgetState::Clean
        did_layout = true
        Widget::Counters.layout_count &+= 1 # Instrumentation
      else
        Widget.flush_pending_layouts(root)
      end
      did_layout ||= Widget.flush_laid_out?

      # A keystroke that moved or edited where the keyboard acts shows it now, on the tree this frame laid out
      # (FocusManager#reveal_keyboard_point) - before the popups follow their anchors, which its scroll may move
      Widget.focus_manager?.try &.reveal_keyboard_point

      # Every anchored popup follows its anchor, or closes by the window's rule (Window#follow_anchors) - first, so
      # what follows (the keyboard, a drag's hit test) meets only popups that live: an anchor may have moved (a scroll
      # moves it without laying anything out), or left, been disabled or hidden in this layout
      root.as?(Window).try(&.follow_anchors)

      settle_keyboard(root)

      # Check if topmost panel changed (even without layout)
      # This forces cache rebuild when panel z-order changes
      old_topmost = @topmost_panel
      update_topmost_panel_cache
      topmost_changed = (old_topmost != @topmost_panel)

      # A drag follows the tree moving under a still pointer (a scroll moves nothing through layout, a
      # re-layout may): its target, highlight and on_drag_over are what is under the pointer this frame.
      @drag_manager.follow_pointer(@drag_manager.state.current_position, root)
      # So does the hover, on the tree laid out for this frame, before it paints
      follow_pointer_hover(did_layout || topmost_changed)

      did_layout || topmost_changed
    end

    # THE HOVER FOLLOWS THE POINTER AND WHAT LIES UNDER IT (docs/RENDERING_LAWS.md, "Input follows paint"). A move
    # derives it at once (update_hover); a frame derives it here, once, when what lies under the pointer may have
    # changed since it was last derived: the root laid out or the front panel changed (`changed`), a widget laid out
    # again in place, a scroll a hit test reads moved (hover_inputs), or the pointer reported elsewhere (the wheel).
    # While a button is held the pressed widget owns the pointer and nothing derives: what fell due is owed to the first
    # frame after the gesture's end.
    private def follow_pointer_hover(changed : Bool) : Nil
      @hover_owed ||= changed
      derive_hover if hover_owed?
    end

    # Whether the next frame derives the hover: something fell due since the last derivation, and no button is held. A
    # scroll served after this frame's derivation (a grid's, written to its chrome view, served in pre_render_flush or
    # by finish_frame's input flush) is owed so: finish_frame asks for one more frame, and the derivation sees the scroll
    # that frame paints. (A ScrollView's serve there owes nothing: Widget.scroll_version counts the offset its hit test
    # reads, which moved with the layout, not the layer's composited offset.)
    def hover_owed? : Bool
      return false if mouse_down? || @root.nil?
      @hover_owed || @hover_derived_from != hover_inputs
    end

    private def derive_hover : Nil
      if point = @last_mouse_position
        update_hover(point)
      else
        stamp_hover # no pointer yet: nothing lies under it
      end
    end

    private def hover_inputs : {Vec2?, UInt64, UInt64}
      {@last_mouse_position, Widget.relayout_version, Widget.scroll_version}
    end

    private def stamp_hover : Nil
      @hover_derived_from = hover_inputs
      @hover_owed = false
    end

    # The keyboard after a rebuild, on laid-out instances: a pending entry of the front panel (a panel opened,
    # the keyboard's panel closed or gone); then the rule that the keyboard's panel is the front one - a build's
    # own focus, or a programmatic one, into a panel behind raises that panel. In that order: a dialog opened in
    # the same rebuild as a Shape's build focused its grid stays in front.
    private def settle_keyboard(root : Widget) : Nil
      return unless fm = Widget.focus_manager?
      if @enter_front_pending
        @enter_front_pending = false
        root.find_topmost_panel.try { |front| fm.enter(front) }
      end
      return unless (focused = fm.focused_widget) && (panel = outermost_panel(focused))
      panel.raise_z unless panel.in_front?
    end

    private def outermost_panel(widget : Widget) : WindowPanel?
      outer = widget.find_panel
      while outer && (up = outer.find_panel)
        outer = up
      end
      outer
    end

    # Update topmost panel cache (call after layout or panel changes)
    def update_topmost_panel_cache
      @topmost_panel = @root.try &.find_topmost_panel
    end

    # The cursor over a point: what the widget a press there reaches (hit_test: the window's popups first, then its
    # bars, then its panels by z) prefers at it in its own space - a panel's resize handle (its hit test takes the
    # handles before its children), a text field's I-beam, a split's divider - else the arrow. A popup hides what lies
    # below it, never what lies in it.
    def get_cursor_for_point(point : Vec2) : CursorType
      return CursorType::Arrow unless (root = @root) && (widget = root.hit_test(point))
      widget.preferred_cursor(widget.to_content(point)) || CursorType::Arrow
    end

    # Clear all widget render states
    def clear_render_state
      @root.try &.clear_render_state_recursive
    end

    # Reset all caches for recovery after exception (graceful degradation)
    # Releases every surface a frame that raised may have left half-drawn - every widget's, every layer's
    # (owned layers too: a ScrollView's bands, a grid's overlays), the window overlays' and the widgets a layer
    # hosts (grid cells) - and the interaction state. Forces full re-render on next frame
    def reset_all_caches
      if root = @root
        roots = [root] + (root.as?(Window).try(&.overlays) || [] of Widget)
        roots.each do |top|
          top.reset_render_caches_recursive
          top.each_layer_in_subtree do |layer|
            layer.reset_for_recovery
            layer.widgets.each(&.reset_render_caches_recursive)
          end
        end
      end

      # Clear interaction state (widgets may be invalid after exception)
      @hovered_widget = nil
      @mouse_down_widget = nil
      @topmost_panel = nil
      @drag_manager.cancel_drag if @drag_manager.dragging?
    end

    # DEBUG: Find all widgets needing layout (for instrumentation)
    def find_widgets_needing_layout(widget : Widget, depth : Int32 = 0)
      indent = "  " * depth
      if widget.needs_layout?
        puts "#{indent}⚠️  #{widget.class.name.split("::").last}##{widget.path_id} [NeedsLayout]"
      end
      widget.children.each do |child|
        find_widgets_needing_layout(child, depth + 1)
      end
    end
  end
end
