# Performance budgets: the scorecard

Every performance scenario has a budget in a versioned data file; one command measures them all with exact counters -
load moves none of them - and writes a scorecard. A regression, or slow drift between arcs, shows in one run. Wall clock is
not part of the gate: it only calibrates (below, "Calibration"; perf/calibration.yml).

## Run it

    tools/scorecard.sh                  # build --release, measure every scenario, check -> perf/scorecard.md
    tools/scorecard.sh --rebase [N]     # N >= 2 runs (2: one and one that confirms it) -> new perf/budgets.yml, diff printed
    tools/scorecard.sh --controls       # the planted regressions: each must go OVER (arms built 4 at once)
    tools/scorecard.sh --arm NAME=-Dflag  # an extra arm's columns beside the default's, never gated
    tools/scorecard.sh --plant NAME     # the default built with -Dscorecard_plant_NAME, gated (CI's planted run)
    tools/scorecard.sh --root DIR       # score the repo at DIR (core: lib/crymble-ui/tools/scorecard.sh --root .)
    tools/scorecard.sh --jobs N         # measuring processes at once (default: the cores)
    tools/scorecard.sh --layout-noise   # never gated: each CPU row under 8 inert heap pads, its spread (layout-noise.md)

Each scenario is measured by two processes, both in the one fixed environment below: one under callgrind (the gated
counts: its Ir is cpu.instructions) and one native (the hardware's counts, a local signal beside, never gated); they
must agree on every exact counter (Scorecard.merge). The processes run in parallel, one a core (fewer while memory is
short): a run costs its CPU time over the cores, the longest scenario's own time at least. Measured (16 threads,
2026-11-02, build cached): crymbleui 107 s a check (~11 min of CPU; the long pole kept_list_readd_shuffled under
callgrind), a rebase 4 min 39 s, --controls 15 min; embrace in the backlog's record.

The runner is shared (src/testing/scorecard_cli.cr): a repo's tools/scorecard/scorecard.cr is its scenario factories
and `exit CrymbleUI::Scorecard::CLI.run(ARGV, STDOUT, FACTORIES, {width, height})`; the script does everything inside
the repo it scores. CI (crymbleui's ci.yml, "Scorecard") runs it with --no-cpu: the ledger and renderer columns gated,
the CPU columns reported (another compiler than the budgets', no valgrind). The PARITY job (ci.yml
"scorecard-parity", by hand: Run workflow with `parity` ticked) runs the budgets' compiler (the snap) and valgrind on
a hosted runner and checks every column against the committed budgets - the proof that the instruction count is the
same on another x86-64 (below, "The gated instruction count").
**For Wolfgang** - the proof that CI's step gates is a planted run ON CI, which only a publish can start: Actions ->
CI -> Run workflow, input `plant` = `draw` (or `damage`, `layout`): the "Scorecard" step must go red, and green with
`none`. Locally the same is `tools/scorecard.sh --no-cpu --plant draw` (exit 1) and the Budgets#check spec "keeps the
ledger gated under another build".

Exit 1: a counter OVER or UNDER its budget, a scenario INVALID, or a budget with no result (MISSING: a scenario
renamed, dropped or not run, a counter not read). Without valgrind it fails rather than silently checking less;
`--no-cpu` runs it anyway (natively only). Without perf_event only the hardware's columns are missing. perf/scorecard.md is generated (not
edited); it is committed only with a rebase. The history of the budgets is `git log -p perf/budgets.yml`.

## What is counted

- **ledger.*** - the GPU ledger (src/rendering/gpu_work.cr), counted at ONE choke point: RenderBackend's public ops
  (src/rendering/render_backend.cr), and only in a MEASURING build (`Measuring.only`, src/core/measuring.cr: a build
  that compiles the measuring backend, Testing::TestRenderBackend - every spec build, this runner, the parity
  programs; a production build pays none of it - measured 2026-11-16, instructions:u per op over a backend that
  paints nothing: about 170 a shape submission, 420 a text, 200 an image, SFML's global_bounds not included - and
  reads 0), which every backend passes - each layer's, each scratch's and each window's
  (CrSFMLBackend.window, WebBackend.window, TestRenderBackend.window) - so no backend counts by a definition of its
  own. The object fields count surfaces made and released (a window is none), displays, readbacks and moves. The
  submission fields count what SFML is handed, by one definition on every backend: draw_calls and vertices as SFML submits them (a shape is a triangle fan, its
  points + 2: a rect 6, a triangle 5, a line 6, a 30-point circle 32; draw_rect is four rect shapes; text 6 vertices
  per glyph quad), glyph_quads, fill_px (each draw's bounding box within the clip and the surface: bbox, not
  coverage), clear_px, and the switches between consecutive draws: target, texture (a font atlas per size, an image,
  a blit source), blend, clip (an effective scissor change). A move is two full-texture draws through SFML's scratch
  target on every backend (the scratch and its flushes are SFML's means to the move: no surface, no display); an
  outlined circle is two draws (its fill and its outline), a damage rect's clear one clear; a new surface starts with
  a clear; compositing into the window counts, the window being one more target, and window-direct primitives
  (App#overlay_primitives) are the window backend's ops, counted as any backend's (an outline: four edge rects). Text boxes follow the
  backend's font: approximate. Excluded: set_pixels' upload (a test seam), the GPU's own time, the driver's work, and
  a layer saved as a PNG (a diagnostic export); a layer capture
  (Testing::LayerCapture.capture_layer_region) is a readback like any other.
  spec/autotest/ledger_parity_autotest.cr holds SFML and the headless renderer to the same submissions and surfaces
  made and released, frame for frame, on a text-free scene, and counts the native textures its dispose cycle
  destroys (DISPLAY=:1).
- **renderer.*** - LayerRenderer's and Widget's own counters (their generated snapshots): layers rendered,
  primitives, layouts - why the instructions moved.
- **cpu.instructions** - THE GATED COUNT: the instructions the thread that runs the frames executed, as callgrind
  counts them (Ir: valgrind's translation of every guest instruction; src/testing/callgrind.cr). The runner measures
  on its main thread, the measuring process's only one (below). Excluded: other threads and the kernel. It includes
  the measuring build's own bookkeeping (the ledger's notes, the layer-turn pair: Measuring.only), which a production
  build does not run.
- **cpu.hw_instructions** - the hardware's count, never gated: instructions:u minus the far transfers retired in
  user mode (the returns from interrupts and faults, which instructions:u counts as one each), one perf group read
  by one read(), void when it was not counted (src/testing/perf_counters.cr: AMD's raw event 0xc6, Intel's
  BR_INST_RETIRED.FAR_BRANCH; another vendor, a VM or no perf_event: absent). The group is PINNED: other events on
  the thread - an enclosing `perf stat`'s, inherited - never rotate it (a flexible group was multiplexed by any three:
  measured, a default `perf stat` around a spec voided every read); the enclosing tool's events are the ones scaled
  then (one or two events beside the group fit: `perf stat -e instructions:u` stays whole). Where pinned events
  before it leave it fewer counters than its events it gets none, and every read after is "not counted" until it
  closes. A fast
  local signal: exact on this AMD Zen+ (below), not verified on Intel, not on CI.
- **cpu.gc_bytes** - the bytes the thread that runs the frames asked the GC for: GC.malloc / malloc_atomic the size
  asked, GC.realloc the new size when the block moved (src/testing/perf_counters.cr counts them per thread; every
  Crystal allocation - `new`, Pointer.malloc / realloc - reaches the GC through these three: a debug build's
  disassembly has no other caller of libgc's allocators outside libgc). Not GC.stats' process-wide total: the
  runtime's monitor thread (a 10 ms tick) allocates ~5.4 KB a second, so a scenario's bytes followed the wall time of
  its cycles, which load moves. Excluded: other threads, and libgc's own bookkeeping (a finalizer's record). The
  count costs ~11 instructions an allocation (a thread-local lookup and add; a small object's 77 -> 88), inside
  cpu.instructions: the measuring build's instructions weigh an allocation that much more than an app's. Accepted
  (decided 2026-11-01): the gate compares the measuring build with itself, so the cost is in every budget alike; it
  is accounted for in the wall-clock calibration (Phase C), where instructions are set against an app's time.
- **cpu.cycles** - recorded (natively), never gated: stalls make it load-sensitive.

The runner measures text with Testing::TestFont, the font the measuring renderer's backend spaces its glyphs by (its
process sets no font of its own: without one every text measured 0 x 0, a layout no app has).

Headless, the measuring renderer is TestRenderer with `pixels: false`: its backends count every call and paint
nothing (a readback raises), so the instructions are the library's - layout, primitives, damage, compositing
decisions - not a software rasterizer's.

## The rules (src/testing/scorecard.cr)

- The measured window holds only the cycle's halves: a scenario's own checks (acted?, state) run between readings.
  And none of the reader's work: a CounterSource names its counters once, when it is made, and fills a fixed table in
  place (`read(values, edge)`, allocating nothing); the CPU counters - callgrind's Ir, the hardware's, the GC bytes -
  are sampled LAST at a window's opening and FIRST at its closing, the ledger's and the renderer's outside them. What
  is left in a window besides the step is the samples' own tail and head and the call into the step (an empty
  scenario: 0 GC bytes; spec/testing/scorecard_spec.cr bounds its instructions by the bare counter reads'). Nor the
  measuring renderer's spec readbacks: a TestRenderer without pixels keeps no paint dispositions.
- A scenario's measured block is ONE CLOSED CYCLE: `forth` (the step it measures), then `back` (the way to where it
  started). After forth, `acted?` must hold (the scroll moved, the drag dragged, the tree is the fixture's size);
  after back, `state` - a value snapshot of what a user could see (offsets, widths, counts, shown values; never a
  version, serial or object id) - must equal the snapshot taken after setup: closedness is derived, not asserted per
  scenario. One cycle warms up; then 8 blocks, each after a GC.collect; the value is the median over the blocks, per
  cycle - shown per step and per frame (renderer.layer.frames, every frame begun) too.
- INVALID - never a number - when a cycle did not act or did not return, the ledger differs between blocks, a counter
  the scenario `expects` reads 0, or two cycles do not cost about twice one (the step is not inside
  the window: judged by the deterministic counters at 1.8-2.2x - the CPU counters vary between runs, they do not -,
  or, for a scenario without any, by its CPU counters at 1.5-2.5x).
- The gate is two-sided: |value - budget| > tolerance fails, so a stale budget (an improvement not rebased) is caught
  instead of becoming headroom. ledger.* and renderer.* are deterministic: gated exactly, everywhere. cpu.instructions
  and cpu.gc_bytes follow the build: gated only where the build signature in budgets.yml matches (compiler and LLVM
  version, --release, glibc, the measuring process's probes below; for cpu.instructions also the counter - callgrind's
  version and emulated CPU - and the window's libraries; the host's CPU model is not compared). For a consumer such as
  core the signature also names the crymble-ui it was built against (`tools/scorecard.sh --library-id` prints it):
  when lib/crymble-ui IS the root of a git checkout (a path dependency, a link to a checkout, a nested clone), that
  checkout's commit + "-dirty" and a hash of its staged, unstaged and untracked changes; only else - a shards install,
  also one reached through a link - what shards recorded in lib/.shards.info (a stale install can leave that file
  beside a link to a checkout, naming another commit than the files); "unknown" when neither reads): another
  crymble-ui than the budgets' - or an unknown one - gates NO column, "rebase core against the published crymble-ui"
  (a consumer's CI never gates against an unpublished library) - elsewhere reported with the reason (CI's compiler is
  `latest`). Without
  callgrind (`--no-cpu`) the instructions are not read and reported as such; a scenario is not INVALID for it.
- The scorecard shows each counter per cycle and per step (per cycle / the scenario's steps); an `--arm` adds its
  value per cycle as a column beside the default's, never gated.
- TOLERANCE 0, derived (2026-11-02): every budgeted counter is exact - the ledger and the renderer's counters by
  construction, the GC bytes (the frame thread's own, asked of the GC), and the instructions as callgrind counts them
  in a closed measuring process (the bullets below). An exact counter of a closed process reads one value: one run
  determines every budget, and nothing a tolerance could absorb is left - a difference is a channel into the window
  that is not held, or a counter that is not exact, and a tolerance would only hide it. So `--rebase` is ONE run plus
  ONE that must confirm it (N >= 2, default 2; tools/scorecard.sh): every counter identical in all runs, or the
  rebase is refused, naming the counter; budget = the value, tolerance 0. A check is one run. (Superseded, 2026-11-02:
  the hardware counter's tail - single processes some tens off, once +195 - led to a pooled tolerance from >= 30
  runs; its cause was the counter itself, +1 per interrupt or fault return and rare overcounts near lock-prefixed
  instructions, measured by subtracting far transfers: instructions minus far transfers identical in all 14600
  blocks of 1460 processes. Callgrind's count has neither.) Measured on the final harness: 3 checks + 4 runs of other
  outer environments and glibc masks (below) - every counter of every scenario identical, the hardware's too.
- A FIXED HASH SEED in each measuring process (tools/scorecard/fixed_seed.c, built with gcc by tools/scorecard.sh and
  preloaded - LD_PRELOAD - beside `setarch -R`): Crystal seeds its hasher from getrandom per process, and a large Hash's
  probing follows the seed. Each measuring process probes the seed it got (Scorecard.hash_seed) and its result carries
  it; a run is "hash seed fixed" only when every process's was, else no CPU column is gated (no Linux, no gcc, a build
  or preload that failed). What it fixes, and what not - embrace_scroll's instructions per cycle, across processes:
  random seed, core's pivot looking sub-tables up by object: 214.6-230.8 M (30 + 10 processes); the seed fixed alone:
  214.7-218.8 M (12) - a Hash keyed by references still follows the heap layout, which the seed cannot hold (that was a
  defect in the code: core's pivot now walks its tree without one); both: 202.39-202.89 M (10), random seed then
  202.7-203.1 M. Random::Secure, and every Random, is deterministic in the scorecard's measuring process only - never
  in an app or a spec.
- ONE GC MARKER in each measuring process (tools/scorecard.sh starts it with GC_MARKERS=1; libgc reads it once, at
  GC_init, so only the environment can set it). bdwgc marks in parallel by default (here 15 helper threads), and its
  per-block mark counts are approximate there by design (counted without atomics: "low or one too high", gc_pmark.h /
  reclaim.c); the sweep decides on them which blocks it frees, sweeps lazily or skips as nearly full, so the free lists
  after each block's GC.collect follow the markers' race and the frame thread's allocations refill by other paths.
  Measured (2026-11-01, the seed fixed, ASLR off): panel_drag's instructions per cycle took 5 levels 534506-538641
  over 40 processes with the default markers, 533117-533174 with one; over 20 processes each, the spread of
  panel_drag 1276 -> 6, popup_open_close 2639 -> 53, thumb_drag 203 K -> 99 K, typing_autosize 88 K -> 34 K, pin_drag
  102 K -> 61 K; the rebuild and kept_list scenarios barely moved. (An earlier note, "GC_MARKERS=1 makes it worse",
  was measured with a random hash seed, whose spread hid this; it does not hold.) Each measuring process probes its
  marker count (Scorecard.gc_markers: GC.prof_stats.markers_m1 == 0) and its result carries it; a run is "GC markers
  single" only when every process's was, else no CPU column is gated - as with the seed. The collection still runs
  on the measuring thread between blocks, outside the window.
- NO RUNTIME MONITOR in each measuring process: the runner's main file requires src/testing/scorecard_monitor_off.cr,
  which starts the runtime without its monitor thread SYSMON. Its 10 ms tick allocates (Thread.sleep's GC.syscall
  closure): another thread's allocations in step with wall time reshape the free lists the frame thread refills from
  (rebuild_bottom_up's instructions spread 4.5 M over processes with it, ~1 K without; 2026-11-01). Each measuring
  process probes its threads (Scorecard.runtime_monitor: none named SYSMON), its result carries it, and a run with
  the monitor on gates no CPU column.
- ONE THREAD: the runner measures on its main thread, not on an Isolated context's (an app's
  CrymbleUI.on_gui_thread). With the frames on a second thread and the main thread waiting for it, a scenario's
  instructions spread up to ~1100 over 30 processes; on the main thread <= 40, the same binary otherwise (2026-11-02).
  spec/testing/scorecard_cli_spec.cr pins it as "measures on the fiber that calls it": the factory, the setup and the
  frames all run on the caller's fiber - no thread or context of the runner's own. The runner, without the monitor,
  never leaves its main thread. In a spec process the runtime's monitor moves a fiber blocked in a File open to
  another thread (spec/support/thread_move.cr), so there the per-thread counters (perf_event, the GC bytes, callgrind's)
  open only on a pinned fiber - an Isolated context's - and refuse any other, saying so (src/testing/pinned.cr): a
  spec measures on CrymbleUI.on_gui_thread.
- ONE FIXED PROCESS ENVIRONMENT: what the kernel and the loader hand a process moves its instructions. Measured
  (2026-11-02, interleaved on/off, the same binary): every getenv scans the whole environment, and the library read
  its diagnostic flags (CRYMBLE_*_LOG, the since-dropped CRYMBLE_PERF ...) on its paths, every frame - one variable more, of 1 byte or
  4 KB alike, panel_drag +121 instructions a cycle, popup_open_close +13, ten more +1255; a getenv that answers
  CRYMBLE_* without scanning removes the effect entirely (so not the stack position, not the GC's stack scan, not
  alignment). Since then the flags are read once, at program start (CrymbleUI::Diagnostics; embrace's too): the same
  runner measured the same (+-3) with 2 variables or this shell's 42 (3.7 KB) in every scenario, where the old one paid
  per frame column_drag +1.9 K, matrix_wheel +1.9 K, pin_drag +1.9 K, panel_drag +0.6 K instructions for them. The
  working directory is read at start: a longer one moved column_drag +34.9 K, matrix_wheel -27.3 K.
  The stack's soft limit places every mapping with ASLR off: 16 MB instead of 8 MB moved column_drag -118.7 K. So
  tools/scorecard.sh starts every measuring process the same, from any shell, terminal, checkout, repo or arm: `env -i`
  with GC_MARKERS, LD_LIBRARY_PATH and LD_PRELOAD only; the working directory /; every path through descriptor 3,
  which holds temp/scorecard/m open (/proc/self/fd/3/...: the libraries' directories and the shims linked there,
  every arm's binary linked to one name), so no path names the checkout; no other descriptor beyond stdio; the same
  argv for every scenario (`measure -`, the name on stdin); stdin and stderr files; the stack's soft limit 8 MB. Each
  measuring process probes its environment (Scorecard.process_environment: a hash of argv, envp, the executed path,
  the working directory, the stdio kinds, the open descriptors, the stack position, the personality and the stack
  limit) and its result carries it; a run whose lines differ fails (exit 2), and a run in another environment than
  the budgets' gates no CPU column. NEVER A PROPERTY OF THE BINARY: a changed build in the same environment probes the
  same one, so its CPU columns are gated (OVER / UNDER until it is rebased) and its ceilings judged. Until 2026-11-05
  the hash held the loader's base (AT_BASE), which under valgrind lies right after the executable's image: every build
  whose image ended on another page probed another environment, and gated no CPU column and no ceiling until its
  rebase. Measured: the same runner with a page added to its image, the loader at two addresses, counted every counter
  of the 14 scenarios the same (the image's contents move the count, the loader's position does not); natively the
  stack limit and the personality, both hashed, place it. Proof: a check from a pseudo-terminal (script), with a
  3000-byte variable and another, cwd /tmp, the stack limit 16 MB and descriptor 7 open probed the same environment
  in all 14 processes as one from a plain shell. The checking process still reads SCORECARD_LIBRARY; no measuring
  process sees it.
- A FIXED CLOCK in each measuring process (tools/scorecard/fixed_clock.c, preloaded beside the seed): clock_gettime,
  every clock, advances exactly 1 us a read - a plain increment (one thread; its earlier atomic add was the window's
  only lock-prefixed instruction, where the hardware counter overcounts). The real clock moved the instructions: a read through the vDSO retires
  a varying number of them, and what is read decides what code runs - single blocks of a cycle +20 .. +400 in 3-6 %
  of the processes, and the reported median follows them (the blocks drift, so the median is always the same block).
  Over 300 processes x 8 blocks, real against fixed: typing_autosize 71 -> 19 such blocks (none above 38), thumb_drag
  46 -> 2, matrix_wheel 30 -> 5. The ledger, the renderer's counters, the validity and the GC bytes are identical with
  either clock in every scenario. Each measuring process probes it (Scorecard.fixed_clock: two reads 1 us apart of the
  clock the runner's main hands in - the harness reads no real clock itself, so no spec does), its result carries
  it, and a run with the real clock gates no CPU column. Deterministic time exists in the measuring
  process only - never in an app or a spec.
- The collector is OFF inside the cycles (on between blocks: each block starts with GC.collect). With it on, a
  collection's parallel marking put a load-dependent share on the measured thread: embrace's embrace_cell_edit spread
  4.5 % across processes under load, 0.5 % with it off; spawn_diff_model_500 4.9 % against 1.4 %. So cpu.instructions sees no
  marking: a regression that only keeps more objects alive shows, if at all, in cpu.gc_bytes.

## The gated instruction count

cpu.instructions is callgrind's Ir, read by the measuring process itself: a client request (valgrind.h's magic
sequence, a no-op natively) dumps the counts since the last dump to the process's own directory, the process reads
the dump's `summary:` and adds it up; every read runs with collection toggled off (it never counts itself) and
allocates nothing (the first read finds the dumps' thread by access() on its fixed path buffer); the running total is
offset by 2^62, a number no heap address can be. The measuring process opens no perf counter under valgrind.

With --separate-threads=yes a client request dumps the requesting thread only (<out>.<n>-<thread>): a thread's counts
reach a dump only when that thread requests one (or at exit, after the process read its total). The counter reads the
thread its first dump came from - the runner's main one - and fails the count when a later dump is not that thread's
(the INVALID line says which dump and why). A fiber that left and came back within one window (thread 1 -> 2 -> 1)
would not be seen - thread 2's part reaches no dump the process reads - so the counter opens only on a fiber that
cannot move (CrymbleUI.pinned?, derived from the runtime: an Isolated context's, or one of a single-scheduler context
while no runtime monitor runs - the runner's main fiber, src/testing/scorecard_monitor_off.cr) and refuses any other,
saying so (spec/testing/callgrind_spec.cr; the pinned children make the move the runtime may make there - none - and
count).

- EXACT AND CLOSED: no interrupt, fault or lock-prefixed instruction adds to it; the same binary reads the same count
  in every process, alone or 16 at once (all 14 scenarios, 3 checks: identical).
- THE HEAP LAYOUT is not held - any change allocates differently - so nothing the frame does may cost more or less by
  where its objects lie. Sets and Hashes keyed by a Source or node, a Widget or a Layer hash by a creation serial
  (src/core/stable_hash.cr), never by address; a container keyed by them is plain (compare_by_identity hashes the
  address; spec/core/address_hash_lint_spec.cr lists every address-keyed use left in src/ and why). `--layout-noise`
  measures what is left: every scenario under 8 inert heap pads. Before the serial (2026-12-06)
  multi_combo_cells_repaint spread 95 K, combo_cells_repaint 84 K, typing_autosize 59 K, dsl_scroll_view_2000_rebuild
  36 K - per function the address-hashed sets; after it 12-29 K, 6-10 K, 10 K, 5-131 K, and per function only the
  collector differs between pads: allocation (GC_allochblk*, GC_reclaim_generic, memset of fresh blocks) AND marking
  (GC_mark_from, GC_header_cache_miss, GC_push_contents_hdr). That part follows the heap's shape and is NOT gone: it
  moves the rebuild rows, second_build_tree and pin_drag by 0.1-0.8 M, the wheel and drag rows by tens of K, between
  inert layouts. So a re-sign after an inert change still needs the per-function proof that only GC functions moved:
  `--layout-noise` plus one callgrind pair per moved row gives it cleanly - no Hash, Set or library function in the
  diff, only the collector's and the runner's own dump reading.
- `--aspace-minaddr=0x200000000` (8 GiB, the highest valgrind accepts): valgrind's default puts the client heap at
  ~100 MB, where varying small numbers on the stack and in Hashes (pids, /proc/stat counts, perf values) equal heap
  addresses and the GC's conservative marking keeps objects by them (GC_gcollect's work differed between processes,
  popup +1680 Ir, rebuild_* up to 800 M). From 8 GiB up no number below 2^33 aliases it; natively the heap lies
  above 2^46.
- GLIBC PINNED (GLIBC_TUNABLES, tools/scorecard.sh): glibc chooses its string, memory and libm routines by the CPU
  (ifuncs: __memmove_avx_unaligned_erms or __memmove_sse2_unaligned, __floor_sse41 or __floor_c) and sizes copies by
  the cache sizes it reports. Every feature above baseline x86-64 and every preference is masked and the cache sizes
  and thresholds fixed: `ld.so --list-diagnostics` reads one active ifunc-relevant feature set and one set of
  thresholds natively (AMD Zen+) and under valgrind (its emulated Intel). Measured (2026-11-02, all 14 scenarios):
  UNPINNED the count follows the CPU features - valgrind's default (AVX2) against a mask without AVX2 / AVX-512 /
  ERMS / SSE4.1 / FSRM: kept_list_readd_shuffled 858.5 M vs 518.2 M, rebuild_bottom_up 951.1 M vs 902.6 M; PINNED,
  and pinned on top of that mask: identical in every scenario, the hardware's count too. GLIBC 2.43 (Ubuntu 26.04,
  2026-11-05) adds memset choices of its own: two preferences (Avoid_STOSB, Avoid_Non_Temporal_Memset) and a memset
  non-temporal threshold derived from the reported caches, and on AMD it sets rep stosb's threshold from that one
  whatever its tunable says (natively here 0x600000, under valgrind 0x800 before the pin covered it). Both
  preferences are masked, the memset threshold fixed and rep stosb's set to the same value (0xc0000): one set of
  preferences and thresholds natively and under valgrind again, the same routines both ways
  (__memset_sse2_unaligned_erms, __strlen_sse2, __floor_c, ...); what still differs is CPUID bits no ifunc reads and
  the reported cache levels, which only feed defaults the pin replaces. Re-measured on 26.04 (callgrind 3.26, all 14
  scenarios): pinned, pinned on top of the mask, and pinned behind a neutral prefix of the mask's length - identical
  in every counter. LD_BIND_NOW=1 binds every symbol at start: no lazy binding (whose state save follows the CPU's
  XSAVE area) in a window. The Crystal code itself is generic x86-64 (no target-cpu: the release binary has no AVX /
  BMI / POPCNT / MOVBE instruction).
- WHAT IS SIGNED: `counter` - the dumps' callgrind version and a hash of the CPU this process sees (cpuid), which
  under valgrind is the one valgrind emulates: one fixed model per host capability class (every AVX2 host: the same
  Intel Haswell - valgrind 3.22 and 3.26 alike, cpuid f9b7020f; whether 3.26 emulates another model on an AVX-512
  host is not verified), the CPU every remaining CPU-dependent choice reads (a JIT's
  features); `libraries` - the shared objects the window ran (the objects the dumps name: ld.so, libc, libm, the
  clock shim) by GNU build id, so another glibc or shim build (gcc) gates no instruction column while a library the
  window never runs (the SFML stack headless) does not count. So the shims are built by every run, never cached: a
  build id follows the whole toolchain (gcc, ld, the crt objects), and a shim cached before the upgrade to 26.04 kept
  signing gcc 13's build where a fresh checkout built gcc 15's (every count the same, the instructions ungated
  there). A shim's build is reproducible - the same bytes from any directory or checkout. Both recorded in
  perf/budgets.yml; the host's CPU model is recorded, never compared. The checkout path does not reach the count: a
  shim built from another path has the same build id, and the runner is built naming every source through
  /proc/self/cwd (tools/scorecard/build.sh) - the compiler writes each source's path into the binary (a checked
  cast's failure location, the debug info), so a worktree at another path built other bytes and read other counts
  (13 cpu.instructions OVER / UNDER at one commit, 2026-11-07, before the fix); now two checkouts build byte-identical
  runners (spec/tools/scorecard_build_path_spec.cr) and read the same count.
- THE COST: ~40 x native, so the processes run in parallel (above).
- PARITY ON CI: not yet run (needs a publish). The budgets are taken on Ubuntu 26.04 (glibc 2.43-2ubuntu2.4,
  valgrind 3.26.0, gcc 15.2 for the shims, the snap's Crystal 1.22.2 / LLVM 22.1.3); ci.yml's `scorecard-parity` job
  runs on ubuntu-26.04: the snap compiler, apt's valgrind, the scorecard, `check` against these budgets, the results
  uploaded. Green there means every gated count identical on a hosted runner; "ungated" names the signature part
  that differs (another libc / libm / shim build on the image signs other window libraries).

## Ceilings: absolute frame-time targets (perf/budgets.yml `ceilings`)

Beside each scenario's exact budget - which catches any change, either way - a CEILING: an absolute target in
milliseconds of CPU on the calibrated machine, as an instruction count. The budget says "the same as last time"; the
ceiling says "fast enough". A scenario whose cpu.instructions exceed its ceiling FAILS - `OVER CEILING: interactive
frame <= 2 ms a frame = 13,000,000 Ir a frame (...): reads N a frame, X % over` -, independent of its exact budget: a
budget rebased past its ceiling still fails. Within it the row says the headroom. Each is a row of its own in
scorecard.md (counter `ceiling.cpu.instructions`: the value and "budget" columns per cycle, the reason per frame /
step), from Budgets#check_ceilings beside Budgets#check in the runner's `check`.

THE TARGETS (decided by Wolfgang, 2026-11-05) and what one target covers - `per`: `frame` (the cycle's instructions over
its renderer.layer.frames), `step` (over the scenario's steps) or `cycle`:

| target | ms | per | scenarios |
|---|---|---|---|
| interactive frame | 2 | frame | panel_drag, column_drag, pin_drag, shrink_drag_moves, shrink_drag_release, thumb_drag, popup_open_close; embrace_hover, spawn_diff_frame |
| keystroke | 1 | step | typing_autosize (20 characters and Escape); embrace_typing (Enter, 10 characters, Escape) |
| wheel step | 2 | step | matrix_wheel; embrace_scroll (one notch a step, a frame each) |
| rebuild | 100 | step | rebuild_bottom_up, rebuild_top_down, second_build_tree (21,845 widgets: the target's own case); kept_list_readd_* (10,000 rows) and dsl_scroll_view_2000_rebuild (2,000 children) under the same target (Wolfgang, 2026-11-05) |
| cell edit | 60 | step | embrace_cell_edit (the edit, and the edit back) |
| branch switch | 30 | step | branch_switch (there, and back) |
| none | - | - | embrace's model-only spawn_dup_model, spawn_diff_model, spawn_diff_model_500 (no frame: no target, said in the row, never failed) |

THE FACTOR, `instructions_per_ms: 6500000` (re-derived from perf/calibration.yml): the slowest default scenario per
instruction with the collector off - the scorecard's window - is rebuild_top_down, 447.46 M Ir a frame in 68.2 ms:
6.56 M Ir a ms (IPC 1.62 at the 3.98 GHz boost); rounded down, 6.5 M. So a ceiling holds even at the worst IPC
seen; at the typical one (0.123 ns / Ir: 8.1 M Ir a ms) a scenario at its ceiling runs ~0.8 x the target (the
ceiling ~1.25 x stricter than the target). Not in it: the collector's
own time (with it on the slowest is 5.6 M Ir a ms: a rebuild at its ceiling would run ~116 ms with the collector
running - its cost follows the heap, not a counter: "Calibration"), the
measuring build's ~11 Ir an allocation (in the count, so the ceiling is a little stricter than an app's), the GPU.

THE RULES:
- A DECISION, NOT A MEASUREMENT - the one deliberate exception to "every budget derived": `--rebase` writes the old
  file's ceilings back as they were (Scorecard.rebase), never one from a run, so only an explicit edit of
  perf/budgets.yml moves a ceiling. A scenario that grows past its ceiling fails until it is made faster, or until its
  target is changed by hand - a decision with its `source`.
- READ STRICTLY: `ms` a finite number > 0 whose ceiling is at least one and under 10^12 instructions a frame / step
  / cycle; `per` one of frame, step, cycle; no string holding `|` or a line break (either would split the
  scorecard's row); no key a rebase would not write back. Anything else is refused with what and where.
- EVERY SCENARIO NAMES ONE: a scenario with a result or a budget but no ceiling entry is MISSING, and so is budgets
  without a `ceilings` section, and a ceiling without a result (a renamed or dropped scenario). Where no target is
  decided the entry says so: `target: "none"` and its `source` (why).
- Judged on ANY build whose signature's instruction part matches the budgets' (compiler, callgrind, window
  libraries, the fixed process and its environment - the factor was calibrated on them), so a changed build is
  judged before any rebase (the environment never follows the binary): a planted change past a ceiling fails its
  first check. Another compiler, callgrind or window libraries report it ungated, and so does a run without
  callgrind (CI's --no-cpu). Against ANY crymble-ui: a target does not follow the library the budgets were taken
  against (core's budgets against an unpublished crymble-ui gate no budget, but every ceiling).
- --controls: its default run must be within every ceiling (it is a check: not green, no controls); the plants are
  judged by their families' counters only, never by a ceiling (a plant may push a scenario over its ceiling).

HEADROOM (2026-11-05, the budgets' build; (ceiling - value) / ceiling):

| scenario | per | value | ceiling | headroom |
|---|---|---|---|---|
| matrix_wheel | step | 3,026,276 | 13,000,000 (2 ms) | 76.7 % |
| panel_drag | frame | 20,407 | 13,000,000 (2 ms) | 99.8 % |
| rebuild_bottom_up | step | 451,004,406 | 650,000,000 (100 ms) | 30.6 % |
| column_drag | frame | 4,130,322 | 13,000,000 (2 ms) | 68.2 % |
| pin_drag | frame | 4,451,366 | 13,000,000 (2 ms) | 65.8 % |
| thumb_drag | frame | 6,497,271 | 13,000,000 (2 ms) | 50 % |
| typing_autosize | step | 5,395,321 | 6,500,000 (1 ms) | 17 % |
| popup_open_close | frame | 285,220 | 13,000,000 (2 ms) | 97.8 % |
| rebuild_top_down | step | 447,843,954 | 650,000,000 (100 ms) | 31.1 % |
| second_build_tree | step | 453,735,312 | 650,000,000 (100 ms) | 30.2 % |
| kept_list_readd_in_order | step | 88,381,507 | 650,000,000 (100 ms) | 86.4 % |
| kept_list_readd_reversed | step | 90,613,779 | 650,000,000 (100 ms) | 86.1 % |
| kept_list_readd_shuffled | step | 278,190,641 | 650,000,000 (100 ms) | 57.2 % |
| dsl_scroll_view_2000_rebuild | step | 81,264,356 | 650,000,000 (100 ms) | 87.5 % |
| embrace_cell_edit (core) | step | 263,967,623 | 390,000,000 (60 ms) | 32.3 % |
| embrace_typing (core) | step | 2,365,086 | 6,500,000 (1 ms) | 63.6 % |
| embrace_hover (core) | frame | 638,187 | 13,000,000 (2 ms) | 95.1 % |
| embrace_scroll (core) | step | 9,534,869 | 13,000,000 (2 ms) | 26.7 % |
| branch_switch (core) | step | 116,576,321 | 195,000,000 (30 ms) | 40.2 % |
| spawn_diff_frame (core) | frame | 4,085,539 | 13,000,000 (2 ms) | 68.6 % |
| spawn_dup_model, spawn_diff_model, spawn_diff_model_500 (core) | - | - | none | no target (model only) |

The closest: typing_autosize (17 % - a keystroke at ~5.4 M Ir), then embrace_scroll and the 21,845-widget rebuilds.
core's numbers at its commit e40073ee (its cell-edit work: 385 M Ir a step before it, 1.3 % headroom); spawn_diff_frame
and embrace_scroll at core's rebase against the environment without the loader's base (the others moved < 0.1 %).

## Add a scenario

In tools/scorecard/scenarios.cr: a factory in FACTORIES; a fixed large input (CREDO), driven only through App and
renderer input (MouseDispatch: renderer.mouse_down / mouse_move / mouse_up) and render_frame; forth / back, acted?,
state; the counters it must produce (`expects`). Its surfaces are the renderer's; a spec's go through
TestRenderBackend.fixture. A press per cycle steps the clock past the double-click interval
(Driver::DOUBLE_CLICK_STEP), or the second cycle's press is a double click. Its ceiling in perf/budgets.yml
`ceilings` (a target, its ms and `per`, its source; or `target: "none"` with why) - by hand: a rebase writes none. Then
`--rebase`, and commit perf/budgets.yml with perf/scorecard.md.

## The planted controls

`--controls` proves the gate per SCENARIO, re-runnable after any refactor. The planted regressions
(src/testing/scorecard_plants.cr; the runner lists them - `scorecard plants` - so a consumer adds its own): each
targets the scenarios whose target counter is > 0 in the default run (or, for a target `name:PREFIX`, those whose name
begins with PREFIX - a consumer's plant no counter can point at), and each target must send every counter of the
plant's family OVER, every other scenario must stay inside its budgets IN THE PLANT'S FAMILY - its tolerance plus its
CROSS-BINARY NOISE - and must not go INVALID or MISSING. A non-target is judged by the family alone (Scorecard.moved,
decided 2026-11-05): what the plant's own code costs in another column there is that code's, not the scenario's - the
damage plant's walk of the tree adds ~1.7 M instructions a cycle to second_build_tree, whose cleared pixels it does
not move. The family is each plant's own (`scorecard plants`); nothing is declared per plant for it. (The draw
plant's family is its target counter: a non-target draws nothing, so only INVALID / MISSING can fail there - today
every scenario is its target.)
That noise is derived per scenario and counter, never picked: --controls also builds a no-op plant
(-Dscorecard_plant_noop: render_frame reopened and a 4 KB table, as a plant build differs, adding one table read a frame;
and NEW TYPES, as a real change adds them - an instance of a prelude generic (Array(NoopPair), numbered with Array
before every class of the library, so every widget type's id moves), an enum, a struct, and two widget subclasses that
include a module and override what a widget draws and lays out, one inside Text's range: compiled in, never in a
scenario. Crystal numbers its types depth-first, every class after its subclasses, and a `Widget+` call dispatches on
those numbers, so the same calls cost other instructions - the kind of change the noise must cover, ~3x the noise of a
no-op without types (below, "Calibration", ANOTHER BINARY). --controls proves it: the runner's `types` (each library
widget type and its id) must read EVERY id moved in the no-op build, and spec/testing/scorecard_plants_spec.cr under
the flag must pass (a FAIL otherwise)) and runs
it and the default one run each (the counts are exact: more runs read the same); the noise is 2 x the largest deviation of a no-op process from the defaults'
median (Scorecard.cross_binary), and the run prints every nonzero one (`== cross-binary SCENARIO COUNTER N`). Why: with
the hash seed fixed a small scenario's tolerance is tight, and another binary is another heap layout - embrace's
spawn_dup_model (one dup_shape, ~111 KB a cycle) moved -1507 instructions (tolerance 1496) in the alloc and damage
builds, whose plants never run in it (and +5.4 / +6.8 KB by GC.stats' process-wide bytes, the measure then; the frame
thread's bytes have shown no cross-binary noise). A plant's own code should cost as little as it can beside its
family: the damage plant marks the layers by a walk that allocates nothing. The sabotage arms
(-Dscorecard_sabotage_forth, _back: every cycle with one half skipped) must turn EVERY scenario INVALID - its own
acted? / state shown red:

| arm | regression | targets (default > 0) | must go OVER |
|---|---|---|---|
| -Dscorecard_plant_draw | every backend submission and every composite twice | ledger.draw_calls | ledger.draw_calls |
| -Dscorecard_plant_layout | a whole re-layout (every widget marked) after every frame | renderer.layer.frames | cpu.instructions, renderer.widget.layout_count |
| -Dscorecard_plant_alloc | 32 KB allocated every frame | renderer.layer.frames | cpu.gc_bytes |
| -Dscorecard_plant_damage | every layer repainted whole every frame | renderer.layer.layer_turns_not_whole (a layer's turn that left part of its buffer as it was - nothing due, or a partial pass; fresh layers are whole anyway) | ledger.clear_px |
| -Dscorecard_sabotage_forth / _back | a cycle's half skipped | every scenario | INVALID |

The last run (with the budgets in perf/budgets.yml, 14 scenarios; 2026-11-01, every GC bytes tolerance 0): 98 of 98
controls OK, 0 failures, in ~7 min (the arms build 4 at once; one after another it took ~12 min for 3 scenarios). The
no-op build's cross-binary noise in cpu.gc_bytes is 0 in every scenario (instructions: 24 - 3.4 M), and no plant moved
a non-target's GC bytes by one byte.

| arm | targets | must go OVER | non-targets (unchanged in the family) |
|---|---|---|---|
| plant draw | all 14 (draw_calls > 0) | ledger.draw_calls: 14 of 14 OVER | - |
| plant layout | all 14 (frames > 0) | cpu.instructions and renderer.widget.layout_count: 28 of 28 OVER | - |
| plant alloc | all 14 (frames > 0) | cpu.gc_bytes: 14 of 14 OVER | - |
| plant damage | 13 (a layer turn not repainted whole) | ledger.clear_px: 13 of 13 OVER | second_build_tree (fresh layers: every pass whole) |
| sabotage forth | every scenario | INVALID "the step did not act": 14 of 14 | |
| sabotage back | every scenario | INVALID "the state after the cycle differs": 14 of 14 | |

The scenarios: matrix_wheel, panel_drag, rebuild_bottom_up and rebuild_top_down (the 21,845-widget tree built each
subtree whole and added last, or by the DSL - each container joins its parent before its children), column_drag and
pin_drag (a data column's and the last pinned column's border dragged), thumb_drag, typing_autosize (20 characters
and Escape, the consumer's fit hook as embrace attaches it), popup_open_close, second_build_tree (a new root),
kept_list_readd_in_order / _reversed / _shuffled (10,000 kept rows re-added into a fresh list), and
dsl_scroll_view_2000_rebuild. No matrix hover: a VirtualMatrix hit-tests as itself over its cells and repaints nothing
on a hover (dispatch only - no ledger scenario).

RESULT (2026-11-05, Ubuntu 26.04, callgrind 3.26, every tolerance 0, non-targets judged by the plant's family, the
no-op with types): 100 of 100 OK, 0 failures - the 98 above and the no-op's two (every one of the 46 library widget
types renumbered; its spec under the flag) - in ~22 min. The damage plant still adds ~1.7 M Ir a cycle to its
non-target second_build_tree (its own walk of the tree), not judged: its family (ledger.clear_px) unchanged there.
The no-op's cross-binary noise in cpu.instructions, a cycle: rebuild_bottom_up 7,194,688, rebuild_top_down 2,737,698,
kept_list_readd_shuffled 1,204,042, second_build_tree 838,738, kept_list_readd_in_order 487,054 / reversed 470,158,
thumb_drag 464,102, column_drag 399,060, pin_drag 335,884, typing_autosize 314,724, dsl_scroll_view_2000_rebuild
20,626, matrix_wheel 8,750, popup_open_close 3,842, panel_drag 1,236; 0 B in every GC-bytes row. (Before, without
types: up to 583,686 - 2026-11-05, 98 / 98; 2026-11-02: 97 / 98, the damage plant's walk the one FAIL.)

RESULT (2026-11-13, after the rebase on the callgrind counter's derived thread; same setup): 0 failures (100 OK).
The no-op's cross-binary noise in cpu.instructions, a cycle: second_build_tree 1,211,134, rebuild_top_down 1,074,312,
rebuild_bottom_up 808,918, kept_list_readd_in_order 285,746 / reversed 283,880 / shuffled 264,470,
dsl_scroll_view_2000_rebuild 259,740, matrix_wheel 207,564, pin_drag 90,264, column_drag 84,628, typing_autosize
53,256, thumb_drag 48,608, panel_drag 288, popup_open_close 150. The noise is one sample of "another binary": it moves
with the binary (dsl_scroll_view_2000_rebuild 20,626 -> 259,740; rebuild_bottom_up 7,194,688 -> 808,918).

Re-run `--controls` after a rebase or a new scenario and update this table with it.

## The measuring arms

`--arm NAME=FLAGS` builds one more binary and puts its value per cycle beside the default's, never gated; a scenario's
own checks (acted?, state, identical blocks, N / 2N) judge an arm's run as they judge the default's. The full-redraw
question's arms (src/testing/scorecard_arms.cr; flags compose):

| flag | what every frame does more |
|---|---|
| -Dscorecard_plant_damage | every layer repainted whole (the damage plant, measured as an arm: its walk of the tree included - ~1.7 M instructions a cycle on the 21,845-widget tree) |
| -Dscorecard_arm_fresh_prims | no primitives from a cache: every widget a layer's pass records draws them again (the pull nodes, their versions and wakes stay the library's) |
| -Dscorecard_arm_full_layout | the tree laid out from the root, no widget skipping its layout (the frame's recollect and hover re-detection only where the library laid out) |

    tools/scorecard.sh --arm full_repaint=-Dscorecard_plant_damage --arm fresh_prims=-Dscorecard_arm_fresh_prims \
      --arm full_layout=-Dscorecard_arm_full_layout \
      --arm "immediate=-Dscorecard_plant_damage -Dscorecard_arm_fresh_prims -Dscorecard_arm_full_layout"

The arms' values differ from the default's by the cross-binary noise too (another binary, another heap layout: up to
~0.6 M instructions a cycle, the no-op's in --controls). Correctness beside the scorecard's checks: the cache-coherency
list (tools/cv-coherency.sh's specs, -Dcache_validation) under each arm reports no stale pixel; its failures are
assertions on what the library leaves undone (counters, cache identity). FULL_LAYOUT is a measurement, not an
equivalent library: some layouts carry intent and are not idempotent - a VirtualMatrix defers its scroll extents
mid-gesture and starts an adapter frame per layout - so under it those widgets behave otherwise (a combo dropdown's
layout no longer scrolls: it serves the standing reveal request, docs/RENDERING_LAWS.md "A reveal is a request; a
scroll is the user's"). Its
numbers hold for the scenarios that stay valid under it (every one, 2026-11-05).

## Calibration (CPU and GPU: 2026-11-05)

What a counter costs in time on ONE machine, so a budget reads as frame time. Wall clock against the exact counters;
never a gate. The data, signed (machine, OS, compiler, driver): perf/calibration.yml.

METHOD. Every scenario of both repos (crymble-ui's 14 at 1200 x 800, embrace's 9 at 1400 x 1000) under the default
build and the five measuring arms (above): 138 points with counter mixes from 0.05 to 270 ms a cycle. Each point timed
in 3 rounds, arms interleaved; every run waits for an idle machine (>= 97 % idle over 2 s, 1-minute load < 0.5)
without holding anything, then runs under `cpu-lock -x`, re-checks idle inside and records the load and what else ran
(the busy cores beyond its own one, from /proc/stat): 414 runs, none disturbed (other work <= 0.48 cores, load <= 0.49
at start). Each run is a `--release` binary of the scorecard's scenarios and arms with a timing loop instead of the
counting one, started exactly as the scorecard starts a measuring process (the fixed environment, seed, clock, one GC
marker, no monitor; headless, `pixels: false`). Only the cycle's halves are timed (rdtsc, converted by the monotonic
clock read past the fixed-clock shim): "gc off" in blocks of >= 0.2 s, each after GC.collect with the collector off -
the scorecard's window -, 2.5 s a run; "gc on" 2.5 s with the collector running as in an app. The counters are the
scorecard's own (callgrind Ir, the ledger, the frame thread's GC bytes) from the arms' scorecard runs on the same
library. Fit: non-negative least squares on relative error; held out: all arms of a scenario left out together, and
each repo predicting the other; 95 % intervals by bootstrap over the 23 scenarios. The harness is not kept in the
repository (it was a measurement, not a tool; see the backlog's record) - a `--calibrate` mode belongs with the GPU
side, which needs the real backend anyway.

RESULT (AMD Ryzen 7 2700, Ubuntu 26.04, Crystal 1.22.2 / LLVM 22.1.3):

| model (ns a cycle) | coefficient (95 % interval) | R^2 (held out) | median / max relative residual, held out |
|---|---|---|---|
| gc off ~ Ir | **0.123 ns / Ir** (0.119 - 0.128): ~8.1 G Ir a second | 0.961 (0.958); on log scale 0.998 | 9.1 % / 21.5 % |
| gc off ~ user cycles (check) | 0.2510 ns / cycle (3.98 GHz: the boost) | 0.9999 | 0.6 % / 4 % |
| gc on - gc off ~ GC bytes | 0.089 ns / B (0.067 - 0.134): ~90 us a MB allocated | 0.54 (0.53) | 50 % / 260 % |
| gc on ~ Ir + GC bytes | 0.119 ns / Ir + 0.20 ns / B (0.001 - 0.37) | 0.965 (0.961) | 10.9 % / 41 % |

Train on crymble-ui, predict embrace: median 5 %, max 17 % (the other way 11 % / 21 %). Every run's spread over its
3 rounds: median 0.7 % (max 8.6 %), gc on 0.9 % (max 7 %). By the plan's rule (a residual beyond max(25 %, 3 x its
run spread, 0.2 ms)) NO point is flagged with the collector off; with it on six are (embrace_hover / embrace_typing
under full_repaint and pixels, -31 .. -41 %: collections cost more than their bytes say; spawn_diff_model_500 +25 %).

READING IT:
- One coefficient carries the CPU side: time is instructions x 0.123 ns, +-9 % typically, +-21 % at worst. The rest
  is IPC: user cycles explain the time to 0.6 % (no kernel time, page faults or interrupts left in the window), and
  IPC runs 1.59 - 2.42. Slow per instruction: the rebuilds of the 21,845-widget tree (IPC 1.6-1.7, -16 .. -20 %:
  fresh memory, pointer chasing) and the kept-list re-adds in and against order (1.8, -13 %); fast: matrix_wheel
  (2.42, +19 %), kept_list_readd_shuffled. A counter for that gap would be deterministic too: callgrind's simulated
  cache misses (`--cache-sim=yes`, D1 / LL misses) - not measured yet.
- NOT identifiable from these scenarios: a per-frame constant (fitted 0, interval 0 - 4.9 us), and GC bytes beside Ir
  with the collector off (0.077 ns / B, interval 0 - 0.21: allocation is already in the instructions).
- The collector's cost is NOT a counter: it follows the heap the process has, not the bytes asked (collections x heap
  size explains it better, R^2 0.82, ~0.072 ns per heap byte per collection), and that heap depends on history - here
  grown by the gc-off blocks (81 - 330 MB), with one marker. Read the GC row as an order of magnitude for an app.
- THE MEASURING BUILD'S OWN COST in the counts: (1) ~11 instructions an allocation (the frame thread's GC counter,
  above): <= 4.8 % of a scenario's Ir (rebuild_* 4.7 %, typical 1-3 %); an app's instructions are Ir - 11 x
  allocations (counted for every default scenario: perf/calibration.yml). Measuring it again by a second identical
  hook gave -6 .. +17 an allocation, median 7: cross-binary noise swamps it, so the microbench's 11 stands. (2) the
  scorecard's reader, FIXED since (2026-11-05, "The rules": a fixed table filled in place, the CPU counters sampled
  at the window's very edge): LiveSource#read built its Hash of counter names inside the measured window, twice a
  cycle - 26,218 GC bytes a cycle in every scenario, and ~81-87 K Ir in the small ones (panel_drag 514,999 -> 428,108
  a cycle, popup_open_close 651,169 -> 570,099; matrix_wheel, the drags, typing -0.13 .. -0.97 M). The calibration's
  fit above was made with it in every count (not refitted: a constant ~0.01 ms a cycle). (3) the measuring renderer's
  paint dispositions (a Hash write per painted widget, a spec's readback; SFMLRenderer's hook is a no-op): a
  renderer without pixels keeps none since. What stays: the counter reads' own tail and head and the call into the
  step (an empty cycle, debug build: 2,712 instructions against 906 for one bare read pair - 0 bytes).
- ANOTHER BINARY, OTHER INSTRUCTIONS: the rebase after (2) moved the rebuilds and kept-list re-adds -1.5 .. +1.8 M
  Ir (second_build_tree 905,842,615 -> 907,638,266) - not their work: per function, the same calls cost a whole
  number of instructions more or less each (each_layer_in_subtree +1 on each of its 167,481 calls), because the new
  types (Slice(Int64), the Edge enum, the counter readers) renumber Crystal's type ids and reorder the type checks of
  every Widget+ dispatch. That was about 3x the no-op plant's cross-binary noise then (583,686): the no-op added no
  types, so the controls did not sample this kind. Since 2026-11-05 the no-op adds types (above, "The planted
  controls") and its noise covers it: up to 7,194,688 Ir a cycle (rebuild_bottom_up; rebuild_top_down 2.74 M,
  kept_list_readd_shuffled 1.20 M, second_build_tree 0.84 M) - 12x the no-op's without types.

PER SCENARIO (default build; ms per frame - renderer.layer.frames a cycle -, per cycle for the model-only spawn_*):

| scenario | frames / cycle | Ir / frame | estimate (0.123 ns / Ir) | measured, gc off | held-out residual | measured, gc on |
|---|---|---|---|---|---|---|
| matrix_wheel | 20 | 3.03 M | 0.373 | 0.316 | +19 % | 0.336 |
| panel_drag | 21 | 0.02 M | 0.003 | 0.003 | +10 % | 0.003 |
| column_drag | 21 | 4.14 M | 0.508 | 0.456 | +12 % | 0.503 |
| pin_drag | 21 | 4.45 M | 0.548 | 0.503 | +9 % | 0.564 |
| thumb_drag | 21 | 6.50 M | 0.799 | 0.745 | +7 % | 0.829 |
| typing_autosize | 22 | 5.19 M | 0.638 | 0.605 | +6 % | 0.713 |
| popup_open_close | 2 | 0.33 M | 0.040 | 0.036 | +13 % | 0.046 |
| rebuild_bottom_up | 2 | 450.90 M | 55.4 | 67.4 | -18 % | 78.7 |
| rebuild_top_down | 2 | 447.46 M | 55.0 | 68.2 | -20 % | 79.8 |
| second_build_tree | 2 | 452.92 M | 55.7 | 65.6 | -16 % | 76.3 |
| kept_list_readd_in_order | 2 | 88.24 M | 10.9 | 12.4 | -13 % | 13.0 |
| kept_list_readd_reversed | 2 | 90.33 M | 11.1 | 12.7 | -13 % | 13.4 |
| kept_list_readd_shuffled | 2 | 278.03 M | 34.2 | 32.5 | +6 % | 33.4 |
| dsl_scroll_view_2000_rebuild | 2 | 81.26 M | 10.0 | 9.3 | +8 % | 9.6 |
| embrace_cell_edit | 16 | 48.12 M | 5.92 | 5.88 | +1 % | 6.74 |
| embrace_typing | 38 | 0.75 M | 0.093 | 0.095 | -3 % | 0.104 |
| embrace_hover | 22 | 0.64 M | 0.079 | 0.083 | -5 % | 0.090 |
| embrace_scroll | 22 | 9.16 M | 1.13 | 1.06 | +7 % | 1.23 |
| branch_switch | 4 | 77.44 M | 9.52 | 9.78 | -3 % | 11.4 |
| spawn_diff_frame | 4 | 4.34 M | 0.534 | 0.632 | -16 % | 0.722 |
| spawn_dup_model (cycle) | - | 0.49 M | 0.060 | 0.054 | +12 % | 0.065 |
| spawn_diff_model (cycle) | - | 1.90 M | 0.234 | 0.243 | -4 % | 0.273 |
| spawn_diff_model_500 (cycle) | - | 51.41 M | 6.32 | 5.80 | +10 % | 6.15 |

The CPU side only, headless: what the library computes, not what the SFML backend and the driver add (below). The
arms, gc on, ms per frame (default / full_repaint / fresh_prims / full_layout / pixels / immediate): embrace_hover
0.090 / 0.64 / 0.091 / 1.49 / 0.92 / 2.32, embrace_typing 0.104 / 0.65 / 0.125 / 1.48 / 0.83 / 2.10, embrace_scroll
1.23 / 1.75 / 1.33 / 2.40 / 1.87 / 2.95, column_drag 0.50 / 0.82 / 0.84 / 0.53 / 1.28 / 1.31, thumb_drag 0.83 / 1.24 /
1.21 / 0.86 / 1.69 / 1.71; every point in perf/calibration.yml.

A BUDGET AS TIME, on this machine: ms ~= 0.123e-6 x (Ir - 11 x allocations) (+-10 %, up to +-21 % for
allocation-heavy rebuilds), plus ~0.09e-6 x GC bytes for the collector (order of magnitude). The inverse, for a target
of T ms of CPU with a margin for the worst IPC seen: Ir <= ~6.5 M x T (8.1 M x T at the typical IPC).

GPU SIDE (2026-11-05, 20:37 - 21:08 CET; NVIDIA GeForce RTX 3060, proprietary driver 580.196.07 - not Mesa -, OpenGL
4.6.0 NVIDIA 580.196.07 over GLX; GNOME Wayland session on seat0, the window through Xwayland :0; desktop 2560 x 1440;
SFML 3.0.0 / CSFML 3.0.0-rc.3; signed in perf/calibration.yml `gpu`). NOT A GATE.

METHOD. The 20 scenarios that render (the model-only spawn_* have no frame) on an SFMLRenderer subclass - the
scenarios' own code, their input through the loop's MouseDispatch / KeyboardDispatch -, framerate_limit 0, vsync off,
`--release` builds of the default and the five measuring arms. Per frame: glFinish, the GPU ledger's snapshot, then
every SFML clear / draw and the window's display bracketed by two GL_TIMESTAMP queries; GPU BUSY = the sum of
(after - before), read after a closing glFinish. Beside it a GL_TIME_ELAPSED query around the frame, the
glFinish-bracketed wall time and the frame thread's CPU time. 0 GL errors: every query lands in the window's context
(SFML binds each layer's FBO in the active context). Each run >= 1 s and >= 3 cycles after 2 warm-up cycles; the idle
discipline of the CPU side (idle-gated outside the lock, `cpu-lock -x`, idle and the session's lock re-checked inside):
156 runs - round 1 every scenario x 6 builds, round 2 36 of them before the deadline -, 6 reruns, load1 <= 0.49 at
start; the busy cores beyond the run's own 0.32 - 0.89 in EVERY run (the compositor and Xwayland presenting the window -
part of showing a frame, so the limit was 1 core). Round spread of a run's mean busy: median 0.4 %, max 2.1 %.

WHY NOT THE FRAME'S TIME_ELAPSED: it counts the GPU's idle waits for the CPU. Measured: a 5 ms CPU spin after a
glFlush in the middle of a frame adds 5 ms to it (panel_drag 0.077 -> 5.10 ms, matrix_wheel 0.43 -> 5.19) and nothing
to the busy sum (0.036 / 0.308 ms both). On the rebuilds it reads 7.6 ms against 6.2 busy, second_build_tree 24 ms
against 4.1. The busy sum has its own limits: a timestamp waits for the work before it, so no two draws overlap (an
upper bound of pipelined time - small at panel_drag's size: TIME_ELAPSED alone 0.039 ms, busy 0.036); and a draw call
that does CPU work after the GPU took its first timestamp (a text whose glyphs SFML rasterises and uploads to the
font's atlas inside the call) counts that wait too.

FOUND (no change made; Wolfgang's):
- THE ARMS DO NOT ACT ON THE REAL BACKEND'S GPU: the damage plant behind full_repaint / pixels / immediate reopens
  Testing::TestRenderer#render_frame only (src/testing/scorecard_plants.cr) - on SFMLRenderer it plants nothing, and
  fresh_prims / full_layout move CPU only. Every arm's ledger equals the default build's in every scenario
  (embrace_hover 44 draws, 10.2 M fill px under all six; column_drag 511 / 8.0 M); the GPU per frame within 2 % (but
  glyph re-rasterisation under fresh_prims: typing_autosize +19 %, rebuild_top_down +40 %). So the GPU data has the
  variety of 20 scenarios, not 120 points: the fit uses the default build (the arms' points only repeat it; their fits
  agree).
- UNCOUNTED GPU WORK: glyph-atlas uploads have no ledger counter. The kept-list re-adds - 6 draws, 5 glyphs, 1.4 M px -
  take 0.51 - 0.57 ms a frame, where dsl_scroll_view_2000_rebuild's 11 draws and 2.6 M px take 0.08 ms.
- THE BACKENDS DO NOT DO THE SAME WORK A CYCLE: embrace's scenarios render 3.7 - 5.5x the headless frames on
  SFMLRenderer (cell_edit 70 vs 16 a cycle, typing 146 vs 38, branch_switch and spawn_diff_frame 22 vs 4), and
  typing_autosize draws frames of 3,828 draws (SFML's font metrics, not TestFont's). spawn_diff_frame's cycle does not
  return to its start state on SFMLRenderer (every cycle; its frames are measured, its check fails).

FIT (NNLS on relative error, held out by scenario, 500 bootstrap resamples over the 20 scenarios; the points are FRAME
CLASSES - within a run the frames with one ledger vector, their median busy -: 252 classes):

| model (GPU busy a frame) | coefficients (95 % interval) | R^2 (log; held out) | median / max relative residual, held out |
|---|---|---|---|
| the ledger's groups | **20.9 us a frame** (11.9 - 70.8) + **0.86 us a draw call** (0.78 - 1.18) + **7.9 us a M px** of fill + clear (2.2 - 9.7: ~126 G px a second) + 6.2 us a target switch (0 - 9.7, NOT identified) | 0.40 (0.85; 0.38) | 6.8 % / 90 % |
| the whole ledger (12 terms) | only the frame constant identified: 19.6 us (4.4 - 70.9); every other interval includes 0 | 0.43 (0.88; 0.38) | 5.1 % / 142 % |
| the groups, one point a scenario (20) | 21.8 us a frame (14.2 - 95.4) + 1.12 us a draw (0.79 - 1.86); pixels, target switches not identified | 0.48 (0.70; 0.43) | 39 % / 143 % |

READING IT:
- A typical frame's GPU is small beside its CPU: 0.035 ms (panel_drag) to 0.8 ms (thumb_drag); embrace's frames
  0.09 - 0.31 ms. The rebuilds of 21,845 widgets 4 - 6 ms, typing_autosize's 3,828-draw frames 7.6 ms.
- The linear R^2 is the heavy frames: the rebuilds (1,890 draws, 7,547 glyph quads, 3,775 clip changes a frame) are
  6.2 ms measured, 2.2 fitted (-68 %); typing_autosize -64 %; the kept-list re-adds -80 .. -89 % (the uploads above).
  The groups model OVERestimates the drags (column / pin / thumb +39 .. +41 %) and panel_drag (+149 %: 35 us against
  the constant's 21 plus its 7 draws and 2 M px). Per draw the heavy text frames cost 2.9 - 3.5 us, the drags ~1 us:
  a glyph- or clip-dependent cost the collinear ledger cannot assign.
- IDENTIFIABILITY on the real backend: the full ledger's condition number 913; collinear glyph_quads ~ clip_changes
  r 0.988, vertices ~ clip_changes 0.983, blit_pixels ~ move_pixels 0.982, vertices ~ glyph_quads 0.946,
  draw_calls ~ vertices 0.932, fill_px ~ blend_switches 0.919 - the CPU side's three groups again. What would separate
  them: the damage plant on SFMLRenderer too (the arms would then vary fill and clear px, and draws without text);
  text-free frames of many draws against text-heavy frames of few (draws vs glyphs vs clips); large fills without
  draws (the pixel term); many target switches without fill; and an upload counter (texture bytes uploaded, glyph pages
  included) in the ledger.

PER SCENARIO (default build, ms a cycle; CPU headless = the CPU calibration above, gc on; CPU on SFML = the frame
thread on the real backend - SFML, the driver's CPU and the two timestamp queries a draw included; perf/calibration.yml
`gpu.scenarios` has every build, the ledger a frame and the fit):

| scenario | frames a cycle, headless / SFML | CPU headless | CPU on SFML | GPU busy | CPU headless + GPU | GPU a frame (ms) |
|---|---|---|---|---|---|---|
| matrix_wheel | 20 / 20 | 6.72 | 24.47 | 5.21 | 11.92 | 0.260 |
| panel_drag | 21 / 21 | 0.06 | 1.32 | 0.73 | 0.79 | 0.035 |
| column_drag | 21 / 21 | 10.57 | 65.05 | 11.16 | 21.73 | 0.531 |
| pin_drag | 21 / 21 | 11.84 | 70.46 | 10.49 | 22.33 | 0.499 |
| thumb_drag | 21 / 21 | 17.40 | 109.30 | 16.78 | 34.18 | 0.799 |
| typing_autosize | 22 / 22 | 15.68 | 265.32 | 167.56 | 183.24 | 7.616 |
| popup_open_close | 2 / 2 | 0.09 | 1.03 | 0.17 | 0.26 | 0.085 |
| rebuild_bottom_up | 2 / 2 | 157.40 | 166.97 | 12.41 | 169.81 | 6.205 |
| rebuild_top_down | 2 / 2 | 159.60 | 166.57 | 12.48 | 172.08 | 6.240 |
| second_build_tree | 2 / 2 | 152.50 | 173.69 | 8.14 | 160.64 | 4.071 |
| kept_list_readd_in_order | 2 / 2 | 26.03 | 30.71 | 1.13 | 27.16 | 0.566 |
| kept_list_readd_reversed | 2 / 2 | 26.80 | 31.54 | 1.02 | 27.82 | 0.508 |
| kept_list_readd_shuffled | 2 / 2 | 66.85 | 38.93 | 1.12 | 67.97 | 0.559 |
| dsl_scroll_view_2000_rebuild | 2 / 2 | 19.24 | 7.71 | 0.16 | 19.40 | 0.082 |
| embrace_cell_edit | 16 / 70 | 107.89 | 17.87 | 10.95 | 118.84 | 0.156 |
| embrace_typing | 38 / 146 | 3.96 | 47.70 | 21.64 | 25.60 | 0.148 |
| embrace_hover | 22 / 22 | 1.98 | 7.83 | 3.49 | 5.47 | 0.158 |
| embrace_scroll | 22 / 22 | 27.07 | 36.01 | 6.74 | 33.80 | 0.306 |
| branch_switch | 4 / 22 | 45.77 | 38.77 | 4.51 | 50.28 | 0.205 |
| spawn_diff_frame | 4 / 22 | 2.89 | 2.95 | 1.90 | 4.79 | 0.086 |

Where the frames a cycle agree (the crymble-ui scenarios, embrace_hover / embrace_scroll), CPU headless + GPU is the
frame time the counters predict; the CPU on SFML is far above the headless CPU for the drags (column_drag 65 vs
10.6 ms a cycle, panel_drag 1.3 vs 0.06): the backend's own CPU per call - not calibrated here (the timestamp queries
are in it) and the next thing to separate. The harness: crymbleui temp/calib/ gpu.cr, gmain_cui.cr, gbuild.sh,
gone.sh, gdrive.py, gfit.py and core temp/calib/gmain_core.cr (repo-ignored, not kept as tooling).

THE HEADLESS LEDGER'S identifiability (the 120 points with draws, per cycle, measured before the GPU side): the ledger
has about three independent directions - {draw_calls, vertices, glyph_quads, clip_changes} correlate >= 0.95 (variance
inflation 10^4 - 10^5), {fill_px, texture_switches, blend_switches} >= 0.96, {clear_px, target_switches} 0.96; the
column-normalised condition number is ~2200. Scenarios that would separate them: a text-free one with many large rects
(fill without glyphs or vertices), one with many short texts against one long text (draw calls against glyph quads),
an unclipped grid (draws without clip changes), alternating small images (texture switches without fill), and layers
repainted without a target switch.
