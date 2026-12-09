require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/text_input"

# KeyboardDispatch::BUILT_INS names the chords KeyboardDispatch handles in code (a host lists them next to an app's
# registered shortcuts - the web flavour's page, when it names the shortcuts a browser keeps). The list is exactly
# what an app cannot have: every key chord swept through the real keyboard path, over all sixteen modifier sets,
# reaches the focused widget - with its Ctrl / Alt / Shift intact - unless it is listed, and every listed chord is
# consumed before the widget; a character typed with Ctrl zooms iff it is listed as typed.
#
# Scope: a calm app. What depends on state is not a built-in and is not swept: Escape while a menu or a drag is open,
# Enter / Space on a widget that takes activation keys, a panel's own shortcuts. Super is swept for swallowing, but
# on_key_down carries no Super flag, so a chord with Super arrives as its Ctrl / Alt / Shift part.

private class KeyRecorder < CrymbleUI::Widget
  getter keys = [] of String
  property takes_keys = true

  def initialize(id : String)
    super(id: id)
  end

  def focusable? : Bool
    true
  end

  def on_key_down(key : SF::Keyboard::Key, control : Bool, shift : Bool, alt : Bool = false) : Bool
    @keys << KeyRecorder.chord(key, control, alt, shift)
    @takes_keys
  end

  def self.chord(key : SF::Keyboard::Key, control : Bool, alt : Bool, shift : Bool) : String
    "#{control ? "Ctrl+" : ""}#{alt ? "Alt+" : ""}#{shift ? "Shift+" : ""}#{key}"
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(50, 20)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

private class BuiltinsApp < CrymbleUI::App
  getter dumps = 0

  def build : CrymbleUI::Widget
    window("Built-ins", 400, 300) do
      register_shortcut("Ctrl+Shift+D") { @dumps += 1 } # the app's own chord: once a hidden built-in took it
      vstack { widget(KeyRecorder.new("rec")) }
    end
  end
end

private class GridApp < CrymbleUI::App
  getter grid : CrymbleUI::VirtualMatrix = CrymbleUI::VirtualMatrix.new(rows: 5, cols: 5, id: "grid")

  def build : CrymbleUI::Widget
    window("Grid", 400, 300) { vstack { expanded { widget(grid) } } }
  end
end

private class TextApp < CrymbleUI::App
  getter field : CrymbleUI::TextInput = CrymbleUI::TextInput.new("x", id: "field")

  def build : CrymbleUI::Widget
    window("Text", 400, 300) { vstack { widget(field) } }
  end
end

private class TwoApp < CrymbleUI::App
  getter a = KeyRecorder.new("a")
  getter b = KeyRecorder.new("b")

  def build : CrymbleUI::Widget
    window("Two", 400, 300) { vstack { widget(a); widget(b) } }
  end
end

private record Bench, renderer : CrymbleUI::Testing::TestRenderer, app : BuiltinsApp, recorder : KeyRecorder

private def bench : Bench
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  app = BuiltinsApp.new
  app.build_tree
  renderer.render_frame(app)
  app.rebuild # shortcuts register on a build that sees the renderer's manager
  renderer.settle_rendering(app)
  Bench.new(renderer, app, app.find("rec").not_nil!.as(KeyRecorder))
end

# What the focused recorder received for `chord`, delivered as one key press through KeyboardDispatch.
private def received(b : Bench, chord : CrymbleUI::Shortcut) : Array(String)
  b.recorder.keys.clear
  CrymbleUI::Widget.focus_manager.focus(b.recorder)
  b.renderer.deliver(b.app, [CrymbleUI::Testing::Keys.pressed(chord.key, control: chord.modifiers.ctrl?, alt: chord.modifiers.alt?,
    shift: chord.modifiers.shift?, system: chord.modifiers.system?)])
  b.recorder.keys.dup
ensure
  CrymbleUI::FontSizing.reset_zoom
end

# Every key chord: each key under each of the sixteen modifier sets.
private def every_chord : Array(CrymbleUI::Shortcut)
  SF::Keyboard::Key.values.reject(&.unknown?).flat_map do |key|
    (0...16).map { |m| CrymbleUI::Shortcut.new(m.bit(0) == 1, m.bit(1) == 1, m.bit(2) == 1, m.bit(3) == 1, key) }
  end
end

# The printable characters whose typing with Ctrl held changes the zoom (the key press first, as SFML queues it).
private def zooming_chars(b : Bench) : Array(Char)
  (' '..'~').select do |char|
    CrymbleUI::Widget.focus_manager.focus(b.recorder)
    before = CrymbleUI::FontSizing.zoom_index
    b.renderer.deliver(b.app, [CrymbleUI::Testing::Keys.pressed(SF::Keyboard::LControl, control: true),
                               CrymbleUI::Testing::Keys.text(char)])
    CrymbleUI::FontSizing.zoom_index != before
  ensure
    CrymbleUI::FontSizing.reset_zoom
  end
end

describe "KeyboardDispatch::BUILT_INS" do
  it "is exactly what the keyboard path takes before the focused widget: no chord taken unlisted, none listed untaken" do
    b = bench
    typed = zooming_chars(b).map { |c| "Ctrl+#{c}" }
    typed.should_not be_empty # the instrument: Ctrl and a typed '+' zoom
    swallowed = [] of CrymbleUI::Shortcut
    mangled = [] of String
    every_chord.each do |chord|
      got = received(b, chord)
      if got.empty?
        swallowed << chord
      elsif got != [KeyRecorder.chord(chord.key, chord.modifiers.ctrl?, chord.modifiers.alt?, chord.modifiers.shift?)]
        mangled << "#{chord.to_display_string} arrived as #{got}"
      end
    end
    swallowed.size.should be > 0 # the instrument sees the listed ones
    unlisted = swallowed.map(&.to_display_string).uniq.reject { |name| CrymbleUI::KeyboardDispatch::BUILT_INS.includes?(name) }
    unlisted.should eq([] of String), "taken before the focused widget but not listed: #{unlisted}"
    mangled.should be_empty
    (typed - CrymbleUI::KeyboardDispatch::BUILT_INS).should eq([] of String), "typed chords that zoom, unlisted"
    (CrymbleUI::KeyboardDispatch::BUILT_INS - typed).each do |name|
      chord = CrymbleUI::Shortcut.parse(name)
      swallowed.should contain(chord), "#{name} is listed as built in but reached the focused widget"
      chord.to_display_string.should eq name
    end
  end

  it "names a key chord (the listed ones among them) so that the name parses back to it" do
    named = every_chord.reject(&.to_display_string.includes?('?'))
    named.size.should be > 1000 # the instrument: the sweep's chords, Num+ / Num- / Num0 among them
    named.each do |chord|
      CrymbleUI::Shortcut.parse(chord.to_display_string).should eq(chord), "#{chord.to_display_string} parses elsewhere"
    end
    CrymbleUI::Shortcut.parse("+").should eq CrymbleUI::Shortcut.parse("Equal")
    CrymbleUI::Shortcut.parse("Ctrl++").should eq CrymbleUI::Shortcut.new(true, false, false, false, SF::Keyboard::Equal)
    primary = CrymbleUI::Shortcut.parse("^N") # the portable primary modifier keeps its place after another one
    CrymbleUI::Shortcut.parse("Shift+^N").should eq CrymbleUI::Shortcut.new(primary.modifiers.ctrl?, false, true, primary.modifiers.system?, primary.key)
  end

  it "is checked by a probe that does see a chord which is not built in (the instrument)" do
    received(bench, CrymbleUI::Shortcut.parse("Ctrl+K")).should eq ["Ctrl+K"]
  end

  it "leaves Ctrl+Shift+D to the app: its own shortcut fires" do
    b = bench
    b.recorder.takes_keys = false
    received(b, CrymbleUI::Shortcut.parse("Ctrl+Shift+D")).should eq ["Ctrl+Shift+D"]
    b.app.dumps.should eq 1
  end

  it "moves a grid's cursor on Tab and Shift+Tab only: a Tab chord with Ctrl or Alt is not a Tab" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = GridApp.new
    app.build_tree
    renderer.settle_rendering(app)
    keys = CrymbleUI::Testing::Keys
    {"Alt+Tab" => keys.pressed(SF::Keyboard::Tab, alt: true),
     "Ctrl+Alt+Tab" => keys.pressed(SF::Keyboard::Tab, control: true, alt: true),
     "Ctrl+Alt+Shift+Tab" => keys.pressed(SF::Keyboard::Tab, control: true, alt: true, shift: true)}.each do |name, event|
      CrymbleUI::Widget.focus_manager.focus(app.grid)
      renderer.deliver(app, [event])
      app.grid.cursor_rc.should eq({0, 0}), "#{name} moved the cursor"
    end
    CrymbleUI::Widget.focus_manager.focus(app.grid)
    renderer.deliver(app, [keys.pressed(SF::Keyboard::Tab)]) # the control: a plain Tab does
    app.grid.cursor_rc.should eq({0, 1})
  end

  it "hands a text field's Tab on (a popup editor's commit) on Tab and Shift+Tab only" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TextApp.new
    app.build_tree
    renderer.settle_rendering(app)
    tabs = 0
    app.field.on_key = ->(key : SF::Keyboard::Key, _shift : Bool) { tabs += 1 if key.tab?; key.tab? }
    keys = CrymbleUI::Testing::Keys
    [keys.pressed(SF::Keyboard::Tab, alt: true), keys.pressed(SF::Keyboard::Tab, control: true, alt: true)].each do |event|
      CrymbleUI::Widget.focus_manager.focus(app.field)
      renderer.deliver(app, [event])
    end
    tabs.should eq 0
    renderer.deliver(app, [keys.pressed(SF::Keyboard::Tab)]) # the control
    tabs.should eq 1
  end

  it "moves focus on Super+Tab as on Tab: Super is invisible to widgets, so it is no chord of its own" do
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TwoApp.new
    app.build_tree
    renderer.settle_rendering(app)
    first = app.find("a").not_nil!.as(KeyRecorder)
    first.takes_keys = false
    CrymbleUI::Widget.focus_manager.focus(first)
    renderer.deliver(app, [CrymbleUI::Testing::Keys.pressed(SF::Keyboard::Tab, system: true)])
    CrymbleUI::Widget.focus_manager.focused_widget.try(&.id).should eq "b"
  end
end

