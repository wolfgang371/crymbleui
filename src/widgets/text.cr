require "../core/widget"
require "../core/types"
require "../core/font_scalable"
require "../dsl/primitive_builder"

module CrymbleUI
    # Text widget for displaying text
    class Text < Widget
        include PrimitiveBuilder
        include FontScalable

        # Visual properties
        reactive_property text : String
        theme_property color, text_default # live theme color (nil = follow Theme.current; explicit wins)
        reactive_property background_color : Color?
        reactive_property padding : Float64 = 0.0

        def initialize(
            text : String,
            id : String? = nil,
            font_scale : Int32 = 0,
            color : ThemeColor? = nil,
            background_color : Color? = nil,
            padding : Float64 = 0.0
        )
            @text = Source(String).new(text)
            @background_color = Source(Color?).new(background_color)
            @padding = Source(Float64).new(padding)
            @color = color
            @font_scale.set(font_scale)
            super(id: id)
        end

        # Override label for path_id generation
        def label : String?
            text
        end

        # Measure the text size using proper text measurement (a measure of the same string at the same revision and
        # font answers from the held answer: Widget#answer_query's memo)
        def perform_measure(constraints : BoxConstraints) : Size
            text_size = measure_text(text, font_size)
            width = text_size.width + padding * 2
            height = text_size.height + padding * 2

            # Constrain to box constraints
            constrained = constraints.constrain(Size.new(width, height))
            constrained
        end

        # Layout the text at the given position
        include LeafLayout

        # Generate primitives for rendering
        # Primitives are in widget-local coordinates (0,0 origin)
        # Renderer will add widget.bounds offset when drawing
        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
            primitives do
                # each field read once (a read in a node registers it both ways)
                bg = background_color
                pad = padding
                label = text
                scale = font_scale
                fill_background(bounds, bg) if bg
                # Anchored as a BLOCK: measure_text reserves a slot per line now, and
                # anchoring that taller box by a single line's centring would leave a gap
                # above and hang the last line out of a box exactly tall enough to hold it.
                # Identical to vcentered_text_y for a single line, at every box height.
                text_y = vcentered_block_y(bounds.height - pad * 2, TextLines.count(label), scale, pad)
                # Say so where the label is cut, BEFORE the clip so the band sits behind the
                # glyphs — but ONLY when this Text paints its own background.
                #
                # With no background of its own a Text paints nothing and sits on whatever its
                # parent painted, which it cannot see. Deriving against the panel colour would
                # be asserting a backdrop rather than measuring one: embrace puts bare Texts
                # inside DropZoneBoxes filled with the field-class colours, none of which is
                # panel.background, so the floor would be computed against a colour that is
                # never on screen and the band could land below 3:1 — invisible, which is worse
                # than absent. A widget that cannot see its backdrop does not get to claim a
                # contrast floor, so it draws no marker.
                if bg
                    mark_clipped_text(
                        clipped_text_bands(Rect.new(pad, text_y, bounds.width - pad * 2, font_size),
                            0.0, measure_text(label, font_size).width),
                        on: bg)
                end
                # X-only clip to the text's own box. At the default padding of 0.0 the box IS
                # the bounds and this is a no-op; with padding it stops a long label running
                # into the gutter it reserved. Y stays unclipped — the glyphs may legitimately
                # overhang a box shorter than the font. The background above is outside it.
                clipped(Rect.new(pad, 0.0, bounds.width - pad * 2, bounds.height), within: Rect.new(0.0, 0.0, bounds.width, bounds.height)) do
                    draw_text(label, Vec2.new(pad, text_y), color, scale)
                end
            end
        end

        # Text is display-only (not clickable) - pass clicks through to layers below
        def hit_test(point : Vec2) : Widget?
            nil
        end
    end
end
