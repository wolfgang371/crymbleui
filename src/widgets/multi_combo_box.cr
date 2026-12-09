require "../core/widget"
require "../core/types"
require "../core/font_sizing"
require "../dsl/primitive_builder"
require "./text_input"
require "./combo_box_popup"
require "./popup_host"

module CrymbleUI
  # MultiComboBox widget — multi-select dropdown via `selected : Set(Int32)`.
  #
  # The Set overload of `combo_box(items, selected: Set{...})` in the DSL builds this widget. Its closed box is the
  # ComboBox's (PopupHost: the keys, the type-ahead, the measure and paint, the open and the carry of its list); what
  # differs is data - the selection (a Set), the shown summary, the list's checkable mode.
  #
  # ## Interaction contract
  # - Clicking a row's ✓ gutter TOGGLES membership and KEEPS the popup open.
  # - Clicking the row body selects-only-that item and CLOSES the popup.
  # - The tristate header selects all / none (over ALL items, not just filtered).
  # - The callback is `(new_selection : Set(Int32)) -> Nil` — handed the COMPLETE new
  #   selection after any change. The app just stores it; there are no per-item deltas
  #   to re-apply (a delta sequence can't round-trip through an app that re-seeds a
  #   default when the selection momentarily empties — the real-world bug this fixes).
  #
  # ## Set-reconcile contract (load-bearing)
  # The constructor does `Source.new(selected.dup)` AND `@_build_selected = selected.dup`
  # (two independent value-snapshots).  This means:
  # - The widget NEVER mutates the app's passed Set.
  # - The build-shadow is a value-copy so `copy_state_from` can detect when the app
  #   actually changed the Set (build value changed) vs when the widget just mutated its
  #   own copy (build value unchanged → preserve widget state via the identity-carried Source).
  #
  # ## The selection is a set of INDICES (by contract)
  # It is the value the app holds - indices into `items`. A rebuild that gives the box other items remaps nothing: the
  # same indices now name the items at those places (an app that wants the items kept maps them itself). A list open
  # across that rebuild stays open and shows the new items in place (ComboBoxPopup#relist).
  #
  class MultiComboBox < Widget
    include PrimitiveBuilder
    include PopupHost

    @items : Array(String)

    # The selection is a Source(Set(Int32)) CARRIED BY IDENTITY across reconcile: the
    # @[Reconcile] ivar has NO matching @_build_selection shadow (the shadow is named
    # @_build_selected), so auto_copy_reconcile_properties copies the OBJECT
    # unconditionally — the popup items that captured it stay valid across rebuilds.
    # @_build_selected (a plain value-snapshot, NOT reconciled) lets copy_state_from
    # honor build-value-wins: `.set` the carried Source only when the app's build Set
    # actually changed. The widget never mutates the app's Set (both are dups).
    @[::CrymbleUI::Reconcile]
    @selection : Source(Set(Int32))
    @_build_selected : Set(Int32)

    def selected : Set(Int32)
      @selection.get
    end

    def selected=(value : Set(Int32))
      @selection.set(value)
    end

    # per-item background colors for the popup rows — mirrors ComboBox's
    # `text_background_colors`. The shared ComboBoxPopup applies `colors[original_index]`;
    # embrace uses it to highlight the pinned branch and mute the non-mergeable ones.
    reactive_property text_background_colors : Array(Color)?

    # The closed box's background override (nil: the theme's combo background) - e.g. to tint a highlighted cell
    reactive_property background_color : Color?

    @summary : (Set(Int32) -> String)?
    # The host callback: handed the COMPLETE new selection after any change (gutter
    # toggle, select-all, or a body-click select-one). The app just stores it — no
    # per-item deltas to re-apply (which an app with default-seeding can't round-trip).
    @on_change : Proc(Set(Int32), Nil)?

    def initialize(
      items : Array(String),
      selected : Set(Int32),
      width : Float64? = nil,
      id : String? = nil,
      summary : (Set(Int32) -> String)? = nil,
      text_background_colors : Array(Color)? = nil,
      background_color : Color? = nil,
      &block : Set(Int32) -> Nil
    )
      initialize(items, selected, width, id, summary, text_background_colors, background_color)
      @on_change = block
    end

    # Without a callback (the block form above forwards to it)
    def initialize(
      items : Array(String),
      selected : Set(Int32),
      width : Float64? = nil,
      id : String? = nil,
      summary : (Set(Int32) -> String)? = nil,
      text_background_colors : Array(Color)? = nil,
      background_color : Color? = nil,
    )
      @background_color = Source(Color?).new(background_color)
      super(id: id)
      @items = items
      @selection = Source(Set(Int32)).new(selected.dup)
      @_build_selected = selected.dup
      @explicit_width = width
      @summary = summary
      @text_background_colors = Source(Array(Color)?).new(text_background_colors)
    end

    def label : String?
      "multi_combo_box"
    end

    # ========== SUMMARY ==========

    # The summary the closed box shows (without its "»"), fitted to `text_width` - the box's text width; the "»" is
    # measured off it here. Asked with no width (measure, content_width): the summary without the name list -
    # "(none)", the one name, or "N of M".
    def shown_value(text_width : Float64? = nil) : String
      summary_text(text_width.try { |w| w - Widget.measure_text("»", FontSizing.calculate_size(FONT_SCALE)).width })
    end

    # The collapsed-cell label. A custom `summary` proc wins; otherwise the default
    # makes good use of the cell width: nothing → "(none)"; one → just its name; many →
    # "N of M (name, name, …)" with the name list filling `max_width` px (truncated with
    # an ellipsis). The brackets are shown only when at least one character of the list fits
    # beside its ellipsis: brackets around a bare ellipsis are not, the box shows "N of M".
    # `max_width` is the pixel budget for the text (nil in measure, where only the height
    # matters).
    private def summary_text(max_width : Float64? = nil) : String
      if fn = @summary
        return fn.call(selected)
      end
      sel = selected.to_a.sort
      return "(none)" if sel.empty?
      font = FontSizing.calculate_size(FONT_SCALE)
      if sel.size == 1
        name = name_of(sel.first)
        return max_width ? fit_text(name, max_width, font) : name
      end
      base = "#{sel.size} of #{@items.size}"
      return base unless max_width
      room = max_width - Widget.measure_text("#{base} ()", font).width
      # The shortcut of the rule below: in less room than the ellipsis alone, fit_text could only return "…"
      return base if room < Widget.measure_text("…", font).width
      names = fit_text(sel.map { |i| name_of(i) }.join(", "), room, font)
      names == "…" ? base : "#{base} (#{names})" # "…" alone: not one character of the list (2+ names) was kept
    end

    private def name_of(i : Int32) : String
      @items[i]? || "?"
    end

    # `text` if it fits in `budget` px, else trimmed from the end with an ellipsis.
    private def fit_text(text : String, budget : Float64, font_size : Float64) : String
      return text if Widget.measure_text(text, font_size).width <= budget
      s = text
      while !s.empty? && Widget.measure_text("#{s}…", font_size).width > budget
        s = s[0...-1]
      end
      "#{s}…"
    end

    # ========== THE LIST ==========

    # The list an open shows (PopupHost#open_list), in checkable mode: its rows PULL their checked state from
    # @selection and a gutter toggle mutates it; the list signals "changed" and the box hands the host the new full
    # set. No push / refresh - the captured rows re-render when @selection changes.
    private def build_list : ComboBoxPopup
      ComboBoxPopup.new(items: @items, selected_index: list_highlight, max_height: LIST_MAX_HEIGHT,
        text_background_colors: text_background_colors).tap(&.enable_checkable(@selection))
    end

    # The list's highlight starts on the lowest selected row (as a ComboBox's on its selection), else the first
    private def list_highlight : Int32
      selected.min? || 0
    end

    # Hand the host the COMPLETE new selection (a defensive dup so it can't alias @selection).
    private def notify_change
      @on_change.try(&.call(selected.dup))
    end

    # Body click: replace the selection with exactly {idx} and notify atomically.
    # (The caller collapses.)
    private def select_one(idx : Int32)
      @selection.set(Set{idx})
      notify_change
    end

    # ========== RECONCILE ==========

    def copy_state_from(old_widget : Widget)
      # Carry the @selection Source OBJECT by identity (the @[Reconcile] ivar has no
      # matching @_build_selection shadow → auto_copy copies it unconditionally: PopupHost's
      # copy_state_from), and the base widget state.
      super

      return unless old_widget.is_a?(MultiComboBox)
      old = old_widget.as(MultiComboBox)

      # Build-value-wins: if the app changed the build Set, push it onto the SAME
      # (carried) Source — this dirties the popup items that captured it, so they
      # re-render with the new state. No per-item refresh, no provider re-point.
      if @_build_selected != old.@_build_selected
        @selection.set(@_build_selected.dup)
      end
    end

    # Point every callback of the list at THIS box - at the open, and on the box a rebuild carries the open list to
    # (PopupHost#popup_carried; a closure left on the old box acts on a discarded tree): the shared lines
    # (wire_list_shared: closing, the filter, the keys); a change of the selection is told; a click on a row's text
    # selects ONLY that item, then the list closes.
    private def wire_popup(popup : ComboBoxPopup) : Nil
      wire_list_shared(popup)
      popup.on_change = -> { notify_change }
      popup.on_select = ->(idx : Int32, _val : String) { select_one(idx); collapse }
    end
  end
end
