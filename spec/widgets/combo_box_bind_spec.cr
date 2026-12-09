require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/widgets/combo_box"
require "../../src/widgets/window"
require "../../src/layout/vstack"
require "../../src/testing/driver"

# Two-way Source binding: a caller-owned Source(Int32) handed to a ComboBox via bind: becomes its
# selected-INDEX cell — a pick writes the Source directly (no callback, no rebuild), and every combo
# reading the same Source updates. Index-only, non-editable (editable free-text can't round-trip an
# Int32). Mirrors checkbox_bind_spec / text_input_bind_spec.

private ITEMS = ["Alpha", "Bravo", "Charlie"]

private class OneBindApp < CrymbleUI::App
  getter src : CrymbleUI::Source(Int32)

  def initialize(@src : CrymbleUI::Source(Int32))
    super()
  end

  def build : CrymbleUI::Widget
    window("Bind", 400, 300) do
      combo_box(items: ITEMS, bind: @src, id: "a")
    end
  end
end

private class TwoBindApp < CrymbleUI::App
  getter src : CrymbleUI::Source(Int32)

  def initialize(@src : CrymbleUI::Source(Int32))
    super()
  end

  def build : CrymbleUI::Widget
    window("Bind2", 400, 300) do
      vstack do
        combo_box(items: ITEMS, bind: @src, id: "a")
        combo_box(items: ITEMS, bind: @src, id: "b")
      end
    end
  end
end

describe "ComboBox two-way Source binding (bind:)" do
  it "writes the picked index back to the bound Source with no callback and no rebuild" do
    src = CrymbleUI::Source(Int32).new(0)
    combo = CrymbleUI::ComboBox.new(ITEMS, bind: src)
    CrymbleUI::App.reset_rebuild_count
    combo.select_and_close(2, ITEMS[2])

    src.get.should eq(2)                      # write-back through the shared cell
    CrymbleUI::App.rebuild_count.should eq(0) # no full rebuild
  end

  it "shares the cell — a second combo bound to the same Source reflects the pick and re-renders" do
    src = CrymbleUI::Source(Int32).new(0)
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = TwoBindApp.new(src)
    app.build_tree
    renderer.settle_rendering(app) # both render → both pull-nodes subscribe to `src`

    a = app.find("a").not_nil!.as(CrymbleUI::ComboBox)
    b = app.find("b").not_nil!.as(CrymbleUI::ComboBox)
    before = b.primitives_version

    a.select_and_close(1, ITEMS[1]) # src.set(1) — an external write from b's point of view

    b.selected_index.should eq(1)           # shared cell: b reads the same Source
    b.primitives_version.should be > before # b re-rendered (its node was a dependent of `src`)
  end

  it "survives a structural rebuild — the reconciled combo keeps the index and still writes the Source" do
    src = CrymbleUI::Source(Int32).new(0)
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = OneBindApp.new(src)
    app.build_tree
    renderer.settle_rendering(app)

    app.find("a").not_nil!.as(CrymbleUI::ComboBox).select_and_close(2, ITEMS[2])
    src.get.should eq(2)

    app.rebuild # build() re-runs → the NEW ComboBox adopts the SAME src (it was passed again)

    reconciled = app.find("a").not_nil!.as(CrymbleUI::ComboBox)
    reconciled.selected_index.should eq(2) # index persisted (adopted, not reseeded to 0)
    reconciled.select_and_close(1, ITEMS[1])
    src.get.should eq(1) # the new instance still writes the same Source
  end

  it "still fires on_select on a bound pick (side-effect + write-back both happen)" do
    src = CrymbleUI::Source(Int32).new(0)
    picks = [] of Int32
    combo = CrymbleUI::ComboBox.new(ITEMS, on_select: ->(i : Int32, _v : String) { picks << i; nil }, bind: src)
    combo.select_and_close(1, ITEMS[1])

    src.get.should eq(1) # write-back
    picks.should eq([1]) # side-effect callback still fired
  end

  it "renders safely when the bound Source holds an out-of-range index (no IndexError, blank display)" do
    src = CrymbleUI::Source(Int32).new(99) # out of range for a 3-item combo (adopted AS-IS, not clamped)
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    app = OneBindApp.new(src)
    app.build_tree
    renderer.settle_rendering(app) # to_primitives runs; must not raise

    app.find("a").not_nil!.as(CrymbleUI::ComboBox).selected_value.should be_nil # out-of-range → blank
  end

  it "rejects bind: together with allow_custom: or a non-default selected: (index-only)" do
    src = CrymbleUI::Source(Int32).new(0)
    expect_raises(ArgumentError, /index-only/) do
      CrymbleUI::ComboBox.new(ITEMS, allow_custom: true, bind: src)
    end
    expect_raises(ArgumentError, /index-only/) do
      CrymbleUI::ComboBox.new(ITEMS, selected: 1, bind: src)
    end
  end
end

# A rebuild that REBINDS the combo to another row's cell, or drops bind:, through the app as a user acts.
# A reconciled field that holds a caller's cell is never carried: the current build's cell, or its build value,
# wins (docs/REACTIVITY.md, bind:).
private class RebindApp < CrymbleUI::App
  getter rows : Array(CrymbleUI::Source(Int32))
  property row = 0
  property bound = true

  def initialize(@rows)
    super()
  end

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Rebind", 400, 300)
    stack = CrymbleUI::VStack.new
    stack.add_child(@bound ? CrymbleUI::ComboBox.new(ITEMS, bind: @rows[@row], id: "rb") : CrymbleUI::ComboBox.new(ITEMS, id: "rb"))
    window.add_child(stack)
    window
  end
end

private def rb_rebuild(driver) : Nil
  driver.app.request_rebuild
  driver.settle
end

private def rb_open(driver) : CrymbleUI::ComboBox
  combo = driver.find("rb").as(CrymbleUI::ComboBox)
  click_on(driver.app, combo)
  driver.settle
  combo
end

private def rb_pick(driver, combo : CrymbleUI::ComboBox, index : Int32) : Nil
  click_on(driver.app, combo.current_popup.not_nil!.item_widgets[index])
  driver.settle
end

describe "ComboBox bind: across a rebuild that rebinds it" do
  it "writes a pick into the row it is bound to now, when both rows held the same value" do
    a, b = CrymbleUI::Source(Int32).new(0), CrymbleUI::Source(Int32).new(0)
    app = RebindApp.new([a, b])
    driver = CrymbleUI::Testing::Driver.new(app, 400, 300)
    app.row = 1
    rb_rebuild(driver)
    rb_pick(driver, rb_open(driver), 2)
    {a.get, b.get}.should eq({0, 2}) # it wrote into the old row's cell
  end

  it "writes into the new row when the rebind happens while the list is open" do
    a, b = CrymbleUI::Source(Int32).new(0), CrymbleUI::Source(Int32).new(0)
    app = RebindApp.new([a, b])
    driver = CrymbleUI::Testing::Driver.new(app, 400, 300)
    combo = rb_open(driver)
    app.row = 1
    rb_rebuild(driver)
    rb_pick(driver, driver.find("rb").as(CrymbleUI::ComboBox), 2)
    {a.get, b.get}.should eq({0, 2})
  end

  it "DECISION: a combo whose app drops bind: starts from its build value, and leaves the old cell alone" do
    a = CrymbleUI::Source(Int32).new(0)
    app = RebindApp.new([a])
    driver = CrymbleUI::Testing::Driver.new(app, 400, 300)
    rb_pick(driver, rb_open(driver), 2)
    a.get.should eq(2) # instrument: the bound pick landed

    app.bound = false
    rb_rebuild(driver)
    driver.find("rb").as(CrymbleUI::ComboBox).selected_value.should eq(ITEMS[0]) # its own build value
    rb_pick(driver, rb_open(driver), 1)
    a.get.should eq(2) # the app let go of that cell
  end

  it "writes the new row when the rows held different values (control)" do
    a, b = CrymbleUI::Source(Int32).new(0), CrymbleUI::Source(Int32).new(1)
    app = RebindApp.new([a, b])
    driver = CrymbleUI::Testing::Driver.new(app, 400, 300)
    app.row = 1
    rb_rebuild(driver)
    rb_pick(driver, rb_open(driver), 2)
    {a.get, b.get}.should eq({0, 2})
  end

  it "keeps an unbound combo's pick across a rebuild (control)" do
    app = RebindApp.new([CrymbleUI::Source(Int32).new(0)])
    app.bound = false
    driver = CrymbleUI::Testing::Driver.new(app, 400, 300)
    rb_pick(driver, rb_open(driver), 2)
    rb_rebuild(driver)
    driver.find("rb").as(CrymbleUI::ComboBox).selected_value.should eq(ITEMS[2])
  end
end
