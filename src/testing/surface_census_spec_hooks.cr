require "spec"
require "./test_render_backend"

# THE SURFACE CENSUS GATE (src/rendering/surface_census.cr), one require for every suite that renders headless:
# `require "crymble-ui/testing/surface_census_spec_hooks"` (crymble-ui's and core's spec_helpers).
#
# Armed from load, so it records every surface made from here on. Around every example: the example's own surfaces
# (TestRenderBackend.fixture) are held by it, and when it ends every surface it made must be held by a live holder
# (a registered layer's backend slot, a renderer's window slot, the copy_within scratch slot, the example) or be
# released; the example's own are released after that judgement. The surfaces made outside any example (a
# before_all, a file-level fixture) are judged at the suite's end. A stray is printed at exit - each one with
# CENSUS_ALL=1, else the count and the first - as "[surfaces] stray surfaces: N", where tools/parallel-spec.sh fails
# the run on any; the exit status is 1 too (a plain `crystal spec`), after Spec's summary.
module CrymbleUI
  module Testing
    module SurfaceCensusHooks
      class_getter strays = [] of String
      class_getter retired = [] of String # layers out of the registry whose owner is in a live tree
      class_getter loose = [] of String   # layers registered whose owner is in no held tree
      class_getter outside = [] of RenderBackend

      def self.describe(surface : RenderBackend, where : String) : String
        "#{surface.class.name.split("::").last} #{surface.width}x#{surface.height} #{where}"
      end
    end
  end
end

CrymbleUI::SurfaceCensus.arm

Spec.around_each do |example|
  CrymbleUI::Testing::SurfaceCensusHooks.outside.concat(CrymbleUI::SurfaceCensus.take)
  CrymbleUI::SurfaceCensus.take_layers # made outside any example: not judged (no example's apps to judge them by)
  scope = CrymbleUI::Testing::SpecSurfaces.new
  CrymbleUI::Testing::SpecSurfaces.current = scope
  begin
    example.run
  ensure
    made = CrymbleUI::SurfaceCensus.take
    at = "in #{example.example.file}:#{example.example.line} #{example.example.description}"
    CrymbleUI::SurfaceCensus.strays(made).each do |stray|
      CrymbleUI::Testing::SurfaceCensusHooks.strays << CrymbleUI::Testing::SurfaceCensusHooks.describe(stray, at)
    end
    CrymbleUI::SurfaceCensus.forget(made)
    CrymbleUI::SurfaceCensus.retired_in_tree.each { |line| CrymbleUI::Testing::SurfaceCensusHooks.retired << "#{line} #{at}" }
    CrymbleUI::SurfaceCensus.stray_layers(CrymbleUI::SurfaceCensus.take_layers).each do |line|
      CrymbleUI::Testing::SurfaceCensusHooks.loose << "#{line} #{at}"
    end
    CrymbleUI::SurfaceCensus.forget_roots
    CrymbleUI::Testing::SpecSurfaces.current = nil
    scope.release_all
  end
end

Spec.after_suite do
  hooks = CrymbleUI::Testing::SurfaceCensusHooks
  hooks.outside.concat(CrymbleUI::SurfaceCensus.take)
  CrymbleUI::SurfaceCensus.strays(hooks.outside).each do |stray|
    hooks.strays << hooks.describe(stray, "made outside any example")
  end
  found = hooks.strays
  found.each { |line| STDERR.puts "[STRAY] #{line}" } if ENV["CENSUS_ALL"]?
  STDERR.puts "\n[surfaces] stray surfaces: #{found.size}#{found.first?.try { |s| " - first: #{s}" }}"
  retired = hooks.retired
  retired.each { |line| STDERR.puts "[RETIRED] #{line}" } if ENV["CENSUS_ALL"]?
  STDERR.puts "[layers] retired in a live tree: #{retired.size}#{retired.first?.try { |s| " - first: #{s}" }}"
  loose = hooks.loose
  loose.each { |line| STDERR.puts "[LOOSE] #{line}" } if ENV["CENSUS_ALL"]?
  STDERR.puts "[layers] registered in no held tree: #{loose.size}#{loose.first?.try { |s| " - first: #{s}" }}"
  at_exit { |status| exit 1 if status == 0 } unless found.empty? && retired.empty? && loose.empty?
end
