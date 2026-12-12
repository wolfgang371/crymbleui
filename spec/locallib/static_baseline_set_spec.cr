require "spec"

# THE BASELINE STATIC SET (locallib/{sfml3,csfml3}/lib/linux-glibc2.35-static/): static, position-independent SFML
# and CSFML (graphics, window, system) built on Ubuntu 22.04 (glibc 2.35, GCC 11) by tools/build-static-sfml-linux.sh,
# for a program that links crymbleui fully static and must run on that baseline. crymbleui itself links the shared set
# in lib/linux/; the static set sits beside it and must not reach that link.
# Checked here on every platform, without a tool: each directory holds exactly its three archives, the README.md and
# the SHA256SUMS listing them; each is an `ar` archive; its README names the same files and hashes, with their sizes;
# and setup.sh puts no directory but lib/linux on any path (a static archive on LIBRARY_PATH beside the shared set
# could change what crymbleui links). The hashes themselves and the archives' contents (glibc needs, position
# independence): `tools/build-static-sfml-linux.sh verify <dir>...`.

private STATIC_SET_ROOT = File.expand_path("../..", __DIR__)
private STATIC_SET_DIR  = "linux-glibc2.35-static"
private STATIC_SET      = {"sfml3"  => %w(libsfml-graphics-s.a libsfml-system-s.a libsfml-window-s.a),
                           "csfml3" => %w(libcsfml-graphics-s.a libcsfml-system-s.a libcsfml-window-s.a)}

private def static_set_dir(set : String) : String
  File.join(STATIC_SET_ROOT, "locallib", set, "lib", STATIC_SET_DIR)
end

# SHA256SUMS as `sha256sum` writes it: "<64 hex digits>  <file>", one line per archive
private def static_set_sums(set : String) : Hash(String, String)
  File.read(File.join(static_set_dir(set), "SHA256SUMS")).lines.reject(&.blank?).to_h do |line|
    m = line.match(/\A([0-9a-f]{64})  ([\w.-]+)\z/) || fail "SHA256SUMS of #{set}: not a sha256sum line: #{line.inspect}"
    {m[2], m[1]}
  end
end

# The README's table rows: | `file` | bytes | `sha256` |
private def static_set_readme_rows(set : String) : Hash(String, {Int64, String})
  File.read(File.join(static_set_dir(set), "README.md")).lines.compact_map do |line|
    m = line.match(/\A\|\s*`([\w.-]+\.a)`\s*\|\s*([\d,]+)\s*\|\s*`([0-9a-f]{64})`\s*\|/)
    {m[1], {m[2].delete(',').to_i64, m[3]}} if m
  end.to_h
end

describe "the baseline static SFML/CSFML set in locallib" do
  it "holds exactly its three archives, a README.md and the SHA256SUMS listing them; each is an ar archive" do
    STATIC_SET.each do |set, archives|
      dir = static_set_dir(set)
      Dir.children(dir).sort.should eq((archives + %w(README.md SHA256SUMS)).sort)
      static_set_sums(set).keys.sort.should eq(archives)
      archives.each do |archive|
        magic = Bytes.new(8)
        File.open(File.join(dir, archive)) { |io| io.read_fully(magic) }
        String.new(magic).should eq("!<arch>\n")
      end
    end
  end

  it "names in its README each archive with its size and the hash SHA256SUMS records" do
    STATIC_SET.each do |set, archives|
      rows = static_set_readme_rows(set)
      rows.keys.sort.should eq(archives)
      sums = static_set_sums(set)
      archives.each do |archive|
        rows[archive].should eq({File.size(File.join(static_set_dir(set), archive)).to_i64, sums[archive]})
      end
    end
  end

  it "is on no path setup.sh sets: every library directory setup.sh names is lib/linux" do
    setup = File.read(File.join(STATIC_SET_ROOT, "setup.sh"))
    setup.should_not contain(STATIC_SET_DIR)
    dirs = setup.scan(%r{/lib/([\w.-]+)}).map(&.[1]).uniq
    dirs.should eq(["linux"])
  end
end
