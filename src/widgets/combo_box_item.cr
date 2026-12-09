require "../core/widget"
require "../core/types"
require "../core/font_scalable"
require "../dsl/primitive_builder"

module CrymbleUI
  # ComboBoxItem widget - a selectable row in a ComboBox
  #
  # ## Usage
  #
  # ```
  # combo_box_item("Apple", value: "apple") { |val| puts "Selected: #{val}" }
  # combo_box_item("Banana") # value defaults to label
  # ```
  #
  class ComboBoxItem < Widget
    include PrimitiveBuilder
    include FontScalable

    # Layout constants
    PADDING = 8.0
    # Two brightness levels for prominent flash toggle effect
    HIGHLIGHT_BRIGHTNESS_HIGH = 0.20
    HIGHLIGHT_BRIGHTNESS_LOW  = 0.08

    # Dynamic item height (scales with font zoom)
    def item_height : Float64
      FontSizing.calculate_size(font_scale) + PADDING * 2
    end

    # Label text
    reactive_property label_text : String

    # Value for data binding (returned in callback)
    @value : String

    def value : String
      @value
    end

    def value=(val : String)
      @value = val
    end

    # Visual properties
    theme_property text_color, combo_text
    theme_property background_color, combo_background
    theme_property hover_color, combo_hover
    theme_property selected_color, combo_selected
    reactive_property text_background_color : Color?

    # State
    reactive_property selected : Bool = false
    reactive_property hovered : Bool = false

    def selected? : Bool
      selected
    end

    # Alias: highlighted = selected (for ComboBoxPopup arrow key navigation)
    def highlighted? : Bool
      selected
    end

    def highlighted=(value : Bool)
      self.selected = value
    end

    # When non-nil, this item is in "checkable" mode: the gutter renders a REAL
    # tristate checkbox whose state is PULLED from this closure. The closure is
    # called inside `to_primitives`, so reading the underlying selection Source
    # auto-captures it — a selection change re-renders this row with no manual mark.
    # nil ⇒ not checkable (plain row). Gutter click fires @on_toggle; body keeps on_click.
    property check_state_fn : (-> CheckState)? = nil

    def checkable? : Bool
      !@check_state_fn.nil?
    end

    # Gutter width for the ✓/☐ column (pixels from left edge)
    GUTTER_WIDTH = 20.0

    # Toggle callback — fired on gutter click for checkable items
    @on_toggle : Proc(Nil)?

    property on_toggle : Proc(Nil)?

    # Click callback
    @on_click_callback : Proc(String, Nil)?

    # Primary constructor - accepts optional on_click Proc
    def initialize(
      label : String,
      value : String? = nil,
      id : String? = nil,
      font_scale : Int32 = 0,
      text_color : Color? = nil,
      background_color : Color? = nil,
      hover_color : Color? = nil,
      selected_color : Color? = nil,
      text_background_color : Color? = nil,
      on_click : Proc(String, Nil)? = nil,
    )
      @label_text = Source(String).new(label)
      @text_background_color = Source(Color?).new(text_background_color)
      @font_scale.set(font_scale)
      super(id: id)
      @value = value || label
      @text_color = text_color
      @background_color = background_color
      @hover_color = hover_color
      @selected_color = selected_color
      @on_click_callback = on_click
    end

    # Convenience constructor for block syntax: ComboBoxItem.new("label") { |value| handler }
    def self.new(
      label : String,
      value : String? = nil,
      id : String? = nil,
      font_scale : Int32 = 0,
      text_color : Color? = nil,
      background_color : Color? = nil,
      hover_color : Color? = nil,
      selected_color : Color? = nil,
      text_background_color : Color? = nil,
      &block : String -> Nil
    )
      new(label, value, id, font_scale, text_color, background_color, hover_color, selected_color, text_background_color, on_click: block)
    end

    # Override label for path_id generation
    def label : String?
      "listboxitem"
    end

    # One size for measure and layout: a bounded width whole (a row fills its list), its text's natural width when
    # unbounded; its item height - both constrained, so a min above them or a max below them holds
    def perform_measure(constraints : BoxConstraints) : Size
      own_size(constraints)
    end

    include LeafLayout

    # Where the label starts: past the check gutter on a checkable row - its natural width counts the gutter too
    private def label_origin : Float64
      checkable? ? GUTTER_WIDTH + PADDING : PADDING
    end

    private def own_size(constraints : BoxConstraints) : Size
      width = constraints.max_width.finite? ? constraints.max_width : label_origin + measure_text(label_text, font_size).width + PADDING
      constraints.constrain(Size.new(width, item_height))
    end

    # Mouse events
    def on_mouse_enter
      self.hovered = true
    end

    def on_mouse_exit
      self.hovered = false
    end

    # For checkable items: split the click region in on_mouse_up so we can
    # fire toggle (stay open) vs select (close) with no double-fire. Either is the item's act, through the gate.
    def on_mouse_up(point : Vec2, button : MouseButton = MouseButton::Left)
      return unless button == MouseButton::Left
      if checkable?
        # Checkable mode: decide by horizontal position
        local_x = point.x - absolute_bounds.x
        if local_x < GUTTER_WIDTH
          toggle
        else
          act { @on_click_callback.try &.call(@value) }
        end
      end
      # Non-checkable items: fall through to on_click (trigger_click path)
    end

    # A checkable item's check flips (a gutter click, Space on its highlighted row): the item's act, through the gate
    def toggle : Nil
      act { @on_toggle.try &.call }
    end

    def on_click
      # For checkable items on_mouse_up already handled everything — skip double-fire.
      return if checkable?
      @on_click_callback.try &.call(@value)
    end

    # Generate primitives
    def to_primitives(bounds : Rect) : Array(DrawPrimitive)
      # Determine background color based on state
      # text_background_color replaces background_color when set (for per-item customization)
      base_bg = text_background_color || background_color

      bg_color = if selected
                   # Flash by toggling between two brightness levels for prominent effect
                   brightness = focus_highlighted? ? HIGHLIGHT_BRIGHTNESS_HIGH : HIGHLIGHT_BRIGHTNESS_LOW
                   base_bg.highlight(brightness)
                 elsif hovered
                   base_bg.highlight(HIGHLIGHT_BRIGHTNESS_LOW) # Subtle hover
                 else
                   base_bg
                 end

      # Text baseline (vertically centered). The x origin depends on the row kind and is
      # resolved below, next to the clip box it has to agree with.
      text_y = vcentered_text_y(bounds.height, font_scale)

      primitives do
        fill_background(bounds, bg_color)
        # MultiComboBox checkbox rows render a REAL checkbox in the gutter. Calling the
        # pull-closure HERE (inside to_primitives) auto-captures the selection Source, so
        # a selection change re-renders this row with no manual mark. Read the reactive
        # getters (label_text / text_color / font_scale), never the ivars.
        # The label's own box. Its ORIGIN differs by row kind — past the gutter on a
        # checkable row, at PADDING on a plain one — but the RIGHT inset is PADDING either
        # way: deriving it symmetrically from the origin would reserve a phantom GUTTER_WIDTH
        # on the right and mark labels as cut that actually fit. X only, so the glyphs may
        # still overhang a short row vertically. The checkbox glyph is emitted OUTSIDE this
        # clip — it sits at x in [2, ~16], left of the label origin, so a clip around the
        # whole block would delete it from every checkable row.
        label_box = Rect.new(label_origin, 0.0, bounds.width - label_origin - PADDING, bounds.height)

        # Say so where the label is cut, BEFORE the clip so the band sits behind the glyphs.
        # Derived from `bg_color` — the colour filled ABOVE, after the hover/selected highlight
        # — not from `background_color`. The two differ on exactly the rows that matter: a
        # selected row over a caller-supplied per-item colour is where a property-derived band
        # goes invisible, and that row is the one holding the current value.
        mark_clipped_text(
          clipped_text_bands(Rect.new(label_origin, text_y, label_box.width, font_size),
            0.0, measure_text(label_text, font_size).width),
          on: bg_color)

        if fn = @check_state_fn
          box = font_size
          box_rect = Rect.new(2.0, (bounds.height - box) / 2.0, box, box)
          draw_check_glyph(fn.call, box_rect, box_color: text_color, check_color: text_color,
            line_thickness: box * 0.2, junction_radius: box * 0.1)
        end
        clipped(label_box, within: Rect.new(0.0, 0.0, bounds.width, bounds.height)) do
          draw_text(label_text, Vec2.new(label_origin, text_y), text_color, font_scale)
        end
      end
    end
  end
end
