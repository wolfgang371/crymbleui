require "spec"
require "../spec_helper"

# INSTRUMENT TRIPWIRES — incident-named, allowlist-updatable-with-justification.
# These are NOT correctness claims about the render pipeline; each one pins the
# textual shape of a PAST INCIDENT's fix so a regression that re-introduces the bad
# shape trips loudly in a cheap, headless spec (no GPU, no display). A legitimate
# future change may need to update an allowlist here — do so WITH a justification
# comment, never by silently loosening a pattern.
#
# (d) font-cache incident: @@font_cache stale glyph atlas (fix 4a7b4a5). No class-var
#     FONT map may reappear in the two files where a glyph-cache regression would land.
# (e) blit_region containment (fix 7e79842): production must never regain a
#     blit_region caller. RenderBackend#blit_region is gone (its partial texture_rect
#     sample of the FBO texture needed a Y-flip that mis-positioned copies): no
#     `.blit_region(` call site may exist across src/**.
# (f) clip ownership: CrSFMLBackend must express a clip as the target VIEW's scissor and
#     never issue raw GL scissor state itself. Raw glEnable/glScissor does not survive
#     SFML's own state application inside RenderTarget#draw, so the FIRST draw after any
#     render-target re-activation escaped its clip — cell text ran across its neighbours
#     into empty panel space. Two textual rules: no raw GL scissor anywhere in src/ (the
#     last raw-GL path, a dead paint context, is deleted), and `.view =` in crsfml_backend.cr
#     ONLY inside install_scissor (the view IS the clip's carrier, so setting it elsewhere
#     silently replaces the clip — install_scissor is the single door). Headless CANNOT catch this: TestRenderBackend clips in software
#     with no GL context, and CI has no display, so tools/clip-containment-probe.cr never
#     runs there. This textual guard is the only CI-visible protection the fix has.
# (g) one clip conversion: both backends must derive the clip's device box from the
#     SHARED ClipMath.device_box and neither may re-derive a clip edge with a bare
#     PixelSnap call. They used to convert separately and drifted — the instrument
#     truncated both edges where production floors the origin and ceils the extent, so it
#     clipped one column narrower and a real right-edge defect could pass headless. The
#     PixelSnap lint cannot guard production's side (its locals carry no clip carrier
#     word), which is why this is textual and lives here.
# (h) bulk writes go through the shared clamp: TestRenderBackend's `clear`, `fill_rect`
#     and blit_to's fast path once wrote the pixel buffer raw and consulted NO clip, while
#     everything routed through set_pixel did -- so the same blit clipped or not depending
#     on its blend mode, and a widget overhanging its layer clip left content in the
#     headless buffer that production scissors away. The recurrence mode is a NEW bulk
#     primitive bypassing the clamp; CI has no display so the SFML witness cannot see it.
# (i) one mouse path: SFMLRenderer and TestRenderer both hand mouse presses, releases and moves
#     to MouseDispatch. The focus a press gives lived in SFMLRenderer alone, so TestRenderer's
#     presses never focused, and TestRenderer's moves hovered during a drag; focus now lives in
#     App#handle_mouse_down (every path gets it), the move rule in MouseDispatch - a renderer
#     calling App's mouse handlers itself would drift from the other again, unseen headless.
# (j) one frame end: both renderers end render_frame with `@render_trigger.record(app)` then
#     `app.finish_frame`, and record nowhere else. finish_frame applies the structural work of
#     grids that did not paint (occlusion culling skipped them) before the next input; stamped
#     after it, the trigger would absorb its marks, and a renderer that skipped it would let the
#     next keystroke reach a grid whose cells were being replaced. SFMLRenderer's loop must not
#     idle on the flag it returns - the one path no headless spec runs.
# (k) instrumentation never raises: a cumulative counter, version or id bumps with `&+=`. The always-on counters
#     are never reset in production, and a checked Int32 `+=` raised OverflowError after 2^31 bumps - from then on
#     every hover and every frame failed, for good. Scanned over all of src/ (src/testing too: TestRenderer bumps
#     production frame counters): a checked `+=` or `x = x +` on a class-level target (`@@x`, `Klass.x`, `self.x`)
#     or on a named instance counter. Run-length STATE is not a counter: @frame_failures saturates. What the scan
#     cannot see is a review item (CREDO): a NEW instance-level counter, and a difference of two readings, which
#     must use `&-` (FrameWorkLog's deltas; frame_work_log_spec holds those). Also blind: a bump after a `'#'`
#     char or a `/#/` regex on its line (tripwire_strip cuts at the first `#`). A future Float accumulator
#     (`@@total_ms += dt`) would trip it although a Float `+=` cannot raise: allowlist it here, with that reason.
# (l) one scroll writer: an open dropdown's layout scrolled its highlighted row back into view, so a wheeled list
#     snapped back on any unrelated layout - an event's effect re-applied by layout. A reveal is now a request the
#     ScrollView owns (filed by an event, served by its layouts while it stands), and every other scroll write is the
#     user's and drops it - which holds only while no write slips past the writer. In src/widgets/scroll_view.cr
#     `@scroll_offset.set(` occurs only in `take_scroll` (the event writes, which drop the request) and `serve_reveal`
#     (the request's own write, keeping what shows); no `@scroll_offset =` anywhere; the public `scroll_offset=` the
#     reactive_property macro generates is redefined there to write through `take_scroll`. (No range correction
#     writes: the offset is clamped where it is read.) Across
#     src/**, no other file reopening ScrollView writes `@scroll_offset`. Blind spot: the reconcile copy
#     (Widget#auto_copy_reconcile_properties) hands a NEW instance its predecessor's Source - harmless, a new
#     ScrollView has no request. tools/ is not library code (tools/scorecard/scenarios.cr reopens ScrollView to read).

# Replicated from pixel_snap_lint_spec.cr: strip string literals then trailing
# comments, so a pattern can't be tripped (or hidden) by text inside a comment/string.
private def tripwire_strip(line : String) : String
  s = line.gsub(/"(?:[^"\\]|\\.)*"/, "\"\"")
  idx = s.index("#")
  idx ? s[0...idx] : s
end

# --- (e) helpers: locate any blit_region call site ----------------------------

private record BlitRegionSite, path : String, lineno : Int32, text : String

private def blit_region_call_sites : Array(BlitRegionSite)
  sites = [] of BlitRegionSite
  src_glob("src/**/*.cr").each do |path|
    File.read_lines(path).each_with_index do |raw, i|
      code = tripwire_strip(raw)
      # `\.blit_region\(` = dot + name + open-paren: excludes `blit_region_to(`.
      sites << BlitRegionSite.new(path, i + 1, raw.strip) if code.matches?(/\.blit_region\(/)
    end
  end
  sites
end

# --- (l) helpers: the scroll writes of ScrollView's source -------------------------

SCROLL_OFFSET_WRITERS = {"take_scroll", "serve_reveal"}

# Each raw write of @scroll_offset in `source` outside its writers, judged by the enclosing def
private def scroll_write_offenders(path : String, source : String) : Array(String)
  current = "?"
  offenders = [] of String
  source.lines.each_with_index do |raw, i|
    code = tripwire_strip(raw)
    if m = code.match(/^\s*(?:private |protected )?def ([a-z_0-9]+[?!=]?)/)
      current = m[1]
    end
    if code.matches?(/@scroll_offset\s*=(?![=~])/) ||
       (code.matches?(/@scroll_offset\.set\(/) && !SCROLL_OFFSET_WRITERS.includes?(current))
      offenders << "#{path}:#{i + 1} (in `#{current}`): #{raw.strip}"
    end
  end
  offenders
end

# --- (d) helpers: class-var font map --------------------------------------------

private def font_cache_violations(path : String) : Array(String)
  out = [] of String
  File.read_lines(path).each_with_index do |raw, i|
    code = tripwire_strip(raw)
    # A `@@`-class-var whose name means "font" AND "cache/map/hash".
    code.scan(/@@(\w+)/) do |m|
      name = m[1]
      out << "#{path}:#{i + 1}: class-var font map `@@#{name}`: #{raw.strip}" if name =~ /font/i && name =~ /cache|map|hash/i
    end
    # A member (@ / @@) declared as a Hash valued/keyed by SF::Font (a font map by type).
    if code.matches?(/@@?\w+\s*[:=].*Hash\([^)]*SF::Font/)
      out << "#{path}:#{i + 1}: Hash(..., SF::Font) member (font map by type): #{raw.strip}"
    end
  end
  out
end

FONT_CACHE_GUARD_FILES = [
  "src/rendering/sfml_renderer.cr",
  "src/rendering/crsfml_backend.cr",
]

describe "instrument tripwires" do
  describe "(d) font-cache incident (fix 4a7b4a5)" do
    it "has no class-var font map in the glyph-cache-regression files" do
      violations = FONT_CACHE_GUARD_FILES.flat_map { |f| font_cache_violations(f) }
      violations.should be_empty,
        "@@font_cache stale-glyph-atlas incident tripwire fired (fix 4a7b4a5). If a NEW\n" \
        "font map is legitimate, update this allowlist WITH a justification, not silently:\n  " +
          violations.join("\n  ")
    end
  end

  describe "(e) blit_region containment (fix 7e79842)" do
    it "has no `.blit_region(` call site across src/**" do
      sites = blit_region_call_sites
      sites.should be_empty,
        "production must never regain a blit_region caller (fix 7e79842). Sites found:\n  " +
          sites.map { |s| "#{s.path}:#{s.lineno}: #{s.text}" }.join("\n  ")
    end
  end

  describe "(f) clip ownership: the view carries the clip, not raw GL scissor" do
    it "issues NO raw GL scissor state anywhere in src/" do
      offenders = [] of String
      src_glob("src/**/*.cr").each do |path|
        File.read_lines(path).each_with_index do |raw, i|
          code = tripwire_strip(raw)
          next unless code.matches?(/LibGL|GL_SCISSOR_TEST|glScissor|glEnable|0x0C11/)
          offenders << "#{path}:#{i + 1}: #{raw.strip}"
        end
      end
      offenders.should be_empty,
        "Nothing may issue raw GL scissor state — SFML resets it inside " \
        "RenderTarget#draw, so the first draw after any re-activation escapes the clip. " \
        "Express the clip as the view's scissor instead. Sites found:\n  " + offenders.join("\n  ")
    end

    it "sets the backend's view ONLY inside install_scissor" do
      path = "src/rendering/crsfml_backend.cr"
      lines = File.read_lines(path)
      from = lines.index { |l| l.matches?(/private def install_scissor/) }
      from.should_not be_nil,
        "install_scissor not found in #{path} — the (f) tripwire has nothing to anchor on."
      start = from.not_nil!
      stop = (start...lines.size).find { |i| lines[i] == "    end" }.not_nil!

      offenders = [] of String
      lines.each_with_index do |raw, i|
        next if i >= start && i <= stop
        code = tripwire_strip(raw)
        offenders << "#{path}:#{i + 1}: #{raw.strip}" if code.matches?(/\.view\s*=/)
      end
      offenders.should be_empty,
        "the view is the clip's carrier: setting it outside install_scissor silently replaces " \
        "the active clip. Sites found:\n  " + offenders.join("\n  ")
    end
  end


  describe "(g) one clip conversion, shared by every backend" do
    clip_backends = ["src/rendering/crsfml_backend.cr", "src/testing/test_render_backend.cr", "src/web/web_backend.cr"]

    it "derives the clip box ONCE, in RenderBackend, through ClipMath.device_box" do
      File.read_lines("src/rendering/render_backend.cr").map { |l| tripwire_strip(l) }.join("\n")
        .should contain("@clip_box = ClipMath.device_box(@clip_stack)")
      offenders = clip_backends.flat_map do |path|
        File.read_lines(path).each_with_index.compact_map do |raw, i|
          "#{path}:#{i + 1}: #{raw.strip}" if tripwire_strip(raw).matches?(/ClipMath\.|@clip_box\s*=|@clip_stack/)
        end.to_a
      end
      offenders.should be_empty,
        "a backend must take its clip box from RenderBackend's one conversion — a re-derived " \
        "box here is exactly the drift that let the instrument clip one column narrower than " \
        "production. Sites found:\n  " + offenders.join("\n  ")
    end

    it "computes no clip edge with a bare PixelSnap call in any backend" do
      # The PixelSnap lint cannot catch this side: apply_clip's locals are named
      # left/top/right/bottom, which carry no clip carrier word, so a re-inlined
      # `(right - left).ceil.to_i32` there would keep the lint green.
      offenders = [] of String
      clip_backends.each do |path|
        File.read_lines(path).each_with_index do |raw, i|
          code = tripwire_strip(raw)
          next unless code.matches?(/PixelSnap\.(origin|cover|span)\(/)
          offenders << "#{path}:#{i + 1}: #{raw.strip}"
        end
      end
      offenders.should be_empty,
        "clip geometry belongs in ClipMath.device_box, not re-derived in a backend. " \
        "Sites found:\n  " + offenders.join("\n  ")
    end
  end


  describe "(h) every bulk pixel write goes through the shared clamp" do
    it "confines raw @pixels writes to defs that consult writable_box / fill_span" do
      # How the defect arose: `clear`, `fill_rect` and blit_to's fast path wrote the pixel
      # buffer directly and consulted no clip, while everything routed through set_pixel
      # did -- so the SAME blit clipped or not depending on its blend mode. The recurrence
      # mode is someone adding a new bulk primitive that bypasses the clamp, and CI has no
      # display, so the SFML witness cannot guard it. This can.
      path = "src/testing/test_render_backend.cr"
      # Only defs that CAN legitimately write pixels. `initialize`/`release_payload` are
      # deliberately absent: they REBIND @pixels wholesale rather than index into it, so
      # they never match below — listing them would assert a coverage this has not got.
      # composite_rows is the compositing kernel (blit_region_to calls it, blit_to delegates there): it asserts its
      # rect lies in writable_box. paint_move is copy_within's in-place move, which by RenderBackend's contract ignores the clip
      # (production swaps the scissor for the destination box for the move); it writes only inside the buffer, the
      # boxes RenderBackend.copy_within_box clipped.
      allowed = {"set_pixel", "fill_span", "composite_rows", "paint_move"}
      # Indexed assignment, and the bulk mutators a new primitive would plausibly reach
      # for. `[^=]` after `=` so a comparison (`@pixels[i] == x`) is not a false offender.
      bulk = /@pixels\s*(\[[^\]]*\]\s*=[^=]|\.(fill|map!|to_unsafe|copy_from|\[\]=))/
      current = "?"
      offenders = [] of String
      File.read_lines(path).each_with_index do |raw, i|
        code = tripwire_strip(raw)
        if m = code.match(/^\s*(?:private |protected )?def ([a-z_0-9]+[?!=]?)/)
          current = m[1]
        end
        next unless code.matches?(bulk)
        offenders << "#{path}:#{i + 1} (in `#{current}`): #{raw.strip}" unless allowed.includes?(current)
      end
      offenders.should be_empty,
        "a bulk pixel write outside the clamped writers -- it would paint through a live " \
        "clip, which production scissors. Route it through fill_span or writable_box, or " \
        "add it to this allowlist WITH a justification. Sites found:\n  " + offenders.join("\n  ")
    end
  end

  describe "(j) one frame end" do
    it "ends both renderers' render_frame with record, then finish_frame, and records nowhere else" do
      # WindowRenderer holds the window renderers' render_frame (SFMLRenderer's and the web flavour's).
      %w(src/rendering/window_renderer.cr src/testing/test_renderer.cr).each do |path|
        code = File.read_lines(path).map { |l| tripwire_strip(l) }
        records = code.each_index.select { |i| code[i].includes?("@render_trigger.record(") }.to_a
        records.size.should eq(1), "#{path}: the render trigger is stamped #{records.size} times; once, at the frame's end"
        code[records.first + 1].should contain("app.finish_frame"), "#{path}: finish_frame must follow the stamp"
        # Every way out of render_frame passes end_frame: a `return` in its body comes right after one.
        start = code.index! { |l| l.matches?(/^\s*def render_frame\b/) }
        stop = code.index!(start + 1) { |l| l.matches?(/^\s*(private )?def /) }
        body = code[start...stop]
        body.count { |l| l.includes?("end_frame(app)") }.should be >= 1, "#{path}: render_frame never ends the frame"
        body.each_with_index do |l, i|
          next unless l.matches?(/\breturn\b/) && !l.includes?("has_window?")
          body[i - 1].should contain("end_frame(app)"), "#{path}: a return in render_frame skips the frame's end"
        end
      end
      window = File.read_lines("src/rendering/window_renderer.cr").map { |l| tripwire_strip(l) }.join("\n")
      window.should match(/def end_frame.*?rescue ex.*?app\.report_event_exception\(ex\)/m),
        "WindowRenderer#end_frame must report a flush that raised - the loop runs it outside the frame's rescue"
      sfml = File.read_lines("src/rendering/sfml_renderer.cr").map { |l| tripwire_strip(l) }.join("\n")
      sfml.should_not contain("@render_trigger.record("), "SFMLRenderer stamps the render trigger itself - the frame's end is WindowRenderer#end_frame's"
      # The blocking loop's own body (tick has the same gate, so the file as a whole would pass without it): the gate
      # comes before its wait
      loop_start = window.index!(/protected def run_loop\b/)
      loop_body = window[loop_start...(window.index(/\n\s*(protected |private )?def /, loop_start + 1) || window.size)]
      loop_body.should match(/unless app\.input_waits_for_frame\? \|\| @flushed_after_frame\s*\n\s*if event = wait_event/),
        "BlockingLoop#run_loop must not block in wait_event after a frame whose end applied work"
    end
  end

  describe "(i) one mouse path" do
    it "keeps both renderers off App's mouse handlers - they go through MouseDispatch" do
      # The window loop's dispatch lives in WindowRenderer (SFMLRenderer and the web flavour run it); SFMLRenderer
      # stays in the scan so a platform cannot grow its own mouse path either.
      offenders = %w(src/rendering/window_renderer.cr src/rendering/sfml_renderer.cr src/testing/test_renderer.cr).flat_map do |path|
        File.read_lines(path).each_with_index.compact_map do |raw, i|
          code = tripwire_strip(raw)
          "#{path}:#{i + 1}: #{raw.strip}" if code.matches?(/\.handle_mouse_(down|up|move)\b/)
        end.to_a
      end
      offenders.should be_empty,
        "a renderer dispatches the mouse itself instead of through MouseDispatch - the two renderers " \
        "drift (focus on press, hover during a drag). Sites found:\n  " + offenders.join("\n  ")
    end
  end

  describe "(k) instrumentation never raises" do
    # Cumulative instance-level counters and ids: the scan cannot tell them from ordinary state, so they are named.
    instance_counters = {
      "src/widgets/window.cr"          => %w(overlay_version),
      "src/core/scheduler.cr"          => %w(next_id),
      "src/rendering/frame_work_log.cr" => %w(frame),
      "src/widgets/folder_browser.cr"  => %w(disk_reads),
    }
    target = /(@@\w+|\b[A-Z]\w*(?:::[A-Z]\w*)*\.[a-z_]\w*|\bself\.[a-z_]\w*)/
    # The checked shapes of a bump: `x += n`, `x = x + n`, `x = (x + n)`, `x = n + x`, `x = x.succ`.
    checked_bump = ->(code : String, t : Regex) do
      code.matches?(/#{t}\s*\+=/) ||
        code.matches?(/#{t}\s*=\s*\(?\s*\1\s*\+(?!=)/) ||
        code.matches?(/#{t}\s*=[^=].*\+\s*\1\b/) ||
        code.matches?(/#{t}\s*=\s*\1\.succ\b/)
    end

    it "bumps every cumulative counter, version and id with &+=" do
      offenders = src_glob("src/**/*.cr").flat_map do |path|
        named = instance_counters[path]? || [] of String
        File.read_lines(path).each_with_index.compact_map do |raw, i|
          code = tripwire_strip(raw)
          checked = checked_bump.call(code, target) || named.any? { |name| checked_bump.call(code, /(@#{name})\b/) }
          "#{path}:#{i + 1}: #{raw.strip}" if checked
        end.to_a
      end
      offenders.should be_empty,
        "a checked `+=` on a cumulative counter raises OverflowError after 2^31 bumps and fails every frame from " \
        "then on - bump it with `&+=`. Sites found:\n  " + offenders.join("\n  ")
    end

    it "saturates the frame-failure run length instead of wrapping it" do
      # @frame_failures picks the failure report and marks the window title (`> 0`): wrapping would clear the mark
      # while frames still fail, and repeat the first-failure report.
      code = File.read_lines("src/rendering/layer_renderer.cr").map { |l| tripwire_strip(l) }
      bumps = code.select(&.matches?(/@frame_failures\s*((&?\+)=|=\s*\(?\s*@frame_failures\b)/))
      bumps.size.should eq(1), "@frame_failures is bumped #{bumps.size} times; once, saturating"
      bumps.first.should match(/@frame_failures \+= 1 if @frame_failures < Int32::MAX/)
    end
  end
end

describe "instrument tripwires (l) one scroll writer" do
  it "CONTROL: the matcher reports a raw set in a gesture and a raw assignment, and lets the writers through" do
    planted = <<-CR
      def on_mouse_wheel(delta : Vec2, point : Vec2, shift : Bool = false) : Vec2
        @scroll_offset.set(Vec2.new(0.0, 20.0))
      end

      private def take_scroll(offset : Vec2)
        @scroll_offset.set(offset)
      end

      private def serve_reveal : Bool
        @scroll_offset.set(Vec2.zero) # a comment: @scroll_offset = x
        @scroll_offset == Vec2.zero
      end

      def reset
        @scroll_offset = Source(Vec2).new(Vec2.zero)
      end
      CR
    scroll_write_offenders("planted", planted).should eq [
      "planted:2 (in `on_mouse_wheel`): @scroll_offset.set(Vec2.new(0.0, 20.0))",
      "planted:15 (in `reset`): @scroll_offset = Source(Vec2).new(Vec2.zero)",
    ]
  end

  it "writes ScrollView's scroll only through take_scroll and the serve" do
    path = "src/widgets/scroll_view.cr"
    scroll_write_offenders(path, File.read(path)).should eq([] of String)
  end

  it "redefines the macro's public setter to write through take_scroll" do
    code = File.read_lines("src/widgets/scroll_view.cr").map { |l| tripwire_strip(l) }
    at = code.index(&.matches?(/^\s*def scroll_offset=\(value : Vec2\)/))
    at.should_not be_nil, "scroll_view.cr must define `def scroll_offset=(value : Vec2)` (the macro's raw setter shadowed)"
    macro_at = code.index!(&.matches?(/reactive_property scroll_offset : Vec2/))
    at.not_nil!.should be > macro_at # after the macro, or the macro's definition replaces it
    body = code[at.not_nil! + 1..].take_while { |l| !l.matches?(/^\s*end\s*$/) }
    body.join("\n").should match(/take_scroll/)
  end

  it "has no other ScrollView reopening in src/** writing @scroll_offset, and no file writing it from outside" do
    offenders = src_glob("src/**/*.cr").reject(&.ends_with?("src/widgets/scroll_view.cr")).flat_map do |path|
      lines = File.read_lines(path).map { |l| tripwire_strip(l) }
      reopens = lines.any?(&.matches?(/^\s*class (?:CrymbleUI::)?ScrollView\b/))
      write = reopens ? /@scroll_offset(?:\.set\(|\s*=(?![=~]))/ : /\.@scroll_offset(?:\.set\(|\s*=(?![=~]))/
      lines.each_with_index.compact_map { |code, i| "#{path}:#{i + 1}: #{code.strip}" if code.matches?(write) }.to_a
    end
    offenders.should eq([] of String)
  end
end

# THE ONE ROOT WRITE: an App's root slot changes only through its root= setter, which tells LiveApps (the sweep and the
# census judge trees by the roots it knows). A direct write elsewhere would hold a tree no judgement sees.
describe "the App's root slot" do
  it "is written only by App#root=" do
    offenders = (src_glob("src/**/*.cr") + src_glob("spec/**/*.cr")).reject(&.ends_with?("instrument_tripwires_spec.cr")).flat_map do |path|
      in_setter = false
      File.read_lines(path).each_with_index.compact_map do |raw, i|
        code = tripwire_strip(raw)
        in_setter = true if code.matches?(/^\s*(private\s+|protected\s+)?def root=\(/)
        hit = code.matches?(/@root\s*=(?!=)/) && !in_setter ? "#{path}:#{i + 1}: #{raw.strip}" : nil
        in_setter = false if in_setter && code.matches?(/^\s*end\s*$/)
        hit
      end.to_a
    end
    offenders.should eq([] of String)
  end
end

# ONE LIST PER WIDGET: a widget's parent link and its place in a parent's @children change only in widget.cr (adopt,
# unlist, unlink, link_unlisted), so no code can list a widget where its link does not point. The link's setter is
# protected, but protection in Crystal spans the whole Widget hierarchy - any widget class could still write another
# widget's link - so outside widget.cr: no `.parent =` / `@parent =`, no mutation of
# `@children` / `.children` (<<, clear, delete, delete_at, insert, push,
# unshift, concat, reject!, select!, replace, map!, pop, shift, sort!, reverse!, swap, uniq!, compact!, rotate!, shuffle!,
# truncate, fill, `[i] =`) - in crymble-ui's src and spec, and core's when core sits beside it. Exempt:
# src/core/layer.cr (Layer#parent and #children are layers'), src/widgets/folder_browser.cr (its Entry's @parent is a
# path's), core's src/tree.cr (a data tree, not widgets), spec/fixtures/ (not widget code), and
# a line carrying a `one-list:` marker comment saying why (a spec's planted violation, a Layer in a spec).
ONE_LIST_EXEMPT_FILES = %w(src/core/widget.cr src/core/layer.cr src/widgets/folder_browser.cr ../core/src/tree.cr)

private def one_list_violation?(raw : String) : Bool
  return false if raw.includes?("one-list:")
  code = tripwire_strip(raw)
  code.matches?(/(?:\.|@)parent\s*=(?![=~])/) ||
    code.matches?(/(?:@children|\.children)\s*(?:<<|\.(?:clear|delete|delete_at|delete_if|insert|push|unshift|concat|reject!|select!|replace|map!|pop|shift|sort!|sort_by!|reverse!|swap|uniq!|compact!|rotate!|shuffle!|truncate|fill)(?![\w!?])|\[[^\]]*\]\s*=(?!=))/)
end

describe "the one-list writes" do
  it "CONTROL: the matcher catches each shape and lets reads, compares, comments and marked lines through" do
    ["x.parent = y", "@parent = nil", "w.children << c", "@children.clear", "box.children.delete(c)",
     "@children.insert(1, c)", "list.children[0] = c", "w.children.pop", "@children.shift", "w.children.sort!",
     "@children.reverse!", "w.children.swap(0, 1)", "@children.uniq!", "w.children.rotate!", "@children.truncate(1)"].each { |line| {line, one_list_violation?(line)}.should eq({line, true}) }
    ["x.parent == y", "x.parent.same?(y)", "w.children.each { }", "# x.parent = y", "x.parent = y # one-list: why",
     "a = @children.size"].each { |line| {line, one_list_violation?(line)}.should eq({line, false}) }
  end

  it "happen only in widget.cr (core's src and spec too, when core sits beside crymble-ui)" do
    core = Dir.exists?("../core/src") ? src_glob("../core/src/**/*.cr") + src_glob("../core/spec/**/*.cr") : [] of String
    offenders = (src_glob("src/**/*.cr") + src_glob("spec/**/*.cr") + core).reject do |path|
      ONE_LIST_EXEMPT_FILES.includes?(path) || path.starts_with?("spec/fixtures/") || path.includes?("/lib/") ||
        path.ends_with?("instrument_tripwires_spec.cr")
    end.flat_map do |path|
      File.read_lines(path).each_with_index.compact_map do |raw, i|
        "#{path}:#{i + 1}: #{raw.strip}" if one_list_violation?(raw)
      end.to_a
    end
    offenders.should eq([] of String)
  end
end
