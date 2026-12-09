require "../spec_helper"
require "../../src/layout/decorated_container"
require "../../src/widgets/layer_box"
require "../../src/widgets/virtual_matrix"

# A widget or layer whose geometry cannot be painted - non-finite, beyond MAX_PAINT_COORD = 2^29 in an ABSOLUTE
# coordinate or extent, or a layer over the texture span - is SKIPPED at the gate that meets it (G1-G7), REPORTED
# once per run, and its old ink is cleared; the frame completes and everything else paints. An exactly-zero size
# stays a silent skip (empty, not bad).
#
# The gate examples are GUI-visible and carry a control - the same fixture with valid geometry, which must paint
# (> 20 px), or, for the late-ancestor and ghost-parent cases, the fixture's own state before it went bad. A bad case
# must paint >= 0.95 x its control's sibling px, inside the bad widget's layer where it has one, and the chrome
# sibling. The report, boundary and perf examples assert their counters instead. Each expected BAD skip is declared
# with expect_unpaintable(n): n DISTINCT subjects (path_ids; a layer by its owner's) first reported inside the
# block, and the frames rendering a bad fixture are inside it - except in the run-end example, which renders one
# outside on purpose.
module Unp
  INK   = CrymbleUI::Color.new(200, 0, 0, 255)
  BLUE  = CrymbleUI::Color.new(0, 0, 200, 255)
  GREEN = CrymbleUI::Color.new(0, 200, 0, 255)
  LIMIT = 536_870_912.0 # 2^29, MAX_PAINT_COORD
  NAN   = Float64::NAN
  INF   = Float64::INFINITY
  OOR   = 5.0e8 # one level of the five-level chains: each relative rect is in range, the absolute ones are not

  # A widget at an explicit rect relative to its parent (nil x/y: where it is laid out), measuring as (mw, mh) so a
  # stack around it stays finite whatever its bounds. Its children are laid out at (0, 0), tight (cw x ch) - a
  # nested Place takes its own rect. It paints INK over (0, 0, ink_w, ink_h), or nothing when ink is false.
  class Place < CrymbleUI::Widget
    reactive_property pw : Float64 = 50.0

    # Read by perform_layout only (its bounds are not its measure): its setter marks the layout itself
    def pw=(value : Float64) : Nil
      mark_needs_layout if @pw.set(value)
    end

    def initialize(@px : Float64? = nil, @py : Float64? = nil, pw : Float64 = 50.0, @ph : Float64 = 30.0,
                   @mw : Float64 = 50.0, @mh : Float64 = 30.0, @cw : Float64 = 100.0, @ch : Float64 = 30.0,
                   @ink : Bool = true, @ink_w : Float64 = 10.0, @ink_h : Float64 = 10.0, id : String? = nil)
      @pw = CrymbleUI::Source(Float64).new(pw)
      super(id: id)
    end

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(@mw, @mh)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(@px || position.x, @py || position.y, pw, @ph)
      children.each do |child|
        child.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@cw, @ch)), CrymbleUI::Vec2.new(0.0, 0.0))
      end
    end

    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      return [] of CrymbleUI::DrawPrimitive unless @ink
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, @ink_w, @ink_h), INK).as(CrymbleUI::DrawPrimitive)]
    end
  end

  # The same with a FOREGROUND (the damage pass paints it after the widget's descendants, G4).
  class PlaceDeco < CrymbleUI::DecoratedContainer
    def initialize(@px : Float64? = nil, @py : Float64? = nil, @pw : Float64 = 100.0, @ph : Float64 = 50.0,
                   @mw : Float64 = 100.0, @mh : Float64 = 50.0, id : String? = nil)
      super(id: id)
    end

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(@mw, @mh)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(@px || position.x, @py || position.y, @pw, @ph)
      children.each do |child|
        child.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(@pw, @ph)), CrymbleUI::Vec2.new(0.0, 0.0))
      end
    end

    def draw_background(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, 10.0, 10.0), INK).as(CrymbleUI::DrawPrimitive)]
    end

    def draw_foreground(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, 5.0, 5.0), GREEN).as(CrymbleUI::DrawPrimitive)]
    end
  end

  # A ScrollView's whole content as ONE widget: 300 x 6000 in horizontal bands of 40 px, INK and BLUE, so where
  # its pixels land in the viewport says where it was painted.
  class Stripes < CrymbleUI::Widget
    BAND = 40.0

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(300.0, 6000.0)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(position.x, position.y, 300.0, 6000.0)
    end

    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      (0...(6000.0 / BAND).to_i).map do |i|
        CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, i * BAND, 300.0, BAND), i.even? ? INK : BLUE).as(CrymbleUI::DrawPrimitive)
      end
    end
  end

  def self.button_fill : CrymbleUI::Color
    CrymbleUI::Theme.current.button_background
  end

  # How many pixels of `color` the window shows inside `rect` (window space), clamped to the window.
  def self.px_in(renderer : CrymbleUI::Testing::TestRenderer, rect : CrymbleUI::Rect, color : CrymbleUI::Color) : Int32
    return 0 unless rect.x.finite? && rect.y.finite? && rect.width.finite? && rect.height.finite?
    w = renderer.backend.width.to_f
    h = renderer.backend.height.to_f
    x0 = rect.x.clamp(0.0, w).to_i
    x1 = (rect.x + rect.width).clamp(0.0, w).to_i
    y0 = rect.y.clamp(0.0, h).to_i
    y1 = (rect.y + rect.height).clamp(0.0, h).to_i
    n = 0
    (y0...y1).each { |y| (x0...x1).each { |x| n += 1 if renderer.backend.get_pixel(x, y) == color } }
    n
  end

  # How many pixels of `color` (a Button's fill by default) the window shows where `widget` is drawn.
  def self.px(renderer : CrymbleUI::Testing::TestRenderer, widget : CrymbleUI::Widget, color : CrymbleUI::Color = button_fill) : Int32
    px_in(renderer, widget.viewport_bounds, color)
  end

  def self.app_with(width = 400, height = 300, &) : TestApp
    app = TestApp.new
    window = CrymbleUI::Window.new("Unp", width, height)
    stack = CrymbleUI::VStack.new
    yield stack
    window.add_child(stack)
    app.root_widget = window
    app
  end

  # Where app_with's stack lies in the window (the window's padding): what an absolute coordinate is offset by.
  # Returns the whole Rect, not `.position`: at -O1 (Crystal 1.22 / LLVM 22) `absolute_bounds.position` in tail
  # position compiled to a jump into the Rect-returning call that left its x87-returned half on the FPU stack, two
  # slots per call - three calls later unrelated float maths read NaN, in another spec file.
  def self.stack_origin : CrymbleUI::Rect
    app = app_with { |s| s.add_child(CrymbleUI::Button.new("probe", id: "probe") { }) }
    CrymbleUI::Testing::TestRenderer.new(400, 300).render_frame(app)
    find(app, "probe").parent.not_nil!.absolute_bounds
  end

  def self.find(app : CrymbleUI::App, id : String) : CrymbleUI::Widget
    app.find(id) || raise "fixture has no widget #{id}"
  end

  # The control paints (> 20 px) and the bad case paints >= 0.95 of it.
  def self.paints_like(bad : Int32, control : Int32, what : String) : Nil
    control.should be > 20
    (bad >= 0.95 * control).should be_true, "#{what}: the bad case painted #{bad} px, the control #{control}"
  end

  # Make every pixel the window shows after this point come from a later composite (a frame that aborts before its
  # composite would otherwise leave the previous frame's pixels in place).
  def self.sentinel(renderer : CrymbleUI::Testing::TestRenderer) : Nil
    renderer.backend.clear(CrymbleUI::Color.new(1, 2, 3, 255))
  end

  def self.count_widgets(widget : CrymbleUI::Widget) : Int32
    1 + widget.children.sum { |child| count_widgets(child) }
  end

  # A chain of `levels` widgets, each at relative x = `step` inside the one before (the first where it is laid out
  # vertically), ids "<id>0" .. "<id><levels - 1>".
  def self.chain(levels : Int32, step : Float64, deco : Bool, id : String) : CrymbleUI::Widget
    make = ->(i : Int32) do
      if deco
        PlaceDeco.new(step, i == 0 ? nil : 0.0, id: "#{id}#{i}").as(CrymbleUI::Widget)
      else
        Place.new(step, i == 0 ? nil : 0.0, 100.0, 50.0, mw: 100.0, mh: 50.0, id: "#{id}#{i}").as(CrymbleUI::Widget)
      end
    end
    top = make.call(0)
    current = top
    (1...levels).each do |i|
      nxt = make.call(i)
      current.add_child(nxt)
      current = nxt
    end
    top
  end

  # Every display-error report the app receives (embrace: the status bar).
  def self.reports(app : CrymbleUI::App) : Array(String)
    seen = [] of String
    app.on_event_exception = ->(message : String) { seen << message; nil }
    seen
  end
end


# The colour G2's dirtied in-layer sibling takes (a change it draws, so its frame repaints part of the layer)
private UNP_DIRTY = CrymbleUI::Color.new(200, 30, 30, 255)

# G2's grid: cell (0, 0) holds a Place (Inf wide when `bad`) holding the Button "kid"; cell (0, 1) is the Button "b_in"
class UnpGrid
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def initialize(@bad : Bool)
    self.custom_row_heights = Array.new(row_count, 3.0)
  end

  def row_count : Int32
    3
  end

  def col_count : Int32
    3
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    if {row, col} == {0, 0}
      Unp::Place.new(pw: @bad ? Unp::INF : 80.0, ph: 30.0, mw: 80.0, mh: 30.0, ink: false, id: "parent").tap do |p|
        p.add_child(CrymbleUI::Button.new("Kid", id: "kid") { })
      end
    elsif {row, col} == {0, 1}
      CrymbleUI::Button.new("In", id: "b_in") { }
    else
      CrymbleUI::Button.new("x#{row}#{col}") { }
    end
  end
end

describe "Unpaintable geometry" do
  # ------------------------------------------------------------------------------------------------------------
  describe "G1 - the chrome collect walk skips a BAD subtree" do
    it "a valid child under an Inf-width parent does not paint; its sibling does" do
      build = ->(bad : Bool) do
        Unp.app_with do |s|
          parent = Unp::Place.new(pw: bad ? Unp::INF : 120.0, ph: 80.0, mw: 120.0, mh: 80.0, ink: false, id: "parent")
          parent.add_child(CrymbleUI::Button.new("Kid", id: "kid") { })
          s.add_child(parent)
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
      control = build.call(false)
      cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
      cr.settle_rendering(control)
      control_b = Unp.px(cr, Unp.find(control, "b"))
      Unp.px(cr, Unp.find(control, "kid")).should be > 20

      app = build.call(true)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      # n = 1: the parent; its subtree is skipped with it, so the child is never visited
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /parent/) do
        r.settle_rendering(app)
        Unp.px(r, Unp.find(app, "kid")).should eq 0
        Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  # On a VirtualMatrix's content layer: a PARTIAL repaint of it (one cell dirtied) skips the bad subtree too. Restated
  # off the visible walk's own counter (the walk is a texture-path detail): the instrument is that the frame
  # repainted the dirtied cell and not an untouched one - a partial pass, whichever path paints it.
  describe "G2 - the viewport_cache visible walk skips a BAD subtree" do
    it "a valid child under an Inf-width parent in a grid cell does not paint after a visible-walk frame" do
      build = ->(bad : Bool) do
        Unp.app_with(600, 300) do |s|
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { }) # above the grid, which takes the height left
          s.add_child(CrymbleUI::VirtualMatrix.new(adapter: UnpGrid.new(bad), id: "grid", cursor_highlight_delta: 0))
        end
      end
      # dirty the in-layer sibling, so the next frame repaints part of the content layer (not a full render)
      dirty_frame = ->(app : TestApp, r : CrymbleUI::Testing::TestRenderer) do
        b_in = Unp.find(app, "b_in")
        untouched = Unp.find(app, "grid").as(CrymbleUI::VirtualMatrix).active_cells[{2, 2}]
        b_in.as(CrymbleUI::Button).background_color = UNP_DIRTY # draws differently: a partial repaint
        CrymbleUI::LayerRenderer.reset_frame_counters
        r.render_frame(app)
        painted = CrymbleUI::LayerRenderer.rendered_widgets.map { |entry| entry.split('#', 2)[1] }
        # precondition: that frame repainted the dirtied cell, and only part of the layer
        painted.should contain(b_in.path_id)
        painted.should_not contain(untouched.path_id)
        r.settle_rendering(app)
      end

      control = build.call(false)
      cr = CrymbleUI::Testing::TestRenderer.new(600, 300)
      cr.settle_rendering(control)
      dirty_frame.call(control, cr)
      control_in = Unp.px(cr, Unp.find(control, "b_in"), UNP_DIRTY)
      control_b = Unp.px(cr, Unp.find(control, "b"))
      Unp.px(cr, Unp.find(control, "kid")).should be > 20

      app = build.call(true)
      r = CrymbleUI::Testing::TestRenderer.new(600, 300)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /parent/) do
        r.settle_rendering(app)
        dirty_frame.call(app, r)
        Unp.px(r, Unp.find(app, "kid")).should eq 0
        Unp.paints_like(Unp.px(r, Unp.find(app, "b_in"), UNP_DIRTY), control_in, "in-layer sibling")
        Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "G3/G4 - five levels of 5e8 on the chrome layer (each relative rect in range, the absolute beyond)" do
    {false, true}.each do |deco|
      it "#{deco ? "a DecoratedContainer foreground chain (G4)" : "a plain chain (G3)"} is skipped from level 2 on; its sibling paints" do
        build = ->(step : Float64) do
          Unp.app_with do |s|
            s.add_child(Unp.chain(5, step, deco, "lvl"))
            s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
          end
        end
        control = build.call(10.0)
        cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
        cr.settle_rendering(control)
        control_b = Unp.px(cr, Unp.find(control, "b"))
        Unp.px(cr, Unp.find(control, "lvl4"), Unp::INK).should be > 20

        app = build.call(Unp::OOR)
        r = CrymbleUI::Testing::TestRenderer.new(400, 300)
        # n = 4 (recorded in the plan before this commit): levels 2-5 have an absolute x > 2^29
        CrymbleUI::Testing::TestRenderer.expect_unpaintable(4, /lvl[1-4]/) do
          r.settle_rendering(app)
          Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")
        end
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "G5 - a BAD layer is not shown, prepared or composited" do
    it "a NaN-x box holding a ScrollView (shown_rect) leaves its sibling painted" do
      build = ->(bad : Bool) do
        Unp.app_with do |s|
          box = Unp::Place.new(bad ? Unp::NAN : nil, nil, 120.0, 80.0, mw: 120.0, mh: 80.0, cw: 120.0, ch: 80.0,
            ink: false, id: "box")
          sv = CrymbleUI::ScrollView.new(id: "sv")
          inner = CrymbleUI::VStack.new
          inner.add_child(CrymbleUI::Button.new("In", id: "b_in") { })
          4.times { |i| inner.add_child(CrymbleUI::Button.new("x#{i}") { }) }
          sv.set_content(inner)
          box.add_child(sv)
          s.add_child(box)
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
      control = build.call(false)
      cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
      cr.settle_rendering(control)
      control_b = Unp.px(cr, Unp.find(control, "b"))
      Unp.px(cr, Unp.find(control, "b_in")).should be > 20

      app = build.call(true)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      # n = 2 (this commit's count; the plan records none): the box (G1) and the ScrollView, whose layers are BAD
      # (G5, G6) and share its path
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(2, /box/) do
        r.settle_rendering(app)
        Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")
      end
    end

    {"its own x NaN (composite)" => :nan_x, "its width Inf through layout (the size-change loop)" => :inf_width}.each do |what, how|
      it "a popup laid out validly, settled, then given #{what}, is hidden; its sibling paints" do
        build = ->do
          Unp.app_with do |s|
            box = Unp::Place.new(nil, nil, 120.0, 80.0, mw: 120.0, mh: 80.0, ink: false, id: "box")
            pop = CrymbleUI::Popup.new(width: 100.0, height: 60.0, id: "pop")
            pop.add_child(CrymbleUI::Button.new("P", id: "pb") { })
            box.add_child(pop)
            s.add_child(box)
            s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
          end
        end
        control = build.call
        cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
        cr.settle_rendering(control)
        Unp.find(control, "pop").mark_needs_render
        Unp.sentinel(cr)
        cr.settle_rendering(control)
        control_b = Unp.px(cr, Unp.find(control, "b"))
        Unp.px(cr, Unp.find(control, "pb")).should be > 20

        app = build.call
        r = CrymbleUI::Testing::TestRenderer.new(400, 300)
        r.settle_rendering(app)
        pop = Unp.find(app, "pop").as(CrymbleUI::Popup)
        pb_rect = Unp.find(app, "pb").viewport_bounds
        # n = 1: the popup (its subtree and its layer share its path)
        CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /pop/) do
          if how == :nan_x
            pop.bounds = CrymbleUI::Rect.new(Unp::NAN, pop.bounds.y, pop.bounds.width, pop.bounds.height)
            pop.mark_needs_render
          else
            pop.width = Unp::INF
          end
          Unp.sentinel(r)
          r.settle_rendering(app)
          Unp.px_in(r, pb_rect, Unp.button_fill).should eq 0
          Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")
        end
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "the oversized layer" do
    it "a popup 1e8 wide (over the texture span) is hidden at prepare_layers; its sibling paints" do
      build = ->(width : Float64) do
        Unp.app_with do |s|
          box = Unp::Place.new(nil, nil, 120.0, 80.0, mw: 120.0, mh: 80.0, ink: false, id: "box")
          pop = CrymbleUI::Popup.new(width: width, height: 60.0, id: "pop")
          pop.add_child(CrymbleUI::Button.new("P", id: "pb") { })
          box.add_child(pop)
          s.add_child(box)
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
      control = build.call(100.0)
      cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
      cr.settle_rendering(control)
      control_b = Unp.px(cr, Unp.find(control, "b"))
      Unp.px(cr, Unp.find(control, "pb")).should be > 20

      app = build.call(1.0e8)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /pop/) do
        r.settle_rendering(app)
        Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")
      end
    end

    # The LayerBox sits INSIDE its box (a child shows only inside its parent); 14000 tall, its backend is clamped
    it "a layer of 14000 (its backend margin would exceed the span) gets a backend within the span and paints" do
      app = Unp.app_with do |s|
        box = Unp::Place.new(nil, nil, 320.0, 200.0, mw: 320.0, mh: 200.0, ink: false, id: "box")
        lb = CrymbleUI::LayerBox.new(200.0, 0.0, 100.0, 14000.0, id: "lb")
        lb.add_child(CrymbleUI::Button.new("L", id: "lbb") { })
        box.add_child(lb)
        s.add_child(box)
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
      end
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      r.settle_rendering(app)
      lbb = Unp.find(app, "lbb").absolute_bounds
      box = Unp.find(app, "box").absolute_bounds
      (lbb.x >= box.x && lbb.right <= box.right).should be_true # instrument: the button lies inside the box
      layer = Unp.find(app, "lb").as(CrymbleUI::LayerBox).layer.not_nil!
      layer.size.height.should be <= CrymbleUI::LayerRenderer::MAX_TEXTURE_SPAN # not BAD: the layer is within the span
      backend = layer.backend.not_nil!
      # the GPU refuses a texture over the span (SFML: "Failed to create RenderTexture")
      backend.height.should be <= CrymbleUI::LayerRenderer::MAX_TEXTURE_SPAN
      backend.width.should be <= CrymbleUI::LayerRenderer::MAX_TEXTURE_SPAN
      Unp.px(r, Unp.find(app, "lbb")).should be > 20
      Unp.px(r, Unp.find(app, "b")).should be > 20
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "G6 - an overlay under a BAD ancestor is hidden" do
    it "a popup whose ancestor goes Inf-wide THROUGH LAYOUT after settled frames stops painting, and paints again on recovery" do
      app = Unp.app_with do |s|
        host = Unp::Place.new(nil, nil, 120.0, 80.0, mw: 120.0, mh: 80.0, ink: false, id: "host")
        pop = CrymbleUI::Popup.new(width: 100.0, height: 60.0, id: "pop")
        pop.add_child(CrymbleUI::Button.new("P", id: "pb") { })
        host.add_child(pop)
        s.add_child(host)
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
      end
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      r.settle_rendering(app)
      host = Unp.find(app, "host").as(Unp::Place)
      pb_rect = Unp.find(app, "pb").viewport_bounds
      control_pb = Unp.px_in(r, pb_rect, Unp.button_fill) # the same fixture before it goes bad is its control
      control_b = Unp.px(r, Unp.find(app, "b"))
      control_pb.should be > 20

      # n = 2: the host (G1) and the popup under it (G6)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(2, /host/) do
        host.pw = Unp::INF
        r.settle_rendering(app)
        Unp.px_in(r, pb_rect, Unp.button_fill).should eq 0
        Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")

        host.pw = 120.0
        r.settle_rendering(app)
        Unp.paints_like(Unp.px_in(r, pb_rect, Unp.button_fill), control_pb, "the popup after recovery")
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "G7 - the recenter slot walk skips a BAD widget" do
    it "a NaN-y content root scrolled by a recenter that keeps an overlap is skipped, and repaints at the right place on recovery" do
      build = ->do
        Unp.app_with do |s|
          sv = CrymbleUI::ScrollView.new(max_height: 150.0, id: "sv")
          sv.set_content(Unp::Stripes.new(id: "content"))
          s.add_child(sv)
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
      scroll = ->(app : TestApp, r : CrymbleUI::Testing::TestRenderer, bad : Bool) do
        sv = Unp.find(app, "sv").as(CrymbleUI::ScrollView)
        content = Unp.find(app, "content")
        if bad
          content.bounds = CrymbleUI::Rect.new(content.bounds.x, Unp::NAN, content.bounds.width, content.bounds.height)
        end
        # the step is relative to the cache extent: within the buffer, so the recenter keeps the overlap
        layer = sv.content_layer.not_nil!
        sv.scroll_offset = CrymbleUI::Vec2.new(0.0, layer.cache_extent * 1.8)
        CrymbleUI::LayerRenderer.reset_frame_counters
        Unp.sentinel(r)
        before = layer.buffer_origin
        r.render_frame(app)
        # instrument: the frame recentred (buffer_origin moved) and kept an overlap (it moved by less than the
        # buffer), whichever path the layer takes
        moved = layer.buffer_origin - before
        (moved.x != 0.0 || moved.y != 0.0).should be_true, "buffer_origin did not move (#{before})"
        buffer = layer.backend.not_nil!
        (moved.x.abs < buffer.width && moved.y.abs < buffer.height).should be_true,
          "buffer_origin moved by #{moved}, past the #{buffer.width}x#{buffer.height} buffer: no overlap kept"
      end
      column = ->(app : TestApp, r : CrymbleUI::Testing::TestRenderer) do
        v = Unp.find(app, "sv").viewport_bounds
        (v.y.to_i...(v.y + v.height).to_i).map { |y| r.backend.get_pixel(v.x.to_i + 5, y) }
      end

      control = build.call
      cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
      cr.settle_rendering(control)
      scroll.call(control, cr, false)
      cr.settle_rendering(control)
      control_b = Unp.px(cr, Unp.find(control, "b"))
      control_column = column.call(control, cr)
      control_column.count(Unp::INK).should be > 20
      control_column.count(Unp::BLUE).should be > 20

      app = build.call
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      r.settle_rendering(app)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /content/) do
        scroll.call(app, r, true)
        Unp.paints_like(Unp.px(r, Unp.find(app, "b")), control_b, "chrome sibling")

        Unp.find(app, "content").mark_needs_layout # recovery: laid out again, valid
        r.settle_rendering(app)
        got = column.call(app, r)
        same = got.zip(control_column).count { |(a, b)| a == b }
        (same >= 0.95 * control_column.size).should be_true, "recovered column matches the control in #{same} of #{control_column.size} rows"
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "ghost - a painted widget going BAD has its old rect restored to the background" do
    it "on the chrome layer, after the next settled frame" do
      build = ->do
        Unp.app_with do |s|
          s.add_child(Unp::Place.new(ink_w: 50.0, ink_h: 30.0, id: "cell"))
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
      control = build.call
      cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
      cr.settle_rendering(control)
      Unp.find(control, "cell").mark_needs_render
      cr.settle_rendering(control)
      Unp.px(cr, Unp.find(control, "cell"), Unp::INK).should be > 20

      app = build.call
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      r.settle_rendering(app)
      cell = Unp.find(app, "cell")
      old = cell.viewport_bounds
      bg = r.backend.get_pixel(395, 295).not_nil! # the chrome layer's background: nothing is laid out there
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /cell/) do
        cell.bounds = CrymbleUI::Rect.new(Unp::NAN, cell.bounds.y, cell.bounds.width, cell.bounds.height)
        cell.mark_needs_render
        r.settle_rendering(app)
        Unp.px_in(r, old, Unp::INK).should eq 0
        Unp.paints_like(Unp.px_in(r, old, bg), (old.width * old.height).to_i, "background in the old rect")
      end
    end

    it "in a ScrollView, after the next settled frame" do
      build = ->do
        Unp.app_with do |s|
          sv = CrymbleUI::ScrollView.new(max_height: 150.0, id: "sv")
          inner = CrymbleUI::VStack.new
          inner.add_child(Unp::Place.new(ink_w: 50.0, ink_h: 30.0, id: "cell"))
          inner.add_child(CrymbleUI::Button.new("In", id: "b_in") { })
          3.times { |i| inner.add_child(CrymbleUI::Button.new("x#{i}") { }) }
          sv.set_content(inner)
          s.add_child(sv)
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
      control = build.call
      cr = CrymbleUI::Testing::TestRenderer.new(400, 300)
      cr.settle_rendering(control)
      Unp.find(control, "cell").mark_needs_render
      cr.settle_rendering(control)
      Unp.px(cr, Unp.find(control, "cell"), Unp::INK).should be > 20
      control_in = Unp.px(cr, Unp.find(control, "b_in"))

      app = build.call
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      r.settle_rendering(app)
      cell = Unp.find(app, "cell")
      old = cell.viewport_bounds
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /cell/) do
        cell.bounds = CrymbleUI::Rect.new(Unp::NAN, cell.bounds.y, cell.bounds.width, cell.bounds.height)
        cell.mark_needs_render
        r.settle_rendering(app)
        Unp.px_in(r, old, Unp::INK).should eq 0
        Unp.paints_like(Unp.px(r, Unp.find(app, "b_in")), control_in, "in-layer sibling")
      end
    end

    it "a parent going BAD after a settled frame takes its subtree's old ink with it" do
      app = Unp.app_with do |s|
        parent = Unp::Place.new(pw: 120.0, ph: 80.0, mw: 120.0, mh: 80.0, cw: 50.0, ch: 30.0, ink: false, id: "parent")
        parent.add_child(Unp::Place.new(0.0, 0.0, ink_w: 50.0, ink_h: 30.0, id: "child"))
        s.add_child(parent)
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
      end
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      r.settle_rendering(app)
      parent = Unp.find(app, "parent")
      old = Unp.find(app, "child").viewport_bounds
      Unp.px_in(r, old, Unp::INK).should be > 20 # its own control: the ink before the parent goes bad
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /parent/) do
        parent.bounds = CrymbleUI::Rect.new(parent.bounds.x, parent.bounds.y, Unp::INF, parent.bounds.height)
        parent.mark_needs_render
        r.settle_rendering(app)
        Unp.px_in(r, old, Unp::INK).should eq 0
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "report - once per run, merged per frame" do
    it "the first BAD skip reports once, naming the path; later frames do not repeat it" do
      app = Unp.app_with do |s|
        s.add_child(Unp::Place.new(pw: Unp::INF, id: "lone"))
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
      end
      seen = Unp.reports(app)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /lone/) do
        r.render_frame(app)
        Unp.find(app, "b").mark_needs_render
        r.render_frame(app)
        app.root.not_nil!.mark_needs_layout
        r.settle_rendering(app)
        seen.size.should eq 1
        seen.first.should match(/lone/)
        seen.first.should match(/Display error/)
      end
    end

    it "two BAD widgets in one frame make exactly one merged report" do
      app = Unp.app_with do |s|
        s.add_child(Unp::Place.new(pw: Unp::INF, id: "bad_a"))
        s.add_child(Unp::Place.new(pw: Unp::NAN, id: "bad_b"))
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
      end
      seen = Unp.reports(app)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(2, /bad_[ab]/) do
        r.settle_rendering(app)
        seen.size.should eq 1
        seen.first.should match(/bad_[ab]/)
      end
    end

    it "a widget that recovers and goes BAD again is reported again (a new run)" do
      app = Unp.app_with do |s|
        s.add_child(Unp::Place.new(pw: Unp::INF, id: "flappy"))
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
      end
      seen = Unp.reports(app)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      flappy = Unp.find(app, "flappy").as(Unp::Place)
      # n = 1: distinct subjects, not runs
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /flappy/) do
        r.settle_rendering(app)
        seen.size.should eq 1
        flappy.pw = 50.0
        r.settle_rendering(app)
        Unp.px(r, flappy, Unp::INK).should be > 20 # it paints again
        seen.size.should eq 1
        flappy.pw = Unp::INF
        r.settle_rendering(app)
        seen.size.should eq 2
      end
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "run end - a run ends only when its subject is seen paintable or leaves the tree" do
    it "a click on a sibling outside any block, while the BAD widget stays bad, raises nothing and reports nothing" do
      clicks = 0
      app = Unp.app_with do |s|
        s.add_child(Unp::Place.new(pw: Unp::INF, id: "stuck"))
        s.add_child(CrymbleUI::Button.new("Click", id: "b") { clicks += 1 })
      end
      seen = Unp.reports(app)
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, /stuck/) do
        r.settle_rendering(app)
      end
      seen.size.should eq 1

      click_on(app, Unp.find(app, "b"))
      r.settle_rendering(app) # outside any block: an undeclared BAD skip would raise here
      clicks.should eq 1
      seen.size.should eq 1
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "boundary - 2^29 is paintable, 2^29 + 1 is not" do
    # A BAD skip bumps frame_unpaintable_skips; at the limit it stays put, and no frame swallows
    # (fail_undeclared_swallows is on, so a swallow would raise).
    at_limit = ->(build : -> TestApp) do
      app = build.call
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      before = CrymbleUI::LayerRenderer::Counters.frame_unpaintable_skips
      r.settle_rendering(app)
      r.render_frame(app)
      (CrymbleUI::LayerRenderer::Counters.frame_unpaintable_skips &- before).should eq 0
      r.exceptions_caught.should eq 0
      Unp.px(r, Unp.find(app, "b")).should be > 20
      app
    end
    over_limit = ->(build : -> TestApp, pattern : Regex) do
      app = build.call
      r = CrymbleUI::Testing::TestRenderer.new(400, 300)
      before = CrymbleUI::LayerRenderer::Counters.frame_unpaintable_skips
      CrymbleUI::Testing::TestRenderer.expect_unpaintable(1, pattern) do
        r.settle_rendering(app)
        (CrymbleUI::LayerRenderer::Counters.frame_unpaintable_skips &- before).should be >= 1
        r.exceptions_caught.should eq 0
        Unp.px(r, Unp.find(app, "b")).should be > 20
      end
      app
    end
    x_at = ->(x : Float64) do
      ->do
        Unp.app_with do |s|
          s.add_child(Unp::Place.new(x - Unp.stack_origin.x, nil, id: "edge"))
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
    end
    width_of = ->(w : Float64) do
      ->do
        Unp.app_with do |s|
          s.add_child(Unp::Place.new(pw: w, id: "edge"))
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end
    end

    it "x = 2^29 is painted (no skip, no swallow)" do
      app = at_limit.call(x_at.call(Unp::LIMIT))
      Unp.find(app, "edge").absolute_bounds.x.should eq Unp::LIMIT # precondition: the ABSOLUTE x is the limit
    end

    it "x = 2^29 + 1 is skipped and reported" do
      app = over_limit.call(x_at.call(Unp::LIMIT + 1.0), /edge/)
      Unp.find(app, "edge").absolute_bounds.x.should eq Unp::LIMIT + 1.0 # precondition
    end

    it "width = 2^29 is painted (no skip, no swallow)" do
      at_limit.call(width_of.call(Unp::LIMIT))
    end

    it "width = 2^29 + 1 is skipped and reported" do
      over_limit.call(width_of.call(Unp::LIMIT + 1.0), /edge/)
    end

    # A layout's subtraction can leave rounding noise below zero (measured in embrace: a grid cell 3.55e-15 under):
    # empty, not a bug worth a report. A whole pixel under is a bug.
    it "a sub-pixel negative width (rounding noise) is a silent skip" do
      at_limit.call(width_of.call(-3.552713678800501e-15))
    end

    it "a width of -1 is skipped and reported" do
      over_limit.call(width_of.call(-1.0), /edge/)
    end

    it "a DecoratedContainer foreground at x = 2^29 with width = 2^29 (the derived worst sum) paints without a swallow" do
      app = at_limit.call(->do
        Unp.app_with do |s|
          s.add_child(Unp::PlaceDeco.new(Unp::LIMIT - Unp.stack_origin.x, nil, Unp::LIMIT, 50.0, id: "edge"))
          s.add_child(CrymbleUI::Button.new("Click", id: "b") { })
        end
      end)
      Unp.find(app, "edge").absolute_bounds.x.should eq Unp::LIMIT # precondition
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  # A BLOW-UP guard, not a memo check: on this fixture even an unmemoized ancestry walk stays under the bound
  # (measured, 380 of 1120); it catches an O(layers x widgets) regression only.
  describe "perf - the ancestry check is bounded per frame" do
    it "a 20-frame composite-only panel drag walks ancestry at most 2 x (widgets + layers) per frame" do
      app = TestApp.new
      window = CrymbleUI::Window.new("Unp", 800, 600)
      panel = CrymbleUI::WindowPanel.new("Panel", 100.0, 100.0, 300.0, 300.0)
      content = CrymbleUI::VStack.new
      3.times { |i| content.add_child(CrymbleUI::Button.new("p#{i}") { }) }
      sv = CrymbleUI::ScrollView.new(max_height: 100.0)
      inner = CrymbleUI::VStack.new
      10.times { |i| inner.add_child(CrymbleUI::Button.new("s#{i}") { }) }
      sv.set_content(inner)
      content.add_child(sv)
      host = Unp::Place.new(nil, nil, 120.0, 60.0, mw: 120.0, mh: 60.0, ink: false)
      pop = CrymbleUI::Popup.new(width: 100.0, height: 40.0)
      pop.add_child(CrymbleUI::Button.new("in popup") { })
      host.add_child(pop)
      content.add_child(host)
      panel.add_child(content)
      window.add_child(panel)
      app.root_widget = window
      r = CrymbleUI::Testing::TestRenderer.new(800, 600)
      r.settle_rendering(app)
      app.handle_mouse_down(CrymbleUI::Vec2.new(150.0, 115.0))
      r.settle_rendering(app)
      r.reset_counters

      widgets = Unp.count_widgets(window)
      layers = r.cached_layers.not_nil!.size
      walks = CrymbleUI::Widget::Counters.ancestry_walk_steps
      shown = CrymbleUI::LayerRenderer::Counters.shown_rect_calls
      x_before = panel.bounds.x
      20.times do |i|
        app.handle_mouse_move(CrymbleUI::Vec2.new(150.0 + (i + 1) * 5.0, 115.0))
        r.render_frame(app)
      end
      app.handle_mouse_up(CrymbleUI::Vec2.new(250.0, 115.0))

      panel.bounds.x.should_not eq x_before # precondition: a real drag
      (CrymbleUI::LayerRenderer::Counters.shown_rect_calls &- shown).should be >= 20 # precondition: shown_rect ran at least 20 times
      (CrymbleUI::Widget::Counters.ancestry_walk_steps &- walks).should be <= 20 * (widgets + layers) * 2
    end
  end

  # ------------------------------------------------------------------------------------------------------------
  describe "expect_unpaintable (the declaration)" do
    it "refuses n < 1 and nesting, and fails a block that reported nothing" do
      expect_raises(ArgumentError, /skips nothing/) { CrymbleUI::LayerRenderer.expect_unpaintable(0) { } }
      expect_raises(ArgumentError, /do not nest/) do
        CrymbleUI::LayerRenderer.expect_unpaintable(1) { CrymbleUI::LayerRenderer.expect_unpaintable(1) { } }
      end
      expect_raises(CrymbleUI::UndeclaredFrameException, /saw none/) { CrymbleUI::LayerRenderer.expect_unpaintable(1) { } }
    end
  end
end
