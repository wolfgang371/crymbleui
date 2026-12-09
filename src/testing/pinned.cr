require "../core/gui_thread"

module CrymbleUI
  module Testing
    # A PER-THREAD COUNTER (PerfCounters: the pid-0 perf group and the thread-local GC bytes; Callgrind::Counter: the
    # thread its first dump names) holds the thread it was opened on; the fiber that opened it does not, unless it is
    # pinned (CrymbleUI.pinned?). On any other - a spec process's default context - the runtime's monitor moves a fiber
    # blocked in a File open to another thread, and the counter would go on counting the old, idle one: a count of two
    # threads that reads as one. So a counter takes a Pin when it opens - refused on a fiber that is not pinned - and
    # checks it on every read: read by another fiber, or on another thread (a fiber outlived by its counter: an Isolated
    # whose thread went back to the pool, to be reused or to exit - its thread-local freed), it refuses too. By state,
    # never by whether a move happened to happen. (pinned? is the state at open: a context resized to more schedulers
    # after it - nothing does that in a measuring process - shows only as another thread at a read.)
    struct Pin
      # the counter's name, for what it says
      @counter : String
      @fiber : Fiber
      @thread : Thread

      # The calling fiber's pin; raises, naming `counter`, when the runtime may move it to another thread
      def initialize(@counter : String)
        CrymbleUI.pinned? || raise "#{@counter}: the runtime may move this fiber to another thread, which would split " \
                                   "the count between two - open it on a pinned one (CrymbleUI.on_gui_thread)"
        @fiber = Fiber.current
        @thread = Thread.current
      end

      # Raises unless the calling fiber is the one that opened the counter, on its thread: two compares, no allocation
      def check : Nil
        return if Fiber.current.same?(@fiber) && Thread.current.same?(@thread)
        raise "#{@counter}: read by another fiber or on another thread than the one it was opened on - it counts that " \
              "thread only, which may be gone"
      end
    end
  end
end
