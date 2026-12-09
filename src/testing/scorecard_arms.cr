require "./test_renderer"

module CrymbleUI
  # THE MEASURING ARMS - the full-redraw question's columns (tools/scorecard.sh --arm NAME=FLAGS, never gated): each a
  # build that draws every frame more whole than the library does, so the scorecard puts what that costs beside what
  # the library pays. Inert in every build without its flag (nothing below is compiled in). Flags compose; the third
  # arm is a planted regression's code, measured as an arm:
  #   -Dscorecard_arm_fresh_prims   no primitives from a cache: every widget a layer's pass records draws again
  #   -Dscorecard_arm_full_layout   every frame lays the tree out from the root, no widget skipping its layout
  #   -Dscorecard_plant_damage      every layer repainted whole every frame (src/testing/scorecard_plants.cr)
  # An arm only adds work (FULL_LAYOUT's extra layouts can also change a widget's behaviour, below): the invalidation the library keeps is left as it is, and a scenario's own checks (acted?,
  # state, identical blocks) judge each arm's run as they judge the default's - an INVALID arm gives no number.
  # FULL_LAYOUT is a measurement, not an equivalent library: some layouts carry intent and are not idempotent (a
  # VirtualMatrix defers its scroll extents mid-gesture), so where a layout runs that the library would not run, such a
  # widget behaves otherwise (docs/perf/README.md).

  {% if flag?(:scorecard_arm_fresh_prims) %}
    abstract class Widget
      # Values, not a cache: a widget whose cached primitives are current draws them again (outside any pull node, so
      # the graph, its versions and its wakes stay the library's); a stale or absent cache takes the library's path,
      # which draws them once and re-captures what they read
      def get_primitives(bounds : Rect) : Array(DrawPrimitive)
        return previous_def unless has_valid_primitive_cache?
        draw_primitives(bounds)
      end
    end
  {% end %}

  {% if flag?(:scorecard_arm_full_layout) %}
    abstract class Widget
      # no widget keeps its last layout: every one asked lays out again (its overrides end here through `super`, or
      # already never skip)
      protected def can_skip_layout?(constraints : BoxConstraints) : Bool
        false
      end
    end

    class Testing::TestRenderer
      # A frame lays the whole tree out from the root, also when nothing asked for it - here, before the frame's own
      # App#prepare_layout, before the rest of the frame (its checks, app.start, its exception handling). Not in
      # App#prepare_layout itself: a reopen of it calling previous_def does not compile - a Crystal compiler defect
      # (1.22, stock and spike alike): the earlier definition's `Size` restriction is looked up from a top-level App
      # subclass ("undefined constant Size"). Skipped on a zoom frame, whose response lays the tree out anyway.
      # Counted as the library counts a root layout (renderer.widget.layout_count).
      # The frame's own consequences of a layout (a layer recollect, hover re-detection) follow only when the library
      # would have laid out: a layout that changes nothing moves nothing, so the arm adds the layout's own cost
      def render_frame(app : App)
        # a rebuild lays its new tree out, a zoom frame the whole tree
        if (root = app.root) && !root.needs_layout? && !app.needs_rebuild? && @last_zoom_epoch == FontSizing.zoom_epoch
          root.layout(BoxConstraints.loose(Size.new(backend.width.to_f64, backend.height.to_f64)), Vec2.new(0.0, 0.0))
          root.state = WidgetState::Clean
          Widget::Counters.layout_count &+= 1
        end
        previous_def
      end
    end
  {% end %}
end
