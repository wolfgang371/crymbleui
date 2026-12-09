require "../spec_helper"
require "../../src/widgets/virtual_matrix"
require "../../src/widgets/combo_box"
require "../../src/widgets/text_input"
require "../../src/testing/test_renderer"
require "../../src/rendering/layer_renderer"
require "../../src/input/focus_cycler"

# A rebuild (new instances) while a proxy-focused ComboBox cell's list is open: the old matrix leaves, its cell with
# it, and the open list with the cell (PopupHost#release_own). The keyboard was on the list's filter field: it is
# left neither there nor on any widget of the old tree - the old grid, the focus scope the box left, is no longer
# in the tree, so nobody holds it - and the next Tab enters the panel in front, at the live matrix.
class T027ComboAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  def row_count : Int32
    3
  end

  def col_count : Int32
    2
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    if col == 1
      CrymbleUI::ComboBox.new(items: ["Apple", "Banana", "Cherry"], selected: 0, id: "combo_#{row}_#{col}")
    else
      CrymbleUI::TextInput.new(value: "R#{row}C#{col}", id: "cell_#{row}_#{col}", mode: CrymbleUI::TextInputMode::QuickEntry)
    end
  end
end

# DSL app (reconciles: build() makes NEW instances every call), matching embrace structure.
class T027ComboApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("T027", 600, 400) do
      window_panel("Panel", 0.0, 0.0, 580.0, 380.0, id: "panel") do
        widget(CrymbleUI::VirtualMatrix.new(T027ComboAdapter.new, id: "combo_matrix"))
      end
    end
  end
end

describe "a rebuild that leaves an open combo cell's box out" do
  it "hands the keyboard to the panel in front - not the closed list's field, nor the old matrix: the live matrix" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 400)
    app = T027ComboApp.new
    app.build_tree
    renderer.render_frame(app)

    matrix = app.find("combo_matrix").not_nil!.as(CrymbleUI::VirtualMatrix)
    fm = CrymbleUI::Widget.focus_manager
    fm.focus(matrix)
    fm.handle_key_down(SF::Keyboard::Key::Right, false, false) # proxy-focus the combo column
    renderer.render_frame(app)
    fm.handle_key_down(SF::Keyboard::Key::Enter, false, false) # open the popup
    renderer.render_frame(app)

    combo = matrix.active_cells[{0, 1}]?.try(&.as(CrymbleUI::ComboBox))
    combo.should_not be_nil
    combo.not_nil!.popup_open?.should be_true

    # The crux: force a reconcile (NEW instances) WHILE the popup is open. The old combo is
    # orphaned (its find_window is no longer the live window), exactly the teardown setup.
    app.rebuild
    renderer.render_frame(app)

    new_matrix = app.find("combo_matrix").not_nil!.as(CrymbleUI::VirtualMatrix)
    live_window = new_matrix.find_window.not_nil!

    # The list closed with the old cell; the old grid it left is gone, and the grid was in a panel: the panel in front
    # takes the keyboard (the rule for a cut chain), at the next frame - back at the live matrix
    open_lists = live_window.overlays.compact_map(&.as?(CrymbleUI::ComboBoxPopup))
    open_lists.should be_empty
    renderer.render_frame(app)
    fm.focused_widget.should be(new_matrix)
  end
end
