require "file_utils"
require "../../src/testing/scorecard"

# A FIBER MOVED TO ANOTHER THREAD, on purpose. In a spec process the runtime's monitor (SYSMON, every 10 ms) moves a
# scheduler whose thread blocks in a syscall the runtime marks as one (Fiber.syscall: a File open, flock,
# getaddrinfo) onto another thread; the blocked fiber resumes there. Whether a tick lands inside such a call is a
# matter of timing and load, so whatever a spec reads per THREAD (Thread.current, a perf_event counter opened with
# pid 0, a thread-local, callgrind's per-thread dumps) can change under it at any File open - rarely, never on demand.
# (The scorecard runner starts without the monitor - src/testing/scorecard_monitor_off.cr: nothing moves its fiber.)
#
# `move_to_another_thread` makes that move happen, every time: the fiber blocks in a Fiber.syscall open() of a FIFO,
# and the writer (on a thread of its own) opens the other end only after the monitor detached the scheduler - the
# scheduler's syscall word, entered, then left by the monitor (the blocked thread cannot leave it before the open
# returns, and the open returns only once the writer opened). It raises when the process has no monitor (the wait
# would never end), and when the fiber resumed on its old thread (the open returned without a detach: another syscall
# of this scheduler moved the word). It reaches into the stdlib - the scheduler's @syscall word and its
# SYSCALL_FLAG - as src/testing/scorecard_monitor_off.cr does: a runtime that changes them fails to compile here, or,
# should its monitor stop detaching blocked schedulers, hangs here rather than let a spec pass for the wrong reason.
# (A FIFO: POSIX only - its callers are compiled on Unix only.)
#
# The move takes the calling context's scheduler with it, so call it in `in_a_context_of_its_own`: the spec process's
# main fiber stays on the main thread for the examples after it. (Each call leaves its context's idle threads behind,
# parked: harmless in a spec binary.)
#
# `move_as_the_runtime_may` is that move wherever the monitor could make it: a fiber of a Parallel context (the
# default one, a Concurrent) moves, every time; an Isolated context's fiber stays - its Fiber.syscall raises no flag,
# so the monitor never detaches its scheduler (the thread blocks with it). A spec of a pinning call makes it inside the
# pinned block: pinned, nothing moves; unpinned, it goes red - every run, not when a monitor tick happens to land in a
# File open. (A per-thread counter needs no such move: it refuses to open unpinned - src/testing/pinned.cr.)

def move_to_another_thread : Nil
  CrymbleUI::Scorecard.runtime_monitor == "on" || raise "no runtime monitor in this process: nothing would move the fiber"
  scheduler = Fiber::ExecutionContext::Scheduler.current.as(Fiber::ExecutionContext::Parallel::Scheduler)
  dir = File.tempname("thread_move").tap { |d| Dir.mkdir_p(d) }
  begin
    fifo = File.join(dir, "fifo")
    LibC.mkfifo(fifo, 0o600) == 0 || raise "mkfifo #{fifo}: #{Errno.value}"
    before = Thread.current
    entered = scheduler.@syscall.get # not in a syscall now: its SYSCALL_FLAG is clear
    writer = Fiber::ExecutionContext::Isolated.new("thread-move") do
      # the monitor detached the blocked scheduler: the word moved on and its flag is clear again
      until (word = scheduler.@syscall.get) != entered && !word.bits_set?(Fiber::ExecutionContext::Scheduler::SYSCALL_FLAG)
        Thread.yield
      end
      LibC.close(LibC.open(fifo, LibC::O_WRONLY))
    end
    File.open(fifo, "r") { }
    writer.wait
    raise "the fiber resumed on its old thread: the runtime no longer moves a fiber blocked in a syscall" if Thread.current == before
  ensure
    FileUtils.rm_rf(dir)
  end
end

def move_as_the_runtime_may : Nil
  move_to_another_thread if Fiber::ExecutionContext::Scheduler.current.is_a?(Fiber::ExecutionContext::Parallel::Scheduler)
end

# `block` on a fiber of a new single-scheduler context, waited for (its exception raised here)
def in_a_context_of_its_own(&block : ->) : Nil
  done = Channel(Exception?).new(1)
  Fiber::ExecutionContext::Concurrent.new("own-context").spawn do
    block.call
    done.send(nil)
  rescue ex
    done.send(ex)
  end
  done.receive.try { |ex| raise ex }
end
