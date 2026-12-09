require "./layer"
require "./types"

module CrymbleUI
  # Mixin for widgets that own their own rendering layer
  #
  # Layer-owning widgets participate in the three-phase rendering pipeline:
  # - Layout: Layer bounds must stay in sync with widget bounds
  # - Render: Widget primitives render to the layer's backend
  # - Composite: Layer textures are blitted to the window in z-order
  #
  # ## Usage
  #
  # Simple case (Popup, WindowPanel, LayerBox):
  # ```crystal
  # class MyPopup < Widget
  #   include LayerOwner
  #
  #   def perform_layout(constraints, position)
  #     @internal_layer ||= Layer.new("popup_#{id}", Rect.zero, z_index: 1000, owner_widget: self) # lazily
  #     ...
  #   end
  # end
  # ```
  #
  # Override case (Window with different field name):
  # ```crystal
  # class Window < Widget
  #   include LayerOwner
  #
  #   getter root_layer : Layer?
  #
  #   def layer : Layer?
  #     @root_layer  # Override to return different field
  #   end
  # end
  # ```
  #
  # ## Key Invariants
  #
  # 1. Layer bounds MUST stay in sync with widget.absolute_bounds
  # 2. Layer-owning widgets MUST NOT skip layout (bounds sync would break)
  # 3. Layer widgets must populate layer.widgets in perform_layout
  #
  module LayerOwner
    # Internal layer storage (can be nil for conditional layer ownership). Created lazily, at first layout
    # (`@internal_layer ||= Layer.new(...)` in perform_layout), never in initialize(): the successor of a rebuild
    # takes its predecessor's layer.
    #
    # Carried across a rebuild by the own-layer rule (Widget#auto_copy_reconcile_properties: a Layer ivar the old
    # widget owns goes to its successor, by type), with its backend and record: a rebuild with nothing changed
    # repaints nothing. Created lazily (assert_no_constructor_layer), never in the constructor.
    @internal_layer : Layer?

    # Expose internal layer for renderer
    # Override this if using a different field name (e.g., Window uses @root_layer)
    def layer : Layer?
      @internal_layer
    end

    # Pull-based bounds: compute the correct bounds for a given layer - over Widget's default (the rect set on
    # the layer, for an owner that is no LayerOwner). Override in each LayerOwner to return the appropriate bounds.
    #
    # In CONTENT space - where the widget is laid out (absolute_bounds). The layer derives where it is
    # composited (Layer#bounds: minus the enclosing scroll) and paints its widgets relative to this, so an
    # ancestor's scroll moves the layer without repainting it. Never viewport_bounds here: it would be shifted
    # twice (content drawn a scroll away after the next repaint).
    def compute_bounds_for_layer(layer : Layer) : Rect
      absolute_bounds
    end

    # Layer-owning widgets must not skip layout.
    # Pull-based bounds handles position/size, but perform_layout also:
    # - Populates layer.widgets (renderer needs correct widget references)
    # - Syncs layer z_index (after reconciliation)
    # - Updates layer-specific state (scroll offsets, cache_extent, etc.)
    # Skipping layout could leave these stale, causing rendering artifacts.
    protected def can_skip_layout?(constraints : BoxConstraints) : Bool
      return false if layer
      super
    end

    # Convenience method to get layer (raises if nil)
    # Use when you know the layer exists
    def layer! : Layer
      layer || raise "Layer not initialized for #{self.class.name}"
    end
  end
end
