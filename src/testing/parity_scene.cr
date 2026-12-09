require "../crymble-ui"
require "./test_renderer"

module CrymbleUI
  module Testing
    # THE SHAPE OF A SCENE of the real-GPU parity sweep's window composite (spec/autotest/sfml_parity_autotest.cr,
    # CONFIG D), shared with the scene's headless twin: one definition of the widgets, the acts, what each step rests
    # on and what it reads, so the sweep reads what the twin reads.
    #
    # A step's premises are read from the widgets - a scroll it made is the offset it wrote, a raise the panel in
    # front - and its probe points are derived from the laid-out tree and the act's own numbers, never from where the
    # act's effect drew a widget: a step whose act did not take effect fails a premise or a probe by name (each
    # twin skips each act in turn and asserts that). Loads no Spec: the sweep is a plain program.
    module ParityScene
      # What the sweep gives each act of a scene before the next one, and the twin's clock moves per act.
      PACE = 300.milliseconds

      # A solid block, its width given or its constraint's, at its natural size constrained: it honours a tight
      # constraint (the layout law) - in a grid cell it fills the cell it is laid out in.
      class Swatch < Widget
        include PrimitiveBuilder

        def initialize(@height : Float64, @fill : Color, @width : Float64? = nil, id : String? = nil)
          super(id: id)
        end

        def perform_measure(constraints : BoxConstraints) : Size
          constraints.constrain(Size.new(@width || (constraints.max_width.finite? ? constraints.max_width : 100.0), @height))
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
          @bounds = Rect.new(position, measure(constraints))
        end

        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
          primitives { fill_rect(Rect.new(0.0, 0.0, bounds.width, bounds.height), @fill) }
        end
      end

      # A probe: the window pixel at `at` is `expected` (`equal: false`: is not).
      record Probe, what : String, at : Vec2, expected : Color, equal : Bool = true

      # One step: its acts, one per PACE, then what its probes rest on ({premise, held}) and the probes.
      record Step, acts : Array(App -> Nil), premises : App -> Array({String, Bool}), probes : App -> Array(Probe)

      # A scene: its top-level widgets in a window that tall, its steps (fresh on each call: a step may keep what its
      # acts found for its probes), and whether the renderer's capture reads it too (all its content tree layers).
      record Scene, name : String, widgets : Float64 -> Array(Widget), steps : -> Array(Step), capture : Bool

      # The scene's window at the sweep's size, built and settled headless.
      class TwinApp < App
        def initialize(@scene : Scene, @width : Int32, @height : Int32)
          super()
        end

        def build : Widget
          Window.new(@scene.name, @width, @height).tap { |w| @scene.widgets.call(@height.to_f).each { |c| w.add_child(c) } }
        end
      end

      def self.twin(scene : Scene, width = 1400, height = 900) : {App, TestRenderer}
        renderer = TestRenderer.new(width, height)
        app = TwinApp.new(scene, width, height)
        Widget.app = app
        app.build_tree
        renderer.settle_rendering(app)
        {app, renderer}
      end

      # The acts whose skipping fails nothing in their step ({step, act}): a vacuous act, its effect read by nobody.
      def self.vacuous_acts(scene : Scene) : Array({Int32, Int32})
        scene.steps.call.each_with_index.flat_map do |step, i|
          (0...step.acts.size).map { |j| {i, j} }.select { |skip| failures(scene, *twin(scene), skip: skip)[skip[0]].empty? }
        end.to_a
      end

      # The scene run headless as the sweep runs it - each act, then PACE on the clock (the app's timers) and the
      # frames settled - with `skip` ({step, act}) not run: each step's failed premises and probes, by name.
      def self.failures(scene : Scene, app : App, renderer : TestRenderer, skip : {Int32, Int32}? = nil) : Array(Array(String))
        scene.steps.call.map_with_index do |step, i|
          step.acts.each_with_index do |act, j|
            act.call(app) unless skip == {i, j}
            Clock.advance(PACE)
            renderer.scheduler.run_expired_timers
            renderer.settle_rendering(app)
          end
          step.premises.call(app).reject(&.[1]).map(&.[0]) +
            step.probes.call(app).reject { |p| (renderer.backend.get_pixel(p.at.x.to_i, p.at.y.to_i) == p.expected) == p.equal }.map(&.what)
        end
      end
    end
  end
end
