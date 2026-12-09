require "../spec_helper"
require "../../src/core/gui_thread"
require "../support/thread_move"

# THE GUI THREAD (src/core/gui_thread.cr): a GL context is current per OS thread, and the runtime moves a fiber whose
# thread blocks in a syscall it marks as one (Fiber.syscall: open(), flock, getaddrinfo) onto another thread - a render
# loop moved that way finds its window's context not current and the next glXMakeCurrent fails. `on_gui_thread` pins
# its block on one thread. The move is made, every time, by spec/support/thread_move.cr: a fiber of a Parallel context
# moves, an Isolated context's stays - so a block the method left unpinned goes red on every run, not when a monitor
# tick happens to land in a File open. The thread is the oracle: a GL context is current per thread, so one thread
# throughout is one current context throughout (no window here to ask).
#
# The renderer's half - that SFMLRenderer#run makes its window and runs every frame inside it - needs a window to run,
# so it is read from the source, as the instrument tripwires read theirs.

# The body of `def name` in `source`: the lines after it up to the next `def` at its indentation or less
private def gui_thread_def_body(source : String, signature : String) : String
  lines = source.lines
  start = lines.index(&.strip.starts_with?(signature)) || raise "no `#{signature}` in the source"
  indent = lines[start].size - lines[start].lstrip.size
  stop = (start + 1...lines.size).find do |i|
    line = lines[i]
    !line.strip.empty? && line.size - line.lstrip.size <= indent && line.lstrip.matches?(/\A(private |protected )?def /)
  end
  lines[start + 1...(stop || lines.size)].join("\n")
end

describe "CrymbleUI.on_gui_thread" do
  {% if flag?(:unix) %}
    it "CONTROL: the move is real - outside it the fiber resumes on another thread" do
      threads = [] of Thread
      in_a_context_of_its_own do
        threads << Thread.current
        move_as_the_runtime_may
        threads << Thread.current
      end
      threads.size.should eq(2)
      threads[1].should_not be(threads[0])
    end

    it "keeps its block on one OS thread through the move the runtime makes" do
      threads = [] of Thread
      in_a_context_of_its_own do
        CrymbleUI.on_gui_thread do
          threads << Thread.current
          move_as_the_runtime_may
          threads << Thread.current
        end
      end
      threads.size.should eq(2) # instrument: the block ran, both reads made
      threads[1].should be(threads[0])
    end

    it "runs a nested call inline, on the thread it is already pinned to" do
      threads = [] of Thread
      in_a_context_of_its_own do
        CrymbleUI.on_gui_thread do
          threads << Thread.current
          CrymbleUI.on_gui_thread do
            threads << Thread.current
            move_as_the_runtime_may
            threads << Thread.current
          end
        end
      end
      threads.size.should eq(3)
      threads.uniq.size.should eq(1)
    end
  {% end %}

  it "is where SFMLRenderer#run makes its window and runs its frames" do
    source = File.read(File.join(__DIR__, "../../src/rendering/sfml_renderer.cr"))
    # the loop's one caller is the pinned block in run; start (the window) runs first inside the loop
    gui_thread_def_body(source, "def run(app : App)").should contain("CrymbleUI.on_gui_thread { run_on_gui_thread(app) }")
    source.scan(/\brun_on_gui_thread\b/).size.should eq(2) # its def and that one call (a comment naming it counts too)
    # ...and run_on_gui_thread is start, then the blocking loop (BlockingLoop#run_loop), its one call
    gui_thread_def_body(source, "private def run_on_gui_thread(app : App)").lines.map(&.strip).reject(&.empty?)
      .first(3).should eq(["start(app)", "run_loop(app)", "end"])
    source.scan(/\brun_loop\b/).size.should eq(1) # a comment naming it counts too
    # ...and BlockingLoop's own file calls it nowhere: its def is the one `run_loop(` there
    loop_source = File.read(File.join(__DIR__, "../../src/rendering/window_renderer.cr"))
    loop_source.scan(/\brun_loop\(/).size.should eq(1)
  end
end
