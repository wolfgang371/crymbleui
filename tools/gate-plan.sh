#!/usr/bin/env bash
# The gate tool (tools/gate_plan.cr; docs/plans/gate_plan.md, phase 1): lists, prints and runs the gate steps of
# .github/workflows/ci.yml exactly as ci.yml writes them, each behind the memory wrapper of its class, and records
# what each cost in temp/gate-plan/costs.tsv. tools/cv-coherency.sh and tools/export-spec.sh read their commands
# through it.
#
# Usage: tools/gate-plan.sh --help
#   tools/gate-plan.sh --list [--small-cap-mb N]
#   tools/gate-plan.sh --dry-run --heavy-wrapper "W..." --light-wrapper "W..." [--small-cap-mb N] [STEP...]
#   tools/gate-plan.sh --run --heavy-wrapper "W..." --light-wrapper "W..." [--small-cap-mb N] [--stop-on-failure] [STEP...]
# Exit: 0 every step run green; 1 a step red or not run; 2 a usage error; 3 refused; 75 another run in this tree;
#   4 the tool does not build (the compiler's message, then "gate-plan: the tool does not build" on stderr).
# The heavy wrapper goes in front of every step ("" for none) but one whose own green record in temp/gate-plan/costs.tsv
# peaked at or under N MiB, the largest measured peak a small step may have (headroom for a cold compile is the
# caller's to leave): that one runs behind the light wrapper (no N: none does). Whether a wrapper caps the step's
# memory is the wrapper's property, not the tool's.
# The tool runs `crystal` as it finds it on PATH and names `crystal --version` in its output.
# It is BUILT here and run as a program of its own, never with `crystal run`: the snap's compiler runs its program under
# the snap's AppArmor profile, and every step would inherit it - a snap command a step starts (shards, the stock
# crystal) then finds each file the step opened for it replaced by /dev/null (2026-12-13: the release-tree run's
# `shards install` hung 3.5 hours, the scorecard's build log was empty). Built at every call, as `crystal run` would
# compile (its cache makes the second build quick), into a file of its own first: a run already going keeps its program.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
bin=$here/../temp/gate-plan/gate-plan
mkdir -p "$(dirname "$bin")"
if ! crystal build "$here/gate_plan/cli.cr" -o "$bin.$$" >&2; then
  rm -f "$bin.$$"
  echo "gate-plan: the tool does not build" >&2
  exit 4
fi
mv -f "$bin.$$" "$bin"
GATE_PLAN_FROM_SCRIPT=1 exec "$bin" "$@"
