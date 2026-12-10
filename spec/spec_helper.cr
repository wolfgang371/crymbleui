require "spec"
require "../src/core/types"
require "../src/core/theme"
require "../src/core/widget"
require "../src/core/app"
require "../src/core/scheduler"
require "../src/core/font_sizing"
require "../src/widgets/text"
require "../src/widgets/button"
require "../src/widgets/scroll_view"
require "../src/widgets/window_panel"
require "../src/widgets/popup"
require "../src/layout/vstack"
require "../src/layout/hstack"
require "../src/testing/test_font"
require "../src/testing/test_clipboard"
require "../src/testing/gui_test_helpers"
require "../src/testing/test_renderer"
require "../src/testing/x87_leak"
require "../src/testing/x87_spec_hooks" # an example that leaves an unanswered x87 fault fails the run
require "../src/testing/stalled_clock"  # -Dstalled_clock: every read of the real clock finds a stall (the file says why)
require "../src/input/focus_manager"
require "../src/widgets/virtual_matrix/adapter"
# Shared spec helpers (spec/support/window_renderer_double.cr is required by its users: it links SFML)
require "./support/pixel_probes"
require "./support/solid_color_cell"
require "./support/grid_wheel"
{% if flag?(:cache_validation) %}
  require "../src/rendering/cache_validation"
{% end %}

# Include GUI test helpers for all specs
include CrymbleUI::Testing::GUITestHelpers
# leak_x87 & co. and the independent x87 probe, for the x87 guard's specs
include CrymbleUI::Testing::X87Leak

# Setup headless font for text measurement (no SFML required)
CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new

# Setup in-memory clipboard (no SFML/display required)
CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new

# Setup scheduler for timer-based tests (cursor blink, animations)
CrymbleUI::Widget.scheduler = CrymbleUI::Scheduler.new

# A layer painted into a layer nobody owns is a defect in every spec, not a counted fallback
CrymbleUI::Layer.strict_nesting = true

# Setup focus manager for keyboard focus tests
CrymbleUI::Widget.focus_manager = CrymbleUI::FocusManager.new

# Reset state before each test to ensure isolation
# Every app a TestRenderer renders is released before the next example (the shared hook, as core's) - required HERE,
# between the focus clear (blur runs on the still-live tree) and this file's before_each: hooks run in the order they
# register, and the release must come before Layer.clear_registry below (it reads the registry). Never share an app
# across examples.
Spec.before_each { CrymbleUI::Widget.focus_manager.clear_focus } # Clear any leftover focus from previous tests
require "../src/testing/app_release_spec_hooks"

Spec.before_each do
  CrymbleUI::FontSizing.reset_zoom
  CrymbleUI::Theme.set(:light) # Ensure tests run with light theme
  # REPLACE (not clear) the clipboard: a fresh instance is the only way an example can
  # observe "nothing has been copied" (text == nil) instead of inheriting whatever a
  # previous example wrote — and `text=` takes a String, so nil is not assignable.
  # Clearing would also stop being sufficient the moment the fake grows call counters.
  # Consequence for spec authors: never hold this instance across an example boundary
  # (no `before_all`/describe-body capture) — it is replaced, and a captured one goes
  # silently dead, which reads as "the widget didn't copy".
  CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
  CrymbleUI::Layer.clear_registry       # Prevent orphaned layers from leaking between tests
  CrymbleUI::WindowPanel.clear_registry # Prevent orphaned panels from leaking between tests
  CrymbleUI::Popup.clear_registry       # Prevent orphaned popups from leaking between tests
  {% if flag?(:cache_validation) %}
    # Turn the dual renderer into a gate over the WHOLE suite. With
    # -Dcache_validation, every rendered frame compares the cached matrix buffer against
    # a fresh immediate-mode render; the after_each below fails the example on any divergence
    # (the class of cache-divergence bugs that otherwise slip through). Inert in normal (un-flagged) runs.
    CrymbleUI::CacheValidation.suite_gate = true # cv self-tests opt out in their own before_each
    CrymbleUI::CacheValidation.clear_failures!
    CrymbleUI::CacheValidation.enable(:immediate_mode)
  {% end %}
end

{% if flag?(:cache_validation) %}
  Spec.after_each do
    CrymbleUI::CacheValidation.assert_no_failures! if CrymbleUI::CacheValidation.suite_gate
  end
{% end %}

# Source-scanning specs (lint tripwires, containment guards, "is this still the sole override?")
# compare paths against "src/..." literals. Dir.glob hands back PLATFORM separators, so on Windows the
# results come back as "src\\rendering\\layer_renderer.cr" and every such comparison fails; worse, a
# pattern built with File.join contains backslashes, which Dir.glob reads as ESCAPES, so it silently
# matches nothing and the guard passes vacuously (that is how three of these reached Windows CI green
# on Linux). Glob with forward slashes and normalise what comes back - one owner, so the next
# path-scanning spec cannot re-learn this the hard way.
def src_glob(pattern : String) : Array(String)
  Dir.glob(glob_pattern(Path[pattern])).map(&.gsub('\\', '/')).sort
end

# The glob pattern `pattern` names, in "/" form: a pattern made of a native path (File.join, __DIR__,
# File.expand_path) has backslashes on Windows, separators there, never meant as the escapes Dir.glob reads them as.
# On Linux a backslash is a character of a name or an escape, and is kept.
def glob_pattern(pattern : Path) : String
  pattern.to_posix.to_s
end

# `file` relative to `root`, in "/" form - the key a lint compares with its "src/..." literals (relative_to gives
# native separators: "src\core\widget.cr" on Windows)
def tree_relative(file : Path, root : Path) : String
  file.relative_to(root).to_posix.to_s
end

# Every popup lies in a window (Popup#placed_position asserts it): `popup` made an overlay of an 800x600 Window laid out
# at the origin, for a spec that lays the popup out by itself. Inside the window it is placed where it is asked to be.
def in_a_window(popup : CrymbleUI::Popup) : Nil
  window = CrymbleUI::Window.new("spec", 800, 600)
  window.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(800.0, 600.0)), CrymbleUI::Vec2.zero)
  window.add_overlay(popup)
end

# Concrete widget implementation for testing.
# NOTE: Use only as LEAF widget (for controlled sizing). For testing container
# nesting behavior, use real widgets (HStack, VStack, etc.) instead.
class TestWidget < CrymbleUI::Widget
  property measured_size : CrymbleUI::Size?
  property click_count : Int32 = 0

  def initialize(id : String? = nil, label : String? = nil, @measured_size : CrymbleUI::Size? = nil)
    super(id: id)
    @label = label
  end

  def label : String?
    @label
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @measured_size || CrymbleUI::Size.new(100.0, 50.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    # Respect tight constraints (like real widgets do)
    natural_size = measure(constraints)
    width = constraints.min_width == constraints.max_width ? constraints.max_width : natural_size.width
    height = constraints.min_height == constraints.max_height ? constraints.max_height : natural_size.height
    @bounds = CrymbleUI::Rect.new(position.x, position.y, width, height)

    # Layout children vertically
    y_offset = 0.0
    @children.each do |child|
      child_constraints = CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(@bounds.width, Float64::INFINITY))
      child_size = child.measure(child_constraints)
      child.layout(child_constraints, CrymbleUI::Vec2.new(position.x, position.y + y_offset))
      y_offset += child_size.height
    end
  end

  def on_click
    @click_count += 1
  end
end

# Concrete App implementation for testing
class TestApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    # If root was set directly via root_widget=, return it for reconciliation
    # Otherwise return default test widget
    @root || CrymbleUI::Text.new("Test App")
  end

  # Allow tests to set root widget directly
  def root_widget=(widget : CrymbleUI::Widget)
    install_root(widget)
  end
end

# Reusable test adapter with configurable merged regions.
# Use add_merge to register bounding boxes, then pass to VirtualMatrix.new(adapter, ...).
class MergeableTestAdapter
  include CrymbleUI::Widgets::VirtualMatrix::HeaderlessMatrixAdapter

  @row_count : Int32
  @col_count : Int32

  @merges = [] of Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))

  def initialize(@row_count, @col_count)
  end

  def row_count : Int32
    @row_count
  end

  def col_count : Int32
    @col_count
  end

  def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
    CrymbleUI::Text.new("#{row},#{col}")
  end

  def add_merge(top_left : Tuple(Int32, Int32), bottom_right : Tuple(Int32, Int32))
    @merges << {top_left, bottom_right}
  end

  # Cell moves (drag-and-drop), recorded. A move returns `move_result` when set, else the target -
  # an adapter may place the moved cell elsewhere; `move_error` makes the move raise.
  getter moves = [] of {Tuple(Int32, Int32), Tuple(Int32, Int32)}
  property move_result : Tuple(Int32, Int32)? = nil
  property move_error : String? = nil
  getter empty_cells = Set(Tuple(Int32, Int32)).new

  def cell_has_content?(row : Int32, col : Int32) : Bool
    !@empty_cells.includes?({row, col})
  end

  def cell_move(from_row : Int32, from_col : Int32, to_row : Int32, to_col : Int32) : Tuple(Int32, Int32)
    if error = @move_error
      raise error
    end
    @moves << { {from_row, from_col}, {to_row, to_col} }
    @move_result || {to_row, to_col}
  end

  def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
    @merges.each do |tl, br|
      if row >= tl[0] && row <= br[0] && col >= tl[1] && col <= br[1]
        return {tl, br}
      end
    end
    { {row, col}, {row, col} }
  end
end

# Minimal visible cell for pixel-level testing.
# Emits fill_rect so TestRenderBackend can see it (unlike Text which only emits DrawText).
# Replaces VirtualMatrixCell in tests that need pixel scanning.
class TestVisibleCell < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  def initialize(text : String = "", id : String? = nil)
    super(id: id)
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    w = constraints.max_width.finite? ? constraints.max_width : 100.0
    h = constraints.max_height.finite? ? constraints.max_height : 20.0
    CrymbleUI::Size.new(w, h)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    size = measure(constraints)
    @bounds = CrymbleUI::Rect.new(position, size)
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    primitives do
      fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CrymbleUI::Color.new(45, 50, 55, 255))
    end
  end
end

# A FRAME THAT SWALLOWED AN EXCEPTION FAILS ITS EXAMPLE. Both renderers recover from a frame exception exactly as the
# app does; in this suite the frame then raises at its end (UndeclaredFrameException, the original as its cause), so an
# invariant or a -Dverify_bounds check that raises inside a frame turns its example red by itself. A spec that means
# the swallow - one that tests recovery - declares the act: `TestRenderer.expect_swallowed(n, /pattern/) { act }`.
# Production never sets this; core's spec_helper has its own check (an at_exit list) and does not opt in.
CrymbleUI::LayerRenderer.fail_undeclared_swallows = true

# The suite's total of recovered frame exceptions, printed so a change can be judged by it before vs after.
Spec.after_suite do
  STDERR.puts "\n[frames] swallowed frame exceptions: #{CrymbleUI::Testing::TestRenderer.frame_exceptions_swallowed}"
end

# THE SURFACE CENSUS gate: every surface an example (or the file around it) makes is held by a live holder or released
require "../src/testing/surface_census_spec_hooks"

# Under -Dverify_bounds, the layout grid's sibling gate (Testing::SiblingOverlapRecorder: the overlaps the no-overlap
# tripwire's tolerance lets through) over the whole run, printed so a run can be judged by it: an overlap that shares
# a device pixel is a defect.
{% if flag?(:verify_bounds) %}
  Spec.after_suite do
    STDERR.puts "[layout grid] #{CrymbleUI::Testing::SiblingOverlapRecorder.summary}"
  end
{% end %}

# Every third data row two and a half lines tall, for a ConfigurableMatrixAdapter: a region the placement
# rule still slides a label in, where a one-line row's label is cut where it sits.
module EveryThirdRowTall
  def get_sizes : {Array(Float64), Array(Float64)}
    rows, cols = super
    rows.each_index { |r| rows[r] = 2.5 if r >= nchl && r % 3 == 2 }
    {rows, cols}
  end
end
