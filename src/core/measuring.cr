module CrymbleUI
  # WHAT ONLY A MEASURING BUILD READS IS COMPILED ONLY INTO ONE. The GPU ledger's notes (RenderBackend's public ops,
  # the choke point) and the counts only the scorecard reads (the layer-turn pair in LayerRenderer) are wrapped in
  # `Measuring.only { ... }`: the block is there in a measuring build and absent from every other, so a production
  # draw pays none of it - no box, no switch state, no glyph count, no atlas lookup. The rule for a new bump: one only
  # measuring builds read goes inside. (The other renderer and widget counters are one wrapping add each and stay
  # outside, read or not.)
  #
  # A MEASURING BUILD is one that compiles the measuring backend, Testing::TestRenderBackend - every spec build (through
  # spec_helper), the scorecard runner, the ledger and SFML parity programs. Derived from what the program holds, not
  # declared by a -D flag no `crystal spec` command would have to remember; a -Dverify_bounds or -Dcache_validation app
  # build holds no measuring backend and is none (spec/tools/measuring_build_spec.cr builds the arms). The other
  # build-time question decided by the program's content is Clock's "is this a spec build" (src/core/clock.cr).
  #
  # Decided where a def is typed, after the whole program is read, so no require order changes it - which is why the
  # block must be inside a def: a class body or a constant is expanded before the program is whole.
  module Measuring
    macro only(&block)
      {% raise "Measuring.only expands inside a def only (#{block.filename.id}:#{block.line_number}): a class body " \
               "is read before the program is whole" unless @def %}
      {% cui = @top_level.has_constant?("CrymbleUI") ? @top_level.constant("CrymbleUI") : nil %}
      {% if cui && cui.has_constant?("Testing") && cui.constant("Testing").has_constant?("TestRenderBackend") %}
        {{ block.body }}
      {% end %}
    end
  end
end
