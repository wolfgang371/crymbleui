module CrymbleUI
  module RenderBackend
  end

  # What holds a render surface: answered by pulling its own slot, never by a declaration that could go stale.
  module SurfaceHolder
    # Does this holder hold `surface` now (its slot names it, and the holder itself is live)?
    abstract def holds_surface?(surface : RenderBackend) : Bool
  end

  # A layer as the census judges it: registered and owned, it is live only while its owner is in a held tree.
  module CensusLayer
    # Registered, owned, and its owner in no tree a holder the census knows holds - a layer the registry keeps (and,
    # through its owner, a whole tree) that no App shows. Ownerless layers are their holders' (LayerHolder).
    abstract def stray_layer? : Bool
    abstract def census_name : String
  end

  # What holds an ownerless layer (one no widget owns: the drag ghost, the drop highlight): the DragManager's slots.
  module LayerHolder
    abstract def holds_layer?(layer : Reference) : Bool
  end

  # THE SURFACE CENSUS: every render surface is held by a live holder, or it is released - there is no other kind.
  # The holders and what each pulls:
  #   a Layer           - its backend slot, while it is registered AND in_tree? of a root an App holds now (LiveApps:
  #                       the Apps that wrote a root during this example); an ownerless layer (the drag ghost, the drop highlight)
  #                       while a DragManager's slot holds it (LayerHolder). Liveness is the parent links, as the
  #                       compositor walks them: a bypass that drops an owner from @children but keeps its parent
  #                       counts as live (for the compositor too); one that drops the parent without retiring the
  #                       layers leaves a stray, not a silent leak
  #   an example's scope - a spec's own surfaces (TestRenderBackend.fixture), released when the example ends
  # A surface is told its holder when a holder takes it (note_held); the last one wins, so a fixture handed to a layer
  # is the layer's. A tripwire against a surface coming back that nothing holds (a surface a widget keeps, a cache
  # beside the layers, a layer dropped without its release): a stray. A window (SFML's, the page's canvas, a
  # renderer's window buffer) is no surface (RenderBackend#made_surface) and never told; nor is CrSFMLBackend's
  # copy_within scratch, a bare render texture.
  #
  # Off unless a run arms it (crymble-ui/testing/surface_census_spec_hooks, required by crymble-ui's and core's
  # spec_helpers); unarmed, a construction and a holder's take each cost one nil check. Armed, it records EVERY
  # surface made; the hooks judge each example's at its end and the ones made outside any example at the suite's.
  # The web flavour's copy_within scratch is a canvas inside crymble.js that no RenderBackend stands for.
  module SurfaceCensus
    @@made : Array(RenderBackend)? = nil
    @@holders = Hash(RenderBackend, SurfaceHolder).new.compare_by_identity
    @@since = 0_u64                     # LiveApps' mark at forget_roots: this example's Apps are the ones after it
    @@layer_holders = [] of LayerHolder # the DragManagers made since forget_roots
    @@layers = [] of CensusLayer         # the layers made or re-registered since the last take_layers

    def self.arm : Nil
      @@made = [] of RenderBackend
    end

    def self.armed? : Bool
      !@@made.nil?
    end

    # Every surface a backend makes tells the census (RenderBackend#made_surface)
    def self.note_made(surface : RenderBackend) : Nil
      @@made.try(&.<< surface)
    end

    # `holder` takes `surface` (it may let it go later: the census pulls holds_surface? when it judges)
    def self.note_held(surface : RenderBackend, holder : SurfaceHolder) : Nil
      return unless @@made
      @@holders[surface] = holder
    end

    # The roots the census judges by: those of the live Apps that wrote a root since forget_roots (LiveApps - one
    # registry; an App an earlier example made, still alive until the collector takes it, holds nothing here)
    # (A program with the census and no widgets - core's model specs - has no LiveApps: no roots.)
    def self.held_roots
      {% if @top_level.constant("CrymbleUI").has_constant?("LiveApps") %}
        LiveApps.roots(@@since)
      {% else %}
        [] of Nil
      {% end %}
    end

    # A DragManager was made: its slots are asked for an ownerless layer
    def self.note_layer_holder(holder : LayerHolder) : Nil
      return unless @@made
      @@layer_holders << holder unless @@layer_holders.any?(&.same?(holder))
    end

    def self.layer_held?(layer : Reference) : Bool
      @@layer_holders.any?(&.holds_layer?(layer))
    end

    # THE SILENT CLASS: a layer out of the registry whose owner is in a tree an App holds now. It holds no surface (a
    # retired layer released it), so no stray shows it - its widget just paints nothing. Every held tree's, one line
    # each.
    def self.retired_in_tree : Array(String)
      found = [] of String
      {% if @top_level.constant("CrymbleUI").has_constant?("LiveApps") %}
        held_roots.each do |root|
          trees = [root] of Widget
          root.as?(Window).try { |window| trees.concat(window.overlays) }
          trees.each do |tree|
            tree.each_layer_in_subtree do |layer|
              found << "layer #{layer.id} of #{layer.owner_widget.try(&.path_id)}" unless layer.registered?
            end
          end
        end
      {% end %}
      found
    end

    # A layer was made or joined the registry again (Layer#register)
    def self.note_layer(layer : CensusLayer) : Nil
      @@layers << layer if @@made
    end

    # The layers noted since the last take (the list starts afresh)
    def self.take_layers : Array(CensusLayer)
      taken = @@layers
      @@layers = [] of CensusLayer
      taken
    end

    # Of `layers`, the ones registered in no held tree (CensusLayer#stray_layer?), each named once. Judged where an App
    # was made: with none, no frame scans the registry and no tree is held - a spec laying a Window out on its own
    # owns what it made (an App's next rebuild sweeps it).
    def self.stray_layers(layers : Array(CensusLayer)) : Array(String)
      found = [] of String # typed loops: a program that makes no layer instantiates no CensusLayer
      return found if held_roots.empty?
      seen = Set(UInt64).new
      layers.each do |layer|
        next unless seen.add?(layer.object_id)
        found << layer.census_name if layer.stray_layer?
      end
      found
    end

    # The same for the layers noted since the last take
    def self.stray_layers : Array(String)
      stray_layers(@@layers)
    end

    # Forgets the Apps and DragManagers judged so far (the hooks, once an example is judged: its apps are done)
    def self.forget_roots : Nil
      {% if @top_level.constant("CrymbleUI").has_constant?("LiveApps") %}
        @@since = LiveApps.mark
      {% end %}
      @@layer_holders.clear
    end

    # The surfaces made since the last take (the list starts afresh)
    def self.take : Array(RenderBackend)
      made = @@made || return [] of RenderBackend
      @@made = [] of RenderBackend
      made
    end

    # The surfaces made since the last take that are live and held by no live holder
    def self.strays : Array(RenderBackend)
      strays(@@made || return [] of RenderBackend)
    end

    def self.strays(surfaces : Array(RenderBackend)) : Array(RenderBackend)
      surfaces.reject { |surface| surface.disposed? || @@holders[surface]?.try(&.holds_surface?(surface)) }
    end

    # Forgets the holders of `surfaces` (judged: they need no answer any more)
    def self.forget(surfaces : Array(RenderBackend)) : Nil
      surfaces.each { |surface| @@holders.delete(surface) }
    end
  end
end
