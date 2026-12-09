require "json"
require "./types"
require "./cached"

module CrymbleUI
  # Immutable theme data parsed from JSON.
  # All color values are pre-parsed Color structs for zero-cost access at runtime.
  # A value (a struct) whose fields live behind ONE reference, a private `Fields` object made once, when the theme is
  # built (parsed). A copy shares it - the colour table `merge_colors!` fills included - and `==` / `hash` are
  # structural, through it. Why: with the fields inline, `Theme.current` returned 264 bytes by value, its doubles
  # partly on the x87 stack, and a function ending in `Theme.current.<field>` became a tail jump that leaked them (an
  # optimized x86_64 build; README, "Build note"); a struct of one pointer returns in a register.
  # spec/fixtures/x87_scan_probe.cr keeps every such getter standalone, and its release build must scan clean. A
  # struct, not a class: crymbleui-rs takes a struct whose public `initialize` takes its getters across its wire as a
  # value (its host's docs/dump_format.md, "The wire constructor").
  struct ThemeData
    # Every field once: its name and the JSON key it is read from (the keys cannot be derived - `menu_item.text`,
    # `brightness.*`). A tuple of keys is tried in order. The list makes the getters, the constructor's named
    # arguments (in this order) and the parse.
    COLOR_FIELDS = {
      app_background: "app.background", text_default: "text.default",
      button_text: "button.text", button_background: "button.background", button_border: "button.border",
      input_text: "input.text", input_background: "input.background", input_border: "input.border",
      input_border_focused: "input.border_focused", input_placeholder: "input.placeholder",
      input_selection: "input.selection",
      checkbox_text: "checkbox.text", checkbox_box: "checkbox.box", checkbox_check: "checkbox.check",
      menu_text: "menu.text", menu_background: "menu.background", menu_hover: "menu.hover", menu_border: "menu.border",
      menu_item_text: "menu_item.text", menu_item_shortcut: "menu_item.shortcut", menu_item_hover: "menu_item.hover",
      menubar_background: "menubar.background", menubar_border: "menubar.border",
      panel_title_bar: "panel.title_bar", panel_title_bar_active: "panel.title_bar_active",
      panel_title_bar_inactive: "panel.title_bar_inactive", panel_title_text: "panel.title_text",
      panel_border: "panel.border", panel_background: "panel.background",
      popup_background: "popup.background", popup_border: "popup.border",
      statusbar_text: "statusbar.text", statusbar_background: "statusbar.background",
      statusbar_border: "statusbar.border",
      scrollbar_track: "scrollbar.track", scrollbar_thumb: "scrollbar.thumb", scrollbar_arrow: "scrollbar.arrow",
      combo_text: "combo.text", combo_background: "combo.background", combo_border: "combo.border",
      combo_hover: "combo.hover", combo_selected: "combo.selected",
      separator_color: "separator.color",
      grid_content_background: "grid.content_background", grid_cursor_band: "grid.cursor_band",
      grid_cursor_flash: "grid.cursor_flash",
      ruler_background: "ruler.background", ruler_label: "ruler.label", ruler_line: "ruler.line",
      drag_highlight: "drag.highlight", drag_ghost: {"drag.ghost", "drag.highlight"},
      dropzone_hover: "dropzone.hover", dropzone_background: "dropzone.background",
    }

    # The constants: name => {JSON key, type}
    CONSTANT_FIELDS = {
      brightness_hover:        {"brightness.hover", Float64},
      brightness_focus:        {"brightness.focus", Float64},
      brightness_drag_opacity: {"brightness.drag_opacity", Float64},
      brightness_cursor_delta: {"brightness.cursor_delta", Int32},
    }

    # The theme's fields, one heap object per built theme. Equal when every field is (the colour table by content), as
    # the struct's fields were compared when they were inline: ThemeData's own `==` / `hash` (Struct's) reach them here.
    private class Fields
      getter name : String
      {% for field, _keys in COLOR_FIELDS %}
        getter {{field.id}} : Color
      {% end %}
      {% for field, spec in CONSTANT_FIELDS %}
        getter {{field.id}} : {{spec[1]}}
      {% end %}
      getter all_colors : Hash(String, Color)

      {% begin %}
        def initialize(
          @name : String,
          {% for field, _keys in COLOR_FIELDS %} @{{field.id}} : Color, {% end %}
          {% for field, spec in CONSTANT_FIELDS %} @{{field.id}} : {{spec[1]}}, {% end %}
          @all_colors : Hash(String, Color),
        )
        end
      {% end %}

      def ==(other : Fields) : Bool
        {% for ivar in @type.instance_vars %}
          return false unless @{{ivar.id}} == other.@{{ivar.id}}
        {% end %}
        true
      end

      def hash(hasher)
        {% for ivar in @type.instance_vars %}
          hasher = @{{ivar.id}}.hash(hasher)
        {% end %}
        hasher
      end
    end

    @fields : Fields

    def name : String
      @fields.name
    end

    {% for field, _keys in COLOR_FIELDS %}
      def {{field.id}} : Color
        @fields.{{field.id}}
      end
    {% end %}
    {% for field, spec in CONSTANT_FIELDS %}
      def {{field.id}} : {{spec[1]}}
        @fields.{{field.id}}
      end
    {% end %}

    {% begin %}
      def initialize(
        name : String,
        {% for field, _keys in COLOR_FIELDS %} {{field.id}} : Color, {% end %}
        {% for field, spec in CONSTANT_FIELDS %} {{field.id}} : {{spec[1]}}, {% end %}
        all_colors : Hash(String, Color) = {} of String => Color,
      )
        @fields = Fields.new(
          name,
          {% for field, _keys in COLOR_FIELDS %} {{field.id}}, {% end %}
          {% for field, spec in CONSTANT_FIELDS %} {{field.id}}, {% end %}
          all_colors,
        )
      end
    {% end %}

    # Generic color access for app-specific theme extensions.
    # An app OWNS its color tokens and registers them via
    # Theme.register_colors(variant, {...}); it does NOT put them in the lib's
    # theme JSON (which stays generic). Access via Theme.current["app.token"].
    def [](key : String) : Color
      @fields.all_colors[key]
    end

    def []?(key : String) : Color?
      @fields.all_colors[key]?
    end

    # Merge app-registered tokens into this theme's color table. The table lives in the shared Fields (a struct copy
    # shares it, not its contents), so this updates the live theme in place. Startup-only, via Theme.register_colors —
    # not a runtime mutation path.
    def merge_colors!(colors : Hash(String, Color)) : Nil
      @fields.all_colors.merge!(colors)
    end

    # Parse a ThemeData from a JSON string
    def self.from_json_string(json_str : String) : ThemeData
      data = JSON.parse(json_str)
      colors = data["colors"]
      constants = data["constants"]

      # Parse ALL color keys into generic hash for app-specific extensions
      all_colors = Hash(String, Color).new
      colors.as_h.each do |key, value|
        all_colors[key.to_s] = Color.from_hex(value.as_s)
      end

      {% begin %}
      ThemeData.new(
        name: data["name"].as_s,
        {% for field, keys in COLOR_FIELDS %}
          {% keys = [keys] if keys.is_a?(StringLiteral) %}
          {{field.id}}: {% for key in keys[0...-1] %} all_colors[{{key}}]? || {% end %} all_colors[{{keys.last}}],
        {% end %}
        {% for field, spec in CONSTANT_FIELDS %}
          {{field.id}}: constants[{{spec[0]}}].{{spec[1].id == "Float64" ? "as_f".id : "as_i".id}},
        {% end %}
        all_colors: all_colors,
      )
      {% end %}
    end
  end

  # A LIVE theme-color reference: wraps a ThemeData accessor and resolves it against
  # Theme.current at READ time. Pass `Theme.ref(&.ruler_label)` where a call site needs a theme color
  # whose key differs from the widget's own default — it follows Theme.set, unlike a snapshotted
  # Theme.current.<key> argument (which becomes a sticky override).
  struct ThemeColorRef
    def initialize(@accessor : ThemeData -> Color)
    end

    def resolve : Color
      @accessor.call(Theme.current)
    end
  end

  # What a theme-aware color property accepts: a concrete Color (sticky override) or a live ThemeColorRef.
  alias ThemeColor = Color | ThemeColorRef

  # Global theme registry and singleton accessor.
  #
  # Usage:
  #   Theme.current.button_background  # => Color (from active theme)
  #   Theme.set(:dark)                 # Switch to dark theme
  #   Theme.register(:custom, data)    # Register custom theme
  #   Theme.ref(&.ruler_label)         # => a live reference resolved at read time
  module Theme
    # Compile-time embedded JSON (zero runtime I/O)
    LIGHT_JSON = {{ read_file("#{__DIR__}/../../resources/themes/light.json") }}
    DARK_JSON  = {{ read_file("#{__DIR__}/../../resources/themes/dark.json") }}

    # Pre-parsed theme data
    @@themes : Hash(Symbol, ThemeData) = {
      :light => ThemeData.from_json_string(LIGHT_JSON),
      :dark  => ThemeData.from_json_string(DARK_JSON),
    }

    # Current active theme (defaults to light), held in a tracked Source so a Cached node that READS
    # Theme.current during its recompute AUTO-CAPTURES the theme edge. Reading it
    # outside a recompute (CacheNode.current == nil) just returns the value — zero behaviour change.
    @@current_source : Source(ThemeData) = Source(ThemeData).new(@@themes[:light])
    @@current_name : Symbol = :light # the active theme's registry name (for a live toggle)

    def self.current : ThemeData
      @@current_source.get
    end

    # Observability: how many pull nodes currently depend on the theme Source. A dependents leak shows
    # as this growing per rebuild; the dispose-on-rebuild fix keeps it at ~one live generation.
    def self.current_source_dependent_count : Int32
      @@current_source.dependent_count
    end

    # The active theme's registry name (e.g. :light / :dark).
    def self.current_name : Symbol
      @@current_name
    end

    # Build a live theme-color reference: `Theme.ref(&.ruler_label)` resolves Theme.current.ruler_label
    # at read time (follows Theme.set), for call sites needing a key other than a widget's own default.
    def self.ref(&accessor : ThemeData -> Color) : ThemeColorRef
      ThemeColorRef.new(accessor)
    end

    def self.set(name : Symbol)
      theme = @@themes[name]?
      raise "Unknown theme: #{name}" unless theme
      @@current_source.set(theme) # bumps the Source version + marks auto-captured dependents dirty
      @@current_name = name
    end

    def self.register(name : Symbol, theme : ThemeData)
      @@themes[name] = theme
    end

    # Register app-owned color tokens for a theme variant. Keeps the lib generic:
    # the app names + values its own tokens (e.g. "constraint.ok") instead of them
    # living in the lib's theme JSON. Call once at startup, before the first read.
    def self.register_colors(variant : Symbol, colors : Hash(String, Color)) : Nil
      theme = @@themes[variant]?
      raise "Unknown theme: #{variant}" unless theme
      theme.merge_colors!(colors)
    end

    def self.available : Array(Symbol)
      @@themes.keys
    end
  end
end
