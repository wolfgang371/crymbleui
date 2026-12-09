# The x87 FPU stack as a tripwire for one compiler defect.
#
# Crystal's float maths runs on SSE, so on x86_64 the x87 register stack is touched only by functions
# that return a value through it, and the ABI says it is empty between calls. LLVM (seen with LLVM 18 and
# 22, at -O1 and --release, on Linux, Windows and macOS x86_64) can miscompile a function returning a large struct into a tail jump that
# leaves part of that struct on the x87 stack. The values do not go wrong where the leak happens: they
# go wrong several calls later, when the stack overflows and an x87 load gives NaN somewhere unrelated.
# A non-empty stack at a point where the ABI promises an empty one is the earliest sign of it, and it
# names the fault, not the culprit.
#
# Dependency-free on purpose: a program (or a spec group) that does not load the GUI can require this
# file alone. Off x86_64 there is no x87 stack to check; the same API is stubbed, reporting nothing.
module X87Guard
  # The x87 state a check found unclean: the status word and the tag word, as fnstenv stored them.
  # Everything else is derived, so the record is exactly what the hardware said.
  record Fault, status : UInt16, tag : UInt16 do
    # The stack top index (status bits 11-13). A leak of n slots leaves it at (8 - n) mod 8, so on its
    # own it wraps back to 0 after 8 slots; the tag word does not.
    def top : Int32
      ((status >> 11) & 7).to_i
    end

    # Registers in use: tag pairs that are not 0b11 (empty).
    def slots : Int32
      (0..7).count { |i| (tag >> (2 * i)) & 3 != 3 }
    end

    # A push onto a full stack: the stack fault flag (SF, bit 6) with C1 (bit 9) set. The slot count then
    # says nothing about how much leaked (the stack holds at most 8), so a report says "overflowed". SF is
    # sticky and C1 is not: a later pop clears C1 and leaves values behind, which is still this overflow.
    def overflowed? : Bool
      status.bit(6) == 1 && (status.bit(9) == 1 || tag != 0xFFFF_u16)
    end

    # A pop from an empty stack: SF with C1 clear, and nothing left on the stack - the tag word stays clean,
    # so only the status word shows it.
    def underflowed? : Bool
      status.bit(6) == 1 && status.bit(9) == 0 && tag == 0xFFFF_u16
    end

    def to_s(io : IO) : Nil
      io << "x87 stack not empty: "
      if overflowed?
        io << "overflowed"
      elsif underflowed?
        io << "underflowed"
      else
        io << slots << (slots == 1 ? " slot" : " slots")
      end
      io << " (status 0x" << status.to_s(16).rjust(4, '0') << ", tag 0x" << tag.to_s(16).rjust(4, '0') << ')'
    end
  end

  # What assert_clean! raises: the check found the stack unclean. The stack is already repaired.
  class FaultError < Exception
    getter fault : Fault

    def initialize(@fault : Fault)
      super("#{fault} - a miscompile left values on the x87 FPU stack; float results after it are not trusted")
    end
  end

  # Counters for whoever must judge a run by them (a spec hook diffs detected against answered). Wrapping,
  # because an instrument must never raise inside the check it counts. Class methods throughout: a module's
  # class variable read from an instance method is a different storage.
  @@check_count = 0
  @@faults_detected = 0
  @@faults_answered = 0

  # Checks that read the FPU (the stubs off x86_64 read nothing and count nothing).
  def self.check_count : Int32
    @@check_count
  end

  # Faults any check found.
  def self.faults_detected : Int32
    @@faults_detected
  end

  # Faults something answered for: a raise that names them (assert_clean!, a frame's end).
  def self.faults_answered : Int32
    @@faults_answered
  end

  # Whoever raises for a fault check found records it here, so a later diff does not count it twice.
  def self.note_answered : Nil
    @@faults_answered &+= 1
  end

  # Raises FaultError when the stack is unclean, after repairing it: the raise reports, the repair keeps the
  # rest of the run's float maths sound.
  def self.assert_clean! : Nil
    fault = check || return
    repair
    note_answered
    raise FaultError.new(fault)
  end

  {% if flag?(:x86_64) %}
    # The fault, or nil for a clean state. Unclean is a tag word that is not all-empty, or SF set (an underflow
    # leaves the tags clean). fnstenv masks every x87 exception as a side effect, so fldenv reloads the stored
    # environment at once and the control word is unchanged. The asm takes a pointer INPUT: a memory output
    # constraint crashes the 1.22 compiler. "volatile" makes it a side effect LLVM may not move or drop.
    def self.check : Fault?
      @@check_count &+= 1
      env = uninitialized StaticArray(UInt32, 7) # the 28-byte protected-mode layout: control, status, tag, ...
      p = env.to_unsafe
      asm("fnstenv ($0)\n\tfldenv ($0)" :: "r"(p) : "memory" : "volatile")
      status = env[1].to_u16!
      tag = env[2].to_u16!
      return nil if tag == 0xFFFF_u16 && status.bit(6) == 0
      @@faults_detected &+= 1
      Fault.new(status, tag)
    end

    # Empties the stack and clears its flags. fninit alone would also reset the control word to 0x37F, and the
    # Windows x64 CRT starts at 0x27F (53-bit precision), so the control word is saved and put back around it.
    def self.repair : Nil
      cw = 0_u16
      p = pointerof(cw)
      asm("fnstcw ($0)\n\tfninit\n\tfldcw ($0)" :: "r"(p) : "memory" : "volatile")
    end
  {% else %}
    def self.check : Fault?
      nil
    end

    def self.repair : Nil
    end
  {% end %}
end
