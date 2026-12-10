require "../spec_helper"

# LINT: nothing on the frame's paths hashes by address. The scorecard's CPU rows are exact (tolerance 0); a Set or Hash
# that hashes its keys by address walks its buckets by where the allocator put them, so an inert allocation anywhere
# moves a row (tools/scorecard.sh --layout-noise; spec/core/stable_hash_spec.cr). A Source or node, a Widget and a
# Layer hash by their creation serial (src/core/stable_hash.cr) - a container keyed by them is plain. Two forms hash by
# address whatever `hash` says: `compare_by_identity` (it hashes object_id) and a key made of `object_id`. Each one in
# src/ is listed here with why it may (a key that must not hold its object, a container no frame reaches, text that
# keys nothing): any other is a finding. Comment lines are not code.

# File => {uses (lines with `compare_by_identity` or `object_id`), why each is not on a frame's path}
private ADDRESS_HASH_ALLOWED = {
  "src/core/weak_key.cr"                         => {1, "WeakKey itself (~object_id): a key that does not hold its object (App's @@live / @@roots, ShortcutManager's @shown / @reported) - 1-2 entries, scanned without hashing"},
  "src/input/shortcut_manager.cr"                => {3, "a chord's entries by the action's object_id: only widgets that show shortcuts, no frame path"},
  "src/rendering/surface_census.cr"              => {2, "the surface census (holders by backend, layers seen): armed only by the spec hooks"},
  "src/rendering/layer_renderer.cr"              => {1, "laid_out_anew?'s walk by object_id: -Dverify_bounds only, must not hold the widget"},
  "src/rendering/crsfml_backend.cr"              => {1, "the font's text-atlas key: SFML only, one per font and size (the measuring backend's is 0)"},
  "src/testing/test_renderer.cr"                 => {2, "the frame dispositions by object_id: only with pixels: true (the scorecard measures pixels: false)"},
  "src/testing/surface_leaks.cr"                 => {2, "the leak finder's live set: a spec instrument"},
  "src/core/widget.cr"                           => {2, "a refusal's name (text, keys nothing) and the layout-end bounds record (armed by a spec, must not hold the widget)"},
  "src/widgets/fitted.cr"                        => {1, "an id-less Fitted's layer name (text, keys no frame container)"},
  "src/widgets/virtual_matrix/event_handlers.cr" => {1, "a path segment for a node missing from its parent (text, a fallback)"},
}

# The lines of `path` (under `root`) that hash or may hash by address: "path:line text"
private def address_hash_uses(root : String, path : String) : Array(String)
  File.read_lines(File.join(root, path)).each_with_index.compact_map do |(line, i)|
    next if line.lstrip.starts_with?('#')
    "#{path}:#{i + 1} #{line.strip}" if line.includes?("compare_by_identity") || line.includes?("object_id")
  end.to_a
end

describe "address-hash lint" do
  it "keys no Set or Hash in src/ by address but where listed: no compare_by_identity, no object_id key" do
    root = File.expand_path("../..", __DIR__)
    uses = src_glob(File.join(root, "src/**/*.cr")).flat_map do |file|
      address_hash_uses(root, tree_relative(Path[file], Path[root])) # "src/...", the list's keys, on Windows too
    end
    by_file = uses.group_by(&.split(':').first)
    findings = by_file.compact_map do |file, lines|
      allowed = ADDRESS_HASH_ALLOWED[file]?.try(&.[0]) || 0
      "#{lines.join("\n")}\n  (#{lines.size} in #{file}, #{allowed} listed)" if lines.size > allowed
    end
    findings.should eq([] of String)
    # every listed use is still there: a list entry nothing needs is removed with its use
    stale = ADDRESS_HASH_ALLOWED.compact_map do |file, (count, _)|
      "#{file}: #{count} listed, #{by_file[file]?.try(&.size) || 0} found" unless (by_file[file]?.try(&.size) || 0) == count
    end
    stale.should eq([] of String)
  end
end
