require "./callgrind"
require "./pinned"

# THE BYTES EACH THREAD ASKS THE GC FOR (PerfCounters' gc_bytes): every Crystal allocation - `new`, Pointer.malloc /
# realloc (an Array's, a Hash's, a String's buffer) - reaches the GC through these three (the compiler's
# __crystal_malloc64 / _atomic64 / _realloc64, and the stdlib's own calls). Each counts on the thread that asks, in a
# thread-local: malloc and malloc_atomic the size asked for, realloc the new size when it moved to another block (one
# that grows in place takes nothing new). The size asked for, not the GC's accounting: exact and the same under any
# collector. It costs ~11 instructions an allocation (one thread-local lookup and add; measured, --release: a small
# object 77 -> 88), part of cpu.instructions where it is compiled in - only where this file is required: the
# scorecard runner and the specs that measure.
module GC
  def self.malloc(size : LibC::SizeT) : Void*
    CrymbleUI::Testing::PerfCounters.note_gc(size)
    previous_def
  end

  def self.malloc_atomic(size : LibC::SizeT) : Void*
    CrymbleUI::Testing::PerfCounters.note_gc(size)
    previous_def
  end

  def self.realloc(ptr : Void*, size : LibC::SizeT) : Void*
    moved = previous_def
    CrymbleUI::Testing::PerfCounters.note_gc(size) unless moved == ptr
    moved
  end
end

module CrymbleUI
  module Testing
    # CPU COUNTERS of the CALLING thread: the hardware's instructions, far transfers and cycles retired in user space,
    # one perf group (perf_event_open, pid 0 / cpu -1: this thread only, so they open on the thread that runs the
    # frames, and only where nothing can move the fiber off it - Testing::Pin: an app's CrymbleUI.on_gui_thread; the
    # scorecard runner's main thread, its only one, with no runtime monitor to move it), and the bytes that thread asked
    # the GC for (the GC hook above; not GC.stats' process-wide total, where the runtime's monitor thread adds a few KB a second -
    # wall time). What the counters EXCLUDE: other threads - an app's spawns (the default execution context), the
    # runtime's monitor, Boehm's parallel markers - and the kernel. Without perf_event (kernel.perf_event_paranoid > 2,
    # no PMU - a VM -, or under valgrind, where the counters are not opened at all: their values in memory would alias
    # heap addresses) the hardware counts read -1.
    #
    # THE HARDWARE'S INSTRUCTION COUNT IS NOT EXACT (docs/perf/README.md): instructions:u counts one more for every far
    # transfer into user mode - the return from each interrupt or fault - so a block's count follows the timer
    # interrupts it took (load, HZ). `exact_instructions` subtracts the far transfers retired in user mode, read in the
    # SAME group by the same read(): AMD's raw event 0xc6 (ex_ret_brn_far), Intel's BR_INST_RETIRED.FAR_BRANCH (0xc4,
    # umask 0x40); a vendor without one has none (-1).
    #
    # THE GROUP IS PINNED: a PMU has a few counters a thread (AMD Zen+: 6, one the NMI watchdog's), and every event open
    # on the thread competes for them - an enclosing `perf stat`'s, inherited into the process (its default events alone
    # are more than fit beside the group). A flexible group would be rotated with them (multiplexed: counting part of the
    # time, by whatever else counts the process). Pinned, the kernel schedules it before every flexible event whenever
    # its thread runs: it counts the whole time - and a `perf stat` around the process is the one scaled. Where pinned
    # events before it (the CPU's: the watchdog, root's profilers; the thread's own) leave it fewer counters than its
    # events it gets none and goes into error: its read() returns nothing from then until close (nothing re-enables
    # it), `counted` is false and every hardware value -1 - the samples before stay valid. Never a partial count.
    #
    # Measured on AMD Zen+ (2026-11-02): instructions - far transfers of a block identical in every process. Rare
    # +5..+98 overcounts near lock-prefixed instructions remain (an erratum class): the scorecard's measuring process
    # executes none in its window. Not verified on Intel. A local signal, never the gate - the gate is callgrind's Ir
    # (src/testing/callgrind.cr).
    class PerfCounters
      lib LibPerf
        fun syscall(number : LibC::Long, ...) : LibC::Long
      end

      PERF_EVENT_OPEN = 298 # x86_64
      HARDWARE        =   0 # PERF_TYPE_HARDWARE
      RAW             =   4 # PERF_TYPE_RAW
      INSTRUCTIONS    =   1 # PERF_COUNT_HW_INSTRUCTIONS
      CYCLES          =   0 # PERF_COUNT_HW_CPU_CYCLES
      # read_format: PERF_FORMAT_TOTAL_TIME_ENABLED | _TOTAL_TIME_RUNNING | _GROUP
      READ_FORMAT = (1_u64 << 0) | (1_u64 << 1) | (1_u64 << 3)

      # `far_transfers` -1 where this CPU's vendor has no such event (or it did not open); `counted` false when the
      # group counted nothing (no perf_event, or no counters for it: pinned events before it leave it too few) - its hardware
      # values -1 then
      record Sample, instructions : Int64, cycles : Int64, gc_bytes : Int64, far_transfers : Int64 = -1_i64,
        counted : Bool = true do
        # instructions - far transfers: the count without the interrupts' and faults' returns; -1 where it cannot be
        # had (no far-transfer event, no perf_event, a group that got no counters)
        def exact_instructions : Int64
          counted && instructions >= 0 && far_transfers >= 0 ? instructions &- far_transfers : -1_i64
        end
      end

      # The raw event that counts far transfers retired, per CPU vendor (/proc/cpuinfo's vendor_id); nil: none known
      def self.far_transfer_event(vendor : String) : UInt64?
        case vendor
        when "AuthenticAMD" then 0xc6_u64   # ex_ret_brn_far
        when "GenuineIntel" then 0x40c4_u64 # BR_INST_RETIRED.FAR_BRANCH
        else                     nil
        end
      end

      # This machine's CPU vendor ("" where it cannot be read)
      def self.vendor : String
        File.each_line("/proc/cpuinfo") do |line|
          return line.split(':', 2)[1]?.try(&.strip) || "" if line.starts_with?("vendor_id")
        end
        ""
      rescue File::Error
        ""
      end

      # A group's read() as the kernel writes it (READ_FORMAT: nr, time_enabled, time_running, then nr values in the
      # order the events joined), `bytes` long: whether it holds `slots` values counted the whole time - false when the
      # read came short (a group in error: no counters) or ran less than it was enabled (a flexible group's rotation)
      def self.counted?(words : Slice(UInt64), bytes : Int64, slots : Int32) : Bool
        bytes >= 8 * (3 + slots) && words[0] == slots.to_u64 && words[1] == words[2] && words[2] > 0
      end

      # the bytes this thread asked the GC for (the GC hook above), wrapping
      @[ThreadLocal]
      @@gc_bytes = 0_u64

      # :nodoc: the GC hook's
      def self.note_gc(size : LibC::SizeT) : Nil
        bytes = pointerof(@@gc_bytes) # a thread-local's address: one lookup, not one per read and write
        bytes.value = bytes.value &+ size
      end

      # Whether perf_event opens an instructions event on this thread here (not that the group gets counters: pinned
      # neighbours may leave it too few - a read says, `counted`)
      def self.available? : Bool
        return false if Callgrind.running?
        fd = open_fd(HARDWARE, INSTRUCTIONS, -1)
        return false if fd < 0
        close_fd(fd)
        true
      end

      # The group: instructions (its leader, pinned), then the far transfers where the vendor has the event, then cycles
      def self.open : PerfCounters
        pin = Pin.new("PerfCounters") # first: the GC bytes are per thread under valgrind too
        return new(-1, -1, -1, pointerof(@@gc_bytes), pin) if Callgrind.running?
        leader = open_fd(HARDWARE, INSTRUCTIONS, -1, pinned: true)
        far = -1
        if leader >= 0 && (event = far_transfer_event(vendor))
          far = open_fd(RAW, event, leader)
        end
        cycles = leader >= 0 ? open_fd(HARDWARE, CYCLES, leader) : -1
        new(leader, far, cycles, pointerof(@@gc_bytes), pin)
      end

      # `pinned`: a group's leader only - a member is scheduled with its leader, and the kernel refuses a pinned one
      private def self.open_fd(type : Int32, config : UInt64 | Int32, group : Int32, pinned : Bool = false) : Int32
        {% if flag?(:linux) && flag?(:x86_64) %}
          attr = Bytes.new(64)                        # struct perf_event_attr, PERF_ATTR_SIZE_VER0
          attr.to_unsafe.as(UInt32*)[0] = type.to_u32 # type
          attr.to_unsafe.as(UInt32*)[1] = 64_u32      # size
          (attr.to_unsafe + 8).as(UInt64*).value = config.to_u64
          (attr.to_unsafe + 32).as(UInt64*).value = READ_FORMAT
          # exclude_kernel, exclude_hv, and pinned where asked
          (attr.to_unsafe + 40).as(UInt64*).value = (1_u64 << 5) | (1_u64 << 6) | (pinned ? 1_u64 << 2 : 0_u64)
          LibPerf.syscall(PERF_EVENT_OPEN, attr.to_unsafe, 0, -1, group, 0_u64).to_i32
        {% else %}
          -1
        {% end %}
      end

      # gc_bytes: the opening thread's own thread-local (its address taken there); pin: the opening fiber's
      def initialize(@leader : Int32, @far_fd : Int32, @cycles_fd : Int32, @gc_bytes : UInt64*, @pin : Pin)
        @words = Slice(UInt64).new(8, 0_u64) # nr, enabled, running, up to 5 values: read into, never allocated per read
        @slots = {@leader >= 0 ? 0 : -1, @far_fd >= 0 ? 1 : -1, @cycles_fd >= 0 ? (@far_fd >= 0 ? 2 : 1) : -1}
      end

      # Whether the group opened (perf_event here, outside valgrind) - whether its reads count is theirs to say
      def open? : Bool
        @leader >= 0
      end

      # Whether the far transfers are counted (this vendor's event opened in the group)
      def far_transfers? : Bool
        @far_fd >= 0
      end

      # The counters now, the group in ONE read(): instructions, cycles, far transfers (-1 each when unavailable or not
      # counted) and the bytes the opening thread asked the GC for - all of the thread it was opened on, read by the
      # fiber that opened it (any other refused: Pin)
      def read : Sample
        bytes = -1_i64
        {% if flag?(:unix) %}
          bytes = LibC.read(@leader, @words.to_unsafe.as(Void*), @words.bytesize).to_i64 if @leader >= 0
        {% end %}
        @pin.check # after the read(): outside the window at either edge
        gc = @gc_bytes.value.to_i64!
        counted = @leader >= 0 && PerfCounters.counted?(@words, bytes, @slots.count(&.>=(0)))
        return Sample.new(-1_i64, -1_i64, gc, -1_i64, false) unless counted
        Sample.new(value(@slots[0]), value(@slots[2]), gc, value(@slots[1]))
      end

      # The group's value at `slot` of the last read (-1: not in the group)
      private def value(slot : Int32) : Int64
        slot >= 0 && 3 + slot < @words.size ? @words[3 + slot].to_i64! : -1_i64
      end

      # What the block costs; counted only when both reads were (the hardware values -1 otherwise)
      def measure(& : -> _) : Sample
        before = read
        yield
        after = read
        gc = after.gc_bytes &- before.gc_bytes
        return Sample.new(-1_i64, -1_i64, gc, -1_i64, false) unless before.counted && after.counted
        far = before.far_transfers >= 0 && after.far_transfers >= 0 ? after.far_transfers &- before.far_transfers : -1_i64
        Sample.new(after.instructions &- before.instructions, after.cycles &- before.cycles, gc, far)
      end

      def close : Nil
        {@cycles_fd, @far_fd, @leader}.each { |fd| PerfCounters.close_fd(fd) if fd >= 0 }
        @leader = @far_fd = @cycles_fd = -1
      end

      # POSIX close; off Unix there is never a descriptor to close (open_fd returns -1), and LibC has no close there
      protected def self.close_fd(fd : Int32) : Nil
        {% if flag?(:unix) %}
          LibC.close(fd)
        {% end %}
      end
    end
  end
end
