require "../spec_helper"
require "../../src/testing/test_renderer"
require "../../src/testing/driver"

# The fixtures of the hover-follows-the-pointer specs: an app whose hover callback records what a user would see - the
# hovered widget's id, or the grid cell at the pointer (`point_to_cell` at the pointer, as an app's status bar reads
# it) - and the painted truth to compare it with: the cell whose widget shows under the pointer.
module HoverFollow
  alias K = CrymbleUI::Testing::Keys

  # 500 x 40 cells "r<row>c<col>", no headers
  class Cells
    include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

    property rows = 500

    def row_count : Int32
      @rows
    end

    def col_count : Int32
      40
    end

    def cell_read(row : Int32, col : Int32) : String
      "r#{row}c#{col}"
    end

    def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
      CrymbleUI::Text.new(cell_read(row, col))
    end
  end

  # What the hover callback saw, one entry per call
  module Recording
    getter seen = [] of String

    def calls : Int32
      @seen.size
    end

    def record_hover : Nil
      @seen << (hovered_widget.try do |w|
        if w.is_a?(CrymbleUI::VirtualMatrix)
          cell = (at = @last_mouse_position) && w.point_to_cell(at)
          cell ? "#{w.id}:r#{cell[0]}c#{cell[1]}" : "#{w.id}:-"
        else
          w.id
        end
      end || "nil")
    end
  end

  # A window filled by one grid; the callback also records the scroll the grid paints at that moment
  class GridApp < CrymbleUI::App
    include Recording
    getter cells = Cells.new
    getter scrolls_seen = [] of CrymbleUI::Vec2
    @grid : CrymbleUI::VirtualMatrix? = nil

    def build : CrymbleUI::Widget
      on_hover_change do
        record_hover
        @grid.try { |g| @scrolls_seen << g.painted_scroll }
      end
      w = CrymbleUI::Window.new("grid", 600, 400)
      grid = CrymbleUI::VirtualMatrix.new(@cells, id: "grid")
      @grid = grid
      w.add_child(grid)
      w
    end
  end

  # A menu bar, then a ScrollView of 60 buttons, a combo box and a grid side by side, and a WindowPanel over them
  class MixApp < CrymbleUI::App
    include Recording

    def build : CrymbleUI::Widget
      on_hover_change { record_hover }
      w = CrymbleUI::Window.new("mix", 1000, 700)
      bar = CrymbleUI::MenuBar.new
      menu = CrymbleUI::Menu.new("File", id: "file")
      3.times { |i| menu.add_child(CrymbleUI::MenuItem.new("Item#{i}", id: "mi#{i}") { }) }
      bar.add_child(menu)
      w.add_child(bar)
      sv = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Vertical, max_height: 400.0, max_width: 200.0, id: "sv")
      col = CrymbleUI::VStack.new(spacing: 2.0, id: "col")
      60.times { |i| col.add_child(CrymbleUI::Button.new("b#{i}", id: "b#{i}")) }
      sv.add_child(col)
      row = CrymbleUI::HStack.new(spacing: 10.0, id: "row")
      row.add_child(sv)
      row.add_child(CrymbleUI::ComboBox.new((0..20).map { |i| "opt#{i}" }, id: "combo", width: 150.0))
      row.add_child(CrymbleUI::VirtualMatrix.new(Cells.new, id: "grid"))
      w.add_child(row)
      panel = CrymbleUI::WindowPanel.new("P", x: 600.0, y: 450.0, width: 300.0, height: 200.0, id: "pnl")
      panel.add_child(CrymbleUI::Button.new("inpanel", id: "inpanel"))
      w.add_child(panel)
      w
    end
  end

  def self.driver(app : CrymbleUI::App, width : Int32, height : Int32) : CrymbleUI::Testing::Driver
    CrymbleUI::Testing::Driver.new(app, width, height)
  end

  # Frames run as the loop runs them: while it would render one (at most 20); returns how many
  def self.frames_until_idle(d : CrymbleUI::Testing::Driver, app : CrymbleUI::App) : Int32
    frames = 0
    while frames < 20 && d.renderer.loop_would_render?(app)
      d.renderer.render_frame(app)
      frames += 1
    end
    frames
  end

  def self.center(widget : CrymbleUI::Widget) : {Int32, Int32}
    c = widget.viewport_bounds.center
    {c.x.to_i, c.y.to_i}
  end

  # The cell whose widget shows under `at` (window space), as the grid's id and the cell's text: what is painted there
  def self.painted_cell(grid : CrymbleUI::VirtualMatrix, at : CrymbleUI::Vec2) : String
    shown = grid.children.select { |c| c.is_a?(CrymbleUI::Text) && c.viewport_bounds.contains_point(at) }
    raise "no single cell widget shows at #{at}: #{shown.size}" unless shown.size == 1
    "#{grid.id}:#{shown.first.as(CrymbleUI::Text).text}"
  end

  # The id of the widget a press at `at` reaches in the tree that lives now, or "nil"
  def self.under(app : CrymbleUI::App, at : CrymbleUI::Vec2) : String
    app.widget_at(at).try(&.id) || "nil"
  end
end
