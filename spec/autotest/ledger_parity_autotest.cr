require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# SFML AUTOTEST - THE GPU LEDGER IS ONE DEFINITION: the same text-free scene, the same frames, on the real
# SFMLRenderer and on the headless measuring renderer (TestRenderer, pixels: false), must hand the GPU the same
# ledger - every field of it, the objects (surfaces, displays, moves, readbacks) as the submissions - frame for frame,
# the window included (CrSFMLBackend.window and TestRenderBackend.window: one backend's ops). Text-free because the
# headless font's metrics differ from SFML's. The window's real size is checked first: a window manager may resize it,
# and the window's clears and composites follow its size. Two scenes: swatches recoloured (damage repaints), and what
# that does not reach - a WindowPanel's chrome border on the window, a ScrollView whose viewport-cache content layer
# recentres by a move (copy_within: SFML's scratch target), an image in each tile, and window-direct overlay
# primitives (App#overlay_primitives: a fill, an outline 2 px wide, an image).
#
# The last two frames are a dispose cycle: the scene grows by scroll views (a content and a scrollbar surface each),
# then drops them. On SFML a released surface is a driver texture the collector cannot see, so a release that frees
# nothing leaks for the whole session while every count above stays right (the ledger counts a release where dispose
# hands the texture to the reaper, CrSFMLBackend#release_payload). So beside the ledger - whose surfaces made and
# released equal the headless renderer's, frame for frame - the native textures are counted where SFML makes and
# destroys them (SF::RenderTexture's constructor and destroy!): after the cycle as many are alive as before it.
#
# Run: source setup.sh
#      crystal build spec/autotest/ledger_parity_autotest.cr -o /tmp/ledger_parity_autotest
#      DISPLAY=:1 timeout 60 /tmp/ledger_parity_autotest      (exit 0: every check held)

# The native texture count: made minus destroyed (the destroy the reaper's drain makes at a frame's end)
class SF::RenderTexture
  class_getter alive = 0

  def initialize(width : Int, height : Int, settings : SF::ContextSettings? = nil)
    previous_def
    @@alive += 1
  end

  def destroy! : Nil
    @@alive -= 1 unless destroyed?
    previous_def
  end
end

private W = 400
private H = 300

class LpSwatch < CrymbleUI::Widget
  # reactive: a set notifies the primitives node that read it (a plain ivar change repaints nothing)
  reactive_property color : CrymbleUI::Color = CrymbleUI::Color.new(0, 0, 0, 255)

  def initialize(start : CrymbleUI::Color, @h : Float64)
    super(id: nil)
    self.color = start
  end

  def perform_measure(c : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(c.max_width.finite? ? c.max_width : 100.0, @h)
  end

  def perform_layout(c : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(c))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), color).as(CrymbleUI::DrawPrimitive),
     CrymbleUI::DrawRect.new(CrymbleUI::Rect.new(2.0, 2.0, bounds.width - 4.0, bounds.height - 4.0), CrymbleUI::Color.new(0, 0, 0, 255), 1.0).as(CrymbleUI::DrawPrimitive)]
  end
end

class LpApp < CrymbleUI::App
  getter swatch : LpSwatch? = nil
  property scrollers = 0 # the dispose cycle's scroll views

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("ledger parity", W, H)
    stack = CrymbleUI::VStack.new(spacing: 4.0)
    @swatch = nil # each build's own first swatch (SFMLRenderer#start builds the tree again)
    6.times { |i| stack.add_child(LpSwatch.new(CrymbleUI::Color.new((40 * i).to_u8, 120_u8, 200_u8, 255_u8), 30.0).tap { |s| @swatch ||= s }) }
    scrollers.times do |i|
      stack.add_child(CrymbleUI::ScrollView.new(max_height: 20.0).tap(&.set_content(LpSwatch.new(CrymbleUI::Color.new(200_u8, (30 * i).to_u8, 60_u8, 255_u8), 80.0))))
    end
    window.add_child(stack)
    window
  end
end

private CYCLE = 6 # the dispose cycle's first frame

private LOGO = embed_image("tutorials/crystal_logo.png")

class LpTile < CrymbleUI::Widget
  reactive_property lit : Bool = false

  def initialize(@index : Int32)
    super(id: nil)
  end

  def perform_measure(c : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(300.0, 40.0)
  end

  def perform_layout(c : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(c))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    shade = lit ? 250_u8 : (60 + (@index * 37) % 150).to_u8
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(200_u8, shade, 90_u8, 255_u8)),
     CrymbleUI::DrawImage.new(LOGO, CrymbleUI::Rect.new(4.0, 4.0, 32.0, 32.0))] of CrymbleUI::DrawPrimitive
  end
end

class LpScrollApp < CrymbleUI::App
  getter tiles = [] of LpTile

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("ledger parity 2", W, H)
    panel = CrymbleUI::WindowPanel.new("", 10.0, 10.0, W - 20.0, H - 20.0) # untitled: text-free
    column = CrymbleUI::VStack.new(spacing: 4.0)
    @tiles = (0...60).map { |i| LpTile.new(i) }
    @tiles.each { |tile| column.add_child(tile) }
    scroll = CrymbleUI::ScrollView.new(direction: CrymbleUI::ScrollDirection::Vertical)
    scroll.set_content(column)
    panel.add_child(scroll)
    window.add_child(panel)
    window
  end

  def overlay_primitives(window_width : Float64, window_height : Float64) : Array(CrymbleUI::DrawPrimitive)?
    [CrymbleUI::FillRect.new(CrymbleUI::Rect.new(window_width - 60.0, 8.0, 50.0, 20.0), CrymbleUI::Color.new(20, 20, 20, 200)),
     CrymbleUI::DrawRect.new(CrymbleUI::Rect.new(window_width - 64.0, 4.0, 58.0, 28.0), CrymbleUI::Color.new(250, 250, 250, 255), 2.0),
     CrymbleUI::DrawImage.new(LOGO, CrymbleUI::Rect.new(window_width - 40.0, 40.0, 24.0, 24.0))] of CrymbleUI::DrawPrimitive
  end
end

private def ledger : Hash(String, Int64)
  CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
end

# The scene's frames on `renderer`, from one starting state: the first frame, then 5 frames each recolouring one swatch
# (a change in what it draws: the damage diff judges by value, so a mark alone repaints nothing), then the dispose
# cycle: 4 scroll views built in, then built out again
private def frames(app : LpApp, &frame : ->) : Array(Hash(String, Int64))
  CrymbleUI::GpuWork.reset
  (0..CYCLE + 1).map do |i|
    if i >= CYCLE
      app.scrollers = i == CYCLE ? 4 : 0
      app.request_rebuild
    elsif i > 0
      swatch = app.swatch.not_nil!
      swatch.color = CrymbleUI::Color.new((20 * i).to_u8, 60_u8, 90_u8, 255_u8)
    end
    before = ledger
    frame.call
    after = ledger
    after.to_h { |k, v| {k, v - before[k]} }
  end
end

# Scene 2's frames on `renderer`: the first, then 12 wheel notches down (each a frame - a recentre among them moves
# the content buffer), then a tile lit (a damage repaint inside the scrolled layer). Before each input, `settle`
# lets what the window system sends on its own (the pointer entering, focus) render unmeasured: input of the real
# window, not of the scene.
private def scroll_frames(app : LpScrollApp, settle : ->, &frame : ->) : Array(Hash(String, Int64))
  CrymbleUI::GpuWork.reset
  (0..13).map do |i|
    settle.call if i > 0
    if 1 <= i <= 12
      app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, -1.0), CrymbleUI::Vec2.new(W / 2.0, H / 2.0))
    elsif i == 13
      app.tiles[12].lit = true
    end
    before = ledger
    frame.call
    after = ledger
    after.to_h { |k, v| {k, v - before[k]} }
  end
end

failures = 0
check = ->(ok : Bool, what : String) { STDERR.puts "#{ok ? "OK  " : "FAIL"} #{what}"; failures += 1 unless ok; nil }

CrymbleUI.on_gui_thread do
  sfml_app = LpApp.new
  sfml_app.build_tree
  sfml = CrymbleUI::SFMLRenderer.new(width: W, height: H, title: "ledger parity")
  sfml.start(sfml_app)
  size = sfml.window.not_nil!.size
  check.call(size.x == W && size.y == H, "the SFML window is #{size.x}x#{size.y}, as requested (#{W}x#{H})")
  # a frame on SFML: ticks until one renders (a tick also drains the window system's own events first)
  alive = [] of Int32 # native textures alive after each frame
  real = frames(sfml_app) do
    20.times { break if sfml.tick; sleep 5.milliseconds }
    alive << SF::RenderTexture.alive
  end

  headless_app = LpApp.new
  headless_app.build_tree
  headless = CrymbleUI::Testing::TestRenderer.new(W, H, pixels: false)
  first = true # the first frame always renders (as tick's first); after it only when due, as tick
  headless_frames = frames(headless_app) do
    first ? headless.render_frame(headless_app) : headless.render_frame_if_needed(headless_app)
    first = false
  end

  real.each_with_index do |frame, i|
    check.call(frame == headless_frames[i], "frame #{i}: SFML #{frame} == headless #{headless_frames[i]}")
  end
  check.call(real.first["draw_calls"]? .try(&.> 0) || false, "the first frame submitted draws at all")
  made, dropped = real[CYCLE]["surfaces_created"], real[CYCLE + 1]["surfaces_released"]
  check.call(made > 0 && dropped == made, "the dispose cycle made #{made} surfaces and released #{dropped}")
  check.call(alive[CYCLE] > alive[CYCLE - 1] && alive[CYCLE + 1] == alive[CYCLE - 1],
    "the dispose cycle's textures were destroyed at its frame's end (alive: #{alive[CYCLE - 1]} -> #{alive[CYCLE]} -> #{alive[CYCLE + 1]})")
  sfml.window.not_nil!.close

  sfml_scroll = LpScrollApp.new
  sfml_scroll.build_tree
  sfml2 = CrymbleUI::SFMLRenderer.new(width: W, height: H, title: "ledger parity 2")
  sfml2.start(sfml_scroll)
  real2 = scroll_frames(sfml_scroll, -> { 10.times { sfml2.tick; sleep 5.milliseconds } }) do
    20.times { break if sfml2.tick; sleep 5.milliseconds }
  end
  headless_scroll = LpScrollApp.new
  headless_scroll.build_tree
  headless2 = CrymbleUI::Testing::TestRenderer.new(W, H, pixels: false)
  first = true
  headless2_frames = scroll_frames(headless_scroll, -> { }) do
    first ? headless2.render_frame(headless_scroll) : headless2.render_frame_if_needed(headless_scroll)
    first = false
  end
  real2.each_with_index do |frame, i|
    check.call(frame == headless2_frames[i], "scene 2 frame #{i}: SFML #{frame} == headless #{headless2_frames[i]}")
  end
  check.call(real2.sum(&.["moves"]) > 0, "scene 2 moved the content buffer (#{real2.sum(&.["moves"])} moves)")
  check.call(real2.first["texture_switches"] > 0, "scene 2 drew its images")
end

STDERR.puts(failures == 0 ? "ALL CHECKS HELD" : "#{failures} CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
