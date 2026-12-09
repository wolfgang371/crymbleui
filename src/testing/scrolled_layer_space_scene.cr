require "./parity_scene"

module CrymbleUI
  module Testing
    # THE SCROLLED LAYER SPACE SCENE of the real-GPU parity sweep (CONFIG D) and of its headless twin
    # (spec/rendering/scrolled_layer_space_spec.cr): a scroll view in a scroll view, scrolled half out of the outer
    # view, then scrolled on both axes and repainted (its panel raised); a grid with a sticky header in a scroll view,
    # scrolled (its panel raised). Three steps (ParityScene).
    module ScrolledLayerSpaceScene
      alias Swatch = ParityScene::Swatch
      alias Probe = ParityScene::Probe

      FILL = Color.new(90, 90, 90, 255)

      # An L-marker: a 4px top band and a 4px left stripe over a body colour, so a shift by a scroll (>= 8 here) on
      # either axis shows.
      class Marker < Swatch
        BAND   = Color.new(220, 40, 40, 255)
        STRIPE = Color.new(40, 40, 220, 255)
        BODY   = Color.new(40, 200, 40, 255)

        def initialize(width : Float64, height : Float64)
          super(height, BODY, width)
        end

        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
          primitives do
            fill_rect(Rect.new(0.0, 0.0, bounds.width, bounds.height), BODY)
            fill_rect(Rect.new(0.0, 0.0, 4.0, bounds.height), STRIPE)
            fill_rect(Rect.new(0.0, 0.0, bounds.width, 4.0), BAND)
          end
        end
      end

      # Row 0 a sticky header, every cell filled.
      class HeaderGridAdapter
        include Widgets::VirtualMatrix::MatrixAdapter

        HEAD = Color.new(0, 0, 90, 255)
        CELL = Color.new(230, 230, 230, 255)

        def get_scrollorder : {Array(Int32), Array(Int32)}
          {(1...20).to_a + [0], (0...6).to_a}
        end

        def cell_paint(row : Int32, col : Int32) : Widget
          Swatch.new(20.0, row == 0 ? HEAD : CELL)
        end
      end

      def self.scene : ParityScene::Scene
        ParityScene::Scene.new("scrolled_layer_space", ->widgets(Float64), ->steps, capture: true)
      end

      NESTED_SCROLL = Vec2.new(6.0, 8.0) # step 2's: the outer view on both axes
      GRID_SCROLL   = Vec2.new(0.0, 60.0) # step 3's: the view around the grid

      def self.widgets(window_height : Float64) : Array(Widget)
        nested = WindowPanel.new("nested", 20.0, 40.0, 420.0, 420.0, id: "p")
        outer = ScrollView.new(ScrollDirection::Both, max_height: 300.0, id: "outer")
        inner = ScrollView.new(max_height: 60.0, id: "inner").tap(&.set_content(Marker.new(300.0, 200.0)))
        # the column FILL behind its narrower row too: beside the inner view, nothing of the panel shows
        outer.set_content(VStack.new(spacing: 0.0, background_color: FILL).tap do |v|
          v.add_child(Swatch.new(100.0, FILL, 900.0))
          v.add_child(HStack.new(spacing: 0.0).tap { |h| h.add_child(Swatch.new(60.0, FILL, 30.0)); h.add_child(inner) })
          v.add_child(Swatch.new(600.0, FILL, 900.0))
        end)
        nested.add_child(outer)
        gridded = WindowPanel.new("grid", 460.0, 40.0, 420.0, 420.0, id: "gp")
        outer2 = ScrollView.new(max_height: 300.0, id: "outer2")
        # its cursor overlay paints nothing (delta 0): the probes read cells where its bands would lie
        vm = VirtualMatrix.new(adapter: HeaderGridAdapter.new, id: "grid", cursor_highlight_delta: 0)
        vm.shrink_to_content = true
        outer2.set_content(VStack.new(spacing: 0.0).tap do |v|
          v.add_child(Swatch.new(100.0, FILL, 380.0, id: "above_grid"))
          v.add_child(vm)
          v.add_child(Swatch.new(600.0, FILL, 380.0))
        end)
        gridded.add_child(outer2)
        [nested, gridded] of Widget
      end

      # Step 1: the outer view scrolled so the inner's top lies 20 above it - nothing of the inner shows above the
      # view. Step 2: the outer scrolled (6, 8), its panel raised over the other (a repaint of every layer it holds) -
      # the marker where its layout minus that scroll puts it. Step 3: the grid's view scrolled 60, its panel raised -
      # the grid's header 60 above where it is laid out. Every point from the laid-out tree and the act's scroll.
      def self.steps : Array(ParityScene::Step)
        band, stripe, body = Marker::BAND, Marker::STRIPE, Marker::BODY
        header_in_grid = 0.0 # the header row's middle below the grid's top, read before step 3 scrolls
        [ParityScene::Step.new(
          [->(app : App) : Nil { scroll(app, "outer", Vec2.new(0.0, half_out(app))) }],
          ->(app : App) {
            [{"outer is scrolled the inner's top 20 above its view", view(app, "outer").scroll_offset == Vec2.new(0.0, half_out(app))}]
          },
          ->(app : App) {
            top = viewport(app, "outer").y
            x = find(app, "inner").absolute_bounds.x + 20.0
            [Probe.new("control - the inner's content inside the outer view", Vec2.new(x, top + 5.0), body),
             Probe.new("nothing of the inner above the view", Vec2.new(x, top - 5.0), body, equal: false),
             Probe.new("nothing of its band above the view", Vec2.new(x, top - 18.0), band, equal: false)]
          }),
         ParityScene::Step.new(
           [->(app : App) : Nil { scroll(app, "outer", NESTED_SCROLL) },
            ->(app : App) : Nil { panel(app, "p").bring_to_front }],
           ->(app : App) {
             [{"outer is scrolled (6, 8)", view(app, "outer").scroll_offset == NESTED_SCROLL},
              {"the nested panel is raised over the grid's", panel(app, "p").z_index > panel(app, "gp").z_index}]
           },
           ->(app : App) {
             abs = find(app, "inner").absolute_bounds
             x, y = abs.x - NESTED_SCROLL.x, abs.y - NESTED_SCROLL.y
             [Probe.new("outer scrolled (6, 8), repainted: the marker's top band", Vec2.new(x + 12.0, y + 2.0), band),
              Probe.new("outer scrolled (6, 8), repainted: the marker's left stripe", Vec2.new(x + 2.0, y + 12.0), stripe),
              Probe.new("outer scrolled (6, 8), repainted: the marker's body", Vec2.new(x + 8.0, y + 8.0), body),
              Probe.new("the inner's row filled right of its scrollbar", Vec2.new(x + abs.width + 5.0, y + 30.0), FILL)]
           }),
         ParityScene::Step.new(
           [->(app : App) : Nil {
             header_in_grid = header_in(app)
             scroll(app, "outer2", GRID_SCROLL)
           },
            ->(app : App) : Nil { panel(app, "gp").bring_to_front }],
           ->(app : App) {
             header_y, x = grid_header(app, header_in_grid)
             shown = viewport(app, "outer2")
             [{"outer2 is scrolled 60", view(app, "outer2").scroll_offset == GRID_SCROLL},
              {"the grid's panel is raised over the nested one", panel(app, "gp").z_index > panel(app, "p").z_index},
              {"the header, drawn 60 up and laid out, lies inside outer2's view",
               shown.contains_point(Vec2.new(x, header_y)) && shown.contains_point(Vec2.new(x, header_y + GRID_SCROLL.y))}]
           },
           ->(app : App) {
             header_y, x = grid_header(app, header_in_grid)
             head = HeaderGridAdapter::HEAD
             above = find(app, "above_grid").absolute_bounds
             [Probe.new("a grid scrolled 60 in a scroll view: its header 60 above where it is laid out", Vec2.new(x, header_y), head),
              Probe.new("nothing of the header where it is laid out", Vec2.new(x, header_y + GRID_SCROLL.y), head, equal: false),
              Probe.new("control - the swatch above the grid, the rest of it the scroll left", Vec2.new(x, above.bottom - GRID_SCROLL.y - 10.0), FILL),
              Probe.new("nothing of that swatch where it ends unscrolled", Vec2.new(x, above.bottom - 10.0), FILL, equal: false)]
           })]
      end

      # Step 1's scroll: the inner's top 20 above the outer view's top
      private def self.half_out(app : App) : Float64
        find(app, "inner").absolute_bounds.y - viewport(app, "outer").y + 20.0
      end

      # The middle of the grid's sticky header row below the grid's top, and its second column's middle x
      private def self.header_in(app : App) : Float64
        grid = find(app, "grid").as(VirtualMatrix)
        cell = grid.active_cells[{0, 1}].viewport_bounds
        cell.y - grid.viewport_bounds.y + cell.height / 2.0
      end

      # Where the step-3 scroll draws that header - the grid laid out, the scroll off, the header's place in the grid
      # read before the scroll - and the x of its second column's middle
      private def self.grid_header(app : App, header_in_grid : Float64) : {Float64, Float64}
        grid = find(app, "grid").as(VirtualMatrix)
        {grid.absolute_bounds.y - GRID_SCROLL.y + header_in_grid, grid.active_cells[{0, 1}].viewport_bounds.center.x}
      end

      private def self.view(app : App, id : String) : ScrollView
        find(app, id).as(ScrollView)
      end

      private def self.find(app : App, id : String) : Widget
        app.find(id) || raise "no widget #{id}"
      end

      private def self.viewport(app : App, id : String) : Rect
        find(app, id).viewport_bounds
      end

      private def self.panel(app : App, id : String) : WindowPanel
        find(app, id).as(WindowPanel)
      end

      private def self.scroll(app : App, id : String, to : Vec2) : Nil
        view(app, id).scroll_offset = to
      end
    end
  end
end
