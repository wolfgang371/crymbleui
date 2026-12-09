require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/gui_test_helpers"
require "../../src/testing/configurable_matrix_adapter"

include CrymbleUI::Testing::GUITestHelpers

# A WIDGET THAT OWNS LAYERS, MOVED. remove_child retires the layers of the subtree that leaves (surfaces released, out
# of the registry); add_child of a widget that left re-registers them. Every way a subtree moves must end with its
# layers registered, no stray surface, and its content painted where it now stands as it was where it stood:
#   a move (b.add_child(c) - a no longer lists it - then a.remove_child(c), which finds nothing), remove-then-add
#   elsewhere, remove and
#   re-add to the same parent, clear_children and re-add - each for a ScrollView (content + scrollbar layers) and a
#   VirtualMatrix (content, sticky bands, overlays).

private def rp_subject(kind : Symbol) : CrymbleUI::Widget
  case kind
  when :scroll_view
    sv = CrymbleUI::ScrollView.new(max_height: 120.0, id: "rp_subject")
    stack = CrymbleUI::VStack.new
    12.times { |i| stack.add_child(CrymbleUI::Button.new("Item #{i}") { }) } # taller than the box: a scrollbar
    sv.set_content(stack)
    sv
  else
    CrymbleUI::VirtualMatrix.new(ConfigurableMatrixAdapter.new(2, 2, 40, 6, 1, 1), id: "rp_subject")
  end
end

# A window with two equal LayerBoxes side by side; the subject in the left one
private def rp_scene(kind : Symbol)
  window = CrymbleUI::Window.new("RP", 420, 170)
  a = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 190.0, height: 140.0, z_index: 10, id: "box_a")
  b = CrymbleUI::LayerBox.new(x: 220.0, y: 10.0, width: 190.0, height: 140.0, z_index: 10, id: "box_b")
  subject = rp_subject(kind)
  a.add_child(subject)
  window.add_child(a)
  window.add_child(b)
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(420, 170)
  renderer.settle_rendering(app)
  {app, renderer, a, b, subject}
end

# The composited pixels of the subject's shown rect, row by row
private def rp_pixels(renderer, subject : CrymbleUI::Widget) : Array(Array(CrymbleUI::Color?))
  r = subject.visible_bounds.not_nil!
  (r.y.to_i...(r.y + r.height).to_i).map do |y|
    (r.x.to_i...(r.x + r.width).to_i).map { |x| renderer.backend.get_pixel(x, y) }
  end
end

private def rp_layers(subject : CrymbleUI::Widget) : Array(CrymbleUI::Layer)
  layers = [] of CrymbleUI::Layer
  subject.each_layer_in_subtree { |layer| layers << layer }
  layers
end

describe "a layer-owning subtree, moved" do
  {% for kind in [:scroll_view, :virtual_matrix] %}
    {% for path in [:add_then_remove, :remove_then_add, :same_parent, :clear_and_readd] %}
      it "keeps its layers registered and paints as before ({{ kind.id }}, {{ path.id }})" do
        app, renderer, a, b, subject = rp_scene({{ kind }})
        rp_layers(subject).size.should be >= 2 # instrument: a subtree with layers besides the subject's own
        before = rp_pixels(renderer, subject)
        before.flatten.uniq.size.should be > 1 # instrument: it painted something
        target = b
        {% if path == :add_then_remove %}
          b.add_child(subject)
          a.remove_child(subject) # no longer a's child: a must not retire what b now holds
        {% elsif path == :remove_then_add %}
          a.remove_child(subject)
          b.add_child(subject)
        {% elsif path == :same_parent %}
          a.remove_child(subject)
          a.add_child(subject)
          target = a
        {% else %}
          a.clear_children
          a.add_child(subject)
          target = a
        {% end %}
        renderer.settle_rendering(app)
        subject.parent.should be(target)
        rp_layers(subject).each { |layer| {layer.id, layer.registered?}.should eq({layer.id, true}) }
        CrymbleUI::SurfaceCensus.strays.should be_empty
        rp_pixels(renderer, subject).should eq(before) # painted where it stands now, as it was
      end
    {% end %}
  {% end %}

  it "leaves no stray when a popup's opener leaves the tree and the rebuild cleans its overlay" do
    window = CrymbleUI::Window.new("RP", 300, 200)
    box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 200.0, height: 40.0, z_index: 10, id: "box")
    combo = CrymbleUI::ComboBox.new(["one", "two", "three"], id: "combo")
    box.add_child(combo)
    window.add_child(box)
    app = TestApp.new
    app.root_widget = window
    renderer = CrymbleUI::Testing::TestRenderer.new(300, 200)
    renderer.settle_rendering(app)
    click_on(app, combo)
    renderer.settle_rendering(app)
    window.overlays.size.should be > 0 # instrument: the popup is open
    popup_layers = [] of CrymbleUI::Layer
    window.overlays.each { |overlay| overlay.each_layer_in_subtree { |layer| popup_layers << layer } }
    popup_layers.should_not be_empty
    window.remove_child(box)
    app.rebuild
    renderer.settle_rendering(app)
    popup_layers.each do |layer| # the orphaned overlay's layers leave with it: released, not registered
      layer.backend.should be_nil
      layer.registered?.should be_false
    end
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# A CLOSED POPUP'S LAYERS LEAVE WITH IT. Window#remove_overlay is how every popup closes (a ComboBox collapse, a
# MultiComboBox collapse, a Menu's dropdown): the overlay is dropped, so its layers must be released and out of the
# registry at once - not held until the next rebuild's cleanup. And the census must flag a registered layer whose
# owner is detached (it pulls liveness from the tree, not from the registry).
private def rp_popup_layers(window : CrymbleUI::Window) : Array(CrymbleUI::Layer)
  layers = [] of CrymbleUI::Layer
  window.overlays.each { |overlay| overlay.each_layer_in_subtree { |layer| layers << layer } }
  layers
end

private def rp_window_with(child : CrymbleUI::Widget)
  window = CrymbleUI::Window.new("RP", 400, 300)
  window.add_child(child)
  app = TestApp.new
  app.root_widget = window
  renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  renderer.settle_rendering(app)
  {window, app, renderer}
end

describe "a popup closed with no rebuild" do
  {% for kind in [:combo, :multi_combo, :menu] %}
    it "releases its layers on every close and keeps none registered ({{ kind.id }}, 3 open/close cycles)" do
      {% if kind == :combo %}
        host = CrymbleUI::ComboBox.new(["one", "two", "three"], id: "host")
      {% elsif kind == :multi_combo %}
        host = CrymbleUI::MultiComboBox.new(["one", "two", "three"], Set(Int32).new, id: "host") { |_| }
      {% else %}
        host = CrymbleUI::MenuBar.new.tap do |bar|
          menu = CrymbleUI::Menu.new("File", id: "host_menu")
          menu.add_child(CrymbleUI::MenuItem.new("Open"))
          bar.add_child(menu)
        end
      {% end %}
      window, app, renderer = rp_window_with(host)
      closed = [] of CrymbleUI::Layer
      3.times do
        {% if kind == :menu %}
          click_on(app, app.find("host_menu").not_nil!)
        {% else %}
          host.expand
        {% end %}
        renderer.settle_rendering(app)
        opened = rp_popup_layers(window)
        opened.should_not be_empty # instrument: the popup is open, with a layer
        opened.each { |layer| layer.backend.should_not be_nil }
        {% if kind == :menu %}
          app.find("host_menu").not_nil!.as(CrymbleUI::Menu).close
        {% else %}
          host.collapse
        {% end %}
        renderer.settle_rendering(app)
        closed.concat(opened)
      end
      closed.each { |layer| {layer.id, layer.registered?, layer.backend.nil?}.should eq({layer.id, false, true}) }
      CrymbleUI::SurfaceCensus.strays.should be_empty
    end
  {% end %}

  it "CONTROL: the census flags a registered layer whose owner is detached" do
    owner = CrymbleUI::Button.new("detached") { } # in no tree
    layer = CrymbleUI::Layer.new("rp_detached", CrymbleUI::Rect.new(0.0, 0.0, 20.0, 20.0), owner_widget: owner)
    surface = CrymbleUI::Testing::TestRenderBackend.new(20, 20)
    layer.backend = surface
    layer.registered?.should be_true # instrument: registered (at construction)
    CrymbleUI::SurfaceCensus.strays.any?(&.same?(surface)).should be_true
    layer.unregister
    surface.dispose
  end

  it "releases the layers of a layer-owning title_bar_leading the panel replaces" do
    panel = CrymbleUI::WindowPanel.new("P", 10.0, 10.0, 300.0, 200.0, id: "rp_panel")
    first = CrymbleUI::LayerBox.new(x: 0.0, y: 0.0, width: 20.0, height: 16.0, z_index: 1, id: "rp_leading_1")
    panel.title_bar_leading = first
    window, app, renderer = rp_window_with(panel)
    old = first.layer.not_nil!
    old.backend.should_not be_nil # instrument: it painted
    panel.title_bar_leading = CrymbleUI::LayerBox.new(x: 0.0, y: 0.0, width: 20.0, height: 16.0, z_index: 1, id: "rp_leading_2")
    renderer.settle_rendering(app)
    {old.registered?, old.backend.nil?}.should eq({false, true})
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# A WIDGET THE NEW TREE KEEPS. An app whose build() returns a new Window around a memoized layer-owning widget: a second
# build_tree (production: CrymbleUI.run builds once, the WindowRenderer again) re-adds the kept widget to the new root
# while it still sits in the old root's list. The old root leaving must not take the kept widget's layers with it -
# a leave walks only into children whose parent is still the walker. The same across a rebuild, as a control.
private class RpKeepingApp < CrymbleUI::App
  getter kept : CrymbleUI::Widget

  def initialize(@kept : CrymbleUI::Widget)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("RP", 420, 170)
    box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 190.0, height: 140.0, z_index: 10, id: "box_a")
    box.add_child(@kept)
    window.add_child(box)
    window
  end
end

describe "a layer-owning widget the new tree keeps" do
  {% for kind in [:scroll_view, :virtual_matrix] %}
    {% for how in [:build_tree, :rebuild] %}
      it "keeps its layers registered and paints as before ({{ kind.id }}, {{ how.id }} again)" do
        app = RpKeepingApp.new(rp_subject({{ kind }}))
        app.build_tree
        renderer = CrymbleUI::Testing::TestRenderer.new(420, 170)
        renderer.settle_rendering(app)
        kept = app.kept
        before = rp_pixels(renderer, kept)
        before.flatten.uniq.size.should be > 1 # instrument: it painted
        {% if how == :build_tree %} app.build_tree {% else %} app.rebuild {% end %}
        renderer.settle_rendering(app)
        top = kept
        while up = top.parent
          top = up
        end
        top.should be(app.root) # instrument: the new tree holds it
        rp_layers(kept).each { |layer| {layer.id, layer.registered?}.should eq({layer.id, true}) }
        CrymbleUI::SurfaceCensus.strays.should be_empty
        rp_pixels(renderer, kept).should eq(before)
      end
    {% end %}
  {% end %}

  it "keeps the layers of a grandchild moved out before its ancestor leaves" do
    app, renderer, a, b, subject = rp_scene(:scroll_view)
    holder = CrymbleUI::VStack.new(id: "holder")
    a.remove_child(subject)
    holder.add_child(subject)
    a.add_child(holder)
    renderer.settle_rendering(app)
    before = rp_pixels(renderer, subject)
    b.add_child(subject) # moved out: holder lists it no more (add_child moves it)
    a.remove_child(holder) # the ancestor leaves: the grandchild is b's
    renderer.settle_rendering(app)
    subject.parent.should be(b)
    rp_layers(subject).each { |layer| {layer.id, layer.registered?}.should eq({layer.id, true}) }
    CrymbleUI::SurfaceCensus.strays.should be_empty
    rp_pixels(renderer, subject).should eq(before)
  end
end

# A WIDGET A REBUILD LEFT OUT IS DEAD. An app may keep a widget across builds (memoized) as long as every build includes
# it; one build that leaves it out disposes it with the old tree (its children and layers released). Re-adding that
# instance later must fail loudly, naming it - not come back empty.
private class RpSometimesApp < CrymbleUI::App
  getter kept : CrymbleUI::Widget
  property show = true

  def initialize(@kept : CrymbleUI::Widget)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("RP", 420, 170)
    box = CrymbleUI::LayerBox.new(x: 10.0, y: 10.0, width: 190.0, height: 140.0, z_index: 10, id: "box_a")
    box.add_child(@kept) if show
    window.add_child(box)
    window
  end
end

describe "a memoized widget a rebuild left out" do
  it "raises when a later build adds it again, naming it" do
    app = RpSometimesApp.new(rp_subject(:scroll_view))
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(420, 170)
    renderer.settle_rendering(app)
    app.show = false
    app.rebuild # left out: disposed with the old tree
    renderer.settle_rendering(app)
    app.show = true
    expect_raises(Exception, /rp_subject.*build a new instance or keep it in every build/) { app.rebuild }
    app.show = false
    app.rebuild # one that succeeds sweeps what the raised build made (its Window's layer)
  end

  it "CONTROL: kept in every build, it survives rebuilds whole" do
    app = RpSometimesApp.new(rp_subject(:scroll_view))
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(420, 170)
    renderer.settle_rendering(app)
    before = rp_pixels(renderer, app.kept)
    2.times do
      app.rebuild
      renderer.settle_rendering(app)
    end
    rp_pixels(renderer, app.kept).should eq(before)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

# A DESCENDANT OF A REMOVED WIDGET, ADDED ELSEWHERE. remove_child retires the layers of the whole subtree that leaves;
# whichever part of it comes back - the removed widget or any widget inside it - must come back registered and
# painting. The layer's own state says it left (out of the registry), so the add re-registers what it finds; nothing
# on the removed widget alone may decide it.
private def rp_wrapped_scene(kind : Symbol)
  app, renderer, a, b, subject = rp_scene(kind)
  direct = rp_pixels(renderer, subject) # as it paints straight in a box (a VStack lays a grid out otherwise)
  a.remove_child(subject)
  wrap = CrymbleUI::VStack.new(id: "rp_wrap")
  wrap.add_child(subject)
  a.add_child(wrap)
  renderer.settle_rendering(app)
  {app, renderer, a, b, subject, wrap, direct}
end

describe "a descendant re-added after its ancestor was removed" do
  {% for kind in [:scroll_view, :virtual_matrix] %}
    {% for what in [:descendant, :ancestor] %}
      it "{{ what == :ancestor ? "CONTROL: ".id : "".id }}comes back registered and painting ({{ kind.id }}, the {{ what.id }} re-added)" do
        app, renderer, a, b, subject, wrap, direct = rp_wrapped_scene({{ kind }})
        wrapped = rp_pixels(renderer, subject)
        wrapped.flatten.uniq.size.should be > 1 # instrument: it painted inside the wrapper
        direct.flatten.uniq.size.should be > 1  # instrument: and straight in the box (the oracle is no blank)
        # where it stands now: straight in box b (the descendant), or in the wrapper again (the ancestor)
        before = {{ what == :descendant ? "direct".id : "wrapped".id }}
        a.remove_child(wrap) # the ancestor leaves: the whole subtree's layers retire
        {% if what == :descendant %}
          b.add_child(subject)
        {% else %}
          b.add_child(wrap)
        {% end %}
        renderer.settle_rendering(app)
        rp_layers(subject).each { |layer| {layer.id, layer.registered?}.should eq({layer.id, true}) }
        CrymbleUI::SurfaceCensus.strays.should be_empty
        CrymbleUI::SurfaceCensus.retired_in_tree.should be_empty
        rp_pixels(renderer, subject).should eq(before)
      end
    {% end %}
  {% end %}

  it "CONTROL: the census names a layer out of the registry whose owner is in a live tree" do
    app, renderer, a, b, subject = rp_scene(:scroll_view)
    layer = subject.layer.not_nil!
    layer.unregister
    CrymbleUI::SurfaceCensus.retired_in_tree.any?(&.includes?(layer.id)).should be_true
    layer.register
    CrymbleUI::SurfaceCensus.retired_in_tree.should be_empty
  end
end

# A MENU REOPENED. A Menu keeps its items across opens (@menu_items) and adds the same instances to each new dropdown:
# closing a dropdown must leave them whole - a container keeps its children, a ScrollView its content - so the next
# open shows what the first did.
private class RpMenuBox < CrymbleUI::VStack # a custom container inside a menu
end

describe "a Menu closed and reopened" do
  it "keeps its items whole: children intact, layers registered, painted as on the first open (3 cycles)" do
    menu = CrymbleUI::Menu.new("File", id: "rp_menu")
    menu.add_child(CrymbleUI::MenuItem.new("Open"))
    box = RpMenuBox.new(id: "rp_menu_box")
    box.add_child(CrymbleUI::Button.new("In a box") { })
    menu.add_child(box)
    sv = CrymbleUI::ScrollView.new(max_height: 60.0, id: "rp_menu_sv")
    content = CrymbleUI::VStack.new
    6.times { |i| content.add_child(CrymbleUI::Button.new("Row #{i}") { }) }
    sv.set_content(content)
    menu.add_child(sv)
    bar = CrymbleUI::MenuBar.new
    bar.add_child(menu)
    window, app, renderer = rp_window_with(bar)
    first = nil
    3.times do |cycle|
      click_on(app, menu)
      renderer.settle_rendering(app)
      popup = window.overlays.first.not_nil!
      {cycle, box.children.size, sv.children.size}.should eq({cycle, 1, 1})
      rp_popup_layers(window).each { |layer| {cycle, layer.id, layer.registered?}.should eq({cycle, layer.id, true}) }
      shown = rp_pixels(renderer, popup)
      first ||= shown
      shown.should eq(first)
      menu.close
      renderer.settle_rendering(app)
    end
    first.not_nil!.flatten.uniq.size.should be > 1 # instrument: the dropdown painted
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end
end

describe "a memoized widget the second build_tree left out" do
  it "is dead too: a later rebuild that adds it again raises, naming it (the contract: a build's left-out is dead)" do
    app = RpSometimesApp.new(rp_subject(:scroll_view))
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(420, 170)
    renderer.settle_rendering(app)
    app.show = false
    app.build_tree # left out by a whole new tree
    renderer.settle_rendering(app)
    app.show = true
    expect_raises(Exception, /rp_subject.*build a new instance or keep it in every build/) { app.rebuild }
    app.show = false
    app.rebuild # one that succeeds sweeps what the raised build made (its Window's layer)
  end
end
