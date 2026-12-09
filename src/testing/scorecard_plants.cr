require "./test_renderer"

module CrymbleUI
  module Scorecard
    # PLANTED REGRESSIONS - the scorecard's positive controls (tools/scorecard.sh --controls): a build with
    # -Dscorecard_plant_NAME carries one known regression; each scenario it TARGETS must send every counter of its
    # family OVER, every other scenario must stay unchanged in that family (the plant's own code may cost in another
    # column: the damage plant's walk of the tree moves a non-target's instructions, its family is the cleared
    # pixels). A plant's targets are derived from the default run: the scenarios whose `target` counter is > 0 - or,
    # for a target "name:PREFIX", the scenarios whose name begins with PREFIX (a consumer's plant that no counter can
    # point at). Inert in every build without the flag (nothing below is compiled in).
    record Plant, name : String, family : Array(String), target : String

    PLANTS = [
      Plant.new("draw", ["ledger.draw_calls"], "ledger.draw_calls"),                         # every submission and composite twice
      Plant.new("layout", ["cpu.instructions", "renderer.widget.layout_count"], "renderer.layer.frames"), # an extra layout a frame
      Plant.new("alloc", ["cpu.gc_bytes"], "renderer.layer.frames"),                         # 32 KB a frame
      # every layer whole, a frame - a regression where a layer's turn left part of its buffer as it was (nothing due, or
      # a partial pass); fresh layers are whole anyway
      Plant.new("damage", ["ledger.clear_px"], "renderer.layer.layer_turns_not_whole"),
    ]

    {% if flag?(:scorecard_plant_layout) %}
      def self.plant_mark_all(widget : Widget) : Nil
        widget.mark_needs_layout
        widget.children.each { |child| plant_mark_all(child) }
      end
    {% end %}

    {% if flag?(:scorecard_plant_alloc) %}
      class_property plant_sink : Array(Int64)? = nil
    {% end %}

    {% if flag?(:scorecard_plant_damage) %}
      # Every layer of the tree marked for a whole repaint - the layers Layer.composite_order collects (each widget's
      # own and owned ones, overlays included), walked without allocating: the plant's own cost beside its family as
      # small as it can be (composite_order's walk allocates ~430 bytes a frame)
      def self.plant_damage_all(widget : Widget) : Nil
        widget.layer.try(&.mark_needs_clear_and_render)
        widget.each_owned_layer(&.mark_needs_clear_and_render) if widget.responds_to?(:each_owned_layer)
        widget.children.each { |child| plant_damage_all(child) }
        widget.overlays.each { |overlay| plant_damage_all(overlay) } if widget.responds_to?(:overlays)
      end
    {% end %}
  end

  {% if flag?(:scorecard_plant_draw) %}
    # every backend submission counted twice - at the choke point every backend's draws and composites pass
    # (RenderBackend#submit). Not by reopening GpuWork.note_submit: a Crystal compiler defect (1.22, stock and spike
    # alike) keeps the EARLIER definition of a method reopened with a parameter restricted to a nilable tuple
    # (`clip : {Int32, ...}?`) - the reopen's body is never called. So no reopen-style instrument works on
    # note_submit, note_clip or box_px; submit takes no such parameter.
    module RenderBackend
      private def submit(box : Rect, draws : Int32, vertices : Int32, texture : Int64 = 0_i64,
                         blend : Int64 = 1_i64) : Nil
        previous_def
        previous_def
      end
    end
  {% end %}

  # THE NO-OP PLANT (-Dscorecard_plant_noop; --controls builds it, it is no entry of PLANTS): a build that differs as a
  # plant build - and a real change - does, but adds only one table read a frame (a handful of instructions, no
  # allocation, no widget touched). Its runs against the default's give each scenario's cross-binary noise
  # (Scorecard.cross_binary). What it differs by: render_frame reopened, a 4 KB table in the binary, and NEW TYPES, as
  # a change adds them - a change that only adds types moves the instructions by more than one that adds none
  # (measured 2026-11-05: a rebase whose new types were a Slice(Int64), an enum and the counter readers moved the
  # 21,845-widget rebuilds up to +1.8 M a cycle, ~3x the noise of a no-op build without types). Crystal numbers its
  # types depth-first, every class after its subclasses, and a `Widget+` call dispatches on those numbers, so new types
  # change the dispatch every widget call takes. The plant's: a new instance of a prelude generic (Array(NoopPair):
  # numbered with Array, before every class of the library - every widget's number moves), an enum and a struct, and
  # two widget subclasses that include a module - one of Widget, one inside Text's range - which override what a widget
  # does (Widget+ gains targets). Compiled in, never in a scenario's tree. Proof: the runner's `types` (Scorecard.
  # type_digest) differs between the default and the no-op build, which --controls requires; within one build
  # spec/testing/scorecard_plants_spec.cr under the flag.
  {% if flag?(:scorecard_plant_noop) %}
    module Scorecard
      NOOP_PAD = StaticArray(UInt8, 4096).new { |i| (i % 251).to_u8 }
      class_property noop_reads = 0_u8

      enum NoopKind
        Plain
        Marked
      end

      record NoopPair, kind : NoopKind, at : Int64

      module NoopMark
        def noop_kind : NoopKind
          NoopKind::Marked
        end
      end

      class NoopWidget < Widget
        include NoopMark

        def perform_measure(constraints : BoxConstraints) : Size
          Size.new(0.0, 0.0)
        end

        def perform_layout(constraints : BoxConstraints, position : Vec2)
          @bounds = Rect.new(position, Size.new(0.0, 0.0))
        end

        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
          [] of DrawPrimitive
        end
      end

      class NoopText < Text
        include NoopMark

        def to_primitives(bounds : Rect) : Array(DrawPrimitive)
          [] of DrawPrimitive
        end
      end

      # the generic's instance, typed (never filled: no scenario reads it)
      class_property noop_pairs = [] of NoopPair
    end
  {% end %}

  module Scorecard
    # THE LIBRARY'S TYPE NUMBERING: every public, non-generic widget class of the library (Widget and its subclasses
    # named CrymbleUI::..., the no-op plant's left out) by its type id, sorted by name - what a `Widget+` dispatch tests
    def self.type_ids : Array({String, Int32})
      ids = [{"CrymbleUI::Widget", Widget.crystal_instance_type_id}]
      {% for t in CrymbleUI::Widget.all_subclasses %}
        {% name = t.name(generic_args: false).stringify %}
        {% if name.starts_with?("CrymbleUI::") && !name.starts_with?("CrymbleUI::Scorecard::Noop") && t.type_vars.empty? && !t.private? %}
          ids << { {{name}}, {{t}}.crystal_instance_type_id }
        {% end %}
      {% end %}
      ids.sort
    end

    # type_ids digested (FNV-1a 64 over "name id" lines, 16 hex digits): another numbering, another digest
    def self.type_digest : String
      h = 0xcbf29ce484222325_u64
      type_ids.each do |(name, id)|
        "#{name} #{id}\n".each_byte { |b| h = (h ^ b) &* 0x100000001b3_u64 }
      end
      h.to_s(16).rjust(16, '0')
    end
  end

  {% if flag?(:scorecard_plant_layout) || flag?(:scorecard_plant_alloc) || flag?(:scorecard_plant_damage) || flag?(:scorecard_plant_noop) %}
    class Testing::TestRenderer
      def render_frame(app : App)
        {% if flag?(:scorecard_plant_noop) %}
          Scorecard.noop_reads = Scorecard::NOOP_PAD[Scorecard.noop_reads] # one read: no allocation, no widget touched
        {% end %}

        {% if flag?(:scorecard_plant_alloc) %}
          Scorecard.plant_sink = Array(Int64).new(4096, 0_i64)
        {% end %}
        {% if flag?(:scorecard_plant_damage) %}
          app.root.try { |root| Scorecard.plant_damage_all(root) }
        {% end %}
        result = previous_def
        {% if flag?(:scorecard_plant_layout) %}
          # an extra full layout pass after the frame's own - every widget marked, so every widget lays out again (a
          # frame that already laid out everything gains a whole pass too)
          app.root.try { |root| Scorecard.plant_mark_all(root) }
          app.prepare_layout(Size.new(backend.width.to_f64, backend.height.to_f64))
        {% end %}
        result
      end
    end
  {% end %}
end
