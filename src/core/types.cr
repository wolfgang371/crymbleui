module CrymbleUI
    # The largest coordinate or extent that can be PAINTED, in absolute (content or window) pixels: 2^29. Every
    # paint expression converts to Int32 (2^31), and the worst of them sums three such terms (the foreground pass,
    # the slot walks: measured to overflow at 7.158e8 = 2^31 / 3), so 3 x 2^29 < 2^31 keeps each within Int32. It
    # is also a content-height limit: about 18M rows of 30 px. Geometry past it is skipped, not painted
    # (Rect#paintable?).
    MAX_PAINT_COORD = 536_870_912.0

    # The widest or tallest a single widget can be RENDERED. Not a policy — it is the driver's
    # texture limit, and the span arithmetic would overflow on an INFINITY/MAX bound
    # besides. A widget larger than this is drawn truncated, so anything that CHOOSES a size
    # (content sizing, a resize gesture) should stop here rather than ask for pixels that will
    # never appear: past this point a cell would lose content while its cut marker, which
    # compares text against the box it was given, still reported everything as fitting.
    MAX_WIDGET_SPAN = 16384.0
    # The same limit as a device span: what a SCALED span is clamped to, the most a layer may extend (a layer
    # over it is not painted) and the most its backend is allocated at
    MAX_TEXTURE_SPAN = MAX_WIDGET_SPAN.to_i32

    # 2D vector for positions and offsets
    struct Vec2
        property x : Float64
        property y : Float64

        def initialize(@x : Float64, @y : Float64)
        end

        def initialize(x : Int32, y : Int32)
            @x = x.to_f64
            @y = y.to_f64
        end

        def +(other : Vec2) : Vec2
            Vec2.new(@x + other.x, @y + other.y)
        end

        def -(other : Vec2) : Vec2
            Vec2.new(@x - other.x, @y - other.y)
        end

        def *(scalar : Float64) : Vec2
            Vec2.new(@x * scalar, @y * scalar)
        end

        def /(scalar : Float64) : Vec2
            Vec2.new(@x / scalar, @y / scalar)
        end

        def ==(other : Vec2) : Bool
            @x == other.x && @y == other.y
        end

        def distance_to(other : Vec2) : Float64
            Math.sqrt((other.x - @x) ** 2 + (other.y - @y) ** 2)
        end

        def to_s(io : IO)
            io << "Vec2(#{@x}, #{@y})"
        end

        def self.zero : Vec2
            Vec2.new(0.0, 0.0)
        end
    end

    # Size with width and height
    struct Size
        property width : Float64
        property height : Float64

        def initialize(@width : Float64, @height : Float64)
        end

        def initialize(width : Int32, height : Int32)
            @width = width.to_f64
            @height = height.to_f64
        end

        def ==(other : Size) : Bool
            @width == other.width && @height == other.height
        end

        def area : Float64
            @width * @height
        end

        def aspect_ratio : Float64
            @width / @height
        end

        def is_empty? : Bool
            @width <= 0.0 || @height <= 0.0
        end

        # Can a widget or layer of this size be painted: both extents positive and within MAX_PAINT_COORD.
        # Written as what a size must be, so NaN fails every term and an infinity fails the bound. The gate is
        # this, not `!is_empty?`: that lets NaN and infinity through.
        def paintable? : Bool
            @width > 0.0 && @width <= MAX_PAINT_COORD && @height > 0.0 && @height <= MAX_PAINT_COORD
        end

        # Empty in either axis - zero, or less than a pixel below it: nothing to paint, and nothing wrong (a
        # collapsed section, a closed panel; a layout's subtraction leaves rounding noise under zero, measured
        # 3.55e-15). Every other way to fail paintable? - a pixel or more below zero, non-finite, out of range -
        # is BAD geometry, which a gate reports as it skips it. NaN is in neither interval.
        def empty_extent? : Bool
            (@width > -1.0 && @width <= 0.0) || (@height > -1.0 && @height <= 0.0)
        end

        def contains(other : Size) : Bool
            @width >= other.width && @height >= other.height
        end

        def to_s(io : IO)
            io << "Size(#{@width}, #{@height})"
        end

        def self.zero : Size
            Size.new(0.0, 0.0)
        end

        def self.infinite : Size
            Size.new(Float64::INFINITY, Float64::INFINITY)
        end
    end

    # Rectangle defined by position and size
    struct Rect
        property position : Vec2
        property size : Size

        def initialize(@position : Vec2, @size : Size)
        end

        def initialize(x : Float64, y : Float64, width : Float64, height : Float64)
            @position = Vec2.new(x, y)
            @size = Size.new(width, height)
        end

        def x : Float64
            @position.x
        end

        def y : Float64
            @position.y
        end

        def width : Float64
            @size.width
        end

        def height : Float64
            @size.height
        end

        def left : Float64
            @position.x
        end

        def top : Float64
            @position.y
        end

        def right : Float64
            @position.x + @size.width
        end

        def bottom : Float64
            @position.y + @size.height
        end

        def center : Vec2
            Vec2.new(
                @position.x + @size.width / 2,
                @position.y + @size.height / 2
            )
        end

        # Half-open, [left, right) x [top, bottom): input follows paint (RENDERING_LAWS). An empty rect holds no
        # point, and an edge two siblings share belongs to the right/lower one, whose pixels start there.
        # Points only: intersects and contains? stay closed (a damage rect that touches a widget repaints it).
        def contains_point(point : Vec2) : Bool
            point.x >= left && point.x < right &&
                point.y >= top && point.y < bottom
        end

        def intersects(other : Rect) : Bool
            !(right < other.left || left > other.right ||
                bottom < other.top || top > other.bottom)
        end

        # The overlap of the two rects, or nil when there is none. Unlike `intersects`, rects that only touch
        # (a shared edge) have no intersection: it would be empty.
        def intersection(other : Rect) : Rect?
            l = {left, other.left}.max
            t = {top, other.top}.max
            r = {right, other.right}.min
            b = {bottom, other.bottom}.min
            Rect.new(l, t, r - l, b - t) if r > l && b > t
        end

        # The smallest rect covering both.
        def union(other : Rect) : Rect
            l = {left, other.left}.min
            t = {top, other.top}.min
            Rect.new(l, t, {right, other.right}.max - l, {bottom, other.bottom}.max - t)
        end

        # Is `other` fully contained within this rect (inclusive of edges)?
        def contains?(other : Rect) : Bool
            other.left >= left && other.top >= top &&
                other.right <= right && other.bottom <= bottom
        end

        def ==(other : Rect) : Bool
            @position == other.position && @size == other.size
        end

        # Can this rect be painted: its origin within MAX_PAINT_COORD of zero and its size paintable (see
        # Size#paintable?). Written positively, so a NaN origin fails too - the pixel conversion raises on it.
        def paintable? : Bool
            x.abs <= MAX_PAINT_COORD && y.abs <= MAX_PAINT_COORD && @size.paintable?
        end

        def to_s(io : IO)
            io << "Rect(#{x}, #{y}, #{width}, #{height})"
        end

        def self.zero : Rect
            Rect.new(Vec2.zero, Size.zero)
        end
    end

    # RGBA color
    struct Color
        property r : UInt8
        property g : UInt8
        property b : UInt8
        property a : UInt8

        def initialize(@r : UInt8, @g : UInt8, @b : UInt8, @a : UInt8 = 255_u8)
        end

        def initialize(r : Int32, g : Int32, b : Int32, a : Int32 = 255)
            @r = r.to_u8
            @g = g.to_u8
            @b = b.to_u8
            @a = a.to_u8
        end

        # Create from hex string "#RRGGBB" or "#RRGGBBAA"
        def self.from_hex(hex : String) : Color
            hex = hex.lchop('#')

            r = hex[0..1].to_u8(16)
            g = hex[2..3].to_u8(16)
            b = hex[4..5].to_u8(16)
            a = hex.size == 8 ? hex[6..7].to_u8(16) : 255_u8

            Color.new(r, g, b, a)
        end

        def to_hex : String
            if @a == 255_u8
                "#%02X%02X%02X" % [@r, @g, @b]
            else
                "#%02X%02X%02X%02X" % [@r, @g, @b, @a]
            end
        end

        def with_alpha(alpha : UInt8) : Color
            Color.new(@r, @g, @b, alpha)
        end

        # The text colour of a disabled control (a third of the alpha). Text of an inactive control is exempt from the
        # contrast floors (WCAG 1.4.3 / 1.4.11), so it may fall below them; no non-text cue is dimmed with it.
        def dimmed : Color
            with_alpha((@a // 3).to_u8)
        end

        def ==(other : Color) : Bool
            @r == other.r && @g == other.g && @b == other.b && @a == other.a
        end

        def to_s(io : IO)
            io << to_hex
        end

        # Compact inspect for debugging (same as to_s - hex format)
        # Without this, Crystal prints: Color(@r=0, @g=120, @b=215, @a=255)
        # With this, Crystal prints: #0078D7 (90% less output in test failures)
        def inspect(io : IO)
            to_s(io)
        end

        def self.white : Color
            Color.new(255, 255, 255)
        end

        # Multiply RGB channels by scalar (clamped) - useful for brightness
        def *(scalar : Float64) : Color
            Color.new(
                (r * scalar).to_i.clamp(0, 255),
                (g * scalar).to_i.clamp(0, 255),
                (b * scalar).to_i.clamp(0, 255),
                a
            )
        end

        # Convert to HSV (h: 0-360, s: 0-1, v: 0-1)
        def to_hsv : {h: Float64, s: Float64, v: Float64, a: UInt8}
            r_norm = r / 255.0
            g_norm = g / 255.0
            b_norm = b / 255.0

            max = {r_norm, g_norm, b_norm}.max
            min = {r_norm, g_norm, b_norm}.min
            delta = max - min

            # Hue calculation
            h = if delta == 0
                0.0
            elsif max == r_norm
                60.0 * (((g_norm - b_norm) / delta) % 6)
            elsif max == g_norm
                60.0 * (((b_norm - r_norm) / delta) + 2)
            else # max == b_norm
                60.0 * (((r_norm - g_norm) / delta) + 4)
            end

            # Saturation
            s = max == 0 ? 0.0 : delta / max

            # Value
            v = max

            {h: h, s: s, v: v, a: a}
        end

        # Create from HSV - tuple form (symmetric with to_hsv)
        def self.from_hsv(hsv : {h: Float64, s: Float64, v: Float64, a: UInt8}) : Color
            from_hsv(hsv[:h], hsv[:s], hsv[:v], hsv[:a])
        end

        # Create from HSV - individual parameters
        def self.from_hsv(h : Float64, s : Float64, v : Float64, a : UInt8 = 255) : Color
            h = h % 360.0 # Wrap hue
            s = s.clamp(0.0, 1.0)
            v = v.clamp(0.0, 1.0)

            c = v * s
            x = c * (1 - ((h / 60.0) % 2 - 1).abs)
            m = v - c

            r_norm, g_norm, b_norm = case h
            when 0...60   then {c, x, 0.0}
            when 60...120 then {x, c, 0.0}
            when 120...180 then {0.0, c, x}
            when 180...240 then {0.0, x, c}
            when 240...300 then {x, 0.0, c}
            else               {c, 0.0, x}
            end

            Color.new(
                ((r_norm + m) * 255).to_i,
                ((g_norm + m) * 255).to_i,
                ((b_norm + m) * 255).to_i,
                a
            )
        end

        # Scale brightness (in HSV space)
        def scale_brightness(factor : Float64) : Color
            hsv = to_hsv
            Color.from_hsv(hsv[:h], hsv[:s], (hsv[:v] * factor).clamp(0.0, 1.0), hsv[:a])
        end

        # Scale saturation
        def scale_saturation(factor : Float64) : Color
            hsv = to_hsv
            Color.from_hsv(hsv[:h], (hsv[:s] * factor).clamp(0.0, 1.0), hsv[:v], hsv[:a])
        end

        # Darken (decrease value)
        def darken(amount : Float64 = 0.1) : Color
            scale_brightness(1.0 - amount)
        end

        # Smart highlight: adds brightness for dark colors, subtracts for bright colors
        # This ensures visible highlighting regardless of the base color's brightness
        def highlight(amount : Float64 = 0.15) : Color
            hsv = to_hsv
            new_v = if hsv[:v] > (1.0 - amount)
                      # Color is too bright to add, subtract instead
                      hsv[:v] - amount
                    else
                      hsv[:v] + amount
                    end
            Color.from_hsv(hsv[:h], hsv[:s], new_v.clamp(0.0, 1.0), hsv[:a])
        end

        # WCAG relative luminance. NOT HSV `value` — `to_hsv` reports the max channel, which
        # is a different quantity and the natural wrong turn here, since every other colour
        # operation in this struct is HSV-based.
        #
        # Raises on a translucent colour rather than returning a number that is quietly wrong:
        # luminance is only meaningful against a known compositing base, and the two backends
        # disagree about translucent fills (CrSFML alpha-blends, the test backend writes
        # opaquely), so a guess would be certified headless and wrong in production.
        def relative_luminance : Float64
            raise ArgumentError.new("relative_luminance needs an opaque color, got alpha #{@a}") unless @a == 255u8
            0.2126 * Color.linearize(@r) + 0.7152 * Color.linearize(@g) + 0.0722 * Color.linearize(@b)
        end

        # WCAG contrast ratio, order-independent: 1.0 (identical) .. 21.0 (black on white).
        def contrast_ratio(other : Color) : Float64
            a = relative_luminance
            b = other.relative_luminance
            hi, lo = a > b ? {a, b} : {b, a}
            (hi + 0.05) / (lo + 0.05)
        end

        # A NEUTRAL colour guaranteed to clear `min_ratio` against this one — the basis of a
        # marker that must stay visible on a background the library does not choose (a caller
        # tints a cell, a theme adds a colour later). Deriving beats any fixed token: no single
        # hue clears a floor against every backdrop an app might paint under it.
        #
        # Two candidate targets follow from the WCAG ratio; validity is computed FROM
        # `min_ratio`, never assumed, because the valid ranges shrink as the floor rises. They
        # overlap only while `min_ratio^2 <= 21`, and above that a mid-luminance backdrop has
        # NO valid neutral in either direction — so raise rather than return a near miss.
        #
        # Quantisation is directional (ceil the lighter candidate, floor the darker), i.e.
        # always AWAY from the backdrop. Rounding to nearest instead lands at 2.977:1 against a
        # 3.0 floor in the worst case: the 8-bit step is the difference between holding the
        # floor and missing it; a plain `(v * 255).to_u8` truncates, which is neither.
        def contrasting_neutral(min_ratio : Float64 = 4.5) : Color
            l = relative_luminance
            lighter = min_ratio * (l + 0.05) - 0.05
            darker = (l + 0.05) / min_ratio - 0.05
            if lighter <= 1.0
                Color.neutral(Color.delinearize_ceil(lighter))
            elsif darker >= 0.0
                Color.neutral(Color.delinearize_floor(darker))
            else
                raise ArgumentError.new(
                    "no neutral clears #{min_ratio}:1 against luminance #{l.round(4)} — " \
                    "the lighter/darker branches stop overlapping above #{Math.sqrt(21.0).round(4)}:1")
            end
        end

        # sRGB transfer function, 8-bit channel -> linear light.
        protected def self.linearize(c : UInt8) : Float64
            v = c.to_f64 / 255.0
            v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4
        end

        # Inverse transfer, linear light -> the real-valued 8-bit channel. For a NEUTRAL colour
        # the three WCAG weights sum to 1.0, so the channel's linear value IS the luminance and
        # this inversion is exact.
        protected def self.channel_for(luminance : Float64) : Float64
            v = luminance <= 0.0031308 ? luminance * 12.92 : 1.055 * (luminance ** (1.0 / 2.4)) - 0.055
            v * 255.0
        end

        protected def self.delinearize_ceil(luminance : Float64) : UInt8
            channel_for(luminance).ceil.clamp(0.0, 255.0).to_u8
        end

        protected def self.delinearize_floor(luminance : Float64) : UInt8
            channel_for(luminance).floor.clamp(0.0, 255.0).to_u8
        end

        protected def self.neutral(channel : UInt8) : Color
            Color.new(channel, channel, channel, 255u8)
        end
    end

    # Text alignment within widgets
    enum TextAlign
        Left
        Center
        Right
    end

    # Cursor types (renderer-agnostic)
    enum CursorType
        Arrow
        Text
        SizeHorizontal
        SizeVertical
        SizeNWSE
        SizeNESW
        SizeAll
    end

    # An edge of a rectangle, or a corner: the union of its two edges (None: neither). A WindowPanel's resize handle
    # (WindowPanel#get_resize_edge), and the window edge a bar docks to (Widget#docked_edge)
    @[Flags]
    enum ResizeEdge
        Top
        Bottom
        Left
        Right
        TopLeft     = Top | Left
        TopRight    = Top | Right
        BottomLeft  = Bottom | Left
        BottomRight = Bottom | Right
    end

    # Checkbox states for tristate checkboxes
    enum CheckState
        Unchecked
        Checked
        Indeterminate
    end

    # Blend modes for layer composition
    enum BlendMode
        Normal    # Standard alpha blending (default)
        Additive    # Add colors (for glow effects)
        Subtractive # Subtract colors (for darkening highlight on light bg)
        Multiply    # Multiply colors (for shadows)
    end

    # Alignment positions for layer-based widgets (LayerBox)
    # 9-point grid alignment relative to container bounds
    enum Alignment
        None          # Use explicit x, y (default - backward compatible)
        TopLeft
        TopCenter
        TopRight
        MiddleLeft
        Center
        MiddleRight
        BottomLeft
        BottomCenter
        BottomRight
    end

    # Percentage value for relative sizing (0.0-1.0 internally)
    struct Percent
        property value : Float64

        def initialize(@value : Float64)
        end

        # Factory method: Percent.of(50) → 50% → 0.5 internally
        def self.of(pct : Float64) : Percent
            Percent.new(pct / 100.0)
        end
    end

    # Size specification: pixels (Float64), percentage (Percent), or auto (Nil)
    alias SizeSpec = Float64 | Percent | Nil

    # Box constraints for layout
    struct BoxConstraints
        property min_width : Float64
        property max_width : Float64
        property min_height : Float64
        property max_height : Float64

        def initialize(
            @min_width : Float64 = 0.0,
            @max_width : Float64 = Float64::INFINITY,
            @min_height : Float64 = 0.0,
            @max_height : Float64 = Float64::INFINITY
        )
        end

        def self.tight(size : Size) : BoxConstraints
            BoxConstraints.new(
                min_width: size.width,
                max_width: size.width,
                min_height: size.height,
                max_height: size.height
            )
        end

        def self.loose(size : Size) : BoxConstraints
            BoxConstraints.new(
                min_width: 0.0,
                max_width: size.width,
                min_height: 0.0,
                max_height: size.height
            )
        end

        def self.expand : BoxConstraints
            BoxConstraints.new(
                min_width: Float64::INFINITY,
                max_width: Float64::INFINITY,
                min_height: Float64::INFINITY,
                max_height: Float64::INFINITY
            )
        end

        def is_tight? : Bool
            @min_width == @max_width && @min_height == @max_height
        end

        def is_bounded? : Bool
            @max_width.finite? && @max_height.finite?
        end

        def has_bounded_width? : Bool
            @max_width.finite?
        end

        def has_bounded_height? : Bool
            @max_height.finite?
        end

        def constrain(size : Size) : Size
            Size.new(
                constrain_width(size.width),
                constrain_height(size.height)
            )
        end

        def constrain_width(width : Float64) : Float64
            { {@min_width, width}.max, @max_width }.min
        end

        def constrain_height(height : Float64) : Float64
            { {@min_height, height}.max, @max_height }.min
        end

        def enforce(constraints : BoxConstraints) : BoxConstraints
            BoxConstraints.new(
                min_width: constrain_width(constraints.min_width),
                max_width: constrain_width(constraints.max_width),
                min_height: constrain_height(constraints.min_height),
                max_height: constrain_height(constraints.max_height)
            )
        end

        def tighten(width : Float64? = nil, height : Float64? = nil) : BoxConstraints
            BoxConstraints.new(
                min_width: width.nil? ? @min_width : { {width, @min_width}.max, @max_width }.min,
                max_width: width.nil? ? @max_width : { {width, @min_width}.max, @max_width }.min,
                min_height: height.nil? ? @min_height : { {height, @min_height}.max, @max_height }.min,
                max_height: height.nil? ? @max_height : { {height, @min_height}.max, @max_height }.min
            )
        end

        def loosen : BoxConstraints
            BoxConstraints.new(
                min_width: 0.0,
                max_width: @max_width,
                min_height: 0.0,
                max_height: @max_height
            )
        end

        def ==(other : BoxConstraints) : Bool
            @min_width == other.min_width &&
                @max_width == other.max_width &&
                @min_height == other.min_height &&
                @max_height == other.max_height
        end

        def to_s(io : IO)
            io << "BoxConstraints(w: #{@min_width}..#{@max_width}, h: #{@min_height}..#{@max_height})"
        end
    end
end
