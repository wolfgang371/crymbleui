require "../spec_helper"
require "file_utils"
require "../../src/platform/x87_guard"

# THE x87 TRIPWIRE: on the GUI thread every frame starts with an empty x87 stack. Crystal's float maths is SSE,
# so only a miscompile leaves values there (LLVM's tail jump into a function that returns part of a large struct
# on the x87 stack; spec/fixtures/x87_tailcall_repro.cr has the shape). The victim is not where the leak is:
# several calls later the stack overflows and an unrelated x87 load reads NaN. So the frame start checks the stack, and a fault is reset,
# reported once as a defect of the build (the short line for the user, the hex for whoever fixes it) and, in a
# spec run, fails the frame - the cause, before whatever symptom the same frame shows.
#
# Every fault here is made by test support (leak_x87, underflow_x87) and judged by its own probe
# (x87_stack_empty?, fxsave): the guard does not judge itself. Each leaking example repairs in an `ensure`, so a
# red one cannot hand a dirty stack to the next.

private CELL_COLOR = CrymbleUI::Color.new(45, 50, 55, 255) # what TestVisibleCell fills

# Reads a value the way a victim of the leak does: through the x87 stack, so on a full stack it is NaN. A frame
# that paints it raises - the swallow (d) needs.
private class X87Victim < CrymbleUI::Widget
  include CrymbleUI::PrimitiveBuilder

  reactive_property value : Float64 = 1.0

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(100.0, 20.0)
  end

  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, measure(constraints))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    raise "a NaN value reached the paint" if value.nan?
    primitives { fill_rect(CrymbleUI::Rect.new(0.0, 0.0, bounds.width, bounds.height), CELL_COLOR) }
  end
end

# An app whose one button runs the act under test: the leak happens in an input handler, between frames, where
# the real one happens.
private class X87Scene
  getter app = TestApp.new
  getter renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
  getter reports = [] of {String, CrymbleUI::DisplayErrorKind, String?}
  getter cell = TestVisibleCell.new(id: "x87_cell")
  getter victim = X87Victim.new(id: "x87_victim")
  getter button : CrymbleUI::Button
  @act : Proc(Nil) = -> { }

  def initialize
    @button = CrymbleUI::Button.new("Act", id: "x87_act") { @act.call }
    stack = CrymbleUI::VStack.new(id: "x87_stack")
    stack.add_child(@button)
    stack.add_child(@victim)
    stack.add_child(@cell)
    window = CrymbleUI::Window.new("x87", 400, 300) # a Window root: it owns the layer everything paints into
    window.add_child(stack)
    @app.root_widget = window
    @app.on_display_error = ->(message : String, kind : CrymbleUI::DisplayErrorKind, details : String?) do
      @reports << {message, kind, details}
      nil
    end
    @renderer.settle_rendering(@app)
  end

  # A click on the button that runs `act`.
  def click(&act : -> _) : Nil
    @act = -> { act.call; nil }
    click_on(@app, @button)
  end

  def frame : Nil
    @renderer.render_frame(@app)
  end
end

# What the block writes to STDERR (fd 2 redirected, so a write by any code counts). nil on Windows, whose
# STDERR reopen swaps the handle instead and cannot be put back the same way; the details that reach
# on_display_error carry the same hex there.
private def x87_capture_stderr(& : ->) : String?
  {% if flag?(:unix) %}
    tmp = File.tempfile("x87_stderr")
    STDERR.flush
    saved = LibC.fcntl(2, 0, 3) # F_DUPFD (0 on Linux and macOS; LibC binds neither dup nor the constant)
    begin
      begin
        STDERR.reopen(tmp)
        yield
      ensure
        STDERR.flush
        LibC.dup2(saved, 2)
        LibC.close(saved)
      end
      tmp.close
      File.read(tmp.path)
    ensure
      tmp.delete
    end
  {% else %}
    yield
    nil
  {% end %}
end

private def x87_fault_lines(stderr : String?) : Array(String)?
  stderr.try(&.lines.select(&.includes?("[X87_FAULT]")))
end

# The frame after an act, which must fail naming the x87 stack.
private def x87_failing_frame(scene : X87Scene) : CrymbleUI::UndeclaredFrameException
  expect_raises(CrymbleUI::UndeclaredFrameException, /x87/i) { scene.frame }
end

# The cmd's output; fails on a non-zero exit. Waited for to its end: no verdict on how long it took.
private def x87_run(cmd : String, args : Array(String)) : String
  captured = IO::Memory.new
  status = Process.run(cmd, args, output: captured, error: captured)
  fail "#{cmd} #{args.join(' ')} failed (#{status}):\n#{captured}" unless status.success?
  captured.to_s
end

# Runtime gates, not macro ones: code inside a `{% if %}` loses its line numbers, so every failure would point at
# the macro. Everything compiles everywhere (the guard and the leak helpers are stubs off x86_64).
private X87_ON_X86_64 = {{ flag?(:x86_64) }}
private X87_ON_LINUX  = {{ flag?(:linux) }}

describe "X87Guard: every frame starts with an empty x87 stack" do
  before_each { pending!("x86_64 only: no x87 stack elsewhere") unless X87_ON_X86_64 }

  it "(a) a 2-slot leak: the next frame paints, reports a defect once with the hex, resets the stack, and fails" do
    with_x87_control_word(0x027F_u16) do # the Windows default: a bare fninit would leave Linux's 0x037F
      scene = X87Scene.new
      begin
        scene.click { leak_x87(2) }
        stderr = x87_capture_stderr { x87_failing_frame(scene) }

        b = scene.cell.absolute_bounds # the detecting frame paints correct output
        pixels_of_color_in(scene.renderer, scene.cell, CELL_COLOR).should be >= (b.width.to_i - 1) * (b.height.to_i - 1)

        scene.reports.size.should eq 1
        message, kind, details = scene.reports.first
        kind.should eq CrymbleUI::DisplayErrorKind::Defect
        message.should contain "known defect"
        message.should contain "please report"
        message.should_not match /0x|\blog\b/i # the hex goes to details and STDERR; a -Dgui build has no log to promise
        details = details.should_not be_nil
        details.downcase.should contain "0fff"      # the tag word: registers 6 and 7 in use
        details.should match /\b2 (slot|value)s?\b/ # the slot count
        details.should contain Crystal::VERSION
        details.should contain Crystal::LLVM_VERSION

        if lines = x87_fault_lines(stderr)
          lines.size.should eq 1
          lines.first.downcase.should contain "0fff"
        end

        x87_stack_empty?.should be_true
        x87_control_word.should eq 0x027F_u16
      ensure
        X87Guard.repair
      end
    end
  end

  it "(b) two leaky acts on one renderer: one Display error, and both frames fail" do
    scene = X87Scene.new
    begin
      2.times do
        scene.click { leak_x87(2) }
        x87_failing_frame(scene)
        x87_stack_empty?.should be_true
      end
      scene.reports.size.should eq 1
      scene.reports.first[1].should eq CrymbleUI::DisplayErrorKind::Defect
    ensure
      X87Guard.repair
    end
  end

  describe "(c) overflow and underflow" do
    it "(c) an overflow (10 pushes) is reported as overflowed, with no slot count" do
      scene = X87Scene.new
      begin
        scene.click { leak_x87(10) }
        x87_failing_frame(scene)
        scene.reports.size.should eq 1
        details = scene.reports.first[2].should_not be_nil
        details.should contain "overflowed"
        details.should_not match /\b\d+ (slot|value)s?\b/
        x87_stack_empty?.should be_true
      ensure
        X87Guard.repair
      end
    end

    it "(c) an underflow (SF set, every tag empty) is detected" do
      scene = X87Scene.new
      begin
        scene.click { underflow_x87 }
        x87_failing_frame(scene)
        scene.reports.size.should eq 1
        scene.reports.first[1].should eq CrymbleUI::DisplayErrorKind::Defect
        x87_stack_empty?.should be_true
      ensure
        X87Guard.repair
      end
    end

    it "(c) a Fault derives top, slots and over/underflow from the two words alone" do
      two = X87Guard::Fault.new(0x3000_u16, 0x0FFF_u16) # 2 pushes
      {two.top, two.slots, two.overflowed?, two.underflowed?}.should eq({6, 2, false, false})
      over = X87Guard::Fault.new(0x3241_u16, 0xA000_u16) # 10 pushes: SF, C1, IE; NaN tags are "special", not empty
      {over.slots, over.overflowed?}.should eq({8, true})
      over.to_s.should contain "overflowed"
      under = X87Guard::Fault.new(0x0841_u16, 0xFFFF_u16) # a pop of an empty stack
      {under.top, under.slots, under.overflowed?, under.underflowed?}.should eq({1, 0, false, true})
    end

    it "(c) an overflow followed by a pop still reads as overflowed: SF is sticky, C1 is not" do
      # Measured in (d): after leak_x87(8) and an x87 load that overflowed, a later pop cleared C1 and left
      # SF + IE with values still on the stack. That is not an underflow, and the details a user copies must
      # not call it one.
      popped = X87Guard::Fault.new(0x0041_u16, 0xC000_u16)
      {popped.overflowed?, popped.underflowed?}.should eq({true, false})
      popped.to_s.should contain "overflowed"
      popped.to_s.should_not contain "underflowed"
    end
  end

  it "(d) a leak between frames and the NaN it causes: the frame names the x87 stack, not the swallow" do
    scene = X87Scene.new
    begin
      scene.click do
        leak_x87(8)                  # a full stack, so the next x87 load overflows
        scene.victim.value = x87_one # the victim: a value computed after the leak, NaN
      end
      scene.victim.value.nan?.should be_true # the instrument: the act really made the NaN
      x87_failing_frame(scene)               # it also swallowed the victim's raise: the cause wins
      scene.reports.size.should eq 1
      scene.reports.first[1].should eq CrymbleUI::DisplayErrorKind::Defect # the strongest kind of the merge

      scene.victim.value = 1.0
      scene.frame # the pre-empted swallow was dropped: nothing is left for this frame to raise
      x87_stack_empty?.should be_true
    ensure
      X87Guard.repair
    end
  end

  it "(e) clean frames: nothing is reported, and the stack is checked once per frame" do
    scene = X87Scene.new
    before = X87Guard.check_count
    stderr = x87_capture_stderr do
      3.times do
        scene.click { }
        scene.frame
      end
    end
    (X87Guard.check_count &- before).should eq 3
    scene.reports.should be_empty
    x87_fault_lines(stderr).try(&.should be_empty)
    x87_stack_empty?.should be_true
  end

  it "(f) assert_clean! passes a clean stack, and raises for a leak after repairing it (control word kept)" do
    X87Guard.assert_clean! # clean: no raise
    with_x87_control_word(0x027F_u16) do
      detected = X87Guard.faults_detected
      answered = X87Guard.faults_answered
      begin
        leak_x87(3)
        ex = expect_raises(X87Guard::FaultError, /3 slots/) { X87Guard.assert_clean! }
        ex.fault.slots.should eq 3
        x87_stack_empty?.should be_true
        x87_control_word.should eq 0x027F_u16
        (X87Guard.faults_detected &- detected).should eq 1
        (X87Guard.faults_answered &- answered).should eq 1 # its own raise answered it
      ensure
        X87Guard.repair
      end
    end
  end

  # (h): the example after a leaking one must not fail for it once the leak was answered. The second example
  # is a control: without the spec hooks nothing can fail it, so it is green there too; with them, it goes red
  # only if an answered leak is still held against the next example.
  describe "(h) an answered leak does not fail the next example" do
    it "(h) leaks, and answers the frame's raise with expect_raises" do
      scene = X87Scene.new
      begin
        scene.click { leak_x87(2) }
        x87_failing_frame(scene)
      ensure
        X87Guard.repair
      end
    end

    it "(h) the next example runs clean" do
      x87_stack_empty?.should be_true
      scene = X87Scene.new
      scene.frame
      scene.reports.should be_empty
    end
  end

  describe "(g) the real miscompile" do
    before_each { pending!("Linux only (the CI job that runs this file whole is Linux)") unless X87_ON_LINUX }

    it "(g) the real miscompile, built -O1 and --release, shows on the probe and the guard reports it", tags: "slow" do
      crystal = Process.find_executable("crystal") || fail "no crystal compiler on PATH"
      guard = File.expand_path("../../src/platform/x87_guard.cr", __DIR__)
      fixture = File.expand_path("../fixtures/x87_tailcall_repro.cr", __DIR__)
      dir = File.join(Dir.tempdir, "crymble_x87_guard_#{Process.pid}")
      Dir.mkdir_p(dir)
      begin
        runs = {"-O1", "--release"}.map do |mode|
          bin = File.join(dir, "repro#{mode.delete('-')}")
          x87_run(crystal, ["build", mode, guard, fixture, "-o", bin])
          output = x87_run(bin, [] of String)
          {mode, output.lines.compact_map { |l| l.split('=', 2) if l.includes?('=') }.to_h { |kv| {kv[0], kv[1]} }}
        end
        leaking = runs.select { |_, lines| lines["probe_leak"]? == "1" }
        pending!("compiler no longer miscompiles") if leaking.empty?
        leaking.each do |mode, said|
          said["probe_before_clean"]?.should eq("1"), "#{mode}: the stack was not clean before the call: #{said}"
          said["guard_fault"]?.should eq("1"), "#{mode}: the probe saw the leak (tag #{said["probe_tag"]?}), the guard did not"
          (said["guard_slots"]?.try(&.to_i) || 0).should be > 0
          said["probe_after_repair"]?.should eq("1"), "#{mode}: repair left the stack unclean"
        end
      ensure
        FileUtils.rm_rf(dir)
      end
    end
  end
end
