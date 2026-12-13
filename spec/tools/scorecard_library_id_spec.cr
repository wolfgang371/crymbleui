require "spec"
require "file_utils"
require "digest/sha256"

# THE CRYMBLE-UI A CONSUMER'S SCORECARD NAMES (tools/scorecard.sh `library_id`, printed by `--library-id`). A
# consumer's budgets name the crymble-ui they were taken against, and another one gates no column. The identity must
# be the library the build compiles: lib/crymble-ui. Fault (2026-12-12): a consumer whose lib/crymble-ui is a link to
# a git checkout of its own, beside a stale lib/.shards.info that an old `shards install` left, was signed by the
# .shards.info's commit - a file the build never reads - so the consumer's main tree read "crymble-ui differs" against
# budgets that name the checkout's real commit. The checkout's HEAD names the library only where lib/crymble-ui IS the
# root of that checkout: a shards install reached through a link lies inside another repository (the consumer's main
# tree), whose HEAD is not the library's. Each fixture is played in its own scratch directory: a consumer git
# repository, and where the case needs one a library checkout outside it.
private LIBRARY_ID_ROOT     = File.expand_path("../..", __DIR__)
private LIBRARY_ID_STALE    = "c84d6ee8" + "0" * 32 # a commit no fixture holds
private LIBRARY_ID_ON_LINUX = {{ flag?(:linux) }}

# git, closed against the caller's environment: a hook's GIT_DIR / GIT_INDEX_FILE, the user's config and hooks.
private LIBRARY_ID_GIT_ENV = {
  "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil, "GIT_CONFIG_GLOBAL" => "/dev/null",
  "GIT_CONFIG_NOSYSTEM" => "1", "GIT_AUTHOR_NAME" => "spec", "GIT_AUTHOR_EMAIL" => "spec@example.invalid",
  "GIT_COMMITTER_NAME" => "spec", "GIT_COMMITTER_EMAIL" => "spec@example.invalid",
} of String => String?

private def library_id_git(dir : String, *args : String) : String
  output = IO::Memory.new
  status = Process.run("git", ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"] + args.to_a,
    chdir: dir, env: LIBRARY_ID_GIT_ENV, output: output, error: Process::Redirect::Inherit)
  status.success?.should be_true
  output.to_s.strip
end

# A git repository at `dir` with one commit holding `file`; returns HEAD.
private def library_id_repo(dir : String, file : String) : String
  Dir.mkdir_p(File.dirname(File.join(dir, file)))
  File.write(File.join(dir, file), "# #{file}\n")
  library_id_git(dir, "init", "-q")
  library_id_git(dir, "add", "-A")
  library_id_git(dir, "commit", "-q", "-m", "fixture")
  library_id_git(dir, "rev-parse", "HEAD")
end

private def library_id_shards_info(consumer : String, sha : String) : Nil
  File.write(File.join(consumer, "lib", ".shards.info"),
    "---\nversion: 1.0\nshards:\n  crymble-ui:\n    git: https://example.invalid/crymble-ui.git\n" \
    "    version: 1.11.0+git.commit.#{sha}\n")
end

# What `tools/scorecard.sh --root <consumer> --library-id` prints. GIT_CEILING_DIRECTORIES keeps git's upward search
# inside the scratch directory, whatever repository the temp directory lies in.
# `extra` adds to (or overrides) that environment: a git hook's GIT_DIR, a git test switch.
private def library_id_of(consumer : String, base : String, extra = {} of String => String?,
                          error : IO | Process::Redirect = Process::Redirect::Inherit) : String
  output = IO::Memory.new
  env = LIBRARY_ID_GIT_ENV.merge({"GIT_CEILING_DIRECTORIES" => File.dirname(base)} of String => String?).merge(extra)
  Process.run(File.join(LIBRARY_ID_ROOT, "tools/scorecard.sh"), ["--root", consumer, "--library-id"],
    env: env, output: output, error: error)
  output.to_s.strip
end

private def with_library_id_scratch(&)
  base = File.join(Dir.tempdir, "scorecard-library-id-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir_p(base)
  begin
    yield File.realpath(base)
  ensure
    FileUtils.rm_rf(base)
  end
end

describe "tools/scorecard.sh --library-id" do
  # the scorecard runs on Linux only (CI's scorecard job); Windows cannot start a .sh file through Process.run
  before_each { pending!("Linux only (the scorecard's CI job is Linux)") unless LIBRARY_ID_ON_LINUX }

  it "names the checkout a link points at, not a stale .shards.info beside it" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      library = File.join(base, "library")
      library_id_repo(consumer, "src/app.cr")
      head = library_id_repo(library, "src/crymble-ui.cr")
      Dir.mkdir_p(File.join(consumer, "lib"))
      File.symlink(library, File.join(consumer, "lib", "crymble-ui"))
      library_id_shards_info(consumer, LIBRARY_ID_STALE)
      library_id_of(consumer, base).should eq(head)
    end
  end

  it "names that checkout's HEAD plus the dirty suffix when it holds an uncommitted change" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      library = File.join(base, "library")
      library_id_repo(consumer, "src/app.cr")
      head = library_id_repo(library, "src/crymble-ui.cr")
      Dir.mkdir_p(File.join(consumer, "lib"))
      File.symlink(library, File.join(consumer, "lib", "crymble-ui"))
      library_id_shards_info(consumer, LIBRARY_ID_STALE)
      # an untracked file only: `git diff HEAD` is empty, so the suffix hashes exactly the file's contents
      content = "puts 1\n"
      File.write(File.join(library, "src", "new.cr"), content)
      library_id_of(consumer, base).should eq("#{head}-dirty-#{Digest::SHA256.hexdigest(content)[0, 12]}")
    end
  end

  it "names the .shards.info commit for a shards install inside the consumer's git repository" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      library_id_repo(consumer, "src/app.cr")
      # a shards install: the library's files without .git, so `git -C lib/crymble-ui` answers for the consumer
      Dir.mkdir_p(File.join(consumer, "lib", "crymble-ui", "src"))
      File.write(File.join(consumer, "lib", "crymble-ui", "src", "crymble-ui.cr"), "# installed\n")
      library_id_shards_info(consumer, LIBRARY_ID_STALE)
      library_id_of(consumer, base).should eq(LIBRARY_ID_STALE)
    end
  end

  it "names no consumer commit for a shards install reached through a link into another consumer tree" do
    with_library_id_scratch do |base|
      # the main tree M ignores lib/ and holds a shards install (a plain directory) and its .shards.info; a second
      # checkout W of the consumer links lib/crymble-ui to M's and carries a copy of the .shards.info
      main = File.join(base, "main")
      Dir.mkdir_p(main)
      File.write(File.join(main, ".gitignore"), "/lib/\n")
      library_id_repo(main, "src/app.cr")
      installed = File.join(main, "lib", "crymble-ui")
      Dir.mkdir_p(File.join(installed, "src"))
      File.write(File.join(installed, "src", "crymble-ui.cr"), "# installed\n")
      first = "1" * 40
      library_id_shards_info(main, first)
      worktree = File.join(base, "worktree")
      library_id_git(main, "worktree", "add", "-q", worktree)
      Dir.mkdir_p(File.join(worktree, "lib"))
      File.symlink(installed, File.join(worktree, "lib", "crymble-ui"))
      File.copy(File.join(main, "lib", ".shards.info"), File.join(worktree, "lib", ".shards.info"))
      library_id_of(worktree, base).should eq(first)
      # the installed library changes (a new install): its files are ignored by M, so no dirty suffix would show it
      File.write(File.join(installed, "src", "crymble-ui.cr"), "# installed again\n")
      second = "2" * 40
      library_id_shards_info(main, second)
      File.copy(File.join(main, "lib", ".shards.info"), File.join(worktree, "lib", ".shards.info"))
      library_id_of(worktree, base).should eq(second)
    end
  end

  it "names the library, not the consumer, when the caller's environment points git at the consumer (a hook's GIT_DIR)" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      library = File.join(base, "library")
      library_id_repo(consumer, "src/app.cr")
      head = library_id_repo(library, "src/crymble-ui.cr")
      hook = {"GIT_DIR" => File.join(consumer, ".git")} of String => String?
      Dir.mkdir_p(File.join(consumer, "lib"))
      File.symlink(library, File.join(consumer, "lib", "crymble-ui"))
      library_id_shards_info(consumer, LIBRARY_ID_STALE)
      library_id_of(consumer, base, hook).should eq(head)
      # a shards install (no .git of its own) with its .shards.info: that file's commit, never the consumer's HEAD
      File.delete(File.join(consumer, "lib", "crymble-ui"))
      Dir.mkdir_p(File.join(consumer, "lib", "crymble-ui", "src"))
      File.write(File.join(consumer, "lib", "crymble-ui", "src", "crymble-ui.cr"), "# installed\n")
      library_id_of(consumer, base, hook).should eq(LIBRARY_ID_STALE)
    end
  end

  it "reads unknown, naming the cause and the fix, when git refuses the checkout lib/crymble-ui holds" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      library = File.join(base, "library")
      library_id_repo(consumer, "src/app.cr")
      library_id_repo(library, "src/crymble-ui.cr")
      Dir.mkdir_p(File.join(consumer, "lib"))
      File.symlink(library, File.join(consumer, "lib", "crymble-ui"))
      library_id_shards_info(consumer, LIBRARY_ID_STALE)
      # git's own switch for "owned by another user": it refuses every repository as of dubious ownership
      error = IO::Memory.new
      library_id_of(consumer, base, {"GIT_TEST_ASSUME_DIFFERENT_OWNER" => "1"} of String => String?, error)
        .should eq("unknown")
      error.to_s.should contain("git config --global --add safe.directory")
    end
  end

  it "names the .shards.info commit, never a HEAD, for a link into a subdirectory of a checkout" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      library = File.join(base, "library")
      library_id_repo(consumer, "src/app.cr")
      library_id_repo(library, "sub/src/crymble-ui.cr")
      Dir.mkdir_p(File.join(consumer, "lib"))
      File.symlink(File.join(library, "sub"), File.join(consumer, "lib", "crymble-ui"))
      library_id_shards_info(consumer, LIBRARY_ID_STALE)
      library_id_of(consumer, base).should eq(LIBRARY_ID_STALE)
      File.delete(File.join(consumer, "lib", ".shards.info"))
      library_id_of(consumer, base).should eq("unknown")
    end
  end

  it "reads unknown with neither a checkout of its own nor a .shards.info, and nothing without lib/crymble-ui" do
    with_library_id_scratch do |base|
      consumer = File.join(base, "consumer")
      Dir.mkdir_p(File.join(consumer, "lib", "crymble-ui", "src"))
      File.write(File.join(consumer, "lib", "crymble-ui", "src", "crymble-ui.cr"), "# copied\n")
      library_id_of(consumer, base).should eq("unknown")
      FileUtils.rm_rf(File.join(consumer, "lib", "crymble-ui"))
      library_id_of(consumer, base).should eq("")
    end
  end
end
