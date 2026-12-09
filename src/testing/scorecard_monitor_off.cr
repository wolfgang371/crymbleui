# THE SCORECARD RUNNER STARTS WITHOUT THE RUNTIME'S MONITOR THREAD (docs/perf/README.md). Required by a scorecard
# runner's main file (tools/scorecard/scorecard.cr, in each repo that has one) and by nothing else: never by the
# library, an app or a spec - a spec process keeps its monitor (spec/testing/scorecard_cli_spec.cr holds the requires).
#
# Crystal's execution-context runtime starts a monitor thread, SYSMON, in every process (init_default_context). It
# wakes every 10 ms and ALLOCATES on each wake (Thread.sleep wraps nanosleep in GC.syscall, a captured block whose
# closure is heap-allocated per call): another thread's allocations, in step with wall time, take objects from the
# shared free lists and change what each block's GC.collect reclaims, so the frame thread's allocations refill by
# paths the wall time chose. Measured: a scenario's instructions per cycle spread over processes up to 4.5 M with the
# monitor, ~1 K or less without it; the ledger, the renderer's counters, the validity and the GC bytes identical.
#
# The runner needs nothing the monitor does: it moves a scheduler blocked in a syscall off its thread so the other
# fibers of its context run on, grows parallel contexts and collects unused fiber stacks - the runner's frames run on
# its main fiber, the process's only thread, which blocks in no syscall while it measures.
#
# The fields are the stdlib's initialize's, only the thread is not started - so its two deadlines, which only the
# thread reads, are a fixed instant, never a read of the clock: a stdlib that adds a field or renames one fails to
# compile here rather than differ silently. Each measuring process probes the result (Scorecard.runtime_monitor: no
# thread named SYSMON) and signs its result line with it.
{% if Fiber.has_constant?("ExecutionContext") %}
  class Fiber::ExecutionContext::Monitor
    def initialize(@every = DEFAULT_EVERY)
      @collect_stacks_next = Time::Instant.new(0_i64, 0)
      @increase_parallelism_next = Time::Instant.new(0_i64, 0)
      @thread = nil
    end
  end
{% end %}
