require "../core/widget"
require "../layout/vstack"
require "../layout/hstack"
require "../rendering/pixel_snap"

module CrymbleUI::Testing
  # The layout grid's sibling gate, counted from 0: what the sibling no-overlap tripwire lets through. Compiled
  # only under -Dverify_bounds (Widget#layout calls it at the end of every layout, full or skipped); it records and
  # never changes anything.
  #
  # The tripwire (LayerRenderer#warn_sibling_overlaps) accepts overlaps up to 0.01 px, so a sub-pixel overlap
  # between siblings placed by float sums passes it unseen. This counts exactly those - every overlap above 0 and
  # up to that TOLERANCE; a deeper one is the tripwire's to report, as are siblings that overlap by design
  # (floating panels). Each is counted in layout-grid units (1/256 px) and in device pixels: whether the two
  # siblings' spans along the overlap axis share a pixel under each of the three span conventions a widget is
  # painted by - its origin span (PixelSnap.origin of both edges), its filled edges (PixelSnap.fill_edge) and its
  # texture blit (origin + cover). An overlap that shares no device pixel under any convention is invisible; one
  # that shares a pixel is a defect. The spans are taken in absolute space: a layer's integer offset moves both
  # siblings alike, so it cannot change whether they share a pixel.
  #
  # Pairs, as the tripwire forms them: adjacent siblings of a VStack or HStack; every pair of any other parent
  # with at most PAIR_CAP children (larger non-stack parents are skipped, as their pairs grow quadratically).
  module SiblingOverlapRecorder
    GRID      = 256.0
    TOLERANCE = 0.01 # the tripwire's epsilon (report_sibling_overlap): what it lets through is counted here
    PAIR_CAP  = 32
    # At most this many distinct "Parent>A|B" keys are kept in `by_pair`, so a pathological tree cannot grow it
    # without bound; the totals keep counting past it.
    PAIR_KEY_CAP = 200

    class_getter events : Int64 = 0_i64          # sibling pairs found overlapping (0, TOLERANCE], per layout end
    class_getter within_one_unit : Int64 = 0_i64 # ... of which by at most one grid unit
    class_getter max_units : Float64 = 0.0       # the largest overlap seen, in grid units
    class_getter device_origin : Int64 = 0_i64    # ... sharing a device pixel under the origin span
    class_getter device_fill_edge : Int64 = 0_i64 # ... under the filled edges
    class_getter device_blit : Int64 = 0_i64      # ... under the texture blit
    class_getter by_pair = {} of String => Int64  # "Parent>A|B" => events

    def self.reset : Nil
      @@events = 0_i64
      @@within_one_unit = 0_i64
      @@max_units = 0.0
      @@device_origin = 0_i64
      @@device_fill_edge = 0_i64
      @@device_blit = 0_i64
      @@by_pair.clear
    end

    # One line for a run's log.
    def self.summary : String
      "sibling overlaps above 0 and within #{TOLERANCE} px: #{@@events} (#{@@within_one_unit} within 1/256 px, max " \
      "#{@@max_units.round(4)}/256 px); sharing a device pixel: origin #{@@device_origin}, fill edge " \
      "#{@@device_fill_edge}, blit #{@@device_blit}; pairs: " \
      "#{@@by_pair.to_a.sort_by { |(_, n)| -n }.first(10).map { |(k, n)| "#{k}=#{n}" }.join(" ")}"
    end

    # Widget#layout's end: check the children `parent` has just placed.
    def self.after_layout(parent : Widget) : Nil
      kids = parent.children
      return if kids.size < 2
      stack = parent.is_a?(VStack) || parent.is_a?(HStack)
      return if !stack && kids.size > PAIR_CAP
      if stack
        kids.each_cons_pair { |a, b| check(parent, a, b) }
      else
        kids.each_combination(2, reuse: true) { |pair| check(parent, pair[0], pair[1]) }
      end
    end

    private def self.check(parent : Widget, a : Widget, b : Widget) : Nil
      ra = a.bounds
      rb = b.bounds
      return unless {ra.x, ra.y, ra.right, ra.bottom, rb.x, rb.y, rb.right, rb.bottom}.all?(&.finite?)
      return unless ra.width > 0 && ra.height > 0 && rb.width > 0 && rb.height > 0
      depths = {ra.right - rb.left, rb.right - ra.left, ra.bottom - rb.top, rb.bottom - ra.top}
      overlap = depths.min
      return unless overlap > 0.0 && overlap <= TOLERANCE # touching is not overlapping
      @@events &+= 1
      units = overlap * GRID
      @@within_one_unit &+= 1 if units <= 1.0
      @@max_units = units if units > @@max_units
      x_axis = depths.index(overlap).not_nil! < 2
      # absolute_bounds walks the parent chain: resolved only for a pair that does overlap
      origin = parent.absolute_bounds
      o = x_axis ? origin.x : origin.y
      sa, la = x_axis ? {o + ra.x, ra.width} : {o + ra.y, ra.height}
      sb, lb = x_axis ? {o + rb.x, rb.width} : {o + rb.y, rb.height}
      @@device_origin &+= 1 if share?({PixelSnap.origin(sa), PixelSnap.origin(sa + la)}, {PixelSnap.origin(sb), PixelSnap.origin(sb + lb)})
      @@device_fill_edge &+= 1 if share?({PixelSnap.fill_edge(sa), PixelSnap.fill_edge(sa + la)}, {PixelSnap.fill_edge(sb), PixelSnap.fill_edge(sb + lb)})
      @@device_blit &+= 1 if share?({PixelSnap.origin(sa), PixelSnap.origin(sa) + PixelSnap.cover(la)}, {PixelSnap.origin(sb), PixelSnap.origin(sb) + PixelSnap.cover(lb)})
      key = "#{short(parent)}>#{short(a)}|#{short(b)}"
      if @@by_pair.has_key?(key) || @@by_pair.size < PAIR_KEY_CAP
        @@by_pair[key] = (@@by_pair[key]? || 0_i64) + 1
      end
    end

    # Two half-open device spans [lo, hi) share a pixel.
    private def self.share?(a : {Int32, Int32}, b : {Int32, Int32}) : Bool
      Math.max(a[0], b[0]) < Math.min(a[1], b[1])
    end

    private def self.short(widget : Widget) : String
      widget.class.name.split("::").last
    end
  end
end
