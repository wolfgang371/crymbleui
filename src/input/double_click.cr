require "../core/clock"

module CrymbleUI
  # A double-click detector's memory: the first click of a pair - where it landed (`K`: a grid's cell, a title bar's
  # point, nothing for a field that is one spot) and when. A press is the second click when it comes within `interval`
  # of the first on the same spot - `same`, the widget's notion of it - and a second click forgets the first: a third
  # click starts a new pair. Born with no click: a widget born now has had none.
  #
  # A widget holds one in a manual @[Reconcile] ivar, so its successor gets it and a rebuild between the two clicks
  # keeps the first (always carried: the app never sets it, so reconcile_property's build shadow would only double
  # its size - and a grid makes a TextInput per cell). Its size is the key's and an Instant's, nothing more.
  struct DoubleClick(K)
    # "No click": a time no double-click interval reaches back to
    NONE_AGO = (100 * 365).days

    def initialize(@at : K)
      @time = Clock.now - NONE_AGO
    end

    # Whether a press on `at` now would be the second click (the question alone: nothing recorded)
    def second?(at : K, interval : Time::Span, & : K, K -> Bool) : Bool
      Clock.now - @time < interval && (yield @at, at)
    end

    # A press on `at`: true when it is the second click (the pair is then used up), else it is the first
    def press(at : K, interval : Time::Span, & : K, K -> Bool) : Bool
      second = second?(at, interval) { |a, b| yield a, b }
      @at = at
      @time = second ? Clock.now - NONE_AGO : Clock.now
      second
    end

    # The same spot: the same key
    def second?(at : K, interval : Time::Span) : Bool
      second?(at, interval) { |first, now| first == now }
    end

    def press(at : K, interval : Time::Span) : Bool
      press(at, interval) { |first, now| first == now }
    end
  end
end
