require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# Shared by the ScrollView-content damage specs (scroll_view_damage*_spec.cr): solid-colour cards (no anti-aliasing,
# a misplaced card is a wrong colour), the column and grid fixtures, a fresh render of the same scroll, and the
# ledger of one frame. What the specs assert is pixels against a fresh render and counters of the frame - never the
# path's internals.
module Svd
  W = 400
  H = 300

  BLUE = CrymbleUI::Color.new(120, 200, 250, 255) # a lit card
  HOT  = CrymbleUI::Color.new(60, 180, 90, 255)   # a hovered card
  RED  = CrymbleUI::Color.new(220, 30, 30, 255)

  # Each card its own shade, so a card painted in another's place is a wrong pixel
  def self.shade(i : Int32) : CrymbleUI::Color
    CrymbleUI::Color.new(200_u8, ((i * 37) % 150 + 60).to_u8, ((i * 91) % 150 + 40).to_u8, 255_u8)
  end

  # A fixed-size card: its shade, BLUE when lit, HOT while hovered; its height is reactive with layout
  class Card < CrymbleUI::Widget
    reactive_property lit : Bool = false
    reactive_property hot : Bool = false
    reactive_property h : Float64 = 40.0
    getter index : Int32

    def initialize(@w : Float64 = 300.0, @index : Int32 = 0, id : String? = nil, height : Float64 = 40.0)
      super(id: id)
      self.h = height
    end

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(@w, h)
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, h))
    end

    def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
      color = hot ? HOT : (lit ? BLUE : Svd.shade(@index))
      [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color)] of CrymbleUI::DrawPrimitive
    end

    def on_mouse_enter
      super
      self.hot = true
    end

    def on_mouse_exit
      super
      self.hot = false
    end
  end

  # A fixed 100 x 16 box laying its one child out at the child's own (wider) size: the child overflows it
  class OverflowBox < CrymbleUI::Widget
    def initialize(@w : Float64 = 100.0, @h : Float64 = 16.0, id : String? = nil)
      super(id: id)
    end

    def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
      CrymbleUI::Size.new(@w, @h)
    end

    def perform_min_intrinsic_width(height : Float64? = nil) : Float64
      @w
    end

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
      @bounds = CrymbleUI::Rect.new(position, CrymbleUI::Size.new(@w, @h))
      children.each { |c| c.layout(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(1000.0, @h)), CrymbleUI::Vec2.zero) }
    end
  end

  enum Shape
    Column # a vertical ScrollView of 60 cards 300 x 44, 4 apart (a 20 px wheel step brings the next card in)
    Grid   # a ScrollView scrolling both ways: 20 rows of 20 cards 80 x 40, 4 apart
  end

  enum Host
    Window # the ScrollView fills the window
    Panel  # the ScrollView fills a WindowPanel in the window
  end

  alias Tweak = Proc(Array(Card), Nil)
  alias Extra = Proc(Array(Card), CrymbleUI::Widget)
  NOOP = Tweak.new { |_| nil }

  record Fixture, app : CrymbleUI::App, renderer : CrymbleUI::Testing::TestRenderer, sv : CrymbleUI::ScrollView,
    cards : Array(Card), window : CrymbleUI::Window, make : Proc(CrymbleUI::Vec2?, Tweak, Fixture) do
    def layer : CrymbleUI::Layer
      sv.content_layer || raise "the ScrollView has no content layer"
    end

    def backend : CrymbleUI::Testing::TestRenderBackend
      layer.backend.as?(CrymbleUI::Testing::TestRenderBackend) || raise "content layer #{layer.id} has no buffer"
    end

    # A point inside the viewport (window space)
    def inside : CrymbleUI::Vec2
      b = layer.bounds
      CrymbleUI::Vec2.new(b.x + 60.0, b.y + 60.0)
    end

    # A point on the vertical scrollbar, halfway down: a wheel there scrolls the view and moves no hover in its content
    # (the pointer rests on the bar), so a step costs the scroll alone
    def on_bar : CrymbleUI::Vec2
      b = sv.absolute_bounds
      CrymbleUI::Vec2.new(b.right - CrymbleUI::ScrollView::SCROLLBAR_WIDTH / 2.0, b.y + b.height / 2.0)
    end

    # A wheel step at `at` - which the wheel reports as the pointer, as a move does
    def wheel(dx : Float64, dy : Float64, at : CrymbleUI::Vec2 = inside) : Nil
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(dx, dy), at)
    end

    # A fresh render of the same fixture at `offset` (default: this one's scroll), `tweak` applied to its cards, with
    # the pointer where this one's was last reported (a wheel reports it): what lies there shows its hover in both
    def fresh(tweak : Tweak = NOOP, offset : CrymbleUI::Vec2? = nil) : Fixture
      made = make.call(offset || sv.scroll_offset, tweak)
      app.@last_mouse_position.try do |at|
        made.renderer.mouse_move(at.x, at.y)
        made.renderer.settle_rendering(made.app)
      end
      made
    end
  end

  def self.content(shape : Shape, cards : Array(Card), count : Int32?, extra : Extra?) : CrymbleUI::Widget
    column = CrymbleUI::VStack.new(spacing: 4.0, id: "column")
    extra.try { |e| column.add_child(e.call(cards)) }
    case shape
    in Shape::Column
      (count || 60).times do |i|
        card = Card.new(300.0, i, id: "card#{i}", height: 44.0)
        cards << card
        column.add_child(card)
      end
    in Shape::Grid
      (count || 20).times do |r|
        row = CrymbleUI::HStack.new(spacing: 4.0, id: "row#{r}")
        20.times do |c|
          card = Card.new(80.0, r * 20 + c, id: "card#{r}_#{c}")
          cards << card
          row.add_child(card)
        end
        column.add_child(row)
      end
    end
    column
  end

  def self.direction(shape : Shape) : CrymbleUI::ScrollDirection
    shape.grid? ? CrymbleUI::ScrollDirection::Both : CrymbleUI::ScrollDirection::Vertical
  end

  # The window holding a ScrollView of `shape` (in `host`; `extra` put first in its column), settled; at `offset`
  # from its FIRST frame when given (a fresh render of that scroll: one whole pass, no history)
  def self.build(shape : Shape = Shape::Column, offset : CrymbleUI::Vec2? = nil, count : Int32? = nil,
                 host : Host = Host::Window, extra : Extra? = nil, tweak : Tweak = NOOP,
                 w : Int32 = W, h : Int32 = H, renderer : CrymbleUI::Testing::TestRenderer? = nil) : Fixture
    cards = [] of Card
    sv = CrymbleUI::ScrollView.new(direction: direction(shape), id: "sv")
    sv.set_content(content(shape, cards, count, extra))
    tweak.call(cards)
    window = CrymbleUI::Window.new("Scroll", w, h)
    case host
    in Host::Window
      window.add_child(sv)
    in Host::Panel
      panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, w - 20.0, h - 20.0, id: "panel")
      panel.add_child(sv)
      window.add_child(panel)
    end
    app = TestApp.new
    app.root_widget = window
    used = renderer || CrymbleUI::Testing::TestRenderer.new(w, h)
    offset.try { |o| sv.scroll_offset = o }
    used.settle_rendering(app)
    make = ->(at : CrymbleUI::Vec2?, t : Tweak) {
      build(shape, at, count, host, extra, t, used.backend.width, used.backend.height)
    }
    Fixture.new(app, used, sv, cards, window, make)
  end

  # How many pixels of the two windows differ (the composited frame: what the user sees)
  def self.window_diff(a : CrymbleUI::Testing::TestRenderer, b : CrymbleUI::Testing::TestRenderer) : Int32
    w, h = a.backend.width, a.backend.height
    return -1 unless {w, h} == {b.backend.width, b.backend.height}
    pa = a.backend.capture_region_pixels(0, 0, w, h)
    pb = b.backend.capture_region_pixels(0, 0, w, h)
    pa.zip(pb).count { |(x, y)| x != y }
  end

  # The window pixels against a fresh render of the same scroll (and the same tweak of the cards)
  def self.fresh_diff(fx : Fixture, tweak : Tweak = NOOP) : Int32
    fresh = fx.fresh(tweak)
    fresh.sv.scroll_offset.should eq fx.sv.scroll_offset # instrument: the fresh render shows the same scroll
    window_diff(fx.renderer, fresh.renderer)
  end

  # The cards the viewport shows (window space, a shared edge is not an overlap)
  def self.shown(fx : Fixture) : Set(Card)
    viewport = fx.layer.bounds
    fx.cards.select { |c| c.viewport_bounds.intersection(viewport) }.to_set
  end

  # The pixels a recenter by `delta` (the buffer origin's move, whole pixels) uncovers in a w x h buffer
  def self.strip_pixels(w : Int32, h : Int32, delta : CrymbleUI::Vec2) : Int64
    dx, dy = delta.x.abs.to_i, delta.y.abs.to_i # snap-exempt: buffer origins are whole
    return w.to_i64 * h if dx >= w || dy >= h
    w.to_i64 * h - (w - dx).to_i64 * (h - dy)
  end

  # One frame after `input`, and what it cost: the GPU ledger by name, plus the content layer's own backend draws,
  # its pass (1 if it ran), the renderer's counters of interest, whole-layer clears and swallowed frame exceptions.
  # SCOPED TO THE CONTENT LAYER where another layer's pass of the same frame would count too: "moves" and
  # "clear_region_pixels" are the content backend's own (the GPU ledger's are process-wide - a scrollbar layer that
  # repaints damage clears its own rects in the same frame), and "content_paints" is what the frame drew into the
  # content buffer (the process-wide frame_damage_paint_visits counts every damage layer's widgets).
  def self.frame(fx : Fixture, &input) : Hash(String, Int64)
    yield
    fx.layer.backend.as?(CrymbleUI::Testing::TestRenderBackend).try(&.reset_counters)
    b0 = fx.backend # its move / clear_region counters are cumulative (reset_counters leaves them): deltas
    moves0, region0 = b0.move_count, b0.clear_region_pixels
    CrymbleUI::GpuWork.reset
    CrymbleUI::LayerRenderer.reset_frame_counters
    clears = fx.renderer.layer_backend_clear_count
    swallowed = CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed
    fx.renderer.render_frame(fx.app)
    ledger = CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
    b = fx.backend
    ledger["content_draws"] = (b.primitive_count + b.blit_count + b.clear_count).to_i64
    ledger["content_pass"] = CrymbleUI::LayerRenderer.rendered_layer_ids.count(fx.layer.id).to_i64
    ledger["fitting_scroll_passes"] = CrymbleUI::LayerRenderer::FrameCounters.frame_fitting_scroll_passes.to_i64
    ledger["content_paints"] = b.primitive_count.to_i64
    moves0, region0 = 0, 0_i64 unless b.same?(b0) # a new buffer (a realloc) counts from 0
    ledger["moves"] = (b.move_count - moves0).to_i64
    ledger["clear_region_pixels"] = b.clear_region_pixels - region0
    ledger["layer_clears"] = (fx.renderer.layer_backend_clear_count - clears).to_i64
    ledger["swallowed"] = (CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed - swallowed).to_i64
    ledger
  end

  # Steps of (dx, dy) wheel notches, a frame each, until the content buffer recentres (its buffer_origin moves);
  # returns that frame's ledger and the origin's move. Raises if it never does: the fixture is wrong, not the path.
  def self.until_recenter(fx : Fixture, dx : Float64, dy : Float64, max : Int32 = 40,
                          at : CrymbleUI::Vec2 = fx.inside) : {Hash(String, Int64), CrymbleUI::Vec2}
    max.times do
      was = fx.layer.buffer_origin
      offset = fx.sv.scroll_offset
      ledger = frame(fx) { fx.wheel(dx, dy, at) }
      fx.sv.scroll_offset.should_not eq(offset) # instrument: every step scrolled
      now = fx.layer.buffer_origin
      return {ledger, CrymbleUI::Vec2.new(now.x - was.x, now.y - was.y)} unless now == was
    end
    raise "no recenter in #{max} steps of (#{dx}, #{dy})"
  end
end

module Svd
  # The column as a DSL app: every build makes new instances (the rebuild cases); `lit` lights a card
  class DslApp < CrymbleUI::App
    property lit : Int32? = nil

    def build : CrymbleUI::Widget
      window("Scroll", W, H) do
        scroll_view(id: "sv") do
          vstack(spacing: 4.0, id: "column") do
            60.times do |i|
              widget(Card.new(300.0, i, id: "card#{i}", height: 44.0).tap { |c| c.lit = (i == lit) })
            end
          end
        end
      end
    end

    def sv : CrymbleUI::ScrollView
      find("sv").not_nil!.as(CrymbleUI::ScrollView)
    end
  end

  # A DSL app settled, at `offset` from its first frame when given, the pointer at `pointer` when given
  def self.dsl(offset : CrymbleUI::Vec2? = nil, lit : Int32? = nil, pointer : CrymbleUI::Vec2? = nil) : {DslApp, CrymbleUI::Testing::TestRenderer}
    app = DslApp.new
    app.lit = lit
    app.build_tree
    offset.try { |o| app.sv.scroll_offset = o }
    renderer = CrymbleUI::Testing::TestRenderer.new(W, H)
    renderer.settle_rendering(app)
    pointer.try do |at|
      renderer.mouse_move(at.x, at.y)
      renderer.settle_rendering(app)
    end
    {app, renderer}
  end

  # A combo dropdown of 40 items as a window overlay, settled; its ScrollView at `offset` from the first frame
  def self.dropdown(offset : CrymbleUI::Vec2? = nil) : {TestApp, CrymbleUI::Testing::TestRenderer, CrymbleUI::ComboBoxPopup, CrymbleUI::ScrollView}
    popup = CrymbleUI::ComboBoxPopup.new(items: (0...40).map { |i| "Item #{i}" }, max_height: 200.0, width: 160.0)
    sv = popup.children.compact_map(&.as?(CrymbleUI::ScrollView)).first
    window = CrymbleUI::Window.new("Dropdown", W, H)
    window.add_overlay(popup)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(W, H)
    offset.try { |o| sv.scroll_offset = o }
    renderer.settle_rendering(app)
    {app, renderer, popup, sv}
  end
end

module Svd
  # combo_box_rebuild_rewire's shape: a new box each build, in a window (the census case "a rebuild while the list is
  # open")
  class KeyScope < CrymbleUI::VStack
    def is_focus_scope? : Bool
      true
    end

    # Its boxes are its cells, as a grid's are: the keyboard reaches them through it (FocusManager#popup_return)
    def holds_cell?(widget : CrymbleUI::Widget) : Bool
      widget.parent.same?(self)
    end

    def on_key_down(key : SF::Keyboard::Key, control : Bool, shift : Bool, alt : Bool = false) : Bool
      true
    end
  end

  class RebuildComboApp < CrymbleUI::App
    def build : CrymbleUI::Widget
      window = CrymbleUI::Window.new("Test", 400, 300, id: "window")
      column = KeyScope.new(id: "scope")
      column.add_child(CrymbleUI::ComboBox.new(items: ["Apple", "Banana", "Cherry"], width: 200.0, id: "combo", allow_custom: true) { |_i, _v| })
      window.add_child(column)
      window
    end
  end
end
