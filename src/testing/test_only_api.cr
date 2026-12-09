require "../core/types"
require "../core/layer"
require "../widgets/popup"
require "../widgets/window_panel"
require "../widgets/virtual_matrix"

# THE API ONLY SPECS CALL - the production classes keep no method nothing in production calls (elegance plan, step
# 2). What specs of both repos use as a probe or an oracle is reopened here, beside the instruments; what one spec
# file alone uses lives in that file or its support. Loaded by test_renderer.cr.
module CrymbleUI
  struct Color
    # Spec oracles: plain colours, and a brightness step in HSV value (the focus-flash specs' expected colour)
    def self.red : Color
      Color.new(255, 0, 0)
    end

    def self.green : Color
      Color.new(0, 255, 0)
    end

    def self.blue : Color
      Color.new(0, 0, 255)
    end

    def add_brightness(amount : Float64) : Color
      hsv = to_hsv
      Color.from_hsv(hsv[:h], hsv[:s], (hsv[:v] + amount).clamp(0.0, 1.0), hsv[:a])
    end
  end

  class Layer
    # The registry's size (the lifecycle specs: what a release or a rebuild leaves registered)
    def self.registry_size : Int32
      @@all_layers.size
    end

    # An arbitrary buffer origin, to exercise the reader / clamp in isolation (production never sets one)
    def set_buffer_origin_for_test(value : Vec2)
      write_buffer_origin(value)
    end
  end

  # One spec reads these two, but a class method reopened in a spec file is what spec_override_lint_spec refuses
  # (it cannot tell a new one from a replaced one), so they live here
  class Popup
    def self.registry_size : Int32
      @@all_popups.size
    end
  end

  class WindowPanel
    def self.registry_size : Int32
      @@all_panels.size
    end
  end

  class VirtualMatrix
    # The rows and columns the last visibility pass took
    def visible_cell_indices : NamedTuple(rows: Array(Int32), cols: Array(Int32))
      {rows: @visible_rows, cols: @visible_cols}
    end

    def active_cell_count : Int32
      @active_cells.size
    end

    # Where a cell's box is painted, in the matrix's absolute space, asked of the placed cells (painted_rect, the
    # cell rect without the gap). Raises for a cell nothing of which is painted.
    def cell_screen_position(row : Int32, col : Int32) : Vec2
      rect = painted_rect(get_bounding_box({row, col}), pitch: false) ||
             raise "cell (#{row}, #{col}) is not painted - nothing of it is on screen"
      absolute_bounds.position + rect.position
    end
  end
end
