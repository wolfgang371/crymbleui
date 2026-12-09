# THE GATED INSTRUCTION COUNT (docs/perf/README.md): callgrind's Ir - the instructions valgrind executed for this
# process, counted by its translation of every guest instruction, not by a CPU's counter. Exact: no interrupt, no
# fault, no lock-prefixed instruction and no other process adds to it, and it is the same on every x86-64 that runs the
# same valgrind (its CPU is an emulated one, the same on every host of a capability class - Scorecard.counter_probe).
#
# The measuring process reads it itself, through valgrind's client requests (valgrind.h / callgrind.h: a magic
# instruction sequence that is a no-op natively): DUMP_STATS writes the counts since the last dump to
# <out>.<n> (--callgrind-out-file=<out>, the path tools/scorecard.sh names in SCORECARD_CALLGRIND) and zeroes them; the
# process reads the dump's `summary:` line and adds it up. The toggles assume collection ON at the start
# (--collect-atstart=yes, as tools/scorecard.sh passes it): started off, a read would count only itself. With
# --separate-threads=yes (tools/scorecard.sh) each thread's counts are its own, and a client request dumps the
# REQUESTING thread's only, as <out>.<n>-<thread> (valgrind's thread number, %02d). The counter reads the thread that
# opened it: its first dump names it (the only file of dump 1), every later dump must come from that thread too, a
# partial count being no count. A fiber that left that thread and came back within one window would not be seen (the
# other thread's part reaches no dump this process reads: only that thread's own request, or the exit, would dump
# it) - so the counter opens only on a fiber that cannot move (Testing::Pin: an Isolated context's, or the scorecard
# runner's main one - no runtime monitor, valgrind's 01); another thread's instructions (a spec process's monitor)
# never count. Each read runs with collection toggled OFF (TOGGLE_COLLECT around the dump and the parse), so what a
# read costs never counts, and it allocates nothing: a fixed buffer, a fixed path buffer (the first read finds the
# thread by access() on it). The running total is offset by 2^62, a value no heap address can be: with the GC's conservative marking a number on the
# stack or in a Hash that equals a heap address keeps that object alive.
require "./pinned"

module CrymbleUI
  module Testing
    module Callgrind
      # valgrind.h: VG_USERREQ__RUNNING_ON_VALGRIND; callgrind.h: VG_USERTOOL_BASE('C','T') + 0 / 2
      RUNNING_ON_VALGRIND = 0x1001_u64
      DUMP_STATS          = 0x43540000_u64
      TOGGLE_COLLECT      = 0x43540002_u64
      # Every total read is offset by this (the header above)
      OFFSET = 4611686018427387904_i64 # 2^62

      # A client request (valgrind.h's VALGRIND_DO_CLIENT_REQUEST_EXPR on amd64): `default` natively
      def self.request(code : UInt64, arg : UInt64 = 0_u64, default : UInt64 = 0_u64) : UInt64
        {% if flag?(:x86_64) && !flag?(:win32) %}
          args = StaticArray[code, arg, 0_u64, 0_u64, 0_u64, 0_u64]
          pointer = args.to_unsafe
          result = default
          asm("rolq $$3, %rdi\n\trolq $$13, %rdi\n\trolq $$61, %rdi\n\trolq $$51, %rdi\n\txchgq %rbx, %rbx"
              : "={rdx}"(result)
              : "{rax}"(pointer), "{rdx}"(default)
              : "cc", "memory"
              : "volatile")
          result
        {% else %}
          default
        {% end %}
      end

      # Whether this process runs under valgrind (any tool)
      def self.running? : Bool
        request(RUNNING_ON_VALGRIND) != 0
      end

      # The `summary:` value of a callgrind dump's text (its header), or nil
      def self.summary_of(text : Bytes) : Int64?
        field_of(text, "\nsummary: ".to_slice)
      end

      # A dump's creator line: "callgrind-3.22.0" -> "callgrind 3.22.0", or nil
      def self.creator_of(text : String) : String?
        text.each_line do |line|
          if line.starts_with?("creator: ")
            name = line.lchop("creator: ").strip
            return name.sub('-', ' ') unless name.empty?
          end
        end
        nil
      end

      # The objects a dump names (ob= / cob= lines: an object whose code ran, or was called, in the dumped interval), by
      # their basenames - "???" (code valgrind maps to no object) left out
      def self.objects_of(text : String) : Set(String)
        names = Set(String).new
        text.each_line do |line|
          next unless line.starts_with?("ob=(") || line.starts_with?("cob=(")
          close = line.index(") ") || next
          path = line[close + 2..].strip
          next if path.empty? || path == "???"
          names << File.basename(path)
        end
        names
      end

      # A decimal number right after `key` in `text`; nil when `key` is not there
      private def self.field_of(text : Bytes, key : Bytes) : Int64?
        i = 0
        while i + key.size <= text.size
          if text[i, key.size] == key
            j = i + key.size
            value = 0_i64
            digits = 0
            while j < text.size && 0x30 <= text[j] <= 0x39
              value = value &* 10 &+ (text[j] - 0x30) # wrapping: instrumentation never raises
              digits += 1
              j += 1
            end
            # more than 18 digits does not fit: no summary
            return digits > 0 && digits <= 18 ? value : nil
          end
          i += 1
        end
        nil
      end

      # The running Ir of this process, read by its own dumps (the header above). `read` is the total since `open`
      # plus OFFSET, or -1 once a dump could not be read (the count is then broken for good: `failed?`).
      class Counter
        # valgrind's thread numbers run up to VG_N_THREADS (500 unless --max-threads raises it)
        MAX_THREADS = 500
        getter creator : String = ""
        getter? failed = false
        getter dumps = 0
        # why the count failed, kept as numbers (a read allocates nothing): which dump, how, the errno of its open
        @failed_dump = 0
        @failed_how = Failure::None
        @failed_errno = 0

        enum Failure
          None
          Missing   # the dump's file did not open
          NoSummary # it opened, but no `summary:` in its first 8192 bytes
          Ambiguous # dump 1 under more than one name (both namings, two threads): which is this run's?
        end

        # A counter when this process runs under valgrind (`running`) and names its --callgrind-out-file (`path`) -
        # failed when its first dump cannot be read back (it signs "failed": the scenario INVALID); nil otherwise
        def self.open(path : String?, running : Bool = Callgrind.running?) : Counter?
          return nil unless path && !path.empty? && running
          counter = new(path)
          counter.read
          counter
        end

        def initialize(@out : String)
          @pin = Pin.new("the callgrind counter") # the thread it reads is the opening fiber's (the header above)
          # "-<thread>" per thread, nothing not: what the first dump's name says (a fixed buffer)
          @thread = StaticArray(UInt8, 8).new(0_u8)
          @thread_size = 0
          @path = Bytes.new(@out.bytesize + 24)
          @out.to_slice.copy_to(@path.to_unsafe, @out.bytesize)
          @buffer = Bytes.new(8192)
          @total = OFFSET # held offset too: no number this counter keeps can equal a heap address
        end

        def read : Int64
          Callgrind.request(TOGGLE_COLLECT) # off: the read's own instructions never count
          @pin.check
          Callgrind.request(DUMP_STATS)
          @dumps &+= 1
          add_dump unless @failed
          Callgrind.request(TOGGLE_COLLECT) # on
          @failed ? -1_i64 : @total
        end

        # The path of dump `n` (<out>.<n>, or <out>.<n>-<thread>) in the fixed buffer, NUL-terminated
        private def dump_path(n : Int32) : UInt8*
          at = @out.bytesize
          @path[at] = '.'.ord.to_u8
          size = 1
          rest = n
          while rest >= 10
            rest //= 10
            size += 1
          end
          rest = n
          size.times do |i|
            @path[at + size - i] = (0x30 + rest % 10).to_u8
            rest //= 10
          end
          at += 1 + size
          @thread_size.times { |i| @path[at] = @thread[i]; at += 1 } # --separate-threads=yes: the counted thread's own
          @path[at] = 0_u8
          @path.to_unsafe
        end

        # The dump just written: its summary added (its creator read once); a dump that cannot be read fails the count
        private def add_dump : Nil
          {% if flag?(:unix) %}
            return if @dumps == 1 && !name_thread
            fd = LibC.open(dump_path(@dumps), LibC::O_RDONLY)
            if fd < 0
              fail_with(Failure::Missing, Errno.value.value)
              return
            end
            n = LibC.read(fd, @buffer.to_unsafe.as(Void*), @buffer.size)
            LibC.close(fd)
            value = n > 0 ? Callgrind.summary_of(@buffer[0, n]) : nil
            if value.nil? || value < 0
              fail_with(Failure::NoSummary)
              return
            end
            if @creator.empty?
              @creator = Callgrind.creator_of(String.new(@buffer[0, n])) || "callgrind unknown"
            end
            @total = @total &+ value
          {% else %}
            fail_with(Failure::Missing)
          {% end %}
        end

        # The first dump says how callgrind names them and which thread requested it: dump 1 is ONE file, <out>.1 or
        # <out>.1-<thread> - none, or more than one (a stale dump beside a fresh one would be read silently), fails the
        # count. Probed by access() on the fixed path buffer for every thread number valgrind gives (VG_N_THREADS):
        # never a Crystal File open and no directory listing: like every read, it allocates nothing.
        private def name_thread : Bool
          found = LibC.access(dump_path(1), LibC::F_OK) == 0 ? 0 : -1 # the thread found: 0 none (<out>.1), -1 not yet
          (1..MAX_THREADS).each do |thread|
            thread_part(thread)
            next unless LibC.access(dump_path(1), LibC::F_OK) == 0
            if found >= 0
              @thread_size = 0
              fail_with(Failure::Ambiguous)
              return false
            end
            found = thread
          end
          if found < 0
            @thread_size = 0
            fail_with(Failure::Missing, Errno::ENOENT.value)
            return false
          end
          thread_part(found)
          true
        end

        # "-<thread>" (callgrind's %02d) into the fixed thread buffer; 0: no thread part
        private def thread_part(thread : Int32) : Nil
          @thread_size = 0
          return if thread == 0
          digits = thread < 100 ? 2 : 3 # thread <= MAX_THREADS
          @thread[0] = '-'.ord.to_u8
          rest = thread
          digits.times do |i|
            @thread[digits - i] = (0x30 + rest % 10).to_u8
            rest //= 10
          end
          @thread_size = digits + 1
        end

        private def fail_with(how : Failure, errno : Int32 = 0) : Nil
          @failed = true
          @failed_dump = @dumps
          @failed_how = how
          @failed_errno = errno
        end

        # Why the count failed, in words ("" while it has not) - read outside every window
        def failure : String
          case @failed_how
          in .none?       then ""
          in .missing?
            if @failed_dump == 1
              "dump 1 (#{@out}.1, or per thread #{@out}.1-<thread>) is not there"
            else
              "dump #{@failed_dump} (#{dump_file(@failed_dump)}) did not open: #{Errno.new(@failed_errno).message}"
            end
          in .no_summary?
            "dump #{@failed_dump} (#{dump_file(@failed_dump)}) has no summary in its first #{@buffer.size} bytes"
          in .ambiguous?
            "dump #{@failed_dump} is there under more than one name (#{@out}.#{@failed_dump}, per thread or not)"
          end
        end

        # The path of dump `n` as a String (outside the measured window only)
        def dump_file(n : Int32) : String
          "#{@out}.#{n}#{String.new(@thread.to_slice[0, @thread_size])}"
        end
      end
    end
  end
end
