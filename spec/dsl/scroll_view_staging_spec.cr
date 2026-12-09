require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"
require "../../src/testing/gui_test_helpers"
require "../../src/testing/driver"

include CrymbleUI::Testing::GUITestHelpers

# THE DSL's scroll_view BUILDS ITS BLOCK INTO A STAGING STACK, never into the scroll view: one child becomes the
# content, several become the content inside a stack by direction, Direction::Both keeps the first. Every child shows
# and answers, a big list builds with layout marks linear in its size, and what the block reads while it builds (the
# window, the panel for shortcuts) is unchanged.
private class SvsApp < CrymbleUI::App
  property n = 3
  property dir = CrymbleUI::ScrollDirection::Vertical
  getter clicks = [] of Int32

  def build : CrymbleUI::Widget
    window("SVS", 600, 400) do
      scroll_view(id: "svs_sv", direction: dir, max_height: 300.0, max_width: 580.0) do
        n.times { |i| button("B#{i}", id: "svs_b#{i}") { @clicks << i } }
      end
    end
  end
end

private def svs_start(app : SvsApp)
  app.build_tree
  r = CrymbleUI::Testing::TestRenderer.new(600, 400)
  r.settle_rendering(app)
  r
end

describe "a DSL scroll_view's children" do
  {% for c in [{:Vertical, 3}, {:Horizontal, 3}, {:Vertical, 2}, {:Vertical, 5}, {:Horizontal, 4}, {:Vertical, 1}] %}
    # A control (HEAD's builder wraps them too)
    it "shows and answers every child, stacked ({{ c[1] }} children, {{ c[0].id }})" do
      app = SvsApp.new
      app.n = {{ c[1] }}
      app.dir = CrymbleUI::ScrollDirection::{{ c[0].id }}
      r = svs_start(app)
      buttons = (0...{{ c[1] }}).map { |i| app.find("svs_b#{i}").not_nil! }
      buttons.each { |b| assert_rendered(b) }
      along = buttons.map { |b| {{ c[0] == :Horizontal ? "b.absolute_bounds.x".id : "b.absolute_bounds.y".id }} }
      along.should eq(along.sort) # stacked in order
      buttons.each { |b| click_on(app, b); r.settle_rendering(app) }
      app.clicks.should eq((0...{{ c[1] }}).to_a)
    end
  {% end %}

  # RED on HEAD: Direction::Both makes the first child the content and leaves the others listed in the scroll view
  # (never laid out); now they leave
  it "keeps only the first child for Direction::Both" do
    app = SvsApp.new
    app.dir = CrymbleUI::ScrollDirection::Both
    r = svs_start(app)
    sv = app.find("svs_sv").not_nil!
    sv.children.map(&.id).should eq(["svs_b0"])
    assert_rendered(app.find("svs_b0").not_nil!)
    CrymbleUI::SurfaceCensus.strays.should be_empty
  end

  # RED on HEAD: the block adds every child to the scroll view (each add marks it and its ancestors), then each is
  # moved into a wrapper - several marks per child. Built into a detached stage, each add marks the stage alone: N + a
  # few. (Spiked: 2003 staged; HEAD's path about 10,000.) CODE-phase mutation: the builder back on the scroll view
  it "builds 2000 children with layout marks linear in their number, in build_tree and in a rebuild" do
    app = SvsApp.new
    app.n = 2000
    CrymbleUI::Widget::Counters.layout_marks = 0_u64
    app.build_tree
    CrymbleUI::Widget::Counters.layout_marks.should be <= 2000 + 16
    r = CrymbleUI::Testing::TestRenderer.new(600, 400)
    r.settle_rendering(app)
    CrymbleUI::Widget::Counters.layout_marks = 0_u64
    app.rebuild
    CrymbleUI::Widget::Counters.layout_marks.should be <= 2000 + 16
  end
end

# What the block's widgets read while they build: the window and the panel they are in (shortcuts are the panel's)
private class SvsPanelApp < CrymbleUI::App
  getter log = [] of String

  def build : CrymbleUI::Widget
    window("SVP", 700, 500) do
      window_panel("P", 20.0, 20.0, 500.0, 420.0, id: "svs_panel") do
        scroll_view(id: "svs_psv", max_height: 380.0) do
          combo_box(items: ["one", "two", "three"], selected: 0, width: 160.0, id: "svs_combo") { |_, _| }
          menubar(id: "svs_bar") do
            menu("File", id: "svs_menu") do
              menu_item("Open", id: "svs_open") { @log << "open" }
            end
          end
          text_input(id: "svs_text") { }
          button("K", shortcut: "Ctrl+K", id: "svs_k") { @log << "k" }
        end
      end
    end
  end
end

describe "widgets built inside a DSL scroll_view" do
  # A control (HEAD builds the block into the scroll view; the stage takes its place on the builder's container
  # stack, so the window and the panel are found the same)
  it "behave as before: a combo box opens, a menu opens, the panel's shortcut fires" do
    ui = CrymbleUI::Testing::Driver.new(SvsPanelApp.new, 700, 500)
    click_on(ui.app, ui.find("svs_combo")) # through App: a ComboBox opens on the release
    ui.settle
    ui.find("svs_combo").as(CrymbleUI::ComboBox).popup_open?.should be_true
    ui.press "Escape"
    ui.click "svs_menu"
    ui.find("svs_menu").as(CrymbleUI::Menu).open?.should be_true
    ui.press "Escape"
    ui.type "svs_text", "k"
    ui.press "Ctrl+K"
    ui.app.as(SvsPanelApp).log.should eq(["k"])
  end
end
