# A standalone program with the code shape LLVM miscompiles into an x87 stack leak (Crystal 1.22.1 / LLVM 22,
# -O1 and --release; a debug build is clean). spec/platform/x87_guard_spec.cr builds it and reads its output.
#
# The shape: `origin` returns only the position of a Rect that `absolute_bounds` returns, and the optimizer turns
# that into a tail jump. absolute_bounds returns part of the Rect in xmm registers and part on the x87 stack; the
# jump hands the caller only the xmm part, so the x87 part stays on the stack, one or two slots per call.
#
# No project requires: it must compile anywhere a compiler does. The spec compiles it together with
# src/platform/x87_guard.cr, so the guard's own report is checked against the program's independent probe.
#
# Output, one `key=value` per line:
#   probe_before_clean  1 when the stack was clean before the call
#   probe_leak          1 when the stack was not clean after one call (the miscompile happened)
#   probe_tag           the tag word after the call, hex
#   guard_fault         1 when X87Guard.check reported the leak (absent when built without the guard)
#   guard_slots         the slots the guard counted
#   probe_after_repair  1 when the stack was clean after X87Guard.repair
module X87TailcallRepro
  struct V2
    getter x : Float64, y : Float64

    def initialize(@x, @y)
    end
  end

  struct Sz
    getter w : Float64, h : Float64

    def initialize(@w, @h)
    end
  end

  struct R
    getter position : V2, size : Sz

    def initialize(x : Float64, y : Float64, w : Float64, h : Float64)
      @position = V2.new(x, y)
      @size = Sz.new(w, h)
    end

    def x
      @position.x
    end

    def y
      @position.y
    end

    def w
      @size.w
    end

    def h
      @size.h
    end
  end

  class Node
    @@visits = 0 # a side effect, as the real absolute_bounds has, so the optimizer cannot treat it as pure
    property parent : Node?
    @b : R

    def initialize(n : Float64)
      @b = R.new(n, n + 1, n + 2, n + 3)
    end

    def absolute_bounds : R
      @@visits += 1
      if p = @parent
        pa = p.absolute_bounds
        R.new(@b.x + pa.x, @b.y + pa.y, @b.w, @b.h)
      else
        @b
      end
    end
  end

  @[NoInline]
  def self.origin(node : Node) : V2
    node.absolute_bounds.position
  end

  # {status word, tag word}. The program's own probe, separate code from the guard's.
  def self.fpu_env : {UInt16, UInt16}
    env = StaticArray(UInt32, 7).new(0_u32)
    p = env.to_unsafe
    asm("fnstenv ($0)\n\tfldenv ($0)" :: "r"(p) : "memory" : "volatile")
    {(env[1] & 0xffff).to_u16, (env[2] & 0xffff).to_u16}
  end

  def self.clean? : Bool
    status, tag = fpu_env
    tag == 0xffff_u16 && status.bit(6) == 0
  end

  def self.flag(value : Bool) : Int32
    value ? 1 : 0
  end
end

root = X87TailcallRepro::Node.new(ARGV.size.to_f64 + 1.0) # ARGV: a value the optimizer cannot fold
leaf = X87TailcallRepro::Node.new(2.0)
leaf.parent = root
puts "probe_before_clean=#{X87TailcallRepro.flag(X87TailcallRepro.clean?)}"
x = X87TailcallRepro.origin(leaf).x
leaked = !X87TailcallRepro.clean?
puts "probe_leak=#{X87TailcallRepro.flag(leaked)}"
puts "probe_tag=#{X87TailcallRepro.fpu_env[1].to_s(16)}"
{% if @top_level.has_constant?("X87Guard") %}
  fault = X87Guard.check
  puts "guard_fault=#{X87TailcallRepro.flag(!fault.nil?)}"
  puts "guard_slots=#{fault.try(&.slots) || 0}"
  X87Guard.repair
  puts "probe_after_repair=#{X87TailcallRepro.flag(X87TailcallRepro.clean?)}"
{% end %}
# A caller that reads the whole Rect. Without one, --release narrows absolute_bounds to return only the position
# (16 bytes, all in xmm) and there is nothing left for the x87 stack.
r = leaf.absolute_bounds
puts "x=#{x} w=#{r.w} h=#{r.h}"
