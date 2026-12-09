# Causality sequence

root cause -> possible internal inconsistency -> symptom1 -> symptom2 -> etc.

actually, this is oversimplified - in a complex system (like we have) we might also suffer from _multiple_ root causes for one symptom.
this understanding is important, since single bugfixes will not work in such setups!

# Execution models

- I will typically use the SFML based visual system
- you will typically use the headless test system

both are supposed to behave identically, but every now and then a difference will show up.

## How to deal with differences in execution models

we always need to have a failing test case first.

(a) ideally this is a headless test (which will be commited later)
(b) if not possible w/ a headless test, we temporarily (i.e. not to be commited) use an automated SFML test instead
    - this will be used to also figure out the difference between the two execution models
    - and hence also be used to align the execution models
    - and to create a failing headless test (a) instead later

# Implementation sequence when hunting for a bug

1. we always need to have a failing test case first (see "How to deal with differences in execution models")
1. based on an automated test we can do further investigation
    - reasoning and/or
    - either instrumentation
1. identify (intermediate) hypothesis
1. it is important to construct an FTA (fault tree analysis)
    - observed symptom is root
    - nodes on next layer: either AND or OR
    - nodes on next layer: (intermediate) hypothesis
    - ... continue
1. in the course of investigation we will confirm (intermediate) hypothesis - or falsify
1. it is important to store the continuously developed FTA in such a way that it survives auto-compact, e.g. by continuously writing it to the plan file
1. at the end we have one sub-tree of the FTA as the proper FTA (which we can store in the commit message)
1. when we succeed we
    (a) re-confirm the bug is still detected w/ our headless test w/o the fix(es) being in place
    (b) confirm the bug is gone w/ our fix(es) in place
    (c) we have no regressions
    (d) remove all instrumentation
1. commit

# Lessons learned

## Layer-specific instrumentation early

When a bug manifests visually (e.g. black pixels, rendering gaps), add per-layer PNG dumps or pixel inspection **before** reasoning about code paths. In the Bug 2 investigation, content_layer PNGs immediately showed truncated compound cells — this was the smoking gun. Without them, many phases were spent suspecting compositor/buffer_origin/blit code.

**Rule**: If the symptom is visual, make it visible per-layer first. Reasoning without visual evidence in a multi-layer system wastes time.

## Overlapping root causes hide progress

Bug 2 had two independent root causes (compound cell sizing + buffer origin drift) producing the same symptom (black pixels after hscroll round-trip). Fixing one didn't reduce the symptom because the other still produced it. This led to falsely reverting correct fixes.

**Rule**: When a fix doesn't eliminate the symptom, check whether a second root cause exists before reverting. Use the "hot candidates" combination testing approach documented above.

## Question uniform code paths across architectural boundaries

Bug A happened because the visible-size shrinking of compound cells was applied uniformly to all of them. But content cells and sticky cells have fundamentally different coordinate models (fixed content-space vs viewport-relative). The fix was a two-line guard: `next if row >= sticky_rows && col >= sticky_cols`.

**Rule**: When code applies the same transformation to widgets on different layers or in different coordinate spaces, verify the transformation is correct for each case. Uniform application across architectural boundaries is a common source of subtle bugs.

## Assert invariants at the boundary, not just the output

A test asserting "content compound cell width == calculate_merged_width regardless of scroll position" would have caught Bug A at introduction time. Instead, the only tests verified final pixel output, which required both bugs to be fixed simultaneously.

**Rule**: Write invariant tests for intermediate state (cell sizes, positions, layer contents), not just end-to-end pixel tests. These catch bugs earlier and isolate root causes.

## Stale primitive cache after zoom (VHTree white lines)

(VHTree is an embrace application widget composed of nested HStack/VStack rows — it is not a crymbleui class. The framework bug was in HStack/VStack.)

**Root cause**: HStack/VStack `perform_layout` set new bounds after zoom (e.g., 196x21 → 306x29) but never called `mark_needs_render`. `get_primitives()` returned cached primitives from the old size — a `fill_rect(0, 0, 196, 21)` drawn over a 306x29 widget. The unfilled bottom region showed stale background content as "white lines" at every row boundary.

**Secondary cause**: Some VHTree rows used `vstack` wrappers which pass loose height constraints, so their HStack children measured to natural height (28.15) instead of the required 29px.

### Why diagnosis was slow

1. **Misleading "healing" signal.** The user reported checkbox clicks "heal" the seams. The healing was actually the checkbox *deselecting* the row (changing its color), not a rendering fix. A pure `request_rebuild` didn't fix anything — but we didn't test that until late.

2. **Layout was correct.** All widget bounds were integer-aligned, no gaps between rows. Every layout diagnostic said "all correct." The bug lived in the *cache invalidation* path between layout and rendering — invisible to bounds inspection.

3. **Symptom color (TEXT_COLOR) suggested text rendering.** The seam pixels (240,240,240) matched text color, and HStack children (28px) were shorter than their parent (29px). Both looked like text-positioning bugs. We spent time on Button centering and row padding before realizing these were symptoms of the stale fill_rect, not the cause.

### Rules

**Rule**: When a "heal" action exists, first test with the *minimal* heal (pure rebuild, no state change). If the bug persists after rebuild, the heal action has side effects that mask the real situation.

**Rule**: Stale primitive caches are invisible to layout diagnostics. When layout is correct but rendering is wrong, check whether `get_primitives()` returns primitives matching the current bounds. (A `DEBUG_STALE_PRIMITIVES` flag that asserts fill_rect dimensions match the widget's size was proposed but never built. The real debug flags are `-Dverify_bounds` for constraint checks and `-DDEBUG_RENDER` for render logging.)

**Rule**: Size-change detection should live in the base `Widget.layout()`, not in individual subclasses. Button had already called `mark_needs_render` on size change; HStack/VStack had not. Moving this to the framework prevents the same class of bug from recurring.

**Why this check remains necessary after the reactive arc**: After the reactive migration, text-rendering widgets auto-capture the zoom source (`FontSizing.zoom_index_source`, a `Source(Int32)`) inside `to_primitives`, so a zoom change automatically invalidates their primitive cache. However, widget bounds are passed as a plain `Rect` to `to_primitives` — they are not reactive, so a size change never triggers pull-node invalidation. For layout containers like `VStack`, whose `to_primitives` only conditionally draws a background fill and does not read zoom at all, there is no reactive zoom-capture either. The base `Widget.layout()` size-change guard is therefore still the sole mechanism that forces a re-render when layout produces new dimensions.

# The instrument fleet (what proves what)

These durable instruments replace the old ad-hoc SFML autotest pile (which violated the
temporary-instrumentation rule above): of it, two real-GPU parity programs remain in `spec/autotest/`. When hunting a rendering bug, reach for them in this order:

| Instrument | Command | Proves |
|---|---|---|
| Headless suite | `crystal spec spec/widgets` + the rest | All logic, layout, disposition, and pixel behavior the TestRenderer models — including text inking, compositor snapping, and blit arithmetic parity with SFML (the rounding algebra is spec'd in `spec/rendering/pixel_snap_spec.cr`). Its pixel writes are CrSFMLBackend's: every shape and text blends (SFML's BlendAlpha, rounded to nearest, each covered pixel once), clear / clear_region / blit / copy_within replace, a layer composites at its sprite alpha `(opacity * 255).to_u8` (`spec/testing/test_render_backend_blend_spec.cr`); `set_pixel` / `set_pixels` stay a spec's own replacing plant, and Multiply composites as Normal - the named divergences (the class comment). |
| cv-coherency | `tools/cv-coherency.sh`, CI's "Cache-coherency gate" step (`.github/workflows/ci.yml`) | Cached-vs-oracle coherency of every layer on every pass, headless (the oracle - a fresh painter's-algorithm render, `render_layer_immediate` - is the ground truth: a failure names the layer and pixels where the buffer is stale), under `-Dcache_validation -Dverify_bounds` — the verify_bounds asserts (buffer-origin whole+fitting, sticky position invariants) and the sibling no-overlap RE-LAYOUT check (warn + `Widget::Counters.sibling_overlap_warnings`, self-tested by `spec/rendering/sibling_overlap_guard_spec.cr`) are ACTIVE only here, so this run is load-bearing, not optional. Blind spots: uniform buffer-origin drift (cache and reference share the origin); clock reads that disagree within one frame (a spec build's clock is held - `src/core/clock.cr` - so the paint and the oracle read one moment where production spreads its reads); a WindowRenderer run with `CacheValidation` enabled outside a spec races a clock-driven paint (the parity sweep and core's embrace_main enable it on a running clock) |
| Spec clock tripwire | always on: `spec/tools/spec_clock_spec.cr` (fast suite; the rule `tools/spec_clock.cr`) | That no spec code reads the real clock: every spec, the testing library whole (src/testing) and every spec/, src/testing or tools/ file a spec requires, read with ci_coverage's reader. A clock token - Time, Crystal::System::Time, Benchmark, Process.times, a File / FileUtils touch with no time, the library clock (any path whose last name is `Clock` - any namespace, alias or include: only `now` / `advance`; its one owner is `src/core/clock.cr`, which holds it for the whole process of a spec build - a hold, a release and a reopen of it refuse), a C function (LibC or an own `lib`: only ones known to read no clock), and sleep / elapsed / any `*timeout*` on any receiver - stands only as a judged call's receiver; anywhere else (a value, an argument, a type, an alias) it refuses. Two rules pass one: the real clock's definition (in `def Time.instant`, its read of `Crystal::System::Time.instant`) and a fixed date (`Time.utc(2001, 1, 1)`). A macro value passes only when it provably makes no token; a token word the parser does not read (a passed-over block, a macro definition) and an unresolvable require refuse. Blind spots: child processes, filesystem timestamps, and production code specs call - the library (src/: it reads time behind `CrymbleUI::Clock`) and its apps (examples/, tutorials/) |
| Stalled clock | `crystal spec -Dstalled_clock -- --tag '~slow'` (by hand; `src/testing/stalled_clock.cr`) | That no spec's verdict depends on how much real time passed between two of its lines: every read of the real clock (`Time.instant`: the library's clock when nothing holds it; the tripwire keeps spec files from reading it themselves) finds 10 s more passed since the read before - more than any interval the library times or budget a spec could set, as load can make happen between any two lines. A spec that reads the real clock for its verdict goes red. Blind spots: it models TOO MUCH time between reads, never too little (two equal reads, a strict `>` between them); a ratio of two elapsed times (each gets the same stall); the runtime's own clock (sleep, select timeouts) is left alone. Core's spec_helper loads it too (`crymble-ui/testing/stalled_clock`): both its groups run so by hand |
| SFML parity sweep | `tools/sfml-parity.sh` | The axioms headless cannot model: real FBO orientation, GL scissor, glyph atlas, full-stack compositing — 3 configs × scroll patterns (and two zoom cycles: a stale atlas or layer that cv's re-render shares, seen only against the baseline) with per-phase non-vacuity counters, sticky GAP (black-pixel) + GARBLE (content-color) probes; a 4th config reads the window composite itself (composite order, drop highlight, scrolled layer space: the window's back buffer and `capture_composited_frame`; the composite order and scrolled layer space scenes are shared scenes - `src/testing/parity_scene.cr`: steps of acts, premises read from the widgets, probes from the laid-out tree - which their twins (`spec/rendering/composite_order_spec.cr`, `scrolled_layer_space_spec.cr`) run headless at the sweep's geometry and pace, skipping each act in turn to show none is vacuous; a failure there that the twin does not share is a real divergence); around the run, `CrSFMLBackend#copy_within`'s scratch (its growth, two sizes in a frame, after a dispose, a second window's layer). Timers alone drive it through `SFMLRenderer#run`, so idle timers that stop firing show as no verdict (timeout, exit 2). CAVEAT: the two proven historical fault classes (blit_region recenter, buffer-origin drift) manifest as a DETERMINISTIC GLX crash on the current driver, so exit 2 ("no verdict") must be investigated as a possible regression, never waved through |
| GPU ledger parity | `spec/autotest/ledger_parity_autotest.cr` — build, then `DISPLAY=:1 timeout 60 <bin>` (exit 0 GREEN) | That SFML and the headless measuring renderer hand the GPU the same submissions and make and release the same surfaces, frame for frame, through `start` + `tick` on the real window; and that a dispose cycle's native textures are destroyed at the frame's end (SF::RenderTexture made minus destroyed back to its level: the ledger counts a release where dispose hands the texture to the reaper, so only this sees a reaper that frees nothing). Blind spots: text (headless metrics differ), a frame that raises (the drain after a failed frame), a zoom or a scroll's drops (headless: the surface census and `backend_release_on_drop_spec`) |
| Clip containment | `tools/clip-containment-probe.cr` — build, then `DISPLAY=:0 ./bin/clip-containment-probe` (exit 0 GREEN, 1 RED, 2 no verdict) | That a clip pushed on a `CrSFMLBackend` governs every later draw on it until popped, INCLUDING the first draw after a render-target re-activation. Each interlude is a real `layer_renderer.cr` sequence (construct another backend, push/pop a clip on another backend, `display()` mid-clip), plus nested-intersection, disjoint-clips-draw-nothing, cold `draw_text`, glyph-atlas growth, `clear()` under a clip, a SPRITE BLIT under a clip (case M), the over-clipping controls (a fitting draw must be byte-identical to unclipped, tolerance 0) and the scissor factor round trip. No headless spec can see ANY of it — `TestRenderBackend` clips in software with no GL context — which is why a green suite coexisted with the field report. Blind spots: bare `RenderTexture` only (says nothing about the RenderWindow target or the compositor; a sprite blit under a clip IS covered, by case M); one driver, one context, SFML-version dependent; exact colour compare, so a sub-pixel escape is invisible; and it is NOT run by CI (no display) — run it beside `tools/sfml-parity.sh`. The CI-visible half is tripwires (f), (g) and (h) in `spec/rendering/instrument_tripwires_spec.cr` |
| Clipboard round trip | `tools/clipboard-roundtrip-probe.cr` — `serve` / `read`, commands in its header | That non-ASCII survives the OS clipboard in BOTH directions across a real process boundary. No spec can prove it: `Testing::TestClipboard` stores a Crystal String verbatim, so it round-trips non-ASCII whether or not the real path does. NOTE `serve` must pump a window's events — SFML answers SelectionRequest only from its event loop, so a windowless owner takes the selection and never answers. Blind spots: payloads large enough to trigger INCR, Wayland, and target-atom negotiation (it compares bytes only) |
| Multi-line text metrics | `tools/multiline-probe.cr` — build, then `./bin/multiline-probe` from the repo root (exit 0 GREEN, 1 RED, 2 no verdict) | The four production text facts headless cannot model, because `TestFont` has no glyphs and reports `reference_height == size`: that `measure_text(...).width` for a multi-line string is the WIDEST line; that its height is line_spacing x line_count with a single line byte-identical; that `reference_height` (a line's INK extent) genuinely DIFFERS from the line SLOT — headlessly they are equal, so block-geometry arithmetic that confuses the two is green in the suite and wrong on screen; and each line's own `local_bounds.left` versus the BLOCK's, which is the caret's drift from its glyphs when a block is drawn with one `draw_text` but the caret is placed from a per-line measurement. Blind spots: one font at three sizes, and metrics only — it says nothing about where ink actually lands |
| x87 tripwire | always on (x86_64): `LayerRenderer#start_frame_checks`; in specs `src/testing/x87_spec_hooks.cr` | That a frame started with an EMPTY x87 FPU stack, as the ABI promises - a non-empty one is a miscompile (an LLVM tail jump leaving part of a returned struct on the x87 stack; seen at -O1 and `--release`), never app state. It names the fault, not the culprit: the leak happened somewhere since the previous frame start, on the GUI thread. A fault is reset, recovered from, written as one `[X87_FAULT]` STDERR line and reported once per renderer (kind `Defect`); in a spec run it fails its frame, and a fault nobody answered fails the next example. `spec/platform/x87_guard_spec.cr` is its self-test, and its slow example builds the real repro (`spec/fixtures/x87_tailcall_repro.cr`) at -O1 and `--release`. Blind spots: other threads, a leak of 8+ slots inside one frame (damage bounded to that frame, not prevented), and any code shape that has not run yet - see GRACEFUL_DEGRADATION.md, "The x87 tripwire" |
| x87 tail-jump scan | `bin/crymble-x87-scan <binary> <its .ll>` on the IR of the shipping build (`--emit llvm-ir` on that same call); `--control` on the repro, `--self-test` on the fixtures (exit 0 clean or not applicable, 1 hits, 2 blind) | That the binary has no `tail call` whose result reaches `ret` only through extractvalue, insertvalue, bitcast or a phi on the way (a forwarding or ret block), while the callee returns 3 or more FP scalars and a different type than the caller: the shape LLVM turns into a jump that leaves the surplus on the x87 stack. It reads the IR of exactly that build (direct and indirect calls alike: the call site carries the type), which Crystal prints after compile_to_object has run the codegen pipeline on the same module: post-CodeGenPrepare, so a ret CodeGenPrepare duplicated is already in place, and the rule also follows the shapes CodeGenPrepare starts from, so it does not rest on that alone; the .ll must be no newer than the binary and at most 10 minutes older. Guards against a false green: a floor (more than 1000 functions and tail calls, `--min N` for a small program) and the positive control (`spec/fixtures/x87_tailcall_repro.cr` built the same way must hit). `spec/tools/x87_scan_spec.cr` is its self-test. CI scans a release showcase; the release workflows scan every shipped binary before upload. Tail position is the call's block ending in that ret, or in an unconditional branch leading, through forwarding blocks that hold only phi and br, to a ret block (where CodeGenPrepare duplicates the ret): a path through a conditional branch or a computing block is no tail call (a release showcase has one such false shape). A tail call whose callee or type it cannot read or size (a constant-expression callee, an array past 2^31 leaves) makes the verdict blind (exit 2), never clean; types are counted arithmetically, so a huge array costs nothing. Blind spots: a leak that is not a tail jump, a tail position the backend creates beyond those block shapes, and 32-bit x86 (exit 2: every float returns on x87 there) |
| sizeof-fold guard | always on, at compile time: `src/platform/sizeof_fold_guard.cr` (required by `crymble-ui.cr`; core's spec_helper requires it for its data program) | That no instance variable of ours reaches, by value (union members, Tuple / NamedTuple elements, StaticArray, any struct's ivars), a module with a value includer or an abstract struct with a subclass - the types whose size the compiler may fix before the program is complete (crystal-lang/crystal PR #17609): a `dup` then copies short and loses its tail, silently. A hit fails the build, naming each type#ivar, the reach and an includer; the remedy is class includers / an abstract class. Checked at `macro finished`, so the program's generic instances are seen (not one only a later `macro finished` hook creates); "ours" is any type with a method outside the stdlib directory (or none). `spec/platform/sizeof_fold_guard_spec.cr` is its self-test (a planted program must fail naming every reach; the controls must build). Remove once #17609 ships in every compiler shard.yml allows |

## Reading an x87 fault

`[X87_FAULT] x87 stack not empty: 2 slots (status 0x3000, tag 0x0fff) ...` (or "overflowed", when a push hit a
full stack: the count then says nothing, the stack holds 8). The status word's bits 11-13 are TOP (a leak of n
slots leaves it at (8 - n) mod 8), bit 6 is SF (a stack fault), bit 9 is C1; the tag word has 2 bits per
register, 0b11 empty. The line, and the details an app shows for a `Defect` report, name the Crystal and LLVM
versions, the target and whether the build was `--release`.

The guard cannot say WHICH function leaked. To find it:
1. Re-run the SAME release build (same compiler, same flags, same source) with `--emit llvm-ir`, and scan that IR:
   `bin/crymble-x87-scan <binary> <its .ll>` names every caller with a tail jump into an x87-returning function
   (exit 1). A shipped binary cannot be scanned after the fact: the IR is gone. A clean scan (exit 0) of a build
   that faults means the scan's rule missed a shape: run `--control` on the repro with the same compiler, and
   reduce the culprit into a fixture under spec/fixtures/x87_scan/.
2. Or rebuild in debug and compare: a debug build does not make the tail jump, so a fault that goes away there is
   the miscompile, not the app.

The values computed between the leak and the reset are not trusted (the frame was reset and repainted from clean
caches; a value the app stored in between stays wrong). Specs run in debug for this reason (CLAUDE.md).

The headless text model claims LINE STRUCTURE as of the multi-line work: `TestFont#measure_text`
reports the widest line and `TestFont.line_step(size) * line_count`, and `TestRenderBackend#draw_text`
resets x and advances y by that same slot per `\n`. The slot is published by the font and consumed by
the backend precisely so the two cannot disagree about where line k sits — a divergence there is
invisible to every example that uses both. What it does NOT model: absolute line spacing (no real
font, so the slot is the em size rather than SFML's `get_line_spacing`) and the ink-versus-slot
difference (`reference_height` defaults to the em size headlessly). Both are why the probe above
exists; a block-geometry claim that rests on either must be measured there, not asserted in a spec.

Perf attribution is counted, never timed: the scorecard (`tools/scorecard.sh`) and the counter specs
(`grow_resize_perf_spec`, `matrix_damage_resize_spec`, `repaint_scaling_perf_spec`).

Reusable capture tooling for NEW hunts lives in `src/testing/layer_capture.cr` (per-layer/region
capture, the sticky-inclusive software window compositor, PNG dumps, black-pixel + tolerance
signatures) — extracted from the retired harnesses; build on it instead of re-copying.

For GPU-memory hunts, `src/testing/surface_leaks.cr` answers "did this interaction leak a surface?"
Scope the question with `TestRenderBackend.census_start` / `census_take`, then ask
`SurfaceLeaks.stranded(root, renderer, created)` for the censused surfaces that are undisposed AND
unreachable from the live tree. Ask it that way rather than bounding the number of live surfaces:
the live generation is legitimately undisposed and scales with how much is on screen, so a
count-based bound is either slack or wrong, while an unreachable surface is unambiguously lost
(under SFML the payload is a driver texture the collector cannot see). `spec/core/unreachable_backend_census_spec.cr`
is both its self-test and the worked example. Beside it, the surface census (`src/rendering/surface_census.cr`,
armed around every spec example) flags any surface that no live holder holds (a registered layer, a renderer's
window, the copy_within scratch, the example's own fixtures) and that is not released: the spec hooks print `[surfaces] stray surfaces: N` at exit and `tools/parallel-spec.sh`
fails a run on any.

# Past SFML incidents (symptom → fix → guard)

Grep fodder: each retired debugging harness's institutional memory. "Guard" = what goes red today
if the fix regresses.

| Symptom | Fix | Guard today |
|---|---|---|
| Scroll past cache extent → cells snap to row-0 content (blit_region FBO Y-flip put the recenter overlap at the wrong dest; ~48% corruption) | 7e79842 (recenter copy → full blit) | `spec/rendering/instrument_tripwires_spec.cr` (containment: production must never regain a blit_region caller); `virtual_matrix_blit_shift_spec`; parity sweep (crash-class on current driver) |
| Small scroll down+up leaves garbling (stale background restore through viewport-cache recenter) | 3ee048f | `scroll_view_buffer_recenter_spec`; sweep CONFIG C sub-recenter |
| ScrollView content floats outside panel during resize-expand | 685adef | `window_panel_resize_content_bounds_spec`, `window_panel_scrollview_resize_spec` |
| Ruler row ~39 garbled across sticky+content after deep vscroll (compound/sticky positioning cluster) | b25fe3e, ef5a3de, 027571c | `tutorial22_bugs_spec`, `virtual_matrix_sticky_ghosting_spec`, `virtual_matrix_black_rows_spec`, cv-coherency; sweep deep-scroll GARBLE probe |
| Overlapping panels: drag-reveal ghost / scrollbar bleed-through / thumb frozen during resize | 685adef + 3ee048f | `panel_drag_reveal_ghost_spec` (a ScrollView in each panel: the dragged one's follows, the back one's shows in the strip), `window_panel_scrollview_zindex_spec`, `scrollbar_damage_spec` (the thumb through a height resize drag, against a fresh build), `panel_drag_live_rendering_spec` |
| Slow resize stops mid-drag (Content skip-path reset bounds to (0,0)) | 685adef (`Content#can_skip_layout? → false`) | `window_panel_resize_skip_path_spec` (NEW) |
| Horizontal sticky-scroll round-trip leaves black unrendered bands (buffer_origin drift) | 3e5904f (origin whole+fitting by construction) | `-Dverify_bounds` asserts via cv-coherency; sweep CONFIG B hops + black-pixel probe |
| Vertical compound+sticky scroll: wrong data snaps in / blank rows on return | 3e5904f, 7e79842, b25fe3e, 899046d | cv-coherency; `virtual_matrix_fractional_bounds_spec`; sweep pure-V multi-recenter |
| "Watery"/greyish button text after zoom (text-position rounding + headless truncation hid it) | 20a683b; structurally d2c1bcc; instrument parity 2de7f7e | `button_zoom_pixel_spec`, `composite_snap_spec`, `headless_text_snap_spec` |
| Garbled text on 2nd zoom cycle (stale SF::Font glyph atlas in a zoom-keyed cache) | 4a7b4a5 (cache deleted) | `instrument_tripwires_spec` guard (d) — cause-level; the atlas class is headless-invisible by nature; on SFML the sweep's `zoom_cycles` (the frame after two cycles against its baseline) |
| VirtualMatrix corruption after 2 zoom cycles (reconciled layer kept stale owner; zoom baseline lost on rebuild) | 4a7b4a5 | `reconcile_layer_registry_spec`, `virtual_matrix_zoom_spec`, `virtual_matrix_zoom_reconcile_spec`; sweep `zoom_cycles` (CONFIG A, a VirtualMatrix) |
| Memory grows for the whole session: closed panels and matrix cells never free their GPU surfaces (160 RenderTextures stranded per open/close cycle of 16 panels; "release" had become a no-op) | d8bdd09 (real release, per-frame reaper; v1.0.9), ddd58e7 (the background `mark_needs_layout` drops) | `spec/core/layer_hosted_backend_release_spec.cr`, `spec/rendering/disposed_backend_contract_spec.cr`; SFML witness `spec/autotest/ledger_parity_autotest.cr`'s dispose cycle (native textures made minus destroyed - RSS is NOT the oracle on this driver) |

## Compiler defects: one checker each

A workaround for a compiler defect that can corrupt silently gets a checker that finds the defect's pattern
anywhere, so a new instance fails the build or the run instead of corrupting memory or floats. Two exist: the x87
tripwire + tail-jump scan (an LLVM tail jump leaving values on the x87 stack) and the sizeof-fold guard (#17609). The
other compiler-related workarounds in crymbleui and core fail loudly by themselves and need none: the assert macro's
`if {{invariant}} else` (#13209: compile-time narrowing - a wrong form narrows nothing, the compile says so), the
Windows GUI subsystem (#13058: a visible console), core's Hash restriction (a design choice, PR #8893's comment),
core's Persistency aliases (embrace.cr, persistency.cr: 1.19 / 1.20 lookup - a regression fails the compile), core's eager
palette init (#17212, lazy
constant init on a thread with no scheduler: a crash on Crystal 1.20 / 1.21, which shard.yml still allows), core's
double parentheses and tuple dereferencing (1.4-era quirks: compile errors if they return). The render loop's
pinned thread is runtime design, not a compiler defect (docs/ARCHITECTURE.md; spec/core/gui_thread_spec.cr).
