require "../spec_helper"
require "../../src/widgets/combo_box_item"

# A runtime write to what a widget's measure reads re-lays the widget out: a longer label widens it (its text was
# clipped at the old width), a label with another line count changes its height - for every label widget, whatever
# property the label is - and a tree node expanded by its setter shows its children. A write that changes nothing
# costs no layout.
private class LabelApp < CrymbleUI::App
  getter widget : CrymbleUI::Widget

  def initialize(@widget)
    super()
  end

  def build : CrymbleUI::Widget
    window("Labels", 1000, 300) { vstack { hstack { widget(@widget) } } }
  end
end

private def tree_node : CrymbleUI::TreeNode
  node = CrymbleUI::TreeNode.new("node")
  3.times { |i| node.add_child(CrymbleUI::Text.new("child #{i}")) }
  node
end

# {name, the widget, its label write, which extent the label drives}
private def cases
  [
    {"TreeNode#expanded", tree_node, ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::TreeNode).expanded = s.size > 4 }, :height},
    {"Text#text", CrymbleUI::Text.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Text).text = s }, :width},
    {"Button#text", CrymbleUI::Button.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Button).text = s }, :width},
    {"Button#shortcut", CrymbleUI::Button.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Button).shortcut = "Ctrl+Shift+#{s.size % 10}" }, :width},
    {"Checkbox#text", CrymbleUI::Checkbox.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Checkbox).text = s }, :width},
    {"Menu#label_text", CrymbleUI::Menu.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::Menu).label_text = s }, :width},
    {"MenuItem#label_text", CrymbleUI::MenuItem.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::MenuItem).label_text = s }, :width},
    {"MenuItem#shortcut", CrymbleUI::MenuItem.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::MenuItem).shortcut = "Ctrl+Shift+#{s.size % 10}" }, :width},
    {"ComboBoxItem#label_text", CrymbleUI::ComboBoxItem.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::ComboBoxItem).label_text = s }, :width},
    {"StatusBar#text", CrymbleUI::StatusBar.new("ab"), ->(w : CrymbleUI::Widget, s : String) { w.as(CrymbleUI::StatusBar).text = s.gsub(' ', '\n') }, :height},
  ]
end

private def extent(w : CrymbleUI::Widget, axis : Symbol) : Float64
  CrymbleUI::Layout.on_grid(axis == :width ? w.bounds.width : w.bounds.height)
end

# What the widget asks for now, against the constraints its parent gave it - on the layout grid, as its bounds are.
# Its parent is a row: a fixed child of it is measured and laid out unbounded along the row, at most the row's
# height across.
private def natural(w : CrymbleUI::Widget, axis : Symbol) : Float64
  size = w.measure(CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, 300.0)))
  CrymbleUI::Layout.on_grid(axis == :width ? size.width : size.height)
end

describe "a label write" do
  it "re-lays the widget out to what its measure now asks for" do
    stale = [] of String
    cases.each do |name, widget, write, axis|
      renderer = CrymbleUI::Testing::TestRenderer.new(1000, 300)
      app = LabelApp.new(widget)
      app.build_tree
      renderer.settle_rendering(app)
      before = extent(widget, axis)
      write.call(widget, "a much longer label than before")
      renderer.settle_rendering(app)
      natural(widget, axis).should be > before # the instrument: the write changes what measure asks for
      stale << "#{name}: #{extent(widget, axis)} laid out, #{natural(widget, axis)} measured" unless extent(widget, axis) == natural(widget, axis)
    end
    stale.should eq([] of String)
  end

  it "that changes nothing costs no layout" do
    cases.each do |name, widget, write, axis|
      renderer = CrymbleUI::Testing::TestRenderer.new(1000, 300)
      app = LabelApp.new(widget)
      app.build_tree
      write.call(widget, "same")
      renderer.settle_rendering(app)
      layouts = CrymbleUI::Widget::Counters.full_layouts
      write.call(widget, "same")
      renderer.settle_rendering(app)
      (CrymbleUI::Widget::Counters.full_layouts - layouts).should eq(0), "#{name}: an unchanged write re-laid out"
    end
    # a property that always fed layout, too: writing the padding it has
    text = CrymbleUI::Text.new("ab", padding: 4.0)
    renderer = CrymbleUI::Testing::TestRenderer.new(1000, 300)
    app = LabelApp.new(text)
    app.build_tree
    renderer.settle_rendering(app)
    layouts = CrymbleUI::Widget::Counters.full_layouts
    text.padding = 4.0
    renderer.settle_rendering(app)
    (CrymbleUI::Widget::Counters.full_layouts - layouts).should eq(0), "Text#padding: an unchanged write re-laid out"
  end
end
