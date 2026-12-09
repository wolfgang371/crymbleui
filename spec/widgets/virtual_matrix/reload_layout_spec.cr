require "../../spec_helper"
require "../../support/matrix_damage_support"

# A matrix whose adapter reloads (invalidate_all!) serves the new data from its flush - the cells, the extents, the
# sticky chrome. A size query of it reads what its answer stands on - its line counts, not every change of its lines
# - so a reload that keeps the counts tells no layout: the rebuild that shows it lays the matrix out once, and no band
# or bar repaints for a second layout. Its panel asks it for its floor (min_intrinsic_height / _width read the line
# counts), as an app's panel does: a matrix expanded in a column.

# A matrix counting the layouts of every instance (a rebuild makes a new one)
class ReloadLayoutMatrix < Vmd::Matrix
  class_property layouts = 0

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    ReloadLayoutMatrix.layouts += 1
    super
  end
end

class ReloadLayoutApp < CrymbleUI::App
  getter adapter = Vmd::Adapter.new(200, 12, sticky: 1)

  def build : CrymbleUI::Widget
    window = CrymbleUI::Window.new("Reload", Vmd::W, Vmd::H)
    panel = CrymbleUI::WindowPanel.new("Grid", 10.0, 10.0, 420.0, 380.0, id: "grid")
    column = CrymbleUI::VStack.new(spacing: 5.0)
    column.add_child(CrymbleUI::Text.new("Perspective"))
    column.add_child(CrymbleUI::Expanded.new.tap(&.add_child(ReloadLayoutMatrix.new(@adapter, id: "m"))))
    panel.add_child(column)
    window.add_child(panel)
    window
  end

  def matrix : ReloadLayoutMatrix
    find("m").not_nil!.as(ReloadLayoutMatrix)
  end
end

# The layers of the matrix's chrome - its three sticky bands and its scrollbars: how often they rendered over `frames`
private def rl_chrome_renders(app : ReloadLayoutApp, renderer : CrymbleUI::Testing::TestRenderer, frames : Int32) : Int32
  sv = app.matrix.content_scroll_view.not_nil!
  ids = [sv.sticky_row_layer, sv.sticky_col_layer, sv.sticky_corner_layer, sv.scrollbar_layer].compact.map(&.id)
  ids.size.should eq(4) # the instrument: every chrome layer exists
  count = 0
  frames.times do
    CrymbleUI::LayerRenderer.reset_frame_counters
    renderer.render_frame(app)
    count += CrymbleUI::LayerRenderer.rendered_layer_ids.count { |id| ids.includes?(id) }
  end
  count
end

private def rl_settled : {ReloadLayoutApp, CrymbleUI::Testing::TestRenderer}
  app = ReloadLayoutApp.new
  app.build_tree
  renderer = CrymbleUI::Testing::TestRenderer.new(Vmd::W, Vmd::H)
  renderer.settle_rendering(app)
  {app, renderer}
end

# A model change shown as an app shows it: announced, then a rebuild (a new tree, the matrix's state carried over)
private def rl_reload(app : ReloadLayoutApp) : Nil
  app.adapter.seed += 1 # every cell another colour
  app.adapter.invalidate_all!
  app.request_rebuild
end

describe "a matrix whose adapter reloads with the same line counts" do
  it "is laid out once, by the rebuild" do
    app, renderer = rl_settled
    ReloadLayoutMatrix.layouts = 0
    rl_reload(app)
    rl_chrome_renders(app, renderer, 4)
    ReloadLayoutMatrix.layouts.should eq(1)
  end

  it "repaints its bands for their new cells, and nothing more" do
    app, renderer = rl_settled
    rl_reload(app)
    rl_chrome_renders(app, renderer, 4).should eq(4)
  end
end

describe "a matrix laid out again with nothing changed" do
  it "repaints no band or bar" do
    app, renderer = rl_settled
    app.matrix.mark_needs_layout
    rl_chrome_renders(app, renderer, 3).should eq(0)
  end
end
