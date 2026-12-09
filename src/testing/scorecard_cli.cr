require "json"
require "./test_renderer"
require "./scorecard_counters"
require "./scorecard_plants"
require "./scorecard_arms"
require "./test_font"

module CrymbleUI
  module Scorecard
    # THE SHARED RUNNER: a repo's tools/scorecard/scorecard.cr is its scenario factories and
    #   exit CrymbleUI::Scorecard::CLI.run(ARGV, STDOUT, FACTORIES, {width, height}, probes: PROBES)
    # (PROBES: the measuring process's clock handed in - Probes)
    # tools/scorecard.sh drives it:
    #   list                                   the scenarios
    #   plants                                 the planted regressions: name, family (comma-separated), target counter
    #   types                                  the library's widget types, a line each: name and type id
    #                                          (Scorecard.type_ids) - the no-op plant's build must renumber every
    #                                          one (--controls)
    #   perf                                   0 when this thread can count the hardware's instructions (perf_event)
    #   measure NAME [BLOCKS]                  one scenario, on the calling thread, on a measuring renderer: one JSON line;
    #                                          NAME "-": the scenario named on the input (tools/scorecard.sh starts
    #                                          every measuring process with the same argv)
    #                                          (under callgrind - SCORECARD_CALLGRIND names its --callgrind-out-file -
    #                                          the gated cpu.instructions; natively the hardware's counts)
    #   merge GATED NATIVE                     one result line per scenario: the callgrind process's, the native
    #                                          process's hardware counts beside (Scorecard.merge)
    #   check BUDGETS RESULTS [ARM=FILE...]    the gate: markdown, 1 when OVER / UNDER / INVALID / MISSING - the
    #                                          budgets and the frame-time ceilings beside them
    #   rebase BUDGETS FROM RUN...             new budgets (YAML), BUDGETS' ceilings carried over unchanged; the diff
    #                                          first, as comments; 1 when refused
    #   moved BUDGETS PLANT RESULTS --defaults F... --noops G...
    #                                          --controls: what the plant PLANT (one of `plants`) moved in RESULTS,
    #                                          in a counter of its family, beyond the budgets' tolerance plus the
    #                                          cross-binary noise of default vs no-op runs; 1 when anything did;
    #                                          its last line "# moved N" says the list is whole
    # Every subcommand RETURNS its exit code (2: a usage error) and writes to `io` - never exits.
    module CLI
      alias Factory = Proc(Testing::TestRenderer, Scenario)

      # What a measuring process probes about itself, into its result line: its hash seed, its GC markers, its runtime
      # monitor, its process environment, its clock, its gated counter (from the counter's creator) and the libraries
      # of its window (from the objects its dumps name) (a spec hands its own - in a spec process the first three
      # read, on a multi-core box, the values a line without them falls back to). Its clock is read only where the
      # runner's main hands its process's clock in (Scorecard.fixed_clock): unprobed, a line says "real" and gates
      # no CPU column.
      record Probes, seed : Proc(String) = -> { Scorecard.hash_seed },
        markers : Proc(String) = -> { Scorecard.gc_markers }, monitor : Proc(String) = -> { Scorecard.runtime_monitor },
        environment : Proc(String) = -> { Scorecard.process_environment }, clock : Proc(String) = -> { "real" },
        counter : Proc(String, String) = ->(creator : String) { Scorecard.counter_probe(creator) },
        libraries : Proc(Set(String), String) = ->(objects : Set(String)) { Scorecard.window_libraries(objects) }

      def self.run(argv : Array(String), io : IO, factories : Hash(String, Factory), size : {Int32, Int32},
                   plants : Array(Plant) = PLANTS, probes : Probes = Probes.new, input : IO = STDIN) : Int32
        dispatch(argv, io, factories, size, plants, probes, input)
      rescue ex : File::Error | JSON::ParseException | YAML::ParseException
        io.puts "scorecard: #{ex.message}" # bad input is a usage error (2), not a gate failure (1)
        2
      end

      private def self.dispatch(argv : Array(String), io : IO, factories : Hash(String, Factory), size : {Int32, Int32},
                                plants : Array(Plant), probes : Probes, input : IO) : Int32
        case argv[0]?
        when "list"
          factories.each_key { |name| io.puts name }
          0
        when "plants"
          plants.each { |p| io.puts "#{p.name} #{p.family.join(",")} #{p.target}" }
          0
        when "types"
          Scorecard.type_ids.each { |(name, id)| io.puts "#{name} #{id}" }
          0
        when "perf"
          Testing::PerfCounters.available? ? 0 : 1
        when "measure"
          name = argv[1]? || return usage(io)
          if name == "-"
            name = input.gets.try(&.strip).presence || (io.puts "no scenario name on the input"; return 2)
          end
          factory = factories[name]? || (io.puts "no scenario #{name}"; return 2)
          blocks = (argv[2]? || "8").to_i? || (io.puts "blocks must be a number: #{argv[2]}"; return 2)
          # text measured as the headless backend draws it (a process of its own: no spec_helper set a font, and
          # without one every text measures 0 x 0 - a layout no app has)
          Widget.font ||= Testing::TestFont.new
          # ON THE CALLING FIBER - in the measuring process the main one, its thread the only one, pinned (no runtime
          # monitor: CrymbleUI.pinned?); the counters count this thread and refuse a fiber that is not pinned. A second
          # thread moved the frames' instructions: with them on an Isolated context's thread (CrymbleUI.on_gui_thread,
          # the main thread waiting for it) a scenario's instructions spread up to ~1100 over 30 processes, with them
          # here <= 40 (the same binary otherwise, 2026-11-02). Headless, nothing needs the GUI thread.
          # THE LAYOUT-NOISE PROBE (tools/scorecard.sh --layout-noise): SCORECARD_PAD "COUNT,SIZE" - COUNT live byte
          # buffers of SIZE bytes, made before the scenario and kept to the end, read by nothing: only where the
          # allocator places what follows differs. Unset (every gated run): nothing made. The line says what was laid
          # (Result#pad: spec/testing/scorecard_cli_spec.cr)
          pad = Scorecard.heap_pad(ENV["SCORECARD_PAD"]?) || (io.puts "SCORECARD_PAD must be COUNT,SIZE"; return 2)
          renderer = Testing::TestRenderer.new(size[0], size[1], pixels: false)
          scenario = factory.call(renderer)
          source = LiveSource.new(ENV["SCORECARD_CALLGRIND"]?)
          result = Scorecard.measure(scenario, source, blocks)
          hardware = source.hardware
          # the hardware's count holds only counted whole (every read counted, the far transfers subtracted)
          unless hardware == "counted"
            result = result.copy_with(per_cycle: result.per_cycle.reject { |c, _| c == "cpu.hw_instructions" })
          end
          result = result.copy_with(per_cycle: result.per_cycle.reject { |c, _| c == "cpu.cycles" }) if hardware == "not counted"
          counter = source.counter
          counter = probes.counter.call(counter) if counter.starts_with?("callgrind ")
          result = Scorecard.with_counter(result, counter, source.callgrind.try(&.failure) || "")
          libraries = source.callgrind.try { |c| c.failed? ? "" : probes.libraries.call(window_objects(c)) } || ""
          line = result_json(result.copy_with(seed: probes.seed.call, markers: probes.markers.call, monitor: probes.monitor.call,
            environment: probes.environment.call, clock: probes.clock.call, libraries: libraries, hardware: hardware,
            pad: Scorecard.pad_label(pad)))
          source.close
          io.puts line
          pad.size # the pad lives as long as the measurement
          0
        when "merge"
          return usage(io) unless argv.size == 3
          Scorecard.merge(read_results(argv[1]), read_results(argv[2])).each { |r| io.puts result_json(r) }
          0
        when "check"
          return usage(io) unless argv.size >= 3
          budgets = Budgets.parse(File.read(argv[1]))
          results = read_results(argv[2])
          signature = signature_of(results)
          verdicts = budgets.check(results, signature) + budgets.check_ceilings(results, signature)
          arms = argv[3..].to_h { |spec| name, _, path = spec.partition('='); {name, read_results(path)} }
          io.puts Scorecard.markdown(verdicts, signature, results, arms)
          Scorecard.failed?(verdicts) ? 1 : 0
        when "moved"
          # moved BUDGETS PLANT RESULTS --defaults F... --noops G..., each list non-empty; PLANT one the runner lists
          d = 4
          n = argv.index("--noops") || return usage(io)
          return usage(io) unless argv[d]? == "--defaults" && n > d + 1 && argv.size > n + 1
          plant = plants.find { |p| p.name == argv[2] } || (io.puts "no plant #{argv[2]}"; return 2)
          budgets = Budgets.parse(File.read(argv[1]))
          results = read_results(argv[3])
          noise = Scorecard.cross_binary(argv[d + 1...n].map { |p| read_results(p) }, argv[n + 1..].map { |p| read_results(p) })
          signature = signature_of(results)
          moved = Scorecard.moved(budgets.check(results, signature), noise, plant.family)
          noise.each { |(scenario, counter), value| io.puts "# cross-binary #{scenario} #{counter} #{value}" if value > 0 }
          moved.each do |v|
            io.puts "#{v.scenario} #{v.counter} #{v.state} #{v.value} (budget #{v.budget} +- #{v.tolerance}, " \
                    "cross-binary #{noise[{v.scenario, v.counter}]? || 0})"
          end
          io.puts "# moved #{moved.size}" # the last line: the caller knows the list is whole (a crash writes none)
          moved.empty? ? 0 : 1
        when "rebase"
          return usage(io) unless argv.size >= 4
          old = File.exists?(argv[1]) ? Budgets.parse(File.read(argv[1])) : nil
          runs = argv[3..].map { |path| read_results(path) }
          begin
            all = runs.flatten
            signature = signature_of(all)
            yaml = Scorecard.rebase(runs, signature, from: argv[2], ceilings: old.try(&.ceilings))
          rescue ex : RebaseRefused
            io.puts "rebase refused: #{ex.message}"
            return 1
          end
          diff = old ? Scorecard.rebase_diff(old, Budgets.parse(yaml)) : "(no budgets before)"
          diff.each_line { |l| io.puts "# #{l}" }
          io.puts "# every budgeted counter identical in all #{runs.size} runs: tolerance 0"
          io.puts yaml
          0
        else
          usage(io)
        end
      end

      # The run's signature: this checking process's build, the results' probes
      private def self.signature_of(results : Array(Result)) : Signature
        Signature.current.copy_with(seed: Scorecard.seed_of(results), markers: Scorecard.markers_of(results),
          monitor: Scorecard.monitor_of(results), environment: Scorecard.environment_of(results),
          clock: Scorecard.clock_of(results), counter: Scorecard.counter_of(results), libraries: Scorecard.libraries_of(results))
      end

      # The objects callgrind's dumps name from the first read on (the dump before it holds the scenario's setup): the
      # measured halves and what runs between them (the checks, each block's GC.collect) - a superset of the window
      private def self.window_objects(counter : Testing::Callgrind::Counter) : Set(String)
        objects = Set(String).new
        (3..counter.dumps).each do |n|
          objects.concat(Testing::Callgrind.objects_of(File.read(counter.dump_file(n)))) if File.exists?(counter.dump_file(n))
        end
        objects
      end

      private def self.usage(io : IO) : Int32
        io.puts "usage: scorecard list | plants | types | perf | measure NAME [BLOCKS] | merge GATED NATIVE | check BUDGETS RESULTS [ARM=FILE...] | " \
                "rebase BUDGETS FROM RUN... | moved BUDGETS PLANT RESULTS --defaults F... --noops G..."
        2
      end

      def self.result_json(result : Result) : String
        JSON.build do |json|
          json.object do
            json.field "scenario", result.scenario
            json.field "invalid", result.invalid
            json.field "steps", result.steps
            json.field "seed", result.seed
            json.field "markers", result.markers
            json.field "monitor", result.monitor
            json.field "environment", result.environment
            json.field "clock", result.clock
            json.field "counter", result.counter
            json.field "libraries", result.libraries
            json.field "hardware", result.hardware
            json.field "pad", result.pad
            json.field "per_cycle" do
              json.object { result.per_cycle.each { |k, v| json.field k, v } }
            end
          end
        end
      end

      def self.read_results(path : String) : Array(Result)
        File.read_lines(path).reject(&.blank?).map do |line|
          doc = JSON.parse(line)
          per_cycle = doc["per_cycle"].as_h.to_h { |k, v| {k, v.as_i64} }
          Result.new(doc["scenario"].as_s, per_cycle, doc["invalid"].as_s?, doc["steps"]?.try(&.as_i) || 1,
            doc["seed"]?.try(&.as_s) || "random", doc["markers"]?.try(&.as_s) || "parallel",
            doc["monitor"]?.try(&.as_s) || "on", doc["environment"]?.try(&.as_s) || "",
            doc["clock"]?.try(&.as_s) || "real", doc["counter"]?.try(&.as_s) || "none",
            doc["libraries"]?.try(&.as_s) || "", doc["hardware"]?.try(&.as_s) || "none", doc["pad"]?.try(&.as_s) || "none")
        end
      end
    end
  end
end
