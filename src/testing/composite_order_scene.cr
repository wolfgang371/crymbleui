require "./parity_scene"

module CrymbleUI
  module Testing
    # THE COMPOSITE ORDER SCENE of the real-GPU parity sweep (spec/autotest/sfml_parity_autotest.cr, CONFIG D) - and
    # of its headless twin (spec/rendering/composite_order_spec.cr), which builds it at the sweep's own geometry: one
    # definition, so the sweep reads what the twin reads. A grid whose cells hold a scroll view, scrolled under its
    # sticky header (the header over the nested content and scrollbar; below the band both visible); a scroll view in
    # a sticky header cell (visible over the band); the window's statusbar over a panel reaching it.
    #
    # One step (ParityScene): the points are derived from the laid-out tree, and so are their premises: a probe whose
    # premise fails names the premise, not a colour.
    module CompositeOrderScene
      HEAD  = Color.new(0, 0, 90, 255)
      INNER = Color.new(0, 200, 0, 255)
      NAVY  = Color.new(0, 0, 120, 255)

      alias Swatch = ParityScene::Swatch
      alias Probe = ParityScene::Probe

      def self.scene : ParityScene::Scene
        ParityScene::Scene.new("composite_order", ->widgets(Float64),
          -> { [ParityScene::Step.new([->act(App)], ->premises(App), ->probes(App))] }, capture: false)
      end

      # A small scroll view over tall content: a layer owner with a content layer and a scrollbar.
      def self.scroller(id : String) : ScrollView
        ScrollView.new(max_height: 10.0, id: id).tap(&.set_content(Swatch.new(40.0, INNER)))
      end

      # Row 0 a sticky header (the scroll order's descending tail) whose column-1 cell holds a scroll view; every
      # other cell a box holding one.
      class NestedGridAdapter
        include Widgets::VirtualMatrix::MatrixAdapter

        def get_scrollorder : {Array(Int32), Array(Int32)}
          {(1...20).to_a + [0], [0, 1]}
        end

        def cell_paint(row : Int32, col : Int32) : Widget
          return Swatch.new(10.0, HEAD) if row == 0 && col != 1
          VStack.new(spacing: 0.0).tap(&.add_child(CompositeOrderScene.scroller(row == 0 ? "hdr_sv" : "sv_#{row}_#{col}")))
        end
      end

      # The scene's top-level widgets in a window `window_height` tall.
      def self.widgets(window_height : Float64) : Array(Widget)
        grid_panel = WindowPanel.new("grid", 20.0, 40.0, 400.0, 300.0, z_index: 1, id: "gp")
        # its cursor overlay paints nothing (delta 0): the probes read row 0 and column 0, where its bands would lie
        grid_panel.add_child(VirtualMatrix.new(adapter: NestedGridAdapter.new, id: "grid", cursor_highlight_delta: 0))
        # reaching past the window's bottom edge, under the statusbar
        tall = WindowPanel.new("tall", 480.0, 40.0, 300.0, window_height, z_index: 2, id: "tall")
        tall.add_child(Swatch.new(window_height - 20.0, NAVY))
        [grid_panel, tall, StatusBar.new("Ready", id: "status")] of Widget
      end

      # The act: the grid scrolled 8 - row 1 slides partly under the sticky header row.
      def self.act(app : App) : Nil
        grid(app).scroll_offset = Vec2.new(0.0, 8.0)
      end

      # What the probes rest on, once the act settled: {premise, held}.
      def self.premises(app : App) : Array({String, Bool})
        vm = grid(app)
        header = vm.active_cells[{0, 0}].viewport_bounds
        c = viewport(app, "sv_1_0")
        band = vm.content_scroll_view.not_nil!.sticky_row_layer.not_nil!.bounds
        under = Vec2.new(c.x + 10.0, (c.y + header.bottom) / 2.0)
        [{"instrument - row 1's scroll view reaches under the header cell", c.y < header.bottom},
         {"instrument - the probe under the header lies in the sticky row band", band.contains_point(under)}]
      end

      # The probes, once the act settled.
      def self.probes(app : App) : Array(Probe)
        vm = grid(app)
        header = vm.active_cells[{0, 0}].viewport_bounds
        c = viewport(app, "sv_1_0")
        s = viewport(app, "sv_3_0")
        under = (c.y + header.bottom) / 2.0 # inside both the header cell and the covered scroll view
        h = viewport(app, "hdr_sv")
        st = viewport(app, "status")
        tall = viewport(app, "tall")
        [Probe.new("control - uncovered nested content", Vec2.new(c.x + 10.0, s.y + 5.0), INNER),
         Probe.new("control - an uncovered nested scrollbar: not content", Vec2.new(c.right - 3.0, s.y + 5.0), INNER, equal: false),
         Probe.new("control - an uncovered nested scrollbar: not header", Vec2.new(c.right - 3.0, s.y + 5.0), HEAD, equal: false),
         Probe.new("the sticky header over the nested content", Vec2.new(c.x + 10.0, under), HEAD),
         Probe.new("the sticky header over the nested scrollbar", Vec2.new(c.right - 3.0, under), HEAD),
         Probe.new("a header cell's scroll view over the band", Vec2.new(h.x + 10.0, h.y + 5.0), INNER),
         Probe.new("the statusbar over a panel reaching it", Vec2.new(tall.x + 50.0, st.y + st.height / 2.0), NAVY, equal: false),
         Probe.new("control - the panel above the bar", Vec2.new(tall.x + 50.0, st.y - 30.0), NAVY)]
      end

      private def self.grid(app : App) : VirtualMatrix
        app.find("grid").as(VirtualMatrix)
      end

      private def self.viewport(app : App, id : String) : Rect
        (app.find(id) || raise "no widget #{id}").viewport_bounds
      end
    end
  end
end
