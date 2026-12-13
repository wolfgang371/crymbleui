# Testing a CrymbleUI app: by widget id, the way a use case reads

A use-case spec should read like the use case: open a file, right-click a row, choose Rename,
type the new name, see it in the status bar. It should not know pixels, coordinates, SFML enums,
object ids or an app's internals. `CrymbleUI::Testing::Driver` (`src/testing/driver.cr`) is the tool
for that; this page is its philosophy and its reference.

```crystal
require "crymble-ui/testing/driver"

ui = CrymbleUI::Testing::Driver.new(MyApp.new)
ui.click "menu_file"
ui.click "menu_load"
ui.within(ui.only("load_dialog_")) { ui.open_file "dirbrowser", "examples/demo.emb" }
ui.right_click "field_sales_region"
ui.click "ctx_rename"
ui.type "renamer_name", "Area"
ui.press "Enter"
ui.text("statusbar").should contain "Renamed"
```

A worked example to start from: tutorial 29 - a small app (`tutorials/tutorial-29.cr`) and its spec
(`spec/tutorials/tutorial_29_spec.cr`). The spec requires the app's own file; its run line is guarded
with `{% unless @top_level.has_constant?("Spec") %}` (`require "spec"` defines `Spec`), so requiring
it opens no window.

## The rules

1. **Act on logical ids.** A widget a user acts on carries a stable id. A spec names that id, never
   a position.
2. **Ids are handles, never content.** An id is never rendered and never derived from user-visible
   text (a label, a name, hover text): a rename would change the handle, and widget ids also drive
   reconciliation across rebuilds. Derive ids from identities that survive a rename.
3. **Never pixels, never internals as a proxy.** Assert what the user can see through the Driver's
   reads - text, enabled, checked, present, focus - not an adapter's fields or a model.
4. **A flow the Driver cannot reach is a harness gap** to fix here, not a reason to test lower.

## Trigger semantics

An act runs what real input runs AROUND a handler, in `App#handle_mouse_down`'s order, and skips only
finding the widget by position:

1. close the popups a click at the widget's centre would close (`App#dismiss_popups`) - for
   `drag_cell`, at the cell it presses;
2. give the widget the keyboard when a press would (`App#focus_on_press`: `takes_focus_on_click?` - a TextInput, a
   Button or Checkbox unless `focus_on_click = false` - and no reveal, as a press reveals nothing); an act that PUTS
   the keyboard (`type(id)`, `press(on:)`, a cell act) focuses there instead, with a reveal (a programmatic focus);
3. close open menus unless the widget is inside an overlay surface (`App#dismiss_menus`);
4. bring the containing panel to front - which hands it the keyboard unless the keyboard is already
   inside (step 2 put it there for a focusable widget);
5. call the handler (`trigger_click`, `trigger_right_click`, `DragManager#drag_onto`, typing);
6. settle - render until nothing changes (a requested rebuild is applied by the first frame).

`focus_cell` reveals a cell through the same act (the grid revealed in its views, the cell in the grid), so the
grid's panel comes to the front too.

**Acts and reads.** Only an act (click, drag, hover, type, press, wheel, a cell act) changes or reveals what the
screen shows. A read (`text`, `enabled?`, `checked?`, `cursor`, `cell_text`, `can_drop?`, `focused_id`) changes
nothing and reveals nothing: it answers for the screen as it is - a frame the app requested is not drawn by a read
(`settle` first), a widget a collapsed section hides drags nothing, a cell out of view is not read.

The Driver's lookup covers what a user can see: the window's tree, then its overlays (popups,
context menus). The app's own lookups (`App#find`, `Widget#find_by_id`, `find_all`) stay tree-only on
purpose: menus close each other through `find_all`, and seeing into popups would change that.

### What the trigger semantics leave out

Where each of these is covered instead:

| Not covered by the Driver | Owned by |
|---|---|
| hit-testing and occlusion - a button under a modal popup still fires by trigger, and a popup whose area contains the clicked widget stays open | `spec/ui/popup_event_blocking_spec.cr` |
| drag thresholds and hover feedback during a drag | `spec/core/drag_drop_spec.cr` |
| point spaces (a widget inside a scroll view) | `spec/input/event_point_space_spec.cr` |
| the WindowPanel title-bar right-click (`on_title_bar_right_click_handler`, gated on the title bar's area) | no spec yet - a known gap |

Three acts go by position. `hover(id)` does, because the hover path is position-based: it raises when
something else sits on the widget's centre. `click_cell` and `drag_cell` do, because a grid acts on
the cell under the mouse: see Grids below.

## Reference

**Lookup.** `find(id)` - raises, naming the ids that look like the missing one. `present?(id)`.
`only(prefix)` - the one widget whose id starts with `prefix` and has no ancestor that also does
(a dialog by its kind, not the fields inside it). `within(id or widget) { ... }` - scope every lookup
to a subtree.

**Acts** (each settles; none returns a value):

| Act | Notes |
|---|---|
| `click(id)` | raises when the widget is disabled - present but refusing, and for a widget inside a grid (the grid takes every press: `click_cell`) - the grid itself is clicked |
| an act whose handler raises | raises - a spec never passes over a failed assert inside a handler. A REFUSAL the app reports (real input hands it to `on_event_exception`; embrace shows it in the status bar) is asserted with `expect_reported(message) { ... }`: inside it the Driver reports as real input does, and every exception must match. Covers `press` and `keys` too, frames included (a report there aborts the remaining events). The Driver's own refusals (`Driver::Refusal`, an `ArgumentError`) always raise |
| `right_click(id)` | raises when no handler sits at or above the widget |
| `drag(id, onto: id)` | the Draggable and the DropTarget at or ABOVE each id, as real input finds a draggable from the widget under the mouse; the drop lands at the target's centre; raises with the reason when refused ("\"shut\" is not shown") |
| `can_drop?(id, onto: id)` | whether that drag would land - for asserting a refusal |
| `type(id, text)` | raises unless the widget can take focus (a disabled one never takes the keyboard: "is disabled"), and for a widget inside a grid (the grid keeps the focus and hands keys to its cursor cell: `focus_cell`); focuses it, then types as SFML delivers typing |
| `type(text)` | to whatever holds the keyboard - where the app put it (a click, a dialog opening), never the Driver; raises when nothing holds it, or when its holder is disabled (it hears nothing). `type(id, text)`, `press(on:)` and `focus_cell` PUT the keyboard there: for a spec about that widget. A spec about where the app leaves the keyboard - "click the cell, type" - clicks (`click`, `click_cell`), then `type(text)` |
| `press(chord, on: id?)` | `"Enter"`, `"Escape"`, `"Ctrl+S"`, `"Ctrl+Shift+Z"`; `on:` focuses first, refused as for `type`; without it, to whatever holds the keyboard |
| `keys(events)` | raw events built with `Testing::Keys`, when `type`/`press` cannot say it |
| `hover(id)` | the app's real hover path at the widget's centre |
| `press_title(panel_id)` | a real press and release on a WindowPanel's title bar: the panel comes to the front and takes the keyboard. The point is a spot of the bar clear of the resize bands and both buttons where the press reaches the bar. Two presses are two presses, never the double-click that maximizes it (the clock steps before each press: see below); `double_click_title(panel_id)` is that double-click (raises when the panel did not toggle). Raises when the whole bar is covered |
| `close_panel(panel_id)` | a real press on a WindowPanel's close button; raises when it is covered or the panel is not closeable |
| `advance(seconds)` | moves `CrymbleUI::Clock` (in a spec build held at one instant from the first read on, every example starting there; outside one, held from the first advance or press on: real time does not move it) and runs the app's timers that come due - including those its `on_start` started, which the first frame runs. The double-click checks read the same clock; a spec moves it only by `Clock.advance` (or this) |

`press` takes SFML's key names (`SF::Keyboard::Key`): `Enter`, `Escape`, `Tab`, `Space`,
`Backspace`, `Delete`, `Insert`, `Home`, `End`, `PageUp`, `PageDown`, `Left`, `Right`, `Up`, `Down`,
`A`-`Z`, `Num0`-`Num9`, `F1`-`F15`. An unknown name raises (`"Esc"` is not one).

**Grids and file browsers** (VirtualMatrix): `focus_cell(matrix_id, row, col)` focuses the matrix
on a cell and brings it into view - an off-screen cell has no widget until the matrix materializes
it; `focus_cell` and every click on a cell raise on a disabled matrix (it never takes the keyboard nor acts), as
`click` does - reads (`cell_text`) and right-clicks do not, on the cells the grid shows (a disabled or hidden grid
brings no cell into view: one out of view raises, naming why). `cell_text(matrix_id, row, col)` is what the cell DISPLAYS, not the stored value (a stored 42.0
may display as "42") - a cell the matrix shows now: it moves nothing, and raises for a cell out of view
(`focus_cell` brings one in). `select_file(matrix_id, name)` and
`open_file(matrix_id, name)` click a DirBrowser row once or twice, by file name, as `click_cell` does; a path
`"sub/x.emb"` opens each directory on the way. The browser acts on a second click whenever it comes, so
`open_file`'s second click is a double-click as a user's, accepted whether the grid counts it or not.
`cursor(matrix_id)` reads the cursor cell and moves nothing.

**Separate acts are separate in time.** Before each press of its own - `click`, `press_title`, `close_panel`,
`click_cell`, `right_click_cell`, `drag_cell` - the Driver moves `CrymbleUI::Clock` past the double-click time (the
largest of the library's: WindowPanel's, TextInput's and a grid's default; a grid's own `double_click_interval` when
larger), so no two acts make a double-click by how fast a spec ran. Only `double_click_title` and
`double_click_cell` press twice within it. In a spec build the clock is held from its first read on, every example starting at one instant;
outside one, from the first press on. Each such press counts as
time passing for timers too: one due within the step (a 500 ms debounce after 301 ms of presses) fires at the next
`advance` - a spec counting on a timer NOT having fired advances less, or presses none in between.

`click_cell(matrix_id, row, col)` clicks one cell as the mouse does. It brings the cell into view, then
presses and releases through the grid's own handlers with frames between. The release over the grid
then clicks the cell's widget, so a checkbox cell toggles. Its limits:
- A merged cell is clicked by its top-left.
- A second click on the same cell is a second click, never a double-click; `double_click_cell(matrix_id, row, col)`
  is that double-click (it activates the cell, and raises when the grid would not count the second press - a
  double-click time of 0; a rebuild between them keeps the first click, as for a user).

`right_click_cell(matrix_id, row, col)` right-clicks one cell the same way: the grid puts its cursor there and
hands the press to the right-click handler at or above it (a host's cell menu), at the press point in window
space. No click follows a right release, and a right press is never a double-click. Its limits are
`click_cell`'s.

`drag_cell(matrix_id, row, col, onto: {matrix_id, row, col})` drags one cell onto another, in the
same grid or another one, as the mouse does. It presses the source cell through the matrix's own
`on_mouse_down`, lets frames run, and drops at the target cell's centre (for a merged cell, the
centre of its top-left part) with `DragManager#drag_onto`. Each cell is named by its top-left (a merge is one cell). Only the source
is brought into view: a real drag never moves the target's cursor, so the target must already be on
screen. It raises (`Driver::Refusal`) for what real input would not turn into this drag, naming why:
- a cell covered at its centre: the press must hit the grid, and the drop must reach it the way a
  moving drag finds its target - where a click there would land, so any panel in front covers it.
  Also a cell under a sticky band that takes the drop;
- a target not on screen;
- an empty source;
- the target refusing the drop.

A press that does not become a drag is released as App releases it: its pending drag is cancelled, then
`on_mouse_up` - never a click, so a refused act triggers no cell.
Two refusals are limits of this act, not app behaviour:

- **The same cell as source and target.** A user can drag out of a cell and back; this act has one
  point per cell, so a press and release that close is a click.

**Reads.** `text(id)` - a Text's text, a Button's or a Checkbox's label, a TextInput's value, a StatusBar's text, a combo box's shown value (the string its closed box paints at its width, without the "»": a ComboBox's selected value, a MultiComboBox's summary as fitted);
any other widget answers its Text descendants' texts joined with a space, in tree order.
`enabled?(id)`, `checked?(id)` (Checkbox, MenuItem), `focused_id`.

## Lower-level tools

`TestRenderer` (`src/testing/test_renderer.cr`) renders headlessly and simulates the mouse by
coordinates - the tool for the coordinate specs above. Its `mouse_down`/`mouse_move`/`mouse_up` go
through `MouseDispatch`, the path the window loop (WindowRenderer) takes: a press focuses what it hits, and a
move drags while a button is down and hovers otherwise. `TestRenderer#deliver` hands keyboard and
mouse events over in the batches the run loop forms (`EventBatch`), one frame per batch: the path for
anything that depends on how QUEUED input interleaves with frames - a click and the typing after it
arriving together, a script typing. Build the events with `Testing::Keys` (`typed`, `click_at`,
`press_at`, `move_to`, ...). `TestRenderer#key_down` renders after every key and so cannot show a
batch. The Driver's acts are not affected: they trigger handlers by id, not through this path.

A spec build's clock needs no hook: `CrymbleUI::Clock` is held at one instant (`Clock::SPEC_EPOCH`) whenever the spec
runner is compiled in, whatever loads first, and every example starts there again - time in a spec passes only by
`Clock.advance`, so no verdict depends on how much real time passed between two lines, not even at load or in a hook.
So a program that loads Spec is a spec program, without exception: it runs examples, and its time moves only when an
example moves it. A program that runs on its own - an autotest, a tool, a fixture that is no spec - must not load
Spec (no `require "spec"`, no spec_helper): its clock would never move, and its timers would never fire.
An app's spec_helper requires crymble-ui's three shared spec hooks, as crymble-ui's and core's do:
`crymble-ui/testing/x87_spec_hooks` (an example that leaves an unanswered x87 fault fails the run),
`crymble-ui/testing/surface_census_spec_hooks` (every surface an example makes is held or released) and
`crymble-ui/testing/app_release_spec_hooks` (every app a TestRenderer rendered - the Driver's too - is released before
the next example, the way a rebuild releases a discarded tree: kept, its widgets stay dependents of the global zoom
and theme Sources and its layers registered, and the suite's memory grows with every app it builds). The release hook
registers its before_each where it is required: above a before_each that clears the layer registry.
It requires `crymble-ui/testing/stalled_clock` too (`-Dstalled_clock`: every real-clock read finds 10 s passed, a
run by hand that turns a verdict on real time red; nothing without the flag), and its own spec code is held to the
spec clock tripwire: `SpecClock.findings_in(its root)` (tools/spec_clock.cr), and the files only its specs compile
(`SpecClock.reached` from its specs minus from its shard.yml targets) all among those it reads - core's
spec/spec_clock_spec.cr. An app, and its
renderer, must not outlive its example. A release that raises fails ONE example - the next one, whose before_each
ran it ("releasing the previous example's app: ..."): the apps leave the list before they are released, every app
and every step of each is released, and the first failure is raised after. It cannot be reported on the example that
rendered the app: Crystal's runner reports a raise from a before_each or the example only (an after_each runs in the
example's `ensure`, an around_each wraps it - a raise from either escapes the report).

A spec that runs its own binary again - a child example started with `-e`, under setarch or callgrind, or a copy of
the image - starts `CrymbleUI::Testing.own_executable` (`src/testing/own_executable.cr`), never a path:
`crystal spec` writes every spec binary to one shared path (the snap's pinned cache, or `~/.cache/crystal`) and
deletes it when its run ends, so another run on the machine deletes or replaces the file under a running spec. On
Linux the helper names the process's own open image (`/proc/<pid>/fd/<n>`, opened from `/proc/self/exe` as the
program starts - under valgrind too, where `/proc/<pid>/exe` is valgrind's tool), which a child runs whatever became
of the file; elsewhere the path it was started from (a running Windows exe cannot be deleted or renamed over). The
tripwire in `spec/testing/own_executable_spec.cr` keeps spec code (spec/, src/testing/, tools/) from naming its
executable any other way.

## Which CI job runs a spec

The fast run (`crystal spec -- --tag '~slow'`, Linux and Windows) leaves out every example tagged `slow`; the
cache-coherency gate runs its list of files under `-Dcache_validation -Dverify_bounds`, slow examples included; a few
files run whole in steps of their own (.github/workflows/ci.yml). So an example's job follows from three things: its
tags, those commands, and the `flag?()` branches around it - and a combination no job takes runs nowhere while every
suite stays green. `spec/tools/ci_coverage_spec.cr` (tools/ci_coverage.cr) reads all three, the jobs from ci.yml
itself, and fails naming each example or flag arm no job compiles and selects. When it names one: put the file on the
job's list, run it in a step, drop a tag that no longer measures cost, or delete the branch no build needs.
It refuses what it cannot read (a CI command of another shape, a condition term it cannot judge) rather than guess.
Its reach is "compiled and selected": an example that calls `pending!` at run time on every runner is beyond it.
An arm for a platform no runner builds (macOS, which is not supported) is a hole like any other: test a platform's
behaviour as a value every runner passes (as `Shortcut::MAC` is), not behind a target flag.

## Running CI's steps locally: tools/gate-plan.sh

`tools/gate-plan.sh` (tools/gate_plan.cr) runs the gate steps of .github/workflows/ci.yml exactly as ci.yml writes
them, read through the same reader as the coverage check above. tools/cv-coherency.sh and tools/export-spec.sh read
their commands through it. One copy is left elsewhere, by the owner's decision (plan D4 (a): `--controls` stays outside
the tool): `tools/scorecard.sh --controls` runs the plant spec's command (`crystal spec -Dscorecard_plant_noop
spec/testing/scorecard_plants_spec.cr`) itself - an open backlog item.

`--list` prints every step: GATE (runs here), SETUP (CI's machine), REPLACED (the Linux job's scorecard runs as the
by-hand `scorecard-parity` job writes it, under callgrind - the one replacement, declared), BY-HAND (a job whose `if:`
holds `github.event_name == 'workflow_dispatch'`), OTHER-PLATFORM (the Windows job), and PRIVATE-TREE (the release-tree
run, where tools/export-spec.sh - export-ignored - is missing: listed, never run). A step of an unknown shape, any
other job condition, a matrix, or a second gate step in the parity job makes it refuse to plan (exit 3) rather than
leave a step out or run it differently.

The memory class of a step is its measured cost: `whole-suite` (`--heavy-wrapper`) unless the latest record of the
step's own command in temp/gate-plan/costs.tsv - keyed by its text, shell and env and by `crystal --version`, so a
changed command is unmeasured again - ran green and peaked at or under `--small-cap-mb N`; then `small`
(`--light-wrapper`). N is the largest MEASURED peak a small step may have, chosen by the caller (none given: no step
is small). The record does not know whether a run found the compiler's cache warm or cold, and a cold compile peaks
higher (this repository's whole suite: about 1.55 times its warm peak), and the recorded peak is the step's largest
single process, while a step that nests a compiler holds more at once (measured on one step here: about 1.4 times).
N leaves the light wrapper's budget both: a budget of B MiB takes N at most B / (1.55 x 1.4), less a margin. An N
as large as the budget itself means a small step can exceed it: killed and red behind a wrapper that caps, the
budget silently overdrawn behind one that only reserves. A fresh clone has no record, so every step runs
whole-suite the first time. The record is keyed by the compiler too: a call whose PATH finds another `crystal` than
the run's (`CRYSTAL_STOCK=1` set for one and not the other) has no record of its own, and its note says so ("recorded
with X, this call uses Y"). A record line that cannot be read (cut short, or two run together) makes the whole record
untrusted for that run, with one line on stderr: every step runs whole-suite until the line is mended or removed.
Each step runs through the meter (tools/gate_plan/meter.cr, built into temp/gate-plan/), so its recorded peak is its
own: the largest resident set of any single process of its tree (getrusage of the meter's children: exact for every
process its parent waited for). It is not the step's total: where two large processes live at once, their sum
exceeds it. The record's time is the step's end as the meter wrote it (the tool reads no clock of its own); where the
meter wrote nothing - its wrapper ended first - the record's time and peak are both "-". The meter is built again
whenever its source differs from the copy kept beside the binary, so a meter of another output format never runs.

The wrappers are whatever the caller hands in: the tool does not know what they do. Whether a wrapper contains a
step's memory - a cap that kills the step when it exceeds it - or only reserves a share of the machine is the
wrapper's property, not the tool's; a run its wrapper killed is red like any other.

`--dry-run` prints the exact command lines; `--run` runs them one after another, each behind the wrapper of its class,
reports every red step with its exit code while running the rest (`--stop-on-failure` stops instead) and names every
listed step it did not run, with the reason; naming steps (`JOB/NAME`, as `--list` prints them) runs only those. A
second run in the same tree at once is refused (exit 75, temp/gate-plan/lock). For example, with no wrapper at all:

    tools/gate-plan.sh --run --heavy-wrapper "" --light-wrapper "" "linux/Measuring build arms (tagged slow, run anyway)"

The time limit of a step is ci.yml's own `timeout-minutes` - the step's, else its job's, else GitHub's default for a
job, 360 minutes; the release-tree run takes its whole-suite step's - times `--timeout-factor F` (default 1; a slower
machine hands in more). A step still running at its limit is killed with its whole process tree by the meter (which
is the tree's child subreaper and kills every descendant, however deep: a compiler in a systemd scope of its own, a job
in a process group of its own), reported and recorded as "timed out after N s", and the remaining steps still run.
The limit counts from the step's start: a wrapper's wait for memory before it is not in it. `--list` and `--dry-run`
show each step's limit, and mark one ci.yml does not name: "limit 21600 s (GitHub's default: ci.yml names none)" -
six hours is no hang guard; whether ci.yml gains a limit there is the owner's decision (backlog). The first real gate
through the tool (2026-12-13) showed why: a step hung for 3.5 hours.

The tool runs as a program of its own: tools/gate-plan.sh builds it into temp/gate-plan/ at every call and runs it,
never with `crystal run`. The snap's compiler runs its program under the snap's AppArmor profile, which every step
would inherit; a snap command a step starts (shards, the stock crystal) then finds each file the step opened for it
replaced by /dev/null - on 2026-12-13 the release-tree run's `shards install` hung that way, and the scorecard's
build failed with an empty log. Run mode refuses under such a profile (exit 3) and says so: the process runs under
the profile it names, steps started from it would lose their files, start it from a shell outside the snap (and,
when it was not started as the program the script builds - `crystal run` -, through tools/gate-plan.sh). A shell that
is itself under a snap's profile (a snap IDE's terminal) is refused alike: start the script outside the snap.

The exit codes: 0 every step run green; 1 a step red or not run; 2 a usage error; 3 refused (ci.yml unreadable for
the gate, or run mode under a snap's profile); 4 the tool does not build (tools/gate-plan.sh: the compiler's message,
then "gate-plan: the tool does not build" on stderr); 75 another run in this tree. A step the meter ended at its
limit exits 124 inside the run (reported as "timed out after N s"); the tool's own code is then 1.

Where it is not GitHub: a step runs with GitHub's flags for its shell - `bash -e -c TEXT` for a step with no `shell:`
(GitHub: `bash -e {0}`), `bash --noprofile --norc -eo pipefail -c TEXT` for `shell: bash` - but from `-c`, not from a
script file; in this machine's environment (no GITHUB_* variables, no CI=true, `crystal` as found on PATH); and a
job's `timeout-minutes` bounds each of its steps alone (on GitHub, their sum). The scorecard step (`scorecard-parity/Scorecard under callgrind`)
needs valgrind and the compiler whose build perf/budgets.yml's signature names (the stock one): with another compiler
its `cpu.instructions` row reads "ungated (...)" and the step is red by design.

## Mutation triage (retired)

Whether a spec goes red when the code it guards breaks was once measured by a mutation triage tool (break the
code one mutant at a time, rebuild, record which examples go red). It is retired from the tree and kept at the tag
`spec-triage-final`; its method, batches and verdicts stay in docs/plans/ (the spec-triage plan and its batch
files, which name the tool's paths as they are at the tag). To run it again, create a worktree at the tag and start from a fresh baseline in a new evidence
directory: the source has moved under every frozen verdict.

Its cheapest lint lives on in the fast suite: **every example asserts**. `spec/tools/spec_assertions_spec.cr`
(tools/spec_assertions.cr) reads the spec code with the shared reader and fails on an example whose block holds no
call that asserts - `should` / `should_not`, an `assert_*` / `expect_*` check, `fail`, a `raise` in the example, or a
spec-side helper (or local proc) that holds one, derived by name. A "does nothing" example asserts the nothing it
claims: the state that stays, the callback not called, the counter that does not move. The rule asks only whether an
assertion is there, not whether every path reaches it: an environment gate (a child-process arm, a hardware
`pending!`) is legitimate. It refuses a file it cannot read.
