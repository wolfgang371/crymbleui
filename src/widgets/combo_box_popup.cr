require "./popup"
require "./text_input"
require "./combo_box_item"
require "./scroll_view"
require "../layout/vstack"

module CrymbleUI
  # ComboBoxPopup - A popup container for ComboBox dropdown
  #
  # Architecture:
  # - Contains TextInput at top for filtering
  # - ScrollView containing VStack with ComboBoxItems
  # - Handles arrow key navigation via TextInputEvent
  # - ScrollView provides scrolling with scrollbar indicator
  #
  # ## Usage
  #
  # ```
  # popup = ComboBoxPopup.new(
  #   items: ["Apple", "Banana", "Cherry"],
  #   selected_index: 0,
  #   max_height: 200.0
  # )
  # popup.on_select = ->(idx, val) { ... }
  # popup.on_cancel = -> { ... }
  # ```
  class ComboBoxPopup < Popup
    # Layout constants
    FLASH_INTERVAL_MS = 300

    # Override Popup's compute_bounds_for_layer: no border margin expansion
    def compute_bounds_for_layer(layer : Layer) : Rect
      absolute_bounds
    end

    TEXT_INPUT_PADDING = 4.0
    TEXT_INPUT_BORDER  = 1.0

    # Dynamic text input height (scales with font zoom)
    def text_input_height : Float64
      FontSizing.calculate_size(0) + TEXT_INPUT_PADDING * 2 + TEXT_INPUT_BORDER * 2
    end

    # All items (unfiltered)
    @all_items : Array(String)

    # The rows shown (matching the current filter): each one's index in @all_items, in order. A row is its
    # position, never its label - two equal labels are two items.
    @filtered_indices : Array(Int32)

    # THE ONE HIGHLIGHT: the highlighted row's index in the filtered list - in checkable mode -1 is the "(select all)"
    # header ABOVE the rows (a first-class nav element). Never negative without a header. Every row lookup by it
    # guards `>= 0` first: Crystal reads `rows[-1]?` as the LAST row.
    @highlighted_index : Int32 = 0

    # Maximum height before scrolling kicks in
    @max_height : Float64?

    # Explicit width (settable so ComboBox.expand can lock it before filter triggers re-layout); its measure reads it
    reactive_property explicit_width : Float64?

    # Internal widgets
    @text_input : TextInput
    @scroll_view : ScrollView
    @vstack : VStack
    @item_widgets : Array(ComboBoxItem)

    # Text background colors for items
    @text_background_color : Color?
    @text_background_colors : Array(Color)?

    # When true, a `(custom...)` row is appended below the items; choosing it asks the
    # CONSUMER for a value (on_custom_requested) instead of selecting anything. Opt-in:
    # default combos stay pick-from-list only.
    #
    # This replaced `editable:`, which made the filter box double as a value box and could
    # not tell the two apart — any non-empty text won over the highlighted row, so typing a
    # prefix to narrow the list and pressing Enter committed the PREFIX, and no keyboard
    # path reached a filtered item at all. One box cannot serve two jobs; two controls can.
    @allow_custom : Bool

    # Flash timer
    @flash_timer_id : Int32?
    @flash_state : Bool = true

    # Checkable mode (opt-in; default off → inert for single-select ComboBox).
    # When set, item gutters render a REAL tristate checkbox PULLED from this Source;
    # a gutter toggle (or the header) mutates the Source and fires on_change. No
    # push/refresh path.
    @selection_source : Source(Set(Int32))? = nil
    # Fired ONCE after any selection mutation (gutter toggle / select-all). The host
    # reads the new full set from the Source — no per-item deltas.
    property on_change : Proc(Nil)?
    # Tristate "(select all)" header item (real child widget) inserted in checkable mode.
    @header_item : ComboBoxItem?

    def checkable? : Bool
      !@selection_source.nil?
    end

    # Callbacks
    property on_select : Proc(Int32, String, Nil)?

    # Fired when the `(custom...)` row is chosen, with whatever is in the filter box as a
    # prefill. The consumer supplies the input UI: converting and validating a typed value
    # is application knowledge, not widget knowledge.
    property on_custom_requested : Proc(String, Nil)?
    property on_cancel : Proc(Nil)?
    # Opened by a character typed on the closed box (not by Enter or a click): the arrows then leave the list.
    property? type_to_filter : Bool = false
    # Fired on every change of the filter text (typed, deleted, pasted), after the list is
    # filtered to it.
    property on_filter : Proc(String, Nil)?

    def flash_timer_running? : Bool
      !@flash_timer_id.nil?
    end

    def max_height : Float64?
      @max_height
    end

    def text_input : TextInput
      @text_input
    end

    def filtered_items : Array(String)
      @filtered_indices.map { |i| @all_items[i] }
    end

    def allow_custom? : Bool
      @allow_custom
    end

    # The row index that means "(custom...)": one past the filtered items, so arrow
    # navigation reaches it last and it survives a filter that matches nothing — which is
    # exactly when the user wants it.
    private def custom_row_index : Int32?
      @allow_custom ? @filtered_indices.size : nil
    end

    def highlighted_index : Int32
      @highlighted_index
    end

    # is the "(select all)" header the active (highlighted) nav element? (row -1)
    def header_highlighted? : Bool
      @highlighted_index < 0
    end

    # Enable checkable mode: items PULL their checked state from `source` and a gutter
    # toggle mutates it + fires `on_change` (the host's, read when it fires). Rebuilds the
    # items (with pull closures) and inserts the tristate header. Call before layout. There is NO push/refresh path —
    # a Source change re-renders the captured rows automatically (auto-capture).
    def enable_checkable(source : Source(Set(Int32)))
      @selection_source = source
      @text_input.toggle_on_space = true # Space toggles the highlighted row/header
      rebuild_items
      rebuild_header
    end

    # Expose the header item for testing
    def header_item : ComboBoxItem?
      @header_item
    end

    def initialize(
      items : Array(String) = [] of String,
      selected_index : Int32 = 0,
      max_height : Float64? = nil,
      width : Float64? = nil,
      background_color : Color? = nil,
      border_color : Color? = nil,
      padding : Float64 = 4.0,
      id : String? = nil,
      @text_background_color : Color? = nil,
      @text_background_colors : Array(Color)? = nil,
      @allow_custom : Bool = false,
    )
      # Initialize all instance variables before super
      @all_items = items
      @filtered_indices = Array.new(items.size, &.itself)
      @max_height = max_height
      @explicit_width = Source(Float64?).new(width)
      @highlighted_index = selected_index.clamp(0, [items.size - 1, 0].max)
      @item_widgets = [] of ComboBoxItem
      @text_input = TextInput.new(value: "", width: width)
      @vstack = VStack.new
      @scroll_view = ScrollView.new
      @selection_source = nil
      @on_change = nil
      @header_item = nil

      super(
        width: width,
        height: nil, # Auto-size height (up to max_height)
        background_color: background_color,
        border_color: border_color,
        padding: padding,
        z_index: 1000,
        id: id
      )

      # Wire up widgets after super
      setup_text_input_events
      adopt(@text_input)

      # ScrollView contains VStack
      @scroll_view.set_content(@vstack)
      adopt(@scroll_view)

      # Build initial item widgets
      rebuild_items

      # Start flash timer for highlighted item
      start_highlight_flash
    end

    # Set up TextInput event handling
    private def setup_text_input_events
      @text_input.on_event = ->(value : String, event : TextInputEvent) {
        handle_text_input_event(value, event)
        nil
      }
    end

    # Handle TextInput events
    private def handle_text_input_event(value : String, event : TextInputEvent)
      case event
      when .change?
        filter_items(value) # what the list shows: no act
        pick { @on_filter.try(&.call(value)) } # telling the app of typing into the box: the box's act
      when .submit?
        select_highlighted
      when .cancel?, .blur?
        @on_cancel.try(&.call)
      when .arrow_up?
        move_highlight(-1)
      when .arrow_down?
        move_highlight(+1)
      when .toggle?
        toggle_highlighted
      end
    end

    # Space toggles the active nav element — the header (select-all/none) or
    # the highlighted row (membership). Both reuse the widget's own toggle (the
    # same path a gutter click takes), so there is one toggle implementation. Keeps
    # the popup open (the host's on_change fires, the popup is NOT collapsed).
    private def toggle_highlighted
      active = @highlighted_index < 0 ? @header_item : @item_widgets[@highlighted_index]?
      active.try(&.toggle)
    end

    # THE LIST'S PICKS ARE ITS BOX'S ACTS: a pick, a custom request, a toggle, telling the app of typing - through the gate (Widget#act) of the
    # box the list drops from (its anchor: Popup#acts_within; a list dropping from nothing acts on its own). So a list
    # whose box was disabled picks nothing - until the frame's end, when the window's rule closes it
    # (Window#follow_anchors); closing is no act. Each row's own gate stands in front (ComboBoxItem).
    private def pick(& : -> _) : Nil
      act { yield }
    end

    # The item at `original_index` is picked (a click on its row, Enter on it highlighted)
    private def choose(original_index : Int32) : Nil
      pick { @on_select.try(&.call(original_index, @all_items[original_index])) }
    end

    # The `(custom...)` row is picked: the consumer is asked for a value, the filter text its prefill
    private def request_custom : Nil
      pick { @on_custom_requested.try(&.call(@text_input.value)) }
    end

    # Filter items by prefix
    def filter_items(prefix : String)
      prefix_lower = prefix.downcase

      @filtered_indices = (0...@all_items.size).select do |i|
        prefix.empty? || @all_items[i].downcase.starts_with?(prefix_lower)
      end

      @highlighted_index = 0 # a keystroke re-homes the highlight to the first match (also from the header)
      rebuild_items
      mark_needs_layout
    end

    # The box this list drops from was rebuilt with other items while it is open: the list shows them in place - the
    # filter typed so far re-applied, the keyboard staying in its field - and its highlight follows the box's selection
    # (`selected`: an index into `items`, the box's by contract - nothing remaps it), else the first match. Compared by
    # value (every build makes a new array); the same items change nothing.
    def relist(items : Array(String), selected : Int32, text_background_colors : Array(Color)?) : Nil
      return if items == @all_items && text_background_colors == @text_background_colors
      @all_items = items
      @text_background_colors = text_background_colors
      filter_items(@text_input.value)
      rebuild_header if checkable? # its tristate counts the items (header_check_state)
      @highlighted_index = @filtered_indices.index(selected) || 0
      update_highlight
      reveal_highlight
    end

    # Move highlight up or down. In checkable mode the "(select all)" header is row -1, ABOVE the rows: Up from the
    # first row lands on it, Down from it returns to the first row. Down with no row to land on changes nothing.
    def move_highlight(delta : Int32)
      first = checkable? ? -1 : 0
      last = @filtered_indices.size - 1
      last += 1 if @allow_custom # the `(custom...)` row is navigable, and is the last one
      return if last < 0 && (delta > 0 || first == 0)
      @highlighted_index = (@highlighted_index + delta).clamp(first, last)
      update_highlight
      reveal_highlight # the user's key: a new request, served at once on a laid-out list
      # NO container-level mark_needs_render here: update_highlight's reactive `highlighted=` /
      # `focus_highlighted=` setters already change the widgets that actually changed (items
      # and/or the header), and the layer's pass repaints exactly those; an unchanged header is
      # left untouched.
    end

    # Update visual highlight on items (and, in checkable mode, the header). Exactly
    # one element is active: the header at row -1, else the row at
    # @highlighted_index. The active element flashes (focus_highlighted) in sync.
    private def update_highlight
      @item_widgets.each_with_index do |item, idx|
        is_highlighted = idx == @highlighted_index
        item.highlighted = is_highlighted
        item.focus_highlighted = is_highlighted && @flash_state
      end
      if hdr = @header_item
        hdr.highlighted = header_highlighted?
        hdr.focus_highlighted = header_highlighted? && @flash_state
      end
    end

    # Start the flash timer for highlighted item
    def start_highlight_flash
      # Start highlighted (immediate visual feedback)
      @flash_state = true
      update_flash_state(true)

      @flash_timer_id = Widget.scheduler.schedule(FLASH_INTERVAL_MS.milliseconds, repeating: true) do
        toggle_highlight_flash
      end
    end

    # Stop the flash timer
    def stop_highlight_flash
      if timer_id = @flash_timer_id
        Widget.scheduler.cancel(timer_id)
        @flash_timer_id = nil
      end
      # Reset all items (and the header) to not flashing
      @item_widgets.each { |item| item.focus_highlighted = false }
      @header_item.try { |hdr| hdr.focus_highlighted = false }
    end

    private def toggle_highlight_flash
      @flash_state = !@flash_state
      update_flash_state(@flash_state)
    end

    private def update_flash_state(highlighted : Bool)
      if @highlighted_index < 0
        @header_item.try { |hdr| hdr.focus_highlighted = highlighted }
      else
        @item_widgets[@highlighted_index]?.try { |item| item.focus_highlighted = highlighted }
      end
    end

    # Select the currently highlighted item. ENTER ALWAYS CONFIRMS THE HIGHLIGHT — the
    # filter box only filters.
    #
    # It used to check `@editable` first and let any non-empty typed text win, so a user
    # who typed a prefix to narrow the list and pressed Enter got the PREFIX committed as a
    # custom value while the row they were looking at flashed as selected. The highlight
    # was a lie, and no keyboard path reached a filtered item. Choosing a value the list
    # does not offer is now its own row (`(custom...)`), which is an intention the widget
    # can see rather than one it has to guess from the presence of text.
    def select_highlighted
      # in a checkable (multi-select) popup, Enter CONFIRMS the selection
      # the user built via toggles and CLOSES — it must NOT collapse the selection
      # to the highlighted row (that is the single-select body-click semantics). The
      # selection lives in @selection_source, so the close path preserves it; there
      # is no separate "confirm" callback because closing IS the confirmation.
      if checkable?
        @on_cancel.try(&.call) # close; @selection_source already holds the choice
        return
      end

      # The `(custom...)` row sits one past the filtered items and asks the consumer for a
      # value, carrying the filter text as a prefill.
      if @highlighted_index == custom_row_index
        request_custom
        return
      end

      if @filtered_indices.empty? || @highlighted_index < 0 || @highlighted_index >= @filtered_indices.size
        # No valid selection — cancel (close without selecting)
        @on_cancel.try(&.call)
        return
      end

      choose(@filtered_indices[@highlighted_index])
    end

    # The `(custom...)` row's label, in ASCII dots: kept as it always painted (the shipped font, Cousine, has U+2026 -
    # the MultiComboBox's summary draws it - but the row's pixels stay)
    CUSTOM_ITEM_LABEL = "(custom...)"

    # Rebuild item widgets from filtered items.
    # In checkable mode the items get ✓/☐ gutters and on_toggle is wired.

    private def rebuild_items
      @vstack.clear_children # the old items leave the tree
      @item_widgets.clear

      @filtered_indices.each_with_index do |original_index, idx|
        # The original index keys the callback, the per-item colour and the check state
        item_text = @all_items[original_index]

        # Determine text_background_color for this item
        item_text_bg = if colors = @text_background_colors
                         colors[original_index]? || @text_background_color
                       else
                         @text_background_color
                       end

        item = ComboBoxItem.new(item_text, text_background_color: item_text_bg) do |_value|
          choose(original_index)
        end

        # Checkable mode: the item PULLS its state from @selection_source (read inside
        # the item's to_primitives → auto-captures), and a gutter toggle mutates the
        # Source + fires on_change. oi is captured per row (ORIGINAL, not filtered, index).
        if checkable?
          oi = original_index
          item.check_state_fn = -> {
            src = @selection_source
            (src && src.get.includes?(oi)) ? CheckState::Checked : CheckState::Unchecked
          }
          item.on_toggle = -> {
            pick do
              if src = @selection_source
                cur = src.get
                now = !cur.includes?(oi)
                src.set(now ? (cur.dup << oi) : cur.dup.tap(&.delete(oi)))
                @on_change.try(&.call)
              end
            end
          }
        end

        item.highlighted = idx == @highlighted_index
        @vstack.adopt(item)
        @item_widgets << item
      end

      # The `(custom...)` row, LAST and outside the loop above: every filtered row is an item of
      # @all_items (rebuild_items and select_highlighted read its index), so this row is a widget
      # without an item behind it. Appending it to @item_widgets is what makes update_highlight and
      # the arrow keys reach it, since both address rows by their index in that array.
      if @allow_custom
        custom = ComboBoxItem.new(CUSTOM_ITEM_LABEL, text_background_color: @text_background_color) do |_value|
          request_custom
        end
        @vstack.adopt(custom) # as every row: linked and listed, or it lies outside the tree
        @item_widgets << custom
      end

      # Mark children as needing layout
      @vstack.mark_needs_layout
      mark_needs_layout
      reveal_highlight # the open, a keystroke's filter, checkable mode: the frame's layout serves it
    end

    # ========== CHECKABLE MODE HELPERS ==========

    # Height contributed by the header row (0 if not checkable)
    private def header_item_height : Float64
      @header_item ? ComboBoxItem::PADDING * 2 + FontSizing.calculate_size(0) : 0.0
    end

    # Build (or rebuild) the tristate "select all / none" header item.
    # The header is a real child widget so it receives normal hit dispatch.
    private def rebuild_header
      # Remove any old header from @children
      if old_hdr = @header_item
        remove_child(old_hdr) # it leaves the tree
      end

      hdr = ComboBoxItem.new("(select all)", text_background_color: nil) do |_|
        toggle_all # body-click toggles all/none
      end
      # The header PULLS a tristate over ALL items (read inside to_primitives).
      hdr.check_state_fn = -> { header_check_state }
      hdr.on_toggle = -> { toggle_all } # gutter-click toggles all/none too

      # Insert header as the second child (after TextInput, before ScrollView). @text_input is added
      # to @children in the ctor and never removed, so it's always found.
      ti_idx = @children.index(@text_input) || raise "ComboBoxPopup: @text_input missing from @children"
      adopt(hdr, at: ti_idx + 1)
      @header_item = hdr
    end

    # Tristate over ALL items: none → Unchecked, all → Checked, some → Indeterminate.
    private def header_check_state : CheckState
      src = @selection_source
      return CheckState::Unchecked unless src
      return CheckState::Unchecked if @all_items.empty?
      sel = src.get
      n = (0...@all_items.size).count { |i| sel.includes?(i) }
      if n == 0
        CheckState::Unchecked
      elsif n == @all_items.size
        CheckState::Checked
      else
        CheckState::Indeterminate
      end
    end

    # Header click: select all if not already all-selected, else clear all. Mutates the
    # Source (immediate visual) and fires on_change ONCE — the host reads the new full
    # set, so the next rebuild's build-value reconciles to the same selection.
    private def toggle_all
      return unless src = @selection_source
      pick do
        all_on = !@all_items.empty? && (0...@all_items.size).all? { |i| src.get.includes?(i) }
        if all_on
          src.set(Set(Int32).new)
        else
          newset = Set(Int32).new
          @all_items.each_index { |i| newset << i }
          src.set(newset)
        end
        @on_change.try(&.call)
      end
    end

    # Focus the TextInput
    def focus_text_input
      # IMPORTANT: request_focus FIRST, then enter_edit_mode —
      # on_focus resets edit_mode to @default_mode (FullEdit for this input), so
      # enter_edit_mode must run AFTER it to land in FullEdit.
      @text_input.request_focus
      # Enter FullEdit mode so Enter key fires Submit (not mode toggle)
      @text_input.enter_edit_mode
    end

    # Override label for path_id generation
    def label : String?
      "combo_box_popup"
    end

    # Get item widgets (for testing)
    def item_widgets : Array(ComboBoxItem)
      @item_widgets
    end

    # ========== LAYOUT ==========
    # On THE LAYOUT GRID (Fixed): the height is summed exactly, so perform_layout's subtract-back gives the
    # ScrollView exactly the height its content measured, and items that fit paint no scrollbar.

    # This popup's own inputs that cannot enter the grid: perform_layout faults, measure answers zero
    private def popup_fault(constraints : BoxConstraints) : String?
      constraints.input_fault({"padding", padding}, {"explicit_width", explicit_width || 0.0},
        {"max_height cap", @max_height || 0.0}, {"text_input_height", text_input_height}, {"header height", header_item_height})
    end

    # Its {width, height} in Fixed, ONE computation: measure keeps it (KeptPlans) and perform_layout goes on from
    # the values measure kept
    kept_plans list_plans : {Fixed, Fixed}


    # Measure - TextInput + ScrollView, respect max_height
    def perform_measure(constraints : BoxConstraints) : Size
      return Size.zero if popup_fault(constraints)
      Fixed.size(*@list_plans.fetch(plan_key(constraints)) { measure_unchecked(constraints) })
    end

    # `measure` once `popup_fault` said nil, in Fixed: perform_layout goes on from these exact values
    private def measure_unchecked(constraints : BoxConstraints) : {Fixed, Fixed}
      # Header height (checkable mode only)
      header_h = Fixed.from(header_item_height)

      # The width: the explicit one, else the list at its natural width (asked unbounded) beside the scrollbar's
      # reserve, so its widest item is laid out whole. The search field has no width of its own: it is laid out
      # tight at the inner width and its row's height, so it asks for neither.
      pad2 = Fixed.from(padding) * 2
      width = if ew = explicit_width
                Fixed.from(ew)
              else
                Fixed.extent(@vstack.measure(BoxConstraints.new).width) + ScrollView::SCROLLBAR_WIDTH_FX + pad2
              end
      width, _ = constraints.constrain(width, Fixed::ZERO)

      # The list's height at the width its ScrollView lays it out at: the inner width less the scrollbar, TIGHT
      list_width = (width - pad2 - ScrollView::SCROLLBAR_WIDTH_FX).max(Fixed::ZERO).to_f64
      vstack_size = @vstack.measure(BoxConstraints.new(min_width: list_width, max_width: list_width,
        min_height: 0.0, max_height: Float64::INFINITY))
      height = Fixed.from(text_input_height) + header_h + Fixed.extent(vstack_size.height) + pad2

      # Respect max_height if set
      if max_h = @max_height
        height = height.min(Fixed.from(max_h))
      end

      # Respect constraints
      constraints.constrain(width, height)
    end

    # Layout popup with TextInput and ScrollView
    def perform_layout(constraints : BoxConstraints, position : Vec2)
      if reason = popup_fault(constraints)
        fault_layout!(position, reason)
        return
      end
      size = measure(constraints)
      width, height = @list_plans.for_layout(plan_key(constraints))
      @bounds = Rect.new(placed_position(size, position), size) # dropped from its box (Popup#placed_position)

      # Populate layer.widgets (shares Popup's lazy layer creation)
      layer = ensure_layer
      layer.widgets.clear
      layer.widgets << self

      # Layout TextInput at top
      pad = Fixed.from(padding)
      inner_w = (width - pad * 2).to_f64
      text_constraints = BoxConstraints.tight(Size.new(inner_w, text_input_height))
      @text_input.layout(text_constraints, Fixed.vec(pad, pad))

      # Layout header (if checkable mode)
      header_top = pad + Fixed.extent(@text_input.bounds.height)
      header_h = Fixed.from(header_item_height)
      if hdr = @header_item
        hdr_constraints = BoxConstraints.tight(Size.new(inner_w, header_h.to_f64))
        hdr.layout(hdr_constraints, Fixed.vec(pad, header_top))
      end

      # Layout ScrollView below TextInput (and below header if present)
      scroll_top = header_top + header_h
      available_height = height - scroll_top - pad
      scroll_constraints = BoxConstraints.tight(Size.new(inner_w, available_height.to_f64))
      @scroll_view.layout(scroll_constraints, Fixed.vec(pad, scroll_top))
    end

    # ScrollView handles scrolling via mouse wheel automatically
    # No manual scroll handling needed

    # Ask the list to keep the highlighted row in view (ScrollView#reveal: the request stands until the user scrolls),
    # or, with no row to show, drop the request and leave the scroll where it is - the header (above the scroll area,
    # always visible) or a list with no items (at most the `(custom...)` row). Filed by the events that move the
    # highlight, never by a layout, so a layout never undoes the user's scroll.
    private def reveal_highlight
      item = @item_widgets[@highlighted_index]? unless @highlighted_index < 0 || @filtered_indices.empty?
      item ? @scroll_view.reveal(item) : @scroll_view.cancel_reveal
    end
  end
end
