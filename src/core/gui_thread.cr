module CrymbleUI
  # THE GUI THREAD. A GL context is current per OS thread, and Crystal's execution-context runtime moves a scheduler
  # whose thread blocks in a syscall (open(), flock, getaddrinfo - Fiber.syscall) onto another thread: a render loop
  # on the default context resumes where its window's context is not current, and the next glXMakeCurrent fails
  # ("Failed to activate the window's context"). So the window is made, and every frame runs, on a PINNED thread: an
  # Isolated execution context ("the fiber will always run on the same system thread"). `on_gui_thread` runs the
  # block there - inline when the caller already is pinned (`pinned?`), else in a new Isolated it waits for (its
  # exception re-raised here).
  #
  # While the caller waits, the default context runs on: an app's `spawn` (an Isolated forwards it there) and a
  # Signal#trap handler run in PARALLEL with the GUI thread - they must never touch widgets or GL, and hand their
  # results to the GUI through the scheduler or a channel.
  def self.on_gui_thread(&block : ->) : Nil
    if pinned?
      block.call
    else
      {% if Fiber.has_constant?("ExecutionContext") %}
        Fiber::ExecutionContext::Isolated.new("crymbleui-gui") { block.call }.wait
      {% end %}
    end
    nil
  end

  # Whether the calling fiber stays on its thread - derived from the runtime, never declared: always on an Isolated
  # context; on another only while no runtime monitor runs (it moves a scheduler blocked in a syscall to another
  # thread; the scorecard runner starts none - src/testing/scorecard_monitor_off.cr) and the context has one scheduler
  # (a Parallel's other schedulers steal its fibers). So never on an app's or a spec process's default context, whatever
  # its capacity. A runtime without execution contexts (an older Crystal, -Dpreview_mt, the web flavour's
  # -Dwithout_mt) never moves a running fiber to another thread: always. Whether a monitor runs is read from the
  # stdlib's own state (Fiber::ExecutionContext.monitor_thread?, below): private, so a stdlib that changes it breaks
  # every build here, loudly - the price of deriving it rather than declaring it. (Scorecard.runtime_monitor probes the
  # same fact from outside, /proc's threads, for a result line's signature: evidence of the process, not this answer.)
  def self.pinned? : Bool
    {% if Fiber.has_constant?("ExecutionContext") %}
      context = Fiber::ExecutionContext.current
      return true if context.is_a?(Fiber::ExecutionContext::Isolated)
      !Fiber::ExecutionContext.monitor_thread? && context.as(Fiber::ExecutionContext::Parallel).capacity == 1
    {% else %}
      true
    {% end %}
  end
end

{% if Fiber.has_constant?("ExecutionContext") %}
  module Fiber::ExecutionContext
    # :nodoc: whether the runtime's monitor thread runs (CrymbleUI.pinned?): its Monitor holds the thread it started -
    # none in a process that requires src/testing/scorecard_monitor_off.cr. A stdlib that renames either fails to
    # compile here rather than answer wrong.
    def self.monitor_thread? : Bool
      !@@monitor.try(&.@thread).nil?
    end
  end
{% end %}
