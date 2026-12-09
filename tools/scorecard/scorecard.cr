# crymble-ui's scorecard runner (tools/scorecard.sh; docs/perf/README.md): its scenarios on the shared runner.
require "../../src/crymble-ui"
require "../../src/testing/scorecard_cli"
require "../../src/testing/scorecard_monitor_off" # the runner starts without the runtime monitor thread
require "../../src/testing/driver" # DOUBLE_CLICK_STEP
require "../../src/testing/keys"
require "../../src/testing/configurable_matrix_adapter"
require "./scenarios"

# Held for the whole run, as a spec build's is (src/core/clock.cr): no wall-time timer moves the counters, time passes by the
# scenarios' Clock.advance only
CrymbleUI::Clock.set(Time.instant)
# The measuring process's own clock, probed (Scorecard.fixed_clock): the runner hands it in, the harness reads none
PROBES = CrymbleUI::Scorecard::CLI::Probes.new(clock: -> { CrymbleUI::Scorecard.fixed_clock(-> { Time.instant }) })
exit CrymbleUI::Scorecard::CLI.run(ARGV, STDOUT, ScorecardScenarios::FACTORIES, {1200, 800}, probes: PROBES)
