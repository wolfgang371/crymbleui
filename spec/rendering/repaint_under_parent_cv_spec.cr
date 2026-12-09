require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/configurable_matrix_adapter"

# A PARENT THAT REPAINTS TAKES ITS CHILDREN WITH IT. Every widget of a layer paints into the one layer buffer, and a
# widget that paints replaces its whole span there. So when a parent paints in a pass, a child left as it was - not
# repainted with it (or, on the texture path since removed, re-blitted from a texture captured over the OLD parent) -
# is wiped or shows the old parent. Under -Dcache_validation the validator re-renders the layer from scratch every
# frame and fails the frame that diverges.
#
# The ways in, each red on main where stated: a reactive background change (hover) on a ScrollView and on a plain
# WindowPanel; a pure container between the painting parent and the leaf; a painting chain up to the layer root; a
# VirtualMatrix cell; folds that collapse and open around recenters; and a blit-shift recenter that re-renders a parent
# over a kept child (scroll_shift_stale_background_spec, same list).
# Green on main and kept as guards: filled cards through recenters (red under "walk every widget in the recenter
# fix-up, but no repaint law"), and border-only cards, the parent drawn direct to an uncleared buffer.
#
# Not shown red by any example: that a subtree which cannot be painted (the folds, collapsed to zero size) loses its
# slots whole in a recenter. Keeping them, the folds stay clean too; dropping them is the render's own judgement.
# The matrix cells are made tall enough for their Texts: a Text overflowing its cell is a separate defect.
#
# Every layer repaints damage and the validator checks every damage layer it renders, so the examples need no opt-in;
# each one requires the validator to have checked its layer (rup_checked).
{% if flag?(:cache_validation) %}
  # A card that paints its whole span in one of two colours.
  private class RupCard < CrymbleUI::VStack
    reactive_property lit : Bool = false

    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      color = lit ? CrymbleUI::Color.new(120, 200, 250, 255) : CrymbleUI::Color.new(240, 200, 60, 255)
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
    end
  end

  # A card that paints only a 2 px frame: drawn direct, it does not replace the span under its children.
  private class RupFrameCard < CrymbleUI::VStack
    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      c = CrymbleUI::Color.new(240, 200, 60, 255)
      w = bounds.width
      h = bounds.height
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, w, 2.0), c),
       CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, h - 2.0, w, 2.0), c),
       CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, 2.0, h), c),
       CrymbleUI::FillRect.new(CrymbleUI::Rect.new(w - 2.0, 0.0, 2.0, h), c)] of CrymbleUI::DrawPrimitive
    end
  end

  enum RupHost
    ScrollView
    Panel
  end

  enum RupShape
    Cards    # card > Texts, in a pure VStack
    Mid      # card > pure HStack > Texts
    Chain    # a painting box > cards > Texts: painting all the way to the layer root
  end

  private class RupHoverApp < CrymbleUI::App
    getter cards = [] of RupCard

    def initialize(@host : RupHost, @shape : RupShape)
      super()
    end

    def build : CrymbleUI::Widget
      @cards.clear
      outer = if @shape.chain?
                CrymbleUI::VStack.new(spacing: 6.0, padding: 6.0, background_color: CrymbleUI::Color.new(200, 230, 200, 255))
              else
                CrymbleUI::VStack.new(spacing: 6.0)
              end
      (@host.panel? ? 4 : 12).times do |i|
        card = RupCard.new(padding: 8.0)
        holder = @shape.mid? ? CrymbleUI::HStack.new.tap { |row| card.add_child(row) } : card
        3.times { |j| holder.add_child(CrymbleUI::Text.new("c#{i} #{j}")) }
        @cards << card
        outer.add_child(card)
      end
      window("Repaint", 400, 300) do
        if @host.panel?
          window_panel("P", 0.0, 0.0, 380.0, 280.0, id: "panel") { widget(outer) }
        else
          scroll_view(id: "sv") { widget(outer) }
        end
      end
    end
  end

  private class RupScrollApp < CrymbleUI::App
    def initialize(@frames : Bool)
      super()
    end

    def build : CrymbleUI::Widget
      window("Recenter", 400, 300) do
        scroll_view(id: "sv") do
          vstack(spacing: 6.0) do
            40.times do |i|
              card = @frames ? RupFrameCard.new(padding: 8.0) : CrymbleUI::VStack.new(padding: 8.0, background_color: CrymbleUI::Color.new(240, 200, 60, 255))
              3.times { |j| card.add_child(CrymbleUI::Text.new("card #{i} line #{j}")) }
              widget(card)
            end
          end
        end
      end
    end
  end

  # Folds to zero size: its Texts keep their bounds (and slots) from before, and cannot be painted while it is folded.
  private class RupFold < CrymbleUI::VStack
    reactive_property folded : Bool = false

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      folded ? CrymbleUI::Size.new(0.0, 0.0) : super
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      if folded
        @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(0.0, 0.0))
      else
        super
      end
    end
  end

  private class RupFoldApp < CrymbleUI::App
    getter folds = [] of RupFold

    def build : CrymbleUI::Widget
      @folds.clear
      window("Folds", 400, 300) do
        scroll_view(id: "sv") do
          vstack(spacing: 6.0) do
            40.times do |i|
              card = CrymbleUI::VStack.new(padding: 8.0, background_color: CrymbleUI::Color.new(240, 200, 60, 255))
              fold = RupFold.new
              3.times { |j| fold.add_child(CrymbleUI::Text.new("card #{i} line #{j}")) }
              card.add_child(fold)
              @folds << fold
              widget(card)
            end
          end
        end
      end
    end
  end

  # Data cells are RupCards holding two Texts, in rows three times the default height (room for both).
  private class RupCellAdapter < ConfigurableMatrixAdapter
    getter cells = {} of Tuple(Int32, Int32) => RupCard

    def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
      return super if row < 1 || col < 1
      cell = RupCard.new(padding: 2.0)
      cell.add_child(CrymbleUI::Text.new("r#{row}"))
      cell.add_child(CrymbleUI::Text.new("c#{col}"))
      @cells[{row, col}] = cell
    end

    def get_sizes : {Array(Float64), Array(Float64)}
      rows, cols = super
      {rows.map_with_index { |h, i| i == 0 ? h : h * 3.0 }, cols}
    end
  end

  private class RupMatrixApp < CrymbleUI::App
    getter adapter = RupCellAdapter.new(1, 1, 1, 1, 30, 4)

    def build : CrymbleUI::Widget
      window = CrymbleUI::Window.new("Matrix", 600, 400)
      window.add_child(CrymbleUI::VirtualMatrix.new(@adapter, id: "vm"))
      window
    end
  end

  private def rup_layer(app : CrymbleUI::App, host : RupHost) : CrymbleUI::Layer
    if host.panel?
      app.find("panel").not_nil!.as(CrymbleUI::WindowPanel).layer.not_nil!
    else
      app.find("sv").not_nil!.as(CrymbleUI::ScrollView).layer.not_nil!
    end
  end

  # Runs `frames`, then asserts what makes a green result mean something: the layer was validated, no frame
  # exception was swallowed, and the situation the example exists for happened.
  private def rup_checked(layer : CrymbleUI::Layer, &)
    validated = CrymbleUI::CacheValidation.validated[layer.id]
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    exposures = CrymbleUI::LayerRenderer::Counters.cv_repaint_exposures
    yield
    CrymbleUI::CacheValidation.validated[layer.id].should be > validated
    CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed.should eq swallowed
    CrymbleUI::LayerRenderer::Counters.cv_repaint_exposures.should be > exposures # a child under a parent that painted over it
  end

  # Renders one frame; 1 if the layer's buffer_origin moved in it (a recenter, whichever path the layer takes:
  # main's blit-shift, or a move of the buffer plus the strips it uncovered), else 0.
  private def rup_frame_moved(renderer : CrymbleUI::Testing::TestRenderer, app : CrymbleUI::App,
                              layer : CrymbleUI::Layer) : Int32
    before = layer.buffer_origin
    renderer.render_frame(app)
    layer.buffer_origin == before ? 0 : 1
  end

  describe "a parent that repaints" do
    {RupHost::ScrollView, RupHost::Panel}.each do |host|
      {RupShape::Cards, RupShape::Mid, RupShape::Chain}.each do |shape|
        it "keeps its children's pixels when its background changes (#{shape}, #{host})" do
          renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
          app = RupHoverApp.new(host, shape)
          app.build_tree
          renderer.settle_rendering(app)
          layer = rup_layer(app, host)
          rup_checked(layer) do
            renderer.render_frame(app)
            4.times do |k|
              app.cards.each_with_index { |card, i| card.lit = (i + k).even? }
              renderer.render_frame(app)
              renderer.render_frame(app)
            end
          end
        end
      end
    end

    it "keeps its children's pixels when a matrix cell's background changes" do
      renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
      app = RupMatrixApp.new
      app.build_tree
      renderer.settle_rendering(app)
      app.adapter.cells.should_not be_empty # instrument: the cells are RupCards
      rup_checked(app.find("vm").not_nil!.as(CrymbleUI::VirtualMatrix).content_layer.not_nil!) do
        4.times do |k|
          app.adapter.cells.each { |(row, col), cell| cell.lit = (row + col + k).even? }
          renderer.render_frame(app)
          renderer.render_frame(app)
        end
      end
    end

    it "keeps its children's pixels when folds collapse and open around recenters" do
      renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
      app = RupFoldApp.new
      app.build_tree
      renderer.settle_rendering(app)
      sv = app.find("sv").not_nil!
      at = CrymbleUI::Vec2.new(sv.absolute_bounds.x + 20.0, sv.absolute_bounds.y + 20.0)
      layer = rup_layer(app, RupHost::ScrollView)
      moved = 0
      rup_checked(layer) do
        3.times do |round|
          app.folds.each_with_index { |fold, i| fold.folded = (i + round).odd? }
          renderer.render_frame(app)
          20.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -2.0), at); moved += rup_frame_moved(renderer, app, layer) }
          app.folds.each(&.folded = false)
          renderer.render_frame(app)
          20.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, 2.0), at); moved += rup_frame_moved(renderer, app, layer) }
        end
      end
      moved.should be > 0 # instrument: it recentred (the content layer's buffer_origin moved)
    end

    {false, true}.each do |frames|
      it "keeps its children's pixels through recenters (#{frames ? "frame-only cards, drawn direct" : "filled cards"})" do
        renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
        app = RupScrollApp.new(frames)
        app.build_tree
        renderer.settle_rendering(app)
        sv = app.find("sv").not_nil!
        at = CrymbleUI::Vec2.new(sv.absolute_bounds.x + 20.0, sv.absolute_bounds.y + 20.0)
        layer = rup_layer(app, RupHost::ScrollView)
        moved = 0
        rup_checked(layer) do
          3.times do
            25.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -2.0), at); moved += rup_frame_moved(renderer, app, layer) }
            25.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, 2.0), at); moved += rup_frame_moved(renderer, app, layer) }
          end
        end
        moved.should be > 0 # instrument: it recentred (the content layer's buffer_origin moved)
      end
    end
  end
{% end %}
