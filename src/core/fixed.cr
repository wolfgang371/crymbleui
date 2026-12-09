require "./types"

module CrymbleUI
  # A value that cannot enter the layout grid (NaN, +-INFINITY, beyond MAX_PAINT_COORD) reached `Fixed.from`.
  # Layout code never lets it get that far: it asks `convertible?` / `BoxConstraints#input_fault` first and
  # routes such a value to the unpaintable channel (Widget#fault_layout!). Raised, it is a bug in that check.
  class FixedRangeError < Exception
  end

  # THE LAYOUT GRID's scalar: an Int64 count of 1/256 px.
  #
  # The library's own layout sums (the stacks, FlowLayout, ScrollView's overflow, ComboBoxPopup) run on it, so
  # measure and layout agree and a sum subtracted back is exact - in Float64 they differ by an ulp, which broke a
  # one-row flow onto two rows and painted a scrollbar with nothing to scroll. Why a type rather than Float64
  # values kept on the grid (whose sums would be exact too): every crossing is marked for the compiler (there is
  # no implicit conversion and no Float64 operator; `Fixed == 0.0` does not compile), `split` and `//` are exact
  # integer arithmetic, Int64 overflow raises, and `extent` / `BoxConstraints#input_fault` are the one place
  # where a value the grid cannot hold is decided.
  #
  # Crossings: in through `from` (checked, rounded half-up) or `extent` (a value that cannot be converted counts
  # as zero); out through `to_f64` (exact). Unbounded - INFINITY in a BoxConstraints - is `nil` (`Fixed?`) and is
  # converted by `from_bound` / `to_bound` only, so it never enters arithmetic.
  #
  # Widget authors need not use Fixed: `Layout.on_grid` is the public face of the grid (RENDERING_LAWS.md).
  struct Fixed
    include Comparable(Fixed)

    U     = 256_i64
    UF    = 256.0
    INV_U = 1.0 / 256.0 # exact: U is a power of two, so `raw * INV_U` is `raw / U`
    # The checked range: beyond MAX_PAINT_COORD nothing can be painted (Rect#paintable?), so a layout value there
    # is a bug upstream, reported, never clamped.
    LIMIT        = MAX_PAINT_COORD
    LIMIT_SCALED = MAX_PAINT_COORD * 256.0

    # Appended to every report of a value the grid cannot hold (Widget#fault_layout!, the unpaintable gates).
    REMEDY = "use Float64::INFINITY for unbounded; derive child constraints with {x, 0.0}.max"

    getter raw : Int64

    def initialize(@raw : Int64)
    end

    ZERO = Fixed.new(0_i64)

    # ---------------------------------------------------------------------------------------------------- in

    def self.convertible?(v : Float64) : Bool
      v.finite? && v.abs <= LIMIT
    end

    # Checked: NaN, +-INFINITY and |v| > LIMIT raise FixedRangeError (see there). Rounds half-up (`round_scaled`):
    # monotone, so a <= b stays from(a) <= from(b) - a value equal to its constraint still fits after conversion.
    def self.from(v : Float64) : Fixed
      raise FixedRangeError.new("Fixed.from(#{v}): not a finite layout value within #{LIMIT}") unless convertible?(v)
      new(round_scaled(v * UF)) # v * U is exact: U is a power of two
    end

    # Half-up of an already scaled value within +-LIMIT_SCALED, EXACTLY: floor(s), plus one when s - floor(s) >=
    # 0.5 (that difference is exact). Not `(s + 0.5).floor`, which rounds 0.49999999999999994 up: the sum rounds
    # to 1.0. In integers, so no libm floor call (not inlined without SSE4.1; it was a tenth of a FlowLayout).
    @[AlwaysInline]
    private def self.round_scaled(s : Float64) : Int64
      i = s.to_i64!          # toward zero; in range by the caller's check
      i -= 1 if i.to_f64 > s # floor
      s - i.to_f64 >= 0.5 ? i + 1 : i
    end

    def self.from(v : Int) : Fixed
      new(v.to_i64 * U)
    end

    # A child's extent (its measure or laid-out size): a value that cannot be converted counts as ZERO in the
    # parent's arithmetic. The child keeps its own bad bounds, which the unpaintable gates skip and report.
    def self.extent(v : Float64) : Fixed
      convertible?(v) ? new(round_scaled(v * UF)) : ZERO # checked once, here
    end

    # For an overflow DECISION (does the content exceed its viewport?): a value past the grid's range saturates
    # at +-LIMIT, so a VirtualMatrix with more than LIMIT px of content still overflows; NaN counts as zero.
    # Not for arithmetic whose result is laid out or painted.
    def self.saturated(v : Float64) : Fixed
      return ZERO if v.nan?
      return new(round_scaled(v * UF)) if convertible?(v)
      v > 0 ? new(LIMIT_SCALED.to_i64) : new(-LIMIT_SCALED.to_i64)
    end

    # A constraint bound: +INFINITY is unbounded (nil); anything else goes through the checked `from`.
    def self.from_bound(v : Float64) : Fixed?
      return nil if v == Float64::INFINITY
      from(v)
    end

    # `v` rounded onto the grid, as a Float64 - `from(v).to_f64` with the on-grid fast path (one multiply, one
    # range test, one integer round trip). A value it cannot convert passes through unchanged, for the unpaintable
    # gates to own: +-INFINITY and |v| beyond LIMIT fail the range test, and so does NaN (every compare with it
    # is false).
    @[AlwaysInline]
    def self.snap_f(v : Float64) : Float64
      s = v * UF
      return v unless s.abs <= LIMIT_SCALED
      return v if s.to_i64!.to_f64 == s # on the grid already
      round_scaled(s).to_f64 * INV_U
    end

    # A min_intrinsic query's argument on the grid, or nil: a query has no fault channel, so a value the grid
    # cannot hold - INFINITY, Float64::MAX, NaN, 1e300 - is no bound at all (the query answers as unbounded, and
    # the layout that follows faults on it).
    def self.query_bound(v : Float64) : Fixed?
      convertible?(v) ? from(v) : nil
    end

    # A min_intrinsic query's argument less `inset` (twice the padding), floored at zero, exact; unbounded
    # (INFINITY) where `query_bound` has none.
    def self.inner_bound(v : Float64, inset : Fixed) : Float64
      to_bound(query_bound(v).try { |b| (b - inset).max(ZERO) })
    end

    # --------------------------------------------------------------------------------------------------- out

    def to_f64 : Float64
      @raw.to_f64 * INV_U # exact: |raw| < 2^53
    end

    def self.to_bound(f : Fixed?) : Float64
      f ? f.to_f64 : Float64::INFINITY
    end

    def self.vec(x : Fixed, y : Fixed) : Vec2
      Vec2.new(x.to_f64, y.to_f64)
    end

    def self.size(width : Fixed, height : Fixed) : Size
      Size.new(width.to_f64, height.to_f64)
    end

    # ------------------------------------------------------------------------------------- exact arithmetic

    def +(other : Fixed) : Fixed
      Fixed.new(@raw + other.raw) # Int64 overflow raises
    end

    def -(other : Fixed) : Fixed
      Fixed.new(@raw - other.raw)
    end

    def *(n : Int) : Fixed
      Fixed.new(@raw * n)
    end

    # Floor division by an integer: the remainder is dropped (use `Split` when the parts must sum exactly).
    def //(n : Int) : Fixed
      Fixed.new(@raw // n)
    end

    def <=>(other : Fixed)
      @raw <=> other.raw
    end

    # A Fixed never equals a Float64 or an Int: without this, `fixed == 0.0` compiles (Object#==) and is false.
    # Convert one side explicitly - `Fixed.from(x)` or `#to_f64`. Only this direction is caught: `0.0 == fixed`
    # (Number#== with an Object) still compiles, and is false.
    def ==(other : Number)
      {% raise "Fixed == Number: convert one side explicitly (Fixed.from(x) or #to_f64)" %}
    end

    def max(other : Fixed) : Fixed
      @raw >= other.raw ? self : other
    end

    def min(other : Fixed) : Fixed
      @raw <= other.raw ? self : other
    end

    # ceil(self * num / den), exactly, for num >= 0 and den > 0 - in Split's divmod form, so self * num is never
    # formed: with raw = q * den + r (0 <= r < den), it is q * num + ceil(r * num / den). An unbounded main axis's
    # flex rule (FlexLayout): the extent at which an Expanded child of natural extent n and weight f gets at least
    # n out of a weight sum T is ceil(n * T / f). Overflow (Int64 raises): q * num exceeds 2^63 only when the
    # result does, r * num stays below den * num - with a value within LIMIT (2^37 raw) a weight sum past 2^26
    # over a weight of 1. A result past LIMIT is a value like any other: the children laid out at it fault
    # through `input_fault`, never a raise mid-layout.
    def scale_ceil(num : Int, den : Int) : Fixed
      n = num.to_i64
      d = den.to_i64
      q, r = @raw.divmod(d)
      Fixed.new(q * n + (r * n + d - 1) // d)
    end

    # Splits `total` in proportion to integer weights so the parts sum EXACTLY to `total`: part i is
    # floor(T * W_i / W) - floor(T * W_(i-1) / W) over the running weight prefix W_i, each within one raw unit of
    # its exact share, deterministic, with no arrays. Feed it the weights in order with `take`:
    #
    #   split = Fixed::Split.new(remaining, total_flex)
    #   children.each { |c| part = split.take(c.flex) if c.flex > 0 }
    #
    # A zero weight sum gives zero parts. Weights are always positive: Expanded refuses `flex <= 0` at construction.
    # T * W_i is never formed: with T = q * W + r, floor(T * W_i / W) = q * W_i + floor(r * W_i / W), and the
    # second term is carried as a running remainder, so a part costs no division unless a weight is over 1. The
    # products stay below W * (weight + 1) (r < W): an Int64 overflow (it raises) needs weights summing past 3e9.
    struct Split
      @q : Int64
      @r : Int64
      @rem = 0_i64

      def initialize(total : Fixed, @weight_sum : Int64)
        @q, @r = @weight_sum > 0 ? total.raw.divmod(@weight_sum) : {0_i64, 0_i64}
      end

      def take(weight : Int) : Fixed
        return ZERO if @weight_sum <= 0
        w = weight.to_i64
        part = @q * w
        @rem += @r * w
        if @rem >= @weight_sum
          k = @rem < 2 * @weight_sum ? 1_i64 : @rem // @weight_sum
          part += k
          @rem -= k * @weight_sum
        end
        Fixed.new(part)
      end
    end

    def to_s(io : IO) : Nil
      io << "Fixed(" << to_f64 << ')'
    end

    def inspect(io : IO) : Nil
      to_s(io)
    end
  end

  # The layout grid for widget authors, who need not touch Fixed (RENDERING_LAWS.md, "The layout grid"):
  #   (R1) compare a float measurement against laid-out bounds on the grid - `Layout.on_grid` on both sides;
  #   (R2) a bounds writer outside layout writes `Layout.on_grid(v)`;
  #   (R3) unbounded is Float64::INFINITY only; derive a child constraint with `{x, 0.0}.max`.
  module Layout
    # `v` on the 1/256 px layout grid (rounded half-up); a value the grid cannot hold passes through unchanged.
    @[AlwaysInline]
    def self.on_grid(v : Float64) : Float64
      Fixed.snap_f(v)
    end
  end

  # The layout grid's view of a BoxConstraints (see Fixed).
  struct BoxConstraints
    # nil when every input can enter the grid - each bound (a max may be +INFINITY, unbounded) and each named
    # scalar (padding, spacing, ...) - else "name value" for the first that cannot. A layout that gets one faults
    # (Widget#fault_layout!) and its measure answers Size.zero; nothing is raised mid-layout.
    def input_fault(*scalars : {String, Float64}) : String?
      return "min_width #{@min_width}" unless Fixed.convertible?(@min_width)
      return "min_height #{@min_height}" unless Fixed.convertible?(@min_height)
      return "max_width #{@max_width}" unless @max_width == Float64::INFINITY || Fixed.convertible?(@max_width)
      return "max_height #{@max_height}" unless @max_height == Float64::INFINITY || Fixed.convertible?(@max_height)
      scalars.each { |(name, v)| return "#{name} #{v}" unless Fixed.convertible?(v) }
      nil
    end

    # Loose child constraints: each max less `inset` (twice the padding), floored at zero - `{x, 0}.max` on a
    # bounded axis only, so unbounded stays INFINITY. (Never `clamp(0.0, Float64::MAX)`: INFINITY.clamp(0, MAX)
    # is MAX, a FINITE number, and every `finite?` guard downstream waved "astronomically wide" through - a
    # ScrollView takes all the width it is offered, so a nested one measured 1.79e308 wide and its parent
    # rendered nothing at all, spec/layout/unbounded_constraint_spec.) Only after `input_fault` said nil.
    def deflate(inset : Fixed) : BoxConstraints
      w = Fixed.from_bound(@max_width).try { |m| (m - inset).max(Fixed::ZERO) }
      h = Fixed.from_bound(@max_height).try { |m| (m - inset).max(Fixed::ZERO) }
      BoxConstraints.loose(Size.new(Fixed.to_bound(w), Fixed.to_bound(h)))
    end

    # `constrain` on the grid: each extent clamped into [min, max], the max winning, as `constrain` does - kept in
    # Fixed, so a layout goes on from the exact values (a sum past LIMIT stays a value, never a checked
    # conversion). Only after `input_fault` said nil.
    def constrain(width : Fixed, height : Fixed) : {Fixed, Fixed}
      {constrain_fixed(width, @min_width, @max_width), constrain_fixed(height, @min_height, @max_height)}
    end

    private def constrain_fixed(v : Fixed, min : Float64, max : Float64) : Fixed
      r = v.max(Fixed.from(min))
      (hi = Fixed.from_bound(max)) ? r.min(hi) : r
    end
  end
end
