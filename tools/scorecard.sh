#!/usr/bin/env bash
# THE SCORECARD (docs/perf/README.md): every scenario measured by exact counters (ASLR off, a fixed hash seed and clock,
# one GC marker, no runtime monitor thread, one fixed process environment, glibc's CPU-dependent choices pinned; the
# instructions counted by callgrind), against perf/budgets.yml, into perf/scorecard.md. No wall clock, no idle gate,
# no lock; the measuring processes run in parallel, one a core.
#   tools/scorecard.sh                 build (--release), measure every scenario (one callgrind process each - the
#                                      gated counts - and one native process - the hardware's, never gated), check:
#                                      exit 1 when a counter is OVER / UNDER its budget, a scenario INVALID or MISSING
#   tools/scorecard.sh --rebase [N]    N >= 2 runs (default 2: one, and one that confirms it) of every scenario -> new
#                                      budgets, every counter as it read, tolerance 0 (perf/budgets.yml; the old -> new
#                                      diff printed; refused while one is INVALID or a counter differs between runs)
#   tools/scorecard.sh --controls      the planted regressions, per scenario (each targeted scenario OVER in the plant's
#                                      family, every other unchanged in that family - within its tolerance plus the
#                                      cross-binary noise of a no-op build), and the sabotage arms (every scenario INVALID)
#   tools/scorecard.sh --layout-noise  the layout-noise probe, never gated: every scenario under callgrind once per
#                                      PAD (an inert allocation before it: Scorecard.heap_pad), the spread of each CPU
#                                      row across them -> temp/scorecard/layout-noise.md; exit 1 when any ledger or
#                                      renderer counter differs between pads (the pad was not inert)
#   --root DIR                         score the repo at DIR (default: this script's): everything runs inside DIR -
#                                      its setup.sh, tools/scorecard/scorecard.cr, perf/, temp/, git
#   --no-cpu                           allow running where valgrind is not installed (natively only: no gated
#                                      instruction count, and the native processes' environment is not the budgets'
#                                      callgrind one, so no CPU column is gated)
#   --jobs N                           measuring processes at once (default: the cores; fewer while memory is short)
#   --arm NAME=FLAGS                   (repeatable) an extra arm built with FLAGS: its columns beside the default's,
#                                      per cycle, never gated (M1's full-redraw arms)
#   --plant NAME                       build the DEFAULT with -Dscorecard_plant_NAME (gated) - CI's planted run
#   --library-id                       print the crymble-ui identity this run would sign and check (library_id below;
#                                      "" when scoring crymble-ui itself) and exit 0 - nothing built or measured
set -uo pipefail
# bash 5.1 or later: the measuring processes are reaped by `wait -n -p`
[ "${BASH_VERSINFO[0]}" -gt 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 5 ] && [ "${BASH_VERSINFO[1]}" -ge 1 ]; } ||
  { echo "tools/scorecard.sh needs bash >= 5.1 (this is $BASH_VERSION)" >&2; exit 2; }

SELF="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$(dirname "$0")/.." && pwd)"; MODE=check; RUNS=2; NO_CPU=0; ARMS=(); PLANT=""
JOBS=$(nproc 2> /dev/null || echo 1)
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="$(cd "$2" && pwd)"; shift 2 ;;
    --rebase) MODE=rebase; if [[ "${2:-}" =~ ^[0-9]+$ ]]; then RUNS="$2"; shift; fi; shift
      # exact counters: one run determines every budget, a second confirms the measuring process is closed
      [ "$RUNS" -ge 2 ] || { echo "--rebase needs >= 2 runs (one, and one that confirms it)" >&2; exit 2; } ;;
    --jobs) [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || { echo "--jobs needs a number >= 1" >&2; exit 2; }; JOBS="$2"; shift 2 ;;
    --controls) MODE=controls; shift ;;
    --layout-noise) MODE=noise; shift ;;
    --no-cpu) NO_CPU=1; shift ;;
    --arm) # one binary per name: a second arm of a name, or one named default, would build into the same file
      for a in ${ARMS[@]+"${ARMS[@]}"} default=; do
        [ "${a%%=*}" != "${2%%=*}" ] || { echo "--arm ${2%%=*}: a name already taken" >&2; exit 2; }
      done
      ARMS+=("$2"); shift 2 ;;
    --plant) PLANT="$2"; shift 2 ;;
    --library-id) MODE=library_id; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
# a rebase budgets the gated count: never without valgrind (Scorecard.rebase refuses it too)
[ "$MODE" != rebase ] || [ $NO_CPU -eq 0 ] || { echo "--rebase with --no-cpu: a rebase budgets the gated (callgrind) count" >&2; exit 2; }
cd "$ROOT" || exit 2
source setup.sh > /dev/null 2>&1

# The crymble-ui this build is made against (a consumer's scorecard): the files lib/crymble-ui holds. When it IS the
# root of a git checkout (a path dependency, a link to a checkout, a nested clone, a submodule) it is named by that
# checkout's HEAD, plus "-dirty" and a hash of its changes (tracked and untracked). Otherwise - a shards install, also
# one reached through a link into another tree, where git answers for the enclosing repository and not the library -
# by the commit shards recorded in lib/.shards.info, a file the build never reads: a stale one an old install left
# beside a link to a checkout named another commit than the files, so the checkout comes first. "unknown" when
# neither reads. Empty when scoring crymble-ui itself. (bin/crymble-web's `revision()` holds the same one-line root
# test: it runs from an app's bin/ and cannot source this file in every install, so the line is kept in both.)
# Git's location environment (GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, ... - the list `git rev-parse --local-env-vars`
# names; a git hook sets GIT_DIR) would point every call below at the caller's repository, and a hook's GIT_DIR named
# the consumer's HEAD: it is cleared, in this function's subshell only (the rest of the script labels the scored tree,
# which a caller's GIT_DIR names). When lib/crymble-ui holds a .git but git refuses it (another user's checkout:
# "dubious ownership"), "unknown" and the cause on stderr - never the .shards.info, which may be stale; without git
# installed the .shards.info is all there is.
library_id() (
  [ -e lib/crymble-ui ] || { echo ""; return; }
  local sha="" top="" refusal=""
  if command -v git > /dev/null 2>&1; then
    # shellcheck disable=SC2046 # one variable name per word
    unset $(git rev-parse --local-env-vars)
    top=$(git -C lib/crymble-ui/ rev-parse --show-toplevel 2>&1) || { refusal=$top; top=""; }
  fi
  if [ -n "$refusal" ] && [ -e lib/crymble-ui/.git ]; then
    { echo "scorecard: git cannot read the checkout in lib/crymble-ui, so the crymble-ui identity reads \"unknown\":"
      echo "  ${refusal%%$'\n'*}"
      echo "  if it is another user's checkout: git config --global --add safe.directory <path of the checkout>"
    } >&2
    echo unknown; return
  fi
  if [ -n "$top" ] && [ "$top" = "$(cd lib/crymble-ui && pwd -P)" ]; then
    sha=$(git -C lib/crymble-ui/ rev-parse HEAD)
    local changes
    # staged and unstaged edits (diff HEAD) and the untracked files' contents
    changes=$( { git -C lib/crymble-ui/ diff HEAD; git -C lib/crymble-ui/ ls-files --others --exclude-standard -z |
                 (cd lib/crymble-ui/ && xargs -0 -r cat); } | sha256sum | cut -c1-12)
    [ -n "$(git -C lib/crymble-ui/ status --porcelain)" ] && sha="$sha-dirty-$changes"
  else
    sha=$(grep -A3 '^  crymble-ui:' lib/.shards.info 2> /dev/null | grep -oE '[0-9a-f]{40}' | head -1)
  fi
  echo "${sha:-unknown}"
)
export SCORECARD_LIBRARY; SCORECARD_LIBRARY=$(library_id)
[ "$MODE" != library_id ] || { echo "$SCORECARD_LIBRARY"; exit 0; }

WORK=temp/scorecard; mkdir -p "$WORK" perf

# THE FIXED HASH SEED, beside ASLR off: Crystal seeds its hasher from getrandom per process, and a large Hash's probing
# follows the seed (one keyed by address would follow the heap layout too: the library's keys hash by creation, StableHash). fixed_seed.c,
# preloaded into each measuring process (never an app), answers getrandom with a constant. Each measuring process
# PROBES the seed it got (Scorecard.hash_seed) and its result says so: a preload that failed, or no shim (no Linux, no
# gcc, a failed build), signs "hash seed random" and gates no CPU column. Built by every run (the shims below),
# written atomically, so a broken build leaves no shim.
# ONE GC MARKER, beside the seed: bdwgc marks in parallel by default (a helper thread per core), and its per-block mark
# counts are approximate there - the sweep after each block's GC.collect frees, sweeps or skips blocks by them, so the
# frame thread's allocations refill by paths the markers' race chose (panel_drag's instructions split into levels
# 534.4 K / 537.3 K; with one marker 533117-533174). libgc reads GC_MARKERS once, at GC_init: only the environment can
# set it. Each measuring process PROBES its marker count (Scorecard.gc_markers) and its result says so: a process that
# marked in parallel signs "GC markers parallel" and gates no CPU column.
# NO RUNTIME MONITOR, beside both: the runner (its main file requires src/testing/scorecard_monitor_off.cr) starts
# without Crystal's monitor thread SYSMON, whose 10 ms tick allocates - another thread's allocations in step with wall
# time, which reshape the free lists the frame thread refills from (rebuild_bottom_up's instructions spread 4.5 M over
# processes with it, ~1 K without). Each measuring process PROBES its threads (Scorecard.runtime_monitor) and its
# result says so: a process with a thread named SYSMON signs "runtime monitor on" and gates no CPU column.
# What this script set up, each process's line must say (EXPECT): a line that reads otherwise - the shim preloaded but
# the seed random, GC_MARKERS=1 but parallel markers, a runner that started its monitor - fails the run (exit 2): the
# setup broke, which an ungated column would only report.
# ONE FIXED PROCESS ENVIRONMENT, beside all three: what the kernel and the loader hand a process moves its
# instructions - every getenv scans the whole environment (the library reads its diagnostic flags on its paths: one
# variable more, panel_drag +121 instructions a cycle), the working directory is read at start (a longer one:
# column_drag +35 K), the stack's soft limit places every mapping (16 MB instead of 8: column_drag -118.7 K), a
# terminal on stdio takes the runtime's other paths. So every measuring process starts the same, from any shell,
# terminal, checkout, repo or arm: `env -i` with the list below and nothing else (no PATH, no TERM, no SCORECARD_LIBRARY
# - the checking process reads that, never a measuring one); the working directory /; every path through descriptor 3,
# which holds $MEASURE open (MEASURE_FD: the libraries' directories and the shims built there, every
# arm's binary linked to $MEASURE/scorecard), so no path names the checkout; no other descriptor beyond stdio; the same
# argv for every scenario (`measure -`: the name on stdin); stdin and stderr files; the stack's soft limit 8 MB. Each
# measuring process PROBES its environment (Scorecard.process_environment: a hash of argv, envp, the executed path, the
# working directory, the stdio kinds, the open descriptors, the stack position, the personality and the stack limit -
# never a property of the binary: a changed build probes the same environment, so it is gated, its ceilings too) and
# its result says so; a run whose lines differ fails here (exit 2), and a run in another environment than the
# budgets' gates no CPU column.
MEASURE=$WORK/m
MEASURE_FD=/proc/self/fd/3
STACK_KB=8192
rm -rf "$MEASURE"; mkdir -p "$MEASURE"
[ -n "${SFML3:-}" ] && [ -n "${CSFML3:-}" ] || { echo "== FAILED: setup.sh set no SFML3 / CSFML3 (the libraries' directories)" >&2; exit 2; }
SETARCH=$(command -v setarch) || { echo "== FAILED: no setarch (util-linux): the runner measures with ASLR off" >&2; exit 2; }
# GLIBC'S CPU-DEPENDENT CHOICES PINNED, beside the environment: glibc picks its string, memory and maths routines
# (ifuncs) by the CPU it runs on - __memmove_avx_unaligned_erms here, __memmove_sse2_unaligned on another, libm's
# __floor_sse41 or __floor_c -, and sizes its copies by the cache sizes the CPU reports. So every measuring process
# masks every feature above baseline x86-64 (SSE2) and every preference, and fixes the cache sizes and thresholds:
# the same routines on any x86-64, whatever its vendor, model or caches (ld.so --list-diagnostics: one active feature
# set, one set of thresholds, under every mask tried). The memset thresholds too (glibc 2.40 on): the non-temporal one
# fixed, and rep stosb's set to the same value - on AMD glibc takes rep stosb's from the non-temporal one whatever its
# own tunable says, so only that value reads the same on every vendor (natively AMD Zen+ and under valgrind's Intel:
# one active ifunc-relevant feature set, one set of preferences and thresholds, the same routines; what still differs
# - CPUID bits no ifunc reads, the reported cache levels - only feeds defaults the pin replaces). LD_BIND_NOW=1:
# every symbol bound at start, so no lazy binding (_dl_runtime_resolve, whose state save follows the CPU's XSAVE
# area) runs inside a window.
TUNABLES='glibc.cpu.hwcaps=-SSE3,-SSSE3,-SSE4_1,-SSE4_2,-AVX,-AVX2,-AVX512F,-AVX512BW,-AVX512CD,-AVX512DQ,-AVX512VL'
TUNABLES+=',-AVX512ER,-AVX512PF,-AVX_VNNI,-FMA,-FMA4,-F16C,-BMI1,-BMI2,-LZCNT,-MOVBE,-POPCNT,-ERMS,-FSRM,-RTM,-XSAVE'
TUNABLES+=',-XSAVEC,-OSXSAVE,-Fast_Rep_String,-Fast_Unaligned_Load,-Fast_Unaligned_Copy,-Fast_Copy_Backward,-Slow_BSF'
TUNABLES+=',-Slow_SSE4_2,-AVX_Fast_Unaligned_Load,-Prefer_ERMS,-Prefer_FSRM,-Prefer_No_VZEROUPPER,-Prefer_No_AVX512'
TUNABLES+=',-MathVec_Prefer_No_AVX512,-Prefer_PMINUB_for_stringop,-Avoid_Short_Distance_REP_MOVSB'
TUNABLES+=',-Avoid_Non_Temporal_Memset,-Avoid_STOSB'
TUNABLES+=':glibc.cpu.x86_data_cache_size=0x8000:glibc.cpu.x86_shared_cache_size=0x100000'
TUNABLES+=':glibc.cpu.x86_non_temporal_threshold=0xc0000:glibc.cpu.x86_rep_movsb_threshold=0x2000'
TUNABLES+=':glibc.cpu.x86_memset_non_temporal_threshold=0xc0000:glibc.cpu.x86_rep_stosb_threshold=0xc0000'
MEASURE_ENV=(env -i GC_MARKERS=1 "LD_LIBRARY_PATH=$MEASURE_FD/sfml:$MEASURE_FD/csfml" "GLIBC_TUNABLES=$TUNABLES" LD_BIND_NOW=1)
EXPECT=('"markers":"single"')
[ -d /proc/self/task ] && EXPECT+=('"monitor":"off"')
# THE GATED INSTRUCTION COUNT: callgrind's Ir (src/testing/callgrind.cr), read by the measuring process itself from its
# own dumps (SCORECARD_CALLGRIND names the --callgrind-out-file; every dump lands in the process's own directory).
# Exact: the hardware's instructions:u counts the returns from interrupts and faults too (load and HZ move it), callgrind
# counts what the process executed. --aspace-minaddr=0x200000000 (8 GiB, the highest valgrind accepts): valgrind places
# the client's heap from there, so no number below 2^33 that differs between processes - a pid, a /proc/stat count, a
# nanosecond - can equal a heap address and keep an object alive under the GC's conservative marking (valgrind's
# default places the heap at ~100 MB, where such numbers alias it: GC_gcollect's work differed between processes);
# natively the heap lies above 2^46. The measuring process opens no perf counter under valgrind (their values would be
# such numbers). Each measuring process PROBES its counter (Scorecard.counter_probe: the dumps' callgrind version and
# the CPU valgrind emulates) and the libraries its window ran (Scorecard.window_libraries); budgets record both, and a
# run with another gates no instruction column.
VALGRIND=$(command -v valgrind || true)
CALLGRIND=("$VALGRIND" -q --tool=callgrind --aspace-minaddr=0x200000000 --collect-atstart=yes --separate-threads=yes
           "--callgrind-out-file=$MEASURE_FD/callgrind.out")
# THE FIXED CLOCK, beside the seed: tools/scorecard/fixed_clock.c answers clock_gettime with a time that advances 1 us
# a read. The real clock moved the instructions - a read through the vDSO retires a varying number of them, and what is
# read decides what code runs: single blocks of a cycle +20 .. +400 in about one process of 30, and the median follows
# one block (the blocks drift, so the median is always the same one). Each measuring process PROBES its clock
# (Scorecard.fixed_clock) and its result says so: a process with the real clock signs "clock real" and gates no CPU
# column. Both shims are built like this, by every run (never cached: the object's build id, which the budgets' window
# libraries sign, follows the whole toolchain - gcc, ld, the crt objects - and a shim cached before an OS upgrade
# signed gcc 13's build where a fresh checkout built gcc 15's; the build is reproducible, so a run builds the object
# any checkout would), written atomically.
SHIM_FLAGS="-shared -fPIC -O2"
shim() { # shim NAME -> $MEASURE/NAME.so built; 1 when it failed
  local so="$MEASURE/$1.so"
  # shellcheck disable=SC2086 # the flags are words
  gcc $SHIM_FLAGS -o "$so.tmp.$$" "$SELF/scorecard/$1.c" && mv "$so.tmp.$$" "$so" || { rm -f "$so.tmp.$$"; return 1; }
}
if [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null; then
  preload=""
  if shim fixed_seed; then preload="$MEASURE_FD/fixed_seed.so"; EXPECT+=('"seed":"fixed"')
  else echo "== no fixed hash seed: building it failed - the CPU columns are reported, never gated" >&2; fi
  if shim fixed_clock; then preload="${preload:+$preload }$MEASURE_FD/fixed_clock.so"; EXPECT+=('"clock":"fixed"')
  else echo "== no fixed clock: building it failed - the CPU columns are reported, never gated" >&2; fi
  [ -z "$preload" ] || MEASURE_ENV+=("LD_PRELOAD=$preload")
else
  echo "== no fixed hash seed and clock here (needs Linux and gcc): the CPU columns are reported, never gated" >&2
fi
BUDGETS=perf/budgets.yml
# A build is one compiler process (tools/scorecard/build.sh: its binary names no path of the checkout), started in the
# background with its own pid: so it can be waited for, and stopped, as itself. Its main file is its build slot's, named
# by the checkout: the compiler names its cache directory by the main file's path (which build.sh makes the same in
# every checkout: /proc/self/cwd/...), so two builds of one file at once would write one directory - and it keeps only
# its 10 most recently used (tools/parallel-spec.sh's header): a slot's builds share one, so a run holds at most
# BUILD_JOBS of them. The main file's own name reaches no binary (it holds only the require).
CHECKOUT_KEY=$(printf '%s' "$ROOT" | sha256sum | cut -c1-12)
start_build() { # start_build NAME SLOT [FLAGS...] -> $WORK/bin_NAME, in the background ($! its compiler)
  local name="$1" slot="$2" main; shift 2
  main="$WORK/main_${CHECKOUT_KEY}_slot$slot.cr"
  echo 'require "../../tools/scorecard/scorecard"' > "$main"
  "$SELF/scorecard/build.sh" "$main" "$WORK/bin_$name" "$@" > "$WORK/build_$name.log" 2>&1 &
}
build_failed() { # build_failed NAME STATUS: why, from its log - which says at least the status (a compiler that wrote
  # nothing, or whose output did not reach the file: a snap compiler started under a snap's AppArmor profile finds the
  # inherited log replaced by /dev/null, the gate of 2026-12-13 read an empty log)
  local log="$WORK/build_$1.log"
  [ -s "$log" ] || echo "build.sh exit $2, and no word of the compiler's reached this log" >> "$log"
  echo "== BUILD FAILED ($1): $log (build.sh exit $2)" >&2; tail -5 "$log" >&2
}
build() { # build NAME [FLAGS...] -> $WORK/bin_NAME, waited for (slot 0); exit 2 when it failed
  build_all "$1=${*:2}"
}
# THE ARMS BUILD IN PARALLEL: each is an independent single-threaded --release compile, so up to BUILD_JOBS run at
# once, one per slot. One more starts only while the machine has room for it and for the peaks the running ones still
# reach: no memory pressure (/proc/pressure/memory, some avg10 < 5 %) and MemAvailable >= 4 GB + BUILD_PEAK_KB per
# running build (a release build's peak, measured: crymbleui's runner 1.1 GB, core's 2.4 GB). Where neither file
# reads, the bound alone. Interrupted (INT: exit 130, TERM: 143) or one build failed (exit 2): every build still
# running is stopped at once, never left compiling.
BUILD_JOBS=4
BUILD_PEAK_KB=2621440
memory_room() { # memory_room RUNNING
  local avail some
  avail=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo 2> /dev/null)
  some=$(awk '/^some/ { split($2, a, "="); print a[2] }' /proc/pressure/memory 2> /dev/null)
  [ -z "$avail" ] || [ "$avail" -ge $((4194304 + $1 * BUILD_PEAK_KB)) ] || return 1
  awk -v s="${some:-0}" 'BEGIN { exit !(s < 5) }'
}
stop_builds() { # every running build's compiler (a background job ignores SIGINT: each is told TERM)
  local p
  for p in $(jobs -rp); do kill -TERM "$p" 2> /dev/null; done
  wait 2> /dev/null
}
build_all() { # build_all NAME=FLAGS... -> $WORK/bin_NAME each; exit 2 when any build failed (each failure printed)
  local k pid free running spec next=0 failed=0 slots=() names=() specs=("$@")
  trap 'stop_builds; exit 130' INT
  trap 'stop_builds; exit 143' TERM
  while :; do
    # every slot: a finished build's status read (its pid no longer among the running jobs), the slot freed
    free=""; running=0
    for ((k = 0; k < BUILD_JOBS; k++)); do
      pid="${slots[$k]:-}"
      if [ -n "$pid" ] && ! jobs -rp | grep -x "$pid" > /dev/null; then
        wait "$pid" || { build_failed "${names[$k]}" $?; failed=1; }
        pid=""; slots[k]=""
      fi
      if [ -n "$pid" ]; then running=$((running + 1)); elif [ -z "$free" ]; then free=$k; fi
    done
    [ $failed -eq 0 ] || { stop_builds; trap - INT TERM; exit 2; }
    [ $next -lt ${#specs[@]} ] || [ $running -gt 0 ] || break
    if [ $next -lt ${#specs[@]} ] && [ -n "$free" ] && { [ $running -eq 0 ] || memory_room $running; }; then
      spec="${specs[$next]}"; next=$((next + 1))
      # shellcheck disable=SC2086 # an arm may carry several -D flags, split on spaces
      start_build "${spec%%=*}" "$free" ${spec#*=}
      slots[free]=$!; names[free]="${spec%%=*}"
      continue
    fi
    sleep 2
  done
  trap - INT TERM
}
# A measuring process's directory (descriptor 3 holds it open: every path the process names goes through it): the
# libraries' directories, the shims, the binary as `scorecard`, its scenario (stdin) and stderr, callgrind's dumps
proc_dir() { # proc_dir DIR BIN; 1 when it could not be made
  rm -rf "$1"; mkdir -p "$1" || return 1
  ln -s "$SFML3/lib/linux" "$1/sfml" && ln -s "$CSFML3/lib/linux" "$1/csfml" || return 1
  local so
  for so in "$MEASURE"/*.so; do [ ! -e "$so" ] || cp "$so" "$1/" || return 1; done
  ln -f "$2" "$1/scorecard" 2> /dev/null || cp "$2" "$1/scorecard" || return 1
}
measure_one() { # measure_one DIR KIND SCENARIO - in the background: the job IS the measuring process ($!), its line
  # into DIR/line; the dumps removed by the caller
  local dir="$1" kind="$2" fd pre=() env=("${MEASURE_ENV[@]}")
  echo "$3" > "$dir/scenario"
  if [ "$kind" = callgrind ]; then pre=("${CALLGRIND[@]}"); env+=("SCORECARD_CALLGRIND=$MEASURE_FD/callgrind.out"); fi
  # a subshell that becomes the process (exec): in /, descriptor 3 on the directory, every other one beyond stdio
  # closed, the stack limit set - so a signal to the job reaches the measuring process itself
  (cd / && exec 3< "$dir" && for fd in /proc/$BASHPID/fd/*; do fd=${fd##*/}; [ "$fd" -le 3 ] || eval "exec $fd>&-"; done &&
   ulimit -S -s "$STACK_KB" && exec "${env[@]}" "$SETARCH" -R ${pre[@]+"${pre[@]}"} "$MEASURE_FD/scorecard" measure - \
     < "$dir/scenario" > "$dir/line" 2> "$dir/stderr") &
}
# Every running measuring process stopped (TERM: a background job ignores SIGINT), waited for
stop_measuring() {
  local p
  for p in $(jobs -rp); do kill -TERM "$p" 2> /dev/null; done
  wait 2> /dev/null
}
# The order the processes start in: the costliest first (by the budgets' cpu.instructions per cycle), so the longest
# never starts last; a scenario without a budget first of all
cost_order() { # cost_order NAMES... -> the names, costliest first; in their order where there are no budgets yet
  local n
  [ -f "$BUDGETS" ] || { printf '%s\n' "$@"; return; }
  for n in "$@"; do
    awk -v s="  $n:" '$0 == s { on = 1; next } on && /^  [^ ]/ { exit } on && $1 == "cpu.instructions:" { c = 1; next }
                      on && c && $1 == "budget:" { print $2; found = 1; exit } END { if (!found) print 999999999999 }' \
      "$BUDGETS" 2> /dev/null | sed "s/\$/ $n/"
  done | sort -rn | awk '{ print $2 }'
}
# Room for one more measuring process: no memory pressure (some avg10 < 5 %) and MemAvailable >= 2 GB + the peak of a
# measuring process (valgrind's: MEASURE_PEAK_KB, 1 GB - measured, crymbleui's largest: rebuild_bottom_up 450 MB) per
# running one. Where neither file reads, the job bound alone.
MEASURE_PEAK_KB=1048576
measure_room() { # measure_room RUNNING
  local avail some
  avail=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo 2> /dev/null)
  some=$(awk '/^some/ { split($2, a, "="); print a[2] }' /proc/pressure/memory 2> /dev/null)
  [ -z "$avail" ] || [ "$avail" -ge $((2097152 + $1 * MEASURE_PEAK_KB)) ] || return 1
  awk -v s="${some:-0}" 'BEGIN { exit !(s < 5) }'
}
# THE MEASURING PROCESSES RUN IN PARALLEL, up to JOBS at once (one a core; fewer while memory is short): each is its
# own closed process - its counters are exact and count only itself, so load moves none of them (the same run with 1
# job and with 16 reads the same, docs/perf/README.md) - and a run costs its CPU time / the cores, the longest
# scenario's own time at least.
measure_all() { # measure_all BIN OUT.jsonl KIND - every scenario of BIN, KIND native or callgrind, in the one fixed environment
  : > "$2"
  local names kind="$3"
  names=$("$1" list) && [ -n "$names" ] || { echo "== FAILED: $1 list gave no scenarios" >&2; exit 2; }
  local s line e env first="" base pid status
  local -A owner=() failed=()
  base="$(pwd)/$MEASURE/$kind"
  trap 'stop_measuring; exit 130' INT
  trap 'stop_measuring; exit 143' TERM
  # every job reaped by `wait -n -p`, its status kept by scenario: `outstanding` counts the ones not yet reaped
  local outstanding=0
  reap() {
    pid=""; wait -n -p pid; status=$?
    if [ -z "${pid:-}" ]; then # no child left (wait -n -p leaves pid unset then) although one is outstanding: the bookkeeping broke
      echo "== FAILED: $outstanding measuring process(es) not reaped" >&2; stop_measuring; exit 2
    fi
    if [ -z "${owner[$pid]:-}" ]; then # a child the pool did not start
      echo "== FAILED: an unknown process $pid ended (status $status)" >&2; stop_measuring; exit 2
    fi
    outstanding=$((outstanding - 1)); [ "$status" -eq 0 ] || failed[${owner[$pid]}]=1; unset "owner[$pid]"
  }
  for s in $(cost_order $names); do
    while [ "$outstanding" -ge "$JOBS" ] || { [ "$outstanding" -gt 0 ] && ! measure_room "$outstanding"; }; do reap; done
    proc_dir "$base/$s" "$1" || { stop_measuring; trap - INT TERM; exit 2; }
    measure_one "$base/$s" "$kind" "$s"
    owner[$!]=$s; outstanding=$((outstanding + 1))
  done
  while [ "$outstanding" -gt 0 ]; do reap; done
  trap - INT TERM
  for s in $names; do
    [ -z "${failed[$s]:-}" ] || touch "$base/$s/failed"
  done
  for s in $names; do
    if [ -e "$base/$s/failed" ] || [ ! -s "$base/$s/line" ]; then
      echo "== $s crashed ($kind)" >&2; cat "$base/$s/stderr" >&2; exit 2
    fi
    line=$(cat "$base/$s/line")
    for e in "${EXPECT[@]}"; do
      [[ "$line" == *"$e"* ]] || { echo "== FAILED: $s measured without $e, which this run set up: $line" >&2; exit 2; }
    done
    # a valid callgrind line names its probed counter AND carries the count (Scorecard.with_counter drops the count
    # of a counter it does not take for a probed one - an unknown version format would go ungated without a word)
    if [ "$kind" = callgrind ] && [[ "$line" == *'"invalid":null'* ]] &&
       ! { [[ "$line" =~ \"counter\":\"callgrind\ [0-9] ]] && [[ "$line" == *'"cpu.instructions":'* ]]; }; then
      echo "== FAILED: $s measured under callgrind, but its line carries no callgrind count: $line" >&2; exit 2
    fi
    env=$(grep -oE '"environment":"[^"]*"' <<< "$line")
    [ -n "$first" ] || first=$env
    [ "$env" = "$first" ] || { echo "== FAILED: $s measured in another process environment ($env) than the run's first ($first)" >&2; exit 2; }
    echo "$line" >> "$2"
  done
  rm -rf "$base"
}
# One run of BIN: its native processes (the hardware's counts, the ledger) and, unless --no-cpu, its callgrind processes
# (the gated counts), merged into one line per scenario (Scorecard.merge: the two must agree on every exact counter)
run_all() { # run_all BIN OUT.jsonl
  measure_all "$1" "$2.native" native
  if [ $NO_CPU -eq 1 ]; then cp "$2.native" "$2"; return; fi
  measure_all "$1" "$2.callgrind" callgrind
  "$1" merge "$2.callgrind" "$2.native" > "$2" || { echo "== FAILED: $1 merge $2.callgrind $2.native" >&2; exit 2; }
}
row_value() { # row_value MD SCENARIO COUNTER -> the value column (or empty)
  awk -F'|' -v s=" $2 " -v c=" $3 " '$2 == s && $3 == c { gsub(/ /, "", $4); print $4 }' "$1"
}
row_state() { # row_state MD SCENARIO COUNTER
  awk -F'|' -v s=" $2 " -v c=" $3 " '$2 == s && $3 == c { print $9 }' "$1"
}

echo "== build (--release)${PLANT:+, planted: $PLANT}"
build default
if [ -n "$PLANT" ]; then # a plant the runner does not know would build an unplanted default and pass: refused
  "$WORK/bin_default" plants | awk '{print $1}' | grep -qxF "$PLANT" \
    || { echo "== unknown plant: $PLANT (the runner's: $("$WORK/bin_default" plants | awk '{print $1}' | tr '\n' ' '))" >&2; exit 2; }
  build default "-Dscorecard_plant_$PLANT"
fi
if [ $NO_CPU -eq 0 ] && [ -z "$VALGRIND" ]; then
  echo "== FAILED: no valgrind here - the gated instruction count would be empty; --no-cpu to run anyway" >&2
  exit 1
fi
"$WORK/bin_default" perf || echo "== no perf_event here: the hardware's counts (never gated) are not read" >&2

case $MODE in
  check)
    run_all "$WORK/bin_default" "$WORK/results.jsonl"
    arm_files=()
    [ ${#ARMS[@]} -eq 0 ] || build_all "${ARMS[@]}"
    for arm in ${ARMS[@]+"${ARMS[@]}"}; do
      name="${arm%%=*}"
      run_all "$WORK/bin_$name" "$WORK/arm_$name.jsonl"
      arm_files+=("$name=$WORK/arm_$name.jsonl")
    done
    "$WORK/bin_default" check "$BUDGETS" "$WORK/results.jsonl" ${arm_files[@]+"${arm_files[@]}"} > perf/scorecard.md; rc=$?
    grep -E 'OVER|UNDER|INVALID|MISSING' perf/scorecard.md || true
    echo "== $([ $rc -eq 0 ] && echo OK || echo FAILED) ($ROOT/perf/scorecard.md)"
    exit $rc ;;
  rebase)
    files=()
    for r in $(seq 1 "$RUNS"); do
      run_all "$WORK/bin_default" "$WORK/run_$r.jsonl"; files+=("$WORK/run_$r.jsonl")
    done
    "$WORK/bin_default" rebase "$BUDGETS" "$RUNS runs, $(date +%F), $(git rev-parse --short HEAD)" "${files[@]}" > "$WORK/budgets.new" \
      || { cat "$WORK/budgets.new" >&2; exit 1; }
    grep '^# ' "$WORK/budgets.new" | sed 's/^# //'
    grep -v '^# ' "$WORK/budgets.new" > "$BUDGETS"
    "$WORK/bin_default" check "$BUDGETS" "$WORK/run_1.jsonl" > perf/scorecard.md
    echo "== rebased $BUDGETS from $RUNS runs" ;;
  controls)
    fails=0
    run_all "$WORK/bin_default" "$WORK/results.jsonl"
    "$WORK/bin_default" check "$BUDGETS" "$WORK/results.jsonl" > "$WORK/default.md" \
      || { echo "== FAIL: the default run is not green - controls need a green baseline" >&2; exit 1; }
    scenarios=$("$WORK/bin_default" list)
    # the cross-binary noise: a no-op plant build (it differs as a plant build and a type-adding change do - new types, one
    # table read a frame more) against the
    # default, one run each (the counts are exact: more runs read the same) - a non-target counts as moved only beyond its
    # tolerance plus this noise
    rm -f "$WORK"/moved_*.txt
    # every arm at once (each measured in turn below): the no-op, the plants the runner lists, the sabotage halves
    plants=$("$WORK/bin_default" plants) || { echo "== FAILED: $WORK/bin_default plants" >&2; exit 2; }
    arms=("plant_noop=-Dscorecard_plant_noop" "sabotage_forth=-Dscorecard_sabotage_forth" "sabotage_back=-Dscorecard_sabotage_back")
    for p in $(echo "$plants" | awk 'NF { print $1 }'); do arms+=("plant_$p=-Dscorecard_plant_$p"); done
    build_all "${arms[@]}"
    # the no-op build differs as a type-adding change does: its new types renumber EVERY library widget type (the
    # runner's `types`: name and id a line, Scorecard.type_ids) - else its noise samples no such change and a
    # non-target's judgement is too tight. And, in crymble-ui, its spec under the flag: what makes it so in one build
    "$WORK/bin_default" types > "$WORK/types_default.txt"; "$WORK/bin_plant_noop" types > "$WORK/types_noop.txt"
    ntypes=$(wc -l < "$WORK/types_default.txt")
    moved_types=$(LC_ALL=C join "$WORK/types_default.txt" "$WORK/types_noop.txt" | awk '$2 != $3' | wc -l)
    if [ "$ntypes" -gt 0 ] && [ "$moved_types" -eq "$ntypes" ] &&
       [ "$(cut -d' ' -f1 "$WORK/types_default.txt")" = "$(cut -d' ' -f1 "$WORK/types_noop.txt")" ]; then
      echo "== OK    plant noop: every library widget type renumbered ($moved_types of $ntypes)"
    else
      echo "== FAIL  plant noop: $moved_types of $ntypes library widget types renumbered ($WORK/types_*.txt) - its noise samples no type-adding change"
      fails=$((fails + 1))
    fi
    if [ -f spec/testing/scorecard_plants_spec.cr ]; then
      if crystal spec -Dscorecard_plant_noop spec/testing/scorecard_plants_spec.cr > "$WORK/noop_spec.log" 2>&1; then
        echo "== OK    plant noop: its spec under the flag ($WORK/noop_spec.log)"
      else echo "== FAIL  plant noop: its spec under the flag ($WORK/noop_spec.log)"; fails=$((fails + 1)); fi
    fi
    defaults=("$WORK/results.jsonl")
    run_all "$WORK/bin_plant_noop" "$WORK/noop_1.jsonl"; noops=("$WORK/noop_1.jsonl")
    # the plants, per scenario: a target sends every family counter OVER; any other scenario stays inside its budgets
    # in the plant's family (no OVER / UNDER there, no INVALID / MISSING at all: what the plant's own code costs in
    # another column of a non-target is that code's, not the scenario's). A target is a scenario whose target counter
    # is > 0 in the default run, or, for a target "name:PREFIX", one whose name begins with PREFIX (a plant no counter
    # can point at)
    while read -r plant family target; do
      [ -n "$plant" ] || continue
      run_all "$WORK/bin_plant_$plant" "$WORK/plant_$plant.jsonl"
      "$WORK/bin_default" check "$BUDGETS" "$WORK/plant_$plant.jsonl" > "$WORK/plant_$plant.md"
      "$WORK/bin_default" moved "$BUDGETS" "$plant" "$WORK/plant_$plant.jsonl" --defaults "${defaults[@]}" --noops "${noops[@]}" \
        > "$WORK/moved_$plant.txt"; rc=$?
      # 0 / 1 and the closing "# moved N" line, or the list is not whole: an empty list would read as "unchanged"
      if [ $rc -gt 1 ] || ! tail -1 "$WORK/moved_$plant.txt" | grep -qE '^# moved [0-9]+$'; then
        echo "== FAIL  plant $plant: moved did not finish (exit $rc): $WORK/moved_$plant.txt" >&2
        fails=$((fails + 1)); continue
      fi
      for s in $scenarios; do
        if [[ "$target" == name:* ]]; then
          if [[ "$s" == "${target#name:}"* ]]; then base=1; else base=0; fi
        else base=$(row_value "$WORK/default.md" "$s" "$target"); fi
        if [ -n "$base" ] && [ "$base" != "0" ] && [ "$base" != "-" ]; then
          for counter in ${family//,/ }; do
            st=$(row_state "$WORK/plant_$plant.md" "$s" "$counter")
            if [[ "$st" == *OVER* ]]; then echo "== OK    plant $plant -> $s: $counter OVER"
            else echo "== FAIL  plant $plant -> $s: $counter not OVER (${st:-no row})"; fails=$((fails + 1)); fi
          done
        else
          if grep -q "^$s " "$WORK/moved_$plant.txt"; then
            echo "== FAIL  plant $plant -> $s: not a target ($target) but it moved in its family, or went INVALID / MISSING: $(grep "^$s " "$WORK/moved_$plant.txt" | head -1)"
            fails=$((fails + 1))
          else echo "== OK    plant $plant -> $s: not a target, its family ($family) unchanged (within its tolerance and cross-binary noise)"; fi
        fi
      done
    done <<< "$plants"
    # the sabotage arms: every scenario's own checks shown red - forth skipped (acted?), back skipped (state); natively
    # (validity reads no instruction count)
    for half in forth back; do
      measure_all "$WORK/bin_sabotage_$half" "$WORK/sabotage_$half.jsonl" native
      for s in $scenarios; do
        if grep -E "\"scenario\":\"$s\"" "$WORK/sabotage_$half.jsonl" | grep -q '"invalid":"'; then
          echo "== OK    sabotage $half -> $s: INVALID ($(grep -E "\"scenario\":\"$s\"" "$WORK/sabotage_$half.jsonl" | grep -oE '"invalid":"[^"]{0,60}'))"
        else echo "== FAIL  sabotage $half -> $s: not INVALID - its checks cannot see a broken cycle"; fails=$((fails + 1)); fi
      done
    done
    grep -h '^# cross-binary' "$WORK"/moved_*.txt 2>/dev/null | sort -u | sed 's/^# /== /'
    echo "== controls: $fails failure(s)"
    exit $((fails > 0)) ;;
  noise)
    # THE PADS: COUNT,SIZE, each written with the same number of characters, so every process's environment is as long
    # (its getenv scans read as much); the first one the empty pad
    PADS=(0000,00000 0001,00048 0001,00096 0001,04096 0002,00096 0003,00160 0016,00096 0064,00032)
    files=(); base_env=("${MEASURE_ENV[@]}")
    for pad in "${PADS[@]}"; do
      MEASURE_ENV=("${base_env[@]}" "SCORECARD_PAD=$pad")
      measure_all "$WORK/bin_default" "$WORK/noise_$pad.jsonl" callgrind; files+=("$WORK/noise_$pad.jsonl")
    done
    MEASURE_ENV=("${base_env[@]}")
    # inert: every exact non-CPU counter (ledger.*, renderer.*) the same under every pad
    rc=0
    for s in $("$WORK/bin_default" list); do
      first=""
      for f in "${files[@]}"; do
        exact=$(grep -E "\"scenario\":\"$s\"" "$f" | grep -oE '"(ledger|renderer)\.[a-z_.]+":-?[0-9]+' | sort)
        [ -n "$first" ] || first=$exact
        [ "$exact" = "$first" ] || { echo "== FAILED: $s: a ledger / renderer counter differs under pad ${f##*noise_} - the pad is not inert" >&2; rc=1; }
      done
    done
    { echo "# Layout noise: the CPU rows under ${#PADS[@]} inert pads (COUNT,SIZE), $(git rev-parse --short HEAD)"
      echo
      echo "| scenario | counter | min | median | max | spread | spread % | $(printf '%s | ' "${PADS[@]}")"
      echo "|---|---|---|---|---|---|---|$(printf -- '---|%.0s' "${PADS[@]}")"
      for s in $("$WORK/bin_default" list); do
        for c in cpu.instructions cpu.gc_bytes; do
          vals=()
          for f in "${files[@]}"; do
            vals+=("$(grep -E "\"scenario\":\"$s\"" "$f" | grep -oE "\"$c\":-?[0-9]+" | cut -d: -f2)")
          done
          printf '%s\n' "${vals[@]}" | sort -n | awk -v s="$s" -v c="$c" -v all="$(printf '%s | ' "${vals[@]}")" \
            '{ v[NR] = $1 } END { med = (NR % 2) ? v[(NR + 1) / 2] : int((v[NR / 2] + v[NR / 2 + 1]) / 2)
                                  printf "| %s | %s | %d | %d | %d | %d | %.3f | %s\n", s, c, v[1], med, v[NR], v[NR] - v[1],
                                    (v[1] > 0 ? 100 * (v[NR] - v[1]) / v[1] : 0), all }'
        done
      done
    } > "$WORK/layout-noise.md"
    cat "$WORK/layout-noise.md"
    echo "== layout noise: $WORK/layout-noise.md"
    exit $rc ;;
esac
