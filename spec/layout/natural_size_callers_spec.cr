require "../spec_helper"
require "../../src/crymble-ui"
require "../../src/testing/test_renderer"

# Containers that size themselves from their children's NATURAL size - a RecursiveGrid's columns, a LayerBox
# aligned without a size spec - ask each child unbounded. Their child here is a row holding a spacer, which fills
# whatever bounded width it is laid out in: asked at a bound, it would answer the bound, and the column or the box
# would become as wide as the grid or the window. Real apps through the headless harness (TestFont), geometry by
# viewport_bounds, real hit-tested clicks.

# A button's natural width - its text and padding - and its laid-out width, both on the layout grid (R1).
private def natural_width(button : CrymbleUI::Button) : Float64
  CrymbleUI::Layout.on_grid(CrymbleUI::Widget.measure_text(button.display_text, button.font_size).width + 2 * button.padding)
end

private def laid_out_width(widget : CrymbleUI::Widget) : Float64
  CrymbleUI::Layout.on_grid(widget.viewport_bounds.width)
end

private def row_with_spacer(id : String, first : CrymbleUI::Widget) : CrymbleUI::Widget
  row = CrymbleUI::HStack.new(id: id)
  row.add_child(first)
  row.add_child(CrymbleUI::Expanded.new) # a spacer
  row
end

private class NaturalGridApp < CrymbleUI::App
  getter clicks = 0

  def build : CrymbleUI::Widget
    window("G", 600, 300) do
      vstack(id: "nsc_holder") do
        recursive_grid(id: "nsc_grid", spacing: 4.0) do
          name = CrymbleUI::Text.new("Name", id: "nsc_name")
          [[row_with_spacer("nsc_cell", name), text("Alpha")],
           [text("B"), button("Beta", id: "nsc_beta") { @clicks += 1 }]]
        end
      end
    end
  end
end

private class NaturalLayerApp < CrymbleUI::App
  getter go = 0
  getter under = 0

  def build : CrymbleUI::Widget
    window("L", 600, 300) do
      vstack do
        button("U" * 40, id: "nsc_under") { @under += 1 }
      end
      aligned_layer(CrymbleUI::Alignment::TopLeft, id: "nsc_box") do
        hstack(id: "nsc_row", spacing: 0.0) do
          button("Go", id: "nsc_go") { @go += 1 }
          spacer
        end
      end
    end
  end
end

# An aligned box whose content changes after it was first laid out: the button's label grows.
private class GrowingLayerApp < CrymbleUI::App
  getter go = 0
  getter under = 0

  def build : CrymbleUI::Widget
    window("L", 600, 300) do
      vstack do
        button("U" * 40, id: "nsc_g_under") { @under += 1 }
      end
      aligned_layer(CrymbleUI::Alignment::TopLeft, id: "nsc_g_box") do
        button("Go", id: "nsc_g_go") { @go += 1 }
      end
    end
  end
end

# An aligned box holding a label wider than the window, and an empty aligned box with a background.
private class WideAndEmptyLayerApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("L", 600, 300) do
      aligned_layer(CrymbleUI::Alignment::TopRight, id: "nsc_wide_box") do
        text("W" * 200, id: "nsc_wide")
      end
      aligned_layer(CrymbleUI::Alignment::BottomRight, background_color: CrymbleUI::Color.new(200, 0, 0, 255),
        id: "nsc_empty_box") { }
    end
  end
end

private def settled(app : T, renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)) : T forall T
  app.build_tree
  renderer.settle_rendering(app)
  app
end

private def find(app : CrymbleUI::App, id : String) : CrymbleUI::Widget
  app.find(id) || raise "no widget #{id}"
end

describe "a container sizing itself from its children's natural size" do
  before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }

  it "makes a RecursiveGrid's columns as wide as their natural cells, not the grid's bound, not scaled" do
    app = settled(NaturalGridApp.new)
    cell = find(app, "nsc_cell").viewport_bounds
    name = find(app, "nsc_name").viewport_bounds
    beta = find(app, "nsc_beta").as(CrymbleUI::Button)
    grid = find(app, "nsc_grid").viewport_bounds
    holder = find(app, "nsc_holder").viewport_bounds

    # Column 0 is the row's natural width: its text, the spacer taking nothing ("Name" is wider than "B")
    cell.width.should eq(name.width)
    # Column 1 sits right after it and is the button's natural width ("Beta" + padding is wider than "Alpha")
    beta.viewport_bounds.x.should eq(cell.right + 4.0)
    laid_out_width(beta).should eq(natural_width(beta))
    # The grid is exactly its two natural columns, narrower than the bound it was offered
    grid.width.should eq(cell.width + 4.0 + beta.viewport_bounds.width)
    grid.width.should be < holder.width

    click_on(app, beta)
    app.clicks.should eq(1)
  end

  it "makes a LayerBox aligned without a size spec as wide as its content, not the window" do
    app = settled(NaturalLayerApp.new)
    box = find(app, "nsc_box").viewport_bounds
    go = find(app, "nsc_go").as(CrymbleUI::Button)
    under = find(app, "nsc_under").viewport_bounds

    # The box is its row's natural width: the button, the spacer taking nothing
    box.width.should eq(go.viewport_bounds.width)
    laid_out_width(go).should eq(natural_width(go))
    box.width.should be < 600.0

    click_on(app, go)
    app.go.should eq(1)

    # Right of the box, the button under it takes the click
    (under.right > box.right + 20.0).should be_true # coverage: the button under it reaches past the box
    click_at(app, box.right + 20.0, under.y + under.height / 2)
    app.under.should eq(1)
    app.go.should eq(1)
  end

  it "makes an aligned LayerBox follow its content when the content changes, a click landing on the new part" do
    renderer = CrymbleUI::Testing::TestRenderer.new(600, 300)
    app = settled(GrowingLayerApp.new, renderer)
    go = find(app, "nsc_g_go").as(CrymbleUI::Button)
    before = find(app, "nsc_g_box").viewport_bounds

    go.text = "Go" + " further" * 6
    renderer.settle_rendering(app)
    box = find(app, "nsc_g_box").viewport_bounds
    under = find(app, "nsc_g_under").viewport_bounds

    # The box is the grown button's natural width, not its first frame's
    laid_out_width(go).should eq(natural_width(go))
    box.width.should eq(go.viewport_bounds.width)
    (box.right > before.right + 20.0).should be_true # coverage: the label grew past the old box

    # Past the old box's right edge, the grown button takes the click, not the button under it
    (under.right > before.right + 20.0).should be_true # coverage: the button under it lies there too
    click_at(app, before.right + 20.0, go.viewport_bounds.y + go.viewport_bounds.height / 2)
    app.go.should eq(1)
    app.under.should eq(0)
  end

  it "keeps an aligned LayerBox whose content is wider than the window inside the window" do
    app = settled(WideAndEmptyLayerApp.new)
    box = find(app, "nsc_wide_box").viewport_bounds

    (CrymbleUI::Widget.measure_text("W" * 200, find(app, "nsc_wide").as(CrymbleUI::Text).font_size).width > 600.0)
      .should be_true # coverage: the label is wider than the window
    box.x.should eq(0.0)
    box.width.should eq(600.0)
  end

  it "makes an empty aligned LayerBox 0 x 0 at its corner, as a box without a size has no content extent" do
    app = settled(WideAndEmptyLayerApp.new)
    box = find(app, "nsc_empty_box").viewport_bounds

    box.width.should eq(0.0)
    box.height.should eq(0.0)
    box.x.should eq(600.0)
    box.y.should eq(300.0)
  end
end
