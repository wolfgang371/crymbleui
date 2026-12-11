require "../core/widget"
require "../core/drag_types"
require "../widgets/text"
require "../widgets/button"
require "../widgets/window"
require "../widgets/window_panel"
require "../widgets/layer_box"
require "../widgets/popup"
require "../widgets/statusbar"
require "../widgets/image"
require "../widgets/checkbox"
require "../widgets/menubar"
require "../widgets/menu"
require "../widgets/menu_item"
require "../widgets/separator"
require "../widgets/cpu_monitor"
require "../widgets/text_input"
require "../widgets/draggable_box"
require "../widgets/drop_zone_box"
require "../layout/vstack"
require "../layout/hstack"
require "../layout/flow"
require "../widgets/scroll_view"
require "../widgets/expanded"
require "../widgets/fitted"
require "../widgets/combo_box_item"
require "../widgets/combo_box"
require "../widgets/multi_combo_box"
require "../layout/recursive_grid"
require "../widgets/tree_node"

module CrymbleUI
    module DSL
        # DSL builder methods for declarative UI construction
        #
        # Usage:
        #   def build : Widget
        #     vstack(spacing: 10.0) do
        #       text("Hello World")
        #       button("Click me") { @count += 1 }
        #     end
        #   end
        module BuilderMethods
            @container_stack : Array(Widget)?

            # Auto-initialize container stack for widgets using DSL in their build method
            private def ensure_container_stack
                if @container_stack.nil? && self.is_a?(Widget)
                    @container_stack = [self.as(Widget)] of Widget
                end
            end

            # Create a vertical stack container with children defined in block
            #
            # Example:
            #   vstack(id: "main", spacing: 10.0, padding: 5.0) do
            #     text("Title")
            #     button("Click") { action }
            #   end
            def vstack(id : String? = nil, spacing : Float64 = 10.0, padding : Float64 = 0.0, background_color : Color? = nil, &block) : VStack
                stack = VStack.new(id: id, spacing: spacing, padding: padding, background_color: background_color)
                attach(stack)
                with_container(stack, &block)
                stack
            end

            # Create a horizontal stack container with children defined in block
            #
            # Example:
            #   hstack(id: "row", spacing: 5.0, padding: 8.0, background_color: Color.new(100, 150, 200, 255)) do
            #     text("Name:")
            #     button("Edit") { action }
            #   end
            def hstack(id : String? = nil, spacing : Float64 = 10.0, padding : Float64 = 0.0, background_color : Color? = nil, &block) : HStack
                stack = HStack.new(id: id, spacing: spacing, padding: padding, background_color: background_color)
                attach(stack)
                with_container(stack, &block)
                stack
            end

            # Create a flow layout — arranges children left-to-right, wrapping
            # to a new row when the next child would exceed the available width.
            # Like CSS flex-wrap. Adaptive to container width (resize-aware).
            #
            # Example:
            #   flow(hspacing: 8.0, vspacing: 4.0) do
            #     tags.each { |t| button(t) { ... } }   # wraps gracefully
            #   end
            def flow(id : String? = nil, hspacing : Float64 = 8.0, vspacing : Float64 = 4.0,
                     padding : Float64 = 0.0, background_color : Color? = nil, &block) : FlowLayout
                layout = FlowLayout.new(id: id, hspacing: hspacing, vspacing: vspacing,
                                        padding: padding, background_color: background_color)
                attach(layout)
                with_container(layout, &block)
                layout
            end

            # Create a scrollable view container
            #
            # ScrollView takes a single child widget (typically a VStack or HStack)
            #
            # Example:
            #   scroll_view(direction: ScrollDirection::Vertical) do
            #     vstack(spacing: 5.0) do
            #       # Many children that overflow viewport
            #       20.times { |i| button("Button #{i}") { } }
            #     end
            #   end
            def scroll_view(id : String? = nil, direction : ScrollDirection = ScrollDirection::Vertical,
                            spacing : Float64 = 0.0, padding : Float64 = 0.0,
                            max_height : Float64? = nil, max_width : Float64? = nil,
                            keep_content_width : Bool = false, &block) : ScrollView
                scroll = ScrollView.new(direction: direction, max_height: max_height, max_width: max_width, id: id)
                scroll.keep_content_width = keep_content_width
                attach(scroll)
                # The block builds into a STAGING stack (by direction, with the scroll view's spacing and padding), never
                # into the scroll view: one child becomes the content; several - the stack does (Vertical / Horizontal);
                # Direction::Both takes the first child only, the others leave with the stage (retired). The stage sits
                # on the container stack where the scroll view would, so the window and the panel are found the same.
                stage = direction.horizontal? ? HStack.new(spacing: spacing, padding: padding).as(Widget) : VStack.new(spacing: spacing, padding: padding).as(Widget)
                with_container(stage, &block)
                if stage.children.size == 1 || (stage.children.size > 1 && direction.both?)
                    scroll.set_content(stage.children.first)
                    stage.clear_children
                elsif stage.children.size > 1
                    scroll.set_content(stage)
                end
                scroll
            end

            # Create a list box with selectable items
            #
            # Example:
            #   combo_box(items: ["Apple", "Banana", "Cherry"]) do |index, value|
            #     puts "Selected: #{value} at index #{index}"
            #   end
            def combo_box(
                items : Array(String) = [] of String,
                selected : Int32 = 0,
                width : Float64? = nil,
                id : String? = nil,
                text_background_color : Color? = nil,
                text_background_colors : Array(Color)? = nil,
                &block : Int32, String -> Nil
            ) : ComboBox
                widget = ComboBox.new(
                    items: items,
                    selected: selected,
                    width: width,
                    id: id,
                    text_background_color: text_background_color,
                    text_background_colors: text_background_colors,
                    &block
                )
                attach(widget)
                widget
            end

            # Create a combo box without callback
            def combo_box(
                items : Array(String) = [] of String,
                selected : Int32 = 0,
                width : Float64? = nil,
                id : String? = nil,
                text_background_color : Color? = nil,
                text_background_colors : Array(Color)? = nil
            ) : ComboBox
                widget = ComboBox.new(
                    items: items,
                    selected: selected,
                    width: width,
                    id: id,
                    text_background_color: text_background_color,
                    text_background_colors: text_background_colors
                )
                attach(widget)
                widget
            end

            # Two-way binding: adopt a caller-owned Source(Int32) as the combo's selected INDEX — a pick
            # writes it directly (no callback, no rebuild); derive the value via `items[idx]`. `bind:` is
            # required (disambiguates from the Int32-seed forms) and index-only (non-editable; on the ctor
            # `bind:` + editable/non-default selected: raises). `on_select` is an optional side-effect.
            def combo_box(
                items : Array(String),
                bind : Source(Int32),
                width : Float64? = nil,
                id : String? = nil,
                text_background_color : Color? = nil,
                text_background_colors : Array(Color)? = nil,
                on_select : Proc(Int32, String, Nil)? = nil,
            ) : ComboBox
                widget = ComboBox.new(
                    items: items,
                    bind: bind,
                    width: width,
                    id: id,
                    text_background_color: text_background_color,
                    text_background_colors: text_background_colors,
                    on_select: on_select,
                )
                attach(widget)
                widget
            end

            # Multi-select combo box — `selected` is a Set(Int32).
            # `selected` is REQUIRED (no default) so a bare `combo_box(items: …)`
            # stays unambiguously the Int32 path.
            # The block receives the COMPLETE new selection `(Set(Int32))` after any
            # change (toggle / select-all / body select-one) — just store it.
            def combo_box(
                items : Array(String),
                selected : Set(Int32),
                width : Float64? = nil,
                id : String? = nil,
                summary : (Set(Int32) -> String)? = nil,
                text_background_colors : Array(Color)? = nil,
                &block : Set(Int32) -> Nil
            ) : MultiComboBox
                widget = MultiComboBox.new(
                    items: items,
                    selected: selected,
                    width: width,
                    id: id,
                    summary: summary,
                    text_background_colors: text_background_colors,
                    &block
                )
                attach(widget)
                widget
            end

            # Multi-select combo box without callback
            def combo_box(
                items : Array(String),
                selected : Set(Int32),
                width : Float64? = nil,
                id : String? = nil,
                summary : (Set(Int32) -> String)? = nil,
                text_background_colors : Array(Color)? = nil
            ) : MultiComboBox
                widget = MultiComboBox.new(
                    items: items,
                    selected: selected,
                    width: width,
                    id: id,
                    summary: summary,
                    text_background_colors: text_background_colors
                )
                attach(widget)
                widget
            end

            # Create an expanded wrapper that fills remaining space in HStack/VStack
            #
            # Example:
            #   hstack do
            #     text("Label")
            #     expanded { text_input(id: "main") }  # Fills remaining width
            #   end
            def expanded(id : String? = nil, fill_area : Bool = false, flex : Int32 = 1, fit : Expanded::Fit = Expanded::Fit::Tight, &block) : Expanded
                exp = Expanded.new(id: id, fill_area: fill_area, flex: flex, fit: fit)
                current_container.add_child(exp)
                with_container(exp, &block)
                exp
            end

            # Create a spacer that fills remaining space
            #
            # Spacer is just an empty Expanded - it takes up remaining space
            # without containing any visible content. A stack holding one fills a
            # bounded main axis, in its measure as in its layout (the row reaches its
            # parent's width); on an unbounded main axis the spacer takes nothing.
            #
            # Usage:
            #   hstack do
            #     text("Left")
            #     spacer              # Pushes right content to edge
            #     text("Right")
            #   end
            def spacer(flex : Int32 = 1) : Expanded
                exp = Expanded.new(flex: flex)
                current_container.add_child(exp)
                exp
            end

            # Create a flexible container that allocates space but doesn't force child to fill
            #
            # Like Expanded, but child uses its natural size within the allocated space.
            # This is sugar for expanded(fit: :loose)
            #
            # Usage:
            #   hstack do
            #     flexible { button("OK") }  # Gets space, button stays natural size
            #     expanded { content }       # Gets space AND fills it
            #   end
            def flexible(id : String? = nil, flex : Int32 = 1, &block) : Expanded
                expanded(id: id, flex: flex, fit: :loose, &block)
            end

            # Create a fitted container: shows its one child uniformly SCALED to fit the space it is given,
            # keeping its proportions - text rasterised at its final size (crisp), clicks landing where they
            # are drawn. The child is laid out at its natural size; no widget inside knows it is scaled.
            #
            # expanded decides how MUCH space; fitted scales its content into whatever it got. (Unrelated to
            # `expanded(fit:)`, which is about whether expanded's child fills its space.)
            #
            # Usage:
            #   window("Clock", 300, 120) do
            #     fitted { text(now) }              # no font_scale: the box sets the size
            #   end
            #
            #   vstack do
            #     text("Title")
            #     expanded(fill_area: true) { fitted { text(now) } }
            #   end
            #
            # Sizing (Flutter's FittedBox, BoxFit.contain): the factor is the largest that fits on every axis
            # the space bounds. Given more than the image needs (a window's single child), it centres the
            # image and leaves the rest showing what lies behind. In a stack, or anywhere its space is loose,
            # it takes only what the image needs and sits at the start of its slot - to give it all the space
            # AND centre it, wrap it: `expanded(fill_area: true) { fitted { } }`. A plain `expanded` fills
            # only the stack's own axis, so it does not centre. Keep a ticking text's length constant
            # (`%H:%M:%S`), or its width - and the factor - changes every tick.
            #
            # Refused inside (it raises on the layout that finds one, naming it, where it is and what to
            # do): anything that owns a layer - scroll_view, window_panel, layer / aligned_layer, popup,
            # another fitted. Put fitted around the content INSIDE a scroll view, not around the view.
            # recursive_grid is fine. Ctrl+zoom is cancelled inside a fitted that fills its space (a larger
            # text just fits at a smaller factor); popups and dropdowns opened from inside open at their
            # natural size. Takes exactly one child (wrap several in a vstack or hstack).
            #
            # Planned keyword args: `align:` (where the image sits in a larger box) and
            # `mode: :contain | :scale_down` (scale_down: never above the natural size).
            def fitted(id : String? = nil, &block) : Fitted
                fit = Fitted.new(id: id)
                current_container.add_child(fit)
                with_container(fit, &block)
                fit
            end

            # Create a recursive grid layout with automatic cell spanning
            #
            # Cells can contain widgets OR nested RecursiveGrids.
            # Nested grids automatically cause sibling cells to span.
            #
            # Example:
            #   recursive_grid(spacing: 5.0) do
            #     [
            #       [button("A") { }, button("B") { }],
            #       [button("C") { }, recursive_grid {
            #         [[button("D1") { }],
            #          [button("D2") { }]]
            #       }]
            #     ]
            #   end
            #   # Result: A and C span 2 rows because nested grid has 2 rows
            #
            # The block builds like any container's - every builder method, a vstack's children inside it - and its
            # value is the rows, each an array of cells, as its type says (`[[button(..)]]`, an
            # `Array(Array(Button))`, is one). What it builds at its top goes to a STAGE that only records it (a widget
            # no tree holds, adopting nothing), never into the container around the grid: each cell is built once,
            # without a parent, and the grid adopts every cell the rows name. A recorded widget whose parent is still the one it had
            # when recorded was built and placed in no row - that raises.
            def recursive_grid(
                id : String? = nil,
                spacing : Float64 = 0.0,
                border_color : Color? = nil,
                cell_background_color : Color? = nil,
                &block : -> Array(Array(Widget))
            ) : RecursiveGrid
                stage = GridStage.shared
                mark = stage.mark
                begin
                    content = with_container(stage) { yield }
                    raise "recursive_grid: two grid builds interleaved (builds run on the GUI thread, one at a time)" if stage.mark < mark
                    grid = RecursiveGrid.new(content: content, id: id, spacing: spacing, cell_background_color: cell_background_color)
                    left = stage.unplaced_since(mark)
                ensure
                    stage.drop_since(mark) # what this block recorded goes; an outer grid's block keeps its own
                end
                if left
                    left = left.map { |w| w.id ? "#{w.class.name.split("::").last} #{w.id.inspect}" : w.class.name.split("::").last }
                    raise "recursive_grid: #{left.size} widget(s) built in the block and placed in no row (#{left.join(", ")}) - " \
                          "a grid's block must return every widget it builds in a row"
                end
                grid.border_color = border_color
                current_container.add_child(grid)
                grid
            end

            # Create a window with title, size and content defined in block
            #
            # `resizable: false` opens the OS window at `width` x `height` without a resize border or a maximize
            # button. It is read when the window opens: a later build that changes it changes nothing. A size the
            # window manager imposes anyway (a tiling one) is laid out as any resize is. In the browser it has no
            # effect (there is no OS window).
            #
            # Example:
            #   window("My App", 800, 600) do
            #     vstack do
            #       text("Hello")
            #     end
            #   end
            #   window("Fixed", 400, 300, resizable: false) { text("Hello") }
            def window(title : String, width : Int32, height : Int32, id : String? = nil, resizable : Bool = true, &block) : Window
                win = Window.new(title, width, height, id: id, resizable: resizable)
                with_container(win) { yield } # widgets created in the block are added via add_child()
                win
            end

            # The window this build is inside - the innermost on this builder's container stack; nil outside
            # `window(...)`. Per builder: a Widget building with the DSL has its own stack and sees none.
            private def current_window : Window?
                @container_stack.try(&.reverse_each.find(&.is_a?(Window))).try(&.as(Window))
            end

            # Create a text widget and add it to the current container
            #
            # Example:
            #   text("Hello", id: "greeting", font_scale: 2)
            def text(
                content : String,
                id : String? = nil,
                font_scale : Int32 = 0,
                color : ThemeColor? = nil,
                background_color : Color? = nil,
                padding : Float64 = 0.0
            ) : Text
                widget = Text.new(content, id: id, font_scale: font_scale, color: color, background_color: background_color, padding: padding)
                current_container.add_child(widget)
                widget
            end

            # Create a button widget and add it to the current container
            #
            # Example:
            #   button("Click me", id: "btn") { @count += 1 }
            #   button("Save", id: "save", user_data: {:hover_text => "Save file"}) { save() }
            def button(
                label : String,
                shortcut : String? = nil,
                id : String? = nil,
                font_scale : Int32 = 0,
                text_color : ThemeColor? = nil,
                background_color : ThemeColor? = nil,
                border_color : ThemeColor? = nil,
                text_align : TextAlign = TextAlign::Center,
                padding : Float64 = 10.0,
                user_data : Hash(Symbol, String)? = nil,
                &block : -> Nil
            ) : Button
                widget = Button.new(
                    label,
                    shortcut: shortcut,
                    id: id,
                    font_scale: font_scale,
                    text_color: text_color,
                    background_color: background_color,
                    border_color: border_color,
                    text_align: text_align,
                    padding: padding,
                    &block
                )
                widget.user_data = user_data if user_data
                current_container.add_child(widget)
                widget
            end

            # Create a statusbar widget
            #
            # Example:
            #   statusbar("Ready", id: "status")
            #
            # To make it dynamic, use on_hover_change callback:
            #   status = statusbar("Ready", id: "status")
            #   on_hover_change do
            #     if widget = hovered_widget
            #       status.text = widget.user_data["hover_text"]? || "Ready"
            #     else
            #       status.text = "Ready"
            #     end
            #   end
            def statusbar(
                text : String = "Ready",
                id : String? = nil,
                font_scale : Int32 = -1,
                text_color : Color? = nil,
                background_color : Color? = nil,
                border_color : Color? = nil,
                height : Float64 = 24.0,
                padding : Float64 = 5.0
            ) : StatusBar
                widget = StatusBar.new(
                    text: text,
                    id: id,
                    font_scale: font_scale,
                    text_color: text_color,
                    background_color: background_color,
                    border_color: border_color,
                    height: height,
                    padding: padding
                )
                current_container.add_child(widget)
                widget
            end

            # Image from a disk path (loaded at render time, relative to CWD).
            def image(path : String, id : String? = nil, tint : Color = Color.white,
                      width : Float64? = nil, height : Float64? = nil) : Image
                image(ImageSource.new(path), id: id, tint: tint, width: width, height: height)
            end

            # Image from a compile-time-embedded source (`embed_image`) — CWD-independent.
            def image(source : ImageSource, id : String? = nil, tint : Color = Color.white,
                      width : Float64? = nil, height : Float64? = nil) : Image
                widget = Image.new(source, id: id, tint: tint, width: width, height: height)
                current_container.add_child(widget)
                widget
            end

            # Create a boolean checkbox widget with manual control
            #
            # Example:
            #   state accepted : Bool = false
            #   checkbox("Accept terms", checked: self.accepted) do
            #     self.accepted = !self.accepted
            #   end
            def checkbox(
                label : String,
                checked : Bool,
                id : String? = nil,
                font_scale : Int32 = 0,
                text_color : Color? = nil,
                box_scale : Int32 = 0,
                box_color : Color? = nil,
                check_color : Color? = nil,
                spacing : Float64 = 8.0,
                background_color : Color? = nil,
                &block : -> Nil
            ) : Checkbox
                widget = Checkbox.new(
                    label,
                    checked: checked,
                    id: id,
                    font_scale: font_scale,
                    text_color: text_color,
                    box_scale: box_scale,
                    box_color: box_color,
                    check_color: check_color,
                    spacing: spacing,
                    background_color: background_color,
                    &block
                )
                current_container.add_child(widget)
                widget
            end

            # Create a tristate checkbox widget with manual control
            #
            # Example:
            #   state select_all : CheckState = CheckState::Unchecked
            #   checkbox("Select all", state: self.select_all) do
            #     self.select_all = case self.select_all
            #     when CheckState::Unchecked then CheckState::Checked
            #     when CheckState::Checked then CheckState::Indeterminate
            #     when CheckState::Indeterminate then CheckState::Unchecked
            #     end
            #   end
            def checkbox(
                label : String,
                state : CheckState,
                id : String? = nil,
                font_scale : Int32 = 0,
                text_color : Color? = nil,
                box_scale : Int32 = 0,
                box_color : Color? = nil,
                check_color : Color? = nil,
                spacing : Float64 = 8.0,
                background_color : Color? = nil,
                &block : -> Nil
            ) : Checkbox
                widget = Checkbox.new(
                    label,
                    check_state: state,
                    id: id,
                    font_scale: font_scale,
                    text_color: text_color,
                    box_scale: box_scale,
                    box_color: box_color,
                    check_color: check_color,
                    spacing: spacing,
                    background_color: background_color,
                    &block
                )
                current_container.add_child(widget)
                widget
            end

            # Macro for auto-toggle boolean checkbox over a plain `state` Bool (no block needed).
            # (`bind:` is reserved for two-way Source-adoption — see the `bind : Source(Bool)` overload.)
            #
            # Example:
            #   state accepted : Bool = false
            #   checkbox("Accept terms", toggle: accepted)
            #
            # Expands to:
            #   checkbox("Accept terms", checked: self.accepted) do
            #     self.accepted = !self.accepted
            #   end
            macro checkbox(label, toggle var_name, **options)
                checkbox({{label}}, checked: self.{{var_name.id}}, {{options.double_splat}}) do
                    self.{{var_name.id}} = !self.{{var_name.id}}
                end
            end

            # Two-way binding: adopt a caller-owned Source(Bool) as the checkbox's `checked` cell.
            # A click toggles the shared Source directly (no callback, no rebuild); any widget reading
            # the same Source updates. `on_click` is an optional side-effect. Boolean-only (no tristate).
            def checkbox(
                label : String,
                bind : Source(Bool),
                id : String? = nil,
                font_scale : Int32 = 0,
                text_color : Color? = nil,
                box_scale : Int32 = 0,
                box_color : Color? = nil,
                check_color : Color? = nil,
                spacing : Float64 = 8.0,
                background_color : Color? = nil,
                on_click : Proc(Nil)? = nil,
            ) : Checkbox
                widget = Checkbox.new(
                    label,
                    id: id,
                    font_scale: font_scale,
                    text_color: text_color,
                    box_scale: box_scale,
                    box_color: box_color,
                    check_color: check_color,
                    spacing: spacing,
                    background_color: background_color,
                    on_click: on_click,
                    bind: bind,
                )
                current_container.add_child(widget)
                widget
            end

            # Create a text input widget for single-line text entry
            #
            # Example:
            #   text_input(placeholder: "Username") { |v| @username = v }
            #   text_input(id: "email", width: 200.0, value: @email) { |v| @email = v }
            #   text_input(value: @name, user_data: {:hover_text => "Enter your name"}) { |v| @name = v }
            #
            # `bind:` (two-way binding to a caller-owned Source(String)) is NOT available with a
            # `&block` — the block form seeds a value + write-back callback instead. For a bound
            # input that also wants a side-effect, use the on_event overload: text_input(bind: src, on_event: …).
            def text_input(
                value : String = "",
                id : String? = nil,
                width : Float64? = nil,
                placeholder : String = "",
                font_scale : Int32 = 0,
                text_color : Color? = nil,
                background_color : Color? = nil,
                border_color : Color? = nil,
                focused_border_color : Color? = nil,
                placeholder_color : Color? = nil,
                padding : Float64 = 4.0,
                mode : TextInputMode = TextInputMode::FullEdit,
                user_data : Hash(Symbol, String)? = nil,
                multiline : Bool = false,
                &block : String -> Nil
            ) : TextInput
                widget = TextInput.new(
                    value: value,
                    id: id,
                    width: width,
                    placeholder: placeholder,
                    font_scale: font_scale,
                    text_color: text_color,
                    background_color: background_color,
                    border_color: border_color,
                    focused_border_color: focused_border_color,
                    placeholder_color: placeholder_color,
                    padding: padding,
                    mode: mode,
                    multiline: multiline,
                    &block
                )
                widget.user_data = user_data if user_data
                current_container.add_child(widget)
                widget
            end

            # Create a text input widget with an event callback, or with none (`on_event` left nil)
            # Events: Change, Submit (Enter), Cancel (Escape), Blur, ArrowUp, ArrowDown
            #
            # Example:
            #   text_input(value: name, on_event: ->(val : String, ev : TextInputEvent) {
            #     self.name = val if ev.change?
            #     self.submitted = val if ev.submit?
            #   })
            def text_input(
                value : String = "",
                id : String? = nil,
                width : Float64? = nil,
                placeholder : String = "",
                font_scale : Int32 = 0,
                text_color : Color? = nil,
                background_color : Color? = nil,
                border_color : Color? = nil,
                focused_border_color : Color? = nil,
                placeholder_color : Color? = nil,
                padding : Float64 = 4.0,
                mode : TextInputMode = TextInputMode::FullEdit,
                user_data : Hash(Symbol, String)? = nil,
                on_event : Proc(String, TextInputEvent, Nil)? = nil,
                bind : Source(String)? = nil,
                multiline : Bool = false
            ) : TextInput
                widget = TextInput.new(
                    value: value,
                    bind: bind,
                    id: id,
                    width: width,
                    placeholder: placeholder,
                    font_scale: font_scale,
                    text_color: text_color,
                    background_color: background_color,
                    border_color: border_color,
                    focused_border_color: focused_border_color,
                    placeholder_color: placeholder_color,
                    padding: padding,
                    mode: mode,
                    multiline: multiline
                )
                widget.on_event = on_event
                widget.user_data = user_data if user_data
                current_container.add_child(widget)
                widget
            end

            # Create a CPU monitor widget that displays process CPU usage
            #
            # Example:
            #   cpu_monitor
            #   cpu_monitor(font_scale: 3)
            #   cpu_monitor(font_scale: 3, text_color: Color.new(255, 0, 0, 255))
            def cpu_monitor(id : String? = nil, font_scale : Int32 = 0, text_color : Color = Theme.current.text_default) : CPUMonitor
                widget = CPUMonitor.new(id: id, font_scale: font_scale, text_color: text_color)
                current_container.add_child(widget)
                widget
            end

            # Create a floating window panel with content defined in block
            #
            # Example:
            #   window_panel("Tools", x: 50.0, y: 50.0, width: 200.0, height: 150.0, z_index: 1, closeable: true) do
            #     vstack do
            #       text("Panel content")
            #     end
            #   end
            def window_panel(
                title : String,
                x : Float64,
                y : Float64,
                width : Float64,
                height : Float64,
                z_index : Int32 = 0,
                closeable : Bool = true,
                draggable : Bool = true,
                resizable : Bool = true,
                id : String? = nil,
                home_focus : String? = nil,
                &block
            ) : WindowPanel
                # Auto-assign z_index based on panel order if using default (0)
                # This ensures the last panel created is topmost
                auto_z_index = z_index
                if auto_z_index == 0  # Using default value
                    existing_panels = current_container.children.count { |c| c.is_a?(WindowPanel) }
                    auto_z_index = existing_panels
                end

                panel = WindowPanel.new(title, x, y, width, height, z_index: auto_z_index, closeable: closeable, draggable: draggable, resizable: resizable, id: id)
                panel.home_focus_id = home_focus
                # Add panel to current container (usually Window)
                current_container.add_child(panel)
                # Build content inside panel context
                # Widgets created in block will be added as children via add_child()
                with_container(panel) { yield }
                panel
            end

            # Create a layer box with its own rendering layer
            #
            # Examples:
            #   # Full-window overlay with auto z-index
            #   layer { cpu_monitor }  # z=1, the window less its content padding
            #   layer { text("Overlay 2") }  # z=2, auto-increment
            #
            #   # Explicit positioning
            #   layer(x: 50.0, y: 50.0, width: 200.0, height: 100.0) do
            #     cpu_monitor
            #   end
            def layer(
                x : Float64? = nil,
                y : Float64? = nil,
                width : Float64? = nil,
                height : Float64? = nil,
                z_index : Int32 = 0,  # 0 = auto-increment
                background_color : Color = Color.new(0, 0, 0, 0),  # Fully transparent by default
                id : String? = nil,
                &block
            ) : LayerBox
                auto_z = layer_z_index(z_index)

                # Default to the window's content area (less CONTENT_PADDING) if dimensions not specified
                w = width
                h = height
                x_pos = x
                y_pos = y

                # Try to get window dimensions if parameters not specified
                if w.nil? || h.nil?
                    if current_container.is_a?(Window)
                        window = current_container.as(Window)
                        # Apply CONTENT_PADDING to match regular content area (unless explicit dimensions given)
                        # This makes user layers align with the content instead of window edges
                        content_padding = Window::CONTENT_PADDING
                        w ||= window.width.to_f64 - (content_padding * 2)
                        h ||= window.height.to_f64 - (content_padding * 2)
                        x_pos ||= content_padding
                        y_pos ||= content_padding
                    else
                        # Fallback if not in Window context
                        w ||= 400.0
                        h ||= 300.0
                        x_pos ||= 0.0
                        y_pos ||= 0.0
                    end
                end

                # Ensure all values are non-nil
                x_pos ||= 0.0
                y_pos ||= 0.0

                box = LayerBox.new(x_pos, y_pos, w, h, z_index: auto_z, id: id)
                box.background_color = background_color
                # Add to current container (usually Window)
                current_container.add_child(box)
                # Build content inside layer context
                with_container(box) { yield }
                box
            end

            # Create an aligned layer box that auto-positions based on alignment
            #
            # Examples:
            #   # Top-right overlay with 10px margin
            #   aligned_layer(align: Alignment::TopRight, margin: 10.0) do
            #     cpu_monitor
            #   end
            #
            #   # Bottom-center status bar, 50% width
            #   aligned_layer(
            #       align: Alignment::BottomCenter,
            #       width: Percent.of(50),
            #       height: 30.0,
            #       margin: 20.0
            #   ) do
            #     text("Status: Ready")
            #   end
            def aligned_layer(
                align : Alignment,
                width : SizeSpec = nil,
                height : SizeSpec = nil,
                margin : Float64 = 0.0,
                z_index : Int32 = 0,
                background_color : Color = Color.new(0, 0, 0, 0),
                id : String? = nil,
                &block
            ) : LayerBox
                auto_z = layer_z_index(z_index)

                # Resolve initial pixel dimensions from specs for LayerBox constructor
                initial_width = case width
                                when Float64 then width
                                else nil
                                end
                initial_height = case height
                                 when Float64 then height
                                 else nil
                                 end

                box = LayerBox.new(
                    0.0, 0.0,  # its place when unaligned; an aligned box places itself in its layout
                    initial_width, initial_height,
                    z_index: auto_z,
                    id: id,
                    alignment: align,
                    width_spec: width,
                    height_spec: height,
                    margin: margin
                )
                box.background_color = background_color

                # Add to current container (usually Window)
                current_container.add_child(box)

                # Build content inside layer context
                with_container(box) { yield }
                box
            end

            # Create a popup overlay at a specific position
            #
            # Popups are floating containers without chrome (no title bar/drag/resize).
            # Useful for dialogs, tooltips, context menus.
            #
            # Example:
            #   if show_popup
            #     popup(x: 100.0, y: 50.0, padding: 15.0) do
            #       text("Popup content")
            #       button("Close") { self.show_popup = false }
            #     end
            #   end
            def popup(
                x : Float64,
                y : Float64,
                width : Float64? = nil,
                height : Float64? = nil,
                padding : Float64 = 10.0,
                background_color : Color? = nil,
                border_color : Color? = nil,
                z_index : Int32 = 1000,
                id : String? = nil,
                &block
            ) : Popup
                popup_widget = Popup.new(
                    width: width,
                    height: height,
                    padding: padding,
                    background_color: background_color,
                    border_color: border_color,
                    z_index: z_index,
                    id: id
                )

                # Store target position
                popup_widget.target_x = x
                popup_widget.target_y = y

                # Build content inside popup context
                with_container(popup_widget) { yield }

                # Add popup as regular child (NOT overlay)
                # Overlays persist across rebuilds, but DSL popups should
                # disappear when their condition becomes false
                attach(popup_widget)

                popup_widget
            end

            # Create a menubar with menus defined in block
            #
            # Example:
            #   menubar do
            #     menu("File") do
            #       menu_item("New", "Ctrl+N") { new_file() }
            #     end
            #   end
            def menubar(id : String? = nil, &block) : MenuBar
                bar = MenuBar.new(id: id)
                # Add to parent container
                current_container.add_child(bar)
                with_container(bar, &block)
                bar
            end

            # Create a menu with menu items defined in block
            #
            # Example:
            #   menu("File") do
            #     menu_item("New", "Ctrl+N") { new_file() }
            #   end
            def menu(label : String, id : String? = nil, &block) : Menu
                m = Menu.new(label, id: id)
                current_container.add_child(m)
                with_container(m, &block)
                m
            end

            # Create a menu item with optional shortcut and checkable state
            #
            # Example:
            #   menu_item("Copy", "Ctrl+C") { copy() }
            #   menu_item("Dark Mode", checked: self.dark_mode) { toggle_dark_mode() }
            def menu_item(
                label : String,
                shortcut : String? = nil,
                checked : Bool? = nil,
                checkable : Bool = false,
                check_state : CheckState? = nil,
                tristate : Bool = false,
                id : String? = nil,
                &block : -> Nil
            ) : MenuItem
                item = MenuItem.new(label, shortcut, checked, checkable, check_state, tristate, id: id, &block)
                current_container.add_child(item)
                item
            end

            # Create a menu item without block: its action is set later (on_click_action), or it just shows. The shortcut
            # it shows clicks it all the same, whatever its action is by then (ShortcutManager).
            def menu_item(
                label : String,
                shortcut : String? = nil,
                checked : Bool? = nil,
                checkable : Bool = false,
                check_state : CheckState? = nil,
                tristate : Bool = false,
                id : String? = nil
            ) : MenuItem
                item = MenuItem.new(label, shortcut, checked, checkable, check_state, tristate, id: id)
                current_container.add_child(item)
                item
            end

            # Create a separator in a menu
            #
            # Example:
            #   separator
            def separator(id : String? = nil) : Separator
                sep = Separator.new(id: id)
                current_container.add_child(sep)
                sep
            end

            # Create a draggable container that wraps content
            #
            # Example:
            #   draggable(data: TextDragData.new("Task A")) do
            #     hstack(padding: 8.0, background_color: blue) do
            #       text("Task A")
            #     end
            #   end
            def draggable(data : DragData?, id : String? = nil, &block) : DraggableBox
                box = DraggableBox.new(data, id: id)
                current_container.add_child(box)
                with_container(box, &block)
                box
            end

            # Create a drop zone container with content block
            # Background changes from background_color to hover_color when dragging over
            # `on_drop` gets the dropped data and the WINDOW point (to place a menu or popup there)
            #
            # Example:
            #   drop_zone(accept_types: ["text"], on_drop: ->(d : DragData, p : Vec2) { puts d }) do
            #     vstack(padding: 8.0) { text("Drop here") }
            #   end
            def drop_zone(
                accept_types : Array(String),
                on_drop : Proc(DragData, Vec2, Nil)? = nil,
                background_color : ThemeColor? = Theme.ref(&.dropzone_background), # live; pass nil for no bg
                hover_color : ThemeColor? = nil,
                id : String? = nil,
                &block
            ) : DropZoneBox
                box = DropZoneBox.new(accept_types, on_drop, background_color, hover_color, id: id)
                current_container.add_child(box)
                with_container(box, &block)
                box
            end

            # Add an arbitrary widget to the current container
            #
            # Example:
            #   widget(MyCustomWidget.new("data"))
            def widget(w : Widget) : Widget
                current_container.add_child(w)
                w
            end

            # Execute block with the given container as the current context
            # Widgets created in the block are automatically added to this container. The stack it pushes onto is
            # the one every builder reads (a widget building with the DSL at its bottom), whether or not the container
            # joined one first (popup joins after its block, window never).
            private def with_container(container : Widget)
                ensure_container_stack
                stack = @container_stack ||= [] of Widget
                depth = stack.size
                stack.push(container)
                begin
                    yield
                ensure
                    # Back to the depth on entry: a build that raised inside a container leaves no stale window or
                    # container for the next build. One element at a time: `pop(n)` returns the popped ones in a new
                    # array, an allocation per container built.
                    (stack.size - depth).times { stack.pop }
                end
            end

            # A layer's z: as asked, or (0, the default) one above the container's layers so far - the root layer is 0
            private def layer_z_index(z_index : Int32) : Int32
                return z_index unless z_index == 0
                current_container.children.count { |c| c.is_a?(LayerBox) } + 1
            end

            # Put `widget` into the current container, if there is one (a widget building with the DSL is its own
            # outermost container; an App's build has none until its window)
            private def attach(widget : Widget) : Nil
                ensure_container_stack
                @container_stack.try(&.last?).try(&.add_child(widget))
            end

            # Get the current container (the innermost vstack in nested blocks)
            private def current_container : Widget
                ensure_container_stack
                stack = @container_stack
                raise "No container context - widgets must be created inside vstack { } block" if stack.nil? || stack.empty?
                stack.last
            end

            # Find the current WindowPanel in the container stack (for panel-specific shortcuts)
            private def find_current_panel : WindowPanel?
                return nil unless stack = @container_stack
                stack.reverse_each do |widget|
                    return widget.as(WindowPanel) if widget.is_a?(WindowPanel)
                end
                nil
            end

            # A tab strip over a set of pages. Every page is built; only the active one is laid
            # out — so the hidden pages' widgets stay findable; being hidden, they do not act (see Tabs).
            #
            #   tabs(id: "views") do
            #     tab("Perspective") { ... }
            #     tab("Config")      { ... }
            #   end
            def tabs(id : String? = nil, active : Int32 = 0, &block) : Tabs
                widget = Tabs.new(id: id, active: active)
                attach(widget)
                with_container(widget, &block)
                widget
            end

            # One page of the enclosing `tabs`. The page is a vstack, so its block reads like any
            # other container's.
            def tab(text : String, id : String? = nil, spacing : Float64 = 5.0, padding : Float64 = 5.0, &block) : TabPage
                ensure_container_stack
                owner = @container_stack.not_nil!.last?
                # A precondition, not a fallback: a `tab` outside `tabs` has nowhere to go, and
                # silently dropping it would lose the page AND its shortcuts.
                raise "tab(\"#{text}\") must be used inside a tabs block" unless owner.is_a?(Tabs)
                page = TabPage.new(id: id, spacing: spacing, padding: padding)
                owner.add_tab(text, page)
                with_container(page, &block)
                page
            end

            def tree_node(
                header : String,
                expanded : Bool = false,
                id : String? = nil,
                font_scale : Int32 = 0,
                text_color : Color? = nil,
                indicator_color : Color? = nil,
                &block
            ) : TreeNode
                widget = TreeNode.new(
                    header,
                    expanded: expanded,
                    id: id,
                    font_scale: font_scale,
                    text_color: text_color,
                    indicator_color: indicator_color
                )
                attach(widget)
                with_container(widget, &block)
                widget
            end

            # Register a keyboard shortcut with the ShortcutManager, its action the block - the app's own, its context's
            # act (it runs while its panel, else the window, acts); the shortcut a button or menu item SHOWS needs none: it follows the widget into the tree
            # (ShortcutManager). Note: ShortcutManager is initialized by the renderer, so an action registers in a build
            # after the renderer is running: a build before it registers none, the next rebuild does.
            private def register_shortcut(shortcut_str : String, &block : -> Nil)
                # Not yet initialized during the first build (before the renderer starts) — skip;
                # the app's actions register on the first rebuild after. Predicate, not a blanket rescue, so a
                # real error in register() below still surfaces.
                return unless manager = Widget.shortcut_manager?

                # Determine context: Panel (inside a WindowPanel) or Global (root-level)
                if panel = find_current_panel
                    # Inside a panel — panel-scoped (even if inside that panel's menubar)
                    manager.register(shortcut_str, ShortcutContext::Panel, panel, &block)
                else
                    # Root-level (including root menubar) — global
                    manager.register(shortcut_str, ShortcutContext::Global, nil, &block)
                end
            end
        end

        # The stage a DSL grid's block builds into: it RECORDS what the builder adds, each with the parent it had then,
        # and adopts nothing - the grid adopts the cells (one adopt per cell, as with constructors). Its own list stays
        # empty. A widget only because the container stack holds widgets; ONE for every grid build (a widget per build
        # was most of a grid build's bytes): a nested grid's block records after its outer one's and drops its own.
        # Assumes grid builds nest (LIFO) on one fiber, like the library's other build state; `recursive_grid` raises
        # when one found its record cut below its mark.
        private class GridStage < VStack
            class_getter(shared : GridStage) { GridStage.new }
            @recorded = [] of {Widget, Widget?}

            def mark : Int32
                @recorded.size
            end

            def drop_since(mark : Int32) : Nil
                @recorded.truncate(0, mark) if @recorded.size > mark
            end

            def add_child(child : Widget) : Nil
                @recorded << {child, child.parent}
            end

            # The widgets recorded from `mark` on whose parent is still the one they had then (each once), nil for none
            def unplaced_since(mark : Int32) : Array(Widget)?
                left = nil
                @recorded.each(start: mark, count: @recorded.size - mark) do |(w, was)|
                    (left ||= [] of Widget) << w if w.parent.same?(was) && !left.try(&.includes?(w))
                end
                left
            end
        end
    end

    # Auto-include DSL methods in all widgets for nested widget construction
    abstract class Widget
        include DSL::BuilderMethods

        # Override in subclasses to build children using DSL methods
        # DSL methods auto-setup container stack when called from a Widget
        def build
            # Empty default - override in subclasses
        end
    end
end
