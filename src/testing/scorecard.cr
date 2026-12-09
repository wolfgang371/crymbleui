require "yaml"
{% if flag?(:linux) %}
  require "c/link"
{% end %}

module CrymbleUI
  # PERFORMANCE BUDGETS AS DATA: scenarios measured by counters that load does not move, against a versioned budget
  # file, into a generated scorecard (docs/perf/README.md). This file is the rules; the counters come from a
  # CounterSource (the GPU ledger, the renderer's counters, the CPU counters - tools/scorecard/, or a spec's fake).
  #
  # A scenario's measured block is ONE CLOSED CYCLE of its steps - it returns the app to where it started (the wheel
  # down N then up N, a drag there and back) - so every block does the same work. One cycle warms up; then K blocks,
  # each after a GC.collect; the result is the median over the blocks, per cycle. A scenario is INVALID, never a
  # number, when its post-condition fails in a block, its ledger differs between blocks (the cycle did not return to
  # its start), a counter it expects reads 0, or two cycles do not cost about twice one (the step is not inside the
  # window). Counter families by prefix: "ledger." and "renderer." are deterministic - gated exactly, everywhere;
  # "cpu.instructions" (callgrind's Ir) and "cpu.gc_bytes" follow the build - gated only where the build signature
  # matches; "cpu.hw_instructions" and "cpu.cycles" are the hardware's - a local signal, never gated.
  module Scorecard
    # Which end of a measured window a read is: the window holds the scenario's work only, so a source reads what
    # counts the window's own instructions and bytes (the CPU counters) LAST at the opening and FIRST at the closing -
    # its other work (the deterministic counters, its bookkeeping) stays outside
    enum Edge
      Opens
      Closes
    end

    module CounterSource
      # The counters this source reads, in the order `read` writes them: fixed when the source is made (a counter its
      # process cannot read is not named). Built outside every measured window.
      abstract def names : Array(String)

      # Every counter's running total now, into `values` (`names`' order and size), at the window's `edge`. Allocates
      # nothing: it runs at the edge of the measured window, and what it allocated or executed after the opening
      # sample or before the closing one would count as the scenario's.
      abstract def read(values : Slice(Int64), edge : Edge) : Nil
    end

    # A scenario's measured unit is ONE CLOSED CYCLE: `forth` (the step it measures, `steps` of them), then `back` (the
    # way to where it started). After forth, `acted?` must hold (did the step do what it measures?); after back,
    # `state` - a value snapshot of what a user could see: offsets, widths, counts, shown values, never a version,
    # serial or object id - must equal the snapshot taken after setup (closedness derived, not asserted per scenario).
    class Scenario
      getter name : String
      getter steps : Int32
      getter expected = [] of String
      @setup : Proc(Nil)? = nil
      @forth : Proc(Nil)? = nil
      @back : Proc(Nil)? = nil
      @acted : Proc(Bool)? = nil
      @state : Proc(String)? = nil

      def initialize(@name : String, @steps : Int32)
      end

      # Once, before the warm-up
      def setup(&block : -> _) : Nil
        @setup = -> { block.call; nil }
      end

      def forth(&block : -> _) : Nil
        @forth = -> { block.call; nil }
      end

      def back(&block : -> _) : Nil
        @back = -> { block.call; nil }
      end

      def acted?(&block : -> Bool) : Nil
        @acted = block
      end

      def state(&block : -> String) : Nil
        @state = block
      end

      # Counters that must not read 0 (code, not prose: a scenario that measured nothing is INVALID)
      def expects(*names : String) : Nil
        names.each { |n| @expected << n }
      end

      protected def run_setup : Nil
        @setup.try(&.call)
      end

      protected def run_forth : Nil
        (@forth || raise "scenario #{@name}: no forth").call
      end

      protected def run_back : Nil
        (@back || raise "scenario #{@name}: no back").call
      end

      protected def acted_now? : Bool
        (@acted || raise "scenario #{@name}: no acted?").call
      end

      protected def state_now : String
        (@state || raise "scenario #{@name}: no state").call
      end
    end

    # The sabotage arms (tools/scorecard.sh --controls): a build that skips one half of every cycle, so each scenario's
    # own checks are shown red - skipping forth breaks `acted?`, skipping back breaks `state`
    DEFAULT_SKIP = {% if flag?(:scorecard_sabotage_forth) %} :forth {% elsif flag?(:scorecard_sabotage_back) %} :back {% else %} nil {% end %}

    # `seed`: the hash seed the measuring process saw (hash_seed) - "fixed" or "random"
    # `markers`: how the measuring process's GC marked (gc_markers) - "single" or "parallel"; a result that does not
    # say is "parallel"
    # `monitor`: whether the measuring process ran the runtime's monitor thread (runtime_monitor) - "off" or "on"; a
    # result that does not say is "on"
    # `environment`: the process environment the measuring process was started in (process_environment) - 16 hex
    # digits, "unknown" where it cannot be read; a result that does not say is ""
    # `clock`: the clock the measuring process read (fixed_clock) - "fixed" or "real"; a result that does not say is
    # "real"
    # `counter`: the gated instruction count the measuring process read (counter_probe) - "callgrind <version>, cpuid
    # <8 hex>", or "none"; a result that does not say is "none"
    # `libraries`: the shared objects whose code ran in its measured window, by name and build id (window_libraries:
    # "name id;name id"), "" where not probed (outside callgrind)
    # `hardware`: the hardware count it read (LiveSource#hardware) - "counted", "not counted", "no far-transfer
    # event" or "none"; never gated
    # `pad`: the heap pad it measured under (pad_label: "none", or "COUNT x SIZE bytes" - the layout-noise probe's);
    # never gated
    record Result, scenario : String, per_cycle : Hash(String, Int64), invalid : String? = nil, steps : Int32 = 1,
      seed : String = "random", markers : String = "parallel", monitor : String = "on", environment : String = "",
      clock : String = "real", counter : String = "none", libraries : String = "", hardware : String = "none",
      pad : String = "none"

    # THE GATED COUNTER this process read, probed, never declared: "callgrind <version>, cpuid <8 hex>" when
    # `creator` (its dumps' creator line: Callgrind::Counter#creator) names callgrind, else "none". The cpuid hash is
    # of the CPU this process sees - under valgrind the one valgrind emulates (on amd64 one of a few fixed models,
    # chosen by the host's capability class: every AVX2 host gets the same), the CPU every CPU-dependent choice in the
    # window reads (glibc's ifuncs - pinned to baseline x86-64 by tools/scorecard.sh's GLIBC_TUNABLES anyway -, a
    # JIT's features). Another valgrind, or another emulated CPU, gates no instruction column.
    def self.counter_probe(creator : String) : String
      return "none" unless creator.starts_with?("callgrind ")
      "#{creator}, cpuid #{cpuid_hash}"
    end

    # A probed callgrind counter ("callgrind <version>, cpuid <8 hex>") - the only kind that gates; "failed", "none",
    # "varied" or an unknown version never
    def self.counter?(counter : String) : Bool
      counter.matches?(/\Acallgrind \d+(\.\d+)*, cpuid [0-9a-f]{8}\z/)
    end

    # `result` signed with the counter it read: "failed" (a callgrind dump not read back) makes it INVALID - a partial
    # count is no count -, named first (the cause before its symptom: a count failed from the start reads 0 in every
    # window, a reason measure already gave), any other that is no probed callgrind counter reads no instructions.
    # `failure`: the counter's own account of the dump that failed (Callgrind::Counter#failure), said beside it
    def self.with_counter(result : Result, counter : String, failure : String = "") : Result
      signed = result.copy_with(counter: counter)
      if counter == "failed"
        why = "the callgrind count failed: a dump could not be read back#{" (#{failure})" unless failure.empty?}"
        return signed.copy_with(invalid: result.invalid.try { |other| "#{why}; #{other}" } || why)
      end
      counter?(counter) ? signed : signed.copy_with(per_cycle: result.per_cycle.reject { |c, _| c == "cpu.instructions" })
    end

    # The CPU this process sees (cpuid leaves 0, 1 without the APIC id, 7, 0x80000000-0x80000004): FNV-1a 32, 8 hex
    def self.cpuid_hash : String
      h = 0x811c9dc5_u32
      mix = ->(word : UInt32) { 4.times { |i| h = (h ^ ((word >> (8 * i)) & 0xff)) &* 0x01000193_u32 } }
      {% if flag?(:x86_64) %}
        [{0_u32, 0_u32}, {1_u32, 0_u32}, {7_u32, 0_u32}, {0x80000000_u32, 0_u32}, {0x80000001_u32, 0_u32},
         {0x80000002_u32, 0_u32}, {0x80000003_u32, 0_u32}, {0x80000004_u32, 0_u32}].each do |(leaf, sub)|
          a = b = c = d = 0_u32
          asm("cpuid" : "={eax}"(a), "={ebx}"(b), "={ecx}"(c), "={edx}"(d) : "{eax}"(leaf), "{ecx}"(sub))
          b &= 0x00ffffff_u32 if leaf == 1 # the initial APIC id: which core ran it
          {a, b, c, d}.each { |w| mix.call(w) }
        end
      {% end %}
      h.to_s(16).rjust(8, '0')
    end

    # THE LIBRARIES whose code ran in the measured window, probed, never declared: the objects callgrind's dumps of
    # the window name (`objects`: their basenames, Callgrind.objects_of - the halves and what runs between them, a
    # superset), each by its GNU build id: "name id;name id", sorted. The executable (`executable`, as callgrind names
    # the runner: tools/scorecard.sh links it as `scorecard`) is the measured code, not a library; an object loaded
    # without a build id counts as "none", one this process cannot find as "unknown" - never dropped. Another
    # glibc, libm, loader or shim build (gcc) than the budgets' gates no instruction column; a library whose code
    # never runs in the window (the SFML stack headless) does not count.
    def self.window_libraries(objects : Set(String), executable : String = "scorecard") : String
      ids = loaded_build_ids
      listed = objects.reject(executable).map { |name| "#{name} #{ids[name]? || "unknown"}" }.sort
      listed.empty? ? "-" : listed.join(";") # "-": probed, and no library ran ("" is not probed)
    end

    # Every loaded shared object's basename -> its GNU build id in hex ("none" without one), under the name the loader
    # opened (a soname link: libsfml-graphics.so.3.0) and its real file's (libsfml-graphics.so.3.0.0, as callgrind
    # names it); the executable (no name) left out
    def self.loaded_build_ids : Hash(String, String)
      ids = {} of String => String
      {% if flag?(:linux) %}
        LibC.dl_iterate_phdr(->(info : LibC::DlPhdrInfo*, _size : LibC::SizeT, data : Void*) do
          found = data.as(Hash(String, String)*).value
          name = info.value.name ? String.new(info.value.name) : ""
          id = "none"
          info.value.phnum.times do |i|
            phdr = info.value.phdr[i]
            next unless phdr.type == 4 # PT_NOTE
            note = Pointer(UInt8).new(info.value.addr &+ phdr.vaddr)
            at = 0_u64
            while at + 12 <= phdr.memsz
              namesz = (note + at).as(UInt32*).value
              descsz = (note + at + 4).as(UInt32*).value
              kind = (note + at + 8).as(UInt32*).value
              name_at = at + 12
              desc_at = name_at + ((namesz &+ 3) & ~3_u32) # wrapping: instrumentation never raises
              if kind == 3 && namesz == 4 && desc_at &+ descsz <= phdr.memsz &&
                 (note + name_at).as(UInt32*).value == 0x00554e47_u32 # NT_GNU_BUILD_ID, "GNU\0", whole in the segment
                id = Slice.new(note + desc_at, descsz).hexstring
              end
              at = desc_at &+ ((descsz &+ 3) & ~3_u32)
            end
          end
          unless name.empty?
            found[File.basename(name)] = id
            real = (File.realpath(name) rescue nil)
            found[File.basename(real)] = id if real
          end
          0
        end, pointerof(ids).as(Void*))
      {% end %}
      ids
    end

    # The hash seed THIS process runs with, probed, never declared: "fixed" when getrandom answers tools/scorecard.sh's
    # fixed-seed shim (tools/scorecard/fixed_seed.c: every byte 0x5a), else "random" - a preload that failed reads random
    def self.hash_seed : String
      Random::Secure.random_bytes(16).all?(0x5a_u8) ? "fixed" : "random"
    end

    # The layout-noise probe's pad (tools/scorecard.sh --layout-noise): `spec` "COUNT,SIZE" -> COUNT live byte buffers
    # of SIZE bytes, which nobody reads - the heap's shape differs, nothing else. No spec: an empty pad; nil for a spec
    # that does not read as two numbers >= 0
    def self.heap_pad(spec : String?) : Array(Bytes)?
      return [] of Bytes unless spec
      count, _, size = spec.partition(',')
      count, size = count.to_i?, size.to_i?
      return nil unless count && size && count >= 0 && size >= 0
      Array.new(count) { Bytes.new(size) }
    end

    # What a pad is, as a measuring process's line says it: "none", or "COUNT x SIZE bytes"
    def self.pad_label(pad : Array(Bytes)) : String
      pad.empty? ? "none" : "#{pad.size} x #{pad.first.size} bytes"
    end

    # The clock a process reads through `read`, probed, never declared: "fixed" when two reads are exactly 1 us apart -
    # what tools/scorecard.sh's fixed-clock shim answers (tools/scorecard/fixed_clock.c) - else "real". The real clock
    # moves the instructions: a read through the vDSO retires a varying number of them, and what is read decides what
    # code runs (single blocks of a cycle +20 .. +400 in about one process of 30). The measuring process's own clock is
    # the runner's to hand in (its main file: tools/scorecard/scorecard.cr) - the harness reads no real clock itself.
    def self.fixed_clock(read : -> Time::Instant) : String
      first = read.call
      clock_for(0_i64, (read.call - first).total_nanoseconds.to_i64)
    end

    # The verdict on two clock reads, in nanoseconds
    def self.clock_for(first : Int64, second : Int64) : String
      second - first == 1000 ? "fixed" : "real"
    end

    # A run's clock: fixed only when every one of its processes read the fixed one
    def self.clock_of(results : Array(Result)) : String
      !results.empty? && results.all? { |r| r.clock == "fixed" } ? "fixed" : "real"
    end

    # A run's counter: the one its processes all read, "none" when none read one, else "varied"
    def self.counter_of(results : Array(Result)) : String
      first = results.first?.try(&.counter) || return "none"
      results.all? { |r| r.counter == first } ? first : "varied"
    end

    # A run's window libraries: the union of its processes' lists (a library one scenario's window calls and
    # another's not is the run's all the same), FNV-1a 64 over the sorted entries, 16 hex digits; "" when none probed
    # them, "varied" when some did and some did not
    def self.libraries_of(results : Array(Result)) : String
      probed = results.reject(&.libraries.empty?)
      return "" if probed.empty?
      return "varied" if probed.size < results.size
      h = 0xcbf29ce484222325_u64
      probed.flat_map(&.libraries.split(';')).reject("-").uniq.sort.each do |entry|
        entry.each_byte { |b| h = (h ^ b) &* 0x100000001b3_u64 }
        h = (h ^ 0x0a_u8) &* 0x100000001b3_u64
      end
      h.to_s(16).rjust(16, '0')
    end

    # A run's seed: fixed only when every one of its processes measured with it fixed
    def self.seed_of(results : Array(Result)) : String
      !results.empty? && results.all? { |r| r.seed == "fixed" } ? "fixed" : "random"
    end

    # How THIS process's GC marks, probed from libgc's own count, never declared: "single" when it has no helper
    # marker thread (tools/scorecard.sh starts each measuring process with GC_MARKERS=1, which libgc reads once, at
    # GC_init), else "parallel". Parallel marking keeps approximate per-block mark counts (bdwgc gc_pmark.h: counted
    # without atomics, "low or one too high"), and the sweep decides on them which blocks it frees, sweeps lazily
    # or skips as nearly full - so the free lists after each block's GC.collect, and the instructions the frame
    # thread's allocations take to refill them, follow the markers' race.
    def self.gc_markers : String
      markers_for(GC.prof_stats.markers_m1)
    end

    # The verdict on libgc's helper-marker count (GC_markers_m1: the marker threads besides the collecting one)
    def self.markers_for(helpers : UInt64) : String
      helpers == 0 ? "single" : "parallel"
    end

    # A run's markers: single only when every one of its processes measured with one
    def self.markers_of(results : Array(Result)) : String
      !results.empty? && results.all? { |r| r.markers == "single" } ? "single" : "parallel"
    end

    # Whether THIS process runs the runtime's monitor thread, probed, never declared: "off" when none of its threads
    # (`task_dir`: /proc/self/task) is named SYSMON - the scorecard runners start without it (scorecard_monitor_off.cr)
    # - else "on"; threads that cannot be read (no /proc) never read "off". The monitor (Crystal's execution-context
    # Monitor, a 10 ms tick) allocates on every tick (Thread.sleep's GC.syscall closure): another thread's
    # allocations, in step with wall time, take objects from the shared free lists and change what each block's
    # GC.collect reclaims - so the frame thread's allocations refill by paths the wall time chose.
    def self.runtime_monitor(task_dir : String = "/proc/self/task") : String
      return "on" unless Dir.exists?(task_dir)
      tasks = Dir.children(task_dir)
      return "on" if tasks.empty?
      named = tasks.compact_map { |t| File.read(File.join(task_dir, t, "comm")).strip rescue nil }
      return "on" unless named.size == tasks.size
      named.includes?("SYSMON") ? "on" : "off"
    end

    # A run's monitor: off only when every one of its processes measured without it
    def self.monitor_of(results : Array(Result)) : String
      !results.empty? && results.all? { |r| r.monitor == "off" } ? "off" : "on"
    end

    # THE PROCESS ENVIRONMENT this process was started in, probed, never declared: a hash (16 hex digits) of what the
    # kernel and the loader handed it - argv, envp, the executed path (AT_EXECFN), the working directory, the kinds of
    # stdin / stdout / stderr, the open descriptors (as the probe finds them: the counters' among them), and the
    # layout: the initial stack position (where argv lies: ASLR off, and the size of all the strings above it), the
    # personality and the stack's soft limit (the gap below the stack it sets). NEVER A PROPERTY OF THE BINARY: a
    # changed build in the same environment probes the same one, so its CPU columns and its ceilings are judged (a
    # hash that followed the binary gated no changed build until its rebase). So not the loader's base (AT_BASE):
    # natively the stack gap, the personality and ld.so's size (glibc signed) place it; under valgrind, right after the
    # executable's image - one page more of image moved it a page, and the hash with it. It does not move the count:
    # one runner with a page added to its image, the loader at two addresses, counted every counter of all 14
    # scenarios the same (2026-11-05); the libraries' builds are signed apart (window_libraries).
    # Each of them moves the instructions a scenario retires, measured (2026-11-02): every getenv scans the whole
    # environment - while the library read its diagnostic flags on its paths, one variable more cost panel_drag +121
    # instructions a cycle (they are read once now: CrymbleUI::Diagnostics); a longer working directory (read at start) column_drag +35 K; the stack's
    # soft limit 16 MB instead of 8 MB column_drag -118.7 K (the heap at other addresses); a terminal on stdio takes the
    # runtime's other paths. tools/scorecard.sh starts every measuring process in one fixed environment (env -i and a
    # fixed list, the working directory /, every path through one inherited descriptor, the stack limit set, stdio
    # files) - the same for every repo, checkout, arm and shell; this probe is its proof: a run whose processes say another environment than the budgets'
    # gates no CPU column. "unknown" where it cannot be read (not Linux).
    def self.process_environment : String
      {% if flag?(:linux) %}
        argv = (0...ARGC_UNSAFE).map { |i| String.new(ARGV_UNSAFE[i]) }
        envp = [] of String
        entry = LibC.environ
        while entry && (value = entry.value)
          envp << String.new(value)
          entry += 1
        end
        execfn = LibScorecardProcess.getauxval(LibScorecardProcess::AT_EXECFN)
        cwd = (Dir.current rescue "unreadable")
        stdio = [STDIN, STDOUT, STDERR].map { |io| (io.info.type.to_s rescue "unreadable") }
        fds = (Dir.children("/proc/self/fd").compact_map(&.to_i?).sort rescue [-1])
        limit = uninitialized LibC::Rlimit
        stack_limit = LibC.getrlimit(LibScorecardProcess::RLIMIT_STACK, pointerof(limit)) == 0 ? limit.rlim_cur.to_u64 : 0_u64
        layout = [ARGV_UNSAFE.address.to_u64, LibScorecardProcess.personality(0xffffffff_u64).to_u64!, stack_limit]
        environment_hash(argv, envp, execfn == 0 ? "" : String.new(Pointer(UInt8).new(execfn)), cwd, stdio, fds, layout)
      {% else %}
        "unknown"
      {% end %}
    end

    # The process environment's hash: FNV-1a, 64 bits, over every field with its length - a character moved from one
    # string to the next is another environment
    def self.environment_hash(argv : Array(String), envp : Array(String), execfn : String, cwd : String,
                              stdio : Array(String), fds : Array(Int32), layout : Array(UInt64)) : String
      h = 0xcbf29ce484222325_u64
      mix = ->(byte : UInt8) { h = (h ^ byte) &* 0x100000001b3_u64 }
      word = ->(n : UInt64) { 8.times { |i| mix.call(((n >> (8 * i)) & 0xff).to_u8) } }
      text = ->(t : String) { word.call(t.bytesize.to_u64); t.each_byte { |b| mix.call(b) } }
      {argv, envp, [execfn, cwd], stdio}.each do |field|
        word.call(field.size.to_u64)
        field.each { |t| text.call(t) }
      end
      word.call(fds.size.to_u64)
      fds.each { |fd| word.call(fd.to_u64!) }
      word.call(layout.size.to_u64)
      layout.each { |n| word.call(n) }
      h.to_s(16).rjust(16, '0')
    end

    # A probed environment: 16 hex digits ("", "varied", "unknown" are none)
    def self.environment?(environment : String) : Bool
      hash16?(environment)
    end

    # 16 hex digits: a probed hash (an environment's, a run's window libraries')
    def self.hash16?(value : String) : Bool
      value.size == 16 && value.each_char.all?(&.hex?)
    end

    # A run's environment: the one its processes all said, else "varied"
    def self.environment_of(results : Array(Result)) : String
      first = results.first?.try(&.environment) || return "varied"
      environment?(first) && results.all? { |r| r.environment == first } ? first : "varied"
    end

    {% if flag?(:linux) %}
      lib LibScorecardProcess
        AT_EXECFN    = 31_u64
        RLIMIT_STACK =      3
        fun getauxval(type : LibC::ULong) : LibC::ULong
        fun personality(persona : LibC::ULong) : LibC::Int
      end
    {% end %}

    class RebaseRefused < Exception
    end

    # Deterministic everywhere: gated exactly
    def self.exact?(counter : String) : Bool
      counter.starts_with?("ledger.") || counter.starts_with?("renderer.")
    end

    # Follows the build: gated where the build signature matches
    def self.build_bound?(counter : String) : Bool
      counter == "cpu.instructions" || counter == "cpu.gc_bytes"
    end

    # Budgeted at a rebase: all but the hardware's counts (load- and interrupt-sensitive: a local signal)
    def self.budgeted?(counter : String) : Bool
      counter != "cpu.cycles" && counter != "cpu.hw_instructions"
    end

    # THE TWO MEASURING PROCESSES of a scenario, one result (tools/scorecard.sh): the callgrind process's (`gated`:
    # its counters, its probes - what the gate reads) with the native process's hardware counts beside
    # (cpu.hw_instructions, cpu.cycles, its `hardware`). Both ran the same scenario in the same binary, so the ledger
    # and the renderer's counters must read the same in both: one that differs, or one process INVALID, makes the
    # scenario INVALID (valgrind changed what ran). The GC bytes need not: each process's are exact, but the heaps lie
    # at other addresses (valgrind's from 8 GiB, natively above 2^46) and code that formats an address (embrace's
    # "shape_#{object_id}") asks for other sizes - the callgrind process's are kept (gated). A scenario without a
    # native process keeps the gated one's alone.
    def self.merge(gated : Array(Result), native : Array(Result)) : Array(Result)
      gated.map do |g|
        n = native.find { |r| r.scenario == g.scenario } || next g
        next g if g.invalid
        next g.copy_with(invalid: "the native process: #{n.invalid}") if n.invalid
        differs = (g.per_cycle.keys | n.per_cycle.keys).select do |c|
          exact?(c) && g.per_cycle[c]? != n.per_cycle[c]?
        end
        unless differs.empty?
          why = differs.map { |c| "#{c} #{g.per_cycle[c]? || "-"} vs #{n.per_cycle[c]? || "-"}" }.join(", ")
          next g.copy_with(invalid: "the callgrind and the native process differ: #{why}")
        end
        hw = n.per_cycle.select { |c, _| c == "cpu.hw_instructions" || c == "cpu.cycles" }
        g.copy_with(per_cycle: g.per_cycle.merge(hw), hardware: n.hardware)
      end
    end

    private def self.median(values : Array(Int64)) : Int64
      sorted = values.sort
      sorted[(sorted.size - 1) // 2]
    end

    # `total` plus what one window counted (`after` - `before`, each counter)
    private def self.add(total : Slice(Int64), before : Slice(Int64), after : Slice(Int64)) : Nil
      total.size.times { |i| total[i] = total[i] &+ (after[i] &- before[i]) }
    end

    # `count` cycles, each forth then back (a half skipped under `skip`); nil when a cycle failed its checks, with why
    private def self.cycles(scenario : Scenario, source : CounterSource, count : Int32, start : String,
                            skip : Symbol?) : {Hash(String, Int64)?, String?}
      # the readings' tables before any window: a read fills them in place
      names = source.names
      before = Slice(Int64).new(names.size, 0_i64)
      after = Slice(Int64).new(names.size, 0_i64)
      total = Slice(Int64).new(names.size, 0_i64)
      GC.collect
      # the collector off until the cycles end: its parallel marking would put a load-dependent share of a collection
      # on this thread's instructions (measured: 4.5 % across processes under load with it on, 0.5 % with it off)
      GC.disable
      # only the halves are measured: the scenario's own checks (acted?, state) run between the readings
      count.times do
        source.read(before, Edge::Opens)
        scenario.run_forth unless skip == :forth
        source.read(after, Edge::Closes)
        add(total, before, after)
        return {nil, "the step did not act"} unless scenario.acted_now?
        source.read(before, Edge::Opens)
        scenario.run_back unless skip == :back
        source.read(after, Edge::Closes)
        add(total, before, after)
        now = scenario.state_now
        return {nil, "the state after the cycle differs from the start: #{now.inspect} vs #{start.inspect}"} unless now == start
      end
      {names.each_with_index.to_h { |name, i| {name, total[i]} }, nil}
    ensure
      GC.enable
    end

    def self.measure(scenario : Scenario, source : CounterSource, blocks : Int32 = 8, skip : Symbol? = DEFAULT_SKIP) : Result
      scenario.run_setup
      start = scenario.state_now
      _, why = cycles(scenario, source, 1, start, skip) # the warm-up: one whole cycle
      return Result.new(scenario.name, {} of String => Int64, "warm-up: #{why}", scenario.steps) if why
      deltas = [] of Hash(String, Int64)
      blocks.times do |i|
        d, why = cycles(scenario, source, 1, start, skip)
        return Result.new(scenario.name, {} of String => Int64, "block #{i + 1}: #{why}", scenario.steps) unless d
        deltas << d
      end
      deltas.first.each_key do |counter|
        next unless exact?(counter)
        values = deltas.map { |d| d[counter]? || 0_i64 }
        if values.uniq.size > 1
          return Result.new(scenario.name, {} of String => Int64, "#{counter}: the ledger differs between blocks #{values} - the cycle does not return to its start", scenario.steps)
        end
      end
      per_cycle = deltas.first.keys.to_h { |counter| {counter, median(deltas.map { |d| d[counter]? || 0_i64 })} }
      scenario.expected.each do |counter|
        # a CPU counter the source cannot read (no perf_event: --no-cpu) is absent, not zero
        next if counter.starts_with?("cpu.") && !per_cycle.has_key?(counter)
        if (per_cycle[counter]? || 0_i64) <= 0
          return Result.new(scenario.name, per_cycle, "the expected counter #{counter} reads #{per_cycle[counter]? || 0} - the scenario measured nothing", scenario.steps)
        end
      end
      double, why = cycles(scenario, source, 2, start, skip)
      return Result.new(scenario.name, per_cycle, "the double block: #{why}", scenario.steps) unless double
      # Whether the step is inside the window, judged by the deterministic counters (the CPU counters vary between runs;
      # these do not); a scenario with none is judged by its CPU counters, more widely
      exact = per_cycle.keys.select { |c| exact?(c) && per_cycle[c] != 0 }
      judged, low, high = exact.empty? ? {scenario.expected.select { |c| per_cycle.has_key?(c) }, 1.5, 2.5} : {exact, 1.8, 2.2}
      judged.each do |counter|
        one = per_cycle[counter]? || 0_i64
        next if one == 0
        two = double[counter]? || 0_i64
        ratio = two / one
        unless low <= ratio <= high
          return Result.new(scenario.name, per_cycle, "#{counter} does not scale: one cycle #{one}, two cycles #{two} - the step is not inside the window", scenario.steps)
        end
      end
      Result.new(scenario.name, per_cycle, nil, scenario.steps)
    end

    # What a budget file holds for: CPU columns are gated only on the same build
    # The compiler's version names its LLVM too (the same Crystal on another LLVM retires other instructions)
    # `library`: the crymble-ui a consumer's build was made against (tools/scorecard.sh passes it: SCORECARD_LIBRARY);
    # empty in crymble-ui's own scorecard. "unknown": not readable (a mismatch whatever the budgets hold).
    # `seed`: "fixed" when the run's measuring processes all saw Crystal's hasher seed held (Scorecard.seed_of), else
    # "random" - a random seed moves every large Hash's probing, so a CPU column is gated only where both are fixed.
    # `markers`: "single" when the run's measuring processes all marked with one GC thread (Scorecard.markers_of),
    # else "parallel" - parallel marking moves the allocator's refill paths, so a CPU column is gated only where both
    # are single.
    # `monitor`: "off" when the run's measuring processes all ran without the runtime's monitor thread
    # (Scorecard.monitor_of), else "on" - its allocations in step with wall time move the allocator's refill paths, so
    # a CPU column is gated only where both are off.
    # `environment`: the process environment the run's measuring processes all said (Scorecard.environment_of), else
    # "varied" - the environment moves the instructions (process_environment), so a CPU column is gated only where both
    # sides say the same one.
    # `clock`: "fixed" when the run's measuring processes all read the fixed clock (Scorecard.clock_of), else "real" -
    # the real clock moves the instructions, so a CPU column is gated only where both are fixed.
    # `counter`: the gated instruction count all the run's measuring processes read (Scorecard.counter_of) -
    # "callgrind <version>, cpuid <hash>" - else "varied" / "none": cpu.instructions is gated only where both sides
    # name the same callgrind on the same emulated CPU.
    # `libraries`: the libraries all of them ran in the window (Scorecard.libraries_of), else "varied" / "":
    # cpu.instructions is gated only where both sides ran the same builds.
    # The host's CPU model (`cpu`) is recorded, never compared: callgrind's count does not depend on it, the
    # hardware's (never gated) does.
    # Signature.current is the checking process's: its seed is random, its markers parallel, its monitor on, its
    # environment "", its clock real, its counter none, until the results' replace them.
    record Signature, compiler : String, release : Bool, cpu : String, glibc : String, library : String = "",
      seed : String = "random", markers : String = "parallel", monitor : String = "on", environment : String = "",
      clock : String = "real", counter : String = "none", libraries : String = "" do
      def self.current : Signature
        cpu = File.read_lines("/proc/cpuinfo").find(&.starts_with?("model name")).try(&.split(':', 2)[1].strip) rescue nil
        glibc = {% if flag?(:gnu) %}String.new(LibGlibcVersion.gnu_get_libc_version){% else %}"none"{% end %}
        new("#{Crystal::VERSION} (LLVM #{Crystal::LLVM_VERSION})", {{ flag?(:release) }}, cpu || "unknown", glibc,
          ENV["SCORECARD_LIBRARY"]? || "")
      end

      # Another crymble-ui than `other`'s (an unknown one never matches), or nil
      def library_mismatch(other : Signature) : String?
        return nil if library == other.library && library != "unknown"
        "crymble-ui differs (#{library} -> #{other.library}): rebase core against the published crymble-ui"
      end

      # What else differs from `other` (the build) for `counter` - cpu.instructions also needs the same callgrind and
      # libraries; cpu.gc_bytes the rest -, or nil
      def mismatch(other : Signature, counter : String = "cpu.gc_bytes") : String?
        diffs = [] of String
        diffs << "compiler #{other.compiler} vs #{compiler}" if compiler != other.compiler
        diffs << "release #{other.release} vs #{release}" if release != other.release
        diffs << "glibc #{other.glibc} vs #{glibc}" if glibc != other.glibc
        # the gated counts are the callgrind process's: its count, and its heap (laid out by valgrind: the GC bytes)
        unless self.counter == other.counter && Scorecard.counter?(self.counter)
          diffs << "instruction counter differs (budgets #{self.counter}, this run #{other.counter})"
        end
        if counter == "cpu.instructions"
          unless libraries == other.libraries && Scorecard.hash16?(libraries)
            diffs << "window libraries differ (budgets #{libraries.presence || "none"}, this run #{other.libraries.presence || "none"})"
          end
        end
        diffs << "hash seed not fixed (budgets #{seed}, this run #{other.seed})" unless seed == "fixed" && other.seed == "fixed"
        unless markers == "single" && other.markers == "single"
          diffs << "GC markers not single (budgets #{markers}, this run #{other.markers})"
        end
        unless monitor == "off" && other.monitor == "off"
          diffs << "runtime monitor not off (budgets #{monitor}, this run #{other.monitor})"
        end
        diffs << "clock not fixed (budgets #{clock}, this run #{other.clock})" unless clock == "fixed" && other.clock == "fixed"
        unless environment == other.environment && Scorecard.environment?(environment)
          diffs << "process environment differs (budgets #{environment.presence || "none"}, this run #{other.environment.presence || "none"})"
        end
        diffs.empty? ? nil : diffs.join(", ")
      end

      def to_s(io : IO) : Nil
        io << "Crystal " << compiler << (release ? " --release" : " debug") << ", " << cpu << ", glibc " << glibc
        io << ", crymble-ui " << library unless library.empty?
        io << ", hash seed " << seed << ", GC markers " << markers << ", runtime monitor " << monitor
        io << ", process environment " << (environment.presence || "none") << ", clock " << clock
        io << ", counter " << counter << ", window libraries " << (libraries.presence || "none")
      end
    end

    {% if flag?(:gnu) %}
      lib LibGlibcVersion
        fun gnu_get_libc_version : LibC::Char*
      end
    {% end %}

    enum State
      Ok
      Over
      Under
      Unbudgeted
      Ungated
      Invalid
      Missing # a budgeted scenario or counter without a result: never passes silently
    end

    record Verdict, scenario : String, counter : String, value : Int64?, budget : Int64?, tolerance : Int64?,
      state : State, reason : String? = nil

    # The counter a ceiling's verdict is reported under (a row of its own in scorecard.md; no budget or plant family
    # names it)
    CEILING_COUNTER = "ceiling.cpu.instructions"

    # A scenario's FRAME-TIME TARGET (perf/budgets.yml `ceilings`): `target` names its class ("interactive frame",
    # "keystroke", ...; "none" where no target is decided - then `ms` and `per` are nil and `source` says why), `ms`
    # the target in milliseconds of CPU on the calibrated machine, `per` what one target covers - "frame" (a cycle's
    # instructions over its renderer.layer.frames), "step" (over the scenario's steps) or "cycle" -, `source` who
    # decided it and when.
    record Ceiling, target : String, ms : Float64?, per : String?, source : String

    # THE CEILINGS: absolute frame-time targets as instruction ceilings beside the exact budgets (docs/perf/README.md,
    # "Ceilings"). One factor, `instructions_per_ms` (`from`: its derivation - perf/calibration.yml), turns a target
    # of T ms into T x factor instructions a frame / step / cycle. A DECISION, NOT A MEASUREMENT - the one deliberate
    # exception to "every budget derived": a rebase carries the ceilings over as they are (Scorecard.rebase), so only
    # an explicit edit of perf/budgets.yml moves one, and a scenario that grows past its ceiling fails until it is
    # made faster or the target is changed by hand.
    class Ceilings
      PER = {"frame", "step", "cycle"}
      # A ceiling a frame / step / cycle is under 10^12 instructions (~2.5 min of CPU at the calibrated factor)
      MAX_INSTRUCTIONS = 1_000_000_000_000_i64

      getter instructions_per_ms : Int64
      getter from : String
      getter scenarios : Hash(String, Ceiling)

      def initialize(@instructions_per_ms : Int64, @from : String, @scenarios : Hash(String, Ceiling))
      end

      def_equals_and_hash @instructions_per_ms, @from, @scenarios

      # The ceiling of `scenario` in instructions a `per` (its frame / step / cycle), nil where it has no target
      def instructions(scenario : String) : Int64?
        ms = @scenarios[scenario]?.try(&.ms) || return nil
        (@instructions_per_ms * ms).round.to_i64
      end

      def self.parse(any : YAML::Any) : Ceilings
        top = mapping(any, "ceilings", {"instructions_per_ms", "from", "scenarios"})
        factor = at(top, "instructions_per_ms").as_i64? || refuse("ceilings: instructions_per_ms is no integer")
        refuse("ceilings: instructions_per_ms must be > 0") unless factor > 0
        scenarios = mapping(at(top, "scenarios"), "ceilings: scenarios", nil).to_h do |name, spec|
          scenario = name.as_s? || refuse("ceilings: a scenario name is no string")
          entry = mapping(spec, "ceilings: #{scenario}", {"target", "ms", "per", "source"})
          target = text(entry, "target", scenario)
          source = text(entry, "source", scenario)
          if target == "none"
            # nothing a rebase would drop: a "none" says why, and no target's parts
            refuse("ceilings: #{scenario}: target \"none\" with ms / per") if entry.has_key?(YAML::Any.new("ms")) || entry.has_key?(YAML::Any.new("per"))
            next {scenario, Ceiling.new(target, nil, nil, source)}
          end
          raw = at(entry, "ms")
          ms = raw.as_i64?.try(&.to_f64) || raw.as_f? || refuse("ceilings: #{scenario}: ms is no number")
          refuse("ceilings: #{scenario}: ms #{ms} is not a finite number") unless ms.finite?
          refuse("ceilings: #{scenario}: ms must be > 0") unless ms > 0
          refuse("ceilings: #{scenario}: #{ms} ms is under one instruction") unless (factor * ms).round >= 1
          # no frame-time target is that long, and a ceiling's instructions a cycle stay far inside Int64
          refuse("ceilings: #{scenario}: #{ms} ms x #{factor} Ir a ms is #{MAX_INSTRUCTIONS.format} Ir or more - no frame-time target") unless (factor * ms).round < MAX_INSTRUCTIONS
          per = text(entry, "per", scenario)
          refuse("ceilings: #{scenario}: per #{per} - one of #{PER.join(", ")}") unless PER.includes?(per)
          {scenario, Ceiling.new(target, ms, per, source)}
        end
        new(factor, text(top, "from", "ceilings"), scenarios)
      end

      private def self.refuse(why : String) : NoReturn
        raise YAML::ParseException.new(why, 0, 0)
      end

      # `any` as a mapping whose keys are all `known` (nil: any key): a key a rebase would not write back is refused
      private def self.mapping(any : YAML::Any, what : String, known : Tuple?) : Hash(YAML::Any, YAML::Any)
        h = any.as_h? || refuse("#{what}: no mapping")
        if known
          h.each_key do |k|
            refuse("#{what}: unknown key #{k.raw.inspect}") unless (key = k.as_s?) && known.includes?(key)
          end
        end
        h
      end

      private def self.at(h : Hash(YAML::Any, YAML::Any), key : String) : YAML::Any
        h[YAML::Any.new(key)]? || refuse("ceilings: no \"#{key}\"")
      end

      # A string value - one without `|` or a line break, either of which would split the scorecard's row
      private def self.text(h : Hash(YAML::Any, YAML::Any), key : String, what : String) : String
        value = at(h, key).as_s? || refuse("#{what}: #{key} is no string")
        refuse("#{what}: #{key} holds a \"|\" (it would split the scorecard's row)") if value.includes?('|')
        refuse("#{what}: #{key} holds a line break (it would split the scorecard's row)") if value.includes?('\n') || value.includes?('\r')
        value
      end

      # The YAML a rebase writes back: what was read, unchanged
      def to_yaml(yaml : YAML::Builder) : Nil
        q = YAML::ScalarStyle::DOUBLE_QUOTED
        yaml.mapping do
          yaml.scalar "instructions_per_ms"; yaml.scalar @instructions_per_ms
          yaml.scalar "from"; yaml.scalar @from, style: q
          yaml.scalar "scenarios"
          yaml.mapping do
            @scenarios.each do |name, c|
              yaml.scalar name
              yaml.mapping do
                yaml.scalar "target"; yaml.scalar c.target, style: q
                if (ms = c.ms) && (per = c.per)
                  yaml.scalar "ms"; ms == ms.round ? yaml.scalar(ms.to_i64) : yaml.scalar(ms)
                  yaml.scalar "per"; yaml.scalar per, style: q
                end
                yaml.scalar "source"; yaml.scalar c.source, style: q
              end
            end
          end
        end
      end
    end

    class Budgets
      getter signature : Signature
      getter entries : Hash(String, Hash(String, {Int64, Int64, String}))
      getter ceilings : Ceilings?

      def initialize(@signature : Signature, @entries : Hash(String, Hash(String, {Int64, Int64, String})),
                     @ceilings : Ceilings? = nil)
      end

      def self.parse(text : String) : Budgets
        doc = YAML.parse(text)
        sig = at(doc, "signature")
        signature = Signature.new(at(sig, "compiler").raw.to_s, at(sig, "release").as_bool, at(sig, "cpu").raw.to_s,
          at(sig, "glibc").raw.to_s, sig["library"]?.try(&.raw.to_s) || "", sig["seed"]?.try(&.raw.to_s) || "random",
          sig["markers"]?.try(&.raw.to_s) || "parallel", sig["monitor"]?.try(&.raw.to_s) || "on",
          sig["environment"]?.try(&.raw.to_s) || "", sig["clock"]?.try(&.raw.to_s) || "real",
          sig["counter"]?.try(&.raw.to_s) || "none", sig["libraries"]?.try(&.raw.to_s) || "")
        entries = {} of String => Hash(String, {Int64, Int64, String})
        at(doc, "scenarios").as_h.each do |name, counters|
          entries[name.as_s] = counters.as_h.to_h do |counter, spec|
            {counter.as_s, {at(spec, "budget").as_i64, at(spec, "tolerance").as_i64, spec["from"]?.try(&.as_s) || ""}}
          end
        end
        ceilings = doc.as_h[YAML::Any.new("ceilings")]?.try { |c| Ceilings.parse(c) }
        new(signature, entries, ceilings)
      end

      # A mapping's value by its YAML key - not YAML::Any#[](String), which looks a String up in a Hash(YAML::Any, _)
      # and so fails to compile where a consumer makes Hash#[] take only its key type (embrace does)
      private def self.at(any : YAML::Any, key : String) : YAML::Any
        any.as_h[YAML::Any.new(key)]? || raise YAML::ParseException.new("budgets: no \"#{key}\"", 0, 0)
      end

      def budget(scenario : String, counter : String) : {Int64, Int64}?
        @entries[scenario]?.try(&.[counter]?).try { |b| {b[0], b[1]} }
      end

      # The gate. Another build (compiler, glibc, a hash seed not fixed, parallel GC markers, the runtime monitor
      # running, another process environment, the real clock; for the instructions also another callgrind or emulated
      # CPU, other window libraries) leaves the CPU columns ungated; another crymble-ui than the budgets were taken against - or an unknown
      # one - leaves EVERY column ungated: the budgets do not hold for it (a consumer's CI never gates against an
      # unpublished library).
      def check(results : Array(Result), signature : Signature) : Array(Verdict)
        foreign = {"cpu.instructions" => @signature.mismatch(signature, "cpu.instructions"),
                   "cpu.gc_bytes"     => @signature.mismatch(signature, "cpu.gc_bytes")}
        other_library = @signature.library_mismatch(signature)
        verdicts = results.flat_map do |result|
          if why = result.invalid
            next [Verdict.new(result.scenario, "*", nil, nil, nil, State::Invalid, why)]
          end
          result.per_cycle.map do |counter, value|
            budgeted = budget(result.scenario, counter)
            if counter == "cpu.cycles"
              Verdict.new(result.scenario, counter, value, nil, nil, State::Ungated, "cycles: load-sensitive, never gated")
            elsif counter == "cpu.hw_instructions"
              Verdict.new(result.scenario, counter, value, nil, nil, State::Ungated, "the hardware's: a local signal, never gated")
            elsif other_library
              Verdict.new(result.scenario, counter, value, budgeted.try(&.[0]), budgeted.try(&.[1]), State::Ungated, other_library)
            elsif Scorecard.build_bound?(counter) && (why = foreign[counter]?)
              Verdict.new(result.scenario, counter, value, budgeted.try(&.[0]), budgeted.try(&.[1]), State::Ungated,
                "another build: #{why}")
            elsif budgeted
              b, tolerance = budgeted
              state = value > b + tolerance ? State::Over : (value < b - tolerance ? State::Under : State::Ok)
              Verdict.new(result.scenario, counter, value, b, tolerance, state)
            else
              Verdict.new(result.scenario, counter, value, nil, nil, State::Unbudgeted)
            end
          end
        end
        # every budget must have its result: a scenario not run (renamed, dropped, its runner failed) or a counter not
        # read fails - except a CPU counter the source could not read (no perf_event), reported once as ungated
        @entries.each do |scenario, counters|
          result = results.find { |r| r.scenario == scenario }
          if result.nil?
            verdicts << Verdict.new(scenario, "*", nil, nil, nil, State::Missing, "budgeted, but no result")
            next
          end
          next if result.invalid
          counters.each do |counter, (b, tolerance, _)|
            next if result.per_cycle.has_key?(counter)
            # no callgrind: the GC's bytes were read, the instructions were not
            if counter == "cpu.instructions" && result.per_cycle.has_key?("cpu.gc_bytes")
              verdicts << Verdict.new(scenario, counter, nil, b, tolerance, State::Ungated, "not read here (no callgrind)")
            else
              verdicts << Verdict.new(scenario, counter, nil, b, tolerance, State::Missing, "budgeted, but not read")
            end
          end
        end
        verdicts
      end

      # THE CEILINGS' GATE, beside `check` (independent of every exact budget): a row per scenario
      # (CEILING_COUNTER) - its instructions per cycle against its ceiling per cycle (the ceiling a frame / step /
      # cycle times the cycle's frames / steps / 1). OVER when above it, naming the target in ms; ok with the headroom
      # said. Judged on the budgets' build only (Signature#mismatch for cpu.instructions: the factor was calibrated on
      # it) - but against any crymble-ui: a target does not follow the library the budgets were taken against. No
      # target decided: said (unbudgeted), never failed. Every scenario names its ceiling: one with a result or a
      # budget but no ceiling entry is MISSING, and so is a ceiling without a result (a renamed or dropped scenario).
      def check_ceilings(results : Array(Result), signature : Signature) : Array(Verdict)
        foreign = @signature.mismatch(signature, "cpu.instructions")
        ceilings = @ceilings
        names = results.map(&.scenario) | @entries.keys | (ceilings.try(&.scenarios.keys) || [] of String)
        names.compact_map do |scenario|
          result = results.find { |r| r.scenario == scenario }
          next nil if result.try(&.invalid) # the budgets' verdict: INVALID
          c = ceilings.try(&.scenarios[scenario]?)
          next ceiling_verdict(scenario, nil, nil, State::Missing,
            "no ceiling: every scenario names its frame-time target (perf/budgets.yml ceilings; target \"none\" with why, where none is decided)") unless c && ceilings
          next ceiling_verdict(scenario, nil, nil, State::Missing, "a ceiling, but no result") unless result
          value = result.per_cycle["cpu.instructions"]?
          ms, per = c.ms, c.per
          next ceiling_verdict(scenario, value, nil, State::Unbudgeted, "no target: #{c.source}") unless ms && per
          per_unit = ceilings.instructions(scenario).not_nil!
          what = "#{c.target} <= #{ms == ms.round ? ms.to_i64 : ms} ms a #{per} = #{per_unit.format} Ir a #{per} " \
                 "(#{ceilings.instructions_per_ms.format} Ir a ms; #{c.source})"
          next ceiling_verdict(scenario, nil, nil, State::Ungated, "#{what}: not read here (no callgrind)") unless value
          next ceiling_verdict(scenario, value, nil, State::Ungated, "#{what}: another build: #{foreign}") if foreign
          units = case per
                  when "frame" then result.per_cycle["renderer.layer.frames"]? || 0_i64
                  when "step"  then result.steps.to_i64
                  else              1_i64
                  end
          unless units > 0
            next ceiling_verdict(scenario, value, nil, State::Missing,
              "#{what}: per #{per}, but the scenario #{per == "frame" ? "drew no frame" : "ran no step"}")
          end
          limit = per_unit * units
          share = ->(part : Float64) { q = part.round(1); q == q.round ? q.to_i64.to_s : q.to_s }
          reads = "reads #{(value // units).format} a #{per}"
          if value > limit
            ceiling_verdict(scenario, value, limit, State::Over,
              "OVER CEILING: #{what}: #{reads}, #{share.call((value - limit) * 100.0 / limit)} % over")
          else
            ceiling_verdict(scenario, value, limit, State::Ok, "#{what}: #{reads}, #{share.call((limit - value) * 100.0 / limit)} % headroom")
          end
        end
      end

      private def ceiling_verdict(scenario : String, value : Int64?, limit : Int64?, state : State, reason : String) : Verdict
        Verdict.new(scenario, CEILING_COUNTER, value, limit, limit ? 0_i64 : nil, state, reason)
      end
    end

    def self.failed?(verdicts : Array(Verdict)) : Bool
      verdicts.any? { |v| v.state.over? || v.state.under? || v.state.invalid? || v.state.missing? }
    end

    # THE CROSS-BINARY NOISE of --controls: another binary - its heap layout, its type numbering - moves a scenario's CPU
    # counters even where nothing it runs changed. Per {scenario, counter}: 2 x the largest deviation of a no-op build's
    # processes (it differs as a plant build and a type-adding change do: new types) from the defaults' median.
    def self.cross_binary(defaults : Array(Array(Result)), noops : Array(Array(Result))) : Hash({String, String}, Int64)
      base = {} of {String, String} => Array(Int64)
      defaults.flatten.each { |r| r.per_cycle.each { |c, v| (base[{r.scenario, c}] ||= [] of Int64) << v } }
      noise = base.keys.to_h { |k| {k, 0_i64} }
      noops.flatten.each do |r|
        r.per_cycle.each do |c, v|
          values = base[{r.scenario, c}]? || next
          noise[{r.scenario, c}] = {noise[{r.scenario, c}], 2_i64 * (v - median(values)).abs}.max
        end
      end
      noise
    end

    # What a plant moved in a scenario it does not target: an OVER / UNDER of a counter of the plant's `family` beyond
    # its tolerance plus its cross-binary noise, and every INVALID / MISSING. A non-target is judged by the plant's
    # family alone: what the plant's own code costs in another column there (the damage plant's walk of the tree, in
    # the instructions) is that code's, not the scenario's - and a family counter it moves is the regression it plants.
    def self.moved(verdicts : Array(Verdict), noise : Hash({String, String}, Int64), family : Array(String)) : Array(Verdict)
      verdicts.select do |v|
        next true if v.state.invalid? || v.state.missing?
        next false unless v.state.over? || v.state.under?
        next false unless family.includes?(v.counter)
        excess = (v.value.not_nil! - v.budget.not_nil!).abs - v.tolerance.not_nil!
        excess > (noise[{v.scenario, v.counter}]? || 0_i64)
      end
    end

    # The scorecard: a row per counter - value per cycle, per step (with `results`: their steps), budget, delta, state -
    # and, per arm, its value per cycle beside (never gated)
    def self.markdown(verdicts : Array(Verdict), signature : Signature, results : Array(Result) = [] of Result,
                      arms : Hash(String, Array(Result)) = {} of String => Array(Result)) : String
      steps = results.to_h { |r| {r.scenario, r.steps} }
      frames = results.to_h { |r| {r.scenario, r.per_cycle["renderer.layer.frames"]? || 0_i64} }
      share = ->(value : Int64, n : Int64) do
        q = value / n
        q == q.round ? q.to_i64.to_s : q.round(2).to_s
      end
      String.build do |io|
        io << "# Performance scorecard\n\n"
        io << "Generated by tools/scorecard.sh - do not edit. Build: " << signature << ".\n\n"
        io << "| scenario | counter | value | per step | per frame | budget | delta | state |"
        arms.each_key { |arm| io << " " << arm << " |" }
        io << "\n|---|---|---|---|---|---|---|---|" << "---|" * arms.size << "\n"
        verdicts.each do |v|
          value = v.value
          b = v.budget
          delta = value && b ? (value > b ? "+#{value - b}" : (value - b).to_s) : "-"
          per_step = value && (n = steps[v.scenario]?) ? share.call(value, n.to_i64) : "-"
          f = frames[v.scenario]? || 0_i64
          per_frame = value && f > 0 ? share.call(value, f) : "-"
          state = case v.state
                  when .over?       then v.reason || "OVER"
                  when .under?      then "UNDER"
                  when .invalid?    then "INVALID: #{v.reason}"
                  when .missing?    then "MISSING: #{v.reason}"
                  when .ungated?    then "ungated (#{v.reason})"
                  when .unbudgeted? then v.reason.try { |r| "unbudgeted (#{r})" } || "unbudgeted"
                  else                   v.reason.try { |r| "ok (#{r})" } || "ok"
                  end
          io << "| " << v.scenario << " | " << v.counter << " | " << (value || "-") << " | " << per_step << " | " << per_frame << " | " <<
            (b || "-") << " | " << delta << " | " << state << " |"
          arms.each_value do |arm_results|
            io << " " << (arm_results.find { |r| r.scenario == v.scenario }.try(&.per_cycle[v.counter]?) || "-") << " |"
          end
          io << "\n"
        end
      end
    end

    # New budgets from `runs` (each a run of every scenario, separate processes): every budgeted counter as it read,
    # tolerance 0, no floor, no constant. The measuring process is closed (one fixed environment, seed, clock, one
    # thread, one GC marker) and its counters are exact - the ledger, the renderer's counters, the GC bytes, and the
    # instructions as callgrind counts them (src/testing/callgrind.cr) - so one run determines every value; the runs
    # after it CONFIRM that: a counter that differs between them is refused (a channel into the window that is not
    # held, or a counter that is not exact - a tolerance would only hide it). So a rebase is one clean run plus one
    # confirming run (tools/scorecard.sh --rebase: 2), refused with fewer than 2 or while any scenario is INVALID.
    # The hardware's counts (cpu.hw_instructions, cpu.cycles) are never budgeted.
    # The ceilings (`ceilings`: the old budgets') are written back as they were: a decision, never derived from a run.
    def self.rebase(runs : Array(Array(Result)), signature : Signature, from : String, ceilings : Ceilings? = nil) : String
      invalid = runs.flatten.select(&.invalid)
      raise RebaseRefused.new("INVALID: #{invalid.map { |r| "#{r.scenario} (#{r.invalid})" }.uniq.join(", ")}") unless invalid.empty?
      raise RebaseRefused.new("#{runs.size} run(s): a rebase is one run and at least one that confirms it") if runs.size < 2
      {"counter" => signature.counter, "window libraries" => signature.libraries}.each do |what, value|
        raise RebaseRefused.new("the runs' #{what} varied: one build per budget file") if value == "varied"
      end
      # a rebase budgets the gated count: budgets without one could never gate a CPU column (every check green)
      unless counter?(signature.counter) && hash16?(signature.libraries)
        raise RebaseRefused.new("no probed callgrind counter (#{signature.counter}, window libraries " \
                                "#{signature.libraries.presence || "none"}): a rebase budgets the gated count")
      end
      # each run signed alone: the runs must confirm each other's signature too
      if runs.map { |run| libraries_of(run) }.uniq.size > 1
        raise RebaseRefused.new("the window libraries differ between runs")
      end
      raise RebaseRefused.new("the counter differs between runs") if runs.map { |run| counter_of(run) }.uniq.size > 1
      by_scenario = runs.flatten.group_by(&.scenario)
      # every scenario, and every build-bound counter of it, in every run: missing from one, it is unconfirmed there
      by_scenario.each_key do |name|
        found = runs.count { |run| run.any? { |r| r.scenario == name } }
        raise RebaseRefused.new("#{name}: read in #{found} of #{runs.size} runs - unconfirmed where it is missing") if found != runs.size
      end
      YAML.build do |yaml|
        yaml.mapping do
          yaml.scalar "signature"
          yaml.mapping do
            q = YAML::ScalarStyle::DOUBLE_QUOTED # strings stay strings ("2.39" is no float)
            yaml.scalar "compiler"; yaml.scalar signature.compiler, style: q
            yaml.scalar "release"; yaml.scalar signature.release
            yaml.scalar "cpu"; yaml.scalar signature.cpu, style: q
            yaml.scalar "glibc"; yaml.scalar signature.glibc, style: q
            yaml.scalar "library"; yaml.scalar signature.library, style: q
            yaml.scalar "seed"; yaml.scalar signature.seed, style: q
            yaml.scalar "markers"; yaml.scalar signature.markers, style: q
            yaml.scalar "monitor"; yaml.scalar signature.monitor, style: q
            yaml.scalar "environment"; yaml.scalar signature.environment, style: q
            yaml.scalar "clock"; yaml.scalar signature.clock, style: q
            yaml.scalar "counter"; yaml.scalar signature.counter, style: q
            yaml.scalar "libraries"; yaml.scalar signature.libraries, style: q
          end
          if ceilings
            yaml.scalar "ceilings"
            ceilings.to_yaml(yaml)
          end
          yaml.scalar "scenarios"
          yaml.mapping do
            by_scenario.each do |name, results|
              yaml.scalar name
              yaml.mapping do
                results.flat_map(&.per_cycle.keys).uniq!.each do |counter|
                  next unless budgeted?(counter)
                  values = results.map { |r| r.per_cycle[counter]? || 0_i64 }
                  # a build-bound counter from the processes that read it (one without callgrind reads no instructions)
                  values = results.compact_map(&.per_cycle[counter]?) if build_bound?(counter)
                  read = runs.count { |run| run.any? { |r| r.scenario == name && r.per_cycle.has_key?(counter) } }
                  if read != runs.size
                    raise RebaseRefused.new("#{name} #{counter}: read in #{read} of #{runs.size} runs - unconfirmed where it is missing")
                  end
                  if values.uniq.size > 1
                    what = exact?(counter) ? "the ledger differs between runs" : "differs between runs - not closed, or not exact"
                    raise RebaseRefused.new("#{name} #{counter}: #{what} #{values.uniq}")
                  end
                  budget, tolerance = values.first, 0_i64
                  yaml.scalar counter
                  yaml.mapping do
                    yaml.scalar "budget"; yaml.scalar budget
                    yaml.scalar "tolerance"; yaml.scalar tolerance
                    yaml.scalar "from"; yaml.scalar from, style: YAML::ScalarStyle::DOUBLE_QUOTED
                  end
                end
              end
            end
          end
        end
      end
    end

    # What a rebase changes, one line per budget: "scenario counter old -> new"
    def self.rebase_diff(old : Budgets, fresh : Budgets) : String
      lines = [] of String
      (old.entries.keys | fresh.entries.keys).each do |scenario|
        counters = (old.entries[scenario]?.try(&.keys) || [] of String) | (fresh.entries[scenario]?.try(&.keys) || [] of String)
        counters.each do |counter|
          a = old.budget(scenario, counter).try(&.[0])
          b = fresh.budget(scenario, counter).try(&.[0])
          lines << "#{scenario} #{counter} #{a || "(none)"} -> #{b || "(none)"}" if a != b
        end
      end
      lines.join("\n")
    end
  end
end
